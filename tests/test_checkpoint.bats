#!/usr/bin/env bats
# Tests for the /checkpoint skill's bundled helper (checkpoint-init.sh) —
# Phase 7 (component A, deterministic parts). The merge/trim/tidy work is agent
# judgment and is not scripted; this covers slot-aware path resolution and the
# idempotent, non-destructive bootstrap (create-if-absent + .git/info/exclude).
bats_require_minimum_version 1.5.0

HELPER="$BATS_TEST_DIRNAME/../plugin/skills/checkpoint/checkpoint-init.sh"
load helpers

setup() {
    REPO="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$REPO"
    unset CCAGE_SLOT
    # mark-done reads the session's transcript: point it at an empty config dir, never the real one.
    CFG="$BATS_TEST_TMPDIR/cfg"
    mkdir -p "$CFG"
    export CLAUDE_CONFIG_DIR="$CFG" CLAUDE_PROJECT_DIR="$REPO" CLAUDE_CODE_SESSION_ID=sess-md
}

# A session transcript for $REPO with one owner-typed row $1 seconds ago.
typed_ago() {
    local d; d="$CFG/projects/$(oracle_slug "$REPO")"
    mkdir -p "$d"
    python3 - "$d/sess-md.jsonl" "$1" <<'PY'
import datetime, json, sys, time
stamp = datetime.datetime.fromtimestamp(time.time() - float(sys.argv[2]), datetime.timezone.utc).isoformat()
open(sys.argv[1], "w").write(json.dumps({"type": "user", "origin": {"kind": "human"}, "timestamp": stamp}) + "\n")
PY
}

# A session transcript for $REPO with owner-typed rows, oldest first: each argument is
# "<seconds ago>|<message content>" (content as Claude Code writes a slash-command row).
typed_rows() {
    local d; d="$CFG/projects/$(oracle_slug "$REPO")"
    mkdir -p "$d"
    python3 - "$d/sess-md.jsonl" "$@" <<'PY2'
import datetime, json, sys, time
with open(sys.argv[1], "w") as fh:
    for spec in sys.argv[2:]:
        ago, content = spec.split("|", 1)
        stamp = datetime.datetime.fromtimestamp(time.time() - float(ago), datetime.timezone.utc).isoformat()
        fh.write(json.dumps({"type": "user", "origin": {"kind": "human"}, "timestamp": stamp,
                             "message": {"role": "user", "content": content}}) + "\n")
PY2
}

in_repo() { ( cd "$REPO" && "$@" ); }

@test "paths (no slot): plain RESUME/HISTORY names" {
    run in_repo bash "$HELPER" paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"resume=RESUME.md"* ]]
    [[ "$output" == *"history=HISTORY.md"* ]]
}

@test "paths (CCAGE_SLOT=review): slot-suffixed names" {
    CCAGE_SLOT=review run in_repo bash "$HELPER" paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"resume=RESUME.review.md"* ]]
    [[ "$output" == *"history=HISTORY.review.md"* ]]
}

@test "paths (unsafe slot): falls back to plain names" {
    CCAGE_SLOT="bad/slot" run in_repo bash "$HELPER" paths
    [ "$status" -eq 0 ]
    [[ "$output" == *"resume=RESUME.md"* ]]
    [[ "$output" == *"history=HISTORY.md"* ]]
}

@test "bootstrap in a git repo: creates both files + excludes both locally" {
    ( cd "$REPO" && git init -q )
    run in_repo bash "$HELPER" bootstrap
    [ "$status" -eq 0 ]
    [ -f "$REPO/RESUME.md" ]
    [ -f "$REPO/HISTORY.md" ]
    grep -qxF 'RESUME.md'    "$REPO/.git/info/exclude"
    grep -qxF 'HISTORY.md' "$REPO/.git/info/exclude"
    grep -q '^## State' "$REPO/RESUME.md"
    grep -q '^## Session' "$REPO/RESUME.md"
}

@test "bootstrap is idempotent: re-run does not overwrite or duplicate excludes" {
    ( cd "$REPO" && git init -q )
    in_repo bash "$HELPER" bootstrap
    printf 'SENTINEL\n' >> "$REPO/RESUME.md"
    run in_repo bash "$HELPER" bootstrap
    [ "$status" -eq 0 ]
    [[ "$output" == *"nothing to do"* ]]
    grep -qxF 'SENTINEL' "$REPO/RESUME.md"
    [ "$(grep -cxF 'RESUME.md' "$REPO/.git/info/exclude")" -eq 1 ]
}

@test "bootstrap preserves an existing RESUME and excludes only what it creates" {
    ( cd "$REPO" && git init -q )
    printf 'MY OWN RESUME\n' > "$REPO/RESUME.md"
    run in_repo bash "$HELPER" bootstrap
    [ "$status" -eq 0 ]
    grep -qxF 'MY OWN RESUME' "$REPO/RESUME.md"
    [ -f "$REPO/HISTORY.md" ]
    grep -qxF 'HISTORY.md' "$REPO/.git/info/exclude"
    ! grep -qxF 'RESUME.md'  "$REPO/.git/info/exclude" || false
}

# git for the repo under test, with an identity so a commit works in CI.
repo_git() { git -C "$REPO" -c user.name=t -c user.email=t@example.invalid "$@"; }

@test "an ignored CHANGELOG.md is the old personal log: it moves to HISTORY.md and the exclude line follows" {
    ( cd "$REPO" && git init -q )
    printf 'MY PERSONAL LOG\n' > "$REPO/CHANGELOG.md"
    printf 'CHANGELOG.md\n' >> "$REPO/.git/info/exclude"
    run -0 in_repo bash "$HELPER" paths
    [[ "$output" == *"moved CHANGELOG.md to HISTORY.md"* ]]
    [[ "$output" == *"history=HISTORY.md"* ]]
    grep -qxF 'MY PERSONAL LOG' "$REPO/HISTORY.md"
    [ ! -e "$REPO/CHANGELOG.md" ]
    grep -qxF 'HISTORY.md' "$REPO/.git/info/exclude"
    run -1 grep -qxF 'CHANGELOG.md' "$REPO/.git/info/exclude"
    # the second call is a decided no-op, and it says so
    run -0 in_repo bash "$HELPER" paths
    [[ "$output" == *"no migration: HISTORY.md already exists"* ]]
    [ "$(grep -cxF 'HISTORY.md' "$REPO/.git/info/exclude")" -eq 1 ]
}

@test "a tracked CHANGELOG.md is the project's own: left alone, and HISTORY.md is created beside it" {
    ( cd "$REPO" && git init -q )
    printf '# Changelog\n\n## 1.0.0\n' > "$REPO/CHANGELOG.md"
    repo_git add CHANGELOG.md
    repo_git commit -q -m "add changelog"
    run -0 in_repo bash "$HELPER" bootstrap
    [[ "$output" == *"left CHANGELOG.md: tracked by git"* ]]
    [ "$(cat "$REPO/CHANGELOG.md")" = "$(printf '# Changelog\n\n## 1.0.0')" ]
    [ -f "$REPO/HISTORY.md" ]
    grep -qxF 'HISTORY.md' "$REPO/.git/info/exclude"
    run -1 grep -qxF 'CHANGELOG.md' "$REPO/.git/info/exclude"
    # an untracked CHANGELOG.md that nothing ignores is the project's too
    rm "$REPO/HISTORY.md"
    repo_git rm -q --cached CHANGELOG.md
    run -0 in_repo bash "$HELPER" paths
    [[ "$output" == *"left CHANGELOG.md: not git-ignored"* ]]
    [ -f "$REPO/CHANGELOG.md" ]
}

@test "a tracked RESUME.md means the repo versions its personal log: HISTORY.md is not excluded either" {
    ( cd "$REPO" && git init -q )
    printf 'TRACKED RESUME\n' > "$REPO/RESUME.md"
    repo_git add RESUME.md
    repo_git commit -q -m "add resume"
    run -0 in_repo bash "$HELPER" bootstrap
    [ -f "$REPO/HISTORY.md" ]
    [[ "$output" == *"HISTORY.md not excluded: RESUME.md is tracked"* ]]
    run -1 grep -qxF 'HISTORY.md' "$REPO/.git/info/exclude"
    run -1 grep -qxF 'RESUME.md' "$REPO/.git/info/exclude"
}

@test "bootstrap outside a git repo: creates files, no crash, no exclude, leaves an old CHANGELOG.md" {
    printf 'OLD\n' > "$REPO/CHANGELOG.md"
    run in_repo bash "$HELPER" bootstrap
    [ "$status" -eq 0 ]
    [[ "$output" == *"left CHANGELOG.md: not a git repository"* ]]
    [ "$(cat "$REPO/CHANGELOG.md")" = "OLD" ]
    [ -f "$REPO/RESUME.md" ]
    [ -f "$REPO/HISTORY.md" ]
    [ ! -e "$REPO/.git" ]
}

@test "bootstrap with CCAGE_SLOT: creates slot-suffixed files" {
    ( cd "$REPO" && git init -q )
    CCAGE_SLOT=bg run in_repo bash "$HELPER" bootstrap
    [ "$status" -eq 0 ]
    [ -f "$REPO/RESUME.bg.md" ]
    [ -f "$REPO/HISTORY.bg.md" ]
    [ ! -e "$REPO/RESUME.md" ]
    grep -qxF 'RESUME.bg.md' "$REPO/.git/info/exclude"
}

@test "mark-done writes the completion marker and excludes it from git" {
    ( cd "$REPO" && git init -q )
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    grep -qxF '.ccage-session-done' "$REPO/.git/info/exclude"
    # excluded → invisible to git status
    [ -z "$( cd "$REPO" && git status --porcelain )" ]
}

@test "mark-done: an end-of-work audit with findings refuses the marker unless accepted" {
    # installed layout: <cfg>/skills/checkpoint/checkpoint-init.sh, audit at <cfg>/scripts/
    cfg="$BATS_TEST_TMPDIR/cfg"
    mkdir -p "$cfg/skills/checkpoint" "$cfg/scripts"
    cp "$HELPER" "$cfg/skills/checkpoint/checkpoint-init.sh"
    # A reader from before --owner, as a partly updated install has: nothing to quote, so nothing to refuse.
    mkdir -p "$cfg/hooks"
    printf 'import sys\nsys.exit(2 if "--owner-words" in " ".join(sys.argv) else 1)\n' > "$cfg/hooks/ccage_typed.py"
    printf 'import sys\nprint("FIX leftover")\nsys.exit(1)\n' > "$cfg/scripts/end_of_work_audit.py"
    ( cd "$REPO" && git init -q )
    run in_repo bash "$cfg/skills/checkpoint/checkpoint-init.sh" mark-done
    [ "$status" -eq 3 ]
    [ ! -f "$REPO/.ccage-session-done" ]
    CHECKPOINT_AUDIT_ACCEPT="kept on purpose" run in_repo bash "$cfg/skills/checkpoint/checkpoint-init.sh" mark-done
    [ "$status" -eq 0 ]
    grep -q 'audit findings accepted: kept on purpose' "$REPO/.ccage-session-done"
}

@test "mark-done refuses the marker while the owner typed within the window, allows it outside, logs both" {
    ( cd "$REPO" && git init -q )
    typed_ago 60
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 3 ]
    [ ! -f "$REPO/.ccage-session-done" ]
    [[ "$output" == *"plain /checkpoint"* ]]
    [[ "$output" != *"CCAGE_"* && "$output" != *"ACCEPT"* ]]
    grep -q "MARK-DONE-REFUSE" "$CFG/checkpoint_mark_done.log"
    typed_ago 2000
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    grep -q "MARK-DONE-ALLOW owner has not typed" "$CFG/checkpoint_mark_done.log"
}

@test "mark-done allows the owner's own /checkpoint final, refuses once the owner typed after it" {
    ( cd "$REPO" && git init -q )
    cmd='<command-message>checkpoint</command-message>
<command-name>/checkpoint</command-name>
<command-args>final</command-args>'
    typed_rows "120|let us wrap up" "30|$cmd"
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    grep -q "MARK-DONE-ALLOW owner-invoked --final" "$CFG/checkpoint_mark_done.log"
    rm -f "$REPO/.ccage-session-done"
    typed_rows "60|$cmd" "20|actually wait"
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 3 ]
    [ ! -f "$REPO/.ccage-session-done" ]
    # a plain /checkpoint (no final) is the owner typing, not a request for --final
    typed_rows "30|${cmd/final/tidy}"
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 3 ]
}

@test "mark-done --owner allows the owner's own message, quoted whole, and nothing else" {
    ( cd "$REPO" && git init -q )
    asked="But I asked you to mark it as final. This is ridiculous."    # refused on 2026-12-20
    typed_rows "60|$asked" "30|Why are we waiting?"
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 3 ]
    [[ "$output" == *"mark-done --owner"* ]]
    # A value that looks like an option made the reader fail, and the marker was written.
    run in_repo bash "$HELPER" mark-done --owner "--final"
    [ "$status" -eq 3 ]
    run in_repo bash "$HELPER" mark-done --owner "mark it as final"
    [ "$status" -eq 3 ]
    [ ! -f "$REPO/.ccage-session-done" ]
    run in_repo bash "$HELPER" mark-done --owner "$asked"
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    grep -q "MARK-DONE-ALLOW owner-invoked --final: owner asked .*1 message(s) typed since.*$asked" "$CFG/checkpoint_mark_done.log"
    run in_repo bash "$HELPER" mark-done --final
    [ "$status" -eq 2 ]
}

@test "mark-done with no transcript allows the marker and logs that it was unchecked" {
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    grep -q "MARK-DONE-ALLOW unchecked: no transcript" "$CFG/checkpoint_mark_done.log"
}

@test "mark-done: ccage-auto's own injected keystroke does not count as the owner" {
    typed_ago 20
    mkdir -p "$CFG/stop_guard_state"
    touch "$CFG/stop_guard_state/$(oracle_slug "$REPO").injected"
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
}

@test "mark-done is idempotent: re-run does not duplicate the exclude line" {
    ( cd "$REPO" && git init -q )
    in_repo bash "$HELPER" mark-done
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 0 ]
    [ "$(grep -cxF '.ccage-session-done' "$REPO/.git/info/exclude")" -eq 1 ]
}

@test "clear-done removes the marker and is a no-op when already absent" {
    in_repo bash "$HELPER" mark-done
    [ -f "$REPO/.ccage-session-done" ]
    run in_repo bash "$HELPER" clear-done
    [ "$status" -eq 0 ]
    [ ! -e "$REPO/.ccage-session-done" ]
    run in_repo bash "$HELPER" clear-done          # idempotent
    [ "$status" -eq 0 ]
}

@test "a slot's done marker is its own: the main session's stays apart" {
    ( cd "$REPO" && git init -q )
    in_repo bash "$HELPER" mark-done
    CCAGE_SLOT=bg run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done.bg" ]
    grep -qxF '.ccage-session-done.bg' "$REPO/.git/info/exclude"
    CCAGE_SLOT=bg run in_repo bash "$HELPER" clear-done
    [ ! -e "$REPO/.ccage-session-done.bg" ]
    [ -f "$REPO/.ccage-session-done" ]
}

@test "mark-done outside a git repo: writes the marker, no crash, no exclude" {
    run in_repo bash "$HELPER" mark-done
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    [ ! -e "$REPO/.git" ]
}

@test "unknown subcommand: usage error, exit 2" {
    run in_repo bash "$HELPER" frobnicate
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]]
}

@test "mark-done in a worktree also marks the folder ccage-auto was launched in, and only that repository's" {
    local tree="$BATS_TEST_TMPDIR/tree" other="$BATS_TEST_TMPDIR/other"
    git -C "$REPO" init -q
    git -C "$REPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
    git -C "$REPO" worktree add -q "$tree"
    git init -q "$other"
    cd "$tree"
    CCAGE_LAUNCH_DIR="$other" bash "$HELPER" mark-done
    [ -f "$tree/.ccage-session-done" ]
    [ ! -e "$other/.ccage-session-done" ]
    CCAGE_LAUNCH_DIR="$REPO" bash "$HELPER" mark-done
    [ -f "$REPO/.ccage-session-done" ]
    [ -z "$(git -C "$REPO" status --porcelain)$(git -C "$tree" status --porcelain)" ]
    CCAGE_LAUNCH_DIR="$REPO" bash "$HELPER" clear-done
    [ ! -e "$REPO/.ccage-session-done" ]
    [ ! -e "$tree/.ccage-session-done" ]
}

@test "clear-done tells a session under ccage-auto to end on the token, and no other session" {
    CCAGE_AUTONOMOUS=1 CCAGE_AUTOCK_WATCHER_PID=$$ run in_repo bash "$HELPER" clear-done
    [[ "$output" == *"CHECKPOINTED on its own last line"* ]] || false
    CCAGE_AUTONOMOUS=1 CCAGE_AUTOCK_WATCHER_PID=999999999 run in_repo bash "$HELPER" clear-done
    [[ "$output" != *CHECKPOINTED* ]] || false
    CCAGE_AUTONOMOUS='' run in_repo bash "$HELPER" clear-done
    [[ "$output" != *CHECKPOINTED* ]] || false
}

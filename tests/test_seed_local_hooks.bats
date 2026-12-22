#!/usr/bin/env bats
# Tests for _ccage_seed_local_hooks — seeds the USER's own hook registrations
# into a cage's settings.json.
#
# The failure this guards: a hook under ~/.claude/hooks is inert until a
# settings.json registers it, and every cage has its own. So a global policy the
# user maintains reached a cage only if someone hand-edited that cage, and every
# NEW cage was born without it. Measured on one machine: the per-turn
# orchestration gate was live in 34 of 71 cages while the policy claimed it fired
# in "every single project".
bats_require_minimum_version 1.5.0

load helpers

setup() {
    command -v python3 >/dev/null 2>&1 || skip "python3 not available"
    load_ccage
    unset CCAGE_SEED_LOCAL_HOOKS CCAGE_LOCAL_HOOKS_SRC

    CAGE="$BATS_TEST_TMPDIR/cage"
    mkdir -p "$CAGE"
    SETTINGS="$CAGE/settings.json"

    HOOKS_DIR="$BATS_TEST_TMPDIR/hooks"
    export CCAGE_HOOKS_DIR="$HOOKS_DIR"

    SRC="$BATS_TEST_TMPDIR/user_settings.json"
    export CCAGE_LOCAL_HOOKS_SRC="$SRC"
    GATE_CMD="bash $HOOKS_DIR/orchestrator_check.sh"
}

# jq helper: does any hook entry under EVENT carry COMMAND?
has_cmd() {
    local event="$1" cmd="$2"
    jq -e --arg ev "$event" --arg c "$cmd" \
        '[ .hooks[$ev][]?.hooks[]?.command ] | any(. == $c)' \
        "$SETTINGS" >/dev/null 2>&1
}

write_src() { cat > "$SRC"; }

@test "opt-out (unset): no-op, settings.json not created" {
    write_src <<JSON
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    [ ! -f "$SETTINGS" ]
}

@test "opt-in: a local hook is seeded into the cage" {
    CCAGE_SEED_LOCAL_HOOKS=1
    write_src <<JSON
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    [ -f "$SETTINGS" ]
    has_cmd UserPromptSubmit "$GATE_CMD"
}

@test "tilde-form registrations are expanded, not silently skipped" {
    # The bug that made the first implementation of this a no-op for the most
    # important hook: the user's settings.json used `bash ~/.claude/hooks/x.sh`
    # while the match tested the absolute path.
    CCAGE_SEED_LOCAL_HOOKS=1
    unset CCAGE_HOOKS_DIR                 # default: $HOME/.claude/hooks
    export HOME="$BATS_TEST_TMPDIR/home"
    mkdir -p "$HOME/.claude/hooks"
    write_src <<'JSON'
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"bash ~/.claude/hooks/orchestrator_check.sh"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    has_cmd UserPromptSubmit "bash $HOME/.claude/hooks/orchestrator_check.sh"
    # and the tilde form must NOT be written verbatim
    run jq -e '[ .hooks.UserPromptSubmit[]?.hooks[]?.command ] | any(test("~"))' "$SETTINGS"
    [ "$status" -ne 0 ]
    # $HOME names the same file: the same registration, so it is not added a second time...
    write_src <<'JSON'
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"bash $HOME/.claude/hooks/orchestrator_check.sh"}]}],
          "Stop":[{"hooks":[{"type":"command","command":"bash \"$HOME\"/.claude/hooks/quoted.sh"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    [ "$(jq '[ .hooks.UserPromptSubmit[].hooks[] ] | length' "$SETTINGS")" = "1" ]
    # ...and a new cage gets it
    SETTINGS="$BATS_TEST_TMPDIR/cage2/settings.json"
    _ccage_seed_local_hooks "$BATS_TEST_TMPDIR/cage2"
    has_cmd UserPromptSubmit "bash $HOME/.claude/hooks/orchestrator_check.sh"
    has_cmd Stop "bash \"$HOME\"/.claude/hooks/quoted.sh"
}

# event, matcher, script and timeout of every registration, one a line
registered() {
    jq -r '.hooks | to_entries[] | .key as $ev | .value[] | .matcher as $m | .hooks[]
           | "\($ev) \($m) \(.command | split("/") | last) \(.timeout)"' "$1" | sort
}

@test "a new cage ends with the user's registrations, whole: one script under several matchers, each setting" {
    # 2026-12-22: found by event and script name alone, 4 of 61 registrations reached no new cage (a guard on
    # Bash was taken for the same guard on Write|Edit), and a changed matcher or timeout reached none at all.
    CCAGE_SEED_LOCAL_HOOKS=1
    write_src <<JSON
{"hooks":{"PreToolUse":[
   {"matcher":"Bash","hooks":[{"type":"command","command":"bash $HOOKS_DIR/guard.sh"}]},
   {"matcher":"Write|Edit","hooks":[{"type":"command","command":"bash $HOOKS_DIR/other.sh"},
                                    {"type":"command","command":"bash $HOOKS_DIR/guard.sh","timeout":10}]},
   {"matcher":"Agent","hooks":[{"type":"command","command":"[ ! -f $HOOKS_DIR/read.py ] || python3 $HOOKS_DIR/read.py"}]},
   {"matcher":"Read","hooks":[{"type":"command","command":"[ ! -f $HOOKS_DIR/read.py ] || python3 $HOOKS_DIR/read.py"}]},
   {"matcher":"Glob","hooks":[{"type":"command","command":"cd $HOOKS_DIR && ./guard.sh"}]}]}}
JSON
    # `ccage doctor` counts by the same rule: 6 to come, then 6 there
    # shellcheck source=../share/ccage-doctor.sh disable=SC1091
    source "$BATS_TEST_DIRNAME/../share/ccage-doctor.sh"
    [ "$(_ccage_doctor_local_hooks_status "$SETTINGS" "$SRC" "$HOOKS_DIR")" = "$(printf '0\t6')" ]
    _ccage_seed_local_hooks "$CAGE"
    [ "$(_ccage_doctor_local_hooks_status "$SETTINGS" "$SRC" "$HOOKS_DIR")" = "$(printf '6\t0')" ]
    [ "$(registered "$SETTINGS")" = "$(registered "$SRC")" ]

    # The user changes a matcher and a timeout: the cage's old registrations give way, and stay out of its own way.
    jq --arg own "bash /opt/own/guard.sh" '.hooks.PreToolUse += [{"matcher":"Bash","hooks":[{"type":"command","command":$own}]}]' \
        "$SETTINGS" > "$SETTINGS.new" && mv "$SETTINGS.new" "$SETTINGS"
    sed -i.bak -e 's/"Read"/"Read|Grep"/' -e 's/"timeout":10/"timeout":20/' "$SRC"
    _ccage_seed_local_hooks "$CAGE"
    has_cmd PreToolUse "bash /opt/own/guard.sh"
    [ "$(registered "$SETTINGS" | grep -vx 'PreToolUse Bash guard.sh null')" = \
      "$(registered "$SRC" | grep -vx 'PreToolUse Bash guard.sh null')" ]
    [ "$(registered "$SETTINGS" | grep -cx 'PreToolUse Bash guard.sh null')" = 2 ]
    [ "$(grep -c REPLACED "$CAGE/ccage-seed-hooks.log")" = 2 ]
}

@test "CCAGE_SEED_SETTINGS takes over the named settings whole, and only those" {
    # shellcheck disable=SC2034  # read by the function under test
    CCAGE_SEED_SETTINGS="attribution worktree skillOverrides hooks"
    printf '%s' '{"attribution":{"commit":"own"},"worktree":{"baseRef":"main"},"model":"kept"}' > "$SETTINGS"
    write_src <<JSON
{"attribution":{"commit":"","pr":""},"skillOverrides":{"x":"off"},"effortLevel":"high",
 "hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}]}}
JSON
    run _ccage_seed_local_hooks "$CAGE"
    printf '%s\n' "$output" | grep -qF 'cannot name `hooks`'
    # taken over, added, dropped with the user's own; not named: left alone; no hooks without their own switch
    [ "$(jq -cS . "$SETTINGS")" = '{"attribution":{"commit":"","pr":""},"model":"kept","skillOverrides":{"x":"off"}}' ]
    echo '{}' > "$SRC"                  # emptied: not a decision to drop them all
    _ccage_seed_local_hooks "$CAGE" 2>/dev/null
    [ "$(jq -cS 'keys' "$SETTINGS")" = '["attribution","model","skillOverrides"]' ]
}

@test "ccage's own session-docs hooks are NOT copied (they have their own opt-outs)" {
    CCAGE_SEED_LOCAL_HOOKS=1
    write_src <<JSON
{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"bash $HOOKS_DIR/resume_autoload.sh"}]}],
          "UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    has_cmd UserPromptSubmit "$GATE_CMD"
    run has_cmd SessionStart "bash $HOOKS_DIR/resume_autoload.sh"
    [ "$status" -ne 0 ]
}

@test "hooks that are not ours (inline commands) are not spread" {
    CCAGE_SEED_LOCAL_HOOKS=1
    write_src <<'JSON'
{"hooks":{"Notification":[{"hooks":[{"type":"command","command":"curl -X POST http://127.0.0.1:8177/notify"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    [ ! -f "$SETTINGS" ]
}

@test "idempotent: second run adds no duplicate" {
    CCAGE_SEED_LOCAL_HOOKS=1
    write_src <<JSON
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    _ccage_seed_local_hooks "$CAGE"
    [ "$(jq '[ .hooks.UserPromptSubmit[]?.hooks[]? ] | length' "$SETTINGS")" = "1" ]
}

@test "preserves existing unrelated keys and existing hooks" {
    CCAGE_SEED_LOCAL_HOOKS=1
    cat > "$SETTINGS" <<JSON
{"statusLine":{"type":"command","command":"x"},
 "effortLevel":"high",
 "hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"bash $HOOKS_DIR/keepme.sh"}]}]}}
JSON
    # keepme.sh is still registered in the user's settings, so it is not retired
    write_src <<JSON
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}],
          "SessionEnd":[{"hooks":[{"type":"command","command":"bash $HOOKS_DIR/keepme.sh"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    [ "$(jq -r '.effortLevel' "$SETTINGS")" = "high" ]
    [ "$(jq -r '.statusLine.command' "$SETTINGS")" = "x" ]
    has_cmd SessionEnd "bash $HOOKS_DIR/keepme.sh"
    has_cmd UserPromptSubmit "$GATE_CMD"
    # nothing removed or held back: no removal log is created
    [ ! -e "$CAGE/ccage-seed-hooks.log" ]
}

@test "never clobbers a present-but-unparseable settings.json" {
    CCAGE_SEED_LOCAL_HOOKS=1
    printf 'not json at all' > "$SETTINGS"
    write_src <<JSON
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}]}}
JSON
    run _ccage_seed_local_hooks "$CAGE"
    [ "$status" -eq 0 ]                 # the launch goes on, and says what it goes on without
    printf '%s\n' "$output" | grep -qF "were not brought into this project: $SETTINGS"
    [ "$(cat "$SETTINGS")" = "not json at all" ]
}

@test "missing source settings: no-op" {
    CCAGE_SEED_LOCAL_HOOKS=1
    rm -f "$SRC"
    _ccage_seed_local_hooks "$CAGE"
    [ ! -f "$SETTINGS" ]
}

@test "source == target (uncaged): no-op, never seeds a file from itself" {
    CCAGE_SEED_LOCAL_HOOKS=1
    write_src <<JSON
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}]}}
JSON
    export CCAGE_LOCAL_HOOKS_SRC="$SETTINGS"
    cp "$SRC" "$SETTINGS"
    _ccage_seed_local_hooks "$CAGE"
    [ "$(jq '[ .hooks.UserPromptSubmit[]?.hooks[]? ] | length' "$SETTINGS")" = "1" ]
}

@test "EVERY hook in a multi-hook matcher group is seeded, not just the first" {
    # The bug: the seeder identified an entry by its FIRST hook
    # (`script_base(cmds[0])`), so hook #2+ in a matcher group were invisible --
    # never named, never checked, never seeded.
    CCAGE_SEED_LOCAL_HOOKS=1
    write_src <<JSON
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[
  {"type":"command","command":"bash $HOOKS_DIR/xpu-guard.sh"},
  {"type":"command","command":"bash $HOOKS_DIR/commit_provenance_guard.sh"}
]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    has_cmd PreToolUse "bash $HOOKS_DIR/xpu-guard.sh"
    has_cmd PreToolUse "bash $HOOKS_DIR/commit_provenance_guard.sh"
    # each lands as its own single-hook entry, matcher preserved
    run jq -e '[ .hooks.PreToolUse[] | select(.matcher=="Bash") ] | length == 2' "$SETTINGS"
    [ "$status" -eq 0 ]
}

@test "a second hook is seeded even when the first is already present" {
    # The real-world shape: xpu-guard was already in all 71 cages, so the group
    # was skipped wholesale and the NEW guard reached zero of them -- while every
    # check reported "already complete". A false all-clear.
    CCAGE_SEED_LOCAL_HOOKS=1
    cat > "$SETTINGS" <<JSON
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash $HOOKS_DIR/xpu-guard.sh"}]}]}}
JSON
    write_src <<JSON
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[
  {"type":"command","command":"bash $HOOKS_DIR/xpu-guard.sh"},
  {"type":"command","command":"bash $HOOKS_DIR/commit_provenance_guard.sh"}
]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    has_cmd PreToolUse "bash $HOOKS_DIR/commit_provenance_guard.sh"
    # ...and the already-present one is not duplicated by copying the group
    run jq -e '[ .hooks.PreToolUse[]?.hooks[]?.command
                | select(test("xpu-guard")) ] | length == 1' "$SETTINGS"
    [ "$status" -eq 0 ]
}

@test "a group mixing a ccage-owned hook with a user hook seeds the user's half" {
    # Previously any group CONTAINING a ccage-owned hook was skipped entirely,
    # taking the user's hook down with it.
    CCAGE_SEED_LOCAL_HOOKS=1
    write_src <<JSON
{"hooks":{"PostToolUse":[{"matcher":"Write|Edit","hooks":[
  {"type":"command","command":"bash $HOOKS_DIR/resume_budget_check.sh"},
  {"type":"command","command":"bash $HOOKS_DIR/code_hygiene_check.sh"}
]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    has_cmd PostToolUse "bash $HOOKS_DIR/code_hygiene_check.sh"
    # ccage-owned one still skipped -- it has its own opt-out
    run jq -e '[ .hooks.PostToolUse[]?.hooks[]?.command
                | select(test("resume_budget_check")) ] | length == 0' "$SETTINGS"
    [ "$status" -eq 0 ]
}

@test "a hook the user retired is removed from the cage; ccage-owned and outside-dir hooks stay" {
    CCAGE_SEED_LOCAL_HOOKS=1
    cat > "$SETTINGS" <<JSON
{"hooks":{"UserPromptSubmit":[
  {"hooks":[{"type":"command","command":"$GATE_CMD"}]},
  {"hooks":[{"type":"command","command":"bash $HOOKS_DIR/retired_gate.sh"}]},
  {"hooks":[{"type":"command","command":"bash ${HOOKS_DIR}_backup/old_gate.sh"}]}],
 "PostToolUse":[{"hooks":[{"type":"command","command":"bash $HOOKS_DIR/resume_budget_check.sh"},
                          {"type":"command","command":"curl http://127.0.0.1:1/x"}]}]}}
JSON
    write_src <<JSON
{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"$GATE_CMD"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    has_cmd UserPromptSubmit "$GATE_CMD"
    has_cmd PostToolUse "bash $HOOKS_DIR/resume_budget_check.sh"
    has_cmd PostToolUse "curl http://127.0.0.1:1/x"
    # a sibling dir sharing the hooks dir's name prefix is outside it: never retired
    has_cmd UserPromptSubmit "bash ${HOOKS_DIR}_backup/old_gate.sh"
    run has_cmd UserPromptSubmit "bash $HOOKS_DIR/retired_gate.sh"
    [ "$status" -ne 0 ]
    grep -q "REMOVED UserPromptSubmit 'bash $HOOKS_DIR/retired_gate.sh'" "$CAGE/ccage-seed-hooks.log"

    # A source that registers nothing from the hooks dir (emptied, half-written) retires
    # nothing: the cage keeps its hooks and the held-back removal is logged.
    write_src <<JSON
{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"curl http://127.0.0.1:1/y"}]}]}}
JSON
    _ccage_seed_local_hooks "$CAGE"
    has_cmd UserPromptSubmit "$GATE_CMD"
    grep -q "WITHHELD UserPromptSubmit '$GATE_CMD'" "$CAGE/ccage-seed-hooks.log"
}

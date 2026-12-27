#!/usr/bin/env bash
# Bundled helper for the /checkpoint skill — the deterministic, scriptable parts:
# slot-aware path resolution and idempotent bootstrap (create-if-absent +
# .git/info/exclude). The merge / budget-trim / memory-tidy work is judgment and
# lives in SKILL.md (the agent does it), not here.
#
# Usage:
#   checkpoint-init.sh paths       # print  resume=<f>  and  history=<f>
#   checkpoint-init.sh bootstrap   # create RESUME/HISTORY if absent + exclude
#   checkpoint-init.sh mark-done [--owner "<their whole message>"]   # write the .ccage-session-done marker (--final)
#   checkpoint-init.sh clear-done  # remove it (any non-final checkpoint)
#   checkpoint-init.sh check       # an independent check of this session; prints the line for the owner
#
# The .ccage-session-done marker is the "this session's work is really finished"
# signal that outlives /clear (which wipes context, so an in-memory flag can't
# carry it). Background helpers read it: /keepwarm self-stops and ccage-auto
# stands down once it appears. Only a terminal `/checkpoint --final` writes it;
# every ordinary checkpoint clears it (you're saving to keep going), and the
# SessionStart hook clears it on a genuinely new session so a stale marker from
# yesterday can't make today's helpers quit early.
#
# The personal session log is HISTORY.md, never CHANGELOG.md: a repo's own,
# tracked CHANGELOG.md is the project's release log and personal notes do not
# belong in it. `paths` and `bootstrap` first move an old, git-ignored
# CHANGELOG.md to HISTORY.md (migrate_history below), and say what they decided.
#
# Never overwrites an existing file. Safe to re-run (idempotent). Operates on
# the current working directory.
set -u

cmd="${1:-paths}"

# ---- slot-aware filenames (component G), mirroring the wrapper's validation ---
slot=""
case "${CCAGE_SLOT:-}" in
    "")               ;;
    *[!A-Za-z0-9_-]*) ;;   # unsafe slot → ignore, use plain files
    *)                slot=".${CCAGE_SLOT}" ;;
esac
resume="RESUME${slot}.md"
# One per slot too: with one name per folder, finishing one session closed its sibling (2026-12-18).
marker=".ccage-session-done${slot}"
# File names are a format fact: the personal log, and the name it had before.
history="HISTORY${slot}.md"
legacy_history="CHANGELOG${slot}.md"

say() { printf 'checkpoint-init: %s\n' "$*" >&2; }

# Add a path to the repo's local exclude file (never the shared .gitignore),
# once. A no-op outside a git repo.
exclude_add() {
    git rev-parse --git-dir >/dev/null 2>&1 || return 0
    local ex
    ex="$(git rev-parse --git-path info/exclude)"     # one for all worktrees: git reads no other
    mkdir -p "$(dirname "$ex")"
    grep -qxF "$1" "$ex" 2>/dev/null || printf '%s\n' "$1" >> "$ex"
}

# The done marker in the folder ccage-auto was launched in, when this session has since moved
# to another worktree of the same repository: ccage-auto looks for it there only, as one in
# the worktree may be another session's. Prints nothing when the session has not moved.
launch_marker() {
    local common there
    [ -n "${CCAGE_LAUNCH_DIR:-}" ] && ! [ "$CCAGE_LAUNCH_DIR" -ef . ] || return 0
    common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
    there="$(git -C "$CCAGE_LAUNCH_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
    [ "$common" = "$there" ] && printf '%s\n' "$CCAGE_LAUNCH_DIR/$marker"
    return 0
}

# Lazy migration of the old personal-log name. Only a CHANGELOG file that git
# ignores is the personal log; a tracked or un-ignored one is the project's own
# and is never touched. Every decision, the no-op ones too, is printed to stderr.
migrate_history() {
    if [ -e "$history" ]; then
        say "no migration: $history already exists, $legacy_history left as it is"
    elif [ ! -e "$legacy_history" ]; then
        say "no migration: no $legacy_history to move"
    elif ! git rev-parse --git-dir >/dev/null 2>&1; then
        say "left $legacy_history: not a git repository, so nothing says it is personal; using $history"
    elif git ls-files --error-unmatch -- "$legacy_history" >/dev/null 2>&1; then
        say "left $legacy_history: tracked by git, it is the project's own changelog; using $history"
    elif ! git check-ignore -q -- "$legacy_history"; then
        say "left $legacy_history: not git-ignored, it is the project's own changelog; using $history"
    else
        local ex tmp
        mv -- "$legacy_history" "$history"
        ex="$(git rev-parse --git-path info/exclude)"
        if [ -f "$ex" ]; then
            tmp="$(mktemp)"
            grep -vxF "$legacy_history" "$ex" > "$tmp"   # exit 1 when nothing is left: not an error here
            cat "$tmp" > "$ex"
            rm -f "$tmp"
        fi
        # Another rule (.gitignore, a global ignore) may have been what hid the old
        # name; the new name stays hidden too.
        git check-ignore -q -- "$history" || exclude_add "$history"
        say "moved $legacy_history to $history (it was git-ignored: the personal log) and updated .git/info/exclude"
    fi
}

case "$cmd" in
    paths)
        migrate_history
        printf 'resume=%s\nhistory=%s\n' "$resume" "$history"
        ;;

    bootstrap)
        project="$(basename -- "$PWD")"
        today="$(date +%Y-%m-%d)"
        created=()
        migrate_history

        if [ ! -e "$resume" ]; then
            cat > "$resume" <<EOF
# RESUME — $project

<!-- ccage budget: keep lean. Update the State sections in place; keep at most
     ~3 ## Session blocks — roll older ones into HISTORY. RESUME is auto-read
     into context on every session start, so smaller = cheaper + sharper. -->

## State

### Now
- (the single thing in flight right now)

### Threads
- (open workstream — status)

### Decisions
- (pointer only — the rulings themselves live in DECISIONS.md, which is auto-loaded)

### Live jobs
- none

## Session $today
(2–5 sentences: what happened, where it stands, the obvious next step.)
EOF
            created+=("$resume")
        fi

        if [ ! -e "$history" ]; then
            cat > "$history" <<EOF
# History

Newest first.

## $today
- (detail rolled out of RESUME, in plain prose)
EOF
            created+=("$history")
        fi

        # Exclude ONLY the files we just created, locally (.git/info/exclude,
        # never the shared .gitignore), and only inside a git repo. HISTORY is
        # excluded exactly when RESUME is: a repo that tracks its RESUME versions
        # its personal log on purpose, so a tracked RESUME leaves HISTORY unexcluded.
        resume_tracked=0
        git ls-files --error-unmatch -- "$resume" >/dev/null 2>&1 && resume_tracked=1
        for f in ${created[@]+"${created[@]}"}; do
            if [ "$f" = "$history" ] && [ "$resume_tracked" -eq 1 ]; then
                say "$history not excluded: $resume is tracked, so this repo versions its personal log"
                continue
            fi
            exclude_add "$f"
        done

        if [ "${#created[@]}" -gt 0 ]; then
            printf 'created: %s\n' "${created[*]}"
        else
            printf 'nothing to do — %s and %s already exist\n' "$resume" "$history"
        fi
        ;;

    mark-done)
        # An owner mid-conversation forbids --final (CLAUDE.md): refuse the marker while the
        # owner typed into this session's transcript within the attended window. Added
        # 2026-12-03: the Stop guard pushed --final at an owner who had typed 15 minutes
        # earlier, the marker was written, and ccage-auto closed the session mid-conversation.
        # The reading is lib/ccage_typed.py's, the same one the guard and ccage-auto use.
        # Every decision, allow included, goes to <config>/checkpoint_mark_done.log.
        # An owner who asks for it is never refused: their message, quoted whole, is looked up there.
        owner_words=""
        if [ "${2:-}" = "--owner" ]; then
            owner_words="${3:-}"
        elif [ -n "${2:-}" ]; then
            printf 'mark-done takes only --owner "<their whole message>", got: %s\n' "$2" >&2
            exit 2
        fi
        here="$(dirname "$(readlink -f "$0")")"
        typed_py=""
        for cand in "$here/../../hooks/ccage_typed.py" "$here/../../../lib/ccage_typed.py" \
                    "${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/ccage_typed.py"; do
            [ -f "$cand" ] && { typed_py="$cand"; break; }
        done
        mark_log="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/checkpoint_mark_done.log"
        mark_note() {
            mkdir -p "$(dirname "$mark_log")" 2>/dev/null
            printf '%s %s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" "$1" "$PWD" >> "$mark_log" 2>/dev/null || true
        }
        if [ -z "$typed_py" ] || ! command -v python3 >/dev/null 2>&1; then
            mark_note "MARK-DONE-ALLOW unchecked: lib/ccage_typed.py or python3 not found"
        else
            # Only with a quote to check: an older reader beside this helper does not know the option.
            typed_why="$(python3 "$typed_py" recent \
                --config "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" --project "${CLAUDE_PROJECT_DIR:-$PWD}" ${owner_words:+"--owner-words=$owner_words"} 2>&1)"
            case $? in
                0)  mark_note "MARK-DONE-REFUSE $typed_why"
                    printf 'NOT marked done: the owner is present (%s). If they asked for the final checkpoint, in any words, run mark-done --owner "<that message, whole and word for word>". If they did not, run a plain /checkpoint instead\n' "$typed_why" >&2
                    exit 3 ;;
                1)  mark_note "MARK-DONE-ALLOW $typed_why" ;;
                5)  mark_note "MARK-DONE-ALLOW owner-invoked --final: $typed_why" ;;
                2)  mark_note "MARK-DONE-REFUSE reader usage: $typed_why"
                    printf 'NOT marked done: the check that the owner asked could not run (%s)\n' "$typed_why" >&2
                    exit 3 ;;
                3)  mark_note "MARK-DONE-ALLOW unchecked: $typed_why" ;;
                *)  mark_note "MARK-DONE-ALLOW unchecked: reader failed: $typed_why" ;;
            esac
        fi
        # Terminal done-signal for /checkpoint --final. First the end-of-work
        # audit (scripts/end_of_work_audit.py: git leftovers, junk files, heavy
        # synced folders, superseded images, stale paths). Findings refuse the
        # marker until fixed, or until CHECKPOINT_AUDIT_ACCEPT names why they
        # stay (recorded in the marker). Added 2026-10-17: a session marked done
        # with 12 GB of superseded images and stale data paths left behind.
        audit="$(dirname "$(readlink -f "$0")")/../../scripts/end_of_work_audit.py"
        if [ -f "$audit" ]; then
            python3 "$audit" .
            audited=$?
            accept="${CHECKPOINT_AUDIT_ACCEPT:-}"
            case $audited in
                0)  ;;
                1)  if [ -z "$accept" ]; then
                        printf 'NOT marked done: fix the FIX lines above, or re-run with CHECKPOINT_AUDIT_ACCEPT="<why they stay>"\n' >&2
                        exit 3
                    fi ;;
                4)  # No sentence covers these: 27 of them let one branch wait 14 days (2026-12-27).
                    printf 'NOT marked done: deal with each MERGE line above by itself, then run this again\n' >&2
                    exit 3 ;;
                *)  # The check broke. Only a sentence that says so passes, never one written for its findings.
                    case $accept in
                        "check failed: "?*) ;;
                        *)  printf 'NOT marked done: the audit itself failed (exit %s), so nothing is known. Mend what it names and run this again. If that cannot be mended now, look at the branches by hand and re-run with CHECKPOINT_AUDIT_ACCEPT="check failed: <what failed, and what you saw>"\n' "$audited" >&2
                            exit 3 ;;
                    esac ;;
            esac
        fi
        # Then the live-jobs audit (scripts/live_jobs_audit.py): a submission still
        # running here, or a queued/running job no live ccage-watch names, refuses
        # the marker. Added 2026-12-01 (autocast-private D554 (5)): a final
        # checkpoint written while two submissions were in flight left a failed
        # probe and a 4.5 h hang unwatched for 5-11 h.
        live="$(dirname "$(readlink -f "$0")")/../../scripts/live_jobs_audit.py"
        if [ -f "$live" ] && ! python3 "$live"; then
            printf 'NOT marked done: work is still in flight; fix the FIX lines above (their remedies), then run /checkpoint --final again\n' >&2
            exit 3
        fi
        # Write the marker with a UTC timestamp (informational; consumers only
        # test existence/mtime) and keep it out of git — it's transient local
        # state, like RESUME.
        printf 'session marked done: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" > "$marker"
        [ -n "${CHECKPOINT_AUDIT_ACCEPT:-}" ] && printf 'audit findings accepted: %s\n' "$CHECKPOINT_AUDIT_ACCEPT" >> "$marker"
        exclude_add "$marker"
        printf 'marked done: %s\n' "$marker"
        launched="$(launch_marker)"
        # The path of this one goes in, so that ccage-auto takes both away when the user writes again.
        [ -z "$launched" ] || { { cat -- "$marker"; printf 'copy of: %s\n' "$PWD/$marker"; } > "$launched" && printf 'marked done: %s\n' "$launched"; }
        ;;

    clear-done)
        # Any non-final checkpoint (plain or --tidy) means "still working" — drop
        # the marker so helpers don't stand down. Idempotent; no-op if absent.
        rm -f -- "$marker"
        printf 'cleared: %s\n' "$marker"
        launched="$(launch_marker)"
        [ -z "$launched" ] || { rm -f -- "$launched" && printf 'cleared: %s\n' "$launched"; }
        # ccage-auto clears and resumes on this token, asked for by it or not. Told here, as
        # sessions that checkpointed by themselves left it out and waited for the user.
        if [ "${CCAGE_AUTONOMOUS:-}" = 1 ] && kill -0 "${CCAGE_AUTOCK_WATCHER_PID:-0}" 2>/dev/null; then
            printf 'ccage-auto runs this session: end your reply with the single token %s on its own last line, and stop. It then clears and resumes the session; without it the session waits for the user.\n' "${CCAGE_AUTOCK_SENTINEL:-CHECKPOINTED}"
        fi
        ;;

    check)
        # The last step before the closing reply. Another model reads what the session did beside its plan and
        # what the owner agreed (lib/ccage_check.py); at most 90 s. It never stops a checkpoint.
        here="$(dirname "$(readlink -f "$0")")"
        for cand in "$here/../../hooks/ccage_check.py" "$here/../../../lib/ccage_check.py" \
                    "${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/ccage_check.py"; do
            [ -f "$cand" ] && command -v python3 >/dev/null 2>&1 && exec python3 "$cand" run
        done
        say "no check: ccage_check.py is not installed here; end the reply without its line"
        ;;

    *)
        printf 'usage: checkpoint-init.sh [paths|bootstrap|mark-done|clear-done|check]\n' >&2
        exit 2
        ;;
esac

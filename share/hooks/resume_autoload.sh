#!/usr/bin/env bash
# ccage SessionStart hook — session-doc housekeeping + advisory NOTES.
#
# Registered (by _ccage_seed_session_docs_hooks in claude-isolation.sh) on
# SessionStart for all four sources: startup, resume, clear, compact — so it
# re-runs after `/clear`, which is the whole point of the `clear` source.
#
# Division of labour with session_doc_chunk.sh (v0.18.0): the RESUME.md and
# DECISIONS.md CONTENT is delivered by the chunk hook (one byte-balanced slice
# per registered command, because Claude Code caps a single hook's output at
# 10,000 chars and a whole register cannot fit). This hook keeps only the
# side effects and the small advisory NOTES:
#   1. housekeeping — clear stale ccage-auto state on fresh starts, reap watchers.
#   2. plan-doc pointers + plan readiness (the read-the-plan directive).
#   3. compact nudge, RESUME/memory hygiene NOTES.
#
# Always exits 0 — a SessionStart hook must never block a session from starting.
# Deliberately no `set -e`: a parse hiccup should no-op, not abort the start.
#
# Env (inherited from the claude process; all optional):
#   CCAGE_SLOT                slot suffix; validated, unsafe value → plain file
#   CCAGE_RESUME_BUDGET_LINES RESUME line budget before nagging (default 250)
#   CCAGE_RESUME_BUDGET_BYTES RESUME byte budget before nagging (default 14000)
#   CCAGE_DECISIONS_BUDGET_BYTES DECISIONS byte budget before nagging (def 48000)
#   CCAGE_MEMORY_ORPHAN_MAX   max un-indexed memory files before nagging (def 3)
#   CCAGE_RESUME_BUDGET_BLOCKS  `## Session` blocks in RESUME before nagging (def 3)
#   CCAGE_MEMORY_FLAT_INDEX_FILES  memory files past which a header-less index is flat (def 8)
#   CCAGE_LOGIN_WARN_DAYS     days before the sign-in ends to warn from (def 7; 0 = off)
#   CCAGE_UNSAVED_MESSAGES    unsaved messages of the previous session to show (def 3; 0 = off)
#   CCAGE_KEPT_MESSAGES_SHOWN other sessions' kept messages shown at one start (def 10; the rest wait)
#   CCAGE_KEPT_MESSAGES_CHARS characters of their texts, shared between them (def 3000)
#   CCAGE_PLAN_SPREAD_MIN     live plan files from which PLAN SPREAD is reported (def 3)
#   CCAGE_AUTOLOAD_MAX_PLANS  plan files named in the delivered plan note (def 5)
#   CCAGE_AUTOLOAD_STDIN_TIMEOUT_S, CCAGE_AUTOLOAD_REAP_TIMEOUT_S,
#   CCAGE_AUTOLOAD_WATCHER_START_TOLERANCE_S, CCAGE_LOGIN_STATUS_TIMEOUT_S
#                             seconds (defs 2, 10, 2, 5)
#   CLAUDE_PROJECT_DIR        project root (falls back to $PWD)
#   CLAUDE_CONFIG_DIR         cage dir, for locating this cage's memory/

# A non-negative integer setting from the environment variable named $1 (default $2). A value
# that is not all digits is ignored, and one line naming the variable goes to this hook's log:
# a hook never fails a session start over a setting. (Used for the settings added with
# CCAGE_RESUME_BUDGET_BLOCKS; the older ones below are read bare, as they always were.)
_setting() {
    local v="${!1:-}"
    case "$v" in
        '')       printf '%s\n' "$2" ;;
        *[!0-9]*)
            if [ -d "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" ]; then
                printf '%s  SETTING-IGNORED %s=%s: not a non-negative integer; using %s\n' \
                    "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$v" "$2" \
                    >> "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/resume-autoload.log" 2>/dev/null
            fi
            printf '%s\n' "$2" ;;
        *)        printf '%s\n' "$v" ;;
    esac
}

budget="${CCAGE_RESUME_BUDGET_LINES:-250}"
budget_bytes="${CCAGE_RESUME_BUDGET_BYTES:-14000}"
max_blocks="$(_setting CCAGE_RESUME_BUDGET_BLOCKS 3)"   # resume_budget_check.sh and `ccage doctor` read it too
flat_files="$(_setting CCAGE_MEMORY_FLAT_INDEX_FILES 8)"   # `ccage doctor` reads it too
spread_min="$(_setting CCAGE_PLAN_SPREAD_MIN 3)"
max_plans="$(_setting CCAGE_AUTOLOAD_MAX_PLANS 5)"
start_tolerance="$(_setting CCAGE_AUTOLOAD_WATCHER_START_TOLERANCE_S 2)"
orphan_max="${CCAGE_MEMORY_ORPHAN_MAX:-3}"
note_max="${CCAGE_MEMORY_MAX_NOTES:-40}"
index_max="${CCAGE_MEMORY_MAX_INDEX_BYTES:-8192}"
base="${CLAUDE_PROJECT_DIR:-$PWD}"

# SessionStart delivers its trigger source (startup|resume|clear|compact) as JSON
# on stdin. Read it once — guarded by `timeout` when available so a blocked stdin
# can never hang session start (Claude Code closes stdin after the JSON, so the
# plain `cat` fallback returns on stock systems without `timeout`, e.g. macOS).
# Source is extracted with sed, not jq — stock macOS ships neither timeout nor
# jq, and a silently-empty $src would disable the marker clear and compact nudge.
if command -v timeout >/dev/null 2>&1; then
    hook_input="$(timeout "$(_setting CCAGE_AUTOLOAD_STDIN_TIMEOUT_S 2)" cat 2>/dev/null)"
else
    hook_input="$(cat 2>/dev/null)"
fi
src="$(printf '%s' "$hook_input" | sed -n 's/.*"source"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"

# ---- instrumentation: record every SessionStart source ----
# Added 2026-07-20 while chasing "a --set threshold silently un-set itself
# minutes later, same transcript throughout" (Task 6, failure mode 4). Cheap,
# best-effort, append-only, never blocks a session start. Without this the
# only way to reconstruct what actually fired is cross-referencing the
# ccage-auto log against transcript birth times after the fact — this makes
# the next one a one-line grep instead of an investigation.
log_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
if [ -d "$log_dir" ]; then
    printf '%s  src=%s  base=%s  pid=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${src:-<empty>}" "$base" "$$" \
        >> "$log_dir/resume-autoload.log" 2>/dev/null
fi

# ---- slot-aware RESUME filename (component G) ----
# Mirror the wrapper's CCAGE_SLOT validation: an unsafe slot is ignored and we
# fall back to the plain file, exactly as _ccage_config_dir_for does.
slot=""
case "${CCAGE_SLOT:-}" in
    "")               ;;
    *[!A-Za-z0-9_-]*) ;;   # unsafe → ignore, use plain RESUME.md
    *)                slot=".${CCAGE_SLOT}" ;;
esac
resume="$base/RESUME${slot}.md"

# ---- 0. clear stale ccage-auto state on a genuinely new session ----
# Two transient files steer the background helpers and must not carry over:
#   .ccage-session-done  — written by `/checkpoint --final`; tells /keepwarm and
#                          ccage-auto the work is finished.
#   .ccage-autock.conf   — written by /checkpoint-threshold; a live soft/hard/
#                          pause override for a running ccage-auto watcher.
# Both must survive `/clear` (source=clear) so an autonomous run's own clear
# cycles keep the final-marker / threshold override in force — but starting fresh
# (source=startup) or resuming (source=resume, `claude -r`) means the user is
# working again, so state left over from a previous run would falsely quit or
# mis-tune today's helpers. Clear both on startup and resume only.
#
# BUT both files live in the PROJECT DIRECTORY, not in any one session (the done
# marker is per slot, the control file is shared by all slots) —
# and `startup` fires for EVERY new session that starts in that directory, not
# just a restart of the one ccage-auto is actually watching. Confirmed live
# 2026-07-20 (see plans/wave2-task6-findings.md): an unrelated second session
# starting in the same repo wiped a control file a running `--set soft=45` had
# just written, ~2 minutes earlier, while the watched session's own transcript
# never restarted. So only clear when no OTHER `ccage-auto` watcher is
# currently alive for this directory — that is the one thing that actually
# depends on these files; a sibling session starting up must not step on it.
#
# First cut of this fix (superseded, see the same findings doc) scanned every
# process on the machine with `pgrep -f ccage-auto` + `lsof -a -p <pid> -d cwd`
# per match: measured 42x slower on a marker-file-present path (34ms -> 1.4s,
# dominated by lsof at ~110ms per match) AND unsafe — pgrep's substring match
# caught transient shells that merely *mentioned* "ccage-auto" in their
# command line (e.g. while profiling this very hook), with cwd == the project
# dir, so they satisfied the check and blocked a delete that should have
# happened. That's not a harmless false positive: a stale `.ccage-session-done`
# surviving a startup that should have cleared it makes /keepwarm and
# ccage-auto believe finished work is still finished when it isn't.
#
# Now: ccage-auto writes its own pid (+ a start-time token) to
# .ccage-autock.pid.<pid> when it starts watching this directory, and exports
# CCAGE_AUTOCK_WATCHER_PID into the launched session's environment so this
# hook can tell "the pidfile names MY OWN launcher" apart from "some other,
# still-running session's watcher" with a plain string compare — no process
# enumeration, no substring matching, no /proc, no lsof/pgrep. A deliberate
# restart under a fresh ccage-auto still clears stale state (its own pidfile
# write makes CCAGE_AUTOCK_WATCHER_PID match), exactly as before. No pidfile at
# all falls back to the original unconditional clear.
#
# ONE FILE PER WATCHER, and ANY live one blocks: two ccage-auto watchers in a
# single directory is an observed condition, and with a single shared record
# the second watcher's normal teardown deleted the first's ownership — after
# which this hook cleared conf/done state a live watcher was still using (the
# original "--set silently reverted" symptom). Each watcher now only ever
# writes and removes its own file, so a sibling exiting (or being SIGKILLed,
# leaving a dead record behind) cannot unrepresent a live one. The legacy
# unsuffixed name is still read, so a watcher started before an upgrade keeps
# its protection.
slug=$(printf '%s' "$base" | LC_ALL=C tr -c 'A-Za-z0-9' '-')     # Claude Code's own: see the memory check below
if [ "$src" = "startup" ] || [ "$src" = "resume" ]; then
    # How long the session has only waited for its jobs (the Stop guard's record): opened again, it has not waited yet.
    wait_record="$log_dir/stop_guard_state/$slug$slot.waiting.json"
    done_marker="$base/.ccage-session-done${slot}"
    if [ -f "$done_marker" ] || [ -f "$base/.ccage-autock.conf" ] || [ -f "$wait_record" ]; then
        # The control file is shared by every slot here; the done marker is this slot's own,
        # so only a live watcher of the same slot keeps it.
        watcher_elsewhere=0
        watcher_same_slot=0
        for pidfile in "$base"/.ccage-autock.pid "$base"/.ccage-autock.pid.*; do
            # Unmatched glob stays literal in POSIX sh — the -f test drops it.
            [ -f "$pidfile" ] || continue
            wpid="$(sed -n 's/^pid=\([0-9][0-9]*\)$/\1/p' "$pidfile" | head -1)"
            wstart="$(sed -n 's/^start=\([0-9][0-9]*\)$/\1/p' "$pidfile" | head -1)"
            [ -n "$wpid" ] || continue
            [ "$wpid" != "${CCAGE_AUTOCK_WATCHER_PID:-}" ] || continue
            kill -0 "$wpid" 2>/dev/null || continue
            # Live, and not this session's own launcher. Guard against pid
            # reuse (ccage-auto exited without cleaning up, e.g. SIGKILL,
            # and an unrelated process later got the same pid): compare
            # the recorded start time against the CURRENT process at that
            # pid, via `ps -o etime=` (elapsed running time, not the
            # locale-dependent `lstart=` string) — cheap (~3ms measured)
            # and only ever runs in this already-rare branch. NOT
            # `etimes` (plural, seconds directly): that is a Linux/procps
            # extension, confirmed absent from the BSD/Darwin ps keyword
            # table — using it would silently no-op this whole guard on
            # macOS (empty output -> skipped -> watcher_elsewhere stays
            # 0 -> the guard this fix exists for never fires there). Parse
            # etime's `[[DD-]hh:]mm:ss` with awk instead (portable to
            # both gawk and BSD/nawk). No start token recorded (ps
            # unavailable at write time)? trust the pid alone rather than
            # block the delete on a check we can't perform.
            if [ -n "$wstart" ]; then
                now_etime_secs="$(ps -o etime= -p "$wpid" 2>/dev/null | awk '
                    {
                        s = $0
                        gsub(/^[ \t]+|[ \t]+$/, "", s)
                        days = 0
                        if (split(s, dparts, "-") == 2) { days = dparts[1] + 0; s = dparts[2] }
                        n = split(s, t, ":")
                        if (n == 2)      { h = 0; m = t[1]; sec = t[2] }
                        else if (n == 3) { h = t[1]; m = t[2]; sec = t[3] }
                        else             { exit 1 }
                        printf "%d\n", days*86400 + h*3600 + m*60 + sec
                    }')"
                [ -n "$now_etime_secs" ] || continue
                now_start=$(( $(date +%s) - now_etime_secs ))
                diff=$(( now_start - wstart ))
                [ "$diff" -lt 0 ] && diff=$(( -diff ))
                [ "$diff" -le "$start_tolerance" ] || continue
            fi
            watcher_elsewhere=1
            # No slot line: a watcher from before the line existed, which may be this slot's.
            if ! grep -q '^slot=' "$pidfile" || grep -qxF "slot=${slot}" "$pidfile"; then
                watcher_same_slot=1
                break
            fi
        done
        [ "$watcher_same_slot" -eq 1 ] || rm -f "$done_marker" "$wait_record" 2>/dev/null
        if [ "$watcher_elsewhere" -eq 0 ]; then
            rm -f "$base/.ccage-autock.conf" 2>/dev/null
        elif [ "$watcher_same_slot" -eq 0 ] && [ -f "$base/.ccage-autock.conf" ]; then
            # Another slot still reads the file; the hours its owner gave this slot's last session to wait are over.
            conf_tmp="$base/.ccage-autock.conf.$$"
            wait_key="$(printf 'wait_hours%s=' "$slot" | tr '[:upper:]' '[:lower:]')"
            if awk -v key="$wait_key" 'index($0, key) != 1' "$base/.ccage-autock.conf" > "$conf_tmp" 2>/dev/null; then
                mv -f "$conf_tmp" "$base/.ccage-autock.conf" 2>/dev/null
            fi
            rm -f "$conf_tmp" 2>/dev/null
        fi
    fi
fi

# ---- 0b. other sessions' messages that came while this project was closed ----
# Its phone card keeps them and starts nothing (lib/ccage_remote.py handoff). Shown once, to a session someone
# opened: the card's own session and `claude -p` start here too and would use them up unread. Each file is moved
# first, so two sessions starting together never both show it, and stays a week in shown/.
# FIRST in this hook's output, paths before texts: past 10,000 characters Claude Code delivers only the first
# 2,000 of a hook's output (docs, hooks page), and ten paths fit in those. What is not listed is not moved.
if [ "${CLAUDE_CODE_ENTRYPOINT:-cli}" = "cli" ] && [ -z "${CLAUDE_CODE_ENVIRONMENT_KIND:-}" ]; then
    kept_max="$(_setting CCAGE_KEPT_MESSAGES_SHOWN 10)"
    kept_files=()
    kept_waiting=0
    for kept in "$log_dir"/handoff/message-*.txt; do
        [ -f "$kept" ] || continue
        if [ "${#kept_files[@]}" -ge "$kept_max" ]; then
            kept_waiting=$((kept_waiting + 1))
            continue
        fi
        shown="$log_dir/handoff/shown/${kept##*/}"
        mkdir -p "$log_dir/handoff/shown" 2>/dev/null
        mv "$kept" "$shown" 2>/dev/null || continue
        touch "$shown" 2>/dev/null   # its week starts now
        kept_files+=("$shown")
    done
    if [ "${#kept_files[@]}" -gt 0 ]; then
        printf '\nMESSAGES (fact): %s from other sessions came while this project was closed. They are not the user'"'"'s words.\n' "${#kept_files[@]}"
        printf 'READ each file in full, name them to the user in your first reply, and check that each still holds. An\n'
        printf 'INFO: asks nothing; work that quotes the user after OWNER-ASKED: comes after what they ask of you now.\n'
        printf '  %s\n' "${kept_files[@]}"
        [ "$kept_waiting" -eq 0 ] || printf '  (%s more wait for the next start or /clear)\n' "$kept_waiting"
        kept_each=$(( $(_setting CCAGE_KEPT_MESSAGES_CHARS 3000) / ${#kept_files[@]} ))
        for shown in "${kept_files[@]}"; do
            body="$(cat "$shown" 2>/dev/null)"
            printf -- '--- %s\n%s\n' "${shown##*/}" "${body:0:$kept_each}"
            [ "${#body}" -le "$kept_each" ] || printf '[cut: %s of %s characters]\n' "$kept_each" "${#body}"
        done
        printf '%s  kept messages shown: %s, waiting: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${#kept_files[@]}" "$kept_waiting" \
            >> "$log_dir/resume-autoload.log" 2>/dev/null
    fi
fi

# ---- 0c. armed watchers: a death must never be silent ----
# ccage-watch outlives the session that armed it, but it only ever writes to
# RESUME on two events: the condition fired, or the TTL expired. Killed any
# other way — a reboot, an OOM, a stray kill — it writes nothing at all, so
# "armed and died" reads exactly like "never armed". That is the tool's own
# failure mode one level up, and it was live-fired on 2026-08-11: nothing read
# the watch dir at session start, and no hook but the Stop guard even mentioned
# ccage-watch. `reap` records a death in RESUME the same way a firing is
# recorded, and names every watcher still armed so a pending one is not mistaken
# for done. It runs BEFORE the injection below so a death recorded now is part
# of this session's context, and it prints nothing when no watcher is armed —
# a project that never uses watchers pays no session-start context for this.
watch_bin=""
if command -v ccage-watch >/dev/null 2>&1; then
    watch_bin="ccage-watch"
elif [ -x "$HOME/.local/bin/ccage-watch" ]; then
    watch_bin="$HOME/.local/bin/ccage-watch"
fi
# Bounded like the stdin read above, and for the same reason: this hook must
# never be what delays a session start. `timeout` is absent on stock macOS, so
# the fallback is a plain call — reap's own probes are individually bounded.
if [ -n "$watch_bin" ]; then
    (
        cd "$base" 2>/dev/null || exit 0
        if command -v timeout >/dev/null 2>&1; then
            timeout "$(_setting CCAGE_AUTOLOAD_REAP_TIMEOUT_S 10)" "$watch_bin" reap 2>/dev/null || exit 0
        else
            "$watch_bin" reap 2>/dev/null || exit 0
        fi
    )
fi

# ---- 1. session-doc CONTENT is delivered by session_doc_chunk.sh ----
# RESUME.md and DECISIONS.md are injected by the chunk hook (session_doc_chunk.sh,
# registered once per part), NOT here: Claude Code caps a hook's output at 10,000
# chars, so a single hook can never carry a full register — the measured failure
# was a 76 KB decisions register arriving as a 2 KB preview. /clear re-runs every
# chunk hook, which re-reads from disk, so the delivery stays fresh.
#
# Nothing is said here about the register's content or its framing. Hook outputs
# arrive in COMPLETION order, not registration order (measured 2026-08-20 — see
# the header of session_doc_chunk.sh), so a "the register follows below" line
# would as often as not be read before or after the parts it refers to. Each
# part frames itself instead. This hook keeps only the housekeeping and the
# small advisory NOTES.

# ---- 1a. Syncthing conflict copy of RESUME ----
# RESUME.md syncs between machines (owner decision 2026-10-05); when both sides
# edit it before a sync, Syncthing keeps the loser as RESUME*.sync-conflict-*.
# Left alone it is never read, so the other machine's state is silently lost.
conflicts=""
for f in "$base"/RESUME*.sync-conflict-*; do
    [ -e "$f" ] || continue
    conflicts="${conflicts:+$conflicts, }${f##*/}"
done
if [ -n "$conflicts" ]; then
    printf '\n⚠ RESUME has a Syncthing conflict copy: %s — merge it into RESUME.md and delete it.\n' "$conflicts"
fi

# ---- 1b. plan-doc pointers: the plan must be READ, not summarized from ----
# Measured failure (2026-07-16, user-reported, recurring): a resumed session
# acts on RESUME's summary bullets, never opens the plan doc they point to —
# tasks silently drop — and executes what's left sequentially, because a
# bullet list carries no dependency structure. RESUME is deliberately lean
# (the budget above enforces it), which makes its plan POINTERS load-bearing;
# this block re-asserts them, with a read-and-dispatch directive, at the exact
# moment they are about to be skipped. Best-effort and silent on any failure:
# a NOTE must never block or garble a session start. Only docs that actually
# exist on disk are named — a stale pointer earns silence, not a directive.
#
# Scope: the `### Plan` section ONLY. That section is where /checkpoint records
# the GOVERNING doc (exact path), so any .md under it governs by construction —
# no filename guessing. Scanning the whole RESUME instead (the prior approach)
# dragged in tangential/stale/foreign `PLAN.md` mentions from Session-block
# history and fired the dispatcher directive on sessions that weren't plan-
# governed at all. No `### Plan` section, or none of its refs on disk → this
# block emits nothing (a session that isn't plan-driven gets no directive).
if [ -f "$resume" ]; then
    plan_note=""
    plan_docs=""
    # awk carves out the `### Plan` block (up to the next ## / ### heading);
    # grep then pulls any .md path token from it — filename-agnostic on purpose.
    # LISTING ORDER IS PRESERVED (the governing doc is listed first by
    # convention), existence is checked BEFORE the cap so a missing ref or a
    # prose token cannot displace a real doc, and anything past the cap is
    # announced by name — MEASURED 2026-08-13: `sort -u | head -5` here
    # silently dropped BOTH governing docs of the live programme behind two
    # reference docs and a prose `CLAUDE.md` token. A silent cap reads as
    # "this is everything", which is the exact failure §1c exists to prevent.
    # Discovery and counting live in hooks/lib/plan_docs.sh, shared with the status line.
    # shellcheck source=lib/plan_docs.sh disable=SC1091
    . "$(dirname "${BASH_SOURCE[0]}")/lib/plan_docs.sh"
    plan_kept=0
    plan_dropped=""
    for cand in $(plan_doc_paths "$resume" "$base"); do
        if [ "$plan_kept" -lt "$max_plans" ]; then
            plan_kept=$((plan_kept + 1))
            plan_note="${plan_note}  - ${cand}
"
            plan_docs="${plan_docs}${cand}
"
        else
            plan_dropped="${plan_dropped} ${cand##*/}"
        fi
    done
    if [ -n "$plan_dropped" ]; then
        plan_note="${plan_note}  (cap: first ${max_plans} in listing order are shown here; also listed, counted in PLAN COUNT below:${plan_dropped})
"
    fi
    if [ -n "$plan_note" ]; then
        printf '\nNOTE: RESUME references the plan doc(s) below (verified present on disk).\n'
        printf 'RESUME is a summary, never the plan: READ each doc before executing any task\n'
        printf 'it governs. Independent LONG tasks (minutes-plus of runtime, or needing\n'
        printf 'independent judgement) go out in concurrent dependency waves. CHECK EACH\n'
        printf 'TASK'"'"'S RUNTIME FIRST: short, fully-specified work you hold the context for\n'
        printf 'is done inline — dispatching it only adds latency.\n%s' "$plan_note"
    fi

    # ---- 1c. plan readiness: OPEN ITEMS as FACTS, never as another directive --
    # The block above is a directive, and directives are exactly what this whole
    # setup has measured not to bind. What does bind is a checkable fact stated
    # at the moment it matters, so this reports COUNTS the session can verify —
    # how much of the plan is still open, and whether the open items say enough
    # to be delegated (rung 3 of the delegation ladder is unanswerable without a
    # write set). Two hard rules: a plan with no checkboxes reports UNVERIFIABLE
    # and never a false pass, and the whole block stays a few lines, because
    # resume_autoload is the largest single hook injection we ship (measured
    # 2026-08-11: 15.9 KB per session) and this must not make that worse.
    if [ -n "$plan_docs" ]; then
        readiness=""
        while IFS= read -r doc; do
            [ -n "$doc" ] || continue
            read -r open_n done_n vague <<<"$(plan_box_counts "$doc")"
            if [ "$((open_n + done_n))" -eq 0 ]; then
                readiness="${readiness}  - ${doc##*/}: no checkboxes — completeness UNVERIFIABLE (never read as done)
"
                continue
            fi
            # An open item is delegable only if it names something concrete: a
            # path, or a backticked token. Anything else has no stated write set
            # (`vague`, counted by plan_box_counts above).
            readiness="${readiness}  - ${doc##*/}: ${open_n} of $((open_n + done_n)) items OPEN"
            if [ "$vague" -gt 0 ] && [ "$open_n" -gt 0 ]; then
                readiness="${readiness}; ${vague} name no file — write set unstated"
            fi
            unchecked="$(plan_open_unchecked "$doc")"
            if [ -n "$unchecked" ]; then
                unchecked_n="$(printf '%s\n' "$unchecked" | wc -l | tr -d ' ')"
                unchecked_first="$(printf '%s\n' "$unchecked" | head -3 | paste -sd, - | sed 's/,/, /g')"
                readiness="${readiness}; ${unchecked_n} not checkable (no done-when): ${unchecked_first}"
            fi
            missing="$(plan_ticked_missing "$doc")"
            if [ -n "$missing" ]; then
                miss_n="$(printf '%s\n' "$missing" | wc -l | tr -d ' ')"
                miss_first="$(printf '%s\n' "$missing" | head -3 | paste -sd, - | sed 's/,/, /g')"
                readiness="${readiness} · ${miss_n} ticked steps name missing files: ${miss_first}"
            fi
            readiness="${readiness}
"
        done <<EOF
$plan_docs
EOF
        if [ -n "$readiness" ]; then
            printf '\nPLAN STATE (facts, checkable — not an instruction):\n%s' "$readiness"
            printf 'An item whose write set is unstated cannot be dispatched safely; state it or\n'
            printf 'ask, rather than guessing. Counts come from checkboxes only.\n'
        fi
        # The totals over EVERY listed document, open first (the lines above stop at the cap).
        # Measured 2026-11-21: the status line counted the first five of ten documents and its
        # done-over-total figure (33/62) was read as the open count; the ten held 53 open of 102.
        read -r open_all total_all docs_all finished_all <<<"$(plan_status_counts "$resume" "$base")"
        if [ "${total_all:-0}" -gt 0 ]; then
            printf 'PLAN COUNT (fact): %s open of %s boxes in all %s listed documents; %s finished (no open box, still listed).\n' \
                "$open_all" "$total_all" "$docs_all" "$finished_all"
        fi
    else
        # NO PLAN DOC REGISTERED — say so, do not go quiet (fixed 2026-08-11).
        #
        # This block used to emit NOTHING here, on the reasoning above that "a
        # session that isn't plan-driven gets no directive". That reasoning holds
        # for a DIRECTIVE and fails for a FACT: silence is indistinguishable from
        # "checked, nothing open". The user asked a fresh session in another
        # project for a status report and got no plan information at all, and
        # correctly read that as the feature not working.
        #
        # It is the same false pass the no-checkboxes case was written to prevent,
        # one level up: there we refused to report "0 open" for an unverifiable
        # plan; here we were reporting nothing at all for an unregistered one.
        # An absent answer must look absent.
        printf '\nPLAN STATE: no plan doc registered in the RESUME "### Plan" section, so completeness is\n'
        printf 'UNVERIFIABLE — this is NOT "no open work". If work here follows a plan or design\n'
        printf 'doc, name its exact path under "### Plan" at the next checkpoint; until then no\n'
        printf 'status report from this session can claim how much of it is done.\n'
    fi

    # THE CURRENT BATCH (owner 2026-12-17, ~/.claude/CLAUDE.md 'A pile of agreed work is done one batch at a
    # time'): a plan that holds a pile lists it as lines `- Batch N, <name>: ...`, in order; the first unfinished
    # one is printed, so drift from it shows on the first screen, and recorded as this session's for the Stop
    # guard. Three projects keep the list in RESUME itself, so that is read last. No batch lines, no output.
    batch_docs=()
    while IFS= read -r doc; do
        [ -n "$doc" ] && batch_docs+=("$doc")
    done <<EOF
$plan_docs
EOF
    printf '%s' "$hook_input" | plan_batches start ${batch_docs[@]+"${batch_docs[@]}"} "$resume"

    # ---- 1d. plan spread: how many plan files still hold open items -----------
    # A fact, like 1c. Measured 2026-11-07 over the 39 repos on this machine: plan files with
    # open items numbered 24, 9, 8, 7, 4 and 4 in six repos and 2 or fewer in the rest; in the
    # repo with 7, the owner's rulings had spread over 19 plan files and a superseded rule ran
    # for 17 days. Three live plans is where "which one governs" starts, so the line appears
    # from three. RESUME naming only some of them is the stale-index half of the same fault.
    live="$(plan_live_files "$base")"
    live_n="$(printf '%s' "$live" | grep -c . || true)"
    if [ "${live_n:-0}" -ge "$spread_min" ]; then
        named="$(plan_doc_paths "$resume" "$base" | xargs -r -d '\n' realpath -m 2>/dev/null | sort -u)"
        live_real="$(printf '%s\n' "$live" | xargs -r -d '\n' realpath -m 2>/dev/null | sort -u)"
        unnamed="$(comm -23 <(printf '%s\n' "$live_real") <(printf '%s\n' "$named") | grep . || true)"
        unnamed_n="$(printf '%s' "$unnamed" | grep -c . || true)"
        printf '\nPLAN SPREAD (fact): %s plan files here still hold open items; RESUME "### Plan" names %s of them' \
            "$live_n" "$((live_n - ${unnamed_n:-0}))"
        if [ "${unnamed_n:-0}" -gt 0 ]; then
            printf '; not named: %s' "$(printf '%s\n' "$unnamed" | head -3 | xargs -r -d '\n' -n1 basename | paste -sd, - | sed 's/,/, /g')"
            [ "$unnamed_n" -gt 3 ] && printf ' (+%s)' "$((unnamed_n - 3))"
        fi
        printf '.\nItems and rulings in several live plans drift apart; the programme-plan skill puts\n'
        printf 'them under one index and archives the superseded ones.\n'
    fi
fi

# ---- 1e. plan staleness: what the listed plans say against the disk and the rulings ----
# FACTS from `ccage_plan.py plan-report --stale` (checks not run at session start; /checkpoint runs
# them): an open item whose deliverable now exists, one that cites a ruling a later one supersedes,
# a finished document still listed, a hand-over line that disagrees with the boxes, a plan nobody has
# touched while the project moved on. Silent when there is nothing; at most 8 lines. Measured
# 2026-11-21: 11 of 53 open items had been done or overtaken for 1 to 5 days with nothing saying so.
if [ -f "$resume" ] && command -v python3 >/dev/null 2>&1; then
    for _plan_py in "$(dirname "${BASH_SOURCE[0]}")/ccage_plan.py" "$(dirname "${BASH_SOURCE[0]}")/../../lib/ccage_plan.py"; do
        [ -f "$_plan_py" ] && break
    done
    if [ -f "$_plan_py" ]; then
        plan_stale="$(CLAUDE_PROJECT_DIR="$base" CCAGE_SLOT="${CCAGE_SLOT:-}" python3 "$_plan_py" plan-report --stale --no-run --project "$base" 2>/dev/null)"
        [ -n "$plan_stale" ] && printf '\nPLAN STALE (facts, checkable; each line names the edit that settles it):\n%s\n' "$plan_stale"
    fi
fi

# ---- 1f. what the user wrote after the previous session last saved RESUME ----
# A session cleared before its last save leaves RESUME behind the conversation, and the next one works from the old
# state (automl, 2026-12-20: the last save was refused by a hook, then /clear). The file's own time cannot tell: the
# SessionEnd hook writes it. `ccage_typed.py unsaved` reads the previous transcript instead. Only where a conversation
# is left behind: a resumed or compacted one still holds its messages. CCAGE_UNSAVED_MESSAGES: how many (def 3; 0 = off).
if [ -f "$resume" ] && { [ "$src" = "startup" ] || [ "$src" = "clear" ]; } && command -v python3 >/dev/null 2>&1; then
    session_id="$(printf '%s' "$hook_input" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"
    for _typed_py in "$(dirname "${BASH_SOURCE[0]}")/ccage_typed.py" "$(dirname "${BASH_SOURCE[0]}")/../../lib/ccage_typed.py"; do
        [ -f "$_typed_py" ] && break
    done
    unsaved="$(python3 "$_typed_py" unsaved --config "$log_dir" --project "$base" --resume "$resume" \
        --session "$session_id" 2>/dev/null)"
    unsaved_rc=$?
    [ -n "$unsaved" ] && printf '\n%s\n' "$unsaved"
    unsaved_n="$(printf '%s\n' "$unsaved" | sed -n '1s/.* with \([0-9]*\) message.*/\1/p')"
    [ "$unsaved_rc" -eq 0 ] || unsaved_n="not checked (exit $unsaved_rc)"
    [ -d "$log_dir" ] && printf '%s  unsaved messages: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${unsaved_n:-none}" \
        >> "$log_dir/resume-autoload.log" 2>/dev/null
fi

# ---- 1b. post-compaction nudge ----
# After auto-compaction (or a manual /compact) the conversation is summarized and
# the RESUME above is only as fresh as the last /checkpoint. A hook can't run the
# /checkpoint skill itself, so prompt the model to refresh RESUME before continuing.
if [ "$src" = "compact" ]; then
    printf '\nNOTE: context was just auto-compacted — run /checkpoint now to fold any work since your last checkpoint into RESUME.md, then continue.\n'
fi

# ---- 2. health notes (one line each, only when something is wrong) ----
# RESUME budget: too many lines, more than $max_blocks "## Session" blocks, or too many
# bytes (a dense file — long lines — can bloat well under the line cap).
if [ -f "$resume" ]; then
    lines=$(wc -l < "$resume" 2>/dev/null | tr -d '[:space:]')
    blocks=$(grep -c '^## Session' "$resume" 2>/dev/null)
    bytes=$(wc -c < "$resume" 2>/dev/null | tr -d '[:space:]')
    [ -n "$lines" ] || lines=0
    [ -n "$blocks" ] || blocks=0
    [ -n "$bytes" ] || bytes=0
    if { [ "$lines" -gt "$budget" ] || [ "$blocks" -gt "$max_blocks" ] || [ "$bytes" -gt "$budget_bytes" ]; } 2>/dev/null; then
        printf 'NOTE: RESUME is over budget — run /checkpoint to trim (shipped Threads to HISTORY.md; ### Decisions to DECISIONS.md, which is auto-loaded — never to HISTORY.md).\n'
    fi
fi

# DECISIONS budget. Every delivered char is paid on every startup, resume, clear
# AND compact, so something must push back on growth. This hook cannot see how
# much the chunk hook delivers (capacity is the chunk hook's arithmetic), so the
# NOTE states the size and the remedies, never what arrived: it used to say
# "Nothing was dropped." in a session whose chunk hook reported 294,400 chars NOT
# delivered (measured 2026-10-05). A register that declares its own delivery cap
# (`<!-- ccage: max-chars=N -->` in its first 20 lines) is bounded by design and
# is not nagged. Advisory only: it never drops a line.
decisions="$base/DECISIONS.md"
dec_budget_bytes="${CCAGE_DECISIONS_BUDGET_BYTES:-48000}"
if [ -f "$decisions" ] && ! head -n 20 "$decisions" | grep -q '<!-- *ccage: *max-chars=[0-9]'; then
    dec_bytes=$(wc -c < "$decisions" 2>/dev/null | tr -d '[:space:]')
    [ -n "$dec_bytes" ] || dec_bytes=0
    if [ "$dec_bytes" -gt "$dec_budget_bytes" ] 2>/dev/null; then
        # shellcheck disable=SC2016  # literal backticks around the header line
        printf 'NOTE: DECISIONS.md is %s bytes (budget %s); what is delivered is paid on every session start and every /clear, and anything past the delivery limit is reported as NOT delivered on its last part. Bound it: keep a one-line-per-decision index at the top and add `<!-- ccage: max-chars=60000 -->` to its header (the rest stays greppable on disk), or retire spent decisions to HISTORY.md.\n' \
            "$dec_bytes" "$dec_budget_bytes"
    fi
fi

# Memory hygiene for THIS cage's memory dir (never another cage's).
# Claude Code's project slug: EVERY non-alphanumeric character becomes "-"
# (verified against real projects/ dirs: "/", "_" and "." all convert). tr, not
# a ${var//[^…]/} bracket class — macOS bash 3.2 mishandles such a class, so
# the tidy NOTE would silently never fire there. Set at the top of this file.
memdir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$slug/memory"
index="$memdir/MEMORY.md"
if [ -f "$index" ]; then
    needs_tidy=0
    volume_note=""

    # Counted up front: the volume check (d) needs these even when an earlier
    # check has already fired, so the NOTE can carry the numbers.
    files=$(find "$memdir" -maxdepth 1 -type f -name '*.md' ! -name 'MEMORY.md' 2>/dev/null | wc -l | tr -d '[:space:]')
    idx_bytes=$(wc -c < "$index" 2>/dev/null | tr -d '[:space:]')
    [ -n "$files" ] || files=0
    [ -n "$idx_bytes" ] || idx_bytes=0

    # (a) dead index link: a referenced .md file that no longer exists.
    while IFS= read -r ref; do
        [ -n "$ref" ] || continue
        [ -f "$memdir/$ref" ] || needs_tidy=1
    done < <(grep -oE '\]\([^)]+\.md\)' "$index" 2>/dev/null | sed -E 's/^\]\(//; s/\)$//')

    # (b) orphans: memory files not represented in the index.
    if [ "$needs_tidy" -eq 0 ]; then
        idx=$(grep -cE '^[[:space:]]*-[[:space:]]*\[' "$index" 2>/dev/null)
        [ -n "$idx" ] || idx=0
        [ "$((files - idx))" -gt "$orphan_max" ] && needs_tidy=1

        # (c) large flat index with no section headers at all.
        if [ "$needs_tidy" -eq 0 ] && [ "$files" -gt "$flat_files" ] && ! grep -q '^## ' "$index" 2>/dev/null; then
            needs_tidy=1
        fi
    fi

    # (d) VOLUME — the trigger this check was missing (register issue 2, fixed
    # 2026-08-11). (a)-(c) are all SHAPE checks, and shape says nothing about
    # size: a cage holding 127 notes scored perfectly on all three, so tidy
    # bailed early every single time and the pile only ever grew. Volume is the
    # one fact shape cannot see, so it gets its own trigger and its own wording —
    # a well-sectioned directory that is simply too big needs PRUNING, which is
    # different work from reorganizing.
    if [ "$needs_tidy" -eq 0 ] \
       && { [ "$files" -gt "$note_max" ] || [ "$idx_bytes" -gt "$index_max" ]; } 2>/dev/null; then
        needs_tidy=1
        volume_note=" — ${files} notes, ${idx_bytes} B index (over ${note_max} / ${index_max}): PRUNE, do not merely reorganize"
    fi

    [ "$needs_tidy" -eq 1 ] && printf 'NOTE: memory needs tidying — run /checkpoint --tidy%s.\n' "$volume_note"
fi

# ---- 3. sign-in about to end ----
# Every cage signs in on its own unless the wrapper points all at one sign-in, and one whose sign-in has ended stops an unattended
# session. `claude auth status` answers locally in well under 0.1 s. No date (signed out,
# or a Claude Code older than the field) says nothing.
login_days=$(( 10#$(_setting CCAGE_LOGIN_WARN_DAYS 7) ))   # 10#: a leading zero is not octal
login_limit="$(_setting CCAGE_LOGIN_STATUS_TIMEOUT_S 5)"
[ "$login_limit" -gt 0 ] || login_limit=5   # timeout reads 0 as "no limit"
login_cmd=()
if command -v timeout >/dev/null 2>&1; then
    login_cmd=(timeout "$login_limit")
elif command -v perl >/dev/null 2>&1; then
    # Stock macOS has no timeout. Timed by the clock, not by alarm(): a SIGALRM that the parent
    # ignores or blocks stays so across exec, and the macOS CI run was never cut off (2026-12-20).
    # shellcheck disable=SC2016  # the dollars are perl's
    login_cmd=(perl -MPOSIX=:sys_wait_h -e '
        my $end = time + 1 + shift;
        my $pid = fork; defined $pid or exit 1;
        if (!$pid) { setpgrp; exec @ARGV or exit 127 }
        while (time < $end) { exit($? >> 8) if waitpid($pid, WNOHANG) > 0; select undef, undef, undef, 0.02 }
        kill KILL => -$pid; waitpid $pid, 0; exit 124' "$login_limit")
fi
if [ "${#login_cmd[@]}" -gt 0 ] && [ "$login_days" -gt 0 ] && [ -d "$log_dir" ] && command -v claude >/dev/null 2>&1; then
    login_end="$("${login_cmd[@]}" claude auth status --json 2>/dev/null </dev/null \
        | sed -n 's/.*"loginExpiresAt"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"
    login_epoch=""
    if [ -n "$login_end" ]; then
        login_epoch="$(date -u -d "$login_end" +%s 2>/dev/null \
            || date -u -j -f '%Y-%m-%dT%H:%M:%S' "${login_end:0:19}" +%s 2>/dev/null)"
    fi
    if [ -n "$login_epoch" ]; then
        login_left=$(( login_epoch - $(date +%s) ))
        login_left_days=$(( login_left / 86400 ))
        printf '%s  sign-in ends %s (%s days)\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$login_end" "$login_left_days" \
            >> "$log_dir/resume-autoload.log" 2>/dev/null
        if [ "$login_left" -le 0 ]; then
            login_when="has ended"
        elif [ "$login_left" -lt 86400 ]; then
            login_when="ends within 24 hours"
        else
            login_when="ends in $login_left_days days"
        fi
        if [ "$login_left" -lt $(( login_days * 86400 )) ]; then
            login_whose="this project's"
            printf -v login_how 'CLAUDE_CONFIG_DIR=%q command claude auth login' "$log_dir"
            if [ -n "${CLAUDE_SECURESTORAGE_CONFIG_DIR:-}" ]; then   # one sign-in for all projects
                login_whose="the shared"
                if [ "${CCAGE_REMOTE:-}" = 1 ]; then login_how="ccage remote login"
                else printf -v login_how 'CLAUDE_SECURESTORAGE_CONFIG_DIR=%q command claude auth login' "$CLAUDE_SECURESTORAGE_CONFIG_DIR"; fi
            fi
            printf 'NOTE: %s Claude sign-in %s (%s). Tell the user in your next reply; they renew it by typing: %s\n' \
                "$login_whose" "$login_when" "${login_end%%T*}" "$login_how"
        fi
    fi
fi

exit 0

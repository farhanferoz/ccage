#!/usr/bin/env bash
# ccage statusline tee — persist the server-side rate-limit state, then run the
# real statusline.
#
# Claude Code passes rate-limit state (.rate_limits.{five_hour,seven_day}.
# {used_percentage,resets_at}) to every statusline render, and NOWHERE else that
# local code can reach without credential handling. This wrapper is the sensor
# for the ccage-auto weekly-limit floor (CCAGE_AUTOCK_WEEKLY_FLOOR): on each
# render it tees that state into $CLAUDE_CONFIG_DIR/rate-limits-state.json,
# then execs the user's real statusline command with the original stdin.
#
# The seeded statusLine.command becomes:  bash <this-script> '<original command>'
# (see _ccage_seed_statusline_tee in share/claude-isolation.sh).
#
# FAIL-OPEN by design: a missing jq, malformed payload, absent .rate_limits, or
# unwritable state file all skip the tee and still run the real statusline — a
# broken sensor must never break the status bar. The state write is atomic
# (mktemp + mv) so a reader never sees a partial file. Deliberately no `set -e`.

input="$(cat)"

state_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
state="$state_dir/rate-limits-state.json"

# ONE jq parse of the payload: the project directory (for the hold record below),
# then the rate-limit state. Both windows are recorded (the floor only reads
# seven_day; five_hour is kept for a later pacing feature). `ts` is the write
# time — the watcher's 30-min stale guard keys on it, not on file mtime, so a
# copied/restored file can't masquerade as fresh.
dir=""
rl=""
if command -v jq >/dev/null 2>&1; then
    parsed="$(printf '%s' "$input" | jq -r \
        '(.workspace.project_dir // .workspace.current_dir // .cwd // ""),
         (select((.rate_limits.five_hour // .rate_limits.seven_day) != null)
          | {five_hour: .rate_limits.five_hour,
             seven_day: .rate_limits.seven_day,
             ts: (now | floor)} | tojson)' 2>/dev/null)" || parsed=""
    dir="${parsed%%$'\n'*}"
    case "$parsed" in *$'\n'*) rl="${parsed#*$'\n'}" ;; esac
fi
if [ -n "$rl" ] && [ -d "$state_dir" ]; then
    if tmp="$(mktemp "$state.XXXXXX" 2>/dev/null)"; then
        if printf '%s\n' "$rl" > "$tmp" 2>/dev/null; then
            mv -f "$tmp" "$state" 2>/dev/null || rm -f "$tmp" 2>/dev/null
        else
            rm -f "$tmp" 2>/dev/null
        fi
    fi
fi

# A held message, ahead of the real status line. ccage-auto writes
# <project>/.ccage-hold[.<slot>] (JSON, see PromptGate in bin/ccage-auto) while it
# is NOT typing something into this session, and refreshes it every poll. The
# watcher renders the alert text itself, empty until a hold has become stuck
# (CCAGE_AUTOCK_HOLD_ALERT_S) and stamps when the record stops being trusted
# (`expires`), so this script holds no number and no wording: it shows `alert`
# while the record is unexpired and its watcher (`pid`) is alive. Prints nothing
# otherwise, and on any failure. The file test comes before any jq: nearly every
# render has no record.
slot=""
case "${CCAGE_SLOT:-}" in
    ''|*[!A-Za-z0-9_-]*) ;;
    *) slot=".$CCAGE_SLOT" ;;
esac
seg=""
if [ -n "$dir" ] && [ -r "$dir/.ccage-hold$slot" ]; then
    line="$(jq -r 'select(now <= .expires) | "\(.pid)\t\(.alert)"' "$dir/.ccage-hold$slot" 2>/dev/null)" || line=""
    pid="${line%%$'\t'*}"
    case "$pid" in ''|*[!0-9]*|0) pid="" ;; esac   # a positive pid only: kill -0 0 or -1 means a group
    if [ -n "$pid" ] && [ -n "${line#*$'\t'}" ] && kill -0 "$pid" 2>/dev/null; then
        seg="${line#*$'\t'}"
    fi
fi

# Hand the ORIGINAL stdin to the real statusline. The wrapped command arrives
# as a single argument (quoted by the seeder) and ran under a shell before we
# existed, so run it under one again. No argument → tee-only: emit only the
# hold alert, if there is one. With an alert, the real line is read first so an
# empty one leaves no dangling separator (the common no-alert path still execs).
if [ "$#" -gt 0 ] && [ -n "$1" ]; then
    if [ -z "$seg" ]; then
        printf '%s' "$input" | bash -c "$1"
    else
        out="$(printf '%s' "$input" | bash -c "$1")"
        if [ -n "$out" ]; then printf '\033[1;31m%s\033[0m | %s' "$seg" "$out"
        else printf '\033[1;31m%s\033[0m' "$seg"; fi
    fi
elif [ -n "$seg" ]; then
    printf '\033[1;31m%s\033[0m' "$seg"
fi
exit 0

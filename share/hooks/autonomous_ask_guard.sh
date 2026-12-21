#!/usr/bin/env bash
# PreToolUse guard — blocks AskUserQuestion during autonomous runs.
#
# Registered per-run by `ccage-auto`, which generates a small settings file and
# passes it to the launched session via `claude --settings <file>` (verified:
# hooks registered through --settings fire, and PreToolUse exit 2 blocks the
# call with stderr fed back to the model). Nothing is ever seeded into a cage's
# settings.json for this — the registration lives and dies with the run.
#
# Armed by the CCAGE_AUTONOMOUS=1 marker `ccage-auto` exports into the launched
# session, so even if the generated settings file is ever reused outside an
# autonomous run, the guard stays inert and the tool works normally.
#
# Exit codes: 0 = allow the tool call; 2 = block it (stderr becomes model
# guidance). Portable: bash 3.2, no jq/timeout (macOS-safe).

# Drain the hook payload so the harness's stdin write completes cleanly; the
# guard's decision doesn't depend on its content.
cat > /dev/null 2>&1 || true

case "${CCAGE_AUTONOMOUS:-}" in
    1|true|yes)
        cat >&2 <<'MSG'
Autonomous run: this session is running unattended, so AskUserQuestion must
not block it — a blocking question can stall the whole run indefinitely.
If the user appears to be present (recent genuine user turns in this
conversation, not just tool output), ask them in prose instead of using this
tool — a plain question they can read and answer doesn't block anything.
Otherwise, for the truly unattended case:
1. Check the ratified plan/design doc first (grep it by keyword) — it usually
   already decides this question.
2. Otherwise take the reversible default and log the decision + rationale in
   RESUME.md under '### Decisions' for the user to review later.
3. LIST what only the user can decide at the END of the run, each with your
   recommendation, for their return: not put as questions, and after completing
   all work that does not depend on the answers.
Halt mid-run only for irreversible / destructive / outward-facing actions.
MSG
        printf '%s %-14s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "DENY-ask" "autonomous run" \
            >> "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/autonomous_ask_guard.log" 2>/dev/null || true
        exit 2
        ;;
esac
# Logged only on the DENY path here, deliberately: this guard's ALLOW is "not an
# autonomous run", which is the overwhelming majority of invocations and would
# bury the signal. Its inertness is visible another way — the deny is the only
# state worth counting (D14).
exit 0

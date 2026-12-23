#!/usr/bin/env bats
# Tests for bin/ccage-auto — the autonomous context manager.
#
# We don't launch a real Claude session here; we exercise the parts that are
# testable in isolation: occupancy measurement from a transcript JSONL, the
# context-window default + override, and flag parsing. The `--status` mode prints
# all of these and exits without spawning anything, so it is the test surface.
#
# Config-dir resolution falls through to the same _ccage_config_dir_for naming
# used everywhere else, which honours CCAGE_ROOT — so by pinning CCAGE_ROOT to a
# temp dir we get a deterministic transcript location regardless of the host's
# shell init.
bats_require_minimum_version 1.5.0

# ccage-auto resolves the cage dir by asking the user's INTERACTIVE shell first,
# which sources their whole .bashrc — measured 2026-08-20 at 1.36s per call, and
# this suite must unset CLAUDE_CONFIG_DIR (below) to own its own environment, so
# every invocation paid it. The non-interactive resolution reaches the same
# answer here; the interactive probe only adds faithfulness to a .bashrc-level
# override of _ccage_config_dir_for, which no test defines.
export CCAGE_NO_INTERACTIVE_RESOLVE=1
load helpers

AUTO="$BATS_TEST_DIRNAME/../bin/ccage-auto"

setup() {
    command -v python3 >/dev/null 2>&1 || skip "python3 not installed"
    mkdir -p "$BATS_TEST_TMPDIR/repo"
    # Resolve to the PHYSICAL path: ccage-auto derives the transcript slug from
    # os.getcwd() (canonicalised, like real Claude Code), so on macOS — where
    # $TMPDIR is /var -> /private/var — a logical $REPO would slug differently
    # and the watcher would look in the wrong session dir. Match it here.
    REPO="$(cd "$BATS_TEST_TMPDIR/repo" && pwd -P)"
    export CCAGE_ROOT="$BATS_TEST_TMPDIR"     # cage dir -> $CCAGE_ROOT/.claude-repo
    # Unset CLAUDE_CONFIG_DIR: when the suite runs inside a real cage it is set in
    # the environment, and resolve_config_dir's fast path would return it instead
    # of the CCAGE_ROOT-derived dir these tests pin. Tests must own the env.
    # CLAUDE_PROJECT_DIR for the same reason as CLAUDE_CONFIG_DIR: the stop guard
    # anchors every path on it, and a real cage exports it, so leaving it set
    # would point the hook at the developer's own repo instead of $REPO.
    unset CCAGE_SLOT CCAGE_AUTOCK CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR
    # Hermetic even when the suite itself runs inside an autonomous session.
    unset CCAGE_AUTONOMOUS
    # Unset EVERY CCAGE_AUTOCK_* rather than an enumerated list. The hand-listed
    # set went stale when CCAGE_AUTOCK_SOFT arrived: a live ccage-auto exports its
    # own thresholds into the session it launches, so the two default-threshold
    # tests passed in CI and on a clean machine and failed ONLY when the suite was
    # run from inside a real autonomous session — i.e. exactly when a developer
    # runs it. Enumerate nothing; match the prefix. (bash 3.2 safe: no ${!x@}, no
    # process substitution — macOS CI runs stock bash.)
    for _v in $(env | sed -n 's/^\(CCAGE_AUTOCK_[A-Za-z0-9_]*\)=.*/\1/p'); do
        unset "$_v"
    done
    unset _v
    CAGE="$CCAGE_ROOT/.claude-repo"
    SLUG="$(oracle_slug "$REPO")"
    SDIR="$CAGE/projects/$SLUG"
    mkdir -p "$SDIR"
}

# A failed run's own log says what the watcher did; on a CI machine nothing else is left of it.
teardown() {
    if [ -z "${BATS_TEST_COMPLETED:-}" ] && [ -f "${CAGE:-}/ccage-autock.log" ]; then
        echo "--- the watcher's log:"
        cat "$CAGE/ccage-autock.log"
    fi
}

# Write a transcript whose latest assistant turn sums to $1 input-side tokens,
# for model $2 (default claude-opus-4-8).
write_transcript() {
    local total="$1" model="${2:-claude-opus-4-8}"
    local inp=$(( total / 2 )) read=$(( total / 2 )) create=0
    {
        printf '%s\n' '{"type":"user","message":{"content":"hello"}}'
        printf '{"type":"assistant","message":{"model":"%s","usage":{"input_tokens":%d,"cache_read_input_tokens":%d,"cache_creation_input_tokens":%d},"content":[{"type":"text","text":"ok"}]}}\n' \
            "$model" "$inp" "$read" "$create"
    } > "$SDIR/sess.jsonl"
}

status() { ( cd "$REPO" && "$AUTO" --status ); }

@test "measures occupancy as input+cache_read+cache_creation over the 1M default window" {
    write_transcript 350000
    run status
    [ "$status" -eq 0 ]
    [[ "$output" == *"window       : 1000000"* ]]
    [[ "$output" == *"35.0% of window"* ]]
}

@test "--window overrides the context window" {
    write_transcript 350000
    run bash -c "cd '$REPO' && '$AUTO' --window 700000 --status"
    [ "$status" -eq 0 ]
    [[ "$output" == *"window       : 700000"* ]]
    [[ "$output" == *"50.0% of window"* ]]
}

@test "CCAGE_AUTOCK_WINDOW env overrides the window too" {
    write_transcript 100000
    CCAGE_AUTOCK_WINDOW=200000 run status
    [ "$status" -eq 0 ]
    [[ "$output" == *"50.0% of window"* ]]
}

@test "default thresholds are 40%% soft / 60%% hard, re-nudge at 55%%" {
    write_transcript 100000
    run status
    [[ "$output" == *"soft / hard  : 40% / 60%"* ]]
    [[ "$output" == *"re-nudge     : 55%"* ]]
}

@test "CCAGE_NO_INTERACTIVE_RESOLVE still honours an installed cage-dir override" {
    # The earlier form of this test compared the interactive and non-interactive
    # answers and asserted they matched. On a machine where ccage is NOT
    # installed into the shell rc — every CI runner — both paths fall through to
    # the same fallback, so it compared a value to itself and could never fail.
    #
    # What actually needs pinning is the bug the skip introduced: the fallback
    # sourced only claude-isolation.sh, where _ccage_config_dir_override is a
    # stub returning 1, so an installed override was silently ignored and the
    # session was pointed at the WRONG cage — someone else's state. Install a
    # real override and assert the skip path still obeys it.
    write_transcript 100000
    local fake_home="$BATS_TEST_TMPDIR/fakehome"
    mkdir -p "$fake_home/.bashrc.d"
    cat > "$fake_home/.bashrc.d/claude-overrides.sh" <<'EOF'
_ccage_config_dir_override() { printf '%s\n' "/tmp/ccage-override-target"; }
_CCAGE_OVERRIDE_ACTIVE=1
EOF
    local got
    got=$(cd "$REPO" && HOME="$fake_home" CCAGE_NO_INTERACTIVE_RESOLVE=1 \
              "$AUTO" --status 2>/dev/null | sed -n 's/.*config dir *: //p')
    [ "$got" = "/tmp/ccage-override-target" ]

    # And with no override installed it must still resolve the default scheme,
    # not inherit anything from the run above.
    rm -f "$fake_home/.bashrc.d/claude-overrides.sh"
    got=$(cd "$REPO" && HOME="$fake_home" CCAGE_NO_INTERACTIVE_RESOLVE=1 \
              "$AUTO" --status 2>/dev/null | sed -n 's/.*config dir *: //p')
    [ "$got" != "/tmp/ccage-override-target" ]
    [ -n "$got" ]
}

@test "derivation table: soft=40 -> hard=60, renudge=55 (explicit --soft, default hard)" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --soft 40 --status"
    [[ "$output" == *"soft / hard  : 40% / 60%"* ]]
    [[ "$output" == *"re-nudge     : 55%"* ]]
}

@test "derivation table: soft=45 -> hard=65, renudge=60" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --soft 45 --status"
    [[ "$output" == *"soft / hard  : 45% / 65%"* ]]
    [[ "$output" == *"re-nudge     : 60%"* ]]
}

@test "derivation table: soft=85 -> hard capped at 100, renudge=95, warns on the cap" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --soft 85 --status 2>&1"
    [[ "$output" == *"soft / hard  : 85% / 100%"* ]]
    [[ "$output" == *"re-nudge     : 95%"* ]]
    [[ "$output" == *"derived hard backstop hit the 100% cap"* ]]
}

@test "derivation table: explicit --hard 70 with --soft 40 stays 70 (explicit wins)" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --soft 40 --hard 70 --status"
    [[ "$output" == *"soft / hard  : 40% / 70%"* ]]
    [[ "$output" == *"re-nudge     : 65%"* ]]
}

@test "--soft/--hard override the thresholds" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --soft 30 --hard 50 --status"
    [[ "$output" == *"soft / hard  : 30% / 50%"* ]]
}

@test "enabled by default; --no-autock disables" {
    write_transcript 100000
    run status
    [[ "$output" == *"enabled      : True"* ]]
    run bash -c "cd '$REPO' && '$AUTO' --no-autock --status"
    [[ "$output" == *"enabled      : False"* ]]
}

@test "CCAGE_AUTOCK=0 disables the watcher" {
    write_transcript 100000
    CCAGE_AUTOCK=0 run status
    [[ "$output" == *"enabled      : False"* ]]
}

@test "reports a missing transcript without error" {
    rm -f "$SDIR"/*.jsonl
    run status
    [ "$status" -eq 0 ]
    [[ "$output" == *"transcript   : none found"* ]]
}

@test "per-model window map (CCAGE_AUTOCK_WINDOWS) resolves by model-id substring" {
    write_transcript 350000 claude-opus-4-8
    CCAGE_AUTOCK_WINDOWS="opus=500000,haiku=200000" run status
    [ "$status" -eq 0 ]
    [[ "$output" == *"window       : 500000"* ]]
    [[ "$output" == *"70.0% of window"* ]]
}

@test "--window-map sets per-model windows from the CLI" {
    write_transcript 350000 claude-opus-4-8
    run bash -c "cd '$REPO' && '$AUTO' --window-map 'opus=700000' --status"
    [[ "$output" == *"window       : 700000"* ]]
    [[ "$output" == *"50.0% of window"* ]]
}

@test "haiku is auto-detected as a 200K built-in family" {
    write_transcript 100000 claude-haiku-4-5
    run status
    [[ "$output" == *"window       : 200000"* ]]
    [[ "$output" == *"50.0% of window"* ]]
}

@test "an explicit [1m] marker in the model id resolves to 1M" {
    write_transcript 100000 "claude-haiku-4-5[1m]"
    run status
    [[ "$output" == *"window       : 1000000"* ]]
    [[ "$output" == *"10.0% of window"* ]]
}

@test "--window force beats the per-model map" {
    write_transcript 100000 claude-opus-4-8
    CCAGE_AUTOCK_WINDOWS="opus=500000" run bash -c "cd '$REPO' && '$AUTO' --window 200000 --status"
    [[ "$output" == *"window       : 200000"* ]]
}

@test "nonsensical thresholds are clamped (soft >= hard raises hard)" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --soft 60 --hard 40 --status 2>&1"
    [[ "$output" == *"soft (60%) >= hard (40%); raising hard to 70%"* ]]
    [[ "$output" == *"soft / hard  : 60% / 70%"* ]]
}

@test "out-of-range thresholds fall back to defaults" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --soft 0 --hard 150 --status 2>&1"
    [[ "$output" == *"soft=0 out of range (0,100); using 40"* ]]
    [[ "$output" == *"hard=150 out of range (0,100]; deriving from soft instead"* ]]
    [[ "$output" == *"soft / hard  : 40% / 60%"* ]]
}

@test "picks the newest transcript when /clear has rotated the file" {
    write_transcript 900000                       # old, near-full session
    sleep 1
    # newer file = freshly-cleared session, small occupancy
    printf '{"type":"assistant","message":{"model":"claude-opus-4-8","usage":{"input_tokens":5000,"cache_read_input_tokens":5000,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"ok"}]}}\n' \
        > "$SDIR/sess2.jsonl"
    run status
    [[ "$output" == *"1.0% of window"* ]]
}

@test "active_jsonl: since filters out a transcript that predates session start (unit)" {
    run python3 - "$AUTO" "$SDIR" <<'PY'
import importlib.util, importlib.machinery, os, sys
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
sdir = sys.argv[2]

stale = os.path.join(sdir, "stale.jsonl")
open(stale, "w").write("old\n")
os.utime(stale, (100, 100))

# Without `since` the stale file (the only one) is still "newest" and wins —
# the pre-fix behavior, kept for the --status caller that has no session
# start time to filter against.
assert m.active_jsonl(sdir) == stale

# A previous session's leftover transcript must never look like the current
# session's, even though it is the newest file on disk until this session
# writes its own.
assert m.active_jsonl(sdir, since=200) is None, "stale transcript must be excluded"

fresh = os.path.join(sdir, "fresh.jsonl")
open(fresh, "w").write("new\n")
os.utime(fresh, (300, 300))
assert m.active_jsonl(sdir, since=200) == fresh
assert m.active_jsonl(sdir) == fresh   # still picks the newest by mtime overall
print("UNIT_OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *UNIT_OK* ]]
}

# --- End-to-end driving tests ----------------------------------------------
#
# These two exercise the watcher's DRIVE path (not just measurement) through the
# real pty proxy. CCAGE_AUTOCK_EXEC swaps the cage `claude` for a fake that grows
# a transcript past the thresholds and records every byte the watcher injects, so
# we can assert on the actual keystrokes without a real model. They cover the two
# previously stub-only paths: the hard-threshold Escape-interrupt, and a session
# self-triggering off its own occupancy through checkpoint -> /clear -> resume.

# Write a fake `claude` to $1 (a python3 script). Reads bytes the watcher types on
# stdin into $FAKE_CAPTURE; grows $FAKE_SDIR/sess.jsonl past the soft/hard line.
#   FAKE_MODE=hard    : never checkpoints -> watcher must Escape-interrupt.
#   FAKE_MODE=confirm : on the nudge, echoes the sentinel + touches RESUME.md so
#                       the watcher confirms, clears, and types the resume nudge.
make_fake_claude() {
    cat > "$1" <<'PY'
import json, os, select, sys, time

sdir = os.environ["FAKE_SDIR"]
mode = os.environ.get("FAKE_MODE", "hard")
sentinel = os.environ.get("FAKE_SENTINEL", "CHECKPOINTED")
tokens0 = int(os.environ.get("FAKE_TOKENS", "300000"))   # opening occupancy
exit_on = os.environ.get("FAKE_EXIT_ON", "").encode()    # break when this is seen
# ...on the Nth occurrence, not merely the first. Some assertions are about a
# REPEAT -- "poked twice", "the job id reached the second poke" -- where the
# first occurrence is mid-scenario and stopping there cuts off the very thing
# under test. Default 1 keeps every existing caller's meaning unchanged.
exit_on_n = int(os.environ.get("FAKE_EXIT_ON_N", "1"))
jsonl = os.path.join(sdir, "sess.jsonl")
# The watcher's own log, and the generic EARLY EXIT built on it.
#
# Without this a stub sits out its whole FAKE_DEADLINE even though the thing the
# test asserts happened seconds earlier: measured, the suite was 6m40s wall
# against 1m41s CPU, five of those six minutes spent asleep on these timers.
# FAKE_EXIT_ON_LOG names the log line the test is waiting for, so the run ends
# when the ASSERTED CONDITION is true rather than when a timer lapses. The
# deadline stays as the backstop for the case where the line never comes -- so a
# genuine failure still fails, it just fails after the timer as it always did.
logpath = os.path.join(os.path.dirname(os.path.dirname(sdir)), "ccage-autock.log")
exit_on_log = os.environ.get("FAKE_EXIT_ON_LOG", "")
exit_on_log_matched = False

def log_has(needle):
    try:
        with open(logpath) as fh:
            return needle in fh.read()
    except OSError:
        return False

def append_turn(tokens, text="working", stop_reason=None, timestamp=None):
    half = tokens // 2
    obj = {"type": "assistant", "message": {
        "model": "claude-opus-4-8",
        "usage": {"input_tokens": half,
                  "cache_read_input_tokens": tokens - half,
                  "cache_creation_input_tokens": 0},
        "content": [{"type": "text", "text": text}]}}
    if stop_reason:
        obj["message"]["stop_reason"], obj["timestamp"] = stop_reason, timestamp
    # FAKE_CACHE_TIER=1h|5m: record the prompt-cache tier the way a real
    # transcript does, which is what the keep-warm ping reads to decide whether a
    # ping can help at all. Unset keeps every other test's rows exactly as before.
    tier = os.environ.get("FAKE_CACHE_TIER")
    if tier:
        obj["message"]["usage"]["cache_creation"] = {
            "ephemeral_1h_input_tokens": 5000 if tier == "1h" else 0,
            "ephemeral_5m_input_tokens": 5000 if tier == "5m" else 0}
    with open(jsonl, "a") as f:
        f.write(json.dumps(obj) + "\n")

def write_cleared_transcript():
    """Rotate: drop a NEW, low-occupancy transcript beside the old one.

    That rotation is exactly what the watcher's _is_cleared() looks for, so
    every mode that simulates a /clear taking effect needs it. Three modes did,
    and each had its own copy of this block with the token arithmetic spelled
    differently -- one copy diverging silently was a matter of time, and no
    assertion would have caught it."""
    fresh = os.path.join(sdir, "sess_cleared_%d.jsonl" % int(time.time() * 1000))
    tokens = 10000
    half = tokens // 2
    obj = {"type": "assistant", "message": {
        "model": "claude-opus-4-8",
        "usage": {"input_tokens": half, "cache_read_input_tokens": tokens - half,
                  "cache_creation_input_tokens": 0},
        "content": [{"type": "text", "text": "cleared"}]}}
    with open(fresh, "w") as f:
        f.write(json.dumps(obj) + "\n")

# Open at the configured occupancy (default: above the soft+hard line so the
# watcher engages on poll #1; a low value keeps it idle for kickoff-only tests).
append_turn(tokens0)

# FAKE_PRINT_READY=1: render the TUI ready-marker so the watcher's tui_ready gate
# opens, as a real TUI does. Without it nothing is typed unprompted.
if os.environ.get("FAKE_PRINT_READY"):
    sys.stdout.write("❯ ")
    sys.stdout.flush()

cap = open(os.environ["FAKE_CAPTURE"], "ab", buffering=0)
# Record the autonomous marker the proxy exports, so tests can assert the
# launched child actually inherits it (not just that the parent set it).
cap.write(("ENV_CCAGE_AUTONOMOUS=%s\nLAUNCH_DIR_IS_CWD=%s\n"
           % (os.environ.get("CCAGE_AUTONOMOUS", "unset"),
              os.path.samefile(os.environ.get("CCAGE_LAUNCH_DIR", "/"), "."))).encode())
buf = b""
confirmed = False
cleared = False
busy_until = 0.0      # done_busy: keep the turn producing output until this time
clear_seen_at = 0.0   # clear_queued: when /clear was typed (rotation comes later)
busy_logged = silent = False
# A run that ends on its asserted condition has the deadline only as a backstop, so it gets
# room for a loaded machine: a passing run is no longer for it, a tight one failed at load 59.
BACKSTOP_S = 90.0
deadline_s = float(os.environ.get("FAKE_DEADLINE", "30"))
deadline = time.time() + (max(deadline_s, BACKSTOP_S) if exit_on or exit_on_log else deadline_s)
while time.time() < deadline:
    r, _, _ = select.select([0], [], [], 0.5)
    if 0 in r:
        try:
            d = os.read(0, 65536)
        except OSError:
            break
        if not d:
            break
        cap.write(d)
        buf += d
    if exit_on and buf.count(exit_on) >= exit_on_n:   # generic exit hook
        time.sleep(0.3)
        break
    if exit_on_log and log_has(exit_on_log):
        # Settle before leaving: the watcher may still be mid-way through the
        # burst that line belongs to, and a test that also asserts the NEXT line
        # would go flaky if the stub vanished between the two.
        exit_on_log_matched = True
        time.sleep(0.6)
        # ...and READ that burst. Without this, keystrokes typed just after
        # their own log line (a keep-warm ping is logged, then typed) arrived
        # during the sleep and were never captured: the assertion passed or
        # failed on scheduling luck.
        while select.select([0], [], [], 0)[0]:
            try:
                d = os.read(0, 65536)
            except OSError:
                break
            if not d:
                break
            cap.write(d)
            buf += d
        break
    # A session that refuses to close on /exit, so the signal fallback is what
    # ends the run. FAKE_IGNORE_EXIT is how the SIGHUP path gets exercised.
    if b"/exit" in buf and not os.environ.get("FAKE_IGNORE_EXIT"):
        time.sleep(0.3)
        break
    # FAKE_LOSE_ENTER: the Enter behind /clear does nothing; the space and Enter that follow submit it.
    # (This stub's terminal hands an Enter on as a newline.)
    if (b"/clear\n \n" if os.environ.get("FAKE_LOSE_ENTER") else b"/clear") in buf and not cleared and mode not in (
            "clear_queued", "clear_never", "done_mid_clear", "pause_mid_clear"):
        cleared = True
        write_cleared_transcript()
    if mode == "hard":
        if b"\x1b" in buf:           # watcher Escape-interrupted at the hard line
            time.sleep(0.3)
            break
    elif mode == "confirm":
        if not confirmed and len(buf) > 20:
            # Play the model: echo the sentinel into the transcript and refresh
            # RESUME.md so the watcher's on-disk confirmation passes.
            append_turn(300000, text=sentinel + " done")
            with open(os.path.join(os.getcwd(), "RESUME.md"), "a") as f:
                f.write("checkpoint\n")
            confirmed = True
        if b"Resume the task" in buf:  # watcher cleared and typed the resume nudge
            break
    elif mode == "clear_queued":
        # THE OBSERVED INCIDENT. The session is busy, so /clear is QUEUED: the
        # rotation does not happen when it is typed, but QUEUE_DELAY seconds
        # later. Anything the watcher types before that lands in the OLD session
        # and is destroyed by the clear when it finally runs, so the watcher must
        # type NOTHING between /clear and the rotation.
        if not confirmed and len(buf) > 20:
            append_turn(300000, text=sentinel + " done")
            with open(os.path.join(os.getcwd(), "RESUME.md"), "a") as f:
                f.write("checkpoint\n")
            confirmed = True
        if b"/clear" in buf and not cleared and clear_seen_at == 0.0:
            clear_seen_at = time.time()
        if clear_seen_at and not cleared and \
           time.time() - clear_seen_at >= float(os.environ.get("QUEUE_DELAY", "6")):
            cleared = True
            # Record what the watcher typed while the clear was still queued --
            # the test asserts this is empty.
            cap.write(b"QUEUE_WINDOW_END\n")
            write_cleared_transcript()
        if b"Resume the task" in buf:
            break
    elif mode == "clear_never":
        # /clear is confirmed by transcript ROTATION; this mode never rotates, so
        # the clear never demonstrably ran. The watcher must NOT type the resume
        # prompt: it would land in the un-cleared session and be wiped when a
        # queued clear finally fires.
        if not confirmed and len(buf) > 20:
            append_turn(300000, text=sentinel + " done")
            with open(os.path.join(os.getcwd(), "RESUME.md"), "a") as f:
                f.write("checkpoint\n")
            confirmed = True
    elif mode == "pause_mid_clear":
        # THE THIRD DOOR. `/checkpoint-threshold pause` lands between /clear and
        # the rotation. Pause means "start no new nudges or clears", not
        # "abandon one already in flight" -- but the pause check used to sit
        # ABOVE the CLEARING branch, so the resume prompt was withheld for as
        # long as the pause lasted, leaving a wiped session holding no
        # instruction. Same stranding as the done-marker case, different entry.
        if not confirmed and len(buf) > 20:
            append_turn(300000, text=sentinel + " done")
            with open(os.path.join(os.getcwd(), "RESUME.md"), "a") as f:
                f.write("checkpoint\n")
            confirmed = True
        if b"/clear" in buf and clear_seen_at == 0.0:
            clear_seen_at = time.time()
            with open(os.path.join(os.getcwd(), ".ccage-autock.conf"), "w") as f:
                f.write("paused=1\n")
        # Rotate only after the pause has had polls to be seen, so the watcher
        # is genuinely paused WHILE in CLEARING -- the exact window.
        if clear_seen_at and not cleared and time.time() - clear_seen_at >= 3:
            cleared = True
            write_cleared_transcript()
        if b"Resume the task" in buf:
            deadline = min(deadline, time.time() + 2)
    elif mode == "done_mid_clear":
        # The completion marker lands WHILE a clear is in flight, written by the
        # model's own `/checkpoint --final`. This is an ORDINARY occupancy cycle,
        # so sup_driving is False and the watcher's stand-down-without-clearing
        # path cannot apply -- only the done-marker block's CLEARING handling
        # can. Under --no-exit-on-done the claude session keeps running, so the
        # resume prompt MUST still be typed; abandoning the cycle is what leaves
        # a wiped session with no instruction.
        if not confirmed and len(buf) > 20:
            append_turn(300000, text=sentinel + " done")
            with open(os.path.join(os.getcwd(), "RESUME.md"), "a") as f:
                f.write("checkpoint\n")
            confirmed = True
        if b"/clear" in buf and clear_seen_at == 0.0:
            clear_seen_at = time.time()
            with open(os.path.join(os.getcwd(), ".ccage-session-done"), "w") as f:
                f.write("done\n")
        # Rotate only AFTER the marker has had polls to be seen, so the watcher
        # genuinely sits in CLEARING with the marker present -- the exact window
        # the old code fell through and dropped.
        if clear_seen_at and not cleared and time.time() - clear_seen_at >= 3:
            cleared = True
            write_cleared_transcript()
        if b"Resume the task" in buf:
            deadline = min(deadline, time.time() + 3)   # let the stand-down log land
    elif mode == "done":
        # Play the model running `/checkpoint --final`: drop the completion
        # marker after the first injected byte (the soft nudge), so it is newer
        # than the watcher's start time. Then give the watcher a couple of polls
        # to notice and stand down, and exit.
        if not confirmed and len(buf) > 0:
            with open(os.path.join(os.getcwd(), ".ccage-session-done"), "w") as f:
                f.write("done\n")
            confirmed = True
            # Long enough for the done-close grace (the watcher waits for the
            # transcript to go quiet before typing /exit, so it never cuts off
            # the turn that wrote the marker) plus _clean_input's ESC gap. The
            # SIGHUP test raises it so the stub cannot self-exit first and mask
            # the signal that actually ended the run.
            deadline = time.time() + float(os.environ.get("FAKE_DONE_LINGER", "12"))
    elif mode == "done_busy":
        # The marker is written PART-WAY through a turn that goes on producing
        # output — the `/checkpoint --final --tidy` shape, where the tidy pass
        # runs after the marker. The watcher must not ESC-interrupt it, so it
        # waits for the transcript to stop growing before typing /exit.
        if not confirmed and len(buf) > 0:
            with open(os.path.join(os.getcwd(), ".ccage-session-done"), "w") as f:
                f.write("done\n")
            confirmed = True
            busy_until = time.time() + 8
        if confirmed and time.time() < busy_until - 5:
            append_turn(300000, text="still tidying")
        elif confirmed and time.time() < busy_until:
            # Then a command that prints nothing for longer than the grace (2 s): six sessions
            # were closed during one on 2026-12-22, the checkpoint's independent check.
            if not silent:
                append_turn(300000, text="checking", stop_reason="tool_use")
                silent = True
        elif confirmed and not busy_logged:
            append_turn(300000, text="the closing reply", stop_reason="end_turn")
            # Stamp the capture so the test can prove /exit came AFTER the turn
            # finished, not during it.
            cap.write(b"MARKER_DONE\n")
            busy_logged = True
            deadline = time.time() + 20
    elif mode == "confirm_then_raise":
        # Play the incident: the model checkpoints (sentinel + RESUME), and a
        # live `--set soft=N` raises the threshold above the session's current
        # occupancy. Both must land inside ONE poll interval so the watcher
        # sees them together -- written back to back with no sleep between,
        # against a 1s poll, so the tick cannot fall in the gap. (Pausing to
        # stage them is not an option: un-pausing deliberately re-arms from
        # NORMAL, which destroys the very state under test.)
        if not confirmed and len(buf) > 20:
            append_turn(300000, text=sentinel + " done")
            with open(os.path.join(os.getcwd(), "RESUME.md"), "a") as f:
                f.write("checkpoint\n")
            with open(os.path.join(os.getcwd(), ".ccage-autock.conf"), "w") as f:
                f.write("soft=50\n")             # 50% > the fixture's 30% occupancy
            confirmed = True
        if b"Resume the task" in buf:
            break
    elif mode == "manual_clear":
        # Play a user-driven /clear (not the watcher's own): a fresh,
        # low-occupancy transcript appears under a new name, never through the
        # watcher's checkpoint/clear flow. Never emit the sentinel or touch
        # RESUME.md, so the only way the watcher can react correctly is to
        # notice pct fell below soft and cancel back to NORMAL on its own.
        if not confirmed and len(buf) > 20:
            tokens = 20000   # well under a 10% soft line on the 1M default window
            half = tokens // 2
            obj = {"type": "assistant", "message": {
                "model": "claude-opus-4-8",
                "usage": {"input_tokens": half, "cache_read_input_tokens": half,
                          "cache_creation_input_tokens": 0},
                "content": [{"type": "text", "text": "fresh"}]}}
            with open(os.path.join(sdir, "sess2.jsonl"), "w") as f:
                f.write(json.dumps(obj) + "\n")
            confirmed = True
        logpath = os.path.join(os.path.dirname(os.path.dirname(sdir)), "ccage-autock.log")
        if confirmed and os.path.exists(logpath) and "cancelling nudge cycle" in open(logpath).read():
            time.sleep(0.3)
            break
    elif mode == "idle":
        # Capture only. The opening turn above is the only write this mode ever
        # makes, so last_growth stops advancing -- which IS the supervisor's
        # idle signal. Every other mode keeps writing turns and can never idle.
        # An unknown mode already falls through to exactly this behaviour; the
        # branch is explicit so a later catch-all cannot silently break it.
        pass
    elif mode == "own_checkpoint":
        # The session checkpoints at the end of a batch, unasked and at low occupancy.
        if not confirmed:
            with open(os.path.join(os.getcwd(), "RESUME.md"), "a") as f:
                f.write("checkpoint\n")
            append_turn(tokens0, text="RESUME updated.\n\n" + sentinel, stop_reason="end_turn",
                        timestamp=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 1)))
            confirmed = True
        if b"Resume the task" in buf:
            break
    elif mode == "idle_then_confirm":
        # Idle (like "idle") until the SUPERVISOR's escalation nudge lands --
        # it carries the same "auto-checkpoint" marker as any other nudge,
        # since it is armed with kind=SOFT -- then play the model exactly like
        # "confirm" mode does. Proves the checkpoint/clear/resume rung reaches
        # a real /clear once genuinely confirmed, rather than being cancelled
        # by the below-soft branch before the model ever got a chance to act.
        if not confirmed and b"auto-checkpoint" in buf:
            append_turn(300000, text=sentinel + " done")
            with open(os.path.join(os.getcwd(), "RESUME.md"), "a") as f:
                f.write("checkpoint\n")
            confirmed = True
        if b"Resume the task" in buf:
            break
    elif mode == "idle_then_work":
        # Idle until the circuit has ACTUALLY opened (read from the watcher's
        # own log -- not a fixed sleep, to avoid a race), then grow the
        # transcript with a REAL tool_use block. A bare append_turn() would not
        # do: _worked_since inspects content blocks structurally for
        # {"type": "tool_use"}, which append_turn() never emits. Proves the
        # supervisor's episode-reset fires on genuine work and a fresh poke
        # follows, even after the circuit opened.
        if not confirmed and log_has("circuit open"):
            obj = {"type": "assistant", "message": {
                "model": "claude-opus-4-8",
                "usage": {"input_tokens": 100, "cache_read_input_tokens": 100,
                          "cache_creation_input_tokens": 0},
                "content": [{"type": "tool_use", "id": "t1", "name": "Bash",
                            "input": {"command": "echo hi"}}]},
                "timestamp": "2099-01-01T00:00:00Z"}
            # Its result too: a call without one is a prompt or a running tool, never poked.
            done = {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1"}]}}
            with open(jsonl, "a") as f:
                f.write(json.dumps(obj) + "\n" + json.dumps(done) + "\n")
            confirmed = True

# DRIFT ALARM. FAKE_EXIT_ON_LOG names a log line the watcher is expected to
# write; if that wording changes the needle silently stops matching and the test
# quietly goes back to sleeping out its whole FAKE_DEADLINE. Nothing would ever
# fail -- the suite just gets slower, forever, and nobody notices until it is
# egregious. So say so, loudly, and let drive() turn it into a red test.
# Only when the DEADLINE is what ended the run: any other break means the
# scenario finished on its own terms and the needle simply was not the exit.
if exit_on_log and not exit_on_log_matched and time.time() >= deadline:
    cap.write(b"EXIT_ON_LOG_NEVER_MATCHED:" + exit_on_log.encode() + b"\n")
sys.exit(0)
PY
}

cap_has() {  # cap_has <python-bytes-literal> -> 0 if present in $CAP
    python3 -c "import sys; sys.exit(0 if $1 in open('$CAP','rb').read() else 1)"
}

# Drive the full proxy with a fake claude. $1 = FAKE_MODE, $2 = ccage-auto flags.
drive() {
    STUB="$BATS_TEST_TMPDIR/fakeclaude.py"
    CAP="$BATS_TEST_TMPDIR/capture.bin"
    make_fake_claude "$STUB"
    : > "$CAP"
    run bash -c "cd '$REPO' && \
        CCAGE_AUTOCK_NO_BYPASS_ACCEPT=1 \
        CCAGE_AUTOCK_EXEC='python3 \"$STUB\"' \
        FAKE_SDIR='$SDIR' FAKE_CAPTURE='$CAP' FAKE_MODE='$1' \
        '$AUTO' $2 <\"\${DRIVE_STDIN_FILE:-/dev/null}\""
    # One shared place to catch a FAKE_EXIT_ON_LOG needle that no longer matches
    # the watcher's wording. Without this the only symptom is a slower suite,
    # which is invisible until it is egregious -- and a CI wall-clock ceiling
    # cannot serve instead, because runner variance would have to be absorbed by
    # a bound too loose to catch anything.
    if grep -qa 'EXIT_ON_LOG_NEVER_MATCHED' "$CAP" 2>/dev/null; then
        echo "FAKE_EXIT_ON_LOG never matched, so this test silently waited out" \
             "its whole FAKE_DEADLINE. Either the watcher's log wording drifted," \
             "the needle names a NEGATED assertion (it can never match — this is" \
             "how the first one was caught), or the line lands after the" \
             "deadline. Fix the needle or drop it:" >&2
        grep -ao 'EXIT_ON_LOG_NEVER_MATCHED:.*' "$CAP" >&2
        return 1
    fi
}

@test "a checkpoint the session made by itself is cleared and resumed, no nudge needed" {
    export FAKE_TOKENS=50000 FAKE_DEADLINE=20 CCAGE_AUTOCK_OWN_CHECKPOINT_QUIET_S=1
    drive own_checkpoint "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_OWN_CHECKPOINT_QUIET_S
    [ "$status" -eq 0 ]
    cap_has "b'/clear'"
    cap_has "b'Resume the task from RESUME.md'"
    run -1 cap_has "b'auto-checkpoint'"
    grep -q "the session checkpointed by itself at" "$CAGE/ccage-autock.log"
}

@test "a /clear whose Enter was lost gets it again, and the session is resumed" {
    export FAKE_TOKENS=50000 FAKE_DEADLINE=20 FAKE_LOSE_ENTER=1 \
        CCAGE_AUTOCK_OWN_CHECKPOINT_QUIET_S=1 CCAGE_AUTOCK_ENTER_AGAIN_S=2
    drive own_checkpoint "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE FAKE_LOSE_ENTER CCAGE_AUTOCK_OWN_CHECKPOINT_QUIET_S CCAGE_AUTOCK_ENTER_AGAIN_S
    [ "$status" -eq 0 ]
    grep -q "Enter again (1/3): /clear" "$CAGE/ccage-autock.log"
    cap_has "b'Resume the task from RESUME.md'"
}

@test "hard threshold Escape-interrupts a session that won't checkpoint" {
    drive hard "--soft 10 --hard 20 --poll 1"
    [ "$status" -eq 0 ]
    cap_has "b'\x1b'"                              # ESC was injected
    cap_has "b'auto-checkpoint'"                   # nudged first
    grep -q "HARD threshold" "$CAGE/ccage-autock.log"
}

@test "re-nudge is occupancy-anchored (hard - 5), fires without an Escape interrupt" {
    # soft=10, hard=30 -> re-nudge=25. Pin occupancy at 28% (above soft and the
    # re-nudge line, below hard) so the soft nudge fires, then the SAME
    # occupancy crosses the re-nudge line on the next poll. Never reaches hard,
    # so this isolates the occupancy trigger from the hard escalation (which
    # would type a different message and Escape-interrupt).
    export FAKE_TOKENS=280000 FAKE_DEADLINE=6
    drive hard "--soft 10 --hard 30 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE
    [ "$status" -eq 0 ]
    grep -q "reached the re-nudge line (25%)" "$CAGE/ccage-autock.log"
    ! grep -q "HARD threshold" "$CAGE/ccage-autock.log" || false   # never escalated -- occupancy stayed under hard
    ! cap_has "b'\x1b'" || false                                    # re-nudge never interrupts
}

@test "NUDGED state cancels rather than re-nudges when occupancy drops below soft mid-cycle" {
    # A manual /clear rotates the transcript to a fresh, low-occupancy file
    # while the watcher is mid-nudge (soft crossed, not yet confirmed). It must
    # stand down to NORMAL instead of re-nudging or hard-escalating off the
    # stale high pct.
    drive manual_clear "--soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    cap_has "b'auto-checkpoint'"                          # nudged once, at the old high pct
    grep -q "cancelling nudge cycle; back to NORMAL" "$CAGE/ccage-autock.log"
    ! cap_has "b'/clear'" || false                                 # never auto-cleared
    ! grep -q "HARD threshold" "$CAGE/ccage-autock.log" || false   # never hard-escalated
}

@test "silent-stall watchdog re-nudges a quiet NUDGED session, then logs instead of nagging" {
    # A research project, 2026-07-22 incident class: the model checkpoints (or just goes
    # quiet) after the soft nudge WITHOUT printing the sentinel, and occupancy
    # sits below the re-nudge line — so no occupancy branch can ever fire and
    # the watcher would sit NUDGED forever. The watchdog must fire on
    # idleness: one loud log + one firm stall nudge, then rate-limited
    # "persists" logging with no further typing and no Escape interrupt.
    # pct = 15% of the 1M window: above soft (10), below re-nudge (25) & hard (30).
    export FAKE_TOKENS=150000 FAKE_DEADLINE=12 CCAGE_AUTOCK_STALL_IDLE=2
    drive hard "--soft 10 --hard 30 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_STALL_IDLE
    [ "$status" -eq 0 ]
    grep -q "SILENT STALL" "$CAGE/ccage-autock.log"
    cap_has "b'quiet for'"                                # the stall nudge was typed
    grep -q "silent stall persists" "$CAGE/ccage-autock.log"
    # typed exactly once, not per poll (the "persists" path must not re-type)
    python3 -c "import sys; sys.exit(0 if open('$CAP','rb').read().count(b'quiet for') == 1 else 1)"
    ! cap_has "b'\x1b'" || false                                    # never interrupts
    ! grep -q "HARD threshold" "$CAGE/ccage-autock.log" || false    # occupancy never reached hard
}

@test "a confirmed checkpoint still clears when a live --set raises soft above the current occupancy" {
    # Live incident, v0.13.1: nudge at 35.1%, the model checkpointed, then
    # `--set soft=45` landed while occupancy read 38.2%. The NUDGED state
    # tested `pct < soft` BEFORE `_confirmed()`, so it cancelled the cycle,
    # threw away a checkpoint that had already been written, and left the
    # session parked -- the model had printed the sentinel and stopped, so no
    # clear was ever coming. The confirmation must win over the raise.
    drive confirm_then_raise "--soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    cap_has "b'auto-checkpoint'"                           # nudged at the low soft
    grep -q "control update: soft=50%" "$CAGE/ccage-autock.log"   # the raise landed
    grep -q "checkpoint confirmed" "$CAGE/ccage-autock.log"
    cap_has "b'/clear'"                                    # ...and the clear followed
    ! grep -q "cancelling nudge cycle" "$CAGE/ccage-autock.log" || false
}

@test "self-triggers off own occupancy: checkpoint -> /clear -> resume" {
    drive confirm "--soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    cap_has "b'auto-checkpoint'"                   # soft nudge typed
    cap_has "b'/clear'"                            # watcher cleared
    cap_has "b'Resume the task from RESUME.md'"    # resume nudge typed
    [ -f "$REPO/RESUME.md" ]                       # model refreshed RESUME
    grep -q "checkpoint confirmed" "$CAGE/ccage-autock.log"
    grep -q "soft threshold hit"   "$CAGE/ccage-autock.log"
}

@test "--no-autock is a transparent pass-through that propagates the exit code" {
    # Disabled: no pty proxy, no watcher — just exec the launch command and
    # return its status. A regression here (swallowed code, double-launch) is
    # silent, so pin it.
    run bash -c "cd '$REPO' && CCAGE_AUTOCK_EXEC='exit 42' '$AUTO' --no-autock </dev/null"
    [ "$status" -eq 42 ]
    [[ "$output" == *"disabled — launching normally"* ]]
    [ ! -f "$CAGE/ccage-autock.log" ]             # watcher never ran
}

@test "session_done_mtime: 0 when the marker is absent, >0 when it exists" {
    run python3 - "$AUTO" "$REPO" <<'PY'
import importlib.util, importlib.machinery, os, sys
# ccage-auto has no .py suffix, so load it via an explicit source loader.
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
d = sys.argv[2]
assert m.session_done_mtime(d) == 0.0, "absent must be 0"
p = os.path.join(d, ".ccage-session-done"); open(p, "w").write("x")
assert m.session_done_mtime(d) > 0, "present must be >0"
os.remove(p); assert m.session_done_mtime(d) == 0.0, "removed must be 0"
print("UNIT_OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *UNIT_OK* ]]
}

@test "watcher pidfiles are per-pid: teardown removes only its own, dead ones are swept" {
    # W1: one shared .ccage-autock.pid was last-writer-wins and was removed
    # unconditionally, so a second watcher starting (and then exiting) in the
    # same directory erased a LIVE watcher's ownership — after which the next
    # session's SessionStart hook deleted the conf/done state that watcher was
    # still using. Each watcher now writes and removes ONLY its own record.
    git init -q "$REPO" >/dev/null 2>&1 || skip "git unavailable"
    run python3 - "$AUTO" "$REPO" <<'PY'
import importlib.util, importlib.machinery, os, subprocess, sys
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
d = sys.argv[2]
rec = lambda pid: os.path.join(d, ".ccage-autock.pid.%d" % pid)
me = os.getpid()
sib = subprocess.Popen(["sleep", "30"])          # a real, live sibling watcher

m.write_watcher_pidfile(d, me)
m.write_watcher_pidfile(d, sib.pid)              # must not clobber mine
assert os.path.isfile(rec(me)), "sibling's write clobbered this watcher's record"
assert os.path.isfile(rec(sib.pid))
assert open(rec(me)).read().startswith("pid=%d\n" % me)

m.remove_watcher_pidfile(d, me)                  # my teardown
assert not os.path.exists(rec(me))
assert os.path.isfile(rec(sib.pid)), "teardown removed a LIVE sibling's record"

sib.kill(); sib.wait()                           # SIGKILL: no teardown of its own
m.write_watcher_pidfile(d, me)
assert os.path.isfile(rec(me))
assert not os.path.exists(rec(sib.pid)), "dead sibling's record was not swept"
left = sorted(n for n in os.listdir(d) if n.startswith(".ccage-autock.pid"))
assert left == [os.path.basename(rec(me))], "unexpected pidfile litter: %r" % left
print("UNIT_OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *UNIT_OK* ]]
    grep -q '^\.ccage-autock\.pid\*$' "$REPO/.git/info/exclude"
}

@test "a --final completion marker stands the watcher down before any /clear" {
    # The model marks the session done mid-run (writes .ccage-session-done). The
    # watcher must stop its state machine on the next poll — nudge already fired,
    # but no /clear or resume nudge should follow.
    drive done "--soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    cap_has "b'auto-checkpoint'"                    # soft nudge fired first
    [ -f "$REPO/.ccage-session-done" ]              # marker was written
    grep -q "standing down" "$CAGE/ccage-autock.log"
    ! cap_has "b'/clear'" || false                           # stood down before clearing
    ! cap_has "b'Resume the task from RESUME.md'" || false   # ...and before resuming
    cap_has "b'/exit'"                              # closed claude session
}

@test "another session finishing in the same folder does not close this slot's session" {
    # 2026-12-18: the folder's main session marked itself done and the slot session beside
    # it was closed with questions to its user open. The fake writes the main session's marker.
    export CCAGE_SLOT=bg FAKE_DONE_LINGER=6
    CAGE="$CCAGE_ROOT/.claude-repo--bg" SDIR="$CCAGE_ROOT/.claude-repo--bg/projects/$SLUG"
    mkdir -p "$SDIR"
    drive done "--soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    cap_has "b'auto-checkpoint'"                    # the watcher is running and typing
    [ -f "$REPO/.ccage-session-done" ]
    ! cap_has "b'/exit'" || false
    ! grep -q "session marked done" "$CAGE/ccage-autock.log" || false
}

@test "a --final completion marker with --no-exit-on-done does not type /exit" {
    drive done "--no-exit-on-done --soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    grep -q "standing down; no more nudges/clears" "$CAGE/ccage-autock.log"
    ! cap_has "b'/exit'" || false
}

@test "a PAUSE arriving MID-CLEAR still resumes — pause stops new clears, not one in flight" {
    # The third door onto the same stranding. `/checkpoint-threshold pause`
    # lands between /clear and the rotation. Before this fix the pause check sat
    # ABOVE the CLEARING branch, so the resume prompt was withheld for as long
    # as the pause lasted: /clear typed, context gone, nothing typed after, and
    # no timeout to rescue it because the whole state machine was skipped.
    #
    # Pause means "start no NEW nudges or clears". A cycle already in flight is
    # bounded by clear_timeout regardless, so finishing it costs the pause
    # nothing and is the only reading that cannot strand a live session.
    drive pause_mid_clear "--soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    grep -q '^paused=1$' "$REPO/.ccage-autock.conf"   # the pause really landed
    cap_has "b'/clear'"
    cap_has "b'Resume the task from RESUME.md'"       # ...and the cycle finished anyway
    grep -q "clear confirmed after" "$CAGE/ccage-autock.log"
}

@test "a done marker arriving MID-CLEAR still resumes before standing down" {
    # THE STRANDING REGRESSION, from the other entry point. Here the marker is
    # the model's own `/checkpoint --final` landing while an ORDINARY occupancy
    # clear is in flight -- sup_driving is False, so the stand-down-without-
    # clearing path cannot apply and only the done-marker block's CLEARING
    # branch can save the cycle. With --no-exit-on-done the claude session keeps
    # running, so dropping the cycle here leaves the user in a wiped session
    # holding no instruction: /clear typed, context gone, nothing typed after.
    #
    # The done-marker check sits ABOVE the CLEARING branch (deliberately -- a
    # just-cleared transcript has no usage row, so the occupancy guards below
    # would skip exactly the polls that matter), and it ends the loop. So the
    # ordering has to be handled where the marker is read, not where the clear
    # is watched. The fake delays its rotation past the marker so the watcher
    # genuinely sits in CLEARING with the marker present -- the exact window.
    drive done_mid_clear "--no-exit-on-done --soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    cap_has "b'/clear'"
    cap_has "b'Resume the task from RESUME.md'"      # the cycle was NOT abandoned
    grep -q "resumed before standing down" "$CAGE/ccage-autock.log"
    grep -q "standing down; no more nudges/clears" "$CAGE/ccage-autock.log"
}

@test "a done marker arriving MID-CLEAR abandons the cycle OUT LOUD when closing" {
    # Same window, default --exit-on-done. The session is being closed, so there
    # is nothing to resume into -- _close_session leads with an ESC that would
    # interrupt the very turn a resume prompt started. Abandoning is correct
    # here; abandoning SILENTLY is not. The log line is the whole assertion:
    # a /clear with no resume after it must never be an unexplained gap in the
    # record (D14 -- a branch is done only when it logs its decision).
    drive done_mid_clear "--soft 10 --hard 90 --poll 1"
    [ "$status" -eq 0 ]
    cap_has "b'/clear'"
    ! cap_has "b'Resume the task from RESUME.md'" || false
    grep -q "abandoning the clear cycle" "$CAGE/ccage-autock.log"
    cap_has "b'/exit'"
}

@test "a QUEUED /clear does not swallow the resume prompt (the observed incident)" {
    # The session was busy, so /clear sat in Claude Code's input queue. The old
    # code typed the resume prompt 3s later on a timer; the still-live OLD
    # session consumed it, the queued clear then ran, and the new session came up
    # with no instruction and sat idle. The watcher must type NOTHING between
    # /clear and the rotation that proves it ran.
    export FAKE_DEADLINE=40 QUEUE_DELAY=6
    drive clear_queued "--soft 10 --hard 90 --poll 1"
    unset FAKE_DEADLINE QUEUE_DELAY
    [ "$status" -eq 0 ]
    cap_has "b'Resume the task from RESUME.md'"      # it did eventually resume
    grep -q "clear confirmed after" "$CAGE/ccage-autock.log"
    python3 - "$CAP" <<'PY'
import sys
cap = open(sys.argv[1], "rb").read()
i = cap.index(b"/clear")
end = cap.index(b"QUEUE_WINDOW_END")          # stamped when the clear finally ran
window = cap[i + len(b"/clear"):end]
assert b"Resume the task" not in window, \
    "resume prompt typed while the /clear was still queued: %r" % window
assert window.count(b"/clear") == 0, \
    "a second /clear was typed while the first was still queued: %r" % window
r = cap.index(b"Resume the task")
assert r > end, "resume prompt preceded the rotation"
PY
}

@test "a /clear that never takes must NOT be followed by a resume prompt" {
    # Withholding it is the correct failure: a resume typed into the un-cleared
    # session is destroyed the moment a queued clear fires, which strands the run.
    export FAKE_DEADLINE=25
    export FAKE_EXIT_ON_LOG='back to NORMAL'   # end on the asserted condition, not the timer
    drive clear_never "--clear-timeout 6 --soft 10 --hard 90 --poll 1"
    unset FAKE_DEADLINE
    [ "$status" -eq 0 ]
    cap_has "b'/clear'"                              # it did try
    ! cap_has "b'Resume the task from RESUME.md'" || false    # ...and did not resume blind
    grep -q "NOT typing the resume prompt" "$CAGE/ccage-autock.log"
    grep -q "back to NORMAL" "$CAGE/ccage-autock.log"
}

@test "/clear is typed once per cycle, never retried while one may be queued" {
    export FAKE_DEADLINE=25
    drive clear_never "--clear-timeout 6 --soft 10 --hard 90 --poll 1"
    unset FAKE_DEADLINE
    [ "$status" -eq 0 ]
    python3 - "$CAP" <<'PY'
import sys
cap = open(sys.argv[1], "rb").read()
n = cap.count(b"/clear")
assert n == 1, "expected exactly one /clear in the cycle, saw %d" % n
PY
}

@test "the done-close SIGHUPs a subshell launcher that ignores /exit" {
    # THE PRODUCTION SHAPE, which CCAGE_AUTOCK_EXEC='python3 ...' cannot produce.
    # A real cage runs `bash -ic 'claude "$@"'` where `claude` is a shell
    # function whose body ends in a subshell, so the pty child is an interactive
    # bash — which IGNORES SIGTERM — with claude beneath it. The original
    # fallback signalled SIGTERM and was therefore a no-op in every real cage
    # while this suite stayed green. Here the stub refuses to close on /exit, so
    # only the signal can end the run.
    STUB="$BATS_TEST_TMPDIR/fakeclaude.py"
    CAP="$BATS_TEST_TMPDIR/capture.bin"
    make_fake_claude "$STUB"
    : > "$CAP"
    start=$SECONDS
    run bash -c "cd '$REPO' && \
        CCAGE_AUTOCK_NO_BYPASS_ACCEPT=1 \
        CCAGE_AUTOCK_EXEC='( : ; python3 \"$STUB\" )' \
        CCAGE_AUTOCK_DONE_GRACE=1 \
        FAKE_SDIR='$SDIR' FAKE_CAPTURE='$CAP' FAKE_MODE='done' \
        FAKE_IGNORE_EXIT=1 FAKE_DEADLINE=90 FAKE_DONE_LINGER=90 \
        '$AUTO' --soft 10 --hard 90 --poll 1 </dev/null"
    elapsed=$(( SECONDS - start ))
    [ -f "$REPO/.ccage-session-done" ]
    cap_has "b'/exit'"                                  # graceful attempt first
    grep -q "SIGHUP to the pty child" "$CAGE/ccage-autock.log"
    # SIGHUP was enough. Asserted through the line logged BEFORE the escalation,
    # never through a "closed on SIGHUP" success line: the watcher is a daemon
    # thread, so once the signal lands the child dies, the pty hits EOF, main()
    # returns and the interpreter tears the thread down — any log line written
    # AFTER the wait races that teardown and usually loses. Measured: the run
    # ends in ~13s having logged the SIGHUP line and nothing after it.
    ! grep -q "still alive after SIGHUP" "$CAGE/ccage-autock.log" || false
    # It returned on the signal, not by the stub timing out at 90s.
    [ "$elapsed" -lt 60 ]
    # ...and it died of SIGHUP (1), not SIGKILL (9): run_proxy returns
    # waitstatus_to_exitcode == -signum, which the shell reports as 256-signum.
    [ "$status" -eq 255 ]
}

@test "the done-close waits for the marker-writing turn to finish" {
    # /exit is preceded by an ESC, which interrupts a RUNNING turn. The marker is
    # written part-way through one (`--final --tidy` runs the tidy pass after
    # it), so closing on the next poll would cut it off. The close must wait for
    # the transcript to go quiet.
    export FAKE_DEADLINE=40 CCAGE_AUTOCK_DONE_GRACE=2
    drive done_busy "--soft 10 --hard 90 --poll 1"
    unset FAKE_DEADLINE CCAGE_AUTOCK_DONE_GRACE
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-session-done" ]
    grep -q "closing the claude session once the turn goes quiet" "$CAGE/ccage-autock.log"
    # the transcript kept growing for 6s after the marker; nothing was typed
    # into it during that window
    python3 - "$CAP" <<'PY'
import sys
cap = open(sys.argv[1], "rb").read()
assert b"/exit" in cap, "never closed the session"
# the stub records a MARKER_DONE line once it stops writing turns; /exit must
# come after it, never before.
assert cap.index(b"MARKER_DONE") < cap.index(b"/exit"), \
    "typed /exit while the marker-writing turn was still producing output"
PY
}

# --- Live control file (/checkpoint-threshold) --------------------------------

conf() { ( cd "$REPO" && "$AUTO" "$@" ); }

# --- Control-plane dispatch (Task 6: recognised anywhere in argv) -----------

@test "launch flags are recognised after an unknown flag (the ccage-auto-yolo alias shape)" {
    # `ccage-auto-yolo` is an alias for `ccage-auto --dangerously-skip-permissions`,
    # so a user's own flags always arrive AFTER one ccage-auto does not own.
    # Parsing used to stop at that first unknown token: the session launched at
    # the DEFAULT soft and `--soft 45 --status` was handed to claude, which
    # rejected it -- a silent wrong threshold plus a launch error.
    run bash -c "cd '$REPO' && '$AUTO' --dangerously-skip-permissions --soft 45 --status"
    [ "$status" -eq 0 ]
    [[ "$output" == *"soft / hard  : 45% / 65%"* ]]
    [[ "$output" == *"re-nudge     : 60%"* ]]
}

@test "a launch flag after a literal -- still belongs to claude, not ccage-auto" {
    # The escape hatch that makes the scan above safe: everything past `--` is
    # claude's, however ccage-auto-shaped it looks.
    run bash -c "cd '$REPO' && '$AUTO' --status -- --soft 99"
    [ "$status" -eq 0 ]
    [[ "$output" == *"soft / hard  : 40% / 60%"* ]]
    [[ "$output" != *"99%"* ]]
}

@test "--set found after other flags (the ccage-auto-yolo alias shape) still writes the control file and exits" {
    run bash -c "cd '$REPO' && '$AUTO' --dangerously-skip-permissions --set soft=40"
    [ "$status" -eq 0 ]
    [[ "$output" == *"control file updated — soft=40%"* ]]
    grep -q '^soft=40$' "$REPO/.ccage-autock.conf"
}

@test "--pause/--reset found after other flags also dispatch, not just --set" {
    run bash -c "cd '$REPO' && '$AUTO' --dangerously-skip-permissions --pause"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PAUSED"* ]]
    grep -q '^paused=1$' "$REPO/.ccage-autock.conf"

    run bash -c "cd '$REPO' && '$AUTO' --dangerously-skip-permissions --reset"
    [ "$status" -eq 0 ]
    [ ! -f "$REPO/.ccage-autock.conf" ]
}

@test "a control token after a literal -- belongs to claude, not ccage-auto" {
    # -- is the documented hard boundary: anything after it is claude's
    # verbatim, even if it happens to spell --set.
    run bash -c "cd '$REPO' && CCAGE_AUTOCK_EXEC='printf %s \"\$*\"' '$AUTO' -- --set soft=40 </dev/null"
    [ "$status" -eq 0 ]
    [ ! -f "$REPO/.ccage-autock.conf" ]
    [[ "$output" == *"--set soft=40"* ]]
}

@test "a typo'd ccage-auto-shaped flag warns before being forwarded to claude" {
    run bash -c "cd '$REPO' && CCAGE_AUTOCK_EXEC='exit 0' '$AUTO' --hardd 70 </dev/null"
    [[ "$output" == *"'--hardd' looks like a ccage-auto flag but wasn't recognised"* ]]
}

@test "--set soft writes the control file and --status shows it" {
    write_transcript 100000
    run conf --set soft=50
    [ "$status" -eq 0 ]
    [ -f "$REPO/.ccage-autock.conf" ]
    grep -q '^soft=50$' "$REPO/.ccage-autock.conf"
    run status
    [[ "$output" == *"overrides    : soft=50%"* ]]
    # No hard/CCAGE_AUTOCK_HARD was ever named, so hard re-derives from the
    # new soft (min(soft + 20, 100)) instead of falling back to the old flat
    # launch default: 50 + 20 = 70, re-nudge 70 - 5 = 65.
    [[ "$output" == *"effective    : 50% / 70% (re-nudge 65%)"* ]]
}

@test "--set soft+hard writes both thresholds" {
    run conf --set soft=45 hard=62
    [ "$status" -eq 0 ]
    grep -q '^soft=45$' "$REPO/.ccage-autock.conf"
    grep -q '^hard=62$' "$REPO/.ccage-autock.conf"
}

@test "--set clamps a soft >= hard pair when both are given" {
    run bash -c "cd '$REPO' && '$AUTO' --set soft=80 hard=40 2>&1"
    [[ "$output" == *"soft (80%) >= hard (40%); raising hard to 90%"* ]]
    grep -q '^soft=80$' "$REPO/.ccage-autock.conf"
    grep -q '^hard=90$' "$REPO/.ccage-autock.conf"
}

@test "--set soft=85 (no hard) warns that the derived hard hit the 100% cap" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --set soft=85 2>&1"
    [[ "$output" == *"derived hard backstop hit the 100% cap"* ]]
    grep -q '^soft=85$' "$REPO/.ccage-autock.conf"
    ! grep -q '^hard=' "$REPO/.ccage-autock.conf" || false   # derived, not persisted -- stays dynamic
    run status
    [[ "$output" == *"effective    : 85% / 100% (re-nudge 95%)"* ]]
}

@test "a live --set soft=N with no hard re-derives hard from the new soft (launch hard was default)" {
    write_transcript 100000
    run conf --set soft=50
    run status
    [[ "$output" == *"effective    : 50% / 70% (re-nudge 65%)"* ]]
}

@test "print_status: an explicit launch --hard stays sticky when the control file only overrides soft" {
    write_transcript 100000
    printf 'soft=50\n' > "$REPO/.ccage-autock.conf"
    # CCAGE_AUTOCK_HARD makes THIS --status invocation's own cfg.hard_explicit
    # True, standing in for "the running watcher was launched with an explicit
    # hard" -- effective hard must stay 55 (explicit), not re-derive to 70 from
    # the control file's soft=50.
    run bash -c "cd '$REPO' && CCAGE_AUTOCK_HARD=55 '$AUTO' --status"
    [[ "$output" == *"overrides    : soft=50%"* ]]
    [[ "$output" == *"effective    : 50% / 55% (re-nudge 50%)"* ]]
}

# --- --say: type one message into a running session --------------------------

@test "--say queues a one-line message for this slot and exits without launching" {
    run bash -c "cd '$REPO' && CCAGE_AUTOCK_EXEC='echo LAUNCHED' '$AUTO' --dangerously-skip-permissions --say 'line one
line two' </dev/null"
    [ "$status" -eq 0 ]
    [[ "$output" != *"LAUNCHED"* ]]
    [ "$(cat "$REPO/.ccage-say")" = "line one line two" ]
    # No session runs here: the sender must hear that the message waits.
    [[ "$output" == *"NO session is running here now"* ]]
    [[ "$output" == *"tell the user now"* ]]
    # A slotted session gets its own file. Two slots can share one project dir,
    # and a message must reach only the slot it was sent to.
    run bash -c "cd '$REPO' && CCAGE_SLOT=opencode '$AUTO' --say hello"
    [ "$status" -eq 0 ]
    [ "$(cat "$REPO/.ccage-say.opencode")" = "hello" ]
    [ "$(cat "$REPO/.ccage-say")" = "line one line two" ]
}

@test "--say refuses empty text and never overwrites a message still pending" {
    run conf --say "   "
    [ "$status" -eq 2 ]
    [ ! -e "$REPO/.ccage-say" ]
    run conf --say first
    [ "$status" -eq 0 ]
    run conf --say second
    [ "$status" -eq 1 ]
    [[ "$output" == *"still pending"* ]]
    # No watcher runs here, so "send again after the next poll" would be false:
    # the pending message waits for the next session.
    [[ "$output" == *"no session is running here to type it"* ]]
    [[ "$output" == *"delete that file and --say them together"* ]]
    [[ "$output" != *"next poll"* ]]
    [ "$(cat "$REPO/.ccage-say")" = "first" ]
    [ -z "$(compgen -G "$REPO/.ccage-say*.tmp")" ]
}

@test "--say refusal with a live watcher here still says to wait for its next poll" {
    # A live watcher of ANOTHER slot is not one for this slot. Written by the
    # watcher's own record writer, so writer and reader are tested together.
    python3 - "$AUTO" "$REPO" "$$" <<'PY'
import importlib.util, importlib.machinery, os, sys
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
os.environ["CCAGE_SLOT"] = "other"
m.write_watcher_pidfile(sys.argv[2], int(sys.argv[3]))   # this shell: alive
PY
    run conf --say first
    [ "$status" -eq 0 ]
    [[ "$output" == *"NO session is running here now"* ]]
    rm -f "$REPO/.ccage-say"
    run bash -c "cd '$REPO' && CCAGE_SLOT=other '$AUTO' --say first"
    [[ "$output" == *"a session is running here: typed within one poll"* ]]
    rm -f "$REPO/.ccage-say.other"
    # A record from before records carried a slot counts as this slot's.
    printf 'pid=%d\n' "$$" > "$REPO/.ccage-autock.pid.$$"
    run conf --say first
    [ "$status" -eq 0 ]
    [[ "$output" == *"a session is running here: typed within one poll"* ]]
    [[ "$output" != *"NO session"* ]]
    run conf --say second
    rm -f "$REPO/.ccage-autock.pid.$$"
    [ "$status" -eq 1 ]
    [[ "$output" == *"next poll"* ]]
}

# The gate's hold record is the watcher's own statement of what it is not typing.
# Written here with the live shell's pid, as the watcher writes it with its own.
# $1 yes|no: is a --say message held? $2 seconds the hold/draft has lasted;
# $3 seconds since the record was last refreshed.
write_draft_hold() {
    python3 - "$AUTO" "$REPO" "$$" "$@" <<'PY'
import importlib.util, importlib.machinery, json, sys, time
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
cwd, pid, say_held, age, updated_ago = sys.argv[2], int(sys.argv[3]), sys.argv[4], float(sys.argv[5]), float(sys.argv[6])
now = time.time()
held = [{"kind": "say", "reason": "draft", "since": now - age, "detail": ""}] if say_held == "yes" else []
json.dump({"version": m.HOLD_FILE_VERSION, "pid": pid, "updated": now - updated_ago,
           "stale_after_s": 36, "expires": now - updated_ago + 36, "alert_after_s": 900,
           "alert": "ccage: say held %d min (draft)" % (age // 60) if held and age >= 900 else "",
           "draft_since": now - age, "verdicts": {"say": "hold"}, "held": held},
          open(m.hold_path(cwd), "w"))
PY
}

@test "--say tells the sender the truth: held and why, held-to-be, a stale record ignored, and the pending refusal names the hold" {
    printf 'pid=%d\n' "$$" > "$REPO/.ccage-autock.pid.$$"      # a live watcher of this slot
    # Held for two hours behind a draft: the incident.
    write_draft_hold yes 7200 0
    run conf --say first
    [ "$status" -eq 0 ]
    [[ "$output" == *"NOT typed yet"* ]]
    [[ "$output" == *"HELD since"* ]]
    [[ "$output" == *"2 hours"* ]]
    [[ "$output" == *"unsent keystrokes"* ]]
    [[ "$output" == *"What ends it: pressing Enter in that session"* ]]
    [[ "$output" == *"SendMessage"* ]]
    [[ "$output" != *"typed within one poll"* ]]
    # A second sender is not told to "send again after the next poll".
    run conf --say second
    [ "$status" -eq 1 ]
    [[ "$output" == *"still pending"* ]]
    [[ "$output" == *"HELD since"* ]]
    [[ "$output" == *"Yours was not queued"* ]]
    [[ "$output" != *"next poll"* ]]
    [ "$(cat "$REPO/.ccage-say")" = "first" ]
    rm -f "$REPO/.ccage-say"
    # A draft is there but the watcher has not asked yet: it will be held.
    write_draft_hold no 120 0
    run conf --say first
    [[ "$output" == *"WILL BE HELD"* ]]
    rm -f "$REPO/.ccage-say"
    # A record its watcher stopped refreshing is not believed.
    write_draft_hold yes 7200 600
    run conf --say first
    [[ "$output" == *"a session is running here: typed within one poll"* ]]
    [[ "$output" != *"HELD"* ]]
    rm -f "$REPO/.ccage-say" "$REPO/.ccage-autock.pid.$$"
}

@test "Watcher._deliver_say: types a queued message once, only when ready, not clearing and no draft open, an old one after the first prompt with its time, never another slot's (unit)" {
    run python3 - "$AUTO" "$REPO" "$SDIR" <<'PY'
import importlib.util, importlib.machinery, os, re, sys, threading, time
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
cwd, sdir = sys.argv[2], sys.argv[3]
r, w = os.pipe()
os.set_blocking(r, False)

def typed():
    try:
        return os.read(r, 65536)
    except BlockingIOError:
        return b""

cfg = m.Config(["--soft", "40"]); cfg.validate()
wat = m.Watcher(cfg, w, threading.Lock(), cwd, sdir, open(os.devnull, "w"))
path = m.say_path(cwd)

def queue(text, age=0):
    with open(path, "w") as f:
        f.write(text + "\n")
    # Always set: the file system's clock can run a fraction of a millisecond behind time.time().
    t = wat.start_time - age if age else time.time() + 1
    os.utime(path, (t, t))

queue("hello there")
wat._deliver_say()                     # TUI not ready yet: stays queued
assert typed() == b"" and os.path.exists(path)

wat.tui_ready.set()
wat.state = wat.CLEARING
wat._deliver_say()                     # it would land in the session being wiped
assert typed() == b"" and os.path.exists(path)

wat.state = wat.NORMAL
wat.gate.draft = True                    # the user is half-way through a message
wat.gate.user_at = time.time()           # and still typing (a draft left alone is stashed)
wat._deliver_say()
assert typed() == b"" and os.path.exists(path)

wat.gate.draft = False
wat.paused = True                      # pause governs checkpoints, not messages
wat._deliver_say()
got = typed()                          # an opening that says who did not type it
assert re.fullmatch(rb"\[queued \d\d:\d\d, sent with ccage-auto --say, not typed here\] hello there\r", got), got
assert [n for n in os.listdir(cwd) if n.startswith(".ccage-say")] == [], os.listdir(cwd)

wat._deliver_say()                     # consumed: typed exactly once
assert typed() == b""

for as_is in ("/compact", "The owner archived this session's phone card, close"):   # must run; says whose it is
    queue(as_is)
    wat._deliver_say()
    assert typed() == as_is.encode() + b"\r"

queue("from a previous run", age=2 * 86400 + 60)   # queued while no session ran here
wat._deliver_say()                     # no first prompt yet: a start-up dialog may be showing
assert typed() == b"" and os.path.exists(path)
wat.gate.enter_at = time.time()          # the user has sent the first prompt
wat._deliver_say()                     # typed, led by when it was queued
got = typed()
assert re.fullmatch(rb"\[queued \d{4}-\d\d-\d\d \d\d:\d\d, 2 days before this session started; "
                    rb"check it still holds before acting on it\] from a previous run\r", got), got
assert not os.path.exists(path)

unslotted = os.path.join(cwd, ".ccage-say")
with open(unslotted, "w") as f:
    f.write("for the unslotted session\n")
os.environ["CCAGE_SLOT"] = "opencode"  # this watcher is the opencode slot
wat._deliver_say()
assert typed() == b"" and os.path.exists(unslotted)
print("UNIT_OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *"UNIT_OK"* ]]
}

@test "Watcher._refresh_control: un-pausing keeps a checkpoint confirmed WHILE paused, instead of discarding it (unit)" {
    # While paused the whole state machine is skipped, so a model that was
    # nudged, then paused, then checkpointed and printed the sentinel has its
    # confirmation read by nobody. Un-pausing used to reset to NORMAL
    # unconditionally, throwing that away: no /clear, and -- occupancy still
    # being above soft -- an immediate re-nudge asking for work just finished.
    run python3 - "$AUTO" "$REPO" "$SDIR" <<'PY'
import importlib.util, importlib.machinery, os, sys, threading, time
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
cwd, sdir = sys.argv[2], sys.argv[3]
r, w = os.pipe()

def watcher(confirmed):
    cfg = m.Config(["--soft", "40"]); cfg.validate()
    wat = m.Watcher(cfg, w, threading.Lock(), cwd, sdir, open(os.devnull, "w"))
    # Real _confirmed() runs: sentinel seen, and nudge older than 20s so the
    # corroboration fallback applies without depending on RESUME's mtime.
    wat._new_text_since_nudge = lambda: (cfg.sentinel if confirmed else "nothing here")
    wat.nudge_at = time.time() - 30
    wat.state = wat.NUDGED
    wat.paused = True                      # currently paused...
    m.write_control_file(cwd, {"paused": False})   # ...control file says resume
    wat.conf_mtime = -1; wat._refresh_control()
    os.remove(m.control_path(cwd))
    return wat

# The fix: a confirmation that landed while paused survives the un-pause, so
# the normal NUDGED branch clears on the next poll.
wat = watcher(True)
assert wat.state == wat.NUDGED, ("confirmed-while-paused was discarded", wat.state)
assert wat.paused is False, wat.paused

# Regression: with nothing confirmed, un-pausing still re-arms from NORMAL.
wat2 = watcher(False)
assert wat2.state == wat2.NORMAL, ("clean un-pause should reset", wat2.state)
print("UNIT_OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *"UNIT_OK"* ]]
}

@test "Watcher._refresh_control: a live soft-only override re-derives hard when the launch hard was NOT explicit, but stays sticky when it WAS (unit)" {
    run python3 - "$AUTO" "$REPO" "$SDIR" <<'PY'
import importlib.util, importlib.machinery, os, sys, threading
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
cwd, sdir = sys.argv[2], sys.argv[3]

# Case 1: launch hard was NOT explicit (soft-only launch) -> a live soft-only
# override re-derives hard from the new soft.
cfg = m.Config(["--soft", "40"]); cfg.validate()
assert (cfg.soft, cfg.hard, cfg.hard_explicit) == (40.0, 60.0, False), (cfg.soft, cfg.hard, cfg.hard_explicit)
r, w = os.pipe()
wat = m.Watcher(cfg, w, threading.Lock(), cwd, sdir, open(os.devnull, "w"))
m.write_control_file(cwd, {"soft": 50.0})
wat.conf_mtime = -1; wat._refresh_control()
assert (wat.cfg.soft, wat.cfg.hard, wat.cfg.renudge) == (50.0, 70.0, 65.0), \
    (wat.cfg.soft, wat.cfg.hard, wat.cfg.renudge)
os.remove(m.control_path(cwd))

# Case 2: launch hard WAS explicit -> the same soft-only override leaves hard
# untouched.
cfg2 = m.Config(["--soft", "35", "--hard", "55"]); cfg2.validate()
assert (cfg2.soft, cfg2.hard, cfg2.hard_explicit) == (35.0, 55.0, True), (cfg2.soft, cfg2.hard, cfg2.hard_explicit)
wat2 = m.Watcher(cfg2, w, threading.Lock(), cwd, sdir, open(os.devnull, "w"))
m.write_control_file(cwd, {"soft": 50.0})
wat2.conf_mtime = -1; wat2._refresh_control()
assert (wat2.cfg.soft, wat2.cfg.hard) == (50.0, 55.0), (wat2.cfg.soft, wat2.cfg.hard)
os.remove(m.control_path(cwd))
print("UNIT_OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *UNIT_OK* ]]
}

@test "_process_start_epoch uses ps -o etime= (portable) and correctly parses a BSD-shaped elapsed string, not etimes= (Linux/procps-only, absent on BSD/Darwin) (unit)" {
    # Regression for a real macOS defect: ps -o etimes= is a Linux/procps
    # extension, confirmed absent from the BSD/Darwin ps keyword table (only
    # `etime`, singular, elapsed-time-as-a-string, is common to both). Using
    # etimes= there produces empty output that fails SILENTLY -- no error, no
    # start token, the pid-reuse guard just never engages. This test does not
    # depend on the host's real ps output (which is Linux-shaped on CI and
    # would not by itself catch a regression back to etimes=): it mocks
    # subprocess.run to return a captured BSD-format `[[DD-]hh:]mm:ss` string
    # ("1-02:00:15" = 1 day, 2h, 0m, 15s = 93615s) regardless of platform, and
    # asserts both (a) the exact argv passed to ps names etime=, not etimes=,
    # and (b) that string parses to the correct elapsed seconds.
    run python3 - "$AUTO" <<'PY'
import importlib.util, importlib.machinery, subprocess, sys, time
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)

calls = []
class FakeResult:
    stdout = "1-02:00:15\n"
def fake_run(args, **kwargs):
    calls.append(args)
    return FakeResult()

real_run = subprocess.run
subprocess.run = fake_run
try:
    before = time.time()
    epoch = m._process_start_epoch(12345)
finally:
    subprocess.run = real_run

assert calls, "ps was never invoked"
assert calls[0][:3] == ["ps", "-o", "etime="], \
    "must request etime=, not etimes= (Linux/procps-only): %r" % (calls[0],)
assert epoch is not None
assert abs((before - epoch) - 93615) < 2, (before, epoch)

# Direct parser tests, independent of the ps invocation.
assert m._parse_etime("00:05") == 5
assert m._parse_etime("01:30") == 90
assert m._parse_etime("02:00:15") == 7215
assert m._parse_etime("1-02:00:15") == 93615
assert m._parse_etime("10-00:00:00") == 864000
assert m._parse_etime("garbage") is None
assert m._parse_etime("") is None
print("UNIT_OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *UNIT_OK* ]]
}

@test "--pause then --resume toggles the paused flag" {
    run conf --pause
    [ "$status" -eq 0 ]
    grep -q '^paused=1$' "$REPO/.ccage-autock.conf"
    run conf --resume
    [ "$status" -eq 0 ]
    grep -q '^paused=0$' "$REPO/.ccage-autock.conf"
}

@test "--reset removes the control file" {
    conf --set soft=50
    [ -f "$REPO/.ccage-autock.conf" ]
    run conf --reset
    [ "$status" -eq 0 ]
    [ ! -f "$REPO/.ccage-autock.conf" ]
}

@test "--set is git-excluded (never shows as untracked)" {
    ( cd "$REPO" && git init -q )
    conf --set soft=50
    run bash -c "cd '$REPO' && git check-ignore .ccage-autock.conf"
    [ "$status" -eq 0 ]
}

@test "control file: read/write/refresh apply over the launch baseline (unit)" {
    run python3 - "$AUTO" "$REPO" "$SDIR" <<'PY'
import importlib.util, importlib.machinery, os, sys, threading
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
cwd, sdir = sys.argv[2], sys.argv[3]

# malformed lines and unknown keys are ignored; good values parse.
open(m.control_path(cwd), "w").write("soft=50\n# c\ngarbage\nhard=oops\npaused=1\n")
ov = m.read_control_file(cwd)
assert ov == {"soft": 50.0, "paused": True}, ov
os.remove(m.control_path(cwd))   # start the apply section from a clean slate

# a watcher applies the file over its launch baseline, then reverts on removal.
cfg = m.Config(["--soft", "35", "--hard", "55"]); cfg.validate()
r, w = os.pipe()
wat = m.Watcher(cfg, w, threading.Lock(), cwd, sdir, open(os.devnull, "w"))
m.write_control_file(cwd, {"soft": 50.0, "hard": 66.0})
wat.conf_mtime = -1; wat._refresh_control()
assert (wat.cfg.soft, wat.cfg.hard, wat.paused) == (50.0, 66.0, False), \
    (wat.cfg.soft, wat.cfg.hard, wat.paused)
m.write_control_file(cwd, {"paused": True})
wat.conf_mtime = -1; wat._refresh_control()
assert wat.paused is True and wat.cfg.soft == 50.0
os.remove(m.control_path(cwd))
wat.conf_mtime = -1; wat._refresh_control()
assert (wat.cfg.soft, wat.cfg.hard, wat.paused) == (35.0, 55.0, False), \
    "removal must revert to launch baseline"
print("UNIT_OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *UNIT_OK* ]]
}

@test "a paused control file suppresses nudges over the pty" {
    printf 'paused=1\n' > "$REPO/.ccage-autock.conf"
    STUB="$BATS_TEST_TMPDIR/fakeclaude.py"
    CAP="$BATS_TEST_TMPDIR/capture.bin"
    make_fake_claude "$STUB"
    : > "$CAP"
    run bash -c "cd '$REPO' && \
        CCAGE_AUTOCK_NO_BYPASS_ACCEPT=1 \
        CCAGE_AUTOCK_EXEC='python3 \"$STUB\"' \
        FAKE_SDIR='$SDIR' FAKE_CAPTURE='$CAP' FAKE_MODE=hard FAKE_DEADLINE=4 \
        '$AUTO' --soft 10 --hard 20 --poll 1 </dev/null"
    [ "$status" -eq 0 ]
    ! cap_has "b'auto-checkpoint'" || false                 # paused -> nothing typed
    grep -q "paused=True" "$CAGE/ccage-autock.log"
}

@test "CCAGE_AUTOCK_INIT_PROMPT kicks off the task unattended" {
    # Below the soft line so no nudge fires; the only injected keystrokes are the
    # autonomous kickoff prompt. Without this an unattended session idles forever.
    STUB="$BATS_TEST_TMPDIR/fakeclaude.py"
    CAP="$BATS_TEST_TMPDIR/capture.bin"
    make_fake_claude "$STUB"
    : > "$CAP"
    run bash -c "cd '$REPO' && \
        CCAGE_AUTOCK_NO_BYPASS_ACCEPT=1 \
        CCAGE_AUTOCK_EXEC='python3 \"$STUB\"' \
        FAKE_SDIR='$SDIR' FAKE_CAPTURE='$CAP' FAKE_MODE=idle \
        FAKE_TOKENS=50000 FAKE_EXIT_ON=KICKOFF_MARKER \
        CCAGE_AUTOCK_INIT_PROMPT='KICKOFF_MARKER' CCAGE_AUTOCK_INIT_DELAY=1 \
        '$AUTO' --soft 90 --poll 1 </dev/null"
    [ "$status" -eq 0 ]
    cap_has "b'KICKOFF_MARKER'"                    # task prompt was typed in
    ! grep -q "soft threshold hit" "$CAGE/ccage-autock.log" 2>/dev/null || false
}

# 2026-12-18: the Claude in Chrome introduction waited for Enter past the old scan
# window, readiness was never noticed, and --say stayed held for the whole session.
@test "a start-up screen that outlasts the scan window is reported, then the prompt is still noticed" {
    cat > "$BATS_TEST_TMPDIR/slowstart.py" <<'PY'
import os, sys, time
log = sys.argv[1]
def wait_for(text):
    end = time.time() + 15
    while time.time() < end:
        if os.path.exists(log) and text in open(log, encoding="utf-8").read():
            return
        time.sleep(0.05)
print("Claude in Chrome - enter to continue", flush=True)
wait_for("prompt not drawn")
print("\u276f ", flush=True)
wait_for("TUI ready-marker seen")
PY
    run bash -c "cd '$REPO' && PYTHONIOENCODING=utf-8 \
        CCAGE_AUTOCK_EXEC='python3 \"$BATS_TEST_TMPDIR/slowstart.py\" \"$CAGE/ccage-autock.log\"' \
        CCAGE_AUTOCK_INIT_DELAY=0.2 CCAGE_AUTOCK_SCAN_WINDOW_S=0.2 \
        '$AUTO' --poll 1 </dev/null"
    [ "$status" -eq 0 ]
    grep -q "prompt not drawn" "$CAGE/ccage-autock.log"
    grep -q "TUI ready-marker seen" "$CAGE/ccage-autock.log"
}

@test "status: launch command includes --no-chrome by default" {
    run bash -c "cd '$REPO' && '$AUTO' --status"
    [ "$status" -eq 0 ]
    [[ "$output" == *"--no-chrome"* ]]
}

@test "status: CCAGE_AUTOCK_CHROME=1 launches with --chrome (no --no-chrome)" {
    run bash -c "cd '$REPO' && CCAGE_AUTOCK_CHROME=1 '$AUTO' --status"
    [ "$status" -eq 0 ]
    [[ "$output" != *"--no-chrome"* ]]
    [[ "$output" == *"claude --chrome \"\$@\""* ]]   # the opt-in flag, then the arguments as typed
}

@test "status: CCAGE_AUTOCK_EXEC overrides launch verbatim (no injection)" {
    run bash -c "cd '$REPO' && CCAGE_AUTOCK_EXEC='mycustom \"\$@\"' '$AUTO' --status"
    [ "$status" -eq 0 ]
    [[ "$output" == *"mycustom"* ]]
    [[ "$output" != *"--no-chrome"* ]]
}

@test "status: ready marker default is ❯ with 20s ceiling" {
    run bash -c "cd '$REPO' && '$AUTO' --status"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ready marker"* ]]
    [[ "$output" == *"❯"* ]]
    [[ "$output" == *"20"* ]]
}

@test "status: CCAGE_AUTOCK_READY_MARKER and CCAGE_AUTOCK_INIT_DELAY override" {
    run bash -c "cd '$REPO' && CCAGE_AUTOCK_READY_MARKER='>>' CCAGE_AUTOCK_INIT_DELAY=9 '$AUTO' --status"
    [ "$status" -eq 0 ]
    [[ "$output" == *">>"* ]]
    [[ "$output" == *"9"* ]]
}

# ---- AskUserQuestion guard (autonomous runs) --------------------------------
# The watched launch exports CCAGE_AUTONOMOUS=1 and registers a per-run
# PreToolUse hook via a generated --settings file; the hook blocks
# AskUserQuestion (exit 2) only when the marker is set.

GUARD="$BATS_TEST_DIRNAME/../share/hooks/autonomous_ask_guard.sh"

@test "ask-guard: blocks (exit 2) with batching guidance when CCAGE_AUTONOMOUS=1" {
    run -2 bash -c "echo '{}' | CCAGE_AUTONOMOUS=1 bash '$GUARD'"
    [[ "$output" == *"AskUserQuestion must"* ]]
    [[ "$output" == *"ask them in prose instead"* ]]
    [[ "$output" == *"### Decisions"* ]]
    [[ "$output" == *"reversible default"* ]]
}

@test "ask-guard: inert (exit 0, silent) without the autonomous marker" {
    run bash -c "echo '{}' | env -u CCAGE_AUTONOMOUS bash '$GUARD'"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "unit: write_guard_settings emits the AskUserQuestion matcher + a real hook path" {
    run python3 - "$AUTO" "$SDIR" <<'PY'
import importlib.util, importlib.machinery, json, os, sys
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
p = m.write_guard_settings(sys.argv[2])
assert p and os.path.isfile(p), p
assert os.path.dirname(p) == sys.argv[2], p
settings = json.load(open(p))
assert "permissions" not in settings, settings   # a session that asks its user must go on asking
for args in (["--dangerously-skip-permissions", "-c"], ["--permission-mode", "bypassPermissions"],
             ["--permission-mode=bypassPermissions"]):
    got = json.load(open(m.write_guard_settings(sys.argv[2], args)))
    assert got["permissions"] == {"denyInsteadOfPrompting": True}, (args, got)   # no prompt may hold the run
for args in (["--permission-mode", "plan"], ["-p", "bypassPermissions"]):
    assert "permissions" not in json.load(open(m.write_guard_settings(sys.argv[2], args))), args
entry = settings["hooks"]["PreToolUse"][0]
assert entry["matcher"] == "AskUserQuestion", entry
cmd = entry["hooks"][0]["command"]
assert cmd.startswith("bash "), cmd
hook = cmd[5:].strip().strip("'")
assert hook.endswith("autonomous_ask_guard.sh") and os.path.isfile(hook), hook
print("OK")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *"OK"* ]]
}

@test "e2e: watched launch exports CCAGE_AUTONOMOUS=1 and registers the ask-guard" {
    drive hard "--soft 10 --hard 20 --poll 1"
    [ "$status" -eq 0 ]
    cap_has "b'ENV_CCAGE_AUTONOMOUS=1'"
    cap_has "b'LAUNCH_DIR_IS_CWD=True'"
    [ -f "$SDIR/autonomous-settings.json" ]
    grep -q '"matcher": "AskUserQuestion"' "$SDIR/autonomous-settings.json"
    grep -q 'autonomous_ask_guard.sh' "$SDIR/autonomous-settings.json"
}

@test "e2e: CCAGE_AUTOCK_NO_ASK_GUARD=1 skips registration but still marks the run" {
    CCAGE_AUTOCK_NO_ASK_GUARD=1 drive hard "--soft 10 --hard 20 --poll 1"
    [ "$status" -eq 0 ]
    [ ! -f "$SDIR/autonomous-settings.json" ]
    cap_has "b'ENV_CCAGE_AUTONOMOUS=1'"
}

# ---- Circuit-breaker live-fire (Task 17: scripted) --------------------------
# Drives the REAL ccage-auto process with a fake claude that (a) renders the
# ready-marker, (b) keeps the parent transcript at low occupancy AND marks it a
# teams session (a teammate-message), and (c) plants a stuck teammate transcript.
# The SubagentWatcher thread must then inject a Tier-A nudge over the real pty —
# the one seam the pure run_tick unit tests can't reach (run_proxy wiring the
# master_fd / write_lock / ready_event / pid into the watcher, the thread, and a
# real pty write). Context thresholds are pinned high so the ONLY injection is
# the breaker's.

make_cb_fake_claude() {
    cat > "$1" <<'PY'
import json, os, select, sys, time
from datetime import datetime, timezone

sdir = os.environ["FAKE_SDIR"]
parent = os.path.join(sdir, "sess.jsonl")
# Real layout: subagents/ nests under the session-id dir (the active parent
# transcript's own stem, "sess" here) -- not directly under sdir.
subs = os.path.join(sdir, "sess", "subagents")
os.makedirs(subs, exist_ok=True)
now = time.time()

def write_parent():
    # Low occupancy (context watcher stays idle) + a teammate-message so the CB
    # sees a teams session. Re-written each loop so its mtime stays newer than the
    # watcher's start_time (active_jsonl's `since` filter).
    low = 20000; half = low // 2
    turn = {"type": "assistant", "message": {
        "model": "claude-opus-4-8",
        "usage": {"input_tokens": half, "cache_read_input_tokens": low - half,
                  "cache_creation_input_tokens": 0},
        "content": [{"type": "text", "text": "orchestrating"}]}}
    tm = {"type": "user", "message": {"role": "user",
          "content": '<teammate-message teammate_id="cb-stuck">status?</teammate-message>'}}
    with open(parent, "a") as f:
        f.write(json.dumps(turn) + "\n")
        f.write(json.dumps(tm) + "\n")

write_parent()

# One stuck teammate: first line 10 min old (elapsed), transcript quiet 10 min
# (staleness) — breaches CCB_T_SOFT_MIN/CCB_T_STALE_MIN=1. Never touched again.
stuck = os.path.join(subs, "agent-cb-stuck.jsonl")
old_iso = datetime.fromtimestamp(now - 600, timezone.utc).isoformat()
with open(stuck, "w") as f:
    f.write(json.dumps({"type": "assistant", "timestamp": old_iso}) + "\n")
with open(os.path.join(subs, "agent-cb-stuck.meta.json"), "w") as f:
    f.write(json.dumps({"name": "cb-stuck", "teamName": "session-fake1234",
                        "taskKind": "in_process_teammate"}))
os.utime(stuck, (now - 600, now - 600))

# Render the TUI ready-marker so the watcher's tui_ready gate opens (a real TUI
# prints it; the CB injector refuses to type before it does).
sys.stdout.write("❯ ")
sys.stdout.flush()

cap = open(os.environ["FAKE_CAPTURE"], "ab", buffering=0)
buf = b""
deadline = time.time() + float(os.environ.get("FAKE_DEADLINE", "30"))
while time.time() < deadline:
    r, _, _ = select.select([0], [], [], 0.3)
    if 0 in r:
        try:
            d = os.read(0, 65536)
        except OSError:
            break
        if not d:
            break
        cap.write(d); buf += d
    if b"ccage circuit-breaker" in buf:      # the Tier-A nudge landed
        time.sleep(0.3)
        break
    write_parent()                            # keep the parent transcript live
sys.exit(0)
PY
}

@test "cb live-fire: a stuck teammate gets a Tier-A nudge injected over the real pty" {
    STUB="$BATS_TEST_TMPDIR/cbfake.py"
    CAP="$BATS_TEST_TMPDIR/cbcapture.bin"
    LEDGER="$BATS_TEST_TMPDIR/ccb-ledger.jsonl"
    make_cb_fake_claude "$STUB"
    : > "$CAP"
    run bash -c "cd '$REPO' && \
        CCAGE_AUTOCK_NO_BYPASS_ACCEPT=1 \
        CCAGE_AUTOCK_EXEC='python3 \"$STUB\"' \
        FAKE_SDIR='$SDIR' FAKE_CAPTURE='$CAP' FAKE_DEADLINE=25 \
        CCB_MAX_TIER=nudge CCB_T_SOFT_MIN=1 CCB_T_STALE_MIN=1 \
        CCB_LEDGER='$LEDGER' \
        '$AUTO' --soft 90 --hard 95 --poll 1 </dev/null"
    [ "$status" -eq 0 ]
    # The breaker's nudge bytes reached the child's pty, carrying the vouch grammar.
    cap_has "b'ccage circuit-breaker'"
    cap_has "b'CCB-VOUCH agent=cb-stuck'"
    ! cap_has "b'auto-checkpoint'" || false                       # context watcher stayed idle
    grep -q "\[ccb\] injected nudge" "$CAGE/ccage-autock.log"
    # Ledger telemetry: the alert + nudge for this teammate are recorded.
    grep -q '"event": "nudge"' "$LEDGER"
    grep -q '"teammate_id": "cb-stuck"' "$LEDGER"
}

@test "cb live-fire: observe tier alerts but never injects a nudge" {
    STUB="$BATS_TEST_TMPDIR/cbfake.py"
    CAP="$BATS_TEST_TMPDIR/cbcapture.bin"
    LEDGER="$BATS_TEST_TMPDIR/ccb-ledger.jsonl"
    make_cb_fake_claude "$STUB"
    : > "$CAP"
    run bash -c "cd '$REPO' && \
        CCAGE_AUTOCK_NO_BYPASS_ACCEPT=1 \
        CCAGE_AUTOCK_EXEC='python3 \"$STUB\"' \
        FAKE_SDIR='$SDIR' FAKE_CAPTURE='$CAP' FAKE_DEADLINE=8 \
        CCB_MAX_TIER=observe CCB_T_SOFT_MIN=1 CCB_T_STALE_MIN=1 \
        CCB_LEDGER='$LEDGER' \
        '$AUTO' --soft 90 --hard 95 --poll 1 </dev/null"
    [ "$status" -eq 0 ]
    ! cap_has "b'ccage circuit-breaker'" || false                 # observe = alert-only, no pty write
    grep -q '"event": "alert"' "$LEDGER"                 # but the alert IS recorded
    ! grep -q '"event": "nudge"' "$LEDGER" || false
}

# --- keep-warm: one typed turn per quiet interval keeps the prompt cache alive ---
# CCAGE_AUTOCK_KEEPWARM_INTERVAL_S is TEST-ONLY: the same clock as the minutes
# setting, in seconds and unclamped, so a ping is a few seconds away, not 50
# minutes. The 150k-token opening turn clears the 100k floor and stays under the
# 40% soft line (15% of the 1M default window), so only keep-warm acts.

@test "keep-warm: types one ping after the quiet period and logs it" {
    export FAKE_TOKENS=150000 FAKE_DEADLINE=20 FAKE_CACHE_TIER=1h FAKE_PRINT_READY=1 \
        CCAGE_AUTOCK_KEEPWARM_INTERVAL_S=3
    export FAKE_EXIT_ON_LOG='keep-warm ping 1/'   # end on the asserted condition, not the timer
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE FAKE_CACHE_TIER FAKE_PRINT_READY \
        CCAGE_AUTOCK_KEEPWARM_INTERVAL_S FAKE_EXIT_ON_LOG
    [ "$status" -eq 0 ]
    cap_has "b'[keep-warm] Automated cache refresh'"
    grep -q 'keep-warm ping 1/18 at 150k tokens (1h tier)' "$CAGE/ccage-autock.log"
    # typed once, not once per poll
    python3 -c "import sys; sys.exit(0 if open('$CAP','rb').read().count(b'[keep-warm]') == 1 else 1)"
}

@test "keep-warm: a control file saying keepwarm=off types nothing" {
    printf 'keepwarm=off\n' > "$REPO/.ccage-autock.conf"
    export FAKE_TOKENS=150000 FAKE_DEADLINE=9 FAKE_CACHE_TIER=1h FAKE_PRINT_READY=1 \
        CCAGE_AUTOCK_KEEPWARM_INTERVAL_S=3
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE FAKE_CACHE_TIER FAKE_PRINT_READY \
        CCAGE_AUTOCK_KEEPWARM_INTERVAL_S
    [ "$status" -eq 0 ]
    grep -q 'control update: keep-warm off' "$CAGE/ccage-autock.log"
    ! cap_has "b'[keep-warm]'" || false
}

@test "keep-warm: keystrokes the user has not submitted hold the ping back (stdin is tracked end to end)" {
    # No trailing newline: a half-typed message. The proxy forwards it to the
    # session and must remember it, or the ping is appended to the draft.
    printf 'half a mess' > "$BATS_TEST_TMPDIR/stdin.txt"
    export DRIVE_STDIN_FILE="$BATS_TEST_TMPDIR/stdin.txt"
    export FAKE_TOKENS=150000 FAKE_DEADLINE=9 FAKE_CACHE_TIER=1h FAKE_PRINT_READY=1 \
        CCAGE_AUTOCK_KEEPWARM_INTERVAL_S=3
    drive idle "--poll 1"
    unset DRIVE_STDIN_FILE FAKE_TOKENS FAKE_DEADLINE FAKE_CACHE_TIER FAKE_PRINT_READY \
        CCAGE_AUTOCK_KEEPWARM_INTERVAL_S
    [ "$status" -eq 0 ]
    grep -q 'keep-warm skipped: unsent keystrokes' "$CAGE/ccage-autock.log"
    ! cap_has "b'[keep-warm]'" || false
}

@test "keep-warm: a five-minute cache tier is skipped with the reason logged, never pinged" {
    export FAKE_TOKENS=150000 FAKE_DEADLINE=9 FAKE_CACHE_TIER=5m FAKE_PRINT_READY=1 \
        CCAGE_AUTOCK_KEEPWARM_INTERVAL_S=3
    export FAKE_EXIT_ON_LOG='keep-warm skipped: cache tier is 5m'
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE FAKE_CACHE_TIER FAKE_PRINT_READY \
        CCAGE_AUTOCK_KEEPWARM_INTERVAL_S FAKE_EXIT_ON_LOG
    [ "$status" -eq 0 ]
    ! cap_has "b'[keep-warm]'" || false
}

@test "--say end to end: a draft after the first prompt holds the message and says why, Enter delivers it, and the hold record leaves with the watcher" {
    conf --say "check the registry"
    export FAKE_TOKENS=150000 FAKE_DEADLINE=6 FAKE_PRINT_READY=1
    # Enter, then keystrokes with no Enter: the first prompt has gone, a draft is open.
    printf 'go\rhalf' > "$BATS_TEST_TMPDIR/stdin.txt"
    export DRIVE_STDIN_FILE="$BATS_TEST_TMPDIR/stdin.txt"
    drive idle "--poll 1 --no-keepwarm"
    [ "$status" -eq 0 ]
    grep -q 'hold: say waits (draft)' "$CAGE/ccage-autock.log"
    ! cap_has "b'check the registry'" || false
    [ -e "$REPO/.ccage-say" ]                           # still queued, not lost
    [ ! -e "$REPO/.ccage-hold" ]                        # the record does not outlive its watcher
    # The same message with the draft sent: typed, and no hold.
    printf 'go\rhalf\r' > "$BATS_TEST_TMPDIR/stdin.txt"
    drive idle "--poll 1 --no-keepwarm"
    unset DRIVE_STDIN_FILE FAKE_TOKENS FAKE_DEADLINE FAKE_PRINT_READY
    [ "$status" -eq 0 ]
    cap_has "b'check the registry'"
    [ ! -e "$REPO/.ccage-say" ]
}

@test "--keepwarm off|on writes the switch, --no-keepwarm is a launch flag, and --status shows both" {
    run conf --keepwarm off
    [ "$status" -eq 0 ]
    [[ "$output" == *"keep-warm OFF"* ]]
    grep -qx 'keepwarm=off' "$REPO/.ccage-autock.conf"
    write_transcript 100000
    run status
    [[ "$output" == *"keep-warm    : off"* ]]
    [[ "$output" == *"control file overrides launch"* ]]
    run conf --keepwarm on
    grep -qx 'keepwarm=on' "$REPO/.ccage-autock.conf"
    run conf --keepwarm sideways
    [ "$status" -eq 2 ]
    rm -f "$REPO/.ccage-autock.conf"
    run bash -c "cd '$REPO' && '$AUTO' --no-keepwarm --status"
    [[ "$output" == *"keep-warm    : off"* ]]
    run status
    [[ "$output" == *"keep-warm    : on"* ]]
}

# ---- Weekly-limit floor (--status) ------------------------------------------
# See docs/WEEKLY-LIMIT-GUARD.md and tests/test_weekly_floor.py (the Watcher
# state-machine unit tests). These cover only what --status surfaces.

@test "--status shows 'weekly floor : off' by default" {
    write_transcript 100000
    run status
    [[ "$output" == *"weekly floor : off"* ]]
}

@test "CCAGE_AUTOCK_WEEKLY_FLOOR env arms the weekly floor" {
    write_transcript 100000
    CCAGE_AUTOCK_WEEKLY_FLOOR=20 run status
    [[ "$output" == *"weekly floor : 20% remaining (armed)"* ]]
}

@test "--weekly-floor flag arms the weekly floor" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --weekly-floor 20 --status"
    [[ "$output" == *"weekly floor : 20% remaining (armed)"* ]]
}

@test "out-of-range weekly floor is disabled with a warning" {
    write_transcript 100000
    run bash -c "cd '$REPO' && '$AUTO' --weekly-floor 150 --status 2>&1"
    [[ "$output" == *"weekly floor 150 out of range (0,100); disabling"* ]]
    [[ "$output" == *"weekly floor : off"* ]]
}

@test "--status reads the rate-limits sensor state and shows remaining percent" {
    write_transcript 100000
    printf '{"seven_day":{"used_percentage":81.5},"ts":%d}\n' "$(date +%s)" \
        > "$CAGE/rate-limits-state.json"
    run bash -c "cd '$REPO' && '$AUTO' --weekly-floor 20 --status"
    [[ "$output" == *"18.5% remaining"* ]]
}

# --------------------------------------------------------------------------
# stop_continuation_guard.sh — the Stop hook that refuses to end an unattended
# turn while work is plainly available. Four triggers; three rest on ground
# truth (plan file, subagent transcripts, watcher state), one on phrase match.
# --------------------------------------------------------------------------

STOPG="$BATS_TEST_DIRNAME/../share/hooks/stop_continuation_guard.sh"

stopg() {   # stopg <json> [extra PATH prefix] [launch-session-id]
    local launch="${3:-}"
    if [ -z "$launch" ]; then
        launch="$(printf '%s' "$1" | sed -n 's/.*"session_id":"\([^"]*\)".*/\1/p')"
    fi
    run bash -c "echo '$1' | CLAUDE_CONFIG_DIR='$CAGE' CCAGE_AUTONOMOUS=1 \
        CLAUDE_CODE_SESSION_ID='$launch' \
        PATH='${2:-}${2:+:}$PATH' bash '$STOPG'"
}

# stopg for a SLOTTED session. CCAGE_SLOT is unset in setup() (a developer's own
# slotted session would otherwise leak in), so it is set explicitly here.
stopg_slot() {   # stopg_slot <json> <slot>
    run bash -c "echo '$1' | CCAGE_SLOT='$2' CLAUDE_CONFIG_DIR='$CAGE' \
        CCAGE_AUTONOMOUS=1 bash '$STOPG'"
}

# stopg for a session whose working directory has MOVED: the payload carries the
# subdirectory Claude cd'd into, while CLAUDE_PROJECT_DIR still names the root.
# That is the measured shape of a `cd` (2026-08-14), not a hypothetical.
stopg_proj() {   # stopg_proj <json> <project-dir>
    run bash -c "echo '$1' | CLAUDE_PROJECT_DIR='$2' CLAUDE_CONFIG_DIR='$CAGE' \
        CCAGE_AUTONOMOUS=1 bash '$STOPG'"
}

# stopg with PATH REPLACED rather than prefixed, for the cases that assert on
# something being ABSENT from PATH.
stopg_with_path() {   # stopg_with_path <json> <full PATH>
    run bash -c "echo '$1' | CLAUDE_CONFIG_DIR='$CAGE' CCAGE_AUTONOMOUS=1 \
        PATH='$2' bash '$STOPG'"
}

# $PATH minus every directory that provides ccage-watch. The UNARMED_PROMISE
# trigger is inert exactly while ccage-watch is missing, so testing that case
# against the developer's real PATH means the test passes only until ccage-watch
# gets installed — which is precisely what happened the day install.sh started
# shipping it. Same non-hermeticity class as the CLAUDE_CONFIG_DIR note above.
path_sans_ccage_watch() {
    local out="" d
    local IFS=:
    for d in $PATH; do
        if [ -z "$d" ]; then continue; fi
        if [ -x "$d/ccage-watch" ]; then continue; fi
        out="${out}${out:+:}$d"
    done
    printf '%s' "$out"
}

# Until 2026-08-11 this asserted SILENCE without the autonomous marker, and it
# went on asserting it after the guard was deliberately extended to attended
# sessions — a test pinning the behaviour that had just been declared wrong. It
# now pins the intended rule: unkept intent is caught in BOTH modes, and the
# reason given must fit the mode it is delivered in (the attended text must not
# claim nobody is watching).
@test "stop-guard: unkept intent is caught WITHOUT the autonomous marker too" {
    run bash -c "echo '{\"session_id\":\"a\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Next I will run the suite.\"}' \
        | env -u CCAGE_AUTONOMOUS CLAUDE_CONFIG_DIR='$CAGE' bash '$STOPG'"
    [ "$status" -eq 2 ]
    [[ "$output" == *"states an action you were about to take"* ]]
    [[ "$output" != *"nobody to prompt you"* ]]
}

@test "stop-guard: the autonomous reason is used when the marker IS set" {
    run bash -c "echo '{\"session_id\":\"a\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Next I will run the suite.\"}' \
        | env CCAGE_AUTONOMOUS=1 CLAUDE_CONFIG_DIR='$CAGE' bash '$STOPG'"
    [ "$status" -eq 2 ]
    [[ "$output" == *"nobody to prompt you"* ]]
}

@test "stop-guard: a clean completion is allowed" {
    stopg "{\"session_id\":\"b\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"The parser is updated and the tests pass.\"}"
    [ -z "$output" ]
}

@test "stop-guard: stopping to ask the user a question is allowed" {
    mkdir -p "$SDIR/c/subagents"
    touch "$SDIR/c/subagents/agent-w1.jsonl"        # without a worker any reply passes, a question or not
    stopg "{\"session_id\":\"c\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"I could do A or B. Which do you want?\"}"
    [ -z "$output" ]
    # Followed by the recommendation, as asked of every question: not the last thing in the reply.
    stopg "{\"session_id\":\"c\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Tested.\\n\\nRelease it now? I recommend yes.\"}"
    [ -z "$output" ]
    # One the reply answers itself asks nobody.
    stopg "{\"session_id\":\"c\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Why was it slow? The loader ran on one core.\"}"
    [[ "$output" == *"SERIALISATION"* ]]
}

@test "stop-guard: UNKEPT_INTENT — states a next action then stops" {
    stopg "{\"session_id\":\"d\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Done with the parser. Next I will run the full suite.\"}"
    [ "$status" -eq 2 ]
    [[ "$output" == *"take that action"* ]]
}

@test "stop-guard: AGENTS_IDLE — live subagents and no work of its own" {
    mkdir -p "$SDIR/e/subagents"
    touch "$SDIR/e/subagents/agent-w1.jsonl"
    stopg "{\"session_id\":\"e\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}"
    [ "$status" -eq 2 ]
    [[ "$output" == *"SERIALISATION"* ]]
}

@test "stop-guard: a STALE subagent transcript does not count as live" {
    mkdir -p "$SDIR/f/subagents"
    touch "$SDIR/f/subagents/agent-w1.jsonl"
    # Backdate past LIVE_WINDOW_S. `touch -d '10 minutes ago'` is GNU-only —
    # BSD touch takes only a full ISO timestamp with -d, which is why
    # CHANGELOG:272 already replaced this idiom once in test_handoff.bats.
    # os.utime takes a relative offset directly and is identical on both.
    python3 -c "import os,sys,time; os.utime(sys.argv[1], (time.time()-600,)*2)" \
        "$SDIR/f/subagents/agent-w1.jsonl"
    stopg "{\"session_id\":\"f\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Everything is finished.\"}"
    [ -z "$output" ]
}

@test "stop-guard: the liveness window comes from CCAGE_STOPGUARD_LIVE_WINDOW_S" {
    # The same 10-minute-old transcript the test above calls stale is live under a longer window.
    mkdir -p "$SDIR/f2/subagents"
    touch "$SDIR/f2/subagents/agent-w1.jsonl"
    python3 -c "import os,sys,time; os.utime(sys.argv[1], (time.time()-600,)*2)" \
        "$SDIR/f2/subagents/agent-w1.jsonl"
    export CCAGE_STOPGUARD_LIVE_WINDOW_S=3600
    stopg "{\"session_id\":\"f2\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Everything is finished.\"}"
    [[ "$output" == *"SERIALISATION"* ]]
}

@test "stop-guard: a bad CCAGE_STOPGUARD_* value is ignored, and the log names the variable" {
    # 60 s old is live under the default 180 s window; a fallback to a negative value would
    # make it stale, so the guard still firing is the fallback to the default.
    mkdir -p "$SDIR/f3/subagents"
    touch "$SDIR/f3/subagents/agent-w1.jsonl"
    python3 -c "import os,sys,time; os.utime(sys.argv[1], (time.time()-60,)*2)" \
        "$SDIR/f3/subagents/agent-w1.jsonl"
    # `inf` parses as a number but has no integer value; it must fall back too, not crash.
    for bad in forever inf; do
        export CCAGE_STOPGUARD_LIVE_WINDOW_S=$bad
        stopg "{\"session_id\":\"f3\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Everything is finished.\"}"
        [[ "$output" == *"SERIALISATION"* ]]
        grep -q "SETTING-IGNORED CCAGE_STOPGUARD_LIVE_WINDOW_S='$bad'" "$CAGE/stop_continuation_guard.log"
    done
}

@test "stop-guard: PLAN_ITEMS_OPEN — claims done while the plan has unticked boxes" {
    printf '# R\n\n### Plan\n- `%s/p.md` governs\n' "$REPO" > "$REPO/RESUME.md"
    printf '# P\n- [x] one\n- [ ] two\n- [ ] three\n' > "$REPO/p.md"
    stopg "{\"session_id\":\"g\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All tasks are complete.\"}"
    [ "$status" -eq 2 ]
    # Since 2026-11-28 the plan's STATE is judged first: open boxes nothing carries.
    [[ "$output" == *"2 open item(s) that nothing carries"* ]]
}

@test "stop-guard: claims done with every box ticked is allowed" {
    printf '# R\n\n### Plan\n- `%s/p.md` governs\n' "$REPO" > "$REPO/RESUME.md"
    printf '# P\n- [x] one\n- [x] two\n' > "$REPO/p.md"
    stopg "{\"session_id\":\"h\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All tasks are complete.\"}"
    [ -z "$output" ]
}

@test "stop-guard: an UNSTRUCTURED plan is unverifiable, never a false block" {
    printf '# R\n\n### Plan\n- `%s/p.md` governs\n' "$REPO" > "$REPO/RESUME.md"
    printf '# P\nJust prose. No checkboxes anywhere.\n' > "$REPO/p.md"
    stopg "{\"session_id\":\"i\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All tasks are complete.\"}"
    [ -z "$output" ]
}

# CCAGE_SLOT (2026-08-14). The trigger's own comment says its source of truth is
# "the same section resume_autoload.sh reads" — but that hook is slot-aware
# (resume_autoload.sh:60-69) and this one was not, so the two disagreed exactly
# when a slot was set. Every case below is DISCRIMINATING: the trunk and slot
# RESUMEs point at plans with different open counts, so reading the wrong file
# produces the wrong verdict rather than the same one by luck.
two_plan_fixtures() {   # trunk.md: $1 open items, slot.md: $2 open items
    local i
    printf '# R\n\n### Plan\n- `%s/trunk.md` governs\n' "$REPO" > "$REPO/RESUME.md"
    printf '# R\n\n### Plan\n- `%s/slot.md` governs\n'  "$REPO" > "$REPO/RESUME.rollout.md"
    printf '# trunk\n- [x] shipped\n' > "$REPO/trunk.md"
    printf '# slot\n- [x] shipped\n'  > "$REPO/slot.md"
    for ((i = 0; i < $1; i++)); do printf -- '- [ ] trunk open %d\n' "$i" >> "$REPO/trunk.md"; done
    for ((i = 0; i < $2; i++)); do printf -- '- [ ] slot open %d\n'  "$i" >> "$REPO/slot.md"; done
}

@test "stop-guard: a slotted session counts ITS OWN RESUME.<slot>.md, not the trunk's" {
    two_plan_fixtures 0 2
    stopg_slot "{\"session_id\":\"s1\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All tasks are complete.\"}" rollout
    [ "$status" -eq 2 ]
    [[ "$output" == *"2 open item(s) that nothing carries"* ]]
    [[ "$output" == *"slot.md"* ]]
    [[ "$output" != *"trunk.md"* ]]
}

@test "stop-guard: a slotted session is NOT blocked by another workstream's open items" {
    two_plan_fixtures 2 0
    stopg_slot "{\"session_id\":\"s2\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All tasks are complete.\"}" rollout
    [ -z "$output" ]
}

@test "stop-guard: an unsafe CCAGE_SLOT falls back to the plain RESUME.md" {
    # Same rule as the wrapper and resume_autoload: ignored, never a path component.
    two_plan_fixtures 3 0
    stopg_slot "{\"session_id\":\"s3\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All tasks are complete.\"}" "../etc"
    [[ "$output" == *"3 open item(s) that nothing carries"* ]]
    [[ "$output" == *"trunk.md"* ]]
}

# THE PROJECT ANCHOR (2026-08-14). The payload's cwd follows Claude's own `cd`
# while CLAUDE_PROJECT_DIR stays at the root — measured with a probe hook fired
# from a subdirectory of this repo. Every path this guard consults lives under
# the PROJECT slug, so keying on cwd switched each trigger off silently after a
# cd, which reads exactly like a clean stop. These pin both directions.
@test "stop-guard: the plan trigger survives a cd into a subdirectory" {
    mkdir -p "$REPO/sub"
    printf '# R\n\n### Plan\n- `%s/p.md` governs\n' "$REPO" > "$REPO/RESUME.md"
    printf '# P\n- [ ] one\n- [ ] two\n' > "$REPO/p.md"
    stopg_proj "{\"session_id\":\"cd1\",\"cwd\":\"$REPO/sub\",\"last_assistant_message\":\"All tasks are complete.\"}" "$REPO"
    [ "$status" -eq 2 ]
    [[ "$output" == *"2 open item(s) that nothing carries"* ]]
}

@test "stop-guard: shape B survives a cd into a subdirectory" {
    mkdir -p "$REPO/sub" "$SDIR/cd2/subagents"
    touch "$SDIR/cd2/subagents/agent-w1.jsonl"
    stopg_proj "{\"session_id\":\"cd2\",\"cwd\":\"$REPO/sub\",\"last_assistant_message\":\"Dispatched the worker.\"}" "$REPO"
    [[ "$output" == *"SERIALISATION"* ]]
}

@test "stop-guard: with no CLAUDE_PROJECT_DIR the payload cwd is the anchor" {
    # The fallback must hold: a hook invoked without the variable still works.
    printf '# R\n\n### Plan\n- `%s/p.md` governs\n' "$REPO" > "$REPO/RESUME.md"
    printf '# P\n- [ ] only one\n' > "$REPO/p.md"
    run bash -c "echo '{\"session_id\":\"cd3\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All tasks are complete.\"}' \
        | env -u CLAUDE_PROJECT_DIR CLAUDE_CONFIG_DIR='$CAGE' CCAGE_AUTONOMOUS=1 bash '$STOPG'"
    [[ "$output" == *"1 open item(s) that nothing carries"* ]]
}

@test "stop-guard: an unset slot still reads the plain RESUME.md" {
    two_plan_fixtures 1 0
    stopg "{\"session_id\":\"s4\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All tasks are complete.\"}"
    [[ "$output" == *"1 open item(s) that nothing carries"* ]]
    [[ "$output" == *"trunk.md"* ]]
}

@test "stop-guard: UNARMED_PROMISE stays inert while ccage-watch is absent" {
    stopg_with_path "{\"session_id\":\"j\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"The job is running in the background. I will let you know when it finishes.\"}" \
        "$(path_sans_ccage_watch)"
    [ -z "$output" ]
}

@test "stop-guard: UNARMED_PROMISE fires once ccage-watch exists and none is armed" {
    mkdir -p "$BATS_TEST_TMPDIR/fakebin"
    printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/fakebin/ccage-watch"
    chmod +x "$BATS_TEST_TMPDIR/fakebin/ccage-watch"
    stopg "{\"session_id\":\"k\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"The job is running in the background. I will let you know when it finishes.\"}" \
        "$BATS_TEST_TMPDIR/fakebin"
    [ "$status" -eq 2 ]
    [[ "$output" == *"ccage-watch arm"* ]]
}

@test "stop-guard: an armed watcher allows the promise" {
    mkdir -p "$BATS_TEST_TMPDIR/fakebin" "$CAGE/watch"
    printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/fakebin/ccage-watch"
    chmod +x "$BATS_TEST_TMPDIR/fakebin/ccage-watch"
    echo '{}' > "$CAGE/watch/w1.json"
    stopg "{\"session_id\":\"l\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"The job is running in the background. I will let you know when it finishes.\"}" \
        "$BATS_TEST_TMPDIR/fakebin"
    [ -z "$output" ]
}

@test "stop-guard: yields after 3 refusals (autonomous) and STAYS yielded (no block/allow cycle)" {
    local msg="{\"session_id\":\"m\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Done. Next I will run the suite.\"}"
    local seen=""
    for _ in 1 2 3 4 5; do
        stopg "$msg"
        if [ "$status" -eq 2 ]; then seen="${seen}B"; else seen="${seen}a"; fi
    done
    # Three refusals (autonomous, 2026-11-28), then permanently quiet. "BBBaB" (a cycle) must fail.
    [ "$seen" = "BBBaa" ]
}

@test "stop-guard: a clean stop re-arms the counter for a later genuine case" {
    local msg="{\"session_id\":\"n\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Done. Next I will run the suite.\"}"
    stopg "$msg"; stopg "$msg"; stopg "$msg"; stopg "$msg"   # exhaust: B B B a
    stopg "{\"session_id\":\"n\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All good here.\"}"
    stopg "$msg"
    [ "$status" -eq 2 ]
}

# --- shape B's two escape valves: a declared serial wait, and a present human -
# Both landed 2026-08-11/13 (471dedf, 4a42ef7) with NO tests, which is the exact
# condition D8 exists for. The failure they answer was MEASURED: shape B fired
# eight times in one session that was correctly sitting out a deliberately
# serial evidence gate, and the pressure contributed to a rushed draft.
#
# The slug is recomputed here with python's rule rather than bash's `${x//\//-}`
# so these tests pin the rule the HOOK uses (every non-alphanumeric becomes "-"),
# not a bash approximation that happens to agree on this tmpdir.

# Slug rule lives in tests/helpers.bash (oracle_slug) — one definition, not five.

@test "stop-guard: a FRESH serial-gate marker stands shape B down" {
    local slug; slug="$(oracle_slug "$REPO")"
    mkdir -p "$CAGE/projects/$slug/sg1/subagents"
    touch "$CAGE/projects/$slug/sg1/subagents/agent-w1.jsonl"
    touch "$CAGE/projects/$slug/sg1/serial-gate"
    stopg "{\"session_id\":\"sg1\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}"
    [ -z "$output" ]
}

@test "stop-guard: a STALE serial-gate marker decays back to blocking" {
    local slug; slug="$(oracle_slug "$REPO")"
    mkdir -p "$CAGE/projects/$slug/sg2/subagents"
    touch "$CAGE/projects/$slug/sg2/subagents/agent-w1.jsonl"
    touch "$CAGE/projects/$slug/sg2/serial-gate"
    # 46 minutes, just past SERIAL_GATE_WINDOW_S (2700s). Set via python for
    # BSD/GNU `touch` portability — the macOS CI leg has no `touch -d '46 min ago'`.
    python3 -c "import os,time,sys;p=sys.argv[1];os.utime(p,(time.time()-2760,)*2)" \
        "$CAGE/projects/$slug/sg2/serial-gate"
    stopg "{\"session_id\":\"sg2\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}"
    [ "$status" -eq 2 ]
    [[ "$output" == *"SERIALISATION"* ]]
}

@test "stop-guard: shape B's refusal names its ways out: the Waiting on line, and the serial-gate marker for a long wait (D15, owner 2026-12-10)" {
    local slug; slug="$(oracle_slug "$REPO")"
    mkdir -p "$CAGE/projects/$slug/sg3/subagents"
    touch "$CAGE/projects/$slug/sg3/subagents/agent-w1.jsonl"
    stopg "{\"session_id\":\"sg3\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}"
    [ "$status" -eq 2 ]
    [[ "$output" == *"Waiting on <worker>"* ]]
    [[ "$output" == *"touch "*"sg3/serial-gate"* ]]
}

@test "stop-guard: a human typing recently lowers the block limit to 2 (attended), never switches shape B off" {
    local slug; slug="$(oracle_slug "$REPO")"
    mkdir -p "$CAGE/projects/$slug/sg4/subagents"
    touch "$CAGE/projects/$slug/sg4/subagents/agent-w1.jsonl"
    # A genuinely TYPED turn: type=user AND origin.kind=human, timestamped now.
    python3 - "$CAGE/projects/$slug/sg4.jsonl" <<'PY'
import datetime, json, sys
now = datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z")
open(sys.argv[1], "w").write(json.dumps({
    "type": "user", "origin": {"kind": "human"},
    "promptSource": "typed", "timestamp": now}) + "\n")
PY
    local seen=""
    for _ in 1 2 3; do
        stopg "{\"session_id\":\"sg4\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}"
        if [ "$status" -eq 2 ]; then seen="${seen}B"; else seen="${seen}a"; fi
    done
    # Owner 28 Nov 2026: shape B fires for a present user too; presence only means 2 pushes, not 3.
    [ "$seen" = "BBa" ]
}

@test "stop-guard: an INJECTED user turn is not a present human (shape B still fires)" {
    local slug; slug="$(oracle_slug "$REPO")"
    mkdir -p "$CAGE/projects/$slug/sg5/subagents"
    touch "$CAGE/projects/$slug/sg5/subagents/agent-w1.jsonl"
    # Same shape MINUS the human origin marker — hook feedback, teammate messages
    # and system reminders all arrive as type=user and must not read as presence.
    python3 - "$CAGE/projects/$slug/sg5.jsonl" <<'PY'
import datetime, json, sys
now = datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z")
open(sys.argv[1], "w").write(json.dumps({
    "type": "user", "timestamp": now, "content": "system reminder"}) + "\n")
PY
    stopg "{\"session_id\":\"sg5\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}"
    [ "$status" -eq 2 ]
}

# --- ccage-auto's OWN keystrokes are not a present human (Task 9, 2026-08-16) -
# The pty write ccage-auto uses to inject a nudge/poke/resume prompt is
# indistinguishable from real typing: MEASURED against a real transcript
# (~/.claude-proj/projects/-home-user-dev-proj/
# ad2baf5d-8082-4ad4-99f8-e3e6529dc0e1.jsonl), the 21:54:19.719Z resume prompt
# carries origin: {"kind": "human"}, promptSource: "typed" -- the exact shape
# sg4 above treats as a present human. Watcher._type() leaves a
# <slug>[.<slot>].injected marker the guard subtracts.

@test "stop-guard: ccage-auto's own injected keystroke is not read as the user typing" {
    local slug; slug="$(oracle_slug "$REPO")"
    mkdir -p "$CAGE/projects/$slug/sg6/subagents" "$CAGE/stop_guard_state"
    touch "$CAGE/projects/$slug/sg6/subagents/agent-w1.jsonl"
    # Same shape as sg4 (a genuinely typed turn) -- ONLY the fresh .injected
    # marker distinguishes this from a real human present at the keyboard.
    python3 - "$CAGE/projects/$slug/sg6.jsonl" <<'PY'
import datetime, json, sys
now = datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z")
open(sys.argv[1], "w").write(json.dumps({
    "type": "user", "origin": {"kind": "human"},
    "promptSource": "typed", "timestamp": now}) + "\n")
PY
    touch "$CAGE/stop_guard_state/$slug.injected"
    local seen=""
    for _ in 1 2 3; do
        stopg "{\"session_id\":\"sg6\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}"
        if [ "$status" -eq 2 ]; then seen="${seen}B"; else seen="${seen}a"; fi
    done
    # The injection is not a human: the autonomous limit (3) holds.
    [ "$seen" = "BBB" ]
}

# SLOT COLLISION (Risk 1, 2026-08-16). CCAGE_SLOT lets several sessions run
# concurrently against the SAME project, so the SAME project slug. An unscoped
# marker would be shared by every slot -- one slot's injection would mask
# another slot's genuinely typed turn. This plants the marker at the UNSCOPED
# path an unfixed writer (or an unslotted session) would use, then reads it
# from a DIFFERENT, slotted session: the scoped reader must not find it.
@test "stop-guard: an unscoped injection marker does not mask a slotted session's own typing" {
    local slug; slug="$(oracle_slug "$REPO")"
    mkdir -p "$CAGE/projects/$slug/sg7/subagents" "$CAGE/stop_guard_state"
    touch "$CAGE/projects/$slug/sg7/subagents/agent-w1.jsonl"
    touch "$CAGE/stop_guard_state/$slug.injected"
    python3 - "$CAGE/projects/$slug/sg7.jsonl" <<'PY'
import datetime, json, sys
now = datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z")
open(sys.argv[1], "w").write(json.dumps({
    "type": "user", "origin": {"kind": "human"},
    "promptSource": "typed", "timestamp": now}) + "\n")
PY
    local seen=""
    for _ in 1 2 3; do
        stopg_slot "{\"session_id\":\"sg7\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}" b
        if [ "$status" -eq 2 ]; then seen="${seen}B"; else seen="${seen}a"; fi
    done
    # The unscoped marker must not mask the slot's own typing: attended, limit 2.
    [ "$seen" = "BBa" ]
}

# The other direction: a slot's OWN scoped marker must still be found -- the
# fix must not overshoot into "no marker is ever consulted".
@test "stop-guard: a slot's own injection IS still recognised via its own scoped marker" {
    local slug; slug="$(oracle_slug "$REPO")"
    mkdir -p "$CAGE/projects/$slug/sg8/subagents" "$CAGE/stop_guard_state"
    touch "$CAGE/projects/$slug/sg8/subagents/agent-w1.jsonl"
    python3 - "$CAGE/projects/$slug/sg8.jsonl" <<'PY'
import datetime, json, sys
now = datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z")
open(sys.argv[1], "w").write(json.dumps({
    "type": "user", "origin": {"kind": "human"},
    "promptSource": "typed", "timestamp": now}) + "\n")
PY
    touch "$CAGE/stop_guard_state/$slug.b.injected"
    local seen=""
    for _ in 1 2 3; do
        stopg_slot "{\"session_id\":\"sg8\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Dispatched the worker.\"}" b
        if [ "$status" -eq 2 ]; then seen="${seen}B"; else seen="${seen}a"; fi
    done
    # The slot's own marker is found: not a human, limit 3.
    [ "$seen" = "BBB" ]
}

# SLUG AGREEMENT (Risk 2, 2026-08-16). The writer (Watcher._type, cwd_slug())
# and the reader (user_recently_typed()'s module-level `slug`) compute the
# marker's basename with two SEPARATELY WRITTEN expressions -- byte-identical
# today by coincidence, not by a shared definition. oracle_slug is this
# suite's already-established stand-in for the READER's rule (~15 existing
# tests already depend on it tracking the hook, so a reader-side drift is
# already caught elsewhere); this compares the WRITER's actual function
# against it directly, which nothing else in the suite does.
@test "stop-guard: ccage-auto's cwd_slug() agrees with the reader's slug rule (direct comparison)" {
    local paths=(
        "/home/user/my.repo" "/home/user/my_repo" "/home/user/my-repo"
        "/home/user/a repo (2)" "/tmp/a+b~c"
    )
    local p writer reader
    for p in "${paths[@]}"; do
        writer="$(python3 -c "
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader('ccage_auto', '$AUTO')
spec = importlib.util.spec_from_loader('ccage_auto', loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
print(m.cwd_slug(sys.argv[1]))
" "$p")"
        reader="$(oracle_slug "$p")"
        [ "$writer" = "$reader" ]
    done
}

# --- UNARMED_PROMISE keys on a FACT, not only on wording (2026-08-13) --------
# Correction B asked for "a background job is running and no watcher is armed";
# what shipped needed a promise SENTENCE, so a silent turn-end over a live job
# fired nothing. These pin the fact path. The tasks dir the guard reads is
# <tmp>/claude-<uid>/<cwd-slug>/<session>/tasks/<id>.output, and a finished job
# carries a literal "[exited with code N]".

# The tasks dir, computed by the SAME rule the hook uses rather than by a shell
# approximation of it. `dirname "$(mktemp -u)"` was the first version and it
# failed on macOS only: python's tempfile.gettempdir() and the shell's view of
# $TMPDIR disagree there ($TMPDIR carries a trailing slash, and /var is a symlink
# to /private/var — hazard-table row one). Same defect class as the slug bug
# fixed earlier the same day: a test that re-derives a rule instead of asking for
# it agrees with the implementation only where the environment is forgiving.
tasks_dir() {   # tasks_dir <session>
    python3 -c "import os,re,sys,tempfile
print(os.path.join(tempfile.gettempdir(), 'claude-%d' % os.getuid(),
                   re.sub(r'[^A-Za-z0-9]', '-', sys.argv[1]), sys.argv[2], 'tasks'))" \
        "$REPO" "$1"
}

bgjob() {   # bgjob <session> <id> <body>
    local d; d="$(tasks_dir "$1")"
    mkdir -p "$d"; printf '%s' "$3" > "$d/$2.output"
}

# The trigger is inert unless ccage-watch is on PATH, so these STUB it the same
# way the UNARMED_PROMISE tests above do. The first version used the real
# installed binary via `command -v` — which passes on a developer box and fails
# in CI, where ccage is not installed at all. A test that depends on the host
# having the product installed is not testing the product.
fakewatch() {
    mkdir -p "$BATS_TEST_TMPDIR/fakebin"
    printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/fakebin/ccage-watch"
    chmod +x "$BATS_TEST_TMPDIR/fakebin/ccage-watch"
    printf '%s' "$BATS_TEST_TMPDIR/fakebin"
}

@test "stop-guard: a live background job with no watcher armed is caught" {
    bgjob bg1 job-a 'still going...'
    stopg "{\"session_id\":\"bg1\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All done here.\"}" \
        "$(fakewatch)"
    [ "$status" -eq 2 ]
    [[ "$output" == *"background job"* ]]
}

# The harness's own list of running tasks (Stop payload `background_tasks`). No
# test fed it until 2026-11-22, when five idle agent-team teammates in it made
# every unwatched stop demand a watcher. A shell task must still be caught.
@test "stop-guard: payload tasks: a running shell task is caught, an idle teammate is not" {
    stopg "{\"session_id\":\"pt1\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All done here.\",\"background_tasks\":[{\"id\":\"b1\",\"type\":\"shell\",\"status\":\"running\"}]}" \
        "$(fakewatch)"
    [[ "$output" == *"1 background job(s) still running (b1)"* ]]
    stopg "{\"session_id\":\"pt2\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All done here.\",\"background_tasks\":[{\"id\":\"t1\",\"type\":\"teammate\",\"status\":\"running\"}]}" \
        "$(fakewatch)"
    [ -z "$output" ]
    grep -q "src=payload agents=0 jobs=0 kinds=teammate:1" "$CAGE/stop_continuation_guard.log"
}

@test "stop-guard: a FINISHED background job is not a reason to block" {
    bgjob bg2 job-b 'output...
[exited with code 0]'
    stopg "{\"session_id\":\"bg2\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All done here.\"}" \
        "$(fakewatch)"
    [ -z "$output" ]
}

# A job stopped with TaskStop is marked `[killed]`, never `[exited with code N]`.
# Both readers keyed on the exit form alone, so every deliberately-stopped job
# stayed "running" for the rest of the session: this guard demanded a watcher for
# it on every later turn (observed twice consecutively, with pgrep proving nothing
# was alive) and the supervisor never saw it land. Measured in a live tasks dir:
# the stopped files held exactly "\n[killed]\n" at 10 bytes.
@test "stop-guard: a TaskStop-killed job has ended, and is not a reason to block" {
    bgjob bg2k job-k '
[killed]
'
    stopg "{\"session_id\":\"bg2k\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All done here.\"}" \
        "$(fakewatch)"
    [ -z "$output" ]
}

@test "stop-guard: a job with NO terminal marker is still live (the fix did not blunt it)" {
    # The other half. Widening the marker set until the trigger never fires would
    # pass the test above and destroy the guard -- this pins the opposite case.
    bgjob bg2l job-l 'killed the process, still working on it'
    stopg "{\"session_id\":\"bg2l\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All done here.\"}" \
        "$(fakewatch)"
    [ "$status" -eq 2 ]
    [[ "$output" == *"background job"* ]]
}

@test "stop-guard: no tasks dir at all fails open" {
    stopg "{\"session_id\":\"bg3\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All done here.\"}" \
        "$(fakewatch)"
    [ -z "$output" ]
}

@test "stop-guard: jobs are read from the LAUNCH session id, not the payload's" {
    bgjob launch-id job-a 'still going...'
    stopg "{\"session_id\":\"current-id\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}" \
        "$(fakewatch)" "launch-id"
    [[ "$output" == *"background job"* ]]
}

@test "stop-guard: a job quiet for over 3 minutes still counts as running" {
    bgjob bgq job-b 'quiet but alive'
    # A fixed calendar-date touch drifts stale past STALE_JOB_S (24h) depending
    # on when the suite runs -- the literal date first written here was already
    # 27h old the day it was written, so the test failed on its own fixture.
    # Relative os.utime instead: comfortably past the old LIVE_WINDOW_S (180s),
    # nowhere near STALE_JOB_S (86400s). Same age-it-relatively idiom as the
    # STALE-subagent-transcript test above, which uses it because `touch -d` is
    # GNU-only. (`touch -t` is POSIX and portable -- it was not the problem
    # here; wall-clock drift was.)
    python3 -c "import os,sys,time; os.utime(sys.argv[1], (time.time()-3600,)*2)" \
        "$(tasks_dir bgq)/job-b.output"
    stopg "{\"session_id\":\"bgq\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}" \
        "$(fakewatch)"
    [[ "$output" == *"background job"* ]]
}

@test "stop-guard: parked record is written on a clean stop" {
    stopg "{\"session_id\":\"sess-p1\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Committed and pushed.\"}"
    [ -f "$CAGE/stop_guard_state/sess-p1.parked" ]
    run python3 -c "import json;d=json.load(open('$CAGE/stop_guard_state/sess-p1.parked'));print(d['session_id'],d['project'])"
    [[ "$output" == "sess-p1 $REPO" ]]
}

@test "stop-guard: parked record reads the scratchpad from the CURRENT session, tasks from the LAUNCH one" {
    # The discriminating test. Both directories exist; only one holds the live
    # log. Keying both on the launch id (as the first draft of this plan did)
    # reads the STALE scratchpad and misses the running job entirely, which is
    # the original bug wearing a different hat. Measured on the real session:
    # tasks/ lived under 425d989b, the live scratchpad under ad2baf5d.
    local root; root="$(dirname "$(tasks_dir launch-id)")"
    mkdir -p "$root/scratchpad" "$(dirname "$root")/current-id/scratchpad"
    printf 'stale' > "$root/scratchpad/old.log"
    printf '0123456789' > "$(dirname "$root")/current-id/scratchpad/live.log"
    bgjob launch-id job-x 'running'
    stopg "{\"session_id\":\"current-id\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}" \
        "$(fakewatch)" "launch-id"
    run python3 -c "import json;d=json.load(open('$CAGE/stop_guard_state/current-id.parked'));\
print(sorted(p['path'].split('/')[-1] for p in d['logs']), d['jobs'])"
    [[ "$output" == *"live.log"* ]]
    [[ "$output" != *"old.log"* ]]
    [[ "$output" == *"job-x"* ]]
}

@test "stop-guard: parked record snapshots detached scratchpad logs with sizes" {
    local sp; sp="$(dirname "$(tasks_dir sess-p2)")/scratchpad"
    mkdir -p "$sp"
    printf '0123456789' > "$sp/sweep.log"
    stopg "{\"session_id\":\"sess-p2\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}"
    run python3 -c "import json;d=json.load(open('$CAGE/stop_guard_state/sess-p2.parked'));print([l['size'] for l in d['logs'] if l['path'].endswith('sweep.log')])"
    [[ "$output" == "[10]" ]]
}

@test "stop-guard: parked record — an unwritable state dir never blocks the stop" {
    mkdir -p "$CAGE/stop_guard_state"
    chmod 500 "$CAGE/stop_guard_state" 2>/dev/null || skip "cannot chmod"
    stopg "{\"session_id\":\"sess-p3\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Done.\"}"
    chmod 700 "$CAGE/stop_guard_state"
    [ "$status" -eq 0 ]
}

@test "stop-guard: an empty output with no exit marker is not a running job" {
    bgjob bgempty job-e ''
    stopg "{\"session_id\":\"bgempty\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}" \
        "$(fakewatch)"
    [[ "$output" != *"background job"* ]]
}

@test "stop-guard: a job with an exit marker is finished, however fresh" {
    bgjob bge job-c 'done
[exited with code 0]'
    stopg "{\"session_id\":\"bge\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}" \
        "$(fakewatch)"
    [[ "$output" != *"background job"* ]]
}

# --- trigger 6: work CI has never seen (2026-08-13) --------------------------

# A repo with CI configured, a real upstream, and <n> commits the remote has
# never seen. The upstream matters: a repo with NO remote cannot be pushed
# anywhere, so the guard correctly stays silent there — the first version of
# this fixture omitted it and the test failed for that reason, not a code bug.
mkrepo_with_ci() {   # mkrepo_with_ci <n-unpushed-commits>
    local r="$REPO/gitci" o="$REPO/gitci-origin"
    rm -rf "$r" "$o"; mkdir -p "$r/.github/workflows"
    git init -q --bare "$o"
    printf 'on: push\n' > "$r/.github/workflows/ci.yml"
    git -C "$r" init -q
    git -C "$r" config user.email t@t; git -C "$r" config user.name t
    git -C "$r" add -A; git -C "$r" commit -qm base
    git -C "$r" branch -M main
    git -C "$r" remote add origin "$o"
    git -C "$r" push -q -u origin main
    local i; for i in $(seq 1 "$1"); do
        printf '%s\n' "$i" > "$r/f$i"; git -C "$r" add -A
        git -C "$r" commit -qm "c$i"
    done
    printf '%s' "$r"
}

@test "stop-guard: a big unpushed backlog on a CI repo is flagged" {
    local r; r="$(mkrepo_with_ci 12)"
    stopg "{\"session_id\":\"ci1\",\"cwd\":\"$r\",\"last_assistant_message\":\"All done here.\"}"
    [ "$status" -eq 2 ]
    [[ "$output" == *"never been pushed"* ]]
}

@test "stop-guard: ordinary WIP under the threshold is not flagged" {
    local r; r="$(mkrepo_with_ci 3)"
    stopg "{\"session_id\":\"ci2\",\"cwd\":\"$r\",\"last_assistant_message\":\"All done here.\"}"
    [ -z "$output" ]
}

@test "stop-guard: a repo with no CI config is never flagged" {
    local r; r="$(mkrepo_with_ci 12)"; rm -rf "$r/.github"
    stopg "{\"session_id\":\"ci3\",\"cwd\":\"$r\",\"last_assistant_message\":\"All done here.\"}"
    [ -z "$output" ]
}

@test "stop-guard: naming what you wait on beats the unpushed trigger" {
    local r; r="$(mkrepo_with_ci 12)"
    stopg "{\"session_id\":\"ci4\",\"cwd\":\"$r\",\"last_assistant_message\":\"I am waiting on your merge decision.\"}"
    [ -z "$output" ]
}

@test "unit: write_guard_settings registers the Stop hook alongside the ask guard" {
    run python3 - "$AUTO" "$SDIR" <<'PY'
import importlib.machinery, importlib.util, json, sys
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
d = json.load(open(m.write_guard_settings(sys.argv[2])))
assert "Stop" in d["hooks"], d
cmd = d["hooks"]["Stop"][0]["hooks"][0]["command"]
assert cmd.endswith("stop_continuation_guard.sh"), cmd
assert d["hooks"]["Stop"][0]["hooks"][0]["asyncRewake"] is True, d   # a refusal must not hold back the turn's message
assert "AskUserQuestion" == d["hooks"]["PreToolUse"][0]["matcher"], d
print("ok")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *"ok"* ]]
}

@test "stop-guard: MODE=off still records the facts, it only silences the verdict" {
    # Raised in review: `off` used to skip write_parked(), so anyone quieting
    # the refusals silently lost the supervisor that depends on the record.
    bgjob offrec job-o 'running'
    run bash -c "echo '{\"session_id\":\"offrec\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}' \
        | CLAUDE_CONFIG_DIR='$CAGE' CCAGE_AUTONOMOUS=1 CLAUDE_CODE_SESSION_ID=offrec \
          CCLAUDE_STOPGUARD_MODE=off PATH='$(fakewatch):$PATH' bash '$STOPG'"
    [ "$status" -eq 0 ]
    [[ "$output" != *"background job"* ]]          # verdict silenced
    [ -f "$CAGE/stop_guard_state/offrec.parked" ]  # facts still recorded
}

@test "stop-guard: plan items declared blocked or parked are not counted" {
    mkdir -p "$REPO/plans"
    cat > "$REPO/plans/p.md" <<'PLAN'
- [ ] **BLOCKED on the user — deletions.** Irreversible; needs a decision (D12).
- [ ] **PARKED by the user 2026-08-13** — classification pass (D13).
- [ ] Wire the new predicate into the poke text.
PLAN
    printf '### Plan\n- ACTIVE: `plans/p.md`\n' > "$REPO/RESUME.md"
    stopg "{\"session_id\":\"sess-pi\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All work is complete.\"}"
    [[ "$output" == *"1 open item(s) that nothing carries"* ]]
    [[ "$output" == *"Wire the new predicate"* ]]
}

@test "stop-guard: a plan whose open items are ALL blocked allows the stop" {
    mkdir -p "$REPO/plans"
    cat > "$REPO/plans/p2.md" <<'PLAN'
- [ ] **BLOCKED on the user — deletions** (D12).
- [ ] **PARKED by the user 2026-08-13** — classification pass (D13).
PLAN
    printf '### Plan\n- ACTIVE: `plans/p2.md`\n' > "$REPO/RESUME.md"
    stopg "{\"session_id\":\"sess-pi2\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All work is complete.\"}"
    # No refusal of any kind (the old '!= *unticked*' passed vacuously once the wording changed).
    [ -z "$output" ]
}

@test "stop-guard: ordinary vocabulary does not suppress a genuinely open item" {
    # Review demonstrated an unanchored word list silently dropped all four of
    # these. Suppressing real work is the wrong failure direction: this signal
    # may keep the supervisor awake, never send it to sleep.
    mkdir -p "$REPO/plans"
    cat > "$REPO/plans/p3.md" <<'PLAN'
- [ ] Implement deferred loading for the image gallery.
- [ ] Rename the parked-domain feature flag.
- [ ] Fix the awaiting a response race in the poller.
- [ ] Document what blocked on I/O means here.
PLAN
    printf '### Plan\n- ACTIVE: `plans/p3.md`\n' > "$REPO/RESUME.md"
    stopg "{\"session_id\":\"sess-pi3\",\"cwd\":\"$REPO\",\"last_assistant_message\":\"All work is complete.\"}"
    [[ "$output" == *"4 open item(s) that nothing carries"* ]]
}

@test "stop-guard: stop_hook_active is logged, never obeyed (another hook's block must not switch this one off)" {
    bgjob launch-id job9 'still going...'
    stopg "{\"session_id\":\"sess-sha\",\"stop_hook_active\":true,\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}" \
        "$(fakewatch)" "launch-id"
    [ "$status" -eq 2 ]
    grep -q "stop_hook_active=1" "$CAGE/stop_continuation_guard.log"
}

@test "stop-guard: stop_hook_active still writes the parked record" {
    stopg "{\"session_id\":\"sess-shb\",\"stop_hook_active\":true,\"cwd\":\"$REPO\",\"last_assistant_message\":\"Summarised.\"}"
    [ -f "$CAGE/stop_guard_state/sess-shb.parked" ]
}

@test "supervisor: does not poke before the idle window elapses" {
    write_parked_record sess '{"jobs":[],"logs":[]}'
    # FAKE_TOKENS well under the default soft line: the supervisor only acts in
    # NORMAL, so occupancy must never cross soft during the run.
    export FAKE_TOKENS=50000 FAKE_DEADLINE=2 CCAGE_AUTOCK_SUPERVISOR_IDLE=5
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    ! cap_has "b'[supervisor]'" || false
}

@test "supervisor: pokes exactly once after the idle window, and never again" {
    write_parked_record sess '{"jobs":[],"logs":[]}'
    export FAKE_TOKENS=50000 FAKE_DEADLINE=6 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    cap_has "b'[supervisor]'"
    grep -q "poking once" "$CAGE/ccage-autock.log"
    # Typed once, not once per poll after the idle line is crossed.
    python3 -c "import sys; sys.exit(0 if open('$CAP','rb').read().count(b'[supervisor]') == 1 else 1)"
}

@test "supervisor: never fires without a parked record (fail-open)" {
    export FAKE_TOKENS=50000 FAKE_DEADLINE=6 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    ! cap_has "b'[supervisor]'" || false
}

@test "supervisor: ladder escalates once, and opens the circuit rather than nag when nothing confirms" {
    # The discriminating test for the below-soft trap: occupancy stays under
    # soft for the ENTIRE run (a supervisor-driven cycle never has it any
    # other way), so if the escalation's nudge cycle were cancelled by the
    # ordinary below-soft branch, "cancelling nudge cycle" would appear in the
    # log and the circuit would open having typed the checkpoint request but
    # given the model no real chance to act on it.
    write_parked_record sess '{"jobs":[{"id":"job-x","size":5}],"logs":[]}'
    export FAKE_TOKENS=50000 FAKE_DEADLINE=10 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=2
    export FAKE_EXIT_ON_LOG='circuit open'   # end on the asserted condition, not the timer
    drive idle "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    [ "$status" -eq 0 ]
    cap_has "b'[supervisor]'"                                    # rung 1: the poke
    cap_has "b'job-x'"                                           # _sup_detail named the job (schema fix)
    cap_has "b'auto-checkpoint'"                                 # rung 2: the escalation nudge
    grep -q "still idle after the poke" "$CAGE/ccage-autock.log"
    grep -q "no confirmation or activity after the escalation" "$CAGE/ccage-autock.log"
    grep -q "circuit open" "$CAGE/ccage-autock.log"
    ! grep -q "cancelling nudge cycle" "$CAGE/ccage-autock.log" || false  # never the below-soft trap
    ! cap_has "b'/clear'" || false                                        # never confirmed, so never cleared
    # armed exactly once -- not re-typed while NUDGED
    python3 -c "import sys; sys.exit(0 if open('$CAP','rb').read().count(b'auto-checkpoint') == 1 else 1)"
}

@test "supervisor: a confirmed escalation stands down WITHOUT clearing when it will close the session" {
    # The success path for the same fix: confirming (echoing the sentinel,
    # touching RESUME.md) after the escalation nudge must reach the end of the
    # ladder, proving sup_driving suppresses ONLY the below-soft cancellation
    # and leaves _confirmed() untouched.
    #
    # 0.19.0 changed what "the end of the ladder" IS here. The confirmation
    # makes _maybe_mark_done write the stand-down marker, and with the default
    # --exit-on-done that marker CLOSES the session -- so no /clear is typed at
    # all. Before 0.19.0 one was, and the resume prompt went with it, because
    # the old _do_clear typed both synchronously in this poll. Once the resume
    # moved to a later poll (rotation-confirmed), the marker written one line
    # earlier ended the loop first: the /clear was typed and then silently
    # abandoned, every time. Typing a clear into a session about to receive
    # /exit is pure risk -- a queued clear racing the exit -- for a session the
    # next launch starts fresh anyway. The --no-exit-on-done sibling below
    # covers the case where the session lives on and the clear DOES belong.
    write_parked_record sess '{"jobs":[],"logs":[]}'
    # ONE tunable gates TWO windows: how long after the poke before the
    # escalation arms, AND how long the armed escalation waits before giving up.
    # At 2s that left the confirm path a 2-second race against give-up, which a
    # loaded runner loses -- CI run 31952616954 went red on BOTH bash legs
    # (ubuntu and macOS) while both zsh legs passed and a local Linux bash run
    # was green, which is the signature of a race, not a portability bug.
    # Widened so the confirm has real room; the give-up path is covered by its
    # own test above, which does not depend on this margin.
    export FAKE_TOKENS=50000 FAKE_DEADLINE=30 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=6
    export FAKE_EXIT_ON_LOG='standing down without clearing'   # end on the asserted condition, not the timer
    drive idle_then_confirm "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    [ "$status" -eq 0 ]
    cap_has "b'[supervisor]'"
    cap_has "b'auto-checkpoint'"
    grep -q "checkpoint confirmed" "$CAGE/ccage-autock.log"
    grep -q "wrote .ccage-session-done" "$CAGE/ccage-autock.log"
    grep -q "standing down without clearing" "$CAGE/ccage-autock.log"
    # The invariant, stated as an assertion: no /clear was typed, so there is no
    # cleared-but-uninstructed session to strand. Neither half may appear.
    ! cap_has "b'/clear'" || false
    ! cap_has "b'Resume the task from RESUME.md'" || false
    ! grep -q "cancelling nudge cycle" "$CAGE/ccage-autock.log" || false
    ! grep -q "circuit open" "$CAGE/ccage-autock.log" || false
}

@test "supervisor: a confirmed escalation DOES clear and resume with --no-exit-on-done" {
    # The other half of the contract above. Here the stand-down leaves the
    # claude session RUNNING for the user, so the clear+resume is the right
    # ending and must still happen -- and the resume must be typed BEFORE the
    # watcher stands down, or the user is left in a wiped session that was told
    # nothing. That ordering is the whole point of the done-marker block's
    # CLEARING branch; without it the "standing down" break swallows the cycle.
    write_parked_record sess '{"jobs":[],"logs":[]}'
    export FAKE_TOKENS=50000 FAKE_DEADLINE=30 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=6
    export FAKE_EXIT_ON_LOG='standing down; no more nudges/clears'   # end on the asserted condition, not the timer
    drive idle_then_confirm "--no-exit-on-done --soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    [ "$status" -eq 0 ]
    cap_has "b'/clear'"
    cap_has "b'Resume the task from RESUME.md'"
    grep -q "wrote .ccage-session-done" "$CAGE/ccage-autock.log"
    grep -q "resumed before standing down" "$CAGE/ccage-autock.log"
    grep -q "standing down; no more nudges/clears" "$CAGE/ccage-autock.log"
}

@test "supervisor: the circuit stays open until the transcript grows with real work, then pokes again" {
    write_parked_record sess '{"jobs":[],"logs":[]}'
    # The longest chain in the file: poke -> escalate -> give up -> circuit open
    # -> real work lands -> episode reset -> poke again. That is ~8s of a 15s
    # deadline, and every step can slip under load. Widened after test 123 went
    # red on both bash CI legs for exactly that reason (see its comment); this
    # one passed, but it is the same class and a silent flake costs a full CI
    # round-trip each time it bites.
    export FAKE_TOKENS=50000 FAKE_DEADLINE=24 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=2
    # End on the asserted condition, not the timer. The condition here is the
    # SECOND poke -- the episode-reset log line lands before it, so exiting
    # there would cut off the very poke this test counts.
    export FAKE_EXIT_ON='[supervisor]' FAKE_EXIT_ON_N=2
    drive idle_then_work "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    [ "$status" -eq 0 ]
    grep -q "circuit open" "$CAGE/ccage-autock.log"
    grep -q "work resumed, episode reset" "$CAGE/ccage-autock.log"
    # poked at least twice: once before the circuit opened, once after reset
    python3 -c "import sys; sys.exit(0 if open('$CAP','rb').read().count(b'[supervisor]') >= 2 else 1)"
}

# --- Task 7: job-aware suppression ------------------------------------------
#
# The plan's own snippets name launch_fake_session/start_autock/refute_typed,
# none of which exist (Global Constraints). Rewritten against drive/cap_has/
# write_parked_record, following the idiom of the Task 5/6 tests above. A
# background WRITER subshell (never `drive` itself backgrounded -- `run`
# inside a backgrounded subshell loses $status/$output to the parent) grows a
# log file concurrently so _job_state's two-sample growing/landed transition
# can be exercised for real instead of faked with a single append.

# A watch spec the supervisor accepts as THIS session's live declaration: it
# names this session's RESUME file, carries a ttl and a past armed_epoch, and
# $1 is its pid. `$$` (the bats process) stays alive for the whole test.
write_watch_spec() {
    mkdir -p "$CAGE/watch"
    python3 - "$CAGE/watch/w1.json" "$1" <<'PY'
import json, sys, time
json.dump({"id": "w1", "cwd": "/p", "resume_file": "RESUME.md", "cond": "false",
           "ttl": 86400, "armed_epoch": time.time(), "pid": int(sys.argv[2])},
          open(sys.argv[1], "w"))
PY
}

@test "supervisor: jobs still growing with a watcher armed stay silent" {
    local log="$BATS_TEST_TMPDIR/sweep.log"; printf '0123456789' > "$log"
    write_parked_record sess "{\"logs\":[{\"path\":\"$log\",\"size\":10}]}"
    write_watch_spec $$
    # Keeps growing for the WHOLE run -- a single pre-append would stall after
    # one poll and (correctly) read as landed, which is a different test below.
    # Writes faster than the 1s poll and outlives FAKE_DEADLINE with a wide
    # margin (9s of writing against a 4s deadline): a tight margin here was
    # measured to race the watcher's own shutdown-tail poll against the
    # writer's last append, producing a spurious one-off "landed" read.
    ( for _i in $(seq 1 30); do sleep 0.3; printf 'x' >> "$log"; done ) &
    local writer=$!
    export FAKE_TOKENS=50000 FAKE_DEADLINE=4 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    kill "$writer" 2>/dev/null || true; wait "$writer" 2>/dev/null || true
    [ "$status" -eq 0 ]
    ! cap_has "b'[supervisor]'" || false
}

@test "supervisor: jobs growing with NO watcher armed get one poke" {
    local log="$BATS_TEST_TMPDIR/sweep2.log"; printf '0123456789' > "$log"
    write_parked_record sess "{\"logs\":[{\"path\":\"$log\",\"size\":10}]}"
    printf 'more output' >> "$log"
    export FAKE_TOKENS=50000 FAKE_DEADLINE=6 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    cap_has "b'[supervisor]'"
    cap_has "b'ccage-watch arm'"
}

@test "supervisor: jobs that landed are reported by name, even with a watcher armed" {
    local log="$BATS_TEST_TMPDIR/sweep3.log"; printf '0123456789' > "$log"
    write_parked_record sess "{\"logs\":[{\"path\":\"$log\",\"size\":10}]}"
    write_watch_spec $$
    printf 'final output' >> "$log"          # grew, then stops
    export FAKE_TOKENS=50000 FAKE_DEADLINE=8 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    cap_has "b'sweep3.log'"
}

# --- Task 6/7 interaction (found while implementing, not in the plan text) --
#
# The plan's own _supervise snippet special-cases "landed" with an
# UNCONDITIONAL return, whether or not it pokes. That makes Task 6's whole
# ladder (escalate -> circuit-open -> stand-down record) UNREACHABLE for a
# landed job -- not "probably fine, a restart wouldn't help" as the plan
# speculates, but a silent, permanent dead end that breaks Task 6's own
# termination guarantee ("a wedged session costs one poke, one restart, then
# silence") for precisely the state most likely to mean a human is waiting on
# an unread answer. It also means a job that lands AFTER an earlier, less
# specific poke already spent sup_pokes never gets its own informative poke
# at all -- silently absorbed, not even escalated.

@test "supervisor: a landed job still escalates and opens the circuit, and gets its own fresh poke even after an earlier generic one" {
    local log="$BATS_TEST_TMPDIR/landed1.log"; printf '0123456789' > "$log"
    write_parked_record sess "{\"logs\":[{\"path\":\"$log\",\"size\":10}]}"
    printf 'more' >> "$log"      # already grown before the watcher ever looks
    export FAKE_TOKENS=50000 FAKE_DEADLINE=20 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=2
    export FAKE_EXIT_ON_LOG='circuit open'   # end on the asserted condition, not the timer
    drive idle "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    [ "$status" -eq 0 ]
    # poll 1 sees "growing" (first observation) with no watcher -> the ordinary
    # ladder pokes generically and spends sup_pokes=1 BEFORE landing is ever
    # detected -- this is what makes the scenario discriminate: the landed
    # poke below must fire despite sup_pokes already being spent.
    grep -q "SUPERVISOR: idle .* — poking once" "$CAGE/ccage-autock.log"
    grep -q "a job landed" "$CAGE/ccage-autock.log"
    grep -q "still idle after the poke" "$CAGE/ccage-autock.log"
    grep -q "no confirmation or activity after the escalation" "$CAGE/ccage-autock.log"
    grep -q "circuit open" "$CAGE/ccage-autock.log"
    grep -q "supervisor: stood down" "$REPO/RESUME.md"
}

@test "supervisor: a job that lands after a long declared-serial wait gets a fresh poke, not a jump to give-up" {
    local log="$BATS_TEST_TMPDIR/longwait.log"; printf '0123456789' > "$log"
    write_parked_record sess "{\"logs\":[{\"path\":\"$log\",\"size\":10}]}"
    write_watch_spec $$
    # A watcher fires when its job lands, so the spec goes with the last append.
    # Left armed, it keeps the declared wait in force, and the ladder correctly
    # stays silent after the landed poke.
    ( for _i in $(seq 1 20); do sleep 0.3; printf 'x' >> "$log"; done
      rm -f "$CAGE/watch/w1.json" ) &
    local writer=$!
    export FAKE_TOKENS=50000 FAKE_DEADLINE=16 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=2
    export FAKE_EXIT_ON_LOG='still idle after the poke'   # end on the asserted condition, not the timer
    drive idle "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    kill "$writer" 2>/dev/null || true; wait "$writer" 2>/dev/null || true
    [ "$status" -eq 0 ]
    # sup_acted_at is NEVER touched while growing+armed (that branch returns
    # before _supervisor_poke is ever called), so a generic poke never fires --
    # this is the "stale/zero timer" case the fix must not mis-handle.
    ! grep -q "SUPERVISOR: idle .* — poking once" "$CAGE/ccage-autock.log" || false
    grep -q "a job landed" "$CAGE/ccage-autock.log"
    cap_has "b'longwait.log'"
    grep -q "still idle after the poke" "$CAGE/ccage-autock.log"
}

# --- Other defects found while verifying _job_state against the real schema

@test "supervisor: a tracked task job is reported landed when its exit marker appears (not just detached logs)" {
    # DEFECT: the plan's own priority-1 text says landing is "a snapshot entry
    # grew and stopped, OR a tasks/*.output gained its exit marker" -- but the
    # supplied _job_state only ever inspects rec["logs"]; it never re-reads
    # rec["jobs"] (Bash run_in_background jobs, Task 2's job_snapshot()) against
    # disk. A job represented purely via rec["jobs"] can never be detected as
    # landed by the code as given.
    bgjob sess job-y 'still running'
    write_parked_record sess '{"jobs":[{"id":"job-y","size":13}],"logs":[],"launch_id":"sess"}'
    ( sleep 3; printf 'still running\n[exited with code 0]' > "$(tasks_dir sess)/job-y.output" ) &
    local writer=$!
    export FAKE_TOKENS=50000 FAKE_DEADLINE=10 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    # End on the asserted condition: the job id reaching the poke. "a job
    # landed" is logged BEFORE that poke is typed, so it is the wrong marker.
    export FAKE_EXIT_ON='job-y'
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    wait "$writer" 2>/dev/null || true
    [ "$status" -eq 0 ]
    grep -q "a job landed" "$CAGE/ccage-autock.log"
    cap_has "b'job-y'"
}

@test "supervisor: a tracked task job is found by the path the Stop hook recorded, not only by the launch id" {
    # 2026-11-28: after /clear CLAUDE_CODE_SESSION_ID follows the new transcript while the
    # harness keeps writing tasks under the process's first id, so the launch-id directory
    # named nothing. The Stop hook now records each job's own path; the supervisor reads it.
    local out="$BATS_TEST_TMPDIR/first-launch-id/tasks/job-z.output"
    mkdir -p "$(dirname "$out")"; printf 'still running\n' > "$out"
    write_parked_record sess "{\"jobs\":[{\"id\":\"job-z\",\"size\":14,\"path\":\"$out\"}],\"logs\":[],\"launch_id\":\"rotated-id\"}"
    ( sleep 3; printf 'still running\n[exited with code 0]' > "$out" ) &
    local writer=$!
    export FAKE_TOKENS=50000 FAKE_DEADLINE=10 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    export FAKE_EXIT_ON='job-z'
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    wait "$writer" 2>/dev/null || true
    [ "$status" -eq 0 ]
    grep -q "a job landed" "$CAGE/ccage-autock.log"
    cap_has "b'job-z'"
}

@test "supervisor: a watch spec left behind by a DEAD watcher process does not silence the supervisor" {
    # DEFECT: bin/ccage-watch's own daemon() names its failure mode -- killed
    # by a crash/OOM/SIGKILL, it writes nothing, and its spec is only cleaned
    # up by `ccage-watch reap`, which resume_autoload.sh runs at SessionStart
    # only, never mid-session. A bare glob over watch/*.json reads a dead
    # watcher's leftover spec as "still armed" for the rest of THIS session --
    # with nobody left alive to ever report the result either.
    local log="$BATS_TEST_TMPDIR/deadwatch.log"; printf '0123456789' > "$log"
    write_parked_record sess "{\"logs\":[{\"path\":\"$log\",\"size\":10}]}"
    write_watch_spec 999999999   # valid in every field but the pid, which is dead
    # Keeps growing for the whole run: a single append settles into "landed"
    # within two polls, and landed overrides watch-armed BY DESIGN regardless
    # of this fix -- that would test the wrong branch. Continuous growth
    # isolates the GROWING+dead-watcher-spec case (case 3) specifically.
    # Writes faster than the 1s poll and outlives FAKE_DEADLINE with a wide
    # margin (9s of writing against a 4s deadline) -- see the timing note on
    # the "stay silent" test above; the same boundary race applies here.
    ( for _i in $(seq 1 30); do sleep 0.3; printf 'x' >> "$log"; done ) &
    local writer=$!
    export FAKE_TOKENS=50000 FAKE_DEADLINE=4 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    kill "$writer" 2>/dev/null || true; wait "$writer" 2>/dev/null || true
    [ "$status" -eq 0 ]
    cap_has "b'[supervisor]'"
    cap_has "b'ccage-watch arm'"
}

# --- Task 8: the watcher writes the done-marker itself ----------------------
#
# The brief's own snippet calls _maybe_mark_done(rec) from "the branch that
# would open the circuit" -- verified dead: after Task 6/7, that fallthrough
# is reached only by the give-up path (_confirmed() False by construction) or
# by a re-entry _worked_since would already have reset to sup_pokes=0. A
# confirmation can never reach there, so the marker could never be written as
# specified. RESOLUTION (a) taken: moved to where _confirmed() actually
# becomes True -- run()'s NUDGED branch -- gated on self.sup_driving so an
# ordinary occupancy nudge (never idle in the first place) cannot trigger it.
# Test 3 below discriminates (a) from candidate (b) (drop the confirmation
# requirement, rest only on facts): under (a) a give-up with nothing running
# writes no marker; under (b) it would.

@test "supervisor: done marker is written after a confirmed checkpoint with nothing running" {
    write_parked_record sess '{"jobs":[],"logs":[]}'
    export FAKE_TOKENS=50000 FAKE_DEADLINE=30 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=6
    export FAKE_EXIT_ON_LOG='wrote .ccage-session-done'   # end on the asserted condition, not the timer
    drive idle_then_confirm "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    [ "$status" -eq 0 ]
    grep -q "checkpoint confirmed" "$CAGE/ccage-autock.log"
    grep -q "wrote .ccage-session-done" "$CAGE/ccage-autock.log"
    [ -f "$REPO/.ccage-session-done" ]
    # 0.19.0: the clear no longer follows on this path. The marker closes the
    # session, and the resume prompt now waits for a rotation on a LATER poll
    # than the marker's own stand-down -- so a /clear typed here could only ever
    # be abandoned. See the escalation test above for the full reasoning.
    ! cap_has "b'/clear'" || false
}

@test "supervisor: no done marker while a job is present at confirmation" {
    write_parked_record sess '{"jobs":[{"id":"job-z","size":5}],"logs":[]}'
    export FAKE_TOKENS=50000 FAKE_DEADLINE=30 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=6
    drive idle_then_confirm "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    [ "$status" -eq 0 ]
    cap_has "b'/clear'"                              # confirmation and clear still happen
    [ ! -f "$REPO/.ccage-session-done" ]
}

@test "supervisor: giving up with nothing confirmed does NOT write the done marker" {
    write_parked_record sess '{"jobs":[],"logs":[]}'
    export FAKE_TOKENS=50000 FAKE_DEADLINE=10 \
        CCAGE_AUTOCK_SUPERVISOR_IDLE=2 CCAGE_AUTOCK_SUPERVISOR_ESCALATE=2
    export FAKE_EXIT_ON_LOG='circuit open'   # end on the asserted condition, not the timer
    drive idle "--soft 40 --poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE CCAGE_AUTOCK_SUPERVISOR_ESCALATE
    [ "$status" -eq 0 ]
    grep -q "circuit open" "$CAGE/ccage-autock.log"
    [ ! -f "$REPO/.ccage-session-done" ]
}

# --- the fourth exit: a declared wait on the USER -----------------------------
#
# The other three exits cover MACHINE waits only. `ccage-watch arm` requires a
# --cond that exits 0, and there is no such command for "a human must do this",
# so a session blocked on the user had to pick a falsehood -- observed live: it
# picks "continue" and manufactures speculative work. Worse, the ladder's
# termination guarantee ("one poke, one restart, then silence") only ever held
# for an INERT session: _worked_since() resets the episode on any tool call, so a
# session that is responsive but blocked re-earns a poke every window forever.
#
# A hold is admissible under the ratified rule that a model-authored signal may
# keep the supervisor awake but never send it to sleep (Task 3) only because the
# silence ends WITHOUT the session's cooperation: the user types, or the ttl
# lapses. Both are pinned below.

# $1 = seconds since the hold was declared, $2 = ttl, $3 = question
write_hold() {
    mkdir -p "$CAGE/watch"
    python3 - "$CAGE/watch/hold1.json" "$1" "$2" "$3" <<'PY'
import json, sys, time
json.dump({"id": "hold1", "kind": "hold", "cwd": "/p", "cond": None,
           "resume_file": "RESUME.md",
           "question": sys.argv[4], "ttl": float(sys.argv[3]),
           "armed_at": "2026-08-17T00:00:00",
           "armed_epoch": time.time() - float(sys.argv[2]), "pid": None},
          open(sys.argv[1], "w"))
PY
}

# $1 = seconds ago the human turn is stamped
write_human_turn() {
    python3 - "$SDIR/sess.jsonl" "$1" <<'PY'
import datetime, json, sys
when = (datetime.datetime.now(datetime.timezone.utc)
        - datetime.timedelta(seconds=float(sys.argv[2])))
with open(sys.argv[1], "a") as f:
    f.write(json.dumps({"type": "user", "origin": {"kind": "human"},
                        "promptSource": "typed",
                        "timestamp": when.isoformat().replace("+00:00", "Z")}) + "\n")
PY
}

@test "supervisor: the poke names the hold, or nothing would ever use it" {
    write_parked_record sess '{"jobs":[],"logs":[]}'
    export FAKE_TOKENS=50000 FAKE_DEADLINE=6 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    cap_has "b'ccage-watch hold'"
}

@test "supervisor: a declared wait on the user is silent, with no job running" {
    # The case the watcher-armed check could NOT cover: _watch_armed() is
    # consulted only under state == "growing", and a session blocked on the user
    # usually has no job at all -- so a hold checked alongside it would be dead
    # code in exactly the situation it exists for.
    write_parked_record sess '{"jobs":[],"logs":[]}'
    write_hold 5 3600 "declare or detect?"
    export FAKE_TOKENS=50000 FAKE_DEADLINE=8 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    ! cap_has "b'[supervisor]'" || false
}

@test "supervisor: a lapsed hold stops silencing anything" {
    # Expiry is what keeps this from being a mute button. Declared 100s ago with
    # a 1s ttl: the wait was real, nobody answered, the ladder resumes.
    write_parked_record sess '{"jobs":[],"logs":[]}'
    write_hold 100 1 "nobody answered this"
    export FAKE_TOKENS=50000 FAKE_DEADLINE=8 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    cap_has "b'[supervisor]'"
    grep -q "hold lapsed" "$CAGE/ccage-autock.log"
}

@test "supervisor: the user typing clears the hold" {
    write_parked_record sess '{"jobs":[],"logs":[]}'
    write_hold 60 3600 "which option?"
    write_human_turn 30                      # answered AFTER the hold was declared
    export FAKE_TOKENS=50000 FAKE_DEADLINE=8 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    grep -q "the user answered" "$CAGE/ccage-autock.log"
    [ ! -f "$CAGE/watch/hold1.json" ]
}

@test "supervisor: its OWN injected keystroke does not clear the hold" {
    # ccage-auto types through the pty, and the transcript stamps that
    # origin=human/promptSource=typed -- identical to a real keystroke (measured
    # 2026-08-15). Without subtracting the .injected marker the supervisor's own
    # poke would clear the hold it just respected, making this exit a one-tick
    # no-op that LOOKS implemented.
    write_parked_record sess '{"jobs":[],"logs":[]}'
    write_hold 60 3600 "which option?"
    write_human_turn 0
    mkdir -p "$CAGE/stop_guard_state"
    touch "$CAGE/stop_guard_state/$(oracle_slug "$REPO").injected"
    export FAKE_TOKENS=50000 FAKE_DEADLINE=8 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    ! grep -q "the user answered" "$CAGE/ccage-autock.log" || false
    ! cap_has "b'[supervisor]'" || false
    [ -f "$CAGE/watch/hold1.json" ]
}

@test "supervisor: the user's answer still clears the hold when a newer injection follows it" {
    # The reader skips ccage-auto's own keystroke and goes on to earlier rows: the owner answered
    # 10 s after the hold, then a poke (or another session's --say) landed as the newest human row.
    write_parked_record sess '{"jobs":[],"logs":[]}'
    write_hold 60 3600 "which option?"
    write_human_turn 50
    write_human_turn 0
    mkdir -p "$CAGE/stop_guard_state"
    touch "$CAGE/stop_guard_state/$(oracle_slug "$REPO").injected"
    export FAKE_TOKENS=50000 FAKE_DEADLINE=8 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    grep -q "the user answered" "$CAGE/ccage-autock.log"
    [ ! -f "$CAGE/watch/hold1.json" ]
}

@test "supervisor: a landed job still reaches a held session" {
    # A hold means "waiting on the user", not "deaf". A landed job is news the
    # session can act on WITHOUT the user, so burying it would turn a wait on a
    # human into a wait on nothing.
    local log="$BATS_TEST_TMPDIR/held.log"; printf '0123456789' > "$log"
    write_parked_record sess "{\"logs\":[{\"path\":\"$log\",\"size\":10}]}"
    write_hold 5 3600 "which option?"
    printf 'final output' >> "$log"          # grew, then stops
    export FAKE_TOKENS=50000 FAKE_DEADLINE=8 CCAGE_AUTOCK_SUPERVISOR_IDLE=2
    drive idle "--poll 1"
    unset FAKE_TOKENS FAKE_DEADLINE CCAGE_AUTOCK_SUPERVISOR_IDLE
    [ "$status" -eq 0 ]
    cap_has "b'held.log'"
}

# --- a stopped job is FINISHED, not eternally live (found 2026-08-17) ---------
#
# The harness marks a job that ran to completion `[exited with code N]` and a job
# stopped with TaskStop `[killed]`. Both readers keyed on the first form only, so
# every deliberately-stopped job stayed "running" for the rest of the session:
# the Stop guard demanded a watcher for it on every subsequent turn (observed
# twice in a row, with pgrep proving nothing was alive), and the supervisor never
# saw it land. Measured in a live tasks dir: the stopped files held exactly
# "\n[killed]\n" at 10 bytes.

@test "unit: the bypass screen is matched as the TUI actually renders it" {
    # FOUND BY LIVE-FIRE 2026-08-17, not by inspection. The acceptance screen is
    # laid out with cursor-move escapes, one per word, so once ANSI is stripped
    # the text has no spaces in it at all: "BypassPermissionsmode",
    # "Yes,Iaccept". The spaced needles the matcher used could therefore never
    # fire against a real screen, and a nested launch sat on the unanswered
    # dialog forever -- which is what had been written down as "a nested
    # ccage-auto cannot authenticate".
    run python3 - "$AUTO" <<'PY'
import importlib.util, importlib.machinery, re, sys
loader = importlib.machinery.SourceFileLoader("ccageauto", sys.argv[1])
spec = importlib.util.spec_from_loader("ccageauto", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)

# Ask ccage-auto for its own ANSI rule rather than re-deriving one here; a test
# that spells the rule itself agrees with the code only by coincidence.
src = open(sys.argv[1]).read()
line = [l.strip() for l in src.splitlines()
        if l.strip().startswith("ANSI = re.compile")][0]
ns = {"re": re}; exec(line, ns); ANSI = ns["ANSI"]

# How the screen really arrives: each word placed by a column escape, no spaces.
screen = (b"\x1b[2GWARNING:\x1b[11GClaude\x1b[18GCode\x1b[23Grunning\x1b[31Gin"
          b"\x1b[34GBypass\x1b[41GPermissions\x1b[53Gmode\r\n"
          b"\x1b[2G\x1b[38;2;153;153;153m1.\x1b[7GNo,\x1b[11Gexit\r\n"
          b"\x1b[4G2.\x1b[7GYes,\x1b[12GI\x1b[14Gaccept\r\n")
assert m.bypass_screen_visible(ANSI.sub(b"", screen)), "real render must match"

# The other half: the words in ordinary content must NOT fire a Down+Enter into
# a live TUI. A changelog or licence mentioning them is not the dialog.
prose = b"The changelog says Bypass Permissions mode is on; do you accept?\n"
assert not m.bypass_screen_visible(ANSI.sub(b"", prose)), "prose must not match"
print("ok")
PY
    [ "$status" -eq 0 ]
    [[ "$output" == *"ok"* ]]
}

@test "the terminal job markers are spelled once, not once per file" {
    local a b
    a="$(grep -c '"\[killed\]"' "$AUTO")"
    b="$(grep -c '"\[killed\]"' \
        "$BATS_TEST_DIRNAME/../share/hooks/stop_continuation_guard.sh")"
    [ "$a" -ge 1 ]
    [ "$b" -ge 1 ]
}

@test "the injection tolerance is spelled once, not once per file" {
    # A second spelling of one rule is how the slug regex reached five copies and
    # turned 28 macOS tests red in 0.15.0. Both readers subtract the same marker,
    # so they must read the SAME variable and agree on its default.
    local a b hook="$BATS_TEST_DIRNAME/../share/hooks/stop_continuation_guard.sh"
    a="$(grep -E '^INJECTION_TOLERANCE_S = ' "$AUTO" \
        | grep -oE 'CCAGE_AUTOCK_INJECTION_TOLERANCE_S"\), [0-9]+' | grep -oE '[0-9]+$')"
    b="$(grep -E '^INJECTION_TOLERANCE_S = ' "$hook" \
        | grep -oE 'CCAGE_AUTOCK_INJECTION_TOLERANCE_S", [0-9]+' | grep -oE '[0-9]+$')"
    [ -n "$a" ]
    [ -n "$b" ]
    [ "$a" = "$b" ]
    # and the reader module (checkpoint-init.sh mark-done runs on its copy)
    local c; c="$(grep -E '^DEFAULT_INJECTION_TOLERANCE_S = ' "$BATS_TEST_DIRNAME/../lib/ccage_typed.py" \
        | grep -oE '[0-9]+' | head -1)"
    [ "$a" = "$c" ]
}

#!/usr/bin/env bats
# The claude() wrapper's side of `ccage remote`: the listener gives up the phone card
# before a terminal session and gets it back afterwards.
bats_require_minimum_version 1.5.0

setup() {
    ISO="$BATS_TEST_DIRNAME/../share/claude-isolation.sh"
    BIN="$BATS_TEST_TMPDIR/bin"; CALLS="$BATS_TEST_TMPDIR/calls"
    mkdir -p "$BIN" "$BATS_TEST_TMPDIR/home" "$BATS_TEST_TMPDIR/proj"
    : > "$CALLS"
    printf '#!/bin/sh\necho "claude $*" >> "%s"\nexit 7\n' "$CALLS" > "$BIN/claude"
    # A project that is on gets its card's name from `yield`.
    printf '#!/bin/sh\necho "ccage $1 $2 $3" >> "%s"\n[ "$2" = yield ] && [ -z "$OFF" ] && echo "box:$3"\nexit 0\n' \
        "$CALLS" > "$BIN/ccage"
    chmod +x "$BIN/claude" "$BIN/ccage"
}

# launch SHELL [args...]: one claude launch; the exit code, then the calls it made.
launch() {
    local sh="$1"; shift
    command -v "$sh" >/dev/null 2>&1 || skip "$sh not installed"
    run env -u CLAUDE_CONFIG_DIR -u CCAGE_ROOT -u CCAGE_PREFIX -u CCAGE_SLOT -u CCAGE_DISABLE \
        -u CCAGE_SHARE_FROM -u CCAGE_SESSION_DOCS -u CCAGE_SEED_LOCAL_HOOKS -u CCAGE_PLUGINS_FROM \
        CCAGE_NO_AUTO_SIGNORE=1 HOME="$BATS_TEST_TMPDIR/home" PATH="$BIN:$PATH" CCAGE_REMOTE="${REMOTE-1}" OFF="${OFF-}" \
        "$sh" -c 'cd "$1" && . "$2" && shift 2 && claude "$@"' "$sh" "$BATS_TEST_TMPDIR/proj" "$ISO" "$@"
    [ "$status" -eq 7 ]   # Claude's own exit code comes through
}

wait_for_call() {
    local i
    for i in $(seq 1 100); do grep -qF -- "$1" "$CALLS" && return 0; sleep 0.05; done
    cat "$CALLS"; return 1
}

check_session() {
    launch "$1" --model x
    wait_for_call "ccage remote resume proj"
    [ "$(sed -n 1p "$CALLS")" = "ccage remote yield proj" ]
    grep -qx "claude --name box:proj --model x" "$CALLS"
}

@test "bash: a session takes the card under its name and gives it back" { check_session bash; }
@test "zsh: a session takes the card under its name and gives it back" { check_session zsh; }

@test "a name the user gave is kept" {
    launch bash --name mine
    grep -qx "claude --name mine" "$CALLS"
}

@test "commands that are not sessions leave the card alone" {
    launch bash auth status
    launch bash --model x -p hello
    launch bash remote-control
    ! grep -q '^ccage' "$CALLS" || false
}

@test "a project that is off is launched as it was" {
    OFF=1 launch bash --model x
    grep -qx "claude --model x" "$CALLS"
    ! grep -q resume "$CALLS" || false
}

@test "without CCAGE_REMOTE=1 nothing is called" {
    REMOTE= launch bash --model x
    grep -qx "claude --model x" "$CALLS"
    ! grep -q '^ccage' "$CALLS" || false
}

@test "every project uses the shared sign-in once its folder exists" {
    printf '#!/bin/sh\necho "signin=$CLAUDE_SECURESTORAGE_CONFIG_DIR" >> "%s"\nexit 7\n' "$CALLS" > "$BIN/claude"
    unset XDG_CONFIG_HOME CLAUDE_SECURESTORAGE_CONFIG_DIR
    launch bash --model x
    grep -qx "signin=" "$CALLS"
    mkdir -p "$BATS_TEST_TMPDIR/home/.config/ccage/signin"
    launch bash --model x
    grep -qx "signin=$BATS_TEST_TMPDIR/home/.config/ccage/signin" "$CALLS"
}

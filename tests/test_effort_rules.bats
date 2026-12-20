#!/usr/bin/env bats
# The effort-rules plugin: how the wrapper loads it, and the plugin's own tests where Claude Code is installed.
bats_require_minimum_version 1.5.0

load helpers

setup() {
    load_ccage
    unset CCAGE_EFFORT_RULES CCAGE_SLOT CCAGE_EFFORT_PROJECT_FILE
    PREFIX="$BATS_TEST_TMPDIR/prefix"
    PLUGIN="$PREFIX/share/ccage/plugins/effort-rules"
    mkdir -p "$PREFIX/bin" "$PLUGIN/.claude-plugin"
    printf '#!/bin/sh\n' > "$PREFIX/bin/ccage"; chmod +x "$PREFIX/bin/ccage"
    printf '{}\n' > "$PLUGIN/.claude-plugin/plugin.json"
    _ccage_extra_args=()
}

@test "off unless CCAGE_EFFORT_RULES=1" {
    PATH="$PREFIX/bin:$PATH" _ccage_add_effort_rules /cage/.claude-x
    [ "${#_ccage_extra_args[@]}" -eq 0 ]
}

@test "on: loads the installed plugin; a slot shares the project's settings file" {
    export CCAGE_EFFORT_RULES=1 CCAGE_SLOT=b
    PATH="$PREFIX/bin:$PATH"
    _ccage_add_effort_rules /cage/.claude-x--b
    [ "${_ccage_extra_args[0]}" = "--plugin-dir" ]
    [ "${_ccage_extra_args[1]}" = "$PLUGIN" ]
    [ "$CCAGE_EFFORT_PROJECT_FILE" = /cage/.claude-x/effort-rules.json ]
}

@test "on but not installed: says so and launches anyway" {
    export CCAGE_EFFORT_RULES=1
    rm -r "$PLUGIN"
    PATH="$PREFIX/bin:$PATH"
    run _ccage_add_effort_rules /cage/.claude-x
    [ "$status" -eq 0 ]
    [[ "$output" == *"run install.sh"* ]]
}

@test "the phone listener and headless runs get no plugin flags; a session does" {
    local log="$BATS_TEST_TMPDIR/argv" lib="$BATS_TEST_TMPDIR/lib/p"
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$log" > "$PREFIX/bin/claude"; chmod +x "$PREFIX/bin/claude"
    mkdir -p "$lib/.claude-plugin"; printf '{}\n' > "$lib/.claude-plugin/plugin.json"
    export CCAGE_EFFORT_RULES=1 CCAGE_PLUGINS_FROM="$BATS_TEST_TMPDIR/lib" CCAGE_NO_AUTO_SIGNORE=1
    PATH="$PREFIX/bin:$PATH"
    cd "$BATS_TEST_TMPDIR"
    claude remote-control --spawn same-dir; claude -p hi; claude hello
    [ "$(sed -n 1p "$log")" = "remote-control --spawn same-dir" ]
    [ "$(sed -n 2p "$log")" = "--plugin-dir $lib -p hi" ]
    [ "$(sed -n 3p "$log")" = "--plugin-dir $lib --plugin-dir $PLUGIN hello" ]
}

@test "install puts every file of the plugin down, and uninstall takes them away" {
    local home="$BATS_TEST_TMPDIR/home" repo="$BATS_TEST_DIRNAME/.." f
    mkdir -p "$home"
    HOME="$home" "$repo/install.sh" --shell bash --prefix "$home/.local" >/dev/null
    while IFS= read -r f; do
        [ -f "$home/.local/share/ccage/plugins/effort-rules/$f" ] || { echo "missing $f"; false; }
    done < <(cd "$repo" && git ls-files --cached --others --exclude-standard share/plugins/effort-rules \
        | sed 's|^share/plugins/effort-rules/||' | grep -v '\.test\.ts$')
    # Claude Code leaves type files in a plugin it has loaded.
    mkdir -p "$home/.local/share/ccage/plugins/effort-rules/.claude-plugin/types/claude-code"
    touch "$home/.local/share/ccage/plugins/effort-rules/tsconfig.json"
    HOME="$home" "$repo/uninstall.sh" --shell bash --prefix "$home/.local" >/dev/null
    [ ! -e "$home/.local/share/ccage/plugins" ]
}

@test "the plugin's own tests" {
    # Not `command -v`: the wrapper under test defines a `claude` function.
    type -P claude >/dev/null || skip "claude is not installed"
    run command claude plugin test "$BATS_TEST_DIRNAME/../share/plugins/effort-rules"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output"; false; }
}

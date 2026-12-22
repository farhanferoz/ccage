#!/usr/bin/env bash
# Reproduce the GitHub Actions CI (.github/workflows/ci.yml) locally.
#
# WHY THIS EXISTS: CI has repeatedly failed on things a *casual* local check
# missed — a truncated `shellcheck | head`, a different file list, or a step run
# on a shell we didn't exercise. This script runs the SAME commands CI runs,
# prints their output un-truncated, and exits non-zero if any step fails. Run it
# before every push:
#
#     bash tests/ci-local.sh
#
# The steps do not depend on each other, so they run side by side and their
# output is printed one after the other at the end. Measured 2026-12-22 on 20
# CPUs with other work running: bats 73 s, pytest 32 s, shellcheck 5 s.
#
# Keep the commands below in sync with ci.yml — if you change one, change both.
# (This file lives under tests/ and is not itself in CI's shellcheck list.)
#
# shellcheck disable=SC2317  # the step_* functions are called by name, in the loop below

set -u
cd "$(dirname "$0")/.." || exit 2

logs=$(mktemp -d) || exit 2
trap 'rm -rf "$logs"' EXIT
# Each step gets a process group of its own, so an interrupted run can end its tests
# too: without one, a background job ignores Ctrl-C and runs on.
set -m
pids=""
stop_steps() { local p; for p in $pids; do kill -TERM -- "-$p" 2>/dev/null; done; exit 130; }
trap stop_steps INT TERM

have() { command -v "$1" >/dev/null 2>&1; }

# 1. shellcheck — EXACT file list from ci.yml (do not truncate the output).
step_shellcheck() {
    have shellcheck || { echo "shellcheck not installed (CI would run it) — install it before trusting a local pass"; return 1; }
    shellcheck bin/ccage share/*.sh share/hooks/*.sh share/hooks/lib/*.sh plugin/hooks/*.sh \
               plugin/skills/checkpoint/*.sh \
               plugin/skills/keepwarm/*.sh install.sh uninstall.sh
}

# 2 and 3. source smoke test — bash, and zsh (CI runs that on the zsh matrix legs).
step_smoke_bash() { bash -c 'source share/claude-isolation.sh && typeset -f claude >/dev/null'; }
step_smoke_zsh() {
    have zsh || { echo "SKIPPED: zsh not installed locally (CI still runs it — verify there)"; return 0; }
    zsh -ec 'source share/claude-isolation.sh && typeset -f claude >/dev/null'
}

# 4. bats — the full suite, like CI, in parallel when GNU parallel is installed.
#    Four jobs per CPU, as the tests mostly wait on timers (measured 2026-12-03 on
#    4 CPUs: 16 jobs 75 s, 4 jobs 234 s, serial about 9 min), but no more than 20:
#    that many already finish in about the time of the longest file, and more only
#    loads the machine the timers run on. BATS_NUMBER_OF_PARALLEL_JOBS overrides it.
step_bats() {
    local jobs="${BATS_NUMBER_OF_PARALLEL_JOBS:-}"
    if [ -z "$jobs" ]; then
        jobs=1
        if have parallel; then
            jobs=$(( $(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1) * 4 ))
            [ "$jobs" -le 20 ] || jobs=20
        else
            echo "GNU parallel is not installed: the tests run one by one, about 9 minutes"
        fi
    fi
    echo "bats jobs: $jobs"
    BATS_NUMBER_OF_PARALLEL_JOBS="$jobs" ./tests/bats/bin/bats tests/
}

# 5. pytest — the Python unit tests, over 4 processes where pytest-xdist is at hand.
#    `-p no:hydra_pytest` disables a conda-registered plugin that otherwise crashes
#    collection; it is a no-op where that plugin is absent.
#
#    RUN THE WHOLE DIRECTORY, never a hand-listed file: naming files individually
#    is how two of them once ended up running nowhere. A new test file must be
#    picked up by being written, not by being remembered here.
#
#    A python3 without pytest falls back to uvx rather than skipping: the skip made
#    a green local run look complete while 200+ tests had not run.
step_pytest() {
    if have python3 && python3 -c 'import pytest, xdist' >/dev/null 2>&1; then
        set -- python3 -m pytest -n 4
    elif have uvx; then
        set -- uvx --with pytest --with pytest-xdist pytest -n 4
    elif have python3 && python3 -c 'import pytest' >/dev/null 2>&1; then
        set -- python3 -m pytest
    else
        echo "pytest not available (no python3 with pytest, no uvx) — CI's ubuntu leg runs it"
        return 1
    fi
    "$@" tests/ -p no:hydra_pytest -p no:cacheprovider -q
}

steps="shellcheck smoke_bash smoke_zsh bats pytest"
for s in $steps; do
    ( SECONDS=0; "step_$s" >"$logs/$s.log" 2>&1; echo "$? $SECONDS" >"$logs/$s.rc" ) </dev/null &
    pids="$pids $!"
done
wait

fail=0
summary=""
for s in $steps; do
    printf '\n=== %s ===\n' "$s"
    cat "$logs/$s.log"
    # No result file means the step was killed before it could say: a failure.
    rc=1 secs="?"
    [ ! -s "$logs/$s.rc" ] || read -r rc secs <"$logs/$s.rc"
    if [ "$rc" -eq 0 ]; then verdict=PASS; else verdict=FAIL; fail=1; fi
    summary="$summary$verdict: $s (${secs} s)
"
done

printf '\n=== summary ===\n%s' "$summary"
printf 'shell tests passed: %s of %s\n' "$(grep -c '^ok ' "$logs/bats.log")" "$(cat tests/*.bats | grep -c '^@test ')"
printf 'Python tests: %s\n' "$(tail -n 1 "$logs/pytest.log")"
grep -h '^not ok ' "$logs/bats.log"
grep -hE '^(FAILED|ERROR) ' "$logs/pytest.log"
if [ "$fail" -eq 0 ]; then
    printf 'ALL CI-MIRROR STEPS PASSED — safe to push.\n'
else
    printf 'ONE OR MORE STEPS FAILED — fix before pushing (CI will fail otherwise).\n'
fi
exit "$fail"

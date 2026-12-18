#!/usr/bin/env bash
# Reproduce the GitHub Actions CI (.github/workflows/ci.yml) locally, exactly.
#
# WHY THIS EXISTS: CI has repeatedly failed on things a *casual* local check
# missed — a truncated `shellcheck | head`, a different file list, or a step run
# on a shell we didn't exercise. This script runs the SAME commands CI runs, in
# the same order, un-truncated, and exits non-zero if any step fails. Run it
# before every push:
#
#     bash tests/ci-local.sh
#
# Keep the commands below in sync with ci.yml — if you change one, change both.
# (This file lives under tests/ and is not itself in CI's shellcheck list.)
#
# ONE deliberate superset: the pytest step (5) is local-only. ci.yml is a shell
# matrix with no python3/pytest, so the circuit-breaker unit tests run here (and
# in the pre-push gate) rather than in GitHub CI. It is guarded to skip cleanly
# where pytest is absent, so it never turns a shell-only checkout red.

set -u
cd "$(dirname "$0")/.." || exit 2

fail=0
step() { printf '\n=== %s ===\n' "$1"; }
ok()   { printf 'PASS: %s\n' "$1"; }
bad()  { printf 'FAIL: %s\n' "$1"; fail=1; }

# 1. shellcheck — EXACT file list from ci.yml (do not truncate the output).
step "shellcheck (exact ci.yml file list)"
if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck bin/ccage share/*.sh share/hooks/*.sh share/hooks/lib/*.sh plugin/hooks/*.sh \
                  plugin/skills/checkpoint/*.sh \
                  plugin/skills/keepwarm/*.sh install.sh uninstall.sh; then
        ok "shellcheck"
    else
        bad "shellcheck"
    fi
else
    bad "shellcheck not installed (CI would run it) — install it before trusting a local pass"
fi

# 2. source smoke test — bash.
step "source smoke test (bash)"
if bash -c 'source share/claude-isolation.sh && typeset -f claude >/dev/null'; then
    ok "source smoke (bash)"
else
    bad "source smoke (bash)"
fi

# 3. source smoke test — zsh (CI runs this on the zsh matrix legs).
step "source smoke test (zsh)"
if command -v zsh >/dev/null 2>&1; then
    if zsh -ec 'source share/claude-isolation.sh && typeset -f claude >/dev/null'; then
        ok "source smoke (zsh)"
    else
        bad "source smoke (zsh)"
    fi
else
    printf 'SKIP: zsh not installed locally (CI still runs it — verify there)\n'
fi

# 4. bats — the full suite, like CI. In parallel when GNU parallel is installed:
#    four jobs per CPU (the tests mostly wait on timers) unless
#    BATS_NUMBER_OF_PARALLEL_JOBS is already set. Measured 2026-12-03 on 4 CPUs:
#    16 jobs 75 s, 4 jobs 234 s; serial was about 9 min.
step "bats tests/"
if [ -z "${BATS_NUMBER_OF_PARALLEL_JOBS:-}" ] && command -v parallel >/dev/null 2>&1; then
    BATS_NUMBER_OF_PARALLEL_JOBS=$(( $(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1) * 4 ))
    export BATS_NUMBER_OF_PARALLEL_JOBS
fi
printf 'bats jobs: %s\n' "${BATS_NUMBER_OF_PARALLEL_JOBS:-1}"
if ./tests/bats/bin/bats tests/; then
    ok "bats"
else
    bad "bats"
fi

# 5. pytest — the Python unit tests. Local superset (see header): guarded so a
#    checkout without python3/pytest skips cleanly. `-p no:hydra_pytest` disables
#    a conda-registered plugin that otherwise crashes collection; it is a no-op
#    where that plugin is absent.
#
#    RUN THE WHOLE DIRECTORY, never a hand-listed file. Naming files individually
#    is how two of them ended up running NOWHERE: this step listed only
#    test_subagent_watch.py, ci.yml is a shell matrix with no pytest at all, and
#    no .bats file invokes a .py test -- so tests/test_weekly_floor.py and
#    tests/test_session_close.py (which pins 0.19.0's keystroke-decoding and
#    SIGHUP-close fixes) were executed by nothing. A new test file must be picked
#    up by being written, not by being remembered here.
step "pytest (Python unit tests)"
# A python3 without pytest falls back to uvx rather than skipping: the skip made a green
# local run look complete while 200+ tests had not run.
if command -v python3 >/dev/null 2>&1 && python3 -c 'import pytest' >/dev/null 2>&1; then
    pytest_cmd="python3 -m pytest"
elif command -v uvx >/dev/null 2>&1; then
    pytest_cmd="uvx --with pytest pytest"
else
    pytest_cmd=""
fi
if [ -n "$pytest_cmd" ]; then
    # shellcheck disable=SC2086  # word-splitting the command is intended
    if $pytest_cmd tests/ -p no:hydra_pytest -p no:cacheprovider -q; then
        ok "pytest"
    else
        bad "pytest"
    fi
else
    bad "pytest not available (no python3 with pytest, no uvx) — CI's ubuntu leg runs it"
fi

step "summary"
if [ "$fail" -eq 0 ]; then
    printf 'ALL CI-MIRROR STEPS PASSED — safe to push.\n'
else
    printf 'ONE OR MORE STEPS FAILED — fix before pushing (CI will fail otherwise).\n'
fi
exit "$fail"

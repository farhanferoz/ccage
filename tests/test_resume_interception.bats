#!/usr/bin/env bats
# Tests for `claude -r`/`claude -c` cost interception (Phase 6b).
#
# The wrapper intercepts resume invocations, computes the cache-rewrite cost
# from the session JSONL's per-turn usage fields, and prompts the user. Zero
# API calls; pure jq + shell. Pure-function cases are grouped one test per
# function (all inputs inside) to keep the suite lean.
bats_require_minimum_version 1.5.0

load helpers

setup() {
    load_ccage
    FIXTURES="$BATS_TEST_DIRNAME/fixtures/sessions"

    # Fake claude binary so `command claude` resolves.
    local bin_dir="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$bin_dir"
    printf '#!/bin/sh\necho mock-claude "$@"\n' > "$bin_dir/claude"
    chmod +x "$bin_dir/claude"
    PATH="$bin_dir:$PATH"

    unset CCAGE_DISABLE CCAGE_NO_RESUME_PROMPT CCAGE_RESUME_PROMPT_MIN_USD
}

# ===== detection — which args trigger interception =====

@test "detect: -c / --continue / -r <id> / --resume <id> all trigger" {
    for a in "-c" "--continue"; do
        run _ccage_is_resume_invocation "$a"; [ "$status" -eq 0 ]
    done
    run _ccage_is_resume_invocation -r 4f616b4b;     [ "$status" -eq 0 ]
    run _ccage_is_resume_invocation --resume abc12345; [ "$status" -eq 0 ]
}

@test "detect: --version and bare -r/--resume (no id) do NOT trigger" {
    # bare -r may invoke claude's own session picker; we can't predict the
    # user's choice, so we pass through without prompting.
    run _ccage_is_resume_invocation --version;            [ "$status" -ne 0 ]
    run _ccage_is_resume_invocation -r --some-other-flag; [ "$status" -ne 0 ]
    run _ccage_is_resume_invocation -r;                   [ "$status" -ne 0 ]
    run _ccage_is_resume_invocation --resume;             [ "$status" -ne 0 ]
}

# ===== _ccage_resume_decide — pure decision function =====

@test "decide: r/R/empty→resume, h/H→handoff, c/other→cancel (safe default)" {
    for i in r R ""; do run _ccage_resume_decide "$i"; [ "$output" = "resume" ]; done
    for i in h H;     do run _ccage_resume_decide "$i"; [ "$output" = "handoff" ]; done
    for i in c x;     do run _ccage_resume_decide "$i"; [ "$output" = "cancel" ]; done
}

# ===== pricing lookup =====

# Rates corrected 2026-07-20. Two independent errors were compounding here: the
# input rates were ~3x too high (opus $15 against an actual $5), and cache-write
# used the 5-minute 1.25x multiplier when ccage sessions cache at the 1-hour 2x
# TTL (measured: 836,023 tokens in `ephemeral_1h_input_tokens`, zero in the
# 5-minute bucket). Net effect on this prompt was a ~1.9x over-estimate.
@test "pricing: per-model cache-write rates; unknown defaults to opus" {
    run _ccage_price write_1h claude-opus-4-8;   [ "$output" = "10" ]
    run _ccage_price write_1h claude-opus-4-7;   [ "$output" = "10" ]
    run _ccage_price write_1h claude-sonnet-5;   [ "$output" = "4" ]
    run _ccage_price write_1h claude-sonnet-4-6; [ "$output" = "6" ]
    run _ccage_price write_1h claude-haiku-4-5;  [ "$output" = "2" ]
    run _ccage_price write_1h claude-fable-5;    [ "$output" = "20" ]
    # The 5.5 generation is cheaper than the 5 it shares a prefix with, so its
    # pattern must sit ABOVE the claude-opus-5* / claude-sonnet-5* globs.
    # Verified 2026-10-05 against the pricing page and changelog 2.1.289.
    run _ccage_price input claude-opus-5-5;          [ "$output" = "4" ]
    run _ccage_price input "claude-opus-5-5[1m]";    [ "$output" = "4" ]
    run _ccage_price input claude-sonnet-5-5;        [ "$output" = "2" ]
    run _ccage_price input claude-opus-5-6;          [ "$output" = "4" ]
    run _ccage_price input claude-opus-5-20260810;   [ "$output" = "5" ]   # a dated Opus 5
    run _ccage_price write_1h claude-opus-5-5;    [ "$output" = "8" ]
    run _ccage_price write_1h claude-sonnet-5-5;  [ "$output" = "4" ]
    run _ccage_price input claude-opus-5;            [ "$output" = "5" ]
    run _ccage_price input claude-sonnet-5;          [ "$output" = "2" ]
    # Suffixed id matches its family instead of falling to the default.
    run _ccage_price write_1h 'claude-opus-4-8[1m]'; [ "$output" = "10" ]
    # Unknown model falls back to the CURRENT opus tier.
    run _ccage_price write_1h some-future-model; [ "$output" = "8" ]
}

# ===== cost estimation against fixtures =====

@test "cost: substantive session yields an ordered range; empty session is 0/0" {
    run _ccage_resume_estimate_cost_usd "$FIXTURES/minimal.jsonl"
    [ "$status" -eq 0 ]
    # Output: "<lo>\t<hi>\t<model>\t<rewrite_tokens>"
    local lo hi model
    IFS=$'\t' read -r lo hi model _ <<< "$output"
    [ "$model" = "claude-opus-4-7" ]
    awk -v lo="$lo" -v hi="$hi" 'BEGIN { if (lo > hi || lo < 0.01 || hi > 1.00) exit 1 }'

    run _ccage_resume_estimate_cost_usd "$FIXTURES/empty.jsonl"
    [ "$status" -eq 0 ]
    IFS=$'\t' read -r lo hi _ _ <<< "$output"
    [ "$lo" = "0.00" ] && [ "$hi" = "0.00" ] || false
}

# ===== threshold gating =====

@test "threshold: below skips, above prompts, very-high skips" {
    CCAGE_RESUME_PROMPT_MIN_USD=0.25 run _ccage_resume_should_prompt "$FIXTURES/empty.jsonl"
    [ "$status" -ne 0 ]                                   # $0 < threshold → no prompt
    CCAGE_RESUME_PROMPT_MIN_USD=0.01 run _ccage_resume_should_prompt "$FIXTURES/minimal.jsonl"
    [ "$status" -eq 0 ]                                   # cost ≥ threshold → prompt
    CCAGE_RESUME_PROMPT_MIN_USD=99.99 run _ccage_resume_should_prompt "$FIXTURES/minimal.jsonl"
    [ "$status" -ne 0 ]                                   # threshold above any cost → skip
}

# ===== interceptor wiring — env-var + tty gates all pass through =====

@test "gates pass through: CCAGE_DISABLE, CCAGE_NO_RESUME_PROMPT, non-tty, non-resume" {
    CCAGE_DISABLE=1 run _ccage_intercept_resume -c;            [ "$status" -eq 0 ]
    CCAGE_NO_RESUME_PROMPT=1 run _ccage_intercept_resume -c;   [ "$status" -eq 0 ]
    run _ccage_intercept_resume -c;                            [ "$status" -eq 0 ]  # non-tty bats stdin
    run _ccage_intercept_resume --print "hello";              [ "$status" -eq 0 ]  # non-resume args
}

# ===== _ccage_resume_locate_jsonl — slug regression =====
# Claude Code converts EVERY non-alphanumeric cwd char to "-", not just "/"
# (verified against real cages). A project dir containing "_" or "." used to
# compute the wrong session_dir and silently miss every session there.

# Independent oracle: python re.sub, not the wrapper's own tr, so the test
# pins the rule itself rather than mirroring whatever the wrapper happens to do.
oracle_slug() { python3 -c 'import re,sys; print(re.sub(r"[^A-Za-z0-9]", "-", sys.argv[1]))' "$1"; }

locate_in_proj() {
    local proj="$1" cfg="$2"; shift 2
    ( cd "$proj" && CLAUDE_CONFIG_DIR="$cfg" _ccage_resume_locate_jsonl "$@" )
}

@test "locate_jsonl: cwd containing _ and . resolves via the real slug rule" {
    local proj="$BATS_TEST_TMPDIR/my_repo.v2"
    mkdir -p "$proj"
    local cfg="$BATS_TEST_TMPDIR/cfg"
    local slug; slug="$(oracle_slug "$proj")"
    local sd="$cfg/projects/$slug"
    mkdir -p "$sd"
    : > "$sd/abcd1234-session.jsonl"
    run locate_in_proj "$proj" "$cfg" abcd1234
    [ "$status" -eq 0 ]
    [ "$output" = "$sd/abcd1234-session.jsonl" ]
}

# zsh twin — pins the "${matches[@]}" fix (zsh arrays are 1-indexed, so
# "${matches[0]}" silently prints nothing there).
@test "locate_jsonl under zsh: single match prints the jsonl path" {
    command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
    local proj="$BATS_TEST_TMPDIR/zsh_repo.v3"
    mkdir -p "$proj"
    local cfg="$BATS_TEST_TMPDIR/zcfg"
    local slug; slug="$(oracle_slug "$proj")"
    local sd="$cfg/projects/$slug"
    mkdir -p "$sd"
    : > "$sd/zid5678-session.jsonl"
    local wrapper="$BATS_TEST_DIRNAME/../share/claude-isolation.sh"
    run zsh -c "source '$wrapper'; cd '$proj'; CLAUDE_CONFIG_DIR='$cfg' _ccage_resume_locate_jsonl zid5678"
    [ "$status" -eq 0 ]
    [[ "$output" == *"zid5678-session.jsonl" ]]
}

@test "pricing: the shipping Opus resolves by name in the resume table too" {
    # Companion to the same assertion in test_handoff.bats. The two pricing
    # tables are hand-synced (a documented limitation), so a model added to one
    # and not the other is the exact drift this pins down. claude-opus-5 used to
    # match nothing here and fall to the catch-all, which is the Opus rate --
    # correct only by coincidence.
    [ "$(_ccage_price input claude-opus-5)" = 5 ]
    [ "$(_ccage_price input 'claude-opus-5[1m]')" = 5 ]
}

# ===== warm vs cold resume (measured 2026-10-05, Claude Code 2.1.289) =====
# An interactive session resumed with `-r` 2 min after it ran READ the whole
# prior prefix from cache on Opus 5.5 (94,770 read / 341 written), Sonnet 5.5
# (68,391 / 454) and Haiku 4.5. So within the cache lifetime a resume costs a cache
# READ, and only an expired cache costs the full rewrite.

@test "cache state: warm inside the session's cache lifetime, cold past it" {
    local now=1791200000 ts
    ts() { date -u -d "@$((now - $1))" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null \
        || date -u -r "$((now - $1))" +%Y-%m-%dT%H:%M:%S.000Z; }
    [ "$(_ccage_resume_cache_state "$(ts 600)"  1h "$now")" = warm ]   # 10 min, 1h tier
    [ "$(_ccage_resume_cache_state "$(ts 3660)" 1h "$now")" = cold ]   # 61 min
    [ "$(_ccage_resume_cache_state "$(ts 240)"  5m "$now")" = warm ]   # 4 min, 5m tier
    [ "$(_ccage_resume_cache_state "$(ts 360)"  5m "$now")" = cold ]   # 6 min
    # Unknown tier is held to the SHORT lifetime: a wrong "warm" hides a real bill.
    [ "$(_ccage_resume_cache_state "$(ts 240)"  unknown "$now")" = warm ]
    [ "$(_ccage_resume_cache_state "$(ts 600)"  unknown "$now")" = cold ]
    [ "$(_ccage_resume_cache_state "" 1h "$now")" = cold ]             # no timestamp
}

@test "prices: Claude Code's own list wins; a broken or unknown entry falls to the table" {
    export CCAGE_ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$CCAGE_ROOT/.claude-a" "$CCAGE_ROOT/.claude-b"
    local rates='"outputTokens":70,"promptCacheWriteTokens":8,"promptCacheWrite1hTokens":14,"promptCacheReadTokens":0.3'
    # claude-nova-7 is in no table; Opus 5.6 has a new price; Sonnet 5.6 lost a field.
    printf '{"additionalModelCostsCache":{"claude-nova-7":{"inputTokens":7,%s,"longPrompt":{"abovePromptTokens":100,"inputTokens":9,%s}},"claude-opus-5-6":{"inputTokens":6,%s},"claude-sonnet-5-6":{"inputTokens":99}}}' \
        "$rates" "$rates" "$rates" > "$CCAGE_ROOT/.claude-a/.claude.json"
    touch -d '2026-01-01' "$CCAGE_ROOT/.claude-a/.claude.json" 2>/dev/null || touch -t 202601010000 "$CCAGE_ROOT/.claude-a/.claude.json"
    printf 'not json' > "$CCAGE_ROOT/.claude-b/.claude.json"     # newer, and unreadable
    [ "$(_ccage_rates 'claude-nova-7[1m]')" = "7 70 8 14 0.3 known" ]
    [ "$(_ccage_price input claude-nova-7-20270101)" = 7 ]
    [ "$(_ccage_price input claude-nova-7 101)" = 9 ]
    [ "$(_ccage_price input claude-opus-5-6)" = 6 ]
    [ "$(_ccage_price input claude-sonnet-5-6)" = 2 ]
    [ "$(_ccage_price source claude-sonnet-5-6)" = known ]
    [ "$(_ccage_price source claude-fable-5-20261101)" = known ]
    # Priced from a relative, so never called known.
    local m
    for m in claude-vega-9 'claude-opus-5-7[1m]' claude-opus-5-10 claude-haiku-5-6; do
        [ "$(_ccage_price source "$m")" = guess ]
    done
}

@test "cache read price follows the per-model multiplier" {
    [ "$(_ccage_price read claude-opus-5-5)" = 0.2 ]     # 4 x 0.05
    [ "$(_ccage_price read claude-sonnet-5-5)" = 0.1 ]   # 2 x 0.05
    [ "$(_ccage_price read claude-opus-4-8)" = 0.5 ]     # 5 x 0.10
    [ "$(_ccage_price read claude-fable-5-1)" = 0.25 ]   # 10 x 0.025
    [ "$(_ccage_price read claude-fable-5-2)" = 0.2 ]    # 8 x 0.025
    [ "$(_ccage_price read claude-haiku-4-5)" = 0.1 ]
    [ "$(_ccage_price read claude-fable-5-20261101)" = 1 ]   # a dated Fable 5, not 5.2
    [ "$(_ccage_price input 'claude-fable-5-2[1m]')" = 8 ]
}

@test "cost: Haiku 5.5 is priced by prompt size, 5x over 100,000 tokens" {
    run _ccage_resume_compute_cost 1019000 claude-haiku-5-5 cold     # 1M x $1/M, +-25%
    [ "$output" = "$(printf '0.75\t1.25\t1000000')" ]
    [ "$(_ccage_price write_1h claude-haiku-5-5 100000)" = 0.2 ]
    [ "$(_ccage_price write_1h claude-haiku-5-5 100001)" = 1 ]
}

@test "cost: the band, the prefix and the peak floor come from CCAGE_ESTIMATE_BAND_PCT, CCAGE_PREFIX_TOKENS and CCAGE_PEAK_MIN_CACHE_READ" {
    # 1M rewritten tokens x $8/M = $8, shown as +-50%; the default prefix of 19k no longer comes off.
    CCAGE_ESTIMATE_BAND_PCT=50 CCAGE_PREFIX_TOKENS=0 run _ccage_resume_compute_cost 1000000 claude-opus-5-5 cold
    [ "$output" = "$(printf '4.00\t12.00\t1000000')" ]
    # minimal.jsonl's biggest cache read is 22000: a floor above it leaves no substantive turn.
    CCAGE_PEAK_MIN_CACHE_READ=30000 run _ccage_resume_session_summary "$FIXTURES/minimal.jsonl"
    [[ "$output" == 0$'\t'* ]]
}

@test "cost: a bad CCAGE_ESTIMATE_BAND_PCT, CCAGE_PREFIX_TOKENS or CCAGE_PEAK_MIN_CACHE_READ keeps the default, silently" {
    CCAGE_ESTIMATE_BAND_PCT=wide CCAGE_PREFIX_TOKENS=-5 run _ccage_resume_compute_cost 1019000 claude-opus-5-5 cold
    [ "$output" = "$(printf '6.00\t10.00\t1000000')" ]
    CCAGE_PEAK_MIN_CACHE_READ=lots run _ccage_resume_session_summary "$FIXTURES/minimal.jsonl"
    [[ "$output" == 22000$'\t'* ]]
}

@test "cost: a warm resume is priced as a read of the prefix, a cold one as a rewrite" {
    run _ccage_resume_compute_cost 1000000 claude-opus-5-5 warm
    [ "$output" = "$(printf '0.15\t0.25\t1000000')" ]                 # 1M x $0.20/M
    run _ccage_resume_compute_cost 1019000 claude-opus-5-5 cold
    [ "$output" = "$(printf '6.00\t10.00\t1000000')" ]                # (1.019M-19k) x $8/M
    run _ccage_resume_compute_cost 1019000 claude-opus-5-5            # default = cold
    [ "$output" = "$(printf '6.00\t10.00\t1000000')" ]
}

@test "summary reports the cache tier the session actually used" {
    local f="$BATS_TEST_TMPDIR/tier.jsonl"
    printf '%s\n' \
      '{"type":"assistant","sessionId":"s1","timestamp":"2026-10-05T13:00:00.000Z","message":{"model":"claude-opus-5-5","usage":{"cache_read_input_tokens":50000,"cache_creation":{"ephemeral_1h_input_tokens":900,"ephemeral_5m_input_tokens":0}}}}' > "$f"
    IFS=$'\t' read -r _ _ _ _ tier < <(_ccage_resume_session_summary "$f")
    [ "$tier" = 1h ]
    sed 's/"ephemeral_1h_input_tokens":900,"ephemeral_5m_input_tokens":0/"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":900/' "$f" > "$f.5m"
    IFS=$'\t' read -r _ _ _ _ tier < <(_ccage_resume_session_summary "$f.5m")
    [ "$tier" = 5m ]
    IFS=$'\t' read -r _ _ _ _ tier < <(_ccage_resume_session_summary "$FIXTURES/minimal.jsonl")
    [ "$tier" = unknown ]
}

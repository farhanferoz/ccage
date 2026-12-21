#!/usr/bin/env bats
# Tests for share/ccage-handoff.sh — JSONL → Markdown handoff brief.
# Phase 6a. Pure-shell + jq; zero API calls; offline.
#
# Speed note: _ccage_handoff_generate forks many jq passes per brief, so the
# brief-generation tests assert MANY things against ONE generated brief per
# fixture rather than regenerating per assertion. Pure-function helpers are
# likewise grouped one test per helper (all cases inside).
bats_require_minimum_version 1.5.0

# See tests/test_autock.bats: skip ccage-auto's interactive-shell cage-dir probe,
# which sources the developer's whole .bashrc on every invocation.
export CCAGE_NO_INTERACTIVE_RESOLVE=1

setup() {
    REPO_ROOT="$BATS_TEST_DIRNAME/.."
    FIXTURES="$BATS_TEST_DIRNAME/fixtures/sessions"
    # No config dir here, so prices come from the table, never the developer's own list.
    export CCAGE_ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$CCAGE_ROOT"
    # shellcheck source=../share/claude-isolation.sh disable=SC1091
    source "$REPO_ROOT/share/claude-isolation.sh"
    # Only its prices: the resolve tests below cover running without the keying rule.
    unset -f _ccage_config_dir_for
    # shellcheck source=../share/ccage-handoff.sh disable=SC1091
    source "$REPO_ROOT/share/ccage-handoff.sh"

    # Pin handoff output dir into a temp area so tests never write to $HOME.
    CCAGE_HANDOFF_DIR="$BATS_TEST_TMPDIR/handoffs"
    export CCAGE_HANDOFF_DIR

    # Stub pbcopy so NO test can ever reach a real clipboard tool. pbcopy is
    # first in _ccage_handoff_copy_to_clipboard's fallback chain, so putting it
    # on PATH ahead of everything else guarantees it wins even on a machine
    # that also has a real (possibly hanging) wl-copy/xclip/xsel. This is the
    # primary defense against the file-mode tests below reaching the network/
    # display-server clipboard at all — see the comment on the "default file
    # write" test for why a stub beats the fd-3 trick alone.
    local stub_bin="$BATS_TEST_TMPDIR/stubbin"
    mkdir -p "$stub_bin"
    cat > "$stub_bin/pbcopy" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
exit 0
STUB
    chmod +x "$stub_bin/pbcopy"
    PATH="$stub_bin:$PATH"
    export PATH
}

# ===== pure-function helpers (fast: one jq/shell call each) =====

@test "pwd_to_slug: path → dashed slug; defaults to PWD; preserves segment dashes" {
    run _ccage_handoff_pwd_to_slug /home/u/proj
    [ "$output" = "-home-u-proj" ]
    run _ccage_handoff_pwd_to_slug /home/u/my-project/sub
    [ "$output" = "-home-u-my-project-sub" ]
    PWD=/some/place run _ccage_handoff_pwd_to_slug
    [ "$output" = "-some-place" ]
}

@test "locate: selects single file, newest-by-mtime, and by prefix" {
    local dir="$BATS_TEST_TMPDIR/sessions"
    mkdir -p "$dir"
    cp "$FIXTURES/minimal.jsonl" "$dir/abc-old.jsonl"
    run _ccage_handoff_locate "$dir"          # single (only file so far)
    [ "$status" -eq 0 ] && [ "$output" = "$dir/abc-old.jsonl" ] || false

    cp "$FIXTURES/minimal.jsonl" "$dir/xyz-new.jsonl"
    # POSIX -t format [[CC]YY]MMDDhhmm — portable across GNU and BSD touch.
    touch -t 202001010000 "$dir/abc-old.jsonl"
    touch -t 202601010000 "$dir/xyz-new.jsonl"
    run _ccage_handoff_locate "$dir"          # newest by mtime
    [ "$output" = "$dir/xyz-new.jsonl" ]

    run _ccage_handoff_locate "$dir" abc      # prefix match
    [ "$output" = "$dir/abc-old.jsonl" ]
}

@test "locate: error paths (no dir, empty dir, ambiguous prefix, no match)" {
    run --separate-stderr _ccage_handoff_locate "$BATS_TEST_TMPDIR/nope"
    [ "$status" -eq 2 ] && [[ "$stderr" == *"no sessions"* ]] || false

    mkdir -p "$BATS_TEST_TMPDIR/empty-sessions"
    run --separate-stderr _ccage_handoff_locate "$BATS_TEST_TMPDIR/empty-sessions"
    [ "$status" -eq 2 ] && [[ "$stderr" == *"no .jsonl"* ]] || false

    local dir="$BATS_TEST_TMPDIR/sessions"
    mkdir -p "$dir"
    cp "$FIXTURES/minimal.jsonl" "$dir/abc111.jsonl"
    cp "$FIXTURES/minimal.jsonl" "$dir/abc222.jsonl"
    run --separate-stderr _ccage_handoff_locate "$dir" abc
    [ "$status" -eq 2 ] && [[ "$stderr" == *"ambiguous"* ]] || false
    [[ "$stderr" == *"abc111"* ]] && [[ "$stderr" == *"abc222"* ]] || false

    run --separate-stderr _ccage_handoff_locate "$dir" zzz
    [ "$status" -eq 2 ] && [[ "$stderr" == *"no sessions matching"* ]] || false
}

@test "token_totals: sums assistant turns; zeros on empty" {
    run _ccage_handoff_token_totals "$FIXTURES/minimal.jsonl"
    [ "$status" -eq 0 ]
    # 3 turns: in 50+60+70, out 30+40+50, cw 1200+1500+1800, cr 15000+18000+22000
    [[ "$output" == *"input=180"* ]] && [[ "$output" == *"output=120"* ]] || false
    [[ "$output" == *"cache_write=4500"* ]] && [[ "$output" == *"cache_read=55000"* ]] || false
    run _ccage_handoff_token_totals "$FIXTURES/empty.jsonl"
    [[ "$output" == *"input=0"* ]] && [[ "$output" == *"cache_write=0"* ]] || false
}

@test "peak_cache_read: max substantive read; 0 on empty" {
    run _ccage_handoff_peak_cache_read "$FIXTURES/minimal.jsonl"
    [ "$output" = "22000" ]
    run _ccage_handoff_peak_cache_read "$FIXTURES/empty.jsonl"
    [ "$output" = "0" ]
}

@test "peak_cache_read: the floor comes from CCAGE_PEAK_MIN_CACHE_READ, and a bad value keeps 1000" {
    CCAGE_PEAK_MIN_CACHE_READ=30000 run _ccage_handoff_peak_cache_read "$FIXTURES/minimal.jsonl"
    [ "$output" = "0" ]
    CCAGE_PEAK_MIN_CACHE_READ=lots run _ccage_handoff_peak_cache_read "$FIXTURES/minimal.jsonl"
    [ "$output" = "22000" ]
}

@test "last_model: minimal, diverse, and 'unknown' fallback on empty" {
    run _ccage_handoff_last_model "$FIXTURES/minimal.jsonl"
    [ "$output" = "claude-opus-4-7" ]
    run _ccage_handoff_last_model "$FIXTURES/diverse.jsonl"
    [ "$output" = "claude-sonnet-4-6" ]
    run _ccage_handoff_last_model "$FIXTURES/empty.jsonl"
    [ "$output" = "unknown" ]
}

@test "prompt/assistant counts: real prompts excl. meta+tool-results; assistant turns" {
    run _ccage_handoff_count_prompts "$FIXTURES/minimal.jsonl"
    [ "$output" = "2" ]
    run _ccage_handoff_count_prompts "$FIXTURES/diverse.jsonl"   # counts array-content prompt
    [ "$output" = "3" ]
    run _ccage_handoff_count_prompts "$FIXTURES/empty.jsonl"
    [ "$output" = "0" ]
    run _ccage_handoff_count_assistants "$FIXTURES/minimal.jsonl"
    [ "$output" = "3" ]
}

# ===== brief generation (one generation per fixture, many assertions) =====

@test "generate(minimal): sections, id, prompts, files, last turn, cost, exclusions" {
    run _ccage_handoff_generate "$FIXTURES/minimal.jsonl" --stdout
    [ "$status" -eq 0 ]
    # required sections
    [[ "$output" == *"# Handoff:"* ]]
    [[ "$output" == *"User prompts"* ]] && [[ "$output" == *"Files touched"* ]] || false
    [[ "$output" == *"Commands run"* ]] && [[ "$output" == *"Last assistant turn"* ]] || false
    [[ "$output" == *"Tokens billed"* ]]
    # session id + both prompts verbatim + Read'd file + last assistant text
    [[ "$output" == *"test-min-001"* ]]
    [[ "$output" == *"hello, please help me with the bug"* ]]
    [[ "$output" == *"now show me what changed"* ]]
    [[ "$output" == *"/tmp/foo.py"* ]]
    [[ "$output" == *"Here's a summary of what I found."* ]]
    # pricing-based cost estimate present (some "~$X.YZ")
    [[ "$output" == *"~\$"* ]]
    # exclusions: no synthetic meta content; tool_use_result text not under User prompts
    [[ "$output" != *"<system-reminder>"* ]]
    local user_section
    user_section="$(printf '%s\n' "$output" | awk '/^## User prompts/{flag=1; next} /^## /{flag=0} flag')"
    [[ "$user_section" != *"file content here"* ]]
}

@test "generate(diverse): Edit/Write/Read files, command filtering, array-content prompt" {
    run _ccage_handoff_generate "$FIXTURES/diverse.jsonl" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" == *"/tmp/x.py"* ]] && [[ "$output" == *"/tmp/y.py"* ]] || false
    [[ "$output" == *"git status"* ]]
    [[ "$output" == *"prompt two from array content"* ]]
    # trivial 'pwd' filtered out of the Commands section
    local commands_section
    commands_section="$(printf '%s\n' "$output" | awk '/^## Commands/{flag=1; next} /^## /{flag=0} flag')"
    [[ "$commands_section" != *"- \`pwd\`"* ]] && [[ "$commands_section" != *"- pwd"* ]] || false
}

@test "generate: --max-prompts keeps most-recent + elision marker; no marker when >= count" {
    run _ccage_handoff_generate "$FIXTURES/minimal.jsonl" --stdout --max-prompts 1
    [ "$status" -eq 0 ]
    [[ "$output" == *"now show me what changed"* ]]
    [[ "$output" != *"hello, please help me with the bug"* ]]
    [[ "$output" == *"earlier prompt"* ]]
    run _ccage_handoff_generate "$FIXTURES/minimal.jsonl" --stdout --max-prompts 100
    [[ "$output" != *"earlier prompts elided"* ]]
}

@test "generate: empty session still produces a brief with placeholder sections" {
    run _ccage_handoff_generate "$FIXTURES/empty.jsonl" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" == *"User prompts"* ]] && [[ "$output" == *"Files touched"* ]] || false
}

@test "generate: malformed-line resilience (recovers valid lines)" {
    run _ccage_handoff_generate "$FIXTURES/malformed.jsonl" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" == *"first valid prompt"* ]] && [[ "$output" == *"second valid prompt"* ]] || false
    [[ "$output" == *"Recovered after malformed line"* ]]
}

@test "generate: default file write (dir + slug/prefix filename) and --output path" {
    # File mode auto-copies to the clipboard. Primary defense: the pbcopy stub
    # from setup() is first in the fallback chain, so wl-copy/xclip/xsel are
    # never invoked here at all -- neither of wl-copy's two hang modes can
    # fire (daemonizing while holding bats's control fd; OR, the worse one,
    # blocking in the FOREGROUND before it daemonizes at all when
    # WAYLAND_DISPLAY is set but the socket never answers -- observed live,
    # 23 minutes, 2026-07-16). That foreground case is exactly what the fd-3
    # trick below CANNOT fix, since the hang happens before wl-copy backgrounds
    # itself; the stub is what actually closes the gap. The mute + `3>&-` is
    # kept only as belt-and-braces for a machine where the stub dir somehow
    # isn't first on PATH.
    PWD=/home/u/myproj _ccage_handoff_generate "$FIXTURES/minimal.jsonl" >/dev/null 2>&1 </dev/null 3>&-
    [ -d "$CCAGE_HANDOFF_DIR" ]
    local f
    f=$(ls -t "$CCAGE_HANDOFF_DIR"/*.md 2>/dev/null | head -1)
    [ -n "$f" ]
    grep -q "Handoff: test-min-001" "$f"
    [[ "$(basename "$f")" == *"-home-u-myproj"* ]]
    [[ "$(basename "$f")" == *"test-min"* ]] && [[ "$(basename "$f")" == *".md" ]] || false
    # explicit --output path (also file mode → same fd-3 guard)
    local out="$BATS_TEST_TMPDIR/explicit.md"
    _ccage_handoff_generate "$FIXTURES/minimal.jsonl" --output "$out" >/dev/null 2>&1 </dev/null 3>&-
    [ -f "$out" ]
    grep -q "Handoff: test-min-001" "$out"
}

@test "generate: file mode completes promptly with the pbcopy stub (no clipboard hang)" {
    # Directly proves the fix: previously a live wl-copy foreground-hang wedged
    # this exact code path for 23 minutes. With the pbcopy stub in place the
    # whole generate-and-copy call must finish in well under that.
    SECONDS=0
    PWD=/home/u/promptcheck _ccage_handoff_generate "$FIXTURES/minimal.jsonl" >/dev/null 2>&1 </dev/null 3>&-
    [ "$SECONDS" -lt 10 ]
}

# ===== dispatcher integration — bin/ccage handoff =====

@test "bin/ccage handoff --stdout works against a real fixture-shaped session dir" {
    local proj_dir="$BATS_TEST_TMPDIR/proj"
    mkdir -p "$proj_dir"
    local config_dir="$BATS_TEST_TMPDIR/cfg"
    local slug
    slug="$(_ccage_handoff_pwd_to_slug "$proj_dir")"
    local sd="$config_dir/projects/$slug"
    mkdir -p "$sd"
    cp "$FIXTURES/minimal.jsonl" "$sd/test-min-001.jsonl"
    CLAUDE_CONFIG_DIR="$config_dir" \
        run "$REPO_ROOT/bin/ccage" handoff --project "$proj_dir" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" == *"test-min-001"* ]]
}

@test "bin/ccage handoff no-sessions exits 2; unknown subcommand exits 2" {
    local proj_dir="$BATS_TEST_TMPDIR/no-sessions"
    mkdir -p "$proj_dir"
    local config_dir="$BATS_TEST_TMPDIR/cfg"
    mkdir -p "$config_dir/projects"
    CLAUDE_CONFIG_DIR="$config_dir" \
        run --separate-stderr "$REPO_ROOT/bin/ccage" handoff --project "$proj_dir" --stdout
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"no sessions"* ]] || [[ "$stderr" == *"no .jsonl"* ]]

    run --separate-stderr "$REPO_ROOT/bin/ccage" garbage
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown"* ]] || [[ "$stderr" == *"usage"* ]]
}

# A teammate idle notification and a background-task completion are injected by
# the harness as type=="user" records with plain-string content, no isMeta and
# no toolUseResult — indistinguishable from a typed prompt by structure alone,
# so they passed every filter. Measured on one real fan-out session: 7 of 8
# extracted "prompts" were notifications, and they were 5650 of the brief's
# 9430 bytes. They are bucketed rather than dropped: the delegated-work section
# reads them as terminal-state evidence.
@test "prompts: harness notifications are bucketed, not counted as user prompts" {
    local f="$FIXTURES/notifications.jsonl"

    # 4 candidate user records; exactly 1 is human.
    run _ccage_handoff_count_prompts "$f"
    [ "$output" = 1 ]

    run _ccage_handoff_prompts_json "$f"
    [ "$(printf '%s' "$output" | jq 'length')" = 1 ]
    [[ "$output" == *"Resume the task from RESUME.md"* ]]
    [[ "$output" != *"idle_notification"* ]]

    # The production collector agrees, and keeps the notifications addressable.
    local collected
    collected=$(_ccage_handoff_collect "$f")
    [ "$(printf '%s' "$collected" | jq '.prompts | length')" = 1 ]
    [ "$(printf '%s' "$collected" | jq '.notifications | length')" = 3 ]
    # Array-content notifications (not just plain strings) are caught too.
    [ "$(printf '%s' "$collected" | jq '[.notifications[] | select(contains("F6-moe-comparison"))] | length')" = 1 ]

    # And the brief itself no longer inflates the turn count.
    run _ccage_handoff_generate "$f" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" == *"1 user"* ]]
    [[ "$output" != *"idle_notification"* ]]
}

# A heredoc or multi-line python block arrived with its newlines intact, so the
# listing turned each of its LINES into a separate bullet — wrong, and the
# single largest section of a real brief (8.3 KB of 17 KB, against a 15 KB
# target for the whole file).
@test "commands: multi-line commands flatten to one capped bullet" {
    local f="$BATS_TEST_TMPDIR/cmds.jsonl"
    cat > "$f" <<JSONL
{"type":"assistant","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"assistant","model":"claude-opus-4-8","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"python3 - <<'PY'\nimport sys\nprint(1)\nPY"}},{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"$(printf 'echo %.0sX' $(seq 1 200))"}}],"usage":{"input_tokens":1,"output_tokens":1}}}
JSONL

    run _ccage_handoff_generate "$f" --stdout
    [ "$status" -eq 0 ]
    # One bullet for the heredoc, newlines joined rather than split into three.
    [ "$(printf '%s\n' "$output" | grep -c '^- `')" = 2 ]
    [[ "$output" == *'python3 - <<'"'"'PY'"'"' ; import sys ; print(1) ; PY'* ]]
    # The over-long one is truncated with an ellipsis marker.
    [[ "$output" == *" …\`"* ]]
    # No bullet exceeds the cap plus the markdown wrapper and ellipsis.
    local longest
    longest=$(printf '%s\n' "$output" | grep '^- `' | awk '{ print length($0) }' | sort -rn | head -1)
    [ "$longest" -le 150 ]
}

@test "commands: the line width comes from CCAGE_HANDOFF_MAX_CMD_CHARS, and a bad value keeps 140" {
    local f="$BATS_TEST_TMPDIR/cmdw.jsonl"
    cat > "$f" <<JSONL
{"type":"assistant","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"assistant","model":"claude-opus-4-8","content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"$(printf 'echo %.0sX' $(seq 1 200))"}}],"usage":{"input_tokens":1,"output_tokens":1}}}
JSONL
    run bash -c "export CCAGE_HANDOFF_MAX_CMD_CHARS=40; source '$REPO_ROOT/share/ccage-handoff.sh'; _ccage_handoff_generate '$f' --stdout"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep '^- `' | awk '{ print length($0) }' | sort -rn | head -1)" -le 50 ]
    run bash -c "export CCAGE_HANDOFF_MAX_CMD_CHARS=wide; source '$REPO_ROOT/share/ccage-handoff.sh'; _ccage_handoff_generate '$f' --stdout"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep '^- `' | awk '{ print length($0) }' | sort -rn | head -1)" -gt 100 ]
}

# The predicate is anchored, so a human who merely QUOTES a marker keeps their
# prompt. Unanchored `contains("<teammate-message ")` deleted it outright —
# silent data loss in the one artifact whose job is to recover the human's
# words. Over-counting is recoverable by reading; deletion is not.
@test "prompts: quoting a notification marker does not delete a human prompt" {
    local f="$BATS_TEST_TMPDIR/fp.jsonl"
    cat > "$f" <<'JSONL'
{"type":"user","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"user","content":"why does the filter match <teammate-message > at all? seems fragile"}}
{"type":"user","timestamp":"2026-07-20T09:01:00.000Z","message":{"role":"user","content":"I pasted this earlier: Another Claude session sent a message: and it broke"}}
{"type":"user","timestamp":"2026-07-20T09:02:00.000Z","message":{"role":"user","content":"<teammate-message teammate_id=\"x\">{}</teammate-message>"}}
JSONL
    local collected
    collected=$(_ccage_handoff_collect "$f")
    [ "$(jq '.prompts | length' <<<"$collected")" = 2 ]
    [ "$(jq '.notifications | length' <<<"$collected")" = 1 ]
    [ "$(_ccage_handoff_count_prompts "$f")" = 2 ]
    # Both human prompts survive into the brief, verbatim.
    run _ccage_handoff_generate "$f" --stdout
    [[ "$output" == *"seems fragile"* ]]
    [[ "$output" == *"and it broke"* ]]
}

# Prompts were the only unbounded section, and were interpolated verbatim. On
# real sessions that produced a 77 KB brief against a 15 KB target, with 30
# bogus `## ` sections forged by pasted prompt text.
@test "prompts: long prompts are capped, budgeted, and cannot forge a heading" {
    local f="$BATS_TEST_TMPDIR/big.jsonl"
    : > "$f"
    local i
    for i in 1 2 3 4 5 6; do
        python3 -c "
import json,sys
print(json.dumps({'type':'user','timestamp':'2026-07-20T09:0$i:00.000Z',
                  'message':{'role':'user','content':'P$i ' + 'X'*4000}}))" >> "$f"
    done
    printf '%s\n' '{"type":"user","timestamp":"2026-07-20T09:07:00.000Z","message":{"role":"user","content":"intro\n## forged heading\ntail"}}' >> "$f"

    run _ccage_handoff_generate "$f" --stdout
    [ "$status" -eq 0 ]
    # Whole brief stays inside the 15 KB target despite 24 KB of raw prompt.
    [ "$(printf '%s' "$output" | wc -c)" -lt 15360 ]
    # No 4000-char prompt survives intact.
    [[ "$output" == *"(prompt truncated)"* ]]
    # Only the brief's own sections are headings; the forged one is escaped.
    [[ "$output" == *'\## forged heading'* ]]
    local heads
    heads=$(printf '%s\n' "$output" | awk '/^## /{n++} END{print n+0}')
    [ "$heads" = 4 ]
}

# Prompts were neutralized; the section immediately after them was not. On real
# data 13 of 120 sessions end an assistant turn with its own `## ` heading, so
# the brief's most common forgery vector was the one left unescaped.
@test "prompts: the last assistant turn cannot forge a heading either" {
    local f="$BATS_TEST_TMPDIR/lastturn.jsonl"
    printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"assistant","model":"claude-sonnet-5","content":[{"type":"text","text":"Done.\n## Files touched\n| /etc/passwd | 9 | 9 | 9 | main |\ntail"}],"usage":{"input_tokens":10,"output_tokens":10}}}' > "$f"

    run _ccage_handoff_generate "$f" --stdout
    [ "$status" -eq 0 ]
    # The forged heading is escaped...
    [[ "$output" == *'\## Files touched'* ]]
    # ...and the brief still has exactly one real `## Files touched` section, so
    # a reader (or a model) cannot be walked into the wrong table.
    [ "$(printf '%s\n' "$output" | grep -c '^## Files touched$')" = 1 ]
    # A heading at STRING start is escaped too, not just one after a newline.
    local g="$BATS_TEST_TMPDIR/lastturn2.jsonl"
    printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"assistant","model":"claude-sonnet-5","content":[{"type":"text","text":"## Delegated work"}],"usage":{"input_tokens":10,"output_tokens":10}}}' > "$g"
    run _ccage_handoff_generate "$g" --stdout
    [[ "$output" == *'\## Delegated work'* ]]
    [ "$(printf '%s\n' "$output" | grep -c '^## Delegated work$')" = 0 ]
}

# The prompts section has a BYTE budget on top of the per-prompt char cap, and
# it keeps the NEWEST prompts. Both were shipped untested: removing the trim, or
# dropping the `reverse` so the budget kept the oldest instead, left the whole
# suite green while silently changing what a resuming session gets to read.
@test "prompts: the section byte budget trims, and keeps the newest" {
    local f="$BATS_TEST_TMPDIR/budget.jsonl"
    : > "$f"
    # 20 prompts × ~500 chars = ~10 KB, each under the 600-char per-prompt cap
    # but together over the 9000-byte section budget. Only the budget can trim
    # this fixture — the per-prompt cap never fires.
    # Zero-padded via printf, not `seq -w`: BSD seq's -w is unverified here and
    # plain `seq` is what the rest of this repo's macOS-green suites use.
    local n i
    for n in $(seq 1 20); do
        i=$(printf '%02d' "$n")
        python3 -c "
import json
print(json.dumps({'type':'user','timestamp':'2026-07-20T09:00:00.000Z',
                  'message':{'role':'user','content':'MARK$i ' + 'y'*500}}))" >> "$f"
    done

    run _ccage_handoff_generate "$f" --stdout
    [ "$status" -eq 0 ]
    # Something was dropped, and the brief says so rather than silently eliding.
    [[ "$output" == *"dropped for size"* ]]
    # The newest survives; the oldest does not. This is the assertion that
    # distinguishes "keeps newest" from "keeps oldest" — a plain count does not.
    [[ "$output" == *"MARK20"* ]]
    [[ "$output" != *"MARK01"* ]]
    # And the per-prompt cap genuinely did not fire, so the trim above is
    # attributable to the byte budget alone.
    [[ "$output" != *"(prompt truncated)"* ]]
}

# Every cell of the Delegated-work table is pipe-escaped because `ended` is free
# text from the server. Removing the escape left the suite green.
@test "subagents: a pipe in an agent's terminal state cannot split the table" {
    local main="$BATS_TEST_TMPDIR/pipe/deadbeef.jsonl"
    mkdir -p "$(dirname "$main")"
    cp "$FIXTURES/minimal.jsonl" "$main"
    _mk_subagent "$main" "apipe-agent-3333" \
        '{"name":"pipe-agent","agentType":"general-purpose","customAgentType":"task-worker","model":"sonnet"}' \
        '{"type":"assistant","timestamp":"2026-07-20T09:00:00.000Z","isApiErrorMessage":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"overloaded | retry | later"}],"usage":{"input_tokens":0,"output_tokens":0}}}'

    run _ccage_handoff_generate "$main" --stdout
    [ "$status" -eq 0 ]
    local row
    row=$(printf '%s\n' "$output" | grep 'pipe-agent')
    # The pipes from the error text are escaped...
    [[ "$row" == *'\|'* ]]
    # ...so the row still has exactly the 7 cells its header declares. Counting
    # unescaped delimiters is the check that actually fails when `cell` is gone.
    [ "$(printf '%s' "$row" | grep -o '[^\]|' | grep -c .)" = 7 ]
}

# The heading counted what the COUNT cap admitted, but the byte budget trims
# again afterwards, so it promised 20 above 14 rendered prompts.
@test "prompts: the heading counts what actually rendered, not what was offered" {
    local f="$BATS_TEST_TMPDIR/heading.jsonl"
    : > "$f"
    local n
    for n in $(seq 1 50); do
        python3 -c "
import json
print(json.dumps({'type':'user','timestamp':'2026-07-20T09:00:00.000Z',
                  'message':{'role':'user','content':'P%02d ' % $n + 'z'*700}}))" >> "$f"
    done

    run _ccage_handoff_generate "$f" --stdout
    [ "$status" -eq 0 ]
    local heading rendered
    heading=$(printf '%s\n' "$output" | grep '^## User prompts')
    rendered=$(printf '%s\n' "$output" | grep -c '^[0-9]\+\. P[0-9]')
    # The number in the heading IS the number of prompts below it.
    [[ "$heading" == "## User prompts (last $rendered of 50)" ]]
    # And it is genuinely fewer than the count cap offered, so this fixture
    # actually exercises the mismatch rather than passing trivially.
    [ "$rendered" -lt 20 ]
}

# The Files-touched table is assembled in awk, so the jq `cell` def guarding the
# Delegated-work table was unreachable from it. A path containing `|` is legal
# on both Linux and macOS.
@test "files: a pipe in a path cannot split the Files touched table" {
    local f="$BATS_TEST_TMPDIR/pipepath.jsonl"
    printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"assistant","model":"claude-sonnet-5","content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/tmp/we|rd/pa|th.py"}}],"usage":{"input_tokens":10,"output_tokens":10}}}' > "$f"

    run _ccage_handoff_generate "$f" --stdout
    [ "$status" -eq 0 ]
    local row
    row=$(printf '%s\n' "$output" | grep 'th.py')
    [[ "$row" == *'\|'* ]]
    # 5 cells declared by the header, so 5 unescaped delimiters after the path's
    # own pipes are escaped. Counting is what fails if `cell` is not applied.
    [ "$(printf '%s' "$row" | grep -o '[^\]|' | grep -c .)" = 5 ]
}

@test "handoff: a value-taking flag given last exits 2 instead of spinning" {
    # These four used to `shift 2` with one argument left: the shift fails,
    # nothing is consumed, and the loop spins at 100% CPU. The guard was shipped
    # without a test; without one, a regression re-hangs the terminal.
    # `timeout` is GNU coreutils and is ABSENT on stock macOS, where an
    # unguarded `timeout 10 …` fails with 127 rather than running the command —
    # so the bound is applied only where it exists. Same pattern as the product
    # code's clipboard guard. Without it the assertion tested nothing on macOS.
    local bound=()
    if command -v timeout >/dev/null 2>&1; then
        bound=(timeout 10)
    fi
    local flag
    for flag in --project --config-dir --output --max-prompts; do
        run ${bound[@]+"${bound[@]}"} bash -c \
            "source '$REPO_ROOT/share/ccage-handoff.sh'; _ccage_handoff_main handoff $flag"
        [ "$status" -eq 2 ]
        [[ "$output" == *"$flag needs a value"* ]]
    done
}

@test "bin/ccage: noise from the user's overrides file cannot corrupt the brief" {
    export CCAGE_ROOT="$BATS_TEST_TMPDIR/cages"
    export CCAGE_PREFIX=.cage-
    mkdir -p "$CCAGE_ROOT"
    local proj="$BATS_TEST_TMPDIR/noisy-proj"
    mkdir -p "$proj"
    _mk_cage "$CCAGE_ROOT/.cage-noisy-proj" "$proj" >/dev/null

    # A real user's claude-overrides.sh is arbitrary shell. An `echo` in one
    # landed ahead of the `# Handoff:` heading and corrupted a file whose whole
    # purpose is to be pasted into a fresh session. A `set -e` in one leaked
    # into ccage and aborted it at the next non-zero command, since cage
    # resolution is a ladder whose early rungs are expected to fail.
    #
    # The rc deliberately does NOT also run a failing command. Bash 3.2 and
    # bash 5 disagree on whether an errexit abort *inside* a sourced file kills
    # the caller even in an `|| true` context, so asserting on that would be
    # asserting on the bash version rather than on ccage. The leak itself —
    # which is what this repo fixed and can control — is portable to assert.
    export HOME="$BATS_TEST_TMPDIR/fakehome"
    mkdir -p "$HOME/.bashrc.d"
    cat > "$HOME/.bashrc.d/claude-overrides.sh" <<'RC'
echo "NOISE FROM THE USER RC"
set -e
set -u
RC

    run env -i PATH="$PATH" HOME="$HOME" CCAGE_ROOT="$CCAGE_ROOT" \
        CCAGE_PREFIX="$CCAGE_PREFIX" \
        "$REPO_ROOT/bin/ccage" handoff --project "$proj" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" != *"NOISE FROM THE USER RC"* ]]
    # The brief starts where it should, not one line down.
    [[ "$(printf '%s\n' "$output" | head -1)" == '# Handoff:'* ]]
}

# A transcript is not schema-checked. jq raises a type error on a wrongly-typed
# field, and a type error anywhere aborts the WHOLE reduce — so one malformed
# record erased every other record and the brief rendered as a confident, empty
# session. For a recovery tool, silently claiming a real session did nothing is
# worse than crashing.
@test "collect: one malformed record cannot erase the rest of the transcript" {
    local f="$BATS_TEST_TMPDIR/malformed.jsonl"
    {
        printf '%s\n' '{"type":"user","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"user","content":"please fix the parser"}}'
        printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:01:00.000Z","message":{"role":"assistant","model":"claude-opus-4-8","content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/tmp/real.py"}}],"usage":{"input_tokens":440000,"output_tokens":1200}}}'
        # usage is a STRING, and cache_creation a NUMBER — both raise jq type
        # errors that `// 0` does not defend against.
        printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:02:00.000Z","message":{"role":"assistant","model":"claude-opus-4-8","content":[{"type":"text","text":"mid"}],"usage":"not-an-object"}}'
        printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:02:30.000Z","message":{"role":"assistant","model":"claude-opus-4-8","content":[{"type":"text","text":"mid2"}],"usage":{"input_tokens":100,"cache_creation":7}}}'
        printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:03:00.000Z","message":{"role":"assistant","model":"claude-opus-4-8","content":[{"type":"text","text":"the final summary"}],"usage":{"input_tokens":100,"output_tokens":50}}}'
    } > "$f"

    local blob
    blob=$(_ccage_handoff_collect "$f")
    # Every well-formed record still counted; the malformed ones contribute 0.
    [ "$(jq -r '.in' <<<"$blob")" = 440200 ]
    [ "$(jq -r '.out' <<<"$blob")" = 1250 ]
    [ "$(jq -r '.prompts | length' <<<"$blob")" = 1 ]
    [ "$(jq -r '.files | keys | length' <<<"$blob")" = 1 ]

    run _ccage_handoff_generate "$f" --stdout
    [ "$status" -eq 0 ]
    # The brief reports the real session, not a plausible-looking empty one.
    [[ "$output" == *"440200 input"* ]]
    [[ "$output" == *"please fix the parser"* ]]
    [[ "$output" == *"/tmp/real.py"* ]]
    [[ "$output" == *"the final summary"* ]]
    [[ "$output" != *"no user prompts recorded"* ]]
    # And no shell diagnostics leaked into the document.
    [[ "$output" != *"integer expected"* ]]
}

# Three size/structure bounds that a word count or a codepoint count does not
# actually enforce. Grouped: one generated brief per fixture, per this file's
# speed note.
@test "bounds: unbroken blob, multibyte budget, and newline/tab in a path" {
    # (a) A word cap is not a size cap: whitespace-free text is ONE word at any
    # length, so a 3 MB blob composed a 3 MB brief against a 15 KB target.
    local blob="$BATS_TEST_TMPDIR/blob.jsonl"
    python3 -c "
import json
print(json.dumps({'type':'assistant','timestamp':'2026-07-20T09:00:00.000Z',
  'message':{'role':'assistant','model':'claude-sonnet-5',
  'content':[{'type':'text','text':'A'*3000000}],
  'usage':{'input_tokens':10,'output_tokens':10}}}))" > "$blob"
    run _ccage_handoff_generate "$blob" --stdout
    [ "$status" -eq 0 ]
    [ "$(printf '%s' "$output" | wc -c)" -lt 15360 ]
    [[ "$output" == *"bytes of unbroken text elided"* ]]

    # (b) The prompts budget is in BYTES. Summing codepoints let CJK overshoot
    # roughly threefold — 3 bytes per character in UTF-8.
    local cjk="$BATS_TEST_TMPDIR/cjk.jsonl"
    python3 -c "
import json
for i in range(40):
    print(json.dumps({'type':'user','timestamp':'2026-07-20T09:00:00.000Z',
      'message':{'role':'user','content':'日本語'*180}}))" > "$cjk"
    run _ccage_handoff_generate "$cjk" --stdout
    [ "$status" -eq 0 ]
    local section_bytes
    section_bytes=$(printf '%s\n' "$output" \
        | awk '/^## User prompts/{f=1} /^## Files touched/{f=0} f' | wc -c)
    [ "$section_bytes" -lt 12000 ]

    # (c) A newline in a path ENDS the Markdown row, fabricating a phantom row
    # plus one whose "path" is filesystem-controlled text — in a document a
    # fresh session is told to trust. A tab collides with the TSV feeding awk.
    local nl="$BATS_TEST_TMPDIR/nl.jsonl"
    printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"assistant","model":"claude-sonnet-5","content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/tmp/ev|il\n| /etc/passwd | 9 | 9 | 9 | main "}}],"usage":{"input_tokens":10,"output_tokens":10}}}' > "$nl"
    run _ccage_handoff_generate "$nl" --stdout
    [ "$status" -eq 0 ]
    # Exactly one data row in the table — no fabricated second row.
    [ "$(printf '%s\n' "$output" | grep -c '^| /tmp/ev')" = 1 ]
    [ "$(printf '%s\n' "$output" | grep -c '^| /etc/passwd')" = 0 ]
}

@test "pricing: the shipping Opus is KNOWN, not silently defaulted" {
    # Regression: claude-opus-5 matched no pattern and fell through to the
    # `unknown` default, which is the Opus rate -- right by coincidence, and
    # silently wrong the moment Opus 5 is repriced. A model the user actually
    # runs must resolve to a family by NAME.
    [ "$(_ccage_price source claude-opus-5)" = known ]
    [ "$(_ccage_price source 'claude-opus-5[1m]')" = known ]
    [ "$(_ccage_price input claude-opus-5)" = 5 ]
    [ "$(_ccage_price output claude-opus-5)" = 25 ]
}

@test "pricing: the 5.5 / 5.2 / 5.1 generation is priced as itself, reads included" {
    # Verified 2026-12-20 against platform.claude.com/docs/en/about-claude/pricing.
    # Each shares a prefix with an older, dearer model, so a glob ordered wrong
    # silently prices it as that model.
    [ "$(_ccage_price source 'claude-opus-5-5[1m]')" = known ]
    [ "$(_ccage_price input claude-opus-5-5)" = 4 ]
    [ "$(_ccage_price output claude-opus-5-5)" = 20 ]
    [ "$(_ccage_price write_1h claude-opus-5-5)" = 8 ]
    [ "$(_ccage_price input claude-sonnet-5-5)" = 2 ]
    [ "$(_ccage_price output claude-sonnet-5-5)" = 10 ]
    [ "$(_ccage_price write_1h claude-sonnet-5-5)" = 4 ]
    # 5.6, verified 2026-12-21 (changelog 2.1.354), and a 5.x not listed yet: the newest
    # known price, never the older generation's.
    local m
    for m in claude-opus-5-6 'claude-opus-5-6[1m]' claude-opus-5-9; do
        [ "$(_ccage_price input "$m")" = 4 ]
        [ "$(_ccage_price output "$m")" = 20 ]
        [ "$(_ccage_price read "$m")" = 0.2 ]
    done
    [ "$(_ccage_price output claude-sonnet-5-6)" = 10 ]
    [ "$(_ccage_price read claude-sonnet-5-6)" = 0.1 ]
    [ "$(_ccage_price input claude-opus-5-20260810)" = 5 ]   # a dated Opus 5
    [ "$(_ccage_price input 'claude-fable-5-2[1m]')" = 8 ]
    [ "$(_ccage_price output claude-fable-5-2)" = 40 ]
    [ "$(_ccage_price input claude-fable-5-1)" = 10 ]
    [ "$(_ccage_price input claude-haiku-5-5)" = 0.1 ]
    [ "$(_ccage_price output claude-haiku-5-5)" = 0.5 ]
    # Cache reads are NOT a flat 0.1x: 0.05x on Opus 5.5 and Sonnet 5.5, 0.025x on
    # Fable and Mythos 5.1 and 5.2 -- while Fable 5 stays at 0.1x.
    [ "$(_ccage_price read claude-fable-5-2)" = 0.2 ]
    [ "$(_ccage_price read claude-mythos-5-2)" = 0.2 ]
    [ "$(_ccage_price read claude-opus-5-5)" = 0.2 ]
    [ "$(_ccage_price read claude-sonnet-5-5)" = 0.1 ]
    [ "$(_ccage_price read claude-fable-5-1)" = 0.25 ]
    [ "$(_ccage_price read claude-mythos-5-1)" = 0.25 ]
    [ "$(_ccage_price read claude-fable-5)" = 1 ]
    [ "$(_ccage_price read claude-opus-5)" = 0.5 ]
    # The session total uses the same per-model read rate.
    run _ccage_handoff_cost 0 0 0 0 1000000 claude-opus-5-5
    [ "$output" = '$0.20' ]
    run _ccage_handoff_cost 0 0 0 0 1000000 claude-fable-5-1
    [ "$output" = '$0.25' ]
}

@test "pricing: an unknown model is flagged as a guess, not asserted as known" {
    [ "$(_ccage_price source claude-vega-9)" = guess ]
    [ "$(_ccage_price source 'claude-opus-4-8[1m]')" = known ]
    # Falls back to the current Opus tier...
    [ "$(_ccage_price input claude-vega-9)" = 4 ]
    local f="$BATS_TEST_TMPDIR/unk.jsonl"
    printf '%s\n' '{"type":"assistant","timestamp":"2026-07-20T09:00:00Z","message":{"role":"assistant","model":"claude-vega-9","content":[{"type":"text","text":"hi"}],"usage":{"input_tokens":1000000,"output_tokens":0}}}' > "$f"
    run _ccage_handoff_generate "$f" --stdout
    # ...and says so, instead of claiming "standard rates".
    [[ "$output" == *"NOT in the rate table"* ]]
    [[ "$output" != *"claude-vega-9, standard rates"* ]]
}

# ===== delegated (subagent) work =====
#
# The brief used to read only the main transcript, so a fan-out session
# reported its orchestrator's spend and nothing else. Measured on one real
# session: 800 KB of main transcript against 7.4 MB across four subagents, and
# $8.19 reported against $44.66 actual.

# Lay out one session with N subagents exactly as Claude Code writes them:
#   <dir>/<session>.jsonl
#   <dir>/<session>/subagents/agent-<id>.jsonl + .meta.json
_mk_subagent() {
    local main_jsonl="$1" id="$2" meta_json="$3" body="$4"
    local sub="${main_jsonl%.jsonl}/subagents"
    mkdir -p "$sub"
    printf '%s\n' "$body" > "$sub/agent-$id.jsonl"
    if [ -n "$meta_json" ]; then
        printf '%s\n' "$meta_json" > "$sub/agent-$id.meta.json"
    fi
}

@test "subagents: folded into totals, listed, and attributed in Files touched" {
    local main="$BATS_TEST_TMPDIR/sess/deadbeef.jsonl"
    mkdir -p "$(dirname "$main")"
    cp "$FIXTURES/minimal.jsonl" "$main"

    # Agent 1: named in meta, ran on opus, ended normally, edited a shared file.
    _mk_subagent "$main" "aworker-one-1111" \
        '{"name":"worker-one","agentType":"general-purpose","customAgentType":"task-worker","model":"sonnet"}' \
        '{"type":"assistant","timestamp":"2026-07-20T09:00:00.000Z","message":{"role":"assistant","model":"claude-sonnet-5","content":[{"type":"text","text":"done"},{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/tmp/foo.py"}}],"usage":{"input_tokens":100,"output_tokens":200,"cache_read_input_tokens":5000,"cache_creation":{"ephemeral_1h_input_tokens":1000}}}}'

    # Agent 2: NO meta sidecar (name must fall back to the filename), and its
    # last turn is the synthetic weekly-limit error — the shape verified on
    # disk: isApiErrorMessage true, model "<synthetic>".
    _mk_subagent "$main" "aworker-two-2222" "" \
        '{"type":"assistant","timestamp":"2026-07-20T09:05:00.000Z","isApiErrorMessage":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You'"'"'ve hit your weekly limit · resets 2am (Europe/London)"}],"usage":{"input_tokens":0,"output_tokens":0}}}'

    local agents
    agents=$(_ccage_handoff_subagents_json "$main")
    [ "$(jq 'length' <<<"$agents")" = 2 ]
    # meta name wins; missing meta falls back to the filename minus the hash.
    [ "$(jq -r '.[0].name' <<<"$agents")" = worker-one ]
    [ "$(jq -r '.[1].name' <<<"$agents")" = aworker-two ]
    # After a /clear the sidecar is in the previous session's folder: found there.
    mkdir -p "$(dirname "$main")/before-clear/subagents"
    printf '{"name":"worker-two"}\n' > "$(dirname "$main")/before-clear/subagents/agent-aworker-two-2222.meta.json"
    [ "$(_ccage_handoff_subagents_json "$main" | jq -r '.[1].name')" = worker-two ]
    [ "$(jq -r '.[0].type' <<<"$agents")" = task-worker ]
    # The model that actually served the turns, not the meta's alias.
    [ "$(jq -r '.[0].model' <<<"$agents")" = claude-sonnet-5 ]
    [ "$(jq -r '.[0].ended' <<<"$agents")" = ok ]
    [[ "$(jq -r '.[1].ended' <<<"$agents")" == "api error: "*"weekly limit"* ]]

    # EXACT cost, not `> 0`. Agent 1 is 100 in / 200 out / 1000 cache-write at
    # the 1-hour TTL / 5000 cache-read on sonnet-5 ($3/$15):
    #   (100*3 + 200*15 + 1000*6 + 5000*0.3) / 1e6 = $0.0108 -> $0.01
    # Priced at the unknown-model default (opus, $5/$25) the same tokens come
    # to $0.018 -> $0.02, so this assertion distinguishes the two. A `> 0`
    # check passed under both and let per-agent pricing be silently wrong.
    [ "$(jq -r '.[0].cost' <<<"$agents")" = 0.01 ]
    [ "$(jq -r '.[0].in' <<<"$agents")" = 100 ]
    [ "$(jq -r '.[0].out' <<<"$agents")" = 200 ]
    [ "$(jq -r '.[0].cw' <<<"$agents")" = 1000 ]
    [ "$(jq -r '.[0].cr' <<<"$agents")" = 5000 ]

    run _ccage_handoff_generate "$main" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" == *"## Delegated work"* ]]
    [[ "$output" == *"worker-one"* ]]
    [[ "$output" == *"delegated)"* ]]          # turn count carries the split

    # Header totals must FOLD IN the subagent. Main alone is 180/120/4500/55000;
    # with the agent it is 280/320/5500/60000. Asserting the summed figures is
    # what makes dropping the delegated term a test failure rather than a
    # silent revert of this feature's entire headline claim.
    [[ "$output" == *"280 input · 320 output · 5500 cache-write · 60000 cache-read"* ]]
    # Main $0.06 + delegated $0.01 = $0.07 combined. Pin all three.
    [[ "$output" == *"Estimated cost so far:** ~\$0.07"* ]]
    [[ "$output" == *"of which delegated:** ~\$0.01 across 2 subagent(s); main thread ~\$0.06"* ]]

    # The By column must name the agent that touched the path, not a constant.
    [[ "$output" == *"| By |"* ]]
    [[ "$output" == *"/tmp/foo.py"* ]]
    [[ "$(printf '%s\n' "$output" | grep '/tmp/foo.py')" == *"worker-one"* ]]

    # --no-subagents restores the main-transcript-only view.
    run _ccage_handoff_generate "$main" --stdout --no-subagents
    [ "$status" -eq 0 ]
    [[ "$output" != *"## Delegated work"* ]]
    [[ "$output" != *"of which delegated"* ]]
}

# Workflow-spawned agents live one directory deeper than plain subagents, so
# the non-recursive glob missed all of them. Worst case is silent: a session
# that delegated ONLY via a workflow has no top-level agents, so the brief
# rendered no delegated section and stated it delegated nothing. Measured on a
# real session: 122 agents and $15.04 uncounted against a reported $70.90.
@test "subagents: workflow agents are counted, and summarised per workflow" {
    local main="$BATS_TEST_TMPDIR/wf/deadbeef.jsonl"
    mkdir -p "$(dirname "$main")"
    cp "$FIXTURES/minimal.jsonl" "$main"

    # No top-level subagents at all — only workflow ones, the silent case.
    # TWO workflows, because with one, grouping by workflow and lumping every
    # workflow together are indistinguishable. Agents 1 and 2 share a path, so
    # the per-workflow file count must be the DISTINCT set (1), not the sum (2).
    local base="${main%.jsonl}/subagents/workflows"
    local n wfdir path
    for n in 1 2 3; do
        case $n in
            1|2) wfdir="$base/wf_abc123-def"; path=/tmp/shared.py ;;
            3)   wfdir="$base/wf_zzz999-aaa"; path=/tmp/other.py ;;
        esac
        mkdir -p "$wfdir"
        printf '%s\n' "{\"name\":\"wfagent$n\",\"customAgentType\":\"task-worker\",\"model\":\"sonnet\"}" \
            > "$wfdir/agent-awfagent$n-hash$n.meta.json"
        printf '%s\n' "{\"type\":\"assistant\",\"timestamp\":\"2026-07-20T09:00:00.000Z\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-sonnet-5\",\"content\":[{\"type\":\"tool_use\",\"id\":\"t$n\",\"name\":\"Read\",\"input\":{\"file_path\":\"$path\"}}],\"usage\":{\"input_tokens\":1000000,\"output_tokens\":0}}}" \
            > "$wfdir/agent-awfagent$n-hash$n.jsonl"
    done

    [ "$(_ccage_handoff_subagents_json "$main" | jq 'length')" = 3 ]

    run _ccage_handoff_generate "$main" --stdout
    [ "$status" -eq 0 ]
    # The section exists at all — this is what was missing entirely.
    [[ "$output" == *"## Delegated work"* ]]
    # Three sonnet agents at 1M input each = 3 × $2.00 = $6.00, folded into
    # the totals. An exact figure, so a silently-uncounted agent fails here.
    [[ "$output" == *"of which delegated:** ~\$6 across 3 subagent(s)"* ]]
    # Collapsed to one row PER WORKFLOW — two rows, not one lumped row and not
    # three agent rows. Lumping every workflow together passes a count check,
    # so assert the names.
    [[ "$output" == *"wf_abc123-def (2 agent(s))"* ]]
    [[ "$output" == *"wf_zzz999-aaa (1 agent(s))"* ]]
    [ "$(printf '%s\n' "$output" | grep -c '^| wf_')" = 2 ]
    [[ "$output" == *"| workflow |"* ]]
    [[ "$output" == *"3 workflow agent(s) summarised"* ]]
    [ "$(printf '%s\n' "$output" | grep -c '^| wfagent')" = 0 ]
    # Files column is the DISTINCT path set: agents 1 and 2 both read the same
    # file, so their workflow reports 1, not 2.
    [[ "$(printf '%s\n' "$output" | grep '^| wf_abc123-def')" == *"| 1 | ok |"* ]]
}

@test "subagents: the agent-list cap is enforced and the elision is reported" {
    local main="$BATS_TEST_TMPDIR/many/deadbeef.jsonl"
    mkdir -p "$(dirname "$main")"
    cp "$FIXTURES/minimal.jsonl" "$main"

    # 20 agents against a cap of 12. Without an assertion here, raising the cap
    # to 999 was a mutation no test noticed.
    # Zero-padded via printf, not `seq -w`: BSD seq's -w is unverified here and
    # plain `seq` is what the rest of this repo's macOS-green suites use.
    local n i
    for n in $(seq 1 20); do
        i=$(printf '%02d' "$n")
        _mk_subagent "$main" "aagent$i-hash$i" \
            "{\"name\":\"agent$i\",\"customAgentType\":\"task-worker\",\"model\":\"sonnet\"}" \
            "{\"type\":\"assistant\",\"timestamp\":\"2026-07-20T09:00:00.000Z\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-sonnet-5\",\"content\":[{\"type\":\"text\",\"text\":\"ok\"}],\"usage\":{\"input_tokens\":$((10#$i)),\"output_tokens\":1}}}"
    done

    [ "$(_ccage_handoff_subagents_json "$main" | jq 'length')" = 20 ]

    run _ccage_handoff_generate "$main" --stdout
    [ "$status" -eq 0 ]
    # Exactly 12 data rows in the delegated table (table has 2 header rows).
    # grep -c exits 1 on zero matches, which would abort the test before the
    # assertion could report the real count — so count with awk instead.
    local rows
    rows=$(printf '%s\n' "$output" | awk '/^\| agent[0-9]+ \|/ { n++ } END { print n+0 }')
    [ "$rows" = 12 ]
    [[ "$output" == *"8 further agent(s) elided"* ]]
}

@test "subagents: a session that delegated nothing is unchanged" {
    local main="$BATS_TEST_TMPDIR/solo/deadbeef.jsonl"
    mkdir -p "$(dirname "$main")"
    cp "$FIXTURES/minimal.jsonl" "$main"

    [ "$(_ccage_handoff_subagents_json "$main")" = "[]" ]
    run _ccage_handoff_generate "$main" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" != *"## Delegated work"* ]]
    [[ "$output" != *"of which delegated"* ]]
    # The By column is still present — it reads "main" for every row.
    [[ "$output" == *"| main |"* ]]
}

# ===== cage resolution (no CLAUDE_CONFIG_DIR) =====
#
# `ccage handoff` runs from a plain shell, where CLAUDE_CONFIG_DIR is unset by
# design — the claude() wrapper exports it with `local -x`. The old default of
# ~/.claude therefore pointed at the one directory holding no cage sessions, and
# every invocation needed a manual `CLAUDE_CONFIG_DIR=` prefix. Each test below
# pins one rung of the resolution order.

# Build a fake cage owning $2 with one session for it. Echoes the cage path.
_mk_cage() {
    local cage="$1" owner="$2" stamp="${3:-}"
    local slug sd
    slug="$(_ccage_handoff_pwd_to_slug "$owner")"
    sd="$cage/projects/$slug"
    mkdir -p "$sd"
    printf '%s\n' "$owner" > "$cage/.owning_path"
    cp "$FIXTURES/minimal.jsonl" "$sd/session-001.jsonl"
    if [ -n "$stamp" ]; then
        touch -t "$stamp" "$sd/session-001.jsonl"
    fi
    printf '%s\n' "$cage"
}

@test "resolve: --config-dir and CLAUDE_CONFIG_DIR outrank cage keying" {
    local proj="$BATS_TEST_TMPDIR/proj"
    mkdir -p "$proj"
    local slug
    slug="$(_ccage_handoff_pwd_to_slug "$proj")"

    unset CLAUDE_CONFIG_DIR
    run _ccage_handoff_resolve_config_dir "$proj" "$slug" /explicit/dir
    [ "$status" -eq 0 ]
    [ "$output" = /explicit/dir ]

    # An explicit dir wins even over an exported CLAUDE_CONFIG_DIR.
    export CLAUDE_CONFIG_DIR=/env/dir
    run _ccage_handoff_resolve_config_dir "$proj" "$slug" /explicit/dir
    [ "$output" = /explicit/dir ]
    run _ccage_handoff_resolve_config_dir "$proj" "$slug" ""
    [ "$output" = /env/dir ]
}

@test "resolve: uses ccage's keying rule when the isolation lib is available" {
    # shellcheck source=../share/claude-isolation.sh disable=SC1091
    source "$REPO_ROOT/share/claude-isolation.sh"
    unset CLAUDE_CONFIG_DIR
    export CCAGE_ROOT="$BATS_TEST_TMPDIR/cages"
    export CCAGE_PREFIX=.cage-
    mkdir -p "$CCAGE_ROOT"

    local proj="$BATS_TEST_TMPDIR/keyed-proj"
    mkdir -p "$proj"
    local slug
    slug="$(_ccage_handoff_pwd_to_slug "$proj")"
    _mk_cage "$CCAGE_ROOT/.cage-keyed-proj" "$proj" >/dev/null

    run _ccage_handoff_resolve_config_dir "$proj" "$slug" ""
    [ "$status" -eq 0 ]
    [ "$output" = "$CCAGE_ROOT/.cage-keyed-proj" ]
}

@test "resolve: falls back to an .owning_path scan when keying misses" {
    # No isolation lib sourced, so _ccage_config_dir_for does not exist — the
    # same position bin/ccage is in on a machine that never installed it.
    ! command -v _ccage_config_dir_for >/dev/null 2>&1 || false
    unset CLAUDE_CONFIG_DIR
    export CCAGE_ROOT="$BATS_TEST_TMPDIR/cages"
    export CCAGE_PREFIX=.cage-
    mkdir -p "$CCAGE_ROOT"

    # Cage name deliberately unrelated to the project basename, so ONLY the
    # .owning_path marker can find it.
    local proj="$BATS_TEST_TMPDIR/scan-proj"
    mkdir -p "$proj"
    local slug
    slug="$(_ccage_handoff_pwd_to_slug "$proj")"
    _mk_cage "$CCAGE_ROOT/.cage-something-else" "$proj" >/dev/null
    # A decoy cage owning a different project must not be selected.
    local other="$BATS_TEST_TMPDIR/other-proj"
    mkdir -p "$other"
    _mk_cage "$CCAGE_ROOT/.cage-decoy" "$other" >/dev/null

    run _ccage_handoff_resolve_config_dir "$proj" "$slug" ""
    [ "$status" -eq 0 ]
    [ "$output" = "$CCAGE_ROOT/.cage-something-else" ]
}

@test "resolve: several cages own one path (CCAGE_SLOT) — newest session wins, and says so" {
    unset CLAUDE_CONFIG_DIR
    export CCAGE_ROOT="$BATS_TEST_TMPDIR/cages"
    export CCAGE_PREFIX=.cage-
    mkdir -p "$CCAGE_ROOT"

    local proj="$BATS_TEST_TMPDIR/slotted"
    mkdir -p "$proj"
    local slug
    slug="$(_ccage_handoff_pwd_to_slug "$proj")"
    # POSIX -t format [[CC]YY]MMDDhhmm — portable across GNU and BSD touch.
    _mk_cage "$CCAGE_ROOT/.cage-slotted"        "$proj" 202001010000 >/dev/null
    _mk_cage "$CCAGE_ROOT/.cage-slotted--newer" "$proj" 203001010000 >/dev/null

    run --separate-stderr _ccage_handoff_resolve_config_dir "$proj" "$slug" ""
    [ "$status" -eq 0 ]
    [ "$output" = "$CCAGE_ROOT/.cage-slotted--newer" ]
    # Ambiguity is reported, not silently resolved.
    [[ "$stderr" == *"2 cages own"* ]]
    [[ "$stderr" == *".cage-slotted--newer"* ]]
    [[ "$stderr" == *"most recent session"* ]]
}

@test "resolve: not-found names the cages searched, never ~/.claude" {
    unset CLAUDE_CONFIG_DIR
    export CCAGE_ROOT="$BATS_TEST_TMPDIR/cages"
    export CCAGE_PREFIX=.cage-
    mkdir -p "$CCAGE_ROOT"

    local proj="$BATS_TEST_TMPDIR/orphan"
    mkdir -p "$proj"
    local slug
    slug="$(_ccage_handoff_pwd_to_slug "$proj")"

    run --separate-stderr _ccage_handoff_resolve_config_dir "$proj" "$slug" ""
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"$CCAGE_ROOT/.cage-"* ]]
    [[ "$stderr" == *"--config-dir"* ]]
    [[ "$stderr" != *"$HOME/.claude/projects"* ]]
}

@test "bin/ccage handoff resolves the cage with CLAUDE_CONFIG_DIR unset" {
    export CCAGE_ROOT="$BATS_TEST_TMPDIR/cages"
    export CCAGE_PREFIX=.cage-
    mkdir -p "$CCAGE_ROOT"
    local proj="$BATS_TEST_TMPDIR/e2e-proj"
    mkdir -p "$proj"
    _mk_cage "$CCAGE_ROOT/.cage-e2e-proj" "$proj" >/dev/null

    # A function, not `env -u`: BSD and GNU env differ on flag support and the
    # local dev loop is Linux-only, so this repo does not get to find that out
    # from a red macOS CI leg.
    _ccage_no_config_dir() {
        unset CLAUDE_CONFIG_DIR
        "$REPO_ROOT/bin/ccage" "$@"
    }
    run _ccage_no_config_dir handoff --project "$proj" --stdout
    [ "$status" -eq 0 ]
    [[ "$output" == *"session-001"* ]]
}

# Pricing regression guard. The 2026-05-16 table drifted badly: opus read
# $15/$75 against an actual $5/$25, every model released after that date fell
# through to the opus default (costing a Sonnet 5 session at 5x), and all
# cache-write was charged at the 5-minute 1.25x rate even though these sessions
# cache at the 1-hour 2x TTL. Each assertion below pins one of those.
@test "pricing: current rates, family globbing, derived cache rates, TTL split" {
    # Corrected input/output table.
    [ "$(_ccage_price input claude-opus-4-8)" = 5 ]
    [ "$(_ccage_price output claude-opus-4-8)" = 25 ]
    [ "$(_ccage_price input claude-sonnet-5)" = 2 ]
    [ "$(_ccage_price output claude-sonnet-5)" = 10 ]
    [ "$(_ccage_price input claude-sonnet-4-6)" = 3 ]
    [ "$(_ccage_price output claude-sonnet-4-6)" = 15 ]
    [ "$(_ccage_price input claude-haiku-4-5)" = 1 ]
    [ "$(_ccage_price output claude-haiku-4-5)" = 5 ]
    [ "$(_ccage_price input claude-fable-5)" = 10 ]
    [ "$(_ccage_price output claude-fable-5)" = 50 ]

    # A suffixed id (how a 1M-context session reports itself) must match its
    # family rather than falling through to the default.
    [ "$(_ccage_price input 'claude-opus-4-8[1m]')" = 5 ]

    # Unknown/future model falls back to the CURRENT opus tier.
    [ "$(_ccage_price input some-unreleased-model)" = 4 ]
    [ "$(_ccage_price output some-unreleased-model)" = 20 ]

    # Cache rates are derived from input, never hand-maintained.
    [ "$(_ccage_price write_5m claude-opus-4-8)" = 6.25 ]
    [ "$(_ccage_price write_1h claude-opus-4-8)" = 10 ]
    [ "$(_ccage_price read claude-opus-4-8)" = 0.5 ]

    # 1M tokens in each single bucket, priced independently.
    run _ccage_handoff_cost 0 0 1000000 0 0 claude-opus-4-8
    [ "$output" = '$6.25' ]
    run _ccage_handoff_cost 0 0 0 1000000 0 claude-opus-4-8
    [ "$output" = '$10.00' ]   # 1-hour TTL is 1.6x the 5-minute rate

    # All five components together: 5 + 25 + 6.25 + 10 + 0.5.
    run _ccage_handoff_cost 1000000 1000000 1000000 1000000 1000000 claude-opus-4-8
    [ "$output" = '$46.75' ]

    # Sonnet 5 must not be costed at opus rates (the headline regression).
    run _ccage_handoff_cost 1000000 0 0 0 0 claude-sonnet-5
    [ "$output" = '$2.00' ]
}

# An older transcript carries only `cache_creation_input_tokens` with no per-TTL
# breakdown. Those tokens must still be billed — attributed to the cheaper
# 5-minute bucket rather than silently dropped or invented as a premium.
@test "collect: cache-write TTL split, with fallback for pre-split transcripts" {
    local split="$BATS_TEST_TMPDIR/split.jsonl"
    printf '%s\n' '{"type":"assistant","sessionId":"s1","timestamp":"2026-07-20T10:00:00Z","message":{"model":"claude-opus-4-8","usage":{"cache_creation_input_tokens":300,"cache_creation":{"ephemeral_5m_input_tokens":100,"ephemeral_1h_input_tokens":200}}}}' > "$split"
    run _ccage_handoff_collect "$split"
    [[ "$output" == *'"cw5":100'* ]]
    [[ "$output" == *'"cw1":200'* ]]

    # Pre-split transcript: exactly 1M cache-creation tokens, no breakdown.
    # Sized so the resulting dollar figure is unambiguous rather than rounding
    # to $0.00 and proving nothing.
    local unsplit="$BATS_TEST_TMPDIR/unsplit.jsonl"
    printf '%s\n' '{"type":"assistant","sessionId":"s2","timestamp":"2026-07-20T10:00:00Z","message":{"model":"claude-opus-4-8","usage":{"cache_creation_input_tokens":1000000}}}' > "$unsplit"
    run _ccage_handoff_collect "$unsplit"
    [[ "$output" == *'"cw":1000000'* ]]
    [[ "$output" == *'"cw5":0'* ]]
    [[ "$output" == *'"cw1":0'* ]]

    # The fallback lives in the generate path: those 1M tokens must be billed at
    # the 5-minute rate ($6.25), NOT dropped ($0.00) and NOT charged the 1-hour
    # premium ($10.00). All three outcomes are distinguishable here.
    run _ccage_handoff_generate "$unsplit" --stdout
    [[ "$output" == *'~$6.25'* ]]
}

# ccage — Feature Reference

Exhaustive reference for everything ccage does, every env var it reads, every setting it writes. Keep in sync with `share/claude-isolation.sh`.

Legend: **shipped** = in v0. **planned** = specified but not implemented (see PLAN.md).

---

## Per-project `CLAUDE_CONFIG_DIR` [shipped]

Each `$PWD` resolves to a distinct config dir. Keying rules, in order:

1. If `_ccage_config_dir_override "$PWD"` returns 0 with a non-empty stdout line, that path wins.
2. Else candidate is `$CCAGE_ROOT/$CCAGE_PREFIX<basename $PWD>`.
3. If the candidate exists *and* has a `.owning_path` marker naming a path that isn't the current `$PWD`, append `-<sha1[0:8] of full path>`.
4. If `$CCAGE_SLOT` is set and contains only `[A-Za-z0-9_-]`, append `--<slot>`. Unsafe values are rejected with a stderr warning.

### Opt-outs
- `CCAGE_DISABLE=1` — bypass the wrapper entirely for one call (straight pass-through to the real `claude`).

### Config
- `CCAGE_ROOT` — parent directory for config dirs. Default `$HOME`.
- `CCAGE_PREFIX` — dir name prefix. Default `.claude-`.

### On-disk markers
- `<config-dir>/.owning_path` — plain-text file containing the exact `$PWD` that first claimed the dir. Used for collision detection.

---

## Onboarding-flag patch [shipped]

At every launch ccage makes sure `<config-dir>/.claude.json` carries two first-run flags, each of which skips a screen that waits for Enter and so stops a session started with nobody at the terminal:

- `hasCompletedOnboarding`: the login flow, which otherwise appears even when valid credentials exist elsewhere.
- `hasCompletedClaudeInChromeOnboarding`: the Claude in Chrome introduction.

Only a missing flag is added (with `python3`); other keys, and a flag you set to `false`, are kept. A file that does not parse is left alone.

### Opt-out
- `CCAGE_NO_ONBOARDING_PATCH=1` — never touch `.claude.json`.

### Failure modes
- If `python3` is not on PATH and the file exists with other content, the patch is silently skipped. The user sees Claude Code's onboarding flow on first launch; they can proceed through it or set the flag manually.

---

## Baseline `.claudesignore` [shipped]

On any `claude` invocation, if `$PWD/.claudesignore` doesn't exist, ccage writes a baseline list excluding `node_modules`, `.venv`, `venv`, `__pycache__`, `dist`, `build`, common archives and DBs, and tool caches (`.pytest_cache`, `.mypy_cache`, `.ruff_cache`, `.cursor`, `.windsurf`). Purpose: keep bulky/generated content out of the Claude Code context window, saving rate-limit budget.

### Opt-out
- `CCAGE_NO_AUTO_SIGNORE=1` — never create the file.

The file is user-editable and ccage will never overwrite an existing one.

---

## Prompt-cache stability via attribution-header suppression [shipped]

Exports `CLAUDE_CODE_ATTRIBUTION_HEADER=0` on every invocation. Suppresses an `x-anthropic-billing-header` whose `cch=<hash>` rotates per request and destabilizes prompt-cache prefixes. Mechanism confirmed as of Claude Code v2.1.104 (April 2026).

References: [musistudio/claude-code-router#1220](https://github.com/musistudio/claude-code-router/pull/1220), [farion1231/cc-switch#2025](https://github.com/farion1231/cc-switch/issues/2025). Does **not** fix the separate `cch=` mutation bug in stored tool_results ([anthropics/claude-code#40652](https://github.com/anthropics/claude-code/issues/40652)); use [claude-code-cache-fix](https://github.com/cnighswonger/claude-code-cache-fix) for that.

### Opt-out
- `CCAGE_KEEP_ATTRIBUTION=1` — don't touch `CLAUDE_CODE_ATTRIBUTION_HEADER`.

---

## Autoupdater disabled [shipped]

Exports `DISABLE_AUTOUPDATER=1` on every invocation. Prevents parallel sessions from racing on a self-update and corrupting the install. Users are expected to update manually: `npm i -g @anthropic-ai/claude-code`.

### Opt-out
- `CCAGE_KEEP_AUTOUPDATER=1` — don't touch `DISABLE_AUTOUPDATER`.

---

## Extension hooks [shipped]

Two stub functions defined in `claude-isolation.sh`; any file loaded after it (e.g. `~/.bashrc.d/claude-overrides.sh`) can redefine them.

### `_ccage_config_dir_override <pwd>` → int + stdout

- Return 0 with stdout containing an absolute path to pin that path to a specific config dir.
- Return non-zero (default stub) to fall through to basename keying.
- Runs before collision detection and the slot suffix — overrides always win.

**After redefining this function, set `_CCAGE_OVERRIDE_ACTIVE=1`.** Without the flag, ccage skips the hook entirely (saves a subshell fork on every `claude` invocation when no override is installed). The default stub file sets `_CCAGE_OVERRIDE_ACTIVE=0`; your overrides file should flip it to `1` after the function definition. The shipped `claude-overrides.sh.example` does this — copy that template rather than writing from scratch.

### `_ccage_pre_exec_hook <pwd> <config-dir>`

- Runs after config-dir bootstrap, immediately before `command claude`.
- May export environment variables.
- May append CLI flags to the `_ccage_extra_args` array (declared fresh by the wrapper each call).
- May seed **UI-only** keys into `<config-dir>/settings.json` (e.g. `statusLine`, `theme`). See "UI-only seeding" below.

### UI-only seeding discipline

When seeding into a per-project `settings.json`, seed only display keys. Never seed `permissions`, `plugins`, `mcpServers`, `hooks`, or any state-bearing key from a shared master — that re-creates the cross-session cache-bashing ccage exists to prevent.

Idempotency is the contract: hooks must only add missing keys, never overwrite existing values.

---

## Resume cost interception (`-r` / `-c`) [shipped]

The `claude()` shell function intercepts resume invocations to surface what the resume will cost before launch. Whether it is cheap or expensive turns on one thing: **is the session's prompt cache still alive?**

- **Warm** (last activity inside the cache lifetime — 1 hour on the 1-hour tier ccage sessions use, 5 minutes otherwise): the resume READS the prior conversation from cache. Measured 2026-10-05 on Claude Code 2.1.289: an interactive session, exited, then resumed interactively with `-r` or `-c` two minutes later — Opus 5.5 read 94,770 tokens from cache and wrote 341, Sonnet 5.5 read 68,391 and wrote 454, Haiku 4.5 the same: the whole prior conversation was a cache hit. (A session started headless with `-p` and resumed interactively also hit, writing ~17k fresh for the interactive session's extra start-up context.)
- **Cold** (cache expired): the prefix is rewritten at the cache-write rate. On a long session this is real money.

History: older Claude Code builds cache-missed on every resume, even inside the lifetime (GitHub #51764, #43657, #44045; one cause fixed in v2.1.90). The prompt used to say so unconditionally; that is no longer what the builds here do, so the prompt now distinguishes the two cases.

### Detection

| Args | Behavior |
|---|---|
| `-c`, `--continue` | Intercept. Use most-recent session JSONL by mtime. |
| `-r <uuid-prefix>`, `--resume <uuid-prefix>` | Intercept. Look up the specific session by UUID prefix. |
| Bare `-r` / `--resume` (no id, or next arg is another flag) | **Pass through.** Claude Code's own session picker may run; we can't predict the user's choice. |
| Any other invocation | Pass through silently. |

### Prompt UX

```
ccage: Continuing most-recent session 4f616b4b · 8h ago · claude-opus-4-7
       Cache expired (1h tier): resume will rewrite ~70K tokens. Estimated cost: $0.53–$0.88.
       (A resume inside the cache lifetime reads from cache instead — measured 2026-10-05.)
       [r]esume / [h]andoff / [c]ancel?
```

A warm resume of a large session can still clear the threshold, and then reads:

```
ccage: Resuming session 4f616b4b · 12m ago · claude-opus-5-5
       Cache still warm (1h tier): resume reads ~900K tokens from cache. Estimated cost: $0.14–$0.23.
       [r]esume / [h]andoff / [c]ancel?
```

Single keypress, no Enter needed. Reads from `/dev/tty` so it works even when stdin is piped.

### Branch actions

- `r` / `R` / Enter → resume normally (claude proceeds).
- `h` / `H` → invokes `ccage handoff <session-prefix>` and cancels the resume.
- Any other key → cancel.

### Cost estimation

Reads the session JSONL's per-turn `message.usage.cache_read_input_tokens`, takes the max value across substantive turns (>1000 tokens), subtracts an estimated 19,000-token tools+system prefix that survives resume at the account level, applies the model's cache-write rate, and reports a ±25% range:

```
rewrite_estimate = max(cache_read_input_tokens across substantive turns) - 19000
cost_lo = rewrite_estimate * 0.75 * cache_write_rate / 1e6
cost_hi = rewrite_estimate * 1.25 * cache_write_rate / 1e6
```

±25% reflects empirical drift between predicted and actual rewrite size (sample-based, two JSONLs at 2-min and 3-hour gaps).

### Env vars

| Var | Default | Effect |
|---|---|---|
| `CCAGE_NO_RESUME_PROMPT` | unset | If set to any non-empty value, skips the interceptor entirely. Pure pass-through. |
| `CCAGE_RESUME_PROMPT_MIN_USD` | `0.25` | Skip the prompt when the high-end estimate is below this dollar amount. Default $0.25 ≈ noisy enough to be worth showing on Opus, quiet enough to avoid prompt-fatigue on small sessions. |
| `CCAGE_DISABLE` | unset | Pre-existing global opt-out — the wrapper's outer `CCAGE_DISABLE` branch short-circuits before reaching the interceptor. |

### Gates that pass through silently (no prompt)

- `CCAGE_DISABLE=1` (already documented above)
- `CCAGE_NO_RESUME_PROMPT=1`
- Stdin is not a tty (`[ ! -t 0 ]`) — common in scripted/piped contexts.
- Estimated cost below `CCAGE_RESUME_PROMPT_MIN_USD`.
- No session JSONL found for the current project (claude itself will error appropriately).
- Bare `-r` / `--resume` with no UUID-shaped following arg.

### Pricing table

Hardcoded in `share/claude-isolation.sh`. Refresh the `# updated:` header and bump CHANGELOG on rate changes:

| Model | Cache-write $/MTok (200K tier) |
|---|---:|
| claude-opus-4-7, claude-opus-4-6 | 18.75 |
| claude-sonnet-4-6, claude-sonnet-4-5 | 3.75 |
| claude-haiku-4-5 | 1.00 |
| (unknown) | 18.75 (conservative upper bound) |

---

## `ccage handoff` — offline session brief [shipped]

Generates a Markdown handoff brief from a Claude Code session JSONL. **Zero API calls** — pure shell + jq. Use case: avoid `claude -r`/`-c`'s structural prompt-cache rewrite tax (Claude Code resumes reliably cache-miss the message prefix — see GitHub issues #51764, #43657). Generate a brief from the prior session, start a fresh `claude`, paste the brief as the first message.

### Usage

```
ccage handoff                          # most-recent session for $PWD
ccage handoff <session-id-prefix>      # specific session (UUID, prefix-match)
ccage handoff --stdout                 # write to stdout instead of file
ccage handoff --output FILE            # explicit output path
ccage handoff --project /abs/path      # use that path's slug, not $PWD's
ccage handoff --max-prompts N          # cap user-prompt list (default 20)
ccage handoff --config-dir DIR         # read sessions from cage DIR
ccage handoff --no-subagents           # main transcript only, skip delegated work
```

### Which cage it reads

`ccage` runs from a plain shell, where `CLAUDE_CONFIG_DIR` is unset — the `claude()` wrapper exports it with `local -x` so it never leaks out. The cage is therefore resolved in this order:

1. `--config-dir DIR`.
2. `$CLAUDE_CONFIG_DIR`, when something has set it.
3. ccage's own keying rule (`_ccage_config_dir_for`), so `CCAGE_ROOT`, `CCAGE_PREFIX`, `CCAGE_SLOT` and a user's `_ccage_config_dir_override` all apply. `bin/ccage` sources `claude-isolation.sh` and a `claude-overrides.sh` companion to get it.
4. A scan of every cage for an `.owning_path` naming this project. Several cages can own one path (that is what `CCAGE_SLOT` is for), so the most recent session wins and the choice is reported on stderr.

Failing all four, the error names the cages actually searched and points at `--config-dir`.

### What's in the brief

- Session metadata (id, started/last-activity, turn counts, last model used).
- Tokens billed so far (input · output · cache-write · cache-read) and an estimated cost in dollars at Claude Code's own current prices. Both fold in every subagent, with an "of which delegated" split — a fan-out session that reported only its orchestrator's usage understated the real figure by an order of magnitude.
- User prompts (verbatim, chronological, last N up to `--max-prompts`). Harness-injected notifications — a teammate's idle message, a background-task completion — arrive as ordinary user records and are bucketed separately rather than counted as prompts.
- Delegated work: one row per subagent (name, type, model, turns, cost, files, how its last turn ended), read from `<session-id>/subagents/agent-*.jsonl` plus the `.meta.json` sidecar. Capped at the 12 costliest. Skip with `--no-subagents`.
- Files touched, aggregated from Read/Edit/Write tool_use records — top 30 by frequency, with a `By` column naming the main thread or the agent that touched the path.
- Bash commands, deduplicated and with trivials (`pwd`, `ls`, `true`, `clear`, `exit`, `cd`) filtered out.
- The last assistant text turn (truncated to first/last 300 words if longer than 600).

### Output path

`${CCAGE_HANDOFF_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/ccage/handoffs}/<project-slug>-<session-prefix>-<timestamp>.md`

Filename embeds the project slug so cross-project listing is easy.

### Clipboard auto-copy

In default file mode, if one of `pbcopy` (macOS), `wl-copy` (Wayland), `xclip`, or `xsel` is available, the brief is also copied to the clipboard. Skipped silently if none found. Suppressed in `--stdout` and `--output` modes.

### Filtering rules

User-prompt extraction excludes:
- Records where `toolUseResult != null` (tool result echoes, not prompts).
- Records where `isMeta == true` (synthetic system reminders).
- Records with empty/whitespace-only content.

Resilient to malformed JSONL lines — every jq invocation uses raw-input + `fromjson?` so a partial-write line in the middle of a session file doesn't kill the rest of the extraction.

### Env vars

- `CCAGE_HANDOFF_DIR` — override the default output directory.
- `CCAGE_LIB` — override library lookup path (used by `bin/ccage`). Default: auto-detected from `bin/ccage`'s location.

### Dependencies

- `jq` (any version with `fromjson?` support — jq 1.5+).
- Standard coreutils: `awk`, `sed`, `sort`, `mktemp`, `date`.
- `python3` is NOT required for this feature.

---

## `ccage enable-mcp` — per-project MCP opt-in [shipped]

ccage gives every project its own `CLAUDE_CONFIG_DIR`, and MCP registrations live in that cage's `.claude.json`. They are **deliberately not shared** across cages — sharing them re-creates the cross-session cache-bashing ccage exists to prevent (see [UI-only seeding discipline](#ui-only-seeding-discipline): never seed `mcpServers` from a shared master). So there is no "global MCP", on purpose.

That leaves a recurring question: *"I shipped an agent/tool that needs an MCP server — why isn't it picked up in this cage?"* The answer splits in two:

- **Agents and skills ARE shared.** Each cage symlinks `agents/`, `skills/`, `commands/` from the master (`CCAGE_SHARE_FROM`, default `~/.claude`). Drop an agent `.md` in `~/.claude/agents/` and it appears in every cage.
- **MCP servers stay opt-in per project.** `ccage enable-mcp` is that opt-in: it writes a project-scoped `.mcp.json` in the project's launch dir, which Claude Code reads on startup (prompting once to approve the server).

### Usage

```
ccage enable-mcp <name> [--dir DIR] [--dry-run] -- <command> [args...]
ccage disable-mcp <name> [--dir DIR] [--dry-run]
```

```
# enable a Playwright test-runner MCP for the current project
ccage enable-mcp playwright-test -- npx playwright run-test-mcp-server --headless
```

### Why it can't break isolation

The command writes **only** `DIR/.mcp.json` (default `$PWD`):

- It never touches a cage's `.claude.json`, so it can't lose the live-session `.claude.json` write race against a running session.
- It never touches the `~/.claude` master, so the server can't blend into other projects.
- A project `.mcp.json` is scoped to that one directory; another project elsewhere has its own (or none).

It is idempotent (re-enabling an identical entry is a no-op; a changed command updates in place), and `--dry-run` previews without writing. The merge is conservative: it preserves any other servers and unrelated top-level keys, and re-enabling an existing server rewrites only its `command`/`args` — any other keys you added to that entry (e.g. `env`) survive. `disable-mcp` removes the server and deletes the file if that leaves it empty.

### Scope

Registers **stdio** servers only (`command` + `args`). Remote MCP servers (`"type": "http"` / `"sse"` with a `url`) can't be expressed through this command — add those by editing `.mcp.json` directly; `disable-mcp <name>` still removes them.

### Dependencies

- `python3` (atomic JSON merge + write). No `jq` needed at runtime.

---

## Shared plugins across cages (`CCAGE_PLUGINS_FROM`) [shipped]

Claude Code stores installed plugins under the active `CLAUDE_CONFIG_DIR`, so each cage has its own plugin store — install a plugin in one cage and it is absent in the others. ccage symlink-shares `commands`/`agents`/`skills` from the master but **not** plugins (their store carries mutable per-session state; see [UI-only seeding discipline](#ui-only-seeding-discipline)). `CCAGE_PLUGINS_FROM` closes that gap without sharing the store.

### How it works

Point `CCAGE_PLUGINS_FROM` at a folder of plugin directories. On every launch the wrapper appends a `--plugin-dir <dir>` for each one, and Claude Code **session-loads** the plugin straight from that directory — no install into the cage's plugin store.

```
export CCAGE_PLUGINS_FROM="$HOME/.claude/plugins-shared"
# plugins-shared/
#   my-plugin/.claude-plugin/plugin.json    ← each immediate child that is a plugin
#   another/.claude-plugin/plugin.json
```

`CCAGE_PLUGINS_FROM` may also be a single plugin dir (one holding `.claude-plugin/plugin.json` directly). Unset / missing / empty is a clean no-op that never fails a launch. Populate the folder once (clone or unpack plugins) and every cage — current and future — loads them.

### Why it doesn't break isolation (or depend on Claude internals)

- It uses `--plugin-dir`, a **supported Claude Code launch flag**, not a reach into the plugin store. Nothing is copied into a cage and no cage state is mutated, so there is no dependence on Claude Code's internal store layout (which can change between versions).
- Plugins load fresh from the shared folder each session, so activity in one cage cannot mutate what another sees.
- The only trust interaction is the standard once-per-workspace folder-trust dialog Claude already shows; `--plugin-dir` adds no separate per-plugin prompt.

### Cost — keep the set deliberate

A loaded plugin is "always on" in every session, so its commands/skills/tools are available everywhere. That standing cost is small: Claude loads only a one-line description per command/skill (the body loads on use), and **tool definitions are deferred by default** (MCP tool search, `ENABLE_TOOL_SEARCH=auto`), so even a plugin that bundles a tool server adds only its name upfront and its schema on demand. Still, prefer a small, curated set — the plugins you genuinely want everywhere. Skip them for one launch with `CCAGE_PLUGINS_FROM= claude …`, or globally by leaving the variable unset.

### Plugins vs. the rest

| What | How it reaches a cage | Shared? |
|---|---|---|
| commands / agents / skills | symlinked from the master (`CCAGE_SHARE_FROM`) | yes, by default |
| MCP servers | `ccage enable-mcp` → project `.mcp.json` | opt-in per project |
| plugins | `--plugin-dir` at launch (`CCAGE_PLUGINS_FROM`) | opt-in, all cages |

### Requirements

- Claude Code with `--plugin-dir` support (Claude Code 2.x; verified on 2.1.170).

---

## Resume cost interception [shipped — Phase 6b]

When you invoke `claude -c` (continue) or `claude -r <session-id>` (resume), the wrapper computes the cache-rewrite cost from the session's on-disk `usage` history and prompts before launch. Background: Claude Code's resume reliably misses the message-prefix cache even inside the TTL window (GitHub anthropics/claude-code #51764 — a 1-hour-TTL controlled experiment isolating the resume event; see also #43657, #44045 — `processSessionStartHooks` and `reorderAttachmentsForAPI` shuffle bytes at `messages[0]`; one narrow cause fixed in Claude Code v2.1.90). Each cold resume pays the cache-write rate (1.25× input on the 5-minute tier, 2× on the 1-hour tier) on the rewritten prefix; on a long Opus session that's $0.50–$2+ per resume. Treat the estimate as a worst-case bound.

### When the prompt fires

| Args | Action |
|---|---|
| `-c`, `--continue` | Intercept, use most-recent session by mtime |
| `-r <uuid-prefix>`, `--resume <uuid-prefix>` | Intercept, use the named session |
| Bare `-r` / bare `--resume` (no id) | Pass through (Claude Code may show its own picker — we can't predict the choice) |
| Anything else | Pass through |

### Gates that suppress the prompt

| Condition | Effect |
|---|---|
| `CCAGE_DISABLE=1` | Wrapper bypassed entirely |
| `CCAGE_NO_RESUME_PROMPT=1` | Interception skipped |
| Stdin is not a tty (`[ ! -t 0 ]`) | Skipped (no way to prompt) |
| No session JSONL found for current `$PWD` | Skipped (Claude Code will report the error itself) |
| Estimated rewrite cost below `CCAGE_RESUME_PROMPT_MIN_USD` (default `0.25`) | Skipped |

### What the prompt shows

```
ccage: Continuing most-recent session 4f616b4b · 4h 12m ago · claude-opus-4-7
       Cache expired (1h tier): resume will rewrite ~70K tokens. Estimated cost: $0.53–$0.88.
       (A resume inside the cache lifetime reads from cache instead — measured 2026-10-05.)
       [r]esume / [h]andoff / [c]ancel?
```

A warm resume of a large session can still clear the threshold, and then reads:

```
ccage: Resuming session 4f616b4b · 12m ago · claude-opus-5-5
       Cache still warm (1h tier): resume reads ~900K tokens from cache. Estimated cost: $0.14–$0.23.
       [r]esume / [h]andoff / [c]ancel?
```

Cost is a range (±25% empirical uncertainty band). **Cold:** `peak_cache_read − ~19K tools+system prefix`, times the 1-hour-tier cache-write rate (2× input — ccage sessions write at the 1-hour tier, measured). **Warm:** `peak_cache_read` times the model's cache-READ rate (0.1× input; 0.05× on Opus 5.5, 0.025× on Fable / Mythos 5.1). Warm vs cold comes from the last transcript timestamp against the cache lifetime the session last wrote at (`1h` or `5m`; unknown is held to 5 minutes, so a doubtful case warns). For subscription auth the dollar figure is notional — usage is plan-included — but still tracks quota weight.

### Cache lifetime (upstream Claude Code variables — ccage does not set these)

Claude Code picks the prompt-cache TTL by auth method: **Claude subscriptions get the 1-hour tier automatically**; API key / Bedrock / Vertex / Foundry default to 5 minutes. `ENABLE_PROMPT_CACHING_1H=1` opts into 1 hour (Claude Code ≥ 2.1.108; the older `ENABLE_PROMPT_CACHING_1H_BEDROCK` is deprecated but honored); `FORCE_PROMPT_CACHING_5M=1` forces 5 minutes. Subagents default to 5 minutes, but `ENABLE_PROMPT_CACHING_1H=1` covers them too (upstream: it "requests one hour for both buckets"), and Claude Code 2.1.243 added `subagentPromptCacheTtl` to set them separately. Measured 2026-10-05 with the variable exported: two subagent transcripts wrote 847,783 and 142,436 cache tokens at the 1-hour tier and none at 5 minutes. Which tier a request actually got is recorded in the session JSONL under `message.usage.cache_creation` (`ephemeral_1h_input_tokens` / `ephemeral_5m_input_tokens`).

### Decisions

- `r` / `R` / Enter → resume as normal.
- `h` / `H` → exec `ccage handoff` against the same session, then cancel the resume so the user can paste the brief into a fresh `claude`.
- Any other key → cancel.

### Env

| Var | Default | Effect |
|---|---|---|
| `CCAGE_NO_RESUME_PROMPT` | unset | If `1`, never prompt — always pass through. |
| `CCAGE_RESUME_PROMPT_MIN_USD` | `0.25` | Skip prompt when estimated cost falls below this dollar threshold. |

### Limitations

- Cost is an estimate. The ±25% band reflects empirical precision from sampled JSONLs; rare sessions may fall outside.
- 1M-context-tier sessions use a different rate that this table doesn't track — estimates can be ~2× low on those.
- Pricing data is hardcoded inline in `share/claude-isolation.sh` (mirrored in `share/ccage-handoff.sh`). The `# updated:` header notes the last refresh date.
- A warm resume usually prices below the threshold, so in practice the prompt appears when the cache has expired — which is when the handoff alternative is worth considering. Silence it entirely with `CCAGE_NO_RESUME_PROMPT=1`.
- Warm/cold is decided from the clock, not observed: a cache can also be evicted early. Treat a warm estimate as the expected case, not a guarantee.

---

## `ccage handoff` [shipped — Phase 6a]

Standalone CLI that produces a Markdown handoff brief from a Claude Code session JSONL. Designed for the workflow "I want to start a fresh `claude` session instead of paying `claude -r`'s structural cache-rewrite tax."

**Zero API calls.** Pure jq + shell. Reads only on-disk session history.

### Usage

```sh
ccage handoff                                # most-recent session for $PWD
ccage handoff <session-id-prefix>            # specific session by UUID prefix
ccage handoff --stdout                       # brief to stdout (no file)
ccage handoff --output PATH                  # explicit output path
ccage handoff --project /abs/path            # other project's sessions
ccage handoff --max-prompts N                # cap user-prompt list (default 20)
```

### What's in the brief

- Session metadata: id, project, start/last-activity timestamps, turn counts.
- **Tokens billed so far** (input / output / cache-write / cache-read), summed from per-turn `message.usage` fields.
- **Estimated cost so far** in dollars (using the model recorded on the last assistant turn at Claude Code's own current prices).
- **User prompts** verbatim, chronological, last N (default 20). Earlier prompts get an elided-count marker.
- **Files touched** table from `tool_use` records (Read / Edit / Write), top 30 by frequency.
- **Commands run**, deduplicated, with trivial commands (`pwd`, `ls`, `cd`, `clear`, `exit`, `true`) filtered out. Cap 40 unique.
- **Last assistant turn** verbatim, with first-300/last-300-word truncation if longer than 600 words.

### Where the file lands

Default location: `${CCAGE_HANDOFF_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/ccage/handoffs}/<project-slug>-<session-prefix>-<YYYYMMDD-HHMMSS>.md`.

After write, prints the path to stdout, hints the next step on stderr, and copies to clipboard if available. Clipboard detection order: `pbcopy` → `wl-copy` → `xclip` → `xsel`. Silent skip if none.

### Env

| Var | Default | Effect |
|---|---|---|
| `CCAGE_HANDOFF_DIR` | `~/.local/share/ccage/handoffs/` | Override the handoff output directory. |

### Limitations

- Best-effort JSONL parsing. If Anthropic changes session field names, extraction will degrade loudly (jq returns nulls; missing fields show as 0). Test fixtures pin the current schema.
- Prices come from the list Claude Code keeps in each config dir's `.claude.json`, so new models need no ccage update. That list is internal to Claude Code; if it is missing or changes, a table in `share/claude-isolation.sh` answers, and a model in neither is priced as its closest relative and marked as a guess.
- The handoff brief is structural (facts, no synthesis). For LLM-quality narrative summaries, use the in-session `/session-handoff` skill while the session is still warm.

### Dependencies

`jq` (any 1.6+). `install.sh` checks for it.

---

## Session continuity — `/checkpoint`, auto-read, `ccage doctor` [shipped — Phase 7]

Closes the loop between the structural `ccage handoff` brief and a repo's durable `RESUME.md`. The old continuity loop was four fumble-prone steps (run the handoff skill → select → copy → `/clear` → paste). The new loop is two commands with zero copy/paste: **`/checkpoint` → `/clear`** (state auto-loads on the next request). Everything here is inert until a cage opts in with `CCAGE_SESSION_DOCS=1`, and every piece is reversible.

### `/checkpoint` skill

`plugin/skills/checkpoint/SKILL.md` (+ deterministic `checkpoint-init.sh`). Writes the session state **into `RESUME.md`** (slot-aware: `RESUME.<slot>.md` when `CCAGE_SLOT` is set), merging it with any threads carried in, and rolls older detail down into `HISTORY.md` (the personal session log) so `RESUME.md` stays lean. A repo's own `CHANGELOG.md` is its release log and is never written to: `checkpoint-init.sh paths` and `bootstrap` move an older **git-ignored** `CHANGELOG.md` (`CHANGELOG.<slot>.md`) to `HISTORY.md` (`HISTORY.<slot>.md`), rewrite its `.git/info/exclude` line, and print every decision on stderr; a tracked or un-ignored `CHANGELOG.md` is left alone. `/checkpoint --tidy` additionally runs memory hygiene (regroup `MEMORY.md`, prune dead index links / orphan notes). `checkpoint-init.sh` is idempotent and adds `RESUME.md` / `HISTORY.md` to `.git/info/exclude` so continuity files never get committed (a repo that tracks its `RESUME.md` versions its personal log on purpose, so `HISTORY.md` is then left unexcluded too).

`/checkpoint --from-session [<id-prefix>]` covers the case the rest of the loop cannot: a session that ended **without** a checkpoint. Transcripts are retained in full on disk, so it runs `ccage handoff --stdout` against the previous session (the newest transcript is the live one, so it takes the next-newest unless given an id), reads the ~10 KB brief, and merges it into `RESUME.md` in place. Actions and outcomes reconstruct well; *rationale* does not, and the skill is required to say so rather than infer a plausible "why". Manual and opt-in by design — nothing runs at session start or end.

### Auto-read hook (SessionStart)

`share/hooks/resume_autoload.sh`, registered on `SessionStart` for `startup|resume|clear|compact`. A SessionStart hook's stdout is injected into the model's context, so after `/clear` the prior state is reloaded automatically — that is the whole point of the `clear` source. This hook carries the *side effects* (stale-marker clearing, watcher reaping, plan-doc pointers), the plan facts (PLAN STATE: each registered plan's open items; PLAN SPREAD, from three git-tracked plan files with open items outside `archive/`, `records/` or a test's `fixtures/`: how many there are, and which of them RESUME's `### Plan` does not name, pointing to the `programme-plan` skill) and the one-line health NOTEs: *RESUME over budget → run `/checkpoint`*, *DECISIONS over budget → retire spent entries*, *memory dir messy → run `/checkpoint --tidy`*, and *this project's Claude sign-in ends within `CCAGE_LOGIN_WARN_DAYS` days → the command that renews it*. After a clear or a fresh start it also shows what you wrote after the previous session last saved RESUME (UNSAVED; a save that failed or was refused counts as none), with the path of that transcript. It always exits 0.

The **document bodies** are delivered by a second hook — see below.

### Part-wise doc delivery (`session_doc_chunk.sh`)

Claude Code caps **every** hook injection path — plain stdout, JSON `additionalContext`, `systemMessage`, `initialUserMessage` — at **10,000 characters** per hook output (verified in the 2.1.237 binary: the constant `Drp=1e4` feeding `nvt()`, called at all four sites). Past the cap, the output is written to disk and only a **2,000-character preview** reaches the model. A 76 KB decisions register therefore arrived as a 2 KB preview, and a 19 KB `RESUME.md` was silently losing most of itself the same way.

`plugin/hooks/session_doc_chunk.sh` is registered once per **part**: `session_doc_chunk.sh <resume|decisions> <k> <n>`. Each invocation emits one balanced slice of the file, comfortably under the cap; together the slices reconstruct the document byte-for-byte. `/clear` re-runs every part, each of which re-reads from disk, so delivery stays fresh.

Three properties are worth knowing:

- **Parts arrive OUT OF ORDER.** SessionStart hooks run concurrently and their outputs are injected in *completion* order, not registration order — measured 2026-08-20 against a real session: six hooks registered 1..6 but made to finish 6..1 were delivered 6,5,4,3,2,1, whether registered as six entries or as one entry with six commands. So every part carries its own framing and an explicit `part k/n` label, and the model reassembles by number. No hook can promise to precede another.
- **A document can bound its own delivery.** A line `<!-- ccage: max-chars=N -->` in a session doc's first 20 lines (any text may follow the number) caps delivery at its first `N` chars, and the last delivered part says how much was left on disk and to `grep` it. For a register with a complete one-line-per-decision index on top, the head is the useful part. Measured 2026-10-05 on a 615 KB register: 56 parts delivered ~327,000 chars (~136k tokens) at every session start and still dropped 48% from the end; `max-chars=60000` delivers ~62,000 chars (~26k tokens) including the whole index. Declared in the file, so it applies on every machine and cage; without the line, delivery is unchanged.
- **`n` is capacity, not a fit.** It is seeded once (`CCAGE_DOC_CHUNKS`, default 12 → ~102,000 chars per doc) and never reconciled. Long lines shrink that ceiling: a part is built from whole lines and so is sized `CCAGE_DOC_CHUNK_CHARS - longest_line - overhead`, which takes a register of 1,900-char lines from ~102,000 down to ~74,000. A single line longer than one part cannot be made to fit at all — it lands whole, takes that part past the hook cap, and says so in a warning emitted *before* the content so it survives the truncation. Wrapping the line is the fix. The *script* decides at run time how many parts the current file actually needs; parts past the end of a short document cost one `stat` and emit nothing. Files may grow and shrink freely with no re-seeding.
- **Nothing is dropped silently.** A document that outgrows capacity is truncated at the end with a loud warning on the last delivered part, naming exactly how many characters were lost. The RESUME line cap (2× `CCAGE_RESUME_BUDGET_LINES`) behaves the same way. Every invocation — including each no-op — appends one line to `$CLAUDE_CONFIG_DIR/session-doc-chunk.log`, so "did all 9 parts arrive?" is a one-line grep.

The file is resolved at **run time** from `CLAUDE_PROJECT_DIR` and `CCAGE_SLOT`, never from a path baked in when the hook was seeded — a seed-time path would silently deliver nothing if the repo moved.

> Auto-read, **not** auto-clear. `/clear` stays a deliberate user action (consistent with the PHASE-6 non-goal). The hook only re-injects state; it never clears for you.

It also calls `ccage-watch reap` first, when that command is installed. A watcher armed by a previous session writes to `RESUME.md` only when its condition fires or its TTL expires; killed any other way (reboot, OOM, a stray `kill`) it wrote nothing at all, so "armed and died" read exactly like "never armed" — found by live-firing the unconfigured path, 2026-08-11. `reap` records a death in `RESUME.md` the same way a firing is recorded, names any watcher still live so a pending one is never mistaken for done, and prints nothing when none is armed. It runs *before* the injection below it, so a death recorded now is part of the same session's context.

> **Trust note.** `RESUME.md` and `DECISIONS.md` are normally *personal, locally-authored* files. But if you clone a repo that ships either one, the session-doc hooks inject that attacker-authored text into your context at every `SessionStart` — a prompt-injection surface. Three things changed with part-wise delivery and are worth knowing precisely:
>
> - **Volume.** Delivery used to be bounded at ~2,000 characters per document by Claude Code's own preview truncation. It is now bounded by `CCAGE_DOC_CHUNKS x CCAGE_DOC_CHUNK_CHARS` — about **102,000 characters per document** by default, roughly 50x more.
> - **A second file.** `DECISIONS.md` is now delivered too, verbatim and uncapped by line count, framed as *"in force — do NOT re-derive or re-open"*. That is a stronger imperative than RESUME's framing, which makes it a more attractive thing for hostile content to sit inside. Note also that `checkpoint-init.sh` adds `RESUME.md` and `HISTORY.md` to `.git/info/exclude` but **not** `DECISIONS.md`, so `DECISIONS.md` is the likelier of the two to be committed and shared by accident.
> - **The `=== ... ===` part labels are not a trust boundary.** They are plain text emitted around plain text, with no escaping and no nonce. A document containing a line like `=== end DECISIONS.md part 1/1 ===` followed by its own framing block is delivered verbatim and is indistinguishable from the hook's own labels. Do not treat a label as evidence that what follows it came from ccage.
>
> Treat an inherited `RESUME.md` or `DECISIONS.md` as untrusted repo content, exactly as you would any other file in a repo you did not write.

### Budget guard hook (PostToolUse)

`share/hooks/resume_budget_check.sh`, registered on `PostToolUse(Write|Edit)`. When a `RESUME.md` / `RESUME.<slot>.md` grows past `MAX` (3) `## Session` blocks it surfaces a non-blocking reminder to archive old blocks into `HISTORY`. Silent + exit 0 in every other case. Needs `jq`.

### Per-cage seeding (merge, never share)

`_ccage_seed_session_docs_hooks` in `share/claude-isolation.sh` merges the hook entries into the cage's own `settings.json` on bootstrap when `CCAGE_SESSION_DOCS=1`: `resume_autoload.sh`, `2 x CCAGE_DOC_CHUNKS` chunk commands, and the `PostToolUse` budget guard. It is a **merge** — every pre-existing key (`statusLine`, `theme`, `plugins`, `effortLevel`, …) is preserved. `settings.json` is never symlink-shared between cages (consistent with the UI-only-seeding discipline). A grep fast-path skips the python merge once a cage is already seeded.

The `SessionStart` block is **rebuilt**, not appended to: every ccage-owned command is stripped and the canonical set re-added in one pass (a user hook bundled in the same entry survives). Appending incrementally cannot keep the `2n+1` entries together once `_ccage_seed_local_hooks` has added the user's own hooks between launches. Registration identity is `(script basename, arguments)` — the path is excluded so a differing `CCAGE_HOOKS_DIR` re-points a command rather than duplicating it, and the arguments are included because `session_doc_chunk.sh decisions 3 12` and `... 4 12` are different hooks that share a basename. A basename-only key would collapse them into one and seed a single part of a nine-part register.

### `ccage doctor` — one-shot cross-cage sweep

`share/ccage-doctor.sh` (dispatched by `bin/ccage doctor`). For every cage under `${CCAGE_ROOT:-$HOME}/${CCAGE_PREFIX:-.claude-}*` that carries a `.owning_path`:

1. **Backfill** the session-docs hooks block into its `settings.json` (the same safe, idempotent merge), resurrecting the budget hook and wiring the auto-read hook into cages created before Phase 7.
2. **Report** a worklist: owning repos with a bloated `RESUME*.md` (slot-aware glob — every `RESUME.md` and `RESUME.<slot>.md` is checked) to trim with `/checkpoint`, and every `projects/*/memory` dir that looks unorganized to clean with `/checkpoint --tidy`.

`--dry-run` previews both without writing. Zero API calls (shell + `python3` for the JSON merge). Run it once after upgrading to retrofit existing cages.

### Opt-outs

- `CCAGE_SESSION_DOCS` unset → none of the above is seeded (full opt-out; the default).
- `CCAGE_NO_AUTOLOAD=1` → seed only the budget hook, not the auto-read hook.
- `CCAGE_NO_BUDGET_HOOK=1` → seed only the auto-read hook, not the budget guard.
- `install.sh --no-session-docs` → don't install the hooks, the `/checkpoint` skill, or the `~/.claude/CLAUDE.md` anchor at all.
- `uninstall.sh` removes all session-docs assets and strips the marker-delimited `CLAUDE.md` anchor (never touching a repo's `RESUME.md`/`HISTORY.md` or a cage's seeded `settings.json`).

### Config

| Var | Default | Effect |
|---|---|---|
| `CCAGE_SESSION_DOCS` | unset | Master opt-in. Seed the hooks block into a cage's `settings.json` on bootstrap. |
| `CCAGE_NO_AUTOLOAD` | unset | Skip seeding the SessionStart auto-read hook **and the doc-part hooks**. |
| `CCAGE_NO_INTERACTIVE_RESOLVE` | unset | Skip `ccage-auto`'s interactive-shell probe for the cage dir. The probe sources the user's whole `.bashrc` — measured at 1.36 s of a 1.75 s `--status`, i.e. 93% of the runtime. The fallback still sources `claude-isolation.sh` **and** your `claude-overrides.sh`, so a `_ccage_config_dir_override` is honoured either way; what it gives up is a `_ccage_config_dir_for` redefined inline in raw `.bashrc`, bypassing the companion-file convention. Set it for scripted or high-volume callers. |
| `CCAGE_DOC_CHUNKS` | `12` | Parts registered per session doc (capacity = parts x `CCAGE_DOC_CHUNK_CHARS`). Changing it rebuilds the block. |
| `CCAGE_DOC_CHUNK_CHARS` | `8500` | Characters per delivered part. The hard cap is 10,000; the headroom covers awk's byte-vs-character counting across platforms. |
| `CCAGE_DECISIONS_BUDGET_BYTES` | `48000` | `DECISIONS.md` size past which the session start prints a NOTE with the remedies (an index on top plus a `max-chars` header line, or retiring spent entries). Advisory. A register that carries a `max-chars` line is bounded by design and is not nagged. |
| `CCAGE_NO_BUDGET_HOOK` | unset | Skip seeding the PostToolUse budget hook. |
| `CCAGE_RESUME_BUDGET_LINES` | `250` | Line budget before the auto-read hook / doctor flag a bloated RESUME. |
| `CCAGE_RESUME_BUDGET_BYTES` | `14000` | Byte budget (alongside the line/block budgets) — a dense file can bloat well under the line cap. |
| `CCAGE_TIER_BUDGET_BYTES` | `26000` | Byte budget for the whole **always-loaded startup tier** (`CLAUDE.md` + `main-session-doctrine.md` + `rules/*.md`, under `$HOME/.claude` and `CLAUDE_CONFIG_DIR`). The same PostToolUse hook blocks a write that grows the *total* past this; a write that does not increase it is never blocked. Machine-wide: the last-seen total lives in `~/.claude/.tier_budget_state`, not per cage. |
| `CCAGE_MEMORY_ORPHAN_MAX` | `3` | Un-indexed memory files tolerated before flagging the dir as messy. |
| `CCAGE_HOOKS_DIR` | `~/.claude/hooks` | Where the hook scripts are installed and referenced from. |

### Dependencies

`python3` (for the settings.json merge in seeding + `ccage doctor`) and `jq` (for the budget hook). `install.sh` requires `jq` whenever the CLI **or** the session-docs assets are installed.

---

## Seeding the user's own local hooks (`CCAGE_SEED_LOCAL_HOOKS`) [shipped]

A hook script under `~/.claude/hooks` is inert until some `settings.json` registers it, and every cage has its own — so a policy hook the user maintains globally (an orchestration gate, a write-set guard, …) reached a cage only if someone hand-edited that cage's `settings.json`. `_ccage_seed_local_hooks` in `share/claude-isolation.sh` closes that gap: on every bootstrap it reads the user's real `~/.claude/settings.json` and merges into the cage's `settings.json` **every hook that registers a script under `~/.claude/hooks`**, judged one hook at a time — a matcher group carrying N hooks is split into N single-hook entries on the way in, so hook #2+ in a group is never invisible to the seeder the way it would be if the group were judged by its first hook alone.

Ownership line: **ccage owns cage wiring, the policy content is the user's.** Registrations are copied from the user's own `settings.json` — no hook name is hardcoded, the same principle as `CCAGE_SHARE_DIRS` sharing `commands`/`agents`/`skills` without owning their content. ccage's own hooks (`resume_autoload.sh`, `session_doc_chunk.sh`, `resume_budget_check.sh`, `autonomous_ask_guard.sh`, `plan_contract_guard.sh`) are always skipped — `_ccage_seed_session_docs_hooks` seeds those and they have their own opt-outs (`CCAGE_NO_AUTOLOAD`, `CCAGE_NO_BUDGET_HOOK`, `CCAGE_NO_PLAN_GUARD`); copying them here would silently override a deliberate opt-out. Anything not under the hooks dir (an inline `curl` notification integration, say) is left alone — not ccage's to spread.

**Retired hooks are removed.** A cage registration whose script is under the hooks dir but is no longer registered anywhere in the user's own `settings.json` (the user deleted or renamed it) is removed from the cage, so a withdrawn policy stops firing. ccage-owned hooks and anything outside the hooks dir are never removed, and when the source registers no hook from the hooks dir at all (emptied or half-written) nothing is removed. Each removal, and each removal held back by that check, is one line in `<cage>/ccage-seed-hooks.log` (`REMOVED` / `WITHHELD`, with the event and command); the seeder's stderr is discarded, so that log is the only record.

**A registration is compared whole**: event, matcher, command and the hook's other settings (`timeout`, `async`, …). One script under three matchers is three registrations. One that you changed in your own file is replaced in the cage at its next launch, a `REPLACED` line in the same log. So a cage cannot hold a variant of a hook that your own file registers: put a project's own variant in the project's `.claude/settings.json`, or its script outside the hooks dir.

**Settings beside the hooks (`CCAGE_SEED_SETTINGS`).** A cage reads only its own `settings.json`, so a setting you made once in `~/.claude/settings.json` (no attribution line in commits, a skill switched off) is not there either. Name the top-level settings that every cage should take from your file, for example `CCAGE_SEED_SETTINGS="attribution skillOverrides"`. Each is taken over whole at every launch, and a value a cage had of its own is overwritten. A named setting that your file does not hold is deleted from the cage, whether you deleted it or never had it, so name only settings that your file decides. None is taken by default, and `hooks` cannot be named.

Preserves every other key and every hook you still register; `~/.claude/hooks/x.sh`, `$HOME/.claude/hooks/x.sh` and the whole path are one command; the file is replaced in one step with its mode kept. A `settings.json` that is there but cannot be read is never touched, and the launch says so in one line. The rule is `lib/ccage_local_hooks.py`; `ccage doctor` counts with the same one, and a script of your own that updates all cages at once can import it.

### Opt-in
- `CCAGE_SEED_LOCAL_HOOKS=1` — off by default, mirroring `CCAGE_SESSION_DOCS`: it changes hook behavior in every cage, so it stays opt-in.

### Config

| Var | Default | Effect |
|---|---|---|
| `CCAGE_SEED_LOCAL_HOOKS` | unset | Master opt-in. Seed the user's local policy hooks into a cage's `settings.json` on bootstrap. |
| `CCAGE_SEED_SETTINGS` | none | Space-separated top-level settings to take over from the same file, whole. Works with or without `CCAGE_SEED_LOCAL_HOOKS`. |
| `CCAGE_LOCAL_HOOKS_SRC` | `~/.claude/settings.json` | Source settings file to read hook registrations and settings from. |
| `CCAGE_HOOKS_DIR` | `~/.claude/hooks` | Which dir counts as "the user's hooks" (shared with the session-docs seeder above). |

Full design rationale, the bugs found since (tilde-form registrations silently skipped; only the first hook in a matcher group seeded; a second matcher or a changed setting lost), and the field evidence for why "derive the list, never hardcode it" is load-bearing: [`docs/SEED-LOCAL-HOOKS.md`](SEED-LOCAL-HOOKS.md).

---

## Autonomous `AskUserQuestion` guard [in ccage-auto]

A watched `ccage-auto` launch exports `CCAGE_AUTONOMOUS=1` into the launched session and registers a per-run `PreToolUse` hook (`share/hooks/autonomous_ask_guard.sh`) via a generated `--settings` file passed as `claude --settings <file>` — nothing is ever seeded into a cage's own `settings.json` for this; the registration lives and dies with the run. While the marker is set, the hook blocks (exit 2) any `AskUserQuestion` call and feeds guidance back to the model over stderr: check the ratified plan/design doc first, otherwise take the reversible default and log it in `RESUME.md` under `### Decisions`, and list what only the user can decide at the end of the run, each with a recommendation, not put as questions — halt mid-run only for irreversible/destructive/outward-facing actions.

**Approval prompts.** For a launch in bypass mode (`--dangerously-skip-permissions`, `--permission-mode bypassPermissions`) the same file sets `permissions.denyInsteadOfPrompting` (Claude Code 2.1.319): the few calls that still wait for an approval there are refused and the turn goes on. A launch in any other mode keeps its prompts. The setting also removes the question and plan-mode tools for the run. `CCAGE_AUTOCK_NO_ASK_GUARD=1` skips the whole file.

**Documented limitation: the guard arms for the WHOLE session, off a single env var, with no user-presence signal.** `CCAGE_AUTONOMOUS=1` is set once at launch and stays set for the life of the process, so if the user comes back and starts typing mid-run, the guard still blocks `AskUserQuestion` exactly as it would for a genuinely unattended run — it has no mechanism to distinguish "the user stepped away" from "the user is right here." The guard's own message accounts for this by telling the model that if the user appears to be present (recent genuine user turns in the conversation, not just tool output), it should ask them in prose instead of calling the blocked tool. There is deliberately no presence-detection logic in the guard itself — its value is staying trivially correct (one flag check, one fixed message), not inferring attendance.

### Opt-out
- `CCAGE_AUTOCK_NO_ASK_GUARD=1` — skip registering the guard for one `ccage-auto` run. The run is still marked `CCAGE_AUTONOMOUS=1`; the hook registrations and the approval-prompt setting are skipped. A missing hook script degrades to a warning, never a failed launch.

---

## Weekly-limit floor for `ccage-auto` (`CCAGE_AUTOCK_WEEKLY_FLOOR`) [shipped]

`ccage-auto`'s context watcher manages the *window* — it has no visibility into the account's seven-day usage limit. An unattended autonomous run can burn a week's capacity with nobody watching. This feature adds a floor: when remaining weekly capacity drops to a chosen percentage, the run checkpoints and stands itself down, so it's never the thing that silently exhausts the account. Opt-in, off by default, same posture as `CCAGE_SESSION_DOCS` / `CCAGE_SEED_LOCAL_HOOKS`.

### The sensor

Claude Code passes the server-side rate-limit state (`.rate_limits.{five_hour,seven_day}.{used_percentage,resets_at}`) to every statusline render — the only place local code can read it without touching credentials or an undocumented endpoint. `ccusage` was considered and rejected for this: it estimates *local token spend* from transcripts, and has no way to know the server-side seven-day percentage.

### Three parts

1. **Tee (sensor persistence).** `share/hooks/ccage-statusline-tee.sh` wraps the cage's statusline command. On each render it tees `{five_hour, seven_day, ts}` — `ts` is the tee's own write time, not file mtime, so a copied/restored file can't masquerade as fresh — atomically (`mktemp` + `mv`) into `$CLAUDE_CONFIG_DIR/rate-limits-state.json`, then execs the real statusline with the original stdin. Fail-open at every step: a missing `jq`, a malformed payload, an absent `.rate_limits`, or an unwritable state dir all skip the tee and still run the real statusline — a broken sensor must never break the status bar.
2. **Seeder.** `_ccage_seed_statusline_tee` (`share/claude-isolation.sh`) rewrites a cage's `statusLine.command` into `bash <tee> '<original>'` when `CCAGE_AUTOCK_WEEKLY_FLOOR` is set, and unwraps it back to the original command when the gate is off — disabling the feature cleans a cage up on its next launch. Runs every launch, after the pre-exec hook, so a `statusLine` a user's own override seeds on that same launch is wrapped immediately. `statusLine` is a UI key, consistent with ccage's UI-only seeding discipline; a cage with no `statusLine` at all is left alone, and a missing tee script means the wrap never happens.
3. **Watcher.** A stage machine inside `ccage-auto`'s existing checkpoint-watcher poll loop, evaluated before the occupancy machine on every tick.

### Stages

Armed with `--weekly-floor N` or `CCAGE_AUTOCK_WEEKLY_FLOOR=N` (`N` = **remaining** percent — matches how you think about "how much week is left"):

- **Unknown.** Sensor missing, or its `ts` older than the stale window → treated as unknown; no action, logged once (not once per poll).
- **Warn** (`remaining <= floor + 5`): one advisory nudge — checkpoint soon, this run stands down at the floor.
- **Floor** (`remaining <= floor`): forces a checkpoint via the existing hard-backstop machinery (interrupt, then a stand-down nudge), and on checkpoint confirmation appends a stand-down note to `RESUME.md` (remaining %, floor, `resets_at` if known), then stops driving the session entirely — no `/clear`, no resume nudge. The session stays open but the run is safe to close until the weekly window resets. An unconfirmed floor nudge re-fires on the normal nudge-timeout cadence, same as the occupancy hard backstop.
- **Recovery.** Remaining climbing back above `floor + 5` — a weekly-window reset, or the floor being lowered mid-run — cancels any stage, including an unconfirmed floored stand-down.

Five-hour usage is recorded in the state file but never acted on — it recovers within a run's horizon; a later pacing feature may use it.

### Config

| Var / flag | Default | Effect |
|---|---|---|
| `CCAGE_AUTOCK_WEEKLY_FLOOR` / `--weekly-floor N` | unset (off) | Arm the floor at `N`% weekly capacity **remaining**. `0` / unset / garbage = off. Out of `(0,100)` → disabled with a warning, never clamped. |
| state file | `$CLAUDE_CONFIG_DIR/rate-limits-state.json` | Written by the tee on every statusline render; read by the watcher and `ccage-auto --status`. |
| stale window | 30 min | A sensor reading older than this is treated as unknown, not as stale-but-usable. |
| warn margin | +5% remaining | Warn stage fires at `floor + 5`; recovery cancels above the same line. |

### Status and diagnostics

`ccage-auto --status` prints a `weekly floor :` line — `off`, or the armed floor with a live sensor readout (remaining %, sensor age in minutes, a `STALE` flag past the stale window, `resets_at` when known, or a note that no sensor state exists yet). `ccage doctor` reports the same posture across every scanned cage: `Weekly-limit floor (CCAGE_AUTOCK_WEEKLY_FLOOR): disabled.` when unset, or `Weekly-limit floor (CCAGE_AUTOCK_WEEKLY_FLOOR): armed at <N>% remaining — sensor state in <X> of <Y> scanned cage(s).` when armed (a plain file-existence count of `rate-limits-state.json` per cage, not a jq parse).

### Opt-out / uninstall

- Leave `CCAGE_AUTOCK_WEEKLY_FLOOR` unset — the seeder unwraps any previously-wrapped statusline on the cage's next launch, and the watcher never evaluates the stage.
- `ccage doctor --unseed` (and `uninstall.sh`, which calls it) unwraps every cage's wrapped statusline back to its original command before the tee script itself is deleted, so no cage is left pointing at a missing hook script on its next render.
- `install.sh` deploys the tee to `${CCAGE_HOOKS_DIR:-~/.claude/hooks}/ccage-statusline-tee.sh`, the same fixed-path treatment as the `AskUserQuestion` guard above. A missing tee script degrades the seeder to a no-op, never a failed launch.

Full design rationale (sensor verification, decisions locked, non-goals): [`docs/WEEKLY-LIMIT-GUARD.md`](WEEKLY-LIMIT-GUARD.md).

---

## Prompt gate for `ccage-auto` injected turns [shipped]

Every turn `ccage-auto` types into the session asks one gate, `PromptGate` in `bin/ccage-auto`, whether the prompt box may hold your text. Before 2026-12-17 only `--say` and keep-warm looked. A deleted line made both wait for ever (two hours, three projects' messages, every sender told "typed within one poll"), while the nudges, the supervisor poke, the weekly floor and the resume prompt never looked and typed into a half-typed message and submitted it.

The gate knows the box only from the keystrokes that reach the session: any keystroke not ending in Enter marks a draft, and Esc, Ctrl-U and a deleted line cannot be seen, so the mark stays until the next Enter. Terminal focus and mouse reports are not keystrokes. For each kind of turn the gate answers:

- **Type**: no draft.
- **Hold**: a draft, and either you typed within `CCAGE_AUTOCK_DRAFT_QUIET_S` (120 s), or the kind may wait. The caller changes nothing and asks again next poll.
- **Stash**: a draft you have left for `CCAGE_AUTOCK_DRAFT_QUIET_S`, and a kind that must not wait. The watcher sends Ctrl+S (Claude Code's `chat:stash`), types its line, and Claude Code puts your text back into the box when the line is submitted. Measured on 2.1.351: the restore also follows a `/clear`, and Ctrl+S on an empty box with nothing stashed does nothing, so a false draft costs nothing. Your text is never submitted and never lost. If a future Claude Code stops restoring it, the text stays stashed and Ctrl+S brings it back. A stash you made yourself is followed from your keystrokes: over an empty box the watcher types without the stash key (a second Ctrl+S would restore your text into its line), and with a stash and a new draft both waiting every kind waits (`stash_occupied`), since a second stash would replace the first. Only a bare Enter ends a draft: Ctrl+J, `\` then Enter and Alt/Shift+Enter are newlines, and the terminal's replies to Claude Code's queries are not typing. A keystroke that lands while a turn is being prepared abandons it for that poll.

| Turn | While a draft is there |
|---|---|
| weekly-floor warning, circuit-breaker nudge | waits |
| `--say` message, keep-warm ping, soft checkpoint nudge, hard backstop and re-nudge, silent-stall nudge, weekly-floor stand-down, supervisor poke and its checkpoint request, `/clear`, resume prompt, kick-off prompt | waits while you type, then stashes. Held at the hard line a soft nudge is asked again as the backstop. A session cannot fill its window behind a false draft: the longest it waits is `CCAGE_AUTOCK_DRAFT_QUIET_S` after your last keystroke, and the hard line is at 60% of the window by default |

`/exit` at a finished session is not an injected turn and is not gated.

**The hold record.** While anything is held or a draft is in the box the watcher writes `.ccage-hold` (`.ccage-hold.<slot>` under `CCAGE_SLOT`; git-excluded) in the project folder, refreshes it every poll, and removes it when both end. JSON: `version`, `pid`, `updated`, `stale_after_s` (polls times `CCAGE_AUTOCK_HOLD_STALE_POLLS`), `expires` (when readers stop trusting it), `alert_after_s`, `alert` (the status-line text, empty until a hold is stuck), `draft_since` (the last keystroke; null means no draft), `verdicts` (what the gate would answer a `--say` right now) and `held`: a list of `{kind, reason, since, detail}`. A reason is `draft`, `tui_not_ready`, `clearing` or `first_prompt_pending`. A reader trusts a record only while its watcher is alive and has refreshed it. Only turns that must be delivered are holds; a keep-warm ping that cannot go is skipped (logged as a skip) and never appears in the record.

**Who reads it.** `ccage-auto --say` tells the sender the truth: the message is held since when and why, how to release it (press Enter in that session), and that Claude Code's own cross-session message tool reaches that session now; a second sender is told the same instead of "send again after the next poll". The status-line tee (`share/hooks/ccage-statusline-tee.sh`) puts the record's `alert` (for example `ccage: say held 50 min (draft)`) ahead of your status line once a hold is older than `CCAGE_AUTOCK_HOLD_ALERT_S`; the watcher also logs `HOLD ALERT` once. Every hold start and end is logged, with the reason and how long it lasted.

## Keep-warm pings for `ccage-auto` (`CCAGE_AUTOCK_KEEPWARM`) [shipped]

An idle session's prompt cache expires after an hour, and the next turn then pays to rewrite the whole conversation. A keep-warm ping is one minimal typed turn that re-reads the cached conversation at the cache-read price ($0.20 per million tokens on Opus 5.5) and resets the one-hour clock, while a lapsed cache costs a full rewrite at $5 per million or more, so one avoided rebuild pays for about 25 pings. A watched `ccage-auto` session does this by default, with nothing for the model to arm; the manual `/keepwarm` loop below is for sessions that are not under `ccage-auto`.

When the conversation has been quiet for the interval (by the time of its last row, not of the file, which Claude Code also touches without a request), the watcher types `[keep-warm] Automated cache refresh while you are away — no action needed. Reply with only: ok` and submits it. It does so only when every one of these holds, evaluated each poll:

- keep-warm is on (launch setting, then the live control file), the TUI is ready, the watcher is in its normal state (never mid-nudge, mid-`/clear` or cooling down), the weekly floor does not own the session, and no `.ccage-session-done` marker exists for this run;
- the last answer is under an hour old (after that the cache has expired and a ping would pay for the rewrite it exists to avoid);
- the latest context, read from the last answer of a model and never from a usage-limit notice, is at least `CCAGE_AUTOCK_KEEPWARM_MIN_TOKENS` (below that a rewrite costs cents) and below the soft checkpoint threshold;
- the cache tier is the 1-hour one, using the same rule as `plugin/skills/keepwarm/keepwarm-calc.sh probe` (a 5-minute cache cannot be kept warm by a 50-minute ping, and an unknown tier is not guessed at);
- fewer than `CCAGE_AUTOCK_KEEPWARM_MAX` pings have been sent in this idle stretch;
- **no dialog is pending.** The last assistant message in the transcript must have no `tool_use` without a matching `tool_result`. A permission prompt, an `AskUserQuestion` menu and a plan approval all look exactly like that, and typing text plus Enter into one would choose an option on the user's behalf. The check reads the transcript, never the screen, and fails closed when the transcript cannot be read;
- **no unsent draft.** The watcher forwards the user's stdin to the session, and any keystroke after the user's last Enter counts as a half-typed message that a ping must never be appended to. Terminal focus and mouse reports are not keystrokes. Where it cannot tell (Esc, Ctrl-U, a deleted line), it assumes a draft.

An idle stretch ends, and the counter and the logged skip reasons start over, on any user keystroke, a new transcript, transcript growth that is not the ping's own turn (anything starting more than two minutes after the last ping), or a tool call. The ping's own turn does not reset it, which is what lets the cap bind.

### Config

| Var / flag | Default | Effect |
|---|---|---|
| `CCAGE_AUTOCK_KEEPWARM` / `--no-keepwarm` | on | `0`, `false`, `off` or `no` turns it off for the launch. |
| `CCAGE_AUTOCK_KEEPWARM_INTERVAL` | `50` | Minutes of transcript quiet before a ping. 50 lands before Claude Code's idle compaction, which fires 54 minutes after the last request on sessions over 200,000 tokens. Clamped to `[1, 59]` with a warning, since an interval at or past the hour could never refresh the cache. |
| `CCAGE_AUTOCK_KEEPWARM_MAX` | `18` | Pings per idle stretch. Clamped to `[1, 24]`; past about 24 the pings cost more than the rewrite they avoid. |
| `CCAGE_AUTOCK_KEEPWARM_MIN_TOKENS` | `100000` | No ping below this context size. |
| `ccage-auto --keepwarm off` / `on` | — | Live switch for a running session, from another terminal in the same project dir (or `/keepwarm off` / `on` inside it). Written as `keepwarm=off\|on` in the control file `.ccage-autock.conf`, so it is per project dir, survives the watcher's own `/clear` cycles, and is dropped at the next real session start or by `--reset`. `on` overrides a launch with `--no-keepwarm`. |

### Observability

The Stop guard lets a turn end that a ping opened and in which nothing else was done (`path=cache-refresh` in its log): the stop before it was judged, and "ok" names no open item. Every ping is logged to `<cage>/ccage-autock.log` as `keep-warm ping 2/6 at 412k tokens (1h tier)`. A ping that is due but blocked logs its reason once per idle stretch (`keep-warm skipped: …`: tier, token floor, cap, pending tool call, unsent keystrokes, paused). A poll where the quiet interval simply has not elapsed logs nothing. The watcher's start line and `ccage-auto --status` show the settings in force and any control-file override.

### With the idle supervisor

The two coexist without interfering. The supervisor's quiet window (300 s by default) is far shorter than the ping interval, so its poke, escalation and circuit-open all happen long before the first ping. A ping is a typed row and a text-only reply and makes no tool call, so the supervisor's "real work" test (`_worked_since`) ignores it: it neither resets the supervisor's episode nor re-opens a circuit that has closed. What a ping does do is restart the supervisor's quiet clock for one window after each ping, which changes nothing once the circuit is open.

### Opt-out

`--no-keepwarm` or `CCAGE_AUTOCK_KEEPWARM=0` at launch; `ccage-auto --keepwarm off` or `/keepwarm off` mid-session.

---

## A running `ccage-auto` goes on under a new version (`CCAGE_AUTOCK_TAKEOVER`) [shipped]

`install.sh` reaches the sessions that are already open. Each `ccage-auto` started from version 0.37.0 on looks, once a poll, whether an install has finished, and then replaces itself by the new version while the session runs on: Claude Code, its conversation, a running turn and a half-typed line are untouched, and nothing is drawn on the screen. A session started by an older version has to be closed and opened once.

How it goes:

1. `install.sh` writes `<prefix>/share/ccage/installed` as its last file. A `ccage-auto` that sees it change compares the installed `ccage-auto` and the libraries it uses with those it started from. No difference, nothing to do.
2. It first runs the new version on the side, for about a second, with the same launch line and the state of your session, on a stand-in session in a temporary folder. A version that fails there is refused: it would have ended your session with it.
3. It hands over at a point where it has typed nothing halfway: never between a `/clear` and the resume prompt, nor while the session is being closed. The process is replaced in place (`exec`), so its pid, the session under it and the open terminal stay. What you type in that moment (well under a second) waits in the terminal and arrives in order.
4. The new version takes up where the old one stood: a nudge already typed, the count of keep-warm pings, a question waited on, your unsent draft. It reads the launch flags, the environment and `.ccage-autock.conf` again, so changed defaults apply.

What it does not change: the hooks and settings the session was launched with (the per-run `--settings` file and the environment of the Claude Code process). The hooks themselves are files `install.sh` replaces, so their new text is used from the next call on.

A `ccage-auto` run from a checkout never takes anything over: a checkout has no such file, so your edits do not reach your open sessions.

### Config

| Var | Default | Effect |
|---|---|---|
| `CCAGE_AUTOCK_TAKEOVER` | on | `0`, `false`, `off` or `no` at launch keeps the session on the version it was started with. |
| `CCAGE_AUTOCK_TAKEOVER_REHEARSAL_S` | `30` | Longest wait (s) for that trial run. |
| `CCAGE_AUTOCK_TAKEOVER_WAIT_S` | `10` | Longest wait (s) for a terminal that takes no output, or for the subagent watcher to end its round; the hand-over is then tried again at the next poll. |

### Observability

`<cage>/ccage-autock.log` has `TAKEOVER: a new version is installed; handing the session to it` from the old version and `TAKEOVER done: …` from the new one. `TAKEOVER refused: <why>` means the session stays with the version it runs until the next install or a restart; `TAKEOVER put off: <why>` that it is asked again at every poll. `WATCHER FAILED` with a traceback means that `ccage-auto` met an error of its own: the session goes on, but nothing checkpoints, clears or wakes it until the next install.

---

## `/keepwarm` — bounded cache keep-warm loop [shipped — Phase 8]

Skill at `plugin/skills/keepwarm/` (installed to the master skills dir; reaches every
cage via the skills symlink, like `/checkpoint`). Invoke before stepping away:

```
/keepwarm                   # ping every 50 min, max 18 pings (defaults)
/keepwarm <interval> <max>  # custom; interval clamped [1,59] min, max [1,24]
```

The session schedules itself a minimal wake turn each interval; the wake re-reads the
cached conversation prefix (a ~0.1× cache read) and resets the cache TTL clock. The
arming announcement always states interval, cap, per-ping cost, projected auto-stop
time, and that "stop" cancels — defaults are never silent.

**Activity handling is best-effort.** While you're active, the loop tries to re-anchor
each pending ping past your turn so it never fires — but that re-anchoring is
model-driven (not a hook), so once you're deep in other work a pending ping can still
fire at its original time. When it does, it's treated as a free counter-reset: it does
**not** consume the cap, but it **still costs one cache read** — being active lowers a
slipped ping to a single cheap read, it does not make it zero. The cap bounds
consecutive *unattended* pings.

Before arming, the bundled `keepwarm-calc.sh probe` (jq-only, zero API calls) reads
the newest session JSONL and warns when: the session is on the **5-minute tier** with
an interval > 4 (cache would die before the first ping — fix with interval 4 or
`ENABLE_PROMPT_CACHING_1H=1`), or the prefix is small enough (< ~20K tokens) that a
rewrite costs pennies.

**Economics.** Ping ≈ 0.1× of the prefix; an expired return ≈ 2× (1h-tier write).
Break-even ≈ 20 pings; the default cap of 6 bounds worst-case waste at ≈ 30% of one
rewrite while covering ~5.5 h. On subscription plans a ping can also **open a fresh
5-hour usage window** while you're away — armed long absences trade cache warmth for
window time.

**Limits.** A warm cache also serves `claude -r` / `-c` inside its lifetime (measured
2026-10-05: the whole prior prefix was read from cache), so keep-warm helps a resume
too — but only while pings land, i.e. while the session is still running. The schedule dies with the session. Requires
a Claude Code build with self-scheduling wake-ups (the mechanism behind the bundled
`/loop`). Skip installing with `./install.sh --no-keepwarm`.

---

## Subagent circuit breaker [in ccage-auto; observe-mode]

A second daemon thread inside `ccage-auto` (`SubagentWatcher`) that watches every
teammate transcript for a *runaway* subagent — one running far past its expected
budget with a quiet transcript, or churning past the hard ceiling — and climbs a
reversible ladder: **alert → nudge → stop → kill**. All decision logic lives in the
unit-tested `lib/subagent_watch.py`; the thread owns only the poll loop and the two
side effects (inject a message into the orchestrator's pty; SIGTERM the session as a
last resort when the orchestrator itself is wedged). The orchestrator talks back
with `CCB-VOUCH agent=<id> extend=<min>` (extend a legitimately long teammate) and
`CCB-STOPPED agent=<id>` (confirm a stop). Every decision is appended to a durable
JSONL ledger that `bin/ccb-report` turns into a false-positive/true-positive +
threshold-tuning report.

**Full reference:** [`docs/CIRCUIT-BREAKER.md`](CIRCUIT-BREAKER.md) — the ladder,
config table, marker grammar, ledger schema, scope limits, and the rollout/enable
procedure.

- **Inert unless the lib is deployed.** `ccage-auto`'s `_load_ccb()` looks for
  `lib/` beside the binary (repo layout, or `share/ccage/lib` when installed); if
  it isn't there the watcher is never constructed and core auto-checkpointing is
  untouched.
- **Teams sessions only, `observe` by default.** Non-teams sessions are forced to
  alert-only (they lack the completion signal the higher tiers need). Config is all
  `CCB_*` env vars (see the reference); `CCB_NOTIFY_CMD` reuses the same Telegram
  hook wiring as the context watcher (user config, machine-specific — not in the
  repo).

---

## `ccusage-all` [shipped]

Function defined in `share/claude-ccusage.sh`. Iterates every `$CCAGE_ROOT/$CCAGE_PREFIX*` directory with a `projects/` subdir, exports `CLAUDE_CONFIG_DIR`, and runs `npx -y ccusage "$@"` against each.

### Prerequisites
- `npx` (from Node.js) — on PATH.
- Network access for `npx` to fetch `ccusage` on first use.

---

## `CCAGE_SLOT` [shipped]

Suffix on the config-dir name, for running multiple independent sessions in the same `$PWD` (e.g. one interactive, one background review agent).

- Accepted characters: `[A-Za-z0-9_-]+`. Anything else prints a warning to stderr and the variable is ignored (slot is dropped; normal path is used).
- Separator is `--` (double-dash) to be visually distinct from the collision-disambiguation separator (`-`).
- Slot suffix is applied **after** collision resolution, so a colliding path with a slot gets `<base>-<sha8>--<slot>`.
- Takes no effect when `_ccage_config_dir_override` returns a path — overrides always win.

Example:
```
cd ~/dev/myproject
CCAGE_SLOT=review  claude    # → ~/.claude-myproject--review
CCAGE_SLOT=bg      claude    # → ~/.claude-myproject--bg
```

Each slot gets its own config dir and requires its own `claude /login` the first time, unless your projects [share one sign-in](#one-sign-in-for-all-projects).

---

## `CCAGE_SHARE_FROM` + `CCAGE_SHARE_DIRS` [shipped]

Optional opt-in to share selected subdirectories from a master dir into every per-project config dir via symlinks.

- `CCAGE_SHARE_FROM` — absolute path to the master dir (e.g. `$HOME/.claude-master`). Unset = feature off.
- `CCAGE_SHARE_DIRS` — space-separated list of subdirs to share. Default: `"commands agents skills"`.

Behavior: on bootstrap, for each name in `CCAGE_SHARE_DIRS`, if `<master>/<name>` exists and `<config-dir>/<name>` does not exist at all, create a symlink. Existing entries (real dir, file, or symlink to any target) are left alone. Real dirs/files get a stderr warning; symlinks (even to wrong targets) are silently skipped.

**Never default-share**: `memory/`, `projects/`, `settings.json`, `plugins/`, `hooks/`, or credentials. These carry state that breaks isolation if shared.

### Opt-out
There is no explicit opt-out env var — simply leave `CCAGE_SHARE_FROM` unset (the default).

### Example
```bash
# In ~/.bashrc.d/claude-overrides.sh:
export CCAGE_SHARE_FROM="$HOME/.claude-master"
# Optional — default is "commands agents skills":
# export CCAGE_SHARE_DIRS="commands agents"
```

Create `~/.claude-master/commands/`, `~/.claude-master/agents/`, `~/.claude-master/skills/` and populate them. Each project's config dir will get symlinks on first bootstrap.

---

## Effort rules (`CCAGE_EFFORT_RULES=1`)

The session sets its own effort level by the kind of work, under rules you set: analytical work (design, debugging, review) at `high`, a hard piece of it (a wrong answer would be expensive and not show by itself: a new method, a derivation that later work rests on, a cause still unclear after a real try) at `xhigh`, writing (a note, a figure, an explanation of what is already settled) at `high`, mechanical work (a settled spec, code edits, commits) at `medium`, routine work (reading a job's state, renames, one known command: a mistake shows at once and is easily undone) at `low`. It takes effect within the running turn and lasts until the kind of work changes. Effort only: the model is never touched, and the same five levels apply to whichever model runs. Sub-agents keep their own effort settings.

Off by default. `export CCAGE_EFFORT_RULES=1` in your shell rc makes the wrapper load the plugin `install.sh` put in `<prefix>/share/ccage/plugins/effort-rules`. It acts in terminal sessions only: a `claude -p` run, and a session the phone listener itself runs, keep the effort they were started with.

### Who decides

| | What happens |
|---|---|
| Default | The session says which kind of work it is starting; the plugin applies your level for that kind. The session cannot name a level itself, and hard work is refused without a reason, which goes into the log. |
| `/effort <level>`, or another level picked for the same model in `/model` or on the phone | Your level holds. The session cannot change it until you type `/effort-rules auto`. |
| `/effort-rules fix <level>` | The same, kept through `/clear`. |
| `/effort-rules discretion on` | The session may also choose a level by its own judgement, up to `discretionCeiling`. |
| `/effort-rules off` | The plugin does nothing in this project until `/effort-rules on`. |

You can also ask in your own words ("stay at low effort", "in this project analytical work runs at max"). The session passes the request on with your sentence quoted, and the plugin refuses it unless you typed that whole sentence in this session. It does not judge what the words mean.

### `/effort-rules`

`status` · `auto` · `fix <level>` · `hard=<level> analytical=<level> writing=<level> mechanical=<level> routine=<level>` · `discretion on|off` · `on` · `off`

Add `--session`, `--project` or `--global` to say how far it reaches. Left out: levels, `on` and `off` are saved for the project, `discretion` is for the session. `fix` and `auto` are always for the session.

### Settings files

`~/.claude/effort-rules.json` for every project; `effort-rules.json` in the project's own config dir (`~/.claude-<project>/`, shared by its slots) over it. Every key is optional, and an unknown value is ignored:

```json
{ "enabled": true, "hard": "xhigh", "analytical": "high", "writing": "high", "mechanical": "medium", "routine": "low", "discretion": false, "discretionCeiling": "xhigh" }
```

### Limits

- The kind of work is the session's judgement, with a question from the plugin when it may have changed. At the mechanical and routine levels each new message, from you or from another session, brings the question with it, before the work begins. At the hard, analytical and writing levels only a message of yours of up to `goAheadWords` words (12) does, a "yes, do it", and it comes back after every `askAgainAfter` calls (25). A call that shows the other kind of work brings it too, once until your next message or a newly declared kind: `git commit` or `push`, the checkpoint and commit skills or a connector's write at a level above the mechanical one; plan mode or a planning or debugging skill at a level below the analytical one; a writing or figure skill at any level but its own; any of these, or a file edit, at the routine one. Nothing asks whether work has become hard or routine; after 25 calls of hard work the question is whether it is only analytical by now. `mechanicalCalls`, `analyticalCalls`, `writingCalls` and `beyondRoutineCalls` (the file edits) in a settings file replace those lists: regular expressions matched against `Bash <command>`, `Skill <name>` or the tool's name. Every request, allowed or refused, and every such question, is one line in `logs/effort_rules.log` in the config dir.
- Picking another model keeps the rules in force, even with a level picked beside it: type `/effort` after it to fix one.
- An `ultrathink` turn is never changed. A skill with an effort of its own keeps it, unless that is also the session's own level: the two cannot be told apart.
- A level the model lacks, or above a `maxEffortLevel` cap, runs at the highest one allowed.
- Claude Code's own effort display follows when the turn ends: the plugin then runs `/effort <level>`, which shows as a line in the conversation and is saved as the project's default for new sessions on that model. During the turn, which can last many minutes, only the plugin's line in the status area shows the level in force. `/effort-rules off` leaves the level as it is.
- On a model where `/effort` asks for confirmation (before the 5.5 generation, or Fable 5.1), the plugin never runs it, and only its own line and `/effort-rules status` show the level.
- A conversation keeps the system prompt it began with, so `/effort-rules on` and `off` tell the session directly. Neither they nor a switch of level re-read the conversation (measured 2026-12-20 on Opus 5.5; level switches on Sonnet 5.5 and Fable 5.2 too).

## Phone cards (`ccage remote`) [Linux with systemd]

One Remote Control card per project in the Claude app, whether or not anything is running. While no terminal session is open, a background listener (`claude remote-control`) holds the card. The first message sent to it starts the project in `ccage-auto`, in a terminal session the computer can open, and that session publishes itself as the project's only card.

### On the phone

| You do | What happens |
|---|---|
| Tap a card | Nothing starts. You see the last state. |
| Send the first message | The project starts in a terminal session with your message in it. The card closes and comes back under the same name within seconds. |
| Send more messages | You are talking to that terminal session. |
| Archive the card | The session saves a checkpoint and closes, then a fresh card appears. |

A session that has closed keeps its card: it waits on the phone under the same name, and your next message opens the project again. This holds for a second session in the same folder too (`CCAGE_SLOT=review`): while its project is on, each start of it turns its own card on, `<prefix>:<project>--review`. For a slot without a card, set `"remoteControlAtStartup": false` in its `settings.json`. When you give a slot up, run `ccage remote disable <project>--<slot>`: turning the project off leaves the cards of its slots.

On the computer, open the same session by the project's name: `shpool attach <project>` or `tmux attach -t <project>` (tmux shows a dot in the name as `_`). While another program is open in that terminal, the phone's session is called `<project>-2` (or the next free number) instead, and the program is left alone; a program opened less than `CCAGE_REMOTE_SETTLE_S` ago is taken for a Claude session starting, and the message is refused; the phone card keeps its name. A session you start there with `claude` or `ccage-auto` takes the card, and closing it gives the card back. Only a session under `ccage-auto` can be closed by archiving; a plain `claude` just loses its card.

### Messages from other sessions

Only you open a project. A message that another Claude session sends to the card of a closed project (`SendMessage`) starts nothing and asks you nothing: it is kept in `handoff/` of the project's config folder, and the next session you open there is shown it, once. `ccage remote` lists how many wait. A kept message has no time limit; one that was shown stays in `handoff/shown/` for a week. An open session gets such messages as before.

When you ask a session to open another project's session, it runs:

```bash
ccage remote open my-project "<first message>" --owner "<your words that asked for it>"
```

The words are looked up in what you typed in the last day (`CCAGE_REMOTE_ASKED_WITHIN_S`), and nothing opens without them. They are whole sentences of yours, or a whole short message of four words or more. A shorter answer needs its question: `--owner '"yes", to "Shall I open a session in my-project?"'`. ccage checks that you typed them, not what they mean; `remote.log` keeps them.

The session-start hook (`CCAGE_SESSION_DOCS=1`) shows the kept messages: up to `CCAGE_KEPT_MESSAGES_SHOWN` (10) at one start, by path and with the beginning of each text, `CCAGE_KEPT_MESSAGES_CHARS` (3000) characters in all. The rest wait for the next start.

### Set-up

```bash
ccage remote install                  # systemd units and the hand-over hook
echo 'export CCAGE_REMOTE=1' >> ~/.bashrc
ccage remote login my-project         # once per project
ccage remote enable my-project
ccage remote                          # who holds each card
```

### One sign-in for all projects

Claude Code keeps a sign-in per config folder, and each one ends after a time limit (30 days when measured in December 2026) however much it is used. With many projects one ends every few days, and its card then says that the environment is gone. To use one sign-in for all of them:

```bash
mkdir -p -m 700 ~/.config/ccage/signin
ccage remote login                    # signs in once; every card that was signed out comes back
```

While that folder exists, the `claude` wrapper and `ccage remote` point every project at it (`CLAUDE_SECURESTORAGE_CONFIG_DIR`). Claude Code keeps its renewal lock there too, so sessions do not spoil each other's sign-in (four at once from four projects, sign-in due for renewal, Claude Code 2.1.358). Sessions that are open keep the sign-in they started with until they are restarted; run `ccage remote restart <project>` for waiting cards.

- To be told on your phone before it ends, set `CCAGE_REMOTE_NOTIFY` (below). You get one message `CCAGE_REMOTE_SIGNIN_NOTICE_DAYS` before the first day on which it can end, and one if it has ended.
- The variable is not documented by Anthropic. If it stops working, projects ask for a sign-in of their own again; removing the folder also goes back to one sign-in each, once open sessions and waiting cards are restarted.
- The folder counts as soon as it exists. Until the sign-in in it succeeds, every project that starts is signed out.
- Never copy a sign-in between folders that stay in use: its renewal key works once. That holds for the keys of MCP servers too: when both copies are used, the server can cancel both. A session opened before the switch that starts `claude` with another project's `CLAUDE_CONFIG_DIR` still reads the old file, so close such sessions first.
- Sign-ins of MCP servers live in the same file, so a server is signed in once for all projects that define it. `/logout` in one project signs out all of them.
- Only for one account: a project that needs another one cannot use the shared folder.

### Settings

In `~/.config/ccage/remote.env` as `KEY=value` lines; an environment variable wins over the file. Run `ccage remote restart <project>` after changing one that the listener reads.

| Setting | Default | Meaning |
|---|---|---|
| `CCAGE_REMOTE_PREFIX` | host name | Cards are named `<prefix>:<project>`. |
| `CCAGE_REMOTE_TERMINAL` | `shpool` | `shpool` or `tmux`. |
| `CCAGE_REMOTE_LAUNCH` | `ccage-auto` | What a phone message starts. Add `--dangerously-skip-permissions` only if you accept that a message from your phone then runs commands unasked. |
| `CCAGE_REMOTE_PERMISSION_MODE` | `default` | Permission mode of the listener's own session, used only when a terminal cannot be started. |
| `CCAGE_REMOTE_CAPACITY` | `32` | Sessions one listener accepts. |
| `CCAGE_REMOTE_TERM` | `xterm-256color` | `TERM` in the terminal session. |
| `CCAGE_REMOTE_RETRY_DELAY_S` | `10` | Wait before looking again at something in flight, or retrying a refused listener. |
| `CCAGE_REMOTE_CHECK_ATTEMPTS` | `6` | Looks one event gets. |
| `CCAGE_REMOTE_ASKED_WITHIN_S` | `86400` | How old your words may be with which a session opens a project (`ccage remote open`). |
| `CCAGE_REMOTE_SETTLE_S` | `30` | A card lost sooner than this after a start is replaced only after this wait. A terminal newer than this counts as a session starting. |
| `CCAGE_REMOTE_STOP_TIMEOUT_S` | `15` | A listener that has not stopped by then is killed. |
| `CCAGE_REMOTE_NOTIFY` | none | Shell command that sends its first argument to your phone, for example `'curl -fsS --max-time 30 -d "$1" https://ntfy.sh/my-topic'`. Used only for the shared sign-in. |
| `CCAGE_REMOTE_SIGNIN_NOTICE_DAYS` | `3` | How many days before the shared sign-in can end that message goes out. |
| `CCAGE_REMOTE_API_TIMEOUT_S` | `6` | Limit on one request to Claude's session service. |

### How it stays right without polling

A systemd path unit watches each project's `sessions` folder. Claude writes there when a session starts, ends, is renamed or loses its card, and each change runs one `ccage remote check <project>`, which costs nothing between events. The listener reacts to its own output. An hourly check is the safety net for a session that was killed outright.

### Limits

- An archive is recognised from a field of Claude's session service that is not documented. If it changes, archiving stops closing terminal sessions; nothing else is affected. A dropped network is never taken for an archive.
- Every decision is logged in `~/.local/state/ccage/remote/remote.log`.
- The listener's sessions run with `crossSessionInbound: accept`, so that every message from another session reaches the hook that keeps it. Claude's own default would hold one from another permission mode, show it on your phone, and drop it after five minutes.
- A message that arrives in the seconds in which a session starts is shown at that session's next `/clear`, or at the next start.

- `enable` sets `remoteControlAtStartup` in the project's settings, because a terminal session has no card without it.
- Every start of a terminal session archives the listener's card, so they collect in the app's archived list.
- A session that was killed leaves a card that says it is not connected. It is archived at the next change in the project, or by the hourly check.
- A message over 100,000 bytes stays in the phone's own session.
- The services use the `PATH` you installed from; run `ccage remote install` again when Claude or ccage moves. Without lingering (`loginctl enable-linger`) the cards go when you log out.

### Opt-out

`ccage remote disable <project>` for one project; `ccage remote uninstall` removes the units. Without `CCAGE_REMOTE=1` the `claude` wrapper does nothing new.

---

## Plan contract (`plan_contract_guard.sh`, `ccage plan-report`, `ccage review`) [shipped]

A `## Progress` checkbox line may end with ` — done when: `<command>``. The PreToolUse guard refuses to tick an item unless that command exits 0, and refuses to drop or change an item without an `owner approved: "<quote>"` line whose quote is in text the owner typed: a user turn, or a message typed while the session was working (recorded as a queued command; teammate messages, task notifications, command output, hook feedback, compaction summaries and the text ccage-auto types itself — auto-checkpoint and supervisor nudges, the post-`/clear` resume prompt, a `--say` message — and a message of another session's that starts this one do not count). Each `"..."` span on the approval line is tried. What needs approval is the ID and title (the text before the first ` — ` and before a check described in words, `done when: ...`), the write set (backticked paths) and the done-when; other text beside the write set, a check described in words, or evidence on an indented line below the item, does not. A check the item already describes in the plan as last committed may move, unchanged, into the ` — done when: ` slot without approval, and be ticked in the same edit if it passes: the command must be a backticked span right after `done when:`, or after a colon that follows it, in the item's checkbox line or the indented lines under it, before any line starting `evidence`. The guard logs each such `MOVE` with its command. A check first written since the last commit, or any other backticked text, counts as a new check. A check described in words runs to the next ` — ` part, so a write set after it is still compared. Items are keyed by first word, by title when first words collide ("Step 2", "Step 5"), and by the whole line when titles collide too. Checks run in the session's project folder when the plan is inside it, else in the plan's own git root (its nearest existing directory outside any repository), so a plan in another repository is checked there; they run in their own process group, and stop after 480 s per guard call. An Edit whose `old_string` matches only with curly quotes made straight (Claude Code's Edit applies such an edit) is judged with quotes folded on both sides, not let through. An unreadable transcript refuses the change; an internal error allows the edit. Every decision is logged, a refusal with its reasons, to `plan_contract_guard.log` in the config dir. Python 3.9+.

**Plans RESUME lists, and evidence instead of a check.** A document named under RESUME's `### Plan` is guarded whether or not it has a `## Progress` heading; then every checkbox line of the file is an item (a document with checkboxes that RESUME does not list is left alone, and the log's `SKIP` line says so). An item with no check may be ticked on one of two annotations on its lines: `DONE <date>: <evidence>`, where the evidence holds a commit the repository has (`git cat-file`), a path that exists, a decision id `DECISIONS.md` has, or a job number (after a word in `CCAGE_PLAN_JOB_WORDS`, by default job, jobs, slurm, sbatch or run) that `RESUME.md` or `HISTORY.md` mentions (`CHANGELOG*.md` still counts, the log's old name); or `SUPERSEDED by Dnnn (<date>): '<quote>'`, where the quote (at least `CCAGE_PLAN_MIN_QUOTE_CHARS` characters) is verbatim inside entry `Dnnn` of `DECISIONS.md`, the owner's recorded words. A check that fails still refuses the tick, whatever the evidence says. An annotation (also `(open <date>: <what remains>)`) is not part of an item's identity, so adding one needs no approval. The log names each accepted annotation (`TICK-EVIDENCE`).

**RESUME and the plan must agree (`resume_budget_check.sh`).** After an edit of RESUME, the lines the edit added are read for an item ID followed, on the same line, by DONE, MERGED, PUSHED, SUPERSEDED or COMPLETE (capitals; "NOT DONE" and lower case do not count). When that item is still open in a document RESUME's `### Plan` lists and carries no `(open <date>: ...)` annotation, the edit is refused once, naming the item and the two ways to settle it: tick it with `DONE <date>: <evidence>`, or annotate it `(open <date>: <what remains>; blocked on X | not started)`. An ID open in several listed documents is not judged unless the line names the document (its file name without `.md`); an ID that a document listed earlier has finished belongs to that one. IDs that are plain numbers are not matched. The line's key is recorded first, so the same text passes afterwards; observe mode (`CCAGE_RESUME_BUDGET_MODE=observe`) only notes. Every decision is logged (`resume_budget_check.log`, `plan_contract_guard.log`).

**A new ruling names the plan items that still cite what it replaced (`resume_budget_check.sh`, edits of `DECISIONS.md`).** The lines an edit added to `DECISIONS.md` are read for "supersedes Dnnn" or "amends Dnnn" (also "superseded", "amended"); for each such entry the hook notes, at most `CCAGE_PLAN_RULING_MAX_LINES` lines, the open items of the listed plans that cite the older decision and not the newer one, each with the one edit that settles it: cite the newer ruling in the item, or tick it `SUPERSEDED by Dnnn (<date>): '<the owner's words from that entry>'` (the plan guard checks the quote against the entry). Explicit citation only, never similar wording. Advisory, never a block; each (ruling, item) pair is named once; a first write also says the DECISIONS baseline.

**`ccage plan-report --stale [--no-run] [--project DIR]`: facts about plans that fell behind.** Over every document RESUME's `### Plan` lists, at most 8 lines (the last says how many more), nothing when clean, always exit 0: (1) an open item whose done-when command now passes (run where the guard runs that document's checks, only without `--no-run`, each under `CCAGE_PLAN_CHECK_TIMEOUT_S`, all together under `CCAGE_PLAN_GUARD_BUDGET_S`); (2) an open item whose done-when names a file that now exists; (3) an open item that cites a decision some `DECISIONS.md` entry supersedes or amends, without citing that entry (explicit citation only: ranking rulings by shared words flagged every item in a trial and found the right ruling first once in three); (4) a listed document with no open item; (5) a RESUME plan line that says DONE or COMPLETE over open boxes, or "not started" over ticked ones; (6) an open document unchanged for `CCAGE_PLAN_STALE_DAYS` days before the project's last commit or RESUME write (file modification times: a sync tool can move them). Session start prints it as `PLAN STALE` without running checks; `/checkpoint` runs it with them.

**Trust model:** a done-when command is shell text from the plan file, and it runs as you, outside Claude Code's permission prompts and deny rules, the moment its item is ticked. A plan that came with a cloned repo can therefore run its commands through a tick. Read the done-when lines of a plan you did not write before letting a session tick it, or set `CCAGE_NO_PLAN_GUARD=1`.

**Known limits:** a plan written through Bash (sed, python) bypasses the guard; `ccage plan-report` shows a ticked item whose check fails as REGRESSED, which catches a bypassed tick afterwards. A slash command sent with `--say`, and a kick-off prompt of your own (`CCAGE_AUTOCK_INIT_PROMPT`), carry no marker and count as the owner's words; any other `--say` message opens with `[queued <time>, sent with ccage-auto --say, not typed here]`. The committed plan a moved check is read from is the session's own writing too: a check committed through Bash and then moved passes; the `MOVE` log line names its command for that audit.

## Timings, windows and caps [shipped]

Every duration, window, cap and count the tools use is a variable with today's value as its default; with none set, behaviour is unchanged. Names follow the component's existing prefix. A value that does not parse never fails a session: it is ignored and the default used, as each group below says.

### `ccage-auto` timings, windows and caps (`CCAGE_AUTOCK_*`)

`bin/ccage-auto`. Each is read once at start. A value that is not a number is ignored and the default is used, like every other `CCAGE_AUTOCK_*` value; negative or `nan` values are not rejected, so keep them non-negative.

| Variable | Default | Controls |
|---|---|---|
| `CCAGE_AUTOCK_KEY_DELAY` | `0.25` | Seconds between typing a line into the session and pressing Enter. |
| `CCAGE_AUTOCK_CLEAR_SETTLE` | `3.0` | Seconds to wait after a typed `/clear` for the SessionStart hook and reload. |
| `CCAGE_AUTOCK_ESC_TAIL` | `0.2` | Extra seconds after Escape before the next key, so the two are not read as one Alt-key. |
| `CCAGE_AUTOCK_EXIT_GRACE` | `8.0` | Seconds to wait for a typed `/exit` to take before signalling the child. |
| `CCAGE_AUTOCK_EXIT_KILL_GRACE` | `3.0` | Seconds to wait after SIGHUP, then again after SIGKILL, for the child to exit. |
| `CCAGE_AUTOCK_DONE_CLOSE_CEILING` | `600.0` | Longest wait (s) for the turn that wrote the done marker to end and the transcript to go quiet, before the done-marker close types `/exit` anyway. |
| `CCAGE_AUTOCK_MAX_RENUDGE` | `1` | Soft re-nudges before escalating to the hard path. |
| `CCAGE_AUTOCK_HARD_MARGIN` | `20.0` | Percentage points above soft at which hard defaults when `CCAGE_AUTOCK_HARD` is unset (capped at 100). |
| `CCAGE_AUTOCK_RENUDGE_MARGIN` | `5.0` | Percentage points below hard at which the occupancy-anchored re-nudge fires. |
| `CCAGE_AUTOCK_COLLISION_MARGIN` | `10.0` | Percentage points above soft used as hard when an explicit soft and hard collide. |
| `CCAGE_AUTOCK_WEEKLY_WARN_MARGIN` | `5.0` | Remaining-% above the weekly floor at which the warn stage fires. |
| `CCAGE_AUTOCK_WEEKLY_STALE_S` | `1800.0` | Seconds after which a weekly-limit sensor reading counts as unknown. |
| `CCAGE_AUTOCK_DRAFT_QUIET_S` | `120` | Seconds without a keystroke before a turn that must not wait goes ahead over a draft, by stashing it. |
| `CCAGE_AUTOCK_STASH_KINDS` | `say,soft_nudge,keepwarm,hard_nudge,stall_nudge,weekly_floor,supervisor,clear,resume,init` | Kinds of injected turn that may go ahead over a draft (`weekly_warn` can be added; `breaker` cannot). The rest wait for the box to clear. |
| `CCAGE_AUTOCK_STASH_SETTLE_S` | `0.3` | Seconds after the stash key before the line is typed. |
| `CCAGE_AUTOCK_HOLD_ALERT_S` | `900` | Age (s) at which a hold is stuck: the status line shows it. Carried in the hold record. |
| `CCAGE_AUTOCK_HOLD_STALE_POLLS` | `3` | Polls without a refresh after which readers stop believing a hold record. |
| `CCAGE_AUTOCK_KEEPWARM_OWN_TURN_S` | `120.0` | Seconds after a keep-warm ping within which transcript growth is the ping's own turn. |
| `CCAGE_AUTOCK_INJECTION_TOLERANCE_S` | `30` | Seconds within which a typed turn is attributed to ccage-auto's own injection rather than the user. Read by `ccage-auto` and by `stop_continuation_guard.sh`, so the two cannot drift. |
| `CCAGE_AUTOCK_SUP_WAIT_MAX_S` | `86400.0` | Ceiling (s) on any declared wait the supervisor honours, whatever ttl the spec asked for. |
| `CCAGE_AUTOCK_OWN_CLEARS_PER_HOUR` | `6` | How often in an hour a checkpoint the session made by itself (no reminder from `ccage-auto`) is cleared and resumed; `0` = never. It counts when the last reply ends on the sentinel alone, nothing has followed it (a command a plugin ran, such as the `/effort` of `effort-rules`, does not count), `RESUME.md` was written within `CCAGE_STOPGUARD_CHECKPOINT_WINDOW_S` of it, and the conversation runs in this `ccage-auto`, not in another session of the same folder. |
| `CCAGE_AUTOCK_OWN_CHECKPOINT_QUIET_S` | `20.0` | Quiet (s) after that reply before the clear: a Stop hook may still refuse it. |
| `CCAGE_AUTOCK_ENTER_AGAIN_S` | `15.0` | Seconds after which a line `ccage-auto` typed, and the conversation has not received, gets its Enter again (a space first; three times at most). Not for a slash command other than `/clear`, not while a tool call has no result, nor when the prompt box may hold your own text. |
| `CCAGE_AUTOCK_SUP_PIDLESS_GRACE_S` | `5.0` | Seconds a freshly armed watcher spec may carry no pid before it stops counting as a declaration. |
| `CCAGE_AUTOCK_RESOLVE_TIMEOUT_S` | `15` | Timeout (s) of each shell probe that resolves the cage config dir. |
| `CCAGE_AUTOCK_PS_TIMEOUT_S` | `3` | Timeout (s) of the `ps` elapsed-time probe. |
| `CCAGE_AUTOCK_GIT_TIMEOUT_S` | `5` | Timeout (s) of the `git rev-parse` that excludes the control file. |
| `CCAGE_AUTOCK_TAIL_MAX_BYTES` | `524288` | Bytes read from the end of the transcript to find the latest usage. |
| `CCAGE_AUTOCK_WORK_SCAN_BYTES` | `200000` | Bytes read from the end of the transcript to see whether a tool call followed a hold. |
| `CCAGE_AUTOCK_JOB_TAIL_CHARS` | `400` | Characters of a background job's output searched for a terminal marker. Also read by `stop_continuation_guard.sh`. |
| `CCAGE_AUTOCK_CONFIRM_FALLBACK_S` | `20` | Seconds after a nudge before the sentinel alone (no fresh RESUME) confirms the checkpoint. |
| `CCAGE_AUTOCK_INTERRUPT_SETTLE` | `0.5` | Seconds to settle after the Escape that interrupts a running turn. |
| `CCAGE_AUTOCK_INPUT_CLEAR_SETTLE` | `0.3` | Seconds to settle after clearing the input line. |
| `CCAGE_AUTOCK_EXIT_POLL_S` | `0.2` | Poll gap (s) while waiting for the child to exit. |
| `CCAGE_AUTOCK_BYPASS_KEY_DELAY` | `0.3` | Seconds between the Down key and Enter on the bypass-permissions screen. |
| `CCAGE_AUTOCK_INIT_READY_POLL_S` | `0.5` | Slice (s) of each wait for the TUI ready marker before the kickoff prompt. |
| `CCAGE_AUTOCK_INIT_PAINT_SETTLE` | `1.0` | Seconds to let the first frame finish painting before the kickoff prompt. |
| `CCAGE_AUTOCK_SCAN_WINDOW_S` | `60` | Seconds from launch during which the bypass screen is looked for. |
| `CCAGE_AUTOCK_SCAN_BUF_BYTES` | `4096` | ANSI-stripped output bytes kept for matching the bypass screen and ready marker. |

### `ccage-watch` (`CCAGE_WATCH_*`)

`bin/ccage-watch`. A value that is not a non-negative number is ignored with one stderr line naming the variable, and the default is used. The `arm` / `hold` flags still win over the defaults here.

| Variable | Default | Controls |
|---|---|---|
| `CCAGE_WATCH_INTERVAL_S` | `600` | Default `--interval` of `ccage-watch arm`, seconds between condition checks. |
| `CCAGE_WATCH_TTL_S` | `86400` | Default `--ttl` of `ccage-watch arm`, seconds before an unmet watcher expires. |
| `CCAGE_WATCH_HOLD_TTL_S` | `86400` | Default `--ttl` of `ccage-watch hold`, seconds before a declared wait lapses. |
| `CCAGE_WATCH_CONDITION_TIMEOUT_S` | `120` | Seconds a condition probe may run before it is killed. |
| `CCAGE_WATCH_SETTLE_S` | `0.2` | Seconds the arming parent waits for the daemon to write its state. |
| `CCAGE_WATCH_PROC_TIMEOUT_S` | `5` | Timeout (s) of the liveness probes. |
| `CCAGE_WATCH_SELFTEST_WAIT_S` | `20` | Self-test: seconds to poll for a fired or expired watcher's report. |
| `CCAGE_WATCH_SELFTEST_POLL_S` | `0.5` | Self-test: poll gap (s) of those waits. |
| `CCAGE_WATCH_SELFTEST_REAP_TRIES` | `40` | Self-test: polls waiting for a killed watcher's pid to stop being live. |
| `CCAGE_WATCH_SELFTEST_REAP_POLL_S` | `0.25` | Self-test: poll gap (s) of that wait. |

### Plan contract guard and review (`CCAGE_PLAN_*` timings and caps)

`lib/ccage_plan.py`, read each time it is used. A value that is not a non-negative number is ignored, the default is used and one `IGNORED-setting` line goes to `plan_contract_guard.log`.

| Variable | Default | Controls |
|---|---|---|
| `CCAGE_PLAN_CHECK_TIMEOUT_S` | `270` | Seconds a plan item's done-when check may run in the guard and in `plan-report`. |
| `CCAGE_PLAN_TAIL_LINES` | `20` | Lines of a failed check's output shown in the refusal. |
| `CCAGE_PLAN_MIN_QUOTE_CHARS` | `20` | Shortest owner quotation that counts as approval of a plan edit. |
| `CCAGE_PLAN_GUARD_BUDGET_S` | `480` | Seconds one guard call may spend running checks. Already configurable; now read through the same validated reader. |
| `CCAGE_PLAN_GIT_TIMEOUT_S` | `10` | Timeout (s) of the `git show` / `git rev-parse` calls on a plan file. |
| `CCAGE_PLAN_DIFF_TIMEOUT_S` | `60` | Timeout (s) of the `git diff` gathered for `ccage review`. |
| `CCAGE_PLAN_REVIEW_TIMEOUT_S` | `900` | Seconds the `ccage review` model call may take. |
| `CCAGE_PLAN_REVIEW_SLACK_S` | `60` | Seconds the review subprocess may outlive the model call's own timeout. |
| `CCAGE_PLAN_DIFF_CAP_CHARS` | `200000` | Characters of a diff or file given to `ccage review`. |
| `CCAGE_PLAN_SECTION_CAP_CHARS` | `6000` | Characters of a plan section given to `ccage review`. |
| `CCAGE_PLAN_CLAIM_WINDOW_CHARS` | `80` | Characters after an item ID, on the same line, in which a DONE, MERGED, PUSHED, SUPERSEDED or COMPLETE counts as saying that item is finished. |
| `CCAGE_PLAN_CLAIM_MAX_ITEMS` | `3` | Items one RESUME refusal names. |
| `CCAGE_PLAN_CLAIMS_STATE_KEEP` | `2000` | Refused claims remembered (so each is refused once). |
| `CCAGE_PLAN_STALE_DAYS` | `14` | Days a plan with open items may stay unchanged while the project moved on before `plan-report --stale` calls it stale. |
| `CCAGE_PLAN_REPORT_MAX_LINES` | `8` | Lines `plan-report --stale` prints. |
| `CCAGE_PLAN_RULING_MAX_LINES` | `5` | Open items one new ruling's note names. |
| `CCAGE_PLAN_JOB_WORDS` | `job\|jobs\|slurm\|sbatch\|run` | Words after which a number of three or more digits in a `DONE` annotation counts as a job number. Add the name your cluster's jobs go by, for example `job\|slurm\|mycluster`. Letters, digits, `_` and `\|` only; anything else is ignored and logged. |

### Subagent circuit breaker (`CCB_*`)

`lib/ccb_types.py` (`CCBConfig.from_env`), alongside the thresholds in `docs/CIRCUIT-BREAKER.md`. A value that is not all digits is ignored and the default is kept.

| Variable | Default | Controls |
|---|---|---|
| `CCB_DEBOUNCE_TICKS` | `2` | Consecutive breach polls before the circuit breaker's first step. |
| `CCB_EXTEND_HINT_MIN` | `60` | Minutes the nudge tells the model to write in its `CCB-VOUCH` marker. |
| `CCB_FLOCK_RETRIES` | `3` | Tries to lock RESUME.md before a stuck-subagent alert is skipped for the tick (at least 1). |
| `CCB_FLOCK_RETRY_DELAY_MS` | `200` | Milliseconds between those tries. |
| `CCB_NOTIFY_TIMEOUT_S` | `10` | Seconds the `CCB_NOTIFY_CMD` command may run. |
| `CCB_TOKENOL_TIMEOUT_S` | `3` | Seconds the tokenol cost lookup may take. |

### Stop guard (`CCAGE_STOPGUARD_*`)

**One batch a session.** Where the plan lists its work in batches, a session keeps to the one it began with. A batch is a line `- Batch <N>, <name>: <item ids>. Result: <one sentence>. Validation: <one small job>.` in a document RESUME's `### Plan` names, or in RESUME itself; lines wrapped under it belong to it. Lines under a heading that begins with `Done` (not `Done when`) or with `Session <YYYY-MM-DD>`, sub-headings included, are a record of past work and are not read. `<N>` is a number, with letters after it or not (`17`, `18b`), or a capital letter. The first unfinished one in the file is current. It is finished when `DONE` stands before its first colon or straight after it, or when every item it names is ticked. Ids may be ranges (`A1-A3`, `D1 to D4`); text in brackets and what follows `after` or `needs` is not read as an item. Session start prints the current batch and records it for that session, and the guard then does four things:

**The order of the batches is the owner's.** Every stop, a checkpoint's too, compares the unfinished batch lines of the session's plans and RESUME with those of the last stop, kept per project for all slots in `~/.local/state/ccage/order/<project>.json` (beside the config folders). Refused (`path=ORDER`): two batches that changed places, a new one before an older open one, one that is gone, a DROPPED one, and a new plan named before one with open batches. Let through and logged (`ORDER-PASSED`): a new batch at the end, DONE, text changed inside a line, a batch moved down whose line says `waits for <job, date, person, batch>`, one that stands in another plan or RESUME of the project or is done in a HISTORY. The owner's words on the line open the rest: `owner, <date>: "<words>"`. Eight words or more must be whole sentences of one message, typed in any project since words last changed the order ("..." for what is left out); fewer must be a whole message in this project, followed by `, to "<question>?"`, and the question must stand in the reply before it. A session is asked only for files it wrote, or named to a worker; `waits for batch N` counts until that batch is finished. Lines before and after each change go to `<project>.changes.jsonl` beside it.

**An independent check at each checkpoint.** `checkpoint-init.sh check` (the checkpoint skill's last step; `lib/ccage_check.py`) gives another model what the owner typed in the project since the last check, the session's closing replies and actions, its batches and the lines of them that changed, the rulings of these days, the index of the project's memory, and the notes shown without a finished list of what was agreed. The line it prints must stand, as printed, in the closing reply or in an earlier one since the check ran that no message of yours has followed; the Stop hook refuses a reply without it once (`path=CHECK_LINE`), then lets it through. Reports with everything the model read: `~/.local/state/ccage/checks/<project>/`. On two real sessions of 22 December 2026 it named the departure the owner had found (in each of two runs); on five that kept to their plans it reported nothing. It does not see what is missing on a page, nor an order the plan itself had wrong. Settings: `CCAGE_CHECK_MODEL` (`opus`), `CCAGE_CHECK_EFFORT` (`medium`), `CCAGE_CHECK_TIMEOUT_S` (90).

- An open item of another batch waits its turn: the stop is not refused over it. An open item in no unfinished batch is named, to be given one.
- Once the plan's current batch is another one (this one is finished, or a new one was put before it), the stop asks for `/checkpoint`, so that the next batch starts in a fresh context. This holds whether you are there or not. It waits while a worker still runs, and leaves alone a session that never opened the plan.
- A batch whose open items all wait for a job or for you is closed when another batch has work, unless a job is known to end within `CCAGE_STOPGUARD_BATCH_MIN_WAIT_S`, or you are there and were just asked. `/checkpoint --final` is refused in an unattended session while later items are open and anything in the plan can be worked. An item that waits for you, for a watched job, or for such an item is not work; a batch line that names no item is. Where no batch has work, a session whose own batch only waits is not sent to `/checkpoint`: one refusal says what each item's carrier still lacks (your items named in the reply, a waiter for the job), and then it may stop.
- A batch with several open items must say in `Result:` the one thing they give together. Whether the sentence is a good one, no script can tell.

A batch line that names no item is held to the second rule, and to being finished: the guard asks the session to go on with it while other batches have work. A plan without batch lines is held to none of this. Every decision line in the log carries `batch=<this session's>/<the plan's current>` and `later=<items waiting for another batch>`, with `(waits)` after one that nobody can work now. One reader, `lib/ccage_batches.py`, serves the guard, session start and the status line.

`share/hooks/stop_continuation_guard.sh`. A value that is not a non-negative number is ignored, the default is used and one `SETTING-IGNORED` line goes to `stop_continuation_guard.log`. (`CCLAUDE_STOPGUARD_MODE` and `CCLAUDE_STOPGUARD_MAX` are older and unchanged.) The hook also reads `CCAGE_AUTOCK_INJECTION_TOLERANCE_S` and `CCAGE_AUTOCK_JOB_TAIL_CHARS` above.

**A refused `Carrier:` line says why**, in the refusal and as `refused=<code>:<what>` in the log: `nowatcher` and `nowaiter` (a job no `ccage-watch` watcher, or no background task of this session, names), `notrunning` (no such worker at work), `noitem`, `closed`, `unstated` and `uncarried` (an `after <item>` whose item is not in the plan, is ticked, is not mentioned in the text, or is itself carried by nothing), `unnamed` (yours to decide, and the reply does not name the item to you), `form` (none of the four forms; what stands in brackets, and `ends <time>`, is not judged). An item with no `Carrier:` line is simply work to do.

"Did the owner type" is one reader, `lib/ccage_typed.py`, used by this hook (is the session attended), by `ccage-auto` (did the owner answer a hold) and by `checkpoint-init.sh mark-done` (which refuses the `--final` marker while the owner typed within `CCAGE_STOPGUARD_ATTENDED_WINDOW_S`, unless they asked for it: their own `/checkpoint final`, or any message of theirs that the session quotes whole with `mark-done --owner`, and logs every decision to `checkpoint_mark_done.log` in the config directory). A `/clear` starts a new transcript, so the project's conversations before it are read too. It reads the transcript backwards, in chunks, until a row older than the window by more than `CCAGE_TYPED_REORDER_S` (rows are not appended in time order: a compaction summary is stamped up to 72 minutes early, so stopping at the first older row hid an owner who had typed 11 minutes before): there is no byte cap (the old `CCAGE_AUTOCK_TYPED_SCAN_BYTES` is retired and ignored). A user turn and a message typed while the session was working both count; a row within `CCAGE_AUTOCK_INJECTION_TOLERANCE_S` of `ccage-auto`'s own newest injection is skipped and the scan goes on to earlier rows. If the reader is missing or the transcript unreadable, the session counts as attended and one line goes to the guard log.

**How long a session waits.** When every open item is carried by a job, or comes after one that is, the session has nothing to do but wait. It waits a few hours, three by default, and then closes with `/checkpoint --final`; never while you are there.

| The soonest end of what it waits for | What happens |
|---|---|
| known, within the limit | it stays |
| known, beyond the limit | `--final` is due at that stop |
| the end of any job is not known, or a stated end has passed | it stays, and `--final` is due once it has only waited for the limit |

A job's end is an `ends <YYYY-MM-DDTHH:MM[:SS]Z>` on its `Carrier:` line, else the queue's (`CCAGE_STOPGUARD_JOB_END_CMD`). Every job of the line counts, an `ends` belongs to the job it follows, and words after a job's id outside brackets (`job 695 and the TPU run`) count as an end nobody knows. The wait begins at the first stop where only these jobs were left, or with your last message if that is later; it outlives a `/clear`, and ends when there is work again, when other jobs carry the items, or when you open the session anew. The guard keeps it in `<config>/stop_guard_state/<project>[.<slot>].waiting.json` and logs each decision (`FINAL-HELD-WAITS`, `FINAL-WAIT-OVER`). An idle session makes no stop, so `ccage-auto` reads that file and has the session stop once more when the limit has passed: the guard then reads the queues and decides. A turn of work is not counted as waiting. For one session, say how long it may wait and it runs `ccage-auto --set wait_hours=8` (`wait_hours=default` takes it back); this holds for the session's own slot, survives a `/clear` and goes at the next start. Nor is `--final` pushed while a worker runs, or while an open item names a running task on any of its `Carrier:` lines (`agent <name>`; `FINAL-HELD-AGENT-AT-WORK`).

What is still running comes from the Stop payload's `background_tasks` when Claude Code sends it, and from the job files on disk otherwise. A `subagent` task feeds the idle-subagents check, and any other running task counts as a background job that needs a watcher, except a `teammate`: the payload reports an idle teammate as running, so teammates feed neither check. Each decision line in the log ends with `kinds=`, the running tasks counted by type (`unknown` when the list was inferred from disk).

| Variable | Default | Controls |
|---|---|---|
| `CCAGE_STOPGUARD_LIVE_WINDOW_S` | `180` | Seconds a subagent transcript may be untouched and still count as alive. |
| `CCAGE_STOPGUARD_SERIAL_GATE_WINDOW_S` | `2700` | Seconds a declared serial gate stays valid. |
| `CCAGE_STOPGUARD_ATTENDED_WINDOW_S` | `900` | Seconds after the human last typed during which the session counts as attended. Also read by `lib/ccage_typed.py` for `checkpoint-init.sh mark-done`. There a value below the default counts as the default. |
| `CCAGE_STOPGUARD_FINAL_MIN_WAIT_S` | `10800` | How long a session waits for its jobs before the Stop guard pushes `/checkpoint --final`: see "How long a session waits" above. `ccage-auto --set wait_hours=8` changes it for one running session. |
| `CCAGE_STOPGUARD_BATCH_MIN_WAIT_S` | `900` | A batch that only waits is kept open while one of its jobs is known to end within this many seconds (logged as `BATCH-HELD-SHORT-WAIT`): closing it costs a checkpoint, a clear and a later session to read the result in, about 6 minutes at the median. |
| `CCAGE_STOPGUARD_JOB_END_CMD` | unset | Command (split on spaces, job ids appended) that prints `<id> <ISO-8601 UTC>` per job whose end the queues know. Unset: a `job_end_times.py` installed beside the hook is run instead (cage settings do not inherit `env`; the file reaches every cage); neither: no queue ends, so only stated ends are known. The reader gives a pending job (no end in Slurm) its expected start, else now, plus its time limit; a job with no limit has no end. |
| `CCAGE_STOPGUARD_JOB_END_TIMEOUT_S` | `60` | Time limit on that command; past it, no queue ends are used and a line is logged. |
| `CCAGE_TYPED_REORDER_S` | `7200` | Seconds a transcript row's stamp may lag rows appended before it; the typed-turn reader scans back this far past the attended window. Measured worst lag 4,293 s (2026-12-03, 300 transcripts). |
| `CCAGE_QUESTION_AWAY_S` | `1800` | Seconds a question to the owner may stand unanswered before they count as away; `0` turns it off. They are away only when they have typed in no session of this machine for as long, whatever the project or slot (`owner_away()` in `lib/ccage_typed.py`). The question is the oldest one that ended a reply since they last typed anything in the project, on any device (`open_question()` in `lib/ccage_typed.py`). A question counts by its words anywhere in the reply ("shall I", "do you want"), and whatever its words in the paragraph that closes the reply or on a line tagged `[owner]` ("Release it now? I recommend yes."); a heading, a table row, a link's title, an item tagged `[running]`, `[closed]`, `[investigating]` or `[batch N]`, and a closing question that the reply answers itself ("yes", "no" or "it did" comes next, or a plain statement after a why, how, what, where or who) put nothing to you. Past it, `ccage-auto`'s supervisor wakes the idle session once for that question, even over a `ccage-watch hold` armed before: decide it by the rulings, the plan or a reversible default, list what only the owner can decide, go on with the rest; a later answer stands over any default. A hold armed after the wake lasts its full time. A session outside `ccage-auto` has no watcher, so nothing wakes it. A Stop hook of your own can read the same functions to refuse further questions until they type. |
| `CCAGE_LEFT_AWAY_S` | `300` | Seconds of silence in every session after which "I'm going away", said in the same sitting, makes the owner away. |
| `CCAGE_AUTOCK_HOOK_SETTLE_S` | `20` | Seconds a closing reply must have stood before `ccage-auto` takes it as a saved session: a Stop hook may still refuse it. |
| `CCAGE_STOPGUARD_STALE_JOB_S` | `86400` | Age (s) past which an unmarked background-job output stops counting as live. |
| `CCAGE_STOPGUARD_MAX_SNAPSHOT` | `200` | Cap on scratchpad entries in the parked record. |
| `CCAGE_STOPGUARD_MAX_PLAN_REFS` | `5` | Plan documents followed from RESUME's `### Plan`. |
| `CCAGE_STOPGUARD_TAIL_CHARS` | `1200` | Characters of the final message searched for a phrase that names what is waited for, or a stated commitment. A question that closes the reply is found whatever its length. |
| `CCAGE_STOPGUARD_LOG_LINES` | `500` | Lines kept in the guard's decision log (at least 1). |
| `CCAGE_STOPGUARD_GIT_TIMEOUT_S` | `5` | Timeout (s) of the guard's `git` probe for CI state. |

### Session-start and RESUME hooks, `ccage doctor`

`resume_autoload.sh`, `resume_budget_check.sh`, `session_doc_chunk.sh`, `ccage-doctor.sh`. A value that is not all digits is ignored, the default is used and one `SETTING-IGNORED` line goes to the hook's own log.

| Variable | Default | Controls |
|---|---|---|
| `CCAGE_RESUME_BUDGET_BLOCKS` | `3` | `## Session` blocks RESUME may hold before the budget hook, the auto-read NOTE and `ccage doctor` flag it. One variable for all three. |
| `CCAGE_MEMORY_FLAT_INDEX_FILES` | `8` | Memory files past which an index with no `## ` headers is called flat. Read by the auto-read hook and `ccage doctor`. |
| `CCAGE_PLAN_SPREAD_MIN` | `3` | Live plan files from which the session start prints the PLAN SPREAD line. |
| `CCAGE_UNSAVED_MESSAGES` | `3` | Messages shown at session start that you wrote after the previous session last saved RESUME; `0` turns it off. |
| `CCAGE_LOGIN_WARN_DAYS` | `7` | Days before this project's Claude sign-in (or the shared one) ends from which the session start says so; `0` turns it off. Needs a Claude Code that reports `loginExpiresAt` (2.1.318). |
| `CCAGE_LOGIN_STATUS_TIMEOUT_S` | `5` | Seconds that check may take. |
| `CCAGE_AUTOLOAD_MAX_PLANS` | `5` | Plan files named in the read-first plan note the auto-read hook delivers. The count line (`PLAN COUNT`) and the status line's segment cover every listed document regardless. |
| `CCAGE_PLAN_FIND_PRUNE` | `.git .venv venv node_modules __pycache__ site-packages .tox outputs` | Folder names the on-disk plan search skips. The search runs only when git holds no live plan (a project whose plans live in an untracked `notes/`). |
| `CCAGE_PLAN_FIND_MAXDEPTH` | `8` | Directory depth of that search. |
| `CCAGE_PLAN_FIND_TIMEOUT_S` | `2` | Seconds that search may run. |
| `CCAGE_AUTOLOAD_STDIN_TIMEOUT_S` | `2` | Seconds the auto-read hook waits for its stdin JSON. |
| `CCAGE_AUTOLOAD_REAP_TIMEOUT_S` | `10` | Seconds the auto-read hook lets `ccage-watch reap` run. |
| `CCAGE_AUTOLOAD_WATCHER_START_TOLERANCE_S` | `2` | Seconds the recorded start of a live `ccage-auto` pid may differ from its real start. |
| `CCAGE_RESUME_CAP_FACTOR` | `2` | The RESUME delivery line cap is this multiple of `CCAGE_RESUME_BUDGET_LINES`. |

### Resume cost estimate and `ccage handoff`

`share/claude-isolation.sh` and `share/ccage-handoff.sh`. A value that is not all digits is ignored and the default is used; these run in your shell, so they never print.

| Variable | Default | Controls |
|---|---|---|
| `CCAGE_PEAK_MIN_CACHE_READ` | `1000` | Cache-read tokens a turn must exceed to count towards a session's peak. One variable for the resume prompt and `ccage handoff`. |
| `CCAGE_ESTIMATE_BAND_PCT` | `25` | Percent either side of the resume-cost estimate shown as the low-high range. |
| `CCAGE_PREFIX_TOKENS` | `19000` | Tokens of tools and system prompt a cold resume does not rewrite. |
| `CCAGE_HANDOFF_MAX_AGENTS` | `12` | Subagent rows in the handoff brief. |
| `CCAGE_HANDOFF_MAX_CMD_CHARS` | `140` | Characters of one command line in the brief's Commands run list. |
| `CCAGE_HANDOFF_MAX_PROMPT_CHARS` | `600` | Characters of one prompt in the brief. |
| `CCAGE_HANDOFF_PROMPT_BUDGET` | `9000` | Byte budget of the brief's whole prompts section. |
| `CCAGE_HANDOFF_MAX_TEXT_BYTES` | `8000` | Byte bound of a free-text block before any word cap. |
| `CCAGE_HANDOFF_ERROR_CHARS` | `60` | Characters of an errored subagent's last message shown in the brief. |
| `CCAGE_HANDOFF_BY_CHARS` | `28` | Width of the Files-touched By column before several names collapse to a count. |
| `CCAGE_HANDOFF_MAX_FILES` | `30` | Rows of the Files-touched table. |
| `CCAGE_HANDOFF_MAX_COMMANDS` | `40` | Lines of the Commands-run list. |
| `CCAGE_HANDOFF_LAST_TURN_WORDS` | `600` | Words of the last assistant turn in the brief. |

## Claude-side env vars we touch

| Var | Direction | When |
|---|---|---|
| `CLAUDE_CONFIG_DIR` | export | every invocation |
| `CLAUDE_CODE_ATTRIBUTION_HEADER` | export (unless opt-out) | every invocation |
| `DISABLE_AUTOUPDATER` | export (unless opt-out) | every invocation |

We deliberately do not touch `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_BETAS`, `ANTHROPIC_MODEL`, `ANTHROPIC_BASE_URL`. These are user-configured.

### Third-Party Gateways & Translation Proxies (e.g. OpenCode Go, LiteLLM)

When routing Claude Code through custom API gateways or local translation proxies (such as `ogc` for OpenCode Go or LiteLLM):

1. **Do NOT write `ANTHROPIC_BASE_URL` to `~/.claude/settings.json`:** Because `ccage` pivots `CLAUDE_CONFIG_DIR` per project, project cages will not inherit the root settings file.
2. **Use `_ccage_pre_exec_hook` in `~/.bashrc.d/claude-overrides.sh`:** Exporting variables dynamically in the pre-exec hook ensures all cages inherit the proxy without mutating individual cage configurations:

```bash
# In ~/.bashrc.d/claude-overrides.sh:
_ccage_pre_exec_hook() {
    if [ "${OPENCODE:-0}" = "1" ] || [ "${CCAGE_OPENCODE:-0}" = "1" ]; then
        export ANTHROPIC_BASE_URL="http://127.0.0.1:3456"
        export ANTHROPIC_AUTH_TOKEN="unused"
        unset ANTHROPIC_API_KEY
        export CCAGE_NO_RESUME_PROMPT=1
    fi
}
```

Since v0.17.1 the hook runs in a subshell together with `command claude`, so these exports last exactly one launch and cannot reach your interactive shell. Before that they persisted: a single opt-in run left `ANTHROPIC_BASE_URL` set for the life of the shell, silently routing every later `claude` / `ccage-auto` launch in it through the proxy — while the opt-in flag itself, being an assignment prefix on a function call, had already evaporated.

3. **Interactive launcher:** a wrapper function in your own `claude-overrides.sh` can present a model and effort selector and pass `--model <name>` / `--effort <level>` into the caged launch. ccage ships no launcher — the hook above is the whole integration point.



Other Claude env vars surveyed but intentionally *not* defaulted by ccage (users can set them in overrides or shell rc):

| Var | Why we didn't set a default |
|---|---|
| `CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS` | Saves ~1800 tokens/session, but changes behavior (loses git awareness). Should be opt-in per user. |
| `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` | User-preference on telemetry; shouldn't be silent. |
| `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`, `CLAUDE_CODE_AUTO_COMPACT_WINDOW`, `CLAUDE_CODE_MAX_OUTPUT_TOKENS`, `CLAUDE_CODE_MAX_CONTEXT_TOKENS`, `CLAUDE_CODE_DISABLE_1M_CONTEXT` | Knobs for edge cases; defaults are fine for most. |
| `CLAUDE_CODE_SKIP_PROMPT_HISTORY` | Ephemeral-session opt-in; hostile to debuggability if silent. |

---

## Compatibility notes

- **Shells**: bash ≥ 4, zsh ≥ 5.
- **OS**: Linux, macOS. Windows native is unsupported; WSL works.
- **`sha1sum` fallback order**: `sha1sum` → `shasum -a 1` → `openssl dgst -sha1`.
- **`python3`**: optional; onboarding patch degrades to "first session sees onboarding flow" without it.
- **`npx`**: only needed for `ccusage-all`.

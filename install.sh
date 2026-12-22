#!/usr/bin/env bash
# ccage installer. Idempotent. Installs the isolation wrapper into the
# current user's shell rc directory without editing the main rc file.
#
# Files installed:
#   <rcd>/claude-isolation.sh     — wrapper (config-dir pivot, bootstrapping)
#   ~/.claude/hooks/ccage_local_hooks.py — the user's own hooks and settings into a project (the wrapper runs it)
#   <rcd>/claude-ccusage.sh       — ccusage-all aggregator (independent)
#   <prefix>/share/ccage/ccage-handoff.sh — handoff brief generator library
#   <prefix>/share/ccage/ccage-doctor.sh  — doctor (backfill + worklist) library
#   <prefix>/share/ccage/ccage-enable-mcp.sh — enable-mcp/disable-mcp library
#   <prefix>/bin/ccage            — CLI dispatcher (uses the libraries)
#   <prefix>/bin/ccage-auto       — autonomous context manager (python3 pty wrapper)
#   <prefix>/share/ccage/installed — the version, written last: running ccage-auto sessions take it over
#   <prefix>/bin/ccage-watch      — session-bridging condition watcher (python3)
#   <prefix>/share/ccage/lib/ccb_types.py      — circuit-breaker types/config lib
#   <prefix>/share/ccage/lib/subagent_watch.py — circuit-breaker watcher lib
#   <prefix>/bin/ccb-report       — circuit-breaker ledger evaluation report CLI
#   ~/.claude/hooks/resume_autoload.sh      — SessionStart auto-read hook
#   ~/.claude/hooks/session_doc_chunk.sh    — SessionStart doc-part hook
#   ~/.claude/hooks/resume_budget_check.sh  — PostToolUse RESUME budget guard
#   ~/.claude/hooks/plan_contract_guard.sh  — PreToolUse plan-contract guard (+ ccage_plan.py, ccage_typed.py)
#   <share-from>/skills/checkpoint/         — /checkpoint skill (reaches cages
#                                             via the existing skills symlink)
#   ~/.claude/CLAUDE.md                     — short session-continuity anchor
#     (the last group is the Phase 7 "session docs" feature; skip with
#      --no-session-docs. Auto-wiring into cages stays opt-in at runtime via
#      CCAGE_SESSION_DOCS.)
#   <share-from>/skills/keepwarm/           — /keepwarm skill (Phase 8; skip
#                                             with --no-keepwarm; per-session,
#                                             user-invoked, inert otherwise)
#   <share-from>/skills/checkpoint-threshold/ — /checkpoint-threshold skill
#                                             (Phase 9; skip with
#                                             --no-checkpoint-threshold; retunes
#                                             ccage-auto live, inert otherwise)
#
# An example overrides file lives in the repo at share/claude-overrides.sh.example.
# Copy it to <rcd>/claude-overrides.sh if you want user-specific behavior
# (per-path config dirs, per-PWD env vars, statusline seeding, etc).
# ccage will never overwrite your overrides file.
#
# Usage:
#   ./install.sh                       # install for the current shell
#   ./install.sh --shell bash|zsh      # force a specific shell target
#   ./install.sh --no-ccusage          # skip claude-ccusage.sh
#   ./install.sh --no-cli              # skip bin/ccage + handoff/doctor library
#   ./install.sh --no-session-docs     # skip hooks + /checkpoint skill + anchor
#   ./install.sh --no-keepwarm         # skip the /keepwarm skill
#   ./install.sh --no-checkpoint-threshold # skip the /checkpoint-threshold skill
#   ./install.sh --prefix DIR          # CLI/lib prefix (default: ~/.local)
#   ./install.sh --dry-run             # print what would be done, do nothing
#
# Locations:
#   bash: ~/.bashrc.d/, sourced from ~/.bashrc
#   zsh:  ~/.zshrc.d/,  sourced from ~/.zshrc
#   CLI:  <prefix>/bin/ccage, <prefix>/share/ccage/ (default prefix: ~/.local)
#
# Dependencies: bash 3.2+ or zsh 5+ (the wrapper is written bash-3.2-safe for
# stock macOS; not checked at install time), plus jq for `ccage handoff` and
# the session-docs budget hook (checked — errors with a hint if missing).

set -euo pipefail

here() { cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd; }
REPO_ROOT="$(here)"
# shellcheck source=share/ccage-lib.sh
. "$REPO_ROOT/share/ccage-lib.sh"

shell=""
dry_run=0
install_ccusage=1
install_cli=1
install_session_docs=1
install_keepwarm=1
install_checkpoint_threshold=1
prefix="$HOME/.local"

while [ $# -gt 0 ]; do
    case "$1" in
        --shell)            shell="$2"; shift 2 ;;
        --dry-run)          dry_run=1;  shift   ;;
        --no-ccusage)       install_ccusage=0; shift ;;
        --no-cli)           install_cli=0; shift ;;
        --no-session-docs)  install_session_docs=0; shift ;;
        --no-keepwarm)      install_keepwarm=0; shift ;;
        --no-checkpoint-threshold) install_checkpoint_threshold=0; shift ;;
        --prefix)           prefix="$2"; shift 2 ;;
        -h|--help)          awk '/^#/{print; next} {exit}' "$0" | sed '1d'; exit 0 ;;
        *) printf 'unknown flag: %s\n' "$1" >&2; exit 2 ;;
    esac
done

# ---- dependency check ------------------------------------------------------
# jq backs two parts: `ccage handoff` (CLI) and the session-docs budget hook
# (resume_budget_check.sh). Require it if EITHER is being installed — otherwise
# `--no-cli` alone would skip the check yet still deploy the jq-dependent hook.
if { [ "$install_cli" = 1 ] || [ "$install_session_docs" = 1 ]; } && ! command -v jq >/dev/null 2>&1; then
    cat >&2 <<EOF
ccage: jq is required for \`ccage handoff\` and the session-docs budget hook,
       but was not found. Install it via your package manager:
         macOS:        brew install jq
         Debian/Ubuntu: sudo apt install jq
         Fedora:       sudo dnf install jq
         Arch:         sudo pacman -S jq
       Or re-run with --no-cli --no-session-docs to skip the jq-dependent parts.
EOF
    exit 1
fi

ccage_resolve_shell
source_line="for f in \"$rcd\"/*.sh; do [ -r \"\$f\" ] && . \"\$f\"; done; unset f"

# The checksum of every file this installer puts down, keyed by its path, so a later run can tell a copy that was
# changed by hand since then: it is neither what was installed nor what would be installed now. Such a copy is kept
# and named, never replaced (2026-12-17: the 0.31.0 install replaced two hooks edited in place in ~/.claude, a
# status-line change and the stop guard's corrected message, and nothing said so). A target with no record yet
# (installed before this list existed) is backed up and replaced, as before.
install_manifest="${CCAGE_INSTALL_MANIFEST:-${XDG_STATE_HOME:-$HOME/.local/state}/ccage/installed.cksum}"
edited_by_hand=""   # one "dest<TAB>src" line per copy kept; a string, not an array (bash 3.2 with set -u)

_file_cksum() { cksum < "$1" | awk '{print $1 "-" $2}'; }

_recorded_cksum() {
    [ -f "$install_manifest" ] || return 0
    awk -F'\t' -v p="$1" '$2 == p { c = $1 } END { if (c != "") print c }' "$install_manifest"
}

_record_cksum() {
    [ "${dry_run:-0}" = 1 ] && return 0
    local dest="$1" tmp
    mkdir -p "$(dirname "$install_manifest")"
    tmp="$install_manifest.tmp.$$"
    { [ -f "$install_manifest" ] && awk -F'\t' -v p="$dest" '$2 != p' "$install_manifest"
      printf '%s\t%s\n' "$(_file_cksum "$dest")" "$dest"; } > "$tmp"
    mv "$tmp" "$install_manifest"
}

# Put `src` at `dest` in one step: whoever reads `dest` at that moment (a session going on under the new version, a
# hook that is running) finds the old file or the new one, never a half-written one, and one that is being executed
# does not stop the install ("Text file busy"). A link stays a link; what it leads to is replaced.
put_whole() {
    local src="$1" target="$2" mode="$3" link
    while [ -L "$target" ] && [ -e "$target" ]; do
        link="$(readlink "$target")"
        case "$link" in /*) target="$link" ;; *) target="$(dirname "$target")/$link" ;; esac
    done
    if ! { run cp "$src" "$target.new.$$" && run chmod "$mode" "$target.new.$$" && run mv -f "$target.new.$$" "$target"; }; then
        rm -f "$target.new.$$"
        printf 'could not write %s: check that its folder is writable and the disk not full, then run install.sh again\n' "$target" >&2
        exit 1
    fi
}

install_file() {
    local src="$1" dest="$2" mode="${3:-0644}" recorded
    [ -f "$src" ] || { printf 'source file not found: %s\n' "$src" >&2; exit 1; }
    if [ -f "$dest" ] && ! cmp -s "$src" "$dest"; then
        recorded="$(_recorded_cksum "$dest")"
        if [ -n "$recorded" ] && [ "$recorded" != "$(_file_cksum "$dest")" ]; then
            printf 'KEPT %s: changed by hand since the last install\n' "$dest" >&2
            edited_by_hand="$edited_by_hand$dest	$src
"
            return 0
        fi
    fi
    # Back up an existing, different target before overwriting it — a file
    # like claude-isolation.sh is sourced by every interactive shell, so a bad
    # overwrite (syntax error, unwanted downgrade) breaks every new shell, not
    # just Claude Code. Skipped when the target doesn't exist yet (fresh
    # install) or is byte-identical to what we're about to install (no-op
    # reinstall) — otherwise every re-run would litter a fresh backup.
    if [ -f "$dest" ]; then
        if cmp -s "$src" "$dest"; then
            :
        else
            local backup
            backup="$dest.pre-update-$(date +%Y%m%d-%H%M%S)"
            run cp "$dest" "$backup"
            printf 'backed up %s -> %s\n' "$dest" "$backup"
        fi
    fi
    run mkdir -p "$(dirname "$dest")"
    put_whole "$src" "$dest" "$mode"
    _record_cksum "$dest"
    printf 'installed %s\n' "$dest"
}

install_file "$REPO_ROOT/share/claude-isolation.sh" "$rcd/claude-isolation.sh"
[ "$install_ccusage" = 1 ] && install_file "$REPO_ROOT/share/claude-ccusage.sh" "$rcd/claude-ccusage.sh"

# The rule that brings the user's own hooks and settings into a project: the wrapper above runs it at every launch.
install_file "$REPO_ROOT/lib/ccage_local_hooks.py" "${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/ccage_local_hooks.py" 0644

# What the hooks of both parts below import, first, so no hook is newer than its library: the Stop guard
# and checkpoint-init.sh mark-done read ccage_typed.py, which needs ccage_plan.py, the plan guard's logic;
# the Stop guard, session start and the status line read a plan's batches with ccage_batches.py; a checkpoint
# has the session checked by ccage_check.py, which needs all three.
if [ "$install_cli" = 1 ] || [ "$install_session_docs" = 1 ]; then
    for lib_file in ccage_plan.py ccage_typed.py ccage_batches.py ccage_check.py; do
        install_file "$REPO_ROOT/lib/$lib_file" "${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/$lib_file" 0644
    done
fi

if [ "$install_cli" = 1 ]; then
    install_file "$REPO_ROOT/share/ccage-handoff.sh"    "$prefix/share/ccage/ccage-handoff.sh"
    # Second copy of the isolation lib, beside the CLI's other libs. bin/ccage
    # sources it to reuse _ccage_config_dir_for, which is how `ccage handoff`
    # finds a project's cage from a plain shell. The <rcd> copy above is for
    # interactive shells and is not on the CLI's search path in every layout.
    install_file "$REPO_ROOT/share/claude-isolation.sh" "$prefix/share/ccage/claude-isolation.sh"
    install_file "$REPO_ROOT/share/ccage-doctor.sh"     "$prefix/share/ccage/ccage-doctor.sh"
    install_file "$REPO_ROOT/share/ccage-enable-mcp.sh" "$prefix/share/ccage/ccage-enable-mcp.sh"
    install_file "$REPO_ROOT/bin/ccage"                 "$prefix/bin/ccage"  0755

    # ccage-watch — session-bridging condition watcher. This line is load-bearing
    # beyond installing a tool: stop_continuation_guard's UNARMED_PROMISE trigger
    # probes PATH for `ccage-watch` and stays deliberately INERT while it is
    # absent, so that it can never demand a remedy the machine cannot perform.
    # Installing this is what switches that trigger on.
    install_file "$REPO_ROOT/bin/ccage-watch"           "$prefix/bin/ccage-watch" 0755

    # Circuit-breaker (subagent watchdog) lib + report tool. ccage-auto's
    # _load_ccb() finds the lib at share/ccage/lib in an installed layout;
    # absent (e.g. --no-cli) it degrades to a no-op, never affecting the core
    # auto-checkpointing loop.
    install_file "$REPO_ROOT/lib/ccb_types.py"      "$prefix/share/ccage/lib/ccb_types.py"
    install_file "$REPO_ROOT/lib/subagent_watch.py" "$prefix/share/ccage/lib/subagent_watch.py"
    install_file "$REPO_ROOT/bin/ccb-report"         "$prefix/bin/ccb-report" 0755

    # `ccage plan-report` / `ccage review`: the plan-contract helper and the review prompt.
    # bin/ccage finds them at $CCAGE_LIB/lib and $CCAGE_LIB/prompts in an installed layout.
    install_file "$REPO_ROOT/lib/ccage_plan.py"          "$prefix/share/ccage/lib/ccage_plan.py"
    # The typed-turn reader bin/ccage-auto imports (lib/ccage_typed.py; it needs ccage_plan.py beside it).
    install_file "$REPO_ROOT/lib/ccage_typed.py"         "$prefix/share/ccage/lib/ccage_typed.py"
    install_file "$REPO_ROOT/share/prompts/review.md"    "$prefix/share/ccage/prompts/review.md"

    # After its libraries, so that none of it is newer than what it imports.
    install_file "$REPO_ROOT/bin/ccage-auto"             "$prefix/bin/ccage-auto" 0755

    # `ccage remote`: phone cards. Inert until `ccage remote install` and CCAGE_REMOTE=1.
    for remote_file in ccage_remote.py ccage_remote_listener.py ccage_remote_cli.py; do
        install_file "$REPO_ROOT/lib/$remote_file" "$prefix/share/ccage/lib/$remote_file"
    done
    for remote_file in "$REPO_ROOT"/share/systemd/ccage-remote*; do
        install_file "$remote_file" "$prefix/share/ccage/systemd/$(basename "$remote_file")"
    done

    # The effort-rules plugin. Inert until CCAGE_EFFORT_RULES=1, which makes the wrapper load it.
    for plugin_file in .claude-plugin/plugin.json hooks/hooks.json hooks/register.ts types/index.d.ts skills/set/SKILL.md; do
        install_file "$REPO_ROOT/share/plugins/effort-rules/$plugin_file" "$prefix/share/ccage/plugins/effort-rules/$plugin_file"
    done

    # ccage-auto's AskUserQuestion guard goes to the fixed hooks path (like the
    # session-docs hooks) — the installed ccage-auto resolves it there, since
    # $prefix/bin/../share/hooks does not exist in an installed layout. Inert
    # unless a watched ccage-auto run registers it via a per-run --settings file.
    install_file "$REPO_ROOT/share/hooks/autonomous_ask_guard.sh" \
        "${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/autonomous_ask_guard.sh" 0755

    # Stop-continuation guard — same fixed-path treatment and the same per-run
    # registration path as the ask-guard above (ccage-auto's _hook_path resolves
    # a checkout copy first, then here). Without this line the installed
    # ccage-auto finds nothing and the guard silently never fires.
    install_file "$REPO_ROOT/share/hooks/stop_continuation_guard.sh" \
        "${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/stop_continuation_guard.sh" 0755

    # Weekly-limit floor sensor (CCAGE_AUTOCK_WEEKLY_FLOOR) — same fixed-path
    # treatment as the ask-guard above. Inert until a cage's statusLine is
    # wrapped by _ccage_seed_statusline_tee (share/claude-isolation.sh), which
    # only happens when CCAGE_AUTOCK_WEEKLY_FLOOR arms it.
    install_file "$REPO_ROOT/share/hooks/ccage-statusline-tee.sh" \
        "${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/ccage-statusline-tee.sh" 0755

    # ccage-auto (autonomous context manager) is a python3 script. The rest of
    # ccage works without python3, so warn rather than fail.
    if ! command -v python3 >/dev/null 2>&1; then
        # shellcheck disable=SC2016  # literal `ccage-auto` in the user-facing note
        printf 'note: python3 not found — `ccage-auto` needs it; the rest of ccage is unaffected.\n'
    fi

    # PATH check — warn if $prefix/bin isn't on PATH (don't fail; just hint).
    # shellcheck disable=SC2016  # the printf below contains literal '$PATH' for the user
    case ":$PATH:" in
        *":$prefix/bin:"*) ;;
        *) printf 'note: %s/bin is not on $PATH — add it so `ccage` is callable.\n' "$prefix" ;;
    esac
fi

# ---- Phase 7 session-docs: hooks, /checkpoint skill, CLAUDE.md anchor -------
# The hook scripts go to a FIXED path (~/.claude/hooks) referenced by the seeded
# settings.json; the skill goes to the master skills dir so the existing skills
# symlink carries it into every cage. All inert until a cage opts in at runtime
# via CCAGE_SESSION_DOCS — installing them is safe and reversible.
if [ "$install_session_docs" = 1 ]; then
    hooks_dir="${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}"
    install_file "$REPO_ROOT/share/hooks/resume_autoload.sh"     "$hooks_dir/resume_autoload.sh"     0755
    install_file "$REPO_ROOT/plugin/hooks/session_doc_chunk.sh" "$hooks_dir/session_doc_chunk.sh"   0755
    install_file "$REPO_ROOT/share/hooks/resume_budget_check.sh" "$hooks_dir/resume_budget_check.sh" 0755
    # Plan-contract guard (PreToolUse on Edit|Write|MultiEdit), seeded like the budget hook;
    # its logic is lib/ccage_plan.py, installed beside it (above).
    install_file "$REPO_ROOT/share/hooks/plan_contract_guard.sh" "$hooks_dir/plan_contract_guard.sh" 0755
    # resume_autoload.sh sources this at runtime (shared with the status line).
    install_file "$REPO_ROOT/share/hooks/lib/plan_docs.sh"       "$hooks_dir/lib/plan_docs.sh"       0644

    share_from="${CCAGE_SHARE_FROM:-$HOME/.claude}"
    install_file "$REPO_ROOT/plugin/skills/checkpoint/SKILL.md"           "$share_from/skills/checkpoint/SKILL.md"
    install_file "$REPO_ROOT/plugin/skills/checkpoint/checkpoint-init.sh" "$share_from/skills/checkpoint/checkpoint-init.sh" 0755

    # skill-catalog — searches every skill on disk and activates one on demand.
    # Inert in an unscoped cage (skills/ symlinked to master): it refuses --add
    # there and simply reports what is already listed. It only earns its keep
    # once a cage is scoped to a core set.
    install_file "$REPO_ROOT/share/skills/skill-catalog/SKILL.md"        "$share_from/skills/skill-catalog/SKILL.md"
    install_file "$REPO_ROOT/share/skills/skill-catalog/skill-catalog.sh" "$share_from/skills/skill-catalog/skill-catalog.sh" 0755

    # CLAUDE.md anchor — short always-on note, marker-guarded so re-runs are safe. A file
    # that carries its own "Session continuity (ccage)" section (the user replaced the
    # anchor with their own wording) is left alone too; re-appending put the removed
    # block back on every install.
    claude_md="$HOME/.claude/CLAUDE.md"
    if [ -f "$claude_md" ] && grep -qF 'ccage:session-docs:start' "$claude_md" 2>/dev/null; then
        printf 'note: %s already has the ccage session-docs anchor — not modifying\n' "$claude_md"
    elif [ -f "$claude_md" ] && grep -qE '^#+ Session continuity \(ccage\)' "$claude_md" 2>/dev/null; then
        printf 'note: %s has its own "Session continuity (ccage)" section — not adding the anchor\n' "$claude_md"
    elif [ "$dry_run" = 1 ]; then
        printf '+ append session-docs anchor to %s\n' "$claude_md"
    else
        mkdir -p "$(dirname "$claude_md")"
        cat >> "$claude_md" <<'ANCHOR'

<!-- ccage:session-docs:start -->
## Session continuity (ccage)
- `RESUME.md` / `HISTORY.md` in a repo are personal continuity files, excluded via `.git/info/exclude`. On resume, read `RESUME.md` first.
- Run `/checkpoint` before `/clear` to save state into `RESUME.md` (older detail rolls into `HISTORY.md`). With `CCAGE_SESSION_DOCS=1`, ccage auto-reads `RESUME.md` back after `/clear`. Use `/checkpoint --tidy` for memory hygiene.
- When the session's work is genuinely finished (not a mid-work save), run `/checkpoint --final` — it writes a `.ccage-session-done` marker so a running `/keepwarm` self-stops and an autonomous `ccage-auto` run stands down. Add `--tidy` (`/checkpoint --final --tidy`) to also tidy memory at end of day. A plain `/checkpoint` clears the marker again ("still working").
<!-- ccage:session-docs:end -->
ANCHOR
        printf 'appended session-docs anchor to %s\n' "$claude_md"
    fi
fi

# ---- Phase 8: /keepwarm skill ------------------------------------------------
# Per-session, user-invoked cache keep-warm. Reaches cages via the existing
# skills symlink, same as /checkpoint. Inert until invoked — no hooks, no
# settings.json seeding.
if [ "$install_keepwarm" = 1 ]; then
    share_from="${CCAGE_SHARE_FROM:-$HOME/.claude}"
    install_file "$REPO_ROOT/plugin/skills/keepwarm/SKILL.md"         "$share_from/skills/keepwarm/SKILL.md"
    install_file "$REPO_ROOT/plugin/skills/keepwarm/keepwarm-calc.sh" "$share_from/skills/keepwarm/keepwarm-calc.sh" 0755
fi

# ---- Phase 9: /checkpoint-threshold skill ------------------------------------
# Live retune of ccage-auto's soft/hard thresholds + pause, mid-session. A
# SKILL.md-only skill (it shells out to the `ccage-auto` CLI for all logic);
# reaches cages via the existing skills symlink. Inert until invoked.
if [ "$install_checkpoint_threshold" = 1 ]; then
    share_from="${CCAGE_SHARE_FROM:-$HOME/.claude}"
    install_file "$REPO_ROOT/share/skills/checkpoint-threshold/SKILL.md" "$share_from/skills/checkpoint-threshold/SKILL.md"
fi

if [ -f "$rc" ] && grep -qF 'Added by ccage installer' "$rc" 2>/dev/null; then
    printf 'note: %s already has the ccage source block — not modifying rc\n' "$rc"
elif [ "$dry_run" = 1 ]; then
    printf '+ append ccage source block to %s\n' "$rc"
else
    printf '\n# Added by ccage installer. Sources every *.sh in %s.\n%s\n' "$rcd" "$source_line" >> "$rc"
fi

[ -f "$rcd/claude-overrides.sh" ] || printf 'tip: cp %s/share/claude-overrides.sh.example %s/claude-overrides.sh\n     to customize per-path config dirs, per-PWD env, or settings seeding.\n' "$REPO_ROOT" "$rcd"
# Last of all, so that a running ccage-auto that sees it change finds every file of the version in place, and goes
# on under it (bin/ccage-auto, class Takeover). The version is there for a person; only the change is read.
if [ "$install_cli" = 1 ] && [ "$dry_run" = 0 ]; then
    sed -n 's/^## \[\([0-9][^]]*\)\].*/\1/p' "$REPO_ROOT/CHANGELOG.md" | sed -n 1p > "$prefix/share/ccage/installed"
fi
if [ -n "$edited_by_hand" ]; then
    printf '\nNOT installed: these copies were changed by hand after the last install, so replacing them would lose that change:\n' >&2
    printf '%s' "$edited_by_hand" | while IFS='	' read -r dest src; do
        printf '  %s\n    carry the change into %s (or, to drop it, delete %s), then run install.sh again\n' "$dest" "$src" "$dest" >&2
    done
    exit 1
fi
printf 'done. open a new shell (or: source %s) to activate.\n' "$rc"

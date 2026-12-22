#!/usr/bin/env bash
# Remove ccage. Leaves per-project config dirs, credentials, and any
# user-written claude-overrides.sh alone — those are user data. Also removes the
# Phase 7 session-docs assets (hooks, /checkpoint skill, CLAUDE.md anchor), the
# Phase 8 /keepwarm skill, the Phase 9 /checkpoint-threshold skill, the /skill-catalog
# skill, every installed command (ccage, ccage-auto, ccage-watch, ccb-report) and the stop guard, and
# unseeds ccage's two hook entries and any wrapped statusLine (weekly-limit
# floor tee) from every cage's settings.json (all other keys survive) so no
# cage is left executing a deleted hook script on session start. Never touches
# a repo's RESUME.md / HISTORY.md.
#
# Usage:
#   ./uninstall.sh                   # uninstall for the current shell
#   ./uninstall.sh --shell bash|zsh  # force a specific shell target
#   ./uninstall.sh --prefix DIR      # CLI prefix (default: ~/.local)
#   ./uninstall.sh --dry-run         # print what would be done

set -euo pipefail

here() { cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd; }
# shellcheck source=share/ccage-lib.sh
. "$(here)/share/ccage-lib.sh"

shell=""
dry_run=0
prefix="$HOME/.local"

while [ $# -gt 0 ]; do
    case "$1" in
        --shell)   shell="$2"; shift 2 ;;
        --dry-run) dry_run=1;  shift   ;;
        --prefix)  prefix="$2"; shift 2 ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) printf 'unknown flag: %s\n' "$1" >&2; exit 2 ;;
    esac
done

ccage_resolve_shell

for f in claude-isolation.sh claude-ccusage.sh; do
    if [ -f "$rcd/$f" ]; then
        run rm -f "$rcd/$f"
        printf 'removed %s/%s\n' "$rcd" "$f"
    fi
done

# `ccage remote`: its systemd units run the CLI, so they go first, while it still exists.
if [ -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/ccage-remote@.service" ] && [ -x "$prefix/bin/ccage" ]; then
    run "$prefix/bin/ccage" remote uninstall ||
        printf 'warning: the ccage-remote systemd units were not removed; run "systemctl --user disable --now" on them.\n' >&2
fi

# CLI dispatcher + handoff library.
for name in ccage ccage-auto ccage-watch ccb-report; do
    if [ -f "$prefix/bin/$name" ]; then
        run rm -f "$prefix/bin/$name"
        printf 'removed %s/bin/%s\n' "$prefix" "$name"
    fi
done
ask_guard="${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/autonomous_ask_guard.sh"
if [ -f "$ask_guard" ]; then
    run rm -f "$ask_guard"
    printf 'removed %s\n' "$ask_guard"
fi
for f in "$prefix/share/ccage/installed" "$prefix/share/ccage/lib/ccage_plan.py" "$prefix/share/ccage/lib/ccage_typed.py" "$prefix/share/ccage/lib/ccb_types.py" \
         "$prefix/share/ccage/lib/subagent_watch.py" "$prefix/share/ccage/prompts/review.md" \
         "$prefix"/share/ccage/lib/ccage_remote*.py "$prefix"/share/ccage/systemd/ccage-remote*; do
    if [ -f "$f" ]; then run rm -f "$f"; printf 'removed %s\n' "$f"; fi
done
# The whole folder: Claude Code writes type files of its own into a plugin it has loaded.
if [ -d "$prefix/share/ccage/plugins/effort-rules" ]; then
    run rm -rf "$prefix/share/ccage/plugins/effort-rules"
    printf 'removed %s/share/ccage/plugins/effort-rules\n' "$prefix"
fi
if [ -f "$prefix/share/ccage/ccage-handoff.sh" ]; then
    run rm -f "$prefix/share/ccage/ccage-handoff.sh"
    printf 'removed %s/share/ccage/ccage-handoff.sh\n' "$prefix"
fi
if [ -f "$prefix/share/ccage/ccage-doctor.sh" ]; then
    run rm -f "$prefix/share/ccage/ccage-doctor.sh"
    printf 'removed %s/share/ccage/ccage-doctor.sh\n' "$prefix"
fi
if [ -f "$prefix/share/ccage/ccage-enable-mcp.sh" ]; then
    run rm -f "$prefix/share/ccage/ccage-enable-mcp.sh"
    printf 'removed %s/share/ccage/ccage-enable-mcp.sh\n' "$prefix"
fi
# The CLI's copy of the isolation lib. The <rcd> copy is removed separately
# below with the rest of the interactive-shell files.
if [ -f "$prefix/share/ccage/claude-isolation.sh" ]; then
    run rm -f "$prefix/share/ccage/claude-isolation.sh"
    printf 'removed %s/share/ccage/claude-isolation.sh\n' "$prefix"
fi
# rmdir the empty lib/, prompts/ and share/ccage dirs if we left them behind, but don't force.
for d in "$prefix/share/ccage/lib" "$prefix/share/ccage/prompts" "$prefix/share/ccage/systemd" "$prefix/share/ccage/plugins"; do
    if [ -d "$d" ]; then
        if [ "$dry_run" = 1 ]; then
            printf '+ rmdir %s (if empty)\n' "$d"
        elif rmdir "$d" 2>/dev/null; then
            printf 'removed empty %s\n' "$d"
        fi
    fi
done
# The installer's checksum list of what it put down (install.sh, install_manifest).
install_manifest="${CCAGE_INSTALL_MANIFEST:-${XDG_STATE_HOME:-$HOME/.local/state}/ccage/installed.cksum}"
if [ -f "$install_manifest" ]; then
    run rm -f "$install_manifest"
    printf 'removed %s\n' "$install_manifest"
    [ "$dry_run" = 1 ] || rmdir "$(dirname "$install_manifest")" 2>/dev/null || true
fi
if [ -d "$prefix/share/ccage" ]; then
    if [ "$dry_run" = 1 ]; then
        printf '+ rmdir %s/share/ccage (if empty)\n' "$prefix"
    elif rmdir "$prefix/share/ccage" 2>/dev/null; then
        printf 'removed empty %s/share/ccage\n' "$prefix"
    fi
fi

# Unseed the session-docs hook entries and any wrapped statusLine from every
# cage's settings.json BEFORE deleting the hook scripts below — otherwise
# every session start in every cage would execute a missing script (exit 127)
# forever after, and any wrapped statusLine would exec a deleted tee. Removes
# only ccage's two hook entries (matched on script basename) and unwraps a
# statusLine.command previously wrapped by the weekly-limit floor tee; all
# other settings keys survive.
if command -v python3 >/dev/null 2>&1; then
    # shellcheck source=share/ccage-doctor.sh
    . "$(here)/share/ccage-doctor.sh"
    if [ "$dry_run" = 1 ]; then
        _ccage_doctor_main --unseed --dry-run
    else
        _ccage_doctor_main --unseed
    fi
else
    printf 'warning: python3 not found — per-cage hook entries NOT removed.\n'
    printf '         run "ccage doctor --unseed" before deleting the CLI, or remove the\n'
    printf '         resume_autoload/session_doc_chunk/resume_budget_check/plan_contract_guard entries and any wrapped statusLine\n'
    printf '         from each cage settings.json.\n'
fi

# Session-docs assets (Phase 7): hooks, /checkpoint skill, CLAUDE.md anchor.
hooks_dir="${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}"
for f in "$hooks_dir/resume_autoload.sh" "$hooks_dir/session_doc_chunk.sh" "$hooks_dir/resume_budget_check.sh" "$hooks_dir/plan_contract_guard.sh" "$hooks_dir/ccage_plan.py" "$hooks_dir/ccage_typed.py" "$hooks_dir/ccage_batches.py" "$hooks_dir/ccage_check.py" "$hooks_dir/ccage_local_hooks.py" "$hooks_dir/ccage-statusline-tee.sh" "$hooks_dir/lib/plan_docs.sh" "$hooks_dir/stop_continuation_guard.sh"; do
    if [ -f "$f" ]; then run rm -f "$f"; printf 'removed %s\n' "$f"; fi
done
# lib/ may hold other files (the status line keeps its own); remove it only when empty.
if [ -d "$hooks_dir/lib" ]; then
    if [ "$dry_run" = 1 ]; then
        printf '+ rmdir %s/lib (if empty)\n' "$hooks_dir"
    elif rmdir "$hooks_dir/lib" 2>/dev/null; then
        printf 'removed empty %s/lib\n' "$hooks_dir"
    fi
fi

share_from="${CCAGE_SHARE_FROM:-$HOME/.claude}"
for f in "$share_from/skills/checkpoint/SKILL.md" "$share_from/skills/checkpoint/checkpoint-init.sh"; do
    if [ -f "$f" ]; then run rm -f "$f"; printf 'removed %s\n' "$f"; fi
done
if [ -d "$share_from/skills/checkpoint" ]; then
    if [ "$dry_run" = 1 ]; then
        printf '+ rmdir %s/skills/checkpoint (if empty)\n' "$share_from"
    elif rmdir "$share_from/skills/checkpoint" 2>/dev/null; then
        printf 'removed empty %s/skills/checkpoint\n' "$share_from"
    fi
fi

# /keepwarm skill (Phase 8) — same removal semantics as /checkpoint.
for f in "$share_from/skills/keepwarm/SKILL.md" "$share_from/skills/keepwarm/keepwarm-calc.sh"; do
    if [ -f "$f" ]; then run rm -f "$f"; printf 'removed %s\n' "$f"; fi
done
if [ -d "$share_from/skills/keepwarm" ]; then
    if [ "$dry_run" = 1 ]; then
        printf '+ rmdir %s/skills/keepwarm (if empty)\n' "$share_from"
    elif rmdir "$share_from/skills/keepwarm" 2>/dev/null; then
        printf 'removed empty %s/skills/keepwarm\n' "$share_from"
    fi
fi

# /checkpoint-threshold skill (Phase 9) — same removal semantics. Only one file,
# so a direct check rather than a single-element `for` (which trips SC2066).
ct="$share_from/skills/checkpoint-threshold/SKILL.md"
if [ -f "$ct" ]; then run rm -f "$ct"; printf 'removed %s\n' "$ct"; fi
if [ -d "$share_from/skills/checkpoint-threshold" ]; then
    if [ "$dry_run" = 1 ]; then
        printf '+ rmdir %s/skills/checkpoint-threshold (if empty)\n' "$share_from"
    elif rmdir "$share_from/skills/checkpoint-threshold" 2>/dev/null; then
        printf 'removed empty %s/skills/checkpoint-threshold\n' "$share_from"
    fi
fi

# /skill-catalog skill — same removal semantics.
for f in "$share_from/skills/skill-catalog/SKILL.md" "$share_from/skills/skill-catalog/skill-catalog.sh"; do
    if [ -f "$f" ]; then run rm -f "$f"; printf 'removed %s\n' "$f"; fi
done
if [ -d "$share_from/skills/skill-catalog" ]; then
    if [ "$dry_run" = 1 ]; then
        printf '+ rmdir %s/skills/skill-catalog (if empty)\n' "$share_from"
    elif rmdir "$share_from/skills/skill-catalog" 2>/dev/null; then
        printf 'removed empty %s/skills/skill-catalog\n' "$share_from"
    fi
fi

# CLAUDE.md anchor — strip the marker-delimited block (mirrors the rc strip).
claude_md="$HOME/.claude/CLAUDE.md"
if [ -f "$claude_md" ] && grep -qF 'ccage:session-docs:start' "$claude_md" 2>/dev/null; then
    if [ "$dry_run" = 1 ]; then
        printf '+ strip session-docs anchor from %s\n' "$claude_md"
    else
        # Anchor the marker regexes to whole lines (^…$) so a body line that
        # merely quotes the marker text can't start/stop the skip range.
        ccage_filter_inplace "$claude_md" '
            /^<!-- ccage:session-docs:start -->$/ { skip=1 }
            skip && /^<!-- ccage:session-docs:end -->$/ { skip=0; next }
            skip { next }
            { print }
        '
        printf 'stripped session-docs anchor from %s\n' "$claude_md"
    fi
fi

[ -f "$rcd/claude-overrides.sh" ] && printf 'left %s/claude-overrides.sh in place (user data)\n' "$rcd"
# User handoff briefs and config dirs are user data — never touched.

if [ -f "$rc" ] && grep -qF 'Added by ccage installer' "$rc"; then
    if [ "$dry_run" = 1 ]; then
        printf '+ strip ccage block from %s\n' "$rc"
    else
        # Marker contract (must match install.sh):
        #   line N:    # Added by ccage installer. ...
        #   line N+1:  for f in "<rcd>"/*.sh; do ...; done; unset f
        # Remove both. Pattern-guard the source-loop deletion so a stray
        # marker line (e.g. user pasted twice, or hand-edited the loop away)
        # does NOT silently eat an unrelated following line.
        ccage_filter_inplace "$rc" '
            /^# Added by ccage installer/ { skip=1; next }
            skip && /^for f in .*; done; unset f$/ { skip=0; next }
            skip { skip=0 }
            { print }
        '
        printf 'stripped ccage block from %s\n' "$rc"
    fi
fi

printf 'done. open a new shell for the change to take effect.\n'
printf 'note: per-project config dirs under ~/.claude-* were not touched.\n'

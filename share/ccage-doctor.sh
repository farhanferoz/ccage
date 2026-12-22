# shellcheck shell=bash
# ccage doctor — one-shot cross-cage health sweep + hooks backfill.
#
# For every cage under $CCAGE_ROOT/$CCAGE_PREFIX* that carries a .owning_path:
#   1. Backfill the session-docs hooks block into its settings.json — the safe,
#      idempotent merge (preserves every existing key; only adds a missing
#      SessionStart/PostToolUse entry). This resurrects the budget hook and wires
#      the auto-read hook into cages created before Phase 7.
#   2. Scan the cage's owning repo for a bloated RESUME and the cage's memory dir
#      for "unorganized" signals, and print a prioritized worklist of the
#      judgment fixes (visit those repos and run /checkpoint there).
#
# --dry-run previews everything without writing. Public entry: _ccage_doctor_main.
#
# Zero API calls; pure shell + python3 (for the JSON merge) + grep/find.

# ---------------------------------------------------------------------------
# Hooks-block merge. KEEP IN SYNC with _ccage_seed_session_docs_hooks in
# share/claude-isolation.sh — same shape, plus an apply flag and a changed/
# unchanged signal on stdout so --dry-run can report without writing.
# ---------------------------------------------------------------------------
_ccage_doctor_seed() {
    local settings="$1" hooks_dir="$2" apply="$3" want_autoload="$4" want_budget="$5"
    local chunks="${CCAGE_DOC_CHUNKS:-12}"
    case "$chunks" in
        ''|*[!0-9]*) chunks=12 ;;
    esac
    { [ "$chunks" -ge 1 ] && [ "$chunks" -le 64 ]; } 2>/dev/null || chunks=12
    # Declared here as well as in _ccage_seed_session_docs_hooks, deliberately:
    # uninstall.sh sources THIS file alone, without claude-isolation.sh, so a
    # shared helper would be one refactor away from an undefined function in the
    # middle of an uninstall. KEEP IN SYNC with the declaration there.
    local doc_kinds="decisions resume"
    python3 -I - "$settings" "$hooks_dir" "$apply" "$want_autoload" "$want_budget" "$chunks" "$doc_kinds" <<'PY' 2>/dev/null
import json, os, sys, tempfile
settings_path, hooks_dir, apply = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
want_autoload, want_budget = sys.argv[4] == "1", sys.argv[5] == "1"
chunks = int(sys.argv[6])
DOC_KINDS = sys.argv[7].split()      # declared in the shell above, not re-typed here
SS_MATCHER = "startup|resume|clear|compact"
autoload_cmd = "bash " + os.path.join(hooks_dir, "resume_autoload.sh")
chunk_cmd    = "bash " + os.path.join(hooks_dir, "session_doc_chunk.sh")
budget_cmd   = "bash " + os.path.join(hooks_dir, "resume_budget_check.sh")
plan_cmd     = "bash " + os.path.join(hooks_dir, "plan_contract_guard.sh")
want_plan = not os.environ.get("CCAGE_NO_PLAN_GUARD")
OWNED_SS = {"resume_autoload.sh", "session_doc_chunk.sh"}
wanted_ss = []
if want_autoload:
    wanted_ss.append(autoload_cmd)
    for kind in DOC_KINDS:
        for i in range(1, chunks + 1):
            wanted_ss.append("%s %s %d %d" % (chunk_cmd, kind, i, chunks))
def sig(cmd):
    # (script basename, arguments) — path excluded so a differing CCAGE_HOOKS_DIR
    # is not mistaken for a different hook and appended beside the old one;
    # arguments INCLUDED so the N chunk registrations are N distinct hooks and
    # not one repeated basename.
    toks = (cmd or "").split()
    for i, t in enumerate(toks):
        if t.endswith(".sh"):
            return (os.path.basename(t), tuple(toks[i + 1:]))
    return ((os.path.basename(toks[-1]), ()) if toks else ("", ()))
# Preserve an existing file's mode; never clobber a present-but-unparseable
# settings.json (report it as unchanged and leave it for the user to fix).
mode = None
if os.path.exists(settings_path):
    try:
        mode = os.stat(settings_path).st_mode & 0o777
    except OSError:
        pass
    try:
        with open(settings_path) as f:
            data = json.load(f)
    except ValueError:
        print("unchanged"); sys.exit(0)
    except OSError:
        data = {}
    if not isinstance(data, dict):
        data = {}
else:
    data = {}
hooks = data.get("hooks")
if not isinstance(hooks, dict):
    hooks = {}
def entries(event):
    e = hooks.get(event)
    return e if isinstance(e, list) else []
def commands(event, only=None):
    out = []
    for e in entries(event):
        if not isinstance(e, dict):
            continue
        for h in (e.get("hooks") or []):
            if not isinstance(h, dict):
                continue
            c = h.get("command") or ""
            if only is None or sig(c)[0] in only:
                out.append(c)
    return out
changed = False
if want_autoload:
    have_cmds = commands("SessionStart", OWNED_SS)
    # Two comparisons, because they answer different questions. sig() (path
    # excluded) decides whether the SET of registrations is right, so a moved
    # hooks dir is not read as a batch of new hooks to append beside the old
    # ones. The raw command strings decide whether those registrations still
    # POINT anywhere real: without this second check, changing CCAGE_HOOKS_DIR
    # or reinstalling under a different prefix left every cage pointing at the
    # old path forever, and a hook whose script no longer exists fails silently
    # — which for these hooks means the session docs just stop arriving, with
    # nothing to notice it.
    if (sorted(sig(c) for c in have_cmds) != sorted(sig(c) for c in wanted_ss)
            or sorted(have_cmds) != sorted(wanted_ss)):
        kept = []
        for e in entries("SessionStart"):
            if not isinstance(e, dict):
                kept.append(e); continue
            hs = [h for h in (e.get("hooks") or [])
                  if not (isinstance(h, dict) and sig(h.get("command") or "")[0] in OWNED_SS)]
            if hs:
                kept.append(dict(e, hooks=hs))
        for c in wanted_ss:
            kept.append({"matcher": SS_MATCHER,
                         "hooks": [{"type": "command", "command": c}]})
        hooks["SessionStart"] = kept; changed = True
if want_budget and not any(sig(c)[0] == "resume_budget_check.sh"
                           for c in commands("PostToolUse")):
    ptu = entries("PostToolUse")
    ptu.append({"matcher": "Write|Edit",
                "hooks": [{"type": "command", "command": budget_cmd}]})
    hooks["PostToolUse"] = ptu; changed = True
if want_plan and not any(sig(c)[0] == "plan_contract_guard.sh"
                         for c in commands("PreToolUse")):
    ptu = entries("PreToolUse")
    ptu.append({"matcher": "Write|Edit|MultiEdit",
                "hooks": [{"type": "command", "command": plan_cmd}]})
    hooks["PreToolUse"] = ptu; changed = True
if changed and apply:
    data["hooks"] = hooks
    d = os.path.dirname(settings_path) or "."
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".settings.", suffix=".ccage.tmp")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(data, f, indent=2)
        if mode is not None:
            os.chmod(tmp, mode)
        os.replace(tmp, settings_path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
print("changed" if changed else "unchanged")
PY
}

# ---------------------------------------------------------------------------
# Local-hook seeding — REPORT ONLY, never writes anything. KEEP IN SYNC with
# _ccage_seed_local_hooks in share/claude-isolation.sh: same hook-derivation
# rule (one hook at a time, tilde-expanded, ccage-owned hooks skipped), so the
# counts below reflect exactly what that seeder would (or wouldn't) add.
# ---------------------------------------------------------------------------
_ccage_doctor_local_hooks_status() {
    local settings="$1" src="$2" hooks_dir="$3"
    python3 -I - "$settings" "$src" "$hooks_dir" <<'PY' 2>/dev/null
import json, os, sys
settings_path, src_path, hooks_dir = sys.argv[1:4]
OWNED = {"resume_autoload.sh", "session_doc_chunk.sh", "resume_budget_check.sh", "autonomous_ask_guard.sh", "plan_contract_guard.sh"}
def expand(c): return " ".join(os.path.expanduser(t) for t in c.split()) if c else ""
def base(c):
    # First token naming a .sh — the chunk hook carries arguments, so the last
    # token is a number. KEEP IN SYNC with script_base in _ccage_seed_local_hooks.
    toks = expand(c).split() if c else []
    for t in toks:
        if t.endswith(".sh"):
            return os.path.basename(t)
    return os.path.basename(toks[-1]) if toks else ""
def load(p):
    try:
        d = json.load(open(p))
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}
def regs(data):
    out = set()
    for event, entries in (data.get("hooks") or {}).items():
        if not isinstance(entries, list):
            continue
        for e in entries:
            for h in ((e.get("hooks") or []) if isinstance(e, dict) else []):
                cmd = (h.get("command") or "") if isinstance(h, dict) else ""
                n = base(cmd) if cmd and hooks_dir in expand(cmd) else ""
                if n and n not in OWNED:
                    out.add((event, n))
    return out
want, have = regs(load(src_path)), regs(load(settings_path))
print("%d\t%d" % (len(want & have), len(want - have)))
PY
}

# ---------------------------------------------------------------------------
# Hooks-block removal — the inverse of _ccage_doctor_seed, for uninstall.
# Removes only OUR two hook entries (matched on script basename, mirroring the
# seed dedup), preserves every other key and hook, prunes emptied lists, and
# never clobbers a present-but-unparseable settings.json. Also unwraps a
# statusLine previously wrapped by the weekly-limit floor tee — KEEP IN SYNC
# with _ccage_seed_statusline_tee in share/claude-isolation.sh (same wrap
# shape: statusLine.type=="command" and shlex.split(command) ==
# ["bash", <path with basename ccage-statusline-tee.sh>, <original>]).
# ---------------------------------------------------------------------------
_ccage_doctor_unseed() {
    local settings="$1" apply="$2"
    python3 -I - "$settings" "$apply" <<'PY' 2>/dev/null
import json, os, shlex, sys, tempfile
settings_path, apply = sys.argv[1], sys.argv[2] == "1"
targets = {"resume_autoload.sh", "session_doc_chunk.sh", "resume_budget_check.sh", "plan_contract_guard.sh"}
TEE = "ccage-statusline-tee.sh"
if not os.path.exists(settings_path):
    print("unchanged"); sys.exit(0)
try:
    mode = os.stat(settings_path).st_mode & 0o777
except OSError:
    mode = None
try:
    with open(settings_path) as f:
        data = json.load(f)
except (ValueError, OSError):
    print("unchanged"); sys.exit(0)
if not isinstance(data, dict):
    print("unchanged"); sys.exit(0)

hooks = data.get("hooks")
changed = False
if isinstance(hooks, dict):
    def script_base(cmd):
        # The chunk hook is registered WITH ARGUMENTS ("... session_doc_chunk.sh
        # decisions 3 12"), so the last token is a number, not the script. Match
        # the first token that names a .sh — same rule as sig() in the seeder.
        toks = (cmd or "").split()
        for t in toks:
            if t.endswith(".sh"):
                return os.path.basename(t)
        return os.path.basename(toks[-1]) if toks else ""
    for event in ("SessionStart", "PostToolUse", "PreToolUse"):
        entries = hooks.get(event)
        if not isinstance(entries, list):
            continue
        kept = []
        for e in entries:
            if isinstance(e, dict):
                inner = e.get("hooks") or []
                pruned = [h for h in inner
                          if not (isinstance(h, dict)
                                  and script_base(h.get("command") or "") in targets)]
                if len(pruned) != len(inner):
                    if not pruned:
                        continue          # whole entry was ours — drop it
                    e = dict(e); e["hooks"] = pruned
            kept.append(e)
        if kept != entries:
            changed = True
            if kept:
                hooks[event] = kept
            else:
                del hooks[event]
    if changed and not hooks:
        del data["hooks"]

# Unwrap a wrapped statusLine. A command shlex can't parse, or one that
# doesn't match the exact wrap shape, is left untouched.
sl = data.get("statusLine")
if isinstance(sl, dict) and sl.get("type") == "command":
    cmd = sl.get("command")
    if isinstance(cmd, str) and cmd.strip():
        try:
            parts = shlex.split(cmd)
        except ValueError:
            parts = None
        if parts is not None and len(parts) == 3 and parts[0] == "bash" \
                and os.path.basename(parts[1]) == TEE:
            sl["command"] = parts[2]
            changed = True

if changed and apply:
    d = os.path.dirname(settings_path) or "."
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".settings.", suffix=".ccage.tmp")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(data, f, indent=2)
        if mode is not None:
            os.chmod(tmp, mode)
        os.replace(tmp, settings_path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
print("changed" if changed else "unchanged")
PY
}

# A non-negative integer setting: VALUE when it is all digits, else DEFAULT. Declared here
# as well as in share/claude-isolation.sh, deliberately: this file is sourced without it
# (uninstall.sh). KEEP IN SYNC with _ccage_uint there.
_ccage_doctor_uint() {
    case "$1" in
        ''|*[!0-9]*) printf '%s\n' "$2" ;;
        *)           printf '%s\n' "$1" ;;
    esac
}

# Bloated RESUME?  lines > budget OR more than CCAGE_RESUME_BUDGET_BLOCKS (default 3) "## Session" blocks.
# KEEP IN SYNC with the health check in share/hooks/resume_autoload.sh.
_ccage_doctor_resume_bloated() {
    local f="$1" budget="$2"
    [ -f "$f" ] || return 1
    local lines blocks max_blocks
    max_blocks=$(_ccage_doctor_uint "${CCAGE_RESUME_BUDGET_BLOCKS:-}" 3)
    lines=$(wc -l < "$f" 2>/dev/null | tr -d '[:space:]'); [ -n "$lines" ] || lines=0
    blocks=$(grep -c '^## Session' "$f" 2>/dev/null); [ -n "$blocks" ] || blocks=0
    { [ "$lines" -gt "$budget" ] || [ "$blocks" -gt "$max_blocks" ]; } 2>/dev/null
}

# Messy memory dir?  dead index link OR many orphan files OR large flat index.
# KEEP IN SYNC with the health check in share/hooks/resume_autoload.sh.
_ccage_doctor_memory_messy() {
    local memdir="$1"
    local index="$memdir/MEMORY.md"
    [ -f "$index" ] || return 1
    local orphan_max="${CCAGE_MEMORY_ORPHAN_MAX:-3}"
    local flat_files
    flat_files=$(_ccage_doctor_uint "${CCAGE_MEMORY_FLAT_INDEX_FILES:-}" 8)

    local ref
    while IFS= read -r ref; do
        [ -n "$ref" ] || continue
        [ -f "$memdir/$ref" ] || return 0
    done < <(grep -oE '\]\([^)]+\.md\)' "$index" 2>/dev/null | sed -E 's/^\]\(//; s/\)$//')

    local files idx
    files=$(find "$memdir" -maxdepth 1 -type f -name '*.md' ! -name 'MEMORY.md' 2>/dev/null | wc -l | tr -d '[:space:]')
    idx=$(grep -cE '^[[:space:]]*-[[:space:]]*\[' "$index" 2>/dev/null)
    [ -n "$files" ] || files=0
    [ -n "$idx" ] || idx=0
    [ "$((files - idx))" -gt "$orphan_max" ] && return 0
    [ "$files" -gt "$flat_files" ] && ! grep -q '^## ' "$index" 2>/dev/null && return 0
    return 1
}

_ccage_doctor_help() {
    cat <<EOF
Usage: ccage doctor [--dry-run] [--unseed]

Sweep every cage under \${CCAGE_ROOT:-\$HOME}/\${CCAGE_PREFIX:-.claude-}* and:
  1. backfill the session-docs hooks block into its settings.json (safe,
     idempotent merge — preserves all existing keys);
  2. report repos with a bloated RESUME (run /checkpoint to trim) and cages
     with an unorganized memory dir (run /checkpoint --tidy).

Options:
  --dry-run   Preview seeding + the worklist without writing anything.
  --unseed    Inverse of the backfill: remove ccage's two hook entries from
              every cage's settings.json (used by uninstall.sh so no cage is
              left pointing at deleted hook scripts). Preserves all other keys.
  -h, --help  This message.

Backfill targets only directories that carry a .owning_path marker (real cages).
EOF
}

# ---- main ------------------------------------------------------------------
_ccage_doctor_main() {
    local dry_run=0 unseed=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) dry_run=1; shift ;;
            --unseed)  unseed=1;  shift ;;
            -h|--help) _ccage_doctor_help; return 0 ;;
            *) printf 'ccage doctor: unknown flag: %s\n' "$1" >&2; return 2 ;;
        esac
    done

    command -v python3 >/dev/null 2>&1 || {
        printf 'ccage doctor: python3 is required for the settings.json merge\n' >&2
        return 2
    }

    local root="${CCAGE_ROOT:-$HOME}"
    local prefix="${CCAGE_PREFIX:-.claude-}"
    local hooks_dir="${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}"
    local budget="${CCAGE_RESUME_BUDGET_LINES:-250}"

    # Honor the same sub-opt-outs the wrapper does, so `ccage doctor` never
    # backfills a hook the user disabled via CCAGE_NO_AUTOLOAD/CCAGE_NO_BUDGET_HOOK.
    local want_autoload=1 want_budget=1
    [ -n "${CCAGE_NO_AUTOLOAD:-}" ] && want_autoload=0
    [ -n "${CCAGE_NO_BUDGET_HOOK:-}" ] && want_budget=0

    local scanned=0 seeded=0
    local trim_list="" tidy_list=""
    local apply=1; [ "$dry_run" = 1 ] && apply=0

    # Report-only status for CCAGE_SEED_LOCAL_HOOKS — never seeds/writes here;
    # _ccage_seed_local_hooks (share/claude-isolation.sh) is what actually acts.
    local local_hooks_enabled="${CCAGE_SEED_LOCAL_HOOKS:-}"
    local local_hooks_src="${CCAGE_LOCAL_HOOKS_SRC:-$HOME/.claude/settings.json}"
    local lh_present=0 lh_missing=0 lh_present_n lh_missing_n

    # Report-only status for CCAGE_AUTOCK_WEEKLY_FLOOR — counts cages carrying
    # sensor state (rate-limits-state.json), written by the statusline tee
    # (share/hooks/ccage-statusline-tee.sh). Pure `[ -f ]`, no jq, fail-open.
    local weekly_state_count=0

    local d owner result rf pm proj_slug label
    for d in "$root/$prefix"*/; do
        [ -d "$d" ] || continue
        d="${d%/}"
        [ -f "$d/.owning_path" ] || continue   # only real cages
        scanned=$((scanned + 1))

        [ -f "$d/rate-limits-state.json" ] && weekly_state_count=$((weekly_state_count + 1))

        if [ -n "$local_hooks_enabled" ]; then
            IFS=$'\t' read -r lh_present_n lh_missing_n \
                < <(_ccage_doctor_local_hooks_status "$d/settings.json" "$local_hooks_src" "$hooks_dir")
            lh_present=$((lh_present + ${lh_present_n:-0}))
            lh_missing=$((lh_missing + ${lh_missing_n:-0}))
        fi

        # 1. backfill (or, with --unseed, remove) the hooks block
        if [ "$unseed" = 1 ]; then
            result=$(_ccage_doctor_unseed "$d/settings.json" "$apply")
            if [ "$result" = changed ]; then
                seeded=$((seeded + 1))
                if [ "$dry_run" = 1 ]; then
                    printf '+ would unseed hooks ← %s/settings.json\n' "$d"
                else
                    printf 'unseeded hooks ← %s/settings.json\n' "$d"
                fi
            fi
            continue   # unseed mode: no worklist scan
        fi
        result=$(_ccage_doctor_seed "$d/settings.json" "$hooks_dir" "$apply" "$want_autoload" "$want_budget")
        if [ "$result" = changed ]; then
            seeded=$((seeded + 1))
            if [ "$dry_run" = 1 ]; then
                printf '+ would seed hooks → %s/settings.json\n' "$d"
            else
                printf 'seeded hooks → %s/settings.json\n' "$d"
            fi
        fi

        owner=""
        { IFS= read -r owner < "$d/.owning_path"; } 2>/dev/null

        # 2a. bloated RESUME — slot-aware: check RESUME.md AND every
        #     RESUME.<slot>.md a slotted session may have written.
        if [ -n "$owner" ]; then
            for rf in "$owner"/RESUME*.md; do
                _ccage_doctor_resume_bloated "$rf" "$budget" \
                    && trim_list="${trim_list}  ${rf}"$'\n'
            done
        fi

        # 2b. messy memory — scan EVERY project under the cage rather than a
        #     single slug rebuilt from .owning_path (which yields projects//memory
        #     for an empty marker and silently skips extra projects in a
        #     multi-project cage). Label with the owning repo when its slug
        #     matches this project, else the full memory-dir path.
        for pm in "$d"/projects/*/memory; do
            [ -d "$pm" ] || continue
            _ccage_doctor_memory_messy "$pm" || continue
            proj_slug="${pm%/memory}"; proj_slug="${proj_slug##*/projects/}"
            if [ -n "$owner" ] && [ "$proj_slug" = "$(printf '%s' "$owner" | LC_ALL=C tr -c 'A-Za-z0-9' '-')" ]; then
                label="$owner"
            else
                label="$pm"
            fi
            tidy_list="${tidy_list}  ${label}   (cage: ${d})"$'\n'
        done
    done

    printf '\nccage doctor — scanned %d cage(s) under %s/%s*\n' "$scanned" "$root" "$prefix"
    if [ "$unseed" = 1 ]; then
        if [ "$dry_run" = 1 ]; then
            printf '%d cage(s) would have the session-docs hooks block removed.\n' "$seeded"
        else
            printf '%d cage(s) had the session-docs hooks block removed.\n' "$seeded"
        fi
        return 0
    fi
    if [ "$dry_run" = 1 ]; then
        printf '%d cage(s) would be seeded with the session-docs hooks block.\n' "$seeded"
    else
        printf '%d cage(s) seeded with the session-docs hooks block.\n' "$seeded"
    fi

    if [ -n "$local_hooks_enabled" ]; then
        printf 'Local hook seeding (CCAGE_SEED_LOCAL_HOOKS): enabled — %d registration(s) present, %d missing across scanned cages.\n' \
            "$lh_present" "$lh_missing"
    else
        printf 'Local hook seeding (CCAGE_SEED_LOCAL_HOOKS): disabled.\n'
    fi

    local weekly_floor="${CCAGE_AUTOCK_WEEKLY_FLOOR:-}"
    if [ -n "$weekly_floor" ]; then
        printf 'Weekly-limit floor (CCAGE_AUTOCK_WEEKLY_FLOOR): armed at %s%% remaining — sensor state in %d of %d scanned cage(s).\n' \
            "$weekly_floor" "$weekly_state_count" "$scanned"
    else
        printf 'Weekly-limit floor (CCAGE_AUTOCK_WEEKLY_FLOOR): disabled.\n'
    fi

    printf '\nRepos with a bloated RESUME (run /checkpoint there to trim):\n'
    if [ -n "$trim_list" ]; then printf '%s' "$trim_list"; else printf '  (none)\n'; fi

    printf '\nCages with an unorganized memory dir (run /checkpoint --tidy there):\n'
    if [ -n "$tidy_list" ]; then printf '%s' "$tidy_list"; else printf '  (none)\n'; fi
}

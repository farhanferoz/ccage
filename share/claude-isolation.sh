# shellcheck shell=bash
# ccage — Claude Code per-project isolation wrapper
#
# Gives each working directory its own CLAUDE_CONFIG_DIR so multiple parallel
# Claude Code sessions (different repos or git worktrees) stop bashing each
# other's prompt cache, credentials, and history.
#
# Works in bash and zsh. Safe to source multiple times.
#
# Opt-outs (set before invoking `claude`):
#   CCAGE_DISABLE=1              — bypass the wrapper entirely for one call
#   CCAGE_KEEP_ATTRIBUTION=1     — don't touch CLAUDE_CODE_ATTRIBUTION_HEADER
#   CCAGE_KEEP_AUTOUPDATER=1     — don't touch DISABLE_AUTOUPDATER
#   CCAGE_NO_AUTO_SIGNORE=1      — don't create a baseline .claudesignore
#   CCAGE_NO_ONBOARDING_PATCH=1  — don't pre-set the first-run flags
#
# Config:
#   CCAGE_ROOT                   — parent dir for isolated configs (default: $HOME)
#   CCAGE_PREFIX                 — dir name prefix (default: .claude-)
#   CCAGE_PLUGINS_FROM           — folder of plugin dirs to load into every cage
#                                  via --plugin-dir (opt-in; default: unset)
#   CCAGE_EFFORT_RULES=1         — load ccage's effort-rules plugin: the session sets
#                                  its own effort by the kind of work (default: unset)
#
# Extension hooks (redefine in a companion file — see Extension model below):
#   _ccage_config_dir_override PWD
#       Echo a config dir and return 0 to override ccage's default choice.
#       Return non-zero to fall through to the default.
#       After redefining, also set: _CCAGE_OVERRIDE_ACTIVE=1
#   _ccage_pre_exec_hook PWD CONFIG_DIR
#       Runs just before `command claude`. Can export env vars, append to the
#       _ccage_extra_args array to inject CLI flags, and write UI-only keys
#       into $CLAUDE_CONFIG_DIR/settings.json (never permissions, plugins, or
#       other state — those cause cross-session cache-bashing).
#       The hook runs in a subshell with `command claude`, so anything it
#       exports is scoped to THAT LAUNCH and is gone when claude exits. A hook
#       cannot (and must not try to) change the calling shell's environment:
#       an opt-in route like a proxy base URL would otherwise stay set for the
#       life of the shell and silently capture every later launch in it.
#
# Extension model:
#   Drop a companion file next to this one that redefines either hook. If you
#   use the default ~/.bashrc.d/ loader, alphabetical order means a file named
#   `claude-overrides.sh` loads after `claude-isolation.sh` and can safely
#   redefine the stubs. An example template ships as claude-overrides.sh.example.

# ---- sha1 tool — resolved once at source time ----
if command -v sha1sum >/dev/null 2>&1; then
    _CCAGE_SHA1_CMD=sha1sum
elif command -v shasum >/dev/null 2>&1; then
    _CCAGE_SHA1_CMD=shasum
else
    _CCAGE_SHA1_CMD=openssl
fi

# A non-negative integer setting: VALUE when it is all digits, else DEFAULT. Takes the
# value, not the variable's name, because this file is sourced by zsh too (no ${!name}).
# Same fallback as CCAGE_DOC_CHUNKS in _ccage_seed_session_docs_hooks: a garbage value
# must never break the shell it is sourced into. Usage: _ccage_uint "${CCAGE_X:-}" 25
_ccage_uint() {
    case "$1" in
        ''|*[!0-9]*) printf '%s\n' "$2" ;;
        *)           printf '%s\n' "$1" ;;
    esac
}

_ccage_sha1() {
    case "$_CCAGE_SHA1_CMD" in
        # fact: 8 hex characters of the path hash is the collision-suffix length documented in
        # docs/FEATURES.md (cage names must stay stable across machines).
        sha1sum) printf '%s' "$1" | sha1sum            | cut -c1-8 ;;
        shasum)  printf '%s' "$1" | shasum -a 1        | cut -c1-8 ;;
        openssl) printf '%s' "$1" | openssl dgst -sha1 | awk '{print $NF}' | cut -c1-8 ;;
    esac
}

# ---- extension hook stubs (no-ops; redefine in a companion file) ----
_ccage_config_dir_override() { return 1; }
_ccage_pre_exec_hook() { :; }
_CCAGE_OVERRIDE_ACTIVE=0

# ---- compute the config dir for a given absolute path ----
_ccage_config_dir_for() {
    local pwd_arg="$1"

    if [ "${_CCAGE_OVERRIDE_ACTIVE:-0}" = 1 ]; then
        local override
        if override="$(_ccage_config_dir_override "$pwd_arg")" && [ -n "$override" ]; then
            printf '%s\n' "$override"
            return 0
        fi
    fi

    local root="${CCAGE_ROOT:-$HOME}"
    local prefix="${CCAGE_PREFIX:-.claude-}"
    local base="${pwd_arg##*/}"

    local candidate="$root/${prefix}${base}"
    local marker="$candidate/.owning_path"

    if [ -d "$candidate" ] && [ -f "$marker" ]; then
        local owner=""
        { IFS= read -r owner < "$marker"; } 2>/dev/null
        if [ -n "$owner" ] && [ "$owner" != "$pwd_arg" ]; then
            candidate="$root/${prefix}${base}-$(_ccage_sha1 "$pwd_arg")"
        fi
    fi

    if [ -n "${CCAGE_SLOT:-}" ]; then
        case "$CCAGE_SLOT" in
            *[!A-Za-z0-9_-]*)
                printf 'ccage: CCAGE_SLOT=%s contains unsafe characters (allowed: A-Za-z0-9_-); ignoring\n' \
                    "$CCAGE_SLOT" >&2
                ;;
            *)
                candidate="${candidate}--${CCAGE_SLOT}"
                ;;
        esac
    fi

    printf '%s\n' "$candidate"
}

# ---- pre-set the first-run flags in a cage's .claude.json ----
# Each flag skips a screen that waits for Enter, which stops a session started with
# nobody at the terminal: the login flow, and the Claude in Chrome introduction
# (2026-12-18). Only a missing flag is added; a flag the user set to false stays.
# A .claude.json that does not parse is left alone: another session may be writing it.
_ccage_patch_onboarding() {
    local cj="$1"
    if [ ! -f "$cj" ]; then
        printf '%s\n' '{"hasCompletedOnboarding":true,"hasCompletedClaudeInChromeOnboarding":true}' > "$cj" 2>/dev/null
        return
    fi
    if ! grep -q '"hasCompletedOnboarding"' "$cj" 2>/dev/null ||
       ! grep -q '"hasCompletedClaudeInChromeOnboarding"' "$cj" 2>/dev/null; then
        command -v python3 >/dev/null 2>&1 || return 0
        python3 -I - "$cj" <<'PY' 2>/dev/null || true
import json, os, shutil, sys, tempfile
p = os.path.realpath(sys.argv[1])
with open(p, encoding="utf-8") as f: text = f.read()
d = json.loads(text) if text.strip() else {}
for flag in ("hasCompletedOnboarding", "hasCompletedClaudeInChromeOnboarding"):
    d.setdefault(flag, True)
fd, tmp = tempfile.mkstemp(prefix=".claude.json.", dir=os.path.dirname(p))
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f: json.dump(d, f, indent=2, ensure_ascii=False)
    shutil.copymode(p, tmp)
    os.replace(tmp, p)
except BaseException:
    os.unlink(tmp)
    raise
PY
    fi
}

# ---- optional symlink-sharing from a master config dir ----
_ccage_share_dirs() {
    local dir="$1"
    [ -n "${CCAGE_SHARE_FROM:-}" ] || return 0

    local master="$CCAGE_SHARE_FROM"
    [ "$master" = "$dir" ] && return 0   # sharing from self is a no-op

    # rules and CLAUDE.md: since Claude Code 2.1.347 the master's instructions load
    # only from the config dir, so a cage without them runs with no global rules.
    local names="${CCAGE_SHARE_DIRS:-commands agents skills rules CLAUDE.md}"

    local name
    for name in $names; do
        local target="$dir/$name"
        if [ "$name" = CLAUDE.md ]; then
            # Imported, not linked: a note saved to the cage's CLAUDE.md must not
            # land in the master's. A cage with its own CLAUDE.md keeps it.
            if [ -f "$master/CLAUDE.md" ] && [ ! -e "$target" ] && [ ! -L "$target" ]; then
                printf '@%s/CLAUDE.md\n' "$master" > "$target" || \
                    printf 'ccage: failed to write %s\n' "$target" >&2
            fi
            continue
        fi
        [ -d "$master/$name" ] || continue
        if [ -e "$target" ] || [ -L "$target" ]; then
            [ -L "$target" ] || printf 'ccage: %s already exists; skipping share of %s\n' \
                "$target" "$name" >&2
            continue
        fi
        ln -s "$master/$name" "$target" || \
            printf 'ccage: failed to create symlink %s → %s\n' "$target" "$master/$name" >&2
    done
}

# ---- one-shot claim + bootstrap for a config dir ----
_ccage_bootstrap_dir() {
    local dir="$1" pwd_arg="$2"

    if ! mkdir -p "$dir" 2>/dev/null; then
        printf 'ccage: cannot create config dir %s\n' "$dir" >&2
        return 1
    fi
    # Atomic first-claim: noclobber write so two parallel fresh launches with
    # the same basename can't both claim the dir (the -f test alone races).
    # Loser falls through; the caller's owner check handles the mismatch.
    if [ ! -f "$dir/.owning_path" ]; then
        (set -C; printf '%s\n' "$pwd_arg" > "$dir/.owning_path") 2>/dev/null || true
    fi

    [ -n "${CCAGE_NO_ONBOARDING_PATCH:-}" ] && return 0
    _ccage_patch_onboarding "$dir/.claude.json"
    _ccage_share_dirs "$dir"
}

# ---- seed session-docs hooks into a cage's settings.json (opt-in) -----------
# Phase 7. Gated by CCAGE_SESSION_DOCS. Idempotently MERGES a `hooks` block into
# the cage's settings.json (preserving statusLine, enabledPlugins, effortLevel,
# and any other keys) referencing the fixed scripts in ~/.claude/hooks/:
#   SessionStart (startup|resume|clear|compact) → resume_autoload.sh
#                                               → session_doc_chunk.sh, 2N times
#   PostToolUse  (Write|Edit)                   → resume_budget_check.sh
#   PreToolUse   (Write|Edit|MultiEdit)         → plan_contract_guard.sh (opt out: CCAGE_NO_PLAN_GUARD=1)
# Because the scripts live at a FIXED path (they don't rotate per request) this
# does NOT bash the prompt cache — a documented exception to ccage's "UI-only
# seeding" rule. Runs every launch, so it self-heals and backfills existing
# cages on their next `claude`.
#
# WHY 2N CHUNK ENTRIES, and why N is a fixed constant rather than a fit: the
# reasoning, with its measurements, lives in the header of
# plugin/hooks/session_doc_chunk.sh — the script that owns it. In short: a hook's
# output is capped at 10,000 chars, so each doc ships as N parts; N is CAPACITY,
# seeded once, and the script decides at run time how many parts the current
# file needs, so the docs may grow and shrink with no re-seeding.
#
# The SessionStart block is REBUILT, not appended to: every ccage-owned command
# is stripped and the canonical set re-added in one pass. Incremental appending
# cannot keep 2N+1 entries together once _ccage_seed_local_hooks has added the
# user's own hooks between launches.
#
# Sub-opt-outs: CCAGE_NO_AUTOLOAD=1 (skip the auto-read AND the chunk hooks),
# CCAGE_NO_BUDGET_HOOK=1 (skip the budget guard). CCAGE_HOOKS_DIR overrides the
# script dir; CCAGE_DOC_CHUNKS overrides N (default 12 → ~102,000 chars/doc).
_ccage_seed_session_docs_hooks() {
    [ -n "${CCAGE_SESSION_DOCS:-}" ] || return 0
    command -v python3 >/dev/null 2>&1 || return 0

    local dir="$1"
    local hooks_dir="${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}"

    # N parts per doc. Validated here, not in the hook: a garbage value would
    # otherwise be baked into every registration.
    local chunks="${CCAGE_DOC_CHUNKS:-12}"
    case "$chunks" in
        ''|*[!0-9]*) chunks=12 ;;
    esac
    { [ "$chunks" -ge 1 ] && [ "$chunks" -le 64 ]; } 2>/dev/null || chunks=12

    # The session docs delivered part-wise. Declared ONCE per file and the
    # cardinality derived from it: the fast-path check below needs "how many
    # docs", and a hand-typed "* 2" is a second, independent statement of that
    # fact which fails SILENTLY when a third doc is added (the check simply
    # concludes the wrong thing — no error). KEEP IN SYNC with the identical
    # declaration in the sibling file; the 5-line chunk validation stays
    # duplicated too, deliberately: uninstall.sh sources ccage-doctor.sh ALONE,
    # without claude-isolation.sh, so a shared helper would be one refactor away
    # from an undefined function in the middle of an uninstall.
    local doc_kinds="decisions resume" kind_count=0 _k
    for _k in $doc_kinds; do kind_count=$((kind_count + 1)); done

    local want_autoload=1 want_budget=1
    [ -n "${CCAGE_NO_AUTOLOAD:-}" ] && want_autoload=0
    [ -n "${CCAGE_NO_BUDGET_HOOK:-}" ] && want_budget=0
    [ "$want_autoload" = 0 ] && [ "$want_budget" = 0 ] && return 0

    # Fast path: this runs on EVERY caged launch (once opted in), so skip the
    # python fork when the wanted hooks are already present — the steady state.
    # Mirrors how _ccage_patch_onboarding greps before forking python.
    local settings="$dir/settings.json"
    if [ -f "$settings" ]; then
        local need=0
        if [ "$want_autoload" = 1 ]; then
            # Match the FULL path, not the basename. A basename match is true even
            # when every command points at a hooks dir that no longer exists, so
            # the fast path would answer "already seeded" forever and the merge
            # below — the thing that would repair the paths — would never run.
            grep -qF "$hooks_dir/resume_autoload.sh" "$settings" 2>/dev/null || need=1
            # Count PER KIND, not in aggregate. An aggregate count is satisfied by
            # the wrong mix: a settings.json that drifted to 24 "decisions" parts
            # and 0 "resume" parts (hand edit, restored backup, a merge tool)
            # still totals 24, so the fast path concluded "already seeded" on
            # every launch and the python rebuild that would repair it never ran
            # — RESUME silently never delivered again, and only `ccage doctor`
            # (which has no fast path) could fix it. REPRODUCED 2026-08-20.
            # One line per command, because the merge writes indent=2.
            for _k in $doc_kinds; do
                [ "$(grep -cF "$hooks_dir/session_doc_chunk.sh $_k " "$settings" 2>/dev/null)" = "$chunks" ] || need=1
            done
        fi
        { [ "$want_budget" = 1 ] && ! grep -q 'resume_budget_check.sh' "$settings" 2>/dev/null; } && need=1
        { [ -z "${CCAGE_NO_PLAN_GUARD:-}" ] && ! grep -q 'plan_contract_guard.sh' "$settings" 2>/dev/null; } && need=1
        [ "$need" = 0 ] && return 0
    fi

    python3 -I - "$settings" "$hooks_dir" "$want_autoload" "$want_budget" "$chunks" "$doc_kinds" <<'PY' 2>/dev/null || true
import json, os, sys, tempfile
# KEEP IN SYNC with _ccage_doctor_seed in share/ccage-doctor.sh (same merge;
# the doctor copy adds an apply flag + a changed/unchanged stdout signal).
settings_path, hooks_dir = sys.argv[1], sys.argv[2]
want_autoload, want_budget = sys.argv[3] == "1", sys.argv[4] == "1"
chunks = int(sys.argv[5])
DOC_KINDS = sys.argv[6].split()      # declared in the shell above, not re-typed here

SS_MATCHER = "startup|resume|clear|compact"
autoload_cmd = "bash " + os.path.join(hooks_dir, "resume_autoload.sh")
chunk_cmd    = "bash " + os.path.join(hooks_dir, "session_doc_chunk.sh")
budget_cmd   = "bash " + os.path.join(hooks_dir, "resume_budget_check.sh")
plan_cmd     = "bash " + os.path.join(hooks_dir, "plan_contract_guard.sh")
want_plan = not os.environ.get("CCAGE_NO_PLAN_GUARD")
# SessionStart scripts ccage owns. Anything else under SessionStart belongs to
# the user (or _ccage_seed_local_hooks) and is never touched.
OWNED_SS = {"resume_autoload.sh", "session_doc_chunk.sh"}

# The canonical SessionStart command list. Order is irrelevant to delivery —
# hooks run concurrently and land in completion order (measured; see
# session_doc_chunk.sh) — but a stable order keeps settings.json diffable.
wanted_ss = []
if want_autoload:
    wanted_ss.append(autoload_cmd)
    for kind in DOC_KINDS:
        for i in range(1, chunks + 1):
            wanted_ss.append("%s %s %d %d" % (chunk_cmd, kind, i, chunks))

def sig(cmd):
    # Identity of a registration = (script basename, its arguments). The path is
    # excluded so a differing CCAGE_HOOKS_DIR is not mistaken for a DIFFERENT
    # hook and appended beside the old one; the arguments are included because
    # `session_doc_chunk.sh decisions 3 12` and `... 4 12` are different hooks
    # that happen to share a basename — the case a basename-only key would have
    # collapsed into one, seeding a single part of a 9-part register.
    toks = (cmd or "").split()
    for i, t in enumerate(toks):
        if t.endswith(".sh"):
            return (os.path.basename(t), tuple(toks[i + 1:]))
    return ((os.path.basename(toks[-1]), ()) if toks else ("", ()))

# Preserve an existing file's mode; never clobber a present-but-unparseable
# settings.json (Claude Code rejects it too — leave it for the user to fix).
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
        sys.exit(0)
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
        # Rebuild: drop every ccage-owned command, keep everything else (an
        # entry that bundled one of ours alongside a user hook survives with
        # the user hook intact), then append the canonical set in one block.
        kept = []
        for e in entries("SessionStart"):
            if not isinstance(e, dict):
                kept.append(e)
                continue
            hs = [h for h in (e.get("hooks") or [])
                  if not (isinstance(h, dict) and sig(h.get("command") or "")[0] in OWNED_SS)]
            if hs:
                kept.append(dict(e, hooks=hs))
        for c in wanted_ss:
            kept.append({"matcher": SS_MATCHER,
                         "hooks": [{"type": "command", "command": c}]})
        hooks["SessionStart"] = kept
        changed = True

if want_budget and not any(sig(c)[0] == "resume_budget_check.sh"
                           for c in commands("PostToolUse")):
    ptu = entries("PostToolUse")
    ptu.append({"matcher": "Write|Edit",
                "hooks": [{"type": "command", "command": budget_cmd}]})
    hooks["PostToolUse"] = ptu
    changed = True

if want_plan and not any(sig(c)[0] == "plan_contract_guard.sh"
                         for c in commands("PreToolUse")):
    ptu = entries("PreToolUse")
    ptu.append({"matcher": "Write|Edit|MultiEdit",
                "hooks": [{"type": "command", "command": plan_cmd}]})
    hooks["PreToolUse"] = ptu
    changed = True

if changed:
    data["hooks"] = hooks
    d = os.path.dirname(settings_path) or "."
    os.makedirs(d, exist_ok=True)
    # mkstemp gives a unique name on the target's filesystem, so two concurrent
    # same-cage launches can't collide on a fixed temp path or race os.replace.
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
PY
}

# ---- seed the USER's own local hooks into a cage's settings.json (opt-in) ---
# Gated by CCAGE_SEED_LOCAL_HOOKS. Idempotently merges the hook registrations
# the user already has in their real ~/.claude/settings.json into this cage's
# settings.json, so a policy they maintain globally actually applies inside
# every cage.
#
# WHY THIS EXISTS. A hook script under ~/.claude/hooks is inert until some
# settings.json REGISTERS it, and every cage has its OWN settings.json. ccage
# seeds only its own session-docs hooks, so a user's local policy hooks reached
# a cage only if someone hand-edited that cage. Measured on one machine
# (2026-07-15): the user's per-turn orchestration gate was registered in 34 of
# 71 cages, 8 cages used within the last month had it nowhere, and EVERY NEW
# CAGE WAS BORN WITHOUT IT — while the policy file itself claimed it "fires on
# every turn" in "every single project". The claim was false and nothing could
# have noticed.
#
# OWNERSHIP: ccage owns cage WIRING; the policy CONTENT is the user's. So this
# copies registrations FROM the user's own settings.json and hardcodes no hook
# names, exactly as CCAGE_SHARE_DIRS shares commands/agents/skills without
# owning what is in them. ccage's own session-docs hooks are SKIPPED here --
# _ccage_seed_session_docs_hooks seeds those and has its own opt-outs
# (CCAGE_NO_AUTOLOAD / CCAGE_NO_BUDGET_HOOK), which forcing them in would
# silently override.
#
# Like the session-docs seeder this runs every launch, so it self-heals and
# backfills existing cages, and it references fixed script paths so it does not
# bash the prompt cache.
#
# KEEP IN SYNC with _ccage_doctor_local_hooks_status in share/ccage-doctor.sh —
# that is a REPORT-ONLY twin (never writes) using the same hook-derivation
# rule, so `ccage doctor` can show present/missing counts without acting.
_ccage_seed_local_hooks() {
    [ -n "${CCAGE_SEED_LOCAL_HOOKS:-}" ] || return 0
    command -v python3 >/dev/null 2>&1 || return 0

    local dir="$1"
    local hooks_dir="${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}"
    local src="${CCAGE_LOCAL_HOOKS_SRC:-$HOME/.claude/settings.json}"
    local settings="$dir/settings.json"

    [ -f "$src" ] || return 0
    # A cage IS the user's config dir when uncaged; never seed a file from itself.
    [ "$src" = "$settings" ] && return 0

    python3 -I - "$settings" "$src" "$hooks_dir" <<'PY' 2>/dev/null || true
import json, os, sys, tempfile, time

settings_path, src_path, hooks_dir = sys.argv[1], sys.argv[2], sys.argv[3]

# ccage seeds these itself, with their own opt-out flags. Copying them here
# would override a deliberate --no-session-docs.
CCAGE_OWNED = {"resume_autoload.sh", "session_doc_chunk.sh",
               "resume_budget_check.sh", "autonomous_ask_guard.sh",
               "plan_contract_guard.sh"}


def expand(cmd):
    """Expand `~` before matching or writing.

    The user's settings.json may register `bash ~/.claude/hooks/x.sh` while cages
    carry the absolute form; matching the literal absolute path silently skips
    every tilde-form hook -- including, on the machine this was written for, the
    single most important one.
    """
    return " ".join(os.path.expanduser(t) for t in cmd.split()) if cmd else ""


def script_base(cmd):
    # The chunk hook is registered WITH ARGUMENTS ("... session_doc_chunk.sh
    # decisions 3 12"), so the last token is a number, not the script — a
    # last-token rule would fail to recognise it as ccage-owned and copy it in
    # over a deliberate opt-out. Match the first token that names a .sh.
    toks = expand(cmd).split() if cmd else []
    for t in toks:
        if t.endswith(".sh"):
            return os.path.basename(t)
    return os.path.basename(toks[-1]) if toks else ""


def has_cmd(entries, name):
    # Dedup on basename, matching _ccage_seed_session_docs_hooks.
    if not isinstance(entries, list):
        return False
    for e in entries:
        if not isinstance(e, dict):
            continue
        for h in (e.get("hooks") or []):
            if isinstance(h, dict) and script_base(h.get("command") or "") == name:
                return True
    return False


def load(path, default):
    if not os.path.exists(path):
        return default
    try:
        with open(path) as f:
            data = json.load(f)
    except ValueError:
        return None          # present but unparseable: caller decides
    except OSError:
        return default
    return data if isinstance(data, dict) else default


src = load(src_path, {})
if not src:
    sys.exit(0)

data = load(settings_path, {})
if data is None:
    sys.exit(0)              # never clobber a present-but-broken settings.json

mode = None
if os.path.exists(settings_path):
    try:
        mode = os.stat(settings_path).st_mode & 0o777
    except OSError:
        pass

hooks = data.get("hooks")
if not isinstance(hooks, dict):
    hooks = {}

changed = False
for event, entries in (src.get("hooks") or {}).items():
    if not isinstance(entries, list):
        continue
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        # ONE HOOK AT A TIME, seeded as its own single-hook entry.
        #
        # This loop used to judge an entry by its FIRST hook only
        # (`name = script_base(cmds[0])`), which silently dropped every hook
        # after the first in a matcher group: the group was identified by hook
        # #1, and if hook #1 was already in the cage the whole group was
        # skipped. Measured 2026-07-15 -- registering a second guard on the
        # existing `PreToolUse: Bash` group (beside an already-seeded one) left
        # it in ZERO cages while every check reported success. That is the exact
        # defect this seeder exists to fix, one level up: a control that is real
        # in the file and absent in effect.
        #
        # Splitting also avoids re-seeding hook #1 as a duplicate when hook #2 is
        # the one that is missing, and lets a group that MIXES a ccage-owned hook
        # with a user hook seed the user's half instead of being skipped whole.
        # Two single-hook entries sharing a matcher behave identically to one
        # entry with two hooks.
        for hook in (entry.get("hooks") or []):
            if not isinstance(hook, dict):
                continue
            cmd = hook.get("command") or ""
            # Ours = registers a script under the user's hooks dir. Anything else
            # (an inline curl, a third-party integration) is not ccage's to spread.
            if not cmd or hooks_dir not in expand(cmd):
                continue
            name = script_base(cmd)
            # ccage seeds these itself, with their own opt-outs.
            if not name or name in CCAGE_OWNED:
                continue
            if has_cmd(hooks.get(event), name):
                continue
            new = json.loads(json.dumps(entry))     # copy, preserving matcher
            new["hooks"] = [json.loads(json.dumps(hook))]
            new["hooks"][0]["command"] = expand(cmd)
            arr = hooks.get(event)
            if not isinstance(arr, list):
                arr = []
            arr.append(new)
            hooks[event] = arr
            changed = True

# RETIRED hooks. A registration whose script lives in the hooks dir but is no longer
# registered ANYWHERE in the user's own settings.json was removed (or renamed) by the
# user; left in the cage it keeps firing a policy they withdrew -- or fails on a deleted
# script -- on every launch. ccage-owned hooks and anything outside the hooks dir are
# never touched. Skipped when the source registers no hook from the hooks dir at all,
# so an emptied or half-written source cannot strip every cage.
def under_hooks_dir(cmd):
    """A command word is a path inside the hooks dir (not a sibling such as hooks_backup/)."""
    root = hooks_dir.rstrip("/") + "/"
    return any(t.startswith(root) for t in expand(cmd).split())


src_names = {script_base(h.get("command") or "")
             for entries in (src.get("hooks") or {}).values() if isinstance(entries, list)
             for e in entries if isinstance(e, dict)
             for h in (e.get("hooks") or []) if isinstance(h, dict)
             if under_hooks_dir(h.get("command") or "")}
src_names.discard("")


def retired(h):
    return (isinstance(h, dict) and under_hooks_dir(h.get("command") or "")
            and script_base(h.get("command") or "") not in CCAGE_OWNED | src_names)


# Every removal (and every removal the empty-source check held back) is logged to
# <cage>/ccage-seed-hooks.log: stderr is discarded, and a hook that silently vanishes
# from a cage is otherwise unexplainable.
removed, withheld = [], []
for event in list(hooks):
    entries = hooks[event]
    if not isinstance(entries, list):
        continue
    kept = []
    for e in entries:
        if isinstance(e, dict) and isinstance(e.get("hooks"), list):
            gone = [h.get("command") for h in e["hooks"] if retired(h)]
            if gone and not src_names:
                withheld += [(event, c) for c in gone]
            elif gone:
                removed += [(event, c) for c in gone]
                changed = True
                live = [h for h in e["hooks"] if not retired(h)]
                if not live:
                    continue
                e = dict(e, hooks=live)
        kept.append(e)
    hooks[event] = kept


def seed_log(verdict, pairs, why):
    if not pairs:
        return
    try:
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        with open(os.path.join(os.path.dirname(settings_path) or ".", "ccage-seed-hooks.log"), "a") as f:
            for event, cmd in pairs:
                f.write(f"{stamp} {verdict} {event} {cmd!r}: {why}\n")
    except OSError:
        pass


seed_log("WITHHELD", withheld, f"{src_path} registers no hook from {hooks_dir}, so nothing is retired")
written = False
if changed:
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
        written = True
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
if written:
    seed_log("REMOVED", removed, f"no longer registered in {src_path}")
PY
}

# ---- wrap the cage's statusline with the rate-limit tee (opt-in) ------------
# Sensor half of the ccage-auto weekly-limit floor. Gated by
# CCAGE_AUTOCK_WEEKLY_FLOOR (the same knob that arms the watcher stage in
# bin/ccage-auto): when set, the cage's statusLine.command is rewritten to run
# through share/hooks/ccage-statusline-tee.sh, which persists the rate-limit
# state Claude Code passes to every render into
# $CLAUDE_CONFIG_DIR/rate-limits-state.json and then execs the original
# command. statusLine is a UI key ccage may touch (see "UI-only seeding
# discipline"), and the tee lives at a FIXED path so the wrap is
# cache-neutral.
#
# Runs every launch, AFTER _ccage_pre_exec_hook, so a statusLine the user's
# overrides seed into a newborn cage on this same launch is wrapped
# immediately. Self-heals: a user replacing their statusline drops the wrap and
# the next launch re-wraps the new command. With the gate OFF it UNWRAPS a
# previously wrapped command (restores the embedded original), so disabling
# the feature cleans up on the next launch. A cage with no statusLine at all
# is left alone — nothing to wrap, and inventing a status bar is not ccage's
# call. Never wraps when the tee script itself is missing.
#
# KEEP IN SYNC with the unwrap in _ccage_doctor_unseed (share/ccage-doctor.sh)
# — uninstall must restore every cage's original statusline before the tee
# script is deleted.
_ccage_seed_statusline_tee() {
    command -v python3 >/dev/null 2>&1 || return 0

    local dir="$1"
    local floor="${CCAGE_AUTOCK_WEEKLY_FLOOR:-}"
    local tee="${CCAGE_HOOKS_DIR:-$HOME/.claude/hooks}/ccage-statusline-tee.sh"
    local settings="$dir/settings.json"
    [ -f "$settings" ] || return 0

    # Fast paths (this runs on EVERY caged launch): armed + already wrapped →
    # steady state; disarmed + never wrapped → nothing to undo. Either way,
    # skip the python fork.
    if [ -n "$floor" ]; then
        [ -f "$tee" ] || return 0
        grep -q 'ccage-statusline-tee.sh' "$settings" 2>/dev/null && return 0
    else
        grep -q 'ccage-statusline-tee.sh' "$settings" 2>/dev/null || return 0
    fi

    python3 -I - "$settings" "$tee" "${floor:+wrap}" <<'PY' 2>/dev/null || true
import json, os, shlex, sys, tempfile

settings_path, tee_path = sys.argv[1], sys.argv[2]
wrap = len(sys.argv) > 3 and sys.argv[3] == "wrap"
TEE = "ccage-statusline-tee.sh"

try:
    mode = os.stat(settings_path).st_mode & 0o777
except OSError:
    mode = None
try:
    with open(settings_path) as f:
        data = json.load(f)
except (ValueError, OSError):
    sys.exit(0)          # never clobber a present-but-broken settings.json
if not isinstance(data, dict):
    sys.exit(0)

sl = data.get("statusLine")
if not isinstance(sl, dict) or sl.get("type") != "command":
    sys.exit(0)
cmd = sl.get("command")
if not isinstance(cmd, str) or not cmd.strip():
    sys.exit(0)


def wrapped_parts(c):
    """['bash', <tee-path>, <original>] if c is our wrap, else None. A command
    shlex can't parse is treated as not-ours (the TEE-substring guard below
    still prevents double-wrapping it)."""
    try:
        parts = shlex.split(c)
    except ValueError:
        return None
    if len(parts) == 3 and parts[0] == "bash" and os.path.basename(parts[1]) == TEE:
        return parts
    return None


parts = wrapped_parts(cmd)
if wrap and parts is None and TEE not in cmd:
    sl["command"] = "bash %s %s" % (shlex.quote(tee_path), shlex.quote(cmd))
elif not wrap and parts is not None:
    sl["command"] = parts[2]
else:
    sys.exit(0)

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
PY
}

# ---- baseline .claudesignore (only if the project has none) ----
_ccage_write_signore() {
    local target_dir="$1"
    [ -n "${CCAGE_NO_AUTO_SIGNORE:-}" ] && return 0
    [ -f "$target_dir/.claudesignore" ] && return 0
    [ -w "$target_dir" ] || return 0   # silent skip on read-only project
    cat > "$target_dir/.claudesignore" 2>/dev/null <<'SIGNORE'
# Auto-generated by ccage. Edit freely — ccage won't overwrite this file.
node_modules/
.venv/
venv/
__pycache__/
dist/
build/
*.tar.gz
*.zip
*.sqlite
*.db
.pytest_cache/
.mypy_cache/
.ruff_cache/
.cursor/
.windsurf/
.obsidian/
SIGNORE
}

# ============================================================================
# Resume cost interception (Phase 6b)
#
# claude -r / claude -c cost turns on whether the session's prompt cache is
# still alive. Older Claude Code builds cache-missed on EVERY resume (#51764,
# #43657, #44045). Measured 2026-10-05 on 2.1.289: an interactive -r or -c two
# minutes after the session READ the whole prior prefix from cache (Opus 5.5,
# Sonnet 5.5, Haiku 4.5). So a warm resume costs a cache read; only an expired
# cache costs the rewrite (2x input on the 1-hour tier ccage sessions use).
#
# The interceptor:
#   1. Detects -c / --continue / -r <uuid> / --resume <uuid> in args
#   2. Decides warm/cold from the last timestamp and the session's cache tier,
#      and prices the prefix as a cache read (warm) or a rewrite (cold)
#   3. Prompts the user [r]esume / [h]andoff / [c]ancel
#
# Gates: CCAGE_DISABLE=1, CCAGE_NO_RESUME_PROMPT=1, non-tty stdin, or
# estimated cost below CCAGE_RESUME_PROMPT_MIN_USD (default 0.25) all
# pass-through without prompting.
# ============================================================================

# ---- prices (dollars per million tokens) -------------------------------------
# The one place ccage gets a price; share/ccage-handoff.sh uses it too. Claude Code
# keeps the current price list in every config dir's .claude.json, so a new model
# needs no edit here. That list is internal to Claude Code and undocumented: when it
# is missing, changed or lacks the model, the table below answers.
# Kept in this file because the rc loader sources only this one.

# Args: model prompt_tokens. Echoes "input output write_5m write_1h read", or nothing.
_ccage_rates_from_claude() {
    local root="${CCAGE_ROOT:-$HOME}" model="${1%%\[*}" file row
    command -v jq >/dev/null 2>&1 || return 0
    # Newest first: a config dir's list is as old as the last session in it. Five is
    # enough to find a full one without reading every project's file.
    while IFS= read -r file; do
        row=$(jq -r --arg m "$model" --argjson p "${2:-0}" '
            .additionalModelCostsCache | objects
            | (.[$m] // .[$m | sub("-[0-9]{8}$"; "")]) | objects
            | if (.longPrompt | type) == "object" and $p > .longPrompt.abovePromptTokens
              then .longPrompt else . end
            | [.inputTokens, .outputTokens, .promptCacheWriteTokens,
               .promptCacheWrite1hTokens, .promptCacheReadTokens]
            | select(all(type == "number")) | map(tostring) | join(" ")' "$file" 2>/dev/null)
        [ -n "$row" ] && { printf '%s\n' "$row"; return 0; }
    done < <(find "$root" -maxdepth 2 -name .claude.json \
        \( -path "$root/.claude.json" -o -path "$root/.claude/*" -o -path "$root/${CCAGE_PREFIX:-.claude-}*" \) \
        -exec ls -t {} + 2>/dev/null | head -5)
}

# The fallback: input, output and the cache-read multiple of input. Cache writes are
# derived. Globs, so a suffixed id (`claude-opus-4-8[1m]`) matches its family.
# A later 5.x takes the newest price known here: falling to the older generation was
# wrong for 5.5 and again for 5.6. [!0-9]: claude-fable-5-20261101 is a dated Fable 5.
# updated: 2026-12-21
_ccage_rates_from_table() {
    local row
    case "$1" in
        claude-fable-5-[2-9]|claude-fable-5-[2-9][!0-9]*|claude-mythos-5-[2-9]|claude-mythos-5-[2-9][!0-9]*) row="8 40 0.025" ;;
        claude-fable-5-1|claude-fable-5-1[!0-9]*|claude-mythos-5-1|claude-mythos-5-1[!0-9]*) row="10 50 0.025" ;;
        claude-fable-5*|claude-mythos-5*)           row="10 50 0.1" ;;
        claude-opus-5-[5-9]*)                       row="4 20 0.05" ;;
        claude-opus-5*|claude-opus-4-[678]*)        row="5 25 0.1" ;;
        claude-sonnet-5-[5-9]*)                     row="2 10 0.05" ;;
        claude-sonnet-5*)                           row="2 10 0.1" ;;
        claude-sonnet-4-[56]*)                      row="3 15 0.1" ;;
        claude-haiku-5-[5-9]*)
            # fact: every token of a request whose prompt is over 100,000 tokens costs 5x
            if [ "${2:-0}" -gt 100000 ]; then row="0.5 2.5 0.1"; else row="0.1 0.5 0.1"; fi ;;
        claude-haiku-4-5*)                          row="1 5 0.1" ;;
        *)                                          return 1 ;;
    esac
    # facts: a 5-minute cache write bills at 1.25x the input rate, a 1-hour one at 2x
    printf '%s\n' "$row" | awk '{ printf "%g %g %g %g %g\n", $1, $2, $1 * 1.25, $1 * 2, $1 * $3 }'
}

# Args: model [prompt_tokens]. Echoes the five rates, then "known", or "guess" when the
# price is a relative's: a version later than the table's newest, or, for a model of no
# known family, the current Opus.
_ccage_rates() {
    local row source=known
    row=$(_ccage_rates_from_claude "$1" "${2:-0}")
    if [ -z "$row" ]; then
        row=$(_ccage_rates_from_table "$1" "${2:-0}") || row=""
        case "$1" in
            claude-opus-5-[7-9]*|claude-sonnet-5-[7-9]*|claude-haiku-5-[6-9]*|claude-fable-5-[3-9]*|claude-mythos-5-[3-9]*) source=guess ;;
            claude-*-5-[1-9][0-9]|claude-*-5-[1-9][0-9][!0-9]*) source=guess ;;
        esac
    fi
    [ -n "$row" ] || { row=$(_ccage_rates_from_table claude-opus-5-6); source=guess; }
    printf '%s %s\n' "$row" "$source"
}

# Args: input|output|write_5m|write_1h|read|source model [prompt_tokens]
_ccage_price() {
    local input output write_5m write_1h read_rate source
    IFS=' ' read -r input output write_5m write_1h read_rate source < <(_ccage_rates "$2" "${3:-0}")
    case "$1" in
        input)    printf '%s\n' "$input" ;;
        output)   printf '%s\n' "$output" ;;
        write_5m) printf '%s\n' "$write_5m" ;;
        write_1h) printf '%s\n' "$write_1h" ;;
        read)     printf '%s\n' "$read_rate" ;;
        source)   printf '%s\n' "$source" ;;
    esac
}

# Pure decision function — tested directly. r/R/<enter> → resume,
# h/H → handoff, anything else → cancel (safe default for unrecognized input).
_ccage_resume_decide() {
    case "$1" in
        r|R|"") echo resume ;;
        h|H)    echo handoff ;;
        *)      echo cancel ;;
    esac
}

# Detect a resume invocation that we can confidently intercept.
#
# In scope (deterministic — we know which session):
#   -c, --continue                  → most-recent session
#   -r <uuid-prefix>                → specific session
#   --resume <uuid-prefix>          → specific session
#
# Out of scope (Claude Code may show its own picker — we can't predict):
#   bare -r / bare --resume (no arg, or next arg is another flag)
_ccage_is_resume_invocation() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -c|--continue) return 0 ;;
            -r|--resume)
                # Need the next token to look like a session id (UUID prefix).
                local next="${2:-}"
                if [ -n "$next" ] && [[ "$next" =~ ^[0-9a-fA-F][0-9a-fA-F-]{4,}$ ]]; then
                    return 0
                fi
                return 1
                ;;
        esac
        shift
    done
    return 1
}

# Single-pass session summary — folds peak cache_read, last model, session id,
# and last timestamp out of one streaming jq invocation. Replaces 4-6 jq
# slurps on the interceptor hot path.
# Echoes tab-separated: peak<TAB>model<TAB>session_id<TAB>last_ts<TAB>tier, where
# tier is the cache lifetime the session last WROTE at (1h | 5m | unknown).
# Empty / missing file → "0\tunknown\t\t\tunknown".
_ccage_resume_session_summary() {
    local jsonl="$1"
    [ -f "$jsonl" ] || { printf '0\tunknown\t\t\tunknown\n'; return 0; }
    # Turns whose cache_read is at or below CCAGE_PEAK_MIN_CACHE_READ are metadata turns near
    # the session start, not the conversation; same floor as ccage-handoff.sh's peak.
    jq -Rrn --argjson minread "$(_ccage_uint "${CCAGE_PEAK_MIN_CACHE_READ:-}" 1000)" '
        reduce (inputs | fromjson? // empty) as $r (
            {peak: 0, model: "unknown", session_id: "", last_ts: "", tier: "unknown"};
            ( if .session_id == "" and ($r.sessionId // null) != null
              then .session_id = $r.sessionId else . end )
            | ( if ($r.timestamp // null) != null
                then .last_ts = $r.timestamp else . end )
            | ( if $r.type == "assistant" then
                  ( if ($r.message.model // null) != null
                      and $r.message.model != "<synthetic>"
                    then .model = $r.message.model else . end )
                  | ( ($r.message.usage.cache_read_input_tokens // 0) as $cur
                      | if $cur > $minread and $cur > .peak
                        then .peak = $cur else . end )
                  | ( ($r.message.usage.cache_creation // {}) as $cc
                      | if ($cc.ephemeral_1h_input_tokens // 0) > 0 then .tier = "1h"
                        elif ($cc.ephemeral_5m_input_tokens // 0) > 0 then .tier = "5m"
                        else . end )
                else . end )
        )
        | "\(.peak)\t\(.model)\t\(.session_id)\t\(.last_ts)\t\(.tier)"
    ' "$jsonl" 2>/dev/null || printf '0\tunknown\t\t\tunknown\n'
}

# Pure shell + awk: given (peak_cache_read, model[, warm|cold]), compute the
# cost range. Echoes "<lo>\t<hi>\t<tokens>" with the ±25% band.
#   cold (default): the cache has expired, so the prefix is REWRITTEN at the
#                   1-hour write rate (minus the ~19K tools+system prefix).
#   warm:           the cache is still alive, so the prefix is READ from it —
#                   measured 2026-10-05 (see _ccage_resume_cache_state).
_ccage_resume_compute_cost() {
    local peak="$1" model="$2" state="${3:-cold}"
    # The band around the estimate (percent either side; default 25) and the tokens
    # of tools + system prompt that a cold resume does not rewrite (default 19000).
    local band prefix
    band=$(_ccage_uint "${CCAGE_ESTIMATE_BAND_PCT:-}" 25)
    prefix=$(_ccage_uint "${CCAGE_PREFIX_TOKENS:-}" 19000)
    if [ "$state" = warm ]; then
        [ "$peak" -gt 0 ] 2>/dev/null || { printf '0.00\t0.00\t0\n'; return 0; }
        awk -v r="$peak" -v p="$(_ccage_price read "$model" "$peak")" -v b="$band" 'BEGIN {
            mid = r / 1000000 * p
            lo = 1 - b / 100; if (lo < 0) lo = 0
            printf "%.2f\t%.2f\t%d\n", mid * lo, mid * (1 + b / 100), r
        }'
        return 0
    fi
    local rewrite=$((peak - prefix))     # subtract the tools+system prefix (~19K by default)
    [ "$rewrite" -lt 0 ] && rewrite=0
    if [ "$rewrite" -eq 0 ]; then
        printf '0.00\t0.00\t0\n'
        return 0
    fi
    local rate
    rate=$(_ccage_price write_1h "$model" "$peak")
    awk -v r="$rewrite" -v p="$rate" -v b="$band" 'BEGIN {
        mid = r / 1000000 * p
        lo = 1 - b / 100; if (lo < 0) lo = 0
        printf "%.2f\t%.2f\t%d\n", mid * lo, mid * (1 + b / 100), r
    }'
}

# Back-compat shim — preserves the public TSV signature
# (lo<TAB>hi<TAB>model<TAB>rewrite) for tests and any external callers.
# Internally now one jq pass via _ccage_resume_session_summary.
_ccage_resume_estimate_cost_usd() {
    local jsonl="$1"
    [ -f "$jsonl" ] || { printf '0.00\t0.00\tunknown\t0\n'; return 0; }
    local peak model last_ts tier
    IFS=$'\t' read -r peak model _ last_ts tier < <(_ccage_resume_session_summary "$jsonl")
    : "${peak:=0}"; : "${model:=unknown}"
    local lo hi rewrite
    IFS=$'\t' read -r lo hi rewrite < <(_ccage_resume_compute_cost "$peak" "$model" \
        "$(_ccage_resume_cache_state "$last_ts" "${tier:-unknown}")")
    printf '%s\t%s\t%s\t%s\n' "$lo" "$hi" "$model" "$rewrite"
}

# Should we prompt? Returns 0 if yes, non-zero if cost is below the threshold
# (or the JSONL has no signal). Threshold is dollar-denominated:
# CCAGE_RESUME_PROMPT_MIN_USD (default 0.25).
_ccage_resume_should_prompt() {
    local jsonl="$1"
    local threshold="${CCAGE_RESUME_PROMPT_MIN_USD:-0.25}"
    local lo hi
    IFS=$'\t' read -r lo hi _ _ < <(_ccage_resume_estimate_cost_usd "$jsonl")
    # Use the upper bound for the threshold comparison — be loud rather than quiet.
    awk -v hi="$hi" -v t="$threshold" 'BEGIN { exit (hi >= t) ? 0 : 1 }'
}

# Seconds since an ISO 8601 UTC timestamp; empty when it cannot be parsed.
# Optional $2 = "now" epoch (tests pin it).
_ccage_resume_age_sec() {
    local ts="$1" now="${2:-}" last_epoch
    [ -n "$ts" ] || return 0
    last_epoch=$(date -u -d "$ts" +%s 2>/dev/null \
        || date -u -j -f '%Y-%m-%dT%H:%M:%S' "${ts%.*}" +%s 2>/dev/null || echo "")
    [ -n "$last_epoch" ] || return 0
    echo $(( ${now:-$(date +%s)} - last_epoch ))
}

# warm | cold: is the session's prompt cache still alive? Measured 2026-10-05 on
# Claude Code 2.1.289: an interactive `claude -r` two minutes after the session
# READ the whole prior prefix from cache on Opus 5.5, Sonnet 5.5 and Haiku 4.5 —
# the old "resume always misses" claim (#51764) no longer held. So the cost
# turns on the cache lifetime alone: 1 hour or 5 minutes, as the session last
# wrote it. An unknown tier is held to 5 minutes — a wrong "warm" would hide a
# real bill, a wrong "cold" only over-warns.
# Args: last_ts tier [now_epoch]
_ccage_resume_cache_state() {
    local sec ttl=300   # fact: the 5-minute prompt-cache lifetime
    sec=$(_ccage_resume_age_sec "$1" "${3:-}")
    [ "$2" = 1h ] && ttl=3600   # fact: the 1-hour prompt-cache lifetime
    if [ -n "$sec" ] && [ "$sec" -ge 0 ] && [ "$sec" -lt "$ttl" ]; then
        echo warm
    else
        echo cold
    fi
}

# Format a session-age string from an ISO 8601 timestamp.
_ccage_resume_age_human() {
    local sec
    sec=$(_ccage_resume_age_sec "$1")
    [ -n "$sec" ] || { echo "unknown"; return; }
    if [ "$sec" -lt 60 ]; then echo "${sec}s ago"
    elif [ "$sec" -lt 3600 ]; then echo "$((sec / 60))m ago"
    elif [ "$sec" -lt 86400 ]; then echo "$((sec / 3600))h $((sec % 3600 / 60))m ago"
    else echo "$((sec / 86400))d ago"
    fi
}

# Resolve session JSONL for current PWD + CLAUDE_CONFIG_DIR + optional id.
# Echoes path; returns 1 on miss (no error — interceptor will pass through).
_ccage_resume_locate_jsonl() {
    local id_prefix="${1:-}"
    # Claude Code's project slug: every non-alphanumeric character in the cwd
    # becomes "-" (verified against real projects/ dirs: "_" and "." convert
    # too, not just "/"). tr keeps this bash-3.2/zsh safe — a ${var//[^…]/}
    # bracket class is mishandled by macOS bash 3.2.
    local slug
    slug=$(printf '%s' "$PWD" | LC_ALL=C tr -c 'A-Za-z0-9' '-')
    local session_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$slug"
    [ -d "$session_dir" ] || return 1

    if [ -n "$id_prefix" ]; then
        local matches=()
        local f
        # zsh aborts a function on a no-match glob (NOMATCH default); disable it
        # locally so "id matches nothing" returns cleanly in both shells (bash
        # leaves the pattern literal, rejected by the -f test).
        if [ -n "${ZSH_VERSION:-}" ]; then setopt local_options no_nomatch 2>/dev/null; fi
        for f in "$session_dir/$id_prefix"*.jsonl; do
            [ -f "$f" ] && matches+=("$f")
        done
        case ${#matches[@]} in
            0) return 1 ;;
            # "${matches[@]}" not [0]: zsh arrays are 1-indexed, so [0] is
            # empty there and the prompt would silently compute a $0 session.
            1) printf '%s\n' "${matches[@]}"; return 0 ;;
            *)
                # Ambiguous — warn and pass through; let claude do its own picking.
                printf 'ccage: resume id "%s" matches %d sessions; passing through (claude will pick or prompt).\n' \
                    "$id_prefix" "${#matches[@]}" >&2
                return 1
                ;;
        esac
    fi

    # Most-recent by mtime.
    local newest
    # shellcheck disable=SC2012  # mtime sort; find -printf isn't portable to macOS
    newest=$(ls -t "$session_dir"/*.jsonl 2>/dev/null | head -1)
    [ -n "$newest" ] && [ -f "$newest" ] || return 1
    printf '%s\n' "$newest"
}

# Extract the session id (or empty) from positional resume args.
_ccage_resume_extract_id() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -r|--resume)
                local next="${2:-}"
                if [ -n "$next" ] && [[ "$next" =~ ^[0-9a-fA-F][0-9a-fA-F-]{4,}$ ]]; then
                    printf '%s\n' "$next"
                    return 0
                fi
                ;;
        esac
        shift
    done
    return 1
}

# Main interceptor. Returns 0 to "continue to claude as normal," non-zero to
# "cancel the claude invocation" (user picked cancel or handoff).
#
# Gates (all return 0 = pass-through):
#   - args don't look like a deterministic resume
#   - CCAGE_DISABLE=1                  (the wrapper's outer guard takes over)
#   - CCAGE_NO_RESUME_PROMPT=1
#   - non-tty stdin                    (can't prompt; user is scripting)
#   - estimated cost below threshold
_ccage_intercept_resume() {
    if [ -n "${CCAGE_DISABLE:-}" ]; then return 0; fi
    if [ -n "${CCAGE_NO_RESUME_PROMPT:-}" ]; then return 0; fi
    if ! _ccage_is_resume_invocation "$@"; then return 0; fi
    if [ ! -t 0 ]; then return 0; fi   # scripted; no tty to prompt on

    local id
    id=$(_ccage_resume_extract_id "$@" || true)

    local jsonl
    if ! jsonl=$(_ccage_resume_locate_jsonl "$id"); then
        # No session found — let claude itself report the error.
        return 0
    fi

    # ONE jq pass over the JSONL — peak, model, session id, last timestamp, tier.
    local peak model session_id last_ts tier
    IFS=$'\t' read -r peak model session_id last_ts tier \
        < <(_ccage_resume_session_summary "$jsonl")
    : "${peak:=0}"; : "${model:=unknown}"; : "${session_id:=unknown}"; : "${tier:=unknown}"

    # Warm cache → the resume READS the prefix; expired → it rewrites it.
    local state
    state=$(_ccage_resume_cache_state "$last_ts" "$tier")

    # Pure-shell cost computation from the cached peak.
    local lo hi rewrite
    IFS=$'\t' read -r lo hi rewrite \
        < <(_ccage_resume_compute_cost "$peak" "$model" "$state")

    # Threshold gate (inline — same logic as _ccage_resume_should_prompt).
    local threshold="${CCAGE_RESUME_PROMPT_MIN_USD:-0.25}"
    awk -v hi="$hi" -v t="$threshold" 'BEGIN { exit (hi >= t) ? 0 : 1 }' || return 0

    local age
    age=$(_ccage_resume_age_human "$last_ts")

    # Pick the verb based on -c vs -r<id>.
    local verb="Resuming"
    case " $* " in *" -c "*|*" --continue "*) verb="Continuing most-recent" ;; esac

    {
        printf 'ccage: %s session %s · %s · %s\n' "$verb" "${session_id:0:8}" "$age" "$model"
        if [ "$state" = warm ]; then
            printf '       Cache still warm (%s tier): resume reads ~%dK tokens from cache. Estimated cost: $%s–$%s.\n' \
                "$tier" $((rewrite / 1000)) "$lo" "$hi"
        else
            printf '       Cache expired (%s tier): resume will rewrite ~%dK tokens. Estimated cost: $%s–$%s.\n' \
                "$tier" $((rewrite / 1000)) "$lo" "$hi"
            printf '       (A resume inside the cache lifetime reads from cache instead — measured 2026-10-05.)\n'
        fi
        printf '       [r]esume / [h]andoff / [c]ancel? '
    } >&2

    local response decision
    # bash uses `-n N` for "read N chars"; zsh uses `-k N`. Branch on shell so
    # the prompt's single-keypress UX works in both. Discovered in Tier 2 review.
    if [ -n "${ZSH_VERSION:-}" ]; then
        # shellcheck disable=SC3045,SC2162  # -k is zsh-only; -r doesn't apply to zsh's -k
        read -k 1 -s response < /dev/tty
    else
        read -rn 1 -s response < /dev/tty
    fi
    printf '%s\n' "$response" >&2
    decision=$(_ccage_resume_decide "$response")

    case "$decision" in
        resume)  return 0 ;;
        handoff)
            # Find the installed ccage CLI on PATH and dispatch to it for the
            # actual brief generation. If not on PATH, point at the source-tree
            # location via $CCAGE_LIB-style env override.
            if command -v ccage >/dev/null 2>&1; then
                ccage handoff ${id:+"$id"} >&2
            else
                # shellcheck disable=SC2016  # literal `ccage` and `./install.sh` in user hint
                printf 'ccage: handoff path requires `ccage` on PATH — install with ./install.sh\n' >&2
            fi
            return 1
            ;;
        cancel|*)
            printf 'ccage: cancelled\n' >&2
            return 1
            ;;
    esac
}

# ---- shared plugins (launch-time --plugin-dir injection) ----
# Opt-in: point CCAGE_PLUGINS_FROM at a folder of plugin directories (each a dir
# holding .claude-plugin/plugin.json) and ccage loads them into EVERY cage via
# `--plugin-dir`, with no per-project install. CCAGE_PLUGINS_FROM may itself be a
# single plugin dir. Unlike commands/agents/skills (symlink-shared into the cage),
# plugins are session-loaded at launch — Claude reads the dir directly, so there is
# nothing to copy and no cage state to mutate. Unset / missing / empty → no-op; it
# never fails the launch. Appends to the already-initialized _ccage_extra_args array.
_ccage_collect_plugin_dirs() {
    local root="${CCAGE_PLUGINS_FROM:-}"
    [ -n "$root" ] || return 0
    [ -d "$root" ] || return 0

    # CCAGE_PLUGINS_FROM given as a single plugin dir.
    if [ -f "$root/.claude-plugin/plugin.json" ]; then
        _ccage_extra_args+=(--plugin-dir "$root")
        return 0
    fi

    # Otherwise a library: each immediate child that is itself a plugin. zsh aborts
    # a function on a no-match glob (NOMATCH is default-on); bash leaves the pattern
    # literal (rejected by the -d test). Disable nomatch locally in zsh so an empty
    # library is a clean no-op in both shells.
    if [ -n "${ZSH_VERSION:-}" ]; then setopt local_options no_nomatch 2>/dev/null; fi
    local d
    for d in "$root"/*; do
        if [ -d "$d" ] && [ -f "$d/.claude-plugin/plugin.json" ]; then
            _ccage_extra_args+=(--plugin-dir "$d")
        fi
    done
}

# ---- effort rules, off unless CCAGE_EFFORT_RULES=1 ----
# Loads the plugin `ccage` was installed with (a checkout's own copy when bin/ccage runs from one). Prints one
# line and launches without it when the files are missing. The project's settings file sits in its config dir, so
# no repository gains a file; a slot reads the project's own, not one per slot.
_ccage_add_effort_rules() {
    [ "${CCAGE_EFFORT_RULES:-}" = 1 ] || return 0
    local bin root dir
    bin="$(command -v ccage 2>/dev/null)" || bin=""
    root="${bin%/bin/ccage}"
    for dir in "$root/share/ccage/plugins/effort-rules" "$root/share/plugins/effort-rules"; do
        if [ -n "$bin" ] && [ -f "$dir/.claude-plugin/plugin.json" ]; then
            _ccage_extra_args+=(--plugin-dir "$dir")
            local project="$1"
            [ -n "${CCAGE_SLOT:-}" ] && project="${project%"--$CCAGE_SLOT"}"
            export CCAGE_EFFORT_PROJECT_FILE="$project/effort-rules.json"
            return 0
        fi
    done
    printf 'ccage: CCAGE_EFFORT_RULES=1 but the effort-rules plugin is not installed; run install.sh\n' >&2
}

# ---- phone cards (`ccage remote`), off unless CCAGE_REMOTE=1 ----
# Is `claude "$@"` an interactive session, which publishes a phone card of its own?
# Sets _ccage_remote_named=1 when the user has named it.
_ccage_remote_is_session() {
    _ccage_remote_named=""
    case "${1:-}" in
        remote-control|rc|auth|mcp|plugin|plugins|doctor|agents|attach|logs|stop|kill|rm|daemon|update|upgrade|install|purge|respawn|ultrareview|setup-token|auto-mode|gateway|import|accept-program)
            return 1 ;;
    esac
    local arg
    for arg in "$@"; do
        case "$arg" in
            -p|--print|-v|--version|-h|--help|--bg|--background) return 1 ;;
            -n|--name|--name=*|--remote-control|--remote-control=*|--rc|--rc=*) _ccage_remote_named=1 ;;
        esac
    done
    return 0
}

# ---- the wrapper ----
claude() {
    if [ -n "${CCAGE_DISABLE:-}" ]; then
        command claude "$@"
        return
    fi

    local dir
    dir="$(_ccage_config_dir_for "$PWD")"
    # `local -x`, not `export`: dynamically scoped so the helpers below and the
    # final `command claude` still see it in their environment, but it is unset
    # when this function returns — so it never leaks into the interactive shell
    # and cannot bleed into an unrelated tool run after a later `cd`. (Every
    # `claude` invocation re-resolves it, so the wrapper never relies on it
    # persisting.) Works identically under bash 3.2 and zsh (both dynamically
    # scope `local` and honor the `-x` export flag).
    local -x CLAUDE_CONFIG_DIR="$dir"
    _ccage_bootstrap_dir "$CLAUDE_CONFIG_DIR" "$PWD"
    _ccage_seed_session_docs_hooks "$CLAUDE_CONFIG_DIR"
    _ccage_seed_local_hooks "$CLAUDE_CONFIG_DIR"
    _ccage_write_signore "$PWD"

    # local -x for the same reason as CLAUDE_CONFIG_DIR above: configure the caged
    # claude process without leaking these into the interactive shell.
    [ -z "${CCAGE_KEEP_ATTRIBUTION:-}" ] && local -x CLAUDE_CODE_ATTRIBUTION_HEADER=0
    [ -z "${CCAGE_KEEP_AUTOUPDATER:-}" ] && local -x DISABLE_AUTOUPDATER=1

    # Resume cost prompt — passes through silently for non-resume args, gates,
    # and below-threshold cases. Returns non-zero only when user cancels or
    # picks handoff (in which case we don't exec claude).
    _ccage_intercept_resume "$@" || return $?

    # The background listener gives up the project's phone card before this session
    # publishes its own, and takes it back afterwards. `yield` prints the card's name,
    # or nothing when the project is not on.
    local remote_slug="" remote_name="" _ccage_remote_named=""
    if [ "${CCAGE_REMOTE:-}" = 1 ] && _ccage_remote_is_session "$@"; then
        remote_slug="${dir#"${CCAGE_ROOT:-$HOME}/${CCAGE_PREFIX:-.claude-}"}"
        remote_name="$(command ccage remote yield "$remote_slug" "$$" 2>/dev/null)" || remote_name=""
    fi

    # Subshell: gives the pre-exec hook's `export`s the same guarantee `local -x`
    # gives the wrapper's own vars above — scoped to this launch, gone when claude
    # exits, never leaked into the interactive shell. Free: bash execs the last
    # command in place of the subshell fork, so process tree and fork count are
    # unchanged (measured). _ccage_intercept_resume stays OUTSIDE — its `return`
    # has to be able to abort the function.
    (
        _ccage_extra_args=()
        _ccage_pre_exec_hook "$PWD" "$CLAUDE_CONFIG_DIR"
        # After the pre-exec hook on purpose: a statusLine the user's overrides just
        # seeded into a newborn cage gets wrapped on this same launch.
        _ccage_seed_statusline_tee "$CLAUDE_CONFIG_DIR"
        # The listener takes no plugin flags, and lib/ccage_remote.py knows it by its first words.
        case "${1:-}" in
            remote-control|rc) ;;
            *) _ccage_collect_plugin_dirs ;;   # opt-in: --plugin-dir flags for CCAGE_PLUGINS_FROM
        esac
        if _ccage_remote_is_session "$@"; then _ccage_add_effort_rules "$CLAUDE_CONFIG_DIR"; fi
        [ -n "$remote_name" ] && [ -z "$_ccage_remote_named" ] && _ccage_extra_args+=(--name "$remote_name")

        # ${arr[@]+"${arr[@]}"} is the bash-3.2-safe idiom for expanding a possibly-
        # empty array under `set -u`. On bash 3.2 (macos default), expanding a
        # declared-empty array as "${arr[@]}" errors as "unbound variable"; bash 4.4+
        # treats it as empty. The pre-exec hook may have appended to extra_args, or not.
        command claude ${_ccage_extra_args[@]+"${_ccage_extra_args[@]}"} "$@"
    )
    local claude_status=$?
    if [ -n "$remote_name" ]; then
        ( command ccage remote resume "$remote_slug" "$$" >/dev/null 2>&1 & )
    fi
    return "$claude_status"
}

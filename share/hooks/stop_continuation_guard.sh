#!/usr/bin/env bash
# Stop hook — refuse to end an UNATTENDED turn while work is plainly available.
#
# THE SYMPTOM (user-reported, 2026-08-10, recurring across many sessions): during
# an autonomous run the root goes quiet while unblocked work remains. Two shapes,
# both reported verbatim:
#   A. "I've done this. This is what I'm going to do next" — and then it stops,
#      without doing it. The reasoning is intact; the CONTINUATION fails.
#   B. It dispatches agents, then stops doing anything at all, even though there
#      is more work that is completely unblocked and it could do meanwhile.
#
# WHY THE OBVIOUS DESIGN IS WRONG. The intervention originally written for this
# complaint was a turn-end ENUMERATION gate: make the root list remaining tasks
# and classify each done/dispatched/blocked. That check PASSES TRIVIALLY here —
# the failing sessions already enumerate correctly ("next I'll do X"). Enumeration
# is not the deficit. Acting on the enumeration is. Detect the gap between the
# stated intention and the absent action, not the absence of a statement.
#
# SHAPE B IS NOT A DEADLOCK, IT IS A SERIALISATION. Ending a turn with subagents
# running is normal — their completion re-invokes the parent. The defect is the
# root idling through that window instead of doing unblocked work, which turns a
# parallel plan into a sequential one at wall-clock cost.
#
# SCOPE: autonomous runs ONLY. Registered by ccage-auto into its per-run settings
# file (same pattern as autonomous_ask_guard.sh), and additionally gated on the
# CCAGE_AUTONOMOUS marker so it stays inert if that settings file is ever reused.
# An interactive session must never pay a turn-end check.
#
# RUNAWAY PROTECTION IS BOTH OURS AND THE PLATFORM'S. `stop_hook_active` is set
# when this hook is firing again because it blocked the previous stop; we yield
# on it (CORRECTED 2026-08-16 — this file previously asserted the field did not
# exist, "verified against the hooks reference 2026-08-10"; it is present 5 times
# in the installed 2.1.233 and is documented as the anti-loop flag). The local
# counter stays as a second line of defence, because the field is reported not to
# propagate when system reminders interleave with stop attempts
# (anthropics/claude-code#54360). One block per continuation chain is the right
# ceiling now that ccage-auto's supervisor owns persistent follow-up: this hook
# nudges at the doorway, it does not run a loop.
#
# HONEST PRECISION NOTE. Shape B keys on GROUND TRUTH (live subagent transcripts
# on disk). Shape A keys on PHRASE MATCHING of last_assistant_message, which is
# the weaker half — same tradeoff as poll_loop_guard's narrow/broad split. Shape A
# therefore ships CONSERVATIVE: it fires only on an explicit first-person future
# commitment, and never when a question was put to the user.
#
# MODES: CCLAUDE_STOPGUARD_MODE = enforce (default) | observe | off.
# FAIL-OPEN ALWAYS: any parse error, missing field or unwritable state allows the
# stop. Never wedge a session on bad data.

payload="$(cat 2>/dev/null || true)"
# The typed-turn reader is lib/ccage_typed.py, installed beside this script (checkout: ../../lib).
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

python3 -I - "$payload" "$here" <<'PY'
import collections
import glob
import importlib
import itertools
import json
import os
import pathlib
import re
import shlex
import subprocess
import sys
import tempfile
import time

MODE = os.environ.get("CCLAUDE_STOPGUARD_MODE", "enforce")

# The one reader of "did the human type into this transcript" (lib/ccage_typed.py), shared with
# bin/ccage-auto and checkpoint-init.sh mark-done. Missing means a broken install: the guard keeps
# running and counts the session as attended (user_recently_typed), the side that never pushes
# `--final` at a present owner. Beside it, the reader of the plan's boxes and batches (lib/ccage_batches.py);
# without it no plan is judged, and one line in the log says so.
def _library(name):
    try:
        return importlib.import_module(name)
    except ImportError:
        return None


_LIBRARIES = ("ccage_typed", "ccage_batches", "ccage_check")
sys.path[:0] = [d for d in ((sys.argv[2], os.path.join(sys.argv[2], "..", "..", "lib")) if len(sys.argv) > 2 else ())
                if any(os.path.isfile(os.path.join(d, name + ".py")) for name in _LIBRARIES)][:1]
ccage_typed, ccage_batches, ccage_check = map(_library, _LIBRARIES)


def _row(line):
    """One transcript line as a dict, None when it is not one: ccage_plan.json_row, or a plain reading without it."""
    if ccage_typed is not None:
        return ccage_typed.ccage_plan.json_row(line)
    try:
        row = json.loads(line)
    except ValueError:
        return None
    return row if isinstance(row, dict) else None


# Every window, cap and limit below is read from CCAGE_STOPGUARD_<NAME> (docs/FEATURES.md
# lists them); the two rules shared with bin/ccage-auto read ITS variable, so the pair
# cannot drift. A value that is not a non-negative number is ignored: the default is used
# and one line naming the variable goes to the guard log (flushed once append_log exists,
# since the constants below are read before the config dir is known). A hook never fails
# a session over a setting.
_SETTING_WARNINGS = []


def _setting(name, default):
    raw = os.environ.get(name)
    if raw is None or not raw.strip():
        return default
    try:
        val = float(raw)
    except ValueError:
        val = -1.0
    if not 0 <= val < float("inf"):   # negative, infinite or NaN
        _SETTING_WARNINGS.append("SETTING-IGNORED %s=%r: not a non-negative number; using %s"
                                 % (name, raw, default))
        return default
    return type(default)(val)

# Freshness window for "this subagent is alive": its transcript was touched
# recently. Mirrors the mtime liveness test used elsewhere in this setup.
LIVE_WINDOW_S = _setting("CCAGE_STOPGUARD_LIVE_WINDOW_S", 180)

# Freshness window for a session-declared serial gate (see the shape B
# exemption below) -- longer than LIVE_WINDOW_S because a gate is declared
# once and then waited on, not refreshed every heartbeat.
SERIAL_GATE_WINDOW_S = _setting("CCAGE_STOPGUARD_SERIAL_GATE_WINDOW_S", 2700)  # default 45 minutes

# How recently the human must have TYPED for this session to count as attended.
# 15 minutes: on 2026-08-12 the user typed at 08:23 and 08:24 and the guard went
# on firing at 08:34, 08:35, 08:43 and 08:49, telling a person sitting at the
# keyboard that nobody was there. A window this size covers a working exchange
# while still letting a genuinely-departed session return to unattended rules.
# The default lives in lib/ccage_typed.py, with the reader that applies it.
ATTENDED_WINDOW_S = _setting(
    "CCAGE_STOPGUARD_ATTENDED_WINDOW_S",
    ccage_typed.DEFAULT_ATTENDED_WINDOW_S if ccage_typed else 0)

# How close ccage-auto's own injection stamp must be to a "typed" turn to
# claim it as its own rather than the user's. Wide enough for the pty write +
# the transcript recording the row (KEY_DELAY is 250ms; the rest is
# sub-second submission), far below any real human's gap between two typed
# prompts -- ASSERTED, not measured against a dated watcher log (until
# 2026-12-27 ccage-autock.log lines carried no date, so a submit-to-transcript
# latency could not be pinned down precisely here). TRADE, stated rather than
# hidden: a human who types again within this many seconds of ANY watcher
# injection (a poke, a nudge, a resume prompt) has that one turn read as the
# injection, not as them -- narrow and self-correcting, since the very next
# typed turn more than this many seconds after the last injection is read
# correctly.
INJECTION_TOLERANCE_S = _setting("CCAGE_AUTOCK_INJECTION_TOLERANCE_S", 30)

# The same read bin/ccage-auto makes, so it takes ITS variable: characters of a
# background job's output searched for a terminal marker.
JOB_TAIL_CHARS = _setting("CCAGE_AUTOCK_JOB_TAIL_CHARS", 400)
# Plan documents followed from RESUME's `### Plan`, characters of the final message
# searched for a question or a stated commitment, decision-log lines kept, and the
# `git` probe's timeout (s).
MAX_PLAN_REFS = _setting("CCAGE_STOPGUARD_MAX_PLAN_REFS", 5)
TAIL_CHARS = _setting("CCAGE_STOPGUARD_TAIL_CHARS", 1200)
LOG_LINES = max(1, _setting("CCAGE_STOPGUARD_LOG_LINES", 500))   # fact: the log keeps at least this line
GIT_TIMEOUT_S = _setting("CCAGE_STOPGUARD_GIT_TIMEOUT_S", 5)

# Consecutive blocks, with NO assistant tool call in between, after which this guard
# yields (2026-11-28). Counted by this guard's own counter, never by the platform's
# stop_hook_active flag (that flag is set when ANY Stop hook blocked the previous stop).
# Autonomous: nobody to re-prompt, so more pushes; attended: a present user, fewer.
MAX_BLOCKS_AUTONOMOUS = int(_setting("CCAGE_STOPGUARD_MAX_BLOCKS_AUTONOMOUS", 3))
MAX_BLOCKS_ATTENDED = int(_setting("CCAGE_STOPGUARD_MAX_BLOCKS_ATTENDED", 2))
# Seconds allowed to `ccage-watch list` (a local read of the watch dir); how many uncarried
# plan items a refusal names, and how many characters of each.
WATCH_TIMEOUT_S = _setting("CCAGE_STOPGUARD_WATCH_TIMEOUT_S", 5)
MAX_UNCARRIED_SHOWN = int(_setting("CCAGE_STOPGUARD_MAX_UNCARRIED_SHOWN", 8))
UNCARRIED_TEXT_CHARS = int(_setting("CCAGE_STOPGUARD_UNCARRIED_TEXT_CHARS", 70))

# Every way the harness records that a background job has ENDED. Closed set, so
# it is a named constant rather than a magic string inline: `[exited with code N]`
# for a job that ran to completion, `[killed]` for one stopped with `TaskStop`.
# Missing the second made every deliberately-stopped job read as live forever.
TERMINAL_JOB_MARKERS = ("[exited with code", "[killed]")

# Stop-payload `background_tasks` entries (Claude Code >= 2.1.145). Shapes MEASURED
# 2026-10-05 from a live headless capture, not taken from the docs -- the docs
# example shows `name`, the real entries carry `description`/`command` and a `type`:
#   {"id": "bhhtdbdb1", "type": "shell", "status": "running", "description":
#    "sleep 30", "command": "sleep 30"}
#   {"id": "a2b22890161899878", "type": "subagent", "status": "running",
#    "description": "...", "agent_type": "general-purpose"}
# A task that finished is simply absent afterwards ("background_tasks": []).
TASK_RUNNING = "running"
TASK_KIND_SUBAGENT = "subagent"
# An agent-team teammate. MEASURED 2026-11-22 (`kinds=teammate:5` in the log):
# five teammates idle for one to two hours after their work landed were still
# reported "running", so every stop with no watcher armed was refused as "5
# background job(s) still running" -- a remedy no watcher can satisfy, because
# nothing external is pending. The payload does not say whether a teammate is
# idle or working, so the payload entry alone feeds NEITHER trigger (an
# unmeasurable condition must never manufacture a block); the decision log still
# counts it under `kinds`. SINCE 8 Dec 2026 (owner yes): when the payload lists
# teammates, the workers whose transcripts on disk show them still working
# (working_workers(), the 28 Nov ground truth) feed the shape-B trigger, so a root
# idling beside a working teammate is caught and an idle one still blocks nothing.
TASK_KIND_TEAMMATE = "teammate"
# A bare `sleep 60` waits for nothing outside: it wakes the session after an answer to the owner, as
# ~/.claude/hooks/unanswered_message_guard.sh asks. Seven stops of 22 Dec 2026 were refused over it.
SELF_WAKE = re.compile(r"\s*sleep \d{1,3}\s*")


def allow():
    """Let the turn end. The only safe default."""
    sys.exit(0)


# MODE=off is NOT checked here any more (2026-08-16). It is the kill switch for
# this hook's REFUSALS, and it used to skip the parked record too — so anyone
# who silenced the refusals also, silently, lost the supervisor that depends on
# that record. Observation is free and has no user-visible effect; only the
# verdict is worth switching off. The check now sits just after write_parked().
# Raised by review as "is this a conscious call?" — it is now.

# ATTENDED SESSIONS ARE NO LONGER EXEMPT (2026-08-11). This used to return here
# unless CCAGE_AUTONOMOUS was set, on the reasoning that "an attended session must
# never pay this cost". The user then caught an attended session sitting idle with
# five pending tasks and nothing watching -- the exact failure this file exists to
# catch, in the half of the world it had been switched off for. Scoping a fix to
# where the failures happened to be MEASURED left the other half uncovered.
#
# The two halves get different treatment, because the right behaviour differs:
#   * AUTONOMOUS: all four triggers, up to MAX_BLOCKS pushes. Nobody is watching,
#     so the guard is the only thing that can restart the work.
#   * ATTENDED: ONE trigger and ONE push -- open work with no stated reason for
#     stopping. Handing back to the user is legitimate and often correct; what is
#     not legitimate is going quiet, because silence reads identically whether the
#     turn is blocked or merely idle. So the remedy is cheap and always available:
#     say what you are waiting for. ASKED_USER already detects exactly that.
AUTONOMOUS = os.environ.get("CCAGE_AUTONOMOUS", "") in ("1", "true", "yes")

# ATTENDED OVERRIDE. ccage-auto sets the autonomous marker for the whole run, so
# a session the user is actively working in is still labelled autonomous and
# still pays guards whose stated premise is "there is nobody to prompt you to
# continue". On 2026-08-12 that premise was false while it fired: the user was
# typing throughout. The marker says how the run was LAUNCHED; whether a human
# is present right now is a different question, and answerable.
ATTENDED = False
# Attended (a non-autonomous session, or a present user: resolved below) only LOWERS how
# many blocks in a row are pushed; it no longer switches any trigger off (2026-11-28).
MAX_BLOCKS = MAX_BLOCKS_AUTONOMOUS if AUTONOMOUS else MAX_BLOCKS_ATTENDED

try:
    p = json.loads(sys.argv[1])
except Exception:
    allow()

session_id = str(p.get("session_id") or "")
cwd = p.get("cwd") or ""
last_msg = p.get("last_assistant_message") or ""
if not session_id:
    allow()

# THE ANCHOR IS THE PROJECT, NEVER THE PAYLOAD'S cwd (2026-08-14). Every ground
# truth this hook consults -- the transcript, the subagent dir, the session
# scratchpad, RESUME -- is keyed on the project. `cwd` is NOT the project: it is
# "the current working directory when the hook is invoked" and it follows
# Claude's own `cd` (the docs ship a CwdChanged event for exactly that), while
# CLAUDE_PROJECT_DIR stays at the root. MEASURED from a subdirectory of this
# repo: payload cwd=~/dev/ccage/tests while CLAUDE_PROJECT_DIR
# =~/dev/ccage -- and both the transcript
# (<config>/projects/-home-<user>-dev-ccage/) and a background job started from
# that subdirectory (/tmp/claude-<uid>/-home-<user>-dev-ccage/) stayed under the
# PROJECT slug.
#
# So a single `cd` pointed every path below at a directory that does not exist,
# and each trigger then fails SILENTLY in the permissive direction: no transcript
# dir -> no live agents (shape B off), no tasks dir -> no background jobs, no
# RESUME -> no plan items, no typed-turn record -> an attended session read as
# unattended. A guard that switches itself off on `cd` is worse than no guard,
# because its silence is indistinguishable from a clean stop. Fall back to cwd
# only when the variable is absent, which is also what resume_autoload.sh does.
project = os.environ.get("CLAUDE_PROJECT_DIR") or cwd

config = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
# Claude Code's on-disk project slug: EVERY non-alphanumeric becomes "-". One
# copy, computed once -- this rule had four local copies in this file, and the
# repo already paid for that once (28 macOS failures, 0.15.0, from a fifth copy
# that spelled the same rule differently).
slug = re.sub(r"[^A-Za-z0-9]", "-", project) if project else ""
# Same reasoning as the slug comment above, for CCAGE_SLOT: an unsafe/absent
# slot must never become a path component. MIRRORS ccage-auto's
# slot_suffix() and plan_open_items()'s own (pre-existing) local validation
# below -- ONE copy here, reused by both, rather than a third copy of the
# same rule spelled differently (the failure mode named two lines up).
_slot_env = os.environ.get("CCAGE_SLOT", "")
SLOT = _slot_env if re.fullmatch(r"[A-Za-z0-9_-]+", _slot_env or "") else ""
SLOT_SUFFIX = ("." + SLOT) if SLOT else ""
state_dir = os.path.join(config, "stop_guard_state")
counter = os.path.join(state_dir, session_id + ".count")


def read_count():
    try:
        with open(counter) as f:
            return int(f.read().strip() or "0")
    except (OSError, ValueError):
        return 0


BLOCKPOS = os.path.join(state_dir, session_id + ".blockpos")
# Found by its id: a session that enters a git worktree has its transcript, and the folder beside it, moved to the
# worktree's project folder (tracecraft, 22 Dec 2026: looked for here, it was missing, so nobody had typed, no worker
# ran and no work followed a block). Not there yet: where Claude Code will write it.
TRANSCRIPT = str((ccage_typed and ccage_typed.transcript_by_id(pathlib.Path(config), session_id))
                 or os.path.join(config, "projects", slug, session_id + ".jsonl"))
SESSION_DIR = TRANSCRIPT[:-len(".jsonl")]
RESUME = os.path.join(project, "RESUME%s.md" % SLOT_SUFFIX) if project else ""


def write_block_position():
    """Record how far the transcript had been written when this guard last blocked."""
    try:
        size = os.path.getsize(TRANSCRIPT)
        os.makedirs(state_dir, exist_ok=True)
        with open(BLOCKPOS, "w") as f:
            f.write(str(size))
    except OSError:
        pass


def tool_call_since_last_block():
    """True if the transcript shows an assistant tool call after this guard's last block.

    Real work happened since the block, so the consecutive-block streak is over. No
    recorded position or no transcript reads as False (the streak stands): an
    unmeasurable condition never resets the counter, so the guard still cannot loop."""
    try:
        with open(BLOCKPOS) as f:
            pos = int(f.read().strip() or "0")
        with open(TRANSCRIPT, "rb") as f:
            f.seek(pos)
            tail_lines = f.read().decode("utf-8", "replace").splitlines()
    except (OSError, ValueError):
        return False
    for line in tail_lines:
        if "tool_use" not in line:
            continue
        row = _row(line) or {}
        content = (row.get("message") or {}).get("content")
        if row.get("type") == "assistant" and isinstance(content, list) and any(
                isinstance(c, dict) and c.get("type") == "tool_use" for c in content):
            return True
    return False


def write_count(n):
    try:
        os.makedirs(state_dir, exist_ok=True)
        with open(counter, "w") as f:
            f.write(str(n))
    except OSError:
        pass


def _unfinished_task_outputs():
    """Yield (id, body, path) for every task output that has NOT recorded an exit.

    ONE definition of "an unfinished job", because there are two consumers and
    they must not drift. They differ only in what they do with the result:
    job_snapshot() records sizes and passes no verdict; live_background_jobs()
    additionally requires a non-empty body before calling a job live.

    Two near-identical copies is precisely the shape this file has already paid
    for once — a fifth copy of the slug rule, spelled differently, turned 28
    macOS tests red in 0.15.0. Sorted so the MAX_SNAPSHOT cap truncates
    predictably rather than in filesystem order.

    The harness writes a terminal marker when a job really ends: that marker is
    the signal, and mtime is not. A 180s freshness window called a
    quiet-but-running job finished, which is how a live sweep read as "nothing
    running" on 2026-08-15. STALE_JOB_S only stops an ancient unmarked file
    counting forever.

    There is MORE THAN ONE terminal marker, found live 2026-08-17. A job stopped
    with `TaskStop` gets `[killed]`, never `[exited with code N]` — so keying on
    the exit form alone left every deliberately-stopped job looking live for the
    rest of the session. Measured in this session's own tasks dir: two stopped
    runs sat at 10 bytes reading `\\n[killed]\\n` with no exit marker, and the
    guard blocked two consecutive turns demanding a watcher for jobs whose
    processes `pgrep` proved were gone. That is the cry-wolf direction: a guard
    that fires on a fact anyone can check and lose is one people learn to route
    around."""
    now = time.time()
    seen = set()
    for tasks in task_dirs():
        try:
            names = sorted(os.listdir(tasks))
        except OSError:
            continue
        for name in names:
            if not name.endswith(".output") or name in seen:
                continue
            seen.add(name)
            path = os.path.join(tasks, name)
            body = _unfinished_body(path, now)
            if body is not None:
                yield name[:-len(".output")], body, path


def _unfinished_body(path, now):
    """The output so far of a task that has NOT ended, or None (ended, stale or unreadable)."""
    try:
        if now - os.path.getmtime(path) > STALE_JOB_S:
            return None
        with open(path, errors="replace") as f:
            body = f.read()
    except OSError:
        return None
    if any(m in body[-JOB_TAIL_CHARS:] for m in TERMINAL_JOB_MARKERS):
        return None
    return body


# THE TASKS DIRECTORY IS READ FROM THE TRANSCRIPT, NOT ONLY FROM THE LAUNCH ID (measured
# 2026-11-28 ~23:30 UTC, Claude Code 2.1.332): after /clear CLAUDE_CODE_SESSION_ID is the NEW
# transcript's id (b72af06b) while the process keeps writing background tasks under its FIRST
# id (ae7f81e9/tasks/), so the launch-id directory did not exist and every background job read
# as absent. The harness states each task's output path in the launch's tool result; those
# directories are read, the launch-id one kept as a fallback.
BG_RESULT = re.compile(r"running in background with ID: ([A-Za-z0-9_-]+)\.\s*"
                       r"Output is being written to: (\S+?\.output)")
_BG_LAUNCHES = None


def bg_launches():
    """{task_id: (command, output_path)} for every background shell call in THIS transcript,
    or None when the transcript cannot be read. Read once a stop. Only rows that can hold a
    launch are parsed (a substring test first: the transcript also stores whole request
    bodies, which are large)."""
    global _BG_LAUNCHES
    if _BG_LAUNCHES is not None:
        return _BG_LAUNCHES if _BG_LAUNCHES is not False else None
    commands, out = {}, {}
    try:
        with open(TRANSCRIPT, errors="replace") as f:
            for line in f:
                if '"run_in_background"' not in line and "running in background with ID" not in line:
                    continue
                row = _row(line)
                if row is None or row.get("type") not in ("assistant", "user"):
                    continue
                content = (row.get("message") or {}).get("content")
                for c in content if isinstance(content, list) else []:
                    if not isinstance(c, dict):
                        continue
                    if c.get("type") == "tool_use" and (c.get("input") or {}).get("run_in_background"):
                        commands[c.get("id")] = str((c.get("input") or {}).get("command") or "")
                    elif c.get("type") == "tool_result" and c.get("tool_use_id") in commands:
                        text = c.get("content")
                        if isinstance(text, list):
                            text = " ".join(str(x.get("text") or "") for x in text if isinstance(x, dict))
                        m = BG_RESULT.search(str(text or ""))
                        if m:
                            out[m.group(1)] = (commands[c["tool_use_id"]], m.group(2))
    except OSError:
        _BG_LAUNCHES = False                    # unreadable: remembered, not re-tried
        return None
    _BG_LAUNCHES = out
    return out


def task_dirs():
    """Every directory that can hold this process's task outputs (see BG_RESULT above)."""
    dirs = [os.path.dirname(path) for _cmd, path in (bg_launches() or {}).values()]
    dirs.append(os.path.join(_scratch_root(launch_session_id()), "tasks"))
    return list(dict.fromkeys(dirs))


def job_snapshot():
    """[{id, size}] for the watcher. No liveness verdict — that needs two
    samples and only the watcher can take the second."""
    return [{"id": i, "size": len(b), "path": path}
            for i, b, path in _unfinished_task_outputs()][:MAX_SNAPSHOT]


def write_parked():
    """Snapshot the facts a supervisor needs, at the one moment they are all
    cheap to read. Written on EVERY stop, allow or block: the watcher needs a
    current snapshot either way, and a record that only appears on refusals
    would be missing in exactly the cases this exists to catch.

    Facts only. No verdict, no phrase, no judgment about whether work
    remains — that question has no answer on disk and every attempt to infer
    it has been wrong."""
    rec = {
        "stamp": time.time(),
        "session_id": session_id,
        "launch_id": launch_session_id(),
        "project": project,
        # Sizes, not bare ids: liveness is growth between two samples, decided
        # by the watcher. "No exit marker" alone marked 0-byte non-job files as
        # running (measured 2026-08-16) — see live_background_jobs().
        "jobs": job_snapshot(),
        "logs": [{"path": p, "size": s} for p, s in detached_logs()],
    }
    tmp = os.path.join(state_dir, session_id + ".parked.tmp")
    try:
        os.makedirs(state_dir, exist_ok=True)
        with open(tmp, "w") as f:
            json.dump(rec, f)
        os.replace(tmp, os.path.join(state_dir, session_id + ".parked"))
    except OSError:
        # Fail-open: never wedge a stop on state. Clean up the half-written
        # temp rather than leaving debris to accumulate across failures —
        # os.replace is atomic, so the live record is never a partial write.
        try:
            os.unlink(tmp)
        except OSError:
            pass


# ---------------------------------------------------------------- shape B
# Ground truth: subagent transcripts under this session, touched recently.
def live_agents():
    sub = os.path.join(SESSION_DIR, "subagents")
    if not os.path.isdir(sub):
        return []
    now, live = time.time(), []
    try:
        for name in os.listdir(sub):
            if not (name.startswith("agent-") and name.endswith(".jsonl")):
                continue
            path = os.path.join(sub, name)
            try:
                if now - os.path.getmtime(path) <= LIVE_WINDOW_S:
                    live.append(name[len("agent-"):-len(".jsonl")])
            except OSError:
                continue
    except OSError:
        return []
    return live


AGENT_STALE_S = _setting("CCAGE_STOPGUARD_AGENT_STALE_S", 1800)


def _last_row(path):
    """The last complete JSON row of a transcript (a partly written row is skipped)."""
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 262144))
            lines = f.read().splitlines()
    except OSError:
        return None
    for raw in reversed(lines):
        raw = raw.strip()
        if not raw:
            continue
        row = _row(raw)
        if row is not None:
            return row
    return None


# How a worker's turn ends, read from its last transcript row. MEASURED 18 Dec 2026 over the last
# rows of 359 worker transcripts in one project: 341 `end_turn`, 2 `refusal`, 1 `stop_sequence`
# (all finished), 10 `api-request` rows (a request in flight: working), 4 `tool_use` (working or
# dead; the stale timer decides), and 1 user row refusing a tool with toolDenialKind
# `user-rejected`: a worker stopped by TaskStop, held as working for AGENT_STALE_S on 16 Dec 2026
# because only `end_turn` counted. A `permission-rule` refusal (a hook or rule saying no) was never
# a last row in 89 transcripts that had one: the worker goes on, so it does not end a turn.
FINISHED_STOP_REASONS = frozenset({"end_turn", "refusal", "stop_sequence"})
STOPPING_DENIALS = frozenset({"user-rejected"})


def _turn_finished(row):
    """True when a worker's last row ends its turn: an assistant turn ended with no tool call, or a
    tool call the user (or TaskStop) rejected."""
    if row.get("toolDenialKind") in STOPPING_DENIALS:
        return True
    msg = row.get("message")
    if not isinstance(msg, dict) or msg.get("role") != "assistant":
        return False
    if msg.get("stop_reason") not in FINISHED_STOP_REASONS:
        return False
    return not any(isinstance(c, dict) and c.get("type") == "tool_use"
                   for c in (msg.get("content") or []))


def working_agent_names():
    """Names and ids of this session's workers that are still working, read from disk.

    MEASURED 28 Nov 2026: the Stop payload lists agent-team workers as `teammate` entries
    without saying whether they run (kinds=teammate:3 with two finished), so an `agent`
    carrier judged from the payload alone was never live. Ground truth: a worker's
    transcript ends with an assistant `end_turn` row once it has finished, and its meta
    file names it (ccage_typed.worker_meta finds it, after a /clear too). Live = not finished
    and written within AGENT_STALE_S (a worker that died stops writing).
    """
    names = []
    for worker_id, worker_names in working_workers():
        names += worker_names
        names.append(worker_id)
    return names


def working_workers():
    """(file id, names) of each of this session's workers still working, from disk.

    The file id is the transcript's ``agent-<id>.jsonl`` stem, which is a subagent's
    payload id; the names come from its meta file. See working_agent_names().
    """
    sub = os.path.join(SESSION_DIR, "subagents")
    workers = []
    try:
        files = os.listdir(sub)
    except OSError:
        return workers
    now = time.time()
    for fn in files:
        if not (fn.startswith("agent-") and fn.endswith(".jsonl")):
            continue
        path = os.path.join(sub, fn)
        try:
            if now - os.path.getmtime(path) > AGENT_STALE_S:
                continue
        except OSError:
            continue
        row = _last_row(path)
        if row is None or _turn_finished(row):
            continue
        meta = ccage_typed.worker_meta(pathlib.Path(path)) if ccage_typed else {}
        workers.append((fn[len("agent-"):-len(".jsonl")],
                        [str(meta[k]) for k in ("name", "agentType") if meta.get(k)]))
    return workers


def _note_typed(line):
    """Log a typed-reader failure: at once when the log exists, else with the setting warnings."""
    if "append_log" in globals():
        append_log("%s %s %s" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), line))
    else:
        _SETTING_WARNINGS.append(line)


def owner_typed_at(since):
    """Epoch time of the human's newest message to THIS session after `since`, or None.

    The distinction that makes this possible: a genuinely typed turn carries
    `origin: {"kind": "human"}`; so does a message typed while the session was
    working (a queued-command attachment). Injected turns -- hook feedback,
    teammate messages, system reminders, slash-command bodies -- carry neither,
    and they all arrive as `type: "user"` records, which is why "was there a
    recent user message" is the wrong question. Measured on a real transcript
    2026-08-13: ten typed turns all carried the marker, and all eighteen
    injected turns lacked it, with no overlap.

    The reading is lib/ccage_typed.py's: back by time until a row older than the
    window, skipping ccage-auto's own keystrokes, which carry the same marker
    (MEASURED 2026-08-15: the resume nudge at 21:54:19Z carried origin human,
    promptSource typed). They are found by the slot-scoped .injected marker the
    writer (Watcher._type in bin/ccage-auto) leaves: CCAGE_SLOT lets several
    sessions run against the SAME project concurrently, and an unscoped marker
    would let one slot's injection mask another slot's genuine typing.

    A /clear starts a new transcript, so the conversations before it are read too
    (session_transcripts, 25 Dec 2026).

    Fails open: a missing reader or an unreadable transcript counts as typed just now
    (never a push of `--final` at a present owner) and one line goes to the log.
    """
    if ccage_typed is None:
        _note_typed("TYPED-READER-MISSING lib/ccage_typed.py not found beside the hook; "
                    "session counted as attended. Re-run install.sh")
        return time.time()
    try:
        injected = os.path.getmtime(os.path.join(state_dir, slug + SLOT_SUFFIX + ".injected"))
    except OSError:
        injected = None
    try:
        found = ccage_typed.last_typed_in(
            ccage_typed.session_transcripts(pathlib.Path(TRANSCRIPT), config, project, since), since,
            injected_at=injected, tolerance_s=INJECTION_TOLERANCE_S)
    except ccage_typed.TypedReadError as exc:
        _note_typed("TYPED-READ-FAILED %s; session counted as attended" % exc)
        return time.time()
    return found[0] if found else None


def user_recently_typed():
    """True if the human typed into this session within ATTENDED_WINDOW_S."""
    return owner_typed_at(time.time() - ATTENDED_WINDOW_S) is not None


def only_refreshed_cache():
    """True if ccage-auto's cache refresh opened this turn and nothing else was done in it (ccage_typed). The stop
    before it was judged, and its reply is "ok" alone, which names no item: judged too, every refresh cost a second,
    long reply (autocast-private, 24 Dec 2026, twice). Unreadable: judged like any other turn."""
    try:
        return ccage_typed is not None and ccage_typed.only_refreshed_cache(pathlib.Path(TRANSCRIPT))
    except OSError:
        return False


def serial_gate_path():
    """This session's serial-gate marker: the file that declares a wait serial by design."""
    return os.path.join(SESSION_DIR, "serial-gate")


def serial_gate_active():
    """True if this session has a fresh marker declaring a serial wait.

    Same session dir as live_agents() -- both key on the shared project `slug`,
    just a different leaf file.
    """
    try:
        return (time.time() - os.path.getmtime(serial_gate_path())) <= SERIAL_GATE_WINDOW_S
    except OSError:
        return False


# Resolve the attended question now that the payload and the helpers both exist.
# Kept cheap: one tail read of this session's own transcript.
if AUTONOMOUS and user_recently_typed():
    ATTENDED = True
    MAX_BLOCKS = MAX_BLOCKS_ATTENDED

# ---------------------------------------------------------------- shape A
# Conservative: an explicit first-person commitment to a NEXT action. Deliberately
# does not try to catch every phrasing — a false block costs a wasted turn, and
# this half has no ground truth behind it.
COMMIT = re.compile(
    r"\b(?:"
    r"i(?:'| a)?m going to (?:now )?(?:start|run|build|write|check|fix|dispatch|look)"
    r"|i(?:'| wi)?ll (?:now |then )?(?:start|run|build|write|check|fix|dispatch|look|proceed)"
    r"|next(?:,| step| up)? i(?:'| wi)?ll"
    r"|let me (?:now )?(?:start|run|build|write|check|fix|dispatch)"
    r"|proceeding to"
    r"|moving on to"
    r")\b",
    re.I,
)
# If the turn ended by asking the user something, or by NAMING WHAT IT IS WAITING
# ON, stopping is CORRECT.
#
# MEASURED 2026-08-11: trigger 5 fired FIVE times in one conversation, and in
# three of those the message opened with "I am waiting on you for two things:" /
# "Waiting on you for one thing:". None matched. The old pattern accepted a
# trailing question mark or one of nine fixed phrasings — "waiting on your" hit,
# "waiting on you for" missed by one word — so the guard told the reader its
# message "does not say what you are waiting for" when what it had actually
# tested was "did not end in '?' and used none of nine wordings". A guard whose
# stated trigger and real trigger differ teaches that its reasons are noise, and
# keying on phrasing rather than fact is the failure D7 exists to stop.
#
# This trigger is irreducibly textual — "did this turn hand a decision back?" has
# no mechanical ground truth the way a live subagent or a file size does. So the
# pattern is widened to the ways a person actually writes it, and, more
# importantly, trigger 5's message below now states what it really checked.
MACHINE_WAIT = re.compile(r"\b(?:waiting (?:on|for)|blocked (?:on|by))\b(?!\s+(?:you|the owner)\b)", re.I)
ASKED_USER = re.compile(
    r"(?:\?\s*$)"
    r"|\b(?:which do you want|your call|let me know|want me to|shall i|"
    r"should i|do you want|confirm before)\b"
    # Naming the blocker, in the forms people actually use.
    r"|\bwaiting (?:on|for)\b"
    r"|\bblocked (?:on|by)\b"
    r"|\bneeds? your\b"
    r"|\byour (?:go-?ahead|approval|decision|answer|sign-?off)\b"
    r"|\b(?:say|just say) (?:go|the word)\b"
    r"|\bcan(?:no|')t proceed\b"
    r"|\bawaiting\b",
    re.I,
)

# ------------------------------------------------------- trigger 4 (issue 4)
# Open plan items. Source of truth is RESUME's `### Plan` section — the same
# section resume_autoload.sh reads, and the one /checkpoint records the GOVERNING
# doc into. Reuse that contract rather than guessing plan filenames.
CLAIMS_DONE = re.compile(
    r"\b(?:all (?:tasks?|items?|steps?|work) (?:are |is )?(?:now )?(?:complete|done|finished)"
    r"|(?:the )?plan is (?:now )?(?:complete|done|fully implemented)"
    r"|everything (?:is )?(?:now )?(?:complete|done|finished)"
    r"|implementation (?:is )?complete"
    r"|nothing (?:else |further )?(?:is )?(?:left|remaining|outstanding))\b",
    re.I,
)


def _text(path):
    """A file's text, "" when it cannot be read."""
    try:
        with open(path, errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def _plan_files(resume=None):
    """Yield (path, body) for each plan document RESUME's `### Plan` names, in order (`resume`: another slot's).

    The ONE resolution of "the governing plan" (ccage_batches.plan_docs), shared by plan_open_items() (a count) and
    plan_boxes() (per-item judgement), so the two can never read different files. SLOT-AWARE: a slotted session
    (CCAGE_SLOT) owns RESUME.<slot>.md, and the plain file is another workstream's."""
    if not ccage_batches or not (resume or RESUME):
        return iter(())
    return ccage_batches.plan_docs(pathlib.Path(project), pathlib.Path(resume or RESUME), MAX_PLAN_REFS)


def plan_open_items():
    """(open_count, plan_path) for the governing plan, or (0, None).

    Counts unticked `- [ ]` boxes. A plan with NO checkboxes at all returns
    (0, path) — it is unstructured, so its completion is UNVERIFIABLE, and this
    guard must not manufacture a verdict from silence. That case is reported by
    the session-start autoloader, not blocked here."""
    for path, body in _plan_files() if ccage_batches else ():
        open_n = sum(1 for ln in re.findall(r"^[ \t]*-[ \t]*\[ \].*$", body, re.M)
                     if not ccage_batches.DEFERRED_ITEM.search(ln))
        if open_n:
            return open_n, path
    return 0, None


# ------------------------------------------------ trigger 0: THE PLAN'S STATE
# (2026-11-28). Every open box in the governing plan must be WORKED or CARRIED, on every
# stop, attended or not, whatever the reply says. Judged on STATE (the plan file, armed
# watchers, running agents), never on the reply's wording: every earlier version keyed on
# wording and was walked past on the day it was reported (rule-history.md).
#
# A box is CARRIED when its block holds `Carrier: <token>[, <token>...]` and one token is
# live. The block is the checkbox line plus its continuation lines, up to the next
# checkbox at the same or a lower indent (so a parent's block includes its nested boxes).
#   job <id>      an armed `ccage-watch` watcher whose condition holds <id> as a whole token
#                 AND a live in-session waiter naming <id> (see in_session_waiters)
#   agent <name>  a running background task (payload) or live subagent with that name
#   after <item>  that item is open and itself carried (chains followed; a cycle is uncarried)
#                 AND the item's own text names it
#   owner         this message names the item's id, a bare number as `item 3` (a reply is full of numbers).
#                 Until 21 Dec 2026 it also had to ask a question, which made sessions question an owner who
#                 was away, again and again.
#
# BOTH ADDITIONS ARE FROM 28 Nov 22:08-23:09 UTC, a session idle for an hour with the owner
# present (ARFC list 1.22; owner 23:25 'Stop idling. I thought we fixed this?'). (1) A watcher
# outlives the session but never WAKES it: it writes to RESUME and nothing else, so two jobs
# ended (22:24, 23:13) and sat unread while every `job` carrier looked live. What wakes a live
# session is one of its own background tasks ending, so a job carrier also needs that waiter.
# (2) An item workable since 20:47 was carried by `after 1.6`, an item it never depended on;
# the chain was live, so the stop passed. A dependency the item's own text never states is not
# a dependency the guard can trust.
CARRIER_LINE = re.compile(r"^[ \t]*Carrier:[ \t]*(.+?)[ \t]*$", re.I | re.M)
TOKEN_FORM = re.compile(r"^(job|agent|after)\s+(.+)$|^(owner)(?:\s+\(.*)?$", re.I)   # `owner (paused 5 Dec)` too
STATED_END = re.compile(r"\bends\s+(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?Z)")       # when a carried job ends


def _carrier_lines(block):
    """The `Carrier:` lines of a block; that of a ticked sub-item (deeper than its box) carries nothing."""
    ticked_at = None
    for ln in block.expandtabs(4).splitlines():
        if box := ccage_batches.CHECKBOX.match(ln):
            ticked_at = len(box.group(1)) if box.group(2) != " " else None
        elif (ticked_at is None or len(ln) - len(ln.lstrip()) <= ticked_at) and (m := CARRIER_LINE.match(ln)):
            yield m.group(1)


def _carrier_tokens(block):
    """(token, is it the rest of a bracket) of each `Carrier:` line in the block: `owner (paused, see chat)` is cut at its
    comma, and its second part names no carrier."""
    for line in _carrier_lines(block):
        depth = 0
        for tok in line.split(","):
            yield tok.strip(), depth > 0
            depth += tok.count("(") - tok.count(")")


def _norm_id(text):
    return re.sub(r"\s+", " ", text.strip().lower())


def plan_boxes():
    """(plan_path, boxes) for the first plan document with an open box, or (None, []).

    A box is ccage_batches.Box. Reuses _plan_files() (the one plan resolution)."""
    for path, body in _plan_files() if ccage_batches else ():
        boxes = ccage_batches.boxes_of(body)
        if any(b["open"] for b in boxes):
            return path, boxes
    return None, []


def armed_watch_conditions():
    """(conditions, verifiable): the condition text of every armed `ccage-watch` watcher.

    `ccage-watch list` reads the local watch dir only (no ssh). A DEAD row is not armed; a
    HELD row has no condition. If the command is absent, fails or times out the watchers
    cannot be read: verifiable is False and a `job` carrier is then taken as live and
    logged as such, because an unmeasurable condition must not manufacture a block."""
    if not ccage_watch_available():
        return [], False
    try:
        r = subprocess.run(["ccage-watch", "list"], capture_output=True, text=True,
                           timeout=WATCH_TIMEOUT_S, cwd=project if os.path.isdir(project) else None)
    except Exception:
        return [], False
    if r.returncode != 0:
        return [], False
    conds = []
    for ln in r.stdout.splitlines()[1:]:
        f = ln.split(None, 4)
        if len(f) == 5 and f[1] not in ("DEAD", "HELD"):
            conds.append(f[4])
    return conds, True


def in_session_waiters():
    """(texts, verifiable): one text per live background shell task of THIS session, its
    command plus its output so far; a `job <id>` carrier is waited on when one names <id>.

    Liveness comes from the Stop payload's running task list when Claude Code sends it (the
    authoritative source, as for agents), else from the task's output file having no
    terminal marker. The command comes from this transcript (bg_launches); a task started
    before /clear is not in it, so it is re-armed after a /clear (cheap, and the refusal says
    how). An unreadable transcript with no payload list: not verifiable, the carrier is taken
    as live and logged, because an unmeasurable condition must not manufacture a block."""
    launches = bg_launches()
    if isinstance(_bg, list):
        texts = []
        for t in _running:
            if t.get("type") in (TASK_KIND_SUBAGENT, TASK_KIND_TEAMMATE):
                continue
            tid = str(t.get("id") or "")
            cmd, path = (launches or {}).get(tid, ("", ""))
            body = _unfinished_body(path, time.time()) if path else None
            texts.append(" ".join([cmd, str(t.get("description") or ""),
                                   str(t.get("command") or ""), body or ""]))
        return texts, True
    if launches is None:
        return [], False
    now = time.time()
    texts = []
    for cmd, path in launches.values():
        body = _unfinished_body(path, now)
        if body is not None:
            texts.append(cmd + "\n" + body)
    return texts, True


def _names_job(text, job):
    """True if `text` holds job id `job` as a whole token (8946070 is not 89460700)."""
    return bool(re.search(r"(?<!\w)" + re.escape(job) + r"(?!\w)", text))


def _id_named(text, bid):
    """True if `text` names item id `bid` as a whole token (2.3 does not match 12.3 or 2.35)."""
    pat = r"\s*".join(re.escape(part) for part in bid.split(" "))
    return bool(re.search(r"(?<![\w.])" + pat + r"(?![\w]|\.\d)", text))


def judge_plan(boxes, *, running_names, message):
    """([(id, text)] uncarried, ["id:token", ...] carried, [note, ...], {(id, text), ...} idle) for the open boxes.

    Every carrier that is written and refused has a note saying why, so the refusal names the remedy and not just
    the item: without one, `job 618` with no watcher and an owner's item named by its content alone were sent back
    with nothing to act on (22 Dec 2026).

    `idle` are the uncarried items nobody can work now all the same: the owner's, not named in this reply; a watched
    job's, with no waiter; and what comes after either. Not one whose `after` item is ticked. In doubt an item is work."""
    by_id = {_norm_id(b["id"]): b for b in boxes}
    conds, watch_ok = armed_watch_conditions()
    waiters, wait_ok = in_session_waiters()
    names = {_norm_id(n) for n in running_names}
    cache = {}
    notes = []
    idle, ready = set(), set()              # by line number: two boxes may read as one id

    def live_token(box, tok, bracketed, visiting):
        def refuse(code, why, waits=False):
            if waits:
                idle.add(box["under"][0])
            notes.append((box["id"], code, "%s: %s" % (box["id"], why)))
            return False

        m = TOKEN_FORM.match(tok)
        if not m:
            return not (bracketed or STATED_END.match(tok)) and refuse(
                "form:" + tok.replace(" ", "_"), "`%s` is none of the forms below" % tok)
        kind = (m.group(1) or m.group(3)).lower()
        arg = (m.group(2) or "").strip()
        # The name or id is the first word; what follows is a note (`agent disk-b2 (dispatched today)`). An `after`
        # target keeps a nested id's `(a)` part (`after 2 (a)`), the form plan_boxes gives nested boxes.
        nested = re.match(r"\S+(?:\s+\([A-Za-z0-9]+\))?", arg) if kind == "after" else None
        arg = nested.group(0) if nested else (arg.split() or [""])[0]
        if kind == "job":
            # Both are looked at, so one refusal names all that is missing.
            live = True
            if watch_ok and not any(_names_job(c, arg) for c in conds):
                live = refuse("nowatcher:" + arg, "job %s has no armed watcher naming it (`ccage-watch arm --cond "
                              "'<a command that names %s and exits 0 when it is done>'`)" % (arg, arg))
            if wait_ok and not any(_names_job(w, arg) for w in waiters):
                live = refuse("nowaiter:" + arg, "job %s has no live in-session waiter naming it (nothing "
                              "wakes this session when it ends)" % arg, waits=live)
            return live
        if kind == "agent":
            return _norm_id(arg) in names or refuse(
                "notrunning:" + arg, "no worker named %s is at work (finished, stopped, or known by another name)" % arg)
        if kind == "after":
            target = by_id.get(_norm_id(arg))
            pair = "%s>%s" % (box["id"], target["id"] if target else arg)
            if not target:
                return refuse("noitem:" + pair, "'after %s' names no item of the plan" % arg)
            if not target["open"]:
                ready.add(box["under"][0])
                return refuse("closed:" + pair, "'after %s' waits for an item that is ticked, so it can be worked now"
                              % target["id"])
            # (A parent naming its own nested box needs no exemption: the parent's block holds
            # that box's Carrier lines, so it is carried whenever the nested box is.)
            if not _id_named(CARRIER_LINE.sub("", box["block"]), target["id"]):
                return refuse("unstated:" + pair, "'after %s' is not stated anywhere in the item's own text" % target["id"])
            return bool(carried(target, visiting)) or refuse(
                "uncarried:" + pair, "'after %s' waits for an item that nothing carries itself" % target["id"],
                waits=target["under"][0] in idle - ready)
        bid = box["id"].lower()                                         # owner
        name = "item " + bid if bid.isdigit() else bid
        return _id_named(message.lower(), name) or refuse(
            "unnamed:" + box["id"], "carried by the owner, and this message does not name it to them: write `%s` on its "
            "line" % (name if bid.isdigit() else box["id"]), waits=True)

    def carried(box, visiting=()):
        key = _norm_id(box["id"])
        if key in visiting:
            return None                                                 # cycle: uncarried
        if key in cache:
            return cache[key]
        live = next((tok for tok, bracketed in _carrier_tokens(box["block"])
                     if live_token(box, tok, bracketed, visiting + (key,))), None)
        if not visiting:
            cache[key] = live
        return live

    uncarried, carried_ok = [], []
    for b in boxes:
        if not b["open"]:
            continue
        tok = carried(b)
        if tok:
            carried_ok.append("%s:%s" % (b["id"], tok.replace(" ", "_")))
        else:
            uncarried.append((b["id"], b["text"]))
    # Only a refusal that left its item uncarried explains anything; one on an item another
    # token carries is noise. A nested box's refusal also explains its uncarried parent.
    open_ids = {_norm_id(i) for i, _t in uncarried}
    kept = [(code, text) for bid, code, text in notes
            if _norm_id(bid) in open_ids]
    # What merely follows from another item comes last: the refusal shows only the first few.
    return (uncarried, carried_ok, sorted(dict.fromkeys(kept), key=lambda n: n[0].startswith("uncarried:")),
            {(b["id"], b["text"]) for b in boxes if b["under"][0] in idle - ready})


# ------------------------------------------------------- trigger 3 (issue 5)
# A promise of later notification with no watcher armed. Inert until ccage-watch
# exists — blocking on an unbuildable remedy would just burn the counter.
PROMISED_LATER = re.compile(
    r"\b(?:i(?:'| wi)?ll (?:let you know|notify you|tell you|report back)"
    r"|you(?:'| wi)?ll (?:get|receive) (?:a )?notif"
    r"|(?:it|this|the job|the run) (?:is |keeps )?running in the background"
    r"|i(?:'| wi)?ll check back)\b",
    re.I,
)


def watcher_armed():
    import glob
    return bool(glob.glob(os.path.join(config, "watch", "*.json")))


def ccage_watch_available():
    for d in os.environ.get("PATH", "").split(os.pathsep):
        cand = os.path.join(d, "ccage-watch")
        if os.path.isfile(cand) and os.access(cand, os.X_OK):
            return True
    return False


# The harness keys its scratch dirs on the session id the PROCESS launched
# with, exported as CLAUDE_CODE_SESSION_ID; /clear rotates the transcript's
# session_id but not this one. MEASURED 2026-08-16: transcript ad2baf5d wrote
# every background job under 425d989b/tasks, so keying on the payload id read
# a directory that never existed and reported "no jobs" for a 14-hour run.
def launch_session_id():
    return os.environ.get("CLAUDE_CODE_SESSION_ID") or session_id


# THE TWO SCRATCH DIRS ARE KEYED DIFFERENTLY, AND ASSUMING OTHERWISE IS THE
# SAME BUG AGAIN (measured 2026-08-16, on the session this whole design came
# from). Under /tmp/claude-<uid>/<slug>/:
#   <LAUNCH id>/tasks/       harness background jobs   -- process-lifetime key
#   <CURRENT id>/scratchpad/ the session's own files   -- rotates on /clear
# On the 2026-08-15 session: tasks/ existed ONLY under 425d989b (the launch
# id), while the scratchpad holding flow_entry_rule_v2.log -- the detached run
# that landed at 23:48 with nobody to read it -- was under ad2baf5d (the
# current id). 425d989b's own scratchpad held only files from its own working
# period, hours stale. Reading the launch scratchpad therefore misses exactly
# the log this feature exists to notice, and misses it SILENTLY.
def _scratch_root(sid):
    return os.path.join(tempfile.gettempdir(), "claude-%d" % os.getuid(),
                        slug, sid)


# An orphan from a long-dead run must not resurrect: the exit marker decides
# liveness, and this only stops an ancient unmarked file counting forever.
STALE_JOB_S = _setting("CCAGE_STOPGUARD_STALE_JOB_S", 86400)
# Cap the snapshot so a scratchpad full of artifacts cannot bloat the record.
MAX_SNAPSHOT = _setting("CCAGE_STOPGUARD_MAX_SNAPSHOT", 200)


def live_background_jobs():
    """Background Bash jobs this session started that have not reported an exit.

    Correction B (2026-08-10) asked for a FACT -- "a background job is running
    and no watcher is armed" -- and what shipped keyed on a promise PHRASE
    instead, so a turn that ends silently over a live job fired nothing. That is
    a D7 violation inside the guard family that produced D7, and it was recorded
    as a known limit on 2026-08-13 rather than fixed. This is the fix.

    The fact is on disk: the harness writes each backgrounded job to
    <scratchpad>/tasks/<id>.output and appends a literal `[exited with code N]`
    when it finishes. Fail-open: no tasks dir, or an unreadable one, returns []
    -- an unmeasurable condition must never manufacture a block."""
    # MEASURED 2026-08-16, live in this setup's own session: the tasks dir
    # accumulates <id>.output files for calls that are not background jobs, and
    # two sat at 0 bytes with no exit marker while the guard announced
    # "1 background job still running" with nothing running. A file never
    # written to is not evidence of a job.
    #
    # STATED LIMIT, corrected 2026-08-16 after it was found to overclaim: a job
    # that has not written yet is invisible to THIS trigger, and it is caught
    # later only IF IT EVER WRITES ANYTHING — job_snapshot() records it and the
    # watcher compares sizes, but a job whose output stays at 0 bytes for its
    # whole life reads 0->0 on every sample and is indistinguishable from a dead
    # entry (it also ages out of the snapshot after STALE_JOB_S, since an
    # unwritten file's mtime never advances). That is a real hole in the
    # observation channel, not a solved problem. The trade is deliberate: a
    # false "still running" makes the supervisor sit silent in exactly the case
    # it exists for, which is worse than missing a job that has produced nothing.
    return [i for i, body, _path in _unfinished_task_outputs() if body.strip()]


def detached_logs():
    """(path, size) for everything under this session's scratchpad.

    A `setsid nohup … > log` job — this project's normal pattern for a long
    run — creates no tasks/*.output at all, so the harness records nothing
    about it. Growth between two samples is the only available evidence, and
    two samples need two moments: this hook takes one, ccage-auto compares.
    Fail-open: an unreadable scratchpad returns [] and nothing is claimed."""
    out = []
    sp = os.path.join(_scratch_root(session_id), "scratchpad")
    try:
        names = sorted(os.listdir(sp))[:MAX_SNAPSHOT]
    except OSError:
        return []
    for name in names:
        p = os.path.join(sp, name)
        try:
            st = os.stat(p)
        except OSError:
            continue
        if st.st_size and not os.path.isdir(p):
            out.append((p, st.st_size))
    return out


# ------------------------------------------------------- trigger 5 (attended)
# Tasks still open. The task list is NOT persisted anywhere readable (the
# tasks/ dirs are empty), so reconstruct it from this session's own transcript:
# TaskCreate results carry "Task #N created", TaskUpdate inputs carry the status
# changes. Last status wins; anything never updated is still pending. Only a TaskCreate's own result counts: a test
# file printed with those words in it was one open task (22 Dec 2026).
def open_task_count():
    created, status, creators = set(), {}, set()
    try:
        with open(TRANSCRIPT, errors="replace") as f:
            for line in f:
                if "Task" not in line:
                    continue
                content = ((_row(line) or {}).get("message") or {}).get("content")
                if not isinstance(content, list):
                    continue
                for c in content:
                    if not isinstance(c, dict):
                        continue
                    if c.get("type") == "tool_use" and c.get("name") == "TaskCreate":
                        creators.add(c.get("id"))
                    elif c.get("type") == "tool_use" and c.get("name") == "TaskUpdate":
                        inp = c.get("input") or {}
                        if inp.get("taskId") and inp.get("status"):
                            status[str(inp["taskId"])] = str(inp["status"])
                    elif c.get("type") == "tool_result" and c.get("tool_use_id") in creators:
                        for m in re.finditer(r"Task #(\d+) created",
                                             json.dumps(c.get("content"))):
                            created.add(m.group(1))
    except OSError:
        return 0
    return sum(1 for t in created
               if status.get(t, "pending") in ("pending", "in_progress"))


tail = last_msg[-TAIL_CHARS:] if last_msg else ""
# A question with the recommendation behind it does not end in its question mark (12 refusals in the month to 22 Dec 2026).
asked = bool(ASKED_USER.search(tail) or ccage_typed is not None and ccage_typed.closing_question(last_msg))
committed = bool(COMMIT.search(tail)) and not asked

# WHAT IS STILL RUNNING: the payload's own list is ground truth; disk inference is
# the fallback. Claude Code (>= 2.1.145) tells every Stop hook exactly which
# background tasks are running, so guessing from transcript mtimes and job-output
# files is only for a client that does not send the field. The guess was wrong
# twice on 2026-10-05: a subagent that had finished still had a transcript touched
# inside LIVE_WINDOW_S, and the guard announced it as running. `[]` is an answer
# ("nothing is running"), not an absence -- only a missing/non-list field falls
# back. Subagents feed the shape-B trigger, every other task kind feeds the
# unarmed-watcher trigger, mirroring the two disk sources they replace.
_bg = p.get("background_tasks")
if isinstance(_bg, list):
    SRC = "payload"
    _running = [t for t in _bg
                if isinstance(t, dict) and t.get("status") == TASK_RUNNING]
    agents = [str(t.get("id")) for t in _running
              if t.get("type") == TASK_KIND_SUBAGENT]
    # any status: the payload's teammate entries say nothing reliable about it
    if any(isinstance(t, dict) and t.get("type") == TASK_KIND_TEAMMATE for t in _bg):
        agents += [wid for wid, _ in working_workers() if wid not in agents]
    jobs = [str(t.get("id")) for t in _running
            if t.get("type") not in (TASK_KIND_SUBAGENT, TASK_KIND_TEAMMATE)
            and not SELF_WAKE.fullmatch(str(t.get("command") or ""))]
    KINDS = ",".join("%s:%d" % kv for kv in sorted(
        collections.Counter(str(t.get("type")) for t in _running).items())) or "none"
else:
    SRC = "inference"
    KINDS = "unknown"
    agents = live_agents()
    jobs = live_background_jobs()

LOG_PATH = os.path.join(config, "stop_continuation_guard.log")
# The plan-state judgement (filled in below, after the mode-off check) is logged on EVERY
# decision, allows included.
CARRIED_LOG, UNCARRIED, CARRIER_NOTES = [], [], []
# The batch judgement (below, "THE BATCH IN HAND"): the plan's current batch, this session's own (a list may use a name
# twice) and its name, whether the plan has moved on from it, whether this session has to follow, the open items that
# wait for another batch, and those the plan has given no batch. IDLE: the uncarried items nobody can work now (judge_plan).
# WORK_LEFT: what can be worked in any batch, uncarried items and batches that name none. LATER_NOTES: WAITING's own.
CURRENT, OWN, OWN_NAME, MOVED, LEFT, WAITING, STRAYS = None, [], "-", False, False, [], []
IDLE, WORK_LEFT, LATER_NOTES = set(), [], []


def append_log(line):
    """Keep the last LOG_LINES lines of the guard's decision log. Fail-open."""
    try:
        prev = open(LOG_PATH).read().splitlines() if os.path.exists(LOG_PATH) else []
        prev = prev[max(0, len(prev) - (LOG_LINES - 1)):]
        open(LOG_PATH, "w").write("\n".join(prev + [line]) + "\n")
    except OSError:
        pass


if ccage_batches is None:
    append_log("%s %s PLAN-READER-MISSING lib/ccage_batches.py not found beside the hook; no plan is judged. "
               "Re-run install.sh" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper()))
for _w in _SETTING_WARNINGS:
    append_log("%s %s %s" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), _w))


def log_decision(verdict, path):
    """One line per stop, allow included. A log that only recorded refusals made
    the false "still running" of 2026-10-05 undiagnosable: the allows around it
    left no trace of what the guard had believed. `src` says whether the running
    set came from the payload or from disk inference. `kinds` counts the running
    tasks by their payload type: on 2026-11-22 "jobs=5" with nothing running
    was five idle agent-team teammates, and no field said so."""
    append_log("%s %s DECISION=%s path=%s src=%s agents=%d jobs=%d kinds=%s "
               "stop_hook_active=%d batch=%s later=%s refused=%s carried=%s uncarried=%s" % (
        time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), verdict, path, SRC,
        len(agents), len(jobs), KINDS, int(bool(p.get("stop_hook_active"))),
        "%s/%s" % (OWN_NAME, CURRENT.name if CURRENT else "-"), ",".join(u[0] + "(waits)" * (u in IDLE) for u in WAITING) or "-",
        ";".join(c for c, _t in CARRIER_NOTES) or "-",
        ";".join(CARRIED_LOG) or "-", ",".join(i for i, _t in UNCARRIED) or "-"))


# Every stop, allow or block. A record that only appeared on refusals would be
# missing in exactly the cases the supervisor exists to catch.
write_parked()

# The refusal kill switch, applied AFTER the record is written (see the note
# where this check used to live).
if MODE == "off":
    log_decision("allow", "mode-off")
    allow()

if only_refreshed_cache():
    log_decision("allow", "cache-refresh")
    allow()

# `stop_hook_active` is LOGGED, NEVER OBEYED (2026-11-28). The platform sets it when ANY Stop
# hook blocked the previous stop and does not say which; obeying it let open_item_guard or
# report_gap_guard switch THIS guard off for the re-stop (28 Nov 20:00:40 and 20:12:00,
# `allow path=stop-hook-active`, with 14 plan items open). Anti-loop is this guard's own
# counter, below: it counts only its own blocks and resets when real work happened.

# Plan state, judged on every stop (see trigger 0 above).
_plan_path, _boxes = plan_boxes()
if _boxes:
    _names = [str(t.get(k)) for t in (_bg if isinstance(_bg, list) else [])
              if isinstance(t, dict) and t.get("status") == TASK_RUNNING
              and t.get("type") != TASK_KIND_TEAMMATE     # idle ones too are "running"; those at work come from disk, below
              for k in ("name", "id", "description", "agent_type") if t.get(k)]
    if not isinstance(_bg, list):
        _names += live_agents()
    _names += working_agent_names()
    UNCARRIED, CARRIED_LOG, CARRIER_NOTES, IDLE = judge_plan(
        _boxes, running_names=_names, message=last_msg)

# ------------------------------------------------ THE BATCH IN HAND
# Owner, 21 Dec 2026: "Whenever I ask you to do a lot of work, it ends up in a disaster ... you will work on similar items
# in one session, do clear, then work on next", and, when that had not been followed, "Is there a flaw in this process?"
# There was: that evening the check above sent a session OUT of its batch, 14 refusals over the open items of any batch,
# and nothing saw it take up another one. So where the plan lists batches (lib/ccage_batches.py):
#   1. an item of a batch that is not this session's waits its turn: not refused, and not counted as carried;
#   2. a session keeps the batch it began with; once the plan's current one is another, the stop asks for /checkpoint;
#   3. a batch that only waits, while another has work, is closed; where none has, every item is judged as before;
#   4. a batch of several items says the one result they give.
# A batch whose line names no box is prose, and only rule 2 can judge it. No batch lines: judged as before.
def transcript_names(name):
    """True if a tool call of this session names `name`: one that never opened the plan did not move it on."""
    try:
        with open(TRANSCRIPT, errors="replace") as f:
            return any('"tool_use"' in line and name in line for line in f)
    except OSError:
        return False


_pile = ccage_batches.governing(itertools.chain(_plan_files(), [(RESUME, _text(RESUME))])) if ccage_batches else None
if _pile and _pile.current:
    CURRENT = _pile.current
    _began = ccage_batches.session_batch(state_dir, session_id)
    if _began is None:                          # open since before this rule, or the list is new
        ccage_batches.record_batch(state_dir, session_id, _pile)
        _began = _pile.key(CURRENT)
    OWN_NAME = _began[1]
    OWN = [b for b in _pile.batches if _began == _pile.key(b) and not b.finished]
    MOVED = _began != _pile.key(CURRENT)
    # Another session may have moved it, while the owner talks to this one. Unattended, a stop here would be for good.
    LEFT = MOVED and (AUTONOMOUS and not ATTENDED or transcript_names(os.path.basename(_pile.path)))
    if _pile.path == _plan_path:
        def _in(batches):
            return {(b["id"], b["text"]) for b in _boxes if any(o.holds(b) for o in batches)}

        _own = _in(OWN)
        _placed = _in([b for b in _pile.batches if not b.finished]) - _own
        # Told apart only where the batch in hand names its items: in a prose list an unnamed item may be this batch's.
        if any(b.items for b in (_pile.batches if LEFT else OWN)):
            STRAYS = [u[0] for u in UNCARRIED if u not in _own and u not in _placed]
        # NOTHING TO WORK IN ANY BATCH (autocast-private, 22 Dec 2026 16:47 and 16:49 UTC): the later items, the owner's and
        # a watched job's, were called work, and the session was cleared twice into nothing to do. Where nobody can work
        # anything, a refusal over this session's own items names the later ones with them; rule 3 (below) has the rest.
        WORK_LEFT = ([u[0] for u in UNCARRIED if u not in IDLE]
                     + ["batch " + b.name for b in _pile.batches if not (b.finished or b.items)])
        _later = [u for u in UNCARRIED if u in _placed]
        if WORK_LEFT or MOVED or len(_later) == len(UNCARRIED):
            WAITING = _later
            UNCARRIED = [u for u in UNCARRIED if u not in _placed]
            LATER_NOTES = [n for n in CARRIER_NOTES if any(n[1].startswith(i + ":") for i, _t in WAITING)]
            CARRIER_NOTES = [n for n in CARRIER_NOTES if n not in LATER_NOTES]


# ------------------------------------------------ THE ORDER OF THE BATCHES
# Owner, 22 Dec 2026 ("The order of the plan is fixed"): a session swapped two batches, and notes were shown without the
# pictures that the first of them was to make. Asked here, before the hand-over at a checkpoint lets a stop through.
def wrote(path):
    """True if this session wrote the file, or named it to a worker: one that only read it is not asked for another's change."""
    name = os.path.basename(path)
    try:
        if ccage_typed.last_write_at(pathlib.Path(TRANSCRIPT), pathlib.Path(path)):
            return True
        with open(TRANSCRIPT, errors="replace") as f:
            rows = [_row(line) or {} for line in f if '"tool_use"' in line and name in line]
    except OSError:
        return False
    return any(isinstance(b, dict) and b.get("name") in ("Agent", "Task", "SendMessage") and name in json.dumps(b.get("input"))
               for row in rows for b in ((row.get("message") or {}).get("content") or []))


def order_refusal():
    """What is wrong with the order of the plan's batches since the last stop, "" when nothing is. Every change is logged."""
    others = sorted(set(glob.glob(os.path.join(glob.escape(project), "RESUME*.md"))) - {RESUME})
    docs = [d for d in itertools.chain(_plan_files(), [(RESUME, _text(RESUME))]) if d[1]]
    mine = {path for path, _ in docs}
    elsewhere = [d for r in others for d in itertools.chain(_plan_files(r), [(r, _text(r))]) if d[0] not in mine]
    histories = [_text(f) for f in glob.glob(os.path.join(glob.escape(project), "HISTORY*.md"))] + [
        body for path, body in docs + elsewhere if os.path.basename(path).startswith("RESUME")]
    # Beside the config folders, as each slot has its own; not under the home folder by name, so a test keeps to its own.
    home = pathlib.Path(os.path.realpath(config)).parent
    order = ccage_batches.Order.load(home / ".local/state/ccage/order" / (slug + ".json"))
    ccage_batches.check_order(
        order, docs, elsewhere, histories, touched=wrote,
        quote=ccage_typed.OwnerWords(pathlib.Path(config), project).quote)
    for word, lines in (("ORDER-PASSED", order.passed), ("ORDER-REFUSED", order.refused)):
        for line in lines:
            append_log("%s %s %s %s" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), word, line))
    order.save()
    return ccage_batches.order_refusal(order)


ORDER = ""
if ccage_batches and ccage_typed and project:
    try:
        ORDER = order_refusal()
    except (OSError, ValueError, KeyError, TypeError) as exc:       # a store nobody can read or write holds nobody
        append_log("%s %s ORDER-UNREAD %r" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), exc))
# This reply lists an item for the owner, so it does not claim the plan is done, as one that asks does not.
OWNER_LISTED = any(c.split(":", 1)[1].lower().startswith("owner") for c in CARRIED_LOG)

reason = None
open_items, plan_path = (plan_open_items() if CLAIMS_DONE.search(tail) and not (asked or OWNER_LISTED)
                         else (0, None))

# A CHECKPOINT HAND-OVER IS NOT IDLING (28 Nov 2026 ~21:05 UTC): the auto-checkpoint asks the
# session to update RESUME, print CHECKPOINTED and stop, and ccage-auto then clears and resumes
# from RESUME at once, so the open items are carried by the next context. Without this the guard
# refused that stop over workable items and would fight every overnight checkpoint. Ground truth,
# not wording alone: the reply ENDS with the token AND RESUME was written within the window.
CHECKPOINT_WINDOW_S = _setting("CCAGE_STOPGUARD_CHECKPOINT_WINDOW_S", 600)
try:
    _resume_age = time.time() - os.path.getmtime(RESUME) if RESUME else None
except OSError:
    _resume_age = None
# The token is ccage-auto's own setting (CCAGE_AUTOCK_SENTINEL, default SENTINEL_DEFAULT there), read
# here with the same default so the two cannot drift: a renamed sentinel must not make the guard fight
# every checkpoint again.
CHECKPOINT_TOKEN = os.environ.get("CCAGE_AUTOCK_SENTINEL") or "CHECKPOINTED"
# Said in words it counts as well ("safe to /clear"): ccage-auto clears on them since 0.35.2.
_saved = (re.search(r"(?m)^\s*" + re.escape(CHECKPOINT_TOKEN) + r"\s*$", tail[-200:])
          or ccage_typed is not None and ccage_typed.says_checkpointed(last_msg, CHECKPOINT_TOKEN))
FINAL_MARKER = ".ccage-session-done" + SLOT_SUFFIX


# AN INDEPENDENT CHECK AT EACH CHECKPOINT (owner, 22 Dec 2026, "Every session gets an independent check at each
# checkpoint"): its line for the owner stands in the closing reply, as printed. The checkpoint skill's last step makes it;
# asked for here once, where the reply came without it. A second stop goes through: a session that cannot check still saves.
CHECK_ASKED = os.path.join(state_dir, session_id + ".checkasked")       # written where the refusal is given, below


def check_refusal():
    if not (_saved and ccage_check):
        return ""
    missing = ccage_check.line_missing(pathlib.Path(config), session_id, last_msg, transcript=pathlib.Path(TRANSCRIPT))
    try:
        asked_before = time.time() - os.path.getmtime(CHECK_ASKED) <= CHECKPOINT_WINDOW_S
    except OSError:
        asked_before = False
    append_log("%s %s CHECK-LINE %s%s" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), missing or "carried",
                                          " (asked before, let through)" if missing and asked_before else ""))
    if not missing or asked_before:
        return ""
    return ("This closing reply lacks the independent check of the session: %s.\nDO NOW: run `bash "
            "\"${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/checkpoint/checkpoint-init.sh\" check` (up to 90 s), copy the line it prints "
            "into the reply word for word, and end as before." % missing)


CHECK = check_refusal()
# `--final` closes the session for good, and with it every batch that is still to come. Refused while anything can be
# worked, unless the owner is here: it may be they who asked for it.
STOOD_DOWN = bool(WAITING and WORK_LEFT and AUTONOMOUS and not ATTENDED and os.path.exists(os.path.join(project, FINAL_MARKER)))
HANDED_OVER = ((UNCARRIED or OWNER_LISTED or CURRENT or agents) and _saved and not STOOD_DOWN
               and _resume_age is not None and _resume_age <= CHECKPOINT_WINDOW_S)


def only_waits():
    """True if jobs alone, and what comes after them, are left of the plan."""
    return bool(_boxes and not UNCARRIED and not WAITING and CARRIED_LOG and not agents
                and all(c.split(":", 1)[1].lower().startswith(("job", "after")) for c in CARRIED_LOG))


def other_sessions_wait(record):
    """True if the wait on record is that of another session of this folder, still open: a script's `claude -p` run or a
    second window ended it otherwise, and an idle session writes no new one."""
    return record.get("session") not in (None, session_id) and record["session"] in ccage_typed.open_elsewhere(pathlib.Path(config))


def read_wait():
    """The wait on record (ccage_typed.waiting_record), {} when there is none that can be read."""
    try:
        record = json.loads(ccage_typed.waiting_record(config, project, SLOT).read_text())
    except (OSError, ValueError):
        return {}
    return record if isinstance(record, dict) else {}


def end_wait():
    """There is work again, so the next wait begins anew."""
    if ccage_typed and project and not other_sessions_wait(read_wait()):
        try:
            os.remove(ccage_typed.waiting_record(config, project, SLOT))
        except OSError:
            pass


if HANDED_OVER and not (ORDER or CHECK):
    if not only_waits():
        end_wait()
    log_decision("allow", "checkpoint-handover")
    if LEFT:            # saved: if nobody clears it (no ccage-auto), it may go on with the batch it was sent to
        ccage_batches.record_batch(state_dir, session_id, _pile)
    allow()
open_tasks = 0
kind = ""               # the log's word for the reason, always set beside it


def place_strays():
    """What to do with the open items no batch holds; "" when there are none."""
    if not STRAYS:
        return ""
    return ("%s in no open batch: write each into one, a new batch at the end of the list unless the owner put it first (it then "
            "waits its turn). " % (", ".join(STRAYS[:MAX_UNCARRIED_SHOWN]) + (" is" if len(STRAYS) == 1 else " are")))


def uncarried_refusal(items, notes):
    """The refusal over open `items` that nothing carries, with the reasons their carriers were refused."""
    all_idle = all(u in IDLE for u in items)
    shown = len(items) if all_idle else MAX_UNCARRIED_SHOWN     # each is put right by its own line: all in one go
    return (
        "The governing plan (%s) has %d open item(s) that nothing carries:\n%s%s\n%s"
        "DO NOW: %sIf a job, a worker, an earlier item or a decision only the "
        "owner can take truly carries one, write that in its `Carrier:` line (job <id> with an "
        "armed watcher AND a live in-session waiter: a background shell loop started this "
        "session that names the job id and ends when the job leaves the queue; agent <name>; "
        "after <item>, with the dependence stated in the item's own text; owner, with the "
        "item named in this message for them, a bare number as `item 3`, and a question only "
        "if they are here).%s"
        % (os.path.basename(_plan_path), len(items),
           "\n".join("  %s: %s" % (i, t[len(i):].lstrip()[:UNCARRIED_TEXT_CHARS] if t.startswith(i)
                                   else t[:UNCARRIED_TEXT_CHARS]) for i, t in items[:shown]),
           "\n  ... and %d more" % (len(items) - shown) if len(items) > shown else "",
           "Carriers refused:\n%s\n" % "\n".join("  " + n[1] for n in notes[:len(notes) if all_idle else shown])
           if notes else "",
           place_strays() if len(STRAYS) == len(items)
           else "none of them can be worked now, so only put right what each carrier lacks. " + place_strays() if all_idle
           else "work those of batch %s. %s" % (OWN_NAME, place_strays()) if STRAYS else "work them. ",
           "" if all_idle or len(STRAYS) == len(items) else " An item with no live carrier is workable work, and "
           "ending the turn over it is the failure this refuses."))


_shapeless = None if MOVED else next((b for b in OWN if b.lacks_result()), None)
if STOOD_DOWN:
    kind = "BATCHES_LEFT_BEHIND"
    reason = (
        "This session is marked done (/checkpoint --final), which stops the work for good, and there is still work to "
        "do: %s.\nDO NOW: run a plain /checkpoint. It takes the mark away, and the work goes on in a fresh context."
        % ", ".join(WORK_LEFT[:MAX_UNCARRIED_SHOWN]))
elif LEFT and not agents:       # with a worker still running, its result is read first
    kind = "BATCH_LEFT"
    reason = (
        "One batch a session. This session's was batch %s, %s; the plan's current one is batch %s, and that starts in a "
        "fresh context.\nDO NOW: do nothing more of batch %s here. %sBring RESUME up to date, with batch %s first under "
        "### Next and any question that is still with the owner, and run /checkpoint."
        % (OWN_NAME, "and another now stands before it" if OWN else "which is finished", CURRENT.name, CURRENT.name,
           place_strays(), CURRENT.name))
elif UNCARRIED:
    kind = "PLAN_ITEM_UNCARRIED"
    reason = uncarried_refusal(UNCARRIED, CARRIER_NOTES)
    if _shapeless:
        reason += "\n" + ccage_batches.result_missing(_shapeless)
elif open_items:
    kind = "PLAN_ITEMS_OPEN"
    # Ground truth beats a claim: the plan on disk says otherwise.
    reason = (
        "Your final message claims the work is complete, but the governing plan "
        "(%s) still has %d unticked item(s).\n"
        "DO NOW: either do them, or tick them off with the evidence that they are "
        "done, or state explicitly which are deferred and why — a deferral declared "
        "out loud is fine; a silently dropped item is the failure this exists to "
        "catch. Then stopping is correct and this will allow it.\n"
        "EVIDENCE, not recollection: run the verification command and show its "
        "output before ticking anything (`verification-before-completion` skill). "
        "Five shipped bugs got past tests their own author called green."
        % (os.path.basename(plan_path), open_items)
    )
# SHAPE B EXEMPTION, serial gate. MEASURED 2026-08-12: this trigger fired
# EIGHT times in one session while it was correctly sitting out a
# deliberately SERIAL evidence gate -- a research-report gate whose whole
# design forbids drafting until it closes. That is a legitimate reason to
# idle, not the failure this file exists to catch, and ground truth alone
# (live subagent transcripts) cannot tell the two apart -- both look like
# "subagents running, root doing nothing." The repeated pressure contributed
# to a rushed draft.
#
# So shape B can be told, out loud, "this wait is serial by design": touch
# <config>/projects/<slug>/<session_id>/serial-gate and this trigger stands
# down for SERIAL_GATE_WINDOW_S. Freshness-gated for the same reason
# LIVE_WINDOW_S is -- an un-refreshed marker from a wait that is long over
# must decay back to the default behaviour, not sit there disabling the
# guard forever.
#
# The message names what is really checked (2026-12-15). It used to ask for "there
# genuinely is none, naming what each worker must return", which ASKED_USER does
# not match ("waiting on X" is what it matches), and it called turns that had
# done work empty: 5 blocks in a row on 2026-12-14 and more on 2026-12-15, each
# on a reply that said exactly what the message asked for.
elif agents and not asked and not serial_gate_active():
    kind = "AGENTS_IDLE"
    reason = (
        "You are ending this turn with %d subagent(s) still running (%s).\n"
        "Their completion will re-invoke you, so this is not a deadlock — it is a "
        "SERIALISATION: the window while they work is being spent idle, turning a "
        "parallel plan into a sequential one.\n"
        "DO NOW: identify work%s that does NOT depend on their output and do it. If "
        "there genuinely is none, end the reply with one line of this form, then stop:\n"
        "  Waiting on <worker>, which must return <what you need from it>.\n"
        "For a long wait with several turns in it, declare it once instead:\n"
        "  touch %s\n"
        "That holds for %d minutes, then this check returns."
        % (len(agents), ", ".join(agents[:4]), " of batch %s" % OWN_NAME if CURRENT else "",
           shlex.quote(serial_gate_path()), SERIAL_GATE_WINDOW_S // 60)
    )
elif ((PROMISED_LATER.search(tail) or jobs)
        and not watcher_armed() and ccage_watch_available()):
    kind = "UNARMED_PROMISE"
    # Issue 5 is inert without this: a watcher that survives the session is
    # useless if the session never arms one, and arming is exactly the kind of
    # judgment call that has failed every time it was left to judgment.
    #
    # TWO WAYS IN, and the second is the one Correction B actually asked for.
    # The phrase match catches a stated promise; `live_background_jobs()` catches
    # the FACT, so a turn that ends silently over a running job no longer slips
    # through. Keying only on wording is the D7 failure both foreground guards
    # were walked past on — recorded as a known limit 2026-08-13, fixed here.
    _jobs = jobs
    reason = (
        "You are ending this turn with %s, and NO watcher is armed.\n"
        "Measured: an in-harness background watcher is killed 50-131s after the "
        "session ends, so anything you are counting on to finish afterwards "
        "silently evaporates and the user returns hours later to nothing.\n"
        "DO NOW: arm one — `ccage-watch arm --cond '<cmd, exit 0 = done>' --note "
        "'<what this bridges>'` — which survives the session and writes the outcome "
        "into RESUME for the next one. Or withdraw the promise and record the "
        "handoff in RESUME '### Next' yourself. Do not leave it implicit."
        % ("%d background job(s) still running (%s)"
           % (len(_jobs), ", ".join(_jobs[:3])) if _jobs
           else "a promise that something happens after this turn")
    )
elif committed:
    kind = "UNKEPT_INTENT"
    # The rationale must match the mode it is delivered in. This trigger fires in
    # BOTH (2026-08-11), but the text said "during an autonomous run there is
    # nobody to prompt you to continue" — plainly false when a user is sitting
    # there, and a guard that states something the reader can see is untrue
    # teaches that its reasons are boilerplate. Caught by the one test that still
    # asserted the pre-2026-08-11 behaviour, which is itself the tell.
    why = ("During an autonomous run there is nobody to prompt you to continue."
           if AUTONOMOUS else
           "Stating an action and then stopping leaves the user to re-ask for "
           "what you already said you would do.")
    reason = (
        "Your final message states an action you were about to take, and then the "
        f"turn ended without taking it. {why}\n"
        "DO NOW: take that action. If it turns out to be blocked, say what blocks it "
        "— an external dependency, not a question you could answer from the plan — "
        "and then stopping is correct and this will allow it."
    )

# ---------------------------------------------- trigger 5: OPEN WORK, BOTH MODES
# Added 2026-08-11 after a stop that NONE of the four triggers above could see.
# The session had five pending tasks and ended quietly. Triggers 1-4 look at plan
# checkboxes, live subagents, unarmed promises and stated-then-dropped intentions
# — the TASK LIST was not among them, so there was nothing to fire.
#
# Corrects a wrong diagnosis worth recording: the first attempt blamed the
# CCAGE_AUTONOMOUS gate and put this check on the attended branch only. But that
# session HAD the marker set (ccage-auto exports it), so the gate was never the
# cause and the fix would have missed the very case that prompted it. Verified by
# reading the running process's environment rather than reasoning about it.
# ⇒ This trigger is deliberately mode-independent. Open work is open work.
if reason is None:
    open_tasks = open_task_count()
    if open_tasks and not asked:
        kind = "OPEN_WORK_UNDECLARED"
        reason = (
            "You are ending the turn with %d task(s) still open, and nothing in "
            "your final message matched a question or a phrase naming what you are "
            "waiting on.\n"
            "That is a TEXT MATCH, not a judgment: if you did name a blocker and "
            "this still fired, the pattern missed it — say so plainly and stop, "
            "rather than rewording the same message until it passes.\n"
            "Otherwise, whichever is true: continue with the next open task, OR "
            "name the one thing you are waiting on (a decision, an approval, an "
            "external result)."
            % open_tasks
        )

# ------------------------------------------- trigger 6: WORK CI HAS NEVER SEEN
# MEASURED 2026-08-13: this branch reached 24 commits ahead of main with ZERO CI
# runs; the first push turned the macOS leg red with 28 failures, none of them
# new — every one latent since the day it was written. Local verification here is
# Linux-only, so the whole BSD/bash-3.2 class is invisible until a push happens,
# and nothing prompted the push. The rule already existed in the handoff plan
# ("Linux locally, then macOS via the branch's CI leg before merge") and 23
# commits went past it, which per D12 means it needs a mechanical shadow.
#
# DELIBERATELY HIGH THRESHOLD, and last in the chain. A per-turn nag on ordinary
# work-in-progress is the failure mode that killed the fan-out-size gate (issue
# 13(b)): it fired on a quarter of correct work and taught its own dismissal. Ten
# unpushed commits on a branch whose repo runs CI is not ordinary WIP — it is a
# backlog of unverified work, and it fires at most MAX_BLOCKS times per session.
def unpushed_vs_ci():
    """(count, branch) of commits the remote has never seen, or (0, None).

    Fail-open everywhere: not a repo, no upstream, no CI config, git missing or
    slow -> (0, None). An unmeasurable condition must not manufacture a block."""
    if not project or not os.path.isdir(os.path.join(project, ".git")):
        return 0, None
    wf = os.path.join(project, ".github", "workflows")
    try:
        if not any(f.endswith((".yml", ".yaml")) for f in os.listdir(wf)):
            return 0, None
    except OSError:
        return 0, None                      # no CI configured: nothing to miss
    def git(*a):
        try:
            p = subprocess.run(("git", "-C", project) + a, capture_output=True,
                               text=True, timeout=GIT_TIMEOUT_S)
            return p.stdout.strip() if p.returncode == 0 else ""
        except Exception:
            return ""
    branch = git("rev-parse", "--abbrev-ref", "HEAD")
    if not branch or branch == "HEAD":
        return 0, None
    # @{u} is the branch's own upstream; absent for a never-pushed branch, in
    # which case every commit since the default branch is unseen.
    n = git("rev-list", "--count", "@{u}..HEAD") or git(
        "rev-list", "--count", "origin/main..HEAD")
    try:
        return int(n), branch
    except ValueError:
        return 0, None


# ------------------------------------- trigger 7: NOTHING WORKABLE, NO --final (30 Nov 2026)
# Owner: "the problem ... is not doing checkpoint final when you should be doing checkpoint final.
# For example, if you have done all the work and you are waiting hours now for the jobs". The drill
# (CLAUDE.md, checkpoint skill section 6) says --final when nothing is workable and what remains
# waits on jobs, the owner or arriving data; skipping it keeps ccage-auto's loop running for nothing.
# FINAL-DUE: the plan has open boxes, every one carried, and every carrier is a job or an `after` chain
# (no agent at work, no question to the owner in this reply); the owner has not typed recently (the
# drill: an owner mid-conversation forbids --final); the reply is not already checkpointing; and no
# done marker exists. The hold names the drill's steps; a stop with work still running never fires it.
# "Waiting for 695" names what it waits for and asks the owner nothing.
_asks_owner = ASKED_USER.search(MACHINE_WAIT.sub(" ", tail)) or ccage_typed is not None and ccage_typed.closing_question(last_msg)
_final_due = (
    only_waits() and reason is None and not _asks_owner
    and not re.search(r"--final|" + re.escape(CHECKPOINT_TOKEN), tail)
    and not (project and os.path.exists(os.path.join(project, FINAL_MARKER)))
    and not user_recently_typed()
)
# A SESSION WAITS A FEW HOURS, NOT FOR EVER (owner, 25 Dec 2026: "if it's waiting for a few hours, we should close it";
# "it should have some flexibility. So I can overrule it in a session"). Nothing wakes a closed session when a job ends
# (ccage-watch never launches one), so closing over a job that ends in ten minutes loses hours. The limit is
# FINAL_MIN_WAIT_S, or the owner's own hours for the session (`ccage-auto --set wait_hours=N`):
#   every end is known, the soonest within the limit         stays
#   every end is known, the soonest beyond it                --final is due at this stop
#   an end is not known, or a stated end has passed          stays until it has only waited for the limit, from the first
#                                                            stop where only these jobs were left or the owner's last
#                                                            message, whichever is later
# Each job carrier's end: an `ends <YYYY-MM-DDTHH:MM[:SS]Z>` written in its own Carrier line (its stated estimate), else
# the queue's end from CCAGE_STOPGUARD_JOB_END_CMD (run with the job ids as arguments; prints "<id> <ISO UTC>" lines),
# else unknown. An idle session makes no stop: ccage-auto reads the record written here and speaks when the limit passes.
FINAL_MIN_WAIT_S = _setting("CCAGE_STOPGUARD_FINAL_MIN_WAIT_S", 10800)
WAIT_LIMIT_S = (ccage_typed and project and ccage_typed.control_wait_s(project, SLOT)) or FINAL_MIN_WAIT_S
# The command: CCAGE_STOPGUARD_JOB_END_CMD (split on spaces), else a job_end_times.py installed beside
# this hook (the machine's own queue reader; cage settings do not inherit `env`, so a file beside the
# hook reaches every cage where a setting would not), else none.
_JOB_END_BESIDE = os.path.join(sys.argv[2], "job_end_times.py") if len(sys.argv) > 2 else ""
JOB_END_CMD = (os.environ.get("CCAGE_STOPGUARD_JOB_END_CMD", "").split()
               or ([sys.executable, _JOB_END_BESIDE] if _JOB_END_BESIDE and os.path.isfile(_JOB_END_BESIDE) else []))
JOB_END_TIMEOUT_S = _setting("CCAGE_STOPGUARD_JOB_END_TIMEOUT_S", 60)
JOB_END_FIELDS = 2  # "<id> <ISO UTC>": the format CCAGE_STOPGUARD_JOB_END_CMD must print
QUEUE_ID = re.compile(r"\d+(?:_\d+)?")
JOB_NAMED = re.compile(r"^job\s+([^\s(]+)\s*(\(.*)?(.*)$", re.I)        # its id, a note in brackets, words that may name more


def _utc_epoch(stamp):
    """Epoch seconds of an ISO-8601 UTC stamp ending in Z, None if unparseable."""
    import datetime
    try:
        return datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def queue_job_ends(job_ids):
    """{job id: end epoch} from CCAGE_STOPGUARD_JOB_END_CMD; {} (logged) when unset or unreadable."""
    if not JOB_END_CMD or not job_ids:
        append_log("%s %s JOB-ENDS unread: %s" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(),
                   "no CCAGE_STOPGUARD_JOB_END_CMD and no job_end_times.py beside the hook" if not JOB_END_CMD else "no job ids"))
        return {}
    try:
        r = subprocess.run(JOB_END_CMD + sorted(job_ids), capture_output=True, text=True,
                           timeout=JOB_END_TIMEOUT_S)
    except (OSError, subprocess.TimeoutExpired) as exc:
        append_log("%s %s JOB-ENDS unread: %s" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), exc))
        return {}
    ends = {}
    for line in r.stdout.splitlines():
        parts = line.split()
        if len(parts) == JOB_END_FIELDS and parts[0] in job_ids and _utc_epoch(parts[1]) is not None:
            ends[parts[0]] = _utc_epoch(parts[1])
    return ends


def carried_jobs(carried):
    """(item id, job id, words after it, stated end or None) of every job on the `Carrier:` lines of the `carried` entries
    (CARRIED_LOG's form) that a job carries. An `ends` belongs to the job it follows."""
    blocks = {b["id"]: b["block"] for b in _boxes}
    for bid in dict.fromkeys(e.split(":", 1)[0] for e in carried if e.split(":", 1)[1].lower().startswith("job_")):
        for line in _carrier_lines(blocks.get(bid, "")):
            for part in re.split(r",\s*(?=job\s)", line, flags=re.I):
                if m := JOB_NAMED.match(part.strip()):
                    end = STATED_END.search(part)
                    yield bid, m.group(1), m.group(3).split(",")[0].strip(), _utc_epoch(end.group(1)) if end else None


def job_ends(carried):
    """(soonest, unknown) for those jobs: `soonest` is (epoch, item id, job id) of the next known end still ahead, or None;
    `unknown` the "item:job" whose end nobody knows or has passed. Every job counts, so that one with a known end does
    not hide one without: its stated end first, then the queue. Words after the id outside brackets ("695 and the TPU
    run") may name something the queue does not, so the job counts as both."""
    jobs = list(carried_jobs(carried))
    # The queue reader refuses the whole question over one id that is not a queue's.
    ask = {j for _b, j, _w, end in jobs if end is None and QUEUE_ID.fullmatch(j)}
    queue = queue_job_ends(ask) if ask else {}
    now, known, unknown = time.time(), [], []
    for bid, job, words, stated in jobs:
        end = stated if stated is not None else queue.get(job)
        if end is not None and end > now:
            known.append((end, bid, job))
        if end is None or end <= now or (words and stated is None):
            unknown.append("%s:%s" % (bid, job))
    return min(known, default=None), unknown


# AN AGENT NAMED ON ANY CARRIER LINE IS WORK IN FLIGHT (3 Dec 2026 ~15:15 UTC, autocast-private): the carried
# log keeps only a box's FIRST live token, so a box carried by a long job AND, on a later Carrier line, by a
# running background task (a probe's check, minutes from done) read as job-only and --final was pushed.
_running = {_norm_id(n) for n in (_names if _boxes else [])}
AGENTS_AT_WORK = sorted({
    "%s:%s" % (b["id"], tok.strip().split()[1])
    for b in (_boxes or []) if b["open"]
    for line in CARRIER_LINE.findall(b["block"]) for tok in line.split(",")
    if (m := TOKEN_FORM.match(tok.strip())) and (m.group(1) or "").lower() == "agent"
    and len(tok.strip().split()) > 1 and _norm_id(tok.strip().split()[1]) in _running})
if _final_due and AGENTS_AT_WORK:
    append_log("%s %s FINAL-HELD-AGENT-AT-WORK %s: no --final push"
               % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), ",".join(AGENTS_AT_WORK)))
    _final_due = False


def keep_wait(soonest):
    """The record of this wait, written anew and returned. `since` stays while the same jobs carry the same items, a
    /clear or a new note on a Carrier line notwithstanding; the turn that ends now was no waiting, so it moves by that."""
    now = time.time()
    carried = sorted({"%s:%s" % (b, j) for b, j, _w, _e in carried_jobs(CARRIED_LOG)}
                     | {"%s:after" % c.split(":", 1)[0] for c in CARRIED_LOG if c.split(":", 1)[1].lower().startswith("after")})
    before, since = read_wait(), now
    if before.get("carried") == carried:
        try:
            turn = max(ccage_typed.turn_began(pathlib.Path(TRANSCRIPT)) or now, float(before["seen"]))
            since = min(now, float(before["since"]) + max(0.0, now - turn))
        except (KeyError, TypeError, ValueError):
            pass
    waits_from = max(since, owner_typed_at(since) or 0.0)
    end = soonest[0] if soonest else None
    record = {"session": session_id, "seen": now, "since": since, "carried": carried, "limit_s": WAIT_LIMIT_S,
              "waits_from": waits_from, "known_end": end, "close_at": ccage_typed.close_at(waits_from, WAIT_LIMIT_S, end, now)}
    if other_sessions_wait(before):
        return record
    path = ccage_typed.waiting_record(config, project, SLOT)
    tmp = path.with_name(path.name + ".%d.tmp" % os.getpid())
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp.write_text(json.dumps(record))
        os.replace(tmp, path)
    except OSError as exc:
        append_log("%s %s WAITING-RECORD unwritten: %s" % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), exc))
    return record


if AGENTS_AT_WORK or not only_waits():
    _final_due = False
    end_wait()
elif ccage_typed and project:
    _soonest, _unknown = job_ends(CARRIED_LOG)
    _wait = keep_wait(_soonest)
    _now = time.time()
    _over = _wait["close_at"] <= _now if _unknown or _soonest is None else _soonest[0] - _now > WAIT_LIMIT_S
    append_log("%s %s %s soonest known end: %s; end not known: %s; waited %.0f min of %.0f" % (
        time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), "FINAL-WAIT-OVER" if _over else "FINAL-HELD-WAITS",
        "item %s job %s in %.0f min" % (_soonest[1], _soonest[2], (_soonest[0] - _now) / 60) if _soonest else "none",
        ",".join(_unknown) or "-", (_now - _wait["waits_from"]) / 60, WAIT_LIMIT_S / 60))
    _final_due = _final_due and _over

# ------------------------------------- BATCH RULE 3: A BATCH THAT ONLY WAITS IS CLOSED, IF ANOTHER HAS WORK
# Batch 16 of 21 Dec 2026 was one item waiting for a job; it held the session, which then took up whatever else was open.
# Closing costs a checkpoint, a clear and a later context to read the result in (6 minutes at the median from nudge to
# working again, 1,157 checkpoints to 22 Dec 2026), so a job known to end sooner than this is waited for.
BATCH_MIN_WAIT_S = _setting("CCAGE_STOPGUARD_BATCH_MIN_WAIT_S", 900)
# Asked, and the owner is here: they may be typing the answer (CCAGE_QUESTION_AWAY_S bounds that wait).
_asked_now = WAITING and asked and user_recently_typed()
_own_left = [b for o in OWN for b in o.left]
_own_waits = [c for c in CARRIED_LOG if c.split(":", 1)[0] in {b["id"] for b in _own_left}]
if (_own_left and WAITING and not (MOVED or UNCARRIED or agents or AGENTS_AT_WORK or STOOD_DOWN)
        # a watcher to arm or this session's own open tasks come first; an action it names is mostly the next batch's
        and (reason is None or kind in ("PLAN_ITEMS_OPEN", "UNKEPT_INTENT"))
        and not (_asked_now and (not WORK_LEFT or any(c.split(":", 1)[1].lower().startswith("owner") for c in _own_waits)))):
    _soonest, _unknown = job_ends(_own_waits)
    if _soonest is not None and _soonest[0] - time.time() < BATCH_MIN_WAIT_S:
        append_log("%s %s BATCH-HELD-SHORT-WAIT item %s job %s ends in %.0f min (< %.0f min): batch %s kept open"
                   % (time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), _soonest[1], _soonest[2],
                      (_soonest[0] - time.time()) / 60, BATCH_MIN_WAIT_S / 60, OWN_NAME))
    elif not WORK_LEFT:                     # nothing to send it on for: what the later items' carriers lack is said instead
        if kind != "UNKEPT_INTENT":         # what it said it would do comes first
            kind = "PLAN_ITEM_UNCARRIED"
            UNCARRIED, WAITING, CARRIER_NOTES = WAITING, [], LATER_NOTES
            reason = uncarried_refusal(UNCARRIED, CARRIER_NOTES)
    else:
        kind = "BATCH_WAITS"
        reason = (
            "Batch %s, this session's, only waits (%s), and a later batch has work: %s.\n"
            "DO NOW: move its line below the batches that can be worked, with `waits for <job, date, person or batch>` at its head (or mark it DONE "
            "and give the waiting part a line of its own there). Write into RESUME ### Next what to read when the wait "
            "ends, and run /checkpoint: the next batch starts in a fresh context, not here. Anything you said you would "
            "still do for batch %s itself, do first."
            % (OWN_NAME, ", ".join(_own_waits) or ", ".join("%s: deferred" % b["id"] for b in _own_left),
               ", ".join(WORK_LEFT[:MAX_UNCARRIED_SHOWN]), OWN_NAME))

# The batch in hand names no open item of the plan (prose, or its item stands parked): what is left of it does not show,
# and the later items no longer hold the session, so without this it would stop in the middle of an unattended night.
if reason is None and OWN and not _own_left and WAITING and not (MOVED or agents or _asked_now):
    kind = "BATCH_UNFINISHED"
    reason = (
        "Batch %s, this session's, is not marked finished, and its line names no open item of the plan.\nDO NOW: go on with "
        "it. If it is finished, write DONE before the first colon of its line; if it only waits, move its line below the "
        "batches that can be worked, with `waits for <job, date, person or batch>` at its head. Then run /checkpoint: the next batch starts in a fresh context." % OWN_NAME)

if _final_due:
    kind = "FINAL_DUE"
    reason = (
        "Nothing is workable now: every open item of %s waits on a job (%s). The drill says "
        "/checkpoint --final here, so the session stands down instead of looping while the jobs run "
        "(the watchers survive it and write their outcomes into RESUME).\n"
        "DO NOW, in order: bridge RESUME '### Next' (each job, what to read when it ends, the action "
        "it decides); run `git status --short` and remove what you made that is not a deliverable; run "
        "slurm/status.py where jobs run here (idle GPUs or cores with jobs waiting is a defect to fix); "
        "then /checkpoint --final, its message listing every open item with counts. If something is in "
        "fact workable now, do it instead and say so; if this fired wrongly, say which item is workable."
        % (os.path.basename(_plan_path), ", ".join(CARRIED_LOG[:MAX_UNCARRIED_SHOWN]))
    )

if reason is None and _shapeless:           # batch rule 4
    kind = "BATCH_NO_RESULT"
    reason = ccage_batches.result_missing(_shapeless)

if ORDER:                                   # before anything else: what comes next hangs on it
    kind, reason = "ORDER", ORDER
elif CHECK and (HANDED_OVER or reason is None):
    kind, reason = "CHECK_LINE", CHECK
    try:
        os.makedirs(state_dir, exist_ok=True)
        open(CHECK_ASKED, "w").close()
    except OSError:                         # it could not be remembered, so it would be asked for ever
        reason = None

if reason is None and not asked:
    _n, _branch = unpushed_vs_ci()
    if _n >= int(os.environ.get("CCLAUDE_UNPUSHED_MAX", "10")):
        kind = "UNPUSHED"
        reason = (
            "%d commits on `%s` have never been pushed, so CI has never run on any "
            "of them.\n"
            "Measured on this machine: a branch reached 24 unpushed commits and the "
            "first CI run went red with 28 failures — none new, all latent since the "
            "day they were written. Local runs here are Linux-only, so every "
            "macOS/BSD defect is invisible until a push.\n"
            "DO NOW: push the branch (a draft PR is enough — it only needs to run "
            "CI, not to be reviewed). If this work is deliberately unpublished, say "
            "so and stopping is correct." % (_n, _branch)
        )

if reason is None:
    write_count(0)          # clean stop: reset the streak
    log_decision("allow", "no-trigger")
    allow()

count = read_count()
# REAL WORK RESETS THE STREAK (2026-11-28). The streak used to clear only on a clean stop,
# so one block switched the guard off for the rest of a chain even when the session then
# did hours of work and stopped again over open items. Now the transcript is read from the
# position recorded at this guard's last block: an assistant tool call after it is work.
if count and tool_call_since_last_block():
    count = 0
    write_count(0)
if count >= MAX_BLOCKS:
    # Yield after MAX_BLOCKS consecutive blocks with no tool call between them. Do NOT reset
    # here: resetting on yield produces a block/block/allow CYCLE that can still pin a
    # session in a loop indefinitely (measured 2026-08-10 — attempt 4 blocked again). The
    # streak is cleared by a clean stop above, or by a tool call (real work) just above.
    log_decision("allow", "yield-after-max-blocks")
    allow()

try:
    line = "%s %s %s n=%d agents=%d: %s" % (
        time.strftime("%Y-%m-%dT%H:%M:%S"), MODE.upper(), kind, count + 1, len(agents),
        tail[-160:].replace("\n", " "))
    append_log(line)
except OSError:
    pass

if MODE != "enforce":
    log_decision("allow", "mode-%s-would-block-%s" % (MODE, kind))
    allow()

write_count(count + 1)
write_block_position()
log_decision("block", kind)
# Exit 2 with the reason on stderr, not a JSON block decision: the registration carries `asyncRewake`, so the
# turn ENDS (its message reaches an owner who reads only the message that ends a turn) and this refusal wakes the
# session straight after it. As a blocking hook it held the turn open instead, and on 2026-12-19 all five answers
# the owner was owed became mid-turn text nobody saw. A registration without the field still blocks on exit 2.
print(reason, file=sys.stderr)
sys.exit(2)
PY

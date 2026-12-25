#!/usr/bin/env python3
"""The Stop guard's trigger 7 (FINAL_DUE): a stop with nothing workable and no --final is held.

Built 2026-11-30 (autocast-private ARFC list 2.23; owner: 'the problem ... is not doing checkpoint final
when you should be ... if you have done all the work and you are waiting hours now for the jobs', then
'if you think this is useful, then yes, build it'). Each case runs the real guard on a temporary project
whose RESUME names the plan. `ccage-watch` is kept off PATH, so a `job` carrier rests on its in-session
waiter alone (the guard takes unreadable watchers as live, logged); the waiter is a running shell task
in the Stop payload whose command names the job id.
"""
import datetime
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

import pytest

from lib import ccage_typed

BLOCKED = 2  # the guard's refusal: exit 2, the reason on stderr
# The repo's own copy (install.sh copies it over ~/.claude/hooks); a mutation check points
# STOPGUARD_UNDER_TEST at a broken copy instead.
GUARD = os.environ.get("STOPGUARD_UNDER_TEST") or os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "share", "hooks",
    "stop_continuation_guard.sh")
PATH_NO_WATCH = "/usr/bin:/bin"

PLAN_JOBS = """# plan
- [x] **A1 done** first.
- [ ] **B2 read the scoring job.**
  Carrier: job 8987300
- [ ] **C3 tick once B2's read decides.**
  Carrier: after B2
"""
PLAN_AGENT = """# plan
- [ ] **B2 read the scoring job.**
  Carrier: job 8987300
- [ ] **C3 the worker's build.**
  Carrier: agent worker-y
"""
# A box whose FIRST live carrier is a job but which also names a running agent on a later Carrier line
# (autocast-private, 3 Dec 2026 ~15:15 UTC: a probe's check task logged under an item carried by two
# long jobs; the guard read only the first live token and pushed --final with the task minutes from done).
PLAN_JOB_THEN_AGENT = """# plan
- [ ] **B2 read the scoring job.**
  Carrier: job 8987300
    A probe logged under B2 is being checked.
  Carrier: agent probe-check
"""
CHECK_TASK = {"id": "b2", "name": "probe-check", "type": "local_bash", "status": "running",
              "description": "probe check", "command": "ssh cluster 'bash probe.sbatch --check'"}
WAITER = {"id": "w1", "name": "waiter", "type": "local_bash", "status": "running",
          "description": "wait on 8987300", "command": "until sacct -j 8987300 | grep -q COMPLETED; do sleep 60; done"}
WORKER = {"id": "a1", "name": "worker-y", "type": "subagent", "status": "running"}
REPLY_WAIT = "Both jobs are queued; 8987300 is the scoring job, and its read decides B2."


def run(plan, tasks, reply=REPLY_WAIT, marker=False, serial_gate=False, transcript=None, injected_ago=None, guard=None, log_lines=None,
        extra_env=None, before=None, waiting=None, wait_hours=None):
    """(blocked, stdout) of a plain stop of a project governed by PLAN while TASKS run.

    SERIAL_GATE writes the session's serial-gate marker, which stands down the idle-with-subagents trigger, so a
    stop with a running agent reaches trigger 7 and its own exclusion of agent carriers is what decides.
    TRANSCRIPT is a function of `now` returning the session transcript's rows; INJECTED_AGO leaves ccage-auto's
    `.injected` marker with that mtime. GUARD runs another copy of the guard; LOG_LINES, a list, receives the
    guard's log lines. EXTRA_ENV is added to the guard's environment (a job-end command, say); without one there the
    queue puts every job's end 5 h away, beyond the hours a session waits. BEFORE is the transcript of the conversation
    before a /clear, as TRANSCRIPT. WAITING maps `now` to the record of a wait that began earlier; WAIT_HOURS is the
    control file's text."""
    with tempfile.TemporaryDirectory() as tmp:
        project = os.path.join(tmp, "proj")
        os.makedirs(project)
        if transcript is not None:
            slug = re.sub(r"[^A-Za-z0-9]", "-", project)
            now = time.time()
            os.makedirs(os.path.join(tmp, "projects", slug))
            with open(os.path.join(tmp, "projects", slug, "s-final-due.jsonl"), "w") as f:
                f.writelines(json.dumps(r) + "\n" for r in transcript(now))
            if injected_ago is not None:
                os.makedirs(os.path.join(tmp, "stop_guard_state"))
                mark = os.path.join(tmp, "stop_guard_state", slug + ".injected")
                open(mark, "w").close()
                os.utime(mark, (now - injected_ago, now - injected_ago))
        slug = re.sub(r"[^A-Za-z0-9]", "-", project)
        if before is not None:
            os.makedirs(os.path.join(tmp, "projects", slug), exist_ok=True)
            with open(os.path.join(tmp, "projects", slug, "s-before-clear.jsonl"), "w") as f:
                f.writelines(json.dumps(r) + "\n" for r in before(time.time()))
        if waiting is not None:
            os.makedirs(os.path.join(tmp, "stop_guard_state"), exist_ok=True)
            Path(tmp, "stop_guard_state", slug + ".waiting.json").write_text(json.dumps(waiting(time.time())))
        if wait_hours is not None:
            Path(project, ".ccage-autock.conf").write_text(wait_hours)
        with open(os.path.join(project, "plan.md"), "w") as f:
            f.write(plan)
        slot = (extra_env or {}).get("CCAGE_SLOT", "")
        with open(os.path.join(project, f"RESUME.{slot}.md" if slot else "RESUME.md"), "w") as f:
            f.write("# RESUME\n\n### Plan\n- `plan.md` - the plan.\n\n## Next\n")
        if marker:
            open(os.path.join(project, marker if isinstance(marker, str) else ".ccage-session-done"), "w").close()
        if serial_gate:
            gate_dir = os.path.join(tmp, "projects", re.sub(r"[^A-Za-z0-9]", "-", project), "s-final-due")
            os.makedirs(gate_dir)
            open(os.path.join(gate_dir, "serial-gate"), "w").close()
        env = dict(os.environ, CLAUDE_CONFIG_DIR=tmp, CCLAUDE_STOPGUARD_MODE="enforce",
                   CLAUDE_PROJECT_DIR=project, PATH=PATH_NO_WATCH)
        env.pop("CCAGE_AUTONOMOUS", None)
        env.pop("CCAGE_SLOT", None)
        # never the machine's real queue reader
        env.update({**_end_cmd(Path(tmp), [("8987300", 5 * 3600)]), **(extra_env or {})})
        payload = {"session_id": "s-final-due", "cwd": project, "last_assistant_message": reply,
                   "background_tasks": tasks}
        r = subprocess.run(["bash", guard or GUARD], input=json.dumps(payload), capture_output=True, text=True,
                           env=env, timeout=60)
        out = r.stderr or ""
        if log_lines is not None:
            log = os.path.join(tmp, "stop_continuation_guard.log")
            log_lines += Path(log).read_text().splitlines() if os.path.exists(log) else []
        return r.returncode == BLOCKED, out


CASES = [
    # (name, plan, tasks, reply, marker, serial gate, expect block, text the block must carry)
    ("every box waits on a job or an after-chain: --final is due", PLAN_JOBS, [WAITER], REPLY_WAIT, False, False,
     True, "/checkpoint --final"),
    ("one box is carried by a running agent: work is live, no hold", PLAN_AGENT, [WAITER, WORKER],
     REPLY_WAIT + " Waiting on worker-y, which must return the C3 diff before C3 can be reviewed.", False, False, False,
     None),
    ("a running agent carries a box and the serial gate stands the idle trigger down: still no hold", PLAN_AGENT,
     [WAITER, WORKER], REPLY_WAIT, False, True, False, None),
    ("an agent named on a box's second Carrier line is at work: no hold", PLAN_JOB_THEN_AGENT, [WAITER, CHECK_TASK],
     REPLY_WAIT, False, False, False, None),
    ("the reply is already running the final checkpoint", PLAN_JOBS, [WAITER],
     REPLY_WAIT + " Running /checkpoint --final now.", False, False, False, None),
    ("the done marker is already written", PLAN_JOBS, [WAITER], REPLY_WAIT, True, False, False, None),
]



@pytest.mark.parametrize("name, plan, tasks, reply, marker, gate, expect, must", CASES, ids=[c[0] for c in CASES])
def test_final_due(name, plan, tasks, reply, marker, gate, expect, must):
    got, out = run(plan, tasks, reply, marker, gate)
    assert got == expect, name
    assert must is None or must in out, name


@pytest.mark.parametrize("marker, due", [(".ccage-session-done", True), (".ccage-session-done.bg", False)])
def test_final_due_reads_this_slots_marker_only(marker, due):
    got, _ = run(PLAN_JOBS, [WAITER], marker=marker, extra_env={"CCAGE_SLOT": "bg"})
    assert got == due


# ---- who counts as present: the reader behind trigger 7's "the owner has not typed recently" ----
# Incident 2026-12-03 (autocast-private): the guard pushed --final at an owner who had typed 14 minutes
# earlier. The old reader read a 400 KB byte tail (the owner's turn was ~550 KB back), took only
# `type: user` rows (the owner's mid-turn messages are queued-command attachments), and stopped at the
# newest human-origin row, which was another session's --say injection.

def _iso(epoch):
    return datetime.datetime.fromtimestamp(epoch, datetime.timezone.utc).isoformat()


def _owner_row(epoch, how):
    stamp = _iso(epoch)
    if how == "typed":
        return {"type": "user", "origin": {"kind": "human"}, "promptSource": "typed", "timestamp": stamp,
                "message": {"content": "go on"}}
    origin = {"kind": "human"} if how == "queued" else {"kind": "task-notification", "producer": "session-task"}
    return {"type": "attachment", "timestamp": stamp,
            "attachment": {"type": "queued_command", "prompt": "go on", "origin": origin}}


def _transcript(owner, filler_bytes, injected):
    """Rows for a session: the owner's rows (seconds ago, shape), FILLER_BYTES of tool output spread over the
    last 13 minutes after them, and a human-origin injection 20 s ago when INJECTED."""
    def rows(now):
        out = [_owner_row(now - ago, how) for ago, how in owner]
        n = filler_bytes // 10_000
        out += [{"type": "assistant", "timestamp": _iso(now - 780 + 760 * i / max(n, 1)),
                 "message": {"content": [{"type": "text", "text": "x" * 10_000}]}} for i in range(n)]
        if injected:
            out.append(_owner_row(now - 20, "typed"))
        return sorted(out, key=lambda r: r["timestamp"])
    return rows


PRESENCE = [
    # (name, owner rows, filler bytes, injection last, final is due)
    ("replay: owner typed 14 min ago, 600 KB of tool rows, a --say injection last",
     [(840, "typed")], 600_000, True, False),
    ("control: the same session without the owner's turn is unattended", [], 600_000, True, True),
    ("an owner's message typed mid-turn (a queued-command attachment) counts", [(300, "queued")], 600_000, True, False),
    ("a task notification queued mid-turn is not the owner", [(300, "task")], 600_000, True, True),
    ("the owner's turn is older than the window", [(1200, "typed")], 600_000, False, True),
    ("an injection newest does not hide the owner's turn before it", [(300, "typed")], 0, True, False),
]


@pytest.mark.parametrize("name, owner, filler, injected, due", PRESENCE, ids=[c[0] for c in PRESENCE])
def test_presence_reader(name, owner, filler, injected, due):
    got, out = run(PLAN_JOBS, [WAITER], transcript=_transcript(owner, filler, injected),
                   injected_ago=20 if injected else None)
    assert got == due, name
    assert ("/checkpoint --final" in out) == due, name


def test_reader_crosses_chunk_boundaries(tmp_path):
    """The backward read joins a row split by a chunk edge and a row longer than a chunk."""
    now = time.time()
    rows = [_owner_row(now - 100, "typed")]
    rows += [{"type": "assistant", "timestamp": _iso(now - 90 + i), "message": {"content": "y" * (500 + 37 * i)}}
             for i in range(60)]
    rows.append({"type": "assistant", "timestamp": _iso(now - 20), "message": {"content": "z" * 50_000}})
    path = tmp_path / "t.jsonl"
    path.write_text("".join(json.dumps(r) + "\n" for r in rows))
    assert ccage_typed.last_typed_at(path, now - 900, chunk_bytes=4096) == pytest.approx(now - 100, abs=1e-3)
    assert ccage_typed.last_typed_at(path, now - 50, chunk_bytes=4096) is None


def _at(stamp):
    """Epoch seconds of an ISO-8601 stamp."""
    return datetime.datetime.fromisoformat(stamp).timestamp()


REAL_TRANSCRIPT = Path("/home/ff235/.claude-autocast-private/projects/-home-ff235-dev-turing-autocast-private/"
                       "b8656356-d8fc-4122-82cc-58ca42c94544.jsonl")


@pytest.mark.skipif(not REAL_TRANSCRIPT.exists(), reason="the incident transcript is not on this machine")
def test_incident_transcript_reads_attended(tmp_path):
    """The real incident, cut at the first guard block (09:01:20Z): the owner's last message was typed
    mid-turn at 08:49:55Z, the newest human-origin rows are the automl session's --say at 09:00:28Z/09:00:40Z
    (the marker sits at the second), and the owner's last plain turn is ~550 KB back."""
    cut = tmp_path / "cut.jsonl"
    with REAL_TRANSCRIPT.open("rb") as src, cut.open("wb") as dst:
        for line in src:
            if json.loads(line).get("timestamp", "") > "2026-12-03T09:01:20":
                break
            dst.write(line)
    got = ccage_typed.last_typed_at(cut, _at("2026-12-03T09:01:20+00:00") - 900,
                                    injected_at=_at("2026-12-03T09:00:40.716+00:00"))
    assert got == pytest.approx(_at("2026-12-03T08:49:55.507+00:00"), abs=1e-3)


def _compacted(owner_ago, summary_ago):
    """Rows in APPEND order: the owner's turn OWNER_AGO s ago, a compaction summary appended after it but
    stamped SUMMARY_AGO s ago (Claude Code stamps it with an earlier time), then rows of the last 9 minutes."""
    def rows(now):
        out = [_owner_row(now - owner_ago, "typed"),
               {"type": "user", "isCompactSummary": True, "timestamp": _iso(now - summary_ago),
                "message": {"content": "This session is being continued from a previous conversation"}}]
        return out + [{"type": "assistant", "timestamp": _iso(now - 540 + 10 * i),
                       "message": {"content": [{"type": "text", "text": "x"}]}} for i in range(50)]
    return rows


COMPACTED = [
    # (name, owner typed s ago, summary stamped s ago, final is due)
    ("replay 13:35Z: owner typed 11 min ago, a compaction summary stamped 22.5 min ago appended after it",
     659, 1348, False),
    ("a summary stamped 72 min early (the worst measured) does not end the scan", 659, 4293, False),
    ("control: the owner's turn older than the window, behind the same summary", 1200, 1348, True),
]


@pytest.mark.parametrize("name, owner_ago, summary_ago, due", COMPACTED, ids=[c[0] for c in COMPACTED])
def test_out_of_order_rows_do_not_end_the_scan(name, owner_ago, summary_ago, due):
    got, out = run(PLAN_JOBS, [WAITER], transcript=_compacted(owner_ago, summary_ago))
    assert got == due, name
    assert ("/checkpoint --final" in out) == due, name


SECOND_INCIDENT = Path("/home/ff235/.claude-autocast-private/projects/-home-ff235-dev-turing-autocast-private/"
                       "277d1fd7-81e6-4bf7-aaad-4a4bc39e639e.jsonl")


@pytest.mark.skipif(not SECOND_INCIDENT.exists(), reason="the incident transcript is not on this machine")
def test_second_incident_transcript_reads_attended():
    """The 13:35:20Z block: the owner typed at 13:24:21Z; the compaction summary appended at 13:25:41Z is
    stamped 13:12:51Z, and the old reader stopped there."""
    got = ccage_typed.last_typed_at(SECOND_INCIDENT, _at("2026-12-03T13:35:20+00:00") - 900,
                                    injected_at=_at("2026-12-03T09:42:04+00:00"))
    assert got == pytest.approx(_at("2026-12-03T13:24:21.757+00:00"), abs=1e-3)


def _end_cmd(tmp_path, rows):
    """A job-end command printing ROWS ((job id, seconds from now) pairs) as "<id> <ISO UTC>" lines."""
    now = time.time()
    body = "".join("echo %s %s\n" % (job, datetime.datetime.fromtimestamp(now + ahead, datetime.timezone.utc)
                                        .strftime("%Y-%m-%dT%H:%M:%SZ")) for job, ahead in rows)
    path = tmp_path / "job_ends.sh"
    path.write_text("#!/bin/sh\n" + body)
    path.chmod(0o755)
    return {"CCAGE_STOPGUARD_JOB_END_CMD": str(path)}


def _plan_stating_end(ahead_s):
    """PLAN_JOBS with B2's Carrier line stating the job's end AHEAD_S seconds from now."""
    stamp = datetime.datetime.fromtimestamp(time.time() + ahead_s, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%MZ")
    return PLAN_JOBS.replace("Carrier: job 8987300", "Carrier: job 8987300 (ends %s)" % stamp)


WAIT_LENGTH = [
    # (name, plan, queue rows (job, seconds ahead), final is due, log line it must write)
    ("the queue puts the job's end 10 min away: a short wait, no --final push", lambda: PLAN_JOBS,
     [("8987300", 600)], False, "FINAL-HELD-WAITS"),
    ("the queue puts the job's end 2 h away: within the limit", lambda: PLAN_JOBS,
     [("8987300", 2 * 3600)], False, "FINAL-HELD-WAITS"),
    ("the queue puts the job's end 4 h away: beyond it, --final is due", lambda: PLAN_JOBS,
     [("8987300", 4 * 3600)], True, "FINAL-WAIT-OVER"),
    ("the queue knows no end (no time limit): the wait has only begun", lambda: PLAN_JOBS,
     [], False, "end not known: B2:8987300"),
    ("the stated end has passed: not known", lambda: _plan_stating_end(-600), [], False, "end not known: B2:8987300"),
    ("a job with no known end is not hidden by one that ends in 5 h", lambda: PLAN_JOBS.replace(
        "job 8987300", "job 8987300, job 777"), [("8987300", 5 * 3600)], False, "end not known: B2:777"),
    ("nor is one that only the words after the id name (25 Dec 2026)", lambda: PLAN_JOBS.replace(
        "job 8987300", "job 8987300 and the TPU run"), [("8987300", 5 * 3600)], False, "end not known: B2:8987300"),
    ("nor by one whose end is stated on the same line", lambda: _plan_stating_end(5 * 3600).replace("Z)", "Z), job 777"),
     [], False, "end not known: B2:777"),
    ("the item states an end 20 min away, the queue's limit is 5 h: the stated end wins, no push",
     lambda: _plan_stating_end(1200), [("8987300", 5 * 3600)], False, "FINAL-HELD-WAITS"),
]


@pytest.mark.parametrize("name, plan, rows, due, logged", WAIT_LENGTH, ids=[c[0] for c in WAIT_LENGTH])
def test_final_due_needs_a_long_wait(tmp_path, name, plan, rows, due, logged):
    lines = []
    got, out = run(plan(), [WAITER], extra_env=_end_cmd(tmp_path, rows), log_lines=lines)
    assert got == due, name
    assert ("/checkpoint --final" in out) == due, name
    assert any(logged in ln for ln in lines), (name, lines[-3:])


CARRIED = ["B2:8987300", "C3:after"]          # PLAN_JOBS's, as the guard records them


def _since(hours, carried=CARRIED):
    return lambda now: {"since": now - hours * 3600, "seen": now - 60, "carried": carried}


# No end is known in any of these.
WAITED = [
    # (name, the record, control file, the owner typed before the /clear (s ago), final is due)
    ("2.9 h", _since(2.9), None, None, False),
    ("3.1 h, so it outlived a /clear", _since(3.1), None, None, True),
    ("3.1 h for other jobs", _since(3.1, ["B2:1", "C3:after"]), None, None, False),
    ("3.1 h, but the owner wrote 1 h ago", _since(3.1), None, 3600, False),
    ("7 h of the owner's 8", _since(7), "soft=50\nwait_hours=8\n", None, False),
    ("8.1 h of the owner's 8", _since(8.1), "wait_hours=8\n", None, True),
    ("7 h, and the 8 are another slot's", _since(7), "wait_hours.bg=8\n", None, True),
    ("a broken record", lambda now: ["x"], "wait_hours=soon\n", None, False),
]


@pytest.mark.parametrize("name, record, control, typed, due", WAITED, ids=[c[0] for c in WAITED])
def test_a_session_waits_for_hours_not_for_ever(tmp_path, name, record, control, typed, due):
    before = typed and _transcript([(typed, "typed")], 0, False)
    lines = []
    got, out = run(PLAN_JOBS, [WAITER], extra_env=_end_cmd(tmp_path, []), waiting=record, wait_hours=control,
                   before=before, log_lines=lines)
    assert got == due and ("/checkpoint --final" in out) == due, (name, lines[-3:])


@pytest.mark.parametrize("carrier, rows", [
    ("job 8987300 on our DGX", [("8987300", 600)]),                             # the queue is asked all the same
    ("job 111 (ends 2026-01-01T00:00Z), job 8987300", [("8987300", 7200)]),     # an end belongs to the job before it
    ("job disk-gate-G, job 8987300", [("8987300", 600)]),                       # a name the queue's reader refuses
])
def test_a_known_end_holds_whatever_else_the_line_says(tmp_path, carrier, rows):
    plan = PLAN_JOBS.replace("job 8987300", carrier)
    jobs = sorted("B2:" + j for j in re.findall(r"job ([^ ,]+)", carrier))
    env = _end_cmd(tmp_path, rows)
    ends = tmp_path / "job_ends.sh"
    ends.write_text(ends.read_text().replace("#!/bin/sh\n", '#!/bin/sh\ncase "$*" in *[!0-9_\\ ]*) exit 2;; esac\n'))
    lines = []
    got, _ = run(plan, [WAITER], extra_env=env, waiting=_since(3.1, [*jobs, "C3:after"]), log_lines=lines)
    assert not got and any("soonest known end: item B2 job 8987300" in ln and "waited 186" in ln for ln in lines), lines[-3:]


def test_waiting_for_a_job_is_no_question_to_the_owner():
    assert run(PLAN_JOBS, [WAITER], reply="Still waiting for job 8987300.")[0] is True
    assert run(PLAN_JOBS, [WAITER], reply="Job 8987300 runs; I am waiting for you on the title.")[0] is False


def test_a_turn_of_work_is_no_waiting(tmp_path):
    """One turn of 3 h: the wait on record from before it goes on where it stood."""
    def worked(now):
        out = [_owner_row(now - 5 * 3600, "typed"), {"type": "user", "message": {"content": "[supervisor] go on"},
                                                     "timestamp": _iso(now - 3 * 3600)}]
        return out + [{"type": "user", "timestamp": _iso(now - 60 * i), "message": {"content": [
            {"type": "tool_result", "tool_use_id": "t", "content": "ok"}]}} for i in range(170, 0, -10)]

    def record(now):
        return {"since": now - 4 * 3600, "seen": now - 3 * 3600 - 60, "carried": CARRIED}
    lines = []
    got, _ = run(PLAN_JOBS, [WAITER], extra_env=_end_cmd(tmp_path, []), waiting=record, transcript=worked, log_lines=lines)
    assert not got and any("waited 60 min" in ln for ln in lines), lines[-3:]


def test_the_owner_is_there_after_a_clear():
    """Replay of 25 Dec 2026, 12:10:34: typed at 12:05, /clear at 12:08, then a stop that only the new transcript was
    read for. The job ends in 5 h here, so nothing but the owner's presence keeps the session."""
    after = _transcript([], 10_000, False)
    assert run(PLAN_JOBS, [WAITER], transcript=after, before=_transcript([(320, "typed")], 0, False))[0] is False
    assert run(PLAN_JOBS, [WAITER], transcript=after, before=_transcript([(1200, "typed")], 0, False))[0] is True


def test_work_ends_the_wait(tmp_path):
    """The record goes at a stop with work left, so the next wait begins anew; stops that only wait keep its start."""
    project, state = tmp_path / "proj", tmp_path / "stop_guard_state"
    project.mkdir()
    (project / "RESUME.md").write_text("# RESUME\n\n### Plan\n- `plan.md` - the plan.\n\n## Next\n")
    env = {**os.environ, "CLAUDE_CONFIG_DIR": str(tmp_path), "CLAUDE_PROJECT_DIR": str(project), "PATH": PATH_NO_WATCH,
           "CCLAUDE_STOPGUARD_MODE": "enforce", "CCAGE_SLOT": "", **_end_cmd(tmp_path, [])}
    record = state / (re.sub(r"[^A-Za-z0-9]", "-", str(project)) + ".waiting.json")

    def stop(plan, reply=REPLY_WAIT, session="s"):
        (project / "plan.md").write_text(plan)
        task = {**WAITER, "command": WAITER["command"].replace("8987300", re.search(r"job (\w+)", plan).group(1)), "description": ""}
        payload = {"session_id": session, "cwd": str(project), "last_assistant_message": reply, "background_tasks": [task]}
        subprocess.run(["bash", GUARD], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=60)
        return json.loads(record.read_text())["since"] if record.exists() else None

    began = stop(PLAN_JOBS)
    assert began and stop(PLAN_JOBS.replace("job 8987300", "job 8987300 (still queued)")) == began
    assert stop(PLAN_JOBS + "- [ ] **D4 write it up.**\n") is None
    began = stop(PLAN_JOBS.replace("8987300", "flash_all"))
    assert stop(PLAN_JOBS.replace("8987300", "flash_rest")) > began                       # another job
    work = PLAN_JOBS + "- [ ] **D4 write it up.**\n"
    stop(PLAN_JOBS)
    (state / "s.checkasked").touch()
    assert stop(work, "Saved.\n\nCHECKPOINTED") is None                                    # handed over with work left
    began = stop(PLAN_JOBS)
    here = subprocess.Popen([shutil.which("bash"), "-c", "exec -a claude sleep 30"])
    try:                                    # `s` is open in another window: a script's run leaves its wait alone
        (tmp_path / "sessions").mkdir()
        (tmp_path / "sessions" / "1.json").write_text(json.dumps({"sessionId": "s", "pid": here.pid}))
        fake = tmp_path / "bin"
        fake.mkdir()
        (fake / "ps").write_text("#!/bin/sh\necho '%d 1 claude'\n" % here.pid)
        (fake / "ps").chmod(0o755)
        env["PATH"] = "%s:%s" % (fake, PATH_NO_WATCH)
        assert stop(work, session="script") == began and stop(PLAN_JOBS, session="script") == began
        assert json.loads(record.read_text())["session"] == "s"
    finally:
        here.kill()
        here.wait()


def test_job_end_reader_beside_the_hook_is_used(tmp_path):
    """With no CCAGE_STOPGUARD_JOB_END_CMD, a job_end_times.py installed beside the hook supplies the ends
    (cage settings do not inherit `env`, so the file is what reaches every cage)."""
    hooks = tmp_path / "hooks"
    hooks.mkdir()
    shutil.copy(GUARD, hooks / "stop_continuation_guard.sh")
    for lib in ("ccage_typed.py", "ccage_plan.py", "ccage_batches.py"):
        shutil.copy(Path(GUARD).parents[2] / "lib" / lib, hooks / lib)
    stamp = datetime.datetime.fromtimestamp(time.time() + 600, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    (hooks / "job_end_times.py").write_text("print('8987300 %s')\n" % stamp)
    lines = []
    got, out = run(PLAN_JOBS, [WAITER], guard=str(hooks / "stop_continuation_guard.sh"), log_lines=lines,
                   extra_env={"CCAGE_STOPGUARD_JOB_END_CMD": ""})
    assert not got and "/checkpoint --final" not in out
    assert any("FINAL-HELD-WAITS soonest known end: item B2" in ln for ln in lines), lines[-3:]


def test_missing_reader_counts_as_attended(tmp_path):
    """A guard installed without lib/ccage_typed.py fails open: no --final push, one log line naming the remedy."""
    lone = tmp_path / "hooks" / "stop_continuation_guard.sh"
    lone.parent.mkdir()
    lone.write_text(Path(GUARD).read_text())
    shutil.copy(Path(GUARD).parents[2] / "lib" / "ccage_batches.py", lone.parent)
    log = []
    got, _ = run(PLAN_JOBS, [WAITER], guard=str(lone), log_lines=log)
    assert got is False
    assert any("TYPED-READER-MISSING" in line and "install.sh" in line for line in log)
    (lone.parent / "ccage_batches.py").unlink()                 # nor without the plan's reader
    got, _ = run(PLAN_JOBS, [WAITER], guard=str(lone), log_lines=log)
    assert got is False and any("PLAN-READER-MISSING" in line and "install.sh" in line for line in log)

#!/usr/bin/env python3
"""The Stop guard's trigger 7 (FINAL_DUE): a stop with nothing workable and no --final is held.

Built 2026-11-30 (autocast-private ARFC list 2.23; owner: 'the problem ... is not doing checkpoint final
when you should be ... if you have done all the work and you are waiting hours now for the jobs', then
'if you think this is useful, then yes, build it'). Each case runs the real guard on a temporary project
whose RESUME names the plan. `ccage-watch` is kept off PATH, so a `job` carrier rests on its in-session
waiter alone (the guard takes unreadable watchers as live, logged); the waiter is a running shell task
in the Stop payload whose command names the job id.
"""
import json
import os
import re
import subprocess
import tempfile

import pytest

BLOCK_MARKER = '"decision": "block"'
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
WAITER = {"id": "w1", "name": "waiter", "type": "local_bash", "status": "running",
          "description": "wait on 8987300", "command": "until sacct -j 8987300 | grep -q COMPLETED; do sleep 60; done"}
WORKER = {"id": "a1", "name": "worker-y", "type": "subagent", "status": "running"}
REPLY_WAIT = "Both jobs are queued; 8987300 is the scoring job, and its read decides B2."


def run(plan, tasks, reply=REPLY_WAIT, marker=False, serial_gate=False):
    """(blocked, stdout) of a plain stop of a project governed by PLAN while TASKS run.

    SERIAL_GATE writes the session's serial-gate marker, which stands down the idle-with-subagents trigger, so a
    stop with a running agent reaches trigger 7 and its own exclusion of agent carriers is what decides."""
    with tempfile.TemporaryDirectory() as tmp:
        project = os.path.join(tmp, "proj")
        os.makedirs(project)
        with open(os.path.join(project, "plan.md"), "w") as f:
            f.write(plan)
        with open(os.path.join(project, "RESUME.md"), "w") as f:
            f.write("# RESUME\n\n### Plan\n- `plan.md` - the plan.\n\n## Next\n")
        if marker:
            open(os.path.join(project, ".ccage-session-done"), "w").close()
        if serial_gate:
            gate_dir = os.path.join(tmp, "projects", re.sub(r"[^A-Za-z0-9]", "-", project), "s-final-due")
            os.makedirs(gate_dir)
            open(os.path.join(gate_dir, "serial-gate"), "w").close()
        env = dict(os.environ, CLAUDE_CONFIG_DIR=tmp, CCLAUDE_STOPGUARD_MODE="enforce",
                   CLAUDE_PROJECT_DIR=project, PATH=PATH_NO_WATCH)
        env.pop("CCAGE_AUTONOMOUS", None)
        env.pop("CCAGE_SLOT", None)
        payload = {"session_id": "s-final-due", "cwd": project, "last_assistant_message": reply,
                   "background_tasks": tasks}
        r = subprocess.run(["bash", GUARD], input=json.dumps(payload), capture_output=True, text=True,
                           env=env, timeout=60)
        out = r.stdout or ""
        return BLOCK_MARKER in out, out


CASES = [
    # (name, plan, tasks, reply, marker, serial gate, expect block, text the block must carry)
    ("every box waits on a job or an after-chain: --final is due", PLAN_JOBS, [WAITER], REPLY_WAIT, False, False,
     True, "/checkpoint --final"),
    ("one box is carried by a running agent: work is live, no hold", PLAN_AGENT, [WAITER, WORKER],
     REPLY_WAIT + " Waiting on worker-y, which must return the C3 diff before C3 can be reviewed.", False, False, False,
     None),
    ("a running agent carries a box and the serial gate stands the idle trigger down: still no hold", PLAN_AGENT,
     [WAITER, WORKER], REPLY_WAIT, False, True, False, None),
    ("the reply is already running the final checkpoint", PLAN_JOBS, [WAITER],
     REPLY_WAIT + " Running /checkpoint --final now.", False, False, False, None),
    ("the done marker is already written", PLAN_JOBS, [WAITER], REPLY_WAIT, True, False, False, None),
]



@pytest.mark.parametrize("name, plan, tasks, reply, marker, gate, expect, must", CASES, ids=[c[0] for c in CASES])
def test_final_due(name, plan, tasks, reply, marker, gate, expect, must):
    got, out = run(plan, tasks, reply, marker, gate)
    assert got == expect, name
    assert must is None or must in out, name

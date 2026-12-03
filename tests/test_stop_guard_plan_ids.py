#!/usr/bin/env python3
"""The Stop guard's plan carriers: lettered item ids and carrier lines with a note after the name.

Built 2026-11-29 (workspace-sync, owner "y" to fixing the guards). Two defects cost three stop rounds there:
  1. An item's id was the first NUMBER in its text, so `**B2 ...**` was item "2" and `C1`, `D1`, `E1` all
     collided as "1": `Carrier: after B2` could never resolve in a plan whose items are lettered.
  2. `Carrier: agent disk-b2 (dispatched today)` took the whole rest of the line as the agent's name.
Each case runs the real guard on a temporary project whose RESUME names the plan.
"""
import json
import os
import subprocess
import tempfile

import pytest

BLOCK_MARKER = '"decision": "block"'  # Stop hooks print a block decision on stdout and exit 0
# The repo's own copy (install.sh copies it over ~/.claude/hooks); a mutation check points
# STOPGUARD_UNDER_TEST at a broken copy instead.
GUARD = os.environ.get("STOPGUARD_UNDER_TEST") or os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "share", "hooks",
    "stop_continuation_guard.sh")

PLAN_CARRIED = """# plan
- [x] **A1 done** first.
- [ ] **B2 the worker's task.**
  Carrier: agent worker-x (dispatched 2026-11-29; the lead reviews its diff)
- [ ] **C1 integration, after B2** (it imports B2's module).
  Carrier: after B2
- [ ] **D1 the hook, after C1** (it calls C1's command).
  Carrier: after C1
"""
PLAN_GHOST = """# plan
- [ ] **B2 the worker's task.**
  Carrier: agent ghost
"""


def run(plan: str, agents: list[str]) -> bool:
    """True when the guard blocks a plain stop of a project governed by PLAN while AGENTS run."""
    with tempfile.TemporaryDirectory() as tmp:
        project = os.path.join(tmp, "proj")
        os.makedirs(project)
        with open(os.path.join(project, "plan.md"), "w") as f:
            f.write(plan)
        with open(os.path.join(project, "RESUME.md"), "w") as f:
            f.write("# RESUME\n\n### Plan\n- `plan.md` - the plan.\n\n## Next\n")
        env = dict(os.environ, CLAUDE_CONFIG_DIR=tmp, CCLAUDE_STOPGUARD_MODE="enforce", CLAUDE_PROJECT_DIR=project)
        env.pop("CCAGE_AUTONOMOUS", None)
        env.pop("CCAGE_SLOT", None)
        tasks = [{"id": "t%d" % i, "name": n, "type": "subagent", "status": "running"} for i, n in enumerate(agents)]
        payload = {"session_id": "s-plan-ids", "cwd": project, "last_assistant_message": "Waiting on worker-x, which must return the B2 diff before C1 can start.", "background_tasks": tasks}
        r = subprocess.run(["bash", GUARD], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=60)
        return BLOCK_MARKER in (r.stdout or "")


CASES = [
    # (name, plan, running agents, expect block)
    ("lettered ids, chain carried by a live agent with a note after its name", PLAN_CARRIED, ["worker-x"], False),
    ("the same chain once the agent has finished", PLAN_CARRIED, [], True),
    ("an agent carrier naming no running agent", PLAN_GHOST, ["worker-x"], True),
]



@pytest.mark.parametrize("name, plan, agents, expect", CASES, ids=[c[0] for c in CASES])
def test_plan_ids(name, plan, agents, expect):
    assert run(plan, agents) == expect, name

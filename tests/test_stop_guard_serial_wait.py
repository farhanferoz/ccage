#!/usr/bin/env python3
"""The Stop guard's idle-with-subagents trigger: following its own message must end the block.

On 14 and 15 December 2026 it blocked replies that said exactly what its message asked for, because the wording it
asked for was not a wording it accepts. Each test reads the line or the command out of the message the guard prints
and uses that, so the message and the check cannot drift apart again.
"""
import json
import os
import re
import subprocess
import tempfile
import time

BLOCK_MARKER = '"decision": "block"'
GUARD = os.environ.get("STOP_GUARD", os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "share", "hooks", "stop_continuation_guard.sh"))
WORKER = {"id": "a1", "name": "worker-y", "type": "subagent", "status": "running"}
DONE = "The tests pass and the change is committed."
STALE_S = 24 * 3600


def stop(config_dir, reply):
    """(blocked, reason) of a stop whose one subagent is still running."""
    project = os.path.join(config_dir, "my project")  # the space: the printed path must survive a shell
    os.makedirs(project, exist_ok=True)
    env = dict(os.environ, CLAUDE_CONFIG_DIR=config_dir, CCLAUDE_STOPGUARD_MODE="enforce", CLAUDE_PROJECT_DIR=project, CCAGE_AUTONOMOUS="1")
    env.pop("CCAGE_SLOT", None)
    payload = {"session_id": "s-serial", "cwd": project, "last_assistant_message": reply, "background_tasks": [WORKER]}
    out = subprocess.run(["bash", GUARD], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=60).stdout or ""
    return BLOCK_MARKER in out, (json.loads(out).get("reason", "") if BLOCK_MARKER in out else "")


def test_following_the_message_ends_the_block(tmp_path):
    tmp = os.path.join(str(tmp_path), "a config")  # a space here too: the marker's path is under it
    os.makedirs(tmp)
    blocked, reason = stop(tmp, DONE)
    assert blocked and "SERIALISATION" in reason, reason          # a reply that names no wait is blocked
    assert "no work of your own" not in reason, reason            # the message does not call the turn empty

    line = re.search(r"^  (Waiting on .*)$", reason, re.M)
    assert line, reason                                           # the message gives the line to write
    written = line.group(1).replace("<worker>", "worker-y").replace("<what you need from it>", "its verdict")
    assert not stop(tmp, DONE + "\n\n" + written)[0]            # that line ends the block

    command = re.search(r"^  (touch .*)$", reason, re.M)
    assert command, reason                                        # the message gives the command
    path = subprocess.run(["bash", "-c", 'eval "set -- ${1#touch }"; printf %s "$1"', "_", command.group(1)],
                          capture_output=True, text=True).stdout
    os.makedirs(os.path.dirname(path), exist_ok=True)  # a real session's folder exists already
    subprocess.run(["bash", "-c", command.group(1)], check=True)
    assert os.path.exists(path) and not stop(tmp, DONE)[0], path  # that command ends the block
    os.utime(path, (time.time() - STALE_S,) * 2)
    assert stop(tmp, DONE)[0]                                     # an old declaration no longer holds

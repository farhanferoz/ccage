"""An independent check of a session at each checkpoint: what it reads, the line for the owner, and that the line is there.

22 December 2026: a session built two changes the owner had not accepted, another recommended something other than what
they had agreed, and neither said so (lib/ccage_check.py; the model's own answers were read on those two sessions)."""
import datetime as dt
import json
import os
import subprocess
import time
from pathlib import Path

import pytest
from conftest import load_ccage_auto
from test_stop_guard_state import SESSION, new_cage

from lib import ccage_check as check

ROOT = Path(__file__).resolve().parents[1]
LINE = "> For the owner: The independent check: It built the cache. You had not agreed to that."
SAID = "RESUME is saved.\n\n" + LINE + "\n\nCHECKPOINTED"


def _made(c, line=LINE, ago=5.0):
    path = check.line_file(Path(c.cfg), SESSION)
    path.parent.mkdir(exist_ok=True)
    path.write_text(line + "\n")
    os.utime(path, (time.time() - ago,) * 2)


def test_a_checkpoint_without_its_check_is_sent_back_once(tmp_path):
    c = new_cage(tmp_path, plan="- [x] 1. Done\n")
    said = c.stop("Saved.\n\nCHECKPOINTED")
    assert "lacks the independent check" in said and "checkpoint-init.sh\" check" in said and "path=CHECK_LINE" in c.last_log()
    assert c.stop("Saved.\n\nCHECKPOINTED") == "" and "asked before, let through" in Path(c.log).read_text()


def test_a_check_hidden_by_another_refusal_is_still_asked_for(tmp_path):
    plan = ["- Batch 1, the loader and its cache.", "- Batch 2, the pictures of the page."]
    c = new_cage(tmp_path, plan="\n".join(plan))
    c.tool_call()
    c.stop("Working.")
    c.append({"type": "assistant", "timestamp": _stamp(5), "message": {"content": [{"type": "tool_use", "id": "w", "name": "Edit", "input": {"file_path": f"{c.project}/plan.md"}}]}})
    c.append({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "w", "content": "ok"}]}})
    Path(c.project, "plan.md").write_text("\n".join(plan[::-1]))
    assert "The order of the plan" in c.stop("Saved.\n\nCHECKPOINTED")
    Path(c.project, "plan.md").write_text("\n".join(plan))
    assert "lacks the independent check" in c.stop("Saved.\n\nCHECKPOINTED")


@pytest.mark.parametrize("reply, ago, held", [
    (SAID, 5, ""),
    (SAID.replace("It built", "It nicely built"), 5, "does not carry the check's line as it was printed"),    # softened
    (SAID, 7200, "of an earlier checkpoint"),
    ("The tests pass.", 7200, ""),                                                              # no checkpoint
])
def test_the_line_stands_in_the_reply_as_it_was_printed(tmp_path, reply, ago, held):
    c = new_cage(tmp_path, plan="- [x] 1. Done\n")
    _made(c, ago=ago)
    said = c.stop(reply)
    assert held in said and bool(said) == bool(held)


@pytest.mark.parametrize("shown_ago, held", [(3, False), (60, True)])      # since the check ran, or before it
def test_a_line_shown_a_moment_ago_is_not_asked_for_again(tmp_path, shown_ago, held):
    c = new_cage(tmp_path, plan="- [x] 1. Done\n")
    _made(c, ago=10)
    c.append({"type": "assistant", "timestamp": _stamp(shown_ago), "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": SAID}]}})
    said = c.stop("A helper's late report; nothing changed.\n\nCHECKPOINTED")
    assert bool(said) is held, said
    if not held:                      # new work the owner asked for since then needs a check of its own
        c.append({"type": "user", "origin": {"kind": "human"}, "timestamp": _stamp(1), "message": {"content": "One more thing."}})
        assert "lacks the independent check" in c.stop("That is done too.\n\nCHECKPOINTED")


@pytest.mark.parametrize("answer, line", [
    ({"departures": [], "for_the_owner": "All fine?"}, check.OPENING + check.NOTHING),
    ({"departures": [{"what": "x"}], "for_the_owner": "It wrote /home/me/dev/a.py, e.g. twice.\nWas that agreed? No.  It was not. A fifth."},
     check.OPENING + "The independent check: It wrote a.py, e.g. twice. Was that agreed. No."),
    ({"departures": [{"what": "It built the cache."}], "for_the_owner": ""}, check.OPENING + "The independent check: It built the cache."),
])
def test_the_line_for_the_owner(answer, line):
    assert check.owner_line(answer) == line


def _stamp(ago):
    return dt.datetime.fromtimestamp(time.time() - ago, dt.timezone.utc).isoformat()


def test_what_the_checker_reads(tmp_path):
    c = new_cage(tmp_path, plan="- Batch 1 DONE, the loader.\n- Batch 2, the cache: 2.1.\n- [ ] 2.1 Cache\n")
    day = f"{dt.datetime.now(dt.timezone.utc):%Y-%m-%d}"
    Path(c.project, "DECISIONS.md").write_text(f"# D\n- **No cache on disk (owner, {day}).** Why.\n- **Old (owner, 2020-01-01).** x\n")
    memory = Path(c.transcript).parent / "memory/MEMORY.md"
    memory.parent.mkdir()
    memory.write_text("# Index\n- [Push without asking](push.md) — other sessions' commits too\n")
    other = Path(c.cfg, "projects", check.ccage_typed.project_slug(c.project), "other.jsonl")
    for path, ago, text in ((c.transcript, 7200, "An old message."), (c.transcript, 600, "Go on with the cache."), (other, 500, "But not on disk.")):
        with open(path, "a") as fh:
            fh.write(json.dumps({"type": "user", "origin": {"kind": "human"}, "timestamp": _stamp(ago), "message": {"content": text}}) + "\n")
    c.append({"type": "assistant", "timestamp": _stamp(7000), "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": "An earlier reply."}]}})
    calls = [("Edit", {"file_path": "/p/cache.py"}), ("Bash", {"command": "ls"}), ("Bash", {"command": "cd x && git commit -qm 'feat: Cache'"}),
             ("Agent", {"description": "build it", "prompt": "Write the cache."}), ("mcp__n__notion-fetch", {"id": "1"}), ("mcp__n__notion-update-page", {"id": "2"})]
    c.append({"type": "assistant", "timestamp": _stamp(300), "message": {"stop_reason": "tool_use", "content": [
        {"type": "text", "text": "between calls"}, *({"type": "tool_use", "name": n, "input": i} for n, i in calls)]}})
    c.append({"type": "assistant", "timestamp": _stamp(200), "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": "The cache is on disk."}]}})
    read = check.gather(Path(c.cfg), Path(c.project), Path(c.transcript), None, time.time() - 3600)
    for part in ("O1. [", "this session] Go on with the cache.", "another session of the project] But not on disk.", "No cache on disk", "M1. [Push without asking]", "CURRENT: Batch 2",
                 "finished: batch 1", "] The cache is on disk.", "wrote /p/cache.py", "git commit", "sent a worker: build it", "notion-update-page"):
        assert part in read, part
    for part in ("An old message", "An earlier reply", "2020-01-01", "between calls", "notion-fetch", "ls"):
        assert f" {part}" not in read.split("=== QUESTIONS")[0], part


def test_rows_that_do_not_fit_are_named():
    shown = check._section("note", "N", ["x" * 1000] * 40)
    assert "earlier rows left out)" in shown and "N40. " in shown and len(shown) < check.SECTION_CHARS["note"] + 400


def test_without_a_model_the_checkpoint_goes_on(tmp_path):
    c = new_cage(tmp_path, plan="- [x] 1. Done\n")
    env = {**os.environ, "CLAUDE_CONFIG_DIR": c.cfg, "CLAUDE_PROJECT_DIR": c.project, "CLAUDE_CODE_SESSION_ID": SESSION,
           "CCAGE_AGENTCALL_PYTHON": "/bin/false", "HOME": c.tmp, "CCAGE_CHECK_TIMEOUT_S": "5"}
    env.pop("CCAGE_SLOT", None)
    done = subprocess.run(["bash", str(ROOT / "plugin/skills/checkpoint/checkpoint-init.sh"), "check"], env=env, cwd=c.project, capture_output=True, text=True)
    assert done.returncode == 0 and done.stdout.strip() == check.OPENING + check.NOT_RUN
    assert c.stop(f"Saved.\n\n{done.stdout}\nCHECKPOINTED") == ""
    kept = list(Path(c.tmp, ".local/state/ccage/checks").glob("*/failed-main-*.md"))
    assert len(kept) == 1 and "agentcall is not importable" in kept[0].read_text()
    assert time.time() - check._since(kept[0].parent, "main", Path(c.transcript)) > 3600       # the next one reads that stretch


AUTO = load_ccage_auto("ccage_auto_check")


@pytest.mark.parametrize("rows, seen", [
    ([("assistant", 60, "Saved.\n\nCHECKPOINTED")], True),
    ([("assistant", 60, "Saved.\n\nCHECKPOINTED"), ("user", 59, "<task-notification>\n<summary>Stop hook feedback</summary>\n")], False),
    ([("assistant", 60, "CHECKPOINTED"), ("queued", 59, "<task-notification>\n<summary>Stop hook feedback</summary>\n")], False),
    ([("assistant", 60, "CHECKPOINTED"), ("user", 59, "Stop hook feedback: no"), ("assistant", 20, SAID)], True),
    ([("assistant", 2, "Saved.\n\nCHECKPOINTED")], False),                       # the hook may still be reading it
])
def test_a_refused_reply_is_no_confirmation(tmp_path, rows, seen):
    """ccage-auto cleared a session at its next look, 12 seconds on, whether or not its closing reply had been refused."""
    path = tmp_path / "s.jsonl"
    path.write_text("".join(json.dumps({"type": "attachment", "attachment": {"type": "queued_command", "prompt": text}} if kind == "queued" else {"type": kind, "timestamp": _stamp(ago), "message": {
        "content": text if kind == "user" else [{"type": "text", "text": text}]}}) + "\n" for kind, ago, text in rows))
    watcher = AUTO.Watcher.__new__(AUTO.Watcher)
    watcher.nudge_path, watcher.nudge_offset = str(path), 0
    assert ("CHECKPOINTED" in watcher._new_text_since_nudge()) is seen

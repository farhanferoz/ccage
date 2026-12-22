"""A session that enters a worktree takes its conversation file to another project folder; ccage-auto goes with it
(tracecraft, 2026-12-21: it watched an older conversation in the launch folder and never saw the checkpoint)."""
import json
import os
import threading
import time
from pathlib import Path

import pytest

from conftest import load_ccage_auto

AUTO = load_ccage_auto("ccage_auto_moves")


def _reply(path: Path, text: str) -> None:
    row = {"type": "assistant", "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(time.time() - 60)),
           "message": {"role": "assistant", "stop_reason": "end_turn", "content": [{"type": "text", "text": text}]}}
    with path.open("a") as fh:
        fh.write(json.dumps(row) + "\n")


@pytest.fixture
def moved(tmp_path, monkeypatch):
    """A watcher nudged in the launch folder, where an older conversation of this run lies too, whose session then
    entered a worktree, where another session writes too. Records also lie there of a crashed session whose pid the
    watcher's child got, and of a `claude -p` ours started."""
    child, script, session = 100, 101, 102
    monkeypatch.setattr(AUTO._ccage_typed, "_processes", lambda: {
        1: (0, "init"), child: (1, "bash"), session: (child, "claude"), script: (session, "claude")})
    monkeypatch.delenv("CCAGE_SLOT", raising=False)
    repo, tree, config = tmp_path / "repo", tmp_path / "repo" / "tree", tmp_path / "cage"
    home, there = (config / "projects" / AUTO.cwd_slug(str(p)) for p in (repo, tree))
    for folder in (tree, home, there, config / "sessions"):
        folder.mkdir(parents=True)
    watcher = AUTO.Watcher(AUTO.Config([]), master_fd=-1, write_lock=threading.Lock(), cwd=str(repo), sdir=str(home),
                           logf=None, pid=child)
    watcher.start_time -= 60
    (home / "mine.jsonl").write_text("")
    for pid, name in ((child, "older"), (script, "other"), (session, "mine")):
        record = config / "sessions" / f"{pid}.json"
        record.write_text(json.dumps({"pid": pid, "sessionId": name, "cwd": str(tree)}))
    watcher._follow_session()
    watcher.nudge_path = watcher.clear_path = watcher.last_path = str(home / "mine.jsonl")
    watcher.nudge_offset, watcher.nudge_at = 0, time.time() - 5
    (home / "mine.jsonl").rename(there / "mine.jsonl")
    _reply(home / "older.jsonl", "an earlier conversation, written to last")
    _reply(there / "other.jsonl", "the other session's, newer than ours")
    os.utime(there / "mine.jsonl", (time.time() - 30,) * 2)
    return watcher, repo, tree, there, record


def test_a_move_is_the_same_conversation_and_its_checkpoint_is_seen(moved):
    watcher, repo, _, there, record = moved
    assert watcher.folder.transcript(watcher.start_time) is None        # moved since the last look: nothing, not a guess
    watcher._follow_session()
    assert watcher.folder.transcript(watcher.start_time) == str(there / "mine.jsonl") == watcher.last_path
    assert not watcher._is_cleared(watcher.clear_path)
    assert not watcher._confirmed()
    (repo / "RESUME.md").write_text("state")
    _reply(there / "mine.jsonl", "Saved.\n\nCHECKPOINTED")
    assert watcher._confirmed()
    record.write_text(json.dumps({**json.loads(record.read_text()), "sessionId": "next"}))   # /clear: no file yet
    watcher._follow_session()
    assert watcher.sdir == str(there) and not watcher._is_cleared(watcher.clear_path)
    _reply(there / "next.jsonl", "hello")
    watcher._follow_session()
    assert watcher._is_cleared(watcher.clear_path)


def test_a_worktree_without_a_resume_is_told_where_it_is_and_its_own_counts(moved):
    watcher, repo, tree, _, _ = moved
    (repo / "RESUME.md").write_text("state")
    assert watcher.folder.resume_name() == "RESUME.md"
    watcher._follow_session()
    assert watcher.folder.resume_name() == f"RESUME.md (at {repo / 'RESUME.md'})"
    os.utime(repo / "RESUME.md", (1, 1))
    (tree / "RESUME.md").write_text("the worktree's own")
    assert watcher._confirmed() is False and watcher.folder.resume_name() == "RESUME.md"


def test_a_row_written_before_the_watcher_was_built_is_the_sessions(tmp_path, monkeypatch):
    """The child runs on while its launcher is held up: its first row was taken for an earlier session's, and one
    that wrote no other was never nudged (a loaded Mac, 2026-12-22)."""
    row, seen = tmp_path / "first.jsonl", []

    def held_up():
        while not row.exists():
            time.sleep(0.01)
        time.sleep(0.05)        # past the coarser clock that stamps files

    monkeypatch.setenv("SHELL", "/bin/bash")
    monkeypatch.setenv("CCAGE_AUTOCK_EXEC", f"touch '{row}'")
    monkeypatch.setattr(AUTO, "raw_terminal", held_up)
    cfg = AUTO.Config([])
    cfg.takeover = False
    AUTO.run_proxy(cfg, str(tmp_path), str(tmp_path), str(tmp_path / "log"), None,
                   starting=lambda watcher: seen.append(watcher.folder.transcript(watcher.start_time)))
    assert seen == [str(row)]

"""What the owner wrote after the previous session last saved RESUME (`ccage_typed.py unsaved`, shown at session start)."""
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
from conftest import load_ccage_auto

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
import ccage_typed as t  # noqa: E402

PROJECT = "/home/x/dev/app"
HUMAN = {"origin": {"kind": "human"}}


def said(second, text, queued=False):
    at = {"timestamp": f"2026-12-20T11:00:{second:02d}Z", "entrypoint": "cli"}
    if queued:
        return {"type": "attachment", "attachment": {"type": "queued_command", "prompt": [{"type": "text", "text": text}], **HUMAN}, **at}
    return {"type": "user", "message": {"content": text}, **HUMAN, **at}


def call(second, tool, given, refused=False, output=""):
    use = {"type": "tool_use", "id": f"c{second}", "name": tool, "input": given}
    result = {"type": "tool_result", "tool_use_id": f"c{second}", "content": output, **({"is_error": True} if refused else {})}
    at = {"timestamp": f"2026-12-20T11:00:{second:02d}Z"}
    return [{"type": "assistant", "message": {"content": [use]}, **at}, {"type": "user", "message": {"content": [result]}, **at}]


SAVE = {"command": "python3 - <<'E'\np='RESUME.md'; s=open(p).read()\nopen(p,'w').write(s)\nE"}


@pytest.fixture
def unsaved(tmp_path, capsys):
    folder = tmp_path / "projects" / t.project_slug(PROJECT)
    folder.mkdir(parents=True)

    def run(rows, name="old", age=10, resume="RESUME.md"):
        path = folder / f"{name}.jsonl"
        path.write_text("".join(json.dumps(r) + "\n" for r in rows))
        os.utime(path, (1_797_760_000 - age,) * 2)
        assert t.main(["unsaved", "--config", str(tmp_path), "--project", PROJECT, "--resume", f"{PROJECT}/{resume}",
                       "--session", "new"]) == 0
        return capsys.readouterr().out
    return run


def test_a_row_of_an_unknown_shape_ends_no_reader(tmp_path):
    """An `origin` that is text raised in every reader of what the owner typed, as did a line nested past Python's limit."""
    odd = [{"type": "user", "origin": "human", "message": {"content": "x"}}, {"type": "user", "message": 7, **HUMAN},
           {"type": "attachment", "attachment": {"type": "queued_command", "prompt": "x", "origin": "human"}},
           {"type": "attachment", "attachment": "text"}, {"type": "assistant", "message": "text"},
           {"type": "assistant", "message": {"usage": 7}}, ["assistant", "human"], "assistant"]
    lines = [json.dumps(row) for row in odd] + ['{"type": "assistant", "human": ' + "[" * 200_000 + "]" * 200_000 + "}", '{"type": "assist']
    used = {"type": "assistant", "message": {"model": "m", "usage": {"input_tokens": 7}, "content": []}}
    path = tmp_path / "s.jsonl"
    path.write_text("\n".join([json.dumps(said(1, "go on")), json.dumps(used), *lines]) + "\n")
    assert t.ccage_plan.user_texts(path)[0] == "go on"
    assert [t.typed_text(row) for _, row in t.typed_rows(path, 0.0) if t.typed_text(row)] == ["go on"]
    assert t.last_write_at(path, Path("RESUME.md")) == 0.0
    assert load_ccage_auto("ccage_auto_odd_rows").latest_usage(str(path))[0] == 7


def test_a_refused_save_is_no_save(unsaved):
    """The automl session of 2026-12-20: its last save was refused, so the owner's last words were nowhere."""
    rows = [said(1, "build the page"), *call(2, "Bash", SAVE), said(3, "stop sending figures", queued=True),
            said(4, "fix the process"), *call(5, "Bash", SAVE, refused=True)]
    out = unsaved(rows)
    assert "2 message(s)" in out and "stop sending figures" in out and "fix the process" in out and "build the page" not in out
    assert "old.jsonl" in out
    died = 'Traceback (most recent call last):\n  File "<stdin>", line 2, in <module>\nAssertionError\n24988 RESUME.md'
    assert "2 message(s)" in unsaved(rows + call(6, "Bash", SAVE, output=died))     # `wc` after it hid the exit code
    assert unsaved(rows + call(6, "Bash", SAVE)) == ""


def test_a_conversation_that_ended_in_a_worktree_is_read_if_it_began_here(unsaved, tmp_path):
    """EnterWorktree moves the file to the worktree's folder; one begun there is another session's (its own RESUME)."""
    unsaved([])
    tree = tmp_path / "projects" / (t.project_slug(PROJECT) + "--claude-worktrees-fix")
    tree.mkdir()
    for name, began in (("moved", PROJECT), ("theirs", f"{PROJECT}/.claude/worktrees/fix")):
        (tree / f"{name}.jsonl").write_text(json.dumps({**said(1, f"rule from {name}"), "cwd": began}) + "\n")
    out = unsaved([])
    assert "rule from moved" in out and "rule from theirs" not in out


def test_a_short_session_in_between_does_not_hide_the_ruling(unsaved):
    unsaved([said(1, "an older one")], name="oldest", age=30)
    unsaved([*call(2, "Bash", SAVE), said(3, "drop the third arm")], name="old", age=20)
    out = unsaved([said(4, "status?")], name="mid", age=10)
    assert "drop the third arm" in out and "status?" in out and "old.jsonl and " in out and "an older one" not in out


@pytest.mark.parametrize("tool, given, saves", [
    ("Edit", {"file_path": f"{PROJECT}/RESUME.md"}, True),
    ("Write", {"file_path": f"{PROJECT}/RESUME.b.md"}, False),      # another slot's
    ("Edit", {"file_path": "/home/x/dev/other/RESUME.md"}, False),
    ("Bash", {"command": "sed -i 's/a/b/' notes.txt\ncat RESUME.md"}, False),
    ("Bash", {"command": "cat notes > ../other/RESUME.md"}, False),
    ("Bash", {"command": "cd /home/x/dev/other; cat notes > RESUME.md"}, False),
    ("Bash", {"command": f"cd {PROJECT} && cat notes > RESUME.md"}, True),
    ("Edit", {"file_path": "RESUME.md"}, True),
    ("Bash", {"command": "cat >> RESUME.md <<'E'\nx\nE"}, True),
    ("Bash", {"command": "sed -i 's/a/b/' RESUME.md"}, True),
    ("Bash", {"command": "cp /tmp/new.md ./RESUME.md"}, True),
    ("Bash", {"command": "cp RESUME.md /tmp/before.md"}, False),
    ("Bash", {"command": "sed -n 1,40p RESUME.md > /tmp/x 2>&1"}, False),
    ("Bash", {"command": "cat >> RESUME.b.md <<'E'\nx\nE"}, False),
])
def test_what_counts_as_a_save(unsaved, tool, given, saves):
    assert (unsaved([said(1, "a ruling"), *call(2, tool, given)]) == "") is saves


def test_only_the_owners_own_words_in_the_previous_session(unsaved):
    """Neither this session, a script's run, ccage's own prompts nor a command is something left unsaved."""
    ping = "[keep-warm] Automated cache refresh while you are away"
    assert unsaved([said(1, "Resume the task from RESUME.md — continue"), said(2, "/checkpoint"), said(3, ping),
                    said(4, "[weekly-limit floor] Remaining weekly capacity is 5%"), said(5, "INFO: the job has ended"),
                    said(6, "<command-message>x</command-message>\n<command-name>/checkpoint</command-name>")]) == ""
    assert "use /mnt/z" in unsaved([said(1, "/data is full, use /mnt/z")])
    assert "wrong axis" in unsaved([said(1, "/mnt/z/fig.png has the wrong axis")])
    unsaved([said(1, "a ruling")])
    out = unsaved([said(1, "typed here")], name="new", age=1)
    assert "a ruling" in out and "typed here" not in out
    out = unsaved([{**said(1, "a script's prompt"), "entrypoint": "sdk-cli"}], name="script", age=0)
    assert "a ruling" in out and "script's" not in out


def test_a_session_still_open_in_another_terminal_is_not_the_previous_one(unsaved, tmp_path):
    unsaved([said(1, "a ruling")])
    live = [said(1, "typed in the other terminal")]
    (tmp_path / "sessions").mkdir()
    record = tmp_path / "sessions" / "1.json"
    program = tmp_path / "claude"
    program.symlink_to(shutil.which("sleep"))
    with subprocess.Popen(["sleep", "30"]) as stranger:     # it got the pid of a session that crashed
        record.write_text(json.dumps({"pid": stranger.pid, "sessionId": "other"}))
        assert "other terminal" in unsaved(live, name="other", age=1)
        stranger.kill()
    with subprocess.Popen([program, "30"]) as other:
        record.write_text(json.dumps({"pid": other.pid, "sessionId": "other"}))
        out = unsaved(live, name="other", age=1)
        assert "a ruling" in out and "other terminal" not in out
        other.kill()
    assert "other terminal" in unsaved(live, name="other", age=1)      # it has ended
    # Our own process still names the conversation that /clear just left.
    record.write_text(json.dumps({"pid": os.getppid(), "sessionId": "other"}))
    assert "other terminal" in unsaved(live, name="other", age=1)


def test_the_setting_caps_the_list_and_switches_it_off(unsaved, monkeypatch):
    rows = [said(i, f"word {i}") for i in range(1, 6)]
    out = unsaved(rows)
    assert "5 message(s)" in out and "(2 earlier" in out and "word 3" in out and "word 2" not in out
    monkeypatch.setenv(t.UNSAVED_ENV, "0")
    assert unsaved(rows) == ""

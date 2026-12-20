"""What the owner wrote after the previous session last saved RESUME (`ccage_typed.py unsaved`, shown at session start)."""
import json
import os
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
import ccage_typed as t  # noqa: E402

PROJECT = "/home/x/dev/app"
HUMAN = {"origin": {"kind": "human"}}


def said(second, text, queued=False):
    at = {"timestamp": f"2026-12-20T11:00:{second:02d}Z", "entrypoint": "cli"}
    if queued:
        return {"type": "attachment", "attachment": {"type": "queued_command", "prompt": [{"type": "text", "text": text}], **HUMAN}, **at}
    return {"type": "user", "message": {"content": text}, **HUMAN, **at}


def call(second, tool, given, refused=False):
    use = {"type": "tool_use", "id": f"c{second}", "name": tool, "input": given}
    result = {"type": "tool_result", "tool_use_id": f"c{second}", "content": "", **({"is_error": True} if refused else {})}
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


def test_a_refused_save_is_no_save(unsaved):
    """The automl session of 2026-12-20: its last save was refused, so the owner's last words were nowhere."""
    rows = [said(1, "build the page"), *call(2, "Bash", SAVE), said(3, "stop sending figures", queued=True),
            said(4, "fix the process"), *call(5, "Bash", SAVE, refused=True)]
    out = unsaved(rows)
    assert "2 message(s)" in out and "stop sending figures" in out and "fix the process" in out and "build the page" not in out
    assert "old.jsonl" in out
    assert unsaved(rows + call(6, "Bash", SAVE)) == ""


@pytest.mark.parametrize("tool, given, saves", [
    ("Edit", {"file_path": f"{PROJECT}/RESUME.md"}, True),
    ("Write", {"file_path": f"{PROJECT}/RESUME.b.md"}, False),      # another slot's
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
    assert unsaved([said(1, "Resume the task from RESUME.md — continue"), said(2, "/checkpoint")]) == ""
    unsaved([said(1, "a ruling")])
    assert unsaved([said(1, "typed here")], name="new", age=1).count("a ruling") == 1
    assert unsaved([{**said(1, "a script's prompt"), "entrypoint": "sdk-cli"}], name="script", age=0).count("a ruling") == 1


def test_the_setting_caps_the_list_and_switches_it_off(unsaved, monkeypatch):
    rows = [said(i, f"word {i}") for i in range(1, 6)]
    out = unsaved(rows)
    assert "5 message(s)" in out and "(2 earlier" in out and "word 3" in out and "word 2" not in out
    monkeypatch.setenv(t.UNSAVED_ENV, "0")
    assert unsaved(rows) == ""

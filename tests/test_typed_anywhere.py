"""Is the owner away, and are quoted words theirs: read over every session of the machine (lib/ccage_typed.py).

22 December 2026: a session took the owner to be away 14 seconds after they had typed in another one, and built two
changes they had not accepted."""
import datetime as dt
import json
import os
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
import ccage_typed as t

NOW = 1_800_000_000.0
PROJECT = "/work/demo"
SLUG = t.project_slug(PROJECT)
MIN = 60.0


@pytest.fixture(autouse=True)
def _defaults(monkeypatch):
    for name in (t.QUESTION_AWAY_ENV, t.LEFT_AWAY_ENV, t.ATTENDED_WINDOW_ENV, t.INJECTION_TOLERANCE_ENV):
        monkeypatch.delenv(name, raising=False)


def _row(ago_s: float, text: str, kind: str = "user", entry: str = "cli") -> str:
    row = {"type": kind, "entrypoint": entry, "timestamp": dt.datetime.fromtimestamp(NOW - ago_s, dt.timezone.utc).isoformat()}
    if kind == "user":
        row |= {"origin": {"kind": "human"}, "message": {"content": text}}
    else:
        row["message"] = {"stop_reason": "end_turn", "content": [{"type": "text", "text": text}]}
    return json.dumps(row)


def _session(home: Path, folder: str, *rows: str, slug: str = SLUG) -> Path:
    path = home / folder / "projects" / slug / f"{folder.strip('.')}-{len(rows)}.jsonl"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(rows) + "\n")
    os.utime(path, (NOW, NOW))
    return home / folder


def test_away_only_when_silent_in_every_session(tmp_path):
    here = _session(tmp_path, ".claude-demo--slot", _row(40 * MIN, "Start on the plan."))
    question = (NOW - 35 * MIN, "Shall I build it?")
    assert not t.owner_away(here, NOW).said_so
    assert "35 minutes" in t.left_unanswered(question, NOW, here)
    _session(tmp_path, ".claude-other", _row(14, "Why do we want to untick those?"), slug="-work-other")
    assert t.owner_away(here, NOW) is None
    assert t.left_unanswered(question, NOW, here) == ""


@pytest.mark.parametrize("other, away", [
    ([(2 * MIN, "How far is it?")], False),                       # they say it here and go on there
    ([(6 * MIN, "How far is it?")], True),                        # the same, then six minutes of silence
    ([(20 * MIN, "I am off."), (4 * MIN, "Back. Go on.")], False),
])
def test_leaving_words_need_silence_everywhere(tmp_path, other, away):
    here = _session(tmp_path, ".claude-demo", _row(8 * MIN, "I'm off, over to you."))
    _session(tmp_path, ".claude-other", *(_row(ago, text) for ago, text in other))
    found = t.owner_away(here, NOW)
    assert (found is not None and found.said_so) == away


def test_leaving_words_of_an_earlier_sitting_are_over(tmp_path):
    here = _session(tmp_path, ".claude-demo", _row(200 * MIN, "I'm off."), _row(7 * MIN, "Go on."))
    assert t.owner_away(here, NOW) is None


@pytest.mark.parametrize("row", [
    _row(MIN, "Started by the session dgx:demo at the owner's request."),
    _row(MIN, "INFO: the merge is done."),
    _row(MIN, "<command-name>/clear</command-name>"),
    _row(MIN, "Check the logs.", entry="sdk-cli"),
])
def test_what_the_owner_did_not_type(tmp_path, row):
    assert t.typed_anywhere(_session(tmp_path, ".claude-demo", row), NOW - 30 * MIN) == []


def test_ccage_autos_own_keystrokes_are_known_by_their_marker(tmp_path):
    here = _session(tmp_path, ".claude-demo--slot", _row(MIN, "Go on with the next batch."))
    marker = here / "stop_guard_state" / f"{SLUG}.slot.injected"
    marker.parent.mkdir()
    marker.touch()
    os.utime(marker, (NOW - MIN, NOW - MIN))
    assert t.typed_anywhere(here, NOW - 30 * MIN) == []


def test_a_config_folder_of_its_own_reads_nothing_else(tmp_path):
    _session(tmp_path / "home", ".claude-demo", _row(MIN, "Go on."))
    assert t.typed_anywhere(tmp_path / "elsewhere" / "config", NOW - 30 * MIN) == []


LONG = "No, don't drop the ten groups yet. Keep them until the new one is read. Then we delete the results of it"
PASTE = 'See:\n<pasted_content id="a1">\nThese are pasted words of somebody else, not theirs at all.\n</pasted_content id="a1">'


@pytest.mark.parametrize("line, holds", [
    ('Batch 3 (owner, 22 December, ~15:37 UTC: "Yes, both approved", to "Shall I build the locks?")', True),
    ('owner: "Yes, both approved."', False),                                        # few words, no question
    ('owner: "Yes, both approved.", to "Shall I swap the batches?"', False),        # not what was asked
    ('owner: "Yes, both approved.", to "Two things are ready."', False),            # no question
    ('owner: "both approved", to "Shall I build the locks?"', False),               # part of a message
    ('owner: "Keep them until the new one is read. Then we delete the results of it."', True),
    ('owner: "No, don\u2019t drop the ten groups yet. ... Then we delete the results of it"', True),
    ('owner: "drop the ten groups yet. Keep them until the new one is read."', False),    # the "don't" is gone
    ('owner: "Then we delete the results of it. ... Keep them until the new one is read."', False),    # turned round
    ('owner: "These are pasted words of somebody else, not theirs at all."', False),
    ('owner: "... ... ... ... ... ... ... ..."', False),
    ('Batch 3, no words at all', False),
])
def test_owner_quote(tmp_path, line, holds):
    here = _session(tmp_path, ".claude-demo",
                    _row(50 * MIN, "Shall I swap the batches?", "assistant"), _row(49 * MIN, "Later."),
                    _row(41 * MIN, "Two things are ready.\n\n**Shall I build the `locks`?** I recommend yes.", "assistant"),
                    _row(40 * MIN, "Yes, both approved."))
    _session(tmp_path, ".claude-other", _row(30 * MIN, LONG), _row(29 * MIN, PASTE), slug="-work-other")
    assert t.OwnerWords(here, PROJECT).quote(line, NOW - 60 * MIN)[0] is holds
    assert t.OwnerWords(here, PROJECT).quote(line, NOW - 20 * MIN)[0] is False     # typed before the order last changed


def test_a_message_with_quotation_marks_can_be_quoted(tmp_path):
    here = _session(tmp_path, ".claude-demo", _row(MIN, 'The note says "ready" on top, and that\'s wrong for this page. Take it off.'))
    assert t.OwnerWords(here, PROJECT).quote('owner: "The note says ready on top, and that\'s wrong for this page."', 0.0)[0]


def test_the_project_of_a_command_that_changed_folder(tmp_path, monkeypatch):
    here = _session(tmp_path, ".claude-demo", json.dumps({"cwd": PROJECT, "type": "user"}))
    monkeypatch.delenv("CLAUDE_PROJECT_DIR", raising=False)
    monkeypatch.setenv("CLAUDE_CODE_SESSION_ID", "claude-demo-1")
    monkeypatch.chdir(tmp_path)
    assert t.session_project(here) == PROJECT


def test_few_words_count_in_their_own_project_only(tmp_path):
    line = 'owner: "y", to "Shall I drop it?"'
    rows = (_row(9 * MIN, "Shall I drop it?", "assistant"), _row(8 * MIN, "y"))
    here = _session(tmp_path, ".claude-demo", _row(7 * MIN, "Go on."))
    _session(tmp_path, ".claude-other", *rows, slug="-work-other")
    assert not t.OwnerWords(here, PROJECT).quote(line, 0.0)[0]
    _session(tmp_path, ".claude-demo--slot", *rows)
    assert t.OwnerWords(here, PROJECT).quote(line, 0.0)[0]


@pytest.mark.parametrize("before_the_clear, holds", [
    (("Shall I build the locks?",), True),
    (("Shall I build the locks?", "Both batches are done."), False),       # asked earlier, but not what they were answering
])
def test_an_answer_typed_after_a_clear_finds_its_question(tmp_path, before_the_clear, holds):
    """26 December 2026: "Both approved.", typed two minutes after the question with a /clear between, counted as an answer to nothing."""
    here = _session(tmp_path, ".claude-demo", *(_row((20 - n) * MIN, said, kind="assistant") for n, said in enumerate(before_the_clear)))
    old = next((here / "projects" / SLUG).glob("*.jsonl"))
    old.rename(old.with_name("old.jsonl"))
    os.utime(old.with_name("old.jsonl"), (NOW - 15 * MIN, NOW - 15 * MIN))
    _session(tmp_path, ".claude-demo", _row(5 * MIN, "Yes, both approved."))
    assert t.OwnerWords(here, PROJECT).quote('owner: "Yes, both approved.", to "Shall I build the locks?"', 0.0)[0] is holds

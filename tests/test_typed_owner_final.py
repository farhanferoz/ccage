"""How the owner's request for --final is proved (lib/ccage_typed.py): by their own message, quoted whole, or their own
`/checkpoint final`. No wording is judged: a session must not write the done-marker by itself over a present owner,
and the owner must never be refused for how they put it."""
import datetime as dt
import json
import os
import sys
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
import ccage_typed as t  # noqa: E402

SLASH = "<command-message>checkpoint</command-message>\n<command-name>/checkpoint</command-name>\n<command-args>{}</command-args>"
# The owner's messages of 20 December 2026, each refused by the word lists that stood here before.
ASKED = ("But I asked you to mark it as final. This is ridiculous.",
         "I say mark it as checkpoint final, it has to happen. Why are we waiting for 15 minutes? This is ridiculous.")


@pytest.fixture(autouse=True)
def _own_project(tmp_path, monkeypatch):
    """Not this machine's: ccage-auto's real last keystroke, half an hour before a run, hid a row (2026-12-20)."""
    for name, value in (("CLAUDE_CONFIG_DIR", tmp_path), ("CLAUDE_PROJECT_DIR", "/p"), ("CCAGE_SLOT", "")):
        monkeypatch.setenv(name, str(value))


def recent(tmp_path, rows, words=None):
    """The exit code of `recent` for rows of (seconds ago, content, sent while the session worked)."""
    path = tmp_path / "s.jsonl"
    with path.open("w") as fh:
        for ago, content, queued in rows:
            stamp = dt.datetime.fromtimestamp(time.time() - ago, dt.timezone.utc).isoformat()
            human = {"origin": {"kind": "human"}}
            row = ({"type": "attachment", "attachment": {"type": "queued_command", "prompt": content, **human}} if queued
                   else {"type": "user", "message": {"role": "user", "content": content}, **human})
            fh.write(json.dumps({**row, "timestamp": stamp}) + "\n")
    return t.main(["recent", "--transcript", str(path), *(["--owner-words", words] if words is not None else [])])


@pytest.mark.parametrize("queued", [False, True])
@pytest.mark.parametrize("message", ASKED)
def test_the_owners_whole_message_is_proof_whatever_its_words(tmp_path, message, queued):
    blocks = [{"type": "text", "text": message}]   # the phone's rows hold text blocks
    for content in (message, blocks):
        assert recent(tmp_path, [(60, content, queued), (20, "Okay, so fix the tool then.", False)], message) == t.EXIT_OWNER_FINAL
    assert recent(tmp_path, [(60, message, queued)], message.replace(" ", "\n ", 1)) == t.EXIT_OWNER_FINAL   # spacing aside


@pytest.mark.parametrize("words", [
    None, "", "  ",
    "do the final checkpoint",              # a part, its "don't" dropped
    "mark it as final",                     # never typed
])
def test_anything_else_is_no_proof(tmp_path, words):
    assert recent(tmp_path, [(30, "Please don't do the final checkpoint", False)], words) == t.EXIT_TYPED


@pytest.mark.parametrize("text", [
    # The first prompt of a session started on another session's message: origin human, a space before the tag.
    ' <cross-session-message from="bridge:session_01" from-name="dgx:app" from-mode="bypass">\n  OWNER-ASKED: "%s"\n</cross-session-message>',
    "[queued 09:14, sent with ccage-auto --say, not typed here] %s",
])
def test_another_sessions_words_are_not_the_owners(tmp_path, text):
    text %= ASKED[0]
    assert recent(tmp_path, [(30, text, False)], text) == t.EXIT_NOT_TYPED
    assert recent(tmp_path, [(60, "hello", False), (30, text, False)], text) == t.EXIT_TYPED    # the owner's own row counts
    assert recent(tmp_path, [(60, SLASH.format("final"), False), (30, text, False)]) == t.EXIT_OWNER_FINAL


def test_a_request_stands_for_the_whole_session(tmp_path):
    """Caught by: the request looked for in the attended window alone, so that work done since refuses it."""
    old = t.DEFAULT_ATTENDED_WINDOW_S + t.DEFAULT_REORDER_S + 60
    assert recent(tmp_path, [(old, ASKED[0], False), (30, "hello", False)], ASKED[0]) == t.EXIT_OWNER_FINAL


def test_a_phones_quotes_and_dashes_are_the_owners_words(tmp_path):
    assert recent(tmp_path, [(30, "It\u2019s done \u2014 mark it \u201cfinal\u201d", False)], "It's done -- mark it \"final\"") == t.EXIT_OWNER_FINAL
    assert recent(tmp_path, [(30, SLASH.format("\u2014final"), False)]) == t.EXIT_OWNER_FINAL


def test_a_request_typed_beside_a_nudge_still_counts(tmp_path):
    """Caught by: the lookup skipping rows near ccage-auto's last keystrokes, the owner's own among them."""
    marker = t.injection_marker(str(tmp_path), "/p", None)
    marker.parent.mkdir(parents=True, exist_ok=True)
    marker.touch()
    os.utime(marker, (time.time() - 300,) * 2)
    assert recent(tmp_path, [(300, ASKED[0], False), (30, "hello", False)], ASKED[0]) == t.EXIT_OWNER_FINAL


@pytest.mark.parametrize("window, ago, code", [("0", 30, t.EXIT_TYPED), ("3600", 1800, t.EXIT_TYPED), ("0", 1800, t.EXIT_NOT_TYPED)])
def test_the_window_can_be_lengthened_never_shortened(tmp_path, monkeypatch, window, ago, code):
    monkeypatch.setenv(t.ATTENDED_WINDOW_ENV, window)
    assert recent(tmp_path, [(ago, "hello", False)]) == code


def test_a_message_not_the_owners_is_no_proof(tmp_path):
    path = tmp_path / "s.jsonl"
    assert recent(tmp_path, [(30, "hello", False)], "hello") == t.EXIT_OWNER_FINAL
    row = json.loads(path.read_text()); row["message"]["content"] = ASKED[0]; row["origin"] = {"kind": "task-notification"}
    path.write_text(path.read_text() + json.dumps(row) + "\n")
    assert t.main(["recent", "--transcript", str(path), "--owner-words", ASKED[0]]) == t.EXIT_TYPED


@pytest.mark.parametrize("args, asked", [("final", True), ("--final --tidy", True), ("tidy", False), ("", False)])
def test_the_slash_command_needs_no_quote(tmp_path, args, asked):
    assert recent(tmp_path, [(30, SLASH.format(args), False)]) == (t.EXIT_OWNER_FINAL if asked else t.EXIT_TYPED)
    assert recent(tmp_path, [(60, SLASH.format("final"), False), (20, "actually wait", False)]) == t.EXIT_TYPED


def test_a_clear_does_not_hide_what_the_owner_typed_before_it(tmp_path, monkeypatch):
    """Replay of 25 Dec 2026: typed 12:05:22, /clear 12:08:45, mark-done 12:11 let through; closed over a present owner."""
    monkeypatch.setenv("CLAUDE_CODE_SESSION_ID", "s")
    folder = tmp_path / "projects" / t.project_slug("/p")
    folder.mkdir(parents=True)
    recent(tmp_path, [(20000, "Mark it final.", False), (330, "Go on.", False), (320, ASKED[0], False)])
    (tmp_path / "s.jsonl").rename(folder / "before.jsonl")
    (folder / "s.jsonl").write_text("")
    assert t.main(["recent"]) == t.EXIT_TYPED
    assert t.main(["recent", "--owner-words", ASKED[0]]) == t.EXIT_OWNER_FINAL
    assert t.main(["recent", "--owner-words", "Mark it final."]) == t.EXIT_TYPED     # hours ago, for other work
    os.utime(folder / "before.jsonl", (time.time() - 2000,) * 2)       # over before the window began
    assert t.main(["recent"]) == t.EXIT_NOT_TYPED

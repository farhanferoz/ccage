"""Did the owner type into a session transcript recently? One reader behind four callers.

  share/hooks/stop_continuation_guard.sh   user_recently_typed(): is the session attended
  bin/ccage-auto                           Watcher._user_typed_since(): did the owner answer a hold
  plugin/skills/checkpoint/checkpoint-init.sh mark-done: refuse `--final` while the owner is present
  share/hooks/resume_autoload.sh           what the owner wrote after the last session last saved RESUME

Three separate copies of this reader each read a fixed byte tail of the transcript and each
stopped at the newest human-origin row, so an attended session read as unattended (incident
2026-12-03: `--final` pushed at an owner who had typed 15 minutes earlier). This module reads
BACKWARDS by time, in chunks, until a row older than the cutoff: no byte cap, memory bounded by the
chunk and the longest single row.

What counts as typed: a `type: user` row with origin kind "human", and a queued-command attachment
with origin kind "human" (a message typed while the session was working), unless its text opens as a
machine's or another session's (`ccage_plan.MACHINE_PREFIXES`); the row shapes are read by
`ccage_plan.queued_command` / `ccage_plan.human_origin`, the same rule the plan-contract guard uses.
ccage-auto's own keystrokes carry the same marker, so a row within INJECTION tolerance of the
slot-scoped `.injected` marker's mtime is an injection: it is skipped, and the scan goes on to
earlier rows (the marker holds only the newest injection time, so an older injection reads as typed:
the error leans to "attended", the side that never pushes `--final` at a present owner).

Command line (used by checkpoint-init.sh mark-done):
  ccage_typed.py recent [--transcript FILE | --config DIR --project DIR [--session ID]] [--slot SLOT]
                         [--owner-words TEXT]
Exit 0 typed within the window, 1 not typed, 3 no transcript found, 4 transcript unreadable, 5 the
owner asked for --final: their newest message is their own `/checkpoint final`, or TEXT is, word for
word, the whole of one message they typed in this session, however long ago: a request stands until they
take it back. What a message MEANS is the session's to
judge, as it judges every other instruction; what this module proves is that the owner wrote it. (Until
2026-12-20 the meaning was judged here, by lists of words: they refused the owner on 10, 18 and 20
December, the last time for "Why are we waiting for 15 minutes?", read as a request to wait.) One line
on stdout says why. The window and tolerance come from CCAGE_STOPGUARD_ATTENDED_WINDOW_S and
CCAGE_AUTOCK_INJECTION_TOLERANCE_S; a value that is not a non-negative number is ignored, with a
line on stderr.

  ccage_typed.py unsaved --config DIR --project DIR --resume FILE [--session ID]
Prints the owner's messages that the project's previous sessions never saved: those after the last successful write
of the RESUME file, in the newest session that made one or any after it. Nothing when there are none. CCAGE_UNSAVED_MESSAGES caps how many
are shown (default 3, 0 = off). Exit 0, or 4 when the transcript cannot be read.

`open_question()` finds the question the owner has not answered: past CCAGE_QUESTION_AWAY_S they count as away, for
~/.claude/hooks/open_item_guard.sh and ccage-auto's supervisor. `worker_meta()` is the one lookup of a worker's name, for the Stop guard and lib/subagent_watch.py.

Dependencies: standard library and ccage_plan (installed beside this file, or in lib/).
"""
from __future__ import annotations

import argparse
import datetime as dt
import glob
import itertools
import json
import os
import re
import subprocess
import sys
import time
from collections.abc import Container, Iterable, Iterator
from pathlib import Path

try:
    from . import ccage_plan
except ImportError:           # run from the directory it is installed in: a top-level module
    import ccage_plan  # type: ignore[no-redef]

ATTENDED_WINDOW_ENV = "CCAGE_STOPGUARD_ATTENDED_WINDOW_S"
DEFAULT_ATTENDED_WINDOW_S = 900.0        # seconds after the owner last typed that the session counts as attended
INJECTION_TOLERANCE_ENV = "CCAGE_AUTOCK_INJECTION_TOLERANCE_S"
DEFAULT_INJECTION_TOLERANCE_S = 30.0     # kept equal to the copies in bin/ccage-auto and stop_continuation_guard.sh
QUESTION_AWAY_ENV = "CCAGE_QUESTION_AWAY_S"
# Seconds a question to the owner may stand unanswered before they count as away; 0 = never. The owner's own number
# (2026-12-21: "maybe half an hour, you should assume that I'm away"). Of a month's 3,280 questions 155 stood longer,
# and about 40 of those were then answered directly.
DEFAULT_QUESTION_AWAY_S = 1800.0
READ_CHUNK_BYTES = 256 * 1024            # I/O granularity of the backward read; changes no result
REORDER_ENV = "CCAGE_TYPED_REORDER_S"
# How far a row's stamp may lag rows appended before it. Rows are NOT appended in time order: across
# 386,522 rows of 300 transcripts (measured 2026-12-03) a compaction summary lagged by up to 4,293 s and
# other rows (attachments, typed turns, assistant rows) by up to 1,787 s. The scan stops only at a row
# older than the window by more than this, so a lagging row never ends it early. Reading a 20 MB
# transcript whole takes ~0.05 s, so a wide margin costs nothing.
DEFAULT_REORDER_S = 7200.0

EXIT_TYPED, EXIT_NOT_TYPED, EXIT_NO_TRANSCRIPT, EXIT_UNREADABLE, EXIT_OWNER_FINAL = 0, 1, 3, 4, 5

# Claude Code's slash-command row format (a fact of the transcript format): the command name and its
# arguments sit in these tags inside a `type: user` row's string content.
_COMMAND_NAME = re.compile(r"<command-name>/(?:[\w-]+:)?checkpoint</command-name>")
_BARE_COMMAND = re.compile(r"/[\w:-]+")     # "/checkpoint" as typed, not "/data is full, use /mnt/z"
_PEER_OPENINGS = ("INFO:", "OWNER-ASKED:")  # how another session's `ccage-auto --say` opened before 0.34.7 marked it
_COMMAND_ARGS = re.compile(r"<command-args>(.*?)</command-args>", re.DOTALL)


UNSAVED_ENV = "CCAGE_UNSAVED_MESSAGES"
DEFAULT_UNSAVED_SHOWN = 3.0
UNSAVED_SESSIONS = 5                     # how far back to look for one that saved; bounds the time of a session start
UNSAVED_CHARS = 300                      # of one message: enough to recognise it, the transcript has the rest
_FILE_TOOLS = ("Edit", "Write", "MultiEdit")


# What of a reply speaks to the owner, for this file and ~/.claude/hooks/open_item_guard.sh.
FENCE = re.compile(r"```.*?```", re.DOTALL)
INLINE = re.compile(r"`[^`\n]*`")
PARAGRAPH = re.compile(r"\n\s*\n")
# A paragraph that names a guard is about the guard (it quotes the phrases it matches), not a reported item.
GUARD_TALK = re.compile(r"\w_guard\b|\bstop[- ](?:hook|check|guard)s?\b", re.IGNORECASE)
# What puts a sentence to the owner by its words, wherever it stands in the reply: a question with one of the first, or
# the second. Looked for sentence by sentence: as one pattern over a line it took 5 s for 20,000 characters.
_TO_OWNER = re.compile(r"\b(?:you|your|shall|should|may|can (?:i|we)|do (?:i|we)|want me)\b", re.IGNORECASE)
_REPLY_WANTED = re.compile(r"\bplease confirm\b|\blet me know\b", re.IGNORECASE)
_SENTENCE_END = re.compile(r"(?<=[.?!])(?!\w)")          # not inside "3.5" or a link's "?id=4"
# Lines whose question is put to nobody: a heading, a table row, and an item whose first tag says who has it.
_HEADING_OR_ROW = re.compile(r"\s*(?:#{1,6}\s|\|)")
_ITEM = re.compile(r"\s*(?:[-*+]|\d+[.)])\s|\W*\[")
_TAG = re.compile(r"\[(owner|running|closed|investigating|batch)\b", re.IGNORECASE)
_LINK = re.compile(r"\[[^\[\]\n]*\]\([^()\n]*\)")          # its title is the linked page's, not ours
# A question the reply answers itself: "yes", "no" or "it did" comes next, or it asks why or what and a plain statement
# follows. Advice is no answer: the owner still has to say.
_YES_NO = re.compile(r"(?:yes|no|(?:it|they|that|this) (?:is|was|are|were|do|does|did|has|have|had|can|will|would)(?:n't)?)"
                     r"\s*(?:[,.:;!]|$)", re.IGNORECASE)
_ASKS_WHAT = re.compile(r"(?:why|how|what|where|who)\b", re.IGNORECASE)
_ADVICE = re.compile(r"\b(?:I'd|recommend|suggest|propose|you)", re.IGNORECASE)
# The sections our own reply rules ask for below the text: what stands before the first one closes the reply as well.
_CLOSING_SECTION = re.compile(r"^[^\w\n]*(?:open items|gap check|design check)[^\w\n]*$", re.IGNORECASE | re.MULTILINE)
SPOKEN = re.compile(r'"[^"\n]*"|\u201c[^\u201d\n]*\u201d')  # somebody's words quoted back, the owner's own as a rule


class TypedReadError(OSError):
    """The transcript exists but could not be read; the message names the remedy."""


def _epoch(stamp: object) -> float | None:
    """Seconds since the epoch of a row's ISO-8601 `timestamp` field, None when absent or malformed."""
    try:
        return dt.datetime.fromisoformat(str(stamp).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def _lines_reversed(path: Path, chunk_bytes: int) -> Iterator[bytes]:
    """The file's lines, last first, read in chunks of `chunk_bytes` (a line longer than a chunk is
    assembled whole). Raises OSError."""
    with path.open("rb") as fh:
        pos = fh.seek(0, os.SEEK_END)
        carry = b""
        while pos > 0:
            step = min(chunk_bytes, pos)
            pos -= step
            fh.seek(pos)
            parts = (fh.read(step) + carry).split(b"\n")
            carry = parts[0]                 # the first piece may be the tail of a line begun earlier
            yield from reversed(parts[1:])
        yield carry


def typed_row_at(row: dict) -> float | None:
    """Epoch time of a row the owner typed (a user turn or a queued-command attachment of human origin, not
    opening as a machine's or another session's text; injections not yet subtracted by time), else None."""
    att = ccage_plan.queued_command(row)
    typed = att if att is not None else (row if row.get("type") == "user" else None)
    if typed is None or not ccage_plan.human_origin(typed):
        return None
    if typed_text(row).lstrip().startswith(ccage_plan.MACHINE_PREFIXES):
        return None
    return _epoch(row.get("timestamp"))


# A phone or a Mac turns straight quotes and "--" into these; the session quotes them straight.
_PLAIN = str.maketrans({"\u2018": "'", "\u2019": "'", "\u201c": '"', "\u201d": '"', "\u2013": "--", "\u2014": "--"})


def _words(text: str) -> list[str]:
    return text.translate(_PLAIN).split()


def typed_text(row: dict) -> str:
    """What the owner wrote in a typed row: the string, or its text blocks joined; a `/checkpoint` command as they typed it."""
    queued = ccage_plan.queued_command(row)   # sent while the session was working: its text is the attachment's
    message = row.get("message")
    content = queued.get("prompt") if queued is not None else message.get("content") if isinstance(message, dict) else message
    if isinstance(content, list):
        content = "\n".join(str(b.get("text") or "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    if not isinstance(content, str):
        return ""
    if _COMMAND_NAME.search(content):
        args = _COMMAND_ARGS.search(content)
        return f"/checkpoint {args.group(1) if args else ''}".strip()
    return content


def ran_final_command(row: dict) -> bool:
    """True if `row` is the owner's own `/checkpoint` command with `final` (or `--final`) among its arguments."""
    command, *args = _words(typed_text(row)) or [""]
    return command == "/checkpoint" and any(arg in ("final", "--final") for arg in args)


def is_whole_message(words: str, row: dict) -> bool:
    """True if `words` are the whole of what `row` says, spacing aside: a part could drop the "don't" before it."""
    return bool(_words(words)) and _words(words) == _words(typed_text(row))


def last_typed_at(transcript: Path, since: float, **kw: object) -> float | None:
    """Epoch time of the newest row the owner typed after `since`, else None (see last_typed_row)."""
    found = last_typed_row(transcript, since, **kw)   # type: ignore[arg-type]
    return None if found is None else found[0]


def typed_rows(transcript: Path, since: float, *, injected_at: float | None = None,
                   tolerance_s: float = DEFAULT_INJECTION_TOLERANCE_S,
                   reorder_s: float | None = None,
                   chunk_bytes: int = READ_CHUNK_BYTES) -> Iterator[tuple[float, dict]]:
    """(epoch time, row) of each row the owner typed after `since`, newest first.

    Scans from the end of the transcript and stops at the first row stamped more than `reorder_s`
    (default: CCAGE_TYPED_REORDER_S, else DEFAULT_REORDER_S) before `since`: rows are not appended in
    time order, and stopping at the first row older than `since` let a compaction summary stamped 13
    minutes early hide the owner's turn 11 minutes back (incident 2026-12-03 13:35Z). A row within
    `tolerance_s` of `injected_at` is ccage-auto's own keystrokes: skipped, the scan goes on. A
    missing transcript means nobody typed. Raises TypedReadError when the file exists but
    cannot be read."""
    if reorder_s is None:
        reorder_s, warning = non_negative_setting(REORDER_ENV, DEFAULT_REORDER_S)
        if warning:
            print(f"ccage_typed: {warning}", file=sys.stderr)
    stop_before = since - reorder_s
    try:
        for raw in _lines_reversed(transcript, chunk_bytes):
            try:
                row = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(row, dict):
                continue
            when = _epoch(row.get("timestamp"))
            if when is not None and when <= stop_before:
                return
            typed = typed_row_at(row)
            if typed is None or typed <= since:
                continue
            if injected_at is not None and abs(injected_at - typed) <= tolerance_s:
                continue
            yield typed, row
    except FileNotFoundError:
        return
    except OSError as exc:
        raise TypedReadError(f"cannot read the transcript {transcript}: {exc}; check that the file is "
                             "readable by this user, then run the check again") from exc


def last_typed_row(transcript: Path, since: float, **kw: object) -> tuple[float, dict] | None:
    """The newest of typed_rows, else None."""
    return next(typed_rows(transcript, since, **kw), None)   # type: ignore[arg-type]


def typed_since(transcript: Path, since: float, **kw: object) -> bool:
    """True if the owner typed into `transcript` after epoch time `since` (see last_typed_at)."""
    return last_typed_at(transcript, since, **kw) is not None   # type: ignore[arg-type]


def typed_within(transcript: Path, window_s: float, *, now: float | None = None, **kw: object) -> bool:
    """True if the owner typed into `transcript` within the last `window_s` seconds."""
    return typed_since(transcript, (time.time() if now is None else now) - window_s, **kw)


def writes_file(tool: str, given: dict, target: Path) -> bool:
    """True if a tool call writes `target`. A shell command counts when it names the file and holds a writing form; a
    script that only reads it and writes another file is taken for a write too, as the file it opens is not known."""
    name = target.name
    if tool in _FILE_TOOLS:
        return os.path.realpath(target.parent / str(given.get("file_path", ""))) == os.path.realpath(target)
    command = str(given.get("command", "")) if tool == "Bash" else ""
    moved = re.match(r"""\s*cd\s+["']?([^\s"';&$]+)["']?\s*(?:;|&&|\n)""", command)
    base = target.parent / os.path.expanduser(moved.group(1)) if moved else target.parent
    named = re.findall(rf"""[^\s"'|;&<>()=,]*(?<![\w.-]){re.escape(name)}(?![\w.-])""", command)
    if not any("$" in path or os.path.realpath(base / os.path.expanduser(path)) == os.path.realpath(target) for path in named):
        return False             # another project's
    file = rf"[\"']?(?:[^\s\"'|;&<>]*/)?{re.escape(name)}(?![\w.-])"
    return re.search(
        rf"write_text\(|\.write\(|\b(?:sed|perl)\s[^\n;|&]*-\w*i\b[^\n]*{file}|>{{1,2}}\s*{file}"
        rf"|\btee\s+(?:-a\s+)?{file}|\b(?:mv|cp)\s[^\n;|&]*\s{file}\s*(?:$|[\n;|&])", command) is not None


def _script_failed(result: dict) -> bool:
    """True if an inline Python script of the command died: a later command in the same call hides its exit code."""
    text = json.dumps(result.get("content"))
    return "Traceback (most recent call last)" in text and re.search(r'File \\"<(?:stdin|string)>', text) is not None


def last_write_at(transcript: Path, target: Path, chunk_bytes: int = READ_CHUNK_BYTES) -> float:
    """Epoch time of the session's last write of `target` that succeeded, 0.0 when there is none. A call
    refused by a hook or failed is no save (automl, 2026-12-20: the last one was refused, and the owner's rulings with it)."""
    done: set[str] = set()
    for raw in _lines_reversed(transcript, chunk_bytes):
        if b'"tool_result"' not in raw and b'"tool_use"' not in raw:
            continue
        try:
            row = json.loads(raw)
        except ValueError:
            continue
        content = (row.get("message") or {}).get("content") if isinstance(row, dict) else None
        for block in content if isinstance(content, list) else []:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "tool_result" and not block.get("is_error") and not (
                    b"Traceback" in raw and _script_failed(block)):
                done.add(str(block.get("tool_use_id")))
            elif (block.get("type") == "tool_use" and block.get("id") in done
                  and writes_file(str(block.get("name")), block.get("input") or {}, target)):
                return _epoch(row.get("timestamp")) or 0.0
    return 0.0


def unsaved_messages(transcript: Path, saved_at: float) -> list[tuple[float, str]]:
    """(epoch time, text) of what the owner wrote after `saved_at`, oldest first; their commands and
    what ccage types for them (known by its opening words, not by its time, which a ruling may share) are left out."""
    found = [(at, " ".join(typed_text(row).split())) for at, row in typed_rows(transcript, saved_at)
             if "<command-name>" not in str((row.get("message") or {}).get("content"))]
    return [(at, text) for at, text in reversed(found)
            if text and not _BARE_COMMAND.fullmatch(text)
            and not text.startswith((*ccage_plan.NOT_OWNER_PREFIXES, "<command-", *_PEER_OPENINGS))]


def non_negative_setting(name: str, default: float, env: dict[str, str] | None = None) -> tuple[float, str | None]:
    """(value, warning): the float in environment variable `name`, `default` when unset; a value
    that is not a non-negative number is ignored and the warning names the variable."""
    raw = (os.environ if env is None else env).get(name)
    if raw is None or not raw.strip():
        return default, None
    try:
        value = float(raw)
    except ValueError:
        value = -1.0
    if not 0 <= value < float("inf"):
        return default, f"{name}={raw!r} is not a non-negative number; using {default:g}"
    return value, None


def project_slug(path: str) -> str:
    """Claude Code's project directory name: every non-alphanumeric character of the path becomes "-"."""
    return re.sub(r"[^A-Za-z0-9]", "-", path)


def slot_suffix(slot: str | None) -> str:
    """".<slot>" for a valid CCAGE_SLOT, "" for none or an unsafe one (it never becomes a path part)."""
    return f".{slot}" if slot and re.fullmatch(r"[A-Za-z0-9_-]+", slot) else ""


def injection_marker(config: str, project: str, slot: str | None) -> Path:
    """The slot-scoped file whose mtime is ccage-auto's newest injection (bin/ccage-auto Watcher._type)."""
    return Path(config) / "stop_guard_state" / (project_slug(project) + slot_suffix(slot) + ".injected")


def readable(text: str, guard_talk: bool = False) -> str:
    """Text without code and quoted lines, nor, unless `guard_talk`, paragraphs on a guard: they name phrases, they do
    not report."""
    text = FENCE.sub(" ", text)
    if not guard_talk:
        text = "\n\n".join(p for p in PARAGRAPH.split(text) if not GUARD_TALK.search(p))
    text = INLINE.sub(" ", text)
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith(">"))


def _own_words(text: str) -> str:
    """What the reply itself says: a question on a guard is one like any other, a quoted one or a link's title is not."""
    return _LINK.sub(" ", SPOKEN.sub(" ", readable(text, guard_talk=True)))


def _has(line: str) -> str:
    """Who has the item on this line by its first tag ("owner", "running" ...), "" for none or for running text."""
    tag = _TAG.search(line)
    return tag.group(1).lower() if tag and (_ITEM.match(line) or tag.group(1).lower() == "owner") else ""


def _sentences(lines: Iterable[str]) -> list[str]:
    """The sentences of the lines that may put something to the owner; not the "1." of a list."""
    parts = (part.strip(" \t*_-") for line in lines if not _HEADING_OR_ROW.match(line) and _has(line) in ("", "owner")
             for part in _SENTENCE_END.split(line))
    return [part for part in parts if re.search(r"[^\W\d_]", part)]


def _answered(question: str, then: str) -> bool:
    """True if `then`, the sentence after a question, answers it."""
    if not then or then.endswith("?") or _ADVICE.search(then):
        return False
    return bool(_YES_NO.match(then) or _ASKS_WHAT.match(question) and not _TO_OWNER.search(question))


def closing_question(text: str) -> str:
    """The first question on an `[owner]` line, or in the paragraph that closes the reply and not answered there, "" when
    there is none. Where it stands tells, not its words: "Release it now? I recommend yes." has none of _TO_OWNER's."""
    said = _own_words(text)
    tagged = _sentences(line for line in said.splitlines() if _has(line) == "owner")
    asked = [s for s in tagged if s.endswith("?")]
    for part in (said, _CLOSING_SECTION.split(said)[0]):
        paragraphs = [p for p in PARAGRAPH.split(part) if re.search(r"\w", p)]
        closing = _sentences(paragraphs[-1].splitlines()) if paragraphs else []
        asked += [s for s, then in zip(closing, [*closing[1:], ""]) if s.endswith("?") and not _answered(s, then)]
    return asked[0] if asked else ""


def question_to_owner(text: str) -> str:
    """The first sentence of a reply that puts something to the owner, "" when none does."""
    sentences = _sentences(_own_words(text).splitlines())
    by_words = next((s for s in sentences if s.endswith("?") and _TO_OWNER.search(s)), "")
    wanted = _REPLY_WANTED.search(SPOKEN.sub(" ", readable(text)))         # what is said of a guard names such phrases
    return by_words or (wanted.group(0) if wanted else closing_question(text))


def _closing_text(row: dict) -> str:
    """The text of an assistant row that ended a turn, else "": text between tool calls never reached the owner."""
    message = row.get("message")
    if row.get("type") != "assistant" or not isinstance(message, dict) or message.get("stop_reason") != "end_turn":
        return ""
    content = message.get("content")
    return "\n".join(str(b.get("text") or "") for b in (content if isinstance(content, list) else [])
                     if isinstance(b, dict) and b.get("type") == "text")


def open_question(folder: Path, asked_in: Container[Path] | None = None, since: float = 0.0,
                  also: Path | None = None) -> tuple[float, str] | None:
    """(epoch time, sentence) of the oldest reply that questions the owner since they last typed a message in the
    project's sessions (`folder`: its transcripts; `also`: a second folder of them), or None. `asked_in`: only
    questions of these transcripts, `since`: only later ones; what the owner typed counts wherever it was. (A slash
    command that sends no message leaves no mark of who typed it.) A script's `claude -p` run asks nobody. Raises
    OSError."""
    typed, asked = since, []
    for session in _transcripts(*{folder, also or folder}):
        if session.stat().st_mtime < typed:
            break                                 # this one and all older ones ended before the owner last typed
        questions = (asked_in is None or session in asked_in) and not _is_scripted(session)
        for raw in _lines_reversed(session, READ_CHUNK_BYTES):
            if b'"human"' not in raw and not (questions and b'"end_turn"' in raw):
                continue
            try:
                row = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(row, dict):
                continue
            at = typed_row_at(row)
            if at is not None:
                typed = max(typed, at)
                break
            question = question_to_owner(_closing_text(row)) if questions else ""
            when = _epoch(row.get("timestamp"))
            if question and when is not None:
                asked.append((when, question))
    return min((q for q in asked if q[0] > typed), default=None)


# The checkpoint skill's closing words. Sessions put them many ways (46 of 413 checkpoints in two weeks of December
# 2026), so only what they share is asked for; in quotation marks the words are talked about, not said.
SAFE_TO_CLEAR = re.compile(r"(?<!not )(?<!n't )(?<!n\u2019t )\bsafe to `?/clear\b", re.IGNORECASE)
QUOTED = re.compile(r'"[^"\n]*"|\u201c[^\u201d\n]*\u201d')


def says_checkpointed(text: str, token: str) -> bool:
    """True if a closing reply says the state is saved: `token` alone on its last line, or the skill's own words."""
    return text.strip().split("\n")[-1].strip() == token or SAFE_TO_CLEAR.search(QUOTED.sub("", text)) is not None


def next_steps(resume: Path) -> str:
    """The text under `### Next` in a RESUME.md, "" when there is none or it cannot be read."""
    try:
        found = re.search(r"^### Next\b.*?(?=^#{2,3} |\Z)", resume.read_text(encoding="utf-8", errors="replace"), re.M | re.S)
    except OSError:
        return ""
    return found.group(0).strip() if found else ""


def _is_plugin_command(row: dict) -> bool:
    """True for the rows of a slash command a plugin ran: `/effort`, which effort-rules runs once a turn is over."""
    origin, message = row.get("origin"), row.get("message")
    if not isinstance(origin, dict) or origin.get("kind") != "plugin" or not isinstance(message, dict):
        return False
    return str(message.get("content")).lstrip().startswith(("<command-name>", "<local-command-"))


def ended_on(transcript: Path, token: str) -> float | None:
    """Epoch time of the transcript's last reply if it says the session checkpointed (says_checkpointed) and nothing
    has followed it: no message, no refusal by a hook, no command but a plugin's. (Those hid 14 checkpoints in four
    days, each left waiting.) None otherwise. Raises OSError."""
    for raw in _lines_reversed(transcript, READ_CHUNK_BYTES):
        try:
            row = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(row, dict):
            continue
        if row.get("type") == "user" and _is_plugin_command(row):
            continue
        if row.get("type") == "user" or ccage_plan.queued_command(row) is not None:
            return None
        if row.get("type") == "assistant":
            return _epoch(row.get("timestamp")) if says_checkpointed(_closing_text(row), token) else None
    return None


def question_away_s() -> float:
    """Seconds a question may stand before the owner counts as away (CCAGE_QUESTION_AWAY_S); infinite when it is 0."""
    return non_negative_setting(QUESTION_AWAY_ENV, DEFAULT_QUESTION_AWAY_S)[0] or float("inf")


def left_unanswered(question: tuple[float, str], now: float | None = None) -> str:
    """"question of 21:30 UTC has had no answer for 34 minutes", "" while it is younger than the setting."""
    age = (time.time() if now is None else now) - question[0]
    if age < question_away_s():
        return ""
    asked = time.strftime("%H:%M UTC", time.gmtime(question[0]))
    return f"question of {asked} has had no answer for {age / 60:.0f} minutes"


def worker_meta(transcript: Path) -> dict:
    """A worker's `.meta.json` (its name, type and team); {} when none can be read.

    It lies beside the transcript, except after a /clear: the worker then writes on in the new session's
    folder while the meta stays in the old one (69 of 1,802 transcripts, 2026-12-21). So the project's
    other session folders are searched next."""
    name = transcript.stem + ".meta.json"
    project = transcript.parent.parent.parent      # <project>/<session>/subagents/agent-<id>.jsonl
    for path in itertools.chain([transcript.with_name(name)], project.glob("*/subagents/" + glob.escape(name))):
        try:
            meta = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if isinstance(meta, dict):
            return meta
    return {}


def previous_transcripts(config: str, project: str, session_id: str | None) -> Iterator[Path]:
    """The transcripts of the project's sessions that are over, newest first: not `session_id`, not one still open in
    another terminal, not a script's `claude -p` run. One that ended in a worktree lies in the worktree's folder; it
    is the project's if it began here."""
    current, slug = {session_id, *_open_elsewhere(Path(config))}, project_slug(project)
    folders = (Path(config) / "projects").glob(f"{slug}*")
    here = [f for f in folders if f.name == slug or f.name.startswith(f"{slug}--claude-worktrees-")]
    return (p for p in _transcripts(*here) if p.stem not in current and not _is_scripted(p)
            and (p.parent.name == slug or _first_value(p, "cwd") == project))


def _open_elsewhere(config: Path) -> set[str]:
    """Ids of the sessions running in other processes than the one this was started from, from Claude Code's
    `sessions/<pid>.json`. Our own record is left out: after /clear it may still name the conversation just left."""
    records = [record for _, record in _records(config)]
    processes = _processes() if records else {}
    ours = _ancestors(processes)
    # The name is checked as well: a crashed session leaves its record, and another program may get its pid.
    return {str(r.get("sessionId")) for r in records if r.get("pid") not in ours
            and "claude" in processes.get(r.get("pid"), (0, ""))[1]}


def runs_under(config: Path, session_id: str, pid: int | None) -> bool:
    """False when Claude Code's own record says that conversation runs in a process that is not below `pid`: another
    session in the same folder. True when it is below, or no record or process list says."""
    for _, record in _records(config):
        if record.get("sessionId") == session_id:
            processes, at = _processes(), record.get("pid")
            if at not in processes or pid is None:
                continue                     # a crashed session's record
            return _steps_below(processes, at, pid) is not None
    return True


def running_record(config: Path, pid: int) -> Path | None:
    """Claude Code's `sessions/<pid>.json` for the session running below `pid`, or None. The nearest: a `claude -p`
    that session starts has a record too. The file stays the same for the whole run, also after /clear. The program's
    name is checked, as a crashed session leaves its record and another program may get its pid."""
    records = list(_records(config))
    processes = _processes() if records else {}
    steps = ((_steps_below(processes, record.get("pid"), pid), path) for path, record in records
             if "claude" in processes.get(record.get("pid"), (0, ""))[1])
    return min(((n, path) for n, path in steps if n is not None), default=(0, None))[1]


def conversation_of(record: Path) -> tuple[Path, str] | None:
    """(transcript, working folder) of the session a `sessions/<pid>.json` names, or None when nothing is written yet.
    Looked up by id in every project folder: EnterWorktree moves the file to the worktree's folder, ExitWorktree back."""
    row = _read_record(record)
    found = transcript_by_id(record.parent.parent, str(row.get("sessionId") or ""))
    return (found, str(row.get("cwd") or "")) if found else None


def transcript_by_id(config: Path, session_id: str) -> Path | None:
    """The transcript of that id, in whichever project folder it is now."""
    if not re.fullmatch(r"[A-Za-z0-9_-]+", session_id):       # it becomes part of a pattern
        return None
    return next(iter(_transcripts(config / "projects", name=f"*/{session_id}.jsonl")), None)


def _read_record(path: Path) -> dict:
    """A `sessions/<pid>.json`; {} while it is being written or once it is removed."""
    try:
        record = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return record if isinstance(record, dict) else {}


def _records(config: Path) -> Iterator[tuple[Path, dict]]:
    """Claude Code's records of its sessions under this config folder; a crashed one leaves its own behind."""
    for path in (config / "sessions").glob("*.json"):
        record = _read_record(path)
        if record:
            yield path, record


def _steps_below(processes: dict[int, tuple[int, str]], at: object, pid: int | None) -> int | None:
    """How many parents up from process `at` is `pid` (0: itself), or None when it is not above it."""
    steps = 0
    while at in processes and at != pid:
        at, steps = processes[at][0], steps + 1
    return steps if at == pid and pid in processes else None


def _processes() -> dict[int, tuple[int, str]]:
    """pid -> (parent, program name) of every process; empty when `ps` fails. `ps`, as macOS has no /proc."""
    try:
        table = subprocess.run(["ps", "-A", "-o", "pid=", "-o", "ppid=", "-o", "comm="],
                               capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    rows = (line.split(None, 2) for line in table.splitlines())
    return {int(row[0]): (int(row[1]), row[2]) for row in rows if len(row) == 3}


def _ancestors(processes: dict[int, tuple[int, str]]) -> set[int]:
    """This process's parents, up to the first."""
    found, pid = set(), os.getppid()
    while pid > 1 and pid not in found:
        found.add(pid)
        pid = processes.get(pid, (0, ""))[0]
    return found


def _is_scripted(transcript: Path) -> bool:
    """True if the first row that names its entrypoint names the SDK's ("sdk-cli": `claude -p`)."""
    return _first_value(transcript, "entrypoint").startswith("sdk")


def _first_value(transcript: Path, key: str) -> str:
    """The text the first row that has `key` gives it, "" when none does or the file cannot be read."""
    try:
        with transcript.open("rb") as fh:
            for line in fh:
                found = re.search(rb'"%s":\s*"([^"]*)"' % key.encode(), line)
                if found:
                    return found.group(1).decode("utf-8", "replace")
    except OSError:
        pass
    return ""


def _transcripts(*folders: Path, name: str = "*.jsonl") -> list[Path]:
    """The folders' transcripts, newest first; empty when they cannot be read."""
    try:
        return sorted((p for folder in folders for p in folder.glob(name)),
                      key=lambda p: p.stat().st_mtime, reverse=True)
    except OSError:
        return []


def find_transcript(config: str, project: str, session_id: str | None) -> Path | None:
    """The session's transcript under `config`, else the project's newest transcript, else None."""
    return (transcript_by_id(Path(config), session_id or "")
            or next(iter(_transcripts(Path(config) / "projects" / project_slug(project))), None))


def _recent(args: argparse.Namespace) -> int:
    window, warn_w = non_negative_setting(ATTENDED_WINDOW_ENV, DEFAULT_ATTENDED_WINDOW_S)
    # A session set it to 0 on its own command line after a refusal, and the marker was written (2026-12-20).
    window = max(window, DEFAULT_ATTENDED_WINDOW_S)
    tol, warn_t = non_negative_setting(INJECTION_TOLERANCE_ENV, DEFAULT_INJECTION_TOLERANCE_S)
    for warning in (warn_w, warn_t):
        if warning:
            print(f"ccage_typed: {warning}", file=sys.stderr)
    if args.transcript:
        transcript: Path | None = Path(args.transcript)
    else:
        transcript = find_transcript(args.config, args.project, args.session)
    if transcript is None or not transcript.is_file():
        print(f"no transcript found for project {args.project!r}")
        return EXIT_NO_TRANSCRIPT
    try:
        injected = injection_marker(args.config, args.project, args.slot).stat().st_mtime
    except OSError:
        injected = None
    try:
        found = last_typed_row(transcript, time.time() - window, injected_at=injected, tolerance_s=tol)
        # No injection tolerance here: the words are proof enough, and it hid a request typed beside a nudge.
        session = list(typed_rows(transcript, 0.0)) if found and args.owner_words else []
    except TypedReadError as exc:
        print(exc)
        return EXIT_UNREADABLE
    if found is None:
        print(f"owner has not typed within {window:g}s in {transcript}")
        return EXIT_NOT_TYPED
    for since, (at, row) in enumerate(session):
        if is_whole_message(args.owner_words, row):
            print(f"owner asked {time.time() - at:.0f}s ago, {since} message(s) typed since, in {transcript}: {' '.join(args.owner_words.split())}")
            return EXIT_OWNER_FINAL
    at, row = found
    if ran_final_command(row):
        print(f"owner invoked /checkpoint final {time.time() - at:.0f}s ago in {transcript}")
        return EXIT_OWNER_FINAL
    unfound = "; the words given are not the whole of a message they typed in this session" if args.owner_words else ""
    print(f"owner typed {time.time() - at:.0f}s ago (window {window:g}s) in {transcript}{unfound}")
    return EXIT_TYPED


def _unsaved(args: argparse.Namespace) -> int:
    shown, warning = non_negative_setting(UNSAVED_ENV, DEFAULT_UNSAVED_SHOWN)
    if warning:
        print(f"ccage_typed: {warning}", file=sys.stderr)
    if not int(shown):
        return 0
    resume = Path(args.resume)
    found: list[tuple[float, str, Path]] = []
    saved_at = 0.0
    try:
        for transcript in itertools.islice(previous_transcripts(args.config, args.project, args.session), UNSAVED_SESSIONS):
            saved_at = last_write_at(transcript, resume)
            found = [(at, text, transcript) for at, text in unsaved_messages(transcript, saved_at)] + found
            if saved_at:             # what came before it was there to be saved
                break
    except OSError as exc:
        print(f"ccage_typed: {exc}", file=sys.stderr)
        return EXIT_UNREADABLE
    if not found:
        return 0
    since = f"after the last save of {resume.name}" if saved_at else f"in sessions that never saved {resume.name}"
    print(f"UNSAVED (fact): earlier work here ended with {len(found)} message(s) of the user's written {since}. "
          "Where they differ from it, they are newer:")
    listed = found[-int(shown):]
    if len(found) > len(listed):
        print(f"  ({len(found) - len(listed)} earlier one(s) not shown)")
    for at, text, _ in listed:
        cut = "..." if len(text) > UNSAVED_CHARS else ""
        print(f'  {dt.datetime.fromtimestamp(at, dt.timezone.utc):%Y-%m-%d %H:%M} UTC  "{text[:UNSAVED_CHARS]}{cut}"')
    print(f"Read what was decided on them at the end of {' and '.join(dict.fromkeys(str(p) for *_, p in listed))}. Save "
          f"into {resume.name} what still holds and is missing there, before other work; a question that was answered needs "
          "nothing.")
    return 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(prog="ccage_typed.py", description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    rec = sub.add_parser("recent", help="exit 0 if the owner typed within the attended window")
    rec.add_argument("--transcript", help="the transcript file; otherwise found under --config/--project")
    rec.add_argument("--config", default=os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"))
    rec.add_argument("--project", default=os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd())
    rec.add_argument("--session", default=os.environ.get("CLAUDE_CODE_SESSION_ID"))
    rec.add_argument("--slot", default=os.environ.get("CCAGE_SLOT"))
    rec.add_argument("--owner-words", help="a whole message of the owner's, word for word, that asks for the final checkpoint")
    uns = sub.add_parser("unsaved", help="print what the owner wrote after the previous session last saved RESUME")
    for name in ("--config", "--project", "--resume"):
        uns.add_argument(name, required=True)
    uns.add_argument("--session", help="the session now starting, which is not the previous one")
    args = ap.parse_args(argv)
    if args.cmd == "unsaved":
        return _unsaved(args)
    try:
        return _recent(args)
    except Exception as exc:  # noqa: BLE001 - the caller reads exit 1 as "not typed": a crash must not look like that
        print(f"ccage_typed: unexpected {type(exc).__name__}: {exc}")
        return EXIT_UNREADABLE


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

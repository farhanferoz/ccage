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

`owner_away()` is the one answer to "is the owner away": silent in EVERY session of this machine, not only in this one
(sessions on another machine are not seen). `open_question()` finds the question they have not answered, and
`left_unanswered()` says when it has stood long enough and they are away, for ~/.claude/hooks/open_item_guard.sh and
ccage-auto's supervisor. `OwnerWords` checks words a file quotes as theirs. `worker_meta()` is the one lookup of a worker's name, for the Stop guard and lib/subagent_watch.py.

Dependencies: standard library and ccage_plan (installed beside this file, or in lib/).
"""
from __future__ import annotations

import argparse
import contextlib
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
from typing import NamedTuple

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
LEFT_AWAY_ENV = "CCAGE_LEFT_AWAY_S"
# Silence after "I'm off" that makes it true: 392 of 398 gaps after such words were shorter (15-22 December 2026), as the
# owner says it in one session and goes on in another.
DEFAULT_LEFT_AWAY_S = 300.0
# How far back the owner's last sitting is looked for: 2 hours first, as it is mostly there, at last 5 days.
SITTING_LOOKBACKS_S = tuple(hours * 3600.0 for hours in (2, 8, 32, 128))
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


# The owner says they are leaving, in the forms they use (133 of 8,070 messages of Nov-Dec 2026).
LEAVING = re.compile(
    r"\bi(?:['\u2019]?m| am|['\u2019]?ll be| will be) (?:going (?:to be )?|about to go |to be )?(?:away|off)\b"
    r"|\bi(?:['\u2019]?m| am) (?:leaving it|(?:about to|going to) (?:go to )?(?:sleep|bed))\b"
    r"|\b(?:need|have|about) to go(?: away| now| shortly| in \w+ min)"
    r"|\bi(?: won['\u2019]?t|['\u2019]?m not going to) be (?:here|around)\b(?! all)"
    r"|\bi(?:['\u2019]?ll| will) be back\b", re.IGNORECASE)
# Text the owner pasted: somebody else's words. The tags carry a random id.
_PASTED = re.compile(r"<pasted_content\b[^>]*>.*?(?:</pasted_content\b[^>]*>|\Z)", re.DOTALL)

# `owner, 22 December: "..."`, with `, to "<the question they answered>"` where the words are few.
_QUOTE_LINE = re.compile(r'\bowner\b[^"\n]{0,80}:\s*"(?P<words>[^"\n]+)"(?:\s*,?\s*to:?\s*"(?P<question>[^"\n]+)")?', re.IGNORECASE)
_GAP = re.compile(r"\.{3}|\u2026")
_SENTENCES = re.compile(r"(?<=[.?!])\s+|\n+")
QUEUED_AT_MOST_S = 3600                  # how far back a message handed over just now may have been typed
QUOTE_ALONE_WORDS = 8                    # fewer say nothing without their question: 36 of 1,426 messages were a bare yes


_STAMP = re.compile(rb'"timestamp":\s*"([^"]*)"')


class TypedReadError(OSError):
    """The transcript exists but could not be read; the message names the remedy."""


def epoch(stamp: object) -> float | None:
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
    return epoch(row.get("timestamp"))


# A phone or a Mac turns straight quotes and "--" into these; the session quotes them straight.
_PLAIN = str.maketrans({"\u2018": "'", "\u2019": "'", "\u201c": '"', "\u201d": '"', "\u2013": "--", "\u2014": "--"})


def _words(text: str) -> list[str]:
    return text.translate(_PLAIN).split()


def _unquoted(text: str) -> str:
    """Without quotation marks: a line that quotes the owner cannot hold theirs. An apostrophe stays."""
    return re.sub(r"\"|(?<!\w)'|'(?!\w)", "", text.translate(_PLAIN))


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
    stop_stamp = dt.datetime.fromtimestamp(max(stop_before, 0.0), dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S").encode()
    try:
        for raw in _lines_reversed(transcript, chunk_bytes):
            # Most rows are not the owner's and are only asked for their time: parsed when one of the times in them may
            # end the scan (1.7 times faster over all sessions, the same rows found).
            if b'"human"' not in raw and all(stamp[:19] > stop_stamp for stamp in _STAMP.findall(raw)):
                continue
            row = ccage_plan.json_row(raw)
            if row is None:
                continue
            when = epoch(row.get("timestamp"))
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


def reached_since(transcript: Path, since: float, **kw: object) -> bool:
    """True if a message of the owner's was typed, or reached the session, after epoch time `since`.

    One sent while the session works is stamped when it was typed and handed over at the next step, which can be
    minutes later: the queue's own `remove` row, with the same words, tells when."""
    if typed_since(transcript, since, **kw):
        return True
    handed = set()
    try:
        for raw in _lines_reversed(transcript, READ_CHUNK_BYTES):
            if b'"timestamp"' not in raw or (row := ccage_plan.json_row(raw)) is None:
                continue
            when = epoch(row.get("timestamp"))
            if when is not None and when <= since - DEFAULT_REORDER_S:
                break
            if when is not None and when > since and row.get("type") == "queue-operation" and row.get("operation") == "remove":
                handed.add(row.get("content"))
    except FileNotFoundError:
        return False
    except OSError as exc:
        raise TypedReadError(f"cannot read the transcript {transcript}: {exc}") from exc
    return bool(handed) and any(typed_text(row) in handed for _, row in typed_rows(transcript, since - QUEUED_AT_MOST_S, **kw))


def typed_within(transcript: Path, window_s: float, *, now: float | None = None, **kw: object) -> bool:
    """True if the owner typed into `transcript` within the last `window_s` seconds."""
    return typed_since(transcript, (time.time() if now is None else now) - window_s, **kw)


def only_refreshed_cache(transcript: Path) -> bool:
    """True if the turn that ends now is ccage-auto's cache refresh and nothing more: its text is the last thing the
    session was sent, and no tool was called since. Raises OSError."""
    for raw in _lines_reversed(transcript, READ_CHUNK_BYTES):
        row = ccage_plan.json_row(raw)
        if row is None:
            continue
        if row.get("type") == "user" or ccage_plan.queued_command(row) is not None:   # a tool's result is a user row too
            return typed_text(row).lstrip().startswith(ccage_plan.KEEPWARM_PREFIX)
        content = (row.get("message") or {}).get("content") if row.get("type") == "assistant" else None
        if any(isinstance(part, dict) and part.get("type") == "tool_use" for part in content or []):
            return False
    return False


def turn_began(transcript: Path) -> float | None:
    """Epoch time of the row that opened the turn now ending: the newest user row that is no tool's result. None when
    there is none or it cannot be read."""
    try:
        for raw in _lines_reversed(transcript, READ_CHUNK_BYTES):
            if b'"user"' not in raw or (row := ccage_plan.json_row(raw)) is None or row.get("type") != "user":
                continue
            content = (row.get("message") or {}).get("content")
            if isinstance(content, list) and any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
                continue
            return epoch(row.get("timestamp"))
    except OSError:
        pass
    return None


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
        row = ccage_plan.json_row(raw)
        content = (row.get("message") or {}).get("content") if row else None
        for block in content if isinstance(content, list) else []:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "tool_result" and not block.get("is_error") and not (
                    b"Traceback" in raw and _script_failed(block)):
                done.add(str(block.get("tool_use_id")))
            elif (block.get("type") == "tool_use" and block.get("id") in done
                  and writes_file(str(block.get("name")), block.get("input") or {}, target)):
                return epoch(row.get("timestamp")) or 0.0
    return 0.0


def _messages(transcript: Path, since: float) -> Iterator[tuple[float, str]]:
    """(epoch time, text) of what the owner wrote after `since`, newest first; their commands and what
    ccage types for them (known by its opening words, not by its time, which a ruling may share) are left out."""
    for at, row in typed_rows(transcript, since):
        text = typed_text(row).strip()
        if text and "<command-name>" not in str((row.get("message") or {}).get("content")) \
                and not _BARE_COMMAND.fullmatch(text) \
                and not text.startswith((*ccage_plan.NOT_OWNER_PREFIXES, "<command-", *_PEER_OPENINGS)):
            yield at, text


def unsaved_messages(transcript: Path, saved_at: float) -> list[tuple[float, str]]:
    """(epoch time, text on one line) of what the owner wrote after `saved_at`, oldest first."""
    return [(at, " ".join(text.split())) for at, text in _messages(transcript, saved_at)][::-1]


class Typed(NamedTuple):
    """One message of the owner's: when, its words without what they pasted, and the transcript it stands in."""
    at: float
    text: str
    transcript: Path


class Away(NamedTuple):
    """Why the owner counts as away, in words that follow "the owner"; `said_so` when they announced it."""
    why: str
    said_so: bool


def _config_dir() -> Path:
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"))


def session_project(config: Path | None = None) -> str:
    """The folder of the project this process works for. A command in the shell may have changed folder, and Claude Code
    names the project to hooks only: the session's transcript does."""
    transcript = transcript_by_id(config or _config_dir(), os.environ.get("CLAUDE_CODE_SESSION_ID") or "")
    return os.environ.get("CLAUDE_PROJECT_DIR") or (transcript and _first_value(transcript, "cwd")) or os.getcwd()


def _config_folders(config: Path) -> list[Path]:
    """`config` and every `.claude*` folder beside it (one a project and slot). Never the home folder by name, so a run
    with a CLAUDE_CONFIG_DIR of its own reads nothing else."""
    config = Path(os.path.realpath(config))
    beside = (Path(os.path.realpath(f)) for f in config.parent.glob(".claude*") if f.is_dir())
    return list(dict.fromkeys([config, *beside]))


def _injected_at(transcript: Path) -> list[float]:
    """When ccage-auto last typed for this project, in each slot of the transcript's config folder."""
    slug, state = transcript.parent.name, transcript.parent.parent.parent / "stop_guard_state"
    found = []
    for marker in (state / f"{slug}.injected", *state.glob(glob.escape(slug) + ".*.injected")):
        with contextlib.suppress(OSError):
            found.append(marker.stat().st_mtime)
    return found


def typed_anywhere(config: Path, since: float, *, by_marker: bool = True) -> list[Typed]:
    """What the owner typed after `since` in any session of this machine, newest first. Left out: slash commands (no
    mark tells who typed one), scripts' runs, other sessions' texts, and what ccage-auto typed, known by its opening
    words and, with `by_marker`, by the time in its marker file."""
    tolerance = non_negative_setting(INJECTION_TOLERANCE_ENV, DEFAULT_INJECTION_TOLERANCE_S)[0]
    folders = (project for folder in _config_folders(config) for project in (folder / "projects").glob("*"))
    found: list[Typed] = []
    for transcript in _transcripts(*folders):
        try:
            if transcript.stat().st_mtime <= since:
                break
            messages = list(_messages(transcript, since))
        except OSError:                          # one unreadable session hides itself, not the others
            continue
        if not messages or _is_scripted(transcript):
            continue
        ours = _injected_at(transcript) if by_marker else []
        found += [Typed(at, _PASTED.sub(" ", text).strip(), transcript) for at, text in messages if all(abs(at - t) > tolerance for t in ours)]
    return sorted(found, key=lambda typed: typed.at, reverse=True)


def owner_away(config: Path | None = None, now: float | None = None) -> Away | None:
    """Why the owner is away, None while they are here: nobody typed in any session for CCAGE_QUESTION_AWAY_S, or for
    CCAGE_LEFT_AWAY_S after they said in the same sitting that they are leaving. (22 December 2026: a session took
    them to be away and built two changes they had not accepted, 14 s after they had typed in another.)"""
    now, config = time.time() if now is None else now, config or _config_dir()
    if any(typed.at <= now for typed in typed_anywhere(config, now - non_negative_setting(LEFT_AWAY_ENV, DEFAULT_LEFT_AWAY_S)[0])):
        return None
    newest, leaving = _last_sitting(config, now)
    if leaving:
        return Away(f"said they are away ('{leaving[:120]}') and has typed in no session since", True)
    silent_s = now - newest
    if silent_s < question_away_s() or question_away_s() == float("inf"):
        return None
    return Away(f"has typed in no session for {silent_s / 60:.0f} minutes" if newest else "has typed in no session for days", False)


def _last_sitting(config: Path, now: float) -> tuple[float, str]:
    """(when the owner last typed, their message that they are leaving, "" for none) of the sitting before `now`: the
    messages with no gap of the attended window between them. (0.0, "") when they typed nothing in days."""
    gap = non_negative_setting(ATTENDED_WINDOW_ENV, DEFAULT_ATTENDED_WINDOW_S)[0]
    newest = 0.0
    for lookback in SITTING_LOOKBACKS_S:
        sitting = [typed for typed in typed_anywhere(config, now - lookback) if typed.at <= now]
        newest = sitting[0].at if sitting else 0.0
        for typed, newer in zip(sitting, [newest, *(typed.at for typed in sitting)]):
            if newer - typed.at > gap:
                return newest, ""                # an earlier sitting: they were gone and came back
            if LEAVING.search(typed.text):
                return newest, typed.text
    return newest, ""


def _plain_sentences(text: str) -> list[str]:
    """The sentences of a text in plain letters, without case, spacing or their closing marks."""
    parts = (" ".join(_words(part)).casefold().rstrip(".?!, ") for part in _SENTENCES.split(_unquoted(text)))
    return [part for part in parts if part]


def _stands_whole(quoted: str, message: str) -> bool:
    """True if `quoted` is made of whole sentences of `message`, in its order, "..." standing for what is left out: a
    part of a sentence could drop the "don't" before it."""
    said, at = _plain_sentences(message), 0
    for piece in filter(None, map(_plain_sentences, _GAP.split(quoted))):
        starts = (i for i in range(at, len(said) - len(piece) + 1) if said[i:i + len(piece)] == piece)
        start = next(starts, None)
        if start is None:
            return False
        at = start + len(piece)
    return at > 0


def stands_in(quoted: str, text: str) -> bool:
    """True if the words of `quoted` stand in `text` in that order, "..." standing for any words left out."""
    pieces = [r"\s+".join(map(re.escape, _words(piece))) for piece in _GAP.split(_unquoted(quoted)) if _words(piece)]
    plain = re.sub(r"[*`]", "", _unquoted(text))
    return bool(pieces) and re.search(r"(?<!\w)" + ".*?".join(pieces) + r"(?!\w)", plain, re.IGNORECASE | re.DOTALL) is not None


def _reply_before(typed: Typed) -> str:
    """The reply that had ended the turn before the owner typed this, in the same transcript. For their first words after
    a /clear, the last reply of the session before: a clear starts a new transcript, and the question they answer stays
    in the old one (automl, 26 Dec 2026: "Both approved.", typed two minutes after it, counted as an answer to nothing)."""
    if said := _last_reply(typed.transcript, typed.at):
        return said
    for path in _transcripts(typed.transcript.parent):
        try:
            earlier = path != typed.transcript and path.stat().st_mtime < typed.at
        except OSError:
            continue
        if earlier and not _is_scripted(path):
            return _last_reply(path, typed.at)
    return ""


def _last_reply(transcript: Path, before: float) -> str:
    """The newest reply in `transcript` that ended a turn earlier than `before`, "" when there is none."""
    for raw in _lines_reversed(transcript, READ_CHUNK_BYTES):
        if b'"end_turn"' not in raw:
            continue
        row = ccage_plan.json_row(raw)
        said = closing_text(row) if row else ""
        if said and (epoch(row.get("timestamp")) or before) < before:
            return said
    return ""


class OwnerWords:
    """Whether words a file quotes were typed by the owner. Holds what it read, as one check asks for many lines."""

    def __init__(self, config: Path, project: str) -> None:
        self._config, self._slug = config, project_slug(project)
        self._read: dict[float, list[Typed]] = {}
        # Looked through first: the words are mostly new, and all sessions of weeks take seconds to read.
        self._yesterday = time.time() - 86400

    def typed(self, since: float) -> list[Typed]:
        """The owner's messages after `since`, in any session; the words are proof enough of who typed them."""
        if since not in self._read:
            self._read[since] = typed_anywhere(self._config, since, by_marker=False)
        return self._read[since]

    def quote(self, line: str, since: float) -> tuple[bool, str]:
        """(True, question and answer) if `line` holds words the owner typed after `since`, as `owner: "<their words>"`;
        else (False, what is wrong with them, "" when it quotes none). QUOTE_ALONE_WORDS words or more: whole sentences
        of one message, typed in any project. Fewer: a whole message typed in this one, with `, to "<question>?"` naming
        what it answered, which must stand in the reply before it. One quote that holds is enough."""
        wrong = []
        for found in _QUOTE_LINE.finditer(line.translate(_PLAIN)):
            words, question = found["words"], found["question"] or ""
            shown = f'"{words}"' + (f', to "{question}"' if question else "")
            recent = max(since, self._yesterday)
            fault = _quote_fault(words, question, self.typed(recent), self._slug)
            if fault and since < recent:
                fault = _quote_fault(words, question, self.typed(since), self._slug)
            if not fault:
                return True, shown
            wrong.append(f"{fault}: {shown}")
        return False, "; ".join(wrong)


def _quote_fault(words: str, question: str, messages: list[Typed], slug: str) -> str:
    """Why `words` do not count as the owner's, "" when they do (see OwnerWords.quote)."""
    if len(_words(words)) >= QUOTE_ALONE_WORDS:
        whole = any(_stands_whole(words, typed.text) for typed in messages)
        return "" if whole else "no message of theirs since then holds these as whole sentences"
    if not question.endswith("?"):
        return 'so few words need the question they answered, as , to "<question>?"'
    answers = (typed for typed in messages if typed.transcript.parent.name == slug
               and _plain_sentences(typed.text) == _plain_sentences(words))
    if any(stands_in(question, _reply_before(typed)) for typed in answers):
        return ""
    return "no whole message of theirs in this project since then says this in answer to that question"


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


def closing_text(row: dict) -> str:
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
            row = ccage_plan.json_row(raw)
            if row is None:
                continue
            at = typed_row_at(row)
            if at is not None:
                typed = max(typed, at)
                break
            question = question_to_owner(closing_text(row)) if questions else ""
            when = epoch(row.get("timestamp"))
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


def is_plugin_command(row: dict) -> bool:
    """True for the rows of a slash command a plugin ran: `/effort`, which effort-rules runs once a turn is over."""
    origin, message = row.get("origin"), row.get("message")
    if not isinstance(origin, dict) or origin.get("kind") != "plugin" or not isinstance(message, dict):
        return False
    return str(message.get("content")).lstrip().startswith(("<command-name>", "<local-command-"))


def saved_at(transcript: Path, token: str, since: float) -> float | None:
    """Epoch time of the newest reply after `since` that has the token on a line of its own or says the session
    checkpointed; what followed it does not matter (ended_on asks that). None when there is none. Raises OSError."""
    for raw in _lines_reversed(transcript, READ_CHUNK_BYTES):
        row = ccage_plan.json_row(raw)
        if row is None or row.get("type") != "assistant" or row.get("isSidechain"):
            continue
        at, said = epoch(row.get("timestamp")), closing_text(row)
        if at is None:
            continue
        if at <= since:
            return None
        if any(line.strip() == token for line in said.splitlines()) or says_checkpointed(said, token):
            return at
    return None


def ended_on(transcript: Path, token: str) -> float | None:
    """Epoch time of the transcript's last reply if it says the session checkpointed (says_checkpointed) and nothing
    has followed it: no message, no refusal by a hook, no command but a plugin's. (Those hid 14 checkpoints in four
    days, each left waiting.) None otherwise. Raises OSError."""
    for raw in _lines_reversed(transcript, READ_CHUNK_BYTES):
        row = ccage_plan.json_row(raw)
        if row is None:
            continue
        if row.get("type") == "user" and is_plugin_command(row):
            continue
        if row.get("type") == "user" or ccage_plan.queued_command(row) is not None:
            return None
        if row.get("type") == "assistant":
            return epoch(row.get("timestamp")) if says_checkpointed(closing_text(row), token) else None
    return None


def question_away_s() -> float:
    """Seconds a question may stand before the owner counts as away (CCAGE_QUESTION_AWAY_S); infinite when it is 0."""
    return non_negative_setting(QUESTION_AWAY_ENV, DEFAULT_QUESTION_AWAY_S)[0] or float("inf")


def left_unanswered(question: tuple[float, str], now: float | None = None, config: Path | None = None) -> str:
    """"question of 21:30 UTC has had no answer for 34 minutes", "" while it is younger than the setting or the owner is
    typing in any session (`config`: this one's folder, CLAUDE_CONFIG_DIR by default)."""
    now = time.time() if now is None else now
    age = now - question[0]
    if age < question_away_s() or owner_away(config, now) is None:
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
    current, slug = {session_id, *open_elsewhere(Path(config))}, project_slug(project)
    folders = (Path(config) / "projects").glob(f"{slug}*")
    here = [f for f in folders if f.name == slug or f.name.startswith(f"{slug}--claude-worktrees-")]
    return (p for p in _transcripts(*here) if p.stem not in current and not _is_scripted(p)
            and (p.parent.name == slug or _first_value(p, "cwd") == project))


def session_transcripts(transcript: Path, config: str, project: str, since: float) -> Iterator[Path]:
    """The session's transcript, then those of the project's sessions that are over and were written after `since`,
    newest first: a /clear starts a new transcript, and what the owner typed a minute before it stays in the old one
    (preflight, 25 Dec 2026: typed 12:05, cleared 12:08, closed 12:11 as if nobody were there)."""
    yield transcript
    for path in previous_transcripts(config, project, transcript.stem):
        try:
            if path.stat().st_mtime < since:
                return
        except OSError:
            continue
        yield path


def last_typed_in(transcripts: Iterable[Path], since: float, **kw: object) -> tuple[float, dict, Path] | None:
    """(epoch time, row, transcript) of the owner's newest message after `since`; `transcripts` newest first, read one
    by one until one has it (session_transcripts). None when nobody typed. Raises TypedReadError."""
    for path in transcripts:
        found = last_typed_row(path, since, **kw)
        if found:
            return (*found, path)
    return None


def open_elsewhere(config: Path) -> set[str]:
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
    """The folders' transcripts, newest first; one that cannot be read is left out, not all of them."""
    found = []
    for folder in folders:
        with contextlib.suppress(OSError):
            for path in folder.glob(name):
                with contextlib.suppress(OSError):
                    found.append((path.stat().st_mtime, path))
    return [path for _, path in sorted(found, key=lambda item: item[0], reverse=True)]


def find_transcript(config: str, project: str, session_id: str | None) -> Path | None:
    """The session's transcript under `config`, else the project's newest transcript, else None."""
    return (transcript_by_id(Path(config), session_id or "")
            or next(iter(_transcripts(Path(config) / "projects" / project_slug(project))), None))


# How long a session waits for its jobs before it closes (owner, 25 Dec 2026: "if it's waiting for a few hours, we should
# close it", "it should have some flexibility. So I can overrule it in a session"). The Stop guard judges it at each stop;
# an idle session makes none, so ccage-auto looks at the guard's record (`waiting_record`) meanwhile.
def control_wait_s(project: str, slot: str | None) -> float | None:
    """The owner's own limit for this session in seconds, set by `ccage-auto --set wait_hours=N`, or None. A line of
    ccage-auto's control file (AUTOCK_CONF there), one per slot as the file is shared by all of them."""
    try:
        text = Path(project, ".ccage-autock.conf").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    key = ("wait_hours" + slot_suffix(slot)).lower()
    said = [value for name, _, value in (line.partition("=") for line in text.splitlines()) if name.strip().lower() == key]
    try:
        hours = float(said[-1]) if said else 0.0
    except ValueError:
        return None
    return hours * 3600 if 0 < hours < float("inf") else None


def waiting_record(config: str, project: str, slot: str | None) -> Path:
    """What the Stop guard keeps while only jobs are left: {session, seen, since, carried, limit_s, waits_from, known_end, close_at}.
    By project and slot, not by session: the wait outlives a /clear."""
    return Path(config, "stop_guard_state", project_slug(project) + slot_suffix(slot) + ".waiting.json")


def close_at(waits_from: float, limit_s: float, known_end: float | None, now: float) -> float:
    """When a wait that began at `waits_from` is over: the limit after it, but not while a job is known to end within
    the limit from then."""
    over = max(waits_from + limit_s, now)
    return known_end if known_end is not None and over < known_end <= over + limit_s else waits_from + limit_s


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
        since = time.time() - window
        found = last_typed_in(session_transcripts(transcript, args.config, args.project, since), since,
                              injected_at=injected, tolerance_s=tol)
        # No injection tolerance here: the words are proof enough, and it hid a request typed beside a nudge.
        session = [(*typed, path) for path in session_transcripts(transcript, args.config, args.project, since)
                   for typed in typed_rows(path, 0.0 if path == transcript else since)] if found and args.owner_words else []
    except TypedReadError as exc:
        print(exc)
        return EXIT_UNREADABLE
    if found is None:
        print(f"owner has not typed within {window:g}s in {transcript} or in a session of the project before it")
        return EXIT_NOT_TYPED
    for later, (at, row, path) in enumerate(session):
        if is_whole_message(args.owner_words, row):
            print(f"owner asked {time.time() - at:.0f}s ago, {later} message(s) typed since, in {path}: {' '.join(args.owner_words.split())}")
            return EXIT_OWNER_FINAL
    at, row, transcript = found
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

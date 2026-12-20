"""Did the owner type into a session transcript recently? One reader behind three callers.

  share/hooks/stop_continuation_guard.sh   user_recently_typed(): is the session attended
  bin/ccage-auto                           Watcher._user_typed_since(): did the owner answer a hold
  plugin/skills/checkpoint/checkpoint-init.sh mark-done: refuse `--final` while the owner is present

Three separate copies of this reader each read a fixed byte tail of the transcript and each
stopped at the newest human-origin row, so an attended session read as unattended (incident
2026-12-03: `--final` pushed at an owner who had typed 15 minutes earlier). This module reads
BACKWARDS by time, in chunks, until a row older than the cutoff: no byte cap, memory bounded by the
chunk and the longest single row.

What counts as typed: a `type: user` row with origin kind "human", and a queued-command attachment
with origin kind "human" (a message typed while the session was working); the row shapes are read by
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

Dependencies: standard library and ccage_plan (installed beside this file, or in lib/).
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import sys
import time
from collections.abc import Iterator
from pathlib import Path

try:
    from . import ccage_plan
except ImportError:           # run from the directory it is installed in: a top-level module
    import ccage_plan  # type: ignore[no-redef]

ATTENDED_WINDOW_ENV = "CCAGE_STOPGUARD_ATTENDED_WINDOW_S"
DEFAULT_ATTENDED_WINDOW_S = 900.0        # seconds after the owner last typed that the session counts as attended
INJECTION_TOLERANCE_ENV = "CCAGE_AUTOCK_INJECTION_TOLERANCE_S"
DEFAULT_INJECTION_TOLERANCE_S = 30.0     # kept equal to the copies in bin/ccage-auto and stop_continuation_guard.sh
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
_COMMAND_ARGS = re.compile(r"<command-args>(.*?)</command-args>", re.DOTALL)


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
    """Epoch time of a row the owner typed (a user turn or a queued-command attachment of human
    origin, injections not yet subtracted), else None."""
    att = ccage_plan.queued_command(row)
    typed = att if att is not None else (row if row.get("type") == "user" else None)
    if typed is None or not ccage_plan.human_origin(typed):
        return None
    return _epoch(row.get("timestamp"))


# A phone or a Mac turns straight quotes and "--" into these; the session quotes them straight.
_PLAIN = str.maketrans({"\u2018": "'", "\u2019": "'", "\u201c": '"', "\u201d": '"', "\u2013": "--", "\u2014": "--"})


def _words(text: str) -> list[str]:
    return text.translate(_PLAIN).split()


def typed_text(row: dict) -> str:
    """What the owner wrote in a typed row: the string, or its text blocks joined; a `/checkpoint` command as they typed it."""
    queued = ccage_plan.queued_command(row)   # sent while the session was working: its text is the attachment's
    content = queued.get("prompt") if queued is not None else (row.get("message") or {}).get("content")
    if isinstance(content, list):
        content = "\n".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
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


def find_transcript(config: str, project: str, session_id: str | None) -> Path | None:
    """The session's transcript under `config`, else the project's newest transcript, else None."""
    folder = Path(config) / "projects" / project_slug(project)
    if session_id:
        path = folder / f"{session_id}.jsonl"
        if path.is_file():
            return path
    try:
        found = sorted(folder.glob("*.jsonl"), key=lambda p: p.stat().st_mtime, reverse=True)
    except OSError:
        return None
    return found[0] if found else None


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
    args = ap.parse_args(argv)
    try:
        return _recent(args)
    except Exception as exc:  # noqa: BLE001 - the caller reads exit 1 as "not typed": a crash must not look like that
        print(f"ccage_typed: unexpected {type(exc).__name__}: {exc}")
        return EXIT_UNREADABLE


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

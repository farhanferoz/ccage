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
Exit 0 typed within the window, 1 not typed, 3 no transcript found, 4 transcript unreadable, 5 the
newest typed row is the owner asking for --final: their own `/checkpoint` with `final` in its arguments,
or a short plain request such as "can you do checkpoint final?" that asks (not a mention or a question about
it) and holds no "not"/"wait"/"later" (the owner
asked, so it is not a session deciding on its own while they are present). One line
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
# The owner asking for it in plain words ("can you do checkpoint final?", "final checkpoint please"): the two
# words at most two words apart in one sentence, either order, `--final` included. A negation or a deferral anywhere in the
# same message ("don't", "not yet", "wait", "later") keeps it a refusal: the side that never pushes --final
# at a present owner. (Added 2026-12-10: the owner asked "Can you do checkpoint final?" and was refused.)
_SAME_SENTENCE = r"[^\w.?!;\n]+"  # the gap between two words, never across a sentence's end
_PLAIN_FINAL = re.compile(rf"\bcheckpoint{_SAME_SENTENCE}(?:\w+{_SAME_SENTENCE}){{0,2}}?-{{0,2}}final\b"
                          rf"|\bfinal{_SAME_SENTENCE}(?:\w+{_SAME_SENTENCE}){{0,2}}?checkpoint\b", re.IGNORECASE)
# Typographic apostrophes and unpunctuated forms count ("don’t", "dont"): phones and macOS autocorrect type them;
# a deferral in any form ("waiting", "stopped", "after the jobs", "until", "yet", "tomorrow") refuses too.
_NOT_NOW = re.compile(r"n['’]t\b|\b(?:dont|cant|wont|shouldnt|didnt|isnt|not|never|no|without|later|until|till"
                      r"|after|yet|tomorrow|wait\w*|stop\w*|cancel\w*|hold\w*)\b", re.IGNORECASE)
# A mention is not a request ("what does checkpoint --final do?", "is the final checkpoint done?"): the message
# must also ask, by a polite form, or by starting with the instruction itself ("checkpoint final", "do the final
# checkpoint", "run /checkpoint --final").
_ASKS = re.compile(r"\b(?:can|could|would|will) you\b|\bplease\b|\blet['’]?s\b|\bgo ahead\b"
                   r"|^\W*(?:ok(?:ay)?\W+|yes\W+|now\W+)?(?:do|run|make|take|write|checkpoint|final)\b", re.IGNORECASE)
_PASTED = re.compile(r"```|^\s*>", re.MULTILINE)  # a code block or a quoted line: text the owner pasted, not their ask
PLAIN_REQUEST_MAX_CHARS = 400                      # a longer message is not a one-line ask (refused: the safe side)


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


def _typed_text(content: object) -> str:
    """The text of a typed row's content: the string itself, or its text blocks joined."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    return ""


def owner_asked_final(row: dict) -> bool:
    """True if `row` is the owner asking for --final: their own `/checkpoint` invocation with `final` (or
    `--final`) among its arguments, or a message that asks for a final checkpoint in plain words with no
    negation or deferral in it (`_PLAIN_FINAL`, `_NOT_NOW`). Either way it is the owner's request, not a
    session deciding on its own while they are present."""
    content = (row.get("message") or {}).get("content")
    if isinstance(content, str) and _COMMAND_NAME.search(content):
        args = _COMMAND_ARGS.search(content)
        return bool(args) and any(tok in ("final", "--final") for tok in args.group(1).split())
    text = _typed_text(content).strip()
    return (len(text) <= PLAIN_REQUEST_MAX_CHARS and bool(_PLAIN_FINAL.search(text)) and bool(_ASKS.search(text))
            and not _NOT_NOW.search(text) and not _PASTED.search(text))


def last_typed_at(transcript: Path, since: float, **kw: object) -> float | None:
    """Epoch time of the newest row the owner typed after `since`, else None (see last_typed_row)."""
    found = last_typed_row(transcript, since, **kw)   # type: ignore[arg-type]
    return None if found is None else found[0]


def last_typed_row(transcript: Path, since: float, *, injected_at: float | None = None,
                   tolerance_s: float = DEFAULT_INJECTION_TOLERANCE_S,
                   reorder_s: float | None = None,
                   chunk_bytes: int = READ_CHUNK_BYTES) -> tuple[float, dict] | None:
    """(epoch time, row) of the newest row the owner typed after `since`, else None.

    Scans from the end of the transcript and stops at the first row stamped more than `reorder_s`
    (default: CCAGE_TYPED_REORDER_S, else DEFAULT_REORDER_S) before `since`: rows are not appended in
    time order, and stopping at the first row older than `since` let a compaction summary stamped 13
    minutes early hide the owner's turn 11 minutes back (incident 2026-12-03 13:35Z). A row within
    `tolerance_s` of `injected_at` is ccage-auto's own keystrokes: skipped, the scan goes on. A
    missing transcript means nobody typed: None. Raises TypedReadError when the file exists but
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
                return None
            typed = typed_row_at(row)
            if typed is None or typed <= since:
                continue
            if injected_at is not None and abs(injected_at - typed) <= tolerance_s:
                continue
            return typed, row
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise TypedReadError(f"cannot read the transcript {transcript}: {exc}; check that the file is "
                             "readable by this user, then run the check again") from exc
    return None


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
    except TypedReadError as exc:
        print(exc)
        return EXIT_UNREADABLE
    if found is None:
        print(f"owner has not typed within {window:g}s in {transcript}")
        return EXIT_NOT_TYPED
    at, row = found
    if owner_asked_final(row):
        print(f"owner invoked /checkpoint final {time.time() - at:.0f}s ago in {transcript}")
        return EXIT_OWNER_FINAL
    print(f"owner typed {time.time() - at:.0f}s ago (window {window:g}s) in {transcript}")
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
    args = ap.parse_args(argv)
    try:
        return _recent(args)
    except Exception as exc:  # noqa: BLE001 - the caller reads exit 1 as "not typed": a crash must not look like that
        print(f"ccage_typed: unexpected {type(exc).__name__}: {exc}")
        return EXIT_UNREADABLE


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

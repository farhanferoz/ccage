"""A plan's checkbox items and its batch lines: the one reader, for the Stop guard, session start and the status line.

A pile of agreed work is cut into batches, one line each, in the order they are done (the programme-plan skill,
'Piles and batches'); lines wrapped under one belong to it:

    - Batch 17, JUPITER: 0.132, 0.117 (preparation only). Result: <one sentence>. Validation: <one small job>.

The first batch that is not finished is the current one, and a session keeps to the batch it began with (owner,
21 December 2026: "you will work on similar items in one session, do clear, then work on next").

Command line, for the shell callers (share/hooks/lib/plan_docs.sh):
    ccage_batches.py segment DOC...    the status line's segment
    ccage_batches.py start DOC...      session start's lines; the SessionStart payload on stdin names the session,
                                       whose batch is recorded for the Stop guard
Standard library only.
"""
from __future__ import annotations

import json
import os
import re
import sys
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path
from typing import TypedDict

CHECKBOX = re.compile(r"^([ \t]*)-[ \t]*\[([ xX])\][ \t]*(.*)$")
NESTED_ID = re.compile(r"^\(([A-Za-z0-9]+)\)")
# An item id: an optional capital letter, then numbers (`B2`, `C1`, `2.3`, `T0`). Numbers alone made `B2` item "2" and
# `C1`/`D1`/`E1` one id "1", so `after B2` never resolved in a lettered plan (workspace-sync, 29 Nov 2026).
ITEM_NUM = re.compile(r"(?<![A-Za-z0-9])[A-Z]?\d+(?:\.\d+)*")
RULING_ID = re.compile(r"\bD\d+\b")
# An unticked box whose own line OPENS by declaring it is waiting on the user is
# not open work — it is a deferral already declared, in the file the guard is
# reading. MEASURED 2026-08-16: all three "unticked items" reported against
# plans/2026-08-10-issue-register.md carried BLOCKED/PARKED at the head of the
# line, and the refusal demanded a declaration that was already written there.
#
# ANCHORED AT THE START OF THE ITEM, deliberately. An unanchored word list was
# tried first and review demonstrated it silently dropped real work:
#     - [ ] Implement deferred loading for the image gallery.
#     - [ ] Rename the parked-domain feature flag.
#     - [ ] Fix the awaiting a response race in the poller.
# all matched, because "deferred loading", "parked domain" and "awaiting a
# response" are ordinary engineering vocabulary. Suppressing a genuinely open
# item is the WRONG failure direction here: this signal may keep the supervisor
# awake, it must never be able to send it to sleep. Requiring the declaration to
# be the first thing in the item keeps the measured cases and drops all four.
#
# LIMIT, stated not hidden: the marker must be on the checkbox's own line and at
# its head. An item that declares itself two lines down is still counted.
DEFERRED_ITEM = re.compile(
    r"^[ \t]*-[ \t]*\[ \][ \t]*[*_~`> ]*"
    r"(?:blocked\b|parked\b|deferred\b|on hold\b|waiting on\b|awaiting\b"
    r"|needs? your\b)",
    re.I,
)

# A batch's name: a number, with letters after it or not (`17`, `18b`, `3a`), or a capital letter (`C`). Not any word:
# `- Batch size: 64` is a line of a dozen notes.
_NAME = r"(?:\d+[0-9A-Za-z]*|[A-Z][0-9A-Z]*)"
BATCH_LINE = re.compile(rf"^- Batch (?P<name>{_NAME})(?= DONE\b|[,:])")
BATCH_BOX = re.compile(rf"^\W*Batch (?P<name>{_NAME})\b")
# Finished: DONE before the first colon, or straight after it. Further on it is an item's own (17 Dec 2026: batch C's
# line held "0.95 (DONE)", and the batch in hand was skipped).
MARKED_DONE = re.compile(r"^[^:]*\bDONE\b|^[^:]*:\s*DONE\b")
RESULT = re.compile(r"\bResult:\s*\S")
_PARTS = re.compile(r"\b(?:Result|Validation):")
_BRACKETS = re.compile(r"\([^()]*\)")
_DEPENDS = re.compile(r"\b(?:after|needs?)\b.*?(?=[,;]\s|\.\s|$)", re.I)       # what it waits for is not what it holds
_ITEMS = re.compile(rf"({ITEM_NUM.pattern})(?:\s*(?:-|\u2013|to)\s*({ITEM_NUM.pattern}))?")      # `0.132`, `A1-A3`, `D1 to D4`
_HEAD_END = re.compile(r":(?:\s|$)")
_HEADING = re.compile(r"^(#{1,6})\s")
# What is under such a heading is a record of past work, not the list: `### Done (do not redo)`, `## Session 2026-12-22`.
# A finished batch moved there from RESUME's Next was read as the current one (tracecraft, 22 Dec 2026: a new session's
# batch 1 was stopped, "This session's was batch 7"). `Done when` heads the checks of work still to do.
_RECORD = re.compile(r"^#{1,6}\W+(?:Done\b(?!\W+when\b)|Session\s+\d{4}-\d{2}-\d{2}\b)", re.I)
LINE_SHOWN_CHARS = 240                    # of a batch's line at session start; the plan has the rest


class Box(TypedDict):
    id: str
    text: str
    open: bool          # not ticked, and not deferred by a ruling
    ticked: bool
    block: str          # its line and all lines under it
    under: tuple[int, ...]       # its own line number and those of the boxes it is nested in


def boxes_of(body: str) -> list[Box]:
    """Every checkbox of a plan. A DEFERRED_ITEM box is closed ONLY when its own line also cites a ruling (D<number>):
    a deferral with no ruling is open work like any other."""
    lines = body.splitlines()
    marks = []                                  # (line_no, indent, mark, text)
    for n, ln in enumerate(lines):
        m = CHECKBOX.match(ln.expandtabs(4))
        if m:
            marks.append((n, len(m.group(1)), m.group(2), m.group(3)))
    boxes: list[Box] = []
    for i, (n, indent, mark, text) in enumerate(marks):
        end = next((n2 for n2, indent2, _m, _t in marks[i + 1:] if indent2 <= indent), len(lines))
        above = next((j for j in range(i - 1, -1, -1) if marks[j][1] < indent), None)
        nested = NESTED_ID.match(text)
        if nested and above is not None:
            pnum = ITEM_NUM.search(marks[above][3])
            bid = f"{pnum.group(0)} ({nested.group(1)})" if pnum else f"L{n + 1}"
        else:
            num = ITEM_NUM.search(text)
            bid = num.group(0) if num else f"L{n + 1}"
        exempt = bool(DEFERRED_ITEM.search(lines[n])) and bool(RULING_ID.search(lines[n]))
        boxes.append({"id": bid, "text": text, "open": mark == " " and not exempt, "ticked": mark != " ",
                      "block": "\n".join(lines[n:end]),
                      "under": (n, *(boxes[above]["under"] if above is not None else ()))})
    return boxes


def _unbracketed(text: str) -> str:
    while (shorter := _BRACKETS.sub(" ", text)) != text:
        text = shorter
    return text


@dataclass(frozen=True)
class Batch:
    name: str
    text: str                    # its line, the wrapped ones joined on
    items: tuple[Box, ...]       # the boxes it names, in its order

    @property
    def finished(self) -> bool:
        """Marked DONE, or every item it names ticked: a list whose lines nobody marks still moves on."""
        return (any(MARKED_DONE.match(t) for t in (self.text, _unbracketed(self.text)))        # a time in brackets has a colon
                or bool(self.items) and all(b["ticked"] for b in self.items))

    @property
    def left(self) -> list[Box]:
        return [b for b in self.items if not b["ticked"]]

    def holds(self, box: Box) -> bool:
        """True for an item it names and for every box nested under one."""
        return any(item["under"][0] in box["under"] for item in self.items)

    def lacks_result(self) -> bool:
        """Several open items and no `Result:` that says what they give together."""
        return sum(b["open"] for b in self.items) > 1 and not RESULT.search(self.text)


@dataclass(frozen=True)
class Pile:
    path: str
    batches: tuple[Batch, ...]

    @property
    def current(self) -> Batch | None:
        return next((b for b in self.batches if not b.finished), None)

    def key(self, batch: Batch) -> tuple[str, str]:
        """What a session's record names a batch by."""
        return os.path.realpath(self.path), batch.name


def _named(text: str, boxes: list[Box]) -> tuple[Box, ...]:
    """The boxes a batch line names after its head: by id, by range (`A1-A3`), or as a box that is the batch itself."""
    head = BATCH_LINE.match(text)
    own = [b for b in boxes if (m := BATCH_BOX.match(b["text"])) and head and m["name"] == head["name"]]

    def found(part: str) -> list[Box]:
        part = _PARTS.split((_HEAD_END.split(part, maxsplit=1) + [""])[1])[0]
        return [b for m in _ITEMS.finditer(_DEPENDS.sub(" ", part)) for b in boxes if not BATCH_BOX.match(b["text"])
                and (b["id"] == m[1] or m[2] and _within(b["id"], m[1], m[2]))]

    items = own + (found(_unbracketed(text)) or found(text))        # a line whose ids all stand in brackets
    return tuple({b["under"][0]: b for b in items}.values())


def _within(item: str, first: str, last: str) -> bool:
    """True if `item` is one of `first` to `last`: ids alike but for the last number."""
    def split(i: str) -> tuple[str, int]:
        m = re.fullmatch(r"(.*?)(\d+)", i)
        return (m[1], int(m[2])) if m else (i, -1)
    (stem, n), (low_stem, low), (high_stem, high) = split(item), split(first), split(last)
    return stem == low_stem == high_stem and low <= n <= high


def pile_of(path: str, body: str) -> Pile | None:
    """The batches a document lists, or None when it lists none. Those under a _RECORD heading are not listed."""
    texts: list[str] = []
    wraps = False
    record = 0                                  # level of the _RECORD heading this line is under, 0 for none
    for line in body.splitlines():
        if (heading := _HEADING.match(line)) and not 0 < record < len(heading[1]):
            record = len(heading[1]) if _RECORD.match(line) else 0
        if BATCH_LINE.match(line) and not record:
            texts.append(line)
            wraps = True
        elif wraps and re.match(r"\s+[^\s-]", line):
            texts[-1] += " " + line.strip()
        else:
            wraps = False
    if not texts:
        return None
    boxes = boxes_of(body)
    return Pile(path, tuple(Batch(BATCH_LINE.match(t)["name"], t, _named(t, boxes)) for t in texts))  # type: ignore[index]


def governing(docs: Iterable[tuple[str, str]]) -> Pile | None:
    """The first of the (path, text) documents with an unfinished batch, else the first that lists any, else None.
    Callers give the plan's documents in RESUME's order, then RESUME itself: three projects keep their list there."""
    piles = [p for path, body in docs if (p := pile_of(path, body))]
    return next((p for p in piles if p.current), piles[0] if piles else None)


def _record(state_dir: str, session_id: str) -> Path:
    return Path(state_dir) / f"{Path(session_id).name}.batch"


def session_batch(state_dir: str, session_id: str) -> tuple[str, str] | None:
    """(plan, batch name) this session began with, or None when nothing was recorded."""
    try:
        plan, name = json.loads(_record(state_dir, session_id).read_text(encoding="utf-8"))
        return str(plan), str(name)
    except (OSError, ValueError, TypeError):
        return None


def record_batch(state_dir: str, session_id: str, pile: Pile) -> None:
    """Make the plan's current batch this session's. Never fails a hook: with no record the next stop writes it."""
    if pile.current is None:
        return
    try:
        os.makedirs(state_dir, exist_ok=True)
        _record(state_dir, session_id).write_text(json.dumps(pile.key(pile.current)), encoding="utf-8")
    except OSError:
        pass


def _read(paths: list[str]) -> Iterable[tuple[str, str]]:
    for path in paths:
        try:
            yield path, Path(path).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue


def segment(pile: Pile) -> str:
    """ "Batch C: 1 of 3 open (0.97) | 6 batches after". Owner, 17 December 2026, of the count it replaced: "It shows
    19 open of 206 ... This is ridiculous." """
    now = pile.current
    if now is None:
        return f"batches: all {len(pile.batches)} DONE"
    after = sum(not b.finished for b in pile.batches) - 1
    ids = ", ".join(b["id"] for b in now.left)
    count = f": {len(now.left)} of {len(now.items)} open ({ids})" if now.items else ""
    return f"Batch {now.name}{count} | {after} batches after"


def start_lines(pile: Pile) -> str:
    """What session start says of the pile."""
    doc, now = Path(pile.path).name, pile.current
    if now is None:
        return f"BATCHES (fact, {doc}): all {len(pile.batches)} finished."
    lines = [f"CURRENT BATCH (fact, {doc}; {len(pile.batches)} batches): {now.text[2:][:LINE_SHOWN_CHARS]}",
             "Work only this batch; a finding outside it is written down for its own batch. When it is finished, or only "
             "waits while a later one can be worked, run /checkpoint: the next batch starts in a fresh context."]
    if now.lacks_result():
        lines.append(result_missing(now))
    return "\n".join(lines)


def result_missing(batch: Batch) -> str:
    ids = [b["id"] for b in batch.items if b["open"]]
    return (f"Batch {batch.name} holds {len(ids)} open items ({', '.join(ids)}) and does not say the one result they give "
            "together. Write `Result: <one sentence>` in its line; an item that does not serve it gets a batch of its own.")


def main(argv: list[str]) -> int:
    commands = {"segment": segment, "start": start_lines}
    if not argv or argv[0] not in commands:
        print("usage: ccage_batches.py segment|start DOC...", file=sys.stderr)
        return 2
    pile = governing(_read(argv[1:]))
    if pile is None:
        return 0
    print(commands[argv[0]](pile))
    if argv[0] == "start":
        try:
            session_id = str(json.load(sys.stdin).get("session_id") or "")
        except (ValueError, AttributeError):
            session_id = ""
        state_dir = os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "stop_guard_state")
        # A resumed or compacted conversation keeps the batch it began with.
        if session_id and session_batch(state_dir, session_id) is None:
            record_batch(state_dir, session_id, pile)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

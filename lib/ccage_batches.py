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

`check_order` compares the batch lines with those of the last stop: a session does not put, move or drop a batch without
the owner's words (22 December 2026: a session put the notes before the figure library, and the pictures were refused).
Standard library only.
"""
from __future__ import annotations

import fcntl
import json
import os
import re
import sys
import time
from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass, field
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
BATCH_LINE = re.compile(rf"^- Batch (?P<name>{_NAME})(?= (?:DONE|DROPPED|WAITS)\b| \(|[,:])")
BATCH_BOX = re.compile(rf"^\W*Batch (?P<name>{_NAME})\b")
# Finished: DONE before the first colon, or straight after it. Further on it is an item's own (17 Dec 2026: batch C's
# line held "0.95 (DONE)", and the batch in hand was skipped).
MARKED_DONE = re.compile(r"^[^:]*\b(?:DONE|DROPPED)\b|^[^:]*:\s*(?:DONE|DROPPED)\b")
MARKED_DROPPED = re.compile(r"^- Batch \w+:? DROPPED\b")
WAITS_FOR = re.compile(r"\bwaits? for\s+(?:batch\s+(?P<batch>\w+)|\w)", re.IGNORECASE)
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
    def dropped(self) -> bool:
        return MARKED_DROPPED.match(self.text) is not None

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


# --------------------------------------------------------------------------------------------- THE ORDER IS FIXED
# Whether a line holds the owner's words, typed after an epoch time (ccage_typed.OwnerWords.quote): (it does, what it holds).
Quote = Callable[[str, float], "tuple[bool, str]"]
# To know a batch again under another name or in another file: of the words its line began with, how many stand near the
# start of the other line. Anywhere in it was no test: lines of 2,000 characters hold each other's common words.
SAME_WORDS, SAME_WITHIN, SAME_SHARE = 12, 24, 0.6
_DONE_HEADING = re.compile(r"^#{1,6}\W+Done\b(?!\W+when\b)", re.IGNORECASE)
_LONG_WORD = re.compile(r"[^\W\d_]{3,}")
WAYS_OUT = ('Put a new batch at the end, and one that moved back where it stood. One that only waits may move down if its '
            'line says `waits for <job, date, person or batch>`. If the owner gave the place or dropped it, their words go '
            'on its line: owner: "<what they typed>", and for a short answer , to "<the question it answered>?".')


HEAD_CHARS = 200                          # of a line, where it says what it waits for; else its last sentence does


def _waits(batch: Batch, batches: dict[str, Batch]) -> bool:
    """True if its line says at its head or in its last sentence that it waits, and not for a batch that is finished."""
    for part in (batch.text[:HEAD_CHARS], re.split(r"(?<=[.])\s", batch.text.rstrip())[-1]):
        if (m := WAITS_FOR.search(part)) and not (m["batch"] in batches and batches[m["batch"]].finished):
            return True
    return False


def _title_words(line: str, count: int) -> list[str]:
    return [w.casefold() for w in _LONG_WORD.findall(BATCH_LINE.sub("", line))][:count]


def _same(old: str, new: str) -> bool:
    """True if `new` is the line `old` under another name or in another file."""
    began, there = _title_words(old, SAME_WORDS), set(_title_words(new, SAME_WITHIN))
    return bool(began) and sum(w in there for w in began) >= SAME_SHARE * len(began)


def _marked_done(name: str, histories: Iterable[str]) -> bool:
    """True if a HISTORY or RESUME says the batch is over: by a word on the line that names it, or by the "Done" heading above it."""
    named = re.compile(rf"\bbatch(?:es\b[^.;:]{{0,40}})?\W*\b{re.escape(name)}\b", re.IGNORECASE)
    said = re.compile(named.pattern + r"[^.;]{0,80}(?<!not )(?<!not yet )\b(?:done|finished|closed|merged)\b", re.IGNORECASE)
    for text in histories:
        done = 0                                # level of the "Done" heading this line is under, 0 for none
        for line in text.splitlines():
            if (heading := _HEADING.match(line)) and not 0 < done < len(heading[1]):
                done = len(heading[1]) if _DONE_HEADING.match(line) else 0
            elif (named if done else said).search(line):
                return True
    return False


@dataclass
class Order:
    """What the last stop saw of a project's batches, one file for all its slots, and what this one makes of the change."""
    store: Path
    files: dict[str, dict]                # plan -> {"batches": [[name, line], ...] unfinished in order, "words_since": epoch}
    now: float
    named: dict[str, list[str]] = field(default_factory=dict)        # RESUME -> the plans it named at its slot's last stop
    refused: list[str] = field(default_factory=list)
    passed: list[str] = field(default_factory=list)
    changes: list[dict] = field(default_factory=list)       # for the check at a checkpoint: lines before and after
    _read: dict[str, dict] = field(init=False)              # the files, and what the RESUMEs named, as they were read
    _named: dict[str, list[str]] = field(init=False)

    def __post_init__(self) -> None:
        self._read, self._named = dict(self.files), dict(self.named)

    @classmethod
    def load(cls, store: Path, now: float | None = None) -> Order:
        try:
            held = json.loads(store.read_text(encoding="utf-8"))
            files, named = held["files"], held["named"]
        except (OSError, ValueError, KeyError, TypeError):
            files, named = {}, {}
        return cls(store, files, time.time() if now is None else now, named)

    def save(self) -> None:
        """Writes what this stop changed into the store as it is now: another slot may have written since the reading.
        Whole or not at all. Raises OSError."""
        changed = {p: known for p, known in self.files.items() if known != self._read.get(p)}
        gone = self._read.keys() - self.files.keys()
        named = {r: plans for r, plans in self.named.items() if plans != self._named.get(r)}
        if not (changed or gone or named):
            return
        self.store.parent.mkdir(parents=True, exist_ok=True)
        with self.store.with_suffix(".lock").open("w") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            now = Order.load(self.store)
            files = {p: known for p, known in now.files.items() if p not in gone} | changed
            part = self.store.with_suffix(f".{os.getpid()}.part")
            part.write_text(json.dumps({"files": files, "named": now.named | named}, indent=1), encoding="utf-8")
            os.replace(part, self.store)
            if self.changes:
                with self.store.with_suffix(".changes.jsonl").open("a", encoding="utf-8") as fh:
                    fh.writelines(json.dumps({"at": self.now, **change}) + "\n" for change in self.changes)


def _by_name(pile: Pile | None) -> dict[str, Batch]:
    """A list's batches by name; a name used again gets a number."""
    found: dict[str, Batch] = {}
    for batch in pile.batches if pile else ():
        name, n = batch.name, 2
        while name in found:
            name, n = f"{batch.name}#{n}", n + 1
        found[name] = batch
    return found


def check_order(order: Order, docs: list[tuple[str, str]], elsewhere: list[tuple[str, str]], histories: list[str],
                quote: Quote, touched: Callable[[str], bool]) -> None:
    """Compare the batches of `docs`, this session's (path, text) in RESUME's order, with the last stop's; fills `order`.
    `elsewhere`: the project's other plans and RESUMEs. A file this session did not write (`touched`) was changed by another
    one, which is asked for it."""
    piles = [(os.path.realpath(path), pile_of(path, body), body) for path, body in docs]
    now_there = {path for path, _, _ in piles} | {os.path.realpath(path) for path, _ in elsewhere}
    others = [(path, pile) for path, pile, _ in piles] + [
        (os.path.realpath(path), pile_of(path, body)) for path, body in elsewhere]
    stored_lines = [line for known in order.files.values() for _, line in known["batches"]]

    def went_on(path: str, name: str, line: str) -> str:
        """Where a batch that left its file is now, "" when nowhere."""
        for other, pile in others:
            if other != path and any(_same(line, batch.text) for batch in (pile.batches if pile else ())):
                return f"in {Path(other).name}"
        return "done in the history" if _marked_done(name, histories) else ""

    resume = piles[-1][0] if piles else ""                               # the documents end with the slot's own RESUME
    before = order.named.get(resume, [])
    for at, (path, pile, _) in enumerate(piles):
        batches = _by_name(pile)
        ahead = [(name, batch.text) for name, batch in batches.items() if not batch.finished]
        known, doc = order.files.get(path), Path(path).name
        if known is None and ahead:
            # The plan under a new name (they carry their date): held against the one it takes over from.
            old_file = next((p for p in order.files if p not in now_there and any(
                _same(old, line) for _, old in order.files[p]["batches"] for _, line in ahead)), "")
            known = order.files.get(old_file)
        if known is None:
            later = [p for p, _, _ in piles[at + 1:-1] if p in before and order.files.get(p, {}).get("batches")]
            new = [name for name, line in ahead if not any(_same(old, line) for old in stored_lines)]
            said = ""
            if later and new:
                since = min(order.files[p]["words_since"] for p in later)
                said = next((what for name in new for holds, what in [quote(batches[name].text, since)] if holds), "")
                if not said:
                    order.refused.append(f"{doc} is new and puts batch {', '.join(new)} before the open ones of "
                                         f"{', '.join(Path(p).name for p in later)}: name it after {Path(later[-1]).name} under ### Plan in RESUME")
                    continue
            if ahead:
                order.files[path] = {"batches": [list(b) for b in ahead], "words_since": order.now}
                order.passed.append(f"{doc}: first seen{', ' + said if said else ''}")
            continue
        old = {name: line for name, line in known["batches"]}
        if [list(b) for b in ahead] == known["batches"] and path in order.files:
            continue
        faults, notes, words = _changes(old, batches, lambda name, line, path=path: went_on(path, name, line),
                                        lambda line, since=known["words_since"]: quote(line, since))
        if faults and touched(path):
            order.refused += [f"{doc}: {fault}" for fault in faults]
            continue
        if faults:
            order.passed.append(f"{doc}: changed by another session, which is asked: {'; '.join(faults)}")
            continue
        order.passed += [f"{doc}: {note}" for note in notes]
        order.changes += _differences(doc, old, batches)
        order.files[path] = {"batches": [list(b) for b in ahead], "words_since": order.now if words else known["words_since"]}
    if not order.refused:
        order.named[resume] = [path for path, _, _ in piles]
    for path in [p for p in order.files if p not in now_there and not order.refused]:           # no RESUME names it any more
        lost = [name for name, line in order.files[path]["batches"] if not went_on(path, name, line)]
        if lost and touched(path):
            order.refused.append(f"no RESUME names {Path(path).name} any more, and its open batch {', '.join(lost)} stands nowhere else")
        elif not lost:
            order.passed.append(f"{Path(path).name}: gone, its batches stand elsewhere")
            del order.files[path]


def _changes(old: dict[str, str], batches: dict[str, Batch], went_on: Callable[[str, str], str],
             quote: Callable[[str], tuple[bool, str]]) -> tuple[list[str], list[str], bool]:
    """(what may not be, what may and why, whether the owner's words were needed) of a list's change."""
    faults: list[str] = []
    notes: list[str] = []
    held: dict[str, tuple[bool, str]] = {}

    def by_owner(name: str) -> bool:
        if name not in held:
            held[name] = quote(batches[name].text)
            if held[name][0]:
                notes.append(f"batch {name} by the owner's words {held[name][1]}")
        return held[name][0]

    def why_not(*names: str) -> str:
        return "".join(f" ({held[n][1]})" for n in names if n in held and held[n][1])

    is_now = {name: name for name in old if name in batches}             # an old batch's name in the list as it is
    for name in [n for n in old if n not in batches]:
        renamed = next((n for n, b in batches.items() if n not in old and n not in is_now.values() and not b.finished and _same(old[name], b.text)), "")
        if renamed:
            is_now[name] = renamed
            notes.append(f"batch {name} is now {renamed}")
        elif where := went_on(name, old[name]):
            notes.append(f"batch {name} is {where}")
        else:
            faults.append(f"batch {name} was not finished and is gone; if it is done, write `batch {name} done` in HISTORY; "
                          f"if the owner dropped it, `- Batch {name} DROPPED (owner: ...)`")
    for name in is_now.values():
        if batches[name].dropped and not by_owner(name):
            faults.append(f"batch {name} is marked DROPPED without the owner's words{why_not(name)}")
    place = {name: n for n, name in enumerate(batches)}
    open_now = [is_now[name] for name in old if name in is_now and not batches[is_now[name]].finished]       # in the old order
    turned: list[tuple[str, str]] = []                                  # pairs that changed places
    for a, b in ((a, b) for n, a in enumerate(open_now) for b in open_now[n + 1:]):
        if place[a] < place[b]:
            continue
        if _waits(batches[a], batches):
            notes.append(f"batch {a} waits, below {b}")
        elif not (by_owner(a) or by_owner(b)):
            turned.append((a, b))
    while turned:                                                       # told by the batch that passed most others
        moved = max((n for pair in turned for n in pair), key=lambda n: (
            sum(n in pair for pair in turned), bool(held.get(n, (False, ""))[1]), -place[n]))
        for word, past in (("before", [a for a, b in turned if b == moved]), ("after", [b for a, b in turned if a == moved])):
            if past:
                faults.append(f"batch {moved} now stands {word} {', '.join(past)}{why_not(moved)}")
        turned = [pair for pair in turned if moved not in pair]
    for name in (n for n, b in batches.items() if n not in is_now.values() and n not in old and not b.finished):
        before = [b for b in open_now if place[name] < place[b] and not _waits(batches[b], batches)]
        if before and not by_owner(name):
            faults.append(f"batch {name} is new and stands before {', '.join(before)}{why_not(name)}")
        elif not before:
            notes.append(f"batch {name} is new, after the others")
    return faults, list(dict.fromkeys(notes)), any(ok for ok, _ in held.values())


def _differences(doc: str, old: dict[str, str], batches: dict[str, Batch]) -> Iterator[dict]:
    """Every line that is new, gone or reads differently, before and after."""
    for name in dict.fromkeys([*old, *batches]):
        after = batches[name].text if name in batches else ""
        if old.get(name, "") != after and (name in old or not batches[name].finished):
            yield {"file": doc, "batch": name, "before": old.get(name, ""), "after": after}


def order_refusal(order: Order) -> str:
    """What the Stop guard says, "" when the order stands."""
    if not order.refused:
        return ""
    return ("The order of the plan's batches is the owner's, and this changes it:\n" + "\n".join(f"  {r}" for r in order.refused)
            + "\nDO NOW: " + WAYS_OUT + " Then end your reply as before.")


def plan_docs(project: Path, resume: Path, limit: int) -> Iterator[tuple[str, str]]:
    """(path, text) of each plan a RESUME names under `### Plan`, in order; the first `limit` that exist."""
    refs: list[str] = []
    in_plan = False
    try:
        lines = resume.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return
    for line in lines:
        if re.match(r"^###\s+Plan\s*$", line):
            in_plan = True
            continue
        if in_plan and line.startswith("##"):
            break
        if in_plan:
            refs += re.findall(r"[~/A-Za-z0-9._-][A-Za-z0-9._/~-]*\.md", line)
    paths = [os.path.join(project, os.path.expanduser(ref) if ref.startswith("~/") else ref) for ref in dict.fromkeys(refs)]
    yield from _read([path for path in paths if os.path.isfile(path)][:limit])      # as session start: a missing one takes no place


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
             ("Work only this batch; a finding outside it is written down for its own batch. When it is finished, or only "
              "waits while a later one can be worked, run /checkpoint: the next batch starts in a fresh context.")]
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

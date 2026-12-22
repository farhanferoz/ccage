"""The order of a plan's batches is the owner's: the Stop guard compares it with the last stop (lib/ccage_batches.py).

22 December 2026: at 14:10 UTC a session swapped batches 12 (the figure library) and 18 (the notes), and the owner was
shown notes without the pictures they had asked for. "Yes, both approved", they answered to: "The order of the plan is
fixed." The lines are that plan's, shortened."""
import datetime as dt
import json
import os
from pathlib import Path

import pytest
from test_stop_guard_state import new_cage

from lib.ccage_batches import Order, check_order

SAVED = "Saved.\n\nCHECKPOINTED"
B12 = "- Batch 12, the figure library: the architecture part first, then the curves. Validation: a newcomer reads each."
B18 = "- Batch 18, the note passes the owner's questions before they see it. Validation: issue 47 as posted fails."
B11 = "- Batch 11, the edge check: baselines, stored results, a proposal with figures. Validation: a known answer."
PLAN = [B12, B18, B11]
ASKED = "Shall I put the notes before the figure library?"


class Project:
    def __init__(self, tmp_path):
        self.c = new_cage(tmp_path, plan="")
        self.plan = Path(self.c.project, "plan.md")
        self.store = Path(self.c.tmp, ".local/state/ccage/order")
        self.write(PLAN)
        assert "The order" not in self.stop()

    def write(self, lines, name="plan.md"):
        Path(self.c.project, name).write_text("\n".join(lines) + "\n")
        self.c.append({"type": "assistant", "timestamp": dt.datetime.now(dt.timezone.utc).isoformat(), "message": {"content": [
            {"type": "tool_use", "id": "w1", "name": "Edit", "input": {"file_path": str(Path(self.c.project, name))}}]}})
        self.c.append({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "w1", "content": "ok"}]}})

    def stop(self, reply=SAVED):
        return self.c.stop(reply)

    def refused(self, lines):
        self.write(lines)
        said = self.stop()
        return said if said.startswith("The order of the plan's batches") else ""

    def says(self, text, kind="user"):
        now = dt.datetime.now(dt.timezone.utc).isoformat()
        self.c.append({"type": "user", "timestamp": now, "origin": {"kind": "human"}, "message": {"content": text}} if kind == "user" else
                      {"type": "assistant", "timestamp": now, "message": {"stop_reason": "end_turn", "content": [{"type": "text", "text": text}]}})

    def log(self):
        return Path(self.c.log).read_text()


def test_two_batches_swapped_are_refused_until_put_back(tmp_path):
    p = Project(tmp_path)
    said = p.refused([B18, B12, B11])                                # at a checkpoint, which lets a stop through early
    assert "batch 18 now stands before 12" in said and "Put a new batch at the end" in said
    assert "ORDER-REFUSED plan.md: batch 18" in p.log() and "path=ORDER" in p.log()
    assert p.refused([B18, B12, B11])                                # what was refused is not taken over
    assert not p.refused(PLAN)


def test_the_owners_words_move_a_batch_and_no_others_do(tmp_path):
    p = Project(tmp_path)
    p.says("Here are both notes.", "assistant")
    p.says("That is approved. You go ahead.")
    moved = B18.replace("Validation", '(owner: "That is approved. You go ahead.") Validation')
    assert 'need the question they answered' in p.refused([moved, B12, B11])
    asked = moved.replace('ahead.")', f'ahead.", to "{ASKED}")')
    assert "in answer to that question" in p.refused([asked, B12, B11])
    p.says(f"The library takes a day.\n\n{ASKED}", "assistant")
    p.says("That is approved. You go ahead.")
    assert not p.refused([asked, B12, B11])
    assert "batch 18 by the owner's words" in p.log()
    assert p.refused([B12, asked, B11])                              # used once: they do not open the next change


@pytest.mark.parametrize("lines, passed", [
    ([B18, B11, B12.replace("Validation", "Waits for job 1035. Validation")], "batch 12 waits, below 18"),
    ([*PLAN, "- Batch 25, the curves. Validation: read."], "batch 25 is new, after the others"),
    ([B12.replace("12,", "12 DONE,"), B18, B11], ""),
    ([B12, B18.replace("passes", "passes all of"), B11], ""),
    ([B12, B18.replace("Batch 18", "Batch 30"), B11], "batch 18 is now 30"),
])
def test_what_a_session_may_do_by_itself(tmp_path, lines, passed):
    p = Project(tmp_path)
    assert not p.refused(lines)
    assert passed in p.log()
    stored = json.loads(next(p.store.glob("*.json")).read_text())["files"]
    assert "Batch" in str(stored) and ("DONE" not in str(stored))
    assert next(p.store.glob("*.changes.jsonl")).read_text().count('"before"') >= 1       # read at the checkpoint


@pytest.mark.parametrize("lines, why", [
    ([B18, B11], "batch 12 was not finished and is gone"),
    ([B12.replace("12,", "12 DROPPED,"), B18, B11], "batch 12 is marked DROPPED without the owner's words"),
    ([B12, "- Batch 25 (RBC; found today), two more places. Validation: read.", B18, B11], "batch 25 is new and stands before 18, 11"),
])
def test_what_needs_the_owner(tmp_path, lines, why):
    assert why in Project(tmp_path).refused(lines)


def test_a_batch_that_left_the_list_for_another_place(tmp_path):
    p = Project(tmp_path)
    Path(p.c.project, "RESUME.rbc.md").write_text("# R\n\n### Plan\n- `plan_rbc.md`\n")
    p.write([B18], "plan_rbc.md")                                    # the agreed split into plans of their own
    Path(p.c.project, "HISTORY.md").write_text("- 2026-12-22: batch 11 of the plan is done (edge.md).\n")
    assert not p.refused([B12])
    assert "batch 18 is in plan_rbc.md" in p.log() and "batch 11 is done in the history" in p.log()


@pytest.mark.parametrize("line", ["- Batch 11, `622881b7`: rows out of the task file.", "- 2026-12-22 batch 11 (`622881b7`): rows out.", "- Batch 11 DONE: rows out."])
def test_a_batch_noted_under_done_is_done(tmp_path, line):
    """The heading says it, whatever the line says (tracecraft's way of writing it)."""
    p = Project(tmp_path)
    p.write(["## Done (do not redo)", line, "", "## Next", B12, B18], "HISTORY.md")
    assert not p.refused([B12, B18])
    p.write([B12])
    assert "batch 18 was not finished and is gone" in p.stop()        # under "Next" it is not


@pytest.mark.parametrize("line, done", [
    ("Batches 24r and 11 done, evidence in edge.md.", True), ("Batch 11 is not yet done.", False),
    ("## 2026-12-22 batch 11 (moved from RESUME, Done)\n- the edge check", True),                # said by a heading alone
])
def test_what_a_history_says(tmp_path, line, done):
    p = Project(tmp_path)
    p.write([line], "HISTORY.md")
    assert bool(p.refused([B12, B18])) is not done


def test_a_long_line_is_not_another_batch(tmp_path):
    """Our lines run to 2,000 characters and share "owner", "December", "validation": each passed for each other."""
    more = " (owner, 22 December: \"the figure library and the note\"; the validation reads stored results, the edge check and the baselines first)"
    p = Project(tmp_path)
    p.write([line + more for line in PLAN])
    p.stop()
    assert "batch 12 was not finished and is gone" in p.refused([line + more for line in [B18, B11]])
    dropped = "- Batch 9 DROPPED, the figure library: the architecture part first, then the curves." + more
    assert "batch 12 was not finished and is gone" in p.refused([dropped, B18 + more, B11 + more])      # renamed to no finished one


def test_a_new_plan_does_not_walk_round_the_order(tmp_path):
    p = Project(tmp_path)
    resume = Path(p.c.project, "RESUME.md")
    other = "- Batch 1, notes on the talk with slides and a script. Validation: read."
    p.write([other], "plan_new.md")
    resume.write_text("# R\n\n### Plan\n- `plan_new.md`\n- `plan.md`\n")
    assert "plan_new.md is new and puts batch 1 before the open ones of plan.md" in p.stop()
    resume.write_text("# R\n\n### Plan\n- `plan_new.md`\n")
    assert "no RESUME names plan.md any more" in p.stop()
    resume.write_text("# R\n\n### Plan\n- `plan.md`\n- `plan_new.md`\n")
    assert "The order" not in p.stop()


def test_the_plan_under_a_new_date_is_held_against_the_old_one(tmp_path):
    p = Project(tmp_path)
    resume = Path(p.c.project, "RESUME.md")
    resume.write_text("# R\n\n### Plan\n- `plan_2.md`\n\n### Next\n" + B12 + "\n")            # RESUME repeats a batch
    p.write([B18, B12, B11], "plan_2.md")
    assert "batch 18 now stands before 12" in p.stop()
    p.write([*PLAN, "- Batch 25, the curves. Validation: read."], "plan_2.md")
    assert "The order" not in p.stop() and "The order" not in p.stop()
    stored = json.loads(next(p.store.glob("*.json")).read_text())
    assert [Path(f).name for f in sorted(stored["files"])] == ["RESUME.md", "plan_2.md"]


def test_an_index_that_this_resume_did_not_name_before_comes_after(tmp_path):
    """A slot's plan, new to it, may stand before the main plan it names as its index."""
    p = Project(tmp_path)
    Path(p.c.project, "slot.md").write_text("- Batch 1, notes on the talk with slides and a script. Validation: read.\n")
    order = Order.load(next(p.store.glob("*.json")))
    slot = [(str(Path(p.c.project, name)), Path(p.c.project, name).read_text()) for name in ("slot.md", "plan.md")]
    check_order(order, [*slot, (str(Path(p.c.project, "RESUME.slot.md")), "")], [], [], lambda *_: (False, ""), lambda _: True)
    assert order.refused == []


@pytest.mark.parametrize("wait, free", [("WAITS for batch 12 part A", False), ("waits for batch 11", True), ("waits for job 1035", True)])
def test_a_wait_for_a_finished_batch_is_over(tmp_path, wait, free):
    p = Project(tmp_path)
    done, waiting = B12.replace("12,", "12 DONE,"), B18.replace("18,", f"18, {wait},")
    p.write([done, waiting, B11])
    p.stop()
    assert bool(p.refused([done, B11, waiting])) is not free


def test_a_change_of_another_session_is_not_asked_here(tmp_path):
    p = Project(tmp_path)
    p.plan.write_text("\n".join([B18, B12, B11]) + "\n")
    Path(p.c.transcript).write_text(json.dumps({"type": "user", "message": {"content": "hello"}}) + "\n")
    assert "The order" not in p.stop() and "changed by another session" in p.log()
    p.c.append({"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Bash", "input": {"command": f"cat {p.plan}"}}]}})
    assert "The order" not in p.stop()                               # reading it is not changing it
    p.write([B18, B12, B11])                                         # the session that wrote it is asked
    assert "The order" in p.stop()


def test_two_slots_that_stop_at_once_keep_each_others_plans(tmp_path):
    store = tmp_path / "order/p.json"
    first, second = Order.load(store), Order.load(store)
    for order, name in ((first, "a.md"), (second, "b.md")):
        check_order(order, [(str(tmp_path / name), B12)], [], [], lambda *_: (False, ""), lambda _: True)
        order.save()
    assert sorted(Path(p).name for p in Order.load(store).files) == ["a.md", "b.md"]


def test_a_store_nobody_can_write_holds_nobody(tmp_path):
    p = Project(tmp_path)
    for path in p.store.iterdir():
        path.write_text("{ broken")
    os.chmod(p.store, 0o500)
    try:
        assert not p.refused([B18, B12, B11]) and "ORDER-UNREAD" in p.log()
    finally:
        os.chmod(p.store, 0o700)

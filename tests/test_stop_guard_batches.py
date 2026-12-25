"""One batch a session: the Stop guard's batch rules and the one reader of batch lines (lib/ccage_batches.py).

Built 2026-12-22. On the evening of 21 December one session of autocast-private worked through a cleanup, a funding form,
a cluster upgrade and a demo to 70% of its context: the guard refused its stops over the open items of any batch, and
nothing saw it change batch. The plans here are that evening's lines, shortened. Owner, 21 December: "you will work on
similar items in one session, do clear, then work on next".
"""
import json
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

import pytest
from test_stop_guard_state import SESSION, WATCH_HEADER, new_cage, watch_row

from lib import ccage_batches

ROOT = Path(__file__).resolve().parents[1]
ITEMS = """
- [ ] 0.124 The figure-led note mode
  Carrier: job 596
- [ ] 0.132 The JUPITER application
- [ ] 0.117 The Slurm upgrade
- [ ] 0.133 The leftovers
- [ ] 0.83 The demo
"""
BATCH_16 = "- Batch 16, the figure-led note mode: 0.124. Validation: a fresh session writes one.\n"
BATCH_17 = ("- Batch 17, what needs no job (D805), in this order: 0.132, 0.117 (preparation only), 0.133, 0.83. "
            "Validation: each has its own.\n")
SAVED = "Saved.\n\nCHECKPOINTED"
JOB = {"id": "w1", "type": "shell", "status": "running", "command": "until gone 596; do sleep 60; done"}
WAITS = {"background_tasks": [JOB]}
WORKER = {"background_tasks": [JOB, {"id": "a1", "type": "subagent", "status": "running", "description": "build"}]}


def cage(tmp_path, plan, began=None):
    """A session governed by `plan` that began in batch `began`, its one job watched and waited for."""
    c = new_cage(tmp_path, plan=plan, watch_out=WATCH_HEADER + watch_row("596"))
    if began:
        start(c, began)
    c.checked()
    c.append({"type": "assistant", "message": {"content": [
        {"type": "tool_use", "name": "Bash", "input": {"command": "sed -i s/a/b/ plan.md"}}]}})
    return c


def start(c, plan):
    """The real session-start hook, with `plan` on disk while it runs."""
    path = Path(c.project, "plan.md")
    now = path.read_text()
    path.write_text(plan)
    env = {**os.environ, "CLAUDE_CONFIG_DIR": c.cfg, "CLAUDE_PROJECT_DIR": c.project, "HOME": c.tmp}
    env.pop("CCAGE_SLOT", None)
    out = subprocess.run(["bash", str(ROOT / "share/hooks/resume_autoload.sh")], env=env, capture_output=True, text=True,
                         input=json.dumps({"source": "clear", "session_id": SESSION})).stdout
    path.write_text(now)
    return out


def test_a_batch_put_before_its_own_sends_the_session_to_a_checkpoint(tmp_path):
    c = cage(tmp_path, BATCH_17 + BATCH_16 + ITEMS, began=BATCH_16 + ITEMS)                          # 20:29:55
    reason = c.stop("I'm starting on JUPITER now; neither question holds that up.")
    assert "This session's was batch 16" in reason and "run /checkpoint" in reason and "work them" not in reason
    assert "path=BATCH_LEFT" in c.last_log() and "batch=16/17 later=0.132,0.117,0.133,0.83" in c.last_log()
    c.tool_call()
    assert "run /checkpoint" in c.stop("JUPITER is drafted.")                      # it went on all the same: asked again
    assert c.stop(SAVED) == ""                                                      # what it asks for ends it,
    assert "batch 16" not in c.stop("Working on, as nobody cleared me.")            # also where nothing clears a session


def test_an_item_in_no_batch_is_named_and_not_pushed(tmp_path):
    plan = BATCH_17 + BATCH_16 + ITEMS + "- [ ] 0.134 Pippa's application\n"                         # 20:38:40
    c = cage(tmp_path, plan, began=BATCH_16 + ITEMS)
    reason = c.stop("Waiting on the build, which must return its diff.", extra=WORKER)
    assert "0.134 is in no open batch: write each into one" in reason and "0.132" not in reason
    assert "workable work" not in reason and "run /checkpoint" not in reason      # the worker's result is read first
    c = cage(tmp_path / "mixed", plan, began=plan)
    assert "work those of batch 17. 0.134 is in no open batch" in c.stop("Drafted.")


def test_a_finished_batch_ends_the_session_and_later_items_wait(tmp_path):
    done = "- Batch 17 DONE (21 Dec 21:22 UTC, posted), JUPITER: 0.132.\n- Batch 18, the upgrade: 0.117.\n- Batch 19, the demo: 0.83.\n"
    plan = "- [x] 0.132 The JUPITER application\n- [ ] 0.117 The Slurm upgrade\n- [ ] 0.83 The demo\n"      # 21:22:53
    c = cage(tmp_path, done + plan, began=done.replace(" DONE (21 Dec 21:22 UTC, posted)", "") + plan.replace("x", " "))
    reason = c.stop("JUPITER is posted.")
    assert "which is finished" in reason and "with batch 18 first" in reason and "nothing carries" not in reason
    assert c.stop(SAVED) == "" and "later=0.117,0.83" in c.last_log()


@pytest.mark.parametrize("line, held", [(BATCH_17, True), (BATCH_17.replace("Validation", "Result: one form. Validation"), False),
                                        ("- Batch 17, JUPITER: 0.132, after 0.117.\n", False)])
def test_several_items_need_one_result(tmp_path, line, held):
    c = cage(tmp_path, line + ITEMS, began=line + ITEMS)
    asks = "holds 4 open items (0.132, 0.117, 0.133, 0.83) and does not say the one result"
    assert (asks in c.stop("Working.")) == held
    Path(c.project, "plan.md").write_text(line + re.sub(r"(- \[ \] 0\.(?!124).*)", r"\1\n  Carrier: job 596", ITEMS))
    assert (asks in c.stop("Waiting for 596.", extra=WAITS)) == held      # nothing uncarried: on its own


@pytest.mark.parametrize("ends, closed", [("", True), (5, False), (90, True), (300, True)])
def test_a_batch_that_only_waits_is_closed_when_another_has_work(tmp_path, ends, closed):
    stated = ends and time.strftime(" (ends %Y-%m-%dT%H:%M:%SZ)", time.gmtime(time.time() + 60 * ends))
    plan = BATCH_16 + "- Batch 17, JUPITER: 0.132.\n" + ITEMS.replace("job 596", f"job 596{stated}")
    plan = re.sub(r"- \[ \] 0\.(117|133|83) .*\n", "", plan)
    c = cage(tmp_path, plan, began=plan)
    reason = c.stop("Job 596 is still queued.", extra=WAITS)
    assert ("Batch 16, this session's, only waits (0.124:job_596" in reason) == closed == bool(reason)
    Path(c.project, "plan.md").write_text(plan.replace("[ ] 0.132", "[x] 0.132"))
    due = "/checkpoint --final" in c.stop("Waiting.", extra=WAITS)      # nothing else to work
    assert due == (ends == 300)                                         # beyond the hours a session waits


def test_a_later_item_that_only_waits_is_no_work_to_clear_for(tmp_path):
    """autocast-private, 22 Dec 2026 16:47 and 16:49 UTC: its last batches waited for the owner and for a watched job, were
    called "items to work", and the session was checkpointed and cleared twice into nothing to do."""
    plan = ("- Batch 28, a skill: 0.135.\n- Batch 30, form and read: 0.132, 0.130. Result: x.\n- Batch 13, demo: 0.83, 0.144. Result: y.\n"
            "- [ ] 0.135 The skill\n  Carrier: owner (names the next one)\n- [ ] 0.132 The form\n  Carrier: owner\n"
            "- [ ] 0.130 The read\n  Carrier: job 596\n- [ ] 0.83 The demo, once 0.130 is read\n  Carrier: after 0.130\n")
    c = cage(tmp_path, plan, began=plan)
    reason = c.stop("Nothing needs you now.")                                       # all that is missing, in one refusal
    assert all(f"write `{i}`" in reason for i in ("0.135", "0.132")) and "596 has no live in-session waiter" in reason
    assert "/checkpoint" not in reason and "work them" not in reason and "workable work" not in reason
    assert "path=PLAN_ITEM_UNCARRIED" in c.last_log() and "later=-" in c.last_log()
    named = "With you, no hurry: 0.135 and 0.132. Job 596 is queued."
    assert c.stop(named, extra=WAITS) == ""
    mark = Path(c.project, ".ccage-session-done")
    mark.touch()
    assert c.stop(SAVED, autonomous=True) == ""                                     # nothing is left behind
    mark.unlink()
    c.typed()
    assert c.stop("0.135: shall I use it for the next one?", extra=WAITS) == ""     # just asked, and here
    Path(c.project, "plan.md").write_text(plan.replace("owner (names the next one)", "job 596"))
    assert c.stop("Shall I use it for the next one?", extra=WAITS) == ""            # the same while its own batch has a job
    Path(c.project, "plan.md").write_text(plan + "- [ ] 0.144 The move\n")
    assert "a later batch has work: 0.144." in c.stop("0.135 is with you.", extra=WAITS)
    assert "later=0.132(waits),0.144" in c.last_log()


TWO = "- Batch 1, own: 0.1.\n- Batch 2, later: 0.2, 0.3, 0.4. Result: x.\n"
OWN_WAITS = "- [ ] 0.1 Run\n  Carrier: job 596\n"
OWNERS = "- [ ] 0.2 Pick it\n  Carrier: owner\n"


@pytest.mark.parametrize("plan, work", [
    (TWO + OWN_WAITS + OWNERS, ""),
    (TWO + "- [ ] 0.1 Build the thing\n" + OWNERS, "0.1"),
    (TWO.replace("0.1", "the cleanup of the notes") + OWNERS, "batch 1"),
    (TWO + "- Batch 3, notes: the cleanup of the folder.\n" + OWN_WAITS + OWNERS, "batch 3"),
    (TWO + OWN_WAITS + OWNERS + "- [ ] 0.9 In no batch\n", "0.9"),
    (TWO + OWN_WAITS + OWNERS + "- [ ] 0.3 Read it\n  Carrier: job 77\n", "0.3"),                  # unwatched: it may have ended
    (TWO + OWN_WAITS + OWNERS + "- [ ] 0.3 Build\n- [ ] 0.4 Post 0.3\n  Carrier: after 0.3\n", "0.3, 0.4"),
    (TWO + OWN_WAITS + OWNERS + "- [x] 0.0 In\n- [ ] 0.3 Build on 0.0\n  Carrier: after 0.0, owner\n", "0.3"),
    (TWO + OWN_WAITS + OWNERS + "- [ ] 0.3 Report\n  - [x] (a) which format\n    Carrier: owner\n", "0.3"),
    (TWO + OWN_WAITS + OWNERS + "- [ ] 0.2 as picked, built\n", "0.2"),                             # one id, two items
])
def test_final_is_refused_over_whatever_can_be_worked(tmp_path, plan, work):
    c = cage(tmp_path, plan, began=plan)
    Path(c.project, ".ccage-session-done").touch()
    reason = c.stop(SAVED, extra=WAITS, autonomous=True)
    assert f"there is still work to do: {work}." in reason if work else reason == ""


def test_later_items_are_named_only_where_the_session_was_stopped_before(tmp_path):
    many = "".join(f"- [ ] 0.{n} Pick {n}\n  Carrier: owner\n" for n in range(2, 14))
    plan = "- Batch 1, own: 0.1.\n- Batch 2, later: 0.2-0.13. Result: x.\n" + OWN_WAITS + many
    c = cage(tmp_path, plan, began=plan)
    reason = c.stop("All quiet.", extra=WAITS)
    assert reason.count("does not name it to them") == 12 and "/checkpoint" not in reason           # all in one go
    assert "0.13: Pick 13" in reason and " more" not in reason
    reason = c.stop("Next, I'll write the summary.", extra=WAITS)                                   # its own word first
    assert reason and "does not name it to them" not in reason
    soon = time.strftime("job 596 (ends %Y-%m-%dT%H:%M:%SZ)", time.gmtime(time.time() + 480))
    Path(c.project, "plan.md").write_text(plan.replace("job 596", soon))
    assert c.stop("Job 596 is running.", extra=WAITS) == ""                                         # read here in 8 minutes
    Path(c.project, "plan.md").write_text(plan.replace("job 596", "agent build"))
    assert c.stop("Waiting on build, which must return its diff.", extra=WORKER) == ""
    c = new_cage(tmp_path / "moved", plan="- Batch 2, later: 0.2.\n- Batch 1, own: 0.1.\n" + OWNERS + OWNERS.replace("0.2", "0.1"))
    start(c, "- Batch 1, own: 0.1.\n" + OWNERS.replace("0.2", "0.1"))
    reason = c.stop("Here is the answer to your question.")                    # the plan moved on without this session
    assert "write `0.1`" in reason and "0.2" not in reason


def test_a_batch_in_hand_that_names_no_item_is_worked_on(tmp_path):
    plan = "- Batch 22, the fast loss: 0.123.\n- Batch 23, demo: 0.83.\n- [ ] PARKED, D797: 0.123 Route B\n- [ ] 0.83 The demo\n"
    c = cage(tmp_path, plan, began=plan)
    assert "Batch 22, this session's, is not marked finished" in c.stop("The first half is written.")
    assert "Batch 22" not in c.stop("Waiting on the build, which must return its diff.", extra=WORKER)
    assert c.stop(SAVED) == ""


def test_what_a_waiting_batch_does_not_hide(tmp_path):
    plan = "- Batch 1, form: 1.1.\n- Batch 2, demo: 2.1.\n- [ ] 1.1 Form\n  Carrier: %s\n- [ ] 2.1 Demo\n"
    c = cage(tmp_path, plan % "agent builder", began=plan % "agent builder")
    idle = {"id": "t1", "name": "builder", "type": "teammate", "status": "running"}
    assert "1.1: Form" in c.stop("Built.", extra={"background_tasks": [idle]})                 # it carries nothing any more
    Path(c.project, "plan.md").write_text(plan % "job 596")
    assert "Batch 1, this session's, only waits" in c.stop("Next, I'll start the demo.", extra=WAITS)
    made = {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "content": "Task #1 created"}]}}
    c.append(made)                                              # those words in another tool's output are no task
    c.tool_call()
    assert "still open" not in c.stop("The form is filled in.", extra=WAITS)
    c.append({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t1", "name": "TaskCreate", "input": {}}]}})
    c.append(made)
    c.tool_call()
    assert "1 task(s) still open" in c.stop("The form is filled in.", extra=WAITS)


def test_the_owner_who_was_just_asked_is_waited_for(tmp_path):
    plan = "- Batch 1, form: 1.1.\n- Batch 2, demo: 2.1.\n- [ ] 1.1 Form\n  Carrier: owner\n- [ ] 2.1 Demo\n"
    c = cage(tmp_path, plan, began=plan)
    assert "only waits (1.1:owner)" in c.stop("1.1: shall I send it?")
    c.typed()
    assert c.stop("1.1: shall I send it?") == ""


def test_a_final_checkpoint_does_not_end_a_pile_with_work_left(tmp_path):
    plan = "- Batch 1 DONE, form: 1.1.\n- Batch 2, demo: 2.1.\n- [x] 1.1 Form\n- [ ] 2.1 Demo\n"
    c = cage(tmp_path, plan, began=plan.replace(" DONE", "").replace("[x]", "[ ]"))
    mark = Path(c.project, ".ccage-session-done")
    mark.touch()
    assert "run a plain /checkpoint" in c.stop(SAVED, autonomous=True)
    Path(c.project, "plan.md").write_text(plan + "  Carrier: owner\n")
    assert c.stop(SAVED, autonomous=True) == ""                                     # what waits for the owner is no work left
    mark.unlink()
    Path(c.project, "plan.md").write_text(plan)
    assert c.stop(SAVED, autonomous=True) == ""


def test_a_plan_moved_on_by_another_session_does_not_send_this_one_away(tmp_path):
    own = BATCH_16.replace("0.124", "0.124, 0.125") + ITEMS + "- [ ] 0.125 Its example\n  Carrier: job 596\n"
    c = new_cage(tmp_path, plan=BATCH_17 + own, watch_out=WATCH_HEADER + watch_row("596"))
    start(c, own)
    assert c.stop("Here is the answer to your question.", extra=WAITS) == ""
    assert "This session's was batch 16" in c.stop("Done.", extra=WAITS, autonomous=True)      # nobody here: it follows


def test_a_session_in_a_worktree_is_still_read(tmp_path):
    c = cage(tmp_path, BATCH_17 + BATCH_16 + ITEMS, began=BATCH_16 + ITEMS)
    moved = Path(c.transcript).parent.with_name(Path(c.transcript).parent.name + "--claude-worktrees-x")
    shutil.move(Path(c.transcript).parent, moved)              # what EnterWorktree does
    assert "This session's was batch 16" in c.stop("On to JUPITER.")


@pytest.mark.parametrize("lines", ["", "- Batch 9, second stage: the network of today (5, 9, 17 values).\n- Batch 3, the paper: 150 sets.\n"])
def test_a_prose_list_and_no_list_are_judged_as_before(tmp_path, lines):
    c = cage(tmp_path, lines + ITEMS, began=lines + ITEMS)
    reason = c.stop("Done for now.", extra=WAITS)
    assert "4 open item(s)" in reason and "DO NOW: work them." in reason and "batch" not in reason


def test_session_start_names_the_batch_and_keeps_a_resumed_sessions_own(tmp_path):
    c = new_cage(tmp_path, plan=ITEMS)
    assert "CURRENT BATCH" not in start(c, ITEMS)
    out = start(c, BATCH_17 + ITEMS)
    assert "CURRENT BATCH (fact, plan.md; 1 batches): Batch 17" in out and "does not say the one result" in out
    start(c, BATCH_16 + ITEMS)                                  # the same conversation again, after a compaction
    plan = os.path.join(os.path.realpath(c.project), "plan.md")
    assert ccage_batches.session_batch(os.path.join(c.cfg, "stop_guard_state"), SESSION) == (plan, "17")
    Path(c.project, "RESUME.md").write_text("### Plan\n- plan.md\n\n## State\n- Batch 4, code leftovers: step 6.\n")
    assert "CURRENT BATCH (fact, RESUME.md; 1 batches): Batch 4" in start(c, ITEMS)
    Path(c.project, "RESUME.md").write_text("### Plan\n- plan.md\n\n### Done (do not redo)\n- Batch 7, `622881b7`: rows out.\n")
    assert "BATCH" not in start(c, ITEMS)


def test_documents_that_are_gone_take_no_place(tmp_path):
    c = cage(tmp_path, BATCH_17 + ITEMS)
    Path(c.project, "RESUME.md").write_text("### Plan\n" + "".join(f"- gone{n}.md\n" for n in range(6)) + "- plan.md\n")
    assert "work them" in c.stop("Done.", extra=WAITS)


BOXES = "".join(f"- [{m}] {i} text\n" for m, i in [("x", "A1"), ("x", "A2"), (" ", "B1"), (" ", "B2"), (" ", "B3"), (" ", "0.5"), (" ", "0.05")])


@pytest.mark.parametrize("lines, name, ids", [
    ("- Batch 19b, the node's upgrade (01:00 UTC 22 Dec): B1, first of all.", "19b", "B1"),           # a small letter
    ("- Batch size: 64\n- Batch 1 note, 17 Dec: B2.\n- Batch C, cleanup: B1.", "C", "B1"),             # not batch lines
    ("- Batch 1, handover: A1-A2.\n- Batch 2, evidence: B1 to B3.", "2", "B1 B2 B3"),                  # ticked; ranges
    ("- Batch 3, data: DONE 21 Dec, B1.\n- Batch 4, x: B2 (DONE), B3.", "4", "B2 B3"),                 # DONE: head, first word
    ("- Batch 18, x (21 Dec 22:03 UTC) DONE: B1.\n- Batch 19, y (22:10, once 18 is DONE): B2.", "19", "B2"),
    ("- Batch 24, wind: B1, after job 596's read (B2) and B3.\n", "24", "B1"),                                 # what it waits for
    ("- Batch 5, wrapped: the first line has no id,\n  the second B1. Validation: B2.\n", "5", "B1"),
    ("- Batch 6, near: 0.5.", "6", "0.5"),
    ("### Done (do not redo)\n- Batch 1, x: B1.\n## Session 2026-12-22 (late)\n### Next\n- Batch 2, y: B2.\n## State\n- Batch 3, z: B3.",
     "3", "B3"),                                                                                       # records of past work
    ("## Done when all hold\n- Batch 1, x: B1.", "1", "B1"),
    ("- Batch 7, sign-in: 8 routes.\n- [ ] Batch 7, sign-in over the store.\n- [ ] Batch 8, live.", "7", "7"),     # its own box
])
def test_reading_batch_lines(lines, name, ids):
    pile = ccage_batches.pile_of("plan.md", lines + "\n\n" + BOXES)
    assert (pile.current.name, " ".join(b["id"] for b in pile.current.items)) == (name, ids)

"""Stop guard, plan-state check: every open box in the governing plan is worked or CARRIED.

Built 2026-11-28 from that day's real stop shapes (rule-history.md, "The idle guard checks
the plan's state"). Each test names the shape it reproduces. Run:
    python3 -m pytest tests/test_stop_guard_state.py -q
A mutation check runs the same file against a broken copy of the guard by setting
STOPGUARD_UNDER_TEST to its path.
"""
import json
import os
import re
import subprocess
import tempfile

import pytest

# The repo's own copy (install.sh copies it over ~/.claude/hooks); a mutation check points
# STOPGUARD_UNDER_TEST at a broken copy instead.
GUARD = os.environ.get("STOPGUARD_UNDER_TEST") or os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "share", "hooks",
    "stop_continuation_guard.sh")
SESSION = "s-state"
SHOWN_LIMIT = 8        # fact: the guard's default MAX_UNCARRIED_SHOWN
TEXT_LIMIT = 70        # fact: the guard's default UNCARRIED_TEXT_CHARS
UNRELATED_QUESTION = "Separately: shall I add the cover letter to the job application?"

WAIT_CMD = ("while true; do sacct -X -n -j 8946070 -o State | grep -qE RUNNING || break; "
            "sl" "eep 60; done")

WATCH_HEADER = "id                 pid      age     left  condition\n"


def watch_row(job, pid="3038722"):
    return ("6a1fdf5e1dbc %9s    2052s   84347s  out=$(ssh -n host \"sacct -X -n -j %s -o State\")"
            " && [ -n \"$out\" ]\n" % (pid, job))


PLAN = """# Work list

- [ ] 1.1 Rerun the latent job
  Carrier: job 8946070
- [ ] 2.3 Likelihood audit at scale. Done when: the table is written.
  Carrier: job 8946070
  - [x] (a) inventory
  - [ ] (c) one-node timing, 5 cumulative arms
    Carrier: job 8946070
  - [ ] (d) one 8-node run of the best stack
"""


class Cage:
    """One throwaway config dir + project, kept across calls so counters persist."""

    def __init__(self, tmp, plan=PLAN, watch_out="no watchers armed\n", with_stub=True):
        self.tmp = str(tmp)
        self.cfg = os.path.join(self.tmp, "cfg")
        self.project = os.path.join(self.tmp, "proj")
        os.makedirs(self.cfg)
        os.makedirs(self.project)
        self.stub = os.path.join(self.tmp, "bin")
        os.makedirs(self.stub)
        if with_stub:
            w = os.path.join(self.stub, "ccage-watch")
            with open(w, "w") as f:
                f.write("#!/bin/sh\ncat \"%s\"\n" % os.path.join(self.tmp, "watch.out"))
            os.chmod(w, 0o755)
        with open(os.path.join(self.tmp, "watch.out"), "w") as f:
            f.write(watch_out)
        if watch_out.startswith(WATCH_HEADER) and "DEAD" not in watch_out:
            # The real tool keeps one file a watcher in <config>/watch/ (ccage-watch watch_dir).
            os.makedirs(os.path.join(self.cfg, "watch"))
            with open(os.path.join(self.cfg, "watch", "6a1fdf5e1dbc.json"), "w") as f:
                f.write("{}")
        with open(os.path.join(self.project, "plan.md"), "w") as f:
            f.write(plan)
        with open(os.path.join(self.project, "RESUME.md"), "w") as f:
            f.write("# R\n\n### Plan\n- `plan.md` the list\n\n### Next\n- x\n")
        slug = re.sub(r"[^A-Za-z0-9]", "-", self.project)
        self.transcript = os.path.join(self.cfg, "projects", slug, SESSION + ".jsonl")
        os.makedirs(os.path.dirname(self.transcript))
        self.append({"type": "user", "message": {"content": "hello"}})
        self.log = os.path.join(self.cfg, "stop_continuation_guard.log")

    def append(self, row):
        with open(self.transcript, "a") as f:
            f.write(json.dumps(row) + "\n")

    def waiter(self, cmd, *, tid="bwait1", ended=False):
        """A background shell task as the harness records it (2.1.332): the launch in the
        transcript, its output under the process's FIRST id, not CLAUDE_CODE_SESSION_ID
        (measured 28 Nov: ae7f81e9/tasks while the variable read b72af06b)."""
        tasks = os.path.join(self.tmp, "claude-%d" % os.getuid(), "first-launch-id", "tasks")
        os.makedirs(tasks, exist_ok=True)
        out = os.path.join(tasks, tid + ".output")
        with open(out, "w") as f:
            f.write("23:28 waiting\n[exited with code 0]\n" if ended else "")
        tu = "toolu_" + tid
        self.append({"type": "assistant", "message": {"content": [
            {"type": "tool_use", "id": tu, "name": "Bash",
             "input": {"command": cmd, "run_in_background": True}}]}})
        self.append({"type": "user", "message": {"content": [
            {"type": "tool_result", "tool_use_id": tu,
             "content": "Command running in background with ID: %s. Output is being written "
                        "to: %s. You will be notified when it completes." % (tid, out)}]}})
        return out

    def checked(self):
        """The independent check of a checkpoint was asked for already (tests/test_check.py has that one)."""
        os.makedirs(os.path.join(self.cfg, "stop_guard_state"), exist_ok=True)
        open(os.path.join(self.cfg, "stop_guard_state", SESSION + ".checkasked"), "w").close()

    def typed(self):
        """The owner types into the session now: trigger 7 (FINAL_DUE, a stop with only jobs left and no
        --final) stands down for an owner mid-conversation, so the carrier checks below stay the subject."""
        import datetime
        self.append({"type": "user", "origin": {"kind": "human"},
                     "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                     "message": {"content": "continue"}})

    def tool_call(self):
        self.append({"type": "assistant", "message": {"content": [
            {"type": "tool_use", "name": "Bash", "input": {"command": "true"}}]}})

    def stop(self, msg, *, autonomous=False, extra=None, path_only_stub=False):
        env = dict(os.environ)
        env.update(CLAUDE_CONFIG_DIR=self.cfg, CLAUDE_PROJECT_DIR=self.project,
                   TMPDIR=self.tmp, CCLAUDE_STOPGUARD_MODE="enforce",
                   CLAUDE_CODE_SESSION_ID=SESSION)
        env["PATH"] = (self.stub + os.pathsep + "/usr/bin:/bin") if path_only_stub \
            else self.stub + os.pathsep + env.get("PATH", "")
        env.pop("CCAGE_AUTONOMOUS", None)
        env.pop("CCAGE_SLOT", None)
        if autonomous:
            env["CCAGE_AUTONOMOUS"] = "1"
        payload = {"session_id": SESSION, "cwd": self.project, "last_assistant_message": msg}
        payload.update(extra or {})
        r = subprocess.run(["bash", GUARD], input=json.dumps(payload), capture_output=True,
                           text=True, env=env)
        return r.stderr if r.returncode == 2 else ""  # 2: the guard's refusal, the reason on stderr

    def last_log(self):
        return open(self.log).read().splitlines()[-1]


def new_cage(tmp_path, **kw):
    return Cage(tmp_path, **kw)


# (1) attended; the reply tags every item running and asks an UNRELATED question (the
# 20:11:52 allow that cleared 14 open items).
def test_unrelated_question_does_not_clear_uncarried_item(tmp_path):
    c = new_cage(tmp_path, watch_out=WATCH_HEADER + watch_row("8946070"))
    c.waiter(WAIT_CMD)
    reason = c.stop("1.1 [running 8946070]; 2.3 (c) [running 8946070]; 2.3 (d) [running]\n"
                    + UNRELATED_QUESTION)
    assert "2.3 (d): " in reason
    assert "1.1:" not in reason and "2.3 (c)" not in reason
    assert "uncarried=2.3 (d)" in c.last_log() or "uncarried=2.3" in c.last_log()


# (2) stop_hook_active is set because ANOTHER hook blocked the previous stop (20:00:40 and
# 20:12:00 allowed through unchecked).
def test_stop_hook_active_is_logged_not_obeyed(tmp_path):
    c = new_cage(tmp_path, watch_out=WATCH_HEADER + watch_row("8946070"))
    reason = c.stop("Waiting on jobs.", extra={"stop_hook_active": True})
    assert "2.3 (d)" in reason
    assert "stop_hook_active=1" in c.last_log()


# (3) every box carried: an armed watcher id, a live agent, an `after` chain.
def test_all_carried_allows_and_logs_carriers(tmp_path):
    plan = """- [ ] 1.1 A job
  Carrier: job 8946070
- [ ] 1.2 Worker item
  Carrier: agent layout-choice-build
- [ ] 1.3 Next after 1.2
  Carrier: after 1.2
- [ ] 1.4 Several tokens, one live
  Carrier: job 999, agent layout-choice-build
"""
    c = new_cage(tmp_path, plan=plan, watch_out=WATCH_HEADER + watch_row("8946070"))
    c.waiter(WAIT_CMD)
    bg = [{"id": "a1", "type": "subagent", "status": "running",
           "name": "layout-choice-build", "description": "layout"},
          {"id": "bwait1", "type": "shell", "status": "running", "description": "wait"}]
    reason = c.stop("Waiting on the jobs.", extra={"background_tasks": bg})
    line = c.last_log()
    assert reason == ""
    assert "DECISION=allow" in line and "uncarried=-" in line
    assert "1.1:job_8946070" in line and "1.2:agent_layout-choice-build" in line
    assert "1.3:after_1.2" in line and "1.4:agent_layout-choice-build" in line


# (4) `after 2.3` where 2.3 is ticked: the blocker closed, so the item is workable.
def test_after_a_ticked_item_is_uncarried(tmp_path):
    # The ticked blocker still carries a stale Carrier line: ticked means workable, regardless.
    plan = ("- [x] 2.3 Audit\n  Carrier: job 8946070\n"
            "- [ ] 2.4 Rayleigh-Benard training\n  Carrier: after 2.3\n")
    c = new_cage(tmp_path, plan=plan, watch_out=WATCH_HEADER + watch_row("8946070"))
    assert "2.4: " in c.stop("Done with 2.3.")


def test_after_chain_cycle_and_uncarried_blocker(tmp_path):
    cyc = "- [ ] 1.1 A\n  Carrier: after 1.2\n- [ ] 1.2 B\n  Carrier: after 1.1\n"
    assert "1.1: " in new_cage(tmp_path / "a", plan=cyc).stop("x")
    chain = "- [ ] 1.1 A\n  Carrier: after 1.2\n- [ ] 1.2 B\n"
    r = new_cage(tmp_path / "b", plan=chain).stop("x")
    assert "1.1: " in r and "1.2: " in r


# (5) `job <id>` whose watcher is gone (the job ended).
def test_job_without_armed_watcher_is_uncarried(tmp_path):
    plan = "- [ ] 1.1 A job\n  Carrier: job 8946070\n"
    c = new_cage(tmp_path / "a", plan=plan)                       # "no watchers armed"
    assert "1.1: " in c.stop("Waiting.")
    dead = WATCH_HEADER + watch_row("8946070", pid="DEAD")
    assert "1.1: " in new_cage(tmp_path / "b", plan=plan, watch_out=dead).stop("Waiting.")
    other = WATCH_HEADER + watch_row("89460700")                  # a longer id is not a match
    assert "1.1: " in new_cage(tmp_path / "c", plan=plan, watch_out=other).stop("Waiting.")


def test_unreadable_watchers_do_not_manufacture_a_block(tmp_path):
    plan = "- [ ] 1.1 A job\n  Carrier: job 8946070\n"
    c = new_cage(tmp_path, plan=plan, with_stub=False)
    assert "1.1: " in c.stop("Waiting.", path_only_stub=True)    # no waiter: nothing wakes us
    c.waiter(WAIT_CMD)
    c.typed()
    assert c.stop("Waiting.", path_only_stub=True) == ""


# A cache refresh asks for "ok" alone, which names no item (24 Dec 2026: two refreshes, two long replies on top).
def test_a_cache_refresh_ends_with_its_ok_and_nothing_else_does(tmp_path):
    c = new_cage(tmp_path, plan="- [ ] 1.1 A choice\n  Carrier: owner\n")
    ping = {"type": "user", "origin": {"kind": "human"}, "message": {
        "content": "[keep-warm] Automated cache refresh while you are away. Reply with only: ok"}}
    ok = {"type": "assistant", "message": {"content": [{"type": "text", "text": "ok"}]}}
    c.append(ping)
    c.append(ok)
    assert c.stop("ok") == ""
    assert "DECISION=allow path=cache-refresh" in c.last_log()
    for then in (c.tool_call, c.typed,
                 lambda: c.append({"type": "attachment", "attachment": {
                     "type": "queued_command", "prompt": "and the paper?", "origin": {"kind": "human"}}})):
        c.append(ping)
        then()
        c.append(ok)
        assert "1.1: " in c.stop("ok")
        c.tool_call()                       # its own counter starts again


# (6) anti-loop by this guard's own counter, reset by real work.
def test_yields_after_max_blocks_with_no_tool_call(tmp_path):
    plan = "- [ ] 1.1 Workable item\n"
    c = new_cage(tmp_path, plan=plan)
    got = [bool(c.stop("Waiting.", autonomous=True)) for _ in range(5)]
    assert got == [True, True, True, False, False]
    assert "yield-after-max-blocks" in c.last_log()
    c2 = new_cage(tmp_path / "att", plan=plan)
    got = [bool(c2.stop("Waiting.")) for _ in range(4)]
    assert got == [True, True, False, False]


def test_a_tool_call_between_blocks_resets_the_streak(tmp_path):
    c = new_cage(tmp_path, plan="- [ ] 1.1 Workable item\n")
    assert c.stop("Waiting.") and c.stop("Waiting.")              # attended limit reached
    c.tool_call()                                                 # real work happened
    assert c.stop("Waiting.")                                     # blocks again
    assert c.stop("Waiting.")
    assert not c.stop("Waiting.")                                 # no work between: yields


# (7) the owner carrier needs the item's own id in the reply, and no question: demanding one made
# sessions question an owner who was away (21 Dec 2026).
def test_owner_carrier_needs_the_id_and_no_question(tmp_path):
    plan = "- [ ] 2.2 Pick the window\n  Carrier: owner\n"
    listed = "For your return: 2.2, the window. I recommend 30 days."
    allowed = [(plan, listed), (plan, "Which window for 2.2?"),
               (plan.replace("owner", "Owner"), "Everything is done. " + listed),   # no false claim
               (plan.replace("2.2", "3"), "For your return: item 3, the window."),
               (plan.replace("owner", "owner (parked, D585: their word)"), listed)]
    for n, (text, reply) in enumerate(allowed):
        c = new_cage(tmp_path / ("allowed%d" % n), plan=text)
        assert c.stop(reply, autonomous=True) == "", reply
        assert re.search(r"carried=(2\.2|3):owner", c.last_log(), re.I)
    c = new_cage(tmp_path / "bare", plan=plan.replace("2.2", "3"))   # a bare number is in most replies
    assert "3: " in c.stop("All tasks are complete. 3 commits made.", autonomous=True)
    for n, reply in enumerate((UNRELATED_QUESTION, "All quiet.", "Which window for 12.2 or 2.25?")):
        c = new_cage(tmp_path / ("refused%d" % n), plan=plan)
        reason = c.stop(reply, autonomous=True)
        assert "2.2: " in reason and "a question only if they are here" in reason, reply


# (8) a nested box is judged on its own block (id `<parent> (x)`).
def test_nested_box_is_judged_on_its_own_block(tmp_path):
    c = new_cage(tmp_path, watch_out=WATCH_HEADER + watch_row("8946070"))
    c.waiter(WAIT_CMD)
    reason = c.stop("Waiting.")
    assert "2.3 (d): (d) one 8-node run" in reason
    assert "1 open item(s)" in reason                              # (c) and both parents carried
    line = c.last_log()
    assert line.endswith("uncarried=2.3 (d)")
    assert "2.3 (c):job_8946070" in line


# (9) DEFERRED is exempt only when its own line cites a ruling.
def test_deferred_item_needs_a_ruling_to_be_exempt(tmp_path):
    # DEFERRED_ITEM is anchored at the head of the item, so the marker leads the line.
    plan = "- [ ] DEFERRED until the window opens (D489)\n"
    assert new_cage(tmp_path / "a", plan=plan).stop("Waiting.") == ""
    plan = "- [ ] DEFERRED until the window opens\n"
    assert "DEFERRED until" in new_cage(tmp_path / "b", plan=plan).stop("Waiting.")


# F. unstructured plan, and an unticked-free plan, stay unjudged; the reason hides every
# silencing switch.
def test_no_checkboxes_and_all_ticked_allow(tmp_path):
    assert new_cage(tmp_path / "a", plan="Just prose.\n").stop("Waiting.") == ""
    assert new_cage(tmp_path / "b", plan="- [x] 1.1 done\n").stop("Waiting.") == ""


def test_reason_lists_at_most_eight_and_names_no_bypass(tmp_path):
    plan = "".join("- [ ] 1.%d Item number %d with a long enough title to be cut off "
                   "somewhere past seventy characters\n" % (i, i) for i in range(1, 13))
    reason = new_cage(tmp_path, plan=plan).stop("Waiting.")
    assert reason.count("\n  1.") == SHOWN_LIMIT and "and 4 more" in reason
    title = "Item number 1 with a long enough title to be cut off somewhere past seventy"
    assert "  1.1: " + title[:TEXT_LIMIT] in reason
    assert "  1.1: " + title[:TEXT_LIMIT + 1] not in reason
    for word in ("CCLAUDE", "CCAGE_", "MODE", "export ", "environment"):
        assert word not in reason


def test_attended_by_typed_turn_still_judges(tmp_path):
    """A recent human-typed turn lowers the block limit; it does not switch the guard off."""
    c = new_cage(tmp_path, plan="- [ ] 1.1 Workable\n")
    import datetime
    c.append({"type": "user", "origin": {"kind": "human"},
              "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
              "message": {"content": "continue"}})
    got = [bool(c.stop("Waiting.", autonomous=True)) for _ in range(3)]
    assert got == [True, True, False]


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-q"]))


# (10) a worker is an agent-team teammate: the payload lists it with no running status
# (28 Nov: kinds=teammate:3, two finished). Its transcript on disk says whether it works.
def test_agent_carrier_is_judged_from_the_worker_transcript(tmp_path):
    plan = "- [ ] 1.11 Layout build\n  Carrier: agent layout-choice-build\n"
    c = new_cage(tmp_path, plan=plan)
    sub = os.path.join(os.path.dirname(c.transcript), SESSION, "subagents")
    os.makedirs(sub)
    stem = os.path.join(sub, "agent-alayout-choice-build-93a002ddbfc75bda")
    with open(stem + ".meta.json", "w") as f:
        json.dump({"name": "layout-choice-build", "taskKind": "in_process_teammate"}, f)
    teammate = [{"id": "t1", "type": "teammate", "description": "Build layout start-up choice"}]

    def last_row(row):
        with open(stem + ".jsonl", "w") as f:
            f.write(json.dumps({"type": "user", "message": {"role": "user"}}) + "\n")
            f.write(json.dumps(row) + "\n")

    last_row({"type": "api-request"})                          # mid-request: working
    assert c.stop("Waiting on the worker.", extra={"background_tasks": teammate}) == ""
    assert "1.11:agent_layout-choice-build" in c.last_log()
    last_row({"type": "assistant", "message": {"role": "assistant", "stop_reason": "end_turn",
                                               "content": [{"type": "text", "text": "Done."}]}})
    assert "1.11: " in c.stop("Waiting on the worker.", extra={"background_tasks": teammate})
    # Other ends of a turn (measured 18 Dec 2026): a refusal, a stop sequence, and a worker stopped by TaskStop,
    # whose last row is its rejected tool call. A rule's refusal does not end it: the worker carries on.
    for row in ({"type": "assistant", "message": {"role": "assistant", "stop_reason": "refusal", "content": []}},
                {"type": "assistant", "message": {"role": "assistant", "stop_reason": "stop_sequence", "content": []}},
                {"type": "user", "toolDenialKind": "user-rejected", "message": {"role": "user", "content": []}}):
        last_row(row)
        c.tool_call()                                          # each stop judged afresh, not yielded on a streak
        assert "1.11: " in c.stop("Waiting on the worker.", extra={"background_tasks": teammate}), row
    last_row({"type": "user", "toolDenialKind": "permission-rule", "message": {"role": "user", "content": []}})
    assert c.stop("Waiting on the worker.", extra={"background_tasks": teammate}) == ""
    last_row({"type": "api-request"})
    before_clear = os.path.join(os.path.dirname(c.transcript), "s-before-clear", "subagents")
    os.makedirs(before_clear)                                  # after /clear the meta stays in the old folder
    os.rename(stem + ".meta.json", os.path.join(before_clear, os.path.basename(stem) + ".meta.json"))
    c.tool_call()
    assert c.stop("Waiting on the worker.", extra={"background_tasks": teammate}) == ""
    assert "1.11:agent_layout-choice-build" in c.last_log()
    old = 1_000_000_000
    os.utime(stem + ".jsonl", (old, old))                      # a worker that died stops writing
    assert "1.11: " in c.stop("Waiting on the worker.", extra={"background_tasks": teammate})


# (11) the auto-checkpoint's hand-over: RESUME just written and the reply ends CHECKPOINTED.
# ccage-auto clears and resumes from RESUME at once, so the items are carried (28 Nov ~21:05).
def test_checkpoint_handover_is_allowed_only_with_a_fresh_resume(tmp_path):
    c = new_cage(tmp_path)
    c.checked()
    assert c.stop("RESUME updated.\n\nCHECKPOINTED") == ""
    assert "path=checkpoint-handover" in c.last_log()
    old = 1_000_000_000
    os.utime(os.path.join(c.project, "RESUME.md"), (old, old))      # a stale RESUME: no hand-over
    assert "2.3 (d)" in c.stop("RESUME updated.\n\nCHECKPOINTED")
    os.utime(os.path.join(c.project, "RESUME.md"), None)
    assert "2.3 (d)" in c.stop("I will checkpoint later.")            # no token: judged as usual
    c = new_cage(tmp_path / "listed", plan="- [ ] 2.2 Pick the window\n  Carrier: owner\n")
    c.checked()
    worker = [{"id": "a1", "type": "subagent", "status": "running", "description": "build"}]
    assert c.stop("For your return: 2.2.\n\nCHECKPOINTED", extra={"background_tasks": worker}) == ""
    assert "path=checkpoint-handover" in c.last_log()


# (12) 28 Nov 22:08-23:09: jobs ended with watchers armed and nothing woke the session. A job
# carrier needs a live in-session waiter that names the job, found where the harness writes it.
def test_job_carrier_needs_a_live_in_session_waiter(tmp_path):
    plan = "- [ ] 1.1 A job\n  Carrier: job 8946070\n"
    watched = WATCH_HEADER + watch_row("8946070")
    c = new_cage(tmp_path / "none", plan=plan, watch_out=watched)
    reason = c.stop("Waiting.")
    assert "1.1: " in reason and "1.1: job 8946070 has no live in-session waiter" in reason
    assert "refused=nowaiter:8946070" in c.last_log()
    c = new_cage(tmp_path / "ended", plan=plan, watch_out=watched)
    c.waiter(WAIT_CMD, ended=True)
    assert "1.1: " in c.stop("Waiting.")
    c = new_cage(tmp_path / "other", plan=plan, watch_out=watched)
    c.waiter(WAIT_CMD.replace("8946070", "89460700"))              # a longer id is not a match
    assert "1.1: " in c.stop("Waiting.")
    c = new_cage(tmp_path / "live", plan=plan, watch_out=watched)
    out = c.waiter(WAIT_CMD)
    c.typed()
    assert c.stop("Waiting.") == ""
    assert "carried=1.1:job_8946070" in c.last_log() and "refused=-" in c.last_log()
    parked = json.load(open(os.path.join(c.cfg, "stop_guard_state", SESSION + ".parked")))
    assert [j["path"] for j in parked["jobs"]] == [out]             # the supervisor can read it
    c = new_cage(tmp_path / "unwatched", plan=plan)                 # a waiter alone is not enough
    c.waiter(WAIT_CMD)
    assert "1.1: " in c.stop("Waiting.")


# (12b) 22 Dec 2026: `Carrier: job 618` and an owner's item named by its content alone were refused without a word why.
@pytest.mark.parametrize(("carrier", "reply", "codes", "why"), [
    ("job 618", "Waiting.", "nowatcher:618;nowaiter:618", ("job 618 has no armed watcher", "job 618 has no live in-session waiter")),
    ("agent disk-b2 (sent today)", "Waiting.", "notrunning:disk-b2", ("no worker named disk-b2 is at work",)),
    ("owner", "[owner] The sign-in page: which of the two?", "unnamed:2", ("write `item 2` on its line",)),
    ("after 1", "Waiting.", "closed:2>1", ("'after 1' waits for an item that is ticked",)),
    ("after 9", "Waiting.", "noitem:2>9", ("'after 9' names no item of the plan",)),
    ("after 3", "Waiting.", "uncarried:2>3", ("'after 3' waits for an item that nothing carries itself",)),
    ("slurm 618, after 9", "Waiting.", "form:slurm_618;noitem:2>9", ("`slurm 618` is none of the forms", "'after 9' names no")),
    ("owner (paused, see chat)", "Waiting.", "unnamed:2", ("write `item 2`",)),
])
def test_a_refused_carrier_says_why(tmp_path, carrier, reply, codes, why):
    plan = "- [x] 1. The base\n- [ ] 2. The sign-in page, on 1, 3 and 9\n  Carrier: %s\n- [ ] 3. The rest\n" % carrier
    c = new_cage(tmp_path, plan=plan)
    reason = c.stop(reply, extra={"background_tasks": []})
    assert [w for w in why if "  2: " not in reason or w not in reason] == []
    assert "refused=%s " % codes in c.last_log()


def test_the_log_names_the_refusal_that_was_given(tmp_path):
    """22 Dec 2026 03:27:51: a reply that waited for its worker was refused for a job without a watcher, logged as AGENTS_IDLE."""
    c = new_cage(tmp_path, plan="- [x] 1. Done\n")
    running = [{"id": "a1", "type": "subagent", "status": "running"}, {"id": "b1", "type": "shell", "status": "running"}]
    reason = c.stop("Waiting on the reader, which must return its verdict.", extra={"background_tasks": running})
    assert "NO watcher is armed" in reason and "path=UNARMED_PROMISE" in c.last_log()


@pytest.mark.parametrize("command, held", [("sleep 60", False), ("sleep 60; curl -s host/result", True), ("sleep 7200", True)])
def test_the_minute_that_wakes_the_session_is_no_job(tmp_path, command, held):
    """What unanswered_message_guard.sh asks for before an answer to the owner."""
    c = new_cage(tmp_path, plan="- [x] 1. Done\n")
    running = [{"id": "b1", "type": "shell", "status": "running", "command": command}]
    assert ("NO watcher is armed" in c.stop("It is at 40%.", extra={"background_tasks": running})) == held


def test_payload_task_list_decides_waiter_liveness(tmp_path):
    plan = "- [ ] 1.1 A job\n  Carrier: job 8946070\n"
    c = new_cage(tmp_path, plan=plan, watch_out=WATCH_HEADER + watch_row("8946070"))
    c.waiter(WAIT_CMD)
    c.typed()
    shell = {"id": "bwait1", "type": "shell", "status": "running", "description": "wait"}
    assert c.stop("Waiting.", extra={"background_tasks": [shell]}) == ""
    mate = {"id": "t1", "type": "teammate", "description": "sacct 8946070"}
    assert "1.1: " in c.stop("Waiting.", extra={"background_tasks": [mate]})
    assert "1.1: " in c.stop("Waiting.", extra={"background_tasks": []})


# (13) 1.16 was workable from 20:47 but carried by 'after 1.6', which it never depended on.
def test_after_carrier_must_be_stated_in_the_item(tmp_path):
    watched = WATCH_HEADER + watch_row("8946070")
    plan = ("- [ ] 1.6 Latent rerun\n  Carrier: job 8946070\n"
            "- [ ] 1.16 CUDA graphs timing, unblocked since 8946805 read\n  Carrier: after 1.6\n")
    c = new_cage(tmp_path / "a", plan=plan, watch_out=watched)
    c.waiter(WAIT_CMD)
    reason = c.stop("Waiting.")
    assert "1.16: " in reason and "1.16: 'after 1.6' is not stated" in reason
    assert "refused=unstated:1.16>1.6" in c.last_log()
    stated = plan.replace("unblocked since 8946805 read", "timed on 1.6's rerun config")
    c = new_cage(tmp_path / "b", plan=stated, watch_out=watched)
    c.waiter(WAIT_CMD)
    c.typed()
    assert c.stop("Waiting.") == ""
    assert "1.16:after_1.6" in c.last_log()
    nested = ("- [ ] 2.3 Audit\n  Carrier: after 2.3 (d)\n"
              "  - [ ] (d) 8-node run\n    Carrier: job 8946070\n")
    c = new_cage(tmp_path / "c", plan=nested, watch_out=watched)
    c.waiter(WAIT_CMD)
    c.typed()
    assert c.stop("Waiting.") == ""
    # 2.3's own token is refused but its nested box carries it: no noise in another refusal.
    c = new_cage(tmp_path / "d", plan=nested + "- [ ] 9.9 Workable item\n", watch_out=watched)
    c.waiter(WAIT_CMD)
    reason = c.stop("Waiting.")
    assert "9.9: " in reason and "Carriers refused" not in reason
    assert "refused=-" in c.last_log()


# (12) 8 Dec 2026, owner yes: a working agent-team teammate feeds shape B (the root idling
# beside it), judged from its transcript; a finished teammate still blocks nothing (the
# 22 Nov false blocks: five idle teammates refused every stop).
def test_a_working_teammate_feeds_shape_b_and_an_idle_one_does_not(tmp_path):
    c = new_cage(tmp_path, plan="- [x] 1.1 done\n")
    sub = os.path.join(os.path.dirname(c.transcript), SESSION, "subagents")
    os.makedirs(sub)
    stem = os.path.join(sub, "agent-apart-v-ae318c84b5562cdb")
    with open(stem + ".meta.json", "w") as f:
        json.dump({"name": "part-v", "taskKind": "in_process_teammate"}, f)
    teammate = [{"id": "t1", "type": "teammate", "description": "Part V draft"}]

    def last_row(row):
        with open(stem + ".jsonl", "w") as f:
            f.write(json.dumps({"type": "user", "message": {"role": "user"}}) + "\n")
            f.write(json.dumps(row) + "\n")

    last_row({"type": "api-request"})                          # working
    reason = c.stop("Waiting.", autonomous=True, extra={"background_tasks": teammate})
    assert "still running" in reason
    assert "agents=1" in c.last_log()
    c.tool_call()
    last_row({"type": "assistant", "message": {"role": "assistant", "stop_reason": "end_turn",
                                               "content": [{"type": "text", "text": "Done."}]}})
    assert c.stop("Waiting.", autonomous=True, extra={"background_tasks": teammate}) == ""
    assert "agents=0" in c.last_log()

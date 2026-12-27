"""Tests for ccage-auto's prompt gate: one answer, for every kind of turn the
watcher injects, to "may this be typed now?".

The incident (2026-12-17): a deleted line left the watcher believing the user had
a half-typed message. `--say` and keep-warm waited on that belief with no limit and
no word to anyone, while every sender was told "typed within one poll"; messages
from three projects sat two hours. Every other injected turn (nudges, supervisor
pokes, the weekly floor, the resume prompt) never looked at the box and typed into
a real draft. Each behaviour below can break on its own, and each test was seen red
against a build with that behaviour removed (see the commit message).

bin/ccage-auto has no .py suffix, so it is loaded via the shared conftest.
"""
import io
import json
import os
import threading
import time
from pathlib import Path

import pytest

from conftest import load_ccage_auto

AUTO = load_ccage_auto("ccage_auto_gate")
Inject, Verdict, HoldReason = AUTO.Inject, AUTO.Verdict, AUTO.HoldReason

# The kinds that go ahead over a draft once the user has been quiet: the ones a
# session can overflow, strand or stall without, and a --say message, which another
# session is waiting on (2026-12-17: one sat two hours behind a deleted line). Pinned
# here as the decision the plan (plans/2026-12-17-say-delivery-hold.md) justifies,
# not read back from the code.
MUST_GO = {Inject.SAY, Inject.SOFT_NUDGE, Inject.KEEPWARM, Inject.HARD_NUDGE, Inject.STALL_NUDGE, Inject.WEEKLY_FLOOR, Inject.SUPERVISOR,
           Inject.CLEAR, Inject.RESUME, Inject.INIT}


@pytest.fixture(autouse=True)
def _hermetic_env(monkeypatch):
    """A developer may run this inside a live autonomous session, which exports its
    own CCAGE_AUTOCK_* settings (and a slot) into the child."""
    for name in list(os.environ):
        if name.startswith("CCAGE_AUTOCK_") or name == "CCAGE_SLOT":
            monkeypatch.delenv(name)
    monkeypatch.setattr(AUTO, "CLEAR_SETTLE", 0.0)


class Clock:
    def __init__(self, now=1_000_000.0):
        self.now = now

    def __call__(self):
        return self.now


class Rig:
    """A Watcher over temp dirs whose pty is a pipe, so what reaches the session
    can be read back byte for byte."""

    def __init__(self, tmp_path):
        self.cwd = tmp_path / "proj"
        self.cwd.mkdir()
        sdir = tmp_path / "cage" / "projects" / "slug"
        sdir.mkdir(parents=True)
        self.transcript = sdir / "session.jsonl"
        self.transcript.write_text('{"type":"assistant"}\n')
        self.rd, wr = os.pipe()
        os.set_blocking(self.rd, False)
        self.cfg = AUTO.Config([])
        self.cfg.validate()
        self.logs = []
        self.w = AUTO.Watcher(self.cfg, wr, threading.Lock(), str(self.cwd), str(sdir),
                              io.StringIO())
        self.w._log = self.logs.append
        self.prepped = []                                  # the caller's own work, run once the turn goes
        self.w._clean_input = lambda: self.prepped.append("clean_input")
        self.cfg.stash_settle_s = 0.0                     # the real pauses are not what is tested
        self.w._type = lambda text, **kw: AUTO.Watcher._type(self.w, text, **{**kw, "settle": 0})
        self.w.tui_ready.set()
        self.w.start_time = time.time() - 100_000

    def typed(self):
        """Every byte that reached the session since the last call."""
        try:
            return os.read(self.rd, 65536)
        except BlockingIOError:
            return b""

    def type_draft(self, quiet=False):
        """The user has unsent keystrokes; `quiet` means they stopped long ago."""
        self.w.gate.note_user_input(b"half a message")
        if quiet:
            self.w.gate.user_at -= self.cfg.draft_quiet_s + 1

    def clear_box(self):
        self.w.gate.note_user_input(b"\r")


@pytest.fixture
def rig(tmp_path):
    return Rig(tmp_path)


# ------------------------------------------------------------- the verdicts

@pytest.mark.parametrize("kind", list(Inject), ids=lambda k: k.value)
def test_verdict_for_every_kind_by_box_state(kind):
    """No draft: type. A draft the user is still typing: nobody types. A draft the
    user has left: only the kinds that must not wait stash it and go ahead, and
    never before the TUI is up (the stash key would reach a cooked terminal)."""
    cfg = AUTO.Config([])
    clock = Clock()
    gate = AUTO.PromptGate(cfg, "/nonexistent", lambda m: None, clock=clock)
    assert cfg.stash_kinds == MUST_GO
    assert gate.admit(kind) is Verdict.GO
    gate.note_user_input(b"half")
    assert gate.admit(kind) is Verdict.HOLD
    clock.now += cfg.draft_quiet_s + 1
    assert gate.admit(kind) is (Verdict.STASH if kind in MUST_GO else Verdict.HOLD)
    # The TUI not up: no stash key (it could reach a cooked terminal as XOFF); only
    # the kick-off goes unstashed, as before the gate, so a run never waits for ever.
    assert gate.admit(kind, ready=False) is (Verdict.GO if kind is Inject.INIT else Verdict.HOLD)
    gate.note_user_input(b"done\r")
    assert gate.admit(kind) is Verdict.GO


def test_terminal_reports_are_not_a_draft():
    """Focus and mouse reports, and the terminal's answers to Claude Code's queries
    (cursor position, device attributes, a mode report, the keyboard-protocol reply,
    an OSC colour reply, a DCS string), arrive on stdin with nobody typing. A real
    key (Up recalls history into the box) still is one."""
    gate = AUTO.PromptGate(AUTO.Config([]), "/nonexistent", lambda m: None)
    gate.note_user_input(b"\x1b[I\x1b[O\x1b[<64;10;5M\x1b[12;1R\x1b[?62;22c\x1b[>0;276;0c"
                         b"\x1b[?2026;2$y\x1b[?0u\x1b]11;rgb:0000/0000/0000\x07\x1bP>|xterm\x1b\\")
    assert gate.draft is False and gate.user_at == 0.0
    gate.note_user_input(b"\x1b[A")
    assert gate.draft is True


def test_only_a_bare_enter_submits_and_the_stash_is_followed():
    """Claude Code's newline keys keep the draft: Ctrl+J, backslash then Enter (two
    chunks, as typed), Alt/Shift+Enter (ESC CR). Ctrl+S stashes a draft (the box is
    empty, the stash held), restores it on an empty box, and a submit with a stash
    held brings it back into the box (MEASURED 2026-12-17)."""
    cfg = AUTO.Config([])
    clock = Clock()
    gate = AUTO.PromptGate(cfg, "/nonexistent", lambda m: None, clock=clock)
    for chunks in ([b"hello\n"], [b"line \\", b"\r"], [b"abc\x1b\r"]):
        gate.note_user_input(b"x\r")
        for c in chunks:
            gate.note_user_input(c)
        assert gate.draft is True, chunks
    gate.note_user_input(b"\r")
    assert (gate.draft, gate.stash) == (False, False)
    gate.note_user_input(b"draft")
    gate.note_user_input(b"\x13")                       # stashed: empty box, stash held
    assert (gate.draft, gate.stash) == (False, True)
    clock.now += cfg.draft_quiet_s + 1
    assert gate.admit(Inject.HARD_NUDGE) is Verdict.GO  # no stash key on an empty box: it would restore
    gate.injected_submit()                              # the submit brings the stash back
    assert (gate.draft, gate.stash) == (True, False)
    gate.note_user_input(b"\x13")                       # stashed again
    gate.note_user_input(b"another")                    # and a second draft typed
    clock.now += cfg.draft_quiet_s + 1
    assert gate.admit(Inject.HARD_NUDGE) is Verdict.HOLD  # a second stash would replace the first
    assert gate._held[Inject.HARD_NUDGE].reason is HoldReason.STASH_OCCUPIED
    gate.note_user_input(b"\r")                         # the user's own submit restores the stash
    assert (gate.draft, gate.stash) == (True, False)
    gate.note_user_input(b"\x13\x13")                   # stash, then restore
    assert (gate.draft, gate.stash) == (True, False)


def test_a_hand_stash_is_never_restored_and_submitted_by_the_watcher(rig):
    """The user stashed a draft and left: a turn that must go is typed with no stash
    key (a second Ctrl+S would restore the draft into the box, and the turn's Enter
    would submit it), and the gate then knows the draft is back in the box."""
    rig.type_draft()
    rig.w.gate.note_user_input(b"\x13")
    rig.w.gate.user_at -= rig.cfg.draft_quiet_s + 1
    assert rig.w._inject(Inject.SUPERVISOR, "poke")
    sent = rig.typed()
    assert AUTO.STASH_KEY not in sent and sent.startswith(b"poke")
    assert rig.w.gate.draft is True and rig.w.gate.stash is False


def test_a_keystroke_during_the_turn_abandons_it(rig):
    """The user started typing after the gate agreed (during the stash's settle or
    the caller's own preparation): the turn is not typed, so their new text is not
    submitted with it."""
    rig.type_draft(quiet=True)
    assert not rig.w._inject(Inject.SUPERVISOR, "poke",
                             prep=lambda: rig.w.gate.note_user_input(b"x"))
    assert b"poke" not in rig.typed()
    assert any("the user typed while it was being prepared" in m for m in rig.logs)


def test_settings_come_from_the_environment_and_a_bad_kind_is_named(monkeypatch):
    monkeypatch.setenv("CCAGE_AUTOCK_DRAFT_QUIET_S", "5")
    monkeypatch.setenv("CCAGE_AUTOCK_HOLD_ALERT_S", "60")
    monkeypatch.setenv("CCAGE_AUTOCK_HOLD_STALE_POLLS", "7")
    monkeypatch.setenv("CCAGE_AUTOCK_STASH_SETTLE_S", "0.1")
    monkeypatch.setenv("CCAGE_AUTOCK_STASH_KINDS", "say, hard_nudge,bogus,breaker")
    cfg = AUTO.Config([])
    assert (cfg.draft_quiet_s, cfg.hold_alert_s, cfg.hold_stale_polls, cfg.stash_settle_s) == (
        5.0, 60.0, 7, 0.1)
    assert cfg.stash_kinds == {Inject.SAY, Inject.HARD_NUDGE}
    warns = cfg.validate()
    assert any("'bogus' is not a kind that can stash" in w for w in warns)
    assert any("'breaker' is not a kind that can stash" in w for w in warns)
    # Values that crashed the watcher or --say (time.sleep, int(), a clock time) fall
    # back to the defaults with a warning, as every Config value does.
    for name, bad in (("DRAFT_QUIET_S", "nan"), ("STASH_SETTLE_S", "-1"),
                      ("HOLD_ALERT_S", "inf"), ("HOLD_STALE_POLLS", "1"), ("STASH_KINDS", " ")):
        monkeypatch.setenv("CCAGE_AUTOCK_" + name, bad)
    cfg = AUTO.Config([])
    assert (cfg.draft_quiet_s, cfg.stash_settle_s, cfg.hold_alert_s, cfg.hold_stale_polls) == (
        AUTO.DRAFT_QUIET_S, AUTO.STASH_SETTLE_S, AUTO.HOLD_ALERT_S, AUTO.HOLD_STALE_POLLS)
    assert cfg.stash_kinds == MUST_GO and len(cfg.gate_warns) == 5


# ------------------------------------------------------------- the hold file

def test_hold_file_names_what_is_held_and_goes_when_the_hold_ends(tmp_path):
    clock = Clock()
    logs = []
    cfg = AUTO.Config([])
    cfg.stash_kinds = cfg.stash_kinds - {Inject.SAY}     # a --say set to wait for Enter
    gate = AUTO.PromptGate(cfg, str(tmp_path), logs.append, clock=clock)
    gate.note_user_input(b"x")
    assert gate.admit(Inject.SAY) is Verdict.HOLD
    clock.now += 600
    gate.admit(Inject.SAY)                               # asked again on a later poll
    gate.tick()
    rec = AUTO.read_hold_file(str(tmp_path), now=clock.now)
    assert rec["draft_since"] == 1_000_000.0
    assert rec["alert_after_s"] == cfg.hold_alert_s
    assert rec["expires"] == clock.now + rec["stale_after_s"]
    assert rec["alert"] == ""                            # 10 minutes: held, not yet stuck (15)
    assert [(h["kind"], h["reason"], h["since"]) for h in rec["held"]] == [
        ("say", "draft", 1_000_000.0)]
    assert any("hold: say waits (draft)" in m for m in logs)
    gate.note_user_input(b"\r")
    assert gate.admit(Inject.SAY) is Verdict.GO
    gate.tick()
    assert not os.path.exists(AUTO.hold_path(str(tmp_path)))
    assert any("hold ended: say after 10 minutes" in m for m in logs)


def test_a_hold_nobody_keeps_is_not_believed(tmp_path):
    """A watcher killed with a hold open leaves its file behind; a reader must not
    tell a sender, or the user, that a dead watcher is holding their message."""
    now = 2_000_000.0
    rec = {"version": AUTO.HOLD_FILE_VERSION, "pid": os.getpid(), "updated": now,
           "stale_after_s": 36, "expires": now + 36, "alert_after_s": 900, "alert": "",
           "draft_since": now, "verdicts": {"say": "hold"}, "held": []}
    path = AUTO.hold_path(str(tmp_path))

    def read(**over):
        with open(path, "w") as f:
            json.dump({**rec, **over}, f)
        return AUTO.read_hold_file(str(tmp_path), now=now)

    assert read() is not None
    assert read(updated=now - 37) is None              # not refreshed for three polls
    child = os.fork()
    if child == 0:
        os._exit(0)
    os.waitpid(child, 0)
    assert read(pid=child) is None                      # its watcher is gone
    assert read(version=99) is None
    # A record whose fields are not what a reader uses is no record (a crash in
    # --say was the alternative): wrong types, a null list, an unknown reason, a
    # non-finite number, a pid that would mean a process group.
    for bad in ({"held": None}, {"verdicts": None}, {"alert_after_s": "900"}, {"pid": 0},
                {"held": [{"kind": "say", "reason": "bogus", "since": now}]},
                {"held": [{"kind": "bogus", "reason": "draft", "since": now}]},
                {"held": [{"kind": "say", "reason": "draft"}]}, {"alert": None}):
        assert read(**bad) is None, bad
    with open(path, "w") as f:
        f.write("[1, 2]")
    assert AUTO.read_hold_file(str(tmp_path), now=now) is None
    with open(path, "w") as f:
        f.write("{half")
    assert AUTO.read_hold_file(str(tmp_path), now=now) is None


def test_tick_forgets_holds_nobody_asks_about_and_alerts_once_when_stuck(tmp_path):
    clock = Clock()
    logs = []
    cfg = AUTO.Config([])
    cfg.stash_kinds = cfg.stash_kinds - {Inject.SAY}     # a --say set to wait for Enter
    gate = AUTO.PromptGate(cfg, str(tmp_path), logs.append, clock=clock)
    gate.note_user_input(b"x")
    gate.admit(Inject.SAY)
    for _ in range(3):                                   # still asked every poll
        clock.now += cfg.hold_alert_s / 3 + 1
        gate.admit(Inject.SAY)
        gate.tick()
    assert [m for m in logs if m.startswith("HOLD ALERT: say held")] == [
        "HOLD ALERT: say held 15 minutes (draft): shown on the status line"]
    gate.tick()
    assert len([m for m in logs if m.startswith("HOLD ALERT")]) == 1
    clock.now += cfg.poll * cfg.hold_stale_polls + 1     # nobody asked since
    gate.tick()
    assert any("hold ended: say" in m and "no longer asked" in m for m in logs)


# ----------------------------------------------- --say: each hold and its reason

def _queue_say(rig, text="hello", age=0):
    path = AUTO.say_path(str(rig.cwd))
    with open(path, "w") as f:
        f.write(text + "\n")
    if age:
        t = time.time() - age
        os.utime(path, (t, t))
    return path


def test_say_publishes_why_it_waits_and_delivers_when_the_cause_ends(rig):
    path = _queue_say(rig)
    w = rig.w

    def held():
        rec = AUTO.read_hold_file(str(rig.cwd))
        return [(h["kind"], h["reason"]) for h in rec["held"]] if rec else []

    w.tui_ready.clear()
    assert w._deliver_say() is False
    assert held() == [("say", "tui_not_ready")]
    w.tui_ready.set()
    w.state = w.CLEARING
    assert w._deliver_say() is False
    assert held() == [("say", "clearing")]
    w.state = w.NORMAL
    rig.type_draft()
    assert w._deliver_say() is False
    assert held() == [("say", "draft")]
    assert os.path.exists(path) and rig.typed() == b""
    rig.clear_box()
    assert w._deliver_say() is True
    assert rig.typed().endswith(b"] hello\r")
    assert held() == []
    w.gate.tick()
    assert not os.path.exists(AUTO.hold_path(str(rig.cwd)))


def test_an_old_say_waits_for_the_first_prompt_and_says_so(rig):
    _queue_say(rig, age=200_000)                        # queued before this watcher began
    assert rig.w._deliver_say() is False
    rec = AUTO.read_hold_file(str(rig.cwd))
    assert [(h["kind"], h["reason"]) for h in rec["held"]] == [("say", "first_prompt_pending")]
    rig.clear_box()                                      # the user sends their first prompt
    assert rig.w._deliver_say() is True


def test_a_prompt_from_the_phone_counts_as_the_first_prompt(rig):
    """It never passes this terminal, so no Enter is seen (2026-12-18: a resumed session
    driven from the phone held a message, and the request to close it, all day)."""
    _queue_say(rig, age=200_000)

    def answer(at):
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(at))
        with open(rig.transcript, "a") as f:
            f.write(json.dumps({"type": "assistant", "timestamp": stamp}) + "\n")

    answer(rig.w.start_time - 60)                        # a resumed transcript's old answer
    assert rig.w._deliver_say() is False
    answer(rig.w.start_time + 60)
    assert rig.w._deliver_say() is True


def test_say_over_a_stale_draft_goes_by_default_and_waits_when_the_kind_is_removed(rig):
    """The keystroke view cannot see a line deleted by hand, so a --say that waited
    for Enter sat two hours behind an empty box (2026-12-17). By default it stashes
    whatever may be there once the user is quiet; Claude Code puts it back."""
    _queue_say(rig)
    rig.type_draft(quiet=True)
    rig.cfg.stash_kinds = rig.cfg.stash_kinds - {Inject.SAY}
    assert rig.w._deliver_say() is False                 # configured to wait for Enter
    rig.cfg.stash_kinds = AUTO.Config([]).stash_kinds    # the default
    assert rig.w._deliver_say() is True
    typed = rig.typed()
    assert typed.startswith(b"\x13[queued ") and typed.endswith(b"] hello\r")


# ------------------------------------- every injected turn goes through the gate

def _soft(r):
    return r.w._arm_nudge(str(r.transcript), 45.0)


def _hard(r):
    return r.w._arm_nudge(str(r.transcript), 70.0, kind=r.w.HARD)


def _stall(r):
    return r.w._arm_nudge(str(r.transcript), 50.0, kind=r.w.STALL)


def _supervisor_escalation(r):
    return r.w._arm_nudge(str(r.transcript), 10.0, origin=Inject.SUPERVISOR)


def _supervisor_poke(r):
    return r.w._supervisor_poke(10.0, "")


def _weekly_floor(r):
    return r.w._arm_weekly(str(r.transcript), 5.0)


def _clear(r):
    return r.w._begin_clear(str(r.transcript))


def _resume(r):
    return r.w._finish_clear()


CALLERS = {
    "soft nudge": (_soft, Inject.SOFT_NUDGE),
    "hard nudge": (_hard, Inject.HARD_NUDGE),
    "stall nudge": (_stall, Inject.STALL_NUDGE),
    "supervisor escalation": (_supervisor_escalation, Inject.SUPERVISOR),
    "supervisor poke": (_supervisor_poke, Inject.SUPERVISOR),
    "weekly floor": (_weekly_floor, Inject.WEEKLY_FLOOR),
    "clear": (_clear, Inject.CLEAR),
    "resume prompt": (_resume, Inject.RESUME),
}


@pytest.mark.parametrize("name", list(CALLERS))
def test_every_caller_types_into_a_clear_box_and_never_into_a_draft(rig, name):
    call, kind = CALLERS[name]
    rig.type_draft()
    assert not call(rig), "typed while the user was still typing"
    assert rig.typed() == b"" and rig.prepped == []
    assert rig.w.nudge_at == 0.0 and rig.w.clear_at == 0.0 and rig.w.sup_pokes == 0, \
        "a held turn must leave the caller's state alone"
    assert any("waits (draft)" in m and kind.value in m for m in rig.logs)
    rig.clear_box()
    assert call(rig)
    if name in ("clear",):
        assert rig.prepped == ["clean_input"], "the clear must wipe the line first"
    if "nudge" in name or name in ("weekly floor", "supervisor escalation"):
        assert rig.w.nudge_at > 0.0, "a nudge that went must be stamped"
    sent = rig.typed()
    assert sent.endswith(b"\r") and len(sent) > 2 and not sent.startswith(AUTO.STASH_KEY)


@pytest.mark.parametrize("name", [n for n, (_, k) in CALLERS.items() if k in MUST_GO])
def test_a_turn_that_must_go_stashes_the_draft_instead_of_submitting_it(rig, name):
    """Over a draft the user walked away from, the stash key comes first and the
    line after it, so the user's text is never part of what is submitted. The draft
    is still the gate's (Claude Code puts it back), so the next turn stashes again."""
    call, _ = CALLERS[name]
    rig.type_draft(quiet=True)
    assert call(rig)
    sent = rig.typed()
    assert sent.startswith(AUTO.STASH_KEY) and sent.endswith(b"\r")
    assert sent.count(AUTO.STASH_KEY) == 1
    assert rig.w.gate.draft is True
    assert any("stashing it first" in m for m in rig.logs)


def test_a_soft_nudge_stashes_once_the_user_is_quiet_and_the_setting_can_make_it_wait(rig):
    """A mark left by a deleted line held one for 27 minutes (2026-12-18), and a user on
    the phone cannot clear it. Left out of the setting it waits, and the backstop does not."""
    rig.type_draft()
    assert _soft(rig) is False and rig.typed() == b""      # typing right now
    rig.cfg.stash_kinds = MUST_GO - {Inject.SOFT_NUDGE}
    rig.type_draft(quiet=True)
    assert _soft(rig) is False and rig.typed() == b""
    rig.cfg.stash_kinds = MUST_GO
    assert _soft(rig) is True
    assert rig.typed().startswith(AUTO.STASH_KEY)


def test_the_backstop_does_not_wait_for_a_left_draft(rig):
    rig.type_draft(quiet=True)
    assert _hard(rig) is True
    assert rig.typed().startswith(AUTO.STASH_KEY)


def test_a_held_soft_nudge_becomes_the_backstop_once_occupancy_reaches_it(rig):
    """The occupancy machine reaches its hard branch only from a soft nudge. A soft
    nudge held for ever (a setting that makes it wait, a false draft) would hold the backstop with it."""
    rig.cfg.stash_kinds = MUST_GO - {Inject.SOFT_NUDGE}
    rig.type_draft(quiet=True)
    hard = rig.cfg.hard
    assert rig.w._arm_nudge(str(rig.transcript), hard - 1) is False        # below the line: waits
    assert rig.w._arm_nudge(str(rig.transcript), hard + 1) is True         # at the line: backstop
    assert rig.w.hard_fired is True                      # so the NUDGED branch does not fire it twice
    assert b"hard backstop" in rig.typed()
    assert any("sent the hard backstop" in m for m in rig.logs)


def test_the_user_typing_right_now_holds_even_the_backstop(rig):
    rig.type_draft()
    assert _hard(rig) is False and rig.typed() == b""


def test_a_resume_the_gate_holds_keeps_the_cleared_session_owed_not_forgotten(rig, monkeypatch):
    """A /clear has run; the session has no instruction until the resume prompt is
    typed. If the user is typing into it at that moment the watcher must stay in
    CLEARING and type it later, never move on."""
    w = rig.w
    w.cfg.poll = 0
    w.state = w.CLEARING
    w.clear_path = "/the/transcript/before/the/clear"   # rotated: a different file is now live
    w.cfg.exit_on_done = False
    polls = []
    rig.type_draft()

    def poll_start():
        polls.append(w.state)
        if len(polls) == 2:
            rig.clear_box()                              # the user presses Enter
        elif len(polls) == 3:
            w.stop = True
        return False

    monkeypatch.setattr(w, "_deliver_say", poll_start)
    w.run()
    # poll 1: held, still CLEARING; poll 2: the box is clear, typed; poll 3: cooling down
    assert polls == [w.CLEARING, w.CLEARING, w.COOLDOWN], polls
    assert b"Resume the task from RESUME.md" in rig.typed()


def test_the_breakers_nudge_waits_for_the_draft_too(tmp_path):
    if AUTO._ccb_watch is None:
        pytest.skip("circuit-breaker lib not importable")
    r, wr = os.pipe()
    os.set_blocking(r, False)
    gate = AUTO.PromptGate(AUTO.Config([]), str(tmp_path), lambda m: None)
    log = io.StringIO()
    watcher = AUTO.SubagentWatcher(poll=1, cwd=str(tmp_path), sdir=str(tmp_path), logf=log,
                                   master_fd=wr, write_lock=threading.Lock(), gate=gate)
    gate.note_user_input(b"half")
    assert watcher.inject_message("nudge") is False
    assert "inject held" in log.getvalue()
    gate.note_user_input(b"\r")
    assert watcher.inject_message("nudge") is True
    assert os.read(r, 4096) == b"nudge\r"


# ----------------------------------------------- the words a sender is told

def test_sender_notice_names_the_hold_its_cause_and_the_remedy():
    now = 2_000_000.0
    rec = {"alert_after_s": 900, "alert": "ccage: say held 120 min (draft)",
           "draft_since": now - 7200, "verdicts": {"say": "hold"},
           "held": [{"kind": "say", "reason": "draft", "since": now - 7200, "detail": ""}]}
    held = "\n".join(AUTO.hold_notice(rec, now))
    assert "HELD since" in held and "2 hours" in held
    assert "unsent keystrokes" in held and "pressing Enter in that session" in held
    assert "SendMessage" in held and "is showing it now" in held
    rec["alert"] = ""                                    # not stuck yet: the line does not show it
    assert "is showing it now" not in "\n".join(AUTO.hold_notice(rec, now))
    rec["held"] = []                                     # the draft is there, nobody has asked yet
    will = "\n".join(AUTO.hold_notice(rec, now))
    # its hold starts when the watcher asks, so the alert is counted from now, not from the draft
    assert "WILL BE HELD" in will and f"from {AUTO._clock_hhmm(now + 900)}" in will
    rec["verdicts"] = {"say": "stash"}                   # the gate would go ahead: nothing to warn of
    assert AUTO.hold_notice(rec, now) is None
    rec["verdicts"], rec["draft_since"] = {"say": "go"}, None
    assert AUTO.hold_notice(rec, now) is None and AUTO.hold_notice(None, now) is None


def test_the_record_carries_the_alert_and_the_say_verdict_the_gate_would_give_now(tmp_path):
    clock = Clock()
    cfg = AUTO.Config([])
    cfg.stash_kinds = cfg.stash_kinds - {Inject.SAY}     # a --say set to wait for Enter
    gate = AUTO.PromptGate(cfg, str(tmp_path), lambda m: None, clock=clock)
    gate.note_user_input(b"x")
    gate.admit(Inject.SAY)
    rec = AUTO.read_hold_file(str(tmp_path), now=clock.now)
    assert rec["alert"] == "" and rec["verdicts"] == {"say": "hold"}   # held, not yet stuck
    clock.now += cfg.hold_alert_s + 60
    gate.admit(Inject.SAY)
    gate.tick()
    rec = AUTO.read_hold_file(str(tmp_path), now=clock.now)
    assert rec["alert"] == "ccage: say held 16 min (draft)"
    cfg.stash_kinds = AUTO.Config([]).stash_kinds        # the default: a quiet draft is stashed
    clock.now += cfg.draft_quiet_s
    gate.tick()
    rec = AUTO.read_hold_file(str(tmp_path), now=clock.now)
    assert rec["verdicts"] == {"say": "stash"}


# ------------------------------- a typed line whose Enter was lost (2026-12-21)

def _age(rig, seconds=60.0):
    rig.w.sent["at"] -= seconds


def _nudge(rig):
    assert rig.w._inject(Inject.HARD_NUDGE, "[auto-checkpoint] Context is at 70% \u2014 checkpoint now")
    rig.typed()
    _age(rig)


def test_a_line_that_never_arrived_gets_its_enter_again_and_only_so_often(rig):
    with rig.transcript.open("a") as fh:                    # the same reminder an hour ago is not this one
        fh.write(json.dumps({"message": {"content": "[auto-checkpoint] Context is at 70% \u2014 checkpoint now"}},
                            ensure_ascii=False) + "\n")
    _nudge(rig)
    for _ in range(AUTO.ENTER_AGAIN_TRIES):
        rig.w._enter_again()
        assert rig.typed() == b" \r"                       # a bare Enter could send a suggested prompt
        rig.w._enter_again()
        assert rig.typed() == b""                           # not before it has had time to arrive
        _age(rig)
    rig.w._enter_again()
    assert rig.typed() == b""


@pytest.mark.parametrize("why, change", [
    ("it arrived", lambda r: r.transcript.open("a").write(json.dumps(
        {"type": "user", "message": {"content": r.w.sent["text"]}}, ensure_ascii=False) + "\n")),
    ("a clear began another transcript", lambda r: (
        r.transcript.with_name("next.jsonl").write_text("{}\n"),
        os.utime(r.transcript.with_name("next.jsonl"), (time.time() + 9, time.time() + 9)))),
    ("the user is typing", lambda r: r.type_draft()),
    ("the user has pressed Enter since", lambda r: r.clear_box()),
    ("the user's stashed text is back in the box", lambda r: setattr(r.w.gate, "draft", True)),
    ("the user's text is stashed and comes back with an Enter", lambda r: setattr(r.w.gate, "stash", True)),
    ("it was /model, which opens a picker and writes no row", lambda r: r.w.sent.update(text="/model")),
    ("a permission prompt or menu is open", lambda r: r.transcript.write_text(json.dumps(
        {"type": "assistant", "message": {"id": "m", "content": [{"type": "tool_use", "id": "t"}]}}) + "\n" * 99)),
])
def test_no_second_enter_when(rig, why, change):
    _nudge(rig)
    change(rig)
    rig.w._enter_again()
    assert rig.typed() == b"", why


# ------------------------------- a checkpoint the session made by itself (2026-12-21)

def _reply(rig, text, ago=60.0, **row):
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - ago))
    with rig.transcript.open("a") as fh:
        fh.write(json.dumps({"type": "assistant", "timestamp": stamp, "message": {
            "stop_reason": "end_turn", "content": [{"type": "text", "text": text}]}, **row}) + "\n")


def _record(rig, pid):
    """Claude Code's own record of who runs this conversation."""
    folder = Path(rig.w._config_dir()) / "sessions"
    folder.mkdir()
    (folder / "1.json").write_text(json.dumps({"pid": pid, "sessionId": rig.transcript.stem}))
    rig.w.pid = 2 ** 29                                      # our own child, not above that process


def _plugin_row(rig, text):
    with rig.transcript.open("a") as fh:
        fh.write(json.dumps({"type": "user", "origin": {"kind": "plugin", "name": "effort-rules"},
                             "message": {"role": "user", "content": text}}) + "\n")


DONE = "RESUME updated \u2014 safe to /clear.\n\nCHECKPOINTED"


@pytest.mark.parametrize("want, why, change", [
    (True, "checkpointed and waiting", lambda r: None),
    (True, "it used the skill's closing words, not the token", lambda r: _reply(
        r, "RESUME is up to date, so it is safe to `/clear`.\n\n- **Next:** item 10.")),
    (False, "it says the opposite", lambda r: _reply(r, "RESUME is blocked: this is not safe to /clear yet.")),
    (False, "the words are quoted", lambda r: _reply(r, 'Two sessions wrote "RESUME updated - safe to `/clear`" and sat.')),
    (False, "nothing new to do since the last clear", lambda r: (
        setattr(r.w, "own_clears", [time.time() - 600]), setattr(r.w, "own_next", "### Next\n- wait for the owner"))),
    (True, "something new to do since the last clear", lambda r: (
        setattr(r.w, "own_clears", [time.time() - 600]), setattr(r.w, "own_next", "### Next\n- item 9"))),
    (False, "the owner wrote after it", lambda r: r.transcript.open("a").write(
        '{"type": "user", "message": {"content": "one more thing"}}\n')),
    (True, "a plugin set the effort level once the turn was over", lambda r: [_plugin_row(r, text) for text in (
        "<local-command-caveat>The command below was run directly", "<command-name>/effort</command-name>",
        "<local-command-stdout>Set effort level to medium</local-command-stdout>")]),
    (False, "a row of a shape not seen so far came after it", lambda r: r.transcript.open("a").write(
        '{"type": "user", "origin": "plugin", "message": "<command-name>/effort</command-name>"}\n')),
    (False, "a plugin sent it a message", lambda r: _plugin_row(r, "Go on with item 4.")),
    (False, "a message is waiting to be taken up", lambda r: r.transcript.open("a").write(
        '{"type": "attachment", "attachment": {"type": "queued_command", "prompt": "x"}}\n')),
    (False, "the token is only talked about", lambda r: _reply(r, "It prints CHECKPOINTED and stops.")),
    (False, "RESUME.md was not written for it", lambda r: os.utime(r.cwd / "RESUME.md", (1, 1))),
    (False, "RESUME.md was written long after it", lambda r: os.utime(
        r.cwd / "RESUME.md", (time.time() + 5000, time.time() + 5000))),
    (False, "it is another session's, open in the same folder", lambda r: _record(r, os.getpid())),
    (True, "a crashed session's record names it", lambda r: _record(r, 2 ** 30)),
    (False, "the reply may still be refused by a hook", lambda r: setattr(r.w, "last_growth", time.time())),
    (False, "it was there before this run", lambda r: setattr(r.w, "start_time", time.time())),
    (False, "cleared for that as often as an hour allows", lambda r: setattr(
        r.w, "own_clears", [time.time()] * AUTO.OWN_CLEARS_PER_HOUR)),
])
def test_own_checkpoint_is_cleared_only_when(rig, want, why, change):
    (rig.cwd / "RESUME.md").write_text("# R\n### Next\n- wait for the owner\n\n### Plan\n- none\n")
    rig.w.last_growth = time.time() - 60
    _reply(rig, DONE)
    change(rig)
    assert rig.w._own_checkpoint(str(rig.transcript)) is want, why
    assert rig.w._own_checkpoint(str(rig.transcript)) is False      # read once for a reply, not on every poll


def test_a_nudged_session_that_answers_in_words_has_checkpointed(rig):
    rig.w.nudge_path, rig.w.nudge_offset, rig.w.nudge_at = str(rig.transcript), rig.transcript.stat().st_size, time.time() - 90
    (rig.cwd / "RESUME.md").write_text("# R\n")
    _reply(rig, "Still on it.", ago=80)
    assert rig.w._confirmed() is False
    _reply(rig, "RESUME is saved, so it's safe to `/clear`.")
    assert rig.w._confirmed() is True
    rig.w.nudge_at = time.time() - 30                        # said before this nudge
    os.utime(rig.cwd / "RESUME.md", (time.time(),) * 2)
    assert rig.w._confirmed() is False


def test_an_own_checkpoint_held_by_a_draft_is_cleared_once_it_may_be(rig):
    (rig.cwd / "RESUME.md").write_text("# R\n")
    rig.w.last_growth = time.time() - 60
    _reply(rig, DONE)
    rig.type_draft()                                         # the user is typing now
    assert rig.w._clear_own_checkpoint(str(rig.transcript), 20.0) and rig.typed() == b""
    rig.clear_box()
    assert rig.w._clear_own_checkpoint(str(rig.transcript), 20.0) and rig.typed() == b"/clear\r"
    assert rig.w.state == rig.w.CLEARING and len(rig.w.own_clears) == 1


def _owner_row(rig, text, ago):
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - ago))
    with rig.transcript.open("a") as fh:
        fh.write(json.dumps({"type": "user", "origin": {"kind": "human"}, "timestamp": stamp, "message": {"content": text}}) + "\n")


@pytest.mark.parametrize("cuts, why, after", [
    (False, "nothing followed", lambda r: None),
    (True, "the owner wrote and the turn runs", lambda r: _owner_row(r, "Yes, run it on our own machine.", 20)),
    (False, "the owner wrote, and it was saved again", lambda r: (_owner_row(r, "Yes, run it.", 20), _reply(r, DONE, ago=5))),
    (True, "a later reply only mentions the token", lambda r: (
        _owner_row(r, "Yes, run it.", 20), _reply(r, "I have not CHECKPOINTED this new work yet.", ago=5))),
    (False, "ccage-auto's own words", lambda r: _owner_row(r, "[auto-checkpoint] Context is at 65%.", 20)),
    (False, "a plugin set the effort level", lambda r: _plugin_row(r, "<command-name>/effort</command-name>")),
])
def test_a_clear_does_not_cut_off_the_owners_turn(rig, cuts, why, after):
    """2026-12-25 21:49: their yes was eight seconds old when Escape and /clear ended its turn."""
    rig.w.nudge_at = time.time() - 300
    _owner_row(rig, "An older message.", 200)
    _reply(rig, DONE, ago=60)
    after(rig)
    at = rig.w._saved_at(str(rig.transcript))
    assert (at is not None and rig.w._reached_since(str(rig.transcript), at)) is cuts, why


def test_a_plugins_command_after_the_last_answer_is_no_turn(rig):
    _reply(rig, DONE)
    assert AUTO.turn_over(str(rig.transcript)) is True
    _plugin_row(rig, "<command-name>/effort</command-name>")
    _plugin_row(rig, "<local-command-stdout>Set effort level to medium</local-command-stdout>")
    assert AUTO.turn_over(str(rig.transcript)) is True
    _owner_row(rig, "One more thing.", 1)
    assert AUTO.turn_over(str(rig.transcript)) is False


def _nudged_loop(rig, monkeypatch, pct, polls, nudged_in=None):
    """The loop on a session that was nudged and says it is saved: the state at each poll."""
    w, seen = rig.w, []
    w.cfg.poll = 0
    monkeypatch.setattr(w, "_refresh_control", lambda: None)
    monkeypatch.setattr(AUTO, "latest_usage", lambda path: (pct * w.cfg.window_for("claude-opus-5-6") / 100, "claude-opus-5-6"))
    w.state, w.stop, w.nudge_at = w.NUDGED, False, time.time() - 300
    w.nudge_path, w.nudge_offset = str(nudged_in or rig.transcript), 0
    (rig.cwd / "RESUME.md").write_text("# R\n")

    def poll():
        seen.append(w.state)
        w.stop = len(seen) == polls
        return False

    monkeypatch.setattr(w, "_deliver_say", poll)
    w.run()
    return seen, rig.typed()


def test_a_checkpointed_session_is_cleared(rig, monkeypatch):
    _reply(rig, DONE, ago=60)
    seen, typed = _nudged_loop(rig, monkeypatch, 10, 2)
    assert seen == [rig.w.NUDGED, rig.w.CLEARING] and b"/clear" in typed, rig.logs


@pytest.mark.parametrize("saved_ago", [60, 5], ids=["settled", "a hook may still refuse it"])
@pytest.mark.parametrize("pct", [10, 99], ids=["low", "past the hard line"])
def test_the_owners_turn_after_a_checkpoint_gets_no_escape(rig, monkeypatch, saved_ago, pct):
    _reply(rig, DONE, ago=saved_ago)
    _owner_row(rig, "Yes, run it.", 2)
    seen, typed = _nudged_loop(rig, monkeypatch, pct, 5)
    assert b"\x1b" not in typed and b"/clear" not in typed, rig.logs
    assert (b"[auto-checkpoint]" in typed) is (pct > 50)          # it is still asked to save the new work


def test_a_session_that_has_just_saved_is_not_pushed_again(rig, monkeypatch):
    _reply(rig, DONE, ago=5)                                      # too new to clear: a hook may still refuse it
    seen, typed = _nudged_loop(rig, monkeypatch, 99, 3)
    assert typed == b"" and seen == [rig.w.NUDGED] * 3


def test_the_backstop_still_interrupts_a_turn_the_owner_did_not_just_begin(rig, monkeypatch):
    _owner_row(rig, "Go on with the build.", 400)
    _seen, typed = _nudged_loop(rig, monkeypatch, 99, 2)
    assert b"\x1b" in typed and b"hard backstop" in typed


def test_a_session_cleared_by_hand_is_not_cleared_again(rig, monkeypatch):
    _reply(rig, DONE, ago=60)
    old = rig.transcript.rename(rig.transcript.with_name("before-the-clear.jsonl"))
    _owner_row(rig, "Now the second figure.", 5)
    seen, typed = _nudged_loop(rig, monkeypatch, 10, 3, nudged_in=old)
    assert b"/clear" not in typed and seen[-1] == rig.w.NORMAL, rig.logs

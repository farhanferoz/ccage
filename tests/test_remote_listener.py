"""Tests for who holds a project's phone card (lib/ccage_remote_listener.py).

Real processes stand in for Claude's listener and sessions; systemd, ccage-auto and the
session service are fakes at their interfaces.
"""

import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))

import ccage_remote as remote
import ccage_remote_listener as listener_side
from ccage_remote import CardState, Removal
from ccage_remote_listener import Ended, Next, SeenCard

pytestmark = pytest.mark.skipif(not Path("/proc/self/stat").exists(), reason="reads /proc (Linux only)")


class FakeListener:
    def __init__(self, active=False):
        self.is_active, self.calls, self.empty = active, [], False

    def active(self, slug):
        return self.is_active

    def lost_card(self, slug):
        return self.empty

    def start(self, slug):
        self.is_active, self.empty = True, False
        self.calls.append("start")

    def stop(self, slug):
        self.is_active = False
        self.calls.append("stop")


class Project:
    """One project: its cage, its listener, and what the phone and ccage-auto would answer."""

    def __init__(self, tmp_path):
        self.settings = remote.Settings.load({"HOME": str(tmp_path)})
        self.cage = self.settings.cage_dir("proj")
        (self.cage / "sessions").mkdir(parents=True)
        self.listener = FakeListener()
        self.card_state, self.say_works, self.asked, self.said = CardState.LIVE, True, [], []
        self.ccage_auto = True

    def session(self, card="session_1", pid=None, entrypoint="cli"):
        data = {"pid": pid or os.getpid(), "entrypoint": entrypoint, "bridgeSessionId": card}
        (self.cage / "sessions" / "1.json").write_text(json.dumps(data))

    def session_gone(self):
        (self.cage / "sessions" / "1.json").unlink()

    def check(self, **kwargs):
        def card_state(settings, cage, card):
            self.asked.append(card)
            return self.card_state

        def send(slug, project_dir, text):
            self.said.append(text)
            return self.say_works

        return listener_side.check(self.settings, "proj", self.cage, self.listener, card_state, send, lambda pid: self.ccage_auto, **kwargs)


@pytest.fixture
def project(tmp_path):
    return Project(tmp_path)


def dead_pid():
    proc = subprocess.Popen(["true"])
    proc.wait()
    return proc.pid


def test_card_passes_between_listener_and_terminal_and_a_repeat_does_nothing(project):
    steps = [
        (lambda: None, ["start"]),  # nothing runs: the listener holds the card
        (project.session, ["start", "stop"]),  # a terminal session starts: it is the only card
        (project.session_gone, ["start", "stop", "start"]),  # it ends: the card comes back
    ]
    for change, expected in steps:
        change()
        assert (project.check(), project.check()) == (Next.DONE, Next.DONE)
        assert project.listener.calls == expected


def test_crashed_or_headless_session_does_not_hold_the_card(project):
    project.session(pid=dead_pid())
    project.check()
    assert project.listener.calls == ["start"]
    project.session(entrypoint="sdk-cli")  # the listener's own session
    project.check()
    assert project.listener.calls == ["start"]


@pytest.mark.parametrize("next_one_runs", [False, True])  # the owner may start it again before any check
def test_card_of_a_killed_session_leaves_the_phone(project, next_one_runs):
    """Claude archives its own card when it ends; killed, it left one "not connected to the computer" (2026-12-22)."""
    if next_one_runs:
        project.session(card="session_2")
    asked, answers = [], [Removal.FAILED, Removal.REMOVED]

    def check():
        return project.check(archive=lambda settings, cage, card: asked.append(card) or answers.pop(0))

    listener_side.write_seen(project.settings, "proj", SeenCard(dead_pid(), "session_1"))
    assert check() is (Next.AGAIN if next_one_runs else Next.DONE)  # the service cannot be reached: not forgotten
    assert (check(), check()) == (Next.DONE, Next.DONE)
    assert asked == ["session_1", "session_1"]


def test_card_of_a_session_that_is_still_ending_or_resumed_is_left_alone(project):
    def never(*_):
        pytest.fail("archived")

    listener_side.write_seen(project.settings, "proj", SeenCard(os.getpid(), "session_1"))
    assert project.check(archive=never) is Next.DONE  # Claude does it itself
    listener_side.write_seen(project.settings, "proj", SeenCard(dead_pid(), "session_1"))
    project.session(card="session_1")
    assert project.check(archive=never) is Next.DONE


def test_listener_that_holds_no_card_is_restarted_by_the_hourly_check_only(project):
    """On an event `serve` is replacing the card itself, and a restart would get in its way."""
    project.check()
    project.listener.empty = True
    project.check()
    assert project.listener.calls == ["start"]
    project.check(hourly=True)
    project.check(hourly=True)
    assert project.listener.calls == ["start", "stop", "start"]


def test_listeners_card_is_removed_for_a_session_that_started_without_the_wrapper(project, monkeypatch):
    """Else the phone shows two cards for as long as the session lives."""
    pointer = project.cage / "projects/x/bridge-pointer.json"
    pointer.parent.mkdir(parents=True)
    pointer.write_text('{"sessionId": "session_9"}')
    project.session()
    assert project.check() is Next.AGAIN  # no login in this cage, so the request fails
    sent = []
    monkeypatch.setattr(remote, "_call", lambda settings, cage, card, *a, **k: sent.append(card))
    assert project.check() is Next.DONE
    assert project.check() is Next.DONE
    assert sent == ["session_9"]
    # The listener that comes back may hold the same card again, if the owner restored it.
    project.session_gone()
    serve(project, [(Ended.EXITED, 0)])
    project.session()
    assert project.check() is Next.DONE
    assert sent == ["session_9", "session_9"]


def test_sessions_own_card_is_never_archived_as_the_listeners(project, monkeypatch):
    sent = []
    monkeypatch.setattr(remote, "_call", lambda settings, cage, card, *a, **k: sent.append(card))
    for name, text in (
        ("own", '{"sessionId": "session_1", "source": "standalone"}'),
        ("other", '{"sessionId": "session_2", "source": "terminal"}'),
        ("listener", '{"sessionId": "session_3", "source": "standalone"}'),
    ):
        (project.cage / "projects" / name).mkdir(parents=True)
        (project.cage / "projects" / name / "bridge-pointer.json").write_text(text)
    project.session(card="session_1")
    assert project.check() is Next.DONE
    assert sent == ["session_3"]


def test_launch_given_up_does_not_count_again_for_the_next_command(project):
    """Ctrl-C while Claude starts, then anything else typed in the same window."""
    shell = subprocess.Popen(["bash", "-c", "read -r _; sleep 30; :"], stdin=subprocess.PIPE)
    try:
        remote.mark_launch(project.settings, "proj", shell.pid)
        old = time.time() - project.settings.settle_s - 1
        os.utime(project.settings.state_dir / "proj.launch.json", (old, old))
        project.check()
        shell.stdin.write(b"\n")
        shell.stdin.flush()
        while not remote.has_child(shell.pid):
            time.sleep(0.01)
        assert not remote.launch_under_way(project.settings, "proj")
    finally:
        for pid in (*remote.descendants(shell.pid), shell.pid):
            os.kill(pid, 9)
        shell.communicate()


def test_stale_session_file_whose_pid_was_reused_does_not_hold_the_card(project):
    project.session()
    path = project.cage / "sessions" / "1.json"
    data = json.loads(path.read_text())
    path.write_text(json.dumps({**data, "procStart": str(remote.start_ticks(os.getpid()))}))
    assert remote.live_terminal_session(project.cage)
    path.write_text(json.dumps({**data, "procStart": "1"}))
    assert remote.live_terminal_session(project.cage) is None


def test_no_listener_is_started_while_a_terminal_session_is_starting(project):
    """2026-12-18 08:35: the sync started one in that gap, and it was refused."""
    remote.mark_launch(project.settings, "proj", os.getpid())
    assert project.check() is Next.AGAIN
    assert project.listener.calls == []
    remote.mark_launch(project.settings, "proj", dead_pid())
    assert project.check() is Next.DONE
    assert project.listener.calls == ["start"]


def test_archiving_the_card_asks_the_session_to_close_once(project):
    project.session()
    project.check()
    assert project.asked == []  # a connected card costs no request
    project.session(card=None)
    project.card_state = CardState.ARCHIVED
    for _ in range(3):
        assert project.check() is Next.DONE
    assert project.asked == ["session_1"]
    assert project.said == [listener_side.close_request("proj", project.cage)]


@pytest.mark.parametrize("state", [CardState.LIVE, CardState.UNKNOWN])
def test_dropped_connection_never_closes_a_session_but_is_looked_at_again(project, state):
    project.session()
    project.check()
    project.session(card=None)
    project.card_state = state
    assert project.check() is Next.AGAIN
    assert project.said == []
    project.card_state = CardState.ARCHIVED  # the service's mark came after the card had gone
    assert project.check() is Next.DONE
    assert len(project.said) == 1


def test_close_request_that_was_not_accepted_is_sent_again(project):
    project.session()
    project.check()
    project.session(card=None)
    project.card_state, project.say_works = CardState.ARCHIVED, False
    assert project.check() is Next.AGAIN
    project.say_works = True
    assert project.check() is Next.DONE
    assert len(project.said) == 2


def test_new_session_without_a_card_is_not_closed_for_the_last_ones_archive(project):
    listener_side.write_seen(project.settings, "proj", listener_side.SeenCard(dead_pid(), "session_old"))
    project.session(card=None)
    project.card_state = CardState.ARCHIVED
    assert project.check() is Next.DONE
    assert project.said == []


def test_archiving_a_plain_claude_leaves_no_request_for_the_next_session(project):
    """ccage-auto keeps a message for the next session in the folder, which would then close."""
    project.ccage_auto = False
    project.session()
    project.check()
    project.session(card=None)
    project.card_state = CardState.ARCHIVED
    assert (project.check(), project.check()) == (Next.DONE, Next.DONE)
    assert project.said == []
    assert len(project.asked) == 1


def test_close_request_goes_to_the_slots_own_session(tmp_path, monkeypatch):
    fake = tmp_path / "ccage-auto"
    fake.write_text(f'#!/bin/sh\necho "$CCAGE_SLOT $1" >> {tmp_path}/said\n')
    fake.chmod(0o755)
    monkeypatch.setenv("PATH", f"{tmp_path}:{os.environ['PATH']}")
    monkeypatch.setenv("CCAGE_SLOT", "elsewhere")
    assert listener_side.say("proj--two", tmp_path, "x")
    assert listener_side.say("proj", tmp_path, "x")
    assert (tmp_path / "said").read_text() == "two --say\n --say\n"


def test_settle_stops_when_done_and_gives_up_after_its_time(project):
    now, waits = [0.0], []

    def wait(cage, before, limit_s):
        waits.append(limit_s)
        now[0] += limit_s

    def settle(step):
        return listener_side.settle(project.settings, project.cage, step, wait, lambda: now[0])

    results = iter([Next.AGAIN, Next.DONE])
    assert settle(lambda: next(results)) is Next.DONE
    assert waits == [project.settings.retry_delay_s]
    waits.clear()
    assert settle(lambda: Next.AGAIN) is Next.AGAIN
    assert len(waits) == project.settings.check_attempts


def test_a_waiting_check_wakes_when_the_folder_changes(project):
    """A card that came and went inside one wait was never known, so its archive was missed."""
    before = listener_side.sessions_stamp(project.cage)
    threading.Timer(0.3, project.session).start()
    started = time.monotonic()
    listener_side.wait_for_change(project.cage, before, 30)
    assert time.monotonic() - started < 10
    listener_side.wait_for_change(project.cage, listener_side.sessions_stamp(project.cage), 0.1)  # ends by itself


def test_change_during_a_check_is_looked_at_because_systemd_drops_it(project):
    """The card vanishes while the check of the event before is still running."""
    project.session()
    project.card_state = CardState.ARCHIVED
    looks = []

    def step():
        result = project.check()
        looks.append(result)
        if len(looks) == 1:
            project.session(card=None)
        return result

    assert listener_side.settle(project.settings, project.cage, step) is Next.DONE
    assert len(looks) == 2
    assert project.said == [listener_side.close_request("proj", project.cage)]


# ---- run_listener: real processes ----------------------------------------------------------


def run_fake(tmp_path, body, timeout_s=10.0):
    """Run `body` as the listener; its sessions are children that carry the real argument."""
    script = tmp_path / "listener.py"
    script.write_text(
        "import signal, subprocess, sys, time\n"
        "def session(seconds):\n"
        "    return subprocess.Popen([sys.executable, '-c', f'import time; time.sleep({seconds})', '--sdk-url'])\n"
        "def say(text): print(text, flush=True)\n" + body
    )
    started = time.monotonic()
    why, code = listener_side.run_listener([sys.executable, str(script)], tmp_path, timeout_s, lambda line: None)
    return why, code, time.monotonic() - started


def test_refusal_is_acted_on_when_printed_not_when_the_listener_exits(tmp_path):
    body = "say('Error: This folder is already served by a terminal `claude remote-control`.')\ntime.sleep(30)\n"
    why, _, took = run_fake(tmp_path, body)
    assert why is Ended.REFUSED
    assert took < 10


def test_listener_is_told_that_its_output_is_a_log(tmp_path):
    """Else Claude draws a status screen, and neither a refusal nor an archive is ever printed."""
    body = (
        "import os\nout = os.fstat(1)\n"
        "plain = os.environ['JOURNAL_STREAM'] == f'{out.st_dev}:{out.st_ino}'\n"
        "say('already served by a terminal' if plain else 'Capacity: 1/32')\n"
    )
    assert run_fake(tmp_path, body)[0] is Ended.REFUSED


@pytest.mark.parametrize(
    "line", ["Session disconnected · session_1", "Session failed cse_1: Process exited with error", "Session completed (4m) cse_1"]
)
def test_archived_card_is_noticed_although_its_process_is_still_ending(tmp_path, line):
    body = f"s = session(0.5)\nsay({line!r})\ns.wait()\ntime.sleep(30)\n"
    why, _, took = run_fake(tmp_path, body)
    assert why is Ended.SESSION_ENDED
    assert took < 10


def test_listener_with_another_session_is_left_running(tmp_path, monkeypatch):
    monkeypatch.setattr(listener_side, "SESSION_EXIT_LOOKS", 2)
    body = "s = session(30)\nsay('Session completed (4m) cse_1')\ntime.sleep(1)\ns.kill()\ns.wait()\nsys.exit(7)\n"
    assert run_fake(tmp_path, body)[:2] == (Ended.EXITED, 7)


def test_sessions_ended_by_a_stop_are_not_taken_for_an_archive(tmp_path):
    body = "say('Shutting down 1 active session')\nsay('Session completed (4m) cse_1')\n"
    assert run_fake(tmp_path, body)[0] is Ended.EXITED


def test_listener_that_ignores_the_stop_signal_is_killed(tmp_path):
    body = "signal.signal(signal.SIGINT, signal.SIG_IGN)\nsay('already served by a terminal')\ntime.sleep(30)\n"
    why, code, took = run_fake(tmp_path, body, timeout_s=0.5)
    assert (why, code) == (Ended.REFUSED, -9)
    assert took < 10


def test_session_below_a_wrapper_process_is_found():
    """Missing it would restart the listener and end a session that is still in use."""
    proc = subprocess.Popen(["bash", "-c", "sleep 30 & echo $!; wait"], stdout=subprocess.PIPE, text=True)
    sleeper = int(proc.stdout.readline())
    try:
        assert {proc.pid, sleeper} <= remote.descendants(os.getpid())
    finally:
        os.kill(sleeper, 9)
        proc.communicate()


# ---- serve ---------------------------------------------------------------------------------


def serve(project, outcomes, lasted_s=1000.0):
    """Run `serve` over scripted listener runs, each lasting `lasted_s`; (exit code, waits)."""
    waits, now, runs = [], [0.0], iter(outcomes)

    def run():
        now[0] += lasted_s
        return next(runs)

    return listener_side.serve(project.settings, "proj", run, waits.append, lambda: now[0]), waits


def test_serve_stands_down_for_a_terminal_session_or_one_starting(project):
    project.session()
    assert serve(project, []) == (listener_side.STOOD_DOWN, [])
    project.session_gone()
    remote.mark_launch(project.settings, "proj", os.getpid())
    assert serve(project, []) == (listener_side.STOOD_DOWN, [])


def test_serve_replaces_an_archived_card_at_once_and_retries_a_refusal(project):
    code, waits = serve(project, [(Ended.SESSION_ENDED, 0), (Ended.REFUSED, 0), (Ended.EXITED, 5)])
    assert (code, waits) == (5, [project.settings.retry_delay_s])


def test_serve_does_not_spin_when_a_card_ends_as_soon_as_it_appears(project):
    _, waits = serve(project, [(Ended.SESSION_ENDED, 0), (Ended.EXITED, 0)], lasted_s=1.0)
    assert waits == [project.settings.settle_s]


def test_the_close_request_names_the_marker_of_its_own_slot():
    folder = Path("/x/proj")
    assert "`touch .ccage-session-done`" in listener_side.close_request("proj", folder)
    assert "`touch .ccage-session-done.bg`" in listener_side.close_request("proj--bg", folder)

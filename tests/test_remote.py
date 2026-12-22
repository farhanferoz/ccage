"""Tests for `ccage remote` (lib/ccage_remote.py): phone sessions handed to a terminal.

Each test names the behaviour whose loss the owner would notice. Claude's phone service,
systemd and the terminal programs are not started here; a fake stands in at the interface.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))

import ccage_remote as remote

pytestmark = pytest.mark.skipif(not Path("/proc/self/stat").exists(), reason="reads /proc (Linux only)")

MESSAGE = "- fix \"the\" $HOME tests\nand `date` it's due"


class FakeTerminal:
    def __init__(self, occupied=(), error=""):
        self._occupied, self._error, self.started = occupied, error, []

    def occupant(self, name):
        return os.getpid() if name in self._occupied else None

    def start(self, name, cwd, shell_line):
        self.started.append((name, cwd, shell_line))
        return self._error


@pytest.fixture
def settings(tmp_path):
    return remote.Settings.load({"HOME": str(tmp_path), "CCAGE_REMOTE_PREFIX": "box"})


@pytest.fixture
def cage(settings):
    path = settings.cage_dir("proj")
    path.mkdir()
    return path


def hand_over(settings, cage, terminal, *, payload=None, from_listener=True):
    payload = {"prompt": MESSAGE, "cwd": "/tmp"} if payload is None else payload
    return remote.handoff(settings, payload, cage, terminal, from_listener)


def prompt_files(cage):
    return list(cage.glob("handoff/*"))


def test_only_a_listeners_session_is_handed_over(settings, cage):
    terminal = FakeTerminal()
    assert hand_over(settings, cage, terminal, from_listener=False) is None
    assert hand_over(settings, cage, terminal, payload="not an object") is None
    assert terminal.started == []
    assert "box:proj" in hand_over(settings, cage, terminal)
    assert [name for name, _, _ in terminal.started] == ["proj"]


@pytest.mark.parametrize("opening", ['<cross-session-message from="bridge:x" from-name="box:other">', "Another Claude session sent a message:", "A peer session sent a message while you were working:"])
def test_another_sessions_message_opens_nothing_and_is_kept(settings, cage, opening):
    """18 sessions were opened this way on 2026-12-22, 10 of them for a message that asked nothing."""
    terminal = FakeTerminal()
    for number in (1, 2):  # a second message neither replaces nor hides the first
        message = {"prompt": f" {opening}\nINFO: note {number}", "cwd": "/tmp"}
        assert "kept for 'proj'" in hand_over(settings, cage, terminal, payload=message)
    assert terminal.started == []
    kept = remote.kept_messages(cage)
    assert [path.read_text() for path in kept] == [f"{opening}\nINFO: note {number}\n" for number in (1, 2)]
    assert all(path.stat().st_mode & 0o077 == 0 for path in kept)


@pytest.mark.parametrize("fault", ["folder", "settings", "none"])
def test_message_that_cannot_be_kept_is_blocked_all_the_same(tmp_path, cage, fault):
    """A hook that fails lets the prompt through, to a Claude that asks for no permission."""
    env = {**os.environ, "HOME": str(tmp_path), "CLAUDE_CONFIG_DIR": str(cage), "CCAGE_REMOTE_TERMINAL": "shpool"}
    if fault == "folder":
        (cage / "handoff").write_text("a file where the folder should be")
    if fault == "settings":
        env["CCAGE_REMOTE_TERMINAL"] = "no such program"
    # the hook's process stands below a listener: `remote-control` is the word it is known by
    code = "import sys; sys.path.insert(0, sys.argv[2]); import ccage_remote as r; r.spawned_by_listener = lambda pid: True; r.handoff_hook()"
    text = '{"prompt": "<cross-session-message from=\\"x\\">half a sign \\ud83d</cross-session-message>", "cwd": "/tmp"}'
    lib = str(Path(remote.__file__).parent)
    res = subprocess.run([sys.executable, "-c", code, "x", lib], input=text, env=env, capture_output=True, text=True, check=False)
    decision = json.loads(res.stdout)
    assert decision["decision"] == "block"
    assert ("is lost" in decision["reason"]) == (fault != "none")
    assert len(remote.kept_messages(cage)) == (fault == "none")


def test_kept_message_outlives_the_week_after_which_a_shown_one_goes(settings, cage):
    shown = cage / "handoff/shown/message-1.txt"
    waiting = cage / "handoff/message-2.txt"
    shown.parent.mkdir(parents=True)
    for path in (shown, waiting):
        path.write_text("x")
        os.utime(path, (0, 0))
    hand_over(settings, cage, FakeTerminal())
    assert (shown.exists(), waiting.exists()) == (False, True)


def test_listener_is_recognised_from_its_process(tmp_path):
    fake = tmp_path / "claude"
    fake.write_text("import subprocess, sys\nprint(subprocess.run(['sleep', '0']).returncode, flush=True)\nsys.stdin.read()\n")
    for word, expected in (("remote-control", True), ("--print", False)):
        proc = subprocess.Popen([sys.executable, str(fake), word], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        try:
            proc.stdout.readline()
            assert remote.spawned_by_listener(proc.pid) is expected
        finally:
            proc.communicate(b"")


@pytest.mark.parametrize("claude", ["running", "launching", "just started"])
def test_second_claude_is_never_started_and_the_refusal_says_so(settings, cage, monkeypatch, claude):
    """Two quick messages must not start two sessions; the second comes before Claude reports itself."""
    monkeypatch.setattr(remote, "process_age_s", lambda pid: 1 if claude == "just started" else 3600)
    monkeypatch.setattr(remote, "live_terminal_session", lambda cage_dir: claude == "running")
    monkeypatch.setattr(remote, "launch_under_way", lambda settings, slug: claude == "launching")
    # a Claude that has reported itself may be in proj-2, with proj free again
    terminal = FakeTerminal(occupied=["proj"] if claude == "just started" else ["proj-2"])
    assert "not delivered" in hand_over(settings, cage, terminal)
    assert terminal.started == []
    assert prompt_files(cage) == []


def test_another_program_in_the_terminal_does_not_stop_the_phone(settings, cage, monkeypatch):
    """An Antigravity session left open there refused every message (2026-12-21)."""
    monkeypatch.setattr(remote, "process_age_s", lambda pid: 3600)
    terminal = FakeTerminal(occupied=["proj", "proj-2"])
    assert "session 'proj-3' on the computer" in hand_over(settings, cage, terminal)
    assert [name for name, _, _ in terminal.started] == ["proj-3"]


def test_failed_launch_leaves_the_message_in_the_phones_session(settings, cage):
    assert hand_over(settings, cage, FakeTerminal(error="no daemon")) is None
    assert prompt_files(cage) == []


def test_launch_delivers_the_exact_message_with_a_terminal_type(tmp_path, cage):
    """Runs the real shell line: quotes, newlines and a leading dash must arrive unchanged."""
    out = tmp_path / "argv"
    probe = tmp_path / "probe"
    probe.write_text(f'#!/bin/sh\nprintf "%s\\0" "$TERM" "$@" > {out}\n')
    probe.chmod(0o755)
    settings = remote.Settings.load({"HOME": str(tmp_path), "CCAGE_REMOTE_LAUNCH": str(probe)})
    terminal = FakeTerminal()
    hand_over(settings, cage, terminal)
    (path,) = prompt_files(cage)
    assert path.stat().st_mode & 0o077 == 0
    env = {k: v for k, v in os.environ.items() if k != "TERM"}
    subprocess.run(["bash", "-c", terminal.started[0][2]], env=env, check=True)
    assert out.read_text().split("\0")[:-1] == ["xterm-256color", "--", " " + MESSAGE]
    assert prompt_files(cage) == []


def test_message_cannot_become_an_option_or_subcommand_and_slash_commands_stay_first():
    assert remote.as_argument("--resume x") == " --resume x"
    assert remote.as_argument("update") == " update"
    assert remote.as_argument("/checkpoint") == "/checkpoint"


def test_terminal_does_not_inherit_the_phone_sessions_credentials(monkeypatch):
    seen = []
    monkeypatch.setattr(remote, "_run", lambda argv, env=None: seen.append(env) or subprocess.CompletedProcess(argv, 0, "", ""))
    monkeypatch.setattr(remote.Shpool, "_shell", lambda self, name: None)
    monkeypatch.setenv("CLAUDE_CODE_SESSION_ACCESS_TOKEN", "secret")
    monkeypatch.setenv("CCAGE_SLOT", "another")
    remote.Shpool().start("proj", Path("/tmp"), "echo hi")
    assert not {"secret", "another"} & set(seen[0].values())
    assert seen[0]["PATH"] == os.environ["PATH"]


@pytest.mark.skipif(shutil.which("tmux") is None, reason="tmux not installed")
def test_tmux_session_runs_detached_and_is_busy_until_it_ends(monkeypatch):
    with tempfile.TemporaryDirectory(dir="/tmp") as sockets:  # a socket path has to be short
        monkeypatch.setenv("TMUX_TMPDIR", sockets)
        monkeypatch.delenv("TMUX", raising=False)
        monkeypatch.setattr(remote, "_run_apart", remote._run)  # CI has no user systemd
        tmux = remote.Tmux()
        assert tmux.occupant("my.proj") is None
        assert tmux.start("my.proj", Path(sockets), "pwd > out; sleep 60") == ""
        try:
            out = Path(sockets, "out")
            deadline = time.monotonic() + 10
            while not (out.exists() and out.read_text()) and time.monotonic() < deadline:
                time.sleep(0.02)
            assert out.read_text().strip() == sockets
            assert remote.process_age_s(tmux.occupant("my.proj")) < 60
        finally:
            subprocess.run(["tmux", "kill-server"], check=False, capture_output=True)


def test_background_process_left_by_an_old_session_does_not_make_it_busy():
    """Such a process refused every phone message to three projects (2026-12-18)."""
    name = f"ccage-test-{os.getpid()}"
    env = {**os.environ, "SHPOOL_SESSION_NAME": name}
    leftover = subprocess.Popen(["sleep", "30"], env=env)
    daemon = None
    try:
        assert remote.Shpool().occupant(name) is None
        line = f"SHPOOL_SESSION_NAME={name} sleep 30 & echo $!; wait"
        daemon = subprocess.Popen(["/usr/bin/shpool", "-c", line], executable="/bin/bash", stdout=subprocess.PIPE, text=True)
        session = int(daemon.stdout.readline())
        assert remote.Shpool().occupant(name) == session
        os.kill(session, 9)
    finally:
        leftover.kill()
        leftover.wait()
        if daemon is not None:
            daemon.communicate()


def test_shpool_runs_the_line_as_its_command_not_a_start_command(monkeypatch):
    calls = []
    monkeypatch.setattr(remote, "_run", lambda argv, env=None: calls.append(argv) or subprocess.CompletedProcess(argv, 0, "", ""))
    monkeypatch.setattr(remote.Shpool, "_shell", lambda self, name: None)
    assert remote.Shpool().start("proj", Path("/tmp"), "echo hi") == ""
    (argv,) = calls
    assert argv[:3] == ["systemd-run", "--user", "--scope"]  # not part of the listener's service
    assert argv[argv.index("-c") + 1] == "bash -ic 'echo hi'"
    assert "-s" not in argv


@pytest.mark.parametrize(
    ("argv", "idle"),
    [
        (["bash", "--norc", "-i"], True),
        (["-bash"], True),
        (["bash", "-ic", "ccage-auto"], False),  # still starting what it was given
        (["python3", "/x/ccage-auto"], False),  # the shell replaced itself with its last command
        ([], False),
    ],
)
def test_only_a_bare_shell_counts_as_idle(monkeypatch, argv, idle):
    """A running session taken for idle is killed by the next hand-over."""
    monkeypatch.setattr(remote, "process_argv", lambda pid: argv)
    monkeypatch.setattr(remote, "has_child", lambda pid: False)
    assert remote.idle_shell(1) is idle
    monkeypatch.setattr(remote, "has_child", lambda pid: True)
    assert not remote.idle_shell(1)


ARCHIVED = {"response_shape": {"external_metadata": {"archive_container_stop_pending_epoch": 1}}}


@pytest.mark.parametrize(
    ("reply", "expected"),
    [
        (ARCHIVED, remote.CardState.ARCHIVED),
        ({"response_shape": {"external_metadata": {}}}, remote.CardState.LIVE),
        ({"response_shape": {"external_metadata": None}}, remote.CardState.LIVE),
        ({"error": "changed"}, remote.CardState.UNKNOWN),
        (["changed"], remote.CardState.UNKNOWN),
        (OSError("network down"), remote.CardState.UNKNOWN),
    ],
)
def test_only_the_services_own_marker_counts_as_archived(settings, cage, reply, expected):
    def fetch(*_):
        if isinstance(reply, Exception):
            raise reply
        return reply

    assert remote.card_state(settings, cage, "session_1", fetch) is expected


def test_launch_marker_holds_only_while_its_shell_lives(settings):
    proc = subprocess.Popen(["sleep", "60"])
    try:
        remote.mark_launch(settings, "proj", proc.pid)
        assert remote.launch_under_way(settings, "proj")
        remote.clear_launch(settings, "proj", proc.pid + 1)  # an older launch finishing late
        assert remote.launch_under_way(settings, "proj")
    finally:
        proc.kill()
        proc.wait()
    assert not remote.launch_under_way(settings, "proj")


def test_ended_shell_nobody_has_collected_yet_does_not_hold_the_launch(settings):
    proc = subprocess.Popen(["sleep", "30"])
    remote.mark_launch(settings, "proj", proc.pid)
    proc.kill()
    os.waitid(os.P_PID, proc.pid, os.WEXITED | os.WNOWAIT)  # ended, and still in the process table
    assert Path(f"/proc/{proc.pid}").exists()
    assert not remote.launch_under_way(settings, "proj")
    proc.wait()


def test_session_under_ccage_auto_is_told_from_a_plain_one(tmp_path, monkeypatch):
    fake = tmp_path / "ccage-auto"
    fake.write_text("sleep 30 & echo $!; wait\n")
    proc = subprocess.Popen(["bash", str(fake)], stdout=subprocess.PIPE, text=True)
    child = int(proc.stdout.readline())
    while remote.process_argv(child)[:1] != ["sleep"]:  # until then it is still a copy of its shell
        time.sleep(0.01)
    try:
        assert remote.under_ccage_auto(child)
        monkeypatch.setattr(remote, "parent_pid", lambda pid: 1)
        assert not remote.under_ccage_auto(child)
    finally:
        os.kill(child, 9)
        proc.communicate()


def test_shell_back_at_its_prompt_does_not_hold_the_launch(settings):
    """Ctrl-C while Claude starts: the `claude` function ends without saying so."""
    proc = subprocess.Popen(["bash", "-c", "read -r _; sleep 30; :"], stdin=subprocess.PIPE)
    try:
        remote.mark_launch(settings, "proj", proc.pid)
        assert remote.launch_under_way(settings, "proj")  # new: between two steps
        old = time.time() - settings.settle_s - 1
        os.utime(settings.state_dir / "proj.launch.json", (old, old))
        assert not remote.launch_under_way(settings, "proj")
        proc.stdin.write(b"\n")
        proc.stdin.flush()
        while not remote.has_child(proc.pid):
            time.sleep(0.01)
        assert remote.launch_under_way(settings, "proj")
    finally:
        for pid in (*remote.descendants(proc.pid), proc.pid):
            os.kill(pid, 9)
        proc.communicate()


def test_message_survives_a_launch_that_fails(tmp_path, cage):
    settings = remote.Settings.load({"HOME": str(tmp_path), "CCAGE_REMOTE_LAUNCH": "no-such-command"})
    terminal = FakeTerminal()
    hand_over(settings, cage, terminal)
    subprocess.run(["bash", "-c", terminal.started[0][2]], check=False, stderr=subprocess.DEVNULL)
    (path,) = prompt_files(cage)
    assert MESSAGE in path.read_text()


def test_message_too_long_for_a_command_stays_in_the_phones_session(settings, cage):
    terminal = FakeTerminal()
    assert hand_over(settings, cage, terminal, payload={"prompt": "é" * 60_000, "cwd": "/tmp"}) is None
    assert terminal.started == []


def test_slot_session_is_launched_in_its_slot(settings):
    assert "CCAGE_SLOT=two;" in remote.launch_line(settings, remote.slot_of("proj--two", Path("/x/proj")), None)
    assert "CCAGE_SLOT='';" in remote.launch_line(settings, remote.slot_of("proj", Path("/x/proj")), None)
    assert remote.slot_of("my--proj", Path("/x/my--proj")) == ""  # a folder of that name, not a slot


def test_reused_pid_does_not_block_a_project(settings, monkeypatch):
    remote.mark_launch(settings, "proj", os.getpid())
    started = remote.start_ticks(os.getpid())
    monkeypatch.setattr(remote, "start_ticks", lambda pid: started + 1)
    assert not remote.launch_under_way(settings, "proj")


def test_settings_file_is_read_and_a_bad_terminal_names_the_fix(tmp_path):
    folder = tmp_path / ".config" / "ccage"
    folder.mkdir(parents=True)
    (folder / "remote.env").write_text("# note\nCCAGE_REMOTE_LAUNCH='ccage-auto --model x'\nCCAGE_REMOTE_TERMINAL=tmux\n")
    loaded = remote.Settings.load({"HOME": str(tmp_path)})
    assert (loaded.launch, loaded.terminal) == ("ccage-auto --model x", remote.TerminalKind.TMUX)
    with pytest.raises(ValueError, match="shpool, tmux"):
        remote.Settings.load({"HOME": str(tmp_path), "CCAGE_REMOTE_TERMINAL": "screen"})

"""A running ccage-auto goes on under a newly installed version: same process, same session, nothing lost
(until 2026-12-22 a fix reached only the sessions started after it)."""
import dataclasses
import fcntl
import json
import os
import pty
import re
import shutil
import signal
import struct
import subprocess
import termios
import threading
import time
import types
from pathlib import Path

import pytest

from conftest import ROOT, load_ccage_auto

AUTO = load_ccage_auto("ccage_auto_takeover")

# Stands in for claude: counts on the screen without a pause, and writes down every byte it is typed.
SESSION = """
import os, signal, sys, threading, time, tty
tty.setraw(0)
open(sys.argv[1] + ".pid", "a").write("%d\\n" % os.getpid())
os.write(1, "\\u276f ".encode())
def count():
    for n in range(10**6):
        os.write(1, b"<%d>" % n); time.sleep(0.002)
threading.Thread(target=count, daemon=True).start()
typed = b""
def size(*_): open(sys.argv[1] + ".size", "w").write("%d" % os.get_terminal_size(0).columns)
signal.signal(signal.SIGWINCH, size)
with open(sys.argv[1], "ab", buffering=0) as log:
    while b"quit\\r" not in typed:
        data = os.read(0, 4096); typed += data; log.write(data)
os._exit(7)
"""


class Terminal:
    """The user's terminal: starts ccage-auto in it, keeps all it shows, types into it."""

    def __init__(self, command: list[str], cwd: Path, env: dict[str, str]) -> None:
        self.master, self.slave = pty.openpty()
        self.settings = self.settings_now()
        self.shown = b""
        self.process = subprocess.Popen(command, cwd=cwd, env=env, stdin=self.slave, stdout=self.slave,
                                        stderr=self.slave, start_new_session=True)
        threading.Thread(target=self._read, daemon=True).start()

    def settings_now(self) -> list:
        """Without PENDIN, which is no setting: a Mac's kernel raises it when a terminal leaves raw mode."""
        now = termios.tcgetattr(self.slave)
        now[3] &= ~termios.PENDIN
        return now

    def _read(self) -> None:
        while True:
            try:
                self.shown += os.read(self.master, 65536)
            except OSError:
                return

    def type(self, text: str) -> None:
        os.write(self.master, text.encode())


def _until(what, limit: float = float(os.environ.get("TEST_WAIT_S", "60"))) -> None:
    """Wait for a fact; the limit is only a backstop on a busy machine."""
    deadline = time.time() + limit
    while not what():
        assert time.time() < deadline, "waited in vain"
        time.sleep(0.02)


@pytest.fixture
def installed(tmp_path):
    """(install, launch): the real installer run from a copy of the repository, and a session of what it installed.
    A version that is only to be refused is put where the installer would put it, which takes a second less."""
    source, home, repo = tmp_path / "source", tmp_path / "home", tmp_path / "repo"
    for folder in ("bin", "lib", "share", "plugin"):
        shutil.copytree(ROOT / folder, source / folder, ignore=shutil.ignore_patterns("__pycache__"))
    for name in ("install.sh", "CHANGELOG.md"):
        shutil.copy(ROOT / name, source / name)
    repo.mkdir()
    home.mkdir()
    (tmp_path / "session.py").write_text(SESSION)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("CCAGE", "CCB_", "CLAUDE", "XDG_"))}
    env |= {"HOME": str(home), "SHELL": "/bin/bash", "CCAGE_NO_INTERACTIVE_RESOLVE": "1",
            "CCAGE_ROOT": str(tmp_path), "CCAGE_AUTOCK_POLL": "0.1", "CCAGE_AUTOCK_SCAN_WINDOW_S": "0",
            "CCAGE_AUTOCK_EXEC": f"exec python3 {tmp_path}/session.py {tmp_path}/typed"}
    script = source / "bin" / "ccage-auto"
    original = script.read_text()

    def install(change=lambda text: text, by_hand: bool = False) -> None:
        if by_hand:
            (home / ".local/bin/ccage-auto").write_text(change(original))
            (home / ".local/share/ccage/installed").write_text("broken")
            return
        script.write_text(change(original))
        subprocess.run(["bash", str(source / "install.sh"), "--shell", "bash"], env=env, check=True, capture_output=True)

    opened = []

    def launch() -> Terminal:
        opened.append(Terminal([str(home / ".local/bin/ccage-auto"), "--soft", "30"], repo.resolve(), env))
        return opened[-1]
    yield install, launch
    for terminal in opened:
        terminal.process.kill()
        os.close(terminal.slave)
        os.close(terminal.master)


def test_a_session_goes_on_under_the_new_version_and_never_under_a_broken_one(installed, tmp_path):
    install, launch = installed
    install()
    cage = tmp_path / ".claude-repo"
    folder = cage / "projects" / AUTO.cwd_slug(str((tmp_path / "repo").resolve()))
    folder.mkdir(parents=True)
    log, typed = cage / "ccage-autock.log", tmp_path / "typed"

    def logged(text: str) -> bool:
        return log.exists() and text in log.read_text()
    terminal = launch()
    _until(lambda: logged("TUI ready-marker seen"))
    # Over the soft line: the one nudge of this cycle is typed by the first version, never again by the next.
    (folder / "mine.jsonl").write_text(json.dumps({"type": "assistant", "message": {
        "model": "claude-opus-4-8", "usage": {"input_tokens": 350000}, "content": []}}) + "\n")
    _until(lambda: b"checkpoint" in typed.read_bytes() and typed.read_bytes().endswith(b"\r"))

    for refusals, (part, broken, why) in enumerate((
            ("def main():", "def main(:", "SyntaxError"),
            ("        self.tick_lock = threading.Lock()", "        self.tick_lock = threading.Lok()", "no attribute 'Lok'"),
            ("            self._refresh_control()\n", "            self._refresh_kontrol()\n", "_refresh_kontrol")), start=1):
        assert part in Path(AUTO.SCRIPT).read_text()
        install(lambda text: text.replace(part, broken), by_hand=True)
        _until(lambda: log.read_text().count("TAKEOVER refused") == refusals)
        assert why in log.read_text().splitlines()[-1]
    install(by_hand=True)                           # as it was: install.sh keeps a copy changed by hand

    keys = [f"k{n};" for n in range(4000)]
    typing = threading.Event()

    def user() -> None:
        for n, key in enumerate(keys):
            terminal.type(key)
            time.sleep(0.002)
            if n > 100 and typing.is_set():
                break
        terminal.type("end")
    fingers = threading.Thread(target=user)
    fingers.start()
    install(lambda text: text.replace("TAKEOVER done: this version", "TAKEOVER done: the second version"))
    _until(lambda: logged("TAKEOVER done: the second version"))
    fcntl.ioctl(terminal.slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 91, 0, 0))
    os.kill(terminal.process.pid, signal.SIGWINCH)  # the new version hears of a change of size, and at once
    _until(lambda: (tmp_path / "typed.size").exists() and (tmp_path / "typed.size").read_text() == "91")
    time.sleep(1)                                   # ten polls of the new version, the user typing on
    typing.set()
    fingers.join()
    terminal.type("quit\r")
    assert terminal.process.wait(timeout=60) == 7   # the session's own exit code, through both versions

    received = typed.read_bytes().decode()
    received = received[received.index("k0;"):]
    count = received.count("k")
    assert received == "".join(keys[:count]) + "endquit\r"          # every key, in order, and not a byte of ours
    assert (tmp_path / "typed.pid").read_text().count("\n") == 1    # the session was never started again
    screen = [int(n) for n in re.findall(rb"<(\d+)>", terminal.shown)]
    assert screen == list(range(len(screen))) and len(screen) > 500  # nothing it showed was lost
    assert log.read_text().count("soft threshold hit") == 1
    assert terminal.settings_now() == terminal.settings
    assert not [p.name for p in (tmp_path / "repo").iterdir() if p.name.startswith(".ccage")]


def _watcher(tmp_path: Path):
    return AUTO.build_watcher(AUTO.Config([]), str(tmp_path), str(tmp_path / "projects" / "x"), None, -1, None)


def test_every_field_of_the_watcher_and_the_gate_is_handed_over(tmp_path):
    before = _watcher(tmp_path)
    special = {"own_transcripts": {Path("/a.jsonl")}, "kw_skip_logged": {"why"}, "state": before.NUDGED,
               "question": [5.0, "Release it?"], "sup_seen": {"/job": 7}, "own_clears": [1.5],
               "sent": {"text": "a\udcff\0b", "path": None, "from": 0, "at": 1.0, "tries": 0}}
    carried = vars(before).keys() - before._REBUILT
    for n, name in enumerate(sorted(carried)):
        setattr(before, name, special.get(name, n + 0.5))
    before.tui_ready.set()
    before.gate.note_user_input(b"half a line\\")
    assert before.gate.admit(AUTO.Inject.SAY) is AUTO.Verdict.HOLD
    before.gate._held[AUTO.Inject.SAY] = dataclasses.replace(before.gate._held[AUTO.Inject.SAY], since=9.0)
    before.gate.tick()
    assert Path(AUTO.hold_path(str(tmp_path))).exists()
    handed = AUTO.Handover(1, 2, None, "/c", "/h", "/l", before.handed_over(), before.gate.handed_over())
    taken = AUTO.Handover.load(handed.dump())
    after = AUTO.build_watcher(AUTO.Config([]), str(tmp_path), str(tmp_path), None, -1, None, taken)
    assert {k: getattr(after, k) for k in carried} == {k: getattr(before, k) for k in carried}
    assert after.tui_ready.is_set() and after.start_time == before.start_time
    assert (after.gate.draft, after.gate.user_at) == (True, before.gate.user_at)
    assert after.gate._held == before.gate._held     # a message waits since it first did, not since the install
    after.gate.note_user_input(b"\r")                # after the backslash of the first version: a line break, no Enter
    assert after.gate.draft and after.gate.enter_at == 0.0
    after.gate.note_user_input(b"\r")
    after.gate.release(AUTO.Inject.SAY)
    assert not Path(AUTO.hold_path(str(tmp_path))).exists()          # the first version's, not left behind
    with pytest.raises(ValueError, match="format 99"):
        AUTO.Handover.load(json.dumps({**json.loads(handed.dump()), "format": 99}))


def test_an_install_replaces_a_file_whole_and_keeps_a_link(installed, tmp_path):
    install, _ = installed
    install()
    prefix = tmp_path / "home" / ".local"
    library, elsewhere = prefix / "share/ccage/lib/ccage_typed.py", tmp_path / "elsewhere.py"
    library.rename(elsewhere)
    library.symlink_to(os.path.relpath(elsewhere, library.parent))
    with (prefix / "bin/ccage-auto").open() as being_read:
        install(lambda text: text + "# the next version\n")
        assert being_read.read() == Path(AUTO.SCRIPT).read_text()     # the old one to its end
    assert (prefix / "bin/ccage-auto").read_text().endswith("# the next version\n")
    assert os.access(prefix / "bin/ccage-auto", os.X_OK)
    assert library.is_symlink() and not elsewhere.is_symlink()
    assert not list(tmp_path.rglob("*.new.*"))


def test_a_watcher_that_fails_says_so_and_still_takes_the_next_version(tmp_path, monkeypatch):
    watcher, logs, asked = _watcher(tmp_path), [], []

    def offer() -> None:
        asked.append(1)
        watcher.stop = True
    watcher.cfg.poll = 0.01
    watcher.takeover = types.SimpleNamespace(offer=offer)
    monkeypatch.setattr(watcher, "_log", logs.append)
    monkeypatch.setattr(watcher, "run", lambda: {}["gone"])
    watcher.watch()
    assert asked and logs[0].startswith("WATCHER FAILED, nothing watches this session: KeyError('gone')") and "Traceback" in logs[0]


def test_a_log_that_cannot_be_opened_costs_a_running_session_nothing(tmp_path):
    AUTO.open_log(str(tmp_path / "moved" / "log"), is_taken=True).write("lost")
    with pytest.raises(OSError):
        AUTO.open_log(str(tmp_path / "moved" / "log"), is_taken=False)


def test_an_offer_the_main_thread_never_took_is_withdrawn(tmp_path, monkeypatch):
    monkeypatch.setattr(AUTO, "TAKEOVER_WAIT_S", 0.05)
    replaced, logs = [], []
    installed = AUTO.Installed()
    installed.new = installed.running
    breaker = threading.Lock()
    takeover = AUTO.Takeover(installed, dict, breaker, logs.append)
    monkeypatch.setattr(takeover, "_rehearse", lambda: "")
    monkeypatch.setattr(takeover, "_replace", replaced.append)
    with breaker:
        takeover.offer()                             # never waits for the subagent watcher without end
    assert "put off: the subagent watcher" in logs[-1]
    takeover.offer()
    takeover.go()                                    # the terminal takes output again, too late
    assert not replaced and len(logs) == 1           # it is said once, not at every poll
    main = threading.Thread(target=takeover.go)      # asked again next poll, and there this time
    main.start()
    takeover.offer()
    main.join()
    assert len(replaced) == 1

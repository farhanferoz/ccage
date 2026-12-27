"""Tests for the `ccage remote` command line, units and card calls (lib/ccage_remote_cli.py)."""

import json
import os
import signal
import subprocess
import sys
import time
import urllib.error
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "lib"))

import ccage_remote as remote
import ccage_remote_cli as cli
import ccage_remote_listener as listener_side

pytestmark = pytest.mark.skipif(not Path("/proc/self/stat").exists(), reason="reads /proc (Linux only)")


@pytest.fixture
def home(tmp_path, monkeypatch):
    """A home with one project, `proj`, whose systemctl only records what it is asked."""
    for name in [n for n in os.environ if n.startswith("CCAGE_")] + ["XDG_CONFIG_HOME", "XDG_STATE_HOME"]:
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("CCAGE_REMOTE_PREFIX", "box")
    (tmp_path / "work").mkdir()
    cage = tmp_path / ".claude-proj"
    cage.mkdir()
    (cage / ".owning_path").write_text(f"{tmp_path / 'work'}\n")
    calls = []
    monkeypatch.setattr(
        cli, "systemctl", lambda *a: calls.append(" ".join(a)) or subprocess.CompletedProcess(a, 0, "inactive\n", "")
    )
    return tmp_path, calls


def turn_on(home_dir, slug="proj"):
    wants = home_dir / ".config/systemd/user/default.target.wants"
    wants.mkdir(parents=True, exist_ok=True)
    (wants / f"ccage-remote@{slug}.path").touch()
    (wants / f"ccage-remote@{slug}.service").touch()


def pointer(home_dir, text='{"sessionId": "session_9"}'):
    path = home_dir / ".claude-proj/projects/x/bridge-pointer.json"
    path.parent.mkdir(parents=True)
    path.write_text(text)
    return path


def test_installed_units_watch_the_cages_sessions_with_the_users_environment(home, monkeypatch):
    home_dir, _ = home
    monkeypatch.setenv("PATH", '/opt/my "tools"/100%:/usr/bin')
    cli.write_files(remote.Settings.load(), "/opt/ccage", ROOT / "share/systemd")
    units = cli.systemd_dir()
    assert f"PathChanged={home_dir}/.claude-%i/sessions" in (units / "ccage-remote@.path").read_text()
    assert not [p.name for p in units.iterdir() if "@CCAGE@" in p.read_text() or "@CAGE@" in p.read_text()]
    service = (units / "ccage-remote-check@.service").read_text()
    assert 'Environment="PATH=/opt/my \\"tools\\"/100%%:/usr/bin"' in service
    assert f'Environment="CCAGE_ROOT={home_dir}"' in service
    assert f"RestartPreventExitStatus={cli.NOT_LOGGED_IN} {listener_side.STOOD_DOWN}" in (units / "ccage-remote@.service").read_text()
    for name in ("ccage-remote@.service", "ccage-remote-check@.service"):
        assert "StartLimitIntervalSec=0" in (units / name).read_text()  # else a burst ends the watching
    hook = json.loads(cli.session_settings_path(remote.Settings.load()).read_text())
    assert hook["hooks"]["UserPromptSubmit"][0]["hooks"][0]["command"] == "/opt/ccage remote handoff"
    assert hook["crossSessionInbound"] == "accept"  # else a message is dropped before the hook can keep it


@pytest.fixture
def asked(home, monkeypatch):
    """`asked(words, typed, age_s)`: another session runs `open` with `words`; the owner typed `typed` that long ago."""
    home_dir, _ = home
    sender = home_dir / ".claude-other"
    talk = sender / "projects/x/talk.jsonl"
    talk.parent.mkdir(parents=True)
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(sender))
    started = []

    class Terminal:
        def occupant(self, name):
            return None

        def start(self, name, cwd, shell_line):
            started.append((name, cwd))
            return ""

    monkeypatch.setattr(remote, "terminal_backend", lambda kind: Terminal())

    def run(words, typed, age_s=60):
        row = {"type": "user", "entrypoint": "cli", "origin": {"kind": "human"}, "message": {"role": "user", "content": typed}}
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - age_s))
        talk.write_text(json.dumps({**row, "timestamp": stamp}) + "\n")
        return cli.main(["open", "proj", "the brief", "--owner", words]), started

    return run


REQUEST = "Can you start a session in proj and give it the brief?"


@pytest.mark.parametrize(
    "typed",
    [REQUEST, 'Can you start a session in "proj" and give it\nthe whole brief please?', "Open a session in proj."],
)
def test_session_opens_a_project_with_words_the_owner_typed(home, asked, typed):
    code, started = asked(typed, typed)
    assert (code, started) == (0, [("proj", home[0] / "work")])
    (first,) = (home[0] / ".claude-proj/handoff").glob("prompt-*.txt")
    text = first.read_text()
    assert text.lstrip().startswith("Started by the session box:other, because the owner asked:")
    assert "session in" in text and text.endswith("the brief")


@pytest.mark.parametrize(
    ("words", "typed", "age_s"),
    [
        ("Start a session in every project you like, now", REQUEST, 60),
        ("start a session in proj and give it the brief?", "Do not " + REQUEST[8:], 60),
        ("yes, do it", "yes, do it", 60),
        (REQUEST, REQUEST, 2 * 86400),
    ],
    ids=["not theirs", "their don't left out", "bare yes", "days old"],
)
def test_nothing_opens_without_the_owners_words(asked, capsys, words, typed, age_s):
    assert asked(words, typed, age_s) == (1, [])
    assert "ask them" in capsys.readouterr().err


def test_open_leaves_a_running_project_alone(asked, monkeypatch, capsys):
    monkeypatch.setattr(remote, "live_terminal_session", lambda cage: True)
    assert asked(REQUEST, REQUEST) == (1, [])
    assert "already running" in capsys.readouterr().err


def test_yield_names_the_card_only_for_a_project_that_is_on(home, capsys, monkeypatch):
    home_dir, _ = home
    monkeypatch.setattr(remote, "_call", lambda *a, **k: None)
    assert cli.main(["yield", "proj", str(os.getpid())]) == 0
    assert capsys.readouterr().out == ""
    turn_on(home_dir)
    assert cli.main(["yield", "proj", str(os.getpid())]) == 0
    assert capsys.readouterr().out == "box:proj\n"
    assert remote.launch_under_way(remote.Settings.load(), "proj")


def test_slot_of_a_project_that_is_on_gets_its_own_standing_card(home, capsys, monkeypatch):
    """Else nothing on the phone opens it again once it has closed (automl--rbc, 2026-12-23)."""
    home_dir, calls = home
    monkeypatch.setattr(remote, "_call", lambda *a, **k: None)

    def cage(slug, folder):
        (home_dir / folder).mkdir(exist_ok=True)
        (home_dir / f".claude-{slug}").mkdir(exist_ok=True)
        (home_dir / f".claude-{slug}/.owning_path").write_text(f"{home_dir / folder}\n")

    def start(slug):
        calls.clear()
        assert cli.main(["yield", slug, str(os.getpid())]) == 0
        return capsys.readouterr().out, [c for c in calls if c.startswith("enable")]

    cage("proj--two", "work")
    assert start("proj--two") == ("", [])  # the project itself is not on
    turn_on(home_dir)
    assert start("proj--two") == ("box:proj--two\n", ["enable ccage-remote@proj--two.service ccage-remote@proj--two.path"])
    assert "start ccage-remote@proj--two.path" in calls
    assert json.loads((home_dir / ".claude-proj--two/settings.json").read_text())["remoteControlAtStartup"] is True
    cage("proj--three", "elsewhere")  # another folder's session, not a slot of this project
    cage("proj--four", "proj--four")  # a folder of that very name
    assert start("proj--three") == start("proj--four") == ("", [])
    cage("proj--five", "work")
    (home_dir / ".claude-proj--five/settings.json").write_text('{"remoteControlAtStartup": false}')
    assert start("proj--five") == ("", [])  # the user said no; the wrapper hides the error, so the log has it
    assert "slot-not-on slug=proj--five" in (remote.Settings.load().state_dir / "remote.log").read_text()


def test_yield_that_fails_leaves_no_launch_behind(home, monkeypatch):
    home_dir, _ = home
    turn_on(home_dir)

    def interrupted(*_):
        raise KeyboardInterrupt

    monkeypatch.setattr(remote, "remove_listener_cards", interrupted)
    with pytest.raises(KeyboardInterrupt):
        cli.main(["yield", "proj", str(os.getpid())])
    assert not remote.launch_under_way(remote.Settings.load(), "proj")


def test_resume_ends_the_launch_and_gives_the_card_back(home):
    home_dir, calls = home
    turn_on(home_dir)
    remote.mark_launch(remote.Settings.load(), "proj", os.getpid())
    assert cli.main(["resume", "proj", str(os.getpid())]) == 0
    assert "start ccage-remote@proj.service" in calls


def test_check_never_asks_claude_whether_it_is_logged_in(home, monkeypatch):
    """That takes a second or more per project, and the check runs on every change."""
    home_dir, calls = home
    turn_on(home_dir)
    monkeypatch.setattr(cli, "logged_in", lambda settings, cage: pytest.fail("asked"))
    assert cli.main(["check"]) == 0
    assert "start ccage-remote@proj.service" in calls


def test_enable_makes_terminal_sessions_publish_a_card_unless_the_user_said_no(home, monkeypatch, capsys):
    home_dir, _ = home
    turn_on(home_dir)
    (cli.systemd_dir() / cli.UNITS[0]).touch()
    monkeypatch.setattr(cli, "logged_in", lambda settings, cage: True)
    path = home_dir / ".claude-proj/settings.json"
    path.write_text('{"statusLine": 1}')
    assert cli.main(["enable", "proj"]) == 0
    assert json.loads(path.read_text()) == {"statusLine": 1, "remoteControlAtStartup": True}
    path.write_text('{"remoteControlAtStartup": false}')
    assert cli.main(["enable", "proj"]) == 1
    assert "remoteControlAtStartup" in capsys.readouterr().err
    assert path.read_text() == '{"remoteControlAtStartup": false}'


def test_only_the_check_of_every_project_is_the_hourly_one(home, monkeypatch):
    turn_on(home[0])
    seen = []
    monkeypatch.setattr(cli.listener_side, "check", lambda *a, hourly: seen.append(hourly) or listener_side.Next.DONE)
    cli.main(["check", "proj"])
    cli.main(["check"])
    assert seen == [False, True]


def test_name_systemd_would_rewrite_is_refused(home, capsys):
    home_dir, _ = home
    (home_dir / ".claude-proj").rename(home_dir / ".claude-my proj")
    turn_on(home_dir)
    (cli.systemd_dir() / cli.UNITS[0]).touch()
    assert cli.main(["enable", "my proj"]) == 1
    assert "letters, digits" in capsys.readouterr().err


def test_one_broken_project_does_not_stop_the_check_of_the_others(home, capsys):
    home_dir, calls = home
    turn_on(home_dir, "gone")
    turn_on(home_dir)
    assert cli.main(["check"]) == 1
    assert "gone" in capsys.readouterr().err
    assert "start ccage-remote@proj.service" in calls


def test_listeners_card_is_archived_once_and_its_pointer_stays(home):
    """Without the pointer Claude refuses the next listener for minutes."""
    home_dir, _ = home
    path, settings, sent = pointer(home_dir), remote.Settings.load(), []

    def fail(*_):
        raise OSError("network down")

    cage = home_dir / ".claude-proj"
    assert not remote.remove_listener_cards(settings, cage, fail)
    for _ in range(2):
        assert remote.remove_listener_cards(settings, cage, lambda *a: sent.append(a[2:]))
    assert sent == [("session_9", "POST", "/archive", {})]
    assert path.exists()
    path.write_text('{"sessionId": "session_10"}')  # the next listener's
    assert remote.remove_listener_cards(settings, cage, lambda *a: sent.append(a[2:]))
    assert [card for card, *_ in sent] == ["session_9", "session_10"]

    def unknown(*_):
        raise urllib.error.HTTPError("url", 404, "Not Found", {}, None)

    path.write_text('{"sessionId": "session_11"}')
    assert remote.remove_listener_cards(settings, cage, unknown)
    assert not path.exists()


@pytest.mark.usefixtures("home")
def test_consent_is_added_to_the_cage_without_losing_anything():
    target = cli.project(remote.Settings.load(), "proj")
    path = target.cage / ".claude.json"
    path.write_text(json.dumps({"oauthAccount": {"id": "é"}, "projects": {str(target.path): {"keep": 1}}}))
    cli.accept_first_run_screens(target)
    data = json.loads(path.read_text())
    assert data["oauthAccount"] == {"id": "é"}
    assert data["projects"][str(target.path)] == {"keep": 1, "hasTrustDialogAccepted": True}
    assert path.stat().st_mode & 0o077 == 0
    path.write_text('{"oauthAcc')
    with pytest.raises(ValueError):
        cli.accept_first_run_screens(target)
    assert path.read_text() == '{"oauthAcc'


def test_listener_asks_for_permission_unless_the_machine_says_otherwise(home, monkeypatch):
    def mode():
        argv = cli.listener_argv(remote.Settings.load(), "proj", "/bin/bash")
        return argv[argv.index("--permission-mode") + 1], argv[argv.index("--name") + 1]

    assert mode() == ("default", "box:proj")
    monkeypatch.setenv("CCAGE_REMOTE_PERMISSION_MODE", "bypassPermissions")
    assert mode()[0] == "bypassPermissions"


def test_stopping_reaches_a_listener_below_an_interactive_shell(tmp_path):
    """bash -ic neither ends on the signal nor passes it on."""
    script = tmp_path / "claude.py"
    script.write_text("import os, time\nprint('pid', os.getpid(), flush=True)\nprint('already served by a terminal', flush=True)\ntime.sleep(60)\n")
    lines = []
    argv = ["bash", "--norc", "-ic", f"f() {{ ( {sys.executable} {script} ); local rc=$?; return $rc; }}; f", "bash"]
    why, _ = listener_side.run_listener(argv, tmp_path, 10, lines.append)
    assert why is listener_side.Ended.REFUSED
    pid = next(int(line.split()[1]) for line in lines if line.startswith("pid"))
    with pytest.raises(ProcessLookupError):
        os.kill(pid, signal.SIG_DFL)


def test_title_is_put_right_once_and_never_over_the_users(home):
    home_dir, _ = home
    settings, cage, titles = remote.Settings.load(), home_dir / ".claude-proj", []
    (cage / "sessions").mkdir()

    class Off:
        def active(self, slug):
            return False

        def lost_card(self, slug):
            return False

    def check(name, source):
        data = {"pid": os.getpid(), "entrypoint": "cli", "bridgeSessionId": "session_1", "name": name, "nameSource": source}
        (cage / "sessions/1.json").write_text(json.dumps(data))
        listener_side.check(settings, "proj", home_dir, Off(), set_title=lambda *a: titles.append(a[2:]) or True)

    check("my own name", "user")
    check("box:proj", "derived")
    assert titles == []
    check("proj-af", "derived")
    check("proj-af", "derived")
    assert titles == [("session_1", "box:proj")]
    check("proj-b2", "auto")  # after a /clear
    assert len(titles) == 2


def test_projects_that_share_a_sign_in_ask_about_that_one_and_come_back_together(home, monkeypatch, capsys):
    home_dir, calls = home
    turn_on(home_dir)
    monkeypatch.setattr(cli.shutil, "which", lambda name: None)
    assert cli.main([]) == 0  # claude cannot be asked: the list is still given
    assert "NO CARD: see `ccage remote logs proj`" in capsys.readouterr().out
    monkeypatch.setattr(cli.shutil, "which", lambda name: f"/bin/{name}")
    ran = []
    login_code = 1

    def run(argv, **kwargs):
        ran.append((argv[-1], kwargs["env"].get("CLAUDE_SECURESTORAGE_CONFIG_DIR")))
        return subprocess.CompletedProcess(argv, login_code if "login" in argv[-1] else 0, '{"loggedIn": false}', "")

    monkeypatch.setattr(cli.subprocess, "run", run)
    monkeypatch.delenv("CLAUDE_SECURESTORAGE_CONFIG_DIR", raising=False)
    assert cli.main([]) == 0
    assert "signed out: run `ccage remote login proj`" in capsys.readouterr().out
    assert cli.main(["login"]) == 1  # which project's sign-in?

    shared = home_dir / ".config/ccage/signin"
    shared.mkdir(parents=True)
    assert cli.main([]) == 0
    assert "signed out: run `ccage remote login`" in capsys.readouterr().out
    assert ran == [("--json", None), ("--json", str(shared))]
    turn_on(home_dir, "second")
    assert cli.main(["login"]) == 1
    assert "every project stays signed out" in capsys.readouterr().err
    assert not [c for c in calls if c.startswith("start")]
    login_code = 0
    assert cli.main(["login"]) == 0
    assert [c for c in calls if c.startswith("start")] == ["start ccage-remote@proj.service", "start ccage-remote@second.service"]


def test_requests_about_a_card_use_the_shared_sign_in(home, monkeypatch):
    home_dir, _ = home
    shared = home_dir / ".config/ccage/signin"
    shared.mkdir(parents=True)
    for folder, token in ((home_dir / ".claude-proj", "own"), (shared, "shared")):
        (folder / ".credentials.json").write_text(json.dumps({"claudeAiOauth": {"accessToken": token}}))
    asked = []

    def urlopen(request, timeout):
        asked.append(request.get_header("Authorization"))
        raise OSError("no network")

    monkeypatch.setattr(remote.urllib.request, "urlopen", urlopen)
    remote.archive_card(remote.Settings.load(), home_dir / ".claude-proj", "session_1")
    assert asked == ["Bearer shared"]


def test_the_owner_is_told_once_before_the_shared_sign_in_ends_and_once_when_it_has(home, monkeypatch):
    home_dir, _ = home
    shared, box = home_dir / ".config/ccage/signin", home_dir / "phone"
    status = {"--text": "Sign-in ends: between 2027-01-17 and 2027-01-20 (x)", "--json": '{"loggedIn": true}'}
    monkeypatch.setattr(cli, "_auth_status", lambda settings, cage, form: status[form])
    monkeypatch.setenv("CCAGE_REMOTE_NOTIFY", f'printf "%s\\n" "$1" >> {box}')

    def look(day):
        cli.tell_of_signin_end(remote.Settings.load(), home_dir / ".claude-proj", cli.datetime.date(2027, 1, day))
        return box.read_text().splitlines() if box.exists() else []

    remote.log(remote.Settings.load(), "allow", "makes the state folder")
    assert look(16) == []  # each project has its own sign-in
    shared.mkdir(parents=True)
    assert look(13) == []
    with monkeypatch.context() as broken:
        broken.setenv("CCAGE_REMOTE_NOTIFY", "exit 7")
        assert look(14) == []
    assert len(look(14)) == 1 and "17 January" in look(15)[0]  # tried again after the failure, then once
    status.update({"--text": "Not logged in", "--json": "garbage"})
    assert len(look(17)) == 1  # an answer that cannot be read is not "ended"
    status["--json"] = '{"loggedIn": false}'
    assert "has ended" in look(17)[1] and len(look(18)) == 2

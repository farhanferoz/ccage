"""`ccage remote`: the command line, the systemd units and the project list."""

from __future__ import annotations

import argparse
import contextlib
import dataclasses
import datetime
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import ccage_plan
import ccage_remote as remote
import ccage_remote_listener as listener_side
import ccage_typed
from ccage_remote import Settings

UNITS = ("ccage-remote@.service", "ccage-remote@.path", "ccage-remote-check@.service",
         "ccage-remote-check-all.service", "ccage-remote-check-all.timer")
NOT_LOGGED_IN = 3  # the service's RestartPreventExitStatus: a person has to act first
WHOLE_REQUEST_WORDS = 4  # fewer may be a bare "yes, do it", which says nothing without its question
# Fact: `claude auth status --text` (2.1.358) gives a span, "Sign-in ends: between 2027-01-17 and 2027-01-20 (...)".
SIGNIN_ENDS = re.compile(r"Sign-in ends:\D*(\d{4}-\d\d-\d\d)")
CONSENT_FLAGS = ("hasCompletedOnboarding", "remoteDialogSeen", "hasUsedRemoteControl")


@dataclasses.dataclass(frozen=True)
class Project:
    slug: str
    cage: Path
    path: Path


def unit(slug: str, kind: str = "service") -> str:
    return f"ccage-remote@{slug}.{kind}"


def systemctl(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["systemctl", "--user", *args], capture_output=True, text=True, check=False)


class SystemdListener:
    def __init__(self, settings: Settings) -> None:
        self._settle_s = settings.settle_s

    def active(self, slug: str) -> bool:
        state = systemctl("show", "-p", "ActiveState", "--value", unit(slug)).stdout.strip()
        return state in ("active", "activating", "reloading")

    def lost_card(self, slug: str) -> bool:
        shown = systemctl("show", "-p", "MainPID", "-p", "ActiveEnterTimestampMonotonic", unit(slug)).stdout
        values = dict(line.split("=", 1) for line in shown.splitlines() if "=" in line)
        pid, since_us = int(values.get("MainPID") or 0), int(values.get("ActiveEnterTimestampMonotonic") or 0)
        settled = since_us > 0 and time.monotonic() - since_us / 1e6 > self._settle_s
        return pid > 0 and settled and not listener_side.holds_session(pid)

    def start(self, slug: str) -> None:
        self._do("start", slug)

    def stop(self, slug: str) -> None:
        self._do("stop", slug)

    @staticmethod
    def _do(action: str, slug: str) -> None:
        res = systemctl(action, unit(slug))
        if res.returncode != 0:
            raise RuntimeError(f"systemctl --user {action} {unit(slug)}: {res.stderr.strip()}")


# ---- projects ------------------------------------------------------------------------------


def project(settings: Settings, name: str) -> Project:
    """The project called `name` (a cage's name, or a folder), from its cage's owner marker."""
    wanted = Path(name).expanduser().resolve() if name in (".", "..") or "/" in name else None
    for cage in sorted(settings.cage_root.glob(f"{settings.cage_prefix}*")):
        slug = cage.name[len(settings.cage_prefix) :]
        if wanted is None and slug != name:
            continue
        with contextlib.suppress(OSError):
            path = Path((cage / ".owning_path").read_text(encoding="utf-8").strip())
            if wanted is None or path.resolve() == wanted:
                if not path.is_dir():
                    raise ValueError(f"{name}: its folder {path} no longer exists")
                return Project(slug, cage, path)
    raise ValueError(f"{name}: no ccage project of that name; run `claude` once in its folder first")


def enabled_slugs() -> list[str]:
    """Every project that is on: the ones whose path unit is enabled."""
    wants = systemd_dir() / "default.target.wants"
    head, tail = unit("", "path").split(".")[0], ".path"
    return sorted(p.name[len(head) : -len(tail)] for p in wants.glob(f"{head}*{tail}"))


def is_slot_of_enabled(settings: Settings, target: Project, enabled: list[str]) -> bool:
    """Is `target` a second session (CCAGE_SLOT) in the folder of a project that is on?"""
    main = target.slug.partition(remote.SLOT_SEPARATOR)[0]
    with contextlib.suppress(ValueError):
        return main in enabled and project(settings, main).path == target.path
    return False


def _auth_status(settings: Settings, cage: Path, form: str) -> str:
    if shutil.which("claude") is None:
        raise ValueError(f"claude is not on PATH ({os.environ.get('PATH')}): run `ccage remote install` where it is")
    env = {**os.environ, "CLAUDE_CONFIG_DIR": str(cage)}
    if settings.shared_signin:
        env["CLAUDE_SECURESTORAGE_CONFIG_DIR"] = str(settings.shared_signin)
    return subprocess.run(["claude", "auth", "status", form], env=env, capture_output=True, text=True, check=False).stdout


def _signed_in(settings: Settings, cage: Path) -> bool | None:
    """None when Claude's answer cannot be read."""
    text = _auth_status(settings, cage, "--json")
    try:
        return bool(json.loads(text[text.index("{") :])["loggedIn"])
    except (ValueError, KeyError):
        return None


def logged_in(settings: Settings, cage: Path) -> bool:
    return _signed_in(settings, cage) is True


def tell_of_signin_end(settings: Settings, cage: Path, today: datetime.date) -> None:
    """Send the owner one message before the sign-in all projects share ends, and one if it has.

    Every card goes with it, so by then no session on the phone can say so. A message that
    could not be sent is tried again at the next hourly check.
    """
    if not settings.notify or settings.shared_signin is None:
        return
    found = SIGNIN_ENDS.search(_auth_status(settings, cage, "--text"))
    if found:
        end = datetime.date.fromisoformat(found[1])
        if (end - today).days > settings.signin_notice_days:
            return
        about, text = found[1], f"The Claude sign-in of all projects can end from {end:%-d %B}."
    elif _signed_in(settings, cage) is False:
        about, text = "ended", "The Claude sign-in of all projects has ended, and the phone cards with it."
    else:
        return
    sent = settings.state_dir / "signin-notice"
    if sent.exists() and sent.read_text(encoding="utf-8") == about:
        return
    text += f" To renew it, run on {socket.gethostname()}: ccage remote login"
    res = subprocess.run(["/bin/sh", "-c", settings.notify, "ccage", text], capture_output=True, text=True, check=False)
    if res.returncode:
        remote.log(settings, "signin-notice-failed", f"about={about} code={res.returncode} {res.stderr.strip()[:200]}")
        return
    remote.log(settings, "signin-notice-sent", f"about={about}")
    sent.write_text(about, encoding="utf-8")


def accept_first_run_screens(target: Project) -> None:
    """Answer the questions the listener would ask at a terminal it does not have."""

    def answer(data: dict[str, Any]) -> None:
        for flag in CONSENT_FLAGS:
            data[flag] = True
        entry = data.setdefault("projects", {}).setdefault(str(target.path), {})
        entry["hasTrustDialogAccepted"] = True

    _change_json(target.cage / ".claude.json", answer)


def publish_terminal_sessions(target: Project) -> None:
    """Have the project's terminal sessions publish a phone card, unless the user said no."""

    def switch_on(data: dict[str, Any]) -> None:
        if data.setdefault("remoteControlAtStartup", True) is not True:
            raise ValueError(
                f"{target.slug}: remoteControlAtStartup is off in {target.cage / 'settings.json'}, so its terminal "
                "sessions would have no card; remove that setting first"
            )

    _change_json(target.cage / "settings.json", switch_on)


def _change_json(path: Path, change: Callable[[dict[str, Any]], None]) -> None:
    """Apply `change` to a cage's JSON file. Raises ValueError, and leaves the file alone, when
    it does not parse: another session may be writing it."""
    text = path.read_text(encoding="utf-8") if path.exists() else ""
    data = json.loads(text) if text.strip() else {}
    before = json.dumps(data)
    change(data)
    if json.dumps(data) == before:
        return
    path = path.resolve()
    fd, tmp = tempfile.mkstemp(prefix=f"{path.name}.", dir=path.parent)  # mode 0600
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2, ensure_ascii=False)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


# ---- commands --------------------------------------------------------------------------------


def listener_argv(settings: Settings, slug: str, shell: str) -> list[str]:
    """The listener, started through the user's interactive shell as ccage-auto starts Claude,
    so the cage and everything their shell files set apply."""
    return [
        shell, "-ic", 'claude "$@"', shell, "remote-control",
        "--spawn", "same-dir",
        "--permission-mode", settings.permission_mode,
        "--capacity", str(settings.capacity),
        "--remote-control-session-name-prefix", settings.prefix,
        "--name", settings.card_name(slug),
        "--settings", str(session_settings_path(settings)),
    ]  # fmt: skip


def cmd_serve(settings: Settings, args: argparse.Namespace) -> int:
    target = project(settings, args.project)
    if not logged_in(settings, target.cage):
        print(f"not logged in: run `ccage remote login {target.slug}`", file=sys.stderr)
        return NOT_LOGGED_IN
    accept_first_run_screens(target)
    os.environ["CCAGE_SLOT"] = remote.slot_of(target.slug, target.path)  # the shell below picks its cage by it
    argv = listener_argv(settings, target.slug, os.environ.get("SHELL") or "/bin/sh")

    def echo(line: str) -> None:
        print(line, flush=True)

    try:
        return listener_side.serve(
            settings,
            target.slug,
            lambda: listener_side.run_listener(argv, target.path, settings.stop_timeout_s, echo),
        )
    except KeyboardInterrupt:  # how the service is stopped
        return 0


def _check(settings: Settings, slug: str, hourly: bool = False) -> listener_side.Next:
    target = project(settings, slug)
    return listener_side.settle(
        settings,
        target.cage,
        lambda: listener_side.check(settings, target.slug, target.path, SystemdListener(settings), hourly=hourly),
    )


def cmd_check(settings: Settings, args: argparse.Namespace) -> int:
    failed = 0
    for slug in args.projects or enabled_slugs():
        try:
            _check(settings, slug, hourly=not args.projects)
        except (ValueError, RuntimeError) as exc:
            remote.log(settings, "check-failed", f"slug={slug} {exc}")
            print(f"ccage remote: {exc}", file=sys.stderr)
            failed = 1
    if not args.projects and enabled_slugs():  # the hourly check
        tell_of_signin_end(settings, settings.cage_dir(enabled_slugs()[0]), datetime.date.today())
    return failed


def cmd_yield(settings: Settings, args: argparse.Namespace) -> int:
    """Before a terminal session: stop the listener, remove its card, print the card's name."""
    enabled = enabled_slugs()
    if args.project not in enabled:
        if remote.SLOT_SEPARATOR not in args.project:
            return 0
        target = project(settings, args.project)
        if not is_slot_of_enabled(settings, target, enabled):
            return 0
        # Else its card lives only as long as the session, and nothing on the phone opens it
        # again (2026-12-23). Its sign-in may come with this very start, so it is not asked for.
        try:
            turn_on(target)
        except (ValueError, RuntimeError) as exc:  # the wrapper shows no error: the session just starts
            remote.log(settings, "slot-not-on", f"slug={target.slug} {exc}")
            return 0
        remote.log(settings, "slot-on", f"slug={target.slug}")
    target = project(settings, args.project)
    with remote.project_lock(settings, target.slug):
        remote.mark_launch(settings, target.slug, args.pid)
        try:
            listener = SystemdListener(settings)
            if listener.active(target.slug):
                listener.stop(target.slug)
            remote.remove_listener_cards(settings, target.cage)
        except BaseException:  # Ctrl-C included: no launch follows
            remote.clear_launch(settings, target.slug, args.pid)
            raise
    remote.log(settings, "yield", f"slug={target.slug} shell={args.pid}")
    print(settings.card_name(target.slug))
    return 0


def cmd_resume(settings: Settings, args: argparse.Namespace) -> int:
    """After a terminal session: its launch is over, so the card goes back to the listener."""
    remote.clear_launch(settings, args.project, args.pid)
    if args.project in enabled_slugs():
        _check(settings, args.project)
    return 0


def cmd_handoff(_settings: Settings, _args: argparse.Namespace) -> int:
    return remote.handoff_hook()


def _asked_by_owner(words: str, within_s: float) -> tuple[bool, str]:
    """(True, the words) if the owner typed `words` in the last `within_s` seconds, else (False, what is wrong).

    As on a plan's `owner:` line: whole sentences of one message, or a short answer with its question
    (`"yes", to "Shall I open a session in X?"`); also a short message that is the request itself. What
    they mean is the session's to judge, as with every instruction; the log keeps them.
    """
    plain = re.sub(r'["\u201c\u201d]', "", words)  # a quotation inside them would end the quoted text early
    quoted = words if words.lstrip().startswith('"') else '"' + " ... ".join(filter(None, map(str.strip, plain.splitlines()))) + '"'
    config = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    typed = ccage_typed.OwnerWords(config, ccage_typed.session_project(config))
    since = time.time() - within_s
    asked, why = typed.quote(f"owner: {quoted}", since)
    if not asked and len(words.split()) >= WHOLE_REQUEST_WORDS and any(
        " ".join(message.text.split()).casefold() == " ".join(words.split()).casefold() for message in typed.typed(since)
    ):
        return True, quoted
    return asked, why


def cmd_open(settings: Settings, args: argparse.Namespace) -> int:
    """Open a closed project's session for another session, on the owner's word only."""
    target = project(settings, args.project)
    asked, why = _asked_by_owner(args.owner, settings.asked_within_s)
    if not asked:
        remote.log(settings, "open-refused", f"slug={target.slug} {why}")
        raise ValueError(
            f"{target.slug} was not opened: {why or 'these words could not be read as a quotation'}. Only the owner has a session "
            "opened: ask them, or leave the message for when they open it (`ccage-auto --say` in its folder)."
        )
    terminal = remote.terminal_backend(settings.terminal)
    name = remote.free_terminal(settings, target.slug, target.cage, terminal)
    if name is None:
        raise ValueError(f"{target.slug} is already running or starting: send the message to that session")
    sender = Path(os.environ.get("CLAUDE_CONFIG_DIR", "")).name.removeprefix(settings.cage_prefix) or "unknown"
    first = f"{ccage_plan.STARTED_BY}{settings.card_name(sender)}, because the owner asked: {why}\n\n{args.message}"
    if len(first.encode()) > remote.MAX_ARGUMENT_BYTES:
        raise ValueError(f"the message is over {remote.MAX_ARGUMENT_BYTES} bytes: put it in a file and name the file")
    error = remote.launch(settings, target.slug, target.cage, target.path, first, name, terminal)
    if error:
        raise RuntimeError(f"{target.slug} did not start: {error}")
    remote.log(settings, "opened", f"slug={target.slug} terminal={name} by={sender} owner: {why}")
    print(f"opened {settings.card_name(target.slug)} in terminal '{name}'")
    return 0


def turn_on(target: Project) -> None:
    """Enable the project's units and have its terminal sessions publish a card."""
    publish_terminal_sessions(target)
    (target.cage / "sessions").mkdir(exist_ok=True)
    _must("start", unit(target.slug, "path"))
    _must("enable", unit(target.slug), unit(target.slug, "path"))  # last: enabled is what counts as on


def cmd_enable(settings: Settings, args: argparse.Namespace) -> int:
    if not (systemd_dir() / UNITS[0]).exists():
        raise ValueError("the units are not installed: run `ccage remote install` first")
    for name in args.projects:
        target = project(settings, name)
        if not re.fullmatch(r"[A-Za-z0-9_.:-]+", target.slug):
            raise ValueError(f"{target.slug!r}: systemd needs a project name of letters, digits and _ . : - only")
        if not logged_in(settings, target.cage):
            raise ValueError(f"{target.slug} is not logged in: run `ccage remote login {target.slug}`")
        turn_on(target)
        _check(settings, target.slug)
        print(f"on: {target.slug} ({target.path}), card {settings.card_name(target.slug)}")
    return 0


def cmd_disable(settings: Settings, args: argparse.Namespace) -> int:
    for slug in args.projects:
        _must("disable", "--now", unit(slug, "path"), unit(slug))
        remote.remove_listener_cards(settings, settings.cage_dir(slug))
        print(f"off: {slug}")
    return 0


def cmd_login(settings: Settings, args: argparse.Namespace) -> int:
    shared = settings.shared_signin is not None
    if args.project is None and not shared:
        raise ValueError("each project has its own sign-in here: name the project")
    if args.project is None and not enabled_slugs():
        raise ValueError("no project is on: name the project to sign in from")
    target = project(settings, args.project or enabled_slugs()[0])
    shell = os.environ.get("SHELL") or "/bin/sh"
    env = {**os.environ, "CCAGE_SLOT": remote.slot_of(target.slug, target.path)}
    code = subprocess.run([shell, "-ic", "claude auth login"], cwd=target.path, env=env, check=False).returncode
    if not shared:
        return code or _back_on(target.slug)
    if code:
        if not logged_in(settings, target.cage):
            print("not signed in: every project stays signed out until `ccage remote login` succeeds, or until "
                  f"{settings.shared_signin} is removed and each uses its own sign-in again", file=sys.stderr)
        return code
    for slug in enabled_slugs():  # a running card is left alone; beside an open session `serve` stands down
        _must("start", unit(slug))
    return 0


def _back_on(slug: str) -> int:
    """A listener that stopped for want of a login starts again."""
    if slug in enabled_slugs():
        _must("restart", unit(slug))
    return 0


def cmd_restart(_settings: Settings, args: argparse.Namespace) -> int:
    for slug in args.projects:
        _must("restart", unit(slug))
    return 0


def cmd_logs(_settings: Settings, args: argparse.Namespace) -> int:
    units = [f"--unit={unit(args.project)}", f"--unit=ccage-remote-check@{args.project}.service"]
    return subprocess.run(["journalctl", "--user", *units, "-n", str(args.lines)], check=False).returncode


def _why_no_card(settings: Settings, slug: str) -> str:
    try:
        signed_in = _signed_in(settings, settings.cage_dir(slug))
    except ValueError:  # claude is not on PATH here: the list still says what is known
        signed_in = None
    if signed_in is not False:
        return f"NO CARD: see `ccage remote logs {slug}`"
    return "NO CARD, signed out: run `ccage remote login" + ("`" if settings.shared_signin else f" {slug}`")


def cmd_status(settings: Settings, _args: argparse.Namespace) -> int:
    slugs = enabled_slugs()
    if not slugs:
        print("no project is on; turn one on with `ccage remote enable <project>`")
        return 0
    listener = SystemdListener(settings)
    width = max(map(len, slugs))
    for slug in slugs:
        session = remote.live_terminal_session(settings.cage_dir(slug))
        if session is not None:
            state = f"terminal session (pid {session.pid})" + ("" if session.card else ", no phone card")
        elif remote.launch_under_way(settings, slug):
            state = "terminal session starting; if it stays so, a start-up screen is waiting for a key"
        else:
            state = "waiting for a message" if listener.active(slug) else _why_no_card(settings, slug)
        if kept := remote.kept_messages(settings.cage_dir(slug)):
            state += f"; {len(kept)} from other sessions, shown at its next start"
        print(f"{slug:{width}}  {state}")
    print(f"decisions: {settings.state_dir / 'remote.log'}")
    return 0


# ---- installation --------------------------------------------------------------------------------


def systemd_dir() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "systemd" / "user"


def session_settings_path(settings: Settings) -> Path:
    return settings.config_dir / "remote-session-settings.json"


def _must(*args: str) -> None:
    res = systemctl(*args)
    if res.returncode != 0:
        raise RuntimeError(f"systemctl --user {' '.join(args)}: {res.stderr.strip()}")


def service_environment(settings: Settings) -> str:
    """What the services need of the installing shell: they start with systemd's environment."""
    values = {
        "PATH": os.environ.get("PATH", ""),
        "SHELL": os.environ.get("SHELL") or "/bin/sh",
        "CCAGE_ROOT": str(settings.cage_root),
        "CCAGE_PREFIX": settings.cage_prefix,
    }
    quoted = (f"{key}={value}".replace("\\", "\\\\").replace('"', '\\"').replace("%", "%%") for key, value in values.items())
    return "\n".join(f'Environment="{item}"' for item in quoted)


def write_files(settings: Settings, ccage: str, templates: Path) -> None:
    """The units, and the settings file of the listener's sessions: the hand-over hook, and `accept` for other
    sessions' messages, so that each reaches the hook, which keeps it and shows Claude nothing. Without it a
    message from another permission mode is held, shown on the phone and dropped after five minutes; `refuse`
    would drop it too, and a sender over Remote Control is told of neither (2026-12-22)."""
    target = systemd_dir()
    target.mkdir(parents=True, exist_ok=True)
    for name in UNITS:
        text = (templates / name).read_text(encoding="utf-8")
        text = text.replace("@ENVIRONMENT@", service_environment(settings))
        text = text.replace("@CCAGE@", ccage).replace("@CAGE@", f"{settings.cage_root}/{settings.cage_prefix}%i")
        (target / name).write_text(text, encoding="utf-8")
    hook = {"type": "command", "command": f"{ccage} remote handoff", "timeout": 30}
    settings.config_dir.mkdir(parents=True, exist_ok=True)
    content = json.dumps(
        {"crossSessionInbound": "accept", "hooks": {"UserPromptSubmit": [{"hooks": [hook]}]}}, indent=2) + "\n"
    session_settings_path(settings).write_text(content, encoding="utf-8")


def cmd_install(settings: Settings, _args: argparse.Namespace) -> int:
    if shutil.which("systemctl") is None:
        raise ValueError("`ccage remote` needs Linux with systemd; the rest of ccage works without it")
    program = settings.terminal.value
    if shutil.which(program) is None:
        raise ValueError(f"{program} is not on PATH: install it, or set CCAGE_REMOTE_TERMINAL")
    ccage = shutil.which("ccage")
    if ccage is None:
        raise ValueError("ccage is not on PATH: run install.sh first")
    searched = systemctl("show", "-p", "UnitPath", "--value").stdout.split()
    if str(systemd_dir()) not in searched:
        raise ValueError(f"systemd does not read {systemd_dir()}: unset XDG_CONFIG_HOME for this command, or is there no user session?")
    write_files(settings, ccage, Path(os.environ["CCAGE_SHARE"]) / "systemd")
    _must("daemon-reload")
    _must("enable", "--now", UNITS[-1])
    if "no" in subprocess.run(
        ["loginctl", "show-user", str(os.getuid()), "-p", "Linger", "--value"], capture_output=True, text=True, check=False
    ).stdout.split():
        print("note: the cards go when you log out; `loginctl enable-linger` keeps them.")
    print("installed. Put `export CCAGE_REMOTE=1` in your shell files, then `ccage remote enable <project>`.")
    return 0


def cmd_uninstall(settings: Settings, _args: argparse.Namespace) -> int:
    slugs = enabled_slugs()
    if slugs:
        cmd_disable(settings, argparse.Namespace(projects=slugs))
    if (systemd_dir() / UNITS[-1]).exists():
        _must("disable", "--now", UNITS[-1])
    for name in UNITS:
        (systemd_dir() / name).unlink(missing_ok=True)
    session_settings_path(settings).unlink(missing_ok=True)
    if shutil.which("systemctl") is not None:
        _must("daemon-reload")
    print("removed the units; remote.env is kept")
    return 0


def parser() -> argparse.ArgumentParser:
    top = argparse.ArgumentParser(prog="ccage remote", description="One phone card per project (Remote Control).")
    sub = top.add_subparsers(dest="command")

    def add(name: str, func: Callable[[Settings, argparse.Namespace], int], text: str) -> argparse.ArgumentParser:
        cmd = sub.add_parser(name, help=text, description=text)
        cmd.set_defaults(func=func)
        return cmd

    add("status", cmd_status, "Who holds each project's card (the default).")
    add("install", cmd_install, "Install the systemd units and the hand-over hook.")
    add("uninstall", cmd_uninstall, "Turn every project off and remove the units.")
    add("enable", cmd_enable, "Turn projects on.").add_argument("projects", nargs="+")
    add("disable", cmd_disable, "Turn projects off.").add_argument("projects", nargs="+")
    add("login", cmd_login, "Log a project in; all of them when they share one sign-in.").add_argument("project", nargs="?")
    add("restart", cmd_restart, "Restart a project's listener.").add_argument("projects", nargs="+")
    opened = add("open", cmd_open, "Open a closed project's session with a first message, because the owner asked for it.")
    opened.add_argument("project")
    opened.add_argument("message")
    opened.add_argument("--owner", required=True, metavar="WORDS", help="the owner's own words that ask for it, as typed")
    logs = add("logs", cmd_logs, "A project's listener log.")
    logs.add_argument("project")
    logs.add_argument("-n", "--lines", type=int, default=40)
    add("check", cmd_check, "Internal: put projects in the right state now.").add_argument("projects", nargs="*")
    add("serve", cmd_serve, "Internal: run a project's listener.").add_argument("project")
    add("handoff", cmd_handoff, "Internal: the phone message hook.")
    for name, func, text in (
        ("yield", cmd_yield, "Internal: a terminal session is starting."),
        ("resume", cmd_resume, "Internal: a terminal session has ended."),
    ):
        cmd = add(name, func, text)
        cmd.add_argument("project")
        cmd.add_argument("pid", type=int)
    return top


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    try:
        settings = Settings.load()
        return args.func(settings, args) if args.command else cmd_status(settings, args)
    except (ValueError, RuntimeError) as exc:
        print(f"ccage remote: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())

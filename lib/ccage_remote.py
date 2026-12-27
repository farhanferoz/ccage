"""Phone (Remote Control) sessions for ccage projects: the logic behind `ccage remote`.

One phone card per project. While nothing runs in a terminal, a background listener
(`claude remote-control`) holds the card. The first message sent to it is handed to
`ccage-auto` in a terminal session the computer can open; that session then publishes
itself as the project's only card. Archiving the card asks the session to checkpoint
and close, and the listener brings a fresh card back.

Facts the code rests on were measured on 2026-12-18 and are stated where they are used.
Linux only: processes are read from /proc.
"""

from __future__ import annotations

import contextlib
import dataclasses
import enum
import fcntl
import itertools
import json
import os
import shlex
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from collections.abc import Iterator, Mapping
from pathlib import Path
from typing import Callable, Protocol

from ccage_plan import PEER_PREFIXES

API_BASE = "https://api.anthropic.com"
# Facts of the session service, which is undocumented: the headers Claude Code itself sends.
API_HEADERS = {"anthropic-version": "2023-06-01", "anthropic-beta": "ccr-byoc-2025-07-29"}
LISTENER_WORD = "remote-control"  # fact: the listener's own argv word
MAX_ARGUMENT_BYTES = 100_000  # fact: Linux refuses a single argument of 128 KiB or more
KEEP_PROMPT_S = 7 * 86400
PROMPT = "prompt"  # <cage>/handoff/prompt-*: the first message of a session being launched
KEPT = "message"  # <cage>/handoff/message-*: read by share/hooks/resume_autoload.sh, which moves it to shown/
NOT_FOUND = 404  # fact: HTTP status; the service no longer knows the card
SHELLS = frozenset({"bash", "dash", "fish", "ksh", "sh", "zsh"})
MAX_HOOK_DEPTH = 6  # fact: hook <- shell <- claude <- listener, with two to spare


# ---- settings ---------------------------------------------------------------------------


class TerminalKind(enum.Enum):
    SHPOOL = "shpool"
    TMUX = "tmux"


@dataclasses.dataclass(frozen=True)
class Settings:
    """Everything a machine may want different, from `remote.env` and the environment."""

    prefix: str
    permission_mode: str
    capacity: int
    terminal: TerminalKind
    launch: str
    term: str
    api_timeout_s: float
    retry_delay_s: float  # between two looks at something in flight
    check_attempts: int  # how many looks one event gets
    asked_within_s: float  # how old the owner's words may be that have a session opened
    settle_s: float  # a card lost sooner than this after a start is not replaced at once
    stop_timeout_s: float  # a listener that has not ended by then is killed
    notify: str  # shell command that sends its first argument to the owner's phone; "" sends nothing
    signin_notice_days: float  # how long before the shared sign-in can end the owner is told
    cage_root: Path
    cage_prefix: str
    config_dir: Path
    state_dir: Path

    @classmethod
    def load(cls, env: Mapping[str, str] | None = None) -> Settings:
        """Settings from `<config>/ccage/remote.env`; an environment variable wins over the file."""
        env = os.environ if env is None else env
        home = Path(env.get("HOME") or str(Path.home()))
        config_dir = Path(env.get("XDG_CONFIG_HOME") or home / ".config") / "ccage"
        values = {**_read_env_file(config_dir / "remote.env"), **env}

        def get(key: str, default: str) -> str:
            return values.get(f"CCAGE_REMOTE_{key}") or default

        terminal = get("TERMINAL", TerminalKind.SHPOOL.value)
        try:
            kind = TerminalKind(terminal)
        except ValueError:
            allowed = ", ".join(k.value for k in TerminalKind)
            raise ValueError(f"CCAGE_REMOTE_TERMINAL={terminal!r}: set it to one of {allowed}") from None

        def number(key: str, default: float) -> float:
            raw = get(key, str(default))
            try:
                value = float(raw)
            except ValueError:
                value = -1.0
            if not 0 < value < float("inf"):
                raise ValueError(f"CCAGE_REMOTE_{key}={raw!r}: set it to a number above 0")
            return value

        return cls(
            prefix=get("PREFIX", socket.gethostname().split(".")[0]),
            permission_mode=get("PERMISSION_MODE", "default"),
            capacity=max(1, int(number("CAPACITY", 32))),
            terminal=kind,
            launch=get("LAUNCH", "ccage-auto"),
            term=get("TERM", "xterm-256color"),
            api_timeout_s=number("API_TIMEOUT_S", 6),
            retry_delay_s=number("RETRY_DELAY_S", 10),
            check_attempts=max(1, int(number("CHECK_ATTEMPTS", 6))),
            asked_within_s=number("ASKED_WITHIN_S", 86400),
            settle_s=number("SETTLE_S", 30),
            stop_timeout_s=number("STOP_TIMEOUT_S", 15),
            notify=get("NOTIFY", ""),
            signin_notice_days=number("SIGNIN_NOTICE_DAYS", 3),
            cage_root=Path(values.get("CCAGE_ROOT") or home),
            cage_prefix=values.get("CCAGE_PREFIX") or ".claude-",
            config_dir=config_dir,
            state_dir=Path(env.get("XDG_STATE_HOME") or home / ".local" / "state") / "ccage" / "remote",
        )

    def cage_dir(self, slug: str) -> Path:
        return self.cage_root / f"{self.cage_prefix}{slug}"

    @property
    def shared_signin(self) -> Path | None:
        """The folder of the one sign-in all projects use; None when each has its own.

        share/claude-isolation.sh names the same folder.
        """
        folder = self.config_dir / "signin"
        return folder if folder.is_dir() else None

    def card_name(self, slug: str) -> str:
        return f"{self.prefix}:{slug}"


def _read_env_file(path: Path) -> dict[str, str]:
    """`KEY=value` lines of `path`, shell quotes removed; `{}` when there is no such file."""
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except FileNotFoundError:
        return {}
    out: dict[str, str] = {}
    for raw in lines:
        line = raw.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            out[key.strip()] = " ".join(shlex.split(value))
    return out


def log(settings: Settings, decision: str, detail: str) -> None:
    """One line per decision, the ones that do nothing included, so "did it run?" has an answer."""
    settings.state_dir.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    with (settings.state_dir / "remote.log").open("a", encoding="utf-8", errors="replace") as fh:
        fh.write(f"{stamp} pid={os.getpid()} {decision} {detail}\n")


# ---- processes --------------------------------------------------------------------------


def process_argv(pid: int) -> list[str]:
    try:
        raw = Path(f"/proc/{pid}/cmdline").read_bytes()
    except OSError:
        return []
    return raw.decode(errors="replace").rstrip("\0").split("\0")


def _stat_fields(pid: int) -> list[str]:
    """`/proc/<pid>/stat` from the state field on (the name before it may hold spaces)."""
    try:
        return Path(f"/proc/{pid}/stat").read_text().rpartition(")")[2].split()
    except OSError:
        return []


def parent_pid(pid: int) -> int:
    fields = _stat_fields(pid)
    return int(fields[1]) if fields else 0


def start_ticks(pid: int) -> int:
    """When `pid` started, in clock ticks since boot; 0 if it is gone. Tells a reused pid apart.

    A process that has ended but was not collected by its parent yet (state Z) is gone.
    """
    fields = _stat_fields(pid)
    return int(fields[19]) if fields and fields[0] != "Z" else 0


def process_age_s(pid: int) -> float:
    """Seconds since `pid` started."""
    uptime = float(Path("/proc/uptime").read_text(encoding="ascii").split()[0])
    return uptime - start_ticks(pid) / os.sysconf("SC_CLK_TCK")


def _parents() -> dict[int, int]:
    """Every process and its parent."""
    return {int(p.name): parent_pid(int(p.name)) for p in Path("/proc").iterdir() if p.name.isdigit()}


def has_child(pid: int) -> bool:
    return pid in _parents().values()


def descendants(root: int) -> set[int]:
    """Every process below `root`."""
    parents = _parents()
    found: set[int] = set()
    level = {root}
    while level:
        level = {pid for pid, parent in parents.items() if parent in level} - found
        found |= level
    return found


def idle_shell(pid: int) -> bool:
    """Is `pid` a shell waiting at its prompt?

    A shell given a command (`bash -ic ...`) replaces itself with the last one, so a running
    session may have no child process at all: the program itself has to be looked at.
    """
    argv = process_argv(pid)
    if not argv or Path(argv[0].lstrip("-")).name not in SHELLS or has_child(pid):
        return False
    return not any(arg.startswith("-") and not arg.startswith("--") and "c" in arg for arg in argv[1:])


def _at_or_above(pid: int, wanted: Callable[[list[str]], bool]) -> bool:
    """Does a process at or above `pid` have an argv that is `wanted`?"""
    for _ in range(MAX_HOOK_DEPTH):
        if pid <= 1:
            return False
        if wanted(process_argv(pid)):
            return True
        pid = parent_pid(pid)
    return False


def spawned_by_listener(pid: int) -> bool:
    return _at_or_above(pid, lambda argv: LISTENER_WORD in argv[:3])


def under_ccage_auto(pid: int) -> bool:
    return _at_or_above(pid, lambda argv: any(Path(arg).name == "ccage-auto" for arg in argv[:3]))


SLOT_SEPARATOR = "--"  # fact: how the claude wrapper joins a project's name and its slot


def slot_of(slug: str, project_dir: Path) -> str:
    """The slot of cage `name--slot` (CCAGE_SLOT), or '' for a project's main session, which a
    folder that is itself called `name--slot` has too."""
    return "" if project_dir.name == slug else slug.partition(SLOT_SEPARATOR)[2]


# ---- a project's live terminal session ---------------------------------------------------


@dataclasses.dataclass(frozen=True)
class TerminalSession:
    """A live interactive Claude session, from the cage's `sessions/<pid>.json`."""

    pid: int
    card: str | None
    title: str | None = None
    renamed_by_user: bool = False


def live_terminal_session(cage_dir: Path) -> TerminalSession | None:
    for path in sorted((cage_dir / "sessions").glob("*.json")):
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue  # being written, or just removed
        if not isinstance(data, dict) or data.get("entrypoint") != "cli":
            continue
        pid = data.get("pid")
        started = start_ticks(pid) if isinstance(pid, int) and pid > 0 else 0
        # fact: `procStart` is the process's start in clock ticks; a stale file's pid may be reused
        if started and str(data.get("procStart", started)) == str(started):
            card = data.get("bridgeSessionId")
            return TerminalSession(
                pid=pid,
                card=str(card) if card else None,
                title=data.get("name"),
                # fact: Claude's own names carry one of these two sources; /clear brings one back
                renamed_by_user=data.get("nameSource") not in (None, "", "auto", "derived"),
            )
    return None


# ---- launch marker and lock -------------------------------------------------------------


@contextlib.contextmanager
def project_lock(settings: Settings, slug: str) -> Iterator[None]:
    """One holder at a time per project, so a start and a stand-down never interleave."""
    settings.state_dir.mkdir(parents=True, exist_ok=True)
    with (settings.state_dir / f"{slug}.lock").open("w") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        yield


def _marker_path(settings: Settings, slug: str) -> Path:
    return settings.state_dir / f"{slug}.launch.json"


def mark_launch(settings: Settings, slug: str, pid: int) -> None:
    """Record that shell `pid` is starting, or running, the project's terminal session.

    Claude writes its session file only once it is up. Without this, a sync in that gap
    saw neither a listener nor a session and started the listener again (2026-12-18 08:35).
    """
    settings.state_dir.mkdir(parents=True, exist_ok=True)
    path = _marker_path(settings, slug)
    tmp = path.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_text(json.dumps({"pid": pid, "start": start_ticks(pid)}), encoding="utf-8")
    tmp.replace(path)


def clear_launch(settings: Settings, slug: str, pid: int) -> None:
    """Drop the marker, unless a newer launch owns it."""
    path = _marker_path(settings, slug)
    with contextlib.suppress(OSError, json.JSONDecodeError):
        if json.loads(path.read_text(encoding="utf-8")).get("pid") == pid:
            path.unlink()


def forget_launch(settings: Settings, slug: str) -> None:
    """Drop a marker that no longer counts. Left there, the next command typed in the same
    window would give its shell a child and make it count again."""
    _marker_path(settings, slug).unlink(missing_ok=True)


def launch_under_way(settings: Settings, slug: str) -> bool:
    """Is the launching shell alive and busy with it? A dead or reused pid never blocks a project.

    Nor does a shell back at its prompt: Ctrl-C while Claude starts ends the `claude`
    function before it can say so. A new marker is trusted for a while without a child,
    because the shell has none between two steps of a launch.
    """
    path = _marker_path(settings, slug)
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        pid, start = int(data["pid"]), int(data["start"])
        age = time.time() - path.stat().st_mtime
    except (OSError, ValueError, KeyError, TypeError):
        return False
    return start > 0 and start_ticks(pid) == start and (age < settings.settle_s or has_child(pid))


# ---- terminals the computer can open -----------------------------------------------------


class TerminalBackend(Protocol):
    """A program that keeps named terminal sessions running with nobody attached."""

    def occupant(self, name: str) -> int | None:
        """The shell of session `name` while it runs something; None when it is idle or absent."""

    def start(self, name: str, cwd: Path, shell_line: str) -> str:
        """Run `shell_line` in a new detached session, replacing an idle one; '' or the error."""


def _run(argv: list[str], env: Mapping[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(argv, env=env, capture_output=True, text=True, check=False, stdin=subprocess.DEVNULL)
    except FileNotFoundError:
        return subprocess.CompletedProcess(argv, 127, "", f"{argv[0]}: not found on PATH")


def _run_apart(argv: list[str]) -> subprocess.CompletedProcess[str]:
    """Run `argv` outside this service. The hand-over runs inside the listener's, and a
    terminal server it happened to start there would die when the listener is stopped. Such a
    server also keeps its first environment, so the session's own (its access token, its slot)
    stays out."""
    private = ("CLAUDE", "ANTHROPIC", "CCAGE_SLOT")
    env = {key: value for key, value in os.environ.items() if not key.startswith(private)}
    return _run(["systemd-run", "--user", "--scope", "--quiet", "--collect", *argv], env)


class Shpool:
    def _shell(self, name: str) -> int | None:
        wanted = f"SHPOOL_SESSION_NAME={name}".encode()
        for proc in Path("/proc").iterdir():
            if not proc.name.isdigit():
                continue
            try:
                inside = wanted in (proc / "environ").read_bytes().split(b"\0")
            except OSError:
                continue
            # Only shpool's own child is the session. Background processes it left behind keep
            # the variable for as long as they live, under another parent.
            parent = process_argv(parent_pid(int(proc.name))) if inside else []
            if parent and Path(parent[0]).name == "shpool":
                return int(proc.name)
        return None

    def occupant(self, name: str) -> int | None:
        shell = self._shell(name)
        return None if shell is None or idle_shell(shell) else shell

    def start(self, name: str, cwd: Path, shell_line: str) -> str:
        if self._shell(name) is not None:
            _run(["shpool", "kill", name])
        # `-c`, never `-s`: with a start command shpool shows nothing until the shell's first
        # prompt, which never comes, so an attached terminal stays black (2026-12-18).
        command = shlex.join(["bash", "-ic", shell_line])
        res = _run_apart(["shpool", "attach", "-b", "-d", str(cwd), "-c", command, name])
        return "" if res.returncode == 0 else res.stderr.strip() or f"shpool exited {res.returncode}"


class Tmux:
    @staticmethod
    def _name(name: str) -> str:
        return name.replace(".", "_").replace(":", "_")  # fact: tmux stores these two as _

    def occupant(self, name: str) -> int | None:
        res = _run(["tmux", "list-panes", "-s", "-t", f"={self._name(name)}", "-F", "#{pane_pid}"])
        panes = map(int, res.stdout.split()) if res.returncode == 0 else ()
        return next((pid for pid in panes if not idle_shell(pid)), None)

    def start(self, name: str, cwd: Path, shell_line: str) -> str:
        _run(["tmux", "kill-session", "-t", f"={self._name(name)}"])
        command = shlex.join(["bash", "-ic", shell_line])
        res = _run_apart(["tmux", "new-session", "-d", "-s", self._name(name), "-c", str(cwd), command])
        return "" if res.returncode == 0 else res.stderr.strip() or f"tmux exited {res.returncode}"


def terminal_backend(kind: TerminalKind) -> TerminalBackend:
    return {TerminalKind.SHPOOL: Shpool, TerminalKind.TMUX: Tmux}[kind]()


# ---- the phone card, as the session service records it ------------------------------------


class CardState(enum.Enum):
    LIVE = "live"
    ARCHIVED = "archived"
    UNKNOWN = "unknown"


def _call(settings: Settings, cage_dir: Path, card: str, method: str, action: str = "", body: object = None) -> object:
    """One request about `card`; the reply. Raises OSError, ValueError or KeyError when it fails."""
    creds = json.loads(((settings.shared_signin or cage_dir) / ".credentials.json").read_text(encoding="utf-8"))
    headers = {**API_HEADERS, "Authorization": f"Bearer {creds['claudeAiOauth']['accessToken']}"}
    with contextlib.suppress(OSError, ValueError, KeyError, TypeError):
        config = json.loads((cage_dir / ".claude.json").read_text(encoding="utf-8"))
        headers["x-organization-uuid"] = str(config["oauthAccount"]["organizationUuid"])
    # fact: the service's name for `session_<id>` is `cse_<id>`
    cse_id = "cse_" + card.removeprefix("session_") if card.startswith("session_") else card
    data = None
    if body is not None:
        data, headers["Content-Type"] = json.dumps(body).encode(), "application/json"
    url = f"{API_BASE}/v1/code/sessions/{cse_id}{action}"
    request = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(request, timeout=settings.api_timeout_s) as resp:
        text = resp.read()
    return json.loads(text) if text.strip() else None


class Removal(enum.Enum):
    """What became of a request to take a card off the phone."""

    REMOVED = "removed"
    NOT_KNOWN = "was unknown to the service"
    FAILED = "failed"  # the service could not be asked


def archive_card(settings: Settings, cage_dir: Path, card: str, call: Callable[..., object] | None = None) -> Removal:
    try:
        (call or _call)(settings, cage_dir, card, "POST", "/archive", {})
    except (OSError, ValueError, KeyError, TypeError) as exc:
        if getattr(exc, "code", None) != NOT_FOUND:
            log(settings, "card-not-removed", f"card={card} {type(exc).__name__}: {exc}")
            return Removal.FAILED
        log(settings, "card-removed", f"card={card} {Removal.NOT_KNOWN.value}")
        return Removal.NOT_KNOWN
    log(settings, "card-removed", f"card={card}")
    return Removal.REMOVED


def _fetch_session(settings: Settings, cage_dir: Path, card: str) -> object:
    return _call(settings, cage_dir, card, "GET")


def set_card_title(settings: Settings, cage_dir: Path, card: str, title: str) -> bool:
    try:
        _call(settings, cage_dir, card, "PUT", body={"title": title})
    except (OSError, ValueError, KeyError, TypeError) as exc:
        log(settings, "title-failed", f"card={card} {type(exc).__name__}: {exc}")
        return False
    log(settings, "title-set", f"card={card} title={title}")
    return True


def _archived_path(settings: Settings, cage_dir: Path) -> Path:
    return settings.state_dir / f"{cage_dir.name}.archived.json"


def forget_archived_cards(settings: Settings, cage_dir: Path) -> None:
    """A listener is about to start and may take an archived card over, live again if the
    owner restored it: the next terminal session has to archive it once more."""
    _archived_path(settings, cage_dir).unlink(missing_ok=True)


def remove_listener_cards(
    settings: Settings, cage_dir: Path, call: Callable[..., object] | None = None, keep: str | None = None
) -> bool:
    """Archive the cards a stopped listener left, so the terminal session's (`keep`) is the
    only one. False when one is still there.

    Claude keeps the listener's card in `projects/*/bridge-pointer.json`, and that file stays:
    with it the next listener takes its folder over at once, finds the card archived and makes
    a new one. Without it Claude's service takes the next listener for a stranger and refuses
    it for minutes, "already served by a terminal" (2026-12-18). Cards already archived are
    remembered until a listener starts, so each costs one request a session.
    """
    record = _archived_path(settings, cage_dir)
    try:
        archived = set(json.loads(record.read_text(encoding="utf-8")))
    except (OSError, ValueError, TypeError):
        archived = set()
    all_gone, still_named = True, set()
    for pointer in sorted((cage_dir / "projects").glob("*/bridge-pointer.json")):
        try:
            data = json.loads(pointer.read_text(encoding="utf-8"))
            card = str(data["sessionId"])
        except (OSError, ValueError, KeyError, TypeError) as exc:
            log(settings, "card-not-removed", f"card=? {type(exc).__name__}: {exc}")
            all_gone = False
            continue
        # fact: a listener's pointer says `standalone`; another kind is not ours to archive
        if card == keep or data.get("source", "standalone") != "standalone":
            continue
        removal = Removal.REMOVED if card in archived else archive_card(settings, cage_dir, card, call)
        if removal is Removal.REMOVED:
            still_named.add(card)
        elif removal is Removal.NOT_KNOWN:
            pointer.unlink(missing_ok=True)  # nothing left to take over
        else:
            all_gone = False
    if still_named != archived:
        settings.state_dir.mkdir(parents=True, exist_ok=True)
        record.write_text(json.dumps(sorted(still_named)), encoding="utf-8")
    return all_gone


def card_state(
    settings: Settings,
    cage_dir: Path,
    card: str,
    fetch: Callable[[Settings, Path, str], object] = _fetch_session,
) -> CardState:
    """Was `card` archived on the phone?

    An archived card carries `external_metadata.archive_container_stop_pending_epoch`; a
    live one does not (read 2026-12-18; undocumented). A dropped network also disconnects a
    card, so anything unreadable or oddly shaped is UNKNOWN, and UNKNOWN never closes a session.
    """
    try:
        record = fetch(settings, cage_dir, card)
    except (OSError, ValueError, KeyError, TypeError) as exc:
        log(settings, "card-unknown", f"card={card} {type(exc).__name__}: {exc}")
        return CardState.UNKNOWN
    shape = record.get("response_shape", record) if isinstance(record, dict) else None
    if not isinstance(shape, dict) or "external_metadata" not in shape:
        log(settings, "card-unknown", f"card={card} reply has no external_metadata")
        return CardState.UNKNOWN
    meta = shape["external_metadata"] or {}
    archived = isinstance(meta, dict) and bool(meta.get("archive_container_stop_pending_epoch"))
    state = CardState.ARCHIVED if archived else CardState.LIVE
    log(settings, f"card-{state.value}", f"card={card}")
    return state


# ---- the hand-over: a phone message becomes a terminal session ----------------------------


def as_argument(prompt: str) -> str:
    """`prompt` so that Claude's command line cannot take it for an option or a subcommand.

    ccage-auto removes the `--` before it and adds its own options after it, so "- fix this"
    or "update" would reach Claude bare. A leading space makes either one plain text; a slash
    command has to stay first in the message and is neither.
    """
    return prompt if prompt.startswith("/") else f" {prompt}"


def launch_line(settings: Settings, slot: str, prompt_file: Path | None) -> str:
    """The shell line that starts the terminal session, with the phone's message if there is one."""
    # A detached session has no TERM, and Claude then never draws its screen (2026-12-18).
    line = f"export TERM={shlex.quote(settings.term)} COLORTERM=truecolor; "
    line += f"export CCAGE_SLOT={shlex.quote(slot)}; "  # always: the terminal server may hold another
    if prompt_file is None:
        return line + settings.launch
    quoted = shlex.quote(str(prompt_file))
    # The file goes only once the session has ended well: a launch that fails must not lose it.
    return line + f'{settings.launch} -- "$(cat {quoted})" && rm -f {quoted}'


def free_terminal(settings: Settings, slug: str, cage_dir: Path, terminal: TerminalBackend) -> str | None:
    """The terminal to start the project in: `slug`, or `slug-2` and so on while another program
    holds the one before. None when the project's Claude session is running or starting.

    What a terminal runs says nothing about Claude: an Antigravity session left open in the
    project's terminal refused every phone message (2026-12-21). A terminal started a moment
    ago counts as a launch, because Claude has not reported itself yet.
    """
    if live_terminal_session(cage_dir) or launch_under_way(settings, slug):
        return None
    name, numbers = slug, itertools.count(2)
    while (shell := terminal.occupant(name)) is not None:
        if process_age_s(shell) < settings.settle_s:
            return None
        name = f"{slug}-{next(numbers)}"
    return name


def launch(
    settings: Settings, slug: str, cage_dir: Path, cwd: Path, prompt: str, name: str, terminal: TerminalBackend
) -> str:
    """Start the project's session in terminal `name` with `prompt` as its first message; '' or the error."""
    prompt_file = _write_private(cage_dir, PROMPT, as_argument(prompt)) if prompt.strip() else None
    error = terminal.start(name, cwd, launch_line(settings, slot_of(slug, cwd), prompt_file))
    if error and prompt_file is not None:
        prompt_file.unlink(missing_ok=True)
    return error


def _from_peer(payload: object) -> bool:
    """Is this hook input another session's message, not something the owner typed?"""
    return isinstance(payload, dict) and str(payload.get("prompt") or "").lstrip().startswith(PEER_PREFIXES)


def handoff(
    settings: Settings,
    payload: object,
    config_dir: Path,
    terminal: TerminalBackend,
    from_listener: bool,
) -> str | None:
    """Move a phone-started session to a terminal. The text to show on the phone, or None to let
    the message through to the session it was typed in."""
    if not isinstance(payload, dict):
        log(settings, "allow", "unreadable hook input")
        return None
    if not from_listener:
        log(settings, "allow", "not a listener's session")
        return None
    if not config_dir.name.startswith(settings.cage_prefix):
        log(settings, "allow", f"no cage in CLAUDE_CONFIG_DIR={config_dir}")
        return None
    slug = config_dir.name[len(settings.cage_prefix) :]
    prompt = str(payload.get("prompt") or "")
    if _from_peer(payload):
        # On 2026-12-22 other sessions' messages opened 18 sessions, 10 of them for an "INFO:".
        kept = _write_private(config_dir, KEPT, prompt.strip() + "\n")
        log(settings, "block-peer-kept", f"slug={slug} file={kept.name} {' '.join(prompt.split())[:200]}")
        return f"Another session's message, kept for '{slug}': it is shown when you next open the project. Nothing was started."
    name = free_terminal(settings, slug, config_dir, terminal)
    if name is None:
        log(settings, "block-busy", f"slug={slug}")
        return (
            f"A Claude session for '{slug}' is already running or starting on {settings.prefix}. This "
            f"message was not delivered: open '{settings.card_name(slug)}' again in a few seconds and resend it."
        )
    cwd = Path(str(payload.get("cwd") or Path.cwd()))
    if len(prompt.encode()) > MAX_ARGUMENT_BYTES:
        log(settings, "allow-too-long", f"slug={slug}")
        return None
    error = launch(settings, slug, config_dir, cwd, prompt, name, terminal)
    if error:
        log(settings, "allow-launch-failed", f"slug={slug} {error[:200]}")
        return None  # the phone's session keeps the message rather than losing it
    log(settings, "block-handed-over", f"slug={slug} terminal={name} cwd={cwd}")
    return (
        f"Moved to a terminal session. This card closes in a few seconds; open "
        f"'{settings.card_name(slug)}' again (your message is already in it), or open session "
        f"'{name}' on the computer."
    )


def kept_messages(config_dir: Path) -> list[Path]:
    """Other sessions' messages that no session has been shown yet, oldest first."""
    return sorted((config_dir / "handoff").glob(f"{KEPT}-*.txt"))


def _write_private(config_dir: Path, kind: str, prompt: str) -> Path:
    """The message in a file only its owner can read. What was delivered, or belongs to a launch that
    failed, goes after a week; a kept message stays until a session has been shown it."""
    folder = config_dir / "handoff"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    for old in (*folder.glob(f"{PROMPT}-*.txt"), *folder.glob(f"shown/{KEPT}-*.txt")):
        if time.time() - old.stat().st_mtime > KEEP_PROMPT_S:
            old.unlink(missing_ok=True)
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) if kind == KEPT else ""
    path = folder / f"{kind}-{stamp}{'-' if stamp else ''}{time.time_ns()}.txt"
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w", encoding="utf-8", errors="replace") as fh:
        fh.write(prompt)
    return path


def handoff_hook() -> int:
    """The UserPromptSubmit hook: hook input on stdin, a block decision (or nothing) on stdout."""
    try:
        payload: object = json.load(sys.stdin)
    except ValueError:
        payload = None
    try:
        settings = Settings.load()
        reason = handoff(
            settings,
            payload,
            Path(os.environ.get("CLAUDE_CONFIG_DIR", "")),
            terminal_backend(settings.terminal),
            spawned_by_listener(os.getppid()),
        )
    except Exception as exc:
        # A hook that fails lets the prompt through, and the listener's Claude would act on it unasked.
        if not _from_peer(payload):
            raise
        print(f"ccage remote: another session's message was not kept: {exc!r}", file=sys.stderr)
        reason = f"Another session's message could not be kept and is lost ({type(exc).__name__}: {exc}). Nothing was started."
    if reason is not None:
        print(json.dumps({"decision": "block", "reason": reason}))
    return 0

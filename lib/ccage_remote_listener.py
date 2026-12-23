"""The listener side of `ccage remote`: who holds a project's phone card, and when that changes.

Nothing here runs on a short timer. `check` is run by an event (a change in the cage's
`sessions` folder, or a terminal session ending) and brings the project to the state it
should be in; running it twice does nothing more. `serve` runs the listener and reacts to
what the listener prints.
"""

from __future__ import annotations

import contextlib
import dataclasses
import enum
import json
import os
import signal
import subprocess
import time
from collections.abc import Callable
from pathlib import Path
from typing import Protocol

import ccage_remote as remote
from ccage_remote import CardState, Removal, Settings

# Facts: what `claude remote-control` prints (2.1.352, read from its journal 2026-12-18).
REFUSED_TEXT = "already served by a terminal"
# An archived card prints the first and, as its process is killed, the last (2026-12-18).
SESSION_ENDED_TEXTS = ("Session disconnected", "Session completed", "Session failed")
STOPPING_TEXT = "Shutting down"
SESSION_EXIT_LOOKS, SESSION_EXIT_LOOK_S = 20, 0.1  # up to 2 s for an ended session's process to go
STOOD_DOWN = 4  # `serve`'s exit code for it; the service is not restarted on this one
CHANGE_LOOK_S = 0.2  # between two looks at the folder, only while a check is already waiting
SESSION_ARG = "--sdk-url"  # fact: an argument only the listener's own sessions carry

SESSION_DONE_MARKER = ".ccage-session-done"  # and ".<slot>": ccage-auto's session_done_marker()
CLOSE_REQUEST = (
    "The owner archived this session's phone card, which means: close this session. "
    "Run /checkpoint now (a plain checkpoint), then run `touch {marker}` in the "
    "project folder and stop; ccage-auto closes the session once the turn is quiet."
)


def close_request(slug: str, project_dir: Path) -> str:
    slot = remote.slot_of(slug, project_dir)
    return CLOSE_REQUEST.format(marker=SESSION_DONE_MARKER + (f".{slot}" if slot else ""))


# ---- check: one step towards the right state ----------------------------------------------


class Next(enum.Enum):
    DONE = "done"
    AGAIN = "again"  # something is in flight that may raise no event of its own


class Listener(Protocol):
    """The background service that holds a project's card while no terminal session runs."""

    def active(self, slug: str) -> bool: ...

    def start(self, slug: str) -> None: ...

    def stop(self, slug: str) -> None: ...

    def lost_card(self, slug: str) -> bool:
        """Has it been running for a while without any session, and so without a card?"""
        ...


@dataclasses.dataclass(frozen=True)
class SeenCard:
    """The last card a terminal session had, kept because it vanishes from the session's file."""

    pid: int
    card: str
    close_sent: bool = False
    title: str | None = None  # the name Claude had given it when its title was last put right


def _seen_path(settings: Settings, slug: str) -> Path:
    return settings.state_dir / f"{slug}.card.json"


def read_seen(settings: Settings, slug: str) -> SeenCard | None:
    try:
        return SeenCard(**json.loads(_seen_path(settings, slug).read_text(encoding="utf-8")))
    except (OSError, ValueError, TypeError):
        return None


def write_seen(settings: Settings, slug: str, seen: SeenCard) -> None:
    settings.state_dir.mkdir(parents=True, exist_ok=True)
    path = _seen_path(settings, slug)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(dataclasses.asdict(seen)), encoding="utf-8")
    tmp.replace(path)


def say(slug: str, project_dir: Path, text: str) -> bool:
    """Queue `text` for the project's ccage-auto session; False when it was not accepted."""
    env = {**os.environ, "CCAGE_SLOT": remote.slot_of(slug, project_dir)}
    try:
        res = subprocess.run(["ccage-auto", "--say", text], cwd=project_dir, env=env, capture_output=True, check=False)
    except OSError:
        return False
    return res.returncode == 0


def check(
    settings: Settings,
    slug: str,
    project_dir: Path,
    listener: Listener,
    card_state: Callable[[Settings, Path, str], CardState] = remote.card_state,
    send: Callable[[str, Path, str], bool] = say,
    can_close: Callable[[int], bool] = remote.under_ccage_auto,
    set_title: Callable[[Settings, Path, str, str], bool] = remote.set_card_title,
    archive: Callable[[Settings, Path, str], Removal] = remote.archive_card,
    hourly: bool = False,
) -> Next:
    """Bring `slug` to the state it should be in: one card, held by whoever should hold it.

    Only the `hourly` check looks for a listener that lost its card unnoticed: just after an
    archive `serve` is replacing the card itself, and a restart then would get in its way.
    """
    with remote.project_lock(settings, slug):
        cage = settings.cage_dir(slug)
        session = remote.live_terminal_session(cage)
        if session is None:
            if remote.launch_under_way(settings, slug):
                # Starting, or its window was just closed and the shell is about to go.
                return Next.AGAIN
            remote.forget_launch(settings, slug)
            if not listener.active(slug):
                remote.log(settings, "listener-start", f"slug={slug}")
                listener.start(slug)
            elif hourly and listener.lost_card(slug):
                remote.log(settings, "listener-restart", f"slug={slug} it holds no session")
                listener.stop(slug)
                listener.start(slug)
            remove_dead_card(settings, slug, cage, archive)
            return Next.DONE

        if listener.active(slug):
            remote.log(settings, "listener-stop", f"slug={slug} terminal session pid={session.pid}")
            listener.stop(slug)
        # Already done by `yield`, unless this session started without it or the network was down.
        cards_gone = remote.remove_listener_cards(settings, cage, keep=session.card)
        seen = read_seen(settings, slug)
        if session.card:
            if seen is not None and seen.card != session.card and not remove_dead_card(settings, slug, cage, archive):
                return Next.AGAIN  # what is remembered is all that names that card
            known = seen is not None and (seen.pid, seen.card) == (session.pid, session.card)
            now = seen if seen is not None and known else SeenCard(session.pid, session.card)
            wanted = settings.card_name(slug)
            misnamed = not session.renamed_by_user and session.title not in (wanted, now.title)
            if misnamed and set_title(settings, cage, session.card, wanted):
                now = dataclasses.replace(now, title=session.title)
            if now != seen:
                write_seen(settings, slug, now)
            return Next.DONE if cards_gone else Next.AGAIN
        if seen is None or seen.pid != session.pid or seen.close_sent:
            return Next.DONE

        state = card_state(settings, cage, seen.card)
        if state is not CardState.ARCHIVED:
            # The connection dropped, the service cannot be read, or it has not marked the
            # archive yet: nothing closes, and nothing more may happen here to raise an event.
            return Next.AGAIN
        if not can_close(session.pid):
            # A request would wait for the next ccage-auto session here, and close that one.
            remote.log(settings, "close-not-possible", f"slug={slug} pid={session.pid} is not under ccage-auto")
        elif not send(slug, project_dir, close_request(slug, project_dir)):
            remote.log(settings, "close-not-sent", f"slug={slug} another message is waiting")
            return Next.AGAIN
        else:
            remote.log(settings, "close-sent", f"slug={slug} card={seen.card}")
        write_seen(settings, slug, dataclasses.replace(seen, close_sent=True))
        return Next.DONE


def remove_dead_card(
    settings: Settings, slug: str, cage: Path, archive: Callable[[Settings, Path, str], Removal]
) -> bool:
    """Archive the last card of a terminal session that is gone. False when that failed.

    Claude archives its own card when it ends. One that was killed could not, and its card
    stays on the phone beside the listener's, "not connected to the computer" (2026-12-22).
    When the service cannot be asked, the next change or the hourly check tries again.
    """
    seen = read_seen(settings, slug)
    if seen is None or remote.start_ticks(seen.pid):
        return True
    if archive(settings, cage, seen.card) is Removal.FAILED:
        return False
    _seen_path(settings, slug).unlink(missing_ok=True)
    return True


def sessions_stamp(cage: Path) -> frozenset[tuple[str, int, int]]:
    """What the cage's `sessions` folder holds now, to tell whether it changed."""
    found = set()
    for path in (cage / "sessions").glob("*.json"):
        with contextlib.suppress(OSError):  # just removed
            stat = path.stat()
            found.add((path.name, stat.st_mtime_ns, stat.st_ino))
    return frozenset(found)


def wait_for_change(cage: Path, before: frozenset[tuple[str, int, int]], limit_s: float) -> None:
    """Wait until the `sessions` folder differs from `before`, `limit_s` at most."""
    deadline = time.monotonic() + limit_s
    while sessions_stamp(cage) == before and time.monotonic() < deadline:
        time.sleep(min(CHANGE_LOOK_S, limit_s))


def settle(
    settings: Settings,
    cage: Path,
    step: Callable[[], Next],
    wait: Callable[[Path, frozenset[tuple[str, int, int]], float], None] = wait_for_change,
    clock: Callable[[], float] = time.monotonic,
) -> Next:
    """Run `step` until it is done with nothing changed meanwhile, for a limited time.

    systemd drops a folder change that arrives while the check it would start is already
    running (probed 2026-12-18, 3 of 3), so a running check looks for one itself, its waits
    included: a card that came and went during one would never be known. What is still in
    flight at the end raises an event when it lands, or is met by the hourly check.
    """
    deadline = clock() + settings.check_attempts * settings.retry_delay_s
    while True:
        before = sessions_stamp(cage)
        result = step()
        if (result is Next.DONE and sessions_stamp(cage) == before) or clock() >= deadline:
            return result
        if result is Next.AGAIN:
            wait(cage, before, settings.retry_delay_s)


# ---- serve: run the listener and react to what it prints ------------------------------------


class Ended(enum.Enum):
    REFUSED = "the folder is still served by the session that just closed"
    SESSION_ENDED = "its last session ended"  # archived, as a rule; a crash prints the same
    EXITED = "it exited"


def holds_session(listener_pid: int) -> bool:
    """Does the listener still run a session? It may hold several, and a restart ends them all."""
    return any(SESSION_ARG in remote.process_argv(pid) for pid in remote.descendants(listener_pid))


def run_listener(
    argv: list[str], cwd: Path, stop_timeout_s: float, echo: Callable[[str], None] = print
) -> tuple[Ended, int]:
    """Run one listener until it ends, is refused, or loses its last session.

    Claude prints plain lines only where JOURNAL_STREAM names its output (systemd's way to
    say "this is the journal"); anywhere else it draws a status screen, which never says
    that a session ended (2026-12-18). So the variable names this pipe.
    """
    reader, writer = os.pipe()
    pipe = os.fstat(writer)
    env = {**os.environ, "JOURNAL_STREAM": f"{pipe.st_dev}:{pipe.st_ino}"}
    try:
        proc = subprocess.Popen(
            argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=writer, stderr=subprocess.STDOUT, text=True
        )
    except OSError:
        os.close(reader)
        raise
    finally:
        os.close(writer)
    proc.stdout = os.fdopen(reader, encoding="utf-8", errors="replace")
    with proc:
        why = Ended.EXITED
        try:
            for line in proc.stdout or ():
                echo(line.rstrip("\n"))
                if REFUSED_TEXT in line:
                    # It says so at once, then waits about 65 s before it exits (2026-12-18).
                    why = Ended.REFUSED
                    break
                if STOPPING_TEXT in line:
                    break  # it was told to stop; the sessions it now ends were not archived
                if any(text in line for text in SESSION_ENDED_TEXTS) and lost_last_session(proc.pid):
                    why = Ended.SESSION_ENDED
                    break
            else:
                return why, proc.wait()
        finally:
            _stop(proc, stop_timeout_s)
        return why, proc.returncode


def lost_last_session(listener_pid: int) -> bool:
    """Has the listener no session left? The one just ended gets a moment to be gone."""
    for _ in range(SESSION_EXIT_LOOKS):
        if not holds_session(listener_pid):
            return True
        time.sleep(SESSION_EXIT_LOOK_S)
    return False


def _stop(proc: subprocess.Popen[str], timeout_s: float) -> None:
    """End the listener and all it started, for certain.

    SIGINT to every process, as its service sends it: the listener runs under an
    interactive shell, which would neither end on a signal nor pass it on.
    """
    if proc.poll() is not None:
        return
    _signal_tree(proc.pid, signal.SIGINT)
    try:
        proc.communicate(timeout=timeout_s)  # reads on, so a full pipe cannot hold it up
    except subprocess.TimeoutExpired:
        _signal_tree(proc.pid, signal.SIGKILL)
        proc.wait()


def _signal_tree(root: int, sig: signal.Signals) -> None:
    for pid in (*remote.descendants(root), root):
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, sig)


def serve(
    settings: Settings,
    slug: str,
    run: Callable[[], tuple[Ended, int]],
    sleep: Callable[[float], None] = time.sleep,
    clock: Callable[[], float] = time.monotonic,
) -> int:
    """Hold the project's card until a terminal session takes over. The exit code for systemd."""
    while True:
        if remote.live_terminal_session(settings.cage_dir(slug)) or remote.launch_under_way(settings, slug):
            remote.log(settings, "serve-stand-down", f"slug={slug}")
            return STOOD_DOWN
        remote.forget_archived_cards(settings, settings.cage_dir(slug))
        started = clock()
        why, code = run()
        remote.log(settings, "serve-ended", f"slug={slug} {why.value} code={code}")
        if why is Ended.EXITED:
            return code
        if why is Ended.REFUSED:
            sleep(settings.retry_delay_s)
        elif clock() - started < settings.settle_s:
            sleep(settings.settle_s)  # a card that ends as soon as it appears must not spin

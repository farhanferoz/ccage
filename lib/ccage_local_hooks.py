"""The user's own hooks, and the settings they name, brought from their settings.json into a project's.

A hook under ~/.claude/hooks does nothing until a settings.json registers it, and every project has a settings.json
of its own. This is the one rule for what a project should hold and what it lacks, for the launch (`seed`, called by
_ccage_seed_local_hooks in share/claude-isolation.sh), for `ccage doctor` (`status`), and for any script that updates
all projects at once (import it). docs/SEED-LOCAL-HOOKS.md has the reasons.

A registration is compared WHOLE: event, matcher, command and the hook's other settings. Each time only a part was
compared, a change of the rest was lost without a word: the first hook of a group (2026-07-15), a guard under a
second matcher (2026-08-13, 2026-12-22), a new setting of the same hook (2026-12-19).

Command line:
    ccage_local_hooks.py seed   PROJECT_SETTINGS USER_SETTINGS HOOKS_DIR [--hooks] [--settings "KEY ..."]
    ccage_local_hooks.py status PROJECT_SETTINGS USER_SETTINGS HOOKS_DIR [--hooks] [--settings "KEY ..."]
`status` prints "<present> TAB <missing>" and writes nothing. Standard library only; runs under `python3 -I`.
"""
from __future__ import annotations

import argparse
import copy
import json
import os
import re
import sys
import tempfile
import time
from collections.abc import Collection, Iterator
from dataclasses import dataclass, field
from pathlib import Path

# ccage registers these itself, each with its own opt-out (CCAGE_NO_AUTOLOAD, CCAGE_NO_BUDGET_HOOK, ...), which a copy
# from the user's file would override.
CCAGE_OWNED = frozenset({"resume_autoload.sh", "session_doc_chunk.sh", "resume_budget_check.sh",
                         "autonomous_ask_guard.sh", "plan_contract_guard.sh"})
SCRIPT_ENDINGS = (".sh", ".py")
LOG_NAME = "ccage-seed-hooks.log"
PERMISSION_BITS = 0o777     # fact: the part of st_mode that chmod sets


class SettingsError(Exception):
    """A settings.json that is there and cannot be used."""


@dataclass(frozen=True)
class Registration:
    """What one hook registration says, in the form it is compared in."""

    event: str
    matcher: str | None
    command: str        # paths written out, words one space apart
    rest: str           # the hook's other settings (type, timeout, async, ...), as JSON

    @property
    def script(self) -> str:
        return script_name(self.command)


@dataclass(frozen=True)
class Plan:
    """What has to change in one project's settings for it to hold what the user's own file says."""

    add: list[tuple[Registration, dict]] = field(default_factory=list)      # with the entry to write
    replaced: list[Registration] = field(default_factory=list)      # the user's file has this script registered otherwise
    withdrawn: list[Registration] = field(default_factory=list)     # the user's file no longer registers this script
    settings: dict[str, object] = field(default_factory=dict)       # key -> the user's value
    unset: list[str] = field(default_factory=list)                  # a named key the user's file no longer has
    withheld: list[Registration] = field(default_factory=list)      # withdrawn, but the user's file has no hook at all

    @property
    def changes(self) -> bool:
        return bool(self.add or self.replaced or self.withdrawn or self.settings or self.unset)


def expand(command: str) -> str:
    """`~/` and $HOME written out: the user's file may say `bash ~/.claude/hooks/x.sh` where a project says the whole
    path, and matching the text alone skipped every such hook without a word."""
    home = os.path.expanduser("~")
    return re.sub(r"(?<!\S)~(?=/)|\$HOME\b|\$\{HOME\}", lambda _: home, command)


def script_name(command: str) -> str:
    """The file name of the script a hook command runs: its first word that ends in .sh or .py (the last word may be an
    argument: `session_doc_chunk.sh decisions 3 12`), else its last word."""
    words = [w.strip("\"'") for w in expand(command).split()]
    named = [w for w in words if w.endswith(SCRIPT_ENDINGS)] or words[-1:]
    return os.path.basename(named[0]) if named else ""


def in_hooks_dir(command: str, hooks_dir: str) -> bool:
    """Does the command run something in `hooks_dir`: a path under it, or a `cd` into it? Not a sibling (hooks_backup/)."""
    root = re.escape(hooks_dir.rstrip("/"))
    return re.search(rf"{root}/|\bcd\s+{root}(?![\w.-])", re.sub("[\"']", "", expand(command))) is not None


def own_hooks(settings: dict, hooks_dir: str) -> Iterator[tuple[Registration, dict]]:
    """Each registration of a script under `hooks_dir` that ccage does not register itself, with an entry of its own.

    One hook at a time: a group judged by its first hook hid all the others, and two entries with one matcher do what
    one entry with two hooks does. Anything outside `hooks_dir` (an inline command, a project's own hook) is left out."""
    hooks = settings.get("hooks")
    for event, entries in hooks.items() if isinstance(hooks, dict) else ():
        for entry in entries if isinstance(entries, list) else ():
            for hook in (entry.get("hooks") or []) if isinstance(entry, dict) else ():
                command = expand(str(hook.get("command") or "")) if isinstance(hook, dict) else ""
                if not in_hooks_dir(command, hooks_dir) or script_name(command) in CCAGE_OWNED:
                    continue
                own = copy.deepcopy({**entry, "hooks": [{**hook, "command": command}]})
                rest = {k: v for k, v in hook.items() if k != "command"}
                matcher = entry.get("matcher")
                yield Registration(event, None if matcher is None else str(matcher), " ".join(command.split()),
                                   json.dumps(rest, sort_keys=True)), own


def make_plan(project: dict, user: dict, hooks_dir: str, *, hooks: bool = True, keys: Collection[str] = (),
              only: Collection[str] | None = None, prune: bool = True) -> Plan:
    """What `project` needs to hold the user's registrations and the settings named in `keys`, no more and no fewer.

    only: these scripts alone; another one keeps its old registration until its own turn, so no guard is missing in
    between. prune=False keeps a script the user no longer registers. A source without a single hook of the user's may be
    an emptied file: it strips no project of its hooks, and one that holds nothing at all, of no setting either."""
    wanted = dict(own_hooks(user, hooks_dir)) if hooks else {}
    have = dict.fromkeys(reg for reg, _ in own_hooks(project, hooks_dir)) if hooks else {}
    scripts = {reg.script for reg in wanted}
    extra = [reg for reg in have if reg not in wanted]
    withdrawn = [reg for reg in extra if reg.script not in scripts]
    return Plan(
        add=[(reg, entry) for reg, entry in wanted.items() if reg not in have and (only is None or reg.script in only)],
        replaced=[reg for reg in extra if reg.script in scripts and (only is None or reg.script in only)],
        withdrawn=withdrawn if prune and wanted else [],
        settings={key: user[key] for key in keys if key in user and project.get(key) != user[key]},
        unset=[key for key in keys if key in project and key not in user] if user else [],
        withheld=withdrawn if prune and not wanted else [])


def apply_plan(project: dict, plan: Plan, hooks_dir: str) -> dict:
    """`project` with the plan carried out; every other key and hook stays as it is."""
    done = copy.deepcopy(project)
    hooks = done.get("hooks") if isinstance(done.get("hooks"), dict) else {}
    doomed = {*plan.replaced, *plan.withdrawn}
    for event, entries in list(hooks.items()):
        if not isinstance(entries, list):
            continue
        kept = []
        for entry in entries:
            inner = entry.get("hooks") if isinstance(entry, dict) else None
            if isinstance(inner, list):
                live = [h for h in inner if not doomed.intersection(
                    reg for reg, _ in own_hooks({"hooks": {event: [{**entry, "hooks": [h]}]}}, hooks_dir))]
                if inner and not live:
                    continue
                entry = {**entry, "hooks": live}
            kept.append(entry)
        if kept or not entries:
            hooks[event] = kept
        else:
            del hooks[event]
    for reg, entry in plan.add:
        entries = hooks.get(reg.event)
        hooks[reg.event] = [*(entries if isinstance(entries, list) else []), entry]
    if hooks:
        done["hooks"] = hooks
    done.update(plan.settings)
    for key in plan.unset:
        done.pop(key, None)
    return done


def read_settings(path: Path) -> dict:
    """A settings.json; {} when there is none. Raises SettingsError when it cannot be read or is no JSON object."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as err:
        raise SettingsError(f"{path}: {err}") from err
    if not isinstance(data, dict):
        raise SettingsError(f"{path}: not a JSON object")
    return data


def write_settings(path: Path, data: dict) -> None:
    """Replace the file in one step, keeping its permissions: two launches of one project cannot collide."""
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = path.stat().st_mode & PERMISSION_BITS if path.exists() else None
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".settings.", suffix=".ccage.tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2)
        if mode is not None:
            os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def log_plan(project: Path, user: Path, plan: Plan) -> None:
    """One line for everything taken away or changed in the project's folder: a hook that vanishes from a project cannot
    be explained otherwise. Additions are not logged."""
    said = [("REPLACED", f"{r.event}[{r.matcher}] {r.command!r}", f"{user} registers it otherwise") for r in plan.replaced]
    said += [("REMOVED", f"{r.event} {r.command!r}", f"no longer registered in {user}") for r in plan.withdrawn]
    said += [("SET", key, f"as in {user}") for key in plan.settings]
    said += [("REMOVED", key, f"no longer in {user}") for key in plan.unset]
    said += [("WITHHELD", f"{r.event} {r.command!r}", f"{user} registers no hook of yours at all, so none is removed")
             for r in plan.withheld]
    if not said:
        return
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    with open(project.parent / LOG_NAME, "a", encoding="utf-8") as f:
        f.writelines(f"{stamp} {verdict} {what}: {why}\n" for verdict, what, why in said)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Bring the user's own hooks and named settings into a project.")
    parser.add_argument("action", choices=("seed", "status"))
    parser.add_argument("project", type=Path)
    parser.add_argument("user", type=Path)
    parser.add_argument("hooks_dir")
    parser.add_argument("--hooks", action="store_true", help="the user's own hooks")
    parser.add_argument("--settings", default="", metavar="'KEY ...'", help="top-level settings, taken whole")
    args = parser.parse_args(argv)
    keys = list(dict.fromkeys(args.settings.split()))
    if "hooks" in keys:
        print("ccage: CCAGE_SEED_SETTINGS cannot name `hooks`: set CCAGE_SEED_LOCAL_HOOKS=1 for your hooks.", file=sys.stderr)
        keys.remove("hooks")
    try:
        user = read_settings(args.user)
        project = read_settings(args.project)
        plan = make_plan(project, user, args.hooks_dir, hooks=args.hooks, keys=keys)
        if args.action == "status":
            wanted = (len(dict(own_hooks(user, args.hooks_dir))) if args.hooks else 0) + sum(key in user for key in keys)
            missing = len(plan.add) + len(plan.settings)
            print(f"{wanted - missing}\t{missing}")
            return 0
        if plan.changes:
            write_settings(args.project, apply_plan(project, plan, args.hooks_dir))
    except (SettingsError, OSError) as err:
        print(f"ccage: your own hooks and settings were not brought into this project: {err}", file=sys.stderr)
        return 1
    try:
        log_plan(args.project, args.user, plan)
    except OSError as err:
        print(f"ccage: your hooks and settings are in, but the log of what changed was not written: {err}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())

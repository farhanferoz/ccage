# Changelog

All notable changes to ccage. Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.43.0] — 2026-12-29

Minor: analytical work runs at high, a hard piece at xhigh with its reason, and writing is a kind of its own.

### Added

- **Analytical work runs at `high`, and only a hard piece at `xhigh`, with a reason** (`CCAGE_EFFORT_RULES=1`). One level for all analytical work had sessions plan, review and read results at `xhigh`. A session now declares `hard: <reason>` for a piece where a wrong answer is expensive and would not show by itself (a new method, a derivation that later work rests on, a cause still unclear after a real try); without a reason the switch is refused, and the reason goes into the log. After 25 calls it is asked whether the work is only analytical by now. Set the levels with `/effort-rules hard=<level> analytical=<level>`; `analytical=xhigh writing=xhigh` brings the old way back.
- **A fourth kind of work, `writing`, runs at `high`** (`CCAGE_EFFORT_RULES=1`): notes, figures and explanations of what is already settled, which ran at the analytical `xhigh`. The writing and figure skills now ask for it; all 44 questions that a skill had raised in the logs since 20 December came from those. The rules also say that a choice about what to say or show, inside mechanical work, needs a switch first. Set it with `/effort-rules writing=<level>`.

### Fixed

- **A session no longer takes the plugin's own `/effort` line for yours.** That line reaches the session looking as if you had typed it. In nine days about 8 of 373 sessions told the owner that they had set the level, and four stayed at it for that reason. The rules now say whose line it is, and that it comes after the switch. On copies of such a conversation the old rules credited the owner in 6 answers of 6, the new ones in none of 6.
- **The PLAN SPREAD line at session start no longer counts test fixtures.** Plan files under a `fixtures/` folder are a test's input; in ccage's own repository they were named as five live plans, and hid the real ones.

## [0.42.1] — 2026-12-27

Patch: gaps in 0.42.0's fix to the effort rules.

### Fixed

- **A level you pick is yours also when the plugin's own `/effort` for that level never ran** (the session was stopped, or the command was dropped). It was taken for the plugin's and overwritten at the next switch. A command that never ran is now sent again when the next turn ends.
- Known: where a model caps the level the plugin asked for, and a turn starts before the answer, the cap still counts as your pick. It has not been seen; `/effort-rules auto` hands the level back.
- **A refused switch names the level the rules would give**, and no longer names the level of an ultrathink turn as the one you fixed.

## [0.42.0] — 2026-12-27

Minor: one Claude sign-in for all projects, a third kind of work at low effort, and fixes to when a session is cleared, closed or held at a level.

### Added

- **One Claude sign-in for all projects.** Each project signed in on its own, and every sign-in ends after 30 days, so with many projects a phone card died every few days ("environment deleted"). When the folder `~/.config/ccage/signin` exists, all projects use the sign-in in it, and `ccage remote login` renews it for all and brings their cards back. One phone message comes before it ends, through a command you set (`CCAGE_REMOTE_NOTIFY`). Without the folder nothing changes. See `docs/FEATURES.md`, "One sign-in for all projects".
- **`ccage remote` says when a closed project has no card because it is signed out**, with the command that mends it.
- **A third kind of work, `routine`, runs at `low`.** With `CCAGE_EFFORT_RULES=1` the session now declares very straightforward work (looking up a value, reading a job's state, one known command, renames) as routine. Such work ran at `medium` with the settled building and the commits. A new message, a file edit, a commit or a planning skill at that level asks for a higher one. `routine=<level>` changes it, as for the other two.

### Fixed

- **`ccage-watch` fires on a condition written for bash.** Conditions ran under `sh`, where bash-only syntax fails at every look and counted as "not yet": the watcher stayed armed and silent. They now run under bash where it is installed, and `arm` refuses a condition the shell cannot read.
- **A clear no longer cuts off a turn you have just begun.** After its request to checkpoint, `ccage-auto` cleared the session at its next look, also when you had written in between: 8 of 19 such messages in a week had their turn interrupted (the next session was still shown them). Your turn now goes on, at the hard limit too, and a new checkpoint is asked for. A session you cleared by hand after its checkpoint is no longer cleared a second time.
- **A finished session closes at once also when its effort level was set after the last answer.** The `/effort` of the effort rules was taken for a running turn, and the session stayed open for ten minutes.
- **The independent check's line is asked for once.** When a helper's late message brought a second closing reply, that one was refused for want of a line you had just been shown (117 of 148 refusals), and the check ran again.
- **Every line of `ccage-autock.log` carries its date**, and the closing line says when a draft in the box was what held it.
- **The effort rules no longer take their own level for yours.** When a turn started in the same moment as the plugin's own `/effort`, that level counted as picked by you, and the session's next switch was refused: analysis ran at `medium` for an hour. A level you pick in a menu or on the phone is now a line in the log, and a refused switch has the session tell you which level it runs at and how to hand it back.
- **At the analytical level the effort rules ask only beside a short message of yours**, up to 12 words (`goAheadWords`): a "yes, do it" is where building begins. Beside every message, 19 questions in 20 led to nothing. The question that comes with a call, and after every 25 calls, stays.
- **An answer typed just after a `/clear` counts as an answer.** "Both approved." as the first words of a new conversation was matched to no question, since the question stood in the one before. The last reply of that conversation is now read.

## [0.41.0] — 2026-12-25

Minor: a session that waits for its jobs stays for a few hours, and you can say how many.

### Changed

- **A session that only waits for its jobs closes after a few hours, and you can change how many.** It used to close as soon as no job was known to end within an hour, so one whose jobs have no known end closed at once. It now stays while a job is known to end within three hours; where an end is not known, or a stated one has passed, it stays until it has only waited for three hours. `ccage-auto` has an idle session look again when the time is up; before, nothing did. A reply that says "waiting for job 695" no longer counts as a question to you, which kept such a session open. `ccage-auto --set wait_hours=8` gives one session its own limit, `CCAGE_STOPGUARD_FINAL_MIN_WAIT_S` (now 10800) sets the default.

### Fixed

- **A session no longer closes on you just after a `/clear`.** "Has the owner typed lately" was read from the new conversation only. A message typed three minutes before the `/clear` was not seen, and the session closed six minutes after it. The Stop guard, `checkpoint-init.sh mark-done` and `ccage-auto` now read the conversations before the `/clear` as well, also for a message quoted with `mark-done --owner`.
- **A job whose stated end has passed no longer holds a session for ever**, and one with no known end is no longer hidden by another that has one.

## [0.40.2] — 2026-12-24

Patch: a session you are talking to stays open, and mechanical work comes down from the high effort level.

### Fixed

- **A session you are talking to is no longer closed.** `/checkpoint --final` marks a session finished, and `ccage-auto` closes it at the next quiet moment. The mark stood even when you wrote again: the session went on with your new request and was closed between two turns, six minutes later. Your message now withdraws the mark, one typed while the mark was being written included, and the session is closed only once it is marked finished again. A message half typed in the prompt box also holds the close, for ten minutes at most. The circuit breaker, and the watcher under `--no-exit-on-done`, go on after a withdrawn mark; both used to end for good.
- **Mechanical work no longer runs on at the analytical effort level unasked.** The effort rules asked "is this analytical now?" beside each of your messages, and the reverse only after a commit, a push or a checkpoint. They now ask it beside each message at the analytical level too, in one sentence, and again after every 25 calls (`askAgainAfter` in `effort-rules.json`).
- **A cache refresh no longer costs a second, long reply.** While you are away `ccage-auto` types a refresh that asks for "ok" alone. The Stop hook then refused that "ok", because it names none of the open items that wait for you, and the session wrote its whole list again. A turn that a refresh opened, in which no tool was called and nothing else arrived, now ends with its "ok", logged as `path=cache-refresh`. Every other turn is judged as before.

## [0.40.1] — 2026-12-23

Patch: a session that has closed can always be opened again from the phone.

### Fixed

- **A second session in a project's folder keeps its phone card when it closes.** Only the project's main session had a card that stays. A slot (`CCAGE_SLOT`) had one only while it ran: once it had marked itself finished, it was gone from the phone, or stood there as "not connected to the computer", and nothing on the phone could open it. A slot of a project that is on now gets its own card when it starts. For one that is closed today, run `ccage remote enable <project>--<slot>` once. As before, only you open it: a message from another session is kept for you.
- **The card of a session that was killed leaves the phone.** Claude takes its card away when it ends, which a killed one cannot do, so a dead card stayed beside the new one.
- **A finished session is closed only after its closing reply.** `ccage-auto` took ten seconds without a new line in the transcript for the end of the turn. The independent check added in 0.39.0 runs longer than that, so six sessions in one evening were closed during it and never gave their last answer. The transcript now has to say that the turn is over. It is closed all the same after ten minutes (was three; `CCAGE_AUTOCK_DONE_CLOSE_CEILING`).

## [0.40.0] — 2026-12-22

Minor: only you open a project; what other sessions send to a closed one waits for you.

### Added

- **`ccage remote open <project> "<message>" --owner "<your words>"`** opens a closed project's session when you asked a session to do that. It looks your words up in what you typed in the last day and opens nothing without them.

### Fixed

- **A message from another session no longer opens a project.** The phone card of a closed project took any message for yours and started a full session with it: on one day 18 of the 24 sessions opened through cards, 10 of them for a message that asked nothing. Such a message is now kept, and the next session you open there is shown it. `ccage remote` lists how many wait.
- **Such a message is no longer lost, or shown on your phone for approval.** One from a session in another permission mode was held at the card for five minutes and then dropped. This part needs the new listener settings: after the update run `ccage remote install`, then `ccage remote restart <project>` for each project that waits for a message.

## [0.39.0] — 2026-12-22

Minor: the order of your plan is yours, every checkpoint is checked by another model, and you are away only when silent everywhere.

### Added

- **An independent check of every session at each checkpoint.** Before its closing reply, `/checkpoint` has another model read what the session did beside its plan and beside what you agreed: work out of order, things built without your yes, recommendations that change something agreed without saying so, results given before their check, questions of yours left open. It also reads the index of the project's memory, where your standing rules are. Its answer stands in the closing reply as one line, `> For the owner: ...`, which the Stop hook compares with what was printed, so a session cannot soften it. It takes 10 to 50 seconds and 5,000 to 28,000 tokens. Where it cannot run, the line says so and the checkpoint goes on. Needs `agentcall`; `CCAGE_CHECK_MODEL`, `CCAGE_CHECK_EFFORT` and `CCAGE_CHECK_TIMEOUT_S` set it.
- **The order of a plan's batches is yours.** At every stop, a checkpoint's too, the Stop hook compares the `- Batch N` lines with those of the last stop. It refuses a batch that changed places with another, a new one put before older open ones, and one that vanished or is marked DROPPED. Your own words on the line let it through: `owner: "<what you typed>"`, and for a short answer also `, to "<the question>?"`; both are looked up in the transcripts. By itself a session may add a batch at the end, mark one DONE, move one down that `waits for` something, or move it to another plan. A batch noted as done in RESUME or a HISTORY, in a line, a heading or under a "Done" heading, may leave the list. The record is kept per project for all its slots, in `~/.local/state/ccage/order/`.
- **`- Batch 9 DROPPED ...` and `- Batch 23 (...)` are read as batch lines.**

### Fixed

- **`ccage-auto` no longer clears a session whose closing reply was refused.** It took the word `CHECKPOINTED` for a saved session although a Stop hook had just sent the session back to work. It now waits until the hooks have read the reply (`CCAGE_AUTOCK_HOOK_SETTLE_S`, 20 seconds).
- **`ccage review` says that `agentcall` is missing** instead of stopping on a file that is not there.
- **A one-minute timer is no background job.** The Stop hook refused a turn over the bare `sleep 60` that wakes a session after it has answered you.
- **You count as away only when you are silent in every session.** A session that had asked you something half an hour ago took you to be away and decided for itself, although you were typing in another session at that moment. Now nobody may have typed in any session of the machine for `CCAGE_QUESTION_AWAY_S` (30 minutes), or for `CCAGE_LEFT_AWAY_S` (5 minutes) after you said you are leaving. Sessions on another machine are not seen.
- **A slot's first message is no longer read as yours.** "Started by the session ..." is typed by the session that opened the slot.
- **The Stop hook counts only real tasks as open.** The words "Task #1 created" in any output, such as a printed file, counted as a task of the session, and its stops were refused over it.
- **A finished batch noted under "Done" is no longer taken for the current one.** Batch lines under a heading that begins with `Done`, or with `Session` and a date, are now read as a record of past work. Until now, when no plan listed batches, the Stop hook, session start and the status line read them from `RESUME.md` as the list. A new session was then sent to `/checkpoint` in the middle of its first batch.

## [0.38.1] — 2026-12-22

Patch: a session is not cleared when there is nothing else to work on.

### Fixed

- **`ccage-auto` counts a session from before its launch, not from after.** On a very busy machine the session could write its first line before the watcher's clock started. That line was then taken for an earlier session's, and nothing was done until the next one.
- **A session whose batch only waits is no longer cleared when no other batch has work.** The Stop hook counted a later batch's items as work even when they waited for you or for a running job. It then asked for `/checkpoint`, and the fresh session had nothing to do either. Now it says once what is missing, such as an item of yours the reply does not name, and lets the session stop. `/checkpoint --final` is no longer refused over such items either.
- **A ticked sub-item no longer carries the open item above it.** Its old `Carrier:` line was read as the open item's own.
- **`/checkpoint` describes the disk check as it now works.** It reads each project's `disk.toml` through `disk-retention audit`; the text still named `DISK.md` and a library that is gone.

## [0.38.0] — 2026-12-22

Minor: a new project starts with all of your own hooks, and with the settings you name.

### Added

- **`CCAGE_SEED_SETTINGS` brings settings of yours into every project.** A project reads only its own `settings.json`, so a setting made once in `~/.claude/settings.json` was missing from each new one. Name the ones every project should have, for example `CCAGE_SEED_SETTINGS="attribution skillOverrides"`: each is taken over at every launch, and a named setting that your file does not hold is deleted from the project. None is taken by default.

### Changed

- **A hook you changed is replaced in every project at its next launch.** With `CCAGE_SEED_LOCAL_HOOKS=1`, a new matcher, timeout or other setting in your `~/.claude/settings.json` now reaches your projects. A project can no longer keep a variant of its own of a hook that your file registers; put such a variant in the project's `.claude/settings.json`. Each replacement is a line in `ccage-seed-hooks.log`.

### Fixed

- **A new project gets every hook you registered.** A hook was looked for by its script's name, so a script registered for several tools reached a new project for the first of them only: 57 of 61 registrations on the machine this was found on. `ccage doctor` counted the same way and reported none missing. A hook written as `$HOME/.claude/hooks/…` was skipped altogether.
- **The launch says when your hooks could not be brought in**, for example because a `settings.json` is not valid JSON. It used to go on without a word.
- **The Stop hook gives the reason for every `Carrier:` line it refuses.** A job without a watcher, a worker that has finished, an item that is already ticked or a decision of yours that the reply does not name were sent back without one.
- **The Stop hook's log names the refusal that was given.** A stop refused for a job without a watcher was logged as idle workers.
- **One odd line in a conversation file no longer ends a hook or `ccage-auto`'s watcher.** A line nested too deeply to read, or whose sender, message or token count has an unknown form, is passed over.

## [0.37.0] — 2026-12-22

Minor: an update reaches the sessions that are already open.

### Added

- **A running `ccage-auto` goes on under a newly installed version.** Until now a fix reached only the sessions started after it, and a session stays open for days. Once `install.sh` has finished, each running `ccage-auto` now replaces itself in place: the Claude Code process, its conversation, a running turn and a half-typed line stay as they are, and the new version takes up where the old one stood. It first tries the new version on a stand-in session with the state of your own, and keeps the one it has if that fails. Sessions started by 0.36.1 or earlier need one last restart. `CCAGE_AUTOCK_TAKEOVER=0` turns it off. `docs/FEATURES.md` has the details.

### Changed

- **The whole test suite runs in about a minute and a half** (`tests/ci-local.sh`, 20 CPUs, GNU parallel installed). Its steps now run side by side, with the Python tests over four processes, and the summary gives the time of each step and the number of tests that ran.

### Fixed

- **A session that checkpointed by itself is cleared also when the effort level is set after it.** The `effort-rules` plugin sets the level once a turn is over, and `ccage-auto` took that command for something that had followed the checkpoint. The session then waited, 14 times in four days, until something else woke it. A command a plugin runs no longer counts.
- **`install.sh` replaces each file in one step.** It used to write over the file in place, so whatever read it at that moment, a hook or a starting `ccage-auto`, could get half of it. A symlinked file stays a symlink.
- **An error inside `ccage-auto`'s watcher is written to its log.** It ended the watcher without a word in the log, and nothing checkpointed, cleared or woke the session from then on.
- **Tests that wait for a line in `ccage-auto`'s log no longer fail on a busy machine.** They end as soon as the line appears, so their time limit is only a backstop; it is now at least 90 seconds. Two of them took 9.7 and 10.0 of their 10 seconds.

## [0.36.1] — 2026-12-22

Patch: a question to you counts however it is worded.

### Fixed

- **A question counts however it is worded.** A session that ends on "Release the fix now? I recommend yes" was not seen to have asked you anything: only questions with words like "shall I" or "do you want" were. So nothing woke it after 30 minutes without an answer, and the Stop hook could refuse it for not saying what it waits for. A question in the paragraph that closes the reply, or on a line tagged `[owner]`, now counts whatever its words. One in a heading or a table no longer does, nor one the reply answers at once ("Why was it slow? The loader ran on one core.", "Did it pass? It did."). In a month of replies this finds 1,147 more questions; 23 waits of over half an hour had gone unnoticed, and 12 stops were refused although the reply had asked.
- **A very long line in a reply no longer holds up the end of a turn.** The search for a question took 5 seconds on a line of 20,000 characters, as its time grew with the square of the length; it now takes a tenth of the time on an ordinary reply and hardly longer on such a line.

## [0.36.0] — 2026-12-22

Minor: a session keeps to one batch of work, and the next batch starts in a fresh context.

### Added

- **One batch of work a session.** If your plan lists its work in batches (`- Batch 17, <name>: <item ids>`), a session now keeps to the batch it began with. Until now the Stop hook refused to let a session stop while any item of the plan was open, whatever its batch, so it went on into the next batch, and the next, in a context that only grew. Items of later batches now wait their turn; when the session's batch is finished, or another one is put before it, the hook asks for `/checkpoint`, and the next batch starts in a fresh context. A batch that only waits for a job is closed when another has work, and a batch of several items must say the one result they give. A plan without batch lines is held to none of this. `docs/FEATURES.md`, "Stop guard", has the details.

### Fixed

- **The Stop hook works in a git worktree.** When a session enters a worktree, Claude Code moves its conversation file, and the hook still looked for it in the old place: it saw no message of yours, no running worker and no work done since its last refusal.
- **A checkpoint is not refused because a worker still runs, or because it was put in words.** The Stop hook now accepts the same closing words as `ccage-auto`.
- **An idle worker no longer carries a plan item.** Claude Code lists a teammate as running after its work is done, so `Carrier: agent <name>` held for good. The hook now asks the worker's own transcript, with or without batches.
- **Short batches are followed by a clear, up to 6 an hour.** `ccage-auto` cleared at most 3 checkpoints an hour that a session made by itself (`CCAGE_AUTOCK_OWN_CLEARS_PER_HOUR`). A session with nothing new to do was already left alone.
- **Batches named with a small letter (`18b`) are read**, and a batch whose items are all ticked counts as finished, marked or not. The status line and session start also find batches listed in `RESUME.md` itself.
- **The Stop hook and `ccage`'s launcher work in any folder.** Their inline Python looked for modules in the current folder first, so a folder with a `dataclasses.py` or `json.py` of its own made them fail.

## [0.35.2] — 2026-12-21

Patch: a session that has checkpointed no longer waits for you because of how it said so.

### Fixed

- **A checkpoint counts however the session words it.** The checkpoint skill ended on "RESUME updated — safe to `/clear`", while `ccage-auto` waited for the token `CHECKPOINTED`, which only its own reminders asked for. In two weeks 36 of 375 checkpoints ended in words alone, which `ccage-auto` did not see. The skill's script now tells a session under `ccage-auto` to end on the token, which sessions already open follow too, and `ccage-auto` also takes the words "safe to /clear" in a closing reply, after a reminder or without one.
- **A session with nothing to do is not cleared again and again.** If it checkpoints once more and `RESUME.md` says the same comes next as at the last clear, it is left as it is, unless you wrote to it in between.
- **A session that finishes for good inside a worktree is closed.** `/checkpoint --final` wrote its done marker in the worktree only, where `ccage-auto` does not look, so the session stayed open. The marker now also goes to the folder `ccage-auto` was launched in (`CCAGE_LAUNCH_DIR`, set by `ccage-auto`), if that is the same repository.
- **Messages you left unsaved in a worktree are listed at the next start.** A conversation that began in the project and ended in one of its worktrees is read too.
- **`RESUME.md` and `ccage`'s own files no longer show up as untracked in a worktree.** Their ignore line went to a file git does not read there.

## [0.35.1] — 2026-12-21

Patch: a session that works in a git worktree is still checkpointed, cleared and resumed.

### Fixed

- **`ccage-auto` follows a session into a worktree.** When a session enters a worktree, Claude Code moves its conversation file to another project folder, and back when it leaves. `ccage-auto` read only the folder the session was launched in, so it took an older conversation there for the current one: a session cleared two minutes earlier was told it was at 50%, and when it then checkpointed nobody saw it, so it waited until you noticed. `ccage-auto` now asks Claude Code's own record which conversation is running and reads that one, wherever it is and whatever else is written beside it. A `RESUME.md` written in the worktree counts too, and a session whose worktree has none is told where the project's is. The stuck-worker watcher follows as well. Not changed: `ccage-auto --status` shows the launch folder, and a done marker counts only there.
- **One message, not two, when a watched job finishes.** If a job wrote its last line just as its `ccage-watch` ended, an idle session got a general reminder and a poll later the one that names the job. Only the second is sent now.
- **87 checks in the shell tests could never fail** (`! command`, or `[ a ] && [ b ]`, before a test's last line). They can now, and a test refuses new ones. The second fix above is what they had hidden.

## [0.35.0] — 2026-12-21

Minor: a question you have not answered for half an hour no longer stops the work.

### Added

- **A session takes you to be away when its question has had no answer for 30 minutes** (`CCAGE_QUESTION_AWAY_S`, seconds; `0` turns it off). You may leave without saying so, and a session that had declared it was waiting for you then sat silent for up to a day. `ccage-auto` now wakes it once for that question: it decides by your rulings, the plan or a reversible default, says which, lists what only you can decide, and goes on with the rest. Any message you send ends it, and your late answer stands over a default. In a month of 3,280 questions, 155 stood longer than 30 minutes; you then answered about 40 of those directly, so for these a default would have come first. Sessions outside `ccage-auto` are not woken.

### Fixed

- **A session that checkpoints by itself is cleared and resumed.** `ccage-auto` acted on the `CHECKPOINTED` line only after a reminder of its own, so a session that checkpointed at the end of a batch waited until you cleared it. Now the line is enough when it ends the last reply, nothing has followed it and `RESUME.md` was written within the 10 minutes before. At most three times an hour (`CCAGE_AUTOCK_OWN_CLEARS_PER_HOUR`, `0` turns it off), which bounds the cost of a session that only checkpoints and resumes. As after a reminder, background commands of the session do not hold the clear back.
- **`/clear` no longer goes out as part of an older message.** A reminder whose Enter was lost stayed in the prompt box, and the clean-up before `/clear` wiped only its last line. The whole box is emptied now, and a typed line that has not reached the conversation after 15 seconds gets its Enter again, never over text of yours or in a menu. 5 of 1,080 clears had failed; at least one of them this way.
- **The supervisor never types into a menu or permission prompt.** Its poke ends with Enter, which would have answered a prompt left open for you. It now waits while a tool call has no result, as the keep-warm ping already did.
- **A hold you answered is no longer filed as unanswered** when its time ran out before the session next looked.
- **The `ccage-watch` self-test no longer fails on a slow machine.** It looked for a watch file between the two steps that file the outcome and remove it.

## [0.34.7] — 2026-12-21

Patch: another session's message is never taken for your words.

### Fixed

- **A message from another session no longer counts as you.** One that starts a session, and any sent with `ccage-auto --say`, is recorded as if you had typed it. It could make an unattended session count as attended, stand as your approval of a plan change if it quoted you, count as your request for a final checkpoint, or be shown as something you wrote and never saved. The first kind is now recognised by its opening. The second is typed with an opening of its own, `[queued <time>, sent with ccage-auto --say, not typed here]`. Text `ccage-auto` types itself is left out by its opening too, not only by its time. Your slash commands still count, and so does a slash command sent with `--say`.

## [0.34.6] — 2026-12-21

Patch: a session no longer has to ask you a question to be allowed to stop, and a worker keeps its name after a `/clear`.

### Fixed

- **An item waiting for your decision is listed, not asked again and again while you are away.** The Stop guard let a session leave such a plan item (`Carrier: owner`) only if its reply ended in a question, so an unattended session kept questioning someone who was not there. Naming the item in the reply is now enough (a bare number as `item 3`), `owner (a note)` is read as `owner`, and a reply that lists such an item no longer counts as claiming the whole plan is done. The refusal of `AskUserQuestion` in an unattended run now asks for a list with recommendations too. Replayed on 43 replies of one evening, with the item open that had caused it: 18 named it, the old guard accepted 10 of them and the new one all 18, and none was newly refused.
- **A worker keeps its name after a `/clear`.** It writes on in the new session's folder while the file holding its name stays in the old one, so the Stop guard took a working `Carrier: agent <name>` for dead, stuck-worker alerts gave a file id, and `ccage handoff` a guessed name. The project's other session folders are now searched too.
- **`install.sh --no-session-docs` installs the library the Stop guard needs.** Without it the guard could not tell whether you were present.

## [0.34.5] — 2026-12-21

Patch: a session at the mechanical level is asked to raise its effort when the work turns to design or writing.

### Fixed

- **A session no longer writes documents and explanations at the mechanical level unasked.** 0.34.1 asked only the other way. On 21 December a session declared a status check mechanical, then wrote two grant forms at `medium` over 149 replies. With `CCAGE_EFFORT_RULES=1`, each new message at the mechanical level now carries the question, and so does the first planning, debugging or writing skill (`analyticalCalls` in the settings file). In 47 such stretches, a message or one of those skills was present in 22 of the 23 long ones. The rule itself now names writing and explaining for a reader as analytical.
- **A price taken from a relative is always marked as a guess.** A model later than the fallback table's newest was called known.

## [0.34.4] — 2026-12-21

Patch: prices come from Claude Code's own list, so a new model needs no ccage update.

### Changed

- **One source of prices.** The resume prompt and `ccage handoff` each kept a price table by hand, and both missed Opus 5.6. They now share one lookup, which reads the price list Claude Code keeps in each config dir. One table stays as the fallback, for when that list is missing or lacks the model. A model in neither is priced as the current Opus ($4/$20, was $5/$25) and still marked as a guess.

## [0.34.3] — 2026-12-21

Patch: Opus 5.6 and Sonnet 5.6 are priced as themselves.

### Fixed

- **Cost estimates for Opus 5.6 and Sonnet 5.6.** Both fell through to the older generation's row: Opus 5.6 read as $5/$25 per million tokens instead of $4/$20, and cache reads of both were over-stated. A later 5.x model now takes the newest price known until its own is listed, so the next release does not repeat this.

## [0.34.2] — 2026-12-21

Patch: another program open in a project's terminal no longer stops the phone from starting that project.

### Fixed

- **A phone message starts the project even when its terminal runs something else.** `ccage remote` took any program in the terminal named after the project for a Claude session: an Antigravity session left open overnight refused every message with "already busy". It now looks for the project's own Claude session, running or starting, and refuses only then. Otherwise the session starts in `<project>-2` and the other program is left alone. The refusal now says to send the message again on the same card.

## [0.34.1] — 2026-12-20

Patch: a session that moves on to mechanical work is asked to lower its effort, and a switch that was refused is not made.

### Fixed

- **A session no longer runs on at the analytical level once the work is mechanical.** The rule was stated once, at the start, and 13 of 22 analytical stretches on 20 December went on into commits, connector writes or a checkpoint at `xhigh`. With `CCAGE_EFFORT_RULES=1`, the first such call now brings the question back beside its result, once for each message of the owner's; `mechanicalCalls` in the settings file sets which calls count.
- **An effort switch that another hook refuses is not made.** The plugin had already changed the level and logged it as allowed, while the session read a refusal.

## [0.34.0] — 2026-12-20

Minor: a session says what the one before it never saved, and when its sign-in ends; an approval prompt no longer stops a `ccage-auto` session in bypass mode; the effort shown is the effort in force; and prices match the current table.

### Added

- **A session says what the one before it never saved.** After a clear or a fresh start, messages the owner wrote after the previous session last saved `RESUME.md` are shown with the path of that transcript (`CCAGE_UNSAVED_MESSAGES`, default 3, 0 = off). A save that a hook refused counts as none: on 20 December the last one was refused, the session was cleared, and the next one worked from the old state.
- **A session says when its project's Claude sign-in is about to end.** Each project signs in on its own, so an unattended session could stop on an expired sign-in with no warning. From 7 days before (`CCAGE_LOGIN_WARN_DAYS`) the session start names the date and the command that renews it.
- **An approval prompt no longer stops a `ccage-auto` session launched in bypass mode.** A few calls still ask for approval in bypass mode, such as a delete whose target comes from another command, and waited until someone pressed yes. They are now refused and the session carries on (Claude Code 2.1.319; `CCAGE_AUTOCK_NO_ASK_GUARD=1` turns it off). Plan mode is not available in such a session.

### Fixed

- **`ccage-auto` no longer reads a usage-limit notice as an empty context.** Two sessions holding 620k and 390k tokens read as 0 for 8 hours on 19 December; checkpoint nudges were cancelled and keep-warm pings skipped. The last real answer now stands.
- **Keep-warm pings go out on time, and not after the cache has gone.** The quiet time was taken from the file, which Claude Code also touches without a request, so 12 of 50 pings in December came after the hour and paid for the rewrite (about $13.6 at list price). It is now the time of the conversation's last row, and a ping is skipped once the last answer is over an hour old.
- **A deleted line no longer holds the checkpoint nudge or the keep-warm ping.** After two minutes without a keystroke the draft is stashed and given back, as for the other turns; a nudge had waited 27 minutes for a mark that cannot be cleared from the phone. `CCAGE_AUTOCK_STASH_KINDS` without `soft_nudge,keepwarm` restores the wait.
- **The effort shown is the effort in force.** With `CCAGE_EFFORT_RULES=1` the level went on each request alone, so the terminal, the status line and the phone kept showing the old one. When a turn ends, or on `/effort-rules`, the plugin now makes it the session's own level through `/effort`. Claude Code also saves it as the project's default for new sessions on that model. On models older than the 5.5 generation (Fable 5.1), where `/effort` asks first, the display stays as it was.
- **Prices match the current table (2026-12-20).** Fable 5.2 was priced as Fable 5.1 or 5, Haiku 5.5 as Opus, Sonnet 5 at $3/$15 rather than $2/$10, and Sonnet 5.5 cache reads at twice their price, in the resume prompt and `ccage handoff`. The test that compares the two tables now covers every model in them.

## [0.33.0] — 2026-12-20

Minor: a session can set its own effort level by the kind of work, off by default; and the owner's own messages are no longer refused or hidden.

### Added

- **The session sets its own effort by the kind of work** (`CCAGE_EFFORT_RULES=1`, off by default). Analytical work runs at `xhigh` and mechanical work at `medium`, changeable per project with `/effort-rules`. The owner's `/effort` holds until handed back, the session picks a level by its own judgement only when permitted, and sub-agents and the model are left alone. A skill carries the switch because the API takes a new level only with a message, so a mod alone changes nothing until the next prompt.

### Fixed

- **A session cannot shorten the "owner is present" window for its done marker.** `mark-done` takes `CCAGE_STOPGUARD_ATTENDED_WINDOW_S` only when it is longer than the default 900 s; one set to 0 on the command line wrote the marker after a refusal (2026-12-20).
- **The phone listener starts without plugin flags.** With `CCAGE_PLUGINS_FROM` set the wrapper put them before `remote-control`, which ignores them, and the hook that moves a phone message into a terminal no longer knew the listener.
- **A final checkpoint the owner asks for is never refused for its wording.** `mark-done` judged the request by lists of words and refused the owner three times (10, 18 and 20 December, the last for "Why are we waiting for 15 minutes?", read as a request to wait). The lists are gone. The session quotes the owner's message (`mark-done --owner "<their whole message>"`) and the helper checks that they typed exactly that in this session; while they are present a session still needs a message of theirs to name, and what it means is the session's to judge, on the record in `checkpoint_mark_done.log`.
- **A refused stop no longer hides the turn's message.** The Stop guard held the turn open, so an owner who reads only the message that ends a turn (the phone) never saw the answer (2026-12-19: five answers in a row). The guard now lets the turn end and wakes the session with its reason straight after (`asyncRewake`, exit 2). A session started before this update keeps the blocking registration until it is restarted: `ccage-auto` loads its per-run settings file at launch, and that copy wins over the project's.
- **A final checkpoint asked for mid-turn is recognised.** A message sent while the session works is stored as an attachment, and the reader behind `/checkpoint --final` looked only at messages that start a turn, so the owner's own request was refused as "the owner is present" (2026-12-19).

## [0.32.2] — 2026-12-18

Patch: archiving a phone card closes its session again when the session was used only from the phone.

### Fixed

- **A session driven only from the phone receives its waiting `--say` messages, and closes when its card is archived.** A message queued before a session started waits for the first prompt, and only an Enter typed at the terminal counted as one. In a session resumed at the terminal and then used from the phone the message waited all day, and the close request behind it was refused, so archiving the card did nothing (2026-12-18). An answer from Claude since the start now counts as well.
- **Closing a session ends Claude itself, not only the shell around it.** When `/exit` is not taken in time `ccage-auto` hangs up the shell, and once Claude was left stopped there: the close was logged as done, `ccage-auto` never returned and the phone card did not come back (2026-12-18). What outlives the shell is now hung up, woken, and killed if it still stays.
- **Finishing one session no longer closes another in the same folder.** `/checkpoint --final` and an archived phone card wrote one `.ccage-session-done` per folder, so a second session there, in its own slot, closed as well, with questions to its user still open (2026-12-18). The marker is now per slot, `.ccage-session-done.<slot>`, like RESUME. A slot session started before this update still reads the old name, so restart it once: until then finishing it or archiving its card does not close it, and its neighbour finishing still does.

## [0.32.1] — 2026-12-18

Patch: a restored phone card is archived again by the next terminal session.

### Fixed

- **`ccage remote`: an archived card that was restored is archived again by the next terminal session.** It was remembered as archived for as long as Claude's own file named it, so it stayed on the phone as a second card. The log now says "its last session ended" for a headless card that ended, as a crash looks the same as an archive there.

## [0.32.0] — 2026-12-18

Minor: `ccage remote`, one phone card per project, and unattended starts that no longer stop at a first-run screen.

### Added

- **`ccage remote`: one phone card per project.** The first message sent to a card starts the project in `ccage-auto`, in a shpool or tmux session the computer can open; archiving the card checkpoints and closes the session, and a fresh card comes back. It reacts to events through a systemd path unit instead of polling. Linux with systemd; off until `ccage remote install` and `CCAGE_REMOTE=1`.

### Fixed

- **The Claude in Chrome introduction no longer holds up a launch.** It waits for Enter, so a session started with nobody at the terminal stopped there (2026-12-18). ccage now pre-sets `hasCompletedClaudeInChromeOnboarding` in every cage at launch, beside `hasCompletedOnboarding` and with the same opt-out (`CCAGE_NO_ONBOARDING_PATCH=1`).
- **Adding a first-run flag cannot damage `.claude.json`.** A file that did not parse was replaced by one holding only the flag; it is now left alone, and the write is atomic and keeps the file's mode.
- **`ccage-auto` notices the prompt however late it appears.** It looked for 60 seconds, so a start-up screen left open longer kept every `--say` held (`tui_not_ready`) for the rest of the session. A prompt not drawn within `CCAGE_AUTOCK_INIT_DELAY` is now logged.

### Removed

- `CCAGE_AUTOCK_READY_SLACK_S`: there is no longer a window for it to extend.

## [0.31.2] — 2026-12-18

Patch: "checkpoint final" in your own words marks the session done, install.sh keeps hand-edited copies, and two stop-guard fixes.

### Fixed

- **Asking for the final checkpoint in your own words marks the session done.** The exemption that lets the owner's request through while they are present accepted only a message that was exactly the request in a fixed form, so "Okay, in that case, can you do checkpoint final and close the session?" was refused (2026-12-10 and again 2026-12-18). A sentence of the owner's newest message that names the final checkpoint now counts, unless that sentence says not to or asks about it, the message defers it (later, wait, until, after, once), or it is quoted.
- **`install.sh` no longer replaces a copy changed by hand.** It records a checksum of every file it installs (`~/.local/state/ccage/installed.cksum`, `CCAGE_INSTALL_MANIFEST`); a target changed since then, and not what would be installed now, is kept, the rest is installed, and the run fails naming the file and the repo file the change belongs in. 0.31.0's install had replaced two hooks fixed in place in `~/.claude`. A target with no record is backed up and replaced as before.
- **A worker that ended on a refusal, a stop sequence or a TaskStop counts as finished** in the stop guard (it waited on `end_turn` only); measured over 359 worker transcripts, 4 ended those ways.
- **The stop guard's serialisation message names its real ways out**: a `Waiting on <worker>, which must return <what>` line, or touching the printed serial-gate marker for a long wait. It asked for wording the check did not accept, and blocked replies that did what it said (StratSense, 2026-12-11; fixed in place 2026-12-15 and lost to the 0.31.0 install; now in ccage).

## [0.31.1] — 2026-12-17

Patch: a `--say` message no longer waits behind a line you deleted.

### Fixed

- **A `--say` message no longer waits behind a line you deleted.** The watcher sees only keystrokes, so a line cleared with Esc, Ctrl-U or backspace still looked like a draft, and 0.31.0 held `--say` until the next Enter. `say` is now in the default `CCAGE_AUTOCK_STASH_KINDS`: once you have stopped typing for `CCAGE_AUTOCK_DRAFT_QUIET_S` (2 minutes), the watcher stashes whatever may be in the box with Ctrl+S, types the message, and Claude Code puts your text back. Ctrl+S on an empty box does nothing, so a false draft costs nothing. Leave `say` out of the setting to wait for Enter as before.

## [0.31.0] — 2026-12-17

Minor: one prompt gate for every turn ccage-auto types, a truthful `--say`, a status-line alert for a held message, and cages load the master's CLAUDE.md and rules again.

### Added

- **One prompt gate for every turn `ccage-auto` types.** Nudges, stall nudges, the weekly floor, supervisor pokes, `/clear`, the resume prompt, the kick-off prompt, `--say` messages, keep-warm pings and the circuit breaker's nudge all ask `PromptGate` whether the box may hold your text. A kind that may wait waits for Enter; the ones a session cannot do without (the hard backstop, the stall nudge, the weekly stand-down, the supervisor, `/clear`, the resume prompt) wait while you type, then stash your draft with Ctrl+S, type, and Claude Code puts the draft back on submit. Settings `CCAGE_AUTOCK_DRAFT_QUIET_S`, `_STASH_KINDS`, `_STASH_SETTLE_S`, `_HOLD_ALERT_S`, `_HOLD_STALE_POLLS`; design in docs/FEATURES.md.
- **A hold record and a status-line alert.** While something is held the watcher writes `.ccage-hold` in the project folder; the status-line tee shows `ccage: say held 50 min (draft)` once a hold passes `CCAGE_AUTOCK_HOLD_ALERT_S`, and the log says when a hold starts, ends and becomes stuck.

### Fixed

- **`--say` no longer promises delivery it cannot make.** A deleted line left the watcher believing the box held a draft; `--say` and keep-warm waited on it with no limit and no word (2026-12-17: messages from three projects sat two hours behind "typed within one poll"). `--say` now reads the hold record and tells the sender the message is held, since when, why, and that pressing Enter in that session releases it; a second sender is told the same instead of "send again after the next poll".
- **Injected turns no longer type into a half-typed message.** Only `--say` and keep-warm looked at the box; the nudges, supervisor pokes, weekly-floor messages and the resume prompt typed into it and submitted the user's text with their own Enter.
- **The gate follows the stash and the newline keys** (review of the gate before release). A draft you stashed by hand is never restored and submitted by the watcher's own Ctrl+S (a second Ctrl+S restores a stash); a draft plus a stash both waiting holds every kind (`stash_occupied`), since a second stash would replace the first. Ctrl+J, `\` then Enter and Alt/Shift+Enter insert newlines and keep the draft. The terminal's replies to Claude Code's queries (cursor position, device attributes, colours) no longer count as typing. A keystroke that lands while a turn is being prepared abandons the turn for that poll, and the circuit breaker never types into the middle of the watcher's turn.
- **No waits that stop the watcher.** The kick-off prompt goes ahead (unstashed, as before) when the session never showed its prompt; the hold record keeps its heartbeat while the kick-off or a resume waits; a held soft nudge no longer stops the supervisor. Gate settings that are not finite numbers (or too small) fall back to their defaults with a warning instead of crashing; a malformed `.ccage-hold` is ignored, never a crash in `--say`. The status-line alert also shows with no wrapped status line.
- **Cages load the master's `CLAUDE.md` and `rules` again.** Claude Code 2.1.347 stopped reading `~/.claude/CLAUDE.md` and `~/.claude/rules` when `CLAUDE_CONFIG_DIR` is set, so every cage ran without the global instructions. With `CCAGE_SHARE_FROM` set, a launch now also links `rules` and writes a one-line `CLAUDE.md` importing the master's; a cage's own `CLAUDE.md` or `rules` is left alone. A `CCAGE_SHARE_DIRS` you set yourself needs `rules CLAUDE.md` added.
- **The startup-size check counts a linked `rules` folder once.** It listed the master's files and the cage's by path, so linked rules counted twice and could refuse an edit that was within budget.

## [0.30.1] — 2026-12-11

Patch: the plan guard checks a plan in another repository from that repository.

### Fixed

- **A plan in another repository is checked from that repository.** Since 0.25.0 the plan guard ran each tick's done-when check from the session's project folder (`CLAUDE_PROJECT_DIR`), not from the plan's git root as documented. A StratSense session ticking a plan in ReviewSense had all five repo-relative checks refused ("No such file") although each passed from ReviewSense. A plan outside the session's project now has its checks run from its own git root, in the guard and in `plan-report --stale`, and its `DONE` evidence may name a commit or a repo-relative path of that repository; a plan inside the project, a monorepo subfolder project included, is checked from the project folder as before.

## [0.30.0] — 2026-12-10

Minor: the owner can ask for a final checkpoint in plain words, ccage-auto owns the Chrome launch flag, and the Stop guard pushes `/checkpoint --final` only when what remains waits on long jobs.

### Added

- **The Stop guard pushes `/checkpoint --final` only over a long wait.** A session stands down only when the soonest-ending job it waits on is at least an hour away (a job with no known end counts as long); otherwise it keeps its in-session waiter (owner ruling, 3 Dec). Job ends come from a `job_end_times.py` installed beside the hook when `CCAGE_STOPGUARD_JOB_END_CMD` is unset, since cage settings do not inherit the master's env.
- **A working teammate counts for the idle-root trigger.** Agent-team workers whose transcripts show them still working feed the trigger, so a root idling beside a working teammate is caught; a finished teammate blocks nothing.

### Fixed

- **`mark-done` accepts the owner's plain-words request for a final checkpoint.** Only the literal `/checkpoint final` slash command was exempt from the attended-window refusal, so "Can you do checkpoint final?" was refused. A message that is exactly the request, in a small fixed grammar ("final checkpoint please", "could you run the final checkpoint", "okay, do checkpoint --final"), is now let through; anything else, including a second sentence, quote marks, a condition, a negation or a bare "Final checkpoint?", still refuses. Logged as `MARK-DONE-ALLOW owner-invoked --final`.
- **`ccage-auto` launches `claude --chrome` when `CCAGE_AUTOCK_CHROME=1`.** The opt-in launched plain `claude`, and a session came up with "/chrome: not enabled in this session"; the laptop had patched it in its own shell override. The flag goes before your arguments, so a `--no-chrome` typed by hand still wins.
- **The typed-turn reader scans past rows stamped out of order.** A compaction summary stamped 13 minutes early hid the owner's turn 11 minutes back, and the Stop guard pushed `--final` at a present owner (3 Dec).
- **The final push holds while any Carrier line names a running task**, not only the first carrier of a box.

## [0.29.1] — 2026-12-03

Patch: an attended session no longer reads as unattended, so the Stop guard stops pushing `/checkpoint --final` at an owner mid-conversation.

### Fixed

- **"Did the owner type?" is one reader, and it reads back by time.** The Stop guard, `ccage-auto`'s hold check and (new) `checkpoint-init.sh mark-done` each had their own copy, and all three got it wrong in the same ways: they read only the last 400 KB of the transcript, so a turn typed 15 minutes earlier in a busy session was out of view; they stopped at the newest human-origin row even when it was another session's `--say`, instead of skipping it; and they ignored messages typed while the session was working (queued-command rows). On 3 Dec this let the guard push `--final` at an owner who had typed 15 minutes earlier, and `ccage-auto` then closed the session mid-conversation. `lib/ccage_typed.py` now reads backwards in chunks until a row older than the attended window, skips `ccage-auto`'s injected rows, and counts queued-command rows. It is installed beside `ccage_plan.py`. `CCAGE_AUTOCK_TYPED_SCAN_BYTES` is retired. A missing reader counts the session as attended.
- **`mark-done` refuses `--final` while the owner is present.** Within the attended window the marker is refused and the message names a plain `/checkpoint` as the remedy. The owner's own `/checkpoint final` is let through. Every decision is logged in `<config>/checkpoint_mark_done.log`.

## [0.29.0] — 2026-12-03

Minor: the personal session log is `HISTORY.md`, so it can no longer write into a project's own tracked `CHANGELOG.md`.

### Changed

- **The personal session log is `HISTORY.md` (`HISTORY.<slot>.md` under `CCAGE_SLOT`), not `CHANGELOG.md`.** `/checkpoint` rolled older RESUME detail into a git-excluded `CHANGELOG.md`, so a repo with its own tracked changelog got personal session notes written into its public release log. The checkpoint skill, `checkpoint-init.sh`, the RESUME budget guard's messages, the resume auto-read note, the session-document chunk warning and the plan-claim check (a job number RESUME or the log mentions) now all say `HISTORY`. `checkpoint-init.sh bootstrap` creates `HISTORY.md` and excludes it exactly when it excludes `RESUME.md`: a repo that tracks its `RESUME.md` versions its personal log on purpose, so its `HISTORY.md` is left unexcluded too.
- **An old personal `CHANGELOG.md` is moved to `HISTORY.md` the first time `/checkpoint` runs.** `checkpoint-init.sh paths` and `bootstrap` move `CHANGELOG.md` (or `CHANGELOG.<slot>.md`) when `HISTORY.md` is absent and git ignores the old file, and rewrite its `.git/info/exclude` line. A tracked or un-ignored `CHANGELOG.md` is the project's own and is never touched, and outside a git repository nothing is moved. Every decision, including the no-op, is printed on stderr. The retired-decisions check in `resume_budget_check.sh` accepts a retired id found in `HISTORY*.md` or `CHANGELOG*.md`, so older retirements stay valid.

### Fixed

- **Installed edits are back in source.** `checkpoint-init.sh`, the checkpoint skill and `stop_continuation_guard.sh` had been edited in place after 0.28.0, so a reinstall would have reverted them: `/checkpoint --final` refusing the marker while work is in flight (when the audit script is present), the Stop guard holding a stop that skips a due `--final`, and lettered plan ids such as `B2` resolving in `Carrier: after B2`. Their tests (`tests/test_stop_guard_final_due.py`, `tests/test_stop_guard_plan_ids.py`) now live beside the guard.
- **End-to-end check [12] reads RESUME from the chunk hook.** It asked `resume_autoload.sh` for RESUME's text, which moved to `session_doc_chunk.sh` in 0.18.0, so `tests/validate-e2e.sh` had failed one check on every run since. 55 of 55 pass.

## [0.28.0] — 2026-11-29

Minor: the Stop guard judges the plan's state on every stop, and a job counts as carried only while something in the session will wake it when the job ends.

### Changed

- **The Stop guard judges the governing plan's state on every stop, attended or not.** Every open checkbox needs a live `Carrier:` line: `job <id>`, `agent <name>`, `after <item>` or `owner` (with the question asked in that message naming the item). Before, open boxes were counted only when the reply claimed the work was done, so "waiting on jobs" never looked at them, and any question to a present user cleared the stop.
- **A `job <id>` carrier needs a live in-session waiter as well as an armed watcher.** A `ccage-watch` watcher outlives the session but never wakes it, so jobs ended unread. Now a background task of this session must name the job id in its command or output (liveness from the Stop payload's task list, else the output's exit marker).
- **An `after <item>` carrier counts only when the item's own text names that item.** A dependency the item never states is refused and named in the refusal.
- **`stop_hook_active` is logged, never obeyed.** Claude Code sets it when any Stop hook blocked the previous stop, so obeying it let another guard switch this one off. The guard's own counter ends a run of blocks: 3 in an autonomous session, 2 with a user present, reset by an assistant tool call. A present user no longer switches any trigger off.
- **An `agent <name>` carrier is read from the worker's transcript on disk**, because agent-team workers carry no running status in the payload.
- **The auto-checkpoint's hand-over is allowed:** a reply ending with ccage-auto's sentinel (`CCAGE_AUTOCK_SENTINEL`, default `CHECKPOINTED`) with `RESUME.md` written in the last 10 minutes.

### Fixed

- **Background tasks are found after `/clear`.** `CLAUDE_CODE_SESSION_ID` now follows the new transcript while the harness keeps writing tasks under the process's first id, so the Stop guard and ccage-auto read a tasks folder that did not exist. The guard takes each output path from the launch's tool result and records it in the parked snapshot; ccage-auto reads that path, with the launch-id path as a fallback.
- **The shipped guard matches the installed one.** `share/hooks/stop_continuation_guard.sh` was still the 22 Nov version while every 28 Nov fix lived only in the installed copy, so a reinstall would have reverted them. Its tests (`tests/test_stop_guard_state.py`) now live beside it.

## [0.27.0] — 2026-11-26

Minor: keep-warm now pings before Claude Code's own idle compaction and lasts through a night, and a hold's default lapse matches what the supervisor honours.

### Changed

- **Keep-warm pings after 50 quiet minutes, not 55.** Claude Code's idle compaction (setting `idleCompaction`, on by default) restarts its timer after every request and fires at 0.9 of the one-hour cache, 54 minutes, on sessions over 200,000 tokens, replacing the conversation with a summary. A 55-minute ping landed after it; a 50-minute ping lands first, so the full conversation stays cached. Once the pings run out, idle compaction takes over while the cache is still warm.
- **Keep-warm sends up to 18 pings per idle stretch, not 6.** Eighteen pings at 50 minutes cover about 15 hours, enough for a night away; six covered about 6½ hours, so the cache usually lapsed overnight anyway. Each ping costs about a tenth of the rewrite it avoids, so the cap stays under the roughly 20-ping break-even. `CCAGE_AUTOCK_KEEPWARM_INTERVAL` and `CCAGE_AUTOCK_KEEPWARM_MAX` still override both, and `/keepwarm` uses the same defaults.

### Fixed

- **`ccage-watch hold` defaults to a 24-hour lapse, not 72.** The supervisor caps any declared wait at 24 hours (`CCAGE_AUTOCK_SUP_WAIT_MAX_S`), so `hold` printed a lapse time that never applied. `CCAGE_WATCH_HOLD_TTL_S` now defaults to 86400.

## [0.26.0] — 2026-11-22

Minor: `/checkpoint`, `/keepwarm` and the hook that delivers `RESUME.md` and `DECISIONS.md` after `/clear` also ship as the `session-continuity` plugin, so they work without ccage.

### Added

- **The `session-continuity` plugin, from ccage's own files.** `plugin/` holds `/checkpoint`, `/keepwarm` and `session_doc_chunk.sh` with a `hooks.json` that registers the hook exactly as ccage seeds it (12 parts each for RESUME and DECISIONS, all four SessionStart sources). Install it from the claude-skills marketplace (`/plugin install session-continuity@claude-skills`). ccage installs the same files from the same place, so there is one copy of each. With both installed, the plugin's hook sees ccage's registration in the config dir's `settings.json` and stays silent (logged), so nothing is delivered twice.

### Changed

- **The two skills work without ccage.** Every step that runs a ccage command (`ccage plan-report`, `ccage handoff` for `--from-session`, `ccage-auto`) now runs only when that command is on PATH and says what to do otherwise; nothing was removed. `share/skills/` keeps `/checkpoint-threshold` and `/skill-catalog`, which only make sense under ccage.

## [0.25.1] — 2026-11-22

Patch: the stop guard no longer refuses to stop over idle agent-team teammates, and its log names the type of each running task.

### Fixed

- **Idle teammates are not background jobs.** The Stop payload reports an agent-team teammate as running while it sits idle, and the guard counted every task that is not a subagent as a background job, so five teammates idle for one to two hours made every stop with no watcher armed refuse as "5 background job(s) still running", which no watcher can satisfy. A teammate now feeds neither check, because the payload cannot say whether it is working. Each decision line in `stop_continuation_guard.log` now ends with `kinds=`, the running tasks counted by type.

## [0.25.0] — 2026-11-22

Minor: the plan guard covers every plan RESUME lists and accepts verifiable evidence, plan counts and `ccage plan-report --stale` say what is open against the disk and the rulings, and uninstall removes everything install put down.

### Added

- **Plan counts say how much is open, over every listed document.** `plan_status_segment` (in `hooks/lib/plan_docs.sh`, for the status line) prints `plan 53 open / 102 (10 docs, 1 finished)`: open first, over every document RESUME's `### Plan` names. The old segment printed done over total (`33/62 steps`) for the first five documents only, and the owner read it as the open count; the ten documents held 53 open of 102. Session start prints the same totals as one `PLAN COUNT` line; the cap of five still limits the read-first list only (`CCAGE_AUTOLOAD_MAX_PLANS`). `statusline-command.sh` lives outside this repository: it needs its plan segment replaced by one call to `plan_status_segment`.
- **Plan spread sees plans kept out of git.** When git holds no live plan, `plan_live_files` searches the files on disk (`CCAGE_PLAN_FIND_PRUNE`, `CCAGE_PLAN_FIND_MAXDEPTH`, `CCAGE_PLAN_FIND_TIMEOUT_S`). Measured 2026-11-21 in a project with `notes/` in `.git/info/exclude`: git held 0 live plans, the disk 15.

- **The plan guard covers every plan RESUME lists, and accepts verifiable evidence in place of a check.** A document named under RESUME's `### Plan` was guarded only when it had a `## Progress` heading (1 of the 10 listed in the measured project, 14 of 39 across projects); now every checkbox of a listed document is an item. An item with no check can be ticked with `DONE <date>: <evidence>` (a commit `git cat-file` finds, an existing path, a decision id `DECISIONS.md` has, or a job number `RESUME.md` or `CHANGELOG.md` mentions) or `SUPERSEDED by Dnnn (<date>): '<quote>'` (the quote verbatim inside that decision's entry); an invented hash, a missing path or a quote not in the entry is refused with the remedy. A failing check still wins over evidence. Annotations are not part of an item's identity. Setting: `CCAGE_PLAN_JOB_WORDS`.

- **RESUME can no longer call a plan item finished while the plan shows it open.** After an edit of RESUME, `resume_budget_check.sh` reads the added lines for an item ID followed by DONE, MERGED, PUSHED, SUPERSEDED or COMPLETE and refuses once, naming the item and the edit that settles it (tick with `DONE <date>: <evidence>`, or annotate `(open <date>: <what remains>)`). Measured 2026-11-21: "W10: DONE (worker), MERGED + PUSHED af969669" in RESUME while the work list still showed W10 open; run over the whole 885-line RESUME against the unannotated plan documents it finds 3 such items (W10, W12, W13) and one ID collision it leaves alone (W3 is finished in the list that is listed first). Settings: `CCAGE_PLAN_CLAIM_WINDOW_CHARS`, `CCAGE_PLAN_CLAIM_MAX_ITEMS`, `CCAGE_PLAN_CLAIMS_STATE_KEEP`.

- **`ccage plan-report --stale`: what the listed plans say against the disk, the rulings and RESUME's own words.** At most 8 lines, silent when clean: an open item whose check now passes (only when checks are run), whose done-when file now exists, or that cites a decision a later entry supersedes or amends; a finished document still listed; a RESUME line saying DONE over open boxes or "not started" over ticked ones; a plan untouched for 14 days while the project moved on. Session start prints it as `PLAN STALE` (checks not run); the checkpoint skill runs it with checks. On the ten pre-reconciliation plan documents of 21 Nov it finds the two items citing decisions that D385 supersedes and the finished, "not started" GS32 plan. Settings: `CCAGE_PLAN_STALE_DAYS`, `CCAGE_PLAN_REPORT_MAX_LINES`.

- **A new ruling names the open plan items that still cite what it replaced.** When an edit of `DECISIONS.md` adds "supersedes D320" or "amends D360", `resume_budget_check.sh` notes, at most 5 lines, the open items of the listed plans that cite the older decision without the newer, each with the one edit that settles it (cite the newer ruling, or tick `SUPERSEDED by Dnnn (<date>): '<quote>'`, which the plan guard checks against the entry). Explicit citation only; each pair once; never a block. Measured 2026-11-21: D385 replaced Prodigy and two open items kept citing it and D320 for two days; against the real register an edit adding D385 now names 4 open items (W1, P0, P8, P9, all citing D368). Setting: `CCAGE_PLAN_RULING_MAX_LINES`.

### Changed

- **The README matches the code.** Every `install.sh` flag and installed file, every setting with its default, `ccage plan-report`, `ccage review` and `ccb-report`, and the supported shells (bash 3.2 and zsh 5), checked against each command's `--help` and the `CCAGE_*` reads in `bin/`, `share/` and `lib/`.

### Fixed

- **Uninstall removes every file install put down.** `uninstall.sh` left `ccage-watch`, `ccb-report`, `lib/ccb_types.py`, `lib/subagent_watch.py`, the stop guard and the `/skill-catalog` skill behind, so `share/ccage` was never emptied. It now removes them and the empty `lib/` and `prompts/` directories.
- **A clean clone passes its own tests.** The plan-staleness fixture's `RESUME.md` and `DECISIONS.md` were never committed, so every clean clone and CI failed 7 pytest and 8 bats tests. Both are now tracked.
- **The plan-claims refusal names the plan relative to the project on macOS.** With the project path behind a symlink (macOS `/var` is `/private/var`) the refusal printed an absolute path, because the plan documents were resolved and the root was not. The root is now resolved first.

## [0.24.0] — 2026-11-20

Minor: every timing, window and cap is a setting with today's value as its default, a tick's check gets four and a half minutes, and the README says the shared-settings cache problem looks fixed upstream.

### Added

- **Every timing, window and cap is now a setting.** 88 values that were written into the code (ccage-auto's key delays, exit graces and margins; ccage-watch's interval, ttl and probe timeouts; the plan guard's check timeout and caps; the stop guard's windows; the circuit breaker's debounce, lock retries and timeouts; handoff and resume-cost caps; the autoload and budget hooks' counts) each read an environment variable whose default is today's value, so with none set nothing changes. `docs/FEATURES.md` lists them under "Timings, windows and caps". A value shared by two files reads one variable in both (`CCAGE_AUTOCK_INJECTION_TOLERANCE_S` in ccage-auto and the stop guard, `CCAGE_RESUME_BUDGET_BLOCKS` in the budget hook, the autoload hook and `ccage doctor`). A value that does not parse never fails a session: the hooks and ccage-watch ignore it, use the default and log or print one line naming the variable. Constants that are facts (exit codes, the cache lifetimes, Anthropic's price multiples, the hook output limit) stay in code, each marked as a fact.

### Changed

- **The README states the shared-settings cache problem as it was, and that it now looks fixed upstream.** It said one project's cache entries evicted another's; what happened was that a setting saved by one session changed the start of the other sessions' requests, so they missed the cache. A test on Claude Code 2.1.329 found a session keeping its cache when its settings file gained a permission and then an environment variable; model and effort changes were not tested.

### Fixed

- **A bad `CCAGE_PLAN_GUARD_BUDGET_S` made the plan guard allow every tick.** It was read with a bare `float()`; it now goes through the guard's validated reader, which ignores a value that is not a finite non-negative number and logs it.
- **A tick's check gets four and a half minutes.** The plan guard stopped each check at 120 s, so an item whose check is a three-minute build could never be ticked; checks may run up to four minutes under their own 240-second cap, and the guard now allows 270 s.

## [0.23.0] — 2026-11-07

Minor: session start reports how many plan files still hold open items, and the plan guard hears the owner's mid-turn messages and lets a committed check move onto its checkbox line.

### Added

- **Session start reports plan spread.** From three git-tracked plan files holding open items (outside `archive/` and `records/`), `resume_autoload.sh` prints how many there are and which of them RESUME's `### Plan` does not name, and points to the `programme-plan` skill. Measured 2026-11-07 over 39 repos: six reach three or more (24, 9, 8, 7, 4, 4); in the repo with 7, rulings had spread over 19 plan files and a superseded rule ran for 17 days. 5 to 6 ms (one `git ls-files` and one `grep` over the candidates).

### Fixed

- **The plan guard hears the owner's mid-turn messages.** A message typed while the session is working is recorded as a queued-command attachment, not a user turn, so an approval quoted from it was refused (measured 2026-11-07: twice on one edit). Queued commands of human origin now count; task notifications, which arrive the same way, still do not.
- **Moving an item's check onto its checkbox line no longer needs the owner.** The check the item describes in the plan as last committed (a backticked command right after `done when:`, or after a colon that follows it, outside its evidence lines) may move, unchanged, into the ` — done when: ` slot, and be ticked in the same edit if it passes; each move is logged as `MOVE` with its command. A check described in words is no longer part of the title, and runs only to the next ` — ` part, so a write set after it is still compared. A check first written since the last commit, or any other backticked text under the item, still needs the owner's words, and the refusal says so.

## [0.22.1] — 2026-11-04

Patch: an install no longer overwrites the user's own edits, and the Python tests run in CI.

### Fixed

- **`install.sh` no longer puts back a CLAUDE.md anchor the user replaced.** A `~/.claude/CLAUDE.md` that carries its own "Session continuity (ccage)" section is left alone; before, every install appended the ccage block again.
- **The `/checkpoint` skill ships the end-of-work audit**, so an install no longer overwrites it. `checkpoint-init.sh mark-done` runs `~/.claude/scripts/end_of_work_audit.py` when that script exists: findings refuse the done-marker (exit 3) unless `CHECKPOINT_AUDIT_ACCEPT="<why>"` says why they stay, which is recorded in the marker. Without the script nothing changes. The audit had been added to an installed copy only.
- **`tests/test_seed_hooks.bats` no longer reads `CCAGE_DOC_CHUNKS` from the environment**, which made one test fail for anyone who exports it.

### Changed

- **CI runs the Python tests** (`tests/*.py`) on the ubuntu bash leg; no leg ran them before. `tests/ci-local.sh` falls back to `uvx` for pytest instead of skipping it silently.

## [0.22.0] — 2026-11-04

Minor: a plan item is done when its check passes, and two new commands report and review plan items.

### Added

- **Plan contract: a plan item is done when its check passes.** A `## Progress` line may end with ` — done when: `<command>``. `share/hooks/plan_contract_guard.sh` (PreToolUse on Edit, Write and MultiEdit of any markdown file with a `## Progress` section; seeded into cages with the session-docs hooks; `CCAGE_NO_PLAN_GUARD=1` stops seeding it) refuses to tick `- [ ]` to `- [x]` unless the item's command exits 0 (run in the plan's git root, 120 s cap, the whole process group killed on timeout), and refuses to drop an item or change its ID, title, write set or done-when unless the plan carries `owner approved: "<quote>"` for it, with a quote of 20+ characters that appears in a turn the owner typed (not a teammate message, notification, command output, hook feedback, compaction summary or text ccage-auto types itself). Evidence on an indented line below an item needs no approval. An unreadable transcript is a refusal; an internal error allows the edit; every decision, with the reason for a refusal, is logged to `plan_contract_guard.log`. Logic in `lib/ccage_plan.py`; runs on Python 3.9+. **Trust:** a done-when command runs as you, outside Claude Code's permission prompts, whenever its item is ticked, so only tick plans whose commands you trust.
- **`ccage plan-report <plan.md> [--no-run]`** prints each item with its state and the result of its check now; a ticked item whose check fails is REGRESSED and the exit status is non-zero.
- **`ccage review <plan.md> <ID> [--diff RANGE] [--files F...] [--model opus] [--effort high]`** asks an independent model (agentcall, tools off, JSON schema) whether the work does what the item says, and saves `reviews/<ID>-<UTC time>.md` with the verdict, findings and provenance. Prompt: `share/prompts/review.md`. Exit 0 on PASS, 1 on NEEDS_WORK, 2 when the review could not be made.
- The session-start PLAN STATE line names open items with no done-when check as "not checkable".

### Changed

- **`CCAGE_SEED_LOCAL_HOOKS` now removes retired hooks.** A cage registration whose script is in the hooks dir but is no longer registered anywhere in the user's own `settings.json` is removed from the cage. ccage-owned hooks and hooks outside the hooks dir (a sibling such as `hooks_backup/` included) are untouched, and nothing is removed when the source registers no hook from the hooks dir at all. Every removal, and every removal that check held back, is logged to `<cage>/ccage-seed-hooks.log`.

## [0.21.1] — 2026-10-31

Patch: two fixes, no new options.

### Fixed

- **earlyoom can spare a session's wrapper and watcher.** Under memory pressure earlyoom ended three sessions on 2026-10-18 by killing their `ccage-auto` wrappers: as plain `python3` they matched its `--prefer` rule. `ccage-auto` and `ccage-watch` now set their process name at startup, so an `--avoid` rule can match them by name. A no-op where that call is unavailable; running processes keep the old name until they restart.
- **`ccage-auto --say` no longer loses a message sent while no session is running.** A watcher used to drop any message older than itself, so a message sent to a closed session was thrown away unread when the next one started (2026-10-31: two messages from another project's session, kept nowhere else). The next session now types it once it has had its first prompt, led by when it was queued, how long it waited and a reminder to check it still holds. `--say` also says plainly when no session of that slot is running to take the message (watcher records now carry their slot), and, when one is already waiting, how to send both together. A message, new or old, now waits while the user has a half-typed prompt instead of being added to it and submitted.

## [0.21.0] — 2026-10-05

Minor: the resume prompt now says something different, and session docs gain a way to bound their own size.

### Changed

- **The resume prompt tells a warm resume from a cold one.** Measured on Claude Code 2.1.289: an interactive session resumed with `-r` or `-c` two minutes after it ran READ the whole prior conversation from cache (Opus 5.5: 94,770 read, 341 written; Sonnet 5.5: 68,391 read, 454 written; Haiku 4.5 the same). The prompt used to say every resume misses the cache. It now compares the last activity with the cache lifetime the session wrote at (1 hour or 5 minutes; unknown counts as 5): inside it, the estimate is a cache read at the model's read rate, which usually falls under the prompt threshold, so you are not asked at all; past it, the estimate is the full rewrite, as before. README, FEATURES, the handoff header and the keepwarm skill no longer claim a warm cache cannot help a resume.
- **The checkpoint skill records directives, finished work and where results live.** Three rules from three repeat-work incidents found in transcripts: an instruction the owner gave is a `### Next` item in the owner's words with its scope, never an "undecided" entry; a short `### Done (do not redo)` list with evidence, because CHANGELOG is not loaded at session start; and grep `DECISIONS.md`, plan docs and notes before filing anything as open. Plus a rule for an oversized register: index on top and a `max-chars` header line.

### Added

- **A session doc can bound its own delivery** with `<!-- ccage: max-chars=N -->` in its first 20 lines. Delivery stops after the first `N` chars, and the last part says how much stayed on disk and to grep it. On a 615 KB register with a complete index on top this cut session-start delivery from ~327,000 chars (~136k tokens, 22% of a 1M window together with the rest) to ~62,000 (~26k tokens), index included. Without the line, nothing changes.

### Fixed

- **The DECISIONS size NOTE no longer says "Nothing was dropped."** It did so in sessions whose chunk hook reported most of the register NOT delivered. It now states the size and the remedies, and stays quiet for a register that bounds itself.
- **Session age on macOS** is computed in UTC; the BSD `date` fallback read the transcript's UTC timestamp as local time.

## [0.20.0] — 2026-10-05

Minor: keep-warm is on by default, which changes what an existing `ccage-auto` user gets, and there are three new knobs.

### Added

- **Keep-warm, on by default.** A watched `ccage-auto` session that sits idle for 55 minutes gets one tiny typed turn, which re-reads the cached conversation at the cache-read price and resets the one-hour cache clock; a lapsed cache costs a full rewrite. At most 6 pings per idle stretch, only from 100k tokens of context, only on the 1-hour cache tier. It types only when the facts say it is safe: no tool call is waiting for a result (a permission prompt, a menu, a plan approval), nothing is half-typed since the user's last Enter, and that Enter wrote something to the transcript (a `/model` or `/config` picker writes nothing until a choice is made). Off at launch with `--no-keepwarm` / `CCAGE_AUTOCK_KEEPWARM=0`, live with `ccage-auto --keepwarm off|on`. `/keepwarm` gains `off`, `on` and `status`.
- **`ccage-auto --say "text"`** types one message into this slot's running session, once, within one poll. It refuses to overwrite a message still pending, and says when no watcher is running to deliver it.
- **Session start flags plan problems.** `plan_docs.sh` now ships with ccage (it was only in the installed copy): a ticked plan step that names a file which does not exist is reported, and `/checkpoint` warns when it lists a plan with no checkboxes to measure. A Syncthing conflict copy of `RESUME.md` is reported at session start.

### Changed

- **The checkpoint skill is pinned to `effort: medium`.** A skill's effort setting binds (measured), and on Opus 5.5 an effort change keeps the conversation cache. It also carries two newer rules: record the check that settles a fact about the outside world, not last time's answer; and dispatch only long tasks, doing short fully-specified ones inline.

### Fixed

- **An armed watcher now silences the idle supervisor in every job state**, not only while one of this session's own background jobs is producing output. A watcher counts only while its process is alive and within its time limit, so a dead or unbounded watcher can no longer mute the supervisor.
- **The shipped Stop guard trusts Claude Code's own list of running background tasks** (`background_tasks` in the Stop payload) over guesses from transcript files, which had reported a finished agent as still running.
- **Prices:** Opus 5.5 ($4 / $20 per Mtok) and Sonnet 5.5 ($2 / $10) are priced as themselves in the resume estimate and the handoff cost. Cache reads are priced per model: 0.05x input on Opus 5.5, 0.025x on Fable and Mythos 5.1, 0.1x elsewhere.

### Tests

- The end-to-end test session now reads the keystrokes that arrive while it settles before exiting on a log line; whether a test saw a ping typed just after its log line had depended on scheduling.

## [0.19.0] — 2026-09-03

Minor, not a patch: this adds four knobs and changes what an existing user gets by default — a session that marks itself done now closes instead of staying open.

### Added — the session closes itself when the work is done

- **`ccage-auto` closes the Claude session once `.ccage-session-done` appears (`/checkpoint --final`), and hands the terminal back.** It types `/exit`; when Claude goes, the pty read loop hits EOF, raw mode is restored, and the caller's shell prompt returns — the terminal window and any SSH session stay up. Opt out with `--no-exit-on-done` or `CCAGE_AUTOCK_EXIT_ON_DONE=0`.
- **The close waits for the marker-writing turn to finish.** `/exit` is preceded by an Escape, which interrupts a running turn, and the marker is written *part-way* through one — the checkpoint skill writes it at step 8 and `--final --tidy` then runs the whole tidy pass. So the watcher waits for the transcript itself to stop growing (a fact on disk, not a model claim) before closing, with a ceiling so a session that never goes quiet still closes. Tunable with `CCAGE_AUTOCK_DONE_GRACE` (default 10s; `0` closes immediately).
- **`/clear` is typed once, and the resume prompt waits for proof that it ran.** The watcher enters a `CLEARING` state and polls for transcript *rotation* — the fact on disk that says the clear happened. Only then is the resume prompt typed. If the rotation never comes within `--clear-timeout`, it gives up **without** resuming and returns to normal, where the ladder re-nudges from a fresh confirmation.
- New knobs: `--exit-on-done` / `--no-exit-on-done` (`CCAGE_AUTOCK_EXIT_ON_DONE`), `CCAGE_AUTOCK_DONE_GRACE` (default 10s), `--clear-timeout N` (`CCAGE_AUTOCK_CLEAR_TIMEOUT`, default 300s).

### Fixed

- **A dirty prompt line turned `/clear` into `leftover-text/clear`.** The watcher now sends Escape (dismiss any menu), then Ctrl+E, then Ctrl+U (wipe the line) before typing a slash command — as **three separate keypresses**. They cannot share a write: a terminal keypress parser decodes Escape followed within ~500ms by another byte as one Alt-modified key, so `\x1b\x15` sent together emits neither `escape` nor `ctrl+u` and clears nothing. Measured against node's readline parser, the one Ink forks: one chunk and a 300ms gap both merge; 700ms separates. Ctrl+E comes first because Ctrl+U deletes to line *start* only. Still deliberately never `\x03` (Ctrl+C), which would raise `SIGINT` in the session's own child processes.
- **The done-marker close signalled the wrong process with a signal it ignores.** The fallback was `SIGTERM` on the pty child. In a real cage that child is the interactive bash running the `claude` shell function — whose body ends in a subshell, so Claude is bash's *child* — and an interactive bash ignores `SIGTERM`. Measured on that exact process tree: `SIGTERM` leaves both alive, `killpg` leaves both alive (job control gives the command its own process group), and only `SIGHUP` takes both down. The fallback is now `SIGHUP`, then `SIGKILL`, and waits on the child rather than on an internal flag that races the read loop.
- **A queued `/clear` swallowed the resume prompt and left the session idle with no instruction.** Observed live. The session was mid-turn, so Claude Code *queued* the `/clear`; three seconds later the watcher typed the resume prompt on a timer, the still-live **old** session consumed it, and only then did the queued clear run and wipe it. The new session came up with nothing to do. Two things that look like fixes make it worse and are gone: resuming anyway after retries reproduces the incident exactly, and re-typing `/clear` queues a second copy that fires *after* the resume and clears the session just resumed. So the resume prompt is now typed only on rotation, never on a timer, and `/clear` is never re-typed. `--clear-retries` is retired; `--clear-timeout` goes 5s → 300s, since it now bounds a wait rather than a retry.
- **A `pause` arriving mid-clear stranded the session too — the same defect through a third door.** `/checkpoint-threshold pause` was checked *above* the CLEARING branch, so a pause landing between `/clear` and the rotation withheld the resume prompt for as long as the pause lasted: context gone, nothing typed after, and no timeout to rescue it because the whole state machine was being skipped. Pause means "start no NEW nudges or clears"; a cycle already in flight is bounded by `--clear-timeout` regardless, so it now resolves before the pause is honoured.
- **The stand-down marker could silently swallow an in-flight `/clear`, leaving a cleared session with no instruction.** The done-marker check sits above the `CLEARING` branch and ends the poll loop, so a marker arriving mid-cycle dropped the resume prompt. Two directions, both closed. The supervisor no longer *starts* a clear it is about to abandon: when a confirmed escalation writes the marker and the session is going to close, it stands down without clearing (nothing is lost — the next launch starts fresh — and a `/clear` racing `/exit` is exactly the queued-clear interleaving to avoid). And when the marker arrives from the model's own `/checkpoint --final` while an ordinary clear is in flight, the cycle is resolved explicitly rather than dropped: under `--no-exit-on-done`, where the session keeps running, the resume prompt is typed **before** standing down; under the default, where the session closes, the cycle is abandoned with a log line saying so. This was invisible before 0.19.0 because the old code typed `/clear` and the resume prompt synchronously in one poll.
- **The `COOLDOWN` state could wedge permanently.** It only returned to `NORMAL` when `pct < soft`, so a `/clear` that did not take left occupancy high and every later poll hit `continue` with no branch able to fire again. It now releases on the cooldown clock alone.
- `/exit` no longer leaves the stop guard's `injected` marker behind — it ends a session rather than starting a turn.
- `run_proxy` no longer reports success when its child has vanished with nobody holding the exit status.

### Tests

- The three defects above were all invisible to the bats suite by construction: it launches via `CCAGE_AUTOCK_EXEC`, a bare command bash execs in place, so the pty child is the stub and the wrong signal happens to work; and the fake session matches raw bytes, so it has no keypress parser to reveal the merged Escape. `tests/test_session_close.py` pins both directly — decoding the bytes the watcher actually writes through a real keypress parser, and asserting `SIGTERM` cannot kill a subshell launcher while `SIGHUP` can. New bats cases cover the `SIGHUP` path end to end, the close waiting for a still-producing turn, a queued `/clear`, a `/clear` that never takes, and a done marker arriving mid-clear from both directions.
- **The Python tests were running nowhere, and that is fixed.** `ci.yml` is a shell-only matrix with no pytest; `tests/ci-local.sh` named a single file; and no `.bats` file invokes a `.py` test. So `tests/test_weekly_floor.py` and `tests/test_session_close.py` — the latter pinning this release's two central fixes — were executed by nothing. `ci-local.sh` now runs `pytest tests/`, the whole directory: a new test file must be picked up by being written, not by being remembered in a list.
- **The suite stops sleeping on timers it does not need.** The fake session took `FAKE_EXIT_ON_LOG` / `FAKE_EXIT_ON_N`, ending a scenario on the condition the test actually asserts instead of on `FAKE_DEADLINE`. Measured, per test, counting only stub modes that genuinely never exited early: ~90s off the suite. The remaining time is the scenarios' own `SUPERVISOR_IDLE` / `ESCALATE` / `done_grace` clocks, not idling — so the deadline stays as the backstop, and a genuine failure still fails the way it always did.
- `tests/conftest.py` holds the one copy of the `SourceFileLoader` import of `bin/ccage-auto` (it has no `.py` suffix); three test files had grown their own. The fake session's transcript-rotation writer is likewise one helper rather than three near-identical copies with the token arithmetic spelled differently in each.
- `test_transcript_quiet_for_tracks_the_active_transcript` was passing for the wrong reason: it backdated the transcript 60s, which put it *before* the watcher's `start_time`, so `active_jsonl` filtered it out and the assertion was satisfied by the "nothing to read" sentinel rather than by a measured gap. It now pins `start_time` and asserts the sentinel is *not* what came back.

## [0.18.0] — 2026-08-20

### Added — session docs are delivered whole, in labelled parts

- **A hook cannot inject more than 10,000 characters, and nothing said so.** Claude Code caps every hook injection path — plain stdout, `additionalContext`, `systemMessage`, `initialUserMessage` — at 10,000 characters (the constant `Drp=1e4` in the 2.1.237 binary, applied at all four call sites). Past the cap the output is written to disk and only a **2,000-character preview** reaches the model. A 76 KB `DECISIONS.md` was therefore arriving as 2 KB, and a 19 KB `RESUME.md` had been losing most of itself the same way — silently, for as long as those files had been that size.
- **`share/hooks/session_doc_chunk.sh` delivers a document as N parts**, registered one hook command per part (`session_doc_chunk.sh <resume|decisions> <k> <n>`, default 12 per document). Each part emits one balanced slice on line boundaries; the parts reassemble to the source byte-for-byte. `/clear` re-runs every part, each re-reading from disk, so delivery stays fresh rather than frozen at launch.
- **Parts arrive in COMPLETION order, not registration order** — measured, and the reason every part carries its own framing and an explicit `part k/n` label. Six hooks registered 1..6 but made to finish 6..1 were delivered 6,5,4,3,2,1, whether registered as six entries or as one entry with six commands. This cage's own transcripts show the same thing: the autoload hook is registered first and delivered last, because it is the slowest. No hook can promise to precede another, so a framing line that rode only on part 1 would as often as not be read after the content it frames.
- **`n` is capacity, not a fit.** It is seeded once and never reconciled; the script decides at run time how many parts the current file needs, so documents grow and shrink with no re-seeding, and parts past the end of a short document cost one no-op. Long lines shrink the usable ceiling, because a part is built from whole lines and is sized `CCAGE_DOC_CHUNK_CHARS - longest_line - overhead`.
- **Nothing is dropped silently.** Every loss notice — a line-budget cut, a capacity overflow, a single line too long to fit any part — is emitted *before* the content, so it survives even when the part it is attached to is itself replaced by a preview. Every invocation, including each no-op, appends one line to `$CLAUDE_CONFIG_DIR/session-doc-chunk.log`, so "did all 9 parts arrive?" is a one-line grep.
- New knobs: `CCAGE_DOC_CHUNKS` (parts per document, default 12), `CCAGE_DOC_CHUNK_CHARS` (characters per part, default 8500), `CCAGE_DECISIONS_BUDGET_BYTES` (advisory nag, default 48000).

### Changed

- **`resume_autoload.sh` no longer emits document bodies** — it keeps the side effects (stale-marker clearing, watcher reaping, plan-doc pointers) and the one-line health NOTEs. It also stops printing a framing line for the register: hook outputs are unordered, so "the register follows below" was as likely to be read before or after the parts as with them.
- **The `SessionStart` hook block is rebuilt rather than appended to.** Appending cannot keep `2n+1` entries together once locally-seeded hooks are added between launches. A user hook bundled in the same entry as a ccage hook survives the rebuild.
- **`DECISIONS.md` is delivered whole, with an advisory size NOTE instead of a cut.** The previous 120-line truncation silently dropped live decisions; the NOTE applies the same pressure without the data loss.
- **The trust note in `docs/FEATURES.md` now states the real numbers** — up to ~102,000 characters per document rather than a 2 KB preview, `DECISIONS.md` included, and the `=== … ===` part labels explicitly called out as forgeable by document content and not a trust boundary.

### Fixed

- **`ccage-auto` spent 93% of its runtime asking an interactive shell where the cage was.** `resolve_config_dir` probed via `bash -ic`, sourcing the whole `.bashrc`: 1.36 s of a 1.75 s `--status`, paid on every invocation not already inside a cage. `CCAGE_NO_INTERACTIVE_RESOLVE` skips it — 1,585 ms to 153 ms, and 1,749 ms to 73 ms in-process.
- **The non-interactive fallback ignored an installed cage-dir override**, pointing the session at the wrong cage with no error. It sourced only `claude-isolation.sh`, where `_ccage_config_dir_override` is a stub returning 1, so a `claude-overrides.sh` was never consulted. It now sources the companion file the same way `bin/ccage` does, guards included.
- **Hook identity was derived from the last token of a command**, which for an argument-carrying registration is a number, not a script. Five places derived it; three were wrong, each failing differently and silently — parts never seeded, entries left behind at uninstall, a ccage hook copied in over a deliberate opt-out. All five now match the first token naming a `.sh`, with a regression test that goes red if any one of them drifts back.
- **A drifted `settings.json` could never repair itself.** The launch fast-path compared an aggregate count, which a cage holding 24 `decisions` parts and 0 `resume` parts satisfies exactly — so it concluded "already seeded" on every launch and the merge that would fix it never ran. It now counts per document kind.
- **A relocated hooks directory left every cage calling a path that no longer existed.** Registration identity deliberately excludes the path so a moved directory is not mistaken for a new hook, but nothing then repointed the old commands, and a hook whose script is missing fails silently. The comparison now also checks the raw command strings.
- **`CCAGE_NO_AUTOLOAD` did nothing in a cage that was already seeded** — the opt-out only skipped registration, leaving the existing hooks firing. It is now honoured at run time as well.
- **An unvalidated `CCAGE_DOC_CHUNK_CHARS` destroyed the payload.** A value of `0`, or any non-numeric value, reached awk as a divisor: division by zero, the entire register absent from context, and the hook still exiting 0. Validated now, like its sibling.

## [0.17.1] — 2026-08-19

### Fixed — a pre-exec hook could not stop exporting into the calling shell
- **The hook ran in the interactive shell, so its `export`s outlived the launch.** `claude()` calls `_ccage_pre_exec_hook` in-process, with no subshell between the hook and `command claude`. An opt-in route set there — `ANTHROPIC_BASE_URL` pointing at a local translation proxy, guarded by a flag — stayed exported for the life of that shell and silently captured every later `claude` / `ccage` / `ccage-auto` launch in it.
- **The opt-in flag evaporates correctly; its side effects did not.** bash does not persist an assignment prefix on a *function* call, so `FLAG=1 claude …` leaves the flag unset once the function returns. That is what made the leak silent: the gate read as off while the routing it had installed was still on. Observed as a launch with no `--model` sending the default model to a proxy that maps only open-weight models, which answered 500 to every request until the retry budget ran out.
- **The wrapper already had the discipline; the extension point sat outside it.** `CLAUDE_CONFIG_DIR`, `CLAUDE_CODE_ATTRIBUTION_HEADER` and `DISABLE_AUTOUPDATER` use `local -x` precisely so they cannot bleed into an unrelated tool run after a later `cd`. The hook contract documented a few lines above them said "Can export env vars", and a hook took it literally.
- **The hook and `command claude` now run in a subshell**, giving a hook's exports the same launch-scoped lifetime `local -x` gives the wrapper's own vars. It costs nothing: bash execs the last command in place of the subshell fork, so process tree and fork count are unchanged (measured, not assumed). `_ccage_intercept_resume` deliberately stays outside — its `return` still has to be able to abort the launch.
- **Four bats cases in `test_env_defaults.bats`, mutant-verified against the pre-fix file.** Two assert no leak and fail without the subshell; two assert the contract still holds — the child still sees what the hook exports, and hook-appended CLI flags still reach claude.

### Added
- `share/claude-overrides.sh.example` gains a commented example of the pattern that broke — opt-in routing through a local gateway or translation proxy — which is safe to copy now that hook exports are launch-scoped.

## [0.17.0] — 2026-08-17

### Added — a fourth exit from the idle poke: a declared wait on the USER
- **The three exits covered machine waits only.** `ccage-watch arm` requires a `--cond` that exits 0, and there is no such command for *"a human has to run this"* — so a session blocked on a person could not answer the supervisor honestly. It had to pick a falsehood, and the one it picked, observed live across five consecutive pokes, was **carry on**: it manufactured speculative work under a stated assumption rather than say it was stuck. That is worse than idling — it spends tokens and puts guesses into the deliverable.
- **The nag loop was also unbounded, against the ladder's own termination argument.** `_worked_since()` resets the episode on any tool call, so *"one poke, one restart, then silence"* only ever held for an **inert** session. A session that is responsive but blocked answers each poke with some tool use, resets the budget, idles, and earns a fresh poke — forever. Responsive-but-blocked was the one state the ladder could not terminate on.
- **`ccage-watch hold --question '<what you need from them>'`.** No daemon is spawned: there is nothing to poll, because the thing being waited on is a person. It stands the supervisor down until the user types or the TTL lapses (default 72 h — longer than a watcher's, since a human answering is slower than a job finishing).
- **It is not a mute button, and that is the whole design constraint.** The ratified rule from 0.16.0 is that a model-authored signal may keep the supervisor awake but never send it to sleep. A hold qualifies only because the silence ends *without the session's cooperation*: the user's next genuine keystroke clears it, or it expires and `reap` records the unanswered question. And it must **name the question** — a session that cannot state what it is waiting for does not know, which is exactly the test `--cond` applies to a watcher.
- **The question is written into `RESUME.md` immediately, not when the hold ends.** The escalation ladder can checkpoint and `/clear` the session before the user ever looks at the terminal, and a question that exists only in scrollback does not survive that.
- **A landed job still reaches a held session.** A hold means *waiting on the user*, not *deaf*: a finished job is news the session can act on without them, so burying it would turn a wait on a human into a wait on nothing.

### Fixed
- **`ccage-watch reap` would have fabricated a death for any hold.** `liveness(None)` is `DEAD`, so a pid-less spec in the watch dir read as a crashed watcher — it would have been written into `RESUME.md` as `WATCH DIED` and deleted, silently converting a declared wait into a fabricated death and discarding the question. `list`, `reap` and `ccage-auto`'s own `_watch_armed()` now all branch on spec kind.
- **A job stopped with `TaskStop` looked like it was running forever — in shipped 0.16.0 code.** The harness marks a job that ran to completion `[exited with code N]`, but one that was deliberately stopped `[killed]`. Both readers grepped for the exit form alone, so every stopped job stayed "live" for the rest of the session: the Stop guard demanded a watcher for it on every later turn, and `ccage-auto` never saw it land. Found live, twice in a row, with `pgrep` proving nothing was running — the cry-wolf direction, where a guard firing on a checkable-and-false fact is one people learn to route around. The terminal markers are now a named closed set in both `share/hooks/stop_continuation_guard.sh` and `bin/ccage-auto`, pinned to one spelling by a test that greps both files, with a counter-test so widening the set can never blunt the trigger.
- **The supervisor's own keystrokes cannot clear a hold.** `ccage-auto` types through the pty and the transcript stamps that `origin=human`/`promptSource=typed`, indistinguishable from real typing (measured 2026-08-15). Without subtracting the slot-scoped `.injected` marker exactly as the Stop guard does, the supervisor's poke would clear the hold it had just respected — an exit that looks implemented and is a one-tick no-op. Both readers are now pinned to one tolerance by a test that greps both files.

## [0.16.0] — 2026-08-16

### Added — a bounded supervisor for the other way a session stalls
- **The occupancy ladder manages a session that grows too big; nothing managed one that simply stopped.** Measured: a session stopped at 23:33 with a detached job still running, the job finished at 23:48, and the session sat at the prompt for eleven hours. The Stop hook is the only intervention point in that story and it fires once, at the instant of stopping — after which nothing in the system ever asks again, and `ccage-auto` was watching only context occupancy. The two halves each held a piece of the answer: the hook knows everything at the moment a turn ends but can act only once; the watcher can act at any time but knew only how full the window was.
- **They are now wired together.** The Stop hook writes a *parked record* — a snapshot of running jobs and scratchpad logs, taken as facts on disk — at **every** stop, whether it allows or blocks. `ccage-auto` runs a bounded ladder off it: one question, then one checkpoint→clear→resume, then the circuit opens and stays open until the session does real work again. "Real work" means a tool call, not a reply, so a session that answers *"still waiting"* and stops does not earn a fresh round — that distinction is the whole termination argument, and without it the design is a nag loop.
- **It never infers that the work is finished.** It states an observation, asks, and accepts a *command* as the answer: carry on, `/checkpoint --final` if there is genuinely nothing left, or `ccage-watch arm` if the wait is legitimately serial. A marker file is a fact; a phrase is not. The poke also never asserts *why* it fired — an earlier guard that did assert its reason matched a quoted counter-example and told the reader it had claimed completion, which teaches that a guard's reasons are noise.
- **Job-aware, in both directions.** A job still growing with a watcher armed for it is a declared serial wait, and the supervisor stays quiet. A job that has **landed unread** gets the highest-precision question there is, naming the file — because reading the result is the entire point, and that is the state most likely to mean somebody is waiting on an answer nobody read.
- Knobs: `CCAGE_AUTOCK_SUPERVISOR` (default on), `CCAGE_AUTOCK_SUPERVISOR_IDLE` (300 s), `CCAGE_AUTOCK_SUPERVISOR_ESCALATE` (300 s).

### Added — the watcher can write the stand-down marker itself, on facts alone
- **A hands-off run should not be hostage to the model remembering to run `/checkpoint --final`.** The watcher now writes `.ccage-session-done` when a checkpoint is genuinely confirmed on disk, nothing is running, and the supervisor's own escalation is what produced it.
- **It will not write one for silence.** A session that went quiet and never answered gets no marker — that would change its meaning from *"the model confirmed nothing is left"* to *"nobody replied"*, and the marker silences the watcher entirely. The asymmetry is deliberate and load-bearing throughout this release: anything the model writes may wake the supervisor, and only a fact on disk may send it to sleep.

### Fixed — the Stop hook was blind to most of the jobs it was meant to see
- **Background jobs were read from the wrong directory for an entire run.** The scratch dirs are keyed on the session id the *process launched with*, which `/clear` never changes, while the hook used the transcript's current `session_id`. Measured: a session wrote every background job under one id while the hook looked under another, and reported "no jobs" for fourteen hours.
- **A quiet job was called finished.** A 180-second freshness window treated three minutes of silence as completion; the harness appends an explicit exit marker when a job really ends, so the marker is the signal and mtime is noise.
- **A detached `setsid nohup … > log` job created no tracked output at all** — this project's normal pattern for a long run — so the hook recorded nothing about it. Those logs are now snapshotted with their sizes, and liveness is decided by growth between two samples rather than by a guess.
- **A phantom job could block a stop.** The tasks directory accumulates output files for calls that are not background jobs; two sat at zero bytes with no exit marker, and the guard duly announced "1 background job still running" with nothing running. An empty output is no longer evidence of a job.

### Fixed — the guard demanded a declaration that was already written in front of it
- An unticked plan item whose own line says it is blocked on or parked by the user is **not open work**. All three items the guard reported against a real register carried exactly that, and the refusal asked for a deferral to be declared out loud in the very file where it already was. The marker must be at the head of the item, and matching is anchored there — a bare mention of "deferred" or "parked" inside an item's text does not suppress it, because suppressing real work is the wrong failure direction.
- **`stop_hook_active` is honoured.** This file previously asserted the field did not exist, verified against the reference on 2026-08-10; it is present in the installed build and documented as the platform's anti-loop flag. One block per continuation chain is the right ceiling now that the supervisor owns persistent follow-up: the hook nudges at the doorway, it does not run a loop.

### Fixed — the watcher's own keystrokes were being read as the user being present
- `ccage-auto` injects by writing to the pty, which is indistinguishable from a human typing: the transcript stamps those turns `origin: human, promptSource: typed` (confirmed against a real transcript). So for fifteen minutes after every clear the Stop guard believed someone was at the keyboard, halved its budget and switched a trigger off entirely. Injections now leave a mark the guard subtracts.
- The mark is **slot-scoped on both sides**. `CCAGE_SLOT` lets several sessions run against one project, and an unscoped marker would be shared between them — one slot's injection masking another slot's genuine typing, switching attended detection off for a session where the user really is present.

## [0.15.2] — 2026-08-14

### Fixed — the stop guard read the wrong project's state, two ways
- **Under `CCAGE_SLOT` the plan verdict came from another workstream's RESUME.** `plan_open_items()` hardcoded `RESUME.md` while everything else that touches these files is slot-aware — `resume_autoload.sh`, `/checkpoint`, `ccage-watch`, `ccage-auto` — so a slotted session claiming "all done" was judged against the trunk's checkboxes: a false block on items that are not yours, and a false pass while yours are open. The trigger's own comment claimed it read "the same section resume_autoload.sh reads", which is exactly what it did not do. Validation matches every other site: an unsafe slot is ignored and falls back to the plain file, never becoming a path component.
- **Every ground truth the guard consults was keyed on the payload's `cwd`, which is not the project.** `cwd` is "the current working directory when the hook is invoked" and follows Claude's own `cd` (the hooks API ships a `CwdChanged` event for precisely that); `CLAUDE_PROJECT_DIR` stays at the root. Measured from a subdirectory: the transcript, the subagent dir and a background job's output file all stayed under the PROJECT slug, so one `cd` pointed nine paths at a directory that does not exist — and each trigger then failed silently in the permissive direction: no transcript dir → no live agents, no tasks dir → no background jobs, no RESUME → no plan items, no typed-turn record → an attended session read as unattended. A guard that switches itself off on `cd` is worse than no guard, because its silence is indistinguishable from a clean stop. There is now one `project` anchor, and the project-slug rule is computed once rather than in four hand-written copies — the fifth copy of that rule is what turned the macOS leg red in 0.15.0.

## [0.15.1] — 2026-08-13

### Fixed — un-pausing auto-checkpointing threw away a checkpoint made while paused
- **`/checkpoint-threshold pause` suspends the whole occupancy state machine, so a confirmation that arrives while paused is read by nobody** — and un-pausing reset the state to NORMAL unconditionally, discarding it. The sequence is ordinary: occupancy crosses the soft threshold and the model is nudged, you pause for a delicate stretch (a long subagent run you don't want interrupted), the model checkpoints and prints the sentinel anyway, you resume. The `/clear` that the checkpoint existed to enable never happened, and because occupancy was still above soft, the very next poll nudged again — asking the model to redo work it had just finished. Un-pausing now preserves the NUDGED state when a checkpoint has actually been confirmed, so the normal branch picks it up and clears on the next poll; with nothing confirmed it still re-arms from NORMAL exactly as before. Only reachable if you use `pause`.

## [0.15.0] — 2026-08-13

### Added — `ccage-watch`, a condition watcher that outlives the session that armed it
- **A watcher armed inside a Claude session does not survive the session, so every "you'll get a notification when CI finishes" was a promise that could not be kept.** Measured across three sessions (`plans/2026-07-23-trackb-forensics-autocast.md`): each ended correctly, each armed a `Bash(run_in_background)` bridge to the next session, and the harness killed that process **50–131 s after the last assistant turn** — against observed human gaps of 8h23m and 13h56m, with nothing re-driving anything. `ccage-watch` is an OS process parented to init instead, so it genuinely outlives the session. It polls a shell command (`--cond`; exit 0 means met, default every 600 s, expiring after 86400 s) and appends a distinctively-marked block to the project's `RESUME.md`, which is auto-read at the next session start. Subcommands: `arm`, `list`/`status`, `reap`, `disarm`, `selftest`.
- **It will not launch, resume or relaunch a session.** That capability was cut, not defaulted off: closing a session is itself a decision, often made *because* a job is long-running, so relaunching behind the user overrides a deliberate choice. No API calls and no model invocations anywhere in it — the condition is a shell command and the action is a file append, the same jq-only philosophy as `ccage handoff`.
- **A death is never silent.** Killed any other way — reboot, OOM, a stray `kill` — a watcher writes nothing, so "armed and died" reads exactly like "never armed"; found by live-firing the unconfigured path. `ccage-watch reap` now runs at session start, records a death in `RESUME.md` the same way a firing is recorded, and names any watcher still pending so one in flight is not mistaken for done. Prints nothing when none is armed.
- **Stated deviation from the design:** the outcome is appended at end of file rather than inserted under `### Next`. Inserting mid-file is read-modify-write, and a live session running `/checkpoint` writes `RESUME.md` through the Edit tool without a lock this tool could share, so an insert can be silently clobbered — precisely the failure the tool exists to prevent. `RESUME.md` is read in full at session start, so only the position differs.
- Prior art was checked and nothing native covers this: `CronCreate` is session-only (`durable` is a documented no-op), `Monitor` is session-scoped, the `SessionEnd` hook cannot block, and [anthropics/claude-code#28229](https://github.com/anthropics/claude-code/issues/28229) (native daemon mode) was closed `not_planned`.

### Added — `/skill-catalog`
- Searches every skill installed on the machine, **including ones absent from the current session's skill list**, and activates one on demand. Closes the failure where a session concludes "there is no skill for this" and reimplements something already installed but unlisted.

### Added — a Stop hook that refuses to end an unattended turn with work plainly available
- `share/hooks/stop_continuation_guard.sh`. An unattended run that stops early looks identical to one that finished, and the cost is a whole human gap of nothing happening. The guard checks for work that is demonstrably still available and refuses the stop, naming what it found. Its `UNARMED_PROMISE` trigger keys on the **fact** — a live background job at stop time — rather than on a promise-shaped phrase, so it cannot be talked out of firing by rewording.

### Changed — the RESUME budget hook now defends lists, not just size
- `resume_budget_check` blocks a write that **reduces** the item count of `### Next`, or the checkbox total of a plan document under `plans/`. Ticking is always allowed (`[ ]`→`[x]` leaves the total unchanged); a falling total means an item was deleted rather than finished. Multi-item plans losing items silently is the failure this closes — measured, and it recurred even after being written down. Plan docs carry no byte budget: a plan is meant to grow.
- New `CCAGE_TIER_BUDGET_BYTES` (default `26000`) budgets the whole always-loaded startup tier (`CLAUDE.md` + `main-session-doctrine.md` + `rules/*.md`) rather than any single file, machine-wide.

### Fixed — the plan-loading machinery silently dropped the governing plan
- The session-start extractor that surfaces plan documents from `RESUME.md`'s `### Plan` section dropped entries depending on listing order, so the *governing* doc could be the one omitted — the plan machinery failing in exactly the way it exists to prevent, and it had been doing so unnoticed.

### Fixed — Opus 5 was priced at the default tier
- `claude-opus-5*` was not in the pricing table and fell through to the default rate, so cost estimates (including the `-r`/`-c` resume prompt) were wrong for every Opus 5 session.

### Fixed — 28 macOS test failures from one typo-sized divergence
- The first CI run in three weeks turned the macOS bash leg red: **28 of 431**, from 24 commits that had only ever been verified on a Linux-only local loop. One root cause: tests built the on-disk project slug as `${path//\//-}` (slashes only) while the code under test uses `re.sub(r"[^A-Za-z0-9]", "-", …)` (every non-alphanumeric). Linux bats tmpdirs contain no other punctuation so the two agreed by luck; macOS ones (`/var/folders/df/…_g8s…`) differ by one character, and every fixture landed in a directory the code never reads. Consolidated into one `oracle_slug()` in `tests/helpers.bash` rather than a third copy — five local copies of one rule is how a rule drifts. Also replaced GNU-only `touch -d` with `os.utime`. Verified 431/431 on every leg, test count checked explicitly rather than trusting the pass/fail bit.

### Fixed — the pid-reuse tolerance was unpinned
- The ±2 s window in `share/hooks/resume_autoload.sh` is the whole pid-reuse guard, and no test constrained it: mutation-measured, widening it to 100000 s (~28 h, useless) left the suite green, because the only test on that path recorded a start time ~1.7 billion seconds out — so far adrift that a sane window and a useless one both reject it. Two boundary tests now pin it from both directions, each verified against its mutant. What it protects is a live watcher losing its `.ccage-session-done` / `.ccage-autock.conf` state underneath it, originally seen as "`--set` silently reverted".

## [0.14.2] — 2026-07-21

### Changed — the re-nudge line now escalates the wording, not just the percentage
- **The re-nudge (`hard − 5`) retyped the identical soft-nudge text as the original 40% nudge** — same "use your judgment, hold off if it's a bad moment" phrasing, just a bigger number. Nothing distinguished "you're being reminded" from "you're one step from a forced stop." It now types the same firm wording used at the real hard backstop — still without interrupting, that stays reserved for `cfg.hard` itself — so there are three distinct signal levels (soft → mandatory-but-not-yet-forced → forced) instead of two identical ones. The trigger point is unchanged: `cfg.renudge = cfg.hard - RENUDGE_MARGIN`, tracking whatever `--hard`/`CCAGE_AUTOCK_HARD`/a live `/checkpoint-threshold` override actually sets it to, never a hardcoded percentage.

### Changed — the context/occupancy escalation no longer has a wall-clock timeout fallback
- **The NUDGED-state re-nudge and hard escalation were occupancy-anchored but also had a `CCAGE_AUTOCK_NUDGE_TIMEOUT` (600s) time fallback layered on top**, so a session that hadn't reached the re-nudge/hard line yet could still get force-escalated — with the identical "the hard backstop" wording — purely because 10 minutes had passed since the last nudge. Observed live: a "Context is at 48%" hard-backstop message on a session whose configured hard threshold was 60%, because the re-nudge had already fired once and the timeout fallback fired next, reporting whatever occupancy happened to be current rather than a real threshold crossing. The context/occupancy machine (`bin/ccage-auto`, `Watcher` NUDGED state) is now occupancy-only: soft → re-nudge (`hard − 5`, once) → hard, with no timer anywhere in that path. If occupancy stalls, nothing forces anything — a stalled session isn't filling its window, so there's nothing to protect against. `CCAGE_AUTOCK_NUDGE_TIMEOUT` still applies, unchanged, to the unrelated weekly rate-limit-floor stand-down, which has no occupancy signal to substitute.

### Fixed — README documented the pre-0.9.0 auto-checkpoint defaults (35%/55%) three releases after they changed to 40%/60%
- The soft/hard defaults were bumped in the threshold-derivation rework but `README.md`'s prose, reference table, and `/checkpoint-threshold` example still said 35%/55% in four places. Corrected to match `bin/ccage-auto` (`DEFAULT_SOFT=40`, hard derives as `soft + 20`).

## [0.14.1] — 2026-07-20

### Fixed — `ccage-auto-yolo --soft 45` silently launched at the default threshold
- **Launch flags were only parsed up to the first token ccage-auto does not own.** A user alias prepends one by construction — `ccage-auto-yolo` is `ccage-auto --dangerously-skip-permissions` — so `--soft`, `--hard`, `--status`, `--poll`, `--window` and `--weekly-floor` after it were never seen: the session launched at the *default* soft threshold and the flags were handed to `claude`, which rejected them (`error: unknown option '--soft'`). Only the control subcommands (`--set`/`--pause`/`--resume`/`--reset`) had been fixed for this. Every flag ccage-auto owns is now recognised anywhere before a literal `--`; unrecognised tokens still reach `claude` in order, and `--` still ends ccage-auto's claim on the line, so `ccage-auto --status -- --soft 99` leaves thresholds alone.

### Changed — `/checkpoint --from-session` no longer re-merges a session that already checkpointed
- **Recovery is for a session that ended *without* a checkpoint; it had no way to tell.** It generated the brief and merged regardless, spending a paid turn to re-state settled work as if it were new. It now compares `RESUME.md`'s mtime against the recovered session's last activity (and corroborates against whether that session touched `RESUME.md` at all), reports that the state was already saved, and stops without editing. This is the common case under `ccage-auto`, where every `/clear` rotates to a new transcript — so the previous transcript is usually the pre-clear segment of a run that did checkpoint.

## [0.14.0] — 2026-07-20

### Fixed — `ccage handoff` needed a manual `CLAUDE_CONFIG_DIR=` prefix to find any session
- **`ccage handoff` run from a plain shell looked in `~/.claude`, the one config dir that holds no cage sessions.** The `claude()` wrapper exports `CLAUDE_CONFIG_DIR` with `local -x` precisely so it never leaks into the shell, and `bin/ccage` never sourced the wrapper — so the CLI had no idea how cages are keyed and defaulted to the master dir. Every invocation needed a manual `CLAUDE_CONFIG_DIR=…` prefix, which is only possible if you already know the answer. `bin/ccage` now sources `claude-isolation.sh` (installed alongside the CLI's other libs) plus a user's `claude-overrides.sh` companion — the latter matters because that file is where `_CCAGE_OVERRIDE_ACTIVE=1` is set, so skipping it would silently ignore a user's `_ccage_config_dir_override`.
- **Resolution order:** `--config-dir DIR` (new flag) → `$CLAUDE_CONFIG_DIR` (unchanged when set, so no regression) → `_ccage_config_dir_for`, which brings `CCAGE_ROOT`/`CCAGE_PREFIX`/`CCAGE_SLOT`/override support with it → a scan of every cage for an `.owning_path` naming this project. The last two require the cage to actually hold sessions for the project's slug, so a cage that exists but has never run there falls through to the scan that finds the sibling slot which has. Several cages can own one path — that is what `CCAGE_SLOT` is for, and three project paths do so on the author's machine — so the scan picks the most recent session and prints which cages matched and which it chose. Failure names the cages actually searched and points at `--config-dir`, instead of blaming `~/.claude`.

### Fixed — pricing tables had drifted 3× on Opus, and every model newer than 2026-05-16 fell through to it
- **Four hand-maintained parallel rate tables drifted independently.** By 2026-07-20 the Opus row read $15/$75 against an actual $5/$25, every model released after the table's `# updated:` stamp fell through to the Opus default (costing a Sonnet 5 session at 5× reality), and all cache-write was charged at the 5-minute 1.25× rate even though these sessions cache at the 1-hour 2× TTL. Combined, one session measured at ~$41 actual was reported as ~$114. Each file now keeps **one** input/output table and derives every cache rate from it, so the rates cannot drift within a file; model patterns are globs, so a suffixed id such as `claude-opus-4-8[1m]` matches its family instead of the default. The per-TTL split is read from `usage.cache_creation.{ephemeral_5m,ephemeral_1h}_input_tokens` and priced separately, with a fallback to the cheaper 5-minute rate for transcripts predating the split.
- **This also lowers the `claude -r` resume cost estimate by 2–4×**, so with `CCAGE_RESUME_PROMPT_MIN_USD` at its default the resume prompt fires less often. Intended, not a regression.

### Fixed — teammate and background-task notifications were counted as user prompts
- **A fan-out session's brief was mostly notifications.** A teammate's idle message and a background-task completion are injected as `type: "user"` records with plain-string content, no `isMeta` and no `toolUseResult` — structurally identical to something the human typed, so every filter passed them. On one real session **7 of 8** extracted "prompts" were notifications, inflating `Turns: N user` to match and taking 5650 of the brief's 9430 bytes. They are now split into their own bucket rather than dropped, and the test that matters is the opposite direction: the predicate is **anchored at the start of the record**, so a human who merely *quotes* `<teammate-message ` — pasting a transcript excerpt, or asking about this very code — keeps their prompt. An unanchored match deleted it outright, which is the wrong failure direction for a tool whose job is recovering the human's own words: over-counting is recoverable by reading, deletion is not. The predicate is a single jq `def` used at all three extraction sites, so the production collector and the unit-test helpers cannot drift apart.

### Added — `ccage handoff` reports delegated (subagent) work
- **Token totals and the cost estimate now include every subagent.** The brief read only the main transcript, so a fan-out session reported its orchestrator's spend and nothing else — measured on one session, 800 KB of main transcript against 7.4 MB across four subagents, and $8.19 reported against $44.66 actual. The header gains an "of which delegated" split and a delegated turn count. Each agent is priced at the model that actually served its turns rather than a session-wide rate, since agents run on different tiers.
- **New `## Delegated work` section** — one row per agent (name, type, model, turns, cost, files, how its last turn ended), read from `<session-id>/subagents/agent-*.jsonl` and the `.meta.json` sidecar. The terminal state comes from the agent's own last assistant record, so the weekly-limit case shows up here as `api error: …` instead of leaking into the user-prompt list. The wording is deliberately weak — `ok` means the last turn completed normally, not that the agent finished its task, because a transcript carries no explicit termination record. `## Files touched` gains a `By` column merging the main thread and every agent; a path touched by several sources collapses to a count so the column cannot run away. `--no-subagents` restores the previous main-transcript-only view.
- **Size is the binding constraint**, because the brief is the input to a paid turn. Every section is now bounded: the agent list is capped at the 12 costliest, the commands listing is flattened to one capped line per command, and — the section that actually blew the budget — **user prompts are capped by length and by a section byte budget, not only by count**. Measured across every real session on the author's machine, 2 of 25 briefs exceeded the 15 KB target and one reached **77 KB**, almost entirely pasted prompt text; that case now composes to 6.7 KB. The commands listing was separately *wrong*: a heredoc or multi-line python block arrived with its newlines intact, so each of its lines became its own bullet.
- **Pasted prompt text can no longer forge the brief's structure.** Prompts were interpolated verbatim, so a pasted prompt carrying its own `## ` headings produced 30 bogus sections interleaved with the real ones — and the model reading the brief cannot tell prompt text from section structure. Line-leading `#` is now escaped, and every cell in the delegated-work table is pipe-escaped so an API-error message containing `|` cannot split the row.
- **An unknown model is now labelled as a guess.** It is still priced at the current Opus tier, but the brief says so outright instead of printing "standard rates", which read as an assertion that ccage knew the price. A delegating session's total likewise no longer names a single model beside a figure that spans tiers.
- Measured: a real four-agent session composes to 8.7 KB in 0.4 s; a real recovery brief to 12.1 KB.

### Added — `/checkpoint --from-session`: recover a session that ended without a checkpoint
- **The case the continuity loop could not cover.** A session that crashed, hit a limit, or was simply closed left no `RESUME` update — but its transcript is retained in full on disk. `--from-session` runs `ccage handoff --stdout` against the previous session (the newest transcript is the live one, so it takes the next-newest unless given an id), reads the brief, and merges it into `RESUME.md` in place. The split of responsibility is what keeps recovery cheap: `ccage handoff` reads and compresses with zero API calls, the skill applies judgment, and only ~10 KB is ever read by the model.
- **The skill must report what did *not* recover.** A transcript records actions, not reasoning: files touched, commands run, prompts given, which agents ran and how they ended all reconstruct well, but decisions and rejected alternatives are gone unless a prompt happened to state them. Anything written into `### Decisions` from a recovered brief has to be marked inferred. Manual and opt-in by design — nothing runs at session start or end.

### Fixed — `ccage handoff` did not see workflow subagents at all
- **A Workflow-spawned agent lands one directory deeper than a plain subagent, and the glob was not recursive.** Plain subagents live at `<session>/subagents/agent-*.jsonl`; a workflow's live at `<session>/subagents/workflows/wf_<id>/agent-*.jsonl`. Every one of the latter was missing from the token totals, the cost estimate and the delegated table — the same under-reporting the delegated-work section was added to eliminate, still live in the layout the Workflow mechanism uses. **580 such transcripts existed on the author's machine.** The silent case is the damaging one: a session that delegated *only* via a workflow has no top-level agents, so the brief rendered no delegated section and read as though nothing had been delegated. Measured across the six affected real sessions, cost corrections ran from +$5.78 to **+$77.16** (one session reporting $73.45 against an actual $150.61); the two zero-top-level sessions reported $70.90 and $97.59 with no delegated section at all.
- **Workflow agents collapse to one row per workflow, not one per agent.** A workflow fans out by construction — 166 agents in one real session — and a row each would have added ~15 KB to a single brief, against a 15 KB whole-brief target. Grouping keeps the growth to 146–530 bytes per brief while absorbing up to 166 agents, with the file count reported as the distinct path set across the workflow. The layout question was then closed exhaustively rather than by example: enumerating every path shape under every cage's `subagents/` confirms exactly two transcript layouts across all 3,184 agent transcripts, and both are now read.

### Fixed — pasted and transcript text could still forge the brief's own sections
- **Prompts were neutralized; the section immediately after them was not.** `## Last assistant turn` was word-capped but interpolated verbatim, and assistant turns routinely sign off with their own `## ` headings — **13 of 120 real sessions** produced a brief whose last-turn section contained one, structurally indistinguishable from `## Files touched`. The escape is now a single definition applied at both sites rather than two copies that can drift, taking that figure to 0 of 120.
- **The `## Files touched` table is assembled in `awk`**, so the pipe-escape guarding the delegated-work table was unreachable from it. A path containing `|` — legal on Linux and macOS — produced a row with 7 cells against a 5-cell header. Both tables now share one escape definition.
- **The prompts heading counted what was offered, not what rendered.** It was emitted before the section byte budget ran, so 50 prompts at the default `--max-prompts 20` rendered 14 under a heading promising 20. It is now emitted after the pass.

### Fixed — `ccage-auto --set` was a silent no-op, and a new session could wipe a live one's thresholds
- **Three parsing failures.** Control subcommands were recognised only at `argv[0]`, so `ccage-auto-yolo` — which expands to `ccage-auto --dangerously-skip-permissions --set soft=40` — never matched, and the "first unrecognised token means the rest belongs to `claude`" rule forwarded `--set soft=40` to `claude`. They are now recognised anywhere in argv, `--set soft=N hard=M` is accepted at launch as equivalent to `--soft N --hard M`, and anything `--set`/`--soft`/`--hard` shaped warns rather than being silently forwarded.
- **A fourth failure had nothing to do with parsing, and was the one users actually hit.** `resume_autoload.sh` scoped its stale-state clear to the **project directory**, not to a session — so any new session starting in that directory deleted the control file a *different, still-running* session's watcher depended on. Reproduced from the logs: `--set soft=45` took effect, an unrelated session was born in the same directory 104 seconds later, and `.ccage-autock.conf` was gone 4 seconds after that, with the next nudge firing against the launch 35%. `ccage-auto` now records its pid and start time and the hook clears only when no other live watcher owns the directory.
- **Each watcher records itself in its own file, because two watchers in one directory reopened the same bug.** The first cut wrote a single `.ccage-autock.pid`: last-writer-wins on start, and removed unconditionally on exit. Two sequences were reproduced, both ending with a live watcher's state deleted and the user-visible symptom identical to the original complaint (a `--set` threshold silently reverting) — a second watcher starting in the directory and then exiting *normally* deleted the first's ownership, and a second watcher killed with `SIGKILL` left a record naming a dead pid, which is all the hook could see. Concurrent watchers in one directory are not hypothetical; two were found in this repo's own directory. Records are now `.ccage-autock.pid.<pid>`, one per watcher, and the hook blocks the clear while **any** recorded pid is live: no watcher ever writes or removes a sibling's file, so both failures are structurally impossible rather than narrowed. Records are written to a temp file and renamed (a hook reading mid-write no longer sees a truncated record and concludes there is no watcher), dead records are swept on the next watcher's start, and the legacy unsuffixed name is still read so a watcher started before the upgrade keeps its protection.
- **That liveness check reads one recorded pid via `kill -0` rather than scanning processes.** The first implementation used `pgrep -f` plus a per-match `lsof` and cost 1420 ms against a 34 ms baseline, and matched any process merely *mentioning* `ccage-auto` in its argv — including a shell grepping for it. Worst case is now 23 ms, and the false-positive class is gone by construction rather than patched around. A recorded start time guards against pid reuse; a missing or unreadable pidfile falls back to the previous unconditional clear.

### Fixed — a session that checkpointed could be left parked, never cleared
- **The watcher discarded a checkpoint it had already been given.** In the nudged state the occupancy-below-soft cancellation was evaluated *before* the confirmation check, so anything that put occupancy under the live soft threshold — most easily a `--set soft=N` raise mid-cycle — cancelled the cycle and returned to NORMAL even though the model had already checkpointed. Observed on 0.13.1: nudge at 35.1%, the model wrote its checkpoint and printed the sentinel, `--set soft=45` landed against a 38.2% reading, and the cycle was cancelled 0 seconds later. Nothing further was ever coming — the nudge tells the model to print the sentinel and stop — so the session sat idle indefinitely with its checkpoint written and no `/clear`, which reads as a hung session. The confirmation is now checked first: it requires the sentinel in text logged *since* the nudge, so it cannot fire on a stale arm or a manual `/clear`, and the cancellation still owns every unconfirmed case.

### Changed — auto-checkpoint thresholds re-anchored
- **Soft nudge now defaults to 40%, the hard backstop derives as `min(soft + 20, 100)`, and the re-nudge sits at `hard − 5`.** No new nudge stage — the same three messages that already existed, with their trigger points moved. The re-nudge was purely time-based and is now occupancy-anchored with the timer kept as a fallback, so a session that stalls below the soft threshold is still reminded. An explicit `--hard` always wins; the derived value warns when it reaches 100, since a backstop at a full window is too late to be useful. `clamp_thresholds` is the single choke point shared by launch flags, `--set`, and the watcher's live re-read.

### Fixed — `ps -o etimes=` is a Linux-only extension and failed silently on macOS
- **Elapsed process time is now read with `ps -o etime=` and parsed from `[[DD-]hh:]mm:ss`.** `etimes` (plural, seconds) is a procps extension absent from BSD/Darwin `ps`, and the failure was silent in both directions: the shell path skipped its guard entirely, so the watcher-liveness check would simply never fire on a Mac, and the Python path recorded no start token, degrading the pid-reuse guard to nothing. Caught before release only because a colleague running this repo on a Mac made cross-platform an acceptance criterion.

### Changed — CI now tests what it claimed to test
- **`bin/ccage` was never shellchecked.** It is now, alongside the `share/` and root scripts it was omitted from — this release changed it twice.
- **The macOS leg ran whatever `bash` PATH offered.** `shell: bash` resolves via PATH and may find a newer Homebrew bash, so a green macOS leg was not evidence of the stock bash 3.2 compatibility ccage targets. The suite now runs with `/bin/bash` first on PATH there — bats is `#!/usr/bin/env bash` and bats-core supports 3.2 and above, so harness and code under test both run on the platform's own bash. The version is printed rather than assumed.

## [0.13.1] — 2026-07-16

### Fixed — RESUME's plan-doc directive now keys on the `### Plan` section only
- **The resume autoloader's read-and-dispatch directive (shipped in 0.13.0) matched plan docs by filename across the *whole* RESUME, so it named the wrong docs — or fired on sessions that were never plan-governed.** `resume_autoload.sh` scanned every line for `PLAN*.md` / `IMPLEMENTATION_PLAN*.md` / `plans/…` / `MASTER.md` / `*-plan.md` shapes, which swept in tangential, stale, and cross-repo `PLAN.md` mentions still sitting in Session-block history. Observed live: a resume listed **four** plan docs — two of them from *other* repositories — and **missed** the single doc the session's own `### Plan` section named (`WEEKLY-LIMIT-GUARD.md`), because that filename didn't match the plan-name pattern. On a session with no plan in play at all, one historical `PLAN.md` mention was enough to fire the dispatcher directive spuriously. Detection is now scoped to the `### Plan` block — the one place `/checkpoint` records the governing doc's exact path — and is filename-agnostic there: any `.md` under `### Plan` that exists on disk is named; a RESUME with no `### Plan` section, or whose refs are all missing, emits nothing. The two halves of the feature now connect (the checkpoint skill writes the path into `### Plan`; the autoloader reads exactly that section instead of guessing by filename). Regression tests rewritten to the scoped contract, plus three over-fire guards: a plan-doc mention outside `### Plan`, a stray existing `PLAN.md` elsewhere, and the bootstrap placeholder all stay silent.

## [0.13.0] — 2026-07-16

### Added — weekly-limit floor for `ccage-auto` (`CCAGE_AUTOCK_WEEKLY_FLOOR`)
- **`ccage-auto` can now stand an unattended run down before it burns the account's seven-day usage limit, not just its context window.** The existing context watcher only ever managed occupancy; it was blind to the weekly cap, so a long autonomous run could exhaust the account's week with nobody watching. Armed with `--weekly-floor N` / `CCAGE_AUTOCK_WEEKLY_FLOOR=N` (`N` = weekly capacity **remaining**, in percent), a new stage in the same checkpoint-watcher poll loop warns at `floor + 5`% remaining, then at the floor itself forces a checkpoint via the existing hard-backstop machinery, appends a stand-down note to `RESUME.md`, and stops driving the session — no `/clear`, no resume; the run is left safe to close until the weekly window resets. Opt-in, off by default, same posture as `CCAGE_SESSION_DOCS` / `CCAGE_SEED_LOCAL_HOOKS`.
- **The sensor is the rate-limit state Claude Code already passes to every statusline render** — the only place local code can read the server-side seven-day percentage without credential handling (`ccusage` was considered and rejected: it estimates local token spend from transcripts, not the server-side figure). `share/hooks/ccage-statusline-tee.sh` wraps a cage's statusline command, tees `{five_hour, seven_day, ts}` atomically into `$CLAUDE_CONFIG_DIR/rate-limits-state.json` on every render, then execs the real statusline — fail-open at every step, so a missing `jq` or a malformed payload never breaks the status bar. `_ccage_seed_statusline_tee` (`share/claude-isolation.sh`) wraps/unwraps a cage's `statusLine.command` on every launch, keyed off the same env var, following ccage's UI-only seeding discipline.
- **A stale sensor (older than 30 minutes) or a missing one is treated as unknown, never as "safe" or "at the floor"** — no stand-down fires off a dead sensor, and none already armed is silently cancelled by one either. Remaining capacity climbing back above `floor + 5`% — a weekly-window reset, or a lowered floor — cancels any in-progress stage, including an unconfirmed floored stand-down.
- **`ccage-auto --status` and `ccage doctor` both report the feature's posture.** The former prints a `weekly floor :` line with a live sensor readout; the latter reports `disabled` or `armed at <N>% remaining — sensor state in <X> of <Y> scanned cage(s)` across every scanned cage. `ccage doctor --unseed` and `uninstall.sh` unwrap every cage's wrapped statusline before the tee script is deleted, so no cage is left pointing at a missing hook. `install.sh` deploys the tee to the fixed hooks path alongside the existing ask-guard hook.

Full design: `docs/WEEKLY-LIMIT-GUARD.md`.

## [0.12.0] — 2026-07-16

### Added — seed the user's own local hooks into every cage (opt-in: `CCAGE_SEED_LOCAL_HOOKS`)
- **`_ccage_seed_local_hooks` merges the hook registrations from the user's real `~/.claude/settings.json` into each cage's `settings.json`, so a policy they maintain globally actually applies inside every project.** A hook script under `~/.claude/hooks` is inert until some `settings.json` registers it, and every cage has its own — so ccage seeded only its session-docs hooks and a user's policy hooks reached a cage only if someone hand-edited it. Measured on the author's machine (2026-07-15): their per-turn orchestration gate was live in **34 of 71 cages**, 8 cages used within the last month had it nowhere, and **every new cage was born without it** — while the policy file itself claimed it fired in "every single project". The claim was false and nothing could have noticed. Runs every launch, so it self-heals and backfills existing cages. Ownership line held: ccage owns cage **wiring**, the policy **content** is the user's — this copies registrations and hardcodes no hook names, and skips ccage's own session-docs hooks (which have their own opt-outs). Docs: `docs/SEED-LOCAL-HOOKS.md`.
- **Seeding is judged per HOOK, not per matcher entry.** A matcher group carrying N hooks is split into N single-hook entries on the way in. The first implementation identified each entry by its *first* hook (`script_base(cmds[0])`), which made every hook after the first invisible: never named, never checked, never seeded — and, had the group ever been copied, it would have duplicated hook #1. Caught 2026-07-15 by a live dry-run: a new `commit_provenance_guard.sh` registered as a *second* hook on the existing `PreToolUse: Bash` group (beside `xpu-guard.sh`) reached **zero of 71 cages** while the companion backfill script reported **"already complete: 37"** — truthful about `xpu-guard`, silent about the new guard. Same species as this seeder's earlier tilde-form bug, and the same species as the defect the seeder exists to fix, one level up: **a control that is real in the file and absent in effect, reporting success.** Per-hook judgement also lets a group that mixes a ccage-owned hook with a user hook seed the user's half instead of being skipped wholesale. Three regression tests, each proven to fail before the fix.
- **`ccage doctor` gained a report-only line for this feature.** States whether `CCAGE_SEED_LOCAL_HOOKS` is enabled and, when it is, how many of the user's policy-hook registrations are present vs. missing across scanned cages — a read-only twin (`_ccage_doctor_local_hooks_status`) of the seeder's hook-derivation logic that never writes anything, cross-referenced with "KEEP IN SYNC" comments in both directions.

### Fixed — `ccage handoff`'s clipboard auto-copy could hang forever on an unanswering Wayland socket
- **File-mode `ccage handoff` (and `/handoff`) could hang indefinitely instead of writing the brief and returning.** `_ccage_handoff_copy_to_clipboard` tries `pbcopy` → `wl-copy` → `xclip` → `xsel`, piping the brief into whichever is found first. When `WAYLAND_DISPLAY` is set but the socket never answers (sandboxed shells, an SSH session carrying a stale env var), `wl-copy` blocks in the FOREGROUND before it daemonizes — no fd trick helps, since the hang happens before the process backgrounds itself. Observed live: one run wedged 23 minutes before being killed. Each copier invocation is now wrapped in `timeout 5` when GNU `timeout` is on PATH; absent (stock macOS) the bare call is unchanged, since `pbcopy` doesn't share this failure mode. Verified against a real unix-socket listener that accepts the connection and never responds: the old bare call hangs past an 8-second bound, the fixed call returns in ~5s.
- **Tests now stub `pbcopy`** so no test run can ever reach a real clipboard tool — it's first in the fallback chain, so a fast, always-succeeding stub on PATH ahead of everything else wins regardless of what's actually installed on the machine running the suite. The pre-existing fd-3-close trick is kept as belt-and-braces (it only ever covered the *daemonizing* wl-copy hang, not the foreground one that actually bit). New regression test asserts file-mode `generate` completes in well under 10 seconds with the stub present.

### Added — RESUME's plan-doc pointers are re-asserted with a read-and-dispatch directive
- **`resume_autoload.sh` now names every plan doc the injected RESUME references and exists on disk** (`plans/`/`plan/` contents incl. `MASTER.md` strands, `PLAN*.md`, `IMPLEMENTATION_PLAN*.md`, `*-plan.md`; capped at 5), followed by a directive: READ each doc before executing any task it governs, and treat an execution-level plan as DISPATCHER work (dependency waves), never a list to walk sequentially. Measured failure this closes (user-reported, recurring): a resumed session acts on RESUME's summary bullets, never opens the plan they point to — tasks silently drop — then executes sequentially, because a bullet list carries no dependency structure. RESUME is deliberately lean (budget-nagged), which makes its pointers load-bearing; a pointer to a missing file earns silence, not a directive. Five regression tests.

### Changed — softened the autonomous `AskUserQuestion` guard's deny message
- **The guard no longer asserts "the user is away."** `share/hooks/autonomous_ask_guard.sh` arms off `CCAGE_AUTONOMOUS=1` for the life of the `ccage-auto` process, with no way to detect if the user has since returned — so the old wording could be shown while they were actively typing. The message now says the run is autonomous and the tool must not block it, but tells the model to ask in prose instead of blocking if the user appears to be present (recent genuine user turns), keeping the reversible-default / `RESUME.md`-logging / batch-questions guidance for the truly unattended case. No logic changes — no presence detection was added; the guard's whole value is staying trivially correct. Documented in `docs/FEATURES.md`, including the arms-for-the-whole-session limitation this addresses.

### Added — `install.sh` backs up an existing target before overwriting it
- **`install_file()` now writes a `<target>.pre-update-<YYYYmmdd-HHMMSS>` backup before overwriting a file that already exists and differs from what's being installed.** `claude-isolation.sh` is sourced by every interactive shell, so a bad overwrite (a syntax error, an unwanted downgrade) previously broke every new shell with no way back. Skipped when the target doesn't exist yet (fresh install) or is byte-identical to the incoming file, so re-running install repeatedly doesn't litter backups.

## [0.11.3] — 2026-07-13

### Fixed — circuit breaker could falsely "verify" a stop/vouch it never got
- **A stop or vouch could be marked verified even when the model never sent one.** `scan_parent_transcript` matched the `CCB-VOUCH`/`CCB-STOPPED` compliance regexes against every transcript line regardless of who authored it. But the CB's own nudge/stop directive, injected over the pty, lands in the same transcript as an ordinary `"type": "user"` turn — indistinguishable from real input at that layer — and necessarily spells out the exact marker grammar as the example the model is meant to copy. So the very next poll after an injection, the CB's own instruction text alone satisfied its own verification regex, regardless of whether the model ever replied. Caught live: a real orchestrator explicitly refused to fabricate a `CCB-STOPPED` reply for a teammate it had confirmed (via `TaskList`) had already finished — yet the ledger still recorded `stop_verified` twelve seconds later, traced to the CB's own injected line, not the model's refusal text. Fixed by scoping `CCB-VOUCH`/`CCB-STOPPED` matching to genuine `"type": "assistant"` lines only. Regression test proves a `"type": "user"` line carrying the exact grammar (the injected-instruction shape) is correctly ignored.

## [0.11.2] — 2026-07-13

### Fixed — circuit breaker never actually tracked a real teammate
- **The stuck-subagent circuit breaker discovered zero teammates in every real Claude Code session, on every tier, since v0.11.0 shipped.** `list_subagent_transcripts` globbed `session_dir/subagents/`, but a real session nests subagent transcripts one level deeper, under a directory named for the session's own transcript-file stem (`session_dir/<session_id>/subagents/`). Every unit test's fixture placed transcripts at the flat (wrong) path, so this went uncaught until an attended live-fire run against a real session surfaced it: `.ccb-state.json` stayed `{"agents": {}}` after nine real minutes with a genuinely idle, correctly-formed teammate transcript sitting one directory below where the code looked. Fixed by threading `session_id` into the lookup. Regression test builds the real nested layout plus a same-named decoy at the old flat path to prove it isn't picked up by mistake; the two `test_autock.bats` live-fire fixtures (which drive a real `ccage-auto` process) are corrected to the same real layout. Same root-cause shape as the v0.11.1 installed-lib bug: a test fixture modeled a plausible-but-wrong directory layout. Still ships deployed at `observe` — this does not change the default rollout tier, only fixes discovery being silently broken underneath it.

## [0.11.1] — 2026-07-13

### Fixed — circuit-breaker lib resolution in the installed layout
- **The circuit breaker now actually loads when installed.** `bin/ccage-auto`'s `_load_ccb` and `bin/ccb-report` located the lib by matching any directory named `lib/`, so in an installed tree `<prefix>/lib` (e.g. `~/.local/lib`, Python's user site-packages parent) shadowed the intended `<prefix>/share/ccage/lib`: `_load_ccb` silently fell back to a no-op (breaker disabled) and `ccb-report` raised `ModuleNotFoundError`. Both now key on the actual module file (`lib/subagent_watch.py`), so a bare `lib/` decoy is skipped. Added a regression test that builds a fake installed tree with a decoy `lib/` and confirms `ccb-report` resolves the real lib and runs — the existing tests missed this because they exercise the repo layout, where no such decoy exists.

## [0.11.0] — 2026-07-13

### Added — circuit breaker: a stuck-subagent watchdog for `ccage-auto`
- **`ccage-auto` now runs a second daemon thread that watches Agent-Teams subagent transcripts and escalates on a stuck teammate through a tier ladder — `observe → nudge → stop → kill`.** It ships **deployed at `observe`** (alert-only): the watcher appends a bounded alert to `RESUME.md`, logs it, and optionally fires `CCB_NOTIFY_CMD`, but never touches the session. The acting tiers are opt-in via `CCB_MAX_TIER` and only ever act on a teams session whose completion signal is readable. All decision logic lives in the unit-tested `lib/subagent_watch.py` (`evaluate` / `run_tick`); `bin/ccage-auto` owns only the two side effects — a pty nudge injection and a `SIGTERM` session kill — and degrades to a no-op if the lib was not deployed, so the core auto-checkpoint loop is never affected.
- **A telemetry ledger + `ccb-report`.** Every alert/nudge/stop/kill and every healthy-agent completion is appended to a durable JSONL ledger (`$CCB_LEDGER`, default `~/.local/share/ccage/ccb/events.jsonl`); the new `ccb-report` CLI aggregates it into true/false-positive counts and healthy-agent peak distributions, so the thresholds (`CCB_T_SOFT_MIN`, `CCB_T_STALE_MIN`, `CCB_T_HARD_MIN`, `CCB_GRACE_MIN`, …) can be tuned against real runs. `install.sh` deploys `lib/` to `share/ccage/lib` and `ccb-report` to `<prefix>/bin`.
- **Fail-safe by construction.** `CCBConfig` defaults to `observe` and `from_env` normalizes + falls back to `observe` on any absent/garbage/mis-cased `CCB_MAX_TIER`, so an operator typo during opt-up can never silently land on a more permissive acting tier. `run_tick` advances an agent past a tier only once the pty injection actually lands (an undelivered nudge/stop reverts and re-fires next tick, so the grace clock starts on delivery). `teammate_id` is allowlisted at the `agent_meta` trust boundary before it reaches `RESUME.md` (auto-injected into the next session) or the pty. Unreadable/missing transcripts, a down tokenol, a broken notify command, and a corrupt state file are all handled conservatively — the breaker never takes down the session it guards.

### Tests
- New `tests/test_subagent_watch.py` (65 cases) covers the state machine, the tier ladder, delivery gating, config fail-safety, id sanitization, the telemetry ledger, and `ccb-report`. `tests/test_autock.bats` gains pty live-fire cases: a real `ccage-auto` process injects a real Tier-A nudge over the pty, and observe tier alerts without ever injecting.

## [0.10.0] — 2026-07-11

### Added — autonomous runs block `AskUserQuestion` mid-run
- **A watched `ccage-auto` launch now hard-blocks the model's `AskUserQuestion` tool**, closing the "asked me a blocking question with options while I was away, stalling the whole run" hole. `bin/ccage-auto` exports a `CCAGE_AUTONOMOUS=1` marker into the launched session and registers a new PreToolUse hook (`share/hooks/autonomous_ask_guard.sh`) via a per-run generated settings file passed as `claude --settings <file>` — verified end-to-end that `--settings`-registered hooks fire and that PreToolUse exit 2 blocks the call with stderr fed back to the model. The guard's feedback tells the model what to do instead: check the ratified plan doc, else take the reversible default and log it in `RESUME.md` `### Decisions`, and batch genuinely user-only questions for the end of the run; only irreversible/destructive/outward-facing actions justify halting.
- **Nothing is seeded into any cage's `settings.json`** — the registration lives and dies with the run (the generated file sits in the cage's session dir and is overwritten per launch), and the hook is armed by the env marker, so a stale settings file is inert. The disabled pass-through (`--no-autock`) sets none of this and still behaves exactly like launching `claude`. Opt out per run with `CCAGE_AUTOCK_NO_ASK_GUARD=1`; a missing hook script degrades to a warning, never a failed launch. `install.sh` deploys the hook to the fixed hooks path (`~/.claude/hooks`) so the installed `ccage-auto` can resolve it (checkout-relative wins when running from a repo, keeping tests hermetic); `uninstall.sh` removes it.

### Tests
- `tests/test_autock.bats` grows from 37 to 42: guard blocks with batching guidance under `CCAGE_AUTONOMOUS=1` / stays inert and silent without it; a unit test of `write_guard_settings` (matcher, quoted real hook path, file placed in the session dir); and two pty e2e tests asserting the launched child actually inherits the marker and the settings file is registered — and that `CCAGE_AUTOCK_NO_ASK_GUARD=1` skips registration while still marking the run.

## [0.9.1] — 2026-07-09

### Fixed — `ccage-auto` watcher: two occupancy-tracking races
- **A previous session's leftover transcript could no longer be mistaken for the current one at startup.** `active_jsonl` (`bin/ccage-auto`) picks the newest `*.jsonl` in the session dir by mtime; right after launch, before the new session has written its own transcript, an old file from a prior run was still "newest" and could hand the watcher a bogus opening occupancy reading. `active_jsonl` now takes a `since` cutoff — the watcher passes its own start time — so only a transcript modified at or after that moment ever qualifies. The `--status` call site (no session in progress, nothing to filter against) keeps the old unfiltered behavior via the default `since=None`.
- **The NUDGED state now stands down cleanly if occupancy drops below soft mid-cycle**, instead of only ever re-nudging, hard-escalating, or waiting on confirmation. This covers a manual `/clear` while a nudge is pending, and the live `/checkpoint-threshold` override raising `soft` above the current reading — both leave the watcher nudged against a threshold the current occupancy no longer meets. It now checks that case first and cancels back to NORMAL, logging why, so a stale nudge can never trigger a re-nudge or hard interrupt off a reading that's no longer accurate.

### Tests
- `tests/test_autock.bats` grows by 2: a unit test pinning `active_jsonl`'s `since` filter (stale file excluded, fresh file picked, unfiltered call unchanged), and a pty-driven test that simulates a manual `/clear` mid-nudge and asserts the watcher cancels rather than re-nudging or hard-escalating.

## [0.9.0] — 2026-07-09

### Changed — `ccage-auto` autonomous come-up is faster
- **Skips the Claude-in-Chrome handshake by default.** The watched launch path (`bin/ccage-auto`) now adds `--no-chrome` unless `CCAGE_AUTOCK_CHROME=1` opts back in — an autonomous session never drives a browser, and the connect attempt cost startup time for nothing. The disabled pass-through (`--no-autock`) is untouched: it still behaves exactly like launching `claude`.
- **The kickoff no longer blind-sleeps.** `CCAGE_AUTOCK_INIT_PROMPT` used to wait a flat `CCAGE_AUTOCK_INIT_DELAY` (default 6s) before typing the task in — too short on a slow start, wasted time on a fast one. The watcher now scans the pty output for the TUI's ready-marker (`❯`, overridable via `CCAGE_AUTOCK_READY_MARKER`) and fires the moment it's seen (measured 5-7s after launch), falling back to `CCAGE_AUTOCK_INIT_DELAY` — now a ceiling, default raised to 20s — only if the marker never appears. The bypass-permissions auto-accept screen also renders `❯` as its selection caret, so a readiness reading taken from that screen is invalidated and re-earned from the real TUI frame after acceptance.

### Added — RESUME byte budget
- **A byte budget (`CCAGE_RESUME_BUDGET_BYTES`, default 14000) now sits alongside the existing line (250) and `## Session`-block (3) budgets**, in both the `SessionStart` auto-read hook (`share/hooks/resume_autoload.sh`) and the `PostToolUse` budget guard (`share/hooks/resume_budget_check.sh`) — a dense RESUME (long lines, little whitespace) can bloat well under the line cap and previously went unflagged. The guard's reminder now reports current bytes/blocks against both budgets in one fixed message.
- **The `/checkpoint` skill documents density-pruning rules** for when the byte budget (not just block count) trips: roll a shipped `### Threads` bullet to CHANGELOG as dated prose, collapse a `### Decisions` bullet already captured in a memory note to its `[[memory-slug]]` pointer, and never prune the only record of something still open. Applied identically to `--merge-slots`' trunk-budget enforcement.

## [0.8.1] — 2026-07-09

### Fixed — `ccage-auto --status` / `/checkpoint-threshold` latency
- **`--status` dropped from ~2.3s to ~0.7s.** `resolve_config_dir` was always spawning a full interactive shell (`$SHELL -ic`, sourcing the entire `.bashrc` incl. conda init) to locate the cage config dir. It now takes a fast path first: when `CLAUDE_CONFIG_DIR` is already exported (which it always is for a nested call from inside a caged session — the common case for the `/checkpoint-threshold` skill), that value is authoritative and is used directly, skipping the shell spawn. The interactive/library/replica fallbacks are unchanged and still apply when it's unset (e.g. the watcher resolving the dir at its own startup, before it launches claude). `tests/test_autock.bats` now unsets `CLAUDE_CONFIG_DIR` in setup so the `CCAGE_ROOT`-derived assertions still hold when the suite runs inside a real cage.
- **`/checkpoint-threshold` no longer double-calls.** The skill relied on a second `ccage-auto --status` to confirm every mutation; it now reports from the `--set`/`--pause` echo (already printed, ~0.3s) and only runs `--status` for a bare `status` query.

## [0.8.0] — 2026-07-09

### Added — `/checkpoint-threshold`: retune `ccage-auto` live, mid-session
- **The soft/hard auto-checkpoint thresholds and a pause switch can now be changed while a session is running — no restart, no lost context.** A new `/checkpoint-threshold` skill (`share/skills/checkpoint-threshold/SKILL.md`) writes a small git-excluded control file (`.ccage-autock.conf`) in the project dir; the `ccage-auto` watcher re-reads it every poll (mtime-gated) and applies `soft`/`hard`/`paused` over the launch baseline, reverting cleanly when a key is dropped or the file removed. Usage: `/checkpoint-threshold 50` (soft), `/checkpoint-threshold 50 65` (both), `pause` / `resume`, `status`, `reset`. The skill shells out to the CLI so all validation lives in one place: `ccage-auto --set soft=50 [hard=65]`, `--pause`, `--resume`, `--reset` (each mutates the control file for `cwd` and exits without launching). `--status` now shows the launch thresholds, any control-file overrides, and the effective values.
- **The override is per-run and per-directory.** It **survives `ccage-auto`'s own `/clear` cycles** (so a raised threshold sticks across checkpoint→clear→resume) but is cleared by the `SessionStart` hook on a genuinely new session (`startup`/`resume`), exactly like the `.ccage-session-done` marker — so it never silently carries into the next run. Validation reuses the launch-path clamp (`clamp_thresholds`): out-of-range values fall back to defaults and `soft ≥ hard` raises `hard`.

### Changed — auto-checkpoint nudges are advisory, and the hard backstop has its own wording
- **The soft nudge no longer orders the model to checkpoint immediately** (`bin/ccage-auto`). It now asks the model to use its judgment and **hold off if checkpointing now would lose in-flight work** — a running subagent, a mid-edit — since the model, not the watcher, knows whether the moment is safe. The **hard threshold** keeps its own, firmer message (distinct from the soft text, overridable via `CCAGE_AUTOCK_HARD_NUDGE`): auto-compact is near and would lose more than a checkpoint, so wrap up at the next safe point (wait for a running subagent, then checkpoint) — it remains the real deadline and still Escape-interrupts as a backstop. Net effect: fewer checkpoints at bad moments, with the same guarantee that the window can't silently fill.

### Tests + wiring
- `tests/test_autock.bats` grows from 22 to 30 cases: `--set`/`--pause`/`--resume`/`--reset` control-file writes, clamp-on-`--set`, git-exclusion, `--status` override display, a module-level unit test of `read_control_file`/`write_control_file`/`_refresh_control` (apply-over-baseline + revert-on-removal), and an end-to-end pty test that a `paused=1` control file suppresses nudges. Installed by `install.sh` (Phase 9, skip with `--no-checkpoint-threshold`) and removed by `uninstall.sh`, mirroring `/keepwarm`.

## [0.7.1] — 2026-07-07

### Fixed — env vars no longer leak out of the `claude()` wrapper
- **`CLAUDE_CONFIG_DIR` (and the `CLAUDE_CODE_ATTRIBUTION_HEADER` / `DISABLE_AUTOUPDATER` defaults) are now scoped to the invocation** (`share/claude-isolation.sh`). They were `export`ed into the interactive shell, so after `claude` returned they persisted — a stale `CLAUDE_CONFIG_DIR` from one project would bleed into an unrelated tool run after a later `cd`. They now use `local -x`: still dynamically visible to the wrapper's helper functions and exported to the caged `claude` process, but unset when the wrapper returns, and a pre-existing `CLAUDE_CONFIG_DIR` is restored rather than overwritten. Every invocation re-resolves the dir, so nothing relied on it persisting. Identical behavior under bash 3.2 and zsh. Tests: `tests/test_env_defaults.bats` rewritten to assert the child process receives the vars while the calling shell does not retain them.

### Changed — `/checkpoint` skill description trimmed
- Cut the `checkpoint` skill's frontmatter description from ~170 to ~110 words and removed the `"hand off"` trigger phrase, which collided with the `session-handoff` skill (distinct tools: checkpoint writes `RESUME.md`, session-handoff produces a chat-only brief).

## [0.7.0] — 2026-07-07

### Added — `ccage doctor --unseed`
- **A clean removal of ccage's session-docs hook entries from every cage** (`share/ccage-doctor.sh` + `bin/ccage` dispatch). `ccage doctor --unseed` sweeps every `.owning_path`-carrying cage and strips only ccage's two hook entries (`resume_autoload.sh` SessionStart, `resume_budget_check.sh` PostToolUse) from each cage's `settings.json`, leaving every other hook, key, and user edit untouched — the inverse of the backfill sweep. `--dry-run` previews. Wired into `uninstall.sh` so a full uninstall no longer leaves dead hook entries pointing at removed scripts. Pure shell + `python3`.

### Fixed — project-slug rule matches Claude Code everywhere
- **Claude Code derives a project's on-disk slug by converting _every_ non-alphanumeric character to `-`, not just `/`.** Handoff, resume-prompt locating, and `ccage-auto` were computing the slug by replacing only path separators, so any project path containing `_` or `.` resolved to the wrong `~/.claude/projects/<slug>` directory and silently failed to find its transcript/RESUME. The rule is now `printf '%s' "$p" | LC_ALL=C tr -c 'A-Za-z0-9' '-'` everywhere (`share/ccage-handoff.sh`, `share/claude-isolation.sh`, `share/hooks/resume_autoload.sh`, `bin/ccage-auto` uses the Python equivalent `re.sub(r"[^A-Za-z0-9]", "-", p)`). `tr -c` is used deliberately over a `${var//[^…]/}` bracket class, which macOS bash 3.2 mishandles. Tests pin the rule against an independent Python oracle.

### Fixed — hooks and resume path robustness
- **zsh resume-prompt locate bug** — the transcript-locating loop dereferenced `${matches[0]}` (empty in zsh's 1-based arrays), so resume-prompt injection silently produced nothing under zsh; fixed to the portable index.
- **`resume_autoload.sh` no longer hard-depends on `timeout` or `jq`** — stock macOS ships neither. The stdin read falls back to a plain `cat` when `timeout` is absent, and the hook payload's `source` is extracted with `sed` instead of `jq`, so a silently-empty parse can no longer disable the marker-clear and compaction nudge.
- **Completion marker cleared on `resume` too** — the SessionStart hook now clears `.ccage-session-done` on both `source=startup` and `source=resume`. A `claude -r` means the session is working again, closing the stale-marker-after-resume hole where a resumed session would keep a stale done-marker and stand keepwarm/ccage-auto down early.
- **RESUME injection bounded at 2× the budget** — a runaway `RESUME.md` now degrades (truncates with a NOTE) instead of flooding every session start; the budget NOTE still fires long before the cut is reached.
- **Atomic `.owning_path` claim** — the ownership file is written under `set -C` (noclobber) so two near-simultaneous launches can't race on the claim.

## [0.6.0] — 2026-07-05

### Added — `/checkpoint --final` completion marker
- **A durable "this session's work is done" signal that outlives `/clear`.** `/checkpoint --final` runs the normal lean checkpoint, then writes a `.ccage-session-done` marker (git-excluded) via `checkpoint-init.sh mark-done`. Background helpers read it: `/keepwarm` self-stops on its next scheduled wake, and `ccage-auto` stands down (stops its checkpoint→clear loop, leaving the session running) on its next poll — so an autonomous run can terminate itself once the task is actually complete, not just when context fills. Every non-final checkpoint (`/checkpoint`, `--tidy`, `--merge-slots`) clears the marker ("still working"), and the SessionStart hook clears it on a genuinely new session (`source=startup`) so a stale marker can never make today's helpers quit early — the marker is present iff the last checkpoint was `--final`. Surfaced in the always-on CLAUDE.md session-docs anchor + the `ccage-auto` README section so sessions know when to reach for it. Tests: `tests/test_checkpoint.bats` (mark-done/clear-done write + git-exclude, idempotence, non-git) and `tests/test_autock.bats` (`session_done_mtime`; end-to-end pty test that a mid-run `--final` stands the watcher down before any `/clear`).

### Added — `.obsidian/` in the baseline `.claudesignore`
- The auto-generated `.claudesignore` now also ignores `.obsidian/` (`share/claude-isolation.sh`), so an Obsidian vault opened at a project root doesn't feed its config dir into the agent's file view. Applies to every new cage.

## [0.5.0] — 2026-06-26

### Added — `ccage-auto` autonomous context manager (`bin/ccage-auto`)
- **Hands-free `/checkpoint` → `/clear` → resume for a long-lived session.** A `python3` pty wrapper launches the cage's `claude` and runs an in-process watcher that reads the session transcript JSONL to measure real context occupancy (`input + cache_read + cache_creation` of the latest turn — no LLM, no API calls). At a soft threshold (default 35%) it types a nudge so the model runs `/checkpoint`; once confirmed on disk it types `/clear` (the one thing the model can't do for itself) then a resume nudge, and a hard threshold (default 55%) forces it via an Escape interrupt as a backstop. Per-model context windows resolve most-specific-first (`--window` > per-model map > `[1m]` marker > built-in small families > 1M default), re-resolved each measurement so a mid-session `/model` switch is picked up. Auto-accepts the "Bypass Permissions" screen for unattended `--dangerously-skip-permissions` launches (matched on the distinct title + accept-option strings; opt out with `CCAGE_AUTOCK_NO_BYPASS_ACCEPT=1`), and `CCAGE_AUTOCK_INIT_PROMPT` kicks the task off so a fully unattended session begins on its own. Knobs via flags or `CCAGE_AUTOCK_*` env. Disabled with `--no-autock` / `CCAGE_AUTOCK=0` it's a transparent pass-through to `claude`; needs `python3` (install warns, never fails, if absent). Wired into `install.sh` + `uninstall.sh`. Tests: `tests/test_autock.bats` (20, incl. end-to-end pty-driven nudge/hard-interrupt/clear/resume + init-prompt kickoff via a fake-claude stub).
- **Occupancy is re-measured only when the active transcript grows** (a `stat`-guarded re-parse), but the nudge/escalation state machine runs on **every** poll regardless — so a stalled or idle-over-threshold session is still re-nudged and hard-interrupted on the timed cadence, while ordinary user typing and the `/clear` write don't trigger a spurious re-measurement. The default re-nudge timeout is raised to **600 s**, and checkpoint confirmation keys off the on-disk sentinel (RESUME freshness only corroborates).

### Changed — `/checkpoint` efficiency overhaul (`share/skills/checkpoint/SKILL.md`)
- **Pinned to `medium` effort via skill frontmatter**, regardless of the session's `/effort`. A checkpoint is distillation, not hard reasoning, so it no longer burns the large thinking budgets of `high`/`xhigh`/`max` — the main cost and latency driver when checkpointing from a high-effort session. Efficiency now comes from doing _less work_, not thinking less.
- **Lean mid-work path** (`/checkpoint`): reuse the `RESUME` already in context instead of re-reading it; skip the slot-resolution shell when `CCAGE_SLOT` is unset; refresh the current day's `## Session` block _in place_ rather than prepending a new one each time; roll to `CHANGELOG` only when over budget instead of on every checkpoint. Targets ~2–3 tool calls instead of ~6 — each avoided round-trip saves a full-context re-read at the moment context is largest.
- **`--tidy` is now the close-of-day ritual** (lean checkpoint + memory hygiene); there is no separate `--close`. The memory tidy bails early when the dir is already clean.
- **New `### Next` field** in the `RESUME` template — a single concrete first action, the highest-value line for a clean resume.
- **Promote-before-overwrite guard**: because `RESUME` is git-excluded, anything still load-bearing moves to a durable section or `CHANGELOG` before a session block is condensed.

### Added — rebuild-on-resume task/job snapshot
- **`### Live jobs & tasks`** `RESUME` section snapshots the in-session task list (`TaskList`) and live background jobs/Monitors with per-job rearm commands, so `/clear` no longer loses what was in flight — they can be recreated/re-armed on resume. Folded into the merge and budget logic.

## [0.4.0] — 2026-06-10

### Added — shared plugins across cages (`CCAGE_PLUGINS_FROM`)
- **Load a curated set of plugins into every cage with no per-project install** (`share/claude-isolation.sh`). Point `CCAGE_PLUGINS_FROM` at a folder of plugin directories (each holding `.claude-plugin/plugin.json`) and the wrapper appends a `--plugin-dir` for each on every launch, so Claude **session-loads** them from that one folder in every cage — present and future. Opt-in (default unset); a single plugin dir is also accepted; unset / missing / empty is a no-op that never fails the launch. Unlike `commands`/`agents`/`skills` (symlink-shared into the cage), plugins load at launch via a supported Claude Code flag, so nothing is copied and no cage state is mutated — **no dependence on Claude Code's internal plugin-store layout**, and the only trust interaction is the normal once-per-workspace folder-trust dialog. Tool-search deferral (on by default) keeps even tool-bringing plugins cheap to keep available. Tests: `tests/test_plugins_from.bats` (6, incl. zsh no-match-glob safety and a space-in-path case).

### Documentation
- **Corrected the `/keepwarm` activity-handling claim** (README + `docs/FEATURES.md`). The prior "re-anchors on your activity, so it costs nothing while you're working" overstated it: re-anchoring is **best-effort** (model-driven, not a hook), so a pending ping can still fire after you've been active. When it does it's a free counter-reset — it does not consume the ping cap, but it still costs one cache read. The docs now say so.

## [0.3.0] — 2026-06-10

### Added — `ccage enable-mcp` / `disable-mcp`
- **Per-project MCP opt-in** (`share/ccage-enable-mcp.sh` + `bin/ccage` dispatch). `ccage enable-mcp <name> -- <command> [args...]` registers a stdio MCP server into a project-scoped `.mcp.json` (default `$PWD`, override `--dir`) so the next Claude session launched there picks it up; `ccage disable-mcp <name>` removes it (and deletes a now-empty file). **Isolation-safe by construction:** writes ONLY `<dir>/.mcp.json` — never a cage's `.claude.json` (so it can't lose the live-session write race) nor the `~/.claude` master (so it can't blend the server into other projects), honoring the "never share `mcpServers` across cages" rule (`docs/FEATURES.md` — UI-only seeding discipline). Idempotent (re-enabling an identical entry is a no-op; a changed command updates in place); the merge is conservative — it preserves other servers, unrelated top-level keys, and any extra keys on the re-enabled entry (e.g. `env`); `--dry-run` previews. Scope is stdio servers (`command` + `args`); remote (`"type": "http"`/`"sse"`) servers are added by editing `.mcp.json` directly. Settles the recurring "why isn't my MCP-backed agent/tool picked up in this cage?" investigation: agents/skills stay globally shared (symlinked from `~/.claude`), MCP is the opt-in-per-project part. Pure shell + `python3` (atomic JSON merge). Tests: `tests/test_enable_mcp.bats` (15), incl. an isolation assertion that `$HOME/.claude.json` is byte-identical after a run.

## [0.2.0] — 2026-06-05

### Added — `/keepwarm` (Phase 8)
- **`/keepwarm` skill** (`share/skills/keepwarm/`): bounded cache keep-warm loop for planned absences. `/keepwarm [interval] [max]` (defaults 55 min × 6; interval clamped [1,59], cap [1,24]) schedules minimal self-wake turns that re-read the cached conversation prefix before the TTL expires, avoiding the full cache rewrite on return. The arming announcement is a **mandatory output format** — interval, cap (defaults flagged), per-ping cost, auto-stop time, cancel phrase — added after a field test caught a silent-cap arming. **Re-anchoring:** a real user turn while armed silently pushes the pending wake a full interval out and restores the cap (validated live: rescheduling supersedes the pending wake), so the loop costs nothing during active work; a wake-time reset remains as fallback. Pre-arm probe (`keepwarm-calc.sh`, jq-only, streaming) reports prefix size + cache tier, warns on 5-minute-tier sessions with too-long intervals and on tiny sessions not worth pinging, and distinguishes `probe_note=read-denied` (sandboxed Bash) from a genuine no-sessions `none`. Stop-hook architecture was evaluated and rejected — Stop hooks block the TUI for their whole runtime (see `docs/PHASE-8-KEEPWARM-PLAN.md` S0). `install.sh` deploys the skill (skip with `--no-keepwarm`); `uninstall.sh` removes it. Tests: `tests/test_keepwarm_skill.bats` (16) + 2 e2e probe assertions.

### Documentation
- **Corrected the resume cache-miss citations** (README, `docs/FEATURES.md`, the interceptor's prompt line + header comment in `share/claude-isolation.sh`). #42309 is a `[DOCS]` request about a narrower regression (deferred tools/MCP, v2.1.69 → fixed v2.1.90), not the structural bug itself; the load-bearing citation is now **#51764** (1-hour-TTL controlled experiment isolating the resume event) plus #43657 / #44045. "Always misses" softened to "reliably misses; worst-case estimate" — one cause is fixed upstream, the rest remain as of CC 2.1.13x.
- **Documented Claude Code's auth-dependent cache TTL** (README note + `docs/FEATURES.md` subsection): subscriptions get the 1-hour tier automatically; API key/Bedrock/Vertex/Foundry default to 5 minutes; upstream env vars `ENABLE_PROMPT_CACHING_1H` / `FORCE_PROMPT_CACHING_5M` (CC ≥ 2.1.108); subagents always 5m. Noted that the cost prompt uses the 5m-tier write rate, so 1h-tier worst case is ~1.6× the shown range.

## [0.1.0] — 2026-06-05

### Added — session continuity (Phase 7)
- **`/checkpoint` skill** (`share/skills/checkpoint/`). Writes session state into a repo's `RESUME.md` (slot-aware: `RESUME.<slot>.md` under `CCAGE_SLOT`), merging carried threads and rolling older detail into `CHANGELOG.md` to keep `RESUME.md` lean. `--tidy` adds memory hygiene (regroup `MEMORY.md`, prune dead links / orphan notes). Deterministic `checkpoint-init.sh` is idempotent and excludes the continuity files via `.git/info/exclude`. Replaces the four-step copy/paste handoff loop with `/checkpoint` → `/clear`.
- **Auto-read hook** (`share/hooks/resume_autoload.sh`, `SessionStart` for `startup|resume|clear|compact`). Re-injects `RESUME.md` into context after `/clear` — deleting the manual copy + paste. Slot-aware, always exits 0, emits at most two one-line health NOTEs (RESUME over budget / memory dir messy). Auto-read only; `/clear` stays a deliberate user action (auto-clear remains a non-goal).
- **Budget guard hook** (`share/hooks/resume_budget_check.sh`, `PostToolUse(Write|Edit)`). Vendored into the repo (was a loose `~/.claude/hooks` file). Surfaces a non-blocking reminder when a `RESUME` file grows past 3 `## Session` blocks; silent + exit 0 otherwise.
- **Per-cage seeding** (`_ccage_seed_session_docs_hooks` in `share/claude-isolation.sh`). Gated by `CCAGE_SESSION_DOCS=1`; **merges** the two hook entries into the cage's own `settings.json` (every existing key preserved — never a symlink-share, consistent with UI-only seeding). Sub-opt-outs `CCAGE_NO_AUTOLOAD` / `CCAGE_NO_BUDGET_HOOK`; a grep fast-path skips the python merge once seeded.
- **`ccage doctor`** (`share/ccage-doctor.sh` + `bin/ccage` dispatch). One-shot cross-cage sweep: backfills the session-docs hooks block into every `.owning_path`-carrying cage's `settings.json` (idempotent merge — resurrects the budget hook that was dead in every caged session), and prints a worklist of repos with a bloated `RESUME*.md` and cages with an unorganized `projects/*/memory` dir. `--dry-run` previews without writing. Zero API calls (shell + `python3` + `jq`).
- **install/uninstall wiring** — `install.sh` deploys the hooks (`~/.claude/hooks`), the `/checkpoint` skill (master skills dir), and a marker-guarded session-continuity anchor in `~/.claude/CLAUDE.md`; `--no-session-docs` skips all three. `uninstall.sh` removes them and strips the anchor, never touching a repo's `RESUME.md`/`CHANGELOG.md` or a cage's seeded `settings.json`.
- Tests: `tests/test_checkpoint.bats` (9), `tests/test_autoload.bats` (11), `tests/test_seed_hooks.bats` (11), `tests/test_doctor.bats` (15), `tests/test_budget_check.bats` (10), plus session-docs assertions in `tests/validate-e2e.sh`. Spec at `docs/PHASE-7-SESSION-DOCS-PLAN.md`.

### Fixed — session-continuity review follow-ups
- **`ccage doctor`: RESUME-bloat check is now slot-aware.** It scanned only `$owner/RESUME.md`, so a bloated `RESUME.<slot>.md` from a slotted session was never flagged. Now globs `$owner/RESUME*.md` and reports each bloated file by path. (`share/ccage-doctor.sh`)
- **`ccage doctor`: memory scan now iterates every project under a cage.** It rebuilt a single project slug from `.owning_path`, so an empty marker produced `projects//memory` (skipped) and a multi-project cage's extra projects were never checked. Now sweeps `"$cage"/projects/*/memory` directly, labelling each hit with the owning repo when its slug matches else the full memory-dir path. (`share/ccage-doctor.sh`)
- **In-place file rewrites preserve permissions and stay on one filesystem.** `uninstall.sh`'s `CLAUDE.md` / rc strips used a bare `mktemp` (in `$TMPDIR`) + `mv`, a cross-filesystem copy that isn't atomic and stamped the destination with `mktemp`'s `0600` — silently tightening a user's `CLAUDE.md` / `.bashrc`. New shared `ccage_filter_inplace` (`share/ccage-lib.sh`) writes a scratch file in the target's own directory, clones the mode via `cp -p`, then renames. Covered by a perms-preservation round-trip test.
- **`install.sh` requires `jq` when session-docs are installed.** The dependency check fired only when the CLI was installed, but the session-docs budget hook also needs `jq`; `--no-cli` alone would skip the check yet still deploy the `jq`-dependent hook. The check now fires when the CLI **or** the session-docs assets are being installed.
- **`uninstall.sh` anchor strip anchors its marker regexes to whole lines** (`^…$`), matching the rc strip, so a body line that merely quotes the marker text can't start/stop the skip range. (`uninstall.sh`)

### Fixed (2026-05-23 publish attempt — surfaced by first GH CI matrix run)
- **bash 3.2 empty-array hazard.** macOS ships bash 3.2.57 by default; expanding a declared-empty array as `"${arr[@]}"` under `set -u` errors as "unbound variable" (bash 4.4+ treats it as empty). Fixed at 2 call sites — `share/claude-isolation.sh:508` (`command claude "${_ccage_extra_args[@]}" "$@"`) and `share/ccage-handoff.sh:741` (`_ccage_handoff_generate "$jsonl" "${pass_args[@]}"`) — with the portable `${arr[@]+"${arr[@]}"}` guard. Caught by `test_set_u_safety.bats:35` failing on the `macos-latest × bash` CI cell on first push to GH. Commit `8d23c60`.
- **`touch -d` in tests is GNU-only.** `tests/test_handoff.bats:65-66` used `touch -d '2020-01-01'` to backdate fixture files. GNU touch accepts date-only strings; BSD touch (macOS) only accepts full ISO timestamps with `-d` (`YYYY-MM-DDThh:mm:SS[.frac][tz]`). Switched both calls to `touch -t [[CC]YY]MMDDhhmm` which is POSIX and accepted identically by GNU and BSD touch. Caught by `test_handoff.bats` test 22 failing on `macos-latest × bash` CI cell. Commit `d190cff`.

### Changed (2026-05-23 publish attempt)
- **README placeholders resolved.** Replaced `<your-user>` with `farhanferoz` in the README CI badge URL + clone URL (2 sites) so the live README on github.com renders correctly with working badges + links. Commit `d6a1497`.
- **CI workflow gained ubuntu-zsh install step.** Added `apt-get install -y zsh` step gated on `matrix.os == 'ubuntu-latest' && matrix.shell == 'zsh'`. `ubuntu-latest` runners don't ship zsh by default; without this step the `source smoke test (zsh)` step failed with `zsh: command not found`. Mirrors the existing pattern for installing shellcheck on ubuntu-bash. Commit `8d23c60`.

### Performance (2026-05-23 review pass)
- **`ccage handoff` brief generation: single-pass `_ccage_handoff_collect` (11 jq scans → 1).** Walks the JSONL once via streaming `reduce inputs`, returning a JSON object with every section the brief needs. Rewires `_ccage_handoff_generate` to read from the cached blob via cheap jq calls instead of 11 separate file scans. Bench on a 41 MB / 3255-turn real session: **2.4 s → 0.45 s (~5.4×)**. The 11 individual per-section helpers (`count_prompts`, `files_touched`, etc.) are kept intact as a documented one-shot API and still back the bats unit tests. Commit `bfd2d20`.
- **Resume interceptor: single-pass `_ccage_resume_session_summary` (6 jq scans → 1).** One streaming `reduce inputs` jq returns `peak<TAB>model<TAB>session_id<TAB>last_ts`. New `_ccage_resume_compute_cost` does the math in pure shell + awk. `_ccage_resume_estimate_cost_usd` is now a thin shim that delegates, preserving the public TSV signature for the existing bats tests. Bench on the same 41 MB session: **1.385 s → 0.303 s (~4.6×)** — in practice closer to ~10× because the old path called the estimator twice. Commit `c5c0872`.

### Fixed (2026-05-23 review pass)
- `install.sh` idempotency check matched any reference to `~/.bashrc.d` in the rc file, so a user with a pre-existing custom loader silently got no ccage source block. Now matches the literal `Added by ccage installer` marker (same string `uninstall.sh` keys on). Commit `00f559c`.
- `install.sh --help` was `sed -n '2,28p' "$0"` — silently truncated the Dependencies section when the comment header grew. Replaced with `awk '/^#/{print; next}{exit}' | sed '1d'` so the full leading comment block prints regardless of edits. Commit `00f559c`.
- `uninstall.sh` strip loop unconditionally dropped the line after the marker, which would eat unrelated content if the marker appeared without its source loop (e.g. user hand-edited the rc). Pattern-guarded the deletion to `^for f in .*; done; unset f$`. Commit `00f559c`.
- `_ccage_write_signore` was printing `Permission denied` on every `claude` invocation in non-writable project directories. Added `[ -w "$target_dir" ] || return 0` + `2>/dev/null` on the heredoc. Commit `00f559c`.
- `_ccage_resume_locate_jsonl` silently picked the first glob match when the user's `-r <prefix>` matched multiple sessions — wrong cost estimate flowed to the prompt. Now collects matches into an array; on >1 prints a stderr warning and returns 1, letting claude's own picker handle the disambiguation. Commit `00f559c`.

### Changed (2026-05-23 review pass)
- `bin/ccage`: dropped dead `$bin_dir/../lib/ccage` candidate (install never wrote there) and a duplicate `# shellcheck disable=SC2016` comment. Commit `962c4dc`.
- `share/ccage-handoff.sh`: hoisted `_ccage_handoff_compose_brief` out of `_ccage_handoff_generate` to top level — takes the cached collect blob + a few derived values rather than inheriting locals by dynamic scope. Simplified `_ccage_handoff_truncate_words` from three opaque awk passes to three `tr -s '[:space:]' '\n' | head/tail -n | tr '\n' ' '` pipelines. Defended `_ccage_handoff_last_model` against the hypothetical case of a model name containing an embedded newline (`tr -d '\n'` after the `tail -1`). Commit `04bc770`.

### Added
- **`claude -r` / `claude -c` cost interception (Phase 6b).** When the wrapper detects a resume invocation (`-c`, `--continue`, `-r <uuid-prefix>`, `--resume <uuid-prefix>`), it sums per-turn `cache_creation_input_tokens` from the session JSONL, subtracts an estimated 19K tools+system prefix that survives resume, computes a ±25% dollar range using the model's cache-write rate, and prompts `[r]esume / [h]andoff / [c]ancel`. Bare `-r` / `--resume` (no id) passes through because Claude Code may launch its own session picker we can't predict. Gates: `CCAGE_DISABLE=1`, `CCAGE_NO_RESUME_PROMPT=1`, non-tty stdin, or estimated cost below `CCAGE_RESUME_PROMPT_MIN_USD` (default `0.25`). `h` branch delegates to `ccage handoff` (installed by `install.sh`). Spec at `docs/PHASE-6-HANDOFF-SPEC.md`. 28 bats tests in `tests/test_resume_interception.bats` plus 3 e2e gate-assertions in `tests/validate-e2e.sh`.
- **`ccage handoff` — offline session brief generator.** Turns any session JSONL into a Markdown brief with user prompts, files touched, bash commands, last assistant turn, token totals, and a cost estimate. Zero API calls (pure shell + jq). Output is written to `${CCAGE_HANDOFF_DIR:-~/.local/share/ccage/handoffs}/<project-slug>-<session-prefix>-<timestamp>.md`; auto-copies to clipboard if `pbcopy`/`wl-copy`/`xclip`/`xsel` is available. Motivation: Claude Code's `claude -r`/`-c` always cache-miss the message prefix on resume (structural diff at `messages[0]`, not TTL — see GitHub #42309, #43657), so a fresh-session + handoff-brief workflow avoids the $0.50–$2 cache-rewrite tax per resume on long Opus sessions. New `bin/ccage` POSIX-sh dispatcher; library at `share/ccage-handoff.sh`. `install.sh` gained `--prefix`, `--no-cli`, plus a `jq` dependency check with platform-specific install hints. New `tests/test_handoff.bats` (42 tests) + `tests/test_install_uninstall.bats` (14 tests; also covers a pre-existing uninstall regex bug, see Fixed). Spec at `docs/PHASE-6-HANDOFF-SPEC.md`.
- `CCAGE_SLOT` env var: append `--<slot>` to the config dir name, letting multiple sessions share the same `$PWD` without clobbering each other. Slot suffix is applied after collision-hash resolution; unsafe characters (`/`, spaces, etc.) emit a stderr warning and are ignored. Override hook still takes precedence.
- `CCAGE_SHARE_FROM` + `CCAGE_SHARE_DIRS`: opt-in symlink-sharing of `commands`, `agents`, and `skills` from a master config dir into every per-project config dir on bootstrap. Existing entries are left alone; missing master subdirs are silently skipped; real-dir conflicts warn to stderr.
- Backfill test suite: `tests/test_config_dir_for.bats`, `tests/test_bootstrap.bats`, `tests/test_signore.bats`, `tests/test_env_defaults.bats` (31 tests total). bats-core vendored at `tests/bats/`.
- GitHub Actions CI: `.github/workflows/ci.yml` — matrix of `os: [ubuntu-latest, macos-latest]` × `shell: [bash, zsh]`; bash cells run shellcheck (ubuntu only — OS-independent) + source smoke test + bats; zsh cells run source smoke test only (bats requires bash). Deviates from PLAN.md § 5.1 which implied bats and shellcheck run on all cells — both restrictions are intentional.

### Fixed
- `ccage handoff`: user-prompt extraction now drops synthetic slash-command echoes (`<command-name>`, `<local-command-stdout>`, `<command-message>`, `<command-args>`, `<system-reminder>`). These appear in real Claude Code transcripts whenever a user invokes a slash command and were polluting the User prompts section of the brief. Surfaced via Phase 6c real-world validation against a 505-line `~/.claude-ab-task_a/projects/...` session — the unfiltered brief showed 10 "prompts" of which 4 were `/effort` invocation noise.
- `_ccage_patch_onboarding`: python3 failure now silently swallowed (`|| true`) rather than propagating under `set -e`. Previously a failing python3 invocation would abort the bootstrap call with a non-zero exit.
- `uninstall.sh`: awk pattern that stripped the installer's source-loop required a literal space before `.sh` that install.sh never wrote, so the source line survived uninstall as orphaned rc clutter. Replaced with a simpler "drop one line after the `# Added by ccage installer` marker" rule that is robust to future changes in the source-line syntax. Caught by the new `tests/test_install_uninstall.bats` round-trip suite (10 tests).
- `share/claude-isolation.sh`: five optional env vars (`CCAGE_DISABLE`, `CCAGE_KEEP_ATTRIBUTION`, `CCAGE_KEEP_AUTOUPDATER`, `CCAGE_NO_ONBOARDING_PATCH`, `CCAGE_NO_AUTO_SIGNORE`) were read without `${var:-}` defaults, so the wrapper crashed with "unbound variable" the first time a strict-mode shell (`set -u`) invoked `claude`. All reads now use the default-empty pattern. Regression covered by `tests/test_set_u_safety.bats` (3 tests).
- Resume cost prompt's single-keypress read: bash uses `read -n N`, zsh uses `read -k N`. The first implementation used `-rn 1` unconditionally — would have broken or hung the prompt for zsh users. Branched on `$ZSH_VERSION`. Found in Tier 2 review (gemini missed it; surfaced by an audit pass after gemini's findings were triaged).

### Documentation
- README "Limitations" section: documents the `timeout`/`nohup` function-bypass, `set -u` unsafety, and nested-worktree race. The first two surfaced via `tests/validate-e2e.sh` validation pass; both are scheduled to be fixed (or, in the function-bypass case, made tolerable) before v0.1.0.
- PLAN.md: added a Status block summarizing which phases are done.

### Changed
- **Extension contract**: `_ccage_config_dir_override` is now only invoked when `_CCAGE_OVERRIDE_ACTIVE=1`. Users whose existing overrides redefine the function must add `_CCAGE_OVERRIDE_ACTIVE=1` after the function definition, or the override will be silently skipped. The shipped `claude-overrides.sh.example` sets the flag; copy from it. Rationale: saves a subshell fork on every `claude` invocation when no override is installed. Documented in `docs/FEATURES.md` and `docs/ARCHITECTURE.md`.
- Hot-path simplifications in `share/claude-isolation.sh`: sha1 tool resolved once at source time (no `command -v` probe per collision); `basename` fork replaced with `${pwd_arg##*/}`; `.owning_path` read via `read` builtin instead of `$(cat ...)`; `_ccage_patch_onboarding` split out of `_ccage_bootstrap_dir`; `_ccage_write_signore` takes an explicit directory argument. Behavior identical; fewer forks per invocation.
- `install.sh` / `uninstall.sh`: shared `run()` helper and shell-resolution moved into `share/ccage-lib.sh`; `run()` no longer uses `eval`.

### Added
- Per-project `CLAUDE_CONFIG_DIR` wrapper keyed on `basename $PWD` with 8-char sha1 disambiguation on collisions (see `share/claude-isolation.sh`).
- `.owning_path` marker written to each config dir on first claim; used for collision detection.
- Baseline `.claudesignore` auto-written to any project that doesn't have one, excluding `node_modules`, virtualenvs, build dirs, tool caches, and common binary artifacts.
- Onboarding-gate patch: ccage writes `hasCompletedOnboarding=true` into new config dirs so fresh dirs don't force the login flow when valid creds exist elsewhere.
- Default export of `CLAUDE_CODE_ATTRIBUTION_HEADER=0` to suppress the rotating `cch=<hash>` in the billing header (restores prompt-cache key stability). Mechanism references: [claude-code-router#1220](https://github.com/musistudio/claude-code-router/pull/1220), [cc-switch#2025](https://github.com/farion1231/cc-switch/issues/2025).
- Default export of `DISABLE_AUTOUPDATER=1` to prevent parallel sessions from corrupting the install via a self-update race.
- Extension hooks `_ccage_config_dir_override` and `_ccage_pre_exec_hook`, redefinable from a sibling overrides file loaded after the wrapper.
- `_ccage_extra_args` array for injecting CLI flags from the pre-exec hook (e.g. per-PWD plugin channels).
- `ccusage-all` aggregator (independent file `share/claude-ccusage.sh`) that runs `ccusage` across every ccage-isolated config dir.
- Portable sha1 implementation with fallback order `sha1sum` → `shasum -a 1` → `openssl dgst -sha1` for macOS support.
- Opt-out env vars: `CCAGE_DISABLE`, `CCAGE_KEEP_ATTRIBUTION`, `CCAGE_KEEP_AUTOUPDATER`, `CCAGE_NO_AUTO_SIGNORE`, `CCAGE_NO_ONBOARDING_PATCH`.
- Configuration env vars: `CCAGE_ROOT`, `CCAGE_PREFIX`.
- `install.sh` — idempotent installer that writes to `~/.bashrc.d/` or `~/.zshrc.d/` without editing the main rc file.
- `uninstall.sh` — removes installed files, strips the installer-added sourcing block, preserves user data (per-project config dirs, `claude-overrides.sh`).
- `share/claude-overrides.sh.example` — template users copy for per-path config pinning, per-PWD env vars, CLI-flag injection, and UI-only settings seeding.
- Docs: `docs/PLAN.md` (TDD-structured phased work plan), `docs/FEATURES.md` (exhaustive reference), `docs/ARCHITECTURE.md` (internal wiring), `RESUME.md` (session pointer).
- README recipes for the three most common overrides patterns (path-pinning, plugin-channel injection, statusline seeding).

### Notes
- Keying strategy locked to **Option A** (basename + hash-on-collision). Always-suffix and registry-based alternatives considered and deferred. See `project_ccage_v0_choices` memory for reasoning.
- Attribution-header suppression does **not** fix the separate `cch=`-in-tool_results cache bug tracked at [anthropics/claude-code#40652](https://github.com/anthropics/claude-code/issues/40652). Users with heavy tool-use sessions should also install [`claude-code-cache-fix`](https://github.com/cnighswonger/claude-code-cache-fix).

---

<!--
When cutting a release:
1. Replace the [Unreleased] header with the new version + date (e.g. ## [0.1.0] - 2026-MM-DD).
2. Insert a fresh empty [Unreleased] section above it.
3. Tag the commit: `git tag v0.1.0`.
-->

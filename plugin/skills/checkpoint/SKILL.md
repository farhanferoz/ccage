---
name: checkpoint
description: >-
  Save session state into RESUME.md so it survives /clear; bootstraps RESUME.md +
  HISTORY.md in a repo that has none. Use before /clear or a compaction, or
  when the user says "checkpoint", "save progress", "snapshot state", or "update
  RESUME". Flags: --final, --tidy, --merge-slots, --from-session.
effort: medium
---

# /checkpoint

One command that keeps a durable, lean `RESUME.md` so a session's state survives
`/clear`. A `SessionStart` hook (the session-continuity plugin's, or ccage's when
ccage is installed) delivers `RESUME.md` (and
`DECISIONS.md`) into the model's context on every (re)entry — including right
after `/clear`. Both are delivered in labelled parts, because a single hook's
output is capped at 10,000 characters. So the workflow is just:

```
/checkpoint      # write current state into RESUME.md, roll detail into HISTORY.md
/clear           # deliberate; wipes context
                 # → RESUME.md is auto-read back into the fresh context
```

You (the agent) do the writing. This skill tells you exactly what to write and
where. **Two commands, zero lossy copy/paste.**

A checkpoint is distillation, not hard reasoning, so it is pinned to `effort:
medium` (owner's call, 2026-10-05; measured the same day that a skill's `effort:`
binds — the request records the pinned level, not the session's). On Opus 5.5
an effort change keeps the conversation cache (measured; Anthropic's docs say the
same for Sonnet 5.5 and Fable 5.1), so the pin is cheap there; on older models the switch re-writes all but the
tools+system prefix, one rebuild per checkpoint.
**Efficiency here comes from doing _less work_ (fewer round-trips, no proactive
archival), not from thinking less.** Two use cases:

- **Mid-work** (`/checkpoint`): the lean path in §3 — touches only `$resume` /
  `$history`, reuses what's already in context, finishes in ~2–3 tool calls.
- **Close of day** (`/checkpoint --tidy`): the same lean checkpoint **plus** memory
  hygiene (§4). `--tidy` _is_ the close ritual; there is no separate `--close`.

---

## 0. Resolve slot-aware paths

`RESUME`/`HISTORY` are **slot-scoped** so parallel same-directory sessions
(`CCAGE_SLOT`) never clobber each other. `HISTORY.md` is the personal session
log; a repo's own `CHANGELOG.md` is its release log and is never written to here.

Run the helper once, first. It prints the two names, and it also moves an older,
git-ignored `CHANGELOG.md` (the name this log used to have) to `HISTORY.md`. A
tracked or un-ignored `CHANGELOG.md` is the project's own and is never touched.
Each decision is printed on stderr (`checkpoint-init: ...`), the no-op ones too:

```bash
bash "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/checkpoint/checkpoint-init.sh" paths
# resume=RESUME.md  history=HISTORY.md   (RESUME.<slot>.md / HISTORY.<slot>.md under CCAGE_SLOT)
```

Use `$resume` and `$history` for those two names everywhere below. If the helper
is missing, compute them yourself, with the same validation the ccage wrapper
uses (an unsafe slot falls back to the plain file), and skip the migration:

```bash
slot=""
case "${CCAGE_SLOT:-}" in
  "" ) ;;
  *[!A-Za-z0-9_-]* ) ;;          # unsafe → ignore, use plain files
  * ) slot=".${CCAGE_SLOT}" ;;
esac
resume="RESUME${slot}.md"
history="HISTORY${slot}.md"
```

Worktrees already get distinct files for free (different working directory); the
slot suffix covers the same-directory case.

---

## 1. Pick the mode

- **bootstrap** — `$resume` does not exist → create it from the lean template in
  §2 (and `$history`, §2.2), then exclude them locally (§2.3). **Never
  overwrite.** Keyed on `$resume` alone: a repo with a project CHANGELOG but no
  RESUME still bootstraps.
- **checkpoint** (default, mid-work) — `$resume` exists → merge current state into
  `$resume` the **lean** way (§3): reuse the in-context copy, update in place,
  refresh today's session block, and roll to `$history` only if over budget.
  Touches only the continuity files, not memory. Also clears any
  `.ccage-session-done` marker (§6) — a plain checkpoint means "still working."
- **`--final`** (work is genuinely done) — do the lean checkpoint, **then** write
  the `.ccage-session-done` marker (§6), which waits on the end-of-work audit
  (§3 step 8). This is the only mode that writes it; use
  it when the session's actual task is complete and you're winding down for real,
  not for a routine mid-work save. It's what lets background helpers stop:
  `/keepwarm` self-stops on its next wake and, where the `ccage-auto` command is
  on PATH (`command -v ccage-auto`), `ccage-auto` stands down instead of
  running its checkpoint→clear loop all night. Combine with `--tidy` when closing
  the day for good (`--final --tidy`): both run, in that order.
- **`--tidy`** (close of day) — do the lean checkpoint, **then** tidy this cage's
  memory dir (§4). This is the session-close ritual; there is no separate
  `--close`. Run it when the user wraps up, asks to tidy, or the SessionStart
  health check printed `NOTE: memory needs tidying`. Cheap when memory is already
  clean (§4 bails early).
- **`--from-session [<id-prefix>]`** — recovery: a *previous* session ended
  without a checkpoint, and you want its state back. Compress that session's
  on-disk transcript with `ccage handoff` and merge the brief into `$resume`
  (§3.1). Runs only when the `ccage` command is on PATH (`command -v ccage`);
  without it, say that this mode needs ccage and stop — every other mode is
  unaffected. Manual and opt-in — nothing about this runs automatically. Combine with
  nothing else; it is a merge like any other checkpoint.
- **`--merge-slots`** — fan-in: collapse every parallel `RESUME.<slot>.md` back
  into the plain `RESUME.md` trunk (§5), so a future slotless session reads the
  union. Run when the parallel slotted sessions are done. This mode does **not**
  also checkpoint the current session — checkpoint first if you have unsaved
  state, then merge.

---

## 2. Bootstrap (no RESUME/HISTORY yet)

### 2.1 Create `$resume` from this lean template

Fill in the angle-bracket placeholders from the current session. Keep it short —
the budget is **≤ 3 `## Session` blocks, ≤ ~250 lines, and ≤ ~14 KB**; anything
older lives in `$history`.

```markdown
# RESUME — <project name>

<!-- ccage budget: keep lean. Update the State sections in place; keep at most
     ~3 ## Session blocks — roll older ones into HISTORY. RESUME is auto-read
     into context on every session start, so smaller = cheaper + sharper. -->

## State

### Now
- <the single thing in flight right now>

### Next
- <the very next concrete action — the first thing to do on resume>

<!-- 🔴 THE RULE THAT DECIDES WHICH SECTION ANYTHING GOES IN: **content lifetime must match
     section lifetime.** These sections do NOT all have the same lifetime, and that is the point.
       TRANSIENT (rewritten every checkpoint, expected to be wrong tomorrow):
         `### Now`, `### Next`, `### Live jobs & tasks`, the `## Session` blocks.
       SEMI (survives while the work does): `### Threads`, `### Plan`.
       DURABLE — and therefore NOT here at all: rulings and open questions go to `DECISIONS.md`,
         results go to the project's own findings ledger, working rules go to CLAUDE.md.
     A DURABLE fact in a transient section ROTS: it is rewritten by someone summarising, drifts from
     the register that owns it, and is then read FIRST because this file loads first. Measured
     2026-08-15 (a research project): three ratified rulings were read out of a `### Open questions`
     section here and put back to the user as undecided.
     A TRANSIENT fact in a durable register BLOATS it: a task, a running job or a "currently
     building" note in `DECISIONS.md` never gets deleted, because that file's rule is that entries
     do not vanish. Keep the RULING there and the TASK here. -->

### Threads
- <open workstream> — <status>

### Decisions
- <settled choice worth remembering>

### Plan
<!-- Present ONLY when work follows a plan/design doc. Name the doc(s) with
     remaining scope. RESUME is a summary, never the plan: the next session
     must READ the doc before executing its tasks, and an execution-level plan
     with independent remaining LONG tasks puts it in DISPATCHER mode (dependency
     waves); short, fully-specified tasks are still done inline -- size by runtime. Keep paths exact — the resume
     autoloader detects and re-asserts them. -->
- <full path to plan doc> — <N/M tasks done; next wave: …>

### Live jobs & tasks
<!-- /clear wipes these. On resume: re-arm each job by its command and recreate
     Tasks via TaskCreate. List only in-flight + next tasks (point to the plan doc
     for a long backlog); collapse to "- none" when nothing is live. -->
- Jobs: <purpose — rearm: `cmd`>                  (omit line if none)
- Tasks: <[in_progress] subject; [pending] next>  (omit line if none)

## Session <YYYY-MM-DD>
<2–5 sentences: what happened, where it stands, the obvious next step.>
```

### 2.2 Create `$history` from this template (only if absent)

```markdown
# History

Newest first.

## <YYYY-MM-DD>
- <detail rolled out of RESUME, in plain prose>
```

### 2.3 Exclude both locally — `.git/info/exclude`, NOT `.gitignore`

These are personal continuity files; keep them out of the repo without editing
the shared `.gitignore`. Only in a git repo, and only if not already excluded:

```bash
if git rev-parse --git-dir >/dev/null 2>&1; then
  ex="$(git rev-parse --git-dir)/info/exclude"
  for f in "$resume" "$history"; do
    grep -qxF "$f" "$ex" 2>/dev/null || printf '%s\n' "$f" >> "$ex"
  done
fi
```

(If `$resume` is tracked in git, the repo versions its personal log on purpose:
exclude neither it nor `$history`.)

Then tell the user the files were created and they are safe to `/clear`.

---

## 3. Checkpoint (merge — the common case)

The goal is a **merge**, not a rewrite, done in as few tool calls as possible.

1. **Use the `$resume` already in your context.** The SessionStart hook
   injected it at the top of this session, and every `Edit` you've made since is
   reflected there — so the in-context copy is current. **Only `Read` it again if
   it could have changed outside this session** (a parallel session, or you simply
   don't have it). One exception: hook-injected text does **not** satisfy the
   harness's Read-before-Edit check, so if you have not yet touched `$resume` with
   the `Read`/`Edit`/`Write` tools this session, do **one** `Read` before the
   first `Edit` — otherwise that Edit fails and costs more than the read saved.
   Skipping a needless re-read saves a full-context round-trip.
2. **Keep carried state verbatim.** Every thread and decision-pointer this
   session did *not* change stays exactly as written.
2a. **Ground every state-claim before you write it** — invoke the
   `ground-before-summarizing` skill. Any short-hand label, method codename or
   "we decided X" that is not spelled out in this session's context gets resolved
   against source (`corpus-search search-all "<query>"`, the plan doc, git log)
   BEFORE it goes into RESUME. Measured 2026-08-10: enumerating from memory
   silently dropped four live items — a checkpoint written from recall is how
   wrong state becomes next session's ground truth.
2b. **Carry the PROBE, never the VERDICT.** Step 2 keeps carried state verbatim,
   which defends RESUME against LOSS and does nothing about ROT — and rot is the
   failure that recurs, because a claim about the outside world decays on its own
   schedule whether or not this session touched it. So a line about external state
   records the one-line check that settles it, not the answer that check returned
   last time: the `ssh` probe, not "cluster access is BLOCKED"; the job ids and the
   `sacct` query, not "RUNNING"; the path, not "the file is missing". That is
   strictly FEWER words — it shrinks the always-loaded tier instead of growing it —
   and it cannot go stale, because it asserts nothing.
   **Never restate a fact another mechanism already writes into this file.** Agent
   liveness belongs to `agent_reaper.sh`, which records every boundary and
   re-measures at SessionStart; cite its block, never summarise over it.
   **Retire superseded `### Next` items rather than appending a second numbering
   sequence.** RESUME's shrink guard counts items, it does not compare labels, so
   renumbering a list is safe and only a falling TOTAL is blocked; roll the finished
   ones to HISTORY and renumber what is left.
   MEASURED 2026-09-12 (a research project). One checkpoint carried four false claims
   at once: a certificate reported expired that had been renewed hours earlier;
   overnight cluster jobs described as queued after they had finished and been
   auto-cancelled; a `### Next` list with two items numbered 0 and two numbered 0b,
   three of whose items the same file recorded as closed; and "TWO WORKERS WERE
   KILLED BY THIS CHECKPOINT and must be re-dispatched" while all four were alive
   and one went on writing a 421-line source file for another fifty minutes. The
   reaper's own block, two hundred lines below, said "was NOT stopped". The file
   contained its own refutation and the prose won, because prose loads first. The
   next session was one instruction away from putting a second agent onto files a
   live agent was writing.
3. **Update the structured lines in place** — `### Now / ### Next / ### Threads /
   ### Decisions / ### Plan / ### Live jobs & tasks` — for
   whatever moved this session. When a plan doc governs the work, fill
   **`### Plan`** with its exact path and remaining scope — measured failure
   (2026-07-16): resumed sessions acted from RESUME's summary bullets without
   opening the plan, silently dropping tasks; the autoloader turns this line
   into a read-and-dispatch directive. For each doc you list, count its `- [ ]`/`- [x]` lines (`grep -c -E '^\s*- \[( |x|X)\]' <doc>`). Zero → do not list it as the plan silently: tell the user `<doc> has no checkboxes, so its progress cannot be measured — add checkbox steps, or list it under ### Plan as 'reference (not a plan)'`. Then, only when the `ccage` command is on PATH (`command -v ccage`; otherwise skip this step and settle each open checkbox by hand), run `ccage plan-report --stale` (it runs every open item's check, so it can take minutes; silent when clean) and settle each line it prints in the plan itself before you write the `### Plan` bullet: tick a done item with `DONE <date>: <evidence>`, annotate a partly done one `(open <date>: <what remains>; blocked on X | not started)`, cite the later ruling, or move a finished document out of `### Plan`. The plan is what the status line counts; a RESUME bullet that says done over open boxes is the drift this catches. Add new decisions. **An UNRESOLVED question goes to `DECISIONS.md` too, as an entry whose
   answer is "not decided yet" plus its `Revisit if:` trigger — never into a separate section
   here.** RESUME and a decisions register both holding rulings is two registers with no
   back-pressure: an item settled in one stays open in the other, and RESUME is read first, so the
   stale copy wins. Measured 2026-08-15 on a research project — three already-ratified rulings (a
   borrowing ceiling, twice; an FX rate) were read out of RESUME's `### Open questions` and put
   back to the user as open. *"All 3 we have decided before. This is unacceptable."* One register
   holds both states; only there can they contradict each other visibly. `### Now` and `### Next` are
   the highest-value lines for resumption: make `### Next` one concrete first
   action, not a vague goal. **`### Live jobs & tasks`** records what `/clear`
   destroys, for rebuild-on-resume: run `TaskList` (skip gracefully if the tool is
   absent or empty) and list only **active** (in_progress/pending) tasks, one line
   each; give each live background job / Monitor a one-line **rearm command** (a
   finished one-shot waiter → where its output landed + the condition to re-check).
   Point to a plan doc instead of dumping a long backlog. Drop done/moot items
   (their detail goes to HISTORY).
   - **Owner instructions are WORK, not questions.** Every instruction the owner
     gave that is not fully done becomes a `### Next` item in the owner's words,
     WITH its scope ("on all three cases") and the day it was given — never a
     "not decided yet" entry. Only something the owner was ASKED and has not
     answered may be filed as undecided, naming what was asked and when.
     Measured 2026-09-28 (a research project): "retrain 4D like 4C, on all three
     cases" was filed as "owner not yet confirmed", and the next session built a
     third of it. *"This is pathetic."*
   - **`### Done (do not redo)`** — at most ~10 one-line items finished
     recently, each with the evidence that proves it (commit, result path,
     ledger row, plan-doc line); older lines roll to HISTORY. HISTORY is NOT
     loaded at session start, so work recorded only there is invisible to the
     next session. Add one line naming where findings and literature notes live
     (e.g. `notes/research/INDEX.md`), so "have we looked at this before" starts
     there. Measured: a research project's owner had to say "we already did
     research on this, check that first" on 2026-09-07 and again on 09-11.
   - **Look before filing anything as open.** Before writing that a question is
     open or undecided, `grep -n` its topic in `DECISIONS.md`, the plan docs and
     the notes index. Measured 2026-09-21 (a research project): a repair settled in a
     plan doc was put back to the owner as open — *"Again, you are reopening
     something we have already done."*
   - **Never promise a notification from a background task.** Backgrounded
     watchers/waiters do NOT survive the session — measured (2026-07-23
     forensics): every `Bash(run_in_background)` watcher was killed 50–131 s
     after the session's last turn, while RESUME and the sign-off text claimed
     "you'll get a notification". Write the bridge instead: the re-check /
     re-arm action becomes the FIRST `### Next` item, so the next session
     performs it — no phantom notification is ever relied on.
4. **Refresh the current day's `## Session <YYYY-MM-DD>` block *in place*.** If a
   block for today already exists (you checkpointed earlier today), **edit it** to
   reflect the latest 2–5 sentence state — do **not** prepend another block. Only
   **prepend a fresh block when the date has changed** (or there is no session
   block yet). This keeps repeated same-day checkpoints from growing `$resume`.
   - **Promote before you overwrite.** `$resume` is git-excluded — there is no
     version history to recover from — so anything still load-bearing in the block
     you're about to condense must first move to a durable line (`DECISIONS.md` — for anything
     ratified AND for anything still open, the latter carrying its `Revisit if:` trigger) or to
     `$history`. The block's
     narrative is meant to be ephemeral "where things stand"; durable facts must
     not die in it.
5. **One-time migration — ALWAYS, regardless of budget.** If `$resume` has a
   `### Decisions` section and `DECISIONS.md` does not exist, move those bullets
   into a new `DECISIONS.md` now and leave a one-line pointer behind. This is the
   *only* unconditional move in this skill, and it is deliberate: the pruning in
   the next step fires solely when the byte budget trips, so on a project whose RESUME is
   comfortably under budget the migration would never happen — leaving ratified
   decisions unstructured until the day the file bloats, which is the worst
   moment to be making one-by-one judgment calls about them. Measured 2026-08-11:
   **28 of 40 projects with a RESUME hold ~184 decision bullets and none had a
   `DECISIONS.md`.** Cost is one extra edit, once per project, ever.

   Format each as `- **D<n>** (date) decision. *Revisit if:* condition.` Where the
   revisit condition genuinely isn't knowable from the bullet, write
   `*Revisit if:* unstated` — never invent one; an honest gap beats a fabricated
   trigger. Keep only what is still **in force**: a decision already embodied in
   shipped code or a design doc does not belong in a file that every session
   pays for — it belongs at the site that carries it. The test is whether a
   future session could re-open it *without touching the code that embodies it*.

6. **Roll to HISTORY only when over budget — don't archive proactively.** After
   the update, if `$resume` now has more than **3** `## Session` blocks, exceeds
   ~250 lines, **or exceeds ~14 KB** (`wc -c` — a dense file bloats under the line
   cap), move the **oldest** block(s) into `$history` as a dated, newest-first
   prose entry. Otherwise leave `$history` untouched. The roll is a lossless
   *move*, so deferring it loses nothing — older days still reach HISTORY as
   they age out, whether here or at `--tidy`/close.

   **Density pruning (same trigger):** when the byte budget is what tripped,
   session blocks alone won't fix it — prune the structured sections too: (a) a
   `### Threads` bullet whose work has **shipped/closed** moves to `$history`
   as a dated prose line (lossless move, keep any still-open sub-question in
   `### Next` if it is WORK, or in `DECISIONS.md` with its `Revisit if:` trigger if it is a
   QUESTION); (b) a `### Decisions` bullet **moves to
   `DECISIONS.md`** (create it if absent — the SessionStart hook injects it into
   every session, workers excluded), one line, with the condition that should
   prompt revisiting it; (c) never prune a bullet that is the only record of
   something still open.

   **A DECISION NEVER BECOMES A POINTER.** Until 2026-08-11 rule (b) said to
   collapse a decision to its `[[memory-slug]]`, and the same instinct put
   "ratified (a)-(d), full text in HISTORY" in RESUME. Both replace content
   with a reference, and a reference does not survive a fresh context — measured
   the next morning, when a ratified decision was re-derived from scratch and
   argued against. A decision leaves `DECISIONS.md` only as SUPERSEDED or
   EMBODIED, via one line in `$history`; `resume_budget_check.sh` blocks any
   other removal, matching on the decision id rather than on a count.

   **When `DECISIONS.md` is over its budget** (the session-start NOTE says so),
   keep a one-line-per-decision index at its top, newest first, and put
   `<!-- ccage: max-chars=60000 -->` in its header: sessions then receive the
   index and the head, and the full text stays on disk to `grep`. Every new
   ruling gets its index line AND its body. The price, measured 2026-10-05:
   ~0.42 tokens per char, on every session start and every `/clear` —
   a research project's 615 KB register cost ~134k tokens a session and still lost
   its last 48% to capacity.
7. **Apply everything surgically — `Edit`, never a full rewrite.** The in-place line
   updates plus the single same-day block edit are a handful of targeted `Edit`s; a
   HISTORY roll is one more. Only fall back to a full `Write` when bootstrapping
   (§2) or when a budget-overflow trim genuinely restructures most of the file.
   Regenerating a ~150-line RESUME every checkpoint is the main avoidable cost — and
   the slow part.
8. **Update the done-marker (one Bash call).** After RESUME is written, reconcile
   the `.ccage-session-done` marker (§6). The rule is decided by **one thing only —
   whether `--final` is present**, never by the other flags:
   - **`--final` in the invocation** (alone or with `--tidy`) → run
     `bash "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/checkpoint/checkpoint-init.sh" mark-done`.
     When the owner asked for it in their own words, whatever the words, add
     `--owner "<their message, whole and word for word>"`: the helper checks that they typed
     it and lets it through while they are present. Never quote a message that does not ask.
     `--final` always wins: `--final --tidy` marks done **and** tidies.
     `mark-done` first runs the **end-of-work audit** when
     `~/.claude/scripts/end_of_work_audit.py` exists (it is not part of ccage; without it this
     step is skipped). The audit is read-only and reports: leftover changes,
     worktrees, branches, stashes, unpushed commits, junk-named files, a ≥ 1 GB
     folder Syncthing would copy to every machine, superseded images and stopped
     or unlabelled containers of this repo's compose projects (`FIX`), and paths
     in RESUME/disk.toml/planning that no longer exist (`CHECK`). Its disk section
     (from the central report, `disk-retention audit`, also summarised at every
     session start by `hooks/disk_due_report.sh`) adds, for a project with a
     `disk.toml`, `FIX` for an item past its `expires` date, for >= 1 GB with no
     item, and for a `disk.toml` that fails `disk-retention check`; and `CHECK`
     for a project with no `disk.toml` yet, items expiring soon, remote data with
     no item, and a run folder with more than the configured number of per-epoch,
     snapshot or rung-fit checkpoints. Research checkpoints go only after one
     owner OK with the exact keep-set. On a `FIX` it exits
     3 and writes no marker: fix each item (delete, move, add a `disk.toml` item,
     update the stale note), then re-run; only an item that must stay is passed
     through `CHECKPOINT_AUDIT_ACCEPT="<why>"`. Also check what the script
     cannot see: data placed per the project's rules (NAS vs local disk), large
     items in `disk.toml`, GPU leases released. **Report the audit's
     result in the step-10 message** — the owner should never have to ask whether
     clean-up was done (owner, 2026-10-17: "i should not have to ask you again
     and again").
   - **no `--final`** (plain, `--tidy` alone, `--merge-slots`) → run the same
     helper with `clear-done`.

   This is what makes `/keepwarm` and, where it is installed, `ccage-auto` stand
   down on `--final` and keep going otherwise. Skip gracefully if the helper is missing.
9. **Get the independent check (one Bash call, timeout 120000 ms).** After the marker, run
   `bash "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/checkpoint/checkpoint-init.sh" check`. Another model
   compares what this session did with its plan and with what the owner agreed, in 15 to 50 s. Copy the line it
   prints, `> For the owner: ...`, into the closing reply **word for word**: it is the owner's, not yours to
   soften, and an answer of yours goes in a sentence of its own below it. A departure it names that is real goes into
   `### Next` as the first thing to put right. If it prints no line, go on without one.
10. **End by telling the user:** `RESUME updated — safe to /clear.` (append
   `, HISTORY rolled` only if step 5 actually moved a block; append
   `, marked done` on `--final`, followed by the audit result: what was cleaned,
   what was accepted and why). **If `clear-done` printed that ccage-auto runs this
   session, the last line of the reply is the token it names, alone**, whoever asked
   for the checkpoint: ccage-auto then clears and resumes the session. Without it the
   session sits there until the user notices.

Use the same six-part structure as a `session-handoff` brief for the per-session
narrative if helpful — but `/checkpoint` differs in that it writes a persistent,
merged, budget-trimmed file rather than a one-shot chat message.

---

## 3.1 `--from-session` — recover a session that ended without `/checkpoint`

A session that crashed, hit a limit, or was closed without checkpointing left no
`RESUME` update — but its **transcript is still on disk**, in full. `ccage
handoff` compresses one offline with zero API calls (measured: 8.2 MB of
transcript → 9.4 KB of brief, 0.16 s), and this mode turns that brief into a
merged `RESUME`.

**Needs the `ccage` command.** Check `command -v ccage` first. If it is not on
PATH, tell the user that `--from-session` needs ccage's `ccage handoff` and stop
without editing `$resume`; checkpoint, `--tidy`, `--final` and `--merge-slots`
do not use it and work as written.

The split of responsibility is the point: **`ccage handoff` reads and
compresses; this skill applies judgment.** That is what keeps recovery cheap —
you only ever read ~10 KB, never the raw transcript.

**Manual and opt-in.** There is deliberately no automation at session start or
end. Do not add any, and do not suggest it.

### Flow

1. **Find the session to recover — not the live one.** The newest transcript for
   this project is the session you are sitting in; take the **next**-newest.

   ```bash
   # Same slug rule as §4: every non-alphanumeric becomes "-", via tr (a bracket
   # character class silently no-ops under macOS bash 3.2).
   slug=$(printf '%s' "$PWD" | LC_ALL=C tr -c 'A-Za-z0-9' '-')
   ls -t "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$slug"/*.jsonl | head -5
   ```

   Take the second entry. If the user named a session
   (`/checkpoint --from-session <id-prefix>`), use theirs instead and skip the
   guesswork.

2. **Generate the brief** (read-only; writes nothing):

   ```bash
   ccage handoff <session-id-prefix> --stdout
   ```

   Add `--no-subagents` only if the delegated-work section is not relevant —
   normally you want it, because on a fan-out session that is where most of the
   work and nearly all of the spend actually happened.

3. **Sanity-check before merging.** The brief's session id must differ from the
   one you are in, and its **Last activity** should predate this session. If the
   id matches, you picked the live transcript — step back one.

   **Then check whether that session already checkpointed, before merging
   anything.** Recovery exists for a session that ended *without* one; merging a
   brief whose state is already in `$resume` costs a paid turn and risks
   re-stating settled work as if it were new. Compare `$resume`'s mtime against
   the brief's **Last activity**:

   ```bash
   # epoch mtime of $resume; compare against the brief's "Last activity"
   ls -l "$resume" >/dev/null 2>&1 && python3 -c \
     "import os,sys;print(int(os.path.getmtime(sys.argv[1])))" "$resume"
   ```

   If `$resume` is **newer** than the recovered session's last activity, that
   session's state was already saved — say so plainly, name the session id, and
   **stop without editing `$resume`**. Corroborate with the brief itself: a
   session that checkpointed shows `$resume` in its `## Files touched` table.
   This is the common case under `ccage-auto`, where every `/clear` rotates to a
   new transcript, so the previous transcript is usually the pre-clear segment
   of a run that *did* checkpoint. Only proceed to step 4 when the recovered
   session genuinely ended without saving, or the user named it explicitly and
   wants it merged anyway.

4. **Merge into `$resume` exactly as §3 does** — in place, into the same `###
   Now / ### Next / ### Threads / ### Decisions / ### Plan`
   sections, keeping every carried line verbatim. **Never overwrite `$resume`**:
   the recovered session is additional history, not a replacement for state that
   accumulated since. Prepend a `## Session <YYYY-MM-DD>` block for the recovered
   day if none exists; edit it in place if one does.

5. **Report honestly what was and was not recovered.** Set the expectation
   explicitly in your reply, because the gap is structural rather than a quality
   issue:

   - **Reconstructs well:** what was done — files touched and by whom, commands
     run, prompts given, which agents ran and how they ended, tokens and cost.
   - **Does not reconstruct:** *why*. A transcript records actions, not
     reasoning. Decisions, rejected alternatives, and the constraints behind them
     are gone unless a prompt happens to state them. Anything you write into
     `### Decisions` from a recovered brief must be marked as inferred.
   - Say which session id you recovered and roughly what window it covers.

Do **not** invent rationale to fill `### Decisions` — an inferred "why" that
reads as settled is worse than an acknowledged gap, because the next session
will build on it.

`ccage handoff` on its own remains a plain read-only report: it prints (or
writes) the brief and touches no continuity file. Use it when you want to look
at a dead session without merging anything.

---

## 4. `--tidy` — memory hygiene (judgment, not a script)

This runs **after** the lean checkpoint (§3) and is the close-of-day ritual. It
operates on a **different file set** from `$resume`/`$history`: this cage's
auto-memory directory.

```bash
# Claude Code encodes the project dir by replacing EVERY non-alphanumeric
# character with "-" ("/", "_", "." all convert). tr, not a bracket character
# class — macOS bash 3.2 mishandles ${var//[^…]/}, so tidy would silently no-op.
slug=$(printf '%s' "$PWD" | LC_ALL=C tr -c 'A-Za-z0-9' '-')
memdir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$slug/memory"
```

**Bail early when it's already clean.** Glance at `MEMORY.md` and the note files
first; if the index is well-sectioned, every link resolves, and there are no
obvious duplicate/stale notes (and the SessionStart check did **not** flag `memory
needs tidying`), say so and stop — don't spend tokens reorganizing a tidy dir.
Only do the work below when there is real disorganization.

**VOLUME IS NOT SHAPE — the bail-early clause does not apply to it.** If the
SessionStart NOTE reported a note count or index size over budget, a tidy-looking
directory is exactly what you will find, and stopping there is the failure: one
cage reached **127 notes** while scoring perfectly on every shape check, so this
step bailed early every time and the pile only grew (register issue 2). Over
budget means the work is **reduction**, not reorganization:

- Merge notes covering the same fact and delete the loser; fold thin notes into
  a related one; delete notes that later work has made wrong or moot.
- Report the count **before and after**. "Reorganized the index" is not an answer
  to "there are too many notes".
- If you genuinely cannot get under budget, name the notes you considered and why
  each must stay. That is a real answer; "it looks tidy" is not.

Then, using judgment:

- **Group `MEMORY.md` into `## ` sections** (e.g. by topic: user, feedback,
  project, reference) instead of one flat list, if it has grown unwieldy.
- **Prune stale or duplicate notes** — if two files cover the same fact, merge
  them and delete the loser; delete notes that are now wrong.
- **Fix dead index links** — every `[Title](file.md)` in `MEMORY.md` must point
  at a file that exists; every memory file should be linked from the index
  (no orphans).

Only touch the **current cage's** memory dir — never another cage's. Do not
invent facts; reorganize and prune what is there.

---

## 5. `--merge-slots` — fan-in (collapse parallel slots into the trunk)

When several slotted sessions (`CCAGE_SLOT=gen`, …) run in parallel, their state
is fanned out across `RESUME.<slot>.md` / `HISTORY.<slot>.md`. A future
**slotless** session reads only the plain `RESUME.md`, so it would miss them.
`--merge-slots` collapses every slot file back into the plain trunk, once, so a
slotless start sees the union.

This mode **always targets the plain files** (`RESUME.md`, `HISTORY.md`),
regardless of the running session's own slot. Run it only when the parallel
sessions are **idle** — a slot file checkpointed *after* the merge is stranded
again. It does not checkpoint the caller; do that first if you have unsaved state.

1. **Discover the inputs** (the plain trunk is the merge target, the slot files
   are overlays):
   ```bash
   shopt -s nullglob
   slot_resumes=(RESUME.*.md)
   for r in "${slot_resumes[@]}"; do   # move any old ignored CHANGELOG.<slot>.md to HISTORY.<slot>.md first (§0)
     slot="${r#RESUME.}"; CCAGE_SLOT="${slot%.md}" bash "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/checkpoint/checkpoint-init.sh" paths >/dev/null
   done
   slot_logs=(HISTORY.*.md)
   printf 'merging %d slot RESUME(s): %s\n' "${#slot_resumes[@]}" "${slot_resumes[*]:-none}"
   ```
   If there are no slot files, report `nothing to merge` and stop (idempotent).
2. **Read the plain `RESUME.md` and every `RESUME.<slot>.md`.** The plain file is
   the base; each slot file is an overlay.
3. **Merge into the plain `RESUME.md` — a judgment merge, never a `cat`:**
   - **Threads / Decisions:** the **union** across all files,
     with overlaps **deduped** (the same workstream often appears in two slots);
     when two versions disagree, keep the most-recent wording.
   - **`### Now`:** combine into one — a line per still-active workstream, newest
     first; drop any item another file marks done.
   - **`### Live jobs & tasks`:** union of still-running jobs (keep their rearm
     commands) + active tasks; drop finished ones.
   - **`## Session` blocks:** keep the **3 newest across all files**; tag each
     kept block with its origin slot so provenance survives
     (e.g. `## Session 2026-06-13 (gen)`). Everything older rolls to HISTORY.
4. **Fold the slot HISTORYs in.** Append each `HISTORY.<slot>.md`'s entries
   into the plain `HISTORY.md` (newest-first, dated, dedup identical lines).
5. **Write the merged plain files first, then delete the slot files** — order
   matters so a failed write never loses data:
   ```bash
   # only after RESUME.md + HISTORY.md are written and verified non-empty:
   for f in "${slot_resumes[@]}" "${slot_logs[@]}"; do rm -- "$f"; done
   ```
   If any write failed, leave **every** slot file in place and stop.
6. **Enforce the budget** on the merged trunk exactly as in §3 step 6 (≤3
   `## Session` blocks, ~250 lines, ~14 KB; overflow → HISTORY).
7. **Tell the user:**
   `Merged <N> slot(s) into RESUME.md (+ HISTORY). Slot files removed — safe to start slotless.`

Idempotent: a second run finds no slot files and no-ops. Re-running after a slot
session checkpoints again simply folds that one in too.

---

## 6. `--final` — the `.ccage-session-done` completion marker

**The marker is refused while work is in flight** (`checkpoint-init.sh mark-done`, after the end-of-work audit;
`scripts/live_jobs_audit.py`, added 2026-12-01): a submit command still running on this machine, or a queued or
running job of this project (Isambard by the submission gate's ledger, local Slurm by its `project:` job name; sources
in `~/.claude/config/live_jobs_audit.json`) that no live `ccage-watch` names. Each refusal names its remedy: wait for
the job id, write it into RESUME and arm a watcher on it. An unreadable queue is logged as unchecked, never refused.

`/clear` wipes the conversation, so an in-memory "we're done" flag can't survive
to tell background helpers to stop. `.ccage-session-done` is that flag made
durable: a small file at the project root, written **only** by `/checkpoint
--final`, that two helpers poll:

- **`/keepwarm`** checks it on every scheduled wake and self-stops when it's
  present — so an away-loop that's still pinging quits once the work is finished.
- **`ccage-auto`** (ccage's autonomous context manager; present only where the
  command is on PATH) checks it each poll and stands
  down — stops its checkpoint→clear→resume loop instead of running all night after
  the task is actually complete.

**Why a plain checkpoint must clear it (§3 step 8).** Where `ccage-auto` is used, it drives ordinary
`/checkpoint` calls as *maintenance* (save RESUME, then `/clear`, then keep
working) — those are **not** "done." If a stale marker lingered, the very next
maintenance checkpoint would look terminal and everything would stop early. So the
rule is strict: **`--final` writes the marker; every other checkpoint clears it;
the SessionStart hook clears it on a genuinely new session.** The marker is present
if and only if the last checkpoint was a `--final`.

You never write or delete this file by hand — §3 step 8 calls
`checkpoint-init.sh mark-done` / `clear-done`, which also keeps it out of git. It
is slot-scoped like RESUME (`.ccage-session-done.<slot>` under `CCAGE_SLOT`), so
finishing one session does not close another one open in the same folder.

**A message from the owner after `--final` withdraws the mark** (`ccage-auto` removes the file and the session stays
open): it is new work. When that is done, run `/checkpoint --final` again.

**When only jobs are left**, the session waits for them for 3 hours, or for as long as the owner said for this session
(`ccage-auto --set wait_hours=8`; only at their word). It closes at once only when every job is known to end later than
that. The Stop guard and `ccage-auto` say when it is time: do not close earlier because an end is not known.

**When to reach for `--final`:** the session's actual task is done and you're
winding down — the human is wrapping up for the day, or an autonomous `ccage-auto`
run (where installed) has finished its objective. Not for routine mid-work saves (that's plain
`/checkpoint`), and not merely because you're about to `/clear` to free context
(that's also plain — you're continuing). Pair with `--tidy` (`--final --tidy`) at a
true end-of-day.

---

## Rules for everything this skill writes

- **No AI / tool provenance.** RESUME, HISTORY, memory notes, and exclude
  entries are authored **as the repo owner**. Never mention AI, assistants,
  agents, "generated with", or co-authoring anywhere.
- **Never overwrite blindly.** Bootstrap only creates absent files; checkpoint
  merges, preserving carried state.
- **Slot-scoped paths always** (§0). Plain `RESUME.md`/`HISTORY.md` when
  `CCAGE_SLOT` is unset.
- **Lean is the point.** RESUME is injected into context on every session start;
  every line costs tokens on every start. When in doubt, move detail to HISTORY.
- **The skill pins `effort: medium`; don't also toggle `/effort` for a
  checkpoint.** Get speed and cost from fewer round-trips and deferred archival
  as well — a vague checkpoint just moves the cost to a more expensive
  re-discovery on resume.
- **Rebuild-on-resume state** lives only in `### Live jobs & tasks`: the task list
  and any background jobs/Monitors (all wiped by `/clear`). Record active tasks +
  per-job rearm commands; omit when empty; never dump a long backlog.

# What to look for in this repository

ccage is shell and Python that wraps Claude Code: a wrapper function, a watcher (`bin/ccage-auto`) and hooks that run at every session start, command or turn end. It is installed in many projects at once, on Linux and macOS, so a fault reaches all of them.

## Report first

- **A change that reaches further than its reason.** For each new setting, hook or default, ask who gets it: every launch mode (with and without bypassed permissions, watched and unwatched, resumed, headless), every project, every platform. A change argued for one mode and applied to all of them is a blocker.
- **A guard that fails open or blocks everything.** What does it do when its own check crashes, its file is missing, a tool it calls is absent, or its input is malformed?
- **A session start that can be delayed, stopped or garbled.** Every external call needs a time limit that works on stock macOS too, where `timeout` and `jq` are missing and `bash` is 3.2 with BSD `date` and `sed`.
- **Values a user can set.** Try 0, empty, a leading zero, text, and a path with spaces. Anything printed for a user to paste must survive a path with spaces.
- **Lost data:** RESUME, DECISIONS, HISTORY, settings files and transcripts are never overwritten or shortened by accident.
- **A private name, path or value** in a tracked file. This repository is public.

## Then

- A claim in `CHANGELOG.md`, `README.md`, `docs/FEATURES.md` or a comment that the code does not do, or that a test is said to cover and does not.
- The two price tables (`share/claude-isolation.sh`, `share/ccage-handoff.sh`) giving different answers, or a model id matching an older model's pattern.
- A test that cannot fail, that calls the machine's real `claude`, or that depends on how busy the machine is.

## How

- Confirm each finding by running it or by the exact line, and give the input that goes wrong. Leave out what you could not confirm.
- No style remarks: the linter covers those. At most five minor findings.
- Skip `tests/bats/` and `tests/fixtures/`.

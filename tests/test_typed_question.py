"""When a reply puts something to the owner (lib/ccage_typed.py question_to_owner): by its words anywhere, or by where the
question stands, whatever its words. The replies are shapes of November and December 2026; 1,147 like the
first group went unread in a month, and 23 waits of over half an hour with them."""
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
import ccage_typed as t


@pytest.mark.parametrize("reply, asked", [
    ("The fix is tested.\n\nRelease this one-line fix now? I recommend yes: it is one word.", "Release this one-line fix now?"),
    ("Both are ready.\n\n1. Keep the api at 1 vCPU?\n2. Push the backend to GitHub?", "Keep the api at 1 vCPU?"),
    ("**Is that clear?** Next comes step 2.", "Is that clear?"),
    ("So the length is wrong.\n\nIs that clear?\n\nOpen items:\n- [running cold-read] The read of the page.", "Is that clear?"),
    ("Is this clear?\n\n**Gap check:**\n- Stale: none.\n\nDropped: nothing.", "Is this clear?"),
    ("Is that clear?\n\nDesign check:\n- Size: one run.", "Is that clear?"),
    ("Fixed.\n\n## Gap check\n- Stale: none.\n\nRelease it now, or wait for the Mac test?", "Release it now, or wait for the Mac test?"),
    ("Open items are closed first.\n\nIs that clear?\n\nGap check:\n- Stale: none.", "Is that clear?"),
    ("## Open items\n- [running 41] Does it hold?\n- [owner] Go with (a), at 3.5 hours?\n\nThe run ends at nine.",
     "[owner] Go with (a), at 3.5 hours?"),
    ("#42 is merged. Shall I delete the branch?", "Shall I delete the branch?"),
    ("The sweep [running 4528] goes on. Shall I post now?", "Shall I post now?"),
    ("- [owner] Stop the job that shows [running 41]? I recommend yes.", "[owner] Stop the job that shows [running 41]?"),
    ("Ship the fix to the stop hook now? I recommend yes.", "Ship the fix to the stop hook now?"),
    ("Which one next?\n1. The loader\n2. The cache", "Which one next?"),
    ("0.96: [owner] Move read 1 (recommended)?\n\nThe run ends at nine.", "0.96: [owner] Move read 1 (recommended)?"),
    ("What comes next?\n1. I'd take the loader.", "What comes next?"),
    ("Release it now? Yes, I recommend it: the tests pass.", "Release it now?"),
    ("The fix is tested.\n\nRelease it? It works.", "Release it?"),
    ("What is its name? Where does it run?", "What is its name?"),
    ("- [owner] What to keep? About 12 GB is left.", "[owner] What to keep?"),
    ("Both are ready.\n\nPost them?\n\n```\npost --all\n```", "Post them?"),
    ("Let me know which one you want.\n\nBoth are ready.", "Let me know"),
    ("Shall I post it? Meanwhile the run goes on.\n\nIt ends at nine.", "Shall I post it?"),      # by its words, anywhere
])
def test_a_question_to_the_owner(reply, asked):
    assert t.question_to_owner(reply) == asked


def test_the_stop_guards_question_is_the_closing_one():
    assert t.closing_question("What do you want done with the reviews? Each one is checked.") == "What do you want done with the reviews?"
    assert t.closing_question("Shall I post it? Meanwhile the run goes on.\n\nIt ends at nine.") == ""


@pytest.mark.parametrize("reply", [
    "Why did it fail? The disk was full.\n\nIt is fixed.",                          # answered on the way
    "Why did it fail? The disk was full.",
    "Is the loader the cause? Yes, it ran on one core.",
    "Did the run pass? It did. The next one starts now.",
    "The stop hook now also matches let me know and please confirm.",
    "**What changed?**\n- the loader\n- the cache",
    "Did it hold? See the table.\n\n| run | result |\n|---|---|\n| 1 | ok |",     # closes on the table, not on this
    "Fixed.\n\n- [running 4528] Is the loss real?\n- [closed] Does it hold?\n- [batch 3] Is it fast?\n- [investigating] Is it safe?",
    "Fixed. Sources:\n- [Are full rescans needed? (issue 5357)](https://example.org/5357)",
    "| Step | Should you do it? |\n|---|---|\n| 1 | yes |",
    "Fixed.\n\n## What should a head read?",
    "Fixed. The page asks \"is that clear?\" at its end.",
    "Fixed.\n\n> Release it now?",
    "Fixed.\n\nThe note: [your page](obsidian://open?vault=notes&file=page)",
])
def test_not_a_question_to_the_owner(reply):
    assert t.question_to_owner(reply) == ""

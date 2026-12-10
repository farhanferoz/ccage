"""What counts as the owner asking for --final (lib/ccage_typed.py owner_asked_final): the rule behind
checkpoint-init.sh mark-done's exemption. Doubt refuses: a session must never write the done-marker over an
owner who only mentioned a final checkpoint or said not to."""
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
import ccage_typed as t  # noqa: E402

SLASH = "<command-message>checkpoint</command-message>\n<command-name>/checkpoint</command-name>\n<command-args>{}</command-args>"


@pytest.mark.parametrize("content, asked", [
    ("Can you do checkpoint final?", True),                      # the owner's words, 2026-12-10
    ("final checkpoint please", True),                           # reverse order
    ("Checkpoint --final", True),                                # the flag, capitalised
    ("Could you please run the final checkpoint", True),
    ("Okay, do the final checkpoint now", True),
    ([{"type": "text", "text": "Can you do the final checkpoint?"}], True),   # text blocks (a row with an image)
    (SLASH.format("final"), True), (SLASH.format("--final --tidy"), True),
    (SLASH.format("tidy"), False),
    ("Can you do checkpoint and then the final report?", False), # three words between: past the limit
    ("can you checkpoint? the final table is wrong", False),     # across a sentence's end
    ("can you do checkpoints finally", False),                   # word boundaries
    # each negation case also carries a request cue, so only the negation rule can refuse it
    ("Please don't do the final checkpoint", False), ("Please don\u2019t do the final checkpoint", False),
    ("Please dont do the final checkpoint", False), ("can you do checkpoint final? not yet", False),
    ("checkpoint final, but wait for the jobs", False), ("final checkpoint later please", False),
    ("can you do checkpoint final after the jobs finish", False), ("please checkpoint final, still waiting on CI", False),
    ("can you do checkpoint final tomorrow", False), ("can you do the final checkpoint until I say", False),
    ("what does checkpoint --final do?", False),                 # a question about it, not an ask
    ("is the final checkpoint done?", False),
    ("Final checkpoint looks wrong", False), ("Final checkpoint done?", False),         # start with the words
    ("Could you check whether the final checkpoint ran?", False),                      # polite, but not the ask
    ("Can you explain what checkpoint --final writes?", False),
    ("Can you look at the logs? The final checkpoint seems off.", False),              # cue and words apart
    ("Thanks. Can you do checkpoint final?", True),                                    # the ask as one sentence
    ("> can you do checkpoint final?\nthis is what the bot said", False),   # quoted text
    ("can you do checkpoint final? " + "x" * 400, False),        # a long message, not a one-line ask
    ("", False), (None, False),
])
def test_owner_asked_final(content, asked):
    assert t.owner_asked_final({"type": "user", "message": {"role": "user", "content": content}}) is asked

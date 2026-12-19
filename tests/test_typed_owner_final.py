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
    ("Okay, in that case, can you do checkpoint final and close the session?", True),   # refused 2026-12-18
    ("But this makes no sense. I asked you to do checkpoint final. Why isn't it happening?", True),
    ("final checkpoint please", True),                           # reverse order
    ("Checkpoint --final", True), ("checkpoint -final", False),  # the flag, capitalised; one dash is not it
    ("Could you please run the final checkpoint", True),
    ("Okay, do the final checkpoint now", True),
    ([{"type": "text", "text": "Can you do the final checkpoint?"}], True),   # text blocks (a row with an image)
    (SLASH.format("final"), True), (SLASH.format("--final --tidy"), True),
    (SLASH.format("tidy"), False),
    ("Can you do checkpoint and then the final report?", False), # other words in the phrase
    ("can you checkpoint? the final table is wrong", False),     # across a sentence's end
    ("can you do checkpoints finally", False),                   # word boundaries
    # a negation or a deferral adds words the request grammar has no place for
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
    ("Thanks. Can you do checkpoint final?", True),                                    # words around the ask are fine
    ("Can you do checkpoint final? Once CI is green.", False),                         # a condition in a second sentence
    ("Final checkpoint?", True), ("Checkpoint final?", True),                          # the bare ask
    ('"Do the final checkpoint."', False),                                             # in quote marks
    ('the bot wrote:\n"Do the final checkpoint."\nwhat does that mean', False),
    ("Right, do the final checkpoint", True),                                          # any lead
    ("> can you do checkpoint final?\nthis is what the bot said", False),   # quoted text
    ("can you do checkpoint final? " + "x" * 400, True),         # more words after the ask
    ("Hold off on the final checkpoint", False), ("Do not do checkpoint final", False),
    ("Why isn't the final checkpoint marking the session done?", False),         # a question about it
    ("", False), (None, False),
])
def test_owner_asked_final(content, asked):
    assert t.owner_asked_final({"type": "user", "message": {"role": "user", "content": content}}) is asked
    # the same words sent while the session was working (2026-12-19: the owner's request was not seen there)
    assert t.owner_asked_final({"type": "attachment", "attachment": {"type": "queued_command", "prompt": content}}) is asked

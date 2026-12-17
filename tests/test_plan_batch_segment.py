"""The status line's batch segment (share/hooks/lib/plan_docs.sh plan_batch_segment / plan_status_segment)."""

import subprocess
from pathlib import Path

LIB = Path(__file__).resolve().parents[1] / "share" / "hooks" / "lib" / "plan_docs.sh"


def _segment(tmp_path: Path, plan: str) -> str:
    (tmp_path / "plan.md").write_text(plan)
    (tmp_path / "RESUME.md").write_text("## State\n\n### Plan\n- plan.md (live)\n")
    out = subprocess.run(
        ["bash", "-c", f'. "{LIB}"; plan_status_segment "$1/RESUME.md" "$1"', "_", str(tmp_path)],
        capture_output=True, text=True, check=True,
    )
    return out.stdout.strip()


ITEMS = "- [x] 0.95 cleanup\n- [ ] 0.97 nas\n- [x] 0.96 organise\n- [ ] 0.90 comment\n- [ ] 0.91 screen\n"


def test_current_batch_is_first_without_done_in_its_head(tmp_path: Path) -> None:
    # A lettered batch, an item's own "(DONE)" and a colon-free quote later in the line.
    plan = ("- Batch C, cleanup (owner: 'go'): 0.95 (DONE), 0.97 at 1.5 degree, 0.96.\n"
            "- Batch 1 note, a remark: 0.90.\n- Batch 0, coherence: 0.90, 0.91.\n" + ITEMS)
    assert _segment(tmp_path, plan) == "Batch C: 1 of 3 open (0.97) | 1 batches after"


def test_done_in_head_moves_on_and_all_done_says_so(tmp_path: Path) -> None:
    plan = "- Batch C DONE, cleanup: 0.95, 0.96.\n- Batch 0, coherence: 0.90, 0.91.\n" + ITEMS
    assert _segment(tmp_path, plan) == "Batch 0: 2 of 2 open (0.90, 0.91) | 0 batches after"
    plan = "- Batch C DONE, cleanup: 0.95.\n" + ITEMS
    assert _segment(tmp_path, plan) == "batches: all 1 DONE"


def test_plan_without_batches_keeps_the_box_count(tmp_path: Path) -> None:
    assert _segment(tmp_path, ITEMS) == "plan 3 open / 5 (1 docs, 0 finished)"

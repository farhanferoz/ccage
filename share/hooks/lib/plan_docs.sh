# shellcheck shell=bash
# Plan-doc discovery and checkbox counting, shared by hooks/resume_autoload.sh (session start)
# and statusline-command.sh (the live status line), so the two can never disagree about what a
# project's plan is or how much of it is open. Source it; it defines functions only.

# plan_doc_paths RESUME BASE
#   Every `.md` path named in RESUME's `### Plan` section that exists on disk, one per line, in
#   listing order, de-duplicated. `~/` expands to $HOME; a relative path resolves against BASE.
#   No cap here: callers that cap must announce what they drop (resume_autoload does).
plan_doc_paths() {
    local resume="$1" base="$2" ref cand
    [ -f "$resume" ] || return 0
    awk '
            /^###[[:space:]]+Plan[[:space:]]*$/ { inplan=1; next }
            inplan && /^##/                     { inplan=0 }
            inplan
        ' "$resume" 2>/dev/null \
        | grep -oE '[~/A-Za-z0-9._-][A-Za-z0-9._/~-]*\.md' 2>/dev/null \
        | awk '!seen[$0]++' \
        | while IFS= read -r ref; do
            # shellcheck disable=SC2088  # the "~/" pattern matches literal text from RESUME
            case "$ref" in
                "~/"*) cand="$HOME/${ref#\~/}" ;;
                /*)    cand="$ref" ;;
                *)     cand="$base/$ref" ;;
            esac
            [ -f "$cand" ] && printf '%s\n' "$cand"
        done
}

# plan_box_counts DOC
#   Prints "OPEN DONE VAGUE": open `- [ ]` items, done `- [x]` items, and open items that name
#   no file (no backtick and no `/`), i.e. whose write set is unstated.
plan_box_counts() {
    local doc="$1" open_n done_n vague
    open_n="$(grep -cE '^[[:space:]]*[-*][[:space:]]+\[[[:space:]]\]' "$doc" 2>/dev/null || true)"
    done_n="$(grep -cE '^[[:space:]]*[-*][[:space:]]+\[[xX]\]' "$doc" 2>/dev/null || true)"
    vague="$(grep -E '^[[:space:]]*[-*][[:space:]]+\[[[:space:]]\]' "$doc" 2>/dev/null \
        | grep -cvE '`|/' 2>/dev/null || true)"
    printf '%s %s %s\n' "${open_n:-0}" "${done_n:-0}" "${vague:-0}"
}

# plan_open_unchecked DOC
#   Prints the ID (first word after the box) of every open `- [ ]` item that carries no
#   ` — done when: `command`` check, one per line: items nothing can verify (plan contract,
#   lib/ccage_plan.py).
plan_open_unchecked() {
    # shellcheck disable=SC2016  # literal backticks are the pattern
    grep -E '^[[:space:]]*[-*][[:space:]]+\[[[:space:]]\]' "$1" 2>/dev/null \
        | grep -vE ' — done when: `[^`]+`[[:space:]]*$' \
        | sed -E 's/^[[:space:]]*[-*][[:space:]]+\[[[:space:]]\][[:space:]]+([^[:space:]]+).*/\1/'
}

# plan_ticked_missing DOC
#   Prints, one per line, every path-looking backticked token on a DONE (`- [x]`) line that does
#   not exist on disk: a tick whose deliverable is absent. A token is path-looking when it starts
#   with `/`, `~/` or `./`, or contains `/` and ends in an extension. Relative paths resolve
#   against DOC's git root (its own directory when not in a repo); `~` expands to $HOME.
plan_ticked_missing() {
    local doc="$1" root tok p
    [ -f "$doc" ] || return 0
    root="$(git -C "$(dirname "$doc")" rev-parse --show-toplevel 2>/dev/null)" || root="$(dirname "$doc")"
    # shellcheck disable=SC2016  # literal backticks are the pattern
    grep -E '^[[:space:]]*[-*][[:space:]]+\[[xX]\]' "$doc" 2>/dev/null \
        | grep -oE '`[^`]+`' \
        | tr -d '`' \
        | while IFS= read -r tok; do
            # shellcheck disable=SC2088  # "~/" matches literal text from the plan; no expansion intended
            case "$tok" in
                *[[:space:]]*) continue ;;
                /*|"~/"*|./*) ;;
                */*.[A-Za-z0-9]*) ;;
                *) continue ;;
            esac
            # shellcheck disable=SC2088
            case "$tok" in
                "~/"*) p="$HOME/${tok#\~/}" ;;
                /*)    p="$tok" ;;
                *)     p="$root/$tok" ;;
            esac
            [ -e "$p" ] || printf '%s\n' "$tok"
        done
}

# _plan_keep_live
#   Filter: reads relative .md paths on stdin, prints the ones that are plans (name rule in
#   plan_live_files) outside archive/ and records/ folders and hold an open box. One grep over
#   every candidate, not one per file. Run from the directory the paths are relative to.
_plan_keep_live() {
    grep -iE '(^|/)plan(s|ning)?/|(^|[/_.-])plan(s|ning)?([^/[:alpha:]][^/]*)?\.md$' \
        | grep -viE '(^|/)(archive|archived|records?)/' \
        | xargs -r -d '\n' grep -lE '^[[:space:]]*[-*][[:space:]]+\[[[:space:]]\]' -- 2>/dev/null
}

# plan_live_files BASE
#   Every markdown plan under BASE that still holds an open `- [ ]` box, one path per line
#   (BASE/relative). A plan is a file in a plan/, plans/ or planning/ folder, or whose name has
#   the word "plan", "plans" or "planning" (coverage-plan-2026.md, X_PLAN.md; not explanation.md
#   or plant-care.md). Files under archive/ or records/ folders are left out: that is where
#   superseded plans go (the programme-plan skill). The git-tracked files are read first; when
#   they hold no live plan, the files on disk are (find, pruned of CCAGE_PLAN_FIND_PRUNE folders,
#   at most CCAGE_PLAN_FIND_MAXDEPTH deep, for at most CCAGE_PLAN_FIND_TIMEOUT_S seconds), because
#   a project that keeps its plans out of git (notes/ in .git/info/exclude) is otherwise seen as
#   having none. Measured 2026-11-21: git-tracked 0 live plans here, on disk 15.
plan_live_files() {
    local base="$1" prune depth secs live rel d
    prune="${CCAGE_PLAN_FIND_PRUNE:-.git .venv venv node_modules __pycache__ site-packages .tox outputs}"
    depth="${CCAGE_PLAN_FIND_MAXDEPTH:-8}"
    secs="${CCAGE_PLAN_FIND_TIMEOUT_S:-2}"
    # quotePath off keeps non-ASCII names plain
    live="$(cd "$base" 2>/dev/null && git -c core.quotePath=false ls-files -- '*.md' 2>/dev/null | _plan_keep_live)"
    if [ -z "$live" ] && [ -d "$base" ]; then
        local prune_args=()
        for d in $prune; do prune_args+=(-name "$d" -prune -o); done
        local runner=()
        command -v timeout >/dev/null 2>&1 && runner=(timeout "$secs")
        live="$(cd "$base" && ${runner[@]+"${runner[@]}"} find . -maxdepth "$depth" ${prune_args[@]+"${prune_args[@]}"} -type f -name '*.md' -print 2>/dev/null \
            | sed 's|^\./||' | _plan_keep_live)"
    fi
    printf '%s\n' "$live" | while IFS= read -r rel; do
        [ -n "$rel" ] && printf '%s/%s\n' "$base" "$rel"
    done
}

# plan_status_counts RESUME BASE
#   Prints "OPEN TOTAL DOCS FINISHED" over EVERY document RESUME's `### Plan` names (no cap: the
#   cap on the read-first directive is not a cap on counting): open boxes, all boxes, documents
#   found on disk, and documents that are finished (no open box, at least one box).
plan_status_counts() {
    local resume="$1" base="$2" doc o d open_t=0 done_t=0 docs=0 finished=0
    while IFS= read -r doc; do
        [ -n "$doc" ] || continue
        read -r o d _ <<<"$(plan_box_counts "$doc")"
        open_t=$((open_t + o)); done_t=$((done_t + d)); docs=$((docs + 1))
        [ "$o" -eq 0 ] && [ "$d" -gt 0 ] && finished=$((finished + 1))
    done <<<"$(plan_doc_paths "$resume" "$base")"
    printf '%s %s %s %s\n' "$open_t" "$((open_t + done_t))" "$docs" "$finished"
}

# plan_batch_lines DOC
#   A pile's batch lines, in order: `- Batch <N or letter>, <name>: <items>` (programme-plan skill,
#   'Piles and batches'). Lettered batches count too: 17 Dec 2026 the work list's live 'Batch C' was
#   skipped by a digits-only match, and session start named Batch 0 as current while C was in hand.
plan_batch_lines() {
    grep -E '^- Batch [0-9A-Z]+( DONE)?[,:]' "$1" 2>/dev/null
}

# plan_batch_current_index DOC
#   1-based index, among plan_batch_lines, of the first batch not finished; empty when all are.
#   Finished = DONE in the line's head, before its first ':' ("- Batch C DONE, cleanup: ..."):
#   an item's own "(DONE)" further along the line does not finish the batch (17 Dec 2026, Batch C's
#   line held "0.95 (DONE)" and a whole-line match skipped the batch in hand).
plan_batch_current_index() {
    plan_batch_lines "$1" | awk '{ head = $0; sub(/:.*/, "", head); if (head !~ /DONE/) { print NR; exit } }'
}

# plan_batch_segment DOC
#   "Batch C: 1 of 3 open (0.97) | 6 batches after" for the first batch line not marked DONE; its
#   items are the ids in the line that are checkbox items of DOC (`- [ ] <id>` / `- [x] <id>`).
#   Prints nothing when DOC has no batch lines; "batches: all N DONE" when every one is marked.
#   Owner 17 Dec 2026, of the old segment: "It shows 19 open of 206 ... This is ridiculous."
plan_batch_segment() {
    local doc="$1" batches current n_all idx name ids id open_ids="" n_items=0 n_open=0
    batches="$(plan_batch_lines "$doc")"
    [ -n "$batches" ] || return 0
    n_all="$(printf '%s\n' "$batches" | wc -l | tr -d ' ')"
    idx="$(plan_batch_current_index "$doc")"
    if [ -z "$idx" ]; then printf 'batches: all %s DONE\n' "$n_all"; return 0; fi
    current="$(printf '%s\n' "$batches" | sed -n "${idx}p")"
    name="$(printf '%s' "$current" | sed -E 's/^- (Batch [0-9A-Z]+).*/\1/')"
    ids="$(printf '%s' "$current" | grep -oE '(^|[^0-9.])[0-9]+\.[0-9]+' | grep -oE '[0-9]+\.[0-9]+' | awk '!seen[$0]++')"
    for id in $ids; do
        if grep -qE "^- \[ \] ${id//./\\.} " "$doc"; then
            n_items=$((n_items + 1)); n_open=$((n_open + 1)); open_ids="${open_ids:+$open_ids, }$id"
        elif grep -qE "^- \[[xX]\] ${id//./\\.} " "$doc"; then
            n_items=$((n_items + 1))
        fi
    done
    printf '%s: %s of %s open%s | %s batches after\n' "$name" "$n_open" "$n_items" \
        "${open_ids:+ ($open_ids)}" "$((n_all - idx))"
}

# plan_status_segment RESUME BASE
#   The status line's plan segment. The current batch of the first listed document that holds a
#   pile (plan_batch_segment); otherwise open items first: "plan 42 open / 102 (10 docs, 2 finished)".
#   "plan: no checkboxes to count" when documents are listed but none carries a box; nothing when
#   no listed document exists. (Open first, as session start reads "N of M items OPEN"; the older
#   segment showed DONE/TOTAL over the first five documents and was read as the open count.)
plan_status_segment() {
    local open_t total docs finished doc seg
    while IFS= read -r doc; do
        [ -n "$doc" ] || continue
        seg="$(plan_batch_segment "$doc")"
        if [ -n "$seg" ]; then printf '%s\n' "$seg"; return 0; fi
    done <<<"$(plan_doc_paths "$1" "$2")"
    read -r open_t total docs finished <<<"$(plan_status_counts "$1" "$2")"
    if [ "$total" -gt 0 ]; then
        printf 'plan %s open / %s (%s docs, %s finished)\n' "$open_t" "$total" "$docs" "$finished"
    elif [ "$docs" -gt 0 ]; then
        printf 'plan: no checkboxes to count\n'
    fi
}

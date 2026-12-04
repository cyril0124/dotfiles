---
name: show-diff
description: Preview a proposed solution as a readable diff before applying changes.
disable-model-invocation: true
---

# Show Diff

Preview a concrete patch; leave project files and the Git index untouched, including delegated work.

## Workflow

1. Read source, project instructions, and existing changes. Before drafting or revising, snapshot each target's digest (or absence) and index entry. Preserve working-tree edits. If blocked, ask one focused question; if no change is needed, show evidence without a diff.
2. Draft the complete unified diff in memory, covering in-scope files, imports, call sites, config, and regression tests. Use read-only inspection; check paths, removed/context lines, hunk ranges, and counts against the baseline.
3. Number hunks `h1`, `h2`, … in patch order. Select inline hunks using the limits below; save omitted content and list omissions.
4. Recheck snapshots; report changes, checks, and whether the proposal ran. Baseline checks validate only the baseline.

## Patch and display

- Use independently applicable patches: three context lines, `--- a/<path>` / `+++ b/<path>`, accurate `@@` ranges, `/dev/null` for additions/deletions, explicit renames and binary changes.
- At ≤2 files and ≤20 changed lines, show every hunk. Otherwise show up to three, prioritizing wider impact: fix mechanism; authentication/security/crypto/migration/money; public interfaces/defaults/formats; deletions/removed checks. Flag omitted correctness risks.
- For hunks over 40 lines, display one context line and label `non-applicable excerpt`.
- If anything is omitted or excerpted, save the complete patch outside the checkout as `$PREVIEW_DIR/proposed.patch`; complete inline patches need no artifact. Create the directory with:

```bash
PREVIEW_DIR="$(mktemp -d "${TMPDIR:-/tmp}/show-diff-XXXXXXXX")"
```

If no external directory is writable, label `unbacked`, send complete hunks across messages in risk order, and list unsent hunks.

## Response

Use the user's language for headings and explanations.

1. Lead with the unapplied diff or a one-sentence fix; include hunk IDs, file count, and `+added/-removed`.
2. Show fenced `diff` blocks in patch order, each labeled with hunk ID, repository-relative path, and starting line if known. Copy verbatim except marked excerpts; explain only mechanisms, trade-offs, or non-obvious behavior beside the hunk.
3. List omitted hunks by ID, path, and one-line change; group mechanical repeats. Omit this list when none are omitted.
4. For omissions/excerpts, summarize behavior in patch order: `<path> — <change> (<+added/-removed>)`. Group mechanical repeats by file; keep hunk IDs and validation separate.
5. Report validation and whether project files/index stayed unchanged; then show the checkpoint line, with the saved patch path directly below it if an artifact was saved.

## Checkpoint

Apply the complete proposal only with explicit authorization; preview-then-apply requests authorize both. Hunk requests remain previews.

| Control | Action |
|---|---|
| `expand <hN> ...` | Show selected complete hunks verbatim from artifact/conversation, with usual headings. |
| `full` | Show the complete patch with usual headings. |
| `revise` | Resnapshot, revise, refresh artifact if needed, renumber, and preview. |
| `ask` | Answer from proposal/local evidence. If the answer changes the solution, name the affected hunk and preserve the proposal. |
| `apply` | Inspect current source, apply the whole proposal including artifact-only changes, and report changes/validation. |

Close each preview with this exact line unless the user asks to omit it; authorization is still required:

`Confirm: apply? (apply / revise / ask / full / expand <hN>)`

If `$PREVIEW_DIR/proposed.patch` was saved, show its path directly below the `Confirm` line (or at the end if `Confirm` is omitted).

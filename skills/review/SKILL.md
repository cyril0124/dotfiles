---
name: review
description: Use when asked to review code, diffs, documents, plans, or pasted content.
disable-model-invocation: true
---

# Review

Read-only: never edit files or mutate repo state. Review only user-specified content; findings evidence-based, actionable, concise.

## Workflow

1. Identify review target: diff, file, pasted content, document, plan. Record contents + in-scope items not reviewed (binary, generated, lock file, vendored, oversized) + reason each.
2. Gather context before judging: read surrounding code, direct callers/definitions, tests, and applicable `AGENTS.md`, `CLAUDE.md`, or `REVIEW.md` rules. Context informs judgment; never report issues outside the review target.
3. Inspect for real issues only; never invent findings to fill the report.
   - Code / diffs: trace every value introduced across a boundary (event, message, command, enum variant, config key, IPC payload, queue item) to its consuming dispatch point (switch, router, handler registry, filter chain); silent drop or no-op = issue.
   - Documents / plans: check internal contradictions, missing failure or rollback paths, unstated prerequisites, and broken step-to-step handoffs.
4. Admit a candidate issue only when it passes every applicable gate below. Drop any candidate that fails one, even when it looks real.
   - Concrete impact: name the specific affected code path, failure mode, or concrete readability/maintenance cost (for `Minor`). No speculation.
   - Actionable: a discrete fix exists, or (for `Critical`/`Major` with no safe single patch) the required decision is concrete; never "consider improving X".
   - Unintentional: not a deliberate design choice.
   - In scope: present in the reviewed content; for diffs/patches, introduced or broken by the change (pre-existing issues out of scope).
   - No unstated assumptions: none about the codebase or the author's intent.
   - Proportionate rigor: fix does not demand rigor absent elsewhere in the codebase.
5. Verify each surviving candidate before writing the report: re-read the exact target lines and surrounding context in the current turn and try to falsify the claim (existing guards, caller constraints, tests, intent comments). Drop any finding whose trigger scenario or freshly read quote cannot be confirmed.
6. Severity by impact:
   - `Critical`: security risk, data loss, crash, broken core behavior, production-blocking failure.
   - `Major`: real bug, incorrect behavior, significant maintainability risk, meaningful performance issue.
   - `Minor`: small correctness edge case, naming, readability, style, low-risk maintainability issue.
7. Every issue: exact evidence from freshly read visible content, file path + line number when available. Diff or patch: cited line range must intersect a changed hunk.
8. Smallest focused fix per issue: unified diff for code; rewrite or added text for docs, plans, pasted prose. No safe fix → say why, omit fake patch.
9. Explanations in the user's language; identifiers, code, diffs in original language.

## Large Reviews

Too big for one high-quality pass → read-only subagents review separate files or independent sections. Subagent findings advisory only: main agent dedupes them, verifies evidence, sets final severity, writes final report in the output format below.

## Output Format

Issues exist → reviewed content summary first, then this format per issue. ID each issue sequentially: `R-001`, `R-002`, ... (zero-padded, report order). Every issue must have an ID.

````md
**Reviewed Content Summary**
<what the reviewed code or content does, in a concise plain-language summary.>

**Coverage:** <what was reviewed, then every item in scope that was not reviewed as `path (reason)`; write `none` when nothing was skipped.>

### R-001 <Critical|Major|Minor>: <short title> (`path/to/file.ext:<line>`)

#### Problem
<technical problem description + concrete trigger input/scenario based on the evidence.>

#### Plain Explanation
<optional: include for non-obvious `Critical`/`Major` issues or when requested; explain in plain, non-jargon language.>

#### Fix
<why this fix resolves the issue.>

```diff
--- a/path/to/file.ext
+++ b/path/to/file.ext
@@ -<old_line>,<old_count> +<new_line>,<new_count> @@
-<old code>
+<new code>
```

For non-code targets, replace the diff block with a short rewrite or added text that applies the fix.

#### Evidence
<file path and line number plus the relevant original snippet; for pasted content, use a locatable section or quoted snippet.>
````

Issue entry rules:
- One minimal fix per issue; never combine unrelated fixes into one block.
- Include `path:line` in the heading when available; code diff hunks must carry line numbers in `@@`.

After all issues, end with summary table of every finding:

```md
## Summary

| ID | Severity | One-liner |
|----|----------|-----------|
| R-001 | Critical | <one-line problem> |
| R-002 | Major | <one-line problem> |
| R-003 | Minor | <one-line problem> |
```

Summary table rules:
- Include every issue, same order as IDs.
- `One-liner` = one short sentence of the problem only, in the user's language; no fix, no evidence, no path.
- Table headers stay English even when the rest of the report is not.
- No issues found → omit summary table.

No issues found (if `Coverage` lists any skipped in-scope item, replace the first line with `No issues found in reviewed scope (partial review).`):

```md
No issues found.
Reviewed Content Summary: <what the reviewed code or content does, in a concise plain-language summary.>
Reviewed: <target summary>
Coverage: <what was reviewed, then every item in scope that was not reviewed as `path (reason)`; write `none` when nothing was skipped.>
```

## Common Pitfalls

- Never report an issue without visible evidence from the reviewed content.
- Never report a style preference as an issue unless it affects readability, maintenance, or consistency.
- Never repeat one root cause across multiple severities.
- Never report issues in unrelated files or code paths outside the review target (reading them for context is fine).
- Never silently drop part of the target: every unreviewed file or section must appear in `Coverage` with its reason.
- Diff or patch: never cite a line range that does not touch a changed hunk.
- Never force a unified diff onto non-code targets; never invent approximate diffs when the fix is unsafe or unclear.

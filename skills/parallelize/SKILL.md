---
name: parallelize
description: 'Use subagents for substantial independent investigations, review lenses, or implementation tasks, or when the user explicitly requests agents, such as sub=N.'
---

# Parallelize

Main owns plan, dispatch, merge, final answer.

## Choose the execution method

- Batch independent known-file reads, targeted searches, help lookups, and small local edits with direct tools.
- Use subagents when at least two substantial independent slices each require multi-step exploration or reasoning and have a distinct deliverable, or when verbose exploration would clutter the main context.
- For explicit large-scale fan-outs or multi-stage pipelines, use the runtime's batch/workflow runner if available instead of dispatching every slice by hand.
- Explicit user requests for agents override the workload threshold. Keep assignments independent, honor any requested model or role, and cap the count to safe, useful work.

## Workflow

1. If `sub=N` is provided, parse it as a positive-integer budget (invalid → state `sub=<positive integer>` and stop). Otherwise choose the fewest agents justified by the work. Scout inline first when needed to discover concrete files, items, or interfaces before splitting.
2. Freeze shared interfaces first for edits, then split only by independent file, subsystem, hypothesis, query, or review lens.
3. Handle directly and explain when no slice qualifies: under 2 for automatic dispatch, or 0 for an explicit request.
4. Brief each agent as a fresh, isolated session: inline goal, relevant facts/constraints, exact owned scope and out-of-scope boundary, read-only vs edit permission, success check, stop condition, and concise return format. Match agent capability to the slice (read-only/search for exploration; edit-capable for implementation or deep multi-file audits).
5. Dispatch the whole batch concurrently in one round using non-blocking execution when supported, rather than blocking on one slice at a time. Track launched handles and await completion instead of busy-polling. If the runtime cannot parallelize, report it and run sequentially.
6. Monitor running slices: if an agent stalls, stops making progress, or overruns scope, inspect its status/output first, then redirect it to wrap up or terminate it rather than waiting indefinitely.
7. Merge: verify claims against actual files and diffs on disk, run combined checks for edits, dedupe and resolve conflicts by evidence, and synthesize one answer reporting agent count, slices, failures, conflicts, and verification.

## Patterns

- Review: correctness / security / performance / tests.
- Search: broad investigations across subsystems or competing hypotheses.
- Batch sweep: scout the concrete item list inline, then shard items into disjoint chunks.
- Debug/build: hypotheses, or non-overlapping files with isolated state (worktree, build dir, lockfile, git index, port, DB); run read-only audit before parallel edits.

## Failures

- Count exceeds independent slices or runtime limit → cap to that count; say why.
- Agent fails, stalls, or hits a step/turn limit → name it; inspect partial output and edits, salvage verified read-only evidence, and reconcile or revert incomplete edits.
- Conflicts → prefer paths, commands, logs, repro steps.

## Boundaries

- Exclusive write ownership: each file and shared state has at most one writer.
- Earned slices only: assign only work that advances the task, never filler slices to reach a budget.
- Synthesized output: merge findings into one structured answer rather than pasting raw agent outputs.
- Full accounting: surface every failure, truncation, missing check, and conflict explicitly.

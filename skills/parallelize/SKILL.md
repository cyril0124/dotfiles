---
name: parallelize
description: 'Use subagents for substantial independent investigations, review lenses, or implementation tasks, or when the user explicitly requests agents, such as sub=N.'
---

# Parallelize

Main owns plan, dispatch, merge, final answer.

## Choose the execution method

- Batch independent known-file reads, targeted searches, help lookups, and small local edits with direct tools.
- Use subagents when at least two substantial independent slices each require multi-step exploration or reasoning and have a distinct deliverable.
- Explicit user requests for agents override the workload threshold. Keep assignments independent and cap the count to safe, useful work.

## Workflow

1. If `sub=N` is provided, parse it as a positive-integer budget (invalid → state `sub=<positive integer>` and stop). Otherwise choose the fewest agents justified by the work.
2. Freeze shared interfaces first for edits, then split only by independent file, subsystem, hypothesis, query, or review lens.
3. Handle directly and explain when no slice qualifies: under 2 for automatic dispatch, or 0 for an explicit request.
4. Prompt each agent with inline context/rules, scope, permission, success check, and output format.
5. Dispatch all agents in one round. If runtime cannot parallelize, report it and run sequentially.
6. Merge: inspect diffs and run combined checks for edits, dedupe, resolve conflicts by evidence, and report agent count, slices, failures, conflicts, and verification.

## Patterns

- Review: correctness / security / performance / tests.
- Search: broad investigations across subsystems or competing hypotheses.
- Debug/build: hypotheses, or non-overlapping files with isolated state (worktree, build dir, lockfile, git index, port, DB).

## Failures

- Count exceeds independent slices or runtime limit → cap to that count; say why.
- Agent fails/timeouts → name it; use completed read-only evidence, and report/reconcile partial edits.
- Conflicts → prefer paths, commands, logs, repro steps.

## Do Not

- Do not edit same file/shared state from multiple agents.
- Do not create extra assignments to fill an agent count.
- Do not concatenate raw outputs.
- Do not hide failures, missing evidence, or conflicts.

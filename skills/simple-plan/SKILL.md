---
name: simple-plan
description: 'Use for implementation planning requests or planning controls: revise, ask, run, run-verify. Excludes editing this skill.'
disable-model-invocation: true
---

# Simple plan

Produce the smallest complete plan delivering the full requested outcome so the user can correct it and an agent can execute without re-deciding the core approach.

## Select the mode

Match the latest request by intent, not keywords in quotes, code, or filenames. Control words apply only to the active plan; editing this skill follows the edit request, not the checkpoint.

| Request | Action | Stop at |
|---|---|---|
| New plan | Inspect context; print complete plan. | Checkpoint. |
| `revise` | Apply changes; reprint complete plan. | Checkpoint (unless execution is explicitly authorized). |
| `ask` | Answer from active plan + local evidence; flag affected steps without silently revising. | Answer + confirmation line; no edits. |
| `run` | Execute latest complete plan. | Checklist results or blocker. |
| `run-verify` | Execute latest complete plan, then run independent verification. | Verified results or blocker. |
| No-confirmation wording | Omit confirmation line (alone, this does not authorize execution). | End of plan (unless execution is explicitly authorized). |

- `run` / `run-verify` with no complete plan: produce one and stop at checkpoint (ask if goal is also missing).
- `ask` with no plan: answer self-contained questions from available evidence; ask for the plan only if the question depends on it.
- Combined requests: honor explicit order (e.g., `revise, then run`, `answer, then implement`). Earlier authorization never overrides a newer plan-only or Q&A request. If execution intent is unclear, ask one focused question before writing files.

## Build the plan

Read-only inspection only: no file edits, dependency installs, or implementing commands.

1. **Scope:** Extract requested results, exclusions, hard constraints, and required integration (affected callers, contracts, data changes, tests, invalidated docs). Exclude speculative work.
2. **Inspect:** Read relevant code, config, tests, and layout for current behavior, shared callers, and known hot-path costs. Reuse sufficient context; verify local facts before asking.
3. **Resolve blockers:** Ask before printing a plan if evidence cannot resolve mutually exclusive choices changing architecture, scope, order, or preservation (2-4 concrete options, recommend when justified; structured questions if supported, else plain text). Put non-blocking unknowns in step `note`; missing evidence blocking an executable approach is a blocker, not a note.
4. **Sequence:** Prefer existing project patterns -> stdlib/native APIs -> installed dependencies -> minimal new code. Order by real dependencies; large goals may use phases, keeping every delivery phase in the plan.
5. **Coverage:** Map every requested outcome and preservation requirement to a step and a verifiable checklist item. Print only when zero required outcomes or blockers remain unresolved.

## Preservation requirements

- **Behavior:** Preserve related behavior unless explicitly approved (public APIs, user-visible paths, data integrity, shared callers, sibling features, tests, doc contracts). Never remove tests or weaken assertions to hide regressions; user-requested removals belong to the goal, not preservation failures.
- **Cost:** Preserve known latency, throughput, memory, I/O volume, and algorithmic complexity on touched paths. Simplicity never justifies a known regression; get explicit approval before accepting tradeoffs.
- **Hot paths:** Add a concrete performance check (complexity comparison, benchmark, profile, or measured budget). Without a direct baseline, add a pre-edit step measuring an equivalent unmodified workflow (statistic, repetition count, acceptance budget) and compare post-edit against that fixed baseline. Never invent numbers or claim measured equivalence from code inspection alone.

## Plan format

Match the user's prose language, keep the section/field order below, and stay as short as the complete goal allows. Attach assumptions, scope, and risks to affected steps instead of adding extra sections.

````markdown
## Plan

### Goal
<Full requested outcome and observable result.>

### Checklist
- [ ] <Verifiable outcome or preservation requirement; check command or pass condition; covering step.>

### Implementation Approach
<How this delivers the goal while preserving behavior and cost.>

If files are added or deleted, include a directory tree covering every added and deleted path.

```text
<Concise ASCII visual: changed surface for UI/layout/CLI; else flow, layers, or touch points.>
```

In one sentence: <Core solution in plain language.>

### Implementation Steps
1. <Action verb + concrete outcome> — `<primary inspected path (symbol/area) or proposed path>`
   - change: <Required: specific work; list secondary paths when touching multiple files>
   - today: <Optional: inspected current behavior, only when altering existing behavior/constraints>
   - verify: <Optional: step-specific milestone check or performance baseline outside Checklist>
   - note: <Optional: assumption, non-blocking unknown, risk, or sequencing constraint>
````

- **Fields:** Keep `today`, `verify`, `note` in order and omit when unneeded; keep routine/shared checks in `Checklist`.
- **Evidence:** Mark proposed paths as proposed; for unresolved locations, name the inspected parent area and state in `note` how to locate it. Never present guessed files, APIs, or commands as inspected facts. Partial evidence proves only what it shows (one seen export/test does not prove others are absent); verify absence or state the narrower known fact.
- **Checks & hygiene:** Use discovered project commands when known, else state the check and how to identify its command; include pass criteria, not just "run tests." Keep checklist items unchecked until execution supplies evidence. Omit discussion history, rejected alternatives, roadmaps, and unrelated future work.

## Checkpoint

STOP after an initial or revised plan unless the latest request explicitly authorizes execution and a complete plan exists.

End plan-only and Q&A responses with this exact line (omit only on no-confirmation wording):

`Confirm: proceed? (revise / ask / run / run-verify)`

## Execute the plan

1. **Recheck:** Re-verify touched files against the plan and work with existing user changes. Report and resolve new evidence that invalidates the approach or causes a material scope/preservation tradeoff before proceeding; resolve local details that preserve the agreed outcome during execution.
2. **Implement:** Execute in dependency order. Keep tightly coupled work on one agent; delegate only independent work with clear file/subsystem ownership, passing its steps, checklist items, and behavior/performance requirements. Main agent owns integration and full checklist coverage.
3. **Check:** Run planned checks for `run` and `run-verify`. Mark every checklist item `passed`, `failed`, or `unverified` with command or file evidence (failing check = `failed`; unavailable tool/env = `unverified`). Fix in-scope failures; report blockers instead of shrinking the goal or claiming success.
4. **Handoff:** For `run`, report outcome and checklist results; for `run-verify`, proceed to Independent verification first. Distinguish implementation completion from verified behavior and measured performance.

## Independent verification

1. **Verify:** Give a read-only verification subagent the complete plan, verbatim Checklist, actual changed-file scope, and executed check results to inspect the real diff, relevant callers, and tests, run feasible checks, and report per-item evidence plus introduced regressions. If no verifier can run, report it unavailable; never call self-review independent.
2. **Fix:** Assess findings against files and observed behavior. Fix confirmed failures and regressions (including ones omitted from the original checklist). For missing requirements, update plan and checklist explicitly and get approval for material scope changes. Disputed findings require counterevidence, not dismissal.
3. **Re-verify:** After fixes, rerun relevant checks and request fresh independent verification against the full current checklist (flagging checklist changes). Repeat while addressable confirmed failures remain; if blocked by unavailable evidence, tools, access, or a user decision, report the blocker and leave affected items `unverified` or `failed`.
4. **Report:** Report each checklist item's status with evidence. A verifier's "no issues" never turns unrun checks into passes. Complete only when all required items pass; otherwise state what remains incomplete.

---
name: readable-code
description: Use whenever writing, modifying, or reviewing code, including naming, comments, layout, and hardcoded values.
---

# Readable code

Prefer spacious, explicit, idiomatic code maintainable without history. Stay within scope. Follow repository style guidance (`CODE_STYLE.md`, `AGENTS.md`, `CONTRIBUTING.md`) on conflicts. Cite rule numbers in reviews (e.g. `violates 20`).

## Code classes

| Class | Examples | Default |
|---|---|---|
| Reusable component | library, driver, shared helper | Consolidate duplicates (11) |
| Procedural sequence | stateful ordered steps | Inline; same shape with different values is not duplication |
| Glue / generated | wiring, adapter, generated output | Fix defects only |

## Naming

1. Name the domain value, action, or unit so functions, tests, and variables stand alone without reading the body or docstring.
2. Use established domain terms; qualify existing ones for new concepts, and borrow only terms the domain already uses.
3. Name complex conditions, intermediate results, and non-obvious literals (encoded values, conversion factors); keep self-explanatory values inline.
4. Prefix names only in shared namespaces (files, exports, macros, module constants); let enclosing scope identify members, parameters, and locals.
5. Rename misleading symbols directly; use comments for design reasons and constraints.
6. Use one name per concept and parallel names for parallel operations.
7. Spell out abbreviation at first use, then short form.

## Structure

8. Expand nested ternaries, dense chains, and multi-action expressions into steps; expose state changes and failure paths; use guards to reduce nesting.
9. Give each function one responsibility; extract meaningful operations, not by line count. Inline bodies <10 lines with ≤3 parameters and <4 call sites.
10. Call primitives directly; skip helpers that only forward arguments or rename framework calls.
11. Reuse existing behavior first; consolidate only blocks changing for the same reason. Keep variants with different constants, thresholds, or messages separate; avoid flags that only merge variants.
12. Keep logic in its owning layer; isolate feature branches from shared flows, and replace repeated shape checks with a model or dispatcher. Delete branches, layers, and dead code instead of moving complexity; add abstractions only for current needs.
13. Declare purity, read-only, immutability, or async where tools check it; update callers only as required.
14. Annotate callable boundaries with concrete domain types where supported; enforce invariants explicitly rather than using casts, untyped escapes, or silent fallbacks.
15. Separate distinct operations by line and phases by blank lines; align similar branches; defer layout details to the project formatter.

## Values

16. Pass environment-, caller-, or deployment-varying values (identifiers, paths, names, colors, sizes) via arguments or configuration.
17. Reuse existing configuration surfaces; a one-off knob moves coupling without removing it.

## Comments

18. Comment only what code leaves unclear (intent, assumptions, invariants, units, trade-offs, side effects, failures, unclear phases) and one-line missing contracts. Lead with the main point, use active voice naming the actor, list multiple cases, and explain unreachable/no-op/fallthrough branches.
19. Name the scenario in test comments; for checks, state the protocol or interface fact validating them, mentioning masks, buffers, or source locations only when needed.
20. Name sections by purpose. Omit decorative markers, ordinal labels, and generated-sounding text.
21. Use digits for counts, sizes, offsets, and indexes in comments and prose.
22. Update comments to current behavior (not history), keep only reachable needed references (in-repo specs, public issues), and use one comment language per file (preserving non-English conventions).

Further reading: [PostHog’s Writing code comments](https://www.skills.sh/posthog/posthog/writing-code-comments).

## Consistency

23. Match comparable implementations: consistent forms and value representations across edited, sibling, and test files, and consistent section structure across similar files.

## Final check

Reread the diff: verify main path, reasoning, state changes, and failures are obvious; simplify or explain unclear parts. Keep increments working end to end, preserve behavior unless scoped to change, and verify by risk.

## Examples

```
Bad (too dense):
<code block>
<code block>
<code block>

Good:
<code block>

<code block>

<code block>
```

```
Bad (redundant comment):
// if A is True, then print xxx
if A:
    print(xxx)

Good:
if A:
    print(xxx)
```

---
name: minimal-change
description: Use for narrowly scoped fixes or requests for the smallest sufficient change.
---

Keep work strictly within the stated goal. Every changed line must trace to the request; when unsure whether something is in scope, leave it out.

## Workflow

1. Restate goal + narrow success check.
2. Inspect only files needed for the edit.
3. Choose smallest sufficient change: one line → local block → existing utility → abstraction only if required. Preserve existing interfaces and callers when a local edit works.
4. Edit surgically: match existing style, clean up unused leftovers your edit creates, and leave unrelated names, formatting, and pre-existing dead code unchanged.
5. Audit the diff against the goal before finishing; drop any line or file not required by the request.
6. Verify narrowly.

## 🔴 CHECKPOINT / STOP

Stop before widening scope if the change spreads beyond the request, alters an existing interface or unrelated behavior, adds a dependency, or needs a broad refactor. If asking is disallowed, report the blocker instead of widening silently.

## Failure Modes

- If a one-line fix fails → widen only to nearest local block.
- If an existing utility might fit → inspect nearby callers first.
- If verification fails outside touched code → report it as unrelated without bundling a fix.
- If you spot unrelated issues or cleanups → mention them briefly after finishing instead of editing them.
- If two minimal fixes tie → choose fewer side effects and easier rollback.

## Do Not

- Do not refactor, rename, reformat, or clean nearby code.
- Do not add unrequested tests, docs, comments, abstractions, dependencies, config, compatibility paths, or fallback layers.
- Do not touch extra files unless needed for goal or verification.
- Do not hide failures with mocks, silent fallbacks, or unrelated guards.

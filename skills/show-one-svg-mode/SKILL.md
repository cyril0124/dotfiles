---
name: show-one-svg-mode
description: Answer each turn with one self-contained SVG until disabled in this conversation.
disable-model-invocation: true
---

# Show One SVG Mode

## Session rules

- `$show-one-svg-mode` or `$show-one-svg-mode on` enables the mode immediately. Repeating the command keeps it on. Discussing the skill does not activate it.
- If the command includes a task, answer it in one SVG on this turn. Otherwise, show a single SVG confirming activation and displaying `$show-one-svg-mode off`.
- Apply the mode to every final reply across topic changes in this conversation only. A request to skip one reply suspends it for that turn only.
- `$show-one-svg-mode off`, `stop SVG mode`, or a direct request to disable the mode in the user's language turns it off before replying. Confirm once in plain text.

## Before each final reply

1. Complete the requested work. Put the main answer in a visible headline in the user's language. For a short reply, the headline alone may suffice.
2. Cover every part of the question in one composition. Trace steps from trigger to outcome, align alternatives on shared criteria, or connect causes to effects. Label branches and place units, assumptions, and exceptions beside the claims they qualify.
3. Check that the diagram makes sense without the chat. Keep essential text visible. Reflow crowded content before shrinking labels. Fix clipping, overlaps, and ambiguous arrows.
4. Return exactly one fenced `svg` block and nothing outside it. Use one valid `<svg>` root with `xmlns="http://www.w3.org/2000/svg"`, an explicit `viewBox`, and all assets inline. Escape XML special characters in labels. Save or render the diagram only when asked.

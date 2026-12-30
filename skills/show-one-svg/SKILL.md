---
name: show-one-svg
description: Explain the entire answer in one self-contained SVG, with no surrounding prose.
disable-model-invocation: true
---

# Show One SVG

Return exactly one fenced `svg` block containing one valid `<svg>` root with `xmlns="http://www.w3.org/2000/svg"` and an explicit `viewBox`. Keep all assets inline. Write nothing outside the block. Do not write files or invoke renderers unless asked.

1. Identify the main answer and every part of the user's question it must cover. State the answer in a visible headline in the user's language.
2. Build one composition around that headline. Trace a process from trigger to outcome, align alternatives on shared criteria, or connect causes to effects. Label branches and relationships where they occur.
3. Put essential context, units, assumptions, and exceptions beside the claims they qualify. Use visible text, not tooltips or metadata. If space runs short, remove repetition and reflow the layout before shrinking labels.
4. Check the diagram in isolation: can a reader identify the question, follow the explanation, and recover every requested answer without the chat? Fix missing links, clipped labels, overlaps, and ambiguous arrows before returning it.

---
name: handoff
description: Use when requesting a handoff to another agent.
---

Write a standalone handoff brief describing the current task state so a fresh agent can continue the work directly.

Verify live workspace state (`git status`, branch, uncommitted changes) before writing instead of relying on memory. Frame the document around objective state: goal, current status, key files, verification commands, key decisions, ruled-out approaches with reasons, constraints, open questions, and concrete next steps. Omit conversation traces—no chat timeline, turn-by-turn recap, or dialogue references (e.g. `as discussed`, `the user asked`, `earlier in this session`); restate conclusions and dead ends as durable facts or constraints.

Save it as `handoff-<topic-slug>.md` where `<topic-slug>` is a short kebab-case summary of the topic (e.g. `handoff-auth-refactor.md`). If a file with the same name already exists, append `-<N>` before the extension to deduplicate (e.g. `handoff-auth-refactor-1.md`, `handoff-auth-refactor-2.md`). Redact secrets, tokens, passwords, and private keys before saving.

Suggest relevant skills for the remaining work, if any.

Do not duplicate content already captured in other artifacts (PRDs, plans, ADRs, issues, commits, diffs). Reference them by path or URL instead.

If arguments are provided, treat them as the focus of the remaining work and tailor the brief accordingly.


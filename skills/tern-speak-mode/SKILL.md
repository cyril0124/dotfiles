---
name: tern-speak-mode
description: Speak final replies in Tern starting with this turn, until disabled in this conversation.
disable-model-invocation: true
---

# Tern Speak Mode

## Session rules

- `$tern-speak-mode` or `$tern-speak-mode on` enables speech immediately in this conversation. Repeating the command keeps it on. Merely discussing the skill does not activate it.
- **Speak on the activation turn.** If the command is the entire request, say and display a short confirmation in the user's language, including how to turn speech off. If the command includes a task, complete the task and speak its result on this same turn instead. Use one utterance, not a separate startup announcement.
- Keep speech on across subsequent requests and topic changes. Do not change global settings or enable speech in other conversations.
- `$tern-speak-mode off`, `stop speech mode`, or a direct request to disable automatic speech in the user's language turns it off before replying. Confirm once in text only. A request to skip just this reply leaves the mode on for the next turn.

## Before each final reply

1. Finish the work and prepare the full written answer. Speak only the final answer, never progress updates, tool output, or internal reasoning. If the user explicitly requested playback and it already ran, count it as this turn's speech.
2. Use the reply's language. Read short answers naturally. For longer answers, give a 15 to 30 second spoken summary with the outcome, any important limitation, and the one action or decision still needed. Preserve uncertainty. Paraphrase code, tables, paths, and links. Omit secrets and private identifiers from speech and subtitles.
3. Run the command below once in the invoking Tern pane before sending the written answer. Replace the sample line with the actual spoken text. Use a quoted heredoc delimiter that cannot occur on its own line in the text. Keep the default floating subtitles and tab following.

```bash
"$HOME/.agents/skills/tern-speak/scripts/tern-speak" say - --timeout 60 <<'TERN_SPEECH'
Speech mode is on for this conversation. Say stop speech mode to turn it off.
TERN_SPEECH
```

4. Send the full written answer as soon as the command returns. `STARTED` confirms startup only; leave playback and cleanup in the background. Do not append a playback report. A playback completion event is not a user request and must never trigger another utterance. If playback fails, deliver the answer anyway and briefly note the failure when the output format permits. Do not retry automatically. Stopping playback with Escape skips only the current utterance.

## Runtime

The command requires the installed `tern-speak` executable, Bash, Tern, Python 3 for tab following, and a live `TERN_PANE`. This mode is a conversation instruction, not a background service.

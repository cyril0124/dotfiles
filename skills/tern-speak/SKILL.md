---
name: tern-speak
description: Read text aloud or play a chime in Tern's browser.
disable-model-invocation: true
---

# Tern Speak

Run `scripts/tern-speak` (path relative to this skill) by absolute path inside a Tern pane. It opens a floating PiP browser block with a live acoustic-ripple canvas that follows the active tab (or parked/docked via `--how park|beside|below`, or without UI via `--headless`), plays speech or a chime locally, and closes the block on exit.

## Workflow

1. **Shape spoken text**: Turn code, Markdown, URLs, and file paths into natural spoken phrasing unless the user asked for verbatim reading. Keep notifications brief.
2. **Speak or chime**: Run `/abs/path/scripts/tern-speak` with one of the commands below. Pass `--chime` on `say` when an alert tone should precede speech, `--no-follow` to pin PiP to the invoking tab, `--how park` to open in parked panes, or `--headless` to disable the canvas.
3. **Inspect voices when requested**: Run `voices` before switching `--voice`, rather than guessing voice names.
4. **Report**: `say` runs asynchronously by default. Respond when it returns `STARTED`. Report startup errors directly. Pass `--wait` only when the user needs the final playback result or selected voice.

## Commands

| Task | Command |
| --- | --- |
| Speak text | `/abs/path/scripts/tern-speak say "TEXT" [--wait] [--lang zh-CN] [--voice NAME] [--rate 1.05] [--pitch 1.0] [--volume 1.0] [--chime [preset]] [--how pip\|park\|beside\|below] [--no-follow]` |
| Speak headless | `/abs/path/scripts/tern-speak say "TEXT" --headless` |
| Speak from stdin | `printf '%s' "TEXT" \| /abs/path/scripts/tern-speak say -` |
| Play a chime | `/abs/path/scripts/tern-speak chime [--preset info\|done\|warn] [--how pip\|park\|beside\|below] [--no-follow] [--headless]` |
| List available voices | `/abs/path/scripts/tern-speak voices [--lang zh]` |

## Defaults and limits

- Opens a floating PiP ripple window (`--how pip`) on the currently shown tab and follows tab switches during playback, closing on exit (`Esc` stops, `M` toggles mute); pass `--no-follow` to stay on the invoking tab, `--how park` to open in parked panes, or `--headless` for hidden playback without UI. `voices` always runs headless.
- The top-left source button shows the invoking tab number and pane title at playback start. Click it in either view to focus the original pane. If Tern cannot identify the source, the button stays hidden.
- Automatic PiP following keeps audio in the original tab. A synchronized view shows captions and ripples on the active tab, including zoomed panes, without changing zoom. `Esc` and `M` work in either view. An explicit `--owner BLOCK` disables following.
- Language auto-detects `zh-TW` when text contains CJK characters and `en-US` otherwise; override with `--lang`.
- Voice auto-selection prefers natural system voices (default `Meijia` for Chinese; `Tingting` for `zh-CN`, `Sinji` for `zh-HK`, `Samantha` for `en-US`) over novelty voices.
- `say` scrolls subtitles over a dimmed ripple. The current sentence stays centered in large type, with the previous and next sentences faded above and below. Longer sentences play in two-line pages. `chime` and `--headless` have no subtitles.
- Automatic PiP following requires `python3` for the local mirror helper. Use `--no-follow` to run without Python.
- Requires `bash` and `tern` on `PATH`, plus `$TERN_PANE` (or `--owner BLOCK` / `--window KEY`) attached to a live Tern window.

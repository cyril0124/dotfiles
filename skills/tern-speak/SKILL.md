---
name: tern-speak
description: Speak text aloud or play a chime on the user's computer via Tern's browser (floating PiP ripple UI by default, or hidden with --headless) using Web Speech / Web Audio. Use when asked to speak, read aloud, voice-notify, or sound an alert.
---

# Tern Speak

Run `scripts/tern-speak` (path relative to this skill) by absolute path inside a Tern pane. It depends only on `bash` and `tern`: it opens a floating PiP Tern browser block with a pure live acoustic-ripple canvas, or a parked hidden block with `--headless`, plays speech or a chime locally, and closes the block on exit.

## Workflow

1. **Shape spoken text**: Turn code, Markdown, URLs, and file paths into natural spoken phrasing unless the user asked for verbatim reading. Keep notifications brief.
2. **Speak or chime**: Run `/abs/path/scripts/tern-speak` with one of the commands below. Pass `--chime` on `say` when an alert tone should precede speech, or `--headless` to speak without showing the PiP window.
3. **Inspect voices when requested**: Run `voices` before switching `--voice`, rather than guessing voice names.
4. **Report**: State the spoken text (or chime preset) and selected voice. Remote execution confirms Web Speech / Web Audio playback finished, not whether local speakers are unmuted.

## Commands

| Task | Command |
| --- | --- |
| Speak text (PiP ripple UI) | `/abs/path/scripts/tern-speak say "TEXT" [--lang zh-CN] [--voice NAME] [--rate 1.05] [--pitch 1.0] [--volume 1.0] [--chime [preset]] [--how pip\|beside\|below]` |
| Speak hidden (no UI) | `/abs/path/scripts/tern-speak say "TEXT" --headless` |
| Speak from stdin | `printf '%s' "TEXT" \| /abs/path/scripts/tern-speak say -` |
| Play a chime | `/abs/path/scripts/tern-speak chime [--preset info\|done\|warn] [--how pip\|beside\|below] [--headless]` |
| List available voices | `/abs/path/scripts/tern-speak voices [--lang zh]` |

## Defaults and limits

- Opens a floating PiP pure-ripple window (`--how pip`) for `say` and `chime`, closing automatically on finish (`Esc` stops, `M` toggles mute); pass `--headless` for hidden `show: false` playback. `voices` always runs hidden.
- Language auto-detects `zh-TW` when text contains CJK characters and `en-US` otherwise; override with `--lang`.
- Voice auto-selection prefers natural system voices (default `Meijia` for Chinese; `Tingting` for `zh-CN`, `Sinji` for `zh-HK`, `Samantha` for `en-US`) over novelty voices.
- Long text is split on sentence boundaries and spoken sequentially inside one browser block to avoid WebKit utterance stalls.
- Requires `bash` and `tern` on `PATH`, plus `$TERN_PANE` (or `--owner BLOCK` / `--window KEY`) attached to a live Tern window.

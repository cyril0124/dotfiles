---
name: tern-music
description: Compose, play, and control Web Audio music in Tern's browser.
disable-model-invocation: true
---

# Tern Music

Run `scripts/tern-music` (path relative to this skill) by absolute path inside a Tern pane. It runs a single Web Audio engine (floating PiP by default, or hidden with `--headless`), wires a stereo Web Audio mastering and 2.8s hall-reverb bus, executes a freshly generated composition script, supports live dragging/seeking along the waveform, and fades out automatically when a timed piece ends.

## Workflow

1. **Compose for the request**: Generate an original Web Audio script tailored to the user's requested mood, genre, instruments, key, tempo, and duration (default 5 minutes; `--minutes 0` for continuous loop). Build multi-minute pieces with distinct sections, melody, harmony, and stereo depth rather than a static 4-bar loop. Make pieces seek-friendly by initializing bar/step indices from `api.seekOffset` (e.g. `let bar = Math.floor(api.seekOffset / BAR);`).
2. **Play**: Pipe only the JS function body (statements evaluated inside `new AsyncFunction('api', source)`; do not wrap in `async (api) => { ... }`) to `/abs/path/scripts/tern-music play - --title "NAME" --meta "KEY · BPM" --sections "S1,S2,..." --minutes N [--volume V] [--how pip|park|beside|below] [--no-follow] [--headless]`. Omit `--volume` for full volume (1.0) unless the user requests a lower level. Starting a new piece automatically fades out and closes any previous `tern-music` block.
3. **Control & report**: Use `pause`, `resume`, `seek`, `volume`, `status`, or `stop` as requested. Report the title, style/sections, duration, and block ID. Remote execution confirms Web Audio playback started, not whether local speakers are unmuted.

## Player placement

- Default PiP keeps audio in the original pane. Switching tabs or changing focus in a zoomed tab opens a full view over the focused pane without moving the original player or changing zoom. Both views share the spectrum, timeline, and playback controls. Use the original block ID for CLI commands.
- Closing the mirror hides it until you switch tabs. Returning to the original pane removes the mirror. Closing the original player ends playback. Use `stop` to close both views.
- Automatic following uses a Python 3 helper. It listens for Tern layout and pane-close events, combines changes over 120 ms, and checks the layout after 8 seconds without events. Failed layout requests retry after 1, 2, 4, then 8 seconds. The helper keeps the existing view until a replacement opens and exits when the original block disappears or leaves PiP.
- The helper serves a blank page on a temporary loopback port for a shared browser origin. `BroadcastChannel` carries controls and state changes. A visible, playing mirror requests spectrum samples at up to 20 Hz. Paused and hidden views skip periodic spectrum requests. Opening a new mirror still needs a working Tern connection.
- Use `--no-follow` to keep PiP on the invoking pane. An explicit `--owner BLOCK` also disables following.
- Use `--how park` to keep the full player in parked panes, or `--how beside` / `--how below` to dock it. `--headless` skips the UI entirely. None of these modes starts a tracker.

## Commands

| Task | Command |
| --- | --- |
| Play generated JS with PiP UI | `cat <<'JS' \| /abs/path/scripts/tern-music play - --title "TITLE" [--meta "D 大调 · 72 BPM"] [--sections "引子,主旋律,桥段,高潮,尾声"] [--minutes 5] [--volume V]` |
| Play hidden (no UI) | `cat <<'JS' \| /abs/path/scripts/tern-music play - --title "TITLE" --headless [--minutes 5]` |
| Play JS from file | `/abs/path/scripts/tern-music play /path/to/piece.js --title "TITLE" [--minutes 5]` |
| Pause / resume / replay | `/abs/path/scripts/tern-music pause` / `resume` / `replay` |
| Seek to position | `/abs/path/scripts/tern-music seek <SEC\|MM:SS>` |
| Adjust live volume | `/abs/path/scripts/tern-music volume 0.5` |
| Check status / auto-close finished | `/abs/path/scripts/tern-music status` |
| Stop playback | `/abs/path/scripts/tern-music stop` |

## Composition API (Function Body Only)

Input is executed as the body of `new AsyncFunction('api', source)` with `api` already in scope, and re-invoked cleanly whenever the user drags the progress bar or runs `seek`. Write top-level statements (`await` is allowed) and do not wrap the input in `async (api) => { ... }`, `(api) => { ... }`, or `function (api) { ... }`.

- `api.ctx`: running `AudioContext` (auto-closed on finish or `stop`).
- `api.connect(node, pan = 0, wet = 0.6)`: routes `node` via stereo panner into the active scene bus (`api.dry` + 2.8s hall reverb `api.wet`), which crossfades cleanly on `seek`.
- `api.midi(n)`: converts MIDI note number `n` to Hz; `api.noiseBuf`: 5s stereo pink-noise `AudioBuffer`.
- `api.seekOffset` / `api.position()`: initial offset in seconds for the current invocation (starts at `0`, updated on seek) and live song position in seconds. Start bar counters at `Math.floor(api.seekOffset / BAR)` and skip `t < api.ctx.currentTime - 0.02` so seeking lands on the exact bar.
- `api.startEpoch` / `api.endEpoch` / `api.durationSec`: timeline anchors (`api.startEpoch + songSec` maps song time to `api.ctx.currentTime`; stop scheduling past `api.endEpoch - 0.5`; `Infinity` when `--minutes 0`).
- `api.loop(fn, ms = 500)`: runs a lookahead scheduler auto-cleared on seek, finish, or stop (sync errors or rejected promises stop playback and surface as `FAILED` in `status`); `api.onStop(fn)`: registers cleanup hooks (e.g. stopping looping `BufferSource` nodes) run on seek, finish, and stop.
- `api.setMeta(text)` / `api.setSections(list)`: optional runtime updates to the player UI header subtitle and clickable waveform section markers.

### Timing and Silence Checks

- Schedule notes and fades in audio seconds using `api.ctx.currentTime` and `api.endEpoch`.
- For a fixed stop time, compute remaining time on the host just before playback. Skip slots with under 1 second left, and pass a `--minutes` value that rounds to at least 1 second (`Math.round(minutes * 60) >= 1`, because `0` starts continuous loop mode). Never compare a host timestamp with browser `Date.now()`: the clocks can differ.
- On first play, save `performance.now() + api.durationSec * 1000` on `window` under a unique slot key. Reuse that deadline on seek. Route voices through your own master `GainNode` into `api.connect(...)` (or fade `api.dry.gain` and `api.wet.gain`, not `api.master.gain`), and fade it to zero by `Math.min(api.endEpoch, api.ctx.currentTime + (deadline - performance.now()) / 1000)`. If already past it, stay silent.
- When diagnosing silence, sample `window.__ternMusic.analyser.getFloatTimeDomainData(buffer)` across several expected notes in the original player. `PLAYING` alone does not confirm a signal.

### Minimal Example

```bash
cat <<'JS' | /abs/path/scripts/tern-music play - --title "Warm Arpeggio" --meta "D Maj · 72 BPM" --sections "引子,展开,尾声" --minutes 1
const BAR = 60 / 72 * 4;
const notes = [62, 66, 69, 74];
let bar = Math.floor(api.seekOffset / BAR);
api.loop(() => {
  while (true) {
    const t = api.startEpoch + bar * BAR;
    if (t > api.ctx.currentTime + 2.5 || t >= api.endEpoch - 0.5) break;
    if (t >= api.ctx.currentTime - 0.02) {
      const osc = api.ctx.createOscillator();
      const gain = api.ctx.createGain();
      osc.type = 'sine';
      osc.frequency.value = api.midi(notes[bar % notes.length]);
      gain.gain.setValueAtTime(0.0001, t);
      gain.gain.linearRampToValueAtTime(0.12, t + 0.03);
      gain.gain.exponentialRampToValueAtTime(0.0001, t + BAR * 0.9);
      osc.connect(gain);
      api.connect(gain, 0, 0.7);
      osc.start(t);
      osc.stop(t + BAR);
    }
    bar++;
  }
}, 400);
JS
```

Requires `bash` and `tern` on `PATH`, plus `python3` for automatic PiP following. Playback requires `$TERN_PANE` or `--owner BLOCK` attached to a live Tern window. Use `--window KEY` to select the window.

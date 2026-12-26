---
name: show-png
description: Render a diagram or chart to PNG and display it inline.
disable-model-invocation: true
---

# Show PNG

1. **Path**: `dir="$(mktemp -d "${TMPDIR:-/tmp}/show-png-XXXXXXXX")"; out="$dir/image.png"`. Write to workspace only if requested; existing PNG skips to step 3.
2. **Render** (verify executability via `--version`; pick first working; stop and report missing tools if none):
   - **Charts / pixels**: Python `matplotlib` (`dpi=150`, `bbox_inches="tight"`) or `PIL`; set CJK font for Chinese labels.
   - **SVG diagrams**: Write standalone SVG (`viewBox`, opaque background) in `$dir`, then rasterize:
     - `resvg` / `rsvg-convert` → `typst` (`typst compile --ppi 144`: `#set page(width:auto,height:auto,margin:0pt); #image("diagram.svg")`) → `inkscape` / `magick` → headless `chromium` / `google-chrome` (`--user-data-dir="$dir/profile"`, `--hide-scrollbars`, `--window-size` height `+120 px`).
     - HTML/CSS or `foreignObject`: use headless Chromium directly.
3. **Inspect**: Verify `$out` is non-empty, then `read` `$out` for TUI inline display and pixel check. Fix clipping, label collisions, missing glyphs, or low contrast and rerender.
4. **Deliver**: Remove temp sources and `$dir/profile`; keep `$out`. Reply with PNG path and optional one-line caption.

#!/usr/bin/env bash
# Regenerates preview.png for the Omarchy Facelock banner from preview/template.html.
#
#   ./preview/generate-preview.sh            # re-render using existing captures
#   ./preview/generate-preview.sh --capture  # re-capture live panel + tools screenshots (Wayland session required)
#
# The version pill in the banner is filled from manifest.json ({{VERSION}}).
#
# Both captures are change-isolated (see crop_diff.py): one screenshot with the
# panel closed, one with it open, then the bounding box of what changed is
# cropped. Only the panel changes between frames, so this follows whatever
# theme, monitor scale or panel geometry currently applies. Background windows
# are shunted to the special workspace around the frames (this Hyprland parses
# dispatch as Lua, hence the hl.dsp syntax).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_FILE="$PROJECT_DIR/preview.png"
MANIFEST_FILE="$PROJECT_DIR/manifest.json"
PANEL_CAPTURE="$SCRIPT_DIR/panel_capture.png"
TOOLS_CAPTURE="$SCRIPT_DIR/tools_capture.png"
PLUGIN_ID=$(python3 -c "import json; print(json.load(open('$MANIFEST_FILE'))['id'])")
VERSION=$(python3 -c "import json; print(json.load(open('$MANIFEST_FILE'))['version'])")
echo "==> Omarchy Facelock v$VERSION preview banner"

MODE="render"
case "${1:-}" in
  --capture) MODE="capture" ;;
  "")        ;;
  *) echo "usage: $0 [--capture]" >&2; exit 1 ;;
esac

if [[ "$MODE" == "capture" ]]; then
  command -v grim >/dev/null || { echo "grim is required to capture" >&2; exit 1; }
  command -v hyprctl >/dev/null || { echo "hyprctl is required to clear the desktop" >&2; exit 1; }
  python3 -c "import PIL" >/dev/null 2>&1 || { echo "python3 Pillow is required to crop" >&2; exit 1; }

  # The running quickshell instance serving the omarchy shell config.
  QSID=$(quickshell list --all | awk '/^Instance/ {gsub(":","",$2); print $2}' | head -1)
  [[ -n "$QSID" ]] || { echo "no running quickshell instance found" >&2; exit 1; }
  IPC=(quickshell ipc --id "$QSID" call "$PLUGIN_ID")

  FRAMES="$(mktemp -d /tmp/omarchy-facelock-preview-frames.XXXXXX)"
  # KEEP_FRAMES=1 leaves the before/after screenshots behind for debugging the
  # crop when detection misbehaves (frames are ~12 MB each, clean them yourself).
  cleanup_frames() { [[ "${KEEP_FRAMES:-0}" == "1" ]] || rm -rf "$FRAMES"; }
  trap 'cleanup_frames' EXIT

  capture_view() {
    local out="$1" name="$2" ipc_cmd="$3"
    "${IPC[@]}" close >/dev/null 2>&1 || true
    sleep 0.8
    hyprctl dispatch "hl.dsp.workspace.toggle_special()" >/dev/null
    sleep 1.2
    grim "$FRAMES/${name}_before.png"
    "${IPC[@]}" "$ipc_cmd" >/dev/null
    # Wait for panel fade and live status refresh from facelock-helper.
    sleep 1.5
    grim "$FRAMES/${name}_after.png"
    "${IPC[@]}" close >/dev/null 2>&1 || true
    hyprctl dispatch "hl.dsp.workspace.toggle_special()" >/dev/null
    sleep 0.5

    # dilate 3, floor-pad 0: Facelock's KeyboardPanel opens directly below the
    # reserved bar (2 device px gap at scale 2), so a larger dilation would hit
    # the top scan clamp and include extra pixels above the border, while
    # dilate=3 still bridges sparse interior rows along the side borders.
    python3 "$SCRIPT_DIR/crop_diff.py" "$FRAMES/${name}_before.png" \
      "$FRAMES/${name}_after.png" "$out" --threshold 12 \
      --dilate 3 --floor-pad 0
  }

  echo "==> Capturing Face & Camera tab"
  capture_view "$PANEL_CAPTURE" panel open

  echo "==> Capturing Tools & System tab"
  capture_view "$TOOLS_CAPTURE" tools openTools
fi

[[ -f "$PANEL_CAPTURE" ]] || { echo "missing $PANEL_CAPTURE (run with --capture)" >&2; exit 1; }
[[ -f "$TOOLS_CAPTURE" ]] || { echo "missing $TOOLS_CAPTURE (run with --capture)" >&2; exit 1; }

echo "==> Rendering $OUTPUT_FILE"
TMP_HTML="$SCRIPT_DIR/_render.html"
sed "s/{{VERSION}}/$VERSION/g" "$SCRIPT_DIR/template.html" > "$TMP_HTML"
chromium --headless=new --no-sandbox --disable-gpu --hide-scrollbars \
  --force-device-scale-factor=1 --window-size=1920,1080 \
  --screenshot="$OUTPUT_FILE" "file://$TMP_HTML" >/dev/null 2>&1
rm -f "$TMP_HTML"
echo "==> Done: $OUTPUT_FILE"

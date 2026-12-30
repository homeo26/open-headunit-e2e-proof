#!/usr/bin/env bash
# Shared helpers for the emulator end-to-end test. Source this file; do not execute it.
set -uo pipefail

A=${ADB:-adb}
OUT=${OUT:-/tmp/e2e-out}
mkdir -p "$OUT"

log() { echo "[e2e $(date +%H:%M:%S)] $*"; }
a() { "$A" "$@"; }
shell() { a shell "$@"; }

screenshot() { local n=$1; a exec-out screencap -p > "$OUT/$n.png" 2>/dev/null || true; log "screenshot $n"; }

ui_dump() {
  shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1 || true
  a exec-out cat /sdcard/ui.xml > "$OUT/${1:-ui}.xml" 2>/dev/null || true
}

# Find the centre of the first node whose text/content-desc/resource-id contains NEEDLE.
find_xy() {
  local needle=$1 file=${2:-$OUT/ui.xml}
  python3 - "$needle" "$file" <<'PY'
import re, sys, xml.etree.ElementTree as ET
needle, path = sys.argv[1].lower(), sys.argv[2]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(1)
for el in root.iter("node"):
    parts = [el.get("text", ""), el.get("content-desc", ""), el.get("resource-id", "")]
    if any(needle in p.lower() for p in parts):
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", el.get("bounds", ""))
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
}

has_text() { ui_dump; find_xy "$1" >/dev/null; }

tap_text() {
  local needle=$1 i
  for i in $(seq 1 "${2:-10}"); do
    ui_dump
    if find_xy "$needle" > "$OUT/xy.txt"; then
      read -r x y < "$OUT/xy.txt"
      log "tap '$needle' at $x,$y"
      shell input tap "$x" "$y"
      return 0
    fi
    sleep 1
  done
  log "not found on screen: '$needle'"
  screenshot "missing-$(echo "$needle" | tr -cd 'a-zA-Z0-9')"
  return 1
}

tap_xy() { log "tap $1,$2"; shell input tap "$1" "$2"; }

# Record the phone's screen. The emulator's own recorder (adb emu screenrecord) encodes on the
# host; the phone's screenrecord competes for the emulator's video codecs with Android Auto,
# Open Headunit and YouTube, and came out black while YouTube played. It is the fallback.
record_start() {
  local n=$1 secs=${2:-150}
  REC_MODE=emu
  # Setup segments record smaller and slower (REC_LIGHT=1): the encoder runs on the runner's two
  # cores next to the emulator, and at full size it starves Android Auto's video.
  local size=720x1600 rate=4000000 fps="--fps 30"
  [ "${REC_LIGHT:-0}" = 1 ] && { rate=2500000; fps="--fps 15"; }
  # shellcheck disable=SC2086
  if a emu screenrecord start --size $size --bit-rate $rate $fps --time-limit "$secs" "$OUT/$n.webm" 2>&1 | grep -q OK ||
     a emu screenrecord start --size $size --bit-rate $rate --time-limit "$secs" "$OUT/$n.webm" 2>&1 | grep -q OK; then
    date -u +%H:%M:%S.%3N > "$OUT/$n.start"
    log "recording $n with the emulator recorder (max ${secs}s)"
  else
    REC_MODE=device
    shell "nohup screenrecord --bit-rate 2000000 --time-limit $secs /sdcard/$n.mp4 >/dev/null 2>&1 &"
    sleep 1
    log "recording $n with the phone's screenrecord (max ${secs}s)"
  fi
}

record_stop() {
  local n=$1
  if [ "${REC_MODE:-device}" = emu ]; then
    a emu screenrecord stop >/dev/null 2>&1 || true
    sleep 2
    log "saved recording $n ($(ls -la "$OUT/$n.webm" 2>&1 | awk '{print $5}') bytes)"
    return
  fi
  # SIGINT lets screenrecord write the MP4 index; SIGTERM or SIGKILL leaves an unplayable file.
  shell 'pkill -INT screenrecord; for i in $(seq 1 40); do pidof screenrecord >/dev/null || break; sleep 1; done'
  a pull "/sdcard/$n.mp4" "$OUT/$n.mp4" >/dev/null 2>&1 || true
  shell rm -f "/sdcard/$n.mp4"
  log "saved recording $n ($(ls -la "$OUT/$n.mp4" 2>&1 | awk '{print $5}') bytes)"
}

logcat_clear() { a logcat -c || true; }
logcat_save() { local n=$1; a logcat -d -v time > "$OUT/$n.log" 2>&1 || true; }
logcat_grep() { logcat_save "$2"; grep -E "$1" "$OUT/$2.log" | tail -30; }

launch() { shell monkey -p "$1" -c android.intent.category.LAUNCHER 1 2>&1 | tee -a "$OUT/monkey.log" >/dev/null; }
start_activity() { shell am start -n "$1" 2>&1 | tee -a "$OUT/am-start.log"; }

# Screen size in the current orientation, "W H".
screen_wh() { shell wm size | awk -F'[ x]' '/size/ {w=$(NF-1); h=$NF} END {print w, h}'; }

# Swipe in fractions of the screen: x1 y1 x2 y2 (0..1) as seen in the current orientation.
swipe_frac() {
  local w h r
  read -r w h < <(screen_wh)
  r=$(shell "dumpsys input | grep -m1 -oE 'orientation=[0-9]'" | tr -dc 0-9)
  case "$r" in 1|3) local t=$w; w=$h; h=$t ;; esac
  shell input swipe "$(awk -v a="$1" -v b="$w" 'BEGIN{print int(a*b)}')" "$(awk -v a="$2" -v b="$h" 'BEGIN{print int(a*b)}')" \
    "$(awk -v a="$3" -v b="$w" 'BEGIN{print int(a*b)}')" "$(awk -v a="$4" -v b="$h" 'BEGIN{print int(a*b)}')" "${5:-300}"
}

swipe_up() { swipe_frac 0.5 0.79 0.5 0.25; sleep 1; }

# Scroll until NEEDLE appears, then tap it.
scroll_tap() {
  local needle=$1 i
  for i in $(seq 1 "${2:-10}"); do
    if has_text "$needle"; then tap_text "$needle" 2 && return 0; fi
    swipe_up
  done
  log "not found after scrolling: '$needle'"
  return 1
}

dismiss_dialogs() {
  local t
  for t in "Wait" "Close app" "OK"; do
    if has_text "$t"; then tap_text "$t" 1 || true; sleep 1; fi
  done
}

HERE_LIB=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# OCR on one thread, so it does not take both of the runner's cores from the emulator.
export OMP_NUM_THREADS=1 ORT_NUM_THREADS=1

# OCR the current screen into $OUT/<name>-ocr.txt.
ocr_screen() {
  local n=$1
  screenshot "$n"
  python3 "$HERE_LIB/ocr.py" text "$OUT/$n.png" > "$OUT/$n-ocr.txt" 2>/dev/null || true
  log "OCR $n: $(cut -f3 "$OUT/$n-ocr.txt" | tr '\n' '|' | cut -c1-300)"
}

# Tap the first OCR text line containing NEEDLE on the current screen (MODE findexact: a line
# that is exactly NEEDLE).
ocr_tap() {
  local needle=$1 mode=${2:-find} n=ocr-$RANDOM xy
  screenshot "$n"
  if xy=$(python3 "$HERE_LIB/ocr.py" "$mode" "$OUT/$n.png" "$needle" 2>/dev/null); then
    log "OCR tap '$needle' at $xy"
    # shellcheck disable=SC2086
    shell input tap $xy
    rm -f "$OUT/$n.png"
    return 0
  fi
  rm -f "$OUT/$n.png"
  log "OCR did not find '$needle'"
  return 1
}

AA_PKG=com.google.android.projection.gearhead

# Android Auto's own parking decision, the signal its parked-app manager reads: the
# PARKING_STATE section of its projection service dump.
aa_parking() {
  local n=$1
  shell "dumpsys activity service $AA_PKG/$AA_PKG.service.GearheadService" > "$OUT/$n-aa-dump.txt" 2>&1 || true
  awk '/=== PARKING_STATE ===/{p=1} p&&/^=== /&&!/PARKING_STATE/{p=0} p' "$OUT/$n-aa-dump.txt" > "$OUT/$n-parking.txt"
  shell "dumpsys location" 2>/dev/null | grep -iE 'last location|speed' | head -6 > "$OUT/$n-location.txt" || true
  log "AA parking state $n: $(tr '\n' ' ' < "$OUT/$n-parking.txt")"
}

# Restart the framework so the package manager rescans the system apps.
soft_restart() {
  log "restart the Android framework"
  shell "su 0 stop"
  sleep 3
  shell "su 0 start"
  local i
  for i in $(seq 1 120); do
    if shell "pm path android" 2>/dev/null | grep -q package: &&
       shell "dumpsys window" 2>/dev/null | grep -q 'mCurrentFocus=Window'; then
      log "framework is back after ${i}x2 s"
      sleep 15
      return 0
    fi
    sleep 2
  done
  log "framework did not come back"
  a logcat -b all -d > "$OUT/soft-restart-logcat.log" 2>&1 || true
  return 1
}

find_xy_exact() {
  local needle=$1 file=${2:-$OUT/ui.xml}
  python3 - "$needle" "$file" <<'PY'
import re, sys, xml.etree.ElementTree as ET
needle, path = sys.argv[1], sys.argv[2]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(1)
for el in root.iter("node"):
    if el.get("text", "") == needle or el.get("content-desc", "") == needle:
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", el.get("bounds", ""))
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
sys.exit(1)
PY
}

tap_exact() {
  local needle=$1
  ui_dump
  if find_xy_exact "$needle" > "$OUT/xy.txt"; then
    read -r x y < "$OUT/xy.txt"
    log "tap exact '$needle' at $x,$y"
    shell input tap "$x" "$y"
    return 0
  fi
  log "exact text not found: '$needle'"
  return 1
}

# Timeline captions for the evidence video: "<UTC time>\t<caption>" per line, per phase.
mark() {
  [ -n "${CUR_PHASE:-}" ] || return 0
  printf '%s\t%s\n' "$(date -u +%H:%M:%S.%3N)" "$*" >> "$OUT/$CUR_PHASE-marks.tsv"
  log "mark: $*"
}

# Recording in segments: the emulator recorder stops at 180 s.
seg_start() {
  [ -n "${REC_CUR:-}" ] && record_stop "$REC_CUR"
  REC_CUR=$1
  REC_LIGHT=1 record_start "$1" "${2:-175}"
}
seg_stop() {
  [ -n "${REC_CUR:-}" ] && record_stop "$REC_CUR"
  REC_CUR=
}

# Centre of the node whose resource-id ends in ":id/NAME", from the last ui dump.
find_rid() {
  python3 "$HERE_LIB/find_rid.py" "$1" "${2:-$OUT/ui.xml}"
}
tap_rid() {
  local xy
  ui_dump
  xy=$(find_rid "$1") || { log "no view with id $1"; return 1; }
  log "tap view $1 at $xy"
  # shellcheck disable=SC2086
  shell input tap $xy
}

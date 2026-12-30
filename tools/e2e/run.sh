#!/usr/bin/env bash
# End-to-end check of the report-stopped test mode against the real Android Auto app, on an emulator.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
source "$HERE/lib.sh"

OHU=com.andrerinas.headunitrevived.stoppedtest
PP=dev.homeo.parkedplayer
DS=dev.homeo.drivesim
STAGE=${E2E_STAGE:-full}

install_aa() {
  log "dismiss the emulator's flaky Google SDK setup"
  shell am force-stop com.google.android.googlesdksetup || true
  shell pm disable-user --user 0 com.google.android.googlesdksetup || true
  shell getprop ro.product.cpu.abilist | tee "$OUT/abis.log"
  shell getprop ro.control_privapp_permissions | tee "$OUT/privapp-mode.log"
  rm -rf /tmp/aa && mkdir -p /tmp/aa
  cp "$APK_DIR/AndroidAuto.zip" /tmp/aa/aa.zip
  (cd /tmp/aa && unzip -o aa.zip >/dev/null)
  local apks stub_apk stub_dir
  apks=$(find /tmp/aa -name '*.apk' -print)

  # The image's Android Auto is a stub signed with another key, so the real app cannot update it.
  # Installed in /data instead, it lacks the automotive projection role (system apps only) and
  # crashes registering the car. So it goes where the stub was, as a system app, on tmpfs.
  a root || true
  a wait-for-device
  stub_apk=$(shell pm path "$AA_PKG" | tr -d '\r' | sed -n 's/^package://p' | head -1)
  stub_dir=${stub_apk%/*}
  log "image's Android Auto: $stub_apk"
  echo "$stub_apk" > "$OUT/aa-stub-path.log"
  shell "rm -rf /data/local/tmp/aa; mkdir -p /data/local/tmp/aa"
  for f in com.google.android.projection.gearhead.apk config.arm64_v8a.apk config.en.apk config.xxhdpi.apk; do
    a push "/tmp/aa/$f" /data/local/tmp/aa/ >/dev/null
  done
  python3 - /tmp/aa/manifest.json > /tmp/privapp-aa.xml <<'PY'
import json, sys
perms = json.load(open(sys.argv[1]))["permissions"]
print('<?xml version="1.0" encoding="utf-8"?>\n<permissions>')
print('  <privapp-permissions package="com.google.android.projection.gearhead">')
for p in sorted(set(perms)):
    print(f'    <permission name="{p}"/>')
print('  </privapp-permissions>\n</permissions>')
PY
  a push /tmp/privapp-aa.xml /data/local/tmp/privapp-aa.xml >/dev/null
  a push "$HERE/system-aa.sh" /data/local/tmp/system-aa.sh >/dev/null
  shell "su 0 sh /data/local/tmp/system-aa.sh '$stub_dir'" 2>&1 | tee "$OUT/system-aa.log"
  soft_restart || return 1
  shell pm path "$AA_PKG" | tee "$OUT/aa-path.log"
  if grep -q AndroidAutoStubPrebuilt.apk "$OUT/aa-path.log"; then
    log "the stub is still installed; the tmpfs swap did not take"
    a logcat -b all -d > "$OUT/swap-logcat.log" 2>&1 || true
    return 1
  fi
  # Update it from /data with the same set, as Play does on a phone, so the package manager
  # derives the ARM64 ABI from the splits.
  # shellcheck disable=SC2086
  a install-multiple -r -g $apks 2>&1 | tee "$OUT/install-aa.log"
  shell pm path "$AA_PKG" | tee -a "$OUT/aa-path.log"
  shell "dumpsys package $AA_PKG" | grep -E 'versionName|codePath|primaryCpuAbi|  flags=|privateFlags' | head -12 | tee -a "$OUT/aa-path.log"
  shell "cmd role add-role-holder --user 0 android.app.role.SYSTEM_AUTOMOTIVE_PROJECTION $AA_PKG" 2>&1 | tee "$OUT/aa-role.log"
  shell "cmd role get-role-holders --user 0 android.app.role.SYSTEM_AUTOMOTIVE_PROJECTION" 2>&1 | tee -a "$OUT/aa-role.log"
  shell "pm grant $AA_PKG com.google.android.gms.permission.CAR_SPEED" 2>&1 | tee "$OUT/aa-grants.log"
  shell "dumpsys package $AA_PKG" | grep -E 'REQUEST_COMPANION_PROFILE_AUTOMOTIVE_PROJECTION|permission.CAR_SPEED' | tee -a "$OUT/aa-grants.log"
  # The setup wizard asks for notification access through Settings screens, which the slow
  # emulator does not always show in time. Grant it directly; Android Auto's preflight waits on it.
  shell "cmd notification allow_listener $AA_PKG/com.google.android.gearhead.notifications.SharedNotificationListenerManager" 2>&1 | tee -a "$OUT/aa-grants.log"
  shell "cmd notification list_listeners" 2>/dev/null | grep -i gearhead | tee -a "$OUT/aa-grants.log"
  # Android Auto logs its parking decisions at a verbose level.
  for t in GH.FusedParkingLD GH.LocationManager GH.WheelSpeedProvider GH.ParkedAppMgr GH.ParkedNativeApps GH.ParkedNativeAppCheck GH.UnlimitedPrvdr CAR.CAM.NATIVE CAR.CAM GH.AppLauncherActivity GH.AppLauncherItem GH.LauncherApps; do
    shell "setprop log.tag.$t VERBOSE" || true
  done
}

install_all() {
  install_aa || return 1
  log "install Open Headunit Test, DriveSim and ParkedPlayer"
  a install -r -g "$APK_DIR/${OHU_APK_NAME:-OpenHeadunitTest.apk}"
  a install -r -g "$APK_DIR/DriveSim.apk"
  a install -r -g "$APK_DIR/ParkedPlayer.apk"
  shell appops set "$DS" android:mock_location allow
  # Maps on the Android Auto screen should keep following the phone's GPS in every phase.
  for perm in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION; do
    shell "pm grant com.google.android.apps.maps android.permission.$perm" 2>&1 | tee -a "$OUT/maps-grants.log"
  done
  shell appops set "$OHU" SYSTEM_ALERT_WINDOW allow
  # Skip the first-run wizard, which has no bearing on this test.
  shell am start -S -n "$OHU/com.andrerinas.openheadunit.main.OnboardingActivity" >/dev/null 2>&1 || true
  shell am force-stop "$OHU"
  shell "su 0 sh -c 'mkdir -p /data/data/$OHU/shared_prefs; printf \"<?xml version=\\\"1.0\\\" encoding=\\\"utf-8\\\" standalone=\\\"yes\\\" ?>\\n<map><int name=\\\"onboarding-version\\\" value=\\\"99\\\" /></map>\\n\" > /data/data/$OHU/shared_prefs/settings.xml'" || true
  shell am force-stop "$DS"
}

aa_settings() {
  start_activity com.google.android.projection.gearhead/com.google.android.projection.gearhead.companion.settings.DefaultSettingsActivity
  sleep 3
  dismiss_dialogs
}



set_aa_carservice() {
  # Android Auto keeps allow_unknown_sources and developer_settings_enabled in carservice.xml.
  shell am force-stop com.google.android.projection.gearhead
  cat > /tmp/carservice.xml <<'XMLEOF'
<?xml version="1.0" encoding="utf-8" standalone="yes" ?>
<map>
  <boolean name="allow_unknown_sources" value="true" />
  <boolean name="developer_settings_enabled" value="true" />
</map>
XMLEOF
  a push /tmp/carservice.xml /sdcard/carservice.xml >/dev/null
  shell "su 0 sh -c 'mkdir -p /data/data/com.google.android.projection.gearhead/shared_prefs; cp /sdcard/carservice.xml /data/data/com.google.android.projection.gearhead/shared_prefs/carservice.xml; chown \$(stat -c %u /data/data/com.google.android.projection.gearhead):\$(stat -c %g /data/data/com.google.android.projection.gearhead) /data/data/com.google.android.projection.gearhead/shared_prefs/carservice.xml; chmod 660 /data/data/com.google.android.projection.gearhead/shared_prefs/carservice.xml; restorecon /data/data/com.google.android.projection.gearhead/shared_prefs/carservice.xml'"
  shell "su 0 sh -c 'for f in /data/data/com.google.android.projection.gearhead/shared_prefs/*.xml; do echo ==\$f; cat \$f; done'" > "$OUT/aa-prefs.log" 2>&1 || true
  log "Android Auto carservice preferences written"
}


aa_setup_wizard() {
  log "complete Android Auto's first-run permission setup"
  start_activity com.google.android.projection.gearhead/com.google.android.projection.gearhead.companion.AndroidAutoActivity
  sleep 3; dismiss_dialogs
  if ! has_text "Review permissions"; then
    log "Android Auto setup is already complete"
    return
  fi
  tap_text "Review permissions" 3 || true
  sleep 3; dismiss_dialogs
  tap_text "Continue" 3 || true
  sleep 3; dismiss_dialogs
  tap_text "Android Auto" 3 || true
  sleep 2; dismiss_dialogs
  tap_text "Allow" 3 || true
  sleep 2; dismiss_dialogs
  tap_exact "Allow" || true
  sleep 2; dismiss_dialogs
  shell input keyevent KEYCODE_BACK; sleep 2
  tap_text "Continue" 3 || true
  sleep 3; dismiss_dialogs
}

configure_aa() {
  log "enable Android Auto developer mode and start the head unit server"
  dismiss_dialogs
  aa_settings
  dismiss_dialogs
  local i
  for i in $(seq 1 16); do
    if has_text "Version"; then tap_text "Version" 1 || true; else swipe_up; fi
    sleep 0.6
    dismiss_dialogs
  done
  snapshot aa-dev-taps
  tap_text "OK" 2 || true
  tap_text "Allow" 2 || true
  sleep 1
  dismiss_dialogs
  # The resource string says "Developer mode enabled. Access it using the overflow menu on the
  # top right." Reopen settings at the top, then use that overflow menu.
  shell am force-stop com.google.android.projection.gearhead
  aa_settings
  tap_text "More options" 3 || true
  sleep 1; dismiss_dialogs; snapshot aa-main-menu
  if has_text "Start head unit server"; then
    tap_exact "Start head unit server" || tap_text "Start head unit server" 2 || true
    sleep 2
  fi
  tap_text "More options" 3 || true
  tap_text "Developer settings" 3 || true
  sleep 2
  snapshot aa-developer
  scroll_tap "Unknown sources" 4 || true
  sleep 1
  set_aa_carservice
  log "start Android Auto's head unit server directly"
  shell "su 0 am start-foreground-service -n com.google.android.projection.gearhead/com.google.android.projection.gearhead.companion.DeveloperHeadUnitNetworkService" 2>&1 | tee "$OUT/aa-server-start.log"
  sleep 3
  shell "su 0 sh -c 'ss -ltn 2>/dev/null | grep 5277 || netstat -ltn 2>/dev/null | grep 5277'" | tee "$OUT/aa-server-port.log"
  snapshot aa-developer
  shell dumpsys activity activities | grep -E 'mResumedActivity|topResumedActivity' | head -3 | tee "$OUT/aa-top-activity.log"
}

open_self_mode() {
  shell svc wifi enable || true
  shell settings put global wifi_on 1 || true
  sleep 2
  start_activity "$OHU/com.andrerinas.openheadunit.main.MainActivity"
  sleep 3
  # Home has a Self Mode button; the automation receiver also starts it headlessly.
  shell am broadcast -n "$OHU/com.andrerinas.openheadunit.automation.AutomationReceiver" -a com.andrerinas.openheadunit.ACTION_START_SELF_MODE
}

set_test_mode() {
  local want=$1
  # Write the preference directly on this rooted emulator and restart the app, so the next
  # connection reads it. The settings switch itself is covered by the unit tests.
  shell am force-stop "$OHU"
  cat > /tmp/ohu-settings.xml <<'XMLEOF'
<?xml version="1.0" encoding="utf-8" standalone="yes" ?>
<map>
  <int name="onboarding-version" value="99" />
  <boolean name="report-stopped-next-connection" value="WANT_VALUE" />
  <int name="log-level" value="0" />
  <boolean name="gesture_hint_shown" value="true" />
EXTRA_PREFS
</map>
XMLEOF
  LAST_WANT=$want
  sed -i "s/WANT_VALUE/$want/" /tmp/ohu-settings.xml
  python3 - "${OHU_EXTRA_PREFS:-}" <<'PY'
import sys
p = "/tmp/ohu-settings.xml"
s = open(p).read().replace("EXTRA_PREFS", sys.argv[1])
open(p, "w").write(s)
PY
  a push /tmp/ohu-settings.xml /sdcard/ohu-settings.xml >/dev/null
  shell "su 0 sh -c 'mkdir -p /data/data/$OHU/shared_prefs; cp /sdcard/ohu-settings.xml /data/data/$OHU/shared_prefs/settings.xml; chown \$(stat -c %u /data/data/$OHU):\$(stat -c %g /data/data/$OHU) /data/data/$OHU/shared_prefs/settings.xml; chmod 660 /data/data/$OHU/shared_prefs/settings.xml; restorecon /data/data/$OHU/shared_prefs/settings.xml'"
  shell "su 0 cat /data/data/$OHU/shared_prefs/settings.xml" | tee "$OUT/settings-$want.xml"
  log "test mode preference set to $want"
}

drive_start() { shell am start-foreground-service -n "$DS/.DriveService" -a dev.homeo.drivesim.START --ef speed_kmh "${1:-60}"; }
drive_stop()  { shell am start-foreground-service -n "$DS/.DriveService" -a dev.homeo.drivesim.STOP; }

connected() { a logcat -d 2>/dev/null | grep -q 'Service Discovery Request'; }

projecting() { a logcat -d 2>/dev/null | grep -qE 'Car connection state changed: [A-Z_]+->CONNECTED'; }

# A new car gets Android Auto's "Welcome to Android Auto" screen on the phone, and the projection
# only starts after Continue. The loop polls the log, not the screen: a UI dump every few seconds
# loads the slow emulator enough for that screen to hit an input ANR, which ends the session.
# Continue is tapped once; a second tap would land on the projected screen.
accept_preflight() {
  local phase=$1 i tapped=0
  for i in $(seq 1 60); do
    if projecting; then log "$phase: Android Auto is projecting"; mark "Android Auto is on the head unit screen"; sleep 10; return 0; fi
    if a logcat -d 2>/dev/null | grep -q 'Self Mode disconnected'; then
      log "$phase: the session ended before Android Auto projected"
      snapshot "$phase-dropped"
      return 1
    fi
    if [ "$tapped" = 0 ] && a logcat -d 2>/dev/null | grep -q 'Launching Welcome Activity'; then
      sleep 12
      screenshot "$phase-preflight"
      tap_exact "Got it" || true
      sleep 2
      if tap_exact "Continue"; then
        tapped=1
      else
        # In landscape the welcome sheet is taller than the screen; scroll it to reach Continue.
        swipe_frac 0.5 0.74 0.5 0.19 400
        sleep 2
        tap_exact "Continue" && tapped=1
      fi
    fi
    if [ $((i % 10)) = 0 ]; then
      ui_dump
      if find_xy "isn't responding" >/dev/null; then tap_exact "Wait" || true; fi
    fi
    sleep 3
  done
  log "$phase: Android Auto did not start projecting"
  snapshot "$phase-not-projecting"
  return 1
}

session_dropped() { a logcat -d 2>/dev/null | grep -qE 'Self Mode disconnected|session state disconnected'; }

# After an Android Auto ANR its car service can stay wedged and refuse every new connection, so
# restart it and its head unit server.
restart_aa() {
  local i
  log "restart Android Auto and its head unit server"
  shell am force-stop "$OHU"
  shell "su 0 am force-stop $AA_PKG"
  sleep 4
  shell "su 0 am start-foreground-service -n $AA_PKG/$AA_PKG.companion.DeveloperHeadUnitNetworkService" >/dev/null 2>&1
  for i in $(seq 1 15); do
    if shell "su 0 sh -c 'ss -ltn 2>/dev/null | grep -q :5277'"; then log "head unit server is listening"; return 0; fi
    sleep 2
  done
  log "head unit server did not come back"
  return 1
}

# Connect Self Mode until Android Auto projects. The emulator is CPU-bound, and an Android Auto
# ANR ends the session, so this retries after restarting Android Auto. The test-mode switch is
# one-shot (the first connection clears it), so every retry writes the phase's value again.
connect_aa() {
  local phase=$1 attempt i
  for attempt in 1 2 3; do
    if [ "$attempt" != 1 ]; then
      restart_aa
      [ -n "${LAST_WANT:-}" ] && set_test_mode "$LAST_WANT"
    fi
    logcat_clear
    mark "Head unit connects to the phone's Android Auto (Self Mode)"
    open_self_mode
    for i in $(seq 1 20); do connected && break; sleep 3; done
    if connected && accept_preflight "$phase"; then return 0; fi
    log "$phase: connection attempt $attempt failed; retrying"
    logcat_save "$phase-attempt$attempt-logcat"
    shell am force-stop "$OHU"
    sleep 5
  done
  return 1
}

# Connect Self Mode and open ParkedPlayer on the Android Auto screen. The projected screen is
# video, so it is read with OCR.
open_parked_player() {
  local phase=$1 i
  dismiss_dialogs
  connect_aa "$phase" || { log "$phase: no Android Auto connection"; return 1; }
  sleep 8
  ocr_tap "Got it" && sleep 2
  ocr_screen "$phase-aa-home"
  # The launcher shortens the label to "Parked...". It opens from the unlabelled grid button at
  # the bottom left, which takes several seconds on this emulator, so tap once and poll.
  local w h i rc
  read -r w h < <(python3 -c 'import cv2,sys; i=cv2.imread(sys.argv[1]); print(i.shape[1], i.shape[0])' "$OUT/$phase-aa-home.png")
  for attempt in 1 2; do
    shell input tap "$((w * 6 / 100))" "$((h * 975 / 1000))"
    for i in 1 2 3 4 5 6; do
      sleep 3
      tap_parked_player "$phase-launcher$attempt-$i"; rc=$?
      [ "$rc" = 0 ] && break 2
      [ "$rc" = 2 ] && break 2
    done
  done
  sleep 5
  ocr_screen "$phase-parked-open"
}

parked_player_up() { a logcat -d -s ParkedPlayer 2>/dev/null | grep -q 'RESUME playing'; }

# Tap ParkedPlayer on the Android Auto launcher, right after reading the screen. Tries the icon,
# the label, and the icon shifted by half the video's width margin (in case Android Auto centres
# its UI in the video). Success is ParkedPlayer's own RESUME log, not the tap.
tap_parked_player() {
  local n=$1 xy x y half
  screenshot "$n"
  python3 "$HERE/ocr.py" text "$OUT/$n.png" > "$OUT/$n-ocr.txt" 2>/dev/null || true
  xy=$(grep -m1 'Parked' "$OUT/$n-ocr.txt" | cut -f1 | tr ',' ' ')
  [ -n "$xy" ] || return 1
  read -r x y <<<"$xy"
  half=$(a logcat -d 2>/dev/null | grep -oE 'margin=[0-9]+x' | tail -1 | tr -dc 0-9)
  half=$(( ${half:-0} * 1080 / (1080 - ${half:-0}) / 2 ))
  for target in "$x $((y - 100))" "$x $y" "$((x + half)) $((y - 100))"; do
    log "press ParkedPlayer at $target"
    # shellcheck disable=SC2086
    shell "input motionevent DOWN $target; sleep 0.1; input motionevent UP $target"
    sleep 8
    if parked_player_up; then log "ParkedPlayer is open on the Android Auto screen"; return 0; fi
  done
  log "ParkedPlayer did not open"
  return 2
}

# One phase: open ParkedPlayer, drive at 60 km/h for 25 s, stop. Android Auto's parking state is
# read before, during and after.
drive_phase() {
  local phase=$1
  open_parked_player "$phase" || { snapshot "$phase-no-connection"; logcat_save "$phase-logcat"; return 1; }
  aa_parking "$phase-0-parked"
  # Android Auto's dump is heavy on this emulator, so during the drive its decisions are read from
  # its own log ("Fused parking state changed", "Stopping ..."), and it is dumped once, at the end.
  record_start "$phase" 60
  sleep 4
  drive_start 60
  sleep 10
  ocr_screen "$phase-driving"
  sleep 10
  ocr_screen "$phase-driving2"
  aa_parking "$phase-1-driving"
  drive_stop
  sleep 6
  record_stop "$phase"
  logcat_save "$phase-logcat"
  grep -E 'Report-stopped|Sensor Start Request|ParkedPlayer|Fused parking|parking state|WheelSpeed|ParkedApp|ParkedNative' "$OUT/$phase-logcat.log" | tail -60 || true
  ocr_screen "$phase-after"
}

snapshot() {
  local n=$1
  screenshot "$n"
  ui_dump "$n-ui"
  cp "$OUT/$n-ui.xml" "$OUT/$n-ui-raw.xml" 2>/dev/null || true
}

# ---- YouTube (Morphe) on Android Auto, landscape ----

YT=app.morphe.android.youtube
MG=app.morphe.android.gms
# Big Buck Bunny, the Blender Foundation's Creative Commons short film, in its plain upload.
YT_VIDEO=${YT_VIDEO:-https://www.youtube.com/watch?v=YE7VzlLtp-4}

# Apps the test never uses, which update, sync and render in the background and take CPU from
# Android Auto's video encoder.
quiet_background_apps() {
  local p
  for p in com.android.vending com.google.android.apps.messaging com.google.android.apps.photos \
           com.google.android.gm com.google.android.calendar com.google.android.apps.youtube.music \
           com.google.android.apps.docs com.google.android.apps.wellbeing com.android.chrome \
           com.google.android.apps.podcasts com.google.android.apps.magazines \
           com.google.android.apps.subscriptions.red com.google.android.contacts; do
    shell "pm disable-user --user 0 $p" >/dev/null 2>&1 || true
  done
  shell "settings put global package_verifier_enable 0; settings put global auto_update_apps 0" >/dev/null 2>&1 || true
  log "background apps disabled"
}

install_youtube() {
  log "install Morphe MicroG and Morphe-patched YouTube"
  a install -r -g "$APK_DIR/MicroG.apk" 2>&1 | tail -1 | tee "$OUT/youtube-install.log"
  a install -r -g "$APK_DIR/YouTubeMorphe.apk" 2>&1 | tail -1 | tee -a "$OUT/youtube-install.log"
  # Morphe asks for these on first start; granting them up front keeps the dialogs away.
  shell "dumpsys deviceidle whitelist +$MG; dumpsys deviceidle whitelist +$YT" >/dev/null 2>&1 || true
  shell "cmd appops set $MG RUN_ANY_IN_BACKGROUND allow; cmd appops set $YT RUN_ANY_IN_BACKGROUND allow" || true
  shell "pm grant $YT android.permission.POST_NOTIFICATIONS; pm grant $MG android.permission.POST_NOTIFICATIONS" 2>/dev/null || true
  # The emulator image's own YouTube would take any YouTube link sent to the phone.
  shell "pm disable-user --user 0 com.google.android.youtube" 2>&1 | tee -a "$OUT/youtube-install.log"
  shell "dumpsys package $YT" | grep -E 'versionName|CAR_LAUNCHER' | head -3 | tee -a "$OUT/youtube-install.log"
}

# YouTube's media session state, e.g. "PLAYING position=12.3s".
yt_state() {
  local n=$1
  shell "dumpsys media_session; echo NOW_MS=\$(cut -d' ' -f1 /proc/uptime)" > "$OUT/$n-media.txt" 2>&1 || true
  local now
  now=$(grep -oE 'NOW_MS=[0-9.]+' "$OUT/$n-media.txt" | cut -d= -f2)
  now=$(python3 -c "print(int(float('${now:-0}') * 1000))")
  python3 "$HERE/media_state.py" "$YT" "$now" < "$OUT/$n-media.txt" | tee "$OUT/$n-yt-state.txt"
}

# Send the emulator's traffic through Cloudflare WARP (installed by the workflow): YouTube asks a
# datacenter IP to sign in.
# A new WARP registration, for a different exit address when YouTube's bot check flags this one.
rotate_warp() {
  command -v warp-cli >/dev/null || return 1
  warp-cli --accept-tos disconnect >/dev/null 2>&1 || true
  warp-cli --accept-tos registration delete >/dev/null 2>&1 || true
  sleep 2
  warp-cli --accept-tos registration new >/dev/null 2>&1 || true
  warp_connect
  reset_guest_wifi
  wait_for_internet
}

warp_connect() {
  command -v warp-cli >/dev/null || { log "warp-cli not installed"; return 1; }
  local i
  warp-cli --accept-tos connect >/dev/null 2>&1 || true
  for i in $(seq 1 20); do
    if warp-cli --accept-tos status 2>/dev/null | grep -q Connected; then
      log "WARP: $(curl -s -m 10 https://www.cloudflare.com/cdn-cgi/trace | grep -E '^(warp|loc)=' | tr '\n' ' ')"
      return 0
    fi
    sleep 3
  done
  log "WARP did not connect"
  return 1
}

# Bring the emulator's network down and up, so it picks up the host's new routes and DNS.
reset_guest_wifi() {
  shell "svc wifi disable; svc data disable" >/dev/null 2>&1 || true
  sleep 3
  shell "svc wifi enable; svc data enable" >/dev/null 2>&1 || true
  sleep 10
}

reset_guest_network() {
  shell "cmd connectivity airplane-mode enable" >/dev/null 2>&1 || true
  sleep 3
  shell "cmd connectivity airplane-mode disable" >/dev/null 2>&1 || true
  shell "svc wifi enable; svc data enable" >/dev/null 2>&1 || true
  sleep 8
}

wait_for_internet() {
  local i
  shell svc wifi enable || true
  shell settings put global wifi_on 1 || true
  for i in $(seq 1 15); do
    if shell "ping -c 1 -W 3 www.youtube.com" >/dev/null 2>&1; then log "internet is up"; return 0; fi
    sleep 4
  done
  log "no internet on the emulator"
  shell "dumpsys connectivity | grep -m5 -E 'NetworkAgentInfo|VALIDATED'" | tee "$OUT/connectivity.log"
  return 1
}

dismiss_youtube_dialogs() {
  local t
  ui_dump
  for t in "Restart" "Got it" "OK" "Dismiss" "No thanks" "Not now" "Skip" "Close" "Allow" "Continue" "Accept all" "Wait"; do
    if find_xy_exact "$t" >/dev/null; then tap_exact "$t" || true; sleep 2; ui_dump; fi
  done
}

# Set one string in Morphe's own settings (morphe_prefs.xml), with YouTube stopped.
set_morphe_pref() {
  local key=$1 value=$2 file=/data/data/$YT/shared_prefs/morphe_prefs.xml
  shell am force-stop "$YT"
  shell "su 0 cat $file" > /tmp/morphe_prefs.xml 2>/dev/null || true
  python3 - "$key" "$value" <<'PY'
import re, sys
key, value = sys.argv[1], sys.argv[2]
p = "/tmp/morphe_prefs.xml"
try:
    s = open(p).read()
except OSError:
    s = ""
if "<map" not in s:
    s = "<?xml version='1.0' encoding='utf-8' standalone='yes' ?>\n<map>\n</map>\n"
s = s.replace("<map />", "<map>\n</map>")
s = re.sub(r'\s*<string name="%s">[^<]*</string>' % re.escape(key), "", s)
s = s.replace("</map>", '    <string name="%s">%s</string>\n</map>' % (key, value))
open(p, "w").write(s)
PY
  a push /tmp/morphe_prefs.xml /sdcard/morphe_prefs.xml >/dev/null
  shell "su 0 sh -c 'mkdir -p /data/data/$YT/shared_prefs; cp /sdcard/morphe_prefs.xml $file; chown \$(stat -c %u /data/data/$YT):\$(stat -c %g /data/data/$YT) $file; chmod 660 $file; restorecon $file'"
}

# Play the test video on the phone until it really plays. YouTube can refuse a cloud IP with
# "Sign in to confirm you're not a bot", so Morphe's stream spoofing clients are tried in turn.
youtube_first_run() {
  log "first start of YouTube on the phone"
  launch "$YT"
  local i client state
  for i in 1 2 3 4; do sleep 5; dismiss_youtube_dialogs; done
  snapshot yt-phone-home
  # 240p keeps YouTube's software decoding light enough for the emulator, next to Android Auto's
  # encoder and Open Headunit's decoder.
  set_morphe_pref morphe_video_quality_default_wifi 240
  set_morphe_pref morphe_video_quality_default_mobile 240
  for client in TV_SABR ANDROID_VR_SABR ANDROID_VR_DASH VISIONOS_1_02 ANDROID_CREATOR TV_SIMPLY ANDROID_VR_EXPERIMENTAL MWEB; do
    set_morphe_pref morphe_spoof_video_streams_client_type "$client"
    shell "am start -a android.intent.action.VIEW -d '$YT_VIDEO' $YT" >/dev/null 2>&1
    for i in 1 2 3 4 5 6; do
      sleep 5
      state=$(yt_state "yt-phone-$client")
      case "$state" in PLAYING*) break ;; esac
      ui_dump
      if find_xy "not a bot" >/dev/null; then break; fi
      dismiss_youtube_dialogs
    done
    screenshot "yt-phone-$client"
    log "YouTube on the phone with $client: $state"
    case "$state" in
      PLAYING*) echo "$client" > "$OUT/yt-client.txt"; break ;;
    esac
  done
  ocr_screen yt-phone-playing-ocr
  shell am force-stop "$YT"
  [ -s "$OUT/yt-client.txt" ]
}

set_landscape() {
  log "rotate the phone to landscape, like a head unit screen"
  shell settings put system accelerometer_rotation 0
  shell settings put system user_rotation 1
  # Android's own "Viewing full screen" hint would cover the car screen in every phase.
  shell settings put secure immersive_mode_confirmations confirmed
  sleep 3
  shell "dumpsys window | grep -m2 -E 'mRotation=|mCurrentRotation'" | tee "$OUT/rotation.log"
}

youtube_up() { a logcat -d 2>/dev/null | grep -qE "CAR\.CAM\.NATIVE.*getCarActivityManager.*$YT"; }

# Tap a labelled app on the Android Auto launcher: its icon above the label first, then the label.
# Success is checked with UP_CHECK, a function. Returns 1 when the label is not on screen, 2 when
# it is but no press opened the app.
tap_car_app() {
  local n=$1 needle=$2 up_check=$3 line x y h
  screenshot "$n"
  python3 "$HERE/ocr.py" text "$OUT/$n.png" > "$OUT/$n-ocr.txt" 2>/dev/null || true
  line=$(awk -F'\t' -v k="$needle" 'index($3, k) && $3 !~ /Music|Press to open/ {print; exit}' "$OUT/$n-ocr.txt")
  [ -n "$line" ] || return 1
  x=$(echo "$line" | cut -f1 | cut -d, -f1); y=$(echo "$line" | cut -f1 | cut -d, -f2)
  h=$(echo "$line" | cut -f4); h=${h:-37}
  for target in "$x $((y - h * 26 / 10))" "$x $((y - h * 2))" "$x $((y - h * 32 / 10))" "$x $y"; do
    log "press '$needle' at $target"
    # shellcheck disable=SC2086
    shell "input motionevent DOWN $target; sleep 0.1; input motionevent UP $target"
    sleep 8
    if $up_check; then log "'$needle' is open on the Android Auto screen"; mark "$needle opens on the head unit screen"; return 0; fi
  done
  log "'$needle' did not open"
  return 2
}

# Open the Android Auto app launcher (its unlabelled 3x3 grid button) and tap NEEDLE in it.
open_car_app() {
  local phase=$1 needle=$2 up_check=$3 attempt i rc xy gx gy w h
  for attempt in 1 2 3; do
    screenshot "$phase-aa-home$attempt"
    if xy=$(python3 "$HERE/ocr.py" grid "$OUT/$phase-aa-home$attempt.png" "$HERE/aa-launcher-grid.png" 2>>"$OUT/grid.log"); then
      read -r gx gy _ <<<"$xy"
    else
      read -r w h < <(python3 -c 'import cv2,sys; i=cv2.imread(sys.argv[1]); print(i.shape[1], i.shape[0])' "$OUT/$phase-aa-home$attempt.png")
      gx=$((w * 4 / 100)); gy=$((h * 93 / 100))
    fi
    log "open the Android Auto app launcher at $gx,$gy"
    mark "Android Auto app launcher"
    shell input tap "$gx" "$gy"
    for i in 1 2 3 4 5 6; do
      sleep 3
      if session_dropped; then log "$phase: the Android Auto session dropped"; return 1; fi
      tap_car_app "$phase-launcher$attempt-$i" "$needle" "$up_check"; rc=$?
      [ "$rc" = 0 ] && return 0
      [ "$rc" = 2 ] && break
    done
    shell input keyevent KEYCODE_BACK || true
    sleep 3
  done
  return 1
}

# "<display id> <top resumed activity>" for every display.
display_tops() {
  shell "dumpsys activity activities" 2>/dev/null | python3 -c '
import re, sys
disp = None
for line in sys.stdin:
    m = re.match(r"\s*Display #(\d+)", line)
    if m:
        disp = m.group(1)
        continue
    m = re.search(r"topResumedActivity=ActivityRecord\{\S+ \S+ (\S+)", line)
    if m and disp is not None:
        print(disp, m.group(1))
        disp = None
'
}

# Task id of a YouTube task on the phone's own screen (display 0), if there is one.
yt_phone_task() {
  shell "dumpsys activity activities" 2>/dev/null | python3 -c '
import re, sys
disp = None
for line in sys.stdin:
    m = re.match(r"\s*Display #(\d+)", line)
    if m:
        disp = m.group(1)
        continue
    m = re.search(r"Task\{\S+ #(\d+) .*A=\d+:" + re.escape(sys.argv[1]), line)
    if m and disp == "0":
        print(m.group(1))
        break
' "$YT"
}

# The car display Android Auto opened YouTube on.
yt_car_display() { display_tops | awk -v p="$YT/" '$1 != 0 && index($2, p) == 1 {print $1; exit}'; }

# Keep Open Headunit's car view on the phone's own screen, which is what is recorded.
keep_car_view_on_phone() {
  local i top
  for i in 1 2 3; do
    top=$(display_tops | awk '$1 == 0 {print $2}')
    case "$top" in "$OHU/"*) return 0 ;; esac
    log "phone screen shows ${top:-nothing}; go back to Open Headunit"
    shell "input -d 0 keyevent KEYCODE_BACK" || true
    sleep 3
  done
}

# Start the test video in the YouTube window on the car display. Android Auto sends every VIEW
# intent with an http, https or market link from a car display to the phone (its intent
# interceptor), so the link uses YouTube's own vnd.youtube scheme, which it lets through.
play_on_car() {
  local phase=$1 display i comp vid state
  vid=${YT_VIDEO##*v=}
  # Android Auto shows a one-time "Viewing full screen" hint over a full-screen app.
  ocr_tap "Got it" && sleep 3
  screenshot "$phase-yt-car-home"
  display=$(yt_car_display)
  log "$phase: YouTube is on car display ${display:-not found}"
  [ -n "$display" ] || return 1
  mark "Start a video in YouTube on the head unit screen"
  for comp in com.google.android.youtube.UrlActivity com.google.android.apps.youtube.app.watchwhile.MainActivity; do
    log "$phase: open vnd.youtube:$vid with $comp on display $display"
    shell "su 0 am start --display $display -n $YT/$comp -a android.intent.action.VIEW -d vnd.youtube:$vid" 2>&1 | tail -2 | tee -a "$OUT/$phase-play.log"
    for i in 1 2 3 4 5 6 7 8 9 10; do
      sleep 4
      state=$(yt_state "$phase-start")
      case "$state" in PLAYING*) break ;; esac
      [ "$i" = 3 ] && { ocr_tap "Got it" || true; }
      # A video YouTube opens paused (for example where it stopped last time) gets a play press.
      case "$state" in PAUSED*|STOPPED*) [ "$i" -ge 4 ] && shell "cmd media_session dispatch play" >/dev/null 2>&1 ;; esac
    done
    display_tops > "$OUT/$phase-display-tops.txt"
    case "$state" in PLAYING*) break ;; esac
  done
  case "$state" in
    PLAYING*) ;;
    *)
      # Last resort: if Android Auto sent the video to the phone, it plays there; move that
      # YouTube task back onto the car display.
      local task
      task=$(yt_phone_task)
      if [ -n "$task" ]; then
        log "$phase: YouTube task $task is on the phone screen; move it to car display $display"
        shell "su 0 am display move-stack $task $display" 2>&1 | tail -2 | tee -a "$OUT/$phase-play.log"
        sleep 6
        state=$(yt_state "$phase-start")
        display_tops > "$OUT/$phase-display-tops.txt"
        keep_car_view_on_phone
      fi
      ;;
  esac
  keep_car_view_on_phone
  a logcat -d 2>/dev/null | grep -E 'Intercepting intent' | tail -3 >> "$OUT/$phase-play.log"
  log "$phase: YouTube $state; displays: $(tr '\n' ';' < "$OUT/$phase-display-tops.txt")"
  screenshot "$phase-yt-car-playing"
  case "$state" in PLAYING*) return 0 ;; esac
  return 1
}

open_youtube_on_car() {
  local phase=$1 try
  dismiss_dialogs
  for try in 1 2 3; do
    if [ "$try" != 1 ]; then
      log "$phase: try $try to open YouTube on the car screen"
      restart_aa
      [ -n "${LAST_WANT:-}" ] && set_test_mode "$LAST_WANT"
    fi
    connect_aa "$phase" || continue
    [ "${SHOWCASE:-0}" = 1 ] && seg_start "$phase-b"
    sleep 8
    ocr_tap "Got it" && sleep 2
    if open_car_app "$phase" "YouTube" youtube_up; then
      sleep 8
      play_on_car "$phase" || log "$phase: the test video is not playing on the car screen"
      return 0
    fi
    log "$phase: YouTube did not open"
    logcat_save "$phase-try$try-logcat"
  done
  return 1
}

# Centre of an OCR line in an ocr.py text file: exact (spaces ignored) or containing NEEDLE.
ocr_xy_in() {
  local file=$1 needle=$2 how=${3:-contains}
  python3 - "$file" "$needle" "$how" <<'PY'
import sys
path, needle, how = sys.argv[1], sys.argv[2].lower().replace(" ", ""), sys.argv[3]
for line in open(path):
    parts = line.rstrip("\n").split("\t")
    if len(parts) < 3:
        continue
    text = parts[2].lower().replace(" ", "")
    if (text == needle) if how == "exact" else (needle in text):
        print(parts[0].replace(",", " "))
        sys.exit(0)
sys.exit(1)
PY
}

# Notices over YouTube on the car screen: YouTube's cookie consent page ("Before you continue to
# YouTube", shown for some WARP exits), its "Background play is on" notice and Android Auto's
# full-screen hint. One OCR pass finds them.
dismiss_car_notices() {
  local n=notices-$RANDOM xy k
  screenshot "$n"
  python3 "$HERE/ocr.py" text "$OUT/$n.png" > "$OUT/$n-ocr.txt" 2>/dev/null || true
  if grep -qiE 'before ?you ?continue|cookies ?and ?similar' "$OUT/$n-ocr.txt"; then
    log "YouTube's cookie consent page is on the car screen; accept it"
    for k in 1 2 3 4 5 6; do
      screenshot "$n-$k"
      python3 "$HERE/ocr.py" text "$OUT/$n-$k.png" > "$OUT/$n-$k-ocr.txt" 2>/dev/null || true
      if xy=$(ocr_xy_in "$OUT/$n-$k-ocr.txt" "Accept all" exact) || xy=$(ocr_xy_in "$OUT/$n-$k-ocr.txt" "Reject all" exact); then
        log "tap the consent button at $xy"
        # shellcheck disable=SC2086
        shell input tap $xy
        sleep 6
        break
      fi
      swipe_frac 0.5 0.83 0.5 0.23 600
      sleep 2
    done
    screenshot "$n"
    python3 "$HERE/ocr.py" text "$OUT/$n.png" > "$OUT/$n-ocr.txt" 2>/dev/null || true
  fi
  if grep -qiE 'not ?a ?bot' "$OUT/$n-ocr.txt"; then
    BOT_SEEN=1
    log "YouTube asks this network to confirm it is not a bot"
    if xy=$(ocr_xy_in "$OUT/$n-ocr.txt" "Cancel" exact); then shell input tap $xy; sleep 2; fi
  fi
  if xy=$(ocr_xy_in "$OUT/$n-ocr.txt" "OK" exact); then log "tap OK at $xy"; shell input tap $xy; sleep 2; fi
  if xy=$(ocr_xy_in "$OUT/$n-ocr.txt" "Got it"); then log "tap Got it at $xy"; shell input tap $xy; sleep 2; fi
  return 0
}

# The car screen shows a moving video picture (not YouTube's white loading screen).
car_video_moving() {
  local n=$1 r
  screenshot "$n-a"; sleep 2; screenshot "$n-b"
  r=$(python3 "$HERE/ocr.py" moving "$OUT/$n-a.png" "$OUT/$n-b.png"); local rc=$?
  log "car screen picture check $n: $r"
  return $rc
}

# One phase: YouTube playing on the car screen, drive at 60 km/h for about 40 s, stop.
# Open Headunit Test's own Settings screen on the head unit, searched for the switch. WANT "on"
# turns it on by tapping the row; "show" only shows its state.
switch_state() {
  shell "su 0 cat /data/data/$OHU/shared_prefs/settings.xml" | grep -o 'report-stopped-next-connection" value="[a-z]*"' | grep -oE 'true|false'
}

show_test_switch() {
  local want=$1 state i found=0
  mark "Head unit: the Open Headunit Test app"
  start_activity "$OHU/com.andrerinas.openheadunit.main.MainActivity" >/dev/null
  sleep 8
  screenshot "$CUR_PHASE-ohu-home"
  mark "Head unit: Open Headunit Test > Settings, searched for the test mode switch"
  # The app's own way to land on one row (SettingsActivity.EXTRA_SEARCH_QUERY).
  shell "am start -n $OHU/com.andrerinas.openheadunit.main.SettingsActivity --es extra_search_query 'Test mode'" >> "$OUT/am-start.log" 2>&1
  for i in $(seq 1 6); do
    sleep 3
    if has_text "report the car as stopped"; then found=1; break; fi
  done
  if [ "$found" != 1 ]; then
    # The search extra can be consumed by a recreate before the header exists; type it instead.
    log "Settings opened without the search; type it"
    tap_rid settingsSearch || tap_rid settingsSearchButton || true
    sleep 2
    shell input text "Test%smode"
    sleep 3
    shell "dumpsys input_method" 2>/dev/null | grep -q 'mInputShown=true' && { shell input keyevent KEYCODE_BACK; sleep 2; }
    for i in $(seq 1 6); do
      if has_text "report the car as stopped"; then found=1; break; fi
      sleep 3
    done
  fi
  screenshot "$CUR_PHASE-switch-found"
  a logcat -d -v time > "$OUT/$CUR_PHASE-settings-logcat.log" 2>&1 || true
  [ "$found" = 1 ] || log "the switch row did not show in Settings"
  state=$(switch_state)
  if [ "$state" = true ]; then
    mark "Test mode: report the car as stopped is ON"
  else
    mark "Test mode: report the car as stopped is OFF"
  fi
  if [ "$want" = on ] && [ "$state" != true ]; then
    sleep 2
    [ "$found" = 1 ] && tap_text "report the car as stopped" 3
    sleep 3
    state=$(switch_state)
    if [ "$state" = true ]; then
      mark "Switch turned ON in Settings, for the next connection only"
    else
      log "the Settings tap did not turn the switch on; set it directly"
      set_test_mode true
      mark "Switch set ON by the test script"
    fi
    LAST_WANT=true
    sleep 4
  fi
  screenshot "$CUR_PHASE-switch"
  shell am force-stop "$OHU"
}

youtube_phase() {
  local phase=$1 want=${2:-show} k
  CUR_PHASE=$phase
  : > "$OUT/$phase-marks.tsv"
  if [ "${SHOWCASE:-0}" = 1 ]; then
    seg_start "$phase-a"
    show_test_switch "$want"
  elif [ "$want" = on ]; then
    set_test_mode true
  fi
  local moving=0 b clients
  for k in 1 2 3; do
    # Every phase starts YouTube fresh, as the first one does.
    shell am force-stop "$YT"
    BOT_SEEN=0
    open_youtube_on_car "$phase" || { snapshot "$phase-no-youtube"; logcat_save "$phase-logcat"; return 1; }
    sleep 6
    dismiss_car_notices
    if car_video_moving "$phase-check$k"; then break; fi
    # YouTube's bot check: change the network address and the stream client, and open YouTube
    # again from the Android Auto launcher, on the same connection.
    clients="$(cat "$OUT/yt-client.txt" 2>/dev/null) TV_SABR ANDROID_VR_SABR VISIONOS_1_02 ANDROID_CREATOR TV_SIMPLY"
    for b in 1 2 3 4; do
      [ "$BOT_SEEN" = 1 ] || break
      log "$phase: bot check, try $b with a new network address"
      BOT_SEEN=0
      rotate_warp || true
      shell am force-stop "$YT"
      set_morphe_pref morphe_spoof_video_streams_client_type "$(echo $clients | awk -v i="$b" '{print $i}')"
      [ "${SHOWCASE:-0}" = 1 ] && seg_start "$phase-b"
      if open_car_app "$phase" "YouTube" youtube_up; then
        sleep 8
        play_on_car "$phase" || true
        sleep 6
        dismiss_car_notices
        if car_video_moving "$phase-check$k-bot$b"; then moving=1; break; fi
      fi
    done
    [ "$moving" = 1 ] && break
    shell "cmd media_session dispatch play" >/dev/null 2>&1
    sleep 8
    dismiss_car_notices
    if car_video_moving "$phase-check$k-again"; then break; fi
    # After the consent page YouTube can sit on its home page; ask for the video again.
    play_on_car "$phase" >/dev/null 2>&1 || true
    sleep 6
    dismiss_car_notices
    if car_video_moving "$phase-check$k-third"; then break; fi
    log "$phase: the video is not moving on the car screen; open YouTube again"
  done
  mark "Video playing on the head unit screen, car parked (0 km/h)"
  seg_stop
  sleep 2
  log "$phase before the drive: $(yt_state "$phase-0-parked")"
  aa_parking "$phase-0-parked"
  record_start "$phase" 100
  sleep 8
  mark "Drive starts: the phone's GPS says 60 km/h"
  drive_start 60
  # No OCR while driving: on this 2-core runner it starves the emulator, and Open Headunit's
  # decoder then stalls and shows black until the next keyframe.
  sleep 12
  screenshot "$phase-driving"
  shell "top -b -n 1 -m 15" > "$OUT/$phase-top-guest.txt" 2>&1 || true
  top -b -n 1 | head -25 > "$OUT/$phase-top-host.txt" 2>&1 || true
  log "$phase 12 s into the drive: $(yt_state "$phase-1-driving")"
  sleep 15
  screenshot "$phase-driving2"
  log "$phase 30 s into the drive: $(yt_state "$phase-2-driving")"
  sleep 12
  drive_stop
  mark "Car stops: 0 km/h"
  sleep 8
  record_stop "$phase"
  log "$phase after the drive: $(yt_state "$phase-3-stopped")"
  aa_parking "$phase-3-stopped"
  logcat_save "$phase-logcat"
  grep -E "Report-stopped|Fused parking state changed|GH.ParkedAppMgr|$YT" "$OUT/$phase-logcat.log" | grep -vE 'AppIconFactory|BitmapUtils' | tail -40 || true
  screenshot "$phase-after"
}


run_control() {
  log "CONTROL: test mode off, drive at 60 km/h"
  set_test_mode false
  drive_phase control
}

run_mode_on() {
  log "TEST MODE: on for one connection, drive at 60 km/h"
  set_test_mode true
  drive_phase mode-on
  shell "su 0 cat /data/data/$OHU/shared_prefs/settings.xml" > "$OUT/settings-after-mode-on.xml" 2>&1 || true
}

run_reset() {
  log "RESET: the next connection, with no change, must be blocked again"
  # No preference write: the one-shot flag must have cleared itself.
  shell am force-stop "$OHU"
  LAST_WANT=false
  drive_phase reset
}

case "$STAGE" in
  aasetup)
    install_all
    start_activity com.google.android.projection.gearhead/com.google.android.projection.gearhead.companion.AndroidAutoActivity
    sleep 4; dismiss_dialogs; snapshot aa-wizard-main
    tap_text "Get set up" 3 || true
    sleep 4; dismiss_dialogs; snapshot aa-wizard-getsetup
    tap_text "Review permissions" 3 || true
    sleep 4; dismiss_dialogs; snapshot aa-wizard-permissions
    tap_text "Continue" 3 || true
    sleep 4; dismiss_dialogs; snapshot aa-wizard-permissions2
    tap_text "Allow" 3 || true
    sleep 4; dismiss_dialogs; snapshot aa-wizard-permissions3
    tap_text "Android Auto" 3 || true
    sleep 3; dismiss_dialogs; snapshot aa-wizard-notif-row
    tap_text "Allow" 3 || true
    sleep 3; dismiss_dialogs; snapshot aa-wizard-notif-allow
    tap_exact "Allow" || true
    sleep 3; dismiss_dialogs; snapshot aa-wizard-notif-confirmed
    shell input keyevent KEYCODE_BACK; sleep 2
    tap_text "Continue" 3 || true
    sleep 4; dismiss_dialogs; snapshot aa-wizard-after-permissions
    shell "su 0 am start -n com.google.android.projection.gearhead/com.google.android.apps.auto.components.preflight.phone.PreflightPhoneWelcomeActivity" 2>&1 | tee "$OUT/aa-wizard-start.log"
    sleep 4; dismiss_dialogs; snapshot aa-wizard-preflight
    shell "su 0 am start -n com.google.android.projection.gearhead/com.google.android.apps.auto.carservice.gmscorecompat.FirstActivityImpl" 2>&1 | tee -a "$OUT/aa-wizard-start.log"
    sleep 4; dismiss_dialogs; snapshot aa-wizard-first
    shell "su 0 am start -n com.google.android.projection.gearhead/com.google.android.gms.carsetup.SetupActivityImpl" 2>&1 | tee -a "$OUT/aa-wizard-start.log"
    sleep 4; dismiss_dialogs; snapshot aa-wizard-setup
    ;;
  selfcheck)
    install_all
    aa_setup_wizard
    configure_aa
    set_test_mode false
    open_self_mode
    log "waiting 30 s for the Self Mode connection"
    sleep 30
    dismiss_dialogs
    snapshot selfcheck
    logcat_save selfcheck-logcat
    shell "su 0 sh -c 'ss -ltn | grep 5277; ps -A | grep -E "gearhead|headunitrevived"'" | tee "$OUT/selfcheck-procs.log"
    grep -iE 'SelfMode|self mode|5277|Projection|head unit|OPENHU' "$OUT/selfcheck-logcat.log" | tail -60
    ;;
  diag)
    log "collect system app sizes"
    a root || true
    a wait-for-device
    a remount || true
    a wait-for-device
    shell "df -h /data /product /system /system_ext /vendor" | tee "$OUT/partitions.log"
    shell "ls -la /product/priv-app /product/app /product/priv-app/AndroidAutoStubPrebuilt 2>&1" | tee "$OUT/product-listing.log"
    shell "ls -la /system/priv-app /system/app 2>&1 | head -100" | tee "$OUT/system-listing.log"
    shell "du -k /product/priv-app /product/app 2>&1 | sort -n | tail -20" | tee "$OUT/product-sizes.log"
    ;;
  setup)
    install_all
    log "phone info"
    shell getprop ro.product.model
    shell getprop ro.build.version.release
    log "start Android Auto"
    launch com.google.android.projection.gearhead
    sleep 8
    snapshot aa-first
    # Try to get through the Android Auto setup.
    tap_text "Get started" 2 || true; tap_text "Continue" 2 || true; tap_text "Skip" 2 || true
    tap_text "Cancel" 2 || true; tap_text "Done" 2 || true; tap_text "Next" 2 || true
    snapshot aa-after-setup
    aa_settings
    snapshot aa-settings
    configure_aa
    start_activity "$OHU/com.andrerinas.openheadunit.main.MainActivity"
    sleep 3; snapshot ohu-main
    launch "$PP"; sleep 3; snapshot parked-player-phone
    logcat_save setup-logcat
    shell pm list packages | grep -E 'gearhead|headunit|parked|drivesim' | tee "$OUT/packages.log"
    ;;
  full|e2e)
    install_all || { log "Android Auto install failed"; logcat_save install-failed-logcat; exit 1; }
    aa_setup_wizard
    configure_aa
    set_test_mode false
    # Less work for the CPU-bound emulator while Android Auto starts.
    for k in window_animation_scale transition_animation_scale animator_duration_scale; do
      shell settings put global $k 0
    done
    ok=1
    connect_aa selfcheck || ok=0
    sleep 8
    snapshot selfcheck
    ocr_screen selfcheck-ocr
    logcat_save selfcheck-logcat
    aa_parking selfcheck
    if [ "$ok" != 1 ]; then
      log "Android Auto is not projecting; stopping here"
      grep -iE 'Handshake|VERSION|CDM|SecurityException|FATAL|PREFLIGHT|FRX' "$OUT/selfcheck-logcat.log" | tail -60
      exit 1
    fi
    # Explore the projected home screen once, so the phases know where the launcher is.
    ocr_screen selfcheck-aa-home
    run_control
    run_mode_on
    run_reset
    ;;
  youtube)
    SHOWCASE=1
    # Landscape head unit screen at 480p and 30 fps, which this software-rendered emulator can
    # keep up with while YouTube plays.
    export OHU_EXTRA_PREFS='<int name="screen-orientation" value="2" /><int name="resolutionId" value="1" /><int name="fps-limit" value="30" />'
    install_all || { log "Android Auto install failed"; logcat_save install-failed-logcat; exit 1; }
    install_youtube
    quiet_background_apps
    aa_setup_wizard
    configure_aa
    for k in window_animation_scale transition_animation_scale animator_duration_scale; do
      shell settings put global $k 0
    done
    online=0
    warp_connect
    for w in 1 2 3; do
      case $w in 2) reset_guest_wifi ;; 3) reset_guest_network ;; esac
      if wait_for_internet; then online=1; break; fi
      log "no internet through WARP (try $w); runner: $(curl -s -o /dev/null -m 10 -w '%{http_code}' https://www.youtube.com)"
    done
    if [ "$online" != 1 ]; then
      log "no internet through WARP; use the runner's own connection"
      warp-cli --accept-tos disconnect >/dev/null 2>&1 || true
      sleep 5
      reset_guest_network
      wait_for_internet && online=1
    fi
    if [ "$online" != 1 ]; then
      log "the emulator has no internet, so YouTube cannot play; stopping here"
      exit 1
    fi
    shell "curl -s https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null | grep -E '^(ip|warp|loc)=' | tee "$OUT/emulator-ip.txt"
    youtube_first_run || log "YouTube did not play on the phone with any client"
    # First connection in portrait: Android Auto's one-time welcome sheet fits the screen there.
    landscape_prefs=$OHU_EXTRA_PREFS
    export OHU_EXTRA_PREFS=''
    set_test_mode false
    connect_aa selfcheck || log "first connection did not project; the phases will retry"
    snapshot selfcheck
    shell am force-stop "$OHU"
    sleep 5
    export OHU_EXTRA_PREFS=$landscape_prefs
    set_landscape
    log "CONTROL: test mode off, YouTube playing, drive at 60 km/h"
    set_test_mode false
    youtube_phase control
    log "TEST MODE: on for one connection, YouTube playing, drive at 60 km/h"
    set_test_mode false
    youtube_phase mode-on on
    shell "su 0 cat /data/data/$OHU/shared_prefs/settings.xml" > "$OUT/settings-after-mode-on.xml" 2>&1 || true
    log "RESET: next connection, no change made, YouTube playing, drive at 60 km/h"
    shell am force-stop "$OHU"
    # No write here: the switch must have cleared itself. Retries write false, the same value.
    LAST_WANT=false
    youtube_phase reset
    ;;
  mode-on)
    run_mode_on
    ;;
  reset)
    run_reset
    ;;
  *) echo "unknown stage $STAGE"; exit 1 ;;
esac
log "done stage $STAGE; artifacts in $OUT"

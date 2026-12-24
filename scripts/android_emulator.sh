#!/usr/bin/env bash
# Only for a fresh Linux GitHub runner. No attached user devices are used.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == Linux ]]
: "${ANDROID_HOME:?}"
export PATH="$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
image='system-images;android-35;google_apis;x86_64'
if [[ ! -w /dev/kvm ]]; then
  sudo chown "$(id -un)" /dev/kvm
fi
sdkmanager --install emulator "$image" >/dev/null
export ANDROID_AVD_HOME="$RUNNER_TEMP/avd"
mkdir -p "$ANDROID_AVD_HOME"
echo no | avdmanager create avd --name mixiang-ci --package "$image" --device pixel_6
emulator -list-avds
emulator -accel-check
adb start-server
log="$RUNNER_TEMP/emulator.log"
emulator -avd mixiang-ci -port 5554 -no-window -no-audio -no-boot-anim -no-snapshot \
  -gpu swiftshader -camera-back none -camera-front none >"$log" 2>&1 &
pid=$!
function stopTestEmulator() {
  if [[ "$?" -ne 0 ]]; then
    adb devices
    tail -50 "$log"
  fi
  kill "$pid" 2>/dev/null || true
}
trap stopTestEmulator EXIT
export ANDROID_SERIAL=emulator-5554
for _ in {1..120}; do
  if ! kill -0 "$pid" 2>/dev/null; then break; fi
  if [[ "$(timeout 5 adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]]; then
    adb shell input keyevent KEYCODE_WAKEUP
    adb shell wm dismiss-keyguard
    adb install dist/Mixiang-Android.apk
    python3 scripts/android_smoke.py --serial "$ANDROID_SERIAL"
    exit 0
  fi
  sleep 2
done
exit 1

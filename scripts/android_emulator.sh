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
echo no | avdmanager create avd --name mixiang-ci --package "$image" --device pixel_6
emulator -avd mixiang-ci -port 5554 -no-window -no-audio -no-boot-anim -no-snapshot \
  -gpu swiftshader_indirect -camera-back none -camera-front none >"$RUNNER_TEMP/emulator.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
export ANDROID_SERIAL=emulator-5554
timeout 120 adb wait-for-device
for _ in {1..120}; do
  if [[ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]]; then
    adb shell input keyevent KEYCODE_WAKEUP
    adb shell wm dismiss-keyguard
    adb install dist/Mixiang-Android.apk
    python3 scripts/android_smoke.py --serial "$ANDROID_SERIAL"
    exit 0
  fi
  kill -0 "$pid" || break
  sleep 2
done
tail -25 "$RUNNER_TEMP/emulator.log"
exit 1

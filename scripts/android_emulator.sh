#!/usr/bin/env bash
# Only for a fresh Linux GitHub runner. No attached user devices are used.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == Linux ]]
: "${ANDROID_HOME:?}"
export PATH="$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
image='system-images;android-35;google_apis;x86_64'
privacy="${MIXIANG_ANDROID_PRIVACY_SMOKE:-0}"
avd="mixiang-ci"
if [[ "$privacy" == 1 ]]; then
  # Never enroll an existing emulator or a developer's device.
  [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "$GITHUB_RUN_ID" =~ ^[0-9]+$ ]]
  avd="mixiang-ci-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
fi
if [[ ! -w /dev/kvm ]]; then
  sudo chown "$(id -un)" /dev/kvm
fi
sdkmanager --install emulator "$image" >/dev/null
ANDROID_AVD_HOME=$(mktemp -d "$RUNNER_TEMP/mixiang-avd-XXXXXXXX")
export ANDROID_AVD_HOME
echo no | avdmanager create avd --name "$avd" --package "$image" --device pixel_6
emulator -list-avds
emulator -accel-check
adb start-server
log="$RUNNER_TEMP/emulator.log"
emulator -avd "$avd" -port 5554 -no-window -no-audio -no-boot-anim -no-snapshot \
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
    [[ "$(timeout 5 adb emu avd name | sed -n '1p' | tr -d '\r')" == "$avd" ]]
    adb shell input keyevent KEYCODE_WAKEUP
    adb shell wm dismiss-keyguard
    adb install dist/Mixiang-Android.apk
    if [[ "$privacy" == 1 ]]; then
      # Keep both fields and the confirm button in view, even while typing.
      adb shell settings put secure show_ime_with_hard_keyboard 0
      adb shell wm density 320
      # Build a disposable launcher entry with no code, data or permissions.
      # This is the only package the optional policy test may ever hide.
      fixture=$(mktemp -d "$RUNNER_TEMP/mixiang-fixture-XXXXXXXX")
      tools=$(find "$ANDROID_HOME/build-tools" -name aapt2 | sort -V | tail -1)
      platform=$(find "$ANDROID_HOME/platforms" -name android.jar | sort -V | tail -1)
      [[ -x "$tools" && -f "$platform" ]]
      cat >"$fixture/AndroidManifest.xml" <<'EOF'
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="org.example.mixiang.fixture">
  <application android:hasCode="false" android:testOnly="true" android:label="MixiangTestFixture">
    <activity android:name="android.app.Activity" android:exported="true">
      <intent-filter>
        <action android:name="android.intent.action.MAIN" />
        <category android:name="android.intent.category.LAUNCHER" />
      </intent-filter>
    </activity>
  </application>
</manifest>
EOF
      "$tools" link -I "$platform" --manifest "$fixture/AndroidManifest.xml" \
        --min-sdk-version 24 --target-sdk-version 35 -o "$fixture/raw.apk"
      "$(dirname "$tools")/zipalign" 4 "$fixture/raw.apk" "$fixture/fixture.apk"
      keytool -genkeypair -alias fixture -keyalg RSA -keysize 2048 -validity 1 \
        -keystore "$fixture/fixture.p12" -storepass disposable -dname "CN=Emulator fixture"
      "$(dirname "$tools")/apksigner" sign --ks "$fixture/fixture.p12" \
        --ks-pass pass:disposable "$fixture/fixture.apk"
      adb install -t "$fixture/fixture.apk"
    fi
    timeout 330 python3 -u scripts/android_smoke.py --serial "$ANDROID_SERIAL"
    exit 0
  fi
  sleep 2
done
exit 1

#!/usr/bin/env bash
# JVM contract checks use the Android framework, not the SDK's stub classes.
set -euo pipefail
if [[ -n "${JAVA_HOME_21_X64:-}" ]]; then
  export JAVA_HOME="$JAVA_HOME_21_X64"
  export PATH="$JAVA_HOME/bin:$PATH"
fi
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
if [[ -z "${ANDROID_ALL_JAR:-}" ]]; then
  version=16-robolectric-13921718
  export ANDROID_ALL_JAR="$out/android-all.jar"
  curl --retry 3 -fsSL "https://repo.maven.apache.org/maven2/org/robolectric/android-all/$version/android-all-$version.jar" -o "$ANDROID_ALL_JAR"
  printf '%s  %s\n' 8b74a0a137330658d2f33f0dc715d42734f74ba8b2d7014fc2e95aa40d3f682d "$ANDROID_ALL_JAR" | shasum -a 256 -c -
fi
flutter test --no-pub test/android_autofill_interop.dart --reporter expanded
javac --release 17 -proc:none -cp "$ANDROID_ALL_JAR" -d "$out" \
  android/app/src/main/java/org/example/mixiang/ExpirySchedule.java test/android_expiry_schedule.java
java -ea -cp "$out:$ANDROID_ALL_JAR" org.example.mixiang.AndroidExpiryScheduleTest

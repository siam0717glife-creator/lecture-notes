#!/bin/bash
# 仮想 Android で試験を動かす（GitHub Actions の仮想スマホの中で使う）。
PKG=jp.lecturenotes.lecture_notes
mkdir -p android_shots
# アプリが入ったらすぐ、マイクと通知の許可を与えておく（許可の確認画面で止まらないように）。
(for i in $(seq 1 300); do
  if adb shell pm grant $PKG android.permission.RECORD_AUDIO 2>/dev/null; then
    adb shell pm grant $PKG android.permission.POST_NOTIFICATIONS || true
    echo "permissions granted"
    break
  fi
  sleep 1
done) &
# 様子がわかるよう、5秒ごとに画面を撮っておく。
(n=0; while true; do n=$((n+1)); adb exec-out screencap -p > android_shots/$(printf %03d $n).png 2>/dev/null; sleep 5; done) &
SHOTS_PID=$!
timeout 1200 flutter test integration_test/app_test.dart -d emulator-5554 2>&1 | tee drive.log
kill $SHOTS_PID 2>/dev/null
adb logcat -d -t 4000 > android_shots/logcat.txt || true
cp drive.log android_shots/ || true
# 小さすぎる（真っ黒・撮れていない）画像は消す。
find android_shots -name '*.png' -size -20k -delete
grep -Eq "All tests passed|🎉 1 test passed" drive.log && ! grep -Eq "\(failed\)|[0-9]+ failed" drive.log

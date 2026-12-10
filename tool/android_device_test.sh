#!/bin/bash
# 仮想 Android で試験を動かす（GitHub Actions の仮想スマホの中で使う）。
PKG=jp.lecturenotes.lecture_notes
# アプリが入ったらすぐ、マイクと通知の許可を与えておく（許可の確認画面で止まらないように）。
(for i in $(seq 1 300); do
  if adb shell pm grant $PKG android.permission.RECORD_AUDIO 2>/dev/null; then
    adb shell pm grant $PKG android.permission.POST_NOTIFICATIONS || true
    echo "permissions granted"
    break
  fi
  sleep 1
done) &
timeout 1200 flutter test integration_test/app_test.dart -d emulator-5554 2>&1 | tee drive.log
adb logcat -d -t 3000 > logcat.txt || true
grep -Eq "All tests passed|🎉 1 test passed" drive.log && ! grep -Eq "\(failed\)|[0-9]+ failed" drive.log

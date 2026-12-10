import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

/// 仮想スマホでの試験を動かし、撮った画面を screenshots/ に保存する。
Future<void> main() => integrationDriver(
  onScreenshot: (name, bytes, [args]) async {
    final file = File('screenshots/$name.png');
    await file.create(recursive: true);
    await file.writeAsBytes(bytes);
    return true;
  },
);

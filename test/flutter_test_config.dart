import 'dart:async';

import 'package:lecture_notes/services/l10n.dart';

/// テストは日本語の画面で確かめる。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  L10n.override = true;
  await testMain();
}

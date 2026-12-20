import 'dart:io';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'l10n.dart';

/// 画面を消したり別のアプリに切り替えたりしても、録音を止めないための仕組み。
///
/// Android は、通知を出している「フォアグラウンドサービス」がある間は
/// アプリを止めず、マイクも使わせてくれる。録音中は通知に「録音中」と出る。
class BackgroundRecording {
  /// iPhone は「バックグラウンドで音声を使う」設定（Info.plist）だけで録音を続けられる。
  static bool get _needed => Platform.isAndroid;

  static void init() {
    if (!_needed) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'recording',
        channelName: tr('録音中の通知', 'Recording notification'),
        channelDescription: tr('録音しているあいだ表示されます。', 'Shown while recording.'),
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
        allowAutoRestart: false,
        // true にすると、ホームに戻った瞬間（アプリの画面が見えなくなった時）に
        // この仕組みが止まってしまう。履歴から消したときに止めるのは
        // AndroidManifest の android:stopWithTask="true" が受け持つ。
        stopWithTask: false,
      ),
    );
  }

  static Future<void> start(String title) async {
    if (!_needed) return;
    // Android 13 以降は、通知を出すのに許可がいる。
    if (await FlutterForegroundTask.checkNotificationPermission() !=
        NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    // 電池を長持ちさせる機能に止められないよう、その対象から外す許可を求める。
    // （「バッテリーの最適化を停止しますか？」と聞かれる）
    if (!await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    }
    if (await FlutterForegroundTask.isRunningService) return;
    final result = await FlutterForegroundTask.startService(
      serviceId: 1001,
      serviceTypes: [ForegroundServiceTypes.microphone],
      notificationTitle: tr('会議を録音中', 'Recording a meeting'),
      notificationText: title,
    );
    if (result is ServiceRequestFailure) throw result.error;
  }

  static Future<void> stop() async {
    if (!_needed) return;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  }
}

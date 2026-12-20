import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lecture_notes/main.dart';
import 'package:lecture_notes/services/l10n.dart';
import 'package:lecture_notes/services/lecture_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 仮想スマホでアプリを起動し、ふだんの操作を一通りしてみる試験。
/// 録音の中身や AI の要約は、本物のキーが無いので試さない。
void main() {
  // 試験は日本語の画面で行う（仮想スマホは英語設定のため）。
  L10n.override = true;
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  var shotCount = 0;

  Future<void> wait(WidgetTester t, [int ms = 1500]) async {
    for (var i = 0; i < ms ~/ 100; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  // 画面の保存は、撮影係（flutter drive）がいるときだけ行う。
  const takeShots = bool.fromEnvironment('SHOTS');

  Future<void> shot(WidgetTester t, String name) async {
    await wait(t, 800);
    if (!takeShots) return;
    if (Platform.isAndroid && shotCount == 0) {
      await binding.convertFlutterSurfaceToImage();
      await wait(t, 300);
    }
    shotCount++;
    await binding.takeScreenshot(
      '${shotCount.toString().padLeft(2, '0')}_$name',
    );
  }

  Future<void> tapText(WidgetTester t, String text) async {
    final f = find.text(text);
    await t.ensureVisible(f.first);
    await wait(t, 300);
    await t.tap(f.first);
    await wait(t);
  }

  testWidgets('ふだんの操作を一通り', (t) async {
    // わざと正しくないキーを入れておく（録音画面がエラーを正しく出すかを見る）。
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await prefs.setString('deepgram_api_key', 'test-invalid-key');

    // 要約のある会議を1つ用意しておく。
    final store = await LectureStore.open();
    for (final l in await store.list()) {
      await store.delete(l);
    }
    var l = await store.create(title: '12/10 定例会議');
    l = await store.save(
      l,
      transcript: '話者1：では始めます。\n話者2：展示会の件です。\n話者1：ブースは2コマにしましょう。',
      duration: const Duration(minutes: 42),
      lineStarts: [0, 3.5, 8],
    );
    await store.saveSummary(
      l,
      '【会議の概要】\n展示会の準備について話し合った。\n\n【決定事項】\n・ブースは2コマ借りる [00:08]',
    );

    await t.pumpWidget(const LectureNotesApp());
    await wait(t, 3000);

    // はじめての人への案内
    expect(find.text('録音するだけで、議事録に'), findsOneWidget);
    await shot(t, 'guide1');
    await tapText(t, '次へ');
    await shot(t, 'guide2');
    await tapText(t, '次へ');
    await shot(t, 'guide3');
    await tapText(t, 'はじめる');
    // キーが入っているので「設定をしましょう」は出ない。
    expect(find.text('はじめに設定をしましょう'), findsNothing);
    expect(find.text('12/10 定例会議'), findsOneWidget);
    await shot(t, 'home');

    // よく出る言葉
    await tapText(t, 'よく出る言葉');
    await t.enterText(find.byType(TextField).last, '山田太郎\n株式会社サンプル');
    await wait(t, 500);
    await shot(t, 'terms');
    await tapText(t, '保存');
    expect(find.text('2個の言葉を登録しました'), findsOneWidget);

    // バックアップ
    await tapText(t, 'バックアップ');
    expect(find.text('バックアップを作る'), findsOneWidget);
    await shot(t, 'backup');
    await t.tapAt(const Offset(20, 100));
    await wait(t);

    // 設定
    await tapText(t, '設定');
    expect(find.text('サーバーにつなぐ'), findsOneWidget);
    await shot(t, 'settings');
    await tapText(t, '詳しい設定');
    await shot(t, 'settings_keys');
    await tapText(t, '保存');

    // 会議を開く
    await tapText(t, '12/10 定例会議');
    expect(find.textContaining('展示会の準備'), findsOneWidget);
    await shot(t, 'summary');

    // 要約を直す
    await tapText(t, '直す');
    await t.enterText(
      find.byType(TextField),
      '【会議の概要】\n展示会の準備について話し合い、担当を決めた。\n\n【決定事項】\n・ブースは2コマ借りる [00:08]',
    );
    await wait(t, 500);
    await shot(t, 'summary_edit');
    await tapText(t, '保存');
    expect(find.textContaining('担当を決めた'), findsOneWidget);

    // 会議名を変える
    await t.tap(find.byTooltip('会議名を変える'));
    await wait(t);
    await t.enterText(find.byType(TextField), '展示会の打ち合わせ');
    await tapText(t, '保存');
    expect(find.text('展示会の打ち合わせ'), findsOneWidget);

    // 作り直しの部分
    await tapText(t, '要約を作り直す');
    await shot(t, 'summary_redo');

    // 文字起こし
    await tapText(t, '文字起こし');
    expect(find.textContaining('ブースは2コマにしましょう'), findsOneWidget);
    await shot(t, 'transcript');

    // 一覧に戻ると、新しい名前になっている
    await t.pageBack();
    await wait(t);
    expect(find.text('展示会の打ち合わせ'), findsOneWidget);

    // 録音（キーが正しくないので、エラーが出て戻れること）
    await tapText(t, '録音を始める');
    expect(find.text('会議名'), findsOneWidget);
    await shot(t, 'record_title');
    await t.tap(find.widgetWithText(FilledButton, '録音を始める'));
    // つながらなかったことを伝え、戻れるボタンが出るまで待つ（最大30秒）。
    final back = find.text('戻る');
    final save = find.text('保存して終える');
    for (var i = 0; i < 60; i++) {
      await wait(t, 500);
      if (back.evaluate().isNotEmpty || save.evaluate().isNotEmpty) break;
    }
    await shot(t, 'record_error');
    expect(find.textContaining('鍵'), findsOneWidget);
    expect(
      back.evaluate().length + save.evaluate().length,
      greaterThan(0),
      reason: '録音できないときに、戻るボタンが出ること',
    );
    if (back.evaluate().isNotEmpty) {
      await t.tap(back);
    } else if (save.evaluate().isNotEmpty) {
      await t.tap(save);
    }
    await wait(t, 3000);
    await shot(t, 'after_record');
    expect(find.text('ファイルから作る'), findsOneWidget);
    // 録音できなかった会議は一覧に残らない。
    expect(find.text('会議の一覧（1件）'), findsOneWidget);

    // 使い方をもう一度見られる
    await t.tap(find.byTooltip('使い方'));
    await wait(t);
    expect(find.text('録音するだけで、議事録に'), findsOneWidget);
    await tapText(t, 'とばす');
    expect(find.text('ファイルから作る'), findsOneWidget);
  });

  testWidgets('英語の画面', (t) async {
    L10n.override = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();

    await t.pumpWidget(const LectureNotesApp());
    await wait(t, 3000);

    expect(find.text('Just record, and get minutes'), findsOneWidget);
    await shot(t, 'en_guide1');
    await tapText(t, 'Next');
    await tapText(t, 'Next');
    await shot(t, 'en_guide3');
    await tapText(t, 'Get started');
    await wait(t, 1500);
    if (find.text('Later').evaluate().isNotEmpty) {
      await shot(t, 'en_setup');
      await tapText(t, 'Later');
    }
    expect(find.text('Start recording'), findsWidgets);
    await shot(t, 'en_home');

    await tapText(t, 'Settings');
    expect(find.text('Connect to the server'), findsOneWidget);
    await shot(t, 'en_settings');
    await t.pageBack();
    await wait(t);

    // 会議を1つ開いて、要約と文字起こしの画面を見る。
    final store = await LectureStore.open();
    for (final l in await store.list()) {
      await store.delete(l);
    }
    var l = await store.create(title: 'Weekly sync');
    l = await store.save(
      l,
      transcript: 'Speaker 1: Let us begin.\nSpeaker 2: About the trade show.',
      duration: const Duration(minutes: 12),
      lineStarts: [0, 3.5],
    );
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(const LectureNotesApp());
    await wait(t, 3000);
    await tapText(t, 'Weekly sync');
    await shot(t, 'en_summary_tab');
    await tapText(t, 'Transcript');
    await shot(t, 'en_transcript_tab');
    L10n.override = true;
  });
}

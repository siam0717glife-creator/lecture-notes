import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_notes/services/audio_import.dart';
import 'package:lecture_notes/services/deepgram_transcriber.dart';
import 'package:lecture_notes/services/lecture_note_prompt.dart';
import 'package:lecture_notes/services/lecture_store.dart';
import 'package:lecture_notes/services/settings.dart';
import 'package:lecture_notes/services/summary_styles.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('ファイルの文字起こし結果を行・時刻・話者に直す', () {
    final raw = jsonEncode({
      'metadata': {'duration': 75.5},
      'results': {
        'utterances': [
          {'start': 0.5, 'end': 3.0, 'transcript': 'こんにちは 皆さん', 'speaker': 0},
          {'start': 3.2, 'end': 6.0, 'transcript': '始めます', 'speaker': 0},
          {'start': 7.0, 'end': 9.0, 'transcript': 'はい', 'speaker': 1},
          {'start': 9.5, 'end': 9.8, 'transcript': '', 'speaker': 1},
        ],
      },
    });
    final r = AudioImport.parse(raw);
    expect(r.lines, ['話者1：こんにちは皆さん', '始めます', '話者2：はい']);
    expect(r.starts, [0.5, 3.2, 7.0]);
    expect(r.duration, const Duration(milliseconds: 75500));
  });

  test('区切りが無いときは全文を1行にする', () {
    final raw = jsonEncode({
      'results': {
        'channels': [
          {
            'alternatives': [
              {'transcript': 'テスト です'},
            ],
          },
        ],
      },
    });
    expect(AudioImport.parse(raw).lines, ['テストです']);
  });

  test('登録した言葉を keyterm として送る', () {
    final uri = DeepgramTranscriber.buildUri(
      model: 'nova-3',
      language: 'ja',
      keyterms: ['山田', '見積書'],
    );
    expect(uri.queryParametersAll['keyterm'], ['山田', '見積書']);
    final none = AudioImport.buildUri(model: 'nova-3', language: 'ja');
    expect(none.queryParameters.containsKey('keyterm'), isFalse);
    expect(none.queryParameters['utterances'], 'true');
  });

  test('要約の種類ごとに見出しが変わり、登録語が入る', () {
    final sales = LectureNotePrompt.instructionsFor(
      SummaryStyle.sales,
      terms: ['株式会社サンプル'],
    );
    expect(sales, contains('【お客様の要望・課題】'));
    expect(sales, contains('【商談の概要】以外'));
    expect(sales, contains('株式会社サンプル'));
    expect(
      LectureNotePrompt.instructionsFor(SummaryStyle.meeting),
      LectureNotePrompt.instructions,
    );
    for (final st in SummaryStyle.all) {
      expect(SummaryStyle.byId(st.id), st);
    }
    expect(SummaryStyle.byId('???'), SummaryStyle.meeting);
  });

  test('登録語は改行や読点で分けて重複を除く', () async {
    SharedPreferences.setMockInitialValues({});
    final s = await AppSettings.load();
    await s.setTermsText('山田太郎\n株式会社サンプル、見積書\n\n山田太郎 ');
    expect(s.terms, ['山田太郎', '株式会社サンプル', '見積書']);
  });

  test('会議名を変えても中身は残る', () async {
    final store = LectureStore(Directory.systemTemp.createTempSync('rename'));
    var l = await store.create(title: '前の名前');
    l = await store.save(l, transcript: 'こんにちは');
    final renamed = await store.rename(l, '新しい名前');
    final list = await store.list();
    expect(list.single.title, '新しい名前');
    expect(await store.readTranscript(renamed), 'こんにちは');
  });
}

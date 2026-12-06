import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_notes/services/free_summarizer.dart';
import 'package:lecture_notes/services/local_summarizer.dart';

void main() {
  test('短い会議は1回で議事録にし、書いた分から届く', () async {
    final calls = <String>[];
    final s = LocalSummarizer((
      system,
      user, {
      maxOutputTokens = 0,
      onToken,
    }) async {
      calls.add(user);
      onToken?.call('【会議の概要】');
      onToken?.call('テスト');
      return '【会議の概要】テスト';
    }, modelName: 'test');
    final events = await s.summarize(title: 't', transcript: 'こんにちは').toList();
    expect(calls, hasLength(1));
    final text = events.whereType<SummaryText>().map((e) => e.text).join();
    expect(text, '【会議の概要】テスト');
    expect(events.first, isA<SummaryModel>());
  });

  test('長い会議は分けてメモにし、長ければ縮めてからまとめる', () async {
    var parts = 0, shrinks = 0, finals = 0;
    final s = LocalSummarizer((
      system,
      user, {
      maxOutputTokens = 0,
      onToken,
    }) async {
      if (system.contains('半分くらい')) {
        shrinks++;
        return '・短いメモ';
      }
      if (system.contains('一部分')) {
        parts++;
        return '・メモ${'あ' * 300}';
      }
      finals++;
      onToken?.call('議事録');
      return '議事録';
    }, modelName: 'test');
    final transcript = List.generate(100, (i) => '話者1：${'い' * 100}').join('\n');
    final events = await s
        .summarize(title: 't', transcript: transcript)
        .toList();
    expect(parts, greaterThan(5));
    expect(shrinks, greaterThan(0));
    expect(finals, 1);
    expect(events.whereType<SummaryText>().single.text, '議事録');
  });

  test('失敗はエラーとして届く', () async {
    final s = LocalSummarizer((
      system,
      user, {
      maxOutputTokens = 0,
      onToken,
    }) async {
      throw Exception('だめ');
    }, modelName: 'test');
    expect(s.summarize(title: 't', transcript: 'a').toList(), throwsException);
  });
}

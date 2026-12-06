import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_notes/services/summary_times.dart';

void main() {
  test('時刻の書き方', () {
    expect(SummaryTimes.format(5), '00:05');
    expect(SummaryTimes.format(754.9), '12:34');
    expect(SummaryTimes.format(3754), '1:02:34');
  });

  test('文字起こしの行に時刻を付ける', () {
    expect(
      SummaryTimes.addTimes('話者1：こんにちは\n\nはい', [3, null, 75]),
      '[00:03] 話者1：こんにちは\n\n[01:15] はい',
    );
    expect(SummaryTimes.addTimes('a\nb', [1]), 'a\nb');
    expect(SummaryTimes.addTimes('a', null), 'a');
  });

  test('要約から時刻を取り出す', () {
    final parts = SummaryTimes.split('・料金を上げる [12:34]\n・担当は田中 ［1：02：05］');
    expect(parts.map((p) => p.seconds).toList(), [null, 754.0, null, 3725.0]);
    expect(parts[1].text, '12:34');
    expect(parts[3].text, '1:02:05');
    expect(SummaryTimes.hasTimes('【決定事項】なし'), isFalse);
  });
}

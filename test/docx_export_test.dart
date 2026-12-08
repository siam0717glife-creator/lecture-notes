import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_notes/services/docx_export.dart';

void main() {
  test('議事録の Word ファイルを作る', () {
    final bytes = DocxExport.build(
      title: '定例会 <A&B>',
      date: DateTime(2026, 12, 8, 9, 5),
      duration: const Duration(minutes: 30),
      attendees: ['田中', '話者2'],
      summary: '【会議の概要】\n予算を決めた。\n\n【決定事項】\n・来月から新料金 [12:34]',
    );
    final zip = ZipDecoder().decodeBytes(bytes);
    final doc = utf8.decode(zip.findFile('word/document.xml')!.content);
    expect(doc, contains('定例会 &lt;A&amp;B&gt;'));
    expect(doc, contains('2026年12月8日 9:05'));
    expect(doc, contains('田中、話者2'));
    expect(doc, contains('【決定事項】'));
    expect(doc, contains('・来月から新料金 （12:34）'));
    expect(zip.findFile('[Content_Types].xml'), isNotNull);
  });
}

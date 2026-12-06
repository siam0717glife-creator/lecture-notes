import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_notes/services/kanji_fix.dart';

void main() {
  test('簡体字を日本の漢字に直し、日本語はそのまま', () {
    expect(KanjiFix.apply('会议で讨论した'), '会議で討論した');
    expect(KanjiFix.apply('来月から新しい料金にする [12:34]'), '来月から新しい料金にする [12:34]');
  });
}

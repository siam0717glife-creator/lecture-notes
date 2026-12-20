import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_notes/services/l10n.dart';
import 'package:lecture_notes/services/languages.dart';
import 'package:lecture_notes/services/lecture_note_prompt.dart';
import 'package:lecture_notes/services/summary_styles.dart';

void main() {
  tearDown(() => L10n.override = true);

  test('日本語と英語を切り替える', () {
    L10n.override = true;
    expect(tr('保存', 'Save'), '保存');
    expect(SummaryStyle.meeting.label, '会議');
    expect(MeetingLanguage.labelOf('en'), '英語');
    expect(LectureNotePrompt.englishRule, isEmpty);

    L10n.override = false;
    expect(tr('保存', 'Save'), 'Save');
    expect(SummaryStyle.meeting.label, 'Meeting');
    expect(MeetingLanguage.labelOf('en'), 'English');
    expect(
      LectureNotePrompt.instructionsFor(SummaryStyle.sales),
      contains('英語で書く'),
    );
  });
}

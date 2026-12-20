import 'dart:async';

import 'free_summarizer.dart';
import 'lecture_note_prompt.dart';
import 'l10n.dart';

/// AI に1回お願いする。[onToken] には書いた分から少しずつ届く。
typedef LocalGenerate = Future<String> Function(
  String system,
  String user, {
  int maxOutputTokens,
  void Function(String token)? onToken,
});

/// スマホの中の小さな AI で議事録を作る。
///
/// スマホの AI は一度に読める量が少ない（約4000トークン）ので、
/// 文字起こしを小さく分けてメモにし、メモが長ければさらに縮め、最後に議事録にまとめる。
class LocalSummarizer {
  final LocalGenerate generate;
  final String modelName;
  LocalSummarizer(this.generate, {required this.modelName});

  /// 1回で議事録にできる文字起こしの長さ（文字数）。
  static const singlePassChars = 1800;

  /// 分けるときの1つ分の大きさ（文字数）。
  static const partChars = 1600;

  /// 最後のまとめに渡せるメモの長さ（文字数）。超えたら縮める。
  static const notesChars = 1800;

  static const _partSystem =
      'あなたは会議の議事録係です。会議の文字起こしの一部分から、大事な内容を日本語の箇条書きで短く書き出してください。'
      '誰が何を言ったか、決まったこと、やること（担当・期限）、数字・日付・固有名詞を残してください。'
      '行の頭の [12:34] のような時刻は、各項目の最後に [12:34] の形で残してください。'
      '文字起こしが英語や中国語でも日本語で書いてください。中国語の簡体字は使わず、日本の漢字で書いてください。'
      '人名・社名・専門用語は、文字起こしにある漢字をそのまま書き写してください。文字起こしに無いことは書かないでください。';

  static const _shrinkSystem =
      'あなたは会議の議事録係です。下のメモを、決まったこと・やること・数字・日付・固有名詞・[12:34] の時刻を残したまま、'
      '半分くらいの長さの日本語の箇条書きにまとめ直してください。漢字はメモにある表記をそのまま使い、中国語の簡体字は使わないでください。書かれていないことは足さないでください。';

  static const _kanjiRule =
      '・日本語の漢字を正しく使う。中国語の簡体字（议・论・时 など）は使わない。人名・社名・専門用語は、渡された文章の表記をそのまま書き写す。\n';

  Stream<SummaryEvent> summarize({
    required String title,
    required String transcript,
    DateTime? date,
    Duration? duration,
    String system = LectureNotePrompt.instructions,
  }) {
    final out = StreamController<SummaryEvent>();
    () async {
      try {
        out.add(SummaryModel(modelName));
        var material = transcript;
        var isNotes = false;
        if (transcript.length > singlePassChars) {
          final parts = FreeSummarizer.split(transcript, partChars);
          final notes = <String>[];
          for (var i = 0; i < parts.length; i++) {
            out.add(
              SummaryProgress(
                tr(
                  'スマホの中の AI が読んでいます（${parts.length}つに分けた${i + 1}つ目）…',
                  'On-device AI is reading (part ${i + 1} of ${parts.length})…',
                ),
              ),
            );
            final note = await generate(
              _partSystem,
              '会議名: $title\n\n<transcript>\n${parts[i]}\n</transcript>',
              maxOutputTokens: 600,
            );
            notes.add(note.trim());
          }
          material = notes.join('\n');
          isNotes = true;
          // メモが長すぎれば、いくつかずつ縮める（最大3回）。
          for (
            var round = 0;
            round < 3 && material.length > notesChars;
            round++
          ) {
            final groups = FreeSummarizer.split(material, notesChars);
            final shorter = <String>[];
            for (var i = 0; i < groups.length; i++) {
              out.add(
                SummaryProgress(
                  tr(
                    'メモを短くまとめています（${groups.length}つ中${i + 1}つ目）…',
                    'Condensing notes (${i + 1} of ${groups.length})…',
                  ),
                ),
              );
              shorter.add(
                (await generate(
                  _shrinkSystem,
                  groups[i],
                  maxOutputTokens: 600,
                )).trim(),
              );
            }
            material = shorter.join('\n');
          }
        }
        out.add(SummaryProgress(tr('議事録を書いています…', 'Writing the minutes…')));
        await generate(
          isNotes
              ? '$system$_kanjiRule\n下にあるのは、文字起こしそのものではなく、会議を部分ごとに書き出したメモです。これをもとに会議全体の議事録を書いてください。'
              : '$system$_kanjiRule',
          LectureNotePrompt.userMessage(
            title: title,
            transcript: material,
            date: date,
            duration: duration,
          ),
          maxOutputTokens: 1200,
          onToken: (t) => out.add(SummaryText(t)),
        );
      } catch (e, s) {
        out.addError(e, s);
      } finally {
        await out.close();
      }
    }();
    return out.stream;
  }
}

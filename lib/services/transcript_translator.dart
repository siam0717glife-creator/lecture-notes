import 'free_summarizer.dart';
import 'l10n.dart';

/// 英語や中国語の文字起こしを、無料の AI で日本語に訳す。
///
/// 行の並びを元の文字起こしと同じに保つ（行ごとの時刻で再生できるように）。
/// そのため行に番号を付けて送り、番号ごとに訳を受け取る。
/// 「話者1：」などの名前は訳さずにそのまま残す。
class TranscriptTranslator {
  /// 1回に送る大きさ（文字数）。
  static const chunkChars = 6000;

  static const instructions = '''
あなたは会議の通訳者です。下の会議の文字起こし（英語・中国語など）を、自然な日本語に訳してください。
・各行の頭の [番号] はそのまま残し、1行ずつ訳して、同じ番号の行に書く。行をまとめたり分けたりしない。
・音声認識の聞き間違いは、文脈から正しい意味を推測して訳す。
・人名・社名・製品名は、日本語で一般的な書き方にし、わかりにくければ原語を（）で添える。
・すでに日本語の行は、そのまま書く。
・訳文以外（説明やあいさつ）は書かない。
''';

  static final _label = RegExp(r'^([^：\n]{1,20})：');
  static final _numbered = RegExp(r'^\s*\[(\d+)\]\s?(.*)$');

  final FreeSummarizer _ai;
  TranscriptTranslator(this._ai);

  /// [transcript] を日本語にした全文を返す。[onProgress] に進み具合を知らせる。
  ///
  /// [speakerLabels] は訳さない名前を見分けるため、「話者1」などの名前の一覧。
  Future<String> translate(
    String transcript, {
    Set<String> speakerLabels = const {},
    void Function(int done, int total)? onProgress,
  }) async {
    final lines = transcript.split('\n');
    final labels = <String>[];
    final bodies = <String>[];
    for (final line in lines) {
      final m = _label.firstMatch(line);
      if (m != null && speakerLabels.contains(m.group(1))) {
        labels.add(m.group(0)!);
        bodies.add(line.substring(m.end));
      } else {
        labels.add('');
        bodies.add(line);
      }
    }
    final chunks = splitIndexes(bodies, chunkChars);
    final all = await _ai.listModels();
    final models = FreeSummarizer.rankModels(all, chunkChars * 3 + 4000);
    if (models.isEmpty) {
      throw SummarizeException(
        tr(
          '今使える無料の AI が見つかりませんでした。時間をおいて試してください。',
          'No free AI is available right now. Please try again later.',
        ),
      );
    }
    final out = [...bodies];
    for (var c = 0; c < chunks.length; c++) {
      onProgress?.call(c, chunks.length);
      final idx = chunks[c];
      final numbered = [
        for (final i in idx)
          if (bodies[i].trim().isNotEmpty) '[$i] ${bodies[i]}',
      ].join('\n');
      if (numbered.isEmpty) continue;
      final answer = await _ai.complete(models, instructions, numbered);
      parseNumbered(answer).forEach((i, text) {
        if (idx.contains(i) && text.trim().isNotEmpty) out[i] = text.trim();
      });
    }
    onProgress?.call(chunks.length, chunks.length);
    return [for (var i = 0; i < out.length; i++) '${labels[i]}${out[i]}']
        .join('\n');
  }

  /// 行を、合計が [size] 文字ほどになるかたまりに分け、行番号の一覧で返す。
  static List<List<int>> splitIndexes(List<String> lines, int size) {
    final chunks = <List<int>>[];
    var current = <int>[];
    var length = 0;
    for (var i = 0; i < lines.length; i++) {
      if (current.isNotEmpty && length + lines[i].length > size) {
        chunks.add(current);
        current = [];
        length = 0;
      }
      current.add(i);
      length += lines[i].length;
    }
    if (current.isNotEmpty) chunks.add(current);
    return chunks;
  }

  /// 「[12] 訳文」の形の答えを、番号→訳文の対応にする。
  static Map<int, String> parseNumbered(String answer) {
    final result = <int, String>{};
    int? last;
    for (final line in answer.split('\n')) {
      final m = _numbered.firstMatch(line);
      if (m != null) {
        last = int.parse(m.group(1)!);
        result[last] = m.group(2)!;
      } else if (last != null && line.trim().isNotEmpty) {
        // 1行の訳が折り返されたときは、同じ番号につなげる。
        result[last] = '${result[last]} ${line.trim()}';
      }
    }
    return result;
  }
}

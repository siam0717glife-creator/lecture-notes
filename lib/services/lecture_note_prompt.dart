/// Claude アプリ（無料プラン）に渡して、議事録の形の要約を作ってもらうための文章。
///
/// API を使わないのでお金はかからない。共有ボタンでこの文章を Claude アプリに送り、
/// 返ってきた要約をコピーしてアプリに貼り付けて保存する。
class LectureNotePrompt {
  static const instructions = '''
あなたは会議の議事録を作る優秀なアシスタントです。
下にあるのは会議を音声認識で文字起こししたテキストです。聞き間違いや言い直しが含まれるので、文脈から正しい内容を推測して整理してください。
「話者1：」「田中：」のように行の頭にある名前は、その発言をした人です。名前が無い行は、直前と同じ人の発言です。
参加者があとで読み返したり、欠席した人に共有したりすることを想定し、日本語で次の形式の議事録を書いてください。

【会議の概要】
2〜4文で、何について話し合い、どうなったかを説明する。

【決定事項】
・会議で決まったことを箇条書きにする。決まったことが無ければ「なし」と書く。

【やること】
・内容（担当：名前、期限：日付）の形で書く。担当や期限が話されていなければ「未定」と書く。

【話し合った内容】
・議題ごとに、主な意見と誰が言ったかを箇条書きにする。

【次回までの課題・保留事項】
・結論が出なかったことや、次回に持ち越したこと。無ければ「なし」と書く。

ルール:
・見出しは【】、箇条書きは「・」を使う。Markdown の記号（#、*、**）は使わない。
・文字起こしに無い内容を作り足さない。不明な部分は「（聞き取り不明）」と書く。
・文字起こしが英語・中国語など日本語以外の言葉でも、議事録は必ず自然な日本語で書く。人名・社名・製品名などは、わかりやすいよう原語を（）で添える。
・数字・金額・日付・期限・固有名詞は、文字起こしにある通りに正確に書く。
・「〜しておきます」「〜お願いします」のような発言は、やることとして拾い、言った人や頼まれた人を担当にする。
・相づちや雑談、同じ話の繰り返しは省き、大事な内容を漏らさない。
・書き終えたら、決定事項とやることに抜けや誤りがないか、文字起こしと見比べて確かめてから出す。
''';

  /// 長い会議を分けて要約するときの、1つ目の段階（部分ごとのメモ）の指示。
  static const partInstructions = '''
あなたは会議の議事録を作る優秀なアシスタントです。
下にあるのは、長い会議の文字起こしの一部分です。聞き間違いや言い直しが含まれるので、文脈から正しい内容を推測してください。
「話者1：」「田中：」のように行の頭にある名前は、その発言をした人です。名前が無い行は、直前と同じ人の発言です。
文字起こしが日本語以外の言葉でも、日本語で書いてください。
あとで全体の議事録にまとめるための材料として、この部分で話された内容を、誰が何を言ったか・決まったこと・やること（担当・期限）・数字や日付・固有名詞を漏らさず、日本語の箇条書きで書き出してください。
文字起こしに無い内容は作り足さないでください。
''';

  /// 会議の日時や長さ。要約の手がかりとして一緒に渡す。
  static String meetingInfo({DateTime? date, Duration? duration}) {
    final parts = <String>[];
    if (date != null) {
      parts.add(
        '日時: ${date.year}年${date.month}月${date.day}日 ${date.hour}:${date.minute.toString().padLeft(2, '0')}',
      );
    }
    if (duration != null && duration > Duration.zero) {
      parts.add('長さ: 約${(duration.inSeconds / 60).ceil()}分');
    }
    return parts.join('\n');
  }

  /// AI に渡す、会議の情報と文字起こし（指示の部分は含まない）。
  static String userMessage({
    required String title,
    required String transcript,
    DateTime? date,
    Duration? duration,
  }) {
    final info = meetingInfo(date: date, duration: duration);
    return '会議名: $title\n${info.isEmpty ? '' : '$info\n'}\n'
        '<transcript>\n$transcript\n</transcript>\n\n'
        'この会議の議事録を作ってください。';
  }

  static String build({
    required String title,
    required String transcript,
    DateTime? date,
    Duration? duration,
  }) =>
      '$instructions\n${userMessage(title: title, transcript: transcript, date: date, duration: duration)}';
}

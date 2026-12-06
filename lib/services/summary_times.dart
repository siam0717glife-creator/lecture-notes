/// 要約の中の [12:34] のような時刻を扱う。
///
/// 要約を作るとき、文字起こしの各行の頭に録音の時刻を付けて AI に渡し、
/// 要約の項目ごとに根拠となる発言の時刻を書いてもらう。
/// 画面ではその時刻をボタンにして、押すとその場面から再生する。
class SummaryTimes {
  /// 秒を「12:34」や「1:02:34」の形にする。
  static String format(double seconds) {
    final s = seconds.floor().clamp(0, 1 << 31);
    final h = s ~/ 3600, m = (s ~/ 60) % 60, sec = s % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  /// 文字起こしの各行の頭に [12:34] を付ける。行と時刻の数が合わなければそのまま返す。
  static String addTimes(String transcript, List<double?>? starts) {
    final lines = transcript.split('\n');
    if (starts == null || starts.length != lines.length) return transcript;
    return [
      for (var i = 0; i < lines.length; i++)
        starts[i] == null || lines[i].trim().isEmpty
            ? lines[i]
            : '[${format(starts[i]!)}] ${lines[i]}',
    ].join('\n');
  }

  /// [12:34]、［12：34］、[1:02:34] を見つける。
  static final pattern = RegExp(
    r'[\[［]\s*(?:(\d{1,2})[:：])?(\d{1,3})[:：](\d{2})\s*[\]］]',
  );

  /// 要約を、普通の文字と時刻（秒）に分ける。時刻の部分は seconds が入る。
  static List<({String text, double? seconds})> split(String summary) {
    final parts = <({String text, double? seconds})>[];
    var last = 0;
    for (final m in pattern.allMatches(summary)) {
      if (m.start > last) {
        parts.add((text: summary.substring(last, m.start), seconds: null));
      }
      final h = int.parse(m.group(1) ?? '0');
      final min = int.parse(m.group(2)!);
      final sec = int.parse(m.group(3)!);
      final total = (h * 3600 + min * 60 + sec).toDouble();
      parts.add((text: format(total), seconds: total));
      last = m.end;
    }
    if (last < summary.length) {
      parts.add((text: summary.substring(last), seconds: null));
    }
    return parts;
  }

  static bool hasTimes(String summary) => pattern.hasMatch(summary);
}

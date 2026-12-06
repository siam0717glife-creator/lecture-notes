/// 会議で話す言語。Deepgram の言語コードと、画面に出す名前。
class MeetingLanguage {
  final String code;
  final String label;
  const MeetingLanguage(this.code, this.label);

  static const all = [
    MeetingLanguage('ja', '日本語'),
    MeetingLanguage('en', '英語'),
    MeetingLanguage('zh-CN', '中国語（普通話・簡体字）'),
    MeetingLanguage('zh-TW', '中国語（普通話・繁体字）'),
    MeetingLanguage('zh-HK', '広東語'),
    MeetingLanguage('multi', '英語と日本語がまざる'),
  ];

  static String labelOf(String code) =>
      all.firstWhere((l) => l.code == code, orElse: () => all.first).label;

  /// 日本語以外の会議か（訳す必要があるか）。
  static bool isForeign(String code) => code != 'ja';
}

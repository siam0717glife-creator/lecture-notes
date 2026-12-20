import 'l10n.dart';

/// 会議で話す言語。Deepgram の言語コードと、画面に出す名前。
class MeetingLanguage {
  final String code;
  final String _labelJa;
  final String _labelEn;
  const MeetingLanguage(this.code, this._labelJa, this._labelEn);

  /// 画面に出す名前（スマホの言語に合わせる）。
  String get label => tr(_labelJa, _labelEn);

  static const all = [
    MeetingLanguage('ja', '日本語', 'Japanese'),
    MeetingLanguage('en', '英語', 'English'),
    MeetingLanguage('zh-CN', '中国語（普通話・簡体字）', 'Chinese (Mandarin, Simplified)'),
    MeetingLanguage('zh-TW', '中国語（普通話・繁体字）', 'Chinese (Mandarin, Traditional)'),
    MeetingLanguage('zh-HK', '広東語', 'Cantonese'),
    MeetingLanguage('multi', '英語と日本語がまざる', 'Mixed English and Japanese'),
  ];

  static String labelOf(String code) =>
      all.firstWhere((l) => l.code == code, orElse: () => all.first).label;

  /// 日本語以外の会議か（訳す必要があるか）。
  static bool isForeign(String code) => code != 'ja';
}

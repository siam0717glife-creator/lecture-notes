import 'package:shared_preferences/shared_preferences.dart';
import 'l10n.dart';

/// アプリの設定（音声認識のAPIキーなど）を端末に保存する。
///
/// 試作版のため、APIキーはアプリの設定画面から入力して端末内に保存する。
/// 他の人に配る段階では、キーを中継サーバー側に移す。
class AppSettings {
  static const _keyDeepgramApiKey = 'deepgram_api_key';
  static const _keyModel = 'deepgram_model';
  static const _keyOpenRouterKey = 'openrouter_api_key';
  static const _keyLanguage = 'meeting_language';
  static const _keySummaryMethod = 'summary_method';
  static const _keyLocalModel = 'local_model';
  static const _keyServerUrl = 'server_url';
  static const _keyTerms = 'terms';
  static const _keySummaryStyle = 'summary_style';
  static const _keyInviteCode = 'invite_code';
  static const _keyOnboarded = 'onboarded';
  static const defaultModel = 'nova-3';

  final SharedPreferences _prefs;
  AppSettings(this._prefs);

  static Future<AppSettings> load() async =>
      AppSettings(await SharedPreferences.getInstance());

  /// はじめての人への案内を見終わったか。
  bool get onboarded => _prefs.getBool(_keyOnboarded) ?? false;
  Future<void> setOnboarded() => _prefs.setBool(_keyOnboarded, true);

  String get deepgramApiKey => _prefs.getString(_keyDeepgramApiKey) ?? '';
  Future<void> setDeepgramApiKey(String value) =>
      _prefs.setString(_keyDeepgramApiKey, value.trim());

  String get model => _prefs.getString(_keyModel) ?? defaultModel;
  Future<void> setModel(String value) => _prefs.setString(
    _keyModel,
    value.trim().isEmpty ? defaultModel : value.trim(),
  );

  String get openRouterKey => _prefs.getString(_keyOpenRouterKey) ?? '';
  Future<void> setOpenRouterKey(String value) =>
      _prefs.setString(_keyOpenRouterKey, value.trim());

  /// 最後に選んだ会議の言語。次の録音でも最初からこれを選んでおく。
  String get language =>
      _prefs.getString(_keyLanguage) ?? (L10n.isJa ? 'ja' : 'en');
  Future<void> setLanguage(String value) =>
      _prefs.setString(_keyLanguage, value);

  /// よく出る言葉（人名・社名・専門用語）。文字起こしと要約で正しく書かせる。
  List<String> get terms => (_prefs.getString(_keyTerms) ?? '')
      .split(RegExp(r'[\n、,]'))
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty)
      .toSet()
      .toList();
  String get termsText => terms.join('\n');
  Future<void> setTermsText(String value) => _prefs.setString(_keyTerms, value);

  /// 要約の種類（会議・商談など）。
  String get summaryStyle => _prefs.getString(_keySummaryStyle) ?? 'meeting';
  Future<void> setSummaryStyle(String value) =>
      _prefs.setString(_keySummaryStyle, value);

  /// 運営者のサーバー。最初から入れておき、利用者は招待コードを入れるだけで使える。
  static const defaultServerUrl =
      'https://gijiroku-server.siam0717glife.workers.dev';

  /// 中継サーバーのアドレス。空にしたときも運営者のサーバーを使う。
  String get serverUrl {
    final v = _prefs.getString(_keyServerUrl) ?? '';
    return v.isEmpty ? defaultServerUrl : v;
  }

  Future<void> setServerUrl(String value) {
    var v = value.trim();
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    if (v.isNotEmpty && !v.startsWith('http')) v = 'https://$v';
    return _prefs.setString(_keyServerUrl, v);
  }

  /// 中継サーバーを使うための招待コード。
  String get inviteCode => _prefs.getString(_keyInviteCode) ?? '';
  Future<void> setInviteCode(String value) =>
      _prefs.setString(_keyInviteCode, value.trim());

  /// サーバーにつなぐ設定があれば、キーなしで使う。
  bool get useServer => serverUrl.isNotEmpty && inviteCode.isNotEmpty;

  /// 文字起こしができるか（サーバーか Deepgram のキーがある）。
  bool get canTranscribe => useServer || deepgramApiKey.isNotEmpty;

  /// ①の自動要約・翻訳ができるか（サーバーか OpenRouter のキーがある）。
  bool get canSummarize => useServer || openRouterKey.isNotEmpty;

  /// 要約の方法（auto: ①アプリで自動、app: ②AIアプリ、local: ③スマホの中）。まだ選んでいなければ null。
  String? get summaryMethod => _prefs.getString(_keySummaryMethod);
  Future<void> setSummaryMethod(String value) =>
      _prefs.setString(_keySummaryMethod, value);

  /// ③で使う AI（standard / precise）。
  String get localModel => _prefs.getString(_keyLocalModel) ?? 'standard';
  Future<void> setLocalModel(String value) =>
      _prefs.setString(_keyLocalModel, value);
}

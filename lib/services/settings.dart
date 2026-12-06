import 'package:shared_preferences/shared_preferences.dart';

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
  static const defaultModel = 'nova-3';

  final SharedPreferences _prefs;
  AppSettings(this._prefs);

  static Future<AppSettings> load() async =>
      AppSettings(await SharedPreferences.getInstance());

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
  String get language => _prefs.getString(_keyLanguage) ?? 'ja';
  Future<void> setLanguage(String value) =>
      _prefs.setString(_keyLanguage, value);

  /// 要約の方法（auto: ①アプリで自動、app: ②AIアプリ、local: ③スマホの中）。まだ選んでいなければ null。
  String? get summaryMethod => _prefs.getString(_keySummaryMethod);
  Future<void> setSummaryMethod(String value) =>
      _prefs.setString(_keySummaryMethod, value);

  /// ③で使う AI（standard / precise）。
  String get localModel => _prefs.getString(_keyLocalModel) ?? 'standard';
  Future<void> setLocalModel(String value) =>
      _prefs.setString(_keyLocalModel, value);
}

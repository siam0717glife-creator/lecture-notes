import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';

/// スマホの中で動く AI（Google が公開している小型の AI「Gemma 4 E2B」）。
///
/// インターネットに文字起こしを送らずに要約できる。はじめに約2.6GBのダウンロードが要る。
class OnDeviceAi {
  static const name = 'Gemma 4 E2B（スマホの中）';
  static final _variant = LiteRtLmModels.gemma4E2bIt.generic;
  static const _idPart = 'gemma-4-E2B-it';

  /// ダウンロードの大きさ（GB）。
  static double get sizeGb => _variant.file.sizeBytes / 1e9;

  static Future<void>? _init;
  static Future<void> _ready() => _init ??= FlutterEdgeAi.initialize(
    inferenceEngines: const [LiteRtLmEngine()],
  );

  static Future<List<String>> _installed() async {
    await _ready();
    final ids = await FlutterEdgeAi.listInstalledModels();
    return [
      for (final id in ids)
        if (id.contains(_idPart)) id,
    ];
  }

  static Future<bool> isInstalled() async => (await _installed()).isNotEmpty;

  /// AI をダウンロードする。[onProgress] は 0〜100。
  static Future<void> download(
    void Function(int percent) onProgress, {
    CancelToken? cancel,
  }) async {
    await _ready();
    var builder = FlutterEdgeAi.installModelFromCatalog(_variant)
        .withProgress(onProgress);
    if (cancel != null) builder = builder.withCancelToken(cancel);
    await builder.install();
  }

  /// 容量を空けるため、ダウンロードした AI を消す。
  static Future<void> remove() async {
    for (final id in await _installed()) {
      await FlutterEdgeAi.uninstallModel(id);
    }
  }

  InferenceModel? _model;

  Future<InferenceModel> _open() async {
    if (_model != null) return _model!;
    await _ready();
    // すでに入っていればダウンロードせず、使う AI として選ぶだけ。
    await FlutterEdgeAi.installModelFromCatalog(_variant).install();
    return _model = await FlutterEdgeAi.getActiveModel(
      defaults: _variant.runtimeDefaults,
      maxTokens: 4096,
      supportImage: false,
      supportAudio: false,
    );
  }

  /// 1回お願いして、答えの全文を返す。毎回まっさらな状態で読む。
  Future<String> generate(
    String system,
    String user, {
    int maxOutputTokens = 1024,
    void Function(String token)? onToken,
  }) async {
    final model = await _open();
    final session = await model.openSession(
      systemInstruction: system,
      temperature: 0.3,
      maxOutputTokens: maxOutputTokens,
    );
    try {
      await session.addQueryChunk(Message.text(text: user, isUser: true));
      final buf = StringBuffer();
      await for (final token in session.getResponseAsync()) {
        buf.write(token);
        onToken?.call(token);
      }
      return buf.toString();
    } finally {
      await session.close();
    }
  }

  /// メモリを空ける。
  Future<void> close() async {
    await _model?.close();
    _model = null;
  }
}

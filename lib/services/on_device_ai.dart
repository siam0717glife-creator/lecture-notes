import 'dart:io';

import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';

import 'kanji_fix.dart';
import 'l10n.dart';

/// スマホの中で使える AI の種類。
enum LocalModel {
  /// Gemma 4 E2B。小さく速い。
  standard('standard', '標準', 'Standard', 'Gemma 4 E2B', 'gemma-4-E2B-it'),

  /// Gemma 4 E4B。大きく遅いが、日本語や漢字が少し正確。
  precise('precise', '高精度', 'High accuracy', 'Gemma 4 E4B', 'gemma-4-E4B-it');

  final String id;
  final String _labelJa;
  final String _labelEn;
  final String modelName;
  final String _idPart;
  const LocalModel(
    this.id,
    this._labelJa,
    this._labelEn,
    this.modelName,
    this._idPart,
  );

  /// 画面に出す名前（スマホの言語に合わせる）。
  String get label => tr(_labelJa, _labelEn);

  LiteRtLmVariant get _variant => switch (this) {
    LocalModel.standard => LiteRtLmModels.gemma4E2bIt.generic,
    LocalModel.precise => LiteRtLmModels.gemma4E4bIt.generic,
  };

  /// ダウンロードの大きさ（GB）。
  double get sizeGb => _variant.file.sizeBytes / 1e9;

  static LocalModel byId(String? id) =>
      values.firstWhere((m) => m.id == id, orElse: () => standard);
}

/// スマホの中で動く AI（Google が公開している小型の AI「Gemma 4」）。
///
/// インターネットに文字起こしを送らずに要約できる。はじめに数GBのダウンロードが要る。
class OnDeviceAi {
  final LocalModel kind;
  OnDeviceAi(this.kind);

  /// この端末で使えるか。iPhone 用の部品はまだ無いので、今は Android だけ。
  static bool get supported => Platform.isAndroid;

  String get name => tr(
    '${kind.modelName}（スマホの中・${kind.label}）',
    '${kind.modelName} (on device, ${kind.label})',
  );

  static Future<void>? _init;
  static Future<void> _ready() => _init ??= FlutterEdgeAi.initialize(
    inferenceEngines: const [LiteRtLmEngine()],
  );

  static Future<List<String>> _installed(LocalModel kind) async {
    await _ready();
    final ids = await FlutterEdgeAi.listInstalledModels();
    return [
      for (final id in ids)
        if (id.contains(kind._idPart)) id,
    ];
  }

  static Future<bool> isInstalled(LocalModel kind) async =>
      (await _installed(kind)).isNotEmpty;

  /// AI をダウンロードする。[onProgress] は 0〜100。
  static Future<void> download(
    LocalModel kind,
    void Function(int percent) onProgress, {
    CancelToken? cancel,
  }) async {
    await _ready();
    var builder = FlutterEdgeAi.installModelFromCatalog(kind._variant)
        .withProgress(onProgress);
    if (cancel != null) builder = builder.withCancelToken(cancel);
    await builder.install();
  }

  /// 容量を空けるため、ダウンロードした AI を消す。
  static Future<void> remove(LocalModel kind) async {
    for (final id in await _installed(kind)) {
      await FlutterEdgeAi.uninstallModel(id);
    }
  }

  InferenceModel? _model;

  Future<InferenceModel> _open() async {
    if (_model != null) return _model!;
    await _ready();
    // すでに入っていればダウンロードせず、使う AI として選ぶだけ。
    await FlutterEdgeAi.installModelFromCatalog(kind._variant).install();
    return _model = await FlutterEdgeAi.getActiveModel(
      defaults: kind._variant.runtimeDefaults,
      maxTokens: 4096,
      supportImage: false,
      supportAudio: false,
    );
  }

  /// 1回お願いして、答えの全文を返す。毎回まっさらな状態で読む。
  ///
  /// 漢字の書き間違いを減らすため、いちばん確かな字だけを選ばせ（topK 1）、
  /// まざった中国語の簡体字は日本の漢字に直す。
  Future<String> generate(
    String system,
    String user, {
    int maxOutputTokens = 1024,
    void Function(String token)? onToken,
  }) async {
    final model = await _open();
    final session = await model.openSession(
      systemInstruction: system,
      temperature: 0.1,
      topK: 1,
      maxOutputTokens: maxOutputTokens,
    );
    try {
      await session.addQueryChunk(Message.text(text: user, isUser: true));
      final buf = StringBuffer();
      await for (final token in session.getResponseAsync()) {
        final fixed = KanjiFix.apply(token);
        buf.write(fixed);
        onToken?.call(fixed);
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

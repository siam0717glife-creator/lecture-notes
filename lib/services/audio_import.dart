import 'dart:convert';
import 'dart:io';

import 'transcript_buffer.dart';
import 'l10n.dart';

/// 録音・動画ファイルを文字起こしした結果。
class ImportedTranscript {
  /// 文字起こしの各行（話す人が変わった行の頭に「話者N：」）。
  final List<String> lines;

  /// 各行を話し始めた時刻（秒）。lines と同じ順。
  final List<double?> starts;

  final Duration duration;

  const ImportedTranscript(this.lines, this.starts, this.duration);

  String get text => lines.join('\n');
}

class AudioImportException implements Exception {
  final String message;
  const AudioImportException(this.message);
  @override
  String toString() => message;
}

/// 録音ファイルや動画ファイルを Deepgram に送り、まとめて文字起こしする。
class AudioImport {
  static Uri buildUri({
    required String model,
    required String language,
    List<String> keyterms = const [],
  }) => Uri.https('api.deepgram.com', '/v1/listen', {
    'model': model,
    'language': language,
    'punctuate': 'true',
    'smart_format': 'true',
    'diarize': 'true',
    // 話の区切りごとに分けて返してもらう（1区切り＝1行）。
    'utterances': 'true',
    if (keyterms.isNotEmpty) 'keyterm': keyterms.take(100).toList(),
  });

  /// Deepgram の答えを、文字起こしの行と時刻に直す。
  static ImportedTranscript parse(String raw) {
    final Map<String, dynamic> json = jsonDecode(raw);
    final utterances =
        (json['results']?['utterances'] as List?) ?? const <dynamic>[];
    final lines = <String>[];
    final starts = <double?>[];
    int? lastSpeaker;
    double end = 0;
    for (final u in utterances) {
      if (u is! Map) continue;
      final text = normalizeJapanese(
        (u['transcript'] as String?)?.trim() ?? '',
      );
      if (u['end'] is num) end = (u['end'] as num).toDouble();
      if (text.isEmpty) continue;
      final speaker = u['speaker'] is int ? u['speaker'] as int : null;
      if (speaker != null && speaker != lastSpeaker) {
        lines.add('${TranscriptBuffer.speakerLabel(speaker)}：$text');
        lastSpeaker = speaker;
      } else {
        lines.add(text);
      }
      starts.add(u['start'] is num ? (u['start'] as num).toDouble() : null);
    }
    // 区切りが返ってこなかったときは、全文を1行にする。
    if (lines.isEmpty) {
      final alts =
          (json['results']?['channels'] as List?)?.firstOrNull?['alternatives']
              as List?;
      final text = normalizeJapanese(
        (alts?.firstOrNull?['transcript'] as String?)?.trim() ?? '',
      );
      if (text.isNotEmpty) {
        lines.add(text);
        starts.add(0);
      }
    }
    final total = json['metadata']?['duration'];
    final seconds = total is num ? total.toDouble() : end;
    return ImportedTranscript(
      lines,
      starts,
      Duration(milliseconds: (seconds * 1000).round()),
    );
  }

  /// [auth] は「Token キー」か「Bearer 合い鍵」。
  static Future<ImportedTranscript> transcribe(
    File file, {
    required String auth,
    String model = 'nova-3',
    String language = 'ja',
    List<String> keyterms = const [],
  }) async {
    try {
      return await _send(file, auth, model, language, keyterms);
    } on _BadRequest {
      // 言葉の登録に対応していない言語などでは断られるので、登録なしでもう一度。
      if (keyterms.isEmpty) {
        throw AudioImportException(
          tr(
            'このファイルは文字起こしできませんでした。音声か動画のファイルか確認してください。',
            'This file could not be transcribed. Make sure it is an audio or video file.',
          ),
        );
      }
      try {
        return await _send(file, auth, model, language, const []);
      } on _BadRequest {
        throw AudioImportException(
          tr(
            'このファイルは文字起こしできませんでした。音声か動画のファイルか確認してください。',
            'This file could not be transcribed. Make sure it is an audio or video file.',
          ),
        );
      }
    }
  }

  static Future<ImportedTranscript> _send(
    File file,
    String auth,
    String model,
    String language,
    List<String> keyterms,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);
    try {
      final req = await client.postUrl(
        buildUri(model: model, language: language, keyterms: keyterms),
      );
      req.headers.set(HttpHeaders.authorizationHeader, auth);
      req.headers.set(HttpHeaders.contentTypeHeader, contentType(file.path));
      req.contentLength = await file.length();
      await req.addStream(file.openRead());
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      switch (res.statusCode) {
        case 200:
          return parse(body);
        case 400:
          throw _BadRequest();
        case 401:
        case 403:
          throw AudioImportException(
            tr(
              '文字起こしの鍵が正しくないようです。設定を確認してください。',
              'The transcription key seems to be wrong. Please check Settings.',
            ),
          );
        case 402:
          throw AudioImportException(
            tr('Deepgram の残高が足りません。', 'Your Deepgram balance is insufficient.'),
          );
        case 413:
          throw AudioImportException(
            tr('ファイルが大きすぎます（2GB まで）。', 'The file is too large (2 GB max).'),
          );
        default:
          throw AudioImportException(
            tr(
              '文字起こしに失敗しました（${res.statusCode}）。',
              'Transcription failed (${res.statusCode}).',
            ),
          );
      }
    } on SocketException {
      throw AudioImportException(
        tr(
          'つながりません。通信を確認してください。',
          'Cannot connect. Please check your connection.',
        ),
      );
    } finally {
      client.close();
    }
  }

  /// 拡張子からファイルの種類を決める。わからなければ Deepgram に判断を任せる。
  static String contentType(String path) {
    final ext = path.split('.').last.toLowerCase();
    return switch (ext) {
      'mp3' => 'audio/mpeg',
      'm4a' || 'aac' => 'audio/mp4',
      'wav' => 'audio/wav',
      'ogg' || 'opus' => 'audio/ogg',
      'flac' => 'audio/flac',
      'amr' => 'audio/amr',
      'webm' => 'video/webm',
      'mp4' || 'm4v' => 'video/mp4',
      'mov' => 'video/quicktime',
      '3gp' => 'video/3gpp',
      _ => 'application/octet-stream',
    };
  }
}

class _BadRequest implements Exception {}

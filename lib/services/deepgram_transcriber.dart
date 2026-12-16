import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:web_socket_channel/io.dart';

import 'server_client.dart';

/// 音声認識から届いた1件の結果。
class TranscriptEvent {
  final String text;
  final bool isFinal;

  /// 話している人の番号（0から）。わからないときは null。
  final int? speaker;

  /// この文を話し始めた、録音開始からの秒数。
  final double? start;
  const TranscriptEvent(
    this.text, {
    required this.isFinal,
    this.speaker,
    this.start,
  });
}

/// Deepgram のストリーミング音声認識に音声を送り、結果を受け取る。
///
/// 音声は 16kHz・モノラル・16bit PCM で送る。
class DeepgramTranscriber {
  final String apiKey;
  final String model;
  final String language;
  static const sampleRate = 16000;

  /// 切れている間にためておく音声の上限（16kHz・16bit で約5分）。
  static const maxPendingBytes = sampleRate * 2 * 60 * 5;

  IOWebSocketChannel? _channel;
  Completer<void> _closed = Completer<void>();
  final _events = StreamController<TranscriptEvent>.broadcast();
  final _status = StreamController<bool>.broadcast();
  final _pending = Queue<Uint8List>();
  int _pendingBytes = 0;

  /// 録音開始から受け取った音声の合計（バイト）。時刻の計算に使う。
  int _audioBytes = 0;
  bool _finishing = false;
  bool _reconnecting = false;

  /// テスト用に接続先を差し替えるとき指定する。
  final Uri? endpoint;

  /// つなぐたびに合い鍵をもらう関数（中継サーバーを使うとき）。
  /// 指定があれば apiKey の代わりにこれを使う。
  final Future<String> Function()? fetchToken;

  /// 聞き取りやすくしたい言葉（人名・社名・専門用語）。
  final List<String> keyterms;

  /// 言葉の登録を断られたら、登録なしでつなぐ。
  bool _useKeyterms = true;

  /// サーバーからもらった合い鍵（10分有効）。つなぎ直しのたびにもらうと
  /// 1日の回数を使い切ってしまうので、有効なうちは使い回す。
  String? _token;
  DateTime? _tokenAt;

  DeepgramTranscriber({
    this.keyterms = const [],
    this.apiKey = '',
    this.fetchToken,
    this.model = 'nova-3',
    this.language = 'ja',
    this.endpoint,
  });

  Stream<TranscriptEvent> get events => _events.stream;

  /// つながっているか（false: 切れてつなぎ直し中、true: つながり直した）。
  Stream<bool> get connection => _status.stream;

  static Uri buildUri({
    required String model,
    required String language,
    List<String> keyterms = const [],
  }) {
    return Uri.https('api.deepgram.com', '/v1/listen', {
      'model': model,
      'language': language,
      'encoding': 'linear16',
      'sample_rate': '$sampleRate',
      'channels': '1',
      'interim_results': 'true',
      'punctuate': 'true',
      'smart_format': 'true',
      'endpointing': '300',
      // 声の違いで話している人を見分ける（話者分離）。
      'diarize': 'true',
      if (keyterms.isNotEmpty) 'keyterm': keyterms.take(100).toList(),
    }).replace(scheme: 'wss');
  }

  /// Deepgram の結果メッセージを読み取る。文字が無いものは null。
  ///
  /// [offset] は、この接続で最初に送った音声が録音開始から何秒の位置か。
  static TranscriptEvent? parseMessage(String raw, {double offset = 0}) {
    final Map<String, dynamic> json = jsonDecode(raw);
    if (json['type'] != 'Results') return null;
    final alts = (json['channel']?['alternatives'] as List?) ?? const [];
    if (alts.isEmpty) return null;
    final text = (alts.first['transcript'] as String?)?.trim() ?? '';
    final isFinal = json['is_final'] == true;
    if (text.isEmpty && !isFinal) return null;
    return TranscriptEvent(
      text,
      isFinal: isFinal,
      speaker: mainSpeaker(alts.first['words'] as List?),
      start: json['start'] is num ? offset + (json['start'] as num) : null,
    );
  }

  /// 単語ごとの話者番号から、この文で一番多く話している人を選ぶ。
  static int? mainSpeaker(List? words) {
    final counts = <int, int>{};
    for (final w in words ?? const []) {
      final s = w is Map ? w['speaker'] : null;
      if (s is int) counts[s] = (counts[s] ?? 0) + 1;
    }
    if (counts.isEmpty) return null;
    return counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  /// 最初の接続。キーの間違いなどで失敗したら例外になる。
  Future<void> connect() async {
    _finishing = false;
    try {
      await _open();
    } catch (_) {
      // 言葉の登録に対応していない言語などでは断られるので、登録なしでもう一度。
      if (!_useKeyterms || keyterms.isEmpty) rethrow;
      _useKeyterms = false;
      await _open();
    }
  }

  Future<void> _open() async {
    final auth = fetchToken != null
        ? 'Bearer ${await _getToken()}'
        : 'Token $apiKey';
    final channel = IOWebSocketChannel.connect(
      endpoint ??
          buildUri(
            model: model,
            language: language,
            keyterms: _useKeyterms ? keyterms : const [],
          ),
      headers: {HttpHeaders.authorizationHeader: auth},
      // 電波が切れたことに早く気づけるよう、定期的に相手の応答を確かめる。
      pingInterval: const Duration(seconds: 5),
    );
    try {
      await channel.ready;
    } catch (_) {
      // 合い鍵が古くなって断られたかもしれないので、次は新しくもらう。
      _token = null;
      rethrow;
    }
    if (_finishing && _reconnecting) {
      // つなぎ直している間に録音が終わった。
      await channel.sink.close();
      return;
    }
    _channel = channel;
    _closed = Completer<void>();
    // Deepgram の時刻は接続ごとに0から数えるので、録音全体での位置に直す。
    final offset = (_audioBytes - _pendingBytes) / (sampleRate * 2);
    channel.stream.listen(
      (message) {
        if (message is! String) return;
        final event = parseMessage(message, offset: offset);
        if (event != null) _events.add(event);
      },
      onError: (_) {
        // 切断は onDone でまとめて扱う。
      },
      onDone: () {
        if (!_closed.isCompleted) _closed.complete();
        if (_channel == channel) _channel = null;
        if (!_finishing) _reconnect();
      },
    );
    // 切れている間にたまった音声を、つながり直した後にまとめて送る。
    while (_pending.isNotEmpty && _channel == channel) {
      channel.sink.add(_pending.removeFirst());
    }
    _pendingBytes = 0;
  }

  Future<String> _getToken() async {
    final at = _tokenAt;
    if (_token != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 8)) {
      return _token!;
    }
    final token = await fetchToken!();
    _token = token;
    _tokenAt = DateTime.now();
    return token;
  }

  /// 通信が切れたら、つながるまで間隔を空けながら何度でもつなぎ直す。
  Future<void> _reconnect() async {
    if (_reconnecting) return;
    _reconnecting = true;
    _setConnected(false);
    var wait = const Duration(seconds: 1);
    while (!_finishing) {
      await Future.delayed(wait);
      if (_finishing) break;
      try {
        await _open();
        _setConnected(true);
        break;
      } catch (e) {
        if (e is ServerException && e.fatal) {
          // 今日の上限などで、つなぎ直せない。画面に知らせて止める。
          if (!_events.isClosed) _events.addError(e);
          break;
        }
        if (wait < const Duration(seconds: 8)) wait *= 2;
      }
    }
    _reconnecting = false;
  }

  void _setConnected(bool value) {
    if (!_status.isClosed) _status.add(value);
  }

  void sendAudio(Uint8List pcm) {
    _audioBytes += pcm.length;
    final channel = _channel;
    if (channel != null) {
      channel.sink.add(pcm);
      return;
    }
    // つながっていない間は音声をためておく（多すぎる分は古い方から捨てる）。
    _pending.add(pcm);
    _pendingBytes += pcm.length;
    while (_pendingBytes > maxPendingBytes && _pending.isNotEmpty) {
      _pendingBytes -= _pending.removeFirst().length;
    }
  }

  /// 残りの結果を受け取ってから接続を閉じる。
  /// 一時停止の始め。話している途中の文を確定してもらう。
  void finalize() => _channel?.sink.add(jsonEncode({'type': 'Finalize'}));

  /// 一時停止中、音声を送らなくても接続が切られないよう合図を送る。
  void keepAlive() => _channel?.sink.add(jsonEncode({'type': 'KeepAlive'}));

  Future<void> finish() async {
    _finishing = true;
    final channel = _channel;
    if (channel == null) return;
    channel.sink.add(jsonEncode({'type': 'CloseStream'}));
    try {
      // サーバーが最後の結果を送り終えて接続を閉じるのを待つ。
      await _closed.future.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      // 返事が来なくても、こちらから閉じて終わる。
    }
    await channel.sink.close();
    _channel = null;
  }

  Future<void> dispose() async {
    await finish();
    await _events.close();
    await _status.close();
  }
}

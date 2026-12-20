import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'lecture_note_prompt.dart';
import 'settings.dart';
import 'l10n.dart';

/// 要約の途中経過。画面に出す。
sealed class SummaryEvent {
  const SummaryEvent();
}

/// いま何をしているか（例: 「3つに分けた1つ目をまとめています」）。
class SummaryProgress extends SummaryEvent {
  final String message;
  const SummaryProgress(this.message);
}

/// 要約に使う AI が決まった。
class SummaryModel extends SummaryEvent {
  final String model;
  const SummaryModel(this.model);
}

/// 要約の本文。届いた分から少しずつ来る。
class SummaryText extends SummaryEvent {
  final String text;
  const SummaryText(this.text);
}

/// OpenRouter の無料モデルで、会議の文字起こしから議事録を作る。
///
/// OpenRouter は色々な会社の AI をまとめて使えるサービスで、無料で使えるモデルもある。
/// 無料モデルは入れ替わることがあるので、使う直前に一覧を取り、日本語が得意そうで
/// 文字起こしが入りきる大きさのものを選ぶ。混んでいたら次のモデルで試す。
/// 長い会議は、部分ごとにメモを作ってから全体をまとめる（そのほうが漏れにくい）。
class FreeSummarizer {
  static const host = 'openrouter.ai';

  /// 1回で送る文字起こしの上限（文字数）。これより長ければ分けてまとめる。
  static const singlePassChars = 40000;

  /// 分けるときの1つ分の大きさ（文字数）。
  static const partChars = 20000;

  /// 日本語の要約が上手な順（名前の一部で探す）。
  static const preferred = [
    'deepseek-chat',
    'deepseek-v3',
    'qwen3.5',
    'qwen3-235b',
    'kimi-k2',
    'glm-4',
    'deepseek-r1',
    'qwen3',
    'gpt-oss-120b',
    'llama-3.3-70b',
    'gemma-3-27b',
    'mistral-small',
  ];

  /// 要約に向かないモデル（プログラム用・画像用など）。
  static const _unsuitable = [
    'coder',
    'guard',
    'embed',
    'vision',
    'audio',
    'tts',
    'image',
  ];

  final String apiKey;
  final Uri Function(String path) _uri;

  FreeSummarizer({required this.apiKey, Uri Function(String path)? uri})
    : _uri = uri ?? ((path) => Uri.https(host, path));

  /// 設定に合わせて作る。中継サーバーがあれば、招待コードでサーバーにつなぐ。
  /// サーバーは OpenRouter と同じ形で答えるので、ほかの処理はそのまま使える。
  factory FreeSummarizer.fromSettings(AppSettings s) => s.useServer
      ? FreeSummarizer(
          apiKey: s.inviteCode,
          uri: (path) => Uri.parse('${s.serverUrl}$path'),
        )
      : FreeSummarizer(apiKey: s.openRouterKey);

  /// 無料モデルの一覧から、使う順に並べた候補を返す。
  ///
  /// [needTokens] は、文字起こしと指示と答えが入りきるのに必要な大きさ。
  static List<String> rankModels(List<dynamic> models, int needTokens) {
    final free = <({String id, int context, int rank})>[];
    for (final m in models) {
      if (m is! Map) continue;
      final id = m['id'];
      if (id is! String) continue;
      // 名前が「:free」で終わる AI だけを使う。料金表が0でも、検索代などで
      // 少しお金がかかる AI があり、残高がマイナスになって止められたため。
      final isFree = id.endsWith(':free');
      if (!isFree) continue;
      final lower = id.toLowerCase();
      if (_unsuitable.any(lower.contains)) continue;
      final outputs = (m['architecture'] as Map?)?['output_modalities'];
      if (outputs is List && !outputs.contains('text')) continue;
      final context = (m['context_length'] as num?)?.toInt() ?? 0;
      if (context < needTokens) continue;
      final rank = preferred.indexWhere(lower.contains);
      free.add((
        id: id,
        context: context,
        rank: rank < 0 ? preferred.length : rank,
      ));
    }
    free.sort((a, b) {
      final r = a.rank.compareTo(b.rank);
      return r != 0 ? r : b.context.compareTo(a.context);
    });
    return [for (final f in free) f.id];
  }

  /// 文字起こしを、行の切れ目で [size] 文字ほどずつに分ける。
  static List<String> split(String transcript, int size) {
    final parts = <String>[];
    final buf = StringBuffer();
    for (final line in transcript.split('\n')) {
      if (buf.isNotEmpty && buf.length + line.length > size) {
        parts.add(buf.toString());
        buf.clear();
      }
      if (buf.isNotEmpty) buf.write('\n');
      buf.write(line);
    }
    if (buf.isNotEmpty) parts.add(buf.toString());
    return parts;
  }

  /// 日本語はおおよそ1文字1トークンとして、必要な大きさを見積もる。
  static int estimateTokens(String text) => text.length + 6000;

  Stream<SummaryEvent> summarize({
    required String title,
    required String transcript,
    DateTime? date,
    Duration? duration,
    String system = LectureNotePrompt.instructions,
    String extraRules = '',
  }) async* {
    yield SummaryProgress(
      tr('使える無料の AI を探しています…', 'Looking for an available free AI…'),
    );
    final all = await listModels();

    if (transcript.length <= singlePassChars) {
      final models = rankModels(all, estimateTokens(transcript));
      if (models.isEmpty) {
        throw SummarizeException(
          tr(
            '今使える無料の AI が見つかりませんでした。時間をおいて試してください。',
            'No free AI is available right now. Please try again later.',
          ),
        );
      }
      yield SummaryProgress(tr('要約を書いています…', 'Writing the summary…'));
      yield* _ask(
        models,
        system,
        LectureNotePrompt.userMessage(
          title: title,
          transcript: transcript,
          date: date,
          duration: duration,
        ),
        stream: true,
      );
      return;
    }

    // 長い会議: 部分ごとにメモを作ってから、全体をまとめる。
    final parts = split(transcript, partChars);
    final partModels = rankModels(all, estimateTokens(parts.first) + 4000);
    if (partModels.isEmpty) {
      throw SummarizeException(
        tr(
          '今使える無料の AI が見つかりませんでした。時間をおいて試してください。',
          'No free AI is available right now. Please try again later.',
        ),
      );
    }
    final notes = <String>[];
    for (var i = 0; i < parts.length; i++) {
      yield SummaryProgress(
        tr(
          '長い会議なので${parts.length}つに分けて読んでいます（${i + 1}つ目）…',
          'Long meeting, reading it in ${parts.length} parts (part ${i + 1})…',
        ),
      );
      final buf = StringBuffer();
      await for (final e in _ask(
        partModels,
        LectureNotePrompt.partInstructions + extraRules,
        '会議名: $title\n（全${parts.length}部分のうち${i + 1}番目）\n\n<transcript>\n${parts[i]}\n</transcript>',
        stream: false,
      )) {
        if (e is SummaryText) buf.write(e.text);
      }
      notes.add('■ ${i + 1}番目の部分のメモ\n${buf.toString().trim()}');
    }
    final joined = notes.join('\n\n');
    final finalModels = rankModels(all, estimateTokens(joined));
    if (finalModels.isEmpty) {
      throw SummarizeException(
        tr(
          '今使える無料の AI が見つかりませんでした。時間をおいて試してください。',
          'No free AI is available right now. Please try again later.',
        ),
      );
    }
    yield SummaryProgress(
      tr('全体の議事録にまとめています…', 'Combining into the full minutes…'),
    );
    yield* _ask(
      finalModels,
      '$system\n下にあるのは、文字起こしそのものではなく、長い会議を部分ごとに書き出したメモです。これをもとに会議全体の議事録を書いてください。',
      LectureNotePrompt.userMessage(
        title: title,
        transcript: joined,
        date: date,
        duration: duration,
      ),
      stream: true,
    );
  }

  Future<List<dynamic>> listModels() async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(_uri('/api/v1/models'));
      // サーバー経由のときは招待コードが要る（OpenRouter はキーがあっても問題ない）。
      if (apiKey.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
      }
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        throw SummarizeException(
          tr(
            'AI の一覧を取れませんでした（${describeHttpError(res.statusCode, body)}）。',
            'Could not get the AI list (${describeHttpError(res.statusCode, body)}).',
          ),
        );
      }
      return (jsonDecode(body) as Map)['data'] as List? ?? const [];
    } on SocketException {
      throw SummarizeException(
        tr(
          'インターネットにつながっていないようです。通信を確認してください。',
          'You seem to be offline. Please check your connection.',
        ),
      );
    } finally {
      client.close();
    }
  }

  /// 候補のモデルを順に試し、答えの全文を返す（翻訳などに使う）。
  Future<String> complete(
    List<String> models,
    String system,
    String user,
  ) async {
    final buf = StringBuffer();
    await for (final e in _ask(models, system, user, stream: false)) {
      if (e is SummaryText) buf.write(e.text);
    }
    return buf.toString();
  }

  /// 候補のモデルを順に試す。混雑や回数制限なら次のモデルへ（最大4つ）。
  Stream<SummaryEvent> _ask(
    List<String> models,
    String system,
    String user, {
    required bool stream,
  }) async* {
    SummarizeException? last;
    for (final model in models.take(4)) {
      var sent = false;
      try {
        await for (final e in _askOne(model, system, user)) {
          if (!sent) {
            sent = true;
            if (stream) yield SummaryModel(model);
          }
          yield e;
        }
        if (!sent) {
          throw _Retry(
            tr('$model からの答えが空でした。', 'The answer from $model was empty.'),
          );
        }
        return;
      } on _Retry catch (e) {
        // 書き始めてから止まったものは、やり直すと文章が二重になるのでそこで終える。
        if (sent) {
          throw SummarizeException(
            tr(
              '要約の途中で止まりました。もう一度試してください。（${e.message}）',
              'The summary stopped partway. Please try again. (${e.message})',
            ),
          );
        }
        last = SummarizeException(e.message);
      }
    }
    throw last ?? SummarizeException(tr('要約できませんでした。', 'Could not summarize.'));
  }

  Stream<SummaryEvent> _askOne(
    String model,
    String system,
    String user,
  ) async* {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);
    try {
      final req = await client.postUrl(_uri('/api/v1/chat/completions'));
      req.headers
        ..contentType = ContentType.json
        ..set(HttpHeaders.authorizationHeader, 'Bearer $apiKey')
        ..set('X-Title', 'Gijiroku');
      req.add(
        utf8.encode(
          jsonEncode({
            'model': model,
            'stream': true,
            'temperature': 0.3,
            // 考えてから書く AI は、考える分も文字数を使うので多めにとり、考えは短めにさせる。
            'max_tokens': 12000,
            'reasoning': {'effort': 'low', 'exclude': true},
            'messages': [
              {'role': 'system', 'content': system},
              {'role': 'user', 'content': user},
            ],
          }),
        ),
      );
      final res = await req.close();
      if (res.statusCode != 200) {
        final body = await res.transform(utf8.decoder).join();
        final message = describeHttpError(res.statusCode, body);
        if (res.statusCode == 401 ||
            res.statusCode == 403 ||
            isDailyLimit(body)) {
          throw SummarizeException(message);
        }
        throw _Retry(message);
      }
      // 返事が途中で止まったまま待ち続けないよう、2分なにも届かなければあきらめる。
      await for (final line
          in res
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .timeout(const Duration(minutes: 2))) {
        if (!line.startsWith('data:')) {
          continue; // 「: OPENROUTER PROCESSING」などは読み飛ばす
        }
        final data = line.substring(5).trim();
        if (data == '[DONE]') break;
        Map<String, dynamic> json;
        try {
          json = jsonDecode(data) as Map<String, dynamic>;
        } on FormatException {
          continue;
        }
        final text = handleChunk(json);
        if (text != null && text.isNotEmpty) yield SummaryText(text);
      }
    } on SocketException {
      throw _Retry(tr('通信が切れました。', 'Connection lost.'));
    } on HttpException {
      throw _Retry(tr('通信が切れました。', 'Connection lost.'));
    } on TimeoutException {
      throw _Retry(tr('AI から返事が来なくなりました。', 'The AI stopped responding.'));
    } finally {
      client.close(force: true);
    }
  }

  /// ストリームの1かたまりから本文を取り出す。考え中（reasoning）の部分は出さない。
  static String? handleChunk(Map<String, dynamic> json) {
    final error = json['error'];
    if (error is Map) throw _Retry('${error['message'] ?? 'エラー'}');
    final choices = json['choices'] as List?;
    if (choices == null || choices.isEmpty) return null;
    final choice = choices.first as Map;
    if (choice['finish_reason'] == 'error') {
      throw _Retry(tr('AI 側でエラーが起きました。', 'An error occurred on the AI side.'));
    }
    return (choice['delta'] as Map?)?['content'] as String? ??
        (choice['message'] as Map?)?['content'] as String?;
  }

  /// サーバーの「今日の回数の上限」による断りか。ほかの AI を試しても無駄なので止める。
  static bool isDailyLimit(String body) {
    try {
      return ((jsonDecode(body) as Map)['error'] as Map?)?['code'] ==
          'daily_limit';
    } catch (_) {
      return false;
    }
  }

  static String describeHttpError(int status, String body) {
    if (isDailyLimit(body)) {
      return ((jsonDecode(body) as Map)['error'] as Map)['message'] as String;
    }
    String? detail;
    try {
      detail =
          ((jsonDecode(body) as Map)['error'] as Map?)?['message'] as String?;
    } catch (_) {
      detail = null;
    }
    final hint = switch (status) {
      401 || 403 => tr(
        'OpenRouter の API キーが正しくないようです。設定を確認してください。',
        'The OpenRouter API key seems to be wrong. Please check Settings.',
      ),
      402 => tr(
        'OpenRouter のアカウントで、この AI が使えない状態です。',
        'This AI cannot be used with your OpenRouter account.',
      ),
      429 => tr(
        '無料で使える回数を使い切ったか、混み合っています。時間をおいて試してください。',
        'The free usage is used up or the service is busy. Please try again later.',
      ),
      _ => tr(
        'AI が混み合っているか、使えない状態です（エラー $status）。',
        'The AI is busy or unavailable (error $status).',
      ),
    };
    return detail == null ? hint : '$hint（$detail）';
  }
}

class SummarizeException implements Exception {
  final String message;
  const SummarizeException(this.message);
  @override
  String toString() => message;
}

class _Retry implements Exception {
  final String message;
  const _Retry(this.message);
}

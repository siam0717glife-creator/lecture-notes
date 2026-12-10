import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_notes/services/free_summarizer.dart';
import 'package:lecture_notes/services/transcript_translator.dart';

Map<String, dynamic> model(String id, int ctx, {String price = '0'}) => {
  'id': id,
  'context_length': ctx,
  'pricing': {'prompt': price, 'completion': price},
  'architecture': {
    'output_modalities': ['text'],
  },
};

void main() {
  test('無料で、入りきり、日本語が得意な順にモデルを並べる', () {
    final ids = FreeSummarizer.rankModels([
      model('meta-llama/llama-3.3-70b-instruct:free', 131072),
      model('deepseek/deepseek-chat-v3:free', 163840),
      model('anthropic/claude-x', 200000, price: '0.000003'),
      model('qwen/qwen3-coder:free', 262144),
      model('small/tiny:free', 8000),
      model('other/unknown:free', 128000),
      model('zero/priced-but-not-free', 128000, price: '0'),
    ], 50000);
    expect(ids, [
      'deepseek/deepseek-chat-v3:free',
      'meta-llama/llama-3.3-70b-instruct:free',
      'other/unknown:free',
    ]);
  });

  test('長い文字起こしは行の切れ目で分ける', () {
    final parts = FreeSummarizer.split('あああ\nいいい\nううう', 7);
    expect(parts, ['あああ\nいいい', 'ううう']);
  });

  test('考え中の部分は出さず、本文だけを取り出す', () {
    expect(
      FreeSummarizer.handleChunk({
        'choices': [
          {
            'delta': {'content': '【会議の概要】'},
          },
        ],
      }),
      '【会議の概要】',
    );
    expect(
      FreeSummarizer.handleChunk({
        'choices': [
          {
            'delta': {'reasoning': '考え中'},
          },
        ],
      }),
      isNull,
    );
  });

  test('混んでいるモデルは飛ばして、次のモデルで要約する', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final asked = <String>[];
    server.listen((req) async {
      final res = req.response;
      if (req.uri.path == '/api/v1/models') {
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'data': [
              model('deepseek/deepseek-chat-v3:free', 163840),
              model('qwen/qwen3-235b:free', 131072),
            ],
          }),
        );
      } else {
        final body = jsonDecode(await utf8.decoder.bind(req).join());
        asked.add(body['model']);
        expect(req.headers.value('authorization'), 'Bearer k');
        if (body['model'].startsWith('deepseek')) {
          res.statusCode = 429;
          res.write('{"error":{"message":"rate limited"}}');
        } else {
          res.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          res.write(': OPENROUTER PROCESSING\n\n');
          for (final t in ['【会議', 'の概要】']) {
            res.write(
              'data: ${jsonEncode({
                'choices': [
                  {
                    'delta': {'content': t},
                  },
                ],
              })}\n\n',
            );
          }
          res.write('data: [DONE]\n\n');
        }
      }
      await res.close();
    });
    final s = FreeSummarizer(
      apiKey: 'k',
      uri: (path) => Uri.parse('http://127.0.0.1:${server.port}$path'),
    );
    final events = await s
        .summarize(title: '定例会', transcript: '話者1：予算を決めます。')
        .toList();
    final text = events.whereType<SummaryText>().map((e) => e.text).join();
    expect(text, '【会議の概要】');
    expect(
      events.whereType<SummaryModel>().single.model,
      'qwen/qwen3-235b:free',
    );
    expect(asked, ['deepseek/deepseek-chat-v3:free', 'qwen/qwen3-235b:free']);
    await server.close(force: true);
  });

  test('キーが違うときは、わかりやすく知らせる', () {
    expect(
      FreeSummarizer.describeHttpError(401, '{"error":{"message":"No auth"}}'),
      contains('API キーが正しくない'),
    );
  });

  test('翻訳の答えを番号ごとに受け取る（折り返しもつなげる）', () {
    expect(
      TranscriptTranslator.parseNumbered('[0] こんにちは\n[2] 予算は\n100万円です\n説明なし'),
      {0: 'こんにちは', 2: '予算は 100万円です 説明なし'},
    );
  });

  test('翻訳では話者名を残し、行の並びを保つ', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final res = req.response;
      if (req.uri.path == '/api/v1/models') {
        res.write(
          jsonEncode({
            'data': [model('qwen/qwen3-235b:free', 131072)],
          }),
        );
      } else {
        final body = jsonDecode(await utf8.decoder.bind(req).join());
        final user = (body['messages'] as List).last['content'] as String;
        expect(user, '[0] Hello.\n[1] Budget is 1M yen.\n[2] OK');
        res.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        res.write(
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {'content': '[0] こんにちは。\n[1] 予算は100万円です。\n[2] わかりました'},
              },
            ],
          })}\n\ndata: [DONE]\n\n',
        );
      }
      await res.close();
    });
    final t = TranscriptTranslator(
      FreeSummarizer(
        apiKey: 'k',
        uri: (path) => Uri.parse('http://127.0.0.1:${server.port}$path'),
      ),
    );
    final ja = await t.translate(
      '話者1：Hello.\nBudget is 1M yen.\n話者2：OK',
      speakerLabels: {'話者1', '話者2'},
    );
    expect(ja, '話者1：こんにちは。\n予算は100万円です。\n話者2：わかりました');
    await server.close(force: true);
  });

  test('サーバーの1日の上限は、ほかの AI を試さずにそのまま伝える', () {
    const body =
        '{"error":{"code":"daily_limit","message":"今日の要約・翻訳の利用回数の上限（150回）に達しました。"}}';
    expect(FreeSummarizer.isDailyLimit(body), isTrue);
    expect(FreeSummarizer.describeHttpError(429, body), contains('上限'));
    expect(
      FreeSummarizer.isDailyLimit('{"error":{"message":"busy"}}'),
      isFalse,
    );
  });
}

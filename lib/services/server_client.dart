import 'dart:convert';
import 'dart:io';

import 'l10n.dart';

/// 中継サーバー（持ち主が用意したサーバー）とのやりとり。
class ServerClient {
  final String baseUrl;
  final String inviteCode;
  ServerClient(this.baseUrl, this.inviteCode);

  /// 文字起こしに使う、数分だけ有効な Deepgram の合い鍵をもらう。
  Future<String> deepgramToken() async {
    final json = await _post('/deepgram/token');
    final token = json['access_token'];
    if (token is! String || token.isEmpty) {
      throw ServerException(
        tr(
          'サーバーから文字起こしの鍵をもらえませんでした。',
          'Could not get a transcription key from the server.',
        ),
      );
    }
    return token;
  }

  /// つながるか、招待コードが正しいかを確かめる（設定画面の「確かめる」用）。
  Future<void> check() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse('$baseUrl/api/v1/models'));
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $inviteCode');
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        throw ServerException(_message(res.statusCode, body));
      }
    } on SocketException {
      throw ServerException(
        tr(
          'サーバーにつながりません。アドレスと通信を確認してください。',
          'Cannot connect to the server. Check the address and your connection.',
        ),
      );
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> _post(String path) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.postUrl(Uri.parse('$baseUrl$path'));
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $inviteCode');
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        throw ServerException(
          _message(res.statusCode, body),
          // 招待コードの間違いや今日の上限は、何度やり直しても直らない。
          fatal: res.statusCode == 401 || res.statusCode == 429,
        );
      }
      return jsonDecode(body) as Map<String, dynamic>;
    } on SocketException {
      throw ServerException(
        tr(
          'サーバーにつながりません。通信を確認してください。',
          'Cannot connect to the server. Please check your connection.',
        ),
      );
    } on FormatException {
      throw ServerException(
        tr(
          'サーバーの答えが読めませんでした。アドレスを確認してください。',
          'Could not read the server response. Please check the address.',
        ),
      );
    } finally {
      client.close();
    }
  }

  static String _message(int status, String body) {
    try {
      final m = ((jsonDecode(body) as Map)['error'] as Map?)?['message'];
      if (m is String) return m;
    } catch (_) {}
    return tr('サーバーでエラーが起きました（$status）。', 'A server error occurred ($status).');
  }
}

class ServerException implements Exception {
  final String message;

  /// やり直しても直らない断り（招待コードの間違い・今日の上限）。
  final bool fatal;
  const ServerException(this.message, {this.fatal = false});
  @override
  String toString() => message;
}

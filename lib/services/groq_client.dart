import 'dart:convert';

import 'package:http/http.dart' as http;

import 'transcription_core.dart';

class GroqException implements Exception {
  GroqException(this.message, {this.retryAfter});
  final String message;

  /// Set when the request is worth repeating after this long.
  final Duration? retryAfter;

  @override
  String toString() => message;
}

/// The two Groq calls read-along needs.
class GroqClient {
  static const _base = 'https://api.groq.com/openai/v1';

  /// Null when the key is accepted, otherwise the reason it is not. Does not
  /// spend transcription quota.
  static Future<String?> checkKey(String key) async {
    try {
      final res = await http.get(Uri.parse('$_base/models'), headers: {
        'Authorization': 'Bearer $key'
      }).timeout(const Duration(seconds: 15));
      return res.statusCode == 200 ? null : _error(res).message;
    } catch (e) {
      return '$e';
    }
  }

  static Future<List<SpokenWord>> transcribe({
    required String key,
    required String model,
    required String wavPath,
  }) async {
    final request = http.MultipartRequest(
        'POST', Uri.parse('$_base/audio/transcriptions'))
      ..headers['Authorization'] = 'Bearer $key'
      ..fields['model'] = model
      ..fields['response_format'] = 'verbose_json'
      ..fields['timestamp_granularities[]'] = 'word'
      ..files.add(await http.MultipartFile.fromPath('file', wavPath));
    final http.Response res;
    try {
      res = await http.Response.fromStream(
              await request.send().timeout(const Duration(minutes: 5)))
          .timeout(const Duration(minutes: 5));
    } catch (e) {
      throw GroqException('Network error: $e',
          retryAfter: const Duration(seconds: 15));
    }
    if (res.statusCode != 200) throw _error(res);
    return parseWhisperWords(
        jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>);
  }

  static GroqException _error(http.Response res) {
    var detail = res.body;
    try {
      detail = (jsonDecode(res.body) as Map)['error']['message'] as String;
    } catch (_) {}
    if (detail.length > 300) detail = detail.substring(0, 300);
    Duration? retry;
    if (res.statusCode == 429 || res.statusCode >= 500) {
      final seconds = double.tryParse(res.headers['retry-after'] ?? '');
      retry = Duration(seconds: seconds?.ceil() ?? 30);
    }
    return GroqException('Groq HTTP ${res.statusCode}: $detail',
        retryAfter: retry);
  }
}

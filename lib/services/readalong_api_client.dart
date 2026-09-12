import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'readalong_settings.dart';

/// Server-side transcription status for one chapter of a book, as reported
/// by the audiobook-server's `GET /api/jobs/book/{itemId}` endpoint.
///
/// Only chapters that have ever been queued show up in that endpoint; a
/// book's remaining chapters are implicitly "not started".
class ReadAlongChapterStatus {
  const ReadAlongChapterStatus({
    required this.chapterIndex,
    required this.status,
    required this.progress,
    this.errorMessage,
  });

  final int chapterIndex;

  /// One of `pending`, `processing`, `done`, `error`.
  final String status;

  /// 0..1 while processing.
  final double progress;

  final String? errorMessage;

  bool get isDone => status == 'done';
  bool get isError => status == 'error';
  bool get isActive => status == 'pending' || status == 'processing';

  factory ReadAlongChapterStatus.fromJson(Map<String, dynamic> json) {
    // In-flight progress is 0..1, but the server stores 100.0 on completion.
    var progress = (json['progress'] as num?)?.toDouble() ?? 0;
    if (progress > 1) progress /= 100;
    return ReadAlongChapterStatus(
      chapterIndex: (json['chapter_index'] as num?)?.toInt() ?? 0,
      status: (json['status'] as String?) ?? 'error',
      progress: progress,
      errorMessage: json['error_message'] as String?,
    );
  }
}

/// Result of fetching a chapter's WebVTT from the audiobook-server.
class ReadAlongVttResult {
  const ReadAlongVttResult._({
    required this.state,
    this.vtt,
    this.progress = 0,
    this.errorMessage,
  });

  final String state; // ready | processing | notFound | error
  final String? vtt;
  final double progress;
  final String? errorMessage;

  bool get isReady => state == 'ready';
  bool get isProcessing => state == 'processing';
  bool get isNotFound => state == 'notFound';

  factory ReadAlongVttResult.ready(String vtt) =>
      ReadAlongVttResult._(state: 'ready', vtt: vtt);
  factory ReadAlongVttResult.processing(double progress) =>
      ReadAlongVttResult._(state: 'processing', progress: progress);
  factory ReadAlongVttResult.notFound() =>
      ReadAlongVttResult._(state: 'notFound');
  factory ReadAlongVttResult.error(String message) =>
      ReadAlongVttResult._(state: 'error', errorMessage: message);
}

/// Result of a `POST /api/transcribe` request.
class ReadAlongTranscribeResult {
  const ReadAlongTranscribeResult({
    required this.enqueued,
    required this.alreadyDone,
  });

  final List<int> enqueued;
  final List<int> alreadyDone;

  bool get anyEnqueued => enqueued.isNotEmpty;
}

/// HTTP client for the self-hosted audiobook-server (`github.com/secureman/
/// audiobook-server`), the transcription backend that produces per-chapter
/// WebVTT transcripts for read-along.
///
/// Deliberately NOT called `TranscriptionService` - Absorb already has an
/// unrelated on-device Whisper service with that name for bookmark notes.
/// This one talks to the server-side queue and shares Absorb's scoped-prefs
/// store for its single setting (the server URL); there is no separate
/// login/connection flow.
///
/// A `ChangeNotifier` so every read-along surface (chapter sheet, book sheet,
/// progress bars, reader) can share one polling loop and one status cache.
class ReadAlongApiClient extends ChangeNotifier {
  ReadAlongApiClient._();
  static final ReadAlongApiClient _instance = ReadAlongApiClient._();
  factory ReadAlongApiClient() => _instance;

  static const serverUrlKey = ReadAlongSettings.serverUrlKey;

  // -- Server configuration (persisted by [ReadAlongSettings]) -----------

  String? _cachedBaseUrl;
  bool _configLoaded = false;

  /// The configured audiobook-server base URL, or null when unset.
  Future<String?> getServerUrl() async {
    if (!_configLoaded) {
      _cachedBaseUrl = await ReadAlongSettings.getServerUrl();
      _configLoaded = true;
    }
    return _cachedBaseUrl;
  }

  bool get isConfigured => _cachedBaseUrl != null;

  Future<void> setServerUrl(String? url) async {
    await ReadAlongSettings.setServerUrl(url);
    _cachedBaseUrl = await ReadAlongSettings.getServerUrl();
    _configLoaded = true;
    unawaited(refreshAll());
    notifyListeners();
  }

  /// `true` when the configured server answers `GET /api/health`.
  Future<bool> checkHealth() async {
    try {
      final base = await getServerUrl();
      if (base == null) return false;
      final res = await http
          .get(_apiUri(base, '/health'))
          .timeout(const Duration(seconds: 8));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // -- HTTP plumbing -----------------------------------------------------

  Uri _apiUri(String base, String path) =>
      Uri.parse('${base.replaceAll(RegExp(r'/+$'), '')}/api$path');

  Future<http.Response> _get(String path) async {
    final base = await getServerUrl();
    if (base == null) throw StateError('Read-along server not configured');
    return http.get(_apiUri(base, path));
  }

  Future<http.Response> _post(String path, Map<String, dynamic> body) async {
    final base = await getServerUrl();
    if (base == null) throw StateError('Read-along server not configured');
    return http.post(
      _apiUri(base, path),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );
  }

  // -- Per-book status cache + shared polling loop -----------------------

  final Map<String, List<ReadAlongChapterStatus>> _statusByBook = {};
  final Map<String, bool> _monitoredBookActive = {};
  final Set<String> _monitoredBooks = {};
  Timer? _pollTimer;
  static const _pollInterval = Duration(seconds: 2);

  /// Cached per-chapter status for [itemId], or null when the server has
  /// never been asked about this book (or isn't configured).
  List<ReadAlongChapterStatus>? statusFor(String itemId) =>
      _statusByBook[itemId];

  Map<String, List<ReadAlongChapterStatus>> get statusByBook => _statusByBook;

  bool get isPolling => _pollTimer != null;

  /// Start polling + caching status for [itemId]. Safe to call from any
  /// widget that surfaces per-chapter transcription state; the loop is
  /// shared and stops itself when nothing active remains.
  void startMonitoring(String itemId) {
    _monitoredBooks.add(itemId);
    _pollTimer ??= Timer.periodic(_pollInterval, (_) => refreshAll());
    unawaited(refreshBook(itemId));
  }

  /// Undo [startMonitoring] (sheet closed, card disposed, etc.).
  void stopMonitoring(String itemId) {
    _monitoredBooks.remove(itemId);
    _monitoredBookActive.remove(itemId);
    if (_monitoredBooks.isEmpty) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  Future<void> refreshAll() async {
    for (final itemId in List.of(_monitoredBooks)) {
      try {
        await refreshBook(itemId);
      } catch (_) {}
    }
    // Self-stop: no book still has pending/processing chapters - no point
    // keeping the timer warm. Completed statuses stay cached for overlays.
    final anyActive = _monitoredBookActive.values.any((a) => a);
    if (!anyActive && _monitoredBooks.isNotEmpty) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  Future<void> refreshBook(String itemId) async {
    try {
      final res = await _get('/jobs/book/$itemId');
      if (res.statusCode != 200) return;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final chapters = ((data['chapters'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ReadAlongChapterStatus.fromJson)
          .toList();
      _statusByBook[itemId] = chapters;
      _monitoredBookActive[itemId] = chapters.any((c) => c.isActive);
      notifyListeners();
    } catch (e) {
      debugPrint('[ReadAlong] refreshBook failed for $itemId: $e');
    }
  }

  // -- Transcribe actions ------------------------------------------------

  Future<ReadAlongTranscribeResult?> transcribeBook(String itemId) =>
      _transcribe(itemId, mode: 'full');

  Future<ReadAlongTranscribeResult?> transcribeChapter(
    String itemId,
    int chapterIndex,
  ) =>
      _transcribe(itemId, mode: 'chapter', chapterIndex: chapterIndex);

  /// Queue several chapters at once. Uses mode `custom` with an explicit
  /// `chapters` list — the server's `range` mode is unreachable dead code
  /// (`routers/transcribe.py` returns before its from_chapter/count block),
  /// so a multi-chapter selection must go through `custom`.
  Future<ReadAlongTranscribeResult?> transcribeChapters(
    String itemId,
    List<int> chapterIndices,
  ) =>
      _transcribe(itemId, mode: 'custom', chapters: chapterIndices);

  Future<ReadAlongTranscribeResult?> _transcribe(
    String itemId, {
    required String mode,
    int? chapterIndex,
    List<int>? chapters,
  }) async {
    try {
      final res = await _post('/transcribe', {
        'abs_item_id': itemId,
        'mode': mode,
        if (chapterIndex != null) 'chapter_index': chapterIndex,
        if (chapters != null) 'chapters': chapters,
      });
      if (res.statusCode < 200 || res.statusCode >= 300) {
        debugPrint('[ReadAlong] transcribe failed: HTTP ${res.statusCode}');
        return null;
      }
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final result = ReadAlongTranscribeResult(
        enqueued: ((data['enqueued'] as List<dynamic>?) ?? const [])
            .whereType<num>()
            .map((e) => e.toInt())
            .toList(),
        alreadyDone: ((data['already_done'] as List<dynamic>?) ?? const [])
            .whereType<num>()
            .map((e) => e.toInt())
            .toList(),
      );
      // Kick a refresh so queued work appears immediately.
      startMonitoring(itemId);
      return result;
    } catch (e) {
      debugPrint('[ReadAlong] transcribe error: $e');
      return null;
    }
  }

  // -- VTT fetch ---------------------------------------------------------

  /// Fetches the WebVTT for one chapter. The server returns the raw VTT on
  /// 200, `{"status":"processing","progress":N}` on 202 while a queued job
  /// is still running, and 404 when never queued.
  Future<ReadAlongVttResult> fetchVtt(
    String itemId,
    int chapterIndex,
  ) async {
    try {
      final res = await _get('/vtt/$itemId/$chapterIndex');
      if (res.statusCode == 200) {
        return ReadAlongVttResult.ready(res.body);
      }
      if (res.statusCode == 202) {
        double progress = 0;
        try {
          final data = jsonDecode(res.body) as Map<String, dynamic>;
          progress = (data['progress'] as num?)?.toDouble() ?? 0;
          if (progress > 1) progress /= 100;
        } catch (_) {}
        return ReadAlongVttResult.processing(progress);
      }
      if (res.statusCode == 404) {
        return ReadAlongVttResult.notFound();
      }
      return ReadAlongVttResult.error('HTTP ${res.statusCode}');
    } catch (e) {
      return ReadAlongVttResult.error('$e');
    }
  }
}

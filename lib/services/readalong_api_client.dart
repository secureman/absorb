import 'dart:async';
import 'dart:convert';

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/episode_key.dart';
import 'api_service.dart';
import 'book_track_resolver.dart';
import 'download_service.dart';
import 'groq_client.dart';
import 'local_media_service.dart';
import 'readalong_settings.dart';
import 'transcription_core.dart';

/// Transcription status for one chapter of a book. Only chapters that have been
/// queued or transcribed have one; the rest are implicitly "not started".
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

}

/// Result of loading a chapter's WebVTT.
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

/// Read-along transcription, run entirely in the app: cut the chapter into
/// 16 kHz mono WAV slices with the platform decoders, send each to Groq, and
/// store the result as WebVTT. This does the job the separate audiobook-server
/// used to do, so no server has to be running anywhere.
///
/// Jobs run one at a time, survive a restart (the queue is persisted and each
/// finished slice is kept on disk, so a resumed or retried chapter does not pay
/// for the same audio twice) and stop if the OS kills the app.
///
/// Deliberately NOT called `TranscriptionService` - Absorb already has an
/// unrelated on-device Whisper service with that name for bookmark notes.
///
/// A `ChangeNotifier` so every read-along surface (chapter sheet, book sheet,
/// progress bars, reader) shares one status cache.
class ReadAlongApiClient extends ChangeNotifier {
  ReadAlongApiClient._();
  static final ReadAlongApiClient _instance = ReadAlongApiClient._();
  factory ReadAlongApiClient() => _instance;

  /// Supplies the signed-in server connection, needed only to fetch a book that
  /// is neither downloaded nor on the device. Set once from `main`.
  static ApiService? Function()? apiResolver;

  static const _queuePref = 'readalong_jobs';
  static const _decoder = MethodChannel('com.barnabas.absorb/transcription');

  Future<bool> hasApiKey() async => await ReadAlongSettings.getApiKey() != null;

  // -- State -------------------------------------------------------------

  final Map<String, Map<int, ReadAlongChapterStatus>> _jobs = {};
  final Set<String> _scanned = {};
  final List<({String itemId, int chapter})> _queue = [];
  Future<void>? _loading;
  bool _working = false;
  int _clearGeneration = 0;

  /// Cached per-chapter status for [itemId], or null when nothing is known yet.
  List<ReadAlongChapterStatus>? statusFor(String itemId) =>
      _jobs[itemId]?.values.toList();

  bool get hasPendingJobs => _queue.isNotEmpty;

  /// Restarts a queue that paused for lack of a server connection.
  void resume() => _pump();

  Future<bool> _isDownloaded(String itemId) async =>
      DownloadService().isDownloaded(itemId);

  /// Loads the persisted queue and resumes it. Safe to call repeatedly.
  Future<void> init() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    for (final line in prefs.getStringList(_queuePref) ?? const <String>[]) {
      final cut = line.lastIndexOf('|');
      final chapter = cut < 0 ? null : int.tryParse(line.substring(cut + 1));
      if (chapter == null) continue;
      final itemId = line.substring(0, cut);
      _queue.add((itemId: itemId, chapter: chapter));
      _set(itemId, chapter, 'pending');
    }
    _pump();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        _queuePref, [for (final j in _queue) '${j.itemId}|${j.chapter}']);
  }

  void _set(String itemId, int chapter, String status,
      {double progress = 0, String? error}) {
    (_jobs[itemId] ??= {})[chapter] = ReadAlongChapterStatus(
      chapterIndex: chapter,
      status: status,
      progress: progress,
      errorMessage: error,
    );
    notifyListeners();
  }

  /// Makes [itemId]'s finished transcripts show up in [statusFor].
  void startMonitoring(String itemId) {
    // There is no transcript storage in a browser.
    if (!kIsWeb) unawaited(refreshBook(itemId));
  }

  /// Kept so callers can pair it with [startMonitoring]; nothing to release.
  void stopMonitoring(String itemId) {}

  Future<void> refreshBook(String itemId) async {
    await init();
    if (!_scanned.add(itemId)) return;
    await syncTranscripts(itemId);
    final dir = await _bookDir(itemId);
    if (!await dir.exists()) return;
    final name = RegExp(r'chapter_(\d+)\.vtt$');
    await for (final file in dir.list()) {
      final m = name.firstMatch(file.path);
      if (m == null) continue;
      final chapter = int.parse(m.group(1)!);
      if (_jobs[itemId]?[chapter]?.isActive != true) {
        _set(itemId, chapter, 'done', progress: 1);
      }
    }
  }

  /// Keeps a device book's transcripts and the copies beside its audio the
  /// same: restores the ones the app lost and saves the ones the folder lacks.
  Future<void> syncTranscripts(String itemId) async {
    if (!LocalMediaService.isLocalId(itemId)) return;
    try {
      final saved = await LocalMediaService().savedTranscripts(itemId);
      for (final entry in saved.entries) {
        final file = await _vttFile(itemId, entry.key);
        if (await file.exists()) continue;
        await file.parent.create(recursive: true);
        await file.writeAsString(entry.value, flush: true);
        _set(itemId, entry.key, 'done', progress: 1);
      }
      final dir = await _bookDir(itemId);
      if (!await dir.exists()) return;
      final name = RegExp(r'chapter_(\d+)\.vtt$');
      await for (final file in dir.list()) {
        final m = name.firstMatch(file.path);
        if (file is! File || m == null) continue;
        final chapter = int.parse(m.group(1)!);
        if (saved.containsKey(chapter)) continue;
        await LocalMediaService()
            .saveTranscript(itemId, chapter, await file.readAsString());
      }
    } catch (e) {
      debugPrint('[ReadAlong] transcript sync failed: $e');
    }
  }

  // -- Transcribe actions ------------------------------------------------

  Future<ReadAlongTranscribeResult?> transcribeBook(String itemId) async {
    try {
      final book = await _resolveChapters(itemId);
      return await _enqueue(itemId, [for (var i = 0; i < book.length; i++) i]);
    } catch (e) {
      debugPrint('[ReadAlong] transcribeBook failed: $e');
      return null;
    }
  }

  Future<ReadAlongTranscribeResult?> transcribeChapter(
    String itemId,
    int chapterIndex,
  ) =>
      _enqueue(itemId, [chapterIndex], first: true);

  Future<ReadAlongTranscribeResult?> transcribeChapters(
    String itemId,
    List<int> chapterIndices,
  ) =>
      _enqueue(itemId, chapterIndices);

  Future<ReadAlongTranscribeResult?> _enqueue(
    String itemId,
    List<int> chapters, {
    bool first = false,
  }) async {
    await init();
    if (!await hasApiKey()) return null;
    await refreshBook(itemId);
    final enqueued = <int>[];
    final done = <int>[];
    for (final chapter in chapters) {
      if (await (await _vttFile(itemId, chapter)).exists()) {
        done.add(chapter);
        continue;
      }
      final job = (itemId: itemId, chapter: chapter);
      final running = _jobs[itemId]?[chapter]?.status == 'processing';
      if (!running) {
        // A single explicit request jumps a queued whole-book job. The head of
        // the queue is the one running, so go in just behind it.
        if (first) {
          _queue.remove(job);
          _queue.insert(_working && _queue.isNotEmpty ? 1 : 0, job);
        } else if (!_queue.contains(job)) {
          _queue.add(job);
        }
        _set(itemId, chapter, 'pending');
      }
      enqueued.add(chapter);
    }
    await _persist();
    _pump();
    return ReadAlongTranscribeResult(enqueued: enqueued, alreadyDone: done);
  }

  /// Drops everything waiting, including the chapter in progress.
  Future<void> clearQueue() async {
    await init();
    _clearGeneration++;
    for (final job in _queue) {
      _jobs[job.itemId]?.remove(job.chapter);
    }
    _queue.clear();
    await _persist();
    notifyListeners();
  }

  // -- VTT ---------------------------------------------------------------

  Future<Directory> _bookDir(String itemId) async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/readalong/$itemId');
  }

  Future<File> _vttFile(String itemId, int chapter) async =>
      File('${(await _bookDir(itemId)).path}/chapter_$chapter.vtt');

  Future<ReadAlongVttResult> fetchVtt(String itemId, int chapterIndex) async {
    try {
      await init();
      final file = await _vttFile(itemId, chapterIndex);
      if (await file.exists()) {
        return ReadAlongVttResult.ready(await file.readAsString());
      }
      final job = _jobs[itemId]?[chapterIndex];
      if (job == null) return ReadAlongVttResult.notFound();
      if (job.isActive) return ReadAlongVttResult.processing(job.progress);
      return ReadAlongVttResult.error(job.errorMessage ?? 'Failed');
    } catch (e) {
      return ReadAlongVttResult.error('$e');
    }
  }

  // -- Worker ------------------------------------------------------------

  void _pump() {
    if (_working || _queue.isEmpty) return;
    _working = true;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      while (_queue.isNotEmpty) {
        final job = _queue.first;
        final generation = _clearGeneration;
        // A server book can't be fetched before sign-in has finished: wait
        // (see [resume]) instead of failing and dropping it.
        if (!LocalMediaService.isLocalId(job.itemId) &&
            apiResolver?.call() == null &&
            !await _isDownloaded(job.itemId)) {
          _set(job.itemId, job.chapter, 'pending');
          return;
        }
        try {
          _set(job.itemId, job.chapter, 'processing');
          await _run(job.itemId, job.chapter, generation);
          if (generation == _clearGeneration) {
            _set(job.itemId, job.chapter, 'done', progress: 1);
          }
        } on _Cancelled {
          // Cleared by the user.
        } catch (e, stack) {
          debugPrint('[ReadAlong] job $job failed: $e\n$stack');
          if (generation == _clearGeneration) {
            _set(job.itemId, job.chapter, 'error', error: '$e');
          }
        }
        if (generation == _clearGeneration) _queue.remove(job);
        await _persist();
        if (!_queue.any((j) => j.itemId == job.itemId)) {
          await _dropAudioCache(job.itemId);
        }
      }
    } finally {
      _working = false;
    }
  }

  void _checkCancelled(int generation) {
    if (generation != _clearGeneration) throw _Cancelled();
  }

  Future<void> _run(String itemId, int chapter, int generation) async {
    final key = await ReadAlongSettings.getApiKey();
    if (key == null) throw StateError('No Groq API key set');
    final model = await ReadAlongSettings.getModel();

    final chapters = await _resolveChapters(itemId);
    if (chapter < 0 || chapter >= chapters.length) {
      throw StateError('Chapter ${chapter + 1} is out of range');
    }
    final start = (chapters[chapter]['start'] as num).toDouble();
    final end = (chapters[chapter]['end'] as num).toDouble();

    final tracks = await _resolveTracks(itemId);
    final parts = resolveChapterParts(
        [for (final t in tracks) t.duration], start, end);
    if (parts.isEmpty) throw StateError('No audio for this chapter');
    final chunks = planChunks(parts);

    final dir = await _bookDir(itemId);
    await dir.create(recursive: true);
    final temp = await getTemporaryDirectory();

    final words = <SpokenWord>[];
    final saved = <File>[];
    for (var i = 0; i < chunks.length; i++) {
      _checkCancelled(generation);
      final chunk = chunks[i];
      // Keyed by the slice itself, so a changed chapter layout can't reuse it.
      final cache = File('${dir.path}/chapter_$chapter'
          '.${chunk.offset.round()}-${chunk.extractLength.round()}.json');
      List<SpokenWord> heard;
      if (await cache.exists()) {
        heard = parseWhisperWords(
            jsonDecode(await cache.readAsString()) as Map<String, dynamic>);
      } else {
        final source =
            await _localSource(itemId, parts[chunk.part].track, tracks);
        final wav = '${temp.path}/readalong_${itemId}_${chapter}_$i.wav';
        try {
          final ok = await _decoder.invokeMethod<bool>('extractWav', {
            'sourcePath': source,
            'startSeconds': chunk.extractStart,
            'durationSeconds': chunk.extractLength,
            'outPath': wav,
          });
          if (ok != true) throw StateError('Could not decode the audio');
          heard = await _transcribeWithRetry(key, model, wav, generation);
        } finally {
          final file = File(wav);
          if (await file.exists()) await file.delete();
        }
        await cache.writeAsString(jsonEncode({
          'words': [
            for (final w in heard)
              {'word': w.word, 'start': w.start, 'end': w.end}
          ]
        }));
      }
      saved.add(cache);
      words.addAll(wordsForChunk(chunk, heard, isLast: i == chunks.length - 1));
      _set(itemId, chapter, 'processing', progress: (i + 1) / chunks.length);
    }

    _checkCancelled(generation);
    if (words.isEmpty) {
      for (final f in saved) {
        await f.delete();
      }
      throw StateError('No speech was recognised in this chapter');
    }
    // Write beside, then rename: a half-written file must never look finished.
    final target = await _vttFile(itemId, chapter);
    final partial = File('${target.path}.part');
    final vtt = buildVtt(words);
    await partial.writeAsString(vtt, flush: true);
    await partial.rename(target.path);
    if (LocalMediaService.isLocalId(itemId)) {
      await LocalMediaService().saveTranscript(itemId, chapter, vtt);
    }
    for (final f in saved) {
      await f.delete();
    }
  }

  /// Waits out rate limits (Groq's free tier caps audio per hour) rather than
  /// failing a long chapter halfway.
  Future<List<SpokenWord>> _transcribeWithRetry(
      String key, String model, String wav, int generation) async {
    var waited = Duration.zero;
    var failures = 0;
    while (true) {
      try {
        return await GroqClient.transcribe(
            key: key, model: model, wavPath: wav);
      } on GroqException catch (e) {
        final delay = e.retryAfter;
        if (delay == null) rethrow;
        waited += delay;
        failures++;
        if (failures > 8 || waited > const Duration(hours: 2)) rethrow;
        debugPrint('[ReadAlong] $e - retrying in ${delay.inSeconds}s');
        for (var left = delay.inSeconds; left > 0; left -= 2) {
          _checkCancelled(generation);
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }
    }
  }

  // -- Where the chapters and audio come from ----------------------------

  Future<List<Map<String, dynamic>>> _resolveChapters(String itemId) async {
    List<dynamic>? chapters;
    if (LocalMediaService.isLocalId(itemId)) {
      await LocalMediaService().load();
      chapters = LocalMediaService().bookFor(itemId)?.chapters;
    } else {
      final cached = DownloadService().getCachedSessionData(itemId);
      if (cached != null) {
        try {
          chapters = (jsonDecode(cached) as Map)['chapters'] as List<dynamic>?;
        } catch (_) {}
      }
      if (chapters == null || chapters.isEmpty) {
        final item = await apiResolver
            ?.call()
            ?.getLibraryItem(splitEpisodeKey(itemId).itemId);
        chapters = (item?['media'] as Map?)?['chapters'] as List<dynamic>?;
      }
    }
    if (chapters == null || chapters.isEmpty) {
      throw StateError('This book has no chapters, or is not reachable');
    }
    return chapters.cast<Map<String, dynamic>>();
  }

  Future<List<BookTrack>> _resolveTracks(String itemId) async {
    if (LocalMediaService.isLocalId(itemId)) {
      await LocalMediaService().load();
      final book = LocalMediaService().bookFor(itemId);
      if (book == null) throw StateError('This book was removed');
      return [
        for (final t in book.tracks)
          (source: t.uri, duration: t.duration, local: true)
      ];
    }
    final tracks =
        await BookTrackResolver.resolve(itemId, apiResolver?.call());
    if (tracks == null || tracks.isEmpty) {
      throw StateError('Could not reach the audio for this book');
    }
    return tracks;
  }

  Future<Directory> _audioCache(String itemId) async => Directory(
      '${(await getTemporaryDirectory()).path}/readalong_audio/$itemId');

  Future<void> _dropAudioCache(String itemId) async {
    final dir = await _audioCache(itemId);
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// A path the native decoder can open. Server books that aren't downloaded
  /// are fetched once, with the account's headers, and removed when the book
  /// has nothing left queued.
  Future<String> _localSource(
      String itemId, int index, List<BookTrack> tracks) async {
    final track = tracks[index];
    if (track.local) return track.source;
    final dir = await _audioCache(itemId);
    final target = File('${dir.path}/track_$index');
    if (await target.exists()) return target.path;
    await dir.create(recursive: true);
    final partial = File('${target.path}.part');
    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(track.source))
        ..headers.addAll(apiResolver?.call()?.mediaHeaders ?? const {});
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw StateError('Audio download failed: HTTP ${response.statusCode}');
      }
      await response.stream.pipe(partial.openWrite());
      await partial.rename(target.path);
    } finally {
      client.close();
    }
    return target.path;
  }
}

class _Cancelled implements Exception {}

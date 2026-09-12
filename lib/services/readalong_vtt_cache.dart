import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'readalong_api_client.dart';

/// On-device cache of per-chapter WebVTT transcripts so read-along works
/// offline. Files live under `<support>/readalong_vtt/<itemId>/<index>.vtt`.
///
/// Written whenever the reader successfully fetches a VTT, by the explicit
/// "Download transcripts" More-menu action, and (best-effort, silent) when a
/// book's audio download starts. Read as a fallback when the server is
/// unreachable or unconfigured.
class ReadAlongVttDownloadResult {
  const ReadAlongVttDownloadResult({
    required this.saved,
    required this.skipped,
    required this.failed,
  });

  final int saved;
  final int skipped;
  final int failed;

  int get total => saved + skipped + failed;
}

class ReadAlongVttCache {
  static String _safe(String itemId) =>
      itemId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  static Future<Directory> _bookDir(String itemId) async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/readalong_vtt/${_safe(itemId)}');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<File> _fileFor(String itemId, int chapterIndex) async {
    final dir = await _bookDir(itemId);
    return File('${dir.path}/$chapterIndex.vtt');
  }

  static Future<void> saveVtt(
      String itemId, int chapterIndex, String vtt) async {
    try {
      await (await _fileFor(itemId, chapterIndex)).writeAsString(vtt);
    } catch (e) {
      debugPrint('[ReadAlong] VTT cache save failed: $e');
    }
  }

  static Future<String?> readVtt(String itemId, int chapterIndex) async {
    try {
      final file = await _fileFor(itemId, chapterIndex);
      if (await file.exists()) return await file.readAsString();
    } catch (e) {
      debugPrint('[ReadAlong] VTT cache read failed: $e');
    }
    return null;
  }

  static Future<bool> hasVtt(String itemId, int chapterIndex) async {
    try {
      return await (await _fileFor(itemId, chapterIndex)).exists();
    } catch (_) {
      return false;
    }
  }

  static Future<int> cachedCount(String itemId, int chapterCount) async {
    var n = 0;
    for (var i = 0; i < chapterCount; i++) {
      if (await hasVtt(itemId, i)) n++;
    }
    return n;
  }

  static Future<void> deleteBook(String itemId) async {
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}/readalong_vtt/${_safe(itemId)}');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      debugPrint('[ReadAlong] VTT cache delete failed: $e');
    }
  }

  /// Fetch and cache every chapter's VTT. Chapters already cached are
  /// skipped; chapters with no transcript yet count as failed. Sequential
  /// and cancellable via [isCancelled].
  static Future<ReadAlongVttDownloadResult> downloadAll(
    String itemId,
    int chapterCount, {
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final client = ReadAlongApiClient();
    var saved = 0, skipped = 0, failed = 0;
    for (var i = 0; i < chapterCount; i++) {
      if (isCancelled?.call() == true) break;
      if (await hasVtt(itemId, i)) {
        skipped++;
      } else {
        final res = await client.fetchVtt(itemId, i);
        if (res.isReady && res.vtt != null) {
          await saveVtt(itemId, i, res.vtt!);
          saved++;
        } else {
          failed++;
        }
      }
      onProgress?.call(saved + skipped + failed, chapterCount);
    }
    return ReadAlongVttDownloadResult(
        saved: saved, skipped: skipped, failed: failed);
  }
}

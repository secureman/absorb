import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/readalong_api_client.dart';
import '../services/readalong_vtt_cache.dart';
import 'overlay_toast.dart';
import 'readalong_config_sheet.dart';

/// Explicit per-book transcript download with a progress dialog, used by the
/// player "... More" menu. Chapters already on disk are skipped; chapters
/// with no transcript yet are reported, not retried.
Future<void> downloadTranscriptsForBook(
  BuildContext context, {
  required String itemId,
  required int chapterCount,
}) async {
  final l = AppLocalizations.of(context)!;
  if (chapterCount <= 0) {
    showOverlayToast(context, l.readAlongNoChapters,
        icon: Icons.graphic_eq_rounded);
    return;
  }
  if (await ReadAlongApiClient().getServerUrl() == null) {
    if (!context.mounted) return;
    await showReadAlongConfigSheet(context);
    return;
  }

  final progress = ValueNotifier<(int, int)>((0, chapterCount));
  var cancelled = false;
  if (!context.mounted) return;
  final dialog = showDialog(
    context: context,
    barrierDismissible: false,
    builder: (dlg) => AlertDialog(
      title: Text(l.readAlongDownloadTranscripts),
      content: ValueListenableBuilder<(int, int)>(
        valueListenable: progress,
        builder: (_, v, __) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(value: v.$2 > 0 ? v.$1 / v.$2 : 0),
            const SizedBox(height: 12),
            Text(l.readAlongTranscriptsProgress(v.$1, v.$2)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            cancelled = true;
            Navigator.pop(dlg);
          },
          child: Text(l.cancel),
        ),
      ],
    ),
  );

  final res = await ReadAlongVttCache.downloadAll(
    itemId,
    chapterCount,
    onProgress: (done, total) => progress.value = (done, total),
    isCancelled: () => cancelled,
  );
  progress.dispose();
  await dialog;
  if (!context.mounted) return;
  showOverlayToast(
    context,
    res.saved > 0
        ? l.readAlongTranscriptsSaved(res.saved, chapterCount)
        : l.readAlongTranscriptsNone,
    icon: res.saved > 0
        ? Icons.check_circle_outline_rounded
        : Icons.info_outline_rounded,
  );
}

/// Silent best-effort prefetch when a book's audio download starts, so its
/// transcripts are already on disk for offline reading. No UI: the explicit
/// More-menu action above is the visible surface.
Future<void> prefetchTranscriptsForBook(
    String itemId, int chapterCount) async {
  try {
    if (chapterCount <= 0) return;
    if (await ReadAlongApiClient().getServerUrl() == null) return;
    await ReadAlongVttCache.downloadAll(itemId, chapterCount);
  } catch (_) {}
}

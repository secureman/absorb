import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/readalong_api_client.dart';

/// Compact per-chapter transcription status badge, shared by the chapter
/// sheet and the book detail sheet rows so a chapter's state renders
/// identically everywhere. Reads the shared [ReadAlongApiClient] status
/// cache (which the containing sheet keeps polling while open).
class ReadAlongStatusBadge extends StatelessWidget {
  const ReadAlongStatusBadge({
    super.key,
    required this.itemId,
    required this.chapterIndex,
    this.compact = true,
  });

  final String itemId;
  final int chapterIndex;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final client = ReadAlongApiClient();
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        final statuses = client.statusFor(itemId);
        final status = statuses
            ?.where((s) => s.chapterIndex == chapterIndex)
            .firstOrNull;
        return _render(context, status);
      },
    );
  }

  Widget _render(BuildContext context, ReadAlongChapterStatus? status) {
    final cs = Theme.of(context).colorScheme;
    if (status == null) {
      // Never queued. Barely-there outline so rows stay aligned without
      // shouting "you haven't transcribed this".
      return Icon(
        Icons.record_voice_over_outlined,
        size: compact ? 15 : 17,
        color: cs.onSurface.withValues(alpha: 0.18),
      );
    }
    switch (status.status) {
      case 'pending':
        return _pill(
          context,
          icon: Icons.schedule_rounded,
          color: Colors.amber,
          label: compact ? null : AppLocalizations.of(context)!.readAlongQueued,
        );
      case 'processing':
        final p = status.progress.clamp(0.0, 1.0);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: compact ? 12 : 14,
              height: compact ? 12 : 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                value: p > 0 ? p : null,
                color: Colors.amber,
              ),
            ),
            if (!compact) ...[
              const SizedBox(width: 6),
              Text(
                '${(p * 100).round()}%',
                style: TextStyle(
                  color: Colors.amber,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        );
      case 'done':
        return _pill(
          context,
          icon: Icons.check_circle_rounded,
          color: Colors.green,
          label: compact ? null : AppLocalizations.of(context)!.readAlongReady,
        );
      case 'error':
        return _pill(
          context,
          icon: Icons.error_outline_rounded,
          color: cs.error,
          label: compact ? null : AppLocalizations.of(context)!.readAlongFailed,
        );
      default:
        return Icon(
          Icons.record_voice_over_outlined,
          size: compact ? 15 : 17,
          color: cs.onSurface.withValues(alpha: 0.25),
        );
    }
  }

  Widget _pill(BuildContext context,
      {required IconData icon, required Color color, String? label}) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: label == null ? 0 : 8,
        vertical: 2,
      ),
      decoration: label == null
          ? null
          : BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 15 : 17, color: color),
          if (label != null) ...[
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
/// Horizontal summary used above a chapter list: how many chapters are
/// transcribed, plus a book-level "Transcribe" action. The legend dots are
/// green/amber/dim for done/active/not-started, matching the progress-bar
/// overlay colors.
class ReadAlongSummaryRow extends StatelessWidget {
  const ReadAlongSummaryRow({
    super.key,
    required this.itemId,
    required this.chapterCount,
    this.onTranscribe,
  });

  final String itemId;
  final int chapterCount;
  final VoidCallback? onTranscribe;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final client = ReadAlongApiClient();
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        final statuses = client.statusFor(itemId);
        final done = statuses?.where((s) => s.isDone).length ?? 0;
        final active = statuses?.where((s) => s.isActive).length ?? 0;
        final allDone = chapterCount > 0 && done >= chapterCount;
        return Row(
          children: [
            _dot(Colors.green, done > 0),
            const SizedBox(width: 5),
            _dot(Colors.amber, active > 0),
            const SizedBox(width: 5),
            _dot(cs.onSurface.withValues(alpha: 0.15), true),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                allDone
                    ? l.readAlongAllTranscribed
                    : l.readAlongDoneOfCount(done, chapterCount),
                style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (onTranscribe != null)
              GestureDetector(
                onTap: onTranscribe,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.graphic_eq_rounded,
                          size: 15, color: cs.primary),
                      const SizedBox(width: 4),
                      Text(
                        l.readAlongTranscribeBook,
                        style: tt.labelSmall?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _dot(Color color, bool on) => Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: on ? color : color.withValues(alpha: 0.3),
          shape: BoxShape.circle,
        ),
      );
}

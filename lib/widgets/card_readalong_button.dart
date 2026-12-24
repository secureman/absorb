import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/readalong_api_client.dart';
import 'card_buttons.dart' show Pressable;

/// Book-level transcription state, summed over the chapters' statuses.
class ReadAlongBookState {
  const ReadAlongBookState(
      {required this.done,
      required this.active,
      required this.total,
      required this.fraction,
      required this.failed});

  final int done;
  final int active;
  final int total;

  /// 0..1 across the whole book: finished chapters plus the running ones.
  final double fraction;
  final bool failed;

  bool get working => active > 0;
  bool get complete => total > 0 && done >= total;

  static ReadAlongBookState of(String itemId, int chapterCount) {
    final statuses =
        ReadAlongApiClient().statusFor(itemId) ?? const <ReadAlongChapterStatus>[];
    var done = 0, active = 0;
    var partial = 0.0;
    var failed = false;
    for (final s in statuses) {
      if (s.isDone) {
        done++;
      } else if (s.isActive) {
        active++;
        partial += s.status == 'processing' ? s.progress.clamp(0.0, 1.0) : 0.0;
      } else if (s.isError) {
        failed = true;
      }
    }
    final total = chapterCount > 0 ? chapterCount : statuses.length;
    return ReadAlongBookState(
      done: done,
      active: active,
      total: total,
      fraction: total > 0 ? ((done + partial) / total).clamp(0.0, 1.0) : 0.0,
      failed: failed && active == 0,
    );
  }
}

/// The card's own Read along / transcription button. Shows what the engine is
/// doing: a progress ring and percentage while chapters are transcribed, a
/// check once the whole book is done.
class CardReadAlongButton extends StatefulWidget {
  const CardReadAlongButton({
    super.key,
    required this.itemId,
    required this.chapterCount,
    required this.accent,
    required this.onTap,
    this.large = false,
    this.compact = false,
    this.iconsOnly = false,
  });

  final String itemId;
  final int chapterCount;
  final Color accent;
  final VoidCallback onTap;
  final bool large;
  final bool compact;
  final bool iconsOnly;

  @override
  State<CardReadAlongButton> createState() => _CardReadAlongButtonState();
}

class _CardReadAlongButtonState extends State<CardReadAlongButton> {
  @override
  void initState() {
    super.initState();
    ReadAlongApiClient().startMonitoring(widget.itemId);
  }

  @override
  void didUpdateWidget(CardReadAlongButton old) {
    super.didUpdateWidget(old);
    if (old.itemId != widget.itemId) {
      ReadAlongApiClient().startMonitoring(widget.itemId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l = AppLocalizations.of(context)!;
    final client = ReadAlongApiClient();
    return ListenableBuilder(
      listenable: client,
      builder: (context, _) {
        final st = ReadAlongBookState.of(widget.itemId, widget.chapterCount);
        final pct = (st.fraction * 100).round();
        final Color color = st.failed
            ? cs.error
            : st.complete
                ? Colors.green
                : st.working
                    ? Colors.amber
                    : cs.onSurfaceVariant;
        final String label = st.working
            ? '$pct%'
            : st.complete
                ? l.readAlongReady
                : st.failed
                    ? l.readAlongFailed
                    : l.readAlongStartReadAlong;
        final iconSize = widget.compact ? 13.0 : (widget.large ? 20.0 : 16.0);
        final fontSize = widget.compact ? 10.0 : (widget.large ? 13.0 : 11.0);
        final vPad = widget.compact ? 8.0 : (widget.large ? 14.0 : 10.0);
        final radius = widget.compact ? 10.0 : (widget.large ? 14.0 : 12.0);
        final Widget icon = st.working
            ? SizedBox(
                width: iconSize + 2,
                height: iconSize + 2,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  value: st.fraction > 0 ? st.fraction : null,
                  color: color,
                  backgroundColor: color.withValues(alpha: 0.2),
                ),
              )
            : Icon(
                st.complete
                    ? Icons.check_circle_rounded
                    : st.failed
                        ? Icons.error_outline_rounded
                        : Icons.record_voice_over_rounded,
                size: iconSize,
                color: color);
        return Pressable(
          onTap: widget.onTap,
          child: Container(
            padding: EdgeInsets.symmetric(vertical: vPad),
            decoration: BoxDecoration(
              color: st.working || st.complete
                  ? color.withValues(alpha: 0.10)
                  : cs.onSurface.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                  color: st.working || st.complete
                      ? color.withValues(alpha: 0.35)
                      : cs.onSurface.withValues(alpha: 0.08)),
            ),
            child: widget.compact || widget.iconsOnly
                ? Center(child: icon)
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      icon,
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: color,
                              fontSize: fontSize,
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

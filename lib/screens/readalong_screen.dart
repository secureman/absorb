import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../l10n/app_localizations.dart';
import '../services/audio_player_service.dart';
import '../services/reader_theme_service.dart';
import '../widgets/reader_theme_sheet.dart';
import '../widgets/readalong_view.dart';

/// The fork's full screen read-along reader for transcripts made with Groq.
/// A screen of its own, so it doesn't depend on how the player is laid out.
class ReadAlongScreen extends StatefulWidget {
  const ReadAlongScreen({super.key, required this.player});
  final AudioPlayerService player;

  static Future<void> open(BuildContext context, AudioPlayerService player) =>
      Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
          builder: (_) => ReadAlongScreen(player: player)));

  @override
  State<ReadAlongScreen> createState() => _ReadAlongScreenState();
}

class _ReadAlongScreenState extends State<ReadAlongScreen> {
  @override
  void initState() {
    super.initState();
    widget.player.setFullscreenReader(true);
    widget.player.loadVttForCurrentChapter();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WakelockPlus.enable();
  }

  @override
  void dispose() {
    final player = widget.player;
    // Not during teardown: it notifies listeners.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => player.setFullscreenReader(false));
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: ReaderThemeService(),
      builder: (context, _) {
        final theme = ReaderThemeService().data;
        Widget round(IconData icon, String tip, VoidCallback onTap) => Material(
              color: theme.surface.withValues(alpha: 0.9),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: Tooltip(
                  message: tip,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Icon(icon, size: 20, color: theme.text),
                  ),
                ),
              ),
            );
        return Scaffold(
          backgroundColor: theme.background,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(child: ReadAlongView(player: widget.player)),
              Positioned(
                top: 8,
                bottom: 8,
                left: 6,
                width: 26,
                child: _FullscreenChapterStrip(
                  player: widget.player,
                  accent: theme.highlightBg,
                ),
              ),
              Positioned(
                top: MediaQuery.paddingOf(context).top + 8,
                right: 12,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    round(Icons.palette_outlined, l.readAlongReaderTheme,
                        () => showReaderThemeSheet(context)),
                    const SizedBox(width: 8),
                    round(Icons.fullscreen_exit_rounded,
                        l.readAlongExitFullscreen,
                        () => Navigator.of(context).pop()),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// vertical chapter-progress rail docked to the left edge of the fullscreen
// reader. Tap/drag anywhere on it to seek within the chapter. The playhead
// core rides the fill tip and reaches the strip's end exactly when the
// chapter ends.
class _FullscreenChapterStrip extends StatelessWidget {
  const _FullscreenChapterStrip({required this.player, required this.accent});

  final AudioPlayerService player;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([player, ReaderThemeService()]),
      builder: (context, _) {
        final theme = ReaderThemeService().data;
        final chapterDurMs =
            ((player.currentChapterEnd - player.currentChapterStart) * 1000)
                .round();
        final posMs = player.chapterPosition.inMilliseconds;
        final progress = chapterDurMs <= 0
            ? 0.0
            : (posMs / chapterDurMs).clamp(0.0, 1.0);
        return LayoutBuilder(
          builder: (context, constraints) {
            final trackHeight = constraints.maxHeight;

            void seekFrom(Offset local) {
              if (trackHeight <= 0 || chapterDurMs <= 0) return;
              final frac =
                  (local.dy / trackHeight).clamp(0.0, 1.0).toDouble();
              final chapterStartMs =
                  (player.currentChapterStart * 1000).round();
              player.seekTo(Duration(
                  milliseconds:
                      chapterStartMs + (chapterDurMs * frac).round()));
            }

            return Semantics(
              label: AppLocalizations.of(context)!.readAlongChapterProgress,
              value: '${(progress * 100).round()}%',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => seekFrom(d.localPosition),
                onVerticalDragStart: (d) => seekFrom(d.localPosition),
                onVerticalDragUpdate: (d) => seekFrom(d.localPosition),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: progress),
                  duration: const Duration(milliseconds: 600),
                  curve: Curves.easeOutSine,
                  builder: (context, value, _) => CustomPaint(
                    painter: _ReadAlongStripPainter(
                      progress: value.clamp(0.0, 1.0).toDouble(),
                      accent: accent,
                      track: theme.text.withValues(
                          alpha: theme.isDark ? 0.18 : 0.30),
                      isDark: theme.isDark,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _ReadAlongStripPainter extends CustomPainter {
  _ReadAlongStripPainter({
    required this.progress,
    required this.accent,
    required this.track,
    required this.isDark,
  });

  final double progress;
  final Color accent;
  final Color track;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.height <= 0) return;
    final centerX = size.width / 2;
    const width = 3.0;
    const radius = Radius.circular(1.5);

    final rail = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(centerX, size.height / 2),
        width: width,
        height: size.height,
      ),
      radius,
    );
    canvas.drawRRect(rail, Paint()..color = track);

    final fillH =
        (size.height * progress).clamp(0.0, size.height).toDouble();
    if (fillH <= 0) return;
    final lit = RRect.fromRectAndRadius(
      Rect.fromLTWH(centerX - width / 2, 0, width, fillH),
      radius,
    );
    final coreColor = isDark ? accent.withValues(alpha: 0.95) : accent;
    canvas.drawRRect(
      lit,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.35, 1.0],
          colors: [
            accent.withValues(alpha: isDark ? 0.30 : 0.55),
            accent.withValues(alpha: isDark ? 0.55 : 0.80),
            coreColor,
          ],
        ).createShader(lit.outerRect),
    );

    // Bright core anchored at the fill tip (the playhead).
    final playheadY = fillH;
    const glowH = 26.0;
    if (playheadY > 0 && playheadY < size.height) {
      final coreTop = (playheadY - glowH).clamp(0.0, size.height).toDouble();
      final core = RRect.fromRectAndRadius(
        Rect.fromLTWH(centerX - width / 2 - 0.5, coreTop, width + 1.0,
            playheadY - coreTop),
        radius,
      );
      canvas.drawRRect(
        core,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              coreColor.withValues(alpha: 0.0),
              coreColor.withValues(alpha: 0.45),
            ],
          ).createShader(core.outerRect),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ReadAlongStripPainter old) =>
      progress != old.progress ||
      accent != old.accent ||
      track != old.track ||
      isDark != old.isDark;
}

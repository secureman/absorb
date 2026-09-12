import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../l10n/app_localizations.dart';
import '../models/reader_theme.dart';
import '../models/vtt_cue.dart';
import '../services/audio_player_service.dart';
import '../services/readalong_api_client.dart';
import '../services/reader_theme_service.dart';
import 'overlay_toast.dart';
import 'readalong_config_sheet.dart';

/// Follow-along read-along transcript, ported from Transcriber's
/// `ReadingView` and translated from Riverpod to Absorb's singleton
/// `AudioPlayerService` (consumed through [ListenableBuilder], the same
/// pattern the cards use — Absorb has no Provider<AudioPlayerService> in
/// its tree and no second state system is introduced here).
///
/// Shows the chapter's cues with karaoke-style word highlighting that
/// tracks the playhead; tapping any word seeks there. The auto-scroll
/// guards (`_autoFollowSuspended`, `_atEnd`, `_autoScrollInFlight`) are
/// ported verbatim — they fix real bugs (jitter near end-of-chapter,
/// scrolling to unmounted list items, yanking the user's manual scroll).
class ReadAlongView extends StatefulWidget {
  const ReadAlongView({super.key, required this.player});

  final AudioPlayerService player;

  @override
  State<ReadAlongView> createState() => _ReadAlongViewState();
}

class _ReadAlongViewState extends State<ReadAlongView> {
  // scrollable_positioned_list instead of a plain ScrollController +
  // GlobalKey/ensureVisible: the old approach could only scroll to a cue
  // whose widget was still mounted (i.e. within the viewport + cache
  // extent). Scroll far enough away — in either direction — and the
  // target cue's Element gets discarded, so the resync button silently
  // did nothing. This controller tracks index positions independently of
  // what's currently built, so scrollTo/jumpTo work no matter how far
  // away the current scroll position is.
  final _itemScrollController = ItemScrollController();
  final _itemPositionsListener = ItemPositionsListener.create();
  int? _lastScrolledCue;
  // True once the user has manually dragged the list away from wherever
  // auto-follow last put it. While true, auto-follow is suspended (so the
  // user can freely read ahead or back without being yanked away) and the
  // floating "jump back to playhead" button appears.
  bool _autoFollowSuspended = false;

  // -- End-of-chapter auto-scroll guards --------------------------------
  // Near the end of a chapter the target cue's desired offset exceeds the
  // list's maxScrollExtent, so re-issuing scrollTo for every new cue just
  // re-animates toward an unreachable position — a jittery/stuttering loop
  // (worst in fullscreen, where the transcript owns the whole screen).
  // Three guards against that:
  //  * _atEnd — the list is already scrolled as far as it can go; later cue
  //    updates only advance the text highlight in place, with no scroll
  //    animation at all.
  //  * _autoScrollInFlight — never stack a second animation on top of an
  //    in-flight one; coalesce into _pendingScrollCue instead.
  //  * content changes/deep resyncs compare against _lastScrolledCue before
  //    scrolling, so identical targets never re-animate.
  bool _atEnd = false;
  bool _autoScrollInFlight = false;
  int? _pendingScrollCue;
  int _lastItemCount = -1;

  @override
  void initState() {
    super.initState();
    // Tracks the live scroll position so "already at the bottom" can be
    // detected even between rebuilds (ScrollablePositionedList notifies this
    // listener as the user drags / animations settle).
    _itemPositionsListener.itemPositions.addListener(_onItemPositionsChanged);
    // Kick the transcript load the first time the reader opens; later
    // openings for the same chapter hit the same-chapter fast path.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.player.loadVttForCurrentChapter();
    });
  }

  @override
  void dispose() {
    _itemPositionsListener.itemPositions.removeListener(
      _onItemPositionsChanged,
    );
    super.dispose();
  }

  /// Updates [_atEnd] from the live item positions. The list is considered
  /// fully scrolled when the last item (the trailing spacer at cueCount) is
  /// visibly at the bottom edge of the viewport.
  void _onItemPositionsChanged() {
    final itemCount = _lastItemCount;
    if (itemCount <= 0) return;
    var atEnd = false;
    for (final p in _itemPositionsListener.itemPositions.value) {
      if (p.index == itemCount - 1 && p.itemTrailingEdge >= 0.999) {
        atEnd = true;
        break;
      }
    }
    if (atEnd != _atEnd && mounted) setState(() => _atEnd = atEnd);
  }

  void _scrollToCue(int ci, {bool force = false}) {
    if (_autoFollowSuspended && !force) return;
    if (ci == _lastScrolledCue && !force) return;
    _lastScrolledCue = ci;
    if (!_itemScrollController.isAttached) return;
    // Already at the end of the list: the target is unreachable (its offset
    // is past maxScrollExtent), so skip the animation entirely — the
    // highlight still advances in place.
    if (_atEnd && !force) return;
    // Don't layer a second scroll animation on top of an in-flight one.
    // Coalesce into a single pending target instead, applied when the
    // current animation settles.
    if (_autoScrollInFlight) {
      _pendingScrollCue = ci;
      return;
    }
    _autoScrollInFlight = true;
    _itemScrollController
        .scrollTo(
          index: ci,
          alignment: 0.3,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        )
        .whenComplete(() {
          _autoScrollInFlight = false;
          if (!mounted) return;
          final pending = _pendingScrollCue;
          _pendingScrollCue = null;
          if (pending != null) _scrollToCue(pending);
          // Re-evaluate bottom state now that the animation settled — a
          // scroll ending at the bottom flips _atEnd so subsequent cue
          // updates stop re-animating.
          _onItemPositionsChanged();
        });
  }

  void _resync(int? cueIndex) {
    setState(() => _autoFollowSuspended = false);
    if (cueIndex != null) _scrollToCue(cueIndex, force: true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l = AppLocalizations.of(context)!;
    final fullscreen = widget.player.fullscreenReader;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.player, ReaderThemeService()]),
      builder: (context, _) {
        final player = widget.player;
        final readerTheme = ReaderThemeService().data;
        if (!player.hasVtt) return _notReady(context, player, cs, l, readerTheme);

        final cueIndex = player.currentCueIndex;

        // New chapter / different transcript length -> reset per-chapter
        // auto-scroll bookkeeping so the first cue re-centers cleanly and
        // the bottom-of-list flag doesn't leak in from the previous chapter.
        final itemCount = player.cues.length + 1;
        if (itemCount != _lastItemCount) {
          _lastItemCount = itemCount;
          _lastScrolledCue = null;
          _atEnd = false;
          _autoScrollInFlight = false;
          _pendingScrollCue = null;
        }

        if (cueIndex != null) _scrollToCue(cueIndex);

        // Single callback used by every word. The cue's children call this
        // with the timestamp of the tapped word.
        void onWordTap(Duration ts) {
          player.seekToChapterPosition(ts);
        }

        return ColoredBox(
          color: readerTheme.background,
          child: Column(
            children: [
              Expanded(
                // Brief fade-in when a new chapter's transcript arrives (or
                // after a fullscreen toggle re-layout) so the reset-to-top
                // isn't an abrupt cut.
                child: TweenAnimationBuilder<double>(
                  key:
                      ValueKey('chapter-${player.currentChapterIndex ?? 0}'),
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOutCubic,
                  builder: (context, opacity, child) =>
                      Opacity(opacity: opacity, child: child),
                  child: Stack(
                    children: [
                      // Fade the top and bottom edges so text scrolls in/out
                      // smoothly instead of hard-clipping (E-READER parity).
                      ShaderMask(
                        shaderCallback: (rect) => const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.black,
                            Colors.black,
                            Colors.transparent,
                          ],
                          stops: [0.0, 0.06, 0.92, 1.0],
                        ).createShader(rect),
                        blendMode: BlendMode.dstIn,
                        child: NotificationListener<UserScrollNotification>(
                        onNotification: (n) {
                          // Manual drag away from the playhead suspends
                          // auto-follow and reveals the resync button;
                          // flings that settle back near the playhead leave
                          // the suspended flag to the explicit resync tap.
                          if (n.direction != ScrollDirection.idle) {
                            if (!_autoFollowSuspended) {
                              setState(() => _autoFollowSuspended = true);
                            }
                          }
                          return false;
                        },
                        child: ScrollablePositionedList.builder(
                          itemScrollController: _itemScrollController,
                          itemPositionsListener: _itemPositionsListener,
                          physics: const BouncingScrollPhysics(),
                          padding: EdgeInsets.only(
                            // Fullscreen docks a slim vertical progress strip
                            // to the left edge — give the text room to clear.
                            left: fullscreen ? 46 : 22,
                            right: 22,
                            top: 28,
                            bottom: 28,
                          ),
                          itemCount: player.cues.length + 1,
                          itemBuilder: (context, i) {
                            if (i == player.cues.length) {
                              return const SizedBox(height: 40);
                            }
                            return _CueParagraph(
                              key: ValueKey(i),
                              cue: player.cues[i],
                              cueIndex: i,
                              activeCueIndex: cueIndex,
                              activeWordIndex: cueIndex == i
                                  ? player.currentWordIndex
                                  : null,
                              readerTheme: readerTheme,
                              onWordTap: onWordTap,
                            );
                          },
                        ),
                      ),
                      ),
                      if (_autoFollowSuspended)
                        Positioned(
                          right: 16,
                          bottom: 16,
                          child: _ResyncButton(
                            theme: cs,
                            tooltip: l.readAlongResyncTip,
                            onTap: () => _resync(cueIndex),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
// -- Non-ready states (loading / transcribing / empty / error) ------------

extension _ReadAlongNotReady on _ReadAlongViewState {
  Widget _notReady(BuildContext context, AudioPlayerService player,
      ColorScheme cs, AppLocalizations l, ReaderThemeData rt) {
    switch (player.vttStatus) {
      case VttReadAlongStatus.loading:
        return _centerMessage(
          rt,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 16),
              Text(
                l.readAlongLoadingTranscript,
                style: TextStyle(
                  color: rt.text.withValues(alpha: 0.6),
                  fontSize: 15,
                ),
              ),
            ],
          ),
        );
      case VttReadAlongStatus.transcribing:
        final p = player.transcribeProgress.clamp(0.0, 1.0);
        return _centerMessage(
          rt,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 16),
              Text(
                l.readAlongTranscribingNow,
                style: TextStyle(
                  color: rt.text.withValues(alpha: 0.6),
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: p,
                  minHeight: 5,
                  backgroundColor: rt.text.withValues(alpha: 0.1),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l.readAlongProcessingPercent((p * 100).round()),
                style: TextStyle(
                  color: rt.text.withValues(alpha: 0.5),
                  fontSize: 12,
                ),
              ),
            ],
          ),
        );
      case VttReadAlongStatus.error:
        return _centerMessage(
          rt,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded,
                  color: cs.error.withValues(alpha: 0.7), size: 40),
              const SizedBox(height: 12),
              Text(
                l.readAlongTranscriptionError,
                style: TextStyle(
                  color: rt.text.withValues(alpha: 0.6),
                  fontSize: 15,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () =>
                    player.loadVttForCurrentChapter(force: true),
                child: Text(l.readAlongRetry),
              ),
            ],
          ),
        );
      case VttReadAlongStatus.ready:
      case VttReadAlongStatus.notFound:
        return _emptyState(context, player, cs, l, rt);
    }
  }

  Widget _centerMessage(ReaderThemeData rt, {required Widget child}) {
    return ColoredBox(
      color: rt.background,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: child,
        ),
      ),
    );
  }

  /// No transcript for this chapter yet: explain + offer to transcribe
  /// (kicking off the job and flipping into the transcribing state), or to
  /// configure the server when none is set.
  Widget _emptyState(BuildContext context, AudioPlayerService player,
      ColorScheme cs, AppLocalizations l, ReaderThemeData rt) {
    if (player.currentItemId == null || player.chapters.isEmpty) {
      return _centerMessage(
        rt,
        child: Text(
          l.readAlongNoTranscriptYet,
          style: TextStyle(
            color: rt.text.withValues(alpha: 0.6),
            fontSize: 15,
          ),
          textAlign: TextAlign.center,
        ),
      );
    }
    return ColoredBox(
      color: rt.background,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.graphic_eq_rounded,
                color: rt.text.withValues(alpha: 0.4),
                size: 40,
              ),
              const SizedBox(height: 12),
              Text(
                l.readAlongEmptyTitle,
                style: TextStyle(
                  color: rt.text.withValues(alpha: 0.6),
                  fontSize: 15,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              _TranscribeCta(player: player),
            ],
          ),
        ),
      ),
    );
  }
}

/// "TRANSCRIBE NOW" button with in-flight spinner: opens the server-URL
/// sheet when no server is configured, otherwise enqueues the current
/// chapter and lets the reader's transcribing state take over.
class _TranscribeCta extends StatefulWidget {
  const _TranscribeCta({required this.player});
  final AudioPlayerService player;

  @override
  State<_TranscribeCta> createState() => _TranscribeCtaState();
}

class _TranscribeCtaState extends State<_TranscribeCta> {
  bool _busy = false;

  Future<void> _run() async {
    if (_busy) return;
    final client = ReadAlongApiClient();
    if (await client.getServerUrl() == null) {
      if (!mounted) return;
      await showReadAlongConfigSheet(context);
      return;
    }
    setState(() => _busy = true);
    final ok = await widget.player.transcribeCurrentChapter();
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) {
      showOverlayToast(
        context,
        AppLocalizations.of(context)!.readAlongTranscriptionError,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return FilledButton(
      onPressed: _busy ? null : _run,
      child: _busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(l.readAlongTranscribeNow),
    );
  }
}
// -- Resync-to-playhead floating button -----------------------------------

class _ResyncButton extends StatelessWidget {
  const _ResyncButton(
      {required this.theme, required this.tooltip, required this.onTap});
  final ColorScheme theme;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(28),
        child: Tooltip(
          message: tooltip,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: theme.brightness == Brightness.dark
                  ? Colors.white
                  : theme.onSurface,
              shape: BoxShape.circle,
              boxShadow: const [
                BoxShadow(
                  color: Colors.black38,
                  blurRadius: 10,
                  offset: Offset(0, 3),
                ),
              ],
            ),
            child: Icon(
              Icons.center_focus_strong_rounded,
              color: theme.brightness == Brightness.dark
                  ? Colors.black87
                  : theme.surface,
              size: 22,
            ),
          ),
        ),
      ),
    );
  }
}

// -- Cue paragraph (stable layout, reliable tap) --------------------------
//
// One Text.rich per cue, with one TapGestureRecognizer per word.
// Layout doesn't shift when the active word changes (the highlighted
// word is rendered as a WidgetSpan inside the same Text.rich, so the
// line breaks and word positions stay put). Past words get a dim color
// via TextSpan.color; the active word gets a WidgetSpan with a
// background-color Container.
//
// The currently-playing cue additionally sits inside a soft rounded
// gradient card — the sentence-level highlight, layered on top of the
// per-word highlight rather than replacing it.

class _CueParagraph extends StatelessWidget {
  const _CueParagraph({
    super.key,
    required this.cue,
    required this.cueIndex,
    required this.activeCueIndex,
    required this.activeWordIndex,
    required this.readerTheme,
    required this.onWordTap,
  });

  final VttCue cue;
  final int cueIndex;
  final int? activeCueIndex;
  final int? activeWordIndex;
  final ReaderThemeData readerTheme;
  final void Function(Duration) onWordTap;

  @override
  Widget build(BuildContext context) {
    final isCurrent = activeCueIndex == cueIndex;
    final isPastCue = activeCueIndex != null && cueIndex < activeCueIndex!;

    // Highlight colors come from the selected reader theme, not the app
    // color scheme, so the transcript matches the Transcriber palette.
    final highlightBg = readerTheme.highlightBg;
    final highlightText = readerTheme.highlightText;
    // Lora serif like Transcriber's AppTheme.readingStyle (size kept at
    // Absorb's 19sp; Transcriber defaults to 22).
    final baseStyle = GoogleFonts.lora(
      fontSize: 19,
      height: 1.9,
      color: readerTheme.text,
      fontWeight: FontWeight.w400,
    );
    final dimStyle = baseStyle.copyWith(
      color: readerTheme.text.withValues(alpha: readerTheme.dimOpacity),
    );
    final activeTextStyle = baseStyle.copyWith(
      fontWeight: FontWeight.w700,
      color: highlightText,
    );

    // Build inline spans. A WidgetSpan for the active word so it gets
    // the pill background, TextSpan for everything else.
    final spans = <InlineSpan>[];
    for (var wi = 0; wi < cue.words.length; wi++) {
      final word = cue.words[wi];
      final isActive = isCurrent && wi == activeWordIndex;
      final isPastWord = isPastCue ||
          (isCurrent && activeWordIndex != null && wi < activeWordIndex!);

      if (isActive) {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onWordTap(word.start),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: highlightBg,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(word.text, style: activeTextStyle),
              ),
            ),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: word.text,
            style: isPastWord ? dimStyle : baseStyle,
            recognizer: TapGestureRecognizer()
              ..onTap = () => onWordTap(word.start),
          ),
        );
      }

      // Inter-word space, except after the last word.
      if (wi < cue.words.length - 1) {
        spans.add(
          TextSpan(text: ' ', style: isPastWord ? dimStyle : baseStyle),
        );
      }
    }

    final paragraph = Text.rich(
      TextSpan(children: spans),
      textAlign: TextAlign.justify,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: isCurrent
          ? AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    highlightBg.withValues(
                      alpha: readerTheme.isDark ? 0.22 : 0.16,
                    ),
                    highlightBg.withValues(
                      alpha: readerTheme.isDark ? 0.06 : 0.05,
                    ),
                  ],
                ),
              ),
              child: paragraph,
            )
          : paragraph,
    );
  }
}

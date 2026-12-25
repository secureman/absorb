import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/library_provider.dart';
import '../screens/app_shell.dart';
import '../services/audio_player_service.dart';
import '../services/chromecast_service.dart';
import '../services/jump_undo.dart';
import '../services/local_media_service.dart';
import '../services/readalong_api_client.dart';
import 'absorbing_shared.dart';
import 'adaptive_modal.dart';
import 'expressive.dart';
import 'overlay_toast.dart';
import 'readalong_config_sheet.dart';
import 'readalong_status.dart';
import 'tints.dart';
import 'tonal_book_theme.dart';

void showChaptersSheet({
  required BuildContext context,
  required Color accent,
  required TextTheme tt,
  required List<dynamic> chapters,
  required double totalDuration,
  required double currentPosition,
  required bool isPlaybackActive,
  required bool isCastingThis,
  required double displaySpeed,
  required AudioPlayerService player,
  String? itemId,
}) {
  if (chapters.isEmpty) return;

  int currentIdx = -1;
  for (int i = 0; i < chapters.length; i++) {
    final ch = chapters[i] as Map<String, dynamic>;
    final start = (ch['start'] as num?)?.toDouble() ?? 0;
    final end = (ch['end'] as num?)?.toDouble() ?? 0;
    if (currentPosition >= start && currentPosition < end) {
      currentIdx = i;
      break;
    }
  }

  showAdaptiveSheetDialog(
    context: context,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    widthClass: DialogWidthClass.action,
    initialChildSize: 0.6,
    minChildSize: 0.05,
    snap: true,
    maxChildSize: 0.9,
    builder: (ctx, sc) {
      if (currentIdx > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final row = 48.0 + ExpressiveListItem.extraHeight;
          final target = currentIdx * row - row;
          if (sc.hasClients)
            sc.jumpTo(target.clamp(0, sc.position.maxScrollExtent));
        });
      }
      return _ChaptersSheetBody(
        scrollController: sc,
        accent: accent,
        tt: tt,
        chapters: chapters,
        totalDuration: totalDuration,
        currentPosition: currentPosition,
        isPlaybackActive: isPlaybackActive,
        isCastingThis: isCastingThis,
        displaySpeed: displaySpeed,
        player: player,
        itemId: itemId,
      );
    },
  );
}

/// Sheet content. Owns the read-along multi-select state: "Select" (or a long
/// press on a row) swaps the chapter numbers for checkboxes so several chapters
/// can be queued at once. Keeps transcription progress up to date while open.
class _ChaptersSheetBody extends StatefulWidget {
  const _ChaptersSheetBody({
    required this.scrollController,
    required this.accent,
    required this.tt,
    required this.chapters,
    required this.totalDuration,
    required this.currentPosition,
    required this.isPlaybackActive,
    required this.isCastingThis,
    required this.displaySpeed,
    required this.player,
    required this.itemId,
  });

  final ScrollController scrollController;
  final Color accent;
  final TextTheme tt;
  final List<dynamic> chapters;
  final double totalDuration;
  final double currentPosition;
  final bool isPlaybackActive;
  final bool isCastingThis;
  final double displaySpeed;
  final AudioPlayerService player;
  final String? itemId;

  @override
  State<_ChaptersSheetBody> createState() => _ChaptersSheetBodyState();
}

class _ChaptersSheetBodyState extends State<_ChaptersSheetBody> {
  bool _selecting = false;
  final Set<int> _selected = {};
  bool _transcribing = false;

  @override
  void initState() {
    super.initState();
    final id = widget.itemId;
    if (id != null) ReadAlongApiClient().startMonitoring(id);
  }

  @override
  void dispose() {
    final id = widget.itemId;
    if (id != null) ReadAlongApiClient().stopMonitoring(id);
    super.dispose();
  }

  void _toggleSelect(int i) {
    setState(() {
      if (!_selected.remove(i)) {
        _selected.add(i);
        _selecting = true;
      } else if (_selected.isEmpty) {
        _selecting = false;
      }
    });
  }

  Future<void> _transcribeSelected(AppLocalizations l) async {
    final itemId = widget.itemId;
    if (itemId == null || _selected.isEmpty || _transcribing) return;
    final client = ReadAlongApiClient();
    if (!await client.hasApiKey()) {
      if (!mounted) return;
      await showReadAlongConfigSheet(context);
      return;
    }
    if (!mounted) return;
    setState(() => _transcribing = true);
    final res = await client.transcribeChapters(
        itemId, _selected.toList()..sort());
    if (!mounted) return;
    setState(() {
      _transcribing = false;
      _selected.clear();
      _selecting = false;
    });
    _toastQueued(context, res?.anyEnqueued == true, l);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final chapters = widget.chapters;
    final itemId = widget.itemId;
    final accent = widget.accent;
    final tt = widget.tt;
    return Container(
        decoration: BoxDecoration(
          color: PopupCover.themeFor(context).bottomSheetTheme.backgroundColor,
          borderRadius: sheetCorners(context),
          border: Border(
            top: BorderSide(color: PopupCover.themeFor(context).colorScheme.outlineVariant.withValues(alpha: 0.2), width: 1),
          ),
        ),
        child: Column(
          children: [
            SheetHandle(child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.24),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            )),
            SheetHeader(
              centered: true,
              child: Text(
                _selecting
                    ? l.readAlongSelectedCount(_selected.length)
                    : l.chaptersCount(chapters.length),
                style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (itemId != null) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => setState(() {
                      _selecting = !_selecting;
                      _selected.clear();
                    }),
                    child: Text(
                        _selecting ? l.cancel : l.readAlongSelectChapters),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ReadAlongSummaryRow(
                  itemId: itemId,
                  chapterCount: chapters.length,
                  onTranscribe: () =>
                      _runTranscribeFlow(context, itemId, null, l),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Expanded(
              child: CardChaptersList(
                accent: accent,
                chapters: chapters,
                totalDuration: widget.totalDuration,
                currentPosition: widget.currentPosition,
                isPlaybackActive: widget.isPlaybackActive,
                isCastingThis: widget.isCastingThis,
                displaySpeed: widget.displaySpeed,
                player: widget.player,
                itemId: itemId,
                scrollController: widget.scrollController,
                closeOnSelection: true,
                showTranscription: true,
                selection: _selecting ? _selected : null,
                onToggleSelect: _toggleSelect,
              ),
            ),
            if (_selecting && itemId != null)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: () => setState(() => _selected.addAll(
                            List.generate(chapters.length, (i) => i))),
                        child: Text(l.readAlongSelectAll),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: _selected.isEmpty || _transcribing
                            ? null
                            : () => _transcribeSelected(l),
                        icon: _transcribing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.graphic_eq_rounded, size: 18),
                        label: Text(
                            l.readAlongTranscribeCount(_selected.length)),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
  }
}

void _toastQueued(BuildContext context, bool queued, AppLocalizations l) {
  showOverlayToast(
    context,
    queued ? l.readAlongQueued : l.readAlongAlreadyTranscribed,
    icon: queued
        ? Icons.graphic_eq_rounded
        : Icons.check_circle_outline_rounded,
  );
}

/// Ask for the Groq key first if there is none, then queue one chapter (or the
/// whole book when [chapterIndex] is null) and say what happened.
Future<void> _runTranscribeFlow(
  BuildContext context,
  String itemId,
  int? chapterIndex,
  AppLocalizations l,
) async {
  final client = ReadAlongApiClient();
  final hasKey = await client.hasApiKey();
  if (!context.mounted) return;
  if (!hasKey) {
    await showReadAlongConfigSheet(context);
    return;
  }
  final res = chapterIndex == null
      ? await client.transcribeBook(itemId)
      : await client.transcribeChapter(itemId, chapterIndex);
  if (!context.mounted) return;
  _toastQueued(context, res?.anyEnqueued == true, l);
}

/// Chapter list shared by the card chapter sheet and embedded player panels.
///
/// Set [closeOnSelection] to false when the list is embedded in a persistent
/// desktop panel. Chapter taps will still seek or start playback without
/// closing the surrounding route.
class CardChaptersList extends StatelessWidget {
  final Color accent;
  final List<dynamic> chapters;
  final double totalDuration;
  final double currentPosition;
  final bool isPlaybackActive;
  final bool isCastingThis;
  final double displaySpeed;
  final AudioPlayerService player;
  final String? itemId;
  final ScrollController? scrollController;
  final bool closeOnSelection;

  /// Just the chapter's name and length on each row.
  final bool plain;

  /// Called once a chapter has been picked.
  final VoidCallback? onSelected;

  /// Show each chapter's transcription state and a button to transcribe it.
  final bool showTranscription;

  /// The picked chapters while selecting several, null otherwise.
  final Set<int>? selection;
  final ValueChanged<int>? onToggleSelect;

  /// The height of one row, for scrolling the list to a chapter.
  static double get rowHeight => 48.0 + ExpressiveListItem.extraHeight;

  const CardChaptersList({
    super.key,
    required this.accent,
    required this.chapters,
    required this.totalDuration,
    required this.currentPosition,
    required this.isPlaybackActive,
    required this.isCastingThis,
    required this.displaySpeed,
    required this.player,
    this.itemId,
    this.scrollController,
    this.closeOnSelection = false,
    this.plain = false,
    this.onSelected,
    this.showTranscription = false,
    this.selection,
    this.onToggleSelect,
  });

  @override
  Widget build(BuildContext context) {
    final cast = ChromecastService();
    final Stream<Duration>? positionStream = isCastingThis
        ? cast.castPositionStream
        : isPlaybackActive
        ? player.absolutePositionStream
        : null;

    return StreamBuilder<Duration>(
      stream: positionStream,
      initialData: Duration(milliseconds: (currentPosition * 1000).round()),
      builder: (context, snapshot) {
        final position = isCastingThis
            ? cast.castPosition.inMilliseconds / 1000.0
            : isPlaybackActive
            ? (snapshot.data ?? player.position).inMilliseconds / 1000.0
            : currentPosition;
        final tt = Theme.of(context).textTheme;
        final cs = Theme.of(context).colorScheme;
        final l = AppLocalizations.of(context)!;
        final accent = popupAccent(context, this.accent);

        return ListView.builder(
          controller: scrollController,
          // The pop-up list opens scrolled to the current chapter, so its
          // rows are held to the height that scroll is worked out with. A
          // desktop draws list rows shorter than a phone does.
          itemExtent: plain ? rowHeight : null,
          itemCount: chapters.length,
          itemBuilder: (_, i) {
            final chapter = chapters[i] as Map<String, dynamic>;
            final chapterTitle =
                chapter['title'] as String? ?? l.chapterNumber(i + 1);
            final start = (chapter['start'] as num?)?.toDouble() ?? 0;
            final end = (chapter['end'] as num?)?.toDouble() ?? 0;
            final isCurrent = (isPlaybackActive || plain) &&
                position >= start &&
                position < end;
            final isFinished = isPlaybackActive && position >= end;
            final percent = totalDuration > 0
                ? (end / totalDuration * 100).round()
                : 0;

            return ExpressiveListItem(
              index: i,
              count: chapters.length,
              selected: isCurrent,
              accent: accent,
              child: ListTile(
              dense: true,
              selected: isCurrent,
              selectedTileColor: ExpressiveListItem.on ? Colors.transparent : accent.withValues(alpha: Tints.faint),
              leading: plain ? null : SizedBox(
                width: 28,
                child: selection != null
                    ? Checkbox(
                        value: selection!.contains(i),
                        activeColor: accent,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onChanged: (_) => onToggleSelect?.call(i),
                      )
                    : isFinished
                    ? Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.4),
                      )
                    : Text(
                        '${i + 1}',
                        textAlign: TextAlign.center,
                        style: tt.labelMedium?.copyWith(
                          fontWeight: isCurrent
                              ? FontWeight.w700
                              : FontWeight.w400,
                          color: isCurrent ? accent : cs.onSurfaceVariant,
                        ),
                      ),
              ),
              title: Text(
                chapterTitle,
                maxLines: plain ? 1 : null,
                overflow: plain ? TextOverflow.ellipsis : null,
                style: tt.bodyMedium?.copyWith(
                  fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
                  color: isCurrent
                      ? cs.onSurface
                      : isFinished
                      ? cs.onSurface.withValues(alpha: 0.4)
                      : cs.onSurface.withValues(alpha: 0.7),
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showTranscription && itemId != null && selection == null) ...[
                    ReadAlongStatusBadge(itemId: itemId!, chapterIndex: i),
                    const SizedBox(width: 4),
                    GestureDetector(
                      onTap: () =>
                          _runTranscribeFlow(context, itemId!, i, l),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.graphic_eq_rounded,
                          size: 17,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.55),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (!plain) Text(
                    '$percent%',
                    style: tt.labelSmall?.copyWith(
                      color: isCurrent
                          ? accent.withValues(alpha: 0.7)
                          : cs.onSurface.withValues(alpha: 0.24),
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (!plain) const SizedBox(width: 8),
                  Text(
                    fmtDur((end - start) / displaySpeed),
                    style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
              onTap: () {
                if (selection != null) {
                  onToggleSelect?.call(i);
                  return;
                }
                _selectChapter(
                  context,
                  chapterTitle: chapterTitle,
                  start: start,
                );
              },
              onLongPress: showTranscription && itemId != null
                  ? () => onToggleSelect?.call(i)
                  : null,
            ));
          },
        );
      },
    );
  }

  Future<void> _selectChapter(
    BuildContext context, {
    required String chapterTitle,
    required double start,
  }) async {
    final seekPosition = Duration(seconds: start.round());
    if (isPlaybackActive) {
      if (isCastingThis) {
        JumpUndo.around(() => ChromecastService().seekTo(seekPosition), casting: true);
      } else {
        JumpUndo.around(() => player.seekTo(seekPosition));
      }
      if (closeOnSelection && context.mounted) Navigator.pop(context);
      onSelected?.call();
      return;
    }

    if (itemId == null) return;
    final l = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.cardChaptersPlayFromChapterTitle),
        content: Text(l.cardChaptersPlayFromChapterContent(chapterTitle)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l.cardChaptersPlay),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final auth = context.read<AuthProvider>();
    final lib = context.read<LibraryProvider>();
    if (closeOnSelection) Navigator.pop(context);
    onSelected?.call();
    if (LocalMediaService.isLocalId(itemId!)) {
      final book = LocalMediaService().bookFor(itemId!);
      if (book == null) return;
      await player.playItem(
        api: null,
        itemId: itemId!,
        title: book.title,
        author: book.author,
        coverUrl: book.coverPath,
        totalDuration: book.duration,
        chapters: book.chapters,
        startTime: start,
        forceStartTime: true,
        fromUi: true,
      );
      AppShell.goToAbsorbingGlobal();
      return;
    }
    final api = auth.apiService;
    if (api == null) return;

    final fullItem = await api.getLibraryItem(itemId!);
    if (fullItem == null) return;
    final media = fullItem['media'] as Map<String, dynamic>? ?? {};
    final metadata = media['metadata'] as Map<String, dynamic>? ?? {};
    final title = metadata['title'] as String? ?? '';
    final author = metadata['authorName'] as String? ?? '';
    final coverUrl = lib.getCoverUrl(itemId!);
    final duration = (media['duration'] is num)
        ? (media['duration'] as num).toDouble()
        : 0.0;
    final resolvedChapters = (media['chapters'] as List<dynamic>?) ?? [];
    await player.playItem(
      api: api,
      itemId: itemId!,
      title: title,
      author: author,
      coverUrl: coverUrl,
      totalDuration: duration,
      chapters: resolvedChapters,
      startTime: start,
      forceStartTime: true,
      libraryId: fullItem['libraryId'] as String?,
    );
    AppShell.goToAbsorbingGlobal();
  }
}

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/library_provider.dart';
import '../screens/app_shell.dart';
import '../services/local_media_service.dart';
import '../services/audio_player_service.dart';
import '../services/chromecast_service.dart';
import '../services/readalong_api_client.dart';
import 'absorbing_shared.dart';
import 'overlay_toast.dart';
import 'readalong_config_sheet.dart';
import 'readalong_status.dart';

/// Keep the shared per-book transcription status polling alive for exactly
/// as long as the chapter sheet is open.
class _ReadAlongSheetScope extends StatefulWidget {
  const _ReadAlongSheetScope({required this.itemId, required this.child});
  final String? itemId;
  final Widget child;

  @override
  State<_ReadAlongSheetScope> createState() => _ReadAlongSheetScopeState();
}

class _ReadAlongSheetScopeState extends State<_ReadAlongSheetScope> {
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

  @override
  Widget build(BuildContext context) => widget.child;
}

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
    if (currentPosition >= start && currentPosition < end) { currentIdx = i; break; }
  }

  final cast = ChromecastService();

  showModalBottomSheet(
    context: context, isScrollControlled: true, useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false, initialChildSize: 0.6, minChildSize: 0.05, snap: true, maxChildSize: 0.9,
      builder: (_, sc) {
        if (currentIdx > 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final target = currentIdx * 48.0 - 48;
            if (sc.hasClients) sc.jumpTo(target.clamp(0, sc.position.maxScrollExtent));
          });
        }
        return _ReadAlongSheetScope(
          itemId: itemId,
          child: _ChaptersSheetBody(
            scrollController: sc,
            accent: accent,
            tt: tt,
            chapters: chapters,
            totalDuration: totalDuration,
            isPlaybackActive: isPlaybackActive,
            isCastingThis: isCastingThis,
            displaySpeed: displaySpeed,
            player: player,
            cast: cast,
            itemId: itemId,
            currentIdx: currentIdx,
          ),
        );
      },
    ),
  );
}

/// Sheet content. Owns the read-along multi-select state: tapping "Select"
/// (or long-pressing a row) swaps the leading chapter numbers for checkboxes
/// so one or more chapters can be queued with a single transcribe call.
class _ChaptersSheetBody extends StatefulWidget {
  const _ChaptersSheetBody({
    required this.scrollController,
    required this.accent,
    required this.tt,
    required this.chapters,
    required this.totalDuration,
    required this.isPlaybackActive,
    required this.isCastingThis,
    required this.displaySpeed,
    required this.player,
    required this.cast,
    required this.itemId,
    required this.currentIdx,
  });

  final ScrollController scrollController;
  final Color accent;
  final TextTheme tt;
  final List<dynamic> chapters;
  final double totalDuration;
  final bool isPlaybackActive;
  final bool isCastingThis;
  final double displaySpeed;
  final AudioPlayerService player;
  final ChromecastService cast;
  final String? itemId;
  final int currentIdx;

  @override
  State<_ChaptersSheetBody> createState() => _ChaptersSheetBodyState();
}

class _ChaptersSheetBodyState extends State<_ChaptersSheetBody> {
  bool _selecting = false;
  final Set<int> _selected = {};
  bool _transcribing = false;

  void _toggleSelect(int i) {
    setState(() {
      if (_selected.contains(i)) {
        _selected.remove(i);
        if (_selected.isEmpty) _selecting = false;
      } else {
        _selected.add(i);
      }
    });
  }

  void _selectAll() {
    setState(() {
      _selected.addAll(List.generate(widget.chapters.length, (i) => i));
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
    setState(() => _transcribing = true);
    final indices = _selected.toList()..sort();
    final res = await client.transcribeChapters(itemId, indices);
    if (!mounted) return;
    setState(() {
      _transcribing = false;
      _selected.clear();
      _selecting = false;
    });
    showOverlayToast(
      context,
      res?.anyEnqueued == true
          ? l.readAlongQueued
          : l.readAlongAlreadyTranscribed,
      icon: res?.anyEnqueued == true
          ? Icons.graphic_eq_rounded
          : Icons.check_circle_outline_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final itemId = widget.itemId;
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).bottomSheetTheme.backgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: widget.accent.withValues(alpha: 0.2), width: 1)),
      ),
      child: Column(children: [
        Padding(padding: const EdgeInsets.symmetric(vertical: 12),
          child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.24), borderRadius: BorderRadius.circular(2)))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              const SizedBox(width: 48),
              Expanded(
                child: Text(
                  _selecting
                      ? l.readAlongSelectedCount(_selected.length)
                      : l.chaptersCount(widget.chapters.length),
                  textAlign: TextAlign.center,
                  style: widget.tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              if (itemId != null)
                TextButton(
                  onPressed: () => setState(() {
                    _selecting = !_selecting;
                    _selected.clear();
                  }),
                  child: Text(_selecting ? l.cancel : l.readAlongSelectChapters),
                )
              else
                const SizedBox(width: 48),
            ],
          ),
        ),
        if (itemId != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: ReadAlongSummaryRow(
              itemId: itemId,
              chapterCount: widget.chapters.length,
              onTranscribe: () =>
                  _runTranscribeFlow(context, itemId, null, l),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Expanded(child: ListView.builder(
          controller: widget.scrollController, itemCount: widget.chapters.length,
          itemBuilder: (_, i) => _row(context, l, i),
        )),
        if (_selecting && itemId != null)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  TextButton(
                    onPressed: _selectAll,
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
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.graphic_eq_rounded, size: 18),
                    label: Text(l.readAlongTranscribeCount(_selected.length)),
                  ),
                ],
              ),
            ),
          ),
      ]),
    );
  }

  Widget _row(BuildContext context, AppLocalizations l, int i) {
    final ch = widget.chapters[i] as Map<String, dynamic>;
    final chTitle = ch['title'] as String? ?? l.chapterNumber(i + 1);
    final start = (ch['start'] as num?)?.toDouble() ?? 0;
    final end = (ch['end'] as num?)?.toDouble() ?? 0;
    final pos = widget.isCastingThis
        ? widget.cast.castPosition.inMilliseconds / 1000.0
        : (widget.player.currentItemId != null ? widget.player.position.inMilliseconds / 1000.0 : 0.0);
    final isCurrent = widget.isPlaybackActive && pos >= start && pos < end;
    final isFinished = widget.isPlaybackActive && pos >= end;
    final pct = widget.totalDuration > 0 ? (end / widget.totalDuration * 100).round() : 0;
    final cs = Theme.of(context).colorScheme;
    final itemId = widget.itemId;
    return ListTile(
      dense: true, selected: isCurrent,
      selectedTileColor: widget.accent.withValues(alpha: 0.1),
      leading: SizedBox(width: 28, child: _selecting
        ? Checkbox(
            value: _selected.contains(i),
            activeColor: widget.accent,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: (_) => _toggleSelect(i),
          )
        : isFinished
        ? Icon(Icons.check_rounded, size: 16, color: cs.onSurfaceVariant.withValues(alpha: 0.4))
        : Text('${i + 1}', textAlign: TextAlign.center,
            style: widget.tt.labelMedium?.copyWith(fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w400, color: isCurrent ? widget.accent : cs.onSurfaceVariant))),
      title: Text(chTitle,
        style: widget.tt.bodyMedium?.copyWith(fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
          color: isCurrent ? cs.onSurface : isFinished ? cs.onSurface.withValues(alpha: 0.4) : cs.onSurface.withValues(alpha: 0.7))),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (itemId != null && !_selecting) ...[
          ReadAlongStatusBadge(itemId: itemId, chapterIndex: i),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: () => _runTranscribeFlow(context, itemId, i, l),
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
        Text('$pct%', style: widget.tt.labelSmall?.copyWith(
          color: isCurrent ? widget.accent.withValues(alpha: 0.7) : cs.onSurface.withValues(alpha: 0.24), fontSize: 10, fontWeight: FontWeight.w600)),
        const SizedBox(width: 8),
        Text(fmtDur((end - start) / widget.displaySpeed), style: widget.tt.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]),
      onTap: () {
        if (_selecting) {
          _toggleSelect(i);
          return;
        }
        _activateChapter(context, l, chTitle, start);
      },
      onLongPress: itemId == null ? null : () => _toggleSelect(i),
    );
  }

  Future<void> _activateChapter(
    BuildContext context,
    AppLocalizations l,
    String chTitle,
    double start,
  ) async {
    final itemId = widget.itemId;
    if (widget.isPlaybackActive) {
      // Active card - jump directly
      final seekDur = Duration(seconds: start.round());
      if (widget.isCastingThis) {
        widget.cast.seekTo(seekDur);
      } else {
        widget.player.seekTo(seekDur);
      }
      Navigator.pop(context);
    } else if (itemId != null) {
      // Inactive card - confirm then start playback
      final confirmed = await showDialog<bool>(context: context, builder: (dlg) => AlertDialog(
        title: Text(l.cardChaptersPlayFromChapterTitle),
        content: Text(l.cardChaptersPlayFromChapterContent(chTitle)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dlg, false), child: Text(l.cancel)),
          FilledButton(onPressed: () => Navigator.pop(dlg, true), child: Text(l.cardChaptersPlay)),
        ],
      ));
      if (confirmed != true || !context.mounted) return;
      Navigator.pop(context); // Close chapter sheet first
      if (LocalMediaService.isLocalId(itemId)) {
        final book = LocalMediaService().bookFor(itemId);
        if (book == null) return;
        await widget.player.playItem(
          api: null, itemId: itemId,
          title: book.title, author: book.author, coverUrl: book.coverPath,
          totalDuration: book.duration, chapters: book.chapters,
          startTime: start, forceStartTime: true, fromUi: true,
        );
        AppShell.goToAbsorbingGlobal();
        return;
      }
      final api = context.read<AuthProvider>().apiService;
      if (api == null) return;
      final lib = context.read<LibraryProvider>();
      final fullItem = await api.getLibraryItem(itemId);
      if (fullItem == null) return;
      final media = fullItem['media'] as Map<String, dynamic>? ?? {};
      final metadata = media['metadata'] as Map<String, dynamic>? ?? {};
      final title = metadata['title'] as String? ?? '';
      final author = metadata['authorName'] as String? ?? '';
      final coverUrl = lib.getCoverUrl(itemId);
      final dur = (media['duration'] is num) ? (media['duration'] as num).toDouble() : 0.0;
      final chs = (media['chapters'] as List<dynamic>?) ?? [];
      await widget.player.playItem(
        api: api, itemId: itemId,
        title: title, author: author, coverUrl: coverUrl,
        totalDuration: dur, chapters: chs,
        startTime: start, forceStartTime: true,
        libraryId: fullItem['libraryId'] as String?,
      );
      AppShell.goToAbsorbingGlobal();
    }
  }
}

/// Shared transcribe flow: config-first (open the server-URL sheet when no
/// server is set), then enqueue, then toast the outcome on the source sheet.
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
  showOverlayToast(
    context,
    res?.anyEnqueued == true
        ? l.readAlongQueued
        : l.readAlongAlreadyTranscribed,
    icon: res?.anyEnqueued == true
        ? Icons.graphic_eq_rounded
        : Icons.check_circle_outline_rounded,
  );
}

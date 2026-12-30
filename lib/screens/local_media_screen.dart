import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/audio_player_service.dart';
import '../services/chromecast_service.dart';
import '../services/local_media_grouping.dart';
import '../services/local_media_service.dart';
import '../widgets/overlay_toast.dart';
import '../widgets/book_detail_sheet.dart' show showBookDetailSheet;
import 'app_shell.dart';
import 'local_player_screen.dart';

/// Audiobooks stored on the phone. Works with or without a server login.
class LocalMediaScreen extends StatefulWidget {
  const LocalMediaScreen({super.key, this.inShell = false});

  /// True when opened from inside the app (signed in): tapping a book then
  /// plays it as a card on the Absorbing screen. Otherwise (login screen) it
  /// opens the standalone player.
  final bool inShell;

  @override
  State<LocalMediaScreen> createState() => _LocalMediaScreenState();
}

class _LocalMediaScreenState extends State<LocalMediaScreen> {
  final _service = LocalMediaService();

  @override
  void initState() {
    super.initState();
    _service.load();
  }

  Future<void> _add(Future<int?> Function() pick) async {
    final l = AppLocalizations.of(context)!;
    try {
      final count = await pick();
      if (!mounted || count == null) return;
      if (_service.skipped.isNotEmpty) {
        await _showSkipped();
      } else if (count == 0) {
        showOverlayToast(context, l.localMediaNoneFound,
            icon: Icons.info_outline_rounded);
      }
    } catch (_) {
      if (mounted) {
        showOverlayToast(context, l.localMediaImportFailed,
            icon: Icons.error_outline_rounded);
      }
    }
  }

  Future<void> _showSkipped() => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text("Couldn't play ${_service.skipped.length} file(s)"),
          content:
              SingleChildScrollView(child: Text(_service.skipped.join('\n'))),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(MaterialLocalizations.of(ctx).okButtonLabel)),
          ],
        ),
      );

  Future<void> _organise(String tree) async {
    final l = AppLocalizations.of(context)!;
    final current = _service.modeFor(tree);
    const options = {
      FolderMode.auto: (
        'Automatic',
        'M4B files and files over 3 hours are books, the rest go by folder'
      ),
      FolderMode.folderPerBook: (
        'Every folder is a book',
        'Each subfolder with audio is one book or volume'
      ),
      FolderMode.filePerBook: (
        'Every file is a book',
        'For volumes that are one file each'
      ),
      FolderMode.oneBook: (
        'The whole folder is one book',
        'All files become parts of one book'
      ),
    };
    final mode = await showModalBottomSheet<FolderMode>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const ListTile(
              title: Text('How is this folder organised?'),
              subtitle: Text(
                  'Books that get split or joined start from the beginning.'),
            ),
            for (final o in options.entries)
              ListTile(
                leading: Icon(o.key == current
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded),
                title: Text(o.value.$1),
                subtitle: Text(o.value.$2),
                onTap: () => Navigator.pop(ctx, o.key),
              ),
          ]),
        ),
      ),
    );
    if (mode == null || mode == current) return;
    try {
      await _service.setFolderMode(tree, mode);
      if (mounted && _service.skipped.isNotEmpty) await _showSkipped();
    } catch (_) {
      if (mounted) {
        showOverlayToast(context, l.localMediaImportFailed,
            icon: Icons.error_outline_rounded);
      }
    }
  }

  Future<void> _open(LocalBook book) async {
    final l = AppLocalizations.of(context)!;
    if (widget.inShell) {
      // Same book sheet a server book opens.
      showBookDetailSheet(context, book.id);
      return;
    }
    if (ChromecastService().isCasting) {
      showOverlayToast(context, l.localMediaCasting,
          icon: Icons.cast_rounded);
      return;
    }
    final player = AudioPlayerService();
    if (player.currentItemId != book.id) {
      final error = await player.playItem(
        api: null,
        itemId: book.id,
        title: book.title,
        author: book.author,
        coverUrl: book.coverPath,
        totalDuration: book.duration,
        chapters: book.chapters,
        fromUi: true,
      );
      if (!mounted) return;
      if (error != null) {
        showOverlayToast(context, error, icon: Icons.error_outline_rounded);
        return;
      }
    }
    if (!mounted) return;
    if (widget.inShell) {
      await _service.addToAbsorbing(book.id);
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      AppShell.goToAbsorbingGlobal();
      return;
    }
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => LocalPlayerScreen(book: book)));
  }

  Future<void> _remove(LocalBook book) async {
    final l = AppLocalizations.of(context)!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.localMediaRemove),
        content: Text(l.localMediaRemoveContent),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l.delete)),
        ],
      ),
    );
    if (ok == true) await _service.remove(book.id);
  }

  String _length(double seconds) {
    final d = Duration(seconds: seconds.round());
    final m = d.inMinutes.remainder(60);
    return d.inHours > 0 ? '${d.inHours}h ${m}m' : '${d.inMinutes}m';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.localMediaTitle),
        actions: [
          ListenableBuilder(
            listenable: _service,
            builder: (context, _) => IconButton(
              tooltip: 'Fetch missing details online',
              icon: _service.fetching
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.cloud_download_outlined),
              onPressed:
                  _service.fetching ? null : () => _service.fetchMissingMetadata(),
            ),
          ),
          IconButton(
            tooltip: l.localMediaRescan,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () async {
              try {
                await _service.rescan();
              } catch (_) {
                if (mounted) {
                  showOverlayToast(context, l.localMediaImportFailed,
                      icon: Icons.error_outline_rounded);
                }
              }
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _service,
        builder: (context, _) {
          final books = _service.books;
          return Column(
            children: [
              if (_service.busy) const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed:
                          _service.busy ? null : () => _add(_service.addFolder),
                      icon: const Icon(Icons.create_new_folder_rounded),
                      label: Text(l.localMediaAddFolder),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed:
                          _service.busy ? null : () => _add(_service.addFiles),
                      icon: const Icon(Icons.audio_file_rounded),
                      label: Text(l.localMediaAddFiles),
                    ),
                  ),
                ]),
              ),
              Expanded(
                child: books.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                              '${l.localMediaEmpty}\n\n'
                              'Tip: pick the folder that holds your books, '
                              'with one subfolder per book or volume. Android '
                              "won't let you pick Download itself, so choose "
                              'a folder inside it.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: cs.onSurfaceVariant)),
                        ),
                      )
                    : ListView.builder(
                        itemCount: books.length,
                        itemBuilder: (context, i) {
                          final b = books[i];
                          final cover = b.coverPath;
                          return ListTile(
                            leading: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: SizedBox(
                                width: 48,
                                height: 48,
                                child: cover != null && File(cover).existsSync()
                                    ? Image.file(File(cover), fit: BoxFit.cover)
                                    : ColoredBox(
                                        color: cs.surfaceContainerHighest,
                                        child: const Icon(
                                            Icons.headphones_rounded)),
                              ),
                            ),
                            title: Text(b.title,
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text([
                              if (b.author.isNotEmpty) b.author,
                              _length(b.duration),
                            ].join(' · ')),
                            onTap: () => _open(b),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (b.source != null)
                                  IconButton(
                                    tooltip: 'How is this folder organised?',
                                    icon: const Icon(Icons.folder_copy_outlined),
                                    onPressed: _service.busy
                                        ? null
                                        : () => _organise(b.source!),
                                  ),
                                IconButton(
                                  tooltip: l.localMediaRemove,
                                  icon:
                                      const Icon(Icons.delete_outline_rounded),
                                  onPressed: () => _remove(b),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

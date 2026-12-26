import 'package:flutter/material.dart';

import '../services/local_media_service.dart';
import '../services/local_server_link_service.dart';

/// Keep a phone book's position on the Audiobookshelf server: link it to the
/// server's copy, or to a silent stand-in, and later upload the real audio.
Future<void> showLocalServerSyncSheet(BuildContext context, String bookId) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => _LocalServerSyncSheet(bookId: bookId),
  );
}

typedef _Folder = ({String libraryId, String folderId, String label});
typedef _Match = ({String id, String title, String detail, bool placeholder});

class _LocalServerSyncSheet extends StatefulWidget {
  const _LocalServerSyncSheet({required this.bookId});
  final String bookId;

  @override
  State<_LocalServerSyncSheet> createState() => _LocalServerSyncSheetState();
}

class _LocalServerSyncSheetState extends State<_LocalServerSyncSheet> {
  final _links = LocalServerLinkService();
  final _query = TextEditingController();
  List<_Folder> _folders = [];
  _Folder? _folder;
  List<_Match>? _matches;
  String? _busy;
  double? _fraction;
  String? _message;
  bool _choosing = false;

  LocalBook? get _book => LocalMediaService().bookFor(widget.bookId);

  @override
  void initState() {
    super.initState();
    _query.text = _book?.title ?? '';
    _load();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    await _links.load();
    final libraries = await _links.api?.getLibraries() ?? const [];
    final folders = <_Folder>[];
    for (final library in libraries) {
      if (library is! Map || library['mediaType'] != 'book') continue;
      for (final folder in (library['folders'] as List?) ?? const []) {
        final path = (folder['fullPath'] ?? folder['path'] ?? '') as String;
        folders.add((
          libraryId: library['id'] as String,
          folderId: folder['id'] as String,
          label: '${library['name']}  $path',
        ));
      }
    }
    if (!mounted) return;
    setState(() {
      _folders = folders;
      _folder = folders.isEmpty ? null : folders.first;
    });
    await _search();
  }

  Future<void> _search() async {
    final api = _links.api;
    final query = _query.text.trim();
    if (api == null || query.isEmpty) return;
    final matches = <_Match>[];
    for (final libraryId in {for (final f in _folders) f.libraryId}) {
      final found = await api.searchLibrary(libraryId, query);
      for (final hit in (found?['book'] as List?) ?? const []) {
        final item = hit['libraryItem'] as Map;
        final media = item['media'] as Map? ?? const {};
        final meta = media['metadata'] as Map? ?? const {};
        final placeholder = ((media['tags'] as List?) ?? const [])
            .contains(LocalServerLinkService.placeholderTag);
        final seconds = (media['duration'] as num?)?.toDouble() ?? 0;
        matches.add((
          id: item['id'] as String,
          title: (meta['title'] as String?) ?? '',
          detail: [
            if ((meta['authorName'] as String?)?.isNotEmpty == true)
              meta['authorName'] as String,
            _length(seconds),
            if (placeholder) 'placeholder',
          ].join(' · '),
          placeholder: placeholder,
        ));
      }
    }
    if (mounted) setState(() => _matches = matches);
  }

  static String _length(double seconds) =>
      '${seconds ~/ 3600}h ${(seconds % 3600) ~/ 60}m';

  Future<void> _run(String step, Future<String?> Function() work) async {
    setState(() {
      _busy = step;
      _fraction = null;
      _message = null;
    });
    String? message;
    try {
      message = await work();
    } catch (e) {
      message = '$e';
    }
    if (!mounted) return;
    setState(() {
      _busy = null;
      _message = message;
    });
  }

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
          ],
        ),
      ) ??
      false;

  Future<void> _linkTo(_Match match) async {
    final old = _links.linkFor(widget.bookId);
    var deleteOld = false;
    if (old != null && old.placeholder && old.itemId != match.id) {
      deleteOld = await _confirm('Delete the placeholder?',
          'Your position moves to "${match.title}".', 'Delete it');
    }
    if (!mounted) return;
    await _run('Linking', () async {
      final ok = await _links.link(widget.bookId,
          itemId: match.id,
          title: match.title,
          placeholder: match.placeholder);
      if (!ok) return 'Linked, but it could not sync yet. It will retry.';
      if (deleteOld && !await _links.deletePlaceholder(old!.itemId)) {
        return 'Linked. The old placeholder could not be deleted.';
      }
      return 'Linked and synced.';
    });
    if (mounted) setState(() => _choosing = false);
  }

  Future<void> _createPlaceholder() async {
    final folder = _folder;
    if (folder == null) return;
    await _run('Creating the placeholder', () async {
      await _links.createPlaceholder(
        widget.bookId,
        libraryId: folder.libraryId,
        folderId: folder.folderId,
        onProgress: (f) {
          if (mounted) setState(() => _fraction = f < 1 ? f : null);
        },
      );
      return 'Placeholder created. Your position now syncs.';
    });
  }

  Future<void> _uploadReal() async {
    final folder = _folder;
    if (folder == null) return;
    final ok = await _confirm(
        'Upload the real audio?',
        'The whole book is uploaded, so use Wi-Fi and keep this screen open. '
            'Your position and bookmarks move to it, then the placeholder is '
            'deleted.',
        'Upload');
    if (!ok || !mounted) return;
    await _run('Preparing', () async {
      await _links.uploadRealAudio(
        widget.bookId,
        libraryId: folder.libraryId,
        folderId: folder.folderId,
        onStep: (step, fraction) {
          if (mounted) {
            setState(() {
              _busy = step;
              _fraction = fraction;
            });
          }
        },
      );
      return 'Uploaded. The server now has the real book.';
    });
  }

  Widget _folderPicker() => _folders.length < 2
      ? const SizedBox.shrink()
      : DropdownButton<_Folder>(
          isExpanded: true,
          value: _folder,
          items: [
            for (final f in _folders)
              DropdownMenuItem(
                  value: f,
                  child: Text(f.label, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (f) => setState(() => _folder = f),
        );

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final book = _book;
    final link = _links.linkFor(widget.bookId);
    final children = <Widget>[
      Text('Server sync', style: tt.titleLarge),
      const SizedBox(height: 12),
    ];

    if (_busy != null) {
      children.addAll([
        Text(_busy!),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: _fraction),
        const SizedBox(height: 16),
      ]);
    } else if (book != null && link != null && !_choosing) {
      final synced = link.syncedAt == null
          ? 'Not synced yet'
          : 'Last synced ${TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(link.syncedAt!)).format(context)}';
      children.addAll([
        Text(link.placeholder
            ? 'Linked to a silent placeholder of "${link.title}".'
            : 'Linked to "${link.title}" on the server.'),
        Text(synced, style: tt.bodySmall),
        const SizedBox(height: 12),
        FilledButton.icon(
          icon: const Icon(Icons.sync_rounded),
          label: const Text('Sync now'),
          onPressed: () => _run(
              'Syncing',
              () async => await _links.sync(widget.bookId)
                  ? 'Synced.'
                  : 'Could not sync. Check the connection, or that the '
                      'server still has this book.'),
        ),
        if (link.placeholder) ...[
          _folderPicker(),
          OutlinedButton.icon(
            icon: const Icon(Icons.upload_rounded),
            label: const Text('Upload the real audio'),
            onPressed: _folder == null ? null : _uploadReal,
          ),
        ],
        TextButton(
          onPressed: () => setState(() => _choosing = true),
          child: const Text('Link to a different server book'),
        ),
        TextButton(
          onPressed: () async {
            await _links.unlink(widget.bookId);
            if (mounted) setState(() {});
          },
          child: const Text('Stop syncing'),
        ),
      ]);
    } else if (book != null) {
      final matches = _matches;
      final megabytes =
          (LocalServerLinkService.placeholderBytes(book.duration) / 1000000)
              .ceil();
      children.addAll([
        Text('If the server already has this book (${_length(book.duration)}), '
            'tap it. The newer position wins.'),
        TextField(
          controller: _query,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(labelText: 'Search the server'),
          onSubmitted: (_) => _search(),
        ),
        if (matches == null)
          const Padding(
            padding: EdgeInsets.all(12),
            child: LinearProgressIndicator(),
          )
        else if (matches.isEmpty)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('No matching book on the server.'),
          )
        else
          for (final m in matches)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(m.title),
              subtitle: Text(m.detail),
              trailing: const Icon(Icons.link_rounded),
              onTap: () => _linkTo(m),
            ),
        const Divider(),
        Text('Not on the server? A silent placeholder (about $megabytes MB) '
            'holds your position there. It needs upload permission.'),
        _folderPicker(),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          icon: const Icon(Icons.add_link_rounded),
          label: const Text('Create placeholder'),
          onPressed: _folder == null ? null : _createPlaceholder,
        ),
      ]);
    }
    if (_message != null) {
      children.addAll([const SizedBox(height: 12), Text(_message!)]);
    }

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

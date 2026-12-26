import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/auth_provider.dart';
import 'api_service.dart';
import 'audio_player_service.dart';
import 'bookmark_service.dart';
import 'local_media_service.dart';
import 'progress_sync_service.dart';
import 'user_account_service.dart';

/// A server book that stands for a book on the phone.
class ServerLink {
  ServerLink({
    required this.itemId,
    required this.title,
    required this.placeholder,
    this.syncedTime,
    this.syncedFinished = false,
    this.serverUpdate,
    this.syncedAt,
  });

  final String itemId;
  final String title;

  /// True when the server item holds silence, not the real audio.
  final bool placeholder;

  /// What both sides agreed on at the last sync; used to tell which changed.
  double? syncedTime;
  bool syncedFinished;
  int? serverUpdate;
  int? syncedAt;

  Map<String, dynamic> toJson() => {
        'itemId': itemId,
        'title': title,
        'placeholder': placeholder,
        'syncedTime': syncedTime,
        'syncedFinished': syncedFinished,
        'serverUpdate': serverUpdate,
        'syncedAt': syncedAt,
      };

  factory ServerLink.fromJson(Map<String, dynamic> j) => ServerLink(
        itemId: j['itemId'] as String,
        title: (j['title'] as String?) ?? '',
        placeholder: j['placeholder'] == true,
        syncedTime: (j['syncedTime'] as num?)?.toDouble(),
        syncedFinished: j['syncedFinished'] == true,
        serverUpdate: (j['serverUpdate'] as num?)?.toInt(),
        syncedAt: (j['syncedAt'] as num?)?.toInt(),
      );
}

/// Keeps the position of books on the phone in step with an Audiobookshelf
/// server. A server only stores progress for books it has, so each synced
/// book is tied to a server item: the same book if the server already has it,
/// otherwise a silent placeholder of the same length. The audio itself is only
/// uploaded when the user asks for it.
class LocalServerLinkService extends ChangeNotifier
    with WidgetsBindingObserver {
  LocalServerLinkService._();
  static final LocalServerLinkService _instance = LocalServerLinkService._();
  factory LocalServerLinkService() => _instance;

  static const _pref = 'local_server_links';
  static const placeholderTag = 'absorb-placeholder';
  static const _channel = MethodChannel('com.absorb.local_media');
  static const _pushEvery = Duration(seconds: 30);

  final Map<String, ServerLink> _links = {};
  final Map<String, Timer> _timers = {};
  final Map<String, DateTime> _lastPush = {};
  final Map<String, Future<bool>> _running = {};
  AuthProvider? _auth;
  String? _syncedScope;
  Future<void>? _loading;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_pref);
    if (raw == null) return;
    try {
      (jsonDecode(raw) as Map<String, dynamic>).forEach((key, value) {
        _links[key] = ServerLink.fromJson(value as Map<String, dynamic>);
      });
    } catch (e) {
      debugPrint('[LocalLink] could not read links: $e');
    }
    notifyListeners();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pref,
        jsonEncode({for (final e in _links.entries) e.key: e.value.toJson()}));
    notifyListeners();
  }

  /// Called once at startup.
  void attach(AuthProvider auth) {
    _auth = auth;
    LocalMediaService.onPositionChanged = _onPositionChanged;
    LocalMediaService.onBookRemoved = _forget;
    auth.addListener(_onAuthChanged);
    WidgetsBinding.instance.addObserver(this);
    _onAuthChanged();
  }

  String get _scope => UserAccountService().activeScopeKey;
  String _key(String localId) => '$_scope|$localId';

  /// The server to talk to, or null when signed out or not Audiobookshelf.
  ApiService? get api {
    final auth = _auth;
    if (auth == null || !auth.isAuthenticated || auth.isBookOrbit) return null;
    return auth.apiService;
  }

  ServerLink? linkFor(String localId) => _links[_key(localId)];

  /// The phone book a server placeholder stands for, if this phone has it.
  String? localIdForPlaceholder(String itemId) {
    final prefix = '$_scope|';
    for (final e in _links.entries) {
      if (e.key.startsWith(prefix) &&
          e.value.placeholder &&
          e.value.itemId == itemId) {
        final localId = e.key.substring(prefix.length);
        if (LocalMediaService().bookFor(localId) != null) return localId;
      }
    }
    return null;
  }

  /// Whether a server list entry is a placeholder for a book on this phone,
  /// and so would show the same book twice.
  bool hides(Object? item) =>
      item is Map &&
      item['id'] is String &&
      localIdForPlaceholder(item['id'] as String) != null;

  void _onAuthChanged() {
    if (api == null || _syncedScope == _scope) return;
    _syncedScope = _scope;
    unawaited(syncAll());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.paused) {
      unawaited(syncAll());
    }
  }

  Future<void> syncAll() async {
    await load();
    await LocalMediaService().load();
    if (api == null) return;
    for (final book in LocalMediaService().books) {
      if (linkFor(book.id) != null) await sync(book.id);
    }
  }

  void _onPositionChanged(String localId) {
    if (linkFor(localId) == null || api == null) return;
    final last = _lastPush[localId];
    if (last == null || DateTime.now().difference(last) >= _pushEvery) {
      _lastPush[localId] = DateTime.now();
      unawaited(sync(localId));
    }
    // Catches the final position after a pause.
    _timers[localId]?.cancel();
    _timers[localId] = Timer(_pushEvery, () {
      _lastPush[localId] = DateTime.now();
      unawaited(sync(localId));
    });
  }

  /// Brings the phone and the server to the same position. False if the
  /// server could not be reached or no longer has the item.
  /// A server position arriving after [pullUntil] is not applied: playback
  /// has moved on without it.
  Future<bool> sync(String localId, {DateTime? pullUntil}) {
    final previous = _running[localId] ?? Future.value(true);
    final next = previous
        .then((_) => _sync(localId, pullUntil))
        .catchError((Object e) {
      debugPrint('[LocalLink] sync $localId failed: $e');
      return false;
    });
    _running[localId] = next;
    return next;
  }

  Future<bool> _sync(String localId, DateTime? pullUntil) async {
    await load();
    await LocalMediaService().load();
    final client = api;
    final link = linkFor(localId);
    final book = LocalMediaService().bookFor(localId);
    if (client == null || link == null || book == null) return false;

    final answer = await client.fetchProgress(link.itemId);
    if (answer.status != 200 && answer.status != 404) return false;
    final server = answer.data;
    // Read after the request, so nothing saved during it is missed.
    final progress = ProgressSyncService();
    final local = await progress.getLocal(localId);
    final localTime = (local?['currentTime'] as num?)?.toDouble() ?? 0;
    // By position: the stored flag stays set when a finished book is replayed.
    final localFinished =
        book.duration > 0 && localTime >= book.duration - 5;
    final localStamp = await progress.getSavedTimestamp(localId);

    final serverStamp = (server?['lastUpdate'] as num?)?.toInt();
    final serverTime = (server?['currentTime'] as num?)?.toDouble() ?? 0;
    final serverFinished = server?['isFinished'] == true;

    final bool localChanged;
    final bool serverChanged;
    if (link.syncedTime == null) {
      localChanged = localTime > 0;
      serverChanged = server != null && (serverTime > 0 || serverFinished);
    } else {
      localChanged = (localTime - link.syncedTime!).abs() > 1 ||
          localFinished != link.syncedFinished;
      serverChanged = server != null && serverStamp != link.serverUpdate;
    }

    final player = AudioPlayerService();
    final playingThis = player.currentItemId == localId && player.isPlaying;
    final pull = serverChanged &&
        !playingThis &&
        (pullUntil == null || DateTime.now().isBefore(pullUntil)) &&
        (!localChanged || (serverStamp ?? 0) > localStamp);

    if (pull) {
      // The server's copy may run longer than ours.
      final time = serverFinished
          ? book.duration
          : serverTime.clamp(0.0, book.duration).toDouble();
      await LocalMediaService().setPosition(localId, time, fromServer: true);
      if (time > 0) await LocalMediaService().addToAbsorbing(localId);
      if (player.currentItemId == localId) {
        await player.seekTo(Duration(milliseconds: (time * 1000).round()));
      }
      _mark(link, time, book.duration > 0 && time >= book.duration - 5,
          serverStamp);
    } else if (localChanged) {
      final wasFinished = serverFinished || link.syncedFinished;
      if (wasFinished && !localFinished) {
        // Un-finishing clears the server's position, so it goes first.
        if (!await client.patchProgress(link.itemId, {'isFinished': false})) {
          return false;
        }
        // Remember that the cleared position is our own doing, in case the
        // next request fails.
        final cleared = await client.fetchProgress(link.itemId);
        link.serverUpdate = (cleared.data?['lastUpdate'] as num?)?.toInt();
        link.syncedFinished = false;
        link.syncedTime ??= 0;
        await _save();
      }
      final time = localFinished ? book.duration : localTime;
      final sent = await client.patchProgress(link.itemId, {
        'currentTime': time,
        'duration': book.duration,
        'progress':
            book.duration > 0 ? (time / book.duration).clamp(0.0, 1.0) : 0,
        if (localFinished) 'isFinished': true,
      });
      if (!sent) return false;
      final after = await client.fetchProgress(link.itemId);
      if (after.data == null) return false;
      _mark(link, localTime, localFinished,
          (after.data!['lastUpdate'] as num?)?.toInt());
    } else if (!serverChanged) {
      _mark(link, localTime, localFinished, serverStamp);
    }
    // Otherwise the server moved while this book is playing: leave it unseen.
    await _save();
    return true;
  }

  void _mark(ServerLink link, double time, bool finished, int? serverUpdate) {
    link.syncedTime = time;
    link.syncedFinished = finished;
    link.serverUpdate = serverUpdate;
    link.syncedAt = DateTime.now().millisecondsSinceEpoch;
  }

  // -- Linking --------------------------------------------------------------

  /// Ties a phone book to a server item and syncs them.
  Future<bool> link(
    String localId, {
    required String itemId,
    required String title,
    required bool placeholder,
  }) async {
    await load();
    _links[_key(localId)] =
        ServerLink(itemId: itemId, title: title, placeholder: placeholder);
    await _save();
    await LocalMediaService().addToAbsorbing(localId);
    final ok = await sync(localId);
    await _copyBookmarks(localId, itemId);
    return ok;
  }

  Future<void> unlink(String localId) async {
    _timers.remove(localId)?.cancel();
    if (_links.remove(_key(localId)) != null) await _save();
  }

  void _forget(String localId) {
    _timers.remove(localId)?.cancel();
    final before = _links.length;
    _links.removeWhere((key, _) => key.endsWith('|$localId'));
    if (_links.length != before) unawaited(_save());
  }

  /// Deletes a placeholder from the server. Refuses anything not tagged as
  /// one, so a real book can never be removed by this.
  Future<bool> deletePlaceholder(String itemId) async {
    final client = api;
    if (client == null) return false;
    final item = await client.getLibraryItem(itemId);
    final tags = (item?['media'] as Map?)?['tags'];
    if (tags is! List || !tags.contains(placeholderTag)) return false;
    final status = await client.deleteLibraryItem(itemId, hard: true);
    return status == 200;
  }

  Future<void> _copyBookmarks(String localId, String itemId) async {
    final client = api;
    if (client == null) return;
    final marks = await BookmarkService().getBookmarks(localId);
    for (final mark in marks) {
      await client.createBookmark(itemId,
          time: mark.positionSeconds, title: mark.serverTitle);
    }
  }

  // -- Placeholder and upload -----------------------------------------------

  /// One silent MPEG frame: 8 kbit/s, 8 kHz mono, 72 ms.
  static final Uint8List _silentFrame = Uint8List(72)
    ..setAll(0, const [0xFF, 0xE3, 0x18, 0xC4]);
  static const _frameSeconds = 0.072;

  /// Size of the placeholder for a book this long.
  static int placeholderBytes(double seconds) =>
      (seconds / _frameSeconds).round() * _silentFrame.length;

  Future<File> _writeSilence(Directory dir, double seconds) async {
    const perChunk = 2000;
    final chunk = Uint8List(perChunk * _silentFrame.length);
    for (var i = 0; i < perChunk; i++) {
      chunk.setAll(i * _silentFrame.length, _silentFrame);
    }
    final file = File('${dir.path}/placeholder.mp3');
    final sink = file.openWrite();
    var left = (seconds / _frameSeconds).round();
    while (left > 0) {
      final n = min(left, perChunk);
      sink.add(Uint8List.sublistView(chunk, 0, n * _silentFrame.length));
      await sink.flush();
      left -= n;
    }
    await sink.close();
    return file;
  }

  Future<Directory> _workDir() async {
    final temp = await getTemporaryDirectory();
    final dir = Directory('${temp.path}/local_upload');
    if (await dir.exists()) await dir.delete(recursive: true);
    return dir.create(recursive: true);
  }

  static String _safeName(String value) => value
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ')
      .replaceAll(' - ', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Uploads [files] as a new book and returns the server's id for it.
  Future<String> _upload(
    LocalBook book,
    List<MediaUploadFile> files, {
    required String libraryId,
    required String folderId,
    void Function(double fraction)? onProgress,
  }) async {
    final client = api;
    if (client == null) throw 'Not signed in to a server';
    // The upload answers with no id, so the folder name carries a tag to
    // search for.
    final token = 'absorb${Random().nextInt(1 << 32).toRadixString(16)}';
    var name = _safeName(book.title);
    if (name.length > 80) name = name.substring(0, 80).trim();
    final result = await client.uploadMedia(
      MediaUploadRequest(
        libraryId: libraryId,
        folderId: folderId,
        mediaType: 'book',
        title: '$name $token',
        author: _safeName(book.author),
        files: files,
      ),
      onProgress: (sent, total) {
        if (total > 0) onProgress?.call(sent / total);
      },
    );
    if (!result.success) throw 'Upload failed: ${result.error}';
    await client.scanLibrary(libraryId);
    for (var i = 0; i < 90; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      // By folder name: the audio's own tags can replace the title.
      final id = await client.newestItemInFolder(libraryId, token);
      if (id != null) return id;
    }
    throw 'Uploaded, but the server has not listed it yet. '
        'Link it from the search once it appears.';
  }

  /// Gives a just-uploaded item its details, removing it again if that fails
  /// so no unmarked silent book is left behind.
  Future<void> _describeNew(LocalBook book, String itemId,
      {required bool placeholder}) async {
    try {
      await _describe(book, itemId, placeholder: placeholder);
    } catch (_) {
      await api?.deleteLibraryItem(itemId, hard: true);
      rethrow;
    }
  }

  /// Gives the new server item the phone book's details.
  Future<void> _describe(LocalBook book, String itemId,
      {required bool placeholder}) async {
    final client = api!;
    final ok = await client.updateItemMedia(
      itemId,
      {
        'title': book.title,
        'authors': [
          if (book.author.isNotEmpty) {'name': book.author}
        ],
        'narrators': [if (book.narrator.isNotEmpty) book.narrator],
        'description': book.description,
        if (book.series.isNotEmpty)
          'series': [
            {'name': book.series, 'sequence': book.seriesSequence}
          ],
      },
      tags: [if (placeholder) placeholderTag],
    );
    if (!ok) throw 'The server did not accept the book details';
    if (book.chapters.isNotEmpty) {
      await client.updateChapters(itemId, [
        for (var i = 0; i < book.chapters.length; i++)
          {
            'id': i,
            'start': book.chapters[i]['start'],
            'end': book.chapters[i]['end'],
            'title': book.chapters[i]['title'] ?? 'Chapter ${i + 1}',
          }
      ]);
    }
    final cover = book.coverPath;
    if (cover != null && await File(cover).exists()) {
      await client.uploadItemCover(itemId, cover);
    }
  }

  /// Puts a silent stand-in for the book on the server and links it.
  Future<void> createPlaceholder(
    String localId, {
    required String libraryId,
    required String folderId,
    void Function(double fraction)? onProgress,
  }) async {
    final book = LocalMediaService().bookFor(localId);
    if (book == null || book.duration <= 0) throw 'This book has no length';
    final dir = await _workDir();
    try {
      final file = await _writeSilence(dir, book.duration);
      final itemId = await _upload(
        book,
        [
          MediaUploadFile(
              name: 'placeholder.mp3',
              size: await file.length(),
              path: file.path)
        ],
        libraryId: libraryId,
        folderId: folderId,
        onProgress: onProgress,
      );
      await _describeNew(book, itemId, placeholder: true);
      await link(localId,
          itemId: itemId, title: book.title, placeholder: true);
    } finally {
      await dir.delete(recursive: true);
    }
  }

  /// Replaces the placeholder with the real audio. The placeholder is only
  /// deleted after the new item has the book and its position.
  Future<void> uploadRealAudio(
    String localId, {
    required String libraryId,
    required String folderId,
    void Function(String step, double? fraction)? onStep,
  }) async {
    final book = LocalMediaService().bookFor(localId);
    final old = linkFor(localId);
    final client = api;
    if (book == null || client == null) throw 'Not signed in to a server';
    if (old != null && !await sync(localId)) {
      throw 'Could not sync the current position, so nothing was uploaded.';
    }
    final dir = await _workDir();
    try {
      final files = <MediaUploadFile>[];
      for (var i = 0; i < book.tracks.length; i++) {
        onStep?.call('Preparing file ${i + 1} of ${book.tracks.length}', null);
        final part = '${dir.path}/$i';
        final original = await _channel.invokeMethod<String>(
            'copyToCache', {'uri': book.tracks[i].uri, 'outPath': part});
        files.add(MediaUploadFile(
          // The number keeps the server's track order the same as ours.
          name: '${(i + 1).toString().padLeft(3, '0')} '
              '${_safeName(original ?? 'track.mp3')}',
          size: await File(part).length(),
          path: part,
        ));
      }
      onStep?.call('Uploading', 0);
      final itemId = await _upload(
        book,
        files,
        libraryId: libraryId,
        folderId: folderId,
        onProgress: (f) => onStep?.call('Uploading', f),
      );
      onStep?.call('Copying details and position', null);
      await _describeNew(book, itemId, placeholder: false);
      final item = await client.getLibraryItem(itemId);
      final duration =
          ((item?['media'] as Map?)?['duration'] as num?)?.toDouble() ?? 0;
      final complete =
          (duration - book.duration).abs() <= max(10, book.duration * 0.01);
      final synced = await link(localId,
          itemId: itemId, title: book.title, placeholder: false);
      if (!complete) {
        throw 'Uploaded and linked, but the server reads a different length. '
            'The old placeholder was kept so you can check.';
      }
      if (!synced) {
        throw 'Uploaded, but the position did not sync yet. '
            'The old placeholder was kept.';
      }
      if (old != null && old.placeholder) {
        onStep?.call('Removing the placeholder', null);
        await deletePlaceholder(old.itemId);
      }
    } finally {
      await dir.delete(recursive: true);
    }
  }
}

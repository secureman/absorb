import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:http/http.dart' as http;
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_media_grouping.dart';
import 'local_metadata_service.dart';
import 'readalong_api_client.dart';
import 'progress_sync_service.dart';
import 'mp4_chapters.dart';

class LocalTrack {
  const LocalTrack({required this.uri, required this.duration});
  final String uri;
  final double duration;

  Map<String, dynamic> toJson() => {'uri': uri, 'duration': duration};
  factory LocalTrack.fromJson(Map<String, dynamic> j) => LocalTrack(
      uri: j['uri'] as String, duration: (j['duration'] as num).toDouble());
}

class LocalBook {
  const LocalBook({
    required this.id,
    required this.title,
    required this.author,
    required this.tracks,
    required this.chapters,
    required this.source,
    this.coverPath,
    this.narrator = '',
    this.series = '',
    this.seriesSequence = '',
    this.description = '',
    this.metaSource = 'file',
    this.folderUri,
    this.transcriptFolder = 'transcripts',
  });

  final String id;
  final String title;
  final String author;
  final List<LocalTrack> tracks;
  final List<Map<String, dynamic>> chapters;

  /// The folder (tree URI) this came from, or null for hand-picked files.
  final String? source;
  final String? coverPath;
  final String narrator;
  final String series;
  final String seriesSequence;
  final String description;

  /// Where the details came from: 'file' (tags / folder name), 'online'
  /// (a lookup), or 'manual' (typed by the user). Anything but 'file' is
  /// kept when a folder is rescanned.
  final String metaSource;

  /// The folder holding the audio; null for hand-picked files, which give no
  /// access to their folder. Transcripts are saved in [transcriptFolder] there.
  final String? folderUri;
  final String transcriptFolder;

  LocalBook copyWith({
    String? title,
    String? author,
    String? narrator,
    String? series,
    String? seriesSequence,
    String? description,
    String? coverPath,
    String? metaSource,
  }) =>
      LocalBook(
        id: id,
        title: title ?? this.title,
        author: author ?? this.author,
        tracks: tracks,
        chapters: chapters,
        source: source,
        coverPath: coverPath ?? this.coverPath,
        narrator: narrator ?? this.narrator,
        series: series ?? this.series,
        seriesSequence: seriesSequence ?? this.seriesSequence,
        description: description ?? this.description,
        metaSource: metaSource ?? this.metaSource,
        folderUri: folderUri,
        transcriptFolder: transcriptFolder,
      );

  double get duration => tracks.fold(0, (sum, t) => sum + t.duration);

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'author': author,
        'tracks': [for (final t in tracks) t.toJson()],
        'chapters': chapters,
        'source': source,
        'coverPath': coverPath,
        'narrator': narrator,
        'series': series,
        'seriesSequence': seriesSequence,
        'description': description,
        'metaSource': metaSource,
        'folderUri': folderUri,
        'transcriptFolder': transcriptFolder,
      };

  factory LocalBook.fromJson(Map<String, dynamic> j) => LocalBook(
        id: j['id'] as String,
        title: j['title'] as String,
        author: j['author'] as String,
        tracks: [
          for (final t in j['tracks'] as List)
            LocalTrack.fromJson(t as Map<String, dynamic>)
        ],
        chapters: [
          for (final c in j['chapters'] as List) c as Map<String, dynamic>
        ],
        source: j['source'] as String?,
        coverPath: j['coverPath'] as String?,
        narrator: (j['narrator'] as String?) ?? '',
        series: (j['series'] as String?) ?? '',
        seriesSequence: (j['seriesSequence'] as String?) ?? '',
        description: (j['description'] as String?) ?? '',
        metaSource: (j['metaSource'] as String?) ?? 'file',
        folderUri: j['folderUri'] as String?,
        transcriptFolder: (j['transcriptFolder'] as String?) ?? 'transcripts',
      );
}

/// Audiobooks stored on the phone, added by the user. Entirely independent of
/// any Audiobookshelf server: nothing here is ever sent to one.
///
/// Android only. Files are read in place through the Storage Access Framework,
/// so nothing is copied and no storage permission is needed.
class LocalMediaService extends ChangeNotifier {
  LocalMediaService._();
  static final LocalMediaService _instance = LocalMediaService._();
  factory LocalMediaService() => _instance;

  static const _channel = MethodChannel('com.absorb.local_media');
  static const _booksPref = 'local_media_books';
  static const idPrefix = 'local_';

  /// Set by the server link: a book's position changed on this phone.
  static void Function(String id)? onPositionChanged;
  static void Function(String id)? onBookRemoved;

  static bool get isSupported => !kIsWeb && Platform.isAndroid;

  /// Local ids stay under 36 characters: longer keys are read as podcast
  /// "showId-episodeId" pairs elsewhere in the app.
  static bool isLocalId(String? id) => id != null && id.startsWith(idPrefix);

  static const _absorbingPref = 'local_media_absorbing';
  static const _modesPref = 'local_media_folder_modes';

  final List<LocalBook> _books = [];
  Future<void>? _loading;
  bool _busy = false;

  /// Books shown as cards on the Absorbing screen, most recent first.
  List<String> _absorbing = [];
  final Map<String, Map<String, dynamic>> _progress = {};
  Map<String, String> _modes = {};

  /// Names of the files the last import could not play.
  List<String> get skipped => List.unmodifiable(_skipped);
  final List<String> _skipped = [];

  FolderMode modeFor(String tree) =>
      FolderMode.values.asNameMap()[_modes[tree]] ?? FolderMode.auto;

  /// Changes how an added folder is split into books, then rereads it.
  Future<void> setFolderMode(String tree, FolderMode mode) async {
    await load();
    _skipped.clear();
    _modes[tree] = mode.name;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modesPref, jsonEncode(_modes));
    await _import(tree);
    fetchMissingMetadata();
  }
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);

  List<LocalBook> get books => List.unmodifiable(_books);
  bool get busy => _busy;

  LocalBook? bookFor(String id) {
    for (final b in _books) {
      if (b.id == id) return b;
    }
    return null;
  }

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_booksPref);
    if (raw != null) {
      try {
        _books.addAll([
          for (final b in jsonDecode(raw) as List)
            LocalBook.fromJson(b as Map<String, dynamic>)
        ]);
      } catch (e) {
        debugPrint('[LocalMedia] could not read library: $e');
      }
    }
    _absorbing = prefs.getStringList(_absorbingPref) ?? [];
    try {
      _modes = Map<String, String>.from(
          jsonDecode(prefs.getString(_modesPref) ?? '{}') as Map);
    } catch (e) {
      debugPrint('[LocalMedia] could not read folder settings: $e');
    }
    for (final b in _books) {
      final saved = await ProgressSyncService().getLocal(b.id);
      if (saved != null) {
        final time = (saved['currentTime'] as num?)?.toDouble() ?? 0;
        final total = b.duration;
        _progress[b.id] = {
          'progress': total > 0 ? (time / total).clamp(0.0, 1.0) : 0.0,
          'currentTime': time,
          'duration': total,
          'isFinished': total > 0 && time >= total - 5,
        };
      }
    }
    notifyListeners();
  }

  Future<void> _save() async {
    _books.sort((a, b) => naturalCompare(a.title, b.title));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _booksPref, jsonEncode([for (final b in _books) b.toJson()]));
    notifyListeners();
  }

  /// Lets the user pick a folder and adds the books in it. Returns how many,
  /// or null if the picker was cancelled.
  Future<int?> addFolder() async {
    final tree = await _channel.invokeMethod<String>('pickFolder');
    if (tree == null) return null;
    _skipped.clear();
    final n = await _import(tree);
    fetchMissingMetadata();
    return n;
  }

  /// Same, for individually chosen files (needed for the Download folder, which
  /// Android does not allow an app to be granted as a whole).
  Future<int?> addFiles() async {
    final files = await _channel.invokeListMethod<Map>('pickFiles');
    if (files == null || files.isEmpty) return null;
    _skipped.clear();
    final n = await _withBusy(() => _addScanned(files, null));
    fetchMissingMetadata();
    return n;
  }

  /// Re-reads every added folder, picking up new and deleted files.
  Future<void> rescan() async {
    await load();
    _skipped.clear();
    final folders = {for (final b in _books) b.source}.whereType<String>();
    for (final tree in folders.toList()) {
      await _import(tree);
    }
  }

  Future<int> _import(String tree) => _withBusy(() async {
        final files = await _channel
            .invokeListMethod<Map>('scan', {'treeUri': tree});
        // An empty answer usually means the folder can't be read right now
        // (permission lapsed). Keep what we have rather than wiping it.
        if (files == null || files.isEmpty) return 0;
        return _addScanned(files, tree);
      });

  Future<int> _withBusy(Future<int> Function() work) async {
    await load();
    _busy = true;
    notifyListeners();
    try {
      return await work();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<int> _addScanned(List<Map> raw, String? source) async {
    final files = <ScannedFile>[
      for (final f in raw)
        (
          uri: f['uri'] as String,
          name: f['name'] as String,
          folder: (f['folder'] as String?) ?? '',
          duration: ((f['durationMs'] as num?) ?? 0) / 1000.0,
          title: f['title'] as String?,
          album: f['album'] as String?,
          artist: f['artist'] as String?,
          track: f['track'] as int?,
          disc: f['disc'] as int?,
        )
    ];
    final folderCovers = <String, String>{
      for (final f in raw)
        if (f['cover'] != null)
          (f['folder'] as String?) ?? '': f['cover'] as String
    };
    final composers = <String, String>{
      for (final f in raw)
        if ((f['composer'] as String?)?.isNotEmpty == true)
          f['uri'] as String: f['composer'] as String
    };
    final parents = <String, String>{
      for (final f in raw)
        if (f['parent'] != null) f['uri'] as String: f['parent'] as String
    };
    // Android's metadata reader fails on some files the player handles fine,
    // so ask the player before giving a file up.
    for (var i = 0; i < files.length; i++) {
      final f = files[i];
      if (f.duration > 0) continue;
      final seconds = await _playerDuration(f.uri);
      if (seconds > 0) {
        files[i] = (
          uri: f.uri,
          name: f.name,
          folder: f.folder,
          duration: seconds,
          title: f.title,
          album: f.album,
          artist: f.artist,
          track: f.track,
          disc: f.disc,
        );
      } else {
        _skipped.add(f.name);
      }
    }
    final added = <LocalBook>[];
    for (final group in groupIntoBooks(files,
        byFolder: source != null,
        mode: source == null ? FolderMode.auto : modeFor(source))) {
      final first = group.files.first;
      final id = '$idPrefix${_hash(first.uri)}';
      final embedded = <List<Mp4Chapter>>[];
      for (final f in group.files) {
        embedded.add(await _chaptersOf(f));
      }
      final previous = bookFor(id);
      // Details looked up online belong to the old grouping if the file count
      // changed; what the user typed is always kept.
      final kept = previous != null &&
              (previous.metaSource == 'manual' ||
                  (previous.metaSource == 'online' &&
                      previous.tracks.length == group.files.length))
          ? previous
          : null;
      final cover = kept?.coverPath ??
          await _saveCover(id, first.uri, folderCovers[first.folder]);
      added.add(LocalBook(
        id: id,
        title: kept?.title ?? group.name,
        author: kept?.author ?? (first.artist ?? ''),
        narrator: kept?.narrator ?? (composers[first.uri] ?? ''),
        series: kept?.series ?? '',
        seriesSequence: kept?.seriesSequence ?? '',
        description: kept?.description ?? '',
        metaSource: kept?.metaSource ?? 'file',
        tracks: [
          for (final f in group.files)
            LocalTrack(uri: f.uri, duration: f.duration)
        ],
        chapters: buildChapters(group.files, embedded),
        source: source,
        coverPath: cover,
        folderUri: parents[first.uri],
        // A lone file may share its folder with other books, so name it.
        transcriptFolder: group.files.length == 1
            ? '${stripExtension(first.name)} - transcripts'
            : 'transcripts',
      ));
    }
    // A rescan replaces what the folder held before.
    if (source != null) _books.removeWhere((b) => b.source == source);
    final ids = {for (final b in added) b.id};
    _books.removeWhere((b) => ids.contains(b.id));
    _books.addAll(added);
    await _save();
    // Bring back transcripts saved beside the audio (after a reinstall).
    for (final b in added) {
      await ReadAlongApiClient().syncTranscripts(b.id);
    }
    return added.length;
  }

  Future<double> _playerDuration(String uri) async {
    final player = AudioPlayer();
    try {
      final d = await player
          .setAudioSource(AudioSource.uri(Uri.parse(uri)))
          .timeout(const Duration(seconds: 15));
      return (d?.inMilliseconds ?? 0) / 1000.0;
    } catch (e) {
      debugPrint('[LocalMedia] cannot play $uri: $e');
      return 0;
    } finally {
      await player.dispose();
    }
  }

  static String _transcriptName(LocalBook book, int chapter) {
    var title = chapter < book.chapters.length
        ? (book.chapters[chapter]['title'] as String? ?? '')
        : '';
    title = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').trim();
    if (title.length > 80) title = title.substring(0, 80).trim();
    final number = (chapter + 1).toString().padLeft(3, '0');
    return title.isEmpty ? '$number.vtt' : '$number - $title.vtt';
  }

  /// Saves one chapter's transcript beside the audio. False if the book's
  /// folder isn't known or can't be written.
  Future<bool> saveTranscript(String id, int chapter, String vtt) async {
    await load();
    final book = bookFor(id);
    if (book?.folderUri == null) return false;
    try {
      return await _channel.invokeMethod<bool>('writeText', {
            'dirUri': book!.folderUri,
            'folder': book.transcriptFolder,
            'name': _transcriptName(book, chapter),
            'text': vtt,
          }) ??
          false;
    } catch (e) {
      debugPrint('[LocalMedia] could not save transcript: $e');
      return false;
    }
  }

  /// The transcripts saved beside the audio, by chapter index.
  Future<Map<int, String>> savedTranscripts(String id) async {
    await load();
    final book = bookFor(id);
    if (book?.folderUri == null) return const {};
    try {
      final files = await _channel.invokeMapMethod<String, String>('readTexts',
          {'dirUri': book!.folderUri, 'folder': book.transcriptFolder});
      final out = <int, String>{};
      files?.forEach((name, text) {
        final number = int.tryParse(RegExp(r'^\d+').stringMatch(name) ?? '');
        if (number != null && number > 0) out[number - 1] = text;
      });
      return out;
    } catch (e) {
      debugPrint('[LocalMedia] could not read transcripts: $e');
      return const {};
    }
  }

  Future<List<Mp4Chapter>> _chaptersOf(ScannedFile f) async {
    final ext = f.name.toLowerCase();
    if (!ext.endsWith('.m4b') &&
        !ext.endsWith('.m4a') &&
        !ext.endsWith('.mp4')) {
      return const [];
    }
    try {
      final size =
          await _channel.invokeMethod<int>('fileSize', {'uri': f.uri}) ?? 0;
      return await readMp4Chapters(
        (offset, length) async =>
            await _channel.invokeMethod<Uint8List>('readRange',
                {'uri': f.uri, 'offset': offset, 'length': length}) ??
            Uint8List(0),
        size,
      );
    } catch (e) {
      debugPrint('[LocalMedia] no chapters from ${f.name}: $e');
      return const [];
    }
  }

  Future<String?> _saveCover(String id, String audioUri, String? image) async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      // CoverContentProvider looks here for notification artwork.
      final path = '${docs.path}/local_covers/$id.jpg';
      final ok = await _channel.invokeMethod<bool>(
          'saveCover', {'uri': audioUri, 'image': image, 'outPath': path});
      return ok == true ? path : null;
    } catch (_) {
      return null;
    }
  }

  // -- Metadata ------------------------------------------------------------

  bool _fetching = false;
  bool get fetching => _fetching;

  /// Saves details typed by the user (or picked from a lookup). A cover URL,
  /// when given, replaces the cover.
  Future<void> updateMetadata(
    String id, {
    required String title,
    required String author,
    required String narrator,
    required String series,
    required String seriesSequence,
    required String description,
    String? coverUrl,
    String source = 'manual',
  }) async {
    await load();
    final old = bookFor(id);
    if (old == null) return;
    String? cover;
    if (coverUrl != null && coverUrl.isNotEmpty) {
      cover = await _downloadCover(id, coverUrl);
    }
    final updated = old.copyWith(
      title: title.trim().isEmpty ? old.title : title.trim(),
      author: author.trim(),
      narrator: narrator.trim(),
      series: series.trim(),
      seriesSequence: series.trim().isEmpty ? '' : seriesSequence.trim(),
      description: description.trim(),
      coverPath: cover,
      metaSource: source,
    );
    _books[_books.indexWhere((b) => b.id == id)] = updated;
    await _save();
  }

  Future<String?> _downloadCover(String id, String url) async {
    try {
      final res =
          await http.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200 || res.bodyBytes.isEmpty) return null;
      final docs = await getApplicationDocumentsDirectory();
      final file = File('${docs.path}/local_covers/$id.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(res.bodyBytes);
      PaintingBinding.instance.imageCache.clear();
      return file.path;
    } catch (e) {
      debugPrint('[LocalMedia] cover download failed: $e');
      return null;
    }
  }

  /// Looks up books that only have what the files carry, and fills in what is
  /// missing (narrator, series, description, a cover) when the top result is
  /// clearly the same book. Never touches a book the user edited. Returns how
  /// many books were filled in.
  Future<int> fetchMissingMetadata() async {
    if (_fetching) return 0;
    await load();
    _fetching = true;
    notifyListeners();
    var filled = 0;
    try {
      for (final book in List<LocalBook>.of(_books)) {
        if (book.metaSource != 'file') continue;
        if (book.description.isNotEmpty && book.narrator.isNotEmpty) continue;
        final results =
            await LocalMetadataService.search(book.title, author: book.author);
        LocalMetaResult? hit;
        for (final r in results) {
          if (LocalMetadataService.titlesMatch(r.title, book.title)) {
            hit = r;
            break;
          }
        }
        if (hit == null) continue;
        final needsCover = book.coverPath == null;
        await updateMetadata(
          book.id,
          title: book.title,
          author: book.author.isEmpty ? hit.author : book.author,
          narrator: book.narrator.isEmpty ? hit.narrator : book.narrator,
          series: hit.series,
          seriesSequence: hit.seriesSequence,
          description: hit.description,
          coverUrl: needsCover ? hit.coverUrl : null,
          source: 'online',
        );
        filled++;
      }
    } finally {
      _fetching = false;
      notifyListeners();
    }
    return filled;
  }

  // -- Absorbing screen ----------------------------------------------------

  /// The books on the Absorbing screen, as the item maps its cards expect.
  List<Map<String, dynamic>> absorbingItems() => [
        for (final id in _absorbing)
          if (bookFor(id) != null) itemFor(bookFor(id)!)
      ];

  bool isInAbsorbing(String id) => _absorbing.contains(id);

  Future<void> addToAbsorbing(String id) async {
    await load();
    if (_absorbing.isNotEmpty && _absorbing.first == id) return;
    _absorbing = [id, ..._absorbing.where((e) => e != id)];
    await _saveAbsorbing();
  }

  Future<void> removeFromAbsorbing(String id) async {
    await load();
    if (!_absorbing.remove(id)) return;
    await _saveAbsorbing();
  }

  Future<void> _saveAbsorbing() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_absorbingPref, _absorbing);
    notifyListeners();
  }

  /// The same shape a server item has, so the Absorbing cards can show it.
  Map<String, dynamic> itemFor(LocalBook b) => {
        'id': b.id,
        '_absorbingKey': b.id,
        '_local': true,
        '_localCoverUrl': b.coverPath,
        'media': {
          'duration': b.duration,
          'chapters': b.chapters,
          'metadata': {
            'title': b.title,
            'authorName': b.author,
            if (b.narrator.isNotEmpty) 'narratorName': b.narrator,
            if (b.description.isNotEmpty) 'description': b.description,
            if (b.series.isNotEmpty)
              'series': [
                {
                  'name': b.series,
                  if (b.seriesSequence.isNotEmpty) 'sequence': b.seriesSequence,
                }
              ],
          },
        },
      };

  /// `{progress, currentTime, duration, isFinished}` in the server's shape.
  Map<String, dynamic>? progressFor(String id) => _progress[id];

  /// Sets a book's position from outside the player (mark finished, reset).
  Future<void> setPosition(String id, double seconds,
      {bool fromServer = false}) async {
    final book = bookFor(id);
    if (book == null) return;
    final t = seconds.clamp(0.0, book.duration);
    await ProgressSyncService().saveLocal(
      itemId: id,
      currentTime: t,
      duration: book.duration,
      speed: 1.0,
      isFinished: book.duration > 0 && t >= book.duration - 5,
    );
    _progress[id] = {
      'progress': book.duration > 0 ? t / book.duration : 0.0,
      'currentTime': t,
      'duration': book.duration,
      'isFinished': book.duration > 0 && t >= book.duration - 5,
    };
    notifyListeners();
    if (!fromServer) onPositionChanged?.call(id);
  }

  /// Called as the player saves its position for a device book.
  void noteProgress(String id, double currentTime, double duration) {
    final fraction =
        duration > 0 ? (currentTime / duration).clamp(0.0, 1.0) : 0.0;
    _progress[id] = {
      'progress': fraction,
      'currentTime': currentTime,
      'duration': duration,
      'isFinished': duration > 0 && currentTime >= duration - 5,
    };
    // Cards redraw from this; once every few seconds is plenty.
    final now = DateTime.now();
    if (now.difference(_lastProgressNotify).inSeconds >= 5) {
      _lastProgressNotify = now;
      notifyListeners();
    }
    onPositionChanged?.call(id);
  }

  /// Removes a book from the library. The audio files are never touched.
  Future<void> remove(String id) async {
    await load();
    _absorbing.remove(id);
    await _saveAbsorbing();
    final cover = bookFor(id)?.coverPath;
    _books.removeWhere((b) => b.id == id);
    await _save();
    onBookRemoved?.call(id);
    if (cover != null) {
      final file = File(cover);
      if (await file.exists()) await file.delete();
    }
  }

  /// The shape the player expects from a downloaded book's cached session.
  String? sessionJsonFor(String id) {
    final book = bookFor(id);
    if (book == null) return null;
    return jsonEncode({
      'duration': book.duration,
      'chapters': book.chapters,
      'audioTracks': [for (final t in book.tracks) t.toJson()],
    });
  }

  /// Stable across launches, so progress survives a rescan.
  static String _hash(String value) =>
      sha1.convert(utf8.encode(value)).toString().substring(0, 16);
}

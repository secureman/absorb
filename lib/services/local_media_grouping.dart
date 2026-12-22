/// Turns a flat list of audio files into books (no Flutter imports).
library;

typedef ScannedFile = ({
  String uri,
  String name,
  String folder,
  double duration,
  String? title,
  String? album,
  String? artist,
  int? track,
  int? disc,
});

typedef BookGroup = ({String name, List<ScannedFile> files});

/// Books longer than this with no chapters get evenly spaced ones, so there is
/// something to navigate by and to transcribe one piece at a time.
const autoChapterThreshold = 30 * 60.0;
const autoChapterSeconds = 15 * 60.0;

int naturalCompare(String a, String b) {
  final re = RegExp(r'\d+|\D+');
  final x = re.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final y = re.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final n = BigInt.tryParse(x[i]), m = BigInt.tryParse(y[i]);
    final c = n != null && m != null ? n.compareTo(m) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

/// Disc/track tags win only when every file has a distinct one; otherwise
/// half-tagged folders would interleave, so fall back to file names.
List<ScannedFile> sortTracks(List<ScannedFile> files) {
  final keys = {for (final f in files) '${f.disc ?? 1}/${f.track}'};
  final tagged =
      files.every((f) => f.track != null) && keys.length == files.length;
  return [...files]..sort((a, b) {
      if (tagged) {
        final d = (a.disc ?? 1).compareTo(b.disc ?? 1);
        return d != 0 ? d : a.track!.compareTo(b.track!);
      }
      return naturalCompare(a.name, b.name);
    });
}

String stripExtension(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

/// Every `.m4b` is a book of its own. Other files form one book per folder
/// ([byFolder], for a scanned library) or per album tag (hand-picked files).
List<BookGroup> groupIntoBooks(List<ScannedFile> files,
    {required bool byFolder}) {
  final groups = <BookGroup>[];
  final rest = <String, List<ScannedFile>>{};
  for (final f in files) {
    if (f.duration <= 0) continue; // unreadable
    if (f.name.toLowerCase().endsWith('.m4b')) {
      groups.add((name: stripExtension(f.name), files: [f]));
    } else {
      final key = byFolder ? f.folder : (f.album ?? f.uri);
      rest.putIfAbsent(key, () => []).add(f);
    }
  }
  for (final entry in rest.entries) {
    final tracks = sortTracks(entry.value);
    final first = tracks.first;
    final folderName = entry.key.split('/').where((s) => s.isNotEmpty);
    final name = tracks.length == 1
        ? (first.title ?? stripExtension(first.name))
        : (first.album ??
            (byFolder && folderName.isNotEmpty
                ? folderName.last
                : stripExtension(first.name)));
    groups.add((name: name, files: tracks));
  }
  groups.sort((a, b) => naturalCompare(a.name, b.name));
  return groups;
}

/// Audiobookshelf-shaped chapters (`id`, `start`, `end`, `title`, whole-book
/// seconds). [embedded] holds each file's own chapters, in file order.
List<Map<String, dynamic>> buildChapters(List<ScannedFile> files,
    List<List<({double start, String title})>> embedded) {
  final marks = <({double start, String title})>[];
  var offset = 0.0;
  for (var i = 0; i < files.length; i++) {
    final f = files[i];
    final own = i < embedded.length
        ? [
            for (final c in embedded[i])
              if (c.start >= 0 && c.start < f.duration) c
          ]
        : const <({double start, String title})>[];
    if (own.isNotEmpty) {
      for (var j = 0; j < own.length; j++) {
        // The first mark covers any lead-in before it.
        marks.add((
          start: offset + (j == 0 ? 0 : own[j].start),
          title: own[j].title,
        ));
      }
    } else if (files.length > 1) {
      marks.add((start: offset, title: f.title ?? stripExtension(f.name)));
    } else if (f.duration > autoChapterThreshold) {
      for (var t = 0.0, n = 1; t < f.duration - 60; t += autoChapterSeconds) {
        marks.add((start: t, title: 'Part ${n++}'));
      }
    } else {
      marks.add((start: 0, title: f.title ?? stripExtension(f.name)));
    }
    offset += f.duration;
  }
  return [
    for (var i = 0; i < marks.length; i++)
      {
        'id': i,
        'start': marks[i].start,
        'end': i + 1 < marks.length ? marks[i + 1].start : offset,
        'title': marks[i].title.trim().isEmpty
            ? 'Chapter ${i + 1}'
            : marks[i].title.trim(),
      }
  ];
}

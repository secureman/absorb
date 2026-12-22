/// Pure helpers for read-along transcription (no Flutter or plugin imports):
/// chunk planning, word merging and WebVTT generation. The VTT rules are a
/// port of audiobook-server's `vtt_builder.py`.
library;

/// One transcribed word. Times are seconds.
typedef SpokenWord = ({String word, double start, double end});

/// One slice of a chapter to send to the transcriber.
///
/// [extractStart] / [extractLength] are positions inside the audio file and
/// include padding, so a word on a boundary is heard whole. [offset] is where
/// the extracted audio begins, in chapter time. Only words whose midpoint falls
/// in [keepFrom, keepTo) (chapter time) belong to this chunk, so neighbouring
/// chunks can neither duplicate nor drop a word.
typedef AudioChunk = ({
  int part,
  double extractStart,
  double extractLength,
  double offset,
  double keepFrom,
  double keepTo,
});

/// A stretch of one audio file that belongs to the chapter.
typedef ChapterPart = ({int track, double start, double end});

/// Maps a chapter (whole-book seconds) onto the files that contain it.
List<ChapterPart> resolveChapterParts(
    List<double> trackDurations, double start, double end) {
  final parts = <ChapterPart>[];
  var cursor = 0.0;
  for (var i = 0; i < trackDurations.length; i++) {
    final fileStart = cursor;
    cursor += trackDurations[i];
    if (cursor <= start || fileStart >= end) continue;
    final s = start > fileStart ? start - fileStart : 0.0;
    final e = (end < cursor ? end : cursor) - fileStart;
    if (e - s > 0.05) parts.add((track: i, start: s, end: e));
  }
  // A single file with unknown duration: trust the chapter times.
  if (parts.isEmpty && trackDurations.length == 1 && end > start) {
    parts.add((track: 0, start: start, end: end));
  }
  return parts;
}

List<AudioChunk> planChunks(List<ChapterPart> parts,
    {double chunkSeconds = 180, double padSeconds = 4}) {
  final chunks = <AudioChunk>[];
  var chapterOffset = 0.0;
  for (var p = 0; p < parts.length; p++) {
    final part = parts[p];
    final length = part.end - part.start;
    var from = 0.0;
    while (from < length - 0.05) {
      var to = from + chunkSeconds;
      // Fold a tiny tail into this chunk rather than send a sliver.
      if (length - to < padSeconds) to = length;
      final head = from >= padSeconds ? padSeconds : from;
      final tailRoom = length - to;
      final tail = tailRoom >= padSeconds ? padSeconds : tailRoom;
      chunks.add((
        part: p,
        extractStart: part.start + from - head,
        extractLength: (to - from) + head + tail,
        offset: chapterOffset + from - head,
        keepFrom: chapterOffset + from,
        keepTo: chapterOffset + to,
      ));
      from = to;
    }
    chapterOffset += length;
  }
  return chunks;
}

/// Shifts one chunk's words into chapter time and keeps the ones it owns.
List<SpokenWord> wordsForChunk(AudioChunk chunk, List<SpokenWord> words,
    {bool isLast = false}) {
  final kept = <SpokenWord>[];
  for (final w in words) {
    final start = w.start + chunk.offset;
    final end = w.end + chunk.offset;
    final mid = (start + end) / 2;
    if (mid < chunk.keepFrom) continue;
    if (!isLast && mid >= chunk.keepTo) continue;
    kept.add((word: w.word, start: start < 0 ? 0 : start, end: end));
  }
  return kept;
}

/// Reads the `words` array of a Whisper `verbose_json` response.
List<SpokenWord> parseWhisperWords(Map<String, dynamic> json) {
  final words = json['words'];
  if (words is! List) return const [];
  return [
    for (final w in words)
      if (w is Map && (w['word']?.toString().trim().isNotEmpty ?? false))
        (
          word: w['word'].toString().trim(),
          start: (w['start'] as num?)?.toDouble() ?? 0,
          end: (w['end'] as num?)?.toDouble() ?? 0,
        ),
  ];
}

const _sentenceEndings = ['.', '!', '?', '؟', '۔'];
const _maxCueChars = 80;
const _silenceGap = 0.8;

String formatVttTime(double seconds) {
  final ms = (seconds * 1000).round();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(ms ~/ 3600000)}:${two((ms ~/ 60000) % 60)}:'
      '${two((ms ~/ 1000) % 60)}.${(ms % 1000).toString().padLeft(3, '0')}';
}

/// Karaoke-style WebVTT, one `<time><c>word</c>` pair per word. Cues split on
/// a silence gap, on length, or on sentence-ending punctuation.
String buildVtt(List<SpokenWord> words) {
  final lines = <String>['WEBVTT', ''];
  var cue = <SpokenWord>[];
  var chars = 0;

  void flush() {
    if (cue.isEmpty) return;
    lines
      ..add('${formatVttTime(cue.first.start)} --> '
          '${formatVttTime(cue.last.end)}')
      ..add([
        for (final w in cue)
          // '<' would break the tag parser on the reading side.
          '<${formatVttTime(w.start)}><c>${w.word.replaceAll('<', '‹')}</c>'
      ].join(' '))
      ..add('');
    cue = [];
    chars = 0;
  }

  double? previousEnd;
  for (final w in words) {
    if (previousEnd != null && w.start - previousEnd > _silenceGap) flush();
    cue.add(w);
    chars += w.word.length + 1;
    previousEnd = w.end;
    if (chars > _maxCueChars || _sentenceEndings.any(w.word.endsWith)) {
      flush();
    }
  }
  flush();
  return lines.join('\n');
}

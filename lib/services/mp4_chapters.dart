/// Minimal MP4 / M4B chapter reader (no Flutter imports). Understands both the
/// Nero `chpl` atom and the QuickTime chapter text track.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Reads [length] bytes at [offset]; may return fewer at end of file.
typedef ByteReader = Future<Uint8List> Function(int offset, int length);

typedef Mp4Chapter = ({double start, String title});

typedef _Box = ({String type, int start, int end});

const _maxTableBytes = 4 * 1024 * 1024;

Future<List<Mp4Chapter>> readMp4Chapters(ByteReader read, int fileSize) async {
  Future<List<_Box>> boxes(int from, int to) async {
    final out = <_Box>[];
    var pos = from;
    while (pos + 8 <= to && out.length < 2000) {
      final head = await read(pos, 16);
      if (head.length < 8) break;
      final data = ByteData.sublistView(head);
      var size = data.getUint32(0);
      var headerSize = 8;
      if (size == 1 && head.length >= 16) {
        size = data.getUint64(8);
        headerSize = 16;
      } else if (size == 0) {
        size = to - pos;
      }
      if (size < headerSize || pos + size > to) break;
      out.add((
        type: String.fromCharCodes(head, 4, 8),
        start: pos + headerSize,
        end: pos + size,
      ));
      pos += size;
    }
    return out;
  }

  Future<_Box?> child(_Box? parent, String type) async {
    if (parent == null) return null;
    for (final b in await boxes(parent.start, parent.end)) {
      if (b.type == type) return b;
    }
    return null;
  }

  Future<ByteData?> body(_Box? box) async {
    if (box == null || box.end - box.start > _maxTableBytes) return null;
    return ByteData.sublistView(await read(box.start, box.end - box.start));
  }

  Future<List<Mp4Chapter>> nero(_Box moov) async {
    final d = await body(await child(await child(moov, 'udta'), 'chpl'));
    if (d == null || d.lengthInBytes < 5) return const [];
    var pos = d.getUint8(0) == 0 ? 4 : 8;
    if (pos >= d.lengthInBytes) return const [];
    final count = d.getUint8(pos++);
    final out = <Mp4Chapter>[];
    for (var i = 0; i < count && pos + 9 <= d.lengthInBytes; i++) {
      final start = d.getUint64(pos) / 10000000;
      final len = d.getUint8(pos + 8);
      pos += 9;
      if (pos + len > d.lengthInBytes) break;
      final title = utf8.decode(
          Uint8List.sublistView(d, pos, pos + len),
          allowMalformed: true);
      pos += len;
      out.add((start: start, title: title));
    }
    return out;
  }

  Future<int?> trackId(_Box trak) async {
    final d = await body(await child(trak, 'tkhd'));
    if (d == null || d.lengthInBytes < 24) return null;
    return d.getUint32(d.getUint8(0) == 1 ? 20 : 12);
  }

  Future<List<Mp4Chapter>> quickTime(_Box moov) async {
    final traks = [
      for (final b in await boxes(moov.start, moov.end))
        if (b.type == 'trak') b
    ];
    int? chapterTrack;
    for (final trak in traks) {
      final d = await body(await child(await child(trak, 'tref'), 'chap'));
      if (d != null && d.lengthInBytes >= 4) {
        chapterTrack = d.getUint32(0);
        break;
      }
    }
    if (chapterTrack == null) return const [];
    _Box? text;
    for (final trak in traks) {
      if (await trackId(trak) == chapterTrack) text = trak;
    }
    final mdia = await child(text, 'mdia');
    final mdhd = await body(await child(mdia, 'mdhd'));
    final stbl = await child(await child(mdia, 'minf'), 'stbl');
    final stts = await body(await child(stbl, 'stts'));
    final stsz = await body(await child(stbl, 'stsz'));
    final stsc = await body(await child(stbl, 'stsc'));
    var stco = await body(await child(stbl, 'stco'));
    final wide = stco == null;
    stco ??= await body(await child(stbl, 'co64'));
    if (mdhd == null || stts == null || stsz == null) return const [];
    if (stsc == null || stco == null) return const [];

    final timescale = mdhd.getUint32(mdhd.getUint8(0) == 1 ? 20 : 12);
    if (timescale == 0) return const [];

    final starts = <double>[];
    var time = 0;
    for (var i = 0; i < stts.getUint32(4); i++) {
      final n = stts.getUint32(8 + i * 8);
      final delta = stts.getUint32(12 + i * 8);
      for (var j = 0; j < n && starts.length < 2000; j++) {
        starts.add(time / timescale);
        time += delta;
      }
    }

    final fixedSize = stsz.getUint32(4);
    final sampleCount = min(stsz.getUint32(8), starts.length);
    final chunkCount = stco.getUint32(4);
    final runs = stsc.getUint32(4);
    final out = <Mp4Chapter>[];
    var sample = 0;
    for (var chunk = 0; chunk < chunkCount && sample < sampleCount; chunk++) {
      var perChunk = 0;
      for (var r = 0; r < runs; r++) {
        if (stsc.getUint32(8 + r * 12) <= chunk + 1) {
          perChunk = stsc.getUint32(12 + r * 12);
        }
      }
      var offset =
          wide ? stco.getUint64(8 + chunk * 8) : stco.getUint32(8 + chunk * 4);
      for (var i = 0; i < perChunk && sample < sampleCount; i++, sample++) {
        final size =
            fixedSize != 0 ? fixedSize : stsz.getUint32(12 + sample * 4);
        final raw = await read(offset, min(size, 1024));
        offset += size;
        var title = '';
        if (raw.length >= 2) {
          final len = min((raw[0] << 8) | raw[1], raw.length - 2);
          title = _decodeText(Uint8List.sublistView(raw, 2, 2 + len));
        }
        out.add((start: starts[sample], title: title));
      }
    }
    return out;
  }

  try {
    _Box? moov;
    for (final b in await boxes(0, fileSize)) {
      if (b.type == 'moov') moov = b;
    }
    if (moov == null) return const [];
    final chapters = await nero(moov);
    return chapters.isNotEmpty ? chapters : await quickTime(moov);
  } on RangeError {
    return const []; // truncated or malformed tables
  }
}

String _decodeText(Uint8List b) {
  if (b.length >= 2 && (b[0] == 0xFE && b[1] == 0xFF ||
      b[0] == 0xFF && b[1] == 0xFE)) {
    final big = b[0] == 0xFE;
    return String.fromCharCodes([
      for (var i = 2; i + 1 < b.length; i += 2)
        big ? (b[i] << 8) | b[i + 1] : (b[i + 1] << 8) | b[i]
    ]);
  }
  return utf8.decode(b, allowMalformed: true);
}

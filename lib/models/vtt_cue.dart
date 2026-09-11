/// Per-word timing model for read-along transcripts, ported from Transcriber.
///
/// The audiobook-server produces WebVTT karaoke cues of the form
/// `<00:00:01.250><c>hello</c> <00:00:01.500><c>world</c>`, so each cue
/// carries its own list of words with per-word start timestamps. Word starts
/// are chapter-relative (the VTT for a chapter starts at 00:00), matching
/// how Absorb's player reports chapter-relative position.
class VttWord {
  final String text;
  final Duration start;

  const VttWord({required this.text, required this.start});
}

class VttCue {
  final Duration start;
  final Duration end;
  final List<VttWord> words;

  const VttCue({required this.start, required this.end, required this.words});
}

/// Reference to a word with its position in the flat word list (built by
/// `VttParser.flattenWords`). Enables the binary search that maps a playback
/// position to a highlighted word without scanning every cue.
class VttWordRef {
  final int cueIndex;
  final int wordIndex;
  final VttWord word;

  const VttWordRef({
    required this.cueIndex,
    required this.wordIndex,
    required this.word,
  });

  Duration get start => word.start;

  String get text => word.text;
}
/// Where auto-follow should scroll to (no Flutter imports).
library;

/// The height, as a fraction of the screen, at which the spoken paragraph sits.
const followLine = 0.3;

/// How far to scroll, as a fraction of the screen height (positive is down the
/// text). Positions are leading/trailing edges as fractions of the screen.
///
/// Nothing moves until the paragraph passes [followLine], and the text never
/// scrolls past its own top or bottom. [firstLeading] and [lastTrailing] are
/// null while the first or last item is off screen.
double followDelta({
  required double cueLeading,
  double? firstLeading,
  double? lastTrailing,
}) {
  var delta = cueLeading - followLine;
  if (lastTrailing != null && delta > lastTrailing - 1) {
    delta = lastTrailing - 1;
  }
  if (firstLeading != null) {
    final back = firstLeading < 0 ? firstLeading : 0.0;
    if (delta < back) delta = back;
  }
  return delta;
}

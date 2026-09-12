import 'package:flutter/foundation.dart';

import '../models/reader_theme.dart';
import 'scoped_prefs.dart';

/// Active read-along reader theme, ported from Transcriber's Riverpod
/// `ReaderThemeController` to Absorb's `ChangeNotifier` singleton pattern
/// (same shape as [ReadAlongApiClient] / [ChromecastService]).
///
/// Persisted per account via [ScopedPrefs] under `reader_theme` (same key as
/// Transcriber); defaults to dusk. Notifies on load + set so the transcript
/// repaints immediately when the theme changes.
class ReaderThemeService extends ChangeNotifier {
  ReaderThemeService._();
  static final ReaderThemeService _instance = ReaderThemeService._();
  factory ReaderThemeService() => _instance;

  static const storageKey = 'reader_theme';

  ReaderThemeType _type = ReaderThemeType.dusk;
  ReaderThemeType get type => _type;

  ReaderThemeData get data => ReaderThemeData.all[_type]!;

  bool _loaded = false;

  /// Read the persisted choice (call once at startup / first use).
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final name = await ScopedPrefs.getString(storageKey);
    if (name != null) {
      for (final t in ReaderThemeType.values) {
        if (t.name == name) {
          if (t != _type) {
            _type = t;
            notifyListeners();
          }
          return;
        }
      }
    }
  }

  Future<void> set(ReaderThemeType type) async {
    if (type == _type) return;
    _type = type;
    await ScopedPrefs.setString(storageKey, type.name);
    notifyListeners();
  }
}

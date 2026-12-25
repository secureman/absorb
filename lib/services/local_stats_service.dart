import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_media_service.dart';

/// Listening time for books on the phone, which no server records. Shaped like
/// the server's listening-stats response so the Stats screen can show it.
class LocalStatsService extends ChangeNotifier {
  LocalStatsService._();
  static final LocalStatsService _instance = LocalStatsService._();
  factory LocalStatsService() => _instance;

  static const _pref = 'local_media_listening';

  final Map<String, num> _days = {};
  final Map<String, num> _items = {};
  Future<void>? _loading;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_pref);
    if (raw == null) return;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      _days.addAll((json['days'] as Map).cast<String, num>());
      _items.addAll((json['items'] as Map).cast<String, num>());
    } catch (e) {
      debugPrint('[LocalStats] could not read: $e');
    }
  }

  Future<void> add(String itemId, int seconds) async {
    await load();
    final now = DateTime.now();
    final day = '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    _days[day] = (_days[day] ?? 0) + seconds;
    _items[itemId] = (_items[itemId] ?? 0) + seconds;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pref, jsonEncode({'days': _days, 'items': _items}));
    notifyListeners();
  }

  /// [server] with the phone's listening added. [server] is not modified, and
  /// may be null when there is no server.
  Map<String, dynamic> merge(Map<String, dynamic>? server) {
    final out = <String, dynamic>{...?server};
    num n(dynamic v) => v is num ? v : 0;

    out['totalTime'] =
        n(out['totalTime']) + _days.values.fold<num>(0, (a, b) => a + b);

    final dayKey = out['dayListeningMap'] is Map ? 'dayListeningMap' : 'days';
    final days = <String, dynamic>{...?(out[dayKey] as Map?)?.cast<String, dynamic>()};
    _days.forEach((day, sec) {
      final old = days[day];
      days[day] = sec + (old is Map ? n(old['timeListening']) : n(old));
    });
    out[dayKey] = days;

    final items = <String, dynamic>{...?(out['items'] as Map?)?.cast<String, dynamic>()};
    final library = LocalMediaService();
    _items.forEach((id, sec) {
      final book = library.bookFor(id);
      if (book == null) return;
      items[id] = {
        'id': id,
        'timeListening': sec,
        'mediaMetadata': {'title': book.title, 'authorName': book.author},
      };
    });
    out['items'] = items;
    return out;
  }

  int get finishedBooks {
    final library = LocalMediaService();
    return library.books
        .where((b) => library.progressFor(b.id)?['isFinished'] == true)
        .length;
  }
}

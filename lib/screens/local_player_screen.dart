import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/audio_player_service.dart';
import '../services/local_media_service.dart';
import '../widgets/readalong_view.dart';
import '../widgets/sleep_timer_sheet.dart';

/// Player for a book from the device: cover, seek bar, chapters, speed,
/// sleep timer and the read-along transcript.
class LocalPlayerScreen extends StatefulWidget {
  const LocalPlayerScreen({super.key, required this.book});
  final LocalBook book;

  @override
  State<LocalPlayerScreen> createState() => _LocalPlayerScreenState();
}

class _LocalPlayerScreenState extends State<LocalPlayerScreen> {
  final _player = AudioPlayerService();
  bool _readAlong = false;
  double? _dragSeconds;
  late final Stream<Duration> _positions = _player.absolutePositionStream;

  static const _speeds = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0];

  String _fmt(double seconds) {
    final d = Duration(seconds: seconds.round());
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '${d.inMinutes}:$s';
  }

  void _chapters() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        final chapters = _player.chapters;
        final current = _player.currentChapterIndex;
        return ListView.builder(
          itemCount: chapters.length,
          itemBuilder: (_, i) {
            final c = chapters[i] as Map<String, dynamic>;
            final start = (c['start'] as num?)?.toDouble() ?? 0;
            return ListTile(
              selected: i == current,
              title: Text('${c['title'] ?? i + 1}'),
              trailing: Text(_fmt(start)),
              onTap: () {
                Navigator.pop(ctx);
                _player.seekTo(Duration(milliseconds: (start * 1000).round()));
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l = AppLocalizations.of(context)!;
    final book = widget.book;
    final cover = book.coverPath;
    return Scaffold(
      appBar: AppBar(
        title: Text(book.title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: l.readAlongStartReadAlong,
            icon: Icon(_readAlong
                ? Icons.menu_book_rounded
                : Icons.menu_book_outlined),
            onPressed: () => setState(() => _readAlong = !_readAlong),
          ),
          IconButton(
            tooltip: l.localMediaSleepTimer,
            icon: const Icon(Icons.bedtime_outlined),
            onPressed: () => showSleepTimerSheet(context, cs.primary),
          ),
          if (book.chapters.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.list_rounded),
              onPressed: _chapters,
            ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _player,
        builder: (context, _) {
          return Column(
            children: [
              Expanded(
                child: _readAlong
                    ? ReadAlongView(player: _player)
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: cover != null && File(cover).existsSync()
                                ? Image.file(File(cover), fit: BoxFit.contain)
                                : Icon(Icons.headphones_rounded,
                                    size: 120, color: cs.onSurfaceVariant),
                          ),
                        ),
                      ),
              ),
              StreamBuilder<Duration>(
                stream: _positions,
                builder: (context, snap) {
                  final total = book.duration;
                  final pos = _dragSeconds ??
                      ((snap.data ?? _player.position).inMilliseconds / 1000.0);
                  final value = pos.clamp(0.0, total <= 0 ? 1.0 : total);
                  return Column(children: [
                    Slider(
                      value: value.toDouble(),
                      max: total <= 0 ? 1.0 : total,
                      onChanged: (v) => setState(() => _dragSeconds = v),
                      onChangeEnd: (v) async {
                        await _player
                            .seekTo(Duration(milliseconds: (v * 1000).round()));
                        if (mounted) setState(() => _dragSeconds = null);
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [Text(_fmt(value.toDouble())), Text(_fmt(total))],
                      ),
                    ),
                  ]);
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      iconSize: 32,
                      icon: const Icon(Icons.skip_previous_rounded),
                      onPressed: _player.skipToPreviousChapter,
                    ),
                    IconButton(
                      iconSize: 36,
                      icon: const Icon(Icons.replay_10_rounded),
                      onPressed: () => _player.skipBackward(10),
                    ),
                    IconButton.filled(
                      iconSize: 44,
                      icon: Icon(_player.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded),
                      onPressed: () => _player.togglePlayPause(fromUi: true),
                    ),
                    IconButton(
                      iconSize: 36,
                      icon: const Icon(Icons.forward_30_rounded),
                      onPressed: () => _player.skipForward(30),
                    ),
                    IconButton(
                      iconSize: 32,
                      icon: const Icon(Icons.skip_next_rounded),
                      onPressed: _player.skipToNextChapter,
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Wrap(
                  spacing: 6,
                  children: [
                    for (final s in _speeds)
                      ChoiceChip(
                        label: Text('${s}x'),
                        selected: (_player.speed - s).abs() < 0.01,
                        onSelected: (_) => _player.setSpeed(s),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

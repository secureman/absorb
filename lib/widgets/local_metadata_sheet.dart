import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/local_media_service.dart';
import '../services/local_metadata_service.dart';

/// Edit a device book's details by hand, or search online (Audible, then
/// Google Books) and pick the right result to fill the fields.
Future<void> showLocalMetadataSheet(BuildContext context, String bookId) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => LocalMetadataSheet(bookId: bookId),
  );
}

class LocalMetadataSheet extends StatefulWidget {
  const LocalMetadataSheet({super.key, required this.bookId});
  final String bookId;

  @override
  State<LocalMetadataSheet> createState() => _LocalMetadataSheetState();
}

class _LocalMetadataSheetState extends State<LocalMetadataSheet> {
  final _title = TextEditingController();
  final _author = TextEditingController();
  final _narrator = TextEditingController();
  final _series = TextEditingController();
  final _sequence = TextEditingController();
  final _description = TextEditingController();

  List<LocalMetaResult> _results = const [];
  bool _searching = false;
  bool _searched = false;
  String? _coverUrl;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final b = LocalMediaService().bookFor(widget.bookId);
    if (b != null) {
      _title.text = b.title;
      _author.text = b.author;
      _narrator.text = b.narrator;
      _series.text = b.series;
      _sequence.text = b.seriesSequence;
      _description.text = b.description;
    }
  }

  @override
  void dispose() {
    for (final c in [_title, _author, _narrator, _series, _sequence, _description]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _search() async {
    setState(() {
      _searching = true;
      _searched = true;
    });
    final results = await LocalMetadataService.search(_title.text,
        author: _author.text);
    if (!mounted) return;
    setState(() {
      _results = results;
      _searching = false;
    });
  }

  void _apply(LocalMetaResult r) {
    setState(() {
      _title.text = r.title;
      if (r.author.isNotEmpty) _author.text = r.author;
      if (r.narrator.isNotEmpty) _narrator.text = r.narrator;
      if (r.series.isNotEmpty) {
        _series.text = r.series;
        _sequence.text = r.seriesSequence;
      }
      if (r.description.isNotEmpty) _description.text = r.description;
      _coverUrl = r.coverUrl;
      _results = const [];
      _searched = false;
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await LocalMediaService().updateMetadata(
      widget.bookId,
      title: _title.text,
      author: _author.text,
      narrator: _narrator.text,
      series: _series.text,
      seriesSequence: _sequence.text,
      description: _description.text,
      coverUrl: _coverUrl,
      source: 'manual',
    );
    if (mounted) Navigator.pop(context);
  }

  Widget _field(TextEditingController c, String label,
      {int maxLines = 1, TextInputType? type}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: c,
        maxLines: maxLines,
        minLines: maxLines > 1 ? 3 : 1,
        keyboardType: type,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final l = AppLocalizations.of(context)!;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        children: [
          Text(l.edit,
              style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 16),
          _field(_title, l.titleLabel),
          _field(_author, l.authorLabel),
          _field(_narrator, l.narratorLabel),
          Row(children: [
            Expanded(flex: 3, child: _field(_series, l.seriesLabel)),
            const SizedBox(width: 12),
            Expanded(
                child: _field(_sequence, '#',
                    type: const TextInputType.numberWithOptions(decimal: true))),
          ]),
          _field(_description, l.descriptionLabel, maxLines: 6),
          if (_coverUrl != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(_coverUrl!,
                      width: 48,
                      height: 48,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const SizedBox(
                          width: 48, height: 48, child: Icon(Icons.image_not_supported))),
                ),
                const SizedBox(width: 12),
                Expanded(
                    child: Text('Cover from lookup will be used',
                        style: tt.bodySmall
                            ?.copyWith(color: cs.onSurfaceVariant))),
                IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(() => _coverUrl = null)),
              ]),
            ),
          OutlinedButton.icon(
            onPressed: _searching ? null : _search,
            icon: _searching
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.travel_explore_rounded),
            label: Text('${l.search}: Audible, Google Books'),
          ),
          if (_searched && !_searching && _results.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('No results. Check the title and author above.',
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
            ),
          for (final r in _results)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: r.coverUrl == null
                  ? const SizedBox(width: 48, height: 48, child: Icon(Icons.book_rounded))
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.network(r.coverUrl!,
                          width: 48,
                          height: 48,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const SizedBox(
                              width: 48, height: 48, child: Icon(Icons.book_rounded)))),
              title: Text(r.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  if (r.author.isNotEmpty) r.author,
                  if (r.narrator.isNotEmpty) '${l.narratorLabel}: ${r.narrator}',
                  if (r.series.isNotEmpty)
                    '${r.series}${r.seriesSequence.isEmpty ? '' : ' #${r.seriesSequence}'}',
                  if (r.year.isNotEmpty) r.year,
                  r.source,
                ].join(' · '),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => _apply(r),
            ),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
                child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(l.cancel))),
            const SizedBox(width: 12),
            Expanded(
                child: FilledButton(
                    onPressed: _saving ? null : _save, child: Text(l.save))),
          ]),
        ],
      ),
    );
  }
}

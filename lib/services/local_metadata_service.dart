import 'dart:convert';

import 'package:http/http.dart' as http;

/// One candidate from an online lookup.
class LocalMetaResult {
  const LocalMetaResult({
    required this.source,
    required this.title,
    this.author = '',
    this.narrator = '',
    this.series = '',
    this.seriesSequence = '',
    this.description = '',
    this.coverUrl,
    this.year = '',
  });

  final String source;
  final String title;
  final String author;
  final String narrator;
  final String series;
  final String seriesSequence;
  final String description;
  final String? coverUrl;
  final String year;
}

/// Looks audiobooks up online: Audible's public catalog first (it knows
/// narrators and series, which is what Audiobookshelf uses too), then Google
/// Books. Nothing here needs an Audiobookshelf server.
class LocalMetadataService {
  static const _timeout = Duration(seconds: 12);

  static Future<List<LocalMetaResult>> search(String title,
      {String author = ''}) async {
    final out = <LocalMetaResult>[];
    if (title.trim().isEmpty) return out;
    try {
      out.addAll(await _audible(title, author));
    } catch (_) {}
    try {
      out.addAll(await _googleBooks(title, author));
    } catch (_) {}
    return out;
  }

  static Future<List<LocalMetaResult>> _audible(
      String title, String author) async {
    final params = <String, String>{
      'num_results': '10',
      'products_sort_by': 'Relevance',
      'title': title.trim(),
      'response_groups':
          'contributors,product_desc,product_attrs,series,media,product_extended_attrs',
      'image_sizes': '500',
    };
    if (author.trim().isNotEmpty) params['author'] = author.trim();
    final res = await http
        .get(Uri.https('api.audible.com', '/1.0/catalog/products', params))
        .timeout(_timeout);
    if (res.statusCode != 200) return const [];
    return parseAudible(jsonDecode(res.body) as Map<String, dynamic>);
  }

  static List<LocalMetaResult> parseAudible(Map<String, dynamic> json) {
    String names(dynamic list) => [
          for (final p in (list as List?) ?? const [])
            if (p is Map && (p['name'] as String?)?.trim().isNotEmpty == true)
              (p['name'] as String).trim()
        ].join(', ');
    final results = <LocalMetaResult>[];
    for (final p in (json['products'] as List?) ?? const []) {
      if (p is! Map) continue;
      final title = (p['title'] as String?)?.trim() ?? '';
      if (title.isEmpty) continue;
      final series = ((p['series'] as List?) ?? const []).firstOrNull;
      final images = p['product_images'];
      final date = (p['release_date'] as String?) ?? '';
      results.add(LocalMetaResult(
        source: 'Audible',
        title: title,
        author: names(p['authors']),
        narrator: names(p['narrators']),
        series: series is Map ? (series['title'] as String? ?? '').trim() : '',
        seriesSequence:
            series is Map ? (series['sequence']?.toString() ?? '').trim() : '',
        description: stripHtml(
            (p['publisher_summary'] ?? p['merchandising_summary'] ?? '')
                .toString()),
        coverUrl: images is Map
            ? (images['500'] ?? images.values.firstOrNull) as String?
            : null,
        year: date.length >= 4 ? date.substring(0, 4) : '',
      ));
    }
    return results;
  }

  static Future<List<LocalMetaResult>> _googleBooks(
      String title, String author) async {
    final q = StringBuffer('intitle:${title.trim()}');
    if (author.trim().isNotEmpty) q.write('+inauthor:${author.trim()}');
    final res = await http
        .get(Uri.https('www.googleapis.com', '/books/v1/volumes',
            {'q': q.toString(), 'maxResults': '8', 'printType': 'books'}))
        .timeout(_timeout);
    if (res.statusCode != 200) return const [];
    return parseGoogleBooks(jsonDecode(res.body) as Map<String, dynamic>);
  }

  static List<LocalMetaResult> parseGoogleBooks(Map<String, dynamic> json) {
    final results = <LocalMetaResult>[];
    for (final item in (json['items'] as List?) ?? const []) {
      final v = item is Map ? item['volumeInfo'] : null;
      if (v is! Map) continue;
      final title = (v['title'] as String?)?.trim() ?? '';
      if (title.isEmpty) continue;
      final links = v['imageLinks'];
      var cover = links is Map
          ? (links['thumbnail'] ?? links['smallThumbnail']) as String?
          : null;
      if (cover != null) cover = cover.replaceFirst('http://', 'https://');
      final date = (v['publishedDate'] as String?) ?? '';
      results.add(LocalMetaResult(
        source: 'Google Books',
        title: title,
        author: [
          for (final a in (v['authors'] as List?) ?? const []) a.toString()
        ].join(', '),
        description: stripHtml((v['description'] as String?) ?? ''),
        coverUrl: cover,
        year: date.length >= 4 ? date.substring(0, 4) : '',
      ));
    }
    return results;
  }

  static String stripHtml(String html) {
    return html
        .replaceAll(RegExp(r'<\s*(br|/p|/div|/li)\s*/?>', caseSensitive: false),
            '\n')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u00C0-\uFFFF]+'), '');

  /// True when two titles are the same book once case, punctuation and a
  /// subtitle are ignored. Used to apply a lookup automatically only when it
  /// is very likely right.
  static bool titlesMatch(String a, String b) {
    final x = _norm(a), y = _norm(b);
    if (x.isEmpty || y.isEmpty) return false;
    if (x == y) return true;
    final shorter = x.length < y.length ? x : y;
    final longer = x.length < y.length ? y : x;
    return shorter.length >= 5 &&
        longer.contains(shorter) &&
        shorter.length / longer.length >= 0.6;
  }
}

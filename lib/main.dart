import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Wickora — a calm Wikipedia reader.
///
/// Design follows Mahsa Nasiri's Wikipedia redesign concept:
/// lead image full-bleed to the top with floating controls, serif
/// title, quiet underlined links, ~40-character lines, and
/// "Contents" as the main labelled bottom action opening a
/// bottom sheet with "You are here" and find-in-article.

const _channel = MethodChannel('wickora/platform');

void main() => runApp(const WickoraApp());

// ---------------------------------------------------------------- models

class ArticleImage {
  const ArticleImage(this.url, [this.caption = '']);
  final String url;
  final String caption;

  Map<String, dynamic> toJson() => {'url': url, 'caption': caption};

  factory ArticleImage.fromJson(Map<String, dynamic> j) => ArticleImage(
    (j['url'] as String?) ?? '',
    (j['caption'] as String?) ?? '',
  );
}

class Article {
  Article({
    required this.title,
    required this.lang,
    this.description = '',
    this.extract = '',
    this.thumbnail,
    this.links = const [],
    this.images = const [],
    this.sections = const [],
    this.savedAt,
  });

  final String title;
  final String lang;
  final String description;
  final String extract;
  final String? thumbnail;
  final List<String> links;

  /// Every in-article image (also attached to its [Section]).
  final List<ArticleImage> images;

  /// Parsed body, when fetched from mobile-html. Empty for feed
  /// stubs and for articles saved by older versions, which fall
  /// back to parsing [extract].
  final List<Section> sections;
  final int? savedAt;

  String get url =>
      'https://$lang.wikipedia.org/wiki/${Uri.encodeComponent(title.replaceAll(' ', '_'))}';
  String get key => '$lang:$title';

  Map<String, dynamic> toJson() => {
    'title': title,
    'lang': lang,
    'description': description,
    'extract': extract,
    'thumbnail': thumbnail,
    'links': links,
    'images': images.map((i) => i.toJson()).toList(),
    'sections': sections.map((s) => s.toJson()).toList(),
    'savedAt': savedAt,
  };

  factory Article.fromJson(Map<String, dynamic> j) => Article(
    title: j['title'] as String,
    lang: (j['lang'] as String?) ?? 'en',
    description: (j['description'] as String?) ?? '',
    extract: (j['extract'] as String?) ?? '',
    thumbnail: j['thumbnail'] as String?,
    links: List<String>.of(((j['links'] as List?) ?? const []).cast<String>()),
    images: ((j['images'] as List?) ?? const [])
        .map((e) => ArticleImage.fromJson(e as Map<String, dynamic>))
        .where((i) => i.url.isNotEmpty)
        .toList(),
    sections: ((j['sections'] as List?) ?? const [])
        .map((e) => Section.fromJson(e as Map<String, dynamic>))
        .toList(),
    savedAt: j['savedAt'] as int?,
  );

  Article copyWith({int? savedAt}) => Article(
    title: title,
    lang: lang,
    description: description,
    extract: extract,
    thumbnail: thumbnail,
    links: links,
    images: images,
    sections: sections,
    savedAt: savedAt ?? this.savedAt,
  );
}

class Section {
  Section(
    this.title,
    this.level,
    this.paragraphs, {
    List<ArticleImage>? images,
    List<Section>? children,
  }) : images = images ?? [],
       children = children ?? [];
  final String title;
  final int level; // 1 = introduction, 2 = section, 3 = subsection
  final List<String> paragraphs;
  final List<ArticleImage> images;
  final List<Section> children;

  Map<String, dynamic> toJson() => {
    'title': title,
    'level': level,
    'paragraphs': paragraphs,
    'images': images.map((i) => i.toJson()).toList(),
    'children': children.map((c) => c.toJson()).toList(),
  };

  factory Section.fromJson(Map<String, dynamic> j) => Section(
    (j['title'] as String?) ?? '',
    (j['level'] as num?)?.toInt() ?? 2,
    List<String>.of(((j['paragraphs'] as List?) ?? const []).cast<String>()),
    images: ((j['images'] as List?) ?? const [])
        .map((e) => ArticleImage.fromJson(e as Map<String, dynamic>))
        .where((i) => i.url.isNotEmpty)
        .toList(),
    children: ((j['children'] as List?) ?? const [])
        .map((e) => Section.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

/// Parse Wikipedia plain-text extract (exsectionformat=wiki) into sections.
/// Kept as the fallback for articles saved before mobile-html parsing.
List<Section> parseSections(String extract) {
  final roots = <Section>[];
  var current = Section('Introduction', 1, []);
  roots.add(current);
  Section? lastTop;
  final heading = RegExp(r'^(={2,6})\s*(.+?)\s*\1\s*$');
  for (final raw in extract.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final m = heading.firstMatch(line);
    if (m != null) {
      final level = m.group(1)!.length;
      final sec = Section(m.group(2)!, level, []);
      if (level <= 2) {
        roots.add(sec);
        lastTop = sec;
      } else if (lastTop != null) {
        lastTop.children.add(sec);
      } else {
        roots.add(sec);
      }
      current = sec;
    } else {
      current.paragraphs.add(line);
    }
  }
  roots.removeWhere(
    (s) => s.level == 1 && s.paragraphs.isEmpty && roots.length > 1,
  );
  return roots;
}

// ------------------------------------------------------- mobile-html parse

class MobileHtmlResult {
  MobileHtmlResult(this.sections, this.links, this.images);
  final List<Section> sections;

  /// Exact internal link targets, in first-seen order.
  final List<String> links;
  final List<ArticleImage> images;
}

String decodeHtmlEntities(String text) {
  var out = text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&mdash;', '—')
      .replaceAll('&ndash;', '–')
      .replaceAll('&hellip;', '…')
      .replaceAll('&rsquo;', '’')
      .replaceAll('&lsquo;', '‘')
      .replaceAll('&rdquo;', '”')
      .replaceAll('&ldquo;', '“');
  out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  return out.replaceAll('&amp;', '&');
}

String _htmlToText(String html) {
  var text = html
      .replaceAll(
        RegExp(
          r'<sup[^>]*class="[^"]*reference[^"]*"[^>]*>.*?</sup>',
          dotAll: true,
        ),
        '',
      )
      .replaceAll(RegExp(r'<[^>]+>'), ' ');
  text = decodeHtmlEntities(text);
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String? _attr(String tag, String name) {
  final m = RegExp(
    '$name\\s*=\\s*"([^"]*)"',
    caseSensitive: false,
  ).firstMatch(tag);
  if (m != null) return decodeHtmlEntities(m.group(1)!);
  final single = RegExp(
    "$name\\s*=\\s*'([^']*)'",
    caseSensitive: false,
  ).firstMatch(tag);
  return single == null ? null : decodeHtmlEntities(single.group(1)!);
}

String _fixImageUrl(String url) {
  var out = url.trim();
  if (out.startsWith('//')) out = 'https:$out';
  return out;
}

/// Pick the srcset candidate nearest the 800–1024px reading band.
String _pickSrcset(String? srcset, String? src) {
  if (srcset != null && srcset.trim().isNotEmpty) {
    final candidates = <(int, String)>[];
    for (final part in srcset.split(',')) {
      final bits = part.trim().split(RegExp(r'\s+'));
      if (bits.isEmpty || bits.first.isEmpty) continue;
      var width = 0;
      if (bits.length > 1) {
        final w = RegExp(r'^(\d+)w$').firstMatch(bits[1]);
        final x = RegExp(r'^([\d.]+)x$').firstMatch(bits[1]);
        if (w != null) width = int.parse(w.group(1)!);
        if (x != null) width = (double.parse(x.group(1)!) * 400).round();
      }
      candidates.add((width, bits.first));
    }
    if (candidates.isNotEmpty) {
      candidates.sort((a, b) => a.$1.compareTo(b.$1));
      for (final c in candidates) {
        if (c.$1 >= 800) return _fixImageUrl(c.$2);
      }
      return _fixImageUrl(candidates.last.$2);
    }
  }
  return _fixImageUrl(src ?? '');
}

const _skipNamespaces = {
  'file',
  'image',
  'category',
  'special',
  'help',
  'wikipedia',
  'template',
  'talk',
  'portal',
  'mediawiki',
  'module',
  'draft',
  'user',
};

/// Parse the official app endpoint `page/mobile-html` into native
/// sections, exact links, and captioned images. Pure string parsing;
/// no third-party dependency.
MobileHtmlResult parseMobileHtml(String html) {
  var body = html;
  // Drop chrome that is not article body.
  for (final tag in ['head', 'script', 'style', 'nav', 'header', 'footer']) {
    body = body.replaceAll(
      RegExp('<$tag\\b[^>]*>.*?</$tag>', dotAll: true, caseSensitive: false),
      ' ',
    );
  }
  body = body.replaceAll(
    RegExp(
      r'<span[^>]*class="[^"]*mw-editsection[^"]*"[^>]*>.*?</span>',
      dotAll: true,
    ),
    ' ',
  );

  // Exact internal links, in order, deduplicated.
  final links = <String>[];
  final seenLinks = <String>{};
  for (final m in RegExp(
    r'<a\b[^>]*>',
    caseSensitive: false,
  ).allMatches(body)) {
    final href = _attr(m.group(0)!, 'href');
    if (href == null) continue;
    String? target;
    if (href.startsWith('./')) {
      target = href.substring(2);
    } else if (href.startsWith('/wiki/')) {
      target = href.substring(6);
    }
    if (target == null || target.isEmpty) continue;
    target = target.split('#').first.split('?').first;
    if (target.isEmpty) continue;
    try {
      target = Uri.decodeComponent(target);
    } catch (_) {}
    target = target!.replaceAll('_', ' ').trim();
    final colon = target.indexOf(':');
    if (colon > 0 &&
        _skipNamespaces.contains(target.substring(0, colon).toLowerCase())) {
      continue;
    }
    if (seenLinks.add(target.toLowerCase())) links.add(target);
  }

  final roots = <Section>[];
  var current = Section('Introduction', 1, []);
  roots.add(current);
  Section? lastTop;
  final images = <ArticleImage>[];
  final seenImages = <String>{};

  void addImage(String url, String caption) {
    if (url.isEmpty || !seenImages.add(url)) return;
    final image = ArticleImage(url, caption);
    current.images.add(image);
    images.add(image);
  }

  // Walk headings, paragraphs, list items and figures in document order.
  final token = RegExp(
    r'<(h2|h3|p|li|figure)\b[^>]*>(.*?)</\1>',
    dotAll: true,
    caseSensitive: false,
  );
  for (final m in token.allMatches(body)) {
    final kind = m.group(1)!.toLowerCase();
    final inner = m.group(2)!;
    switch (kind) {
      case 'h2':
      case 'h3':
        final title = _htmlToText(inner);
        if (title.isEmpty) break;
        final level = kind == 'h2' ? 2 : 3;
        final sec = Section(title, level, []);
        if (level == 2) {
          roots.add(sec);
          lastTop = sec;
        } else if (lastTop != null) {
          lastTop.children.add(sec);
        } else {
          roots.add(sec);
        }
        current = sec;
      case 'figure':
        final imgTag = RegExp(
          r'<img\b[^>]*>',
          caseSensitive: false,
        ).firstMatch(inner)?.group(0);
        if (imgTag == null) break;
        final width = int.tryParse(_attr(imgTag, 'width') ?? '') ?? 0;
        if (width > 0 && width < 60) break; // icon, not a photo
        final url = _pickSrcset(
          _attr(imgTag, 'srcset'),
          _attr(imgTag, 'src') ?? _attr(imgTag, 'data-src'),
        );
        final captionHtml = RegExp(
          r'<figcaption\b[^>]*>(.*?)</figcaption>',
          dotAll: true,
          caseSensitive: false,
        ).firstMatch(inner)?.group(1);
        addImage(url, captionHtml == null ? '' : _htmlToText(captionHtml));
      case 'p':
      case 'li':
        // A paragraph that only wraps an image still carries that image.
        for (final img in RegExp(
          r'<img\b[^>]*>',
          caseSensitive: false,
        ).allMatches(inner)) {
          final tag = img.group(0)!;
          final width = int.tryParse(_attr(tag, 'width') ?? '') ?? 0;
          if (width >= 120) {
            addImage(
              _pickSrcset(
                _attr(tag, 'srcset'),
                _attr(tag, 'src') ?? _attr(tag, 'data-src'),
              ),
              '',
            );
          }
        }
        final text = _htmlToText(inner);
        if (text.length < 2) break;
        current.paragraphs.add(kind == 'li' ? '• $text' : text);
    }
  }
  roots.removeWhere(
    (s) =>
        s.level == 1 &&
        s.paragraphs.isEmpty &&
        s.images.isEmpty &&
        roots.length > 1,
  );
  return MobileHtmlResult(roots, links, images);
}

class SearchHit {
  SearchHit(this.title, this.snippet);
  final String title;
  final String snippet;
}

// ---------------------------------------------------------------- storage

class Store {
  Store(this.dir);
  final Directory dir;

  static Future<Store> open() async {
    String? path;
    try {
      path = await _channel
          .invokeMethod<String>('getFilesDir')
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      path = null;
    }
    final dir = Directory(path ?? Directory.systemTemp.path);
    if (!await dir.exists()) await dir.create(recursive: true);
    return Store(dir);
  }

  File _file(String name) => File('${dir.path}/$name');

  Future<Map<String, dynamic>> readJson(String name) async {
    try {
      final f = _file(name);
      if (!await f.exists()) return {};
      final decoded = jsonDecode(await f.readAsString());
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> writeJson(String name, Map<String, dynamic> data) async {
    try {
      await _file(name).writeAsString(jsonEncode(data));
    } catch (_) {
      // Storage failure must never crash reading.
    }
  }
}

// ---------------------------------------------------------------- api

/// Central Wikipedia API configuration: hosts, headers, timeouts.
class WikiApiConfig {
  static const userAgent =
      'Wickora/1.0.2 (Android; contact: abybijo1978@gmail.com)';
  static const connectTimeout = Duration(seconds: 12);
  static const requestTimeout = Duration(seconds: 15);
  static const responseTimeout = Duration(seconds: 25);
  static const articleTimeout = Duration(seconds: 50);
  static const maxAttempts = 2;
  static String host(String lang) => '$lang.wikipedia.org';
}

/// Typed API failure carrying the HTTP status when there is one.
class WikiApiException implements Exception {
  WikiApiException(this.message, {this.statusCode, this.uri});
  final String message;
  final int? statusCode;
  final Uri? uri;
  @override
  String toString() =>
      statusCode == null ? message : '$message (HTTP $statusCode)';
}

/// One endpoint result for Settings > API diagnostics.
class ApiCheck {
  const ApiCheck(this.name, this.ok, this.detail, this.millis);
  final String name;
  final bool ok;
  final String detail;
  final int millis;
}

class _CacheEntry<T> {
  _CacheEntry(this.value, this.at);
  final T value;
  final DateTime at;
  bool fresh(Duration ttl) => DateTime.now().difference(at) < ttl;
}

class WikiApi {
  static final _client = HttpClient()
    ..connectionTimeout = WikiApiConfig.connectTimeout
    ..idleTimeout = const Duration(seconds: 30)
    ..autoUncompress = true
    ..userAgent = WikiApiConfig.userAgent;

  // In-memory caches with TTLs; feed also serves stale while refreshing.
  static final _articleCache = <String, _CacheEntry<Article>>{};
  static final _searchCache = <String, _CacheEntry<List<SearchHit>>>{};
  static final _feedCache = <String, _CacheEntry<(Article?, List<Article>)>>{};

  /// Bounded retry with backoff; retries network errors, 429 and 5xx.
  static Future<String> _getText(Uri uri, {String accept = '*/*'}) async {
    Object? lastError;
    for (var attempt = 0; attempt < WikiApiConfig.maxAttempts; attempt++) {
      try {
        final req = await _client
            .getUrl(uri)
            .timeout(WikiApiConfig.requestTimeout);
        req.followRedirects = true;
        req.maxRedirects = 5;
        req.headers.set(HttpHeaders.acceptHeader, accept);
        req.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
        req.headers.set(HttpHeaders.userAgentHeader, WikiApiConfig.userAgent);
        req.headers.set('Api-User-Agent', WikiApiConfig.userAgent);
        final res = await req.close().timeout(WikiApiConfig.responseTimeout);
        final body = await res
            .transform(utf8.decoder)
            .join()
            .timeout(WikiApiConfig.responseTimeout);
        if (res.statusCode == 404) {
          throw WikiApiException(
            'Article not found',
            statusCode: 404,
            uri: uri,
          );
        }
        if (res.statusCode != 200) {
          throw WikiApiException(
            'Wikipedia returned an error',
            statusCode: res.statusCode,
            uri: uri,
          );
        }
        return body;
      } catch (e) {
        lastError = e;
        final retryable =
            e is! WikiApiException ||
            e.statusCode == 429 ||
            (e.statusCode ?? 0) >= 500;
        if (!retryable || attempt == WikiApiConfig.maxAttempts - 1) rethrow;
        await Future<void>.delayed(
          Duration(milliseconds: attempt == 0 ? 500 : 1200),
        );
      }
    }
    throw lastError ?? WikiApiException('Could not reach Wikipedia', uri: uri);
  }

  static Future<dynamic> _getJson(Uri uri) async =>
      jsonDecode(await _getText(uri, accept: 'application/json'));

  static Uri _api(String lang, Map<String, String> params) => Uri.https(
    WikiApiConfig.host(lang),
    '/w/api.php',
    {'format': 'json', 'formatversion': '2', ...params},
  );

  static Uri _rest(String lang, String path) =>
      Uri.https(WikiApiConfig.host(lang), '/api/rest_v1/$path');

  static String _titlePath(String title) =>
      Uri.encodeComponent(title.replaceAll(' ', '_'));

  /// Ask Wikimedia for a wider thumbnail than the summary default.
  static String? _widenThumb(String? url, int width) {
    if (url == null) return null;
    return url.replaceFirstMapped(RegExp(r'/(\d+)px-'), (m) => '/${width}px-');
  }

  /// Live diagnostics for Settings > API: summary, search and feed.
  static Future<List<ApiCheck>> diagnostics(String lang) async {
    Future<ApiCheck> check(String name, Future<void> Function() run) async {
      final sw = Stopwatch()..start();
      try {
        await run();
        return ApiCheck(name, true, 'OK', sw.elapsedMilliseconds);
      } catch (e) {
        return ApiCheck(name, false, '$e', sw.elapsedMilliseconds);
      }
    }

    return Future.wait([
      check(
        'Article summary',
        () => _getJson(_rest(lang, 'page/summary/Moon')),
      ),
      check('Search', () => search(lang, 'Moon')),
      check('Home feed', () => _fetchFeed(lang)),
    ]);
  }

  static Future<List<SearchHit>> search(String lang, String query) async {
    final cacheKey = '$lang:${query.trim().toLowerCase()}';
    final cached = _searchCache[cacheKey];
    if (cached != null && cached.fresh(const Duration(minutes: 5))) {
      return cached.value;
    }
    final data = await _getJson(
      _api(lang, {
        'action': 'query',
        'list': 'search',
        'srsearch': query,
        'srlimit': '25',
        'srprop': 'snippet',
      }),
    ) as Map<String, dynamic>;
    final items = ((data['query'] as Map?)?['search'] as List?) ?? const [];
    final hits = items.map((e) {
      final m = e as Map<String, dynamic>;
      final snippet = _htmlToText(m['snippet'] as String? ?? '');
      return SearchHit(m['title'] as String, snippet);
    }).toList();
    _searchCache[cacheKey] = _CacheEntry(hits, DateTime.now());
    return hits;
  }

  /// Official Wikipedia app route: page/summary for title, short
  /// description and lead image; page/mobile-html for the full body
  /// with exact links and captioned images. Falls back to the plain
  /// extract API if mobile-html is unavailable.
  static Future<Article> article(
    String lang,
    String title, {
    void Function(Article summary)? onSummary,
  }) async {
    final cacheKey = '$lang:$title';
    final cached = _articleCache[cacheKey];
    if (cached != null && cached.fresh(const Duration(minutes: 30))) {
      return cached.value;
    }
    final article = await _fetchArticle(
      lang,
      title,
      onSummary: onSummary,
    ).timeout(WikiApiConfig.articleTimeout);
    _articleCache[cacheKey] = _CacheEntry(article, DateTime.now());
    return article;
  }

  static Future<Article> _fetchArticle(
    String lang,
    String title, {
    void Function(Article summary)? onSummary,
  }) async {
    final path = _titlePath(title);
    // Summary first so the article page shows title, description and
    // hero immediately; body follows from mobile-html.
    Map<String, dynamic>? summary;
    try {
      summary = await _getJson(
        _rest(lang, 'page/summary/$path'),
      ) as Map<String, dynamic>;
      final titles = summary['titles'] as Map<String, dynamic>?;
      onSummary?.call(
        Article(
          title:
              (titles?['normalized'] as String?) ??
              (summary['title'] as String?) ??
              title,
          lang: lang,
          description: (summary['description'] as String?) ?? '',
          extract: (summary['extract'] as String?) ?? '',
          thumbnail: _widenThumb(
            (summary['thumbnail'] as Map?)?['source'] as String?,
            1024,
          ),
        ),
      );
    } catch (_) {
      summary = null;
    }

    String? html;
    Object? htmlError;
    try {
      html = await _getText(
        _rest(lang, 'page/mobile-html/$path'),
        accept: 'text/html',
      );
    } catch (e) {
      htmlError = e;
    }

    if (html == null) {
      // Fall back to the extract route, then to the summary alone.
      try {
        return await _articleFromExtract(lang, title);
      } catch (_) {
        if (summary != null) {
          final titles = summary['titles'] as Map<String, dynamic>?;
          return Article(
            title:
                (titles?['normalized'] as String?) ??
                (summary['title'] as String?) ??
                title,
            lang: lang,
            description: (summary['description'] as String?) ?? '',
            extract: (summary['extract'] as String?) ?? '',
            thumbnail: _widenThumb(
              (summary['thumbnail'] as Map?)?['source'] as String?,
              1024,
            ),
          );
        }
        throw htmlError ?? WikiApiException('Could not reach Wikipedia');
      }
    }

    final parsed = parseMobileHtml(html);
    final titles = summary?['titles'] as Map<String, dynamic>?;
    final resolvedTitle =
        (titles?['normalized'] as String?) ??
        (summary?['title'] as String?) ??
        title;
    final description =
        (summary?['description'] as String?) ??
        ((summary?['extract'] as String?) ?? '');
    final thumb =
        _widenThumb(
          (summary?['thumbnail'] as Map?)?['source'] as String?,
          1024,
        ) ??
        (parsed.images.isNotEmpty ? parsed.images.first.url : null);

    // The hero already shows the lead image; do not repeat it inline.
    if (thumb != null) {
      final heroFile = _imageFileKey(thumb);
      for (final section in _allSections(parsed.sections)) {
        section.images.removeWhere((i) => _imageFileKey(i.url) == heroFile);
      }
      parsed.images.removeWhere((i) => _imageFileKey(i.url) == heroFile);
    }

    return Article(
      title: resolvedTitle,
      lang: lang,
      description: description,
      extract: _sectionsToExtract(parsed.sections),
      thumbnail: thumb,
      links: parsed.links,
      images: parsed.images,
      sections: parsed.sections,
    );
  }

  static Iterable<Section> _allSections(List<Section> roots) sync* {
    for (final s in roots) {
      yield s;
      yield* s.children;
    }
  }

  static String _imageFileKey(String url) {
    var name = url.split('/').last.split('?').first;
    name = name.replaceFirst(RegExp(r'^\d+px-'), '');
    return name.toLowerCase();
  }

  static String _sectionsToExtract(List<Section> roots) {
    final buf = StringBuffer();
    void write(Section s) {
      if (s.level == 2) buf.writeln('== ${s.title} ==');
      if (s.level >= 3) buf.writeln('=== ${s.title} ===');
      for (final para in s.paragraphs) {
        buf.writeln(para);
        buf.writeln();
      }
      for (final c in s.children) {
        write(c);
      }
    }

    for (final s in roots) {
      write(s);
    }
    return buf.toString().trim();
  }

  static Future<Article> _articleFromExtract(String lang, String title) async {
    final data = await _getJson(
      _api(lang, {
        'action': 'query',
        'prop': 'extracts|pageimages|description|links',
        'explaintext': '1',
        'exsectionformat': 'wiki',
        'piprop': 'thumbnail',
        'pithumbsize': '1000',
        'pllimit': 'max',
        'plnamespace': '0',
        'redirects': '1',
        'titles': title,
      }),
    ) as Map<String, dynamic>;
    final pages = ((data['query'] as Map?)?['pages'] as List?) ?? const [];
    if (pages.isEmpty) throw const HttpException('Article not found');
    final p = pages.first as Map<String, dynamic>;
    if (p['missing'] == true) throw const HttpException('Article not found');
    final links = ((p['links'] as List?) ?? const [])
        .map((e) => (e as Map)['title'] as String)
        .toList();
    return Article(
      title: p['title'] as String,
      lang: lang,
      description: (p['description'] as String?) ?? '',
      extract: (p['extract'] as String?) ?? '',
      thumbnail: (p['thumbnail'] as Map?)?['source'] as String?,
      links: links,
    );
  }

  static Future<String> randomTitle(String lang) async {
    try {
      final data = await _getJson(
        _rest(lang, 'page/random/summary'),
      ) as Map<String, dynamic>;
      final titles = data['titles'] as Map<String, dynamic>?;
      final title =
          (titles?['normalized'] as String?) ?? (data['title'] as String?);
      if (title != null && title.isNotEmpty) return title;
      throw const HttpException('No random article');
    } catch (_) {
      final data = await _getJson(
        _api(lang, {
          'action': 'query',
          'list': 'random',
          'rnnamespace': '0',
          'rnlimit': '1',
        }),
      ) as Map<String, dynamic>;
      final items = ((data['query'] as Map?)?['random'] as List?) ?? const [];
      if (items.isEmpty) throw const HttpException('No random article');
      return (items.first as Map)['title'] as String;
    }
  }

  /// Featured + most-read from the REST feed. Returns (featured, mostRead).
  static Future<(Article?, List<Article>)> feed(String lang) async {
    final cached = _feedCache[lang];
    if (cached != null && cached.fresh(const Duration(minutes: 15))) {
      return cached.value;
    }
    if (cached != null) {
      // Stale-while-revalidate: show the old feed now, refresh behind.
      unawaited(_fetchFeed(lang).catchError((_) => cached.value));
      return cached.value;
    }
    return _fetchFeed(lang);
  }

  static Future<(Article?, List<Article>)> _fetchFeed(String lang) async {
    final now = DateTime.now().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    final uri = _rest(
      lang,
      'feed/featured/${now.year}/${two(now.month)}/${two(now.day)}',
    );
    final data = await _getJson(uri) as Map<String, dynamic>;
    Article? featured;
    final tfa = data['tfa'] as Map<String, dynamic>?;
    if (tfa != null) {
      featured = Article(
        title: (tfa['normalizedtitle'] ?? tfa['title']) as String,
        lang: lang,
        description: (tfa['description'] as String?) ?? '',
        extract: (tfa['extract'] as String?) ?? '',
        thumbnail: _widenThumb(
          (tfa['thumbnail'] as Map?)?['source'] as String?,
          1024,
        ),
      );
    }
    final most = <Article>[];
    final articles =
        ((data['mostread'] as Map?)?['articles'] as List?) ?? const [];
    for (final e in articles.take(8)) {
      final m = e as Map<String, dynamic>;
      most.add(
        Article(
          title: (m['normalizedtitle'] ?? m['title']) as String,
          lang: lang,
          description: (m['description'] as String?) ?? '',
          thumbnail: (m['thumbnail'] as Map?)?['source'] as String?,
        ),
      );
    }
    final result = (featured, most);
    _feedCache[lang] = _CacheEntry(result, DateTime.now());
    return result;
  }
}

// ---------------------------------------------------------------- theme

enum ReadingTheme { light, sepia, dark }

class Palette {
  const Palette(
    this.bg,
    this.ink,
    this.muted,
    this.faint,
    this.pill,
    this.onPill,
    this.greyPill,
    this.highlight,
  );
  final Color bg, ink, muted, faint, pill, onPill, greyPill, highlight;

  static const light = Palette(
    Color(0xFFFFFFFF),
    Color(0xFF121212),
    Color(0xFF6E6E6E),
    Color(0xFFE7E7E7),
    Color(0xFF0A0A0A),
    Color(0xFFFFFFFF),
    Color(0xFFF0F0F0),
    Color(0xFFF3F3F3),
  );
  static const sepia = Palette(
    Color(0xFFF7F0DF),
    Color(0xFF2B2118),
    Color(0xFF7A6A55),
    Color(0xFFE4D7BE),
    Color(0xFF2B2118),
    Color(0xFFF7F0DF),
    Color(0xFFEDE2CB),
    Color(0xFFEFE5CF),
  );
  static const dark = Palette(
    Color(0xFF101012),
    Color(0xFFF2F2F0),
    Color(0xFF9A9A98),
    Color(0xFF2A2A2E),
    Color(0xFFF2F2F0),
    Color(0xFF101012),
    Color(0xFF232327),
    Color(0xFF1D1D21),
  );

  static Palette of(ReadingTheme t) => switch (t) {
    ReadingTheme.light => light,
    ReadingTheme.sepia => sepia,
    ReadingTheme.dark => dark,
  };
}

const _serif = 'WickoraSerif';
const _serifFallback = ['WickoraSerifMl'];
const _sansFallback = ['WickoraSansMl'];

// ---------------------------------------------------------------- app

class WickoraApp extends StatefulWidget {
  const WickoraApp({super.key, this.debugInitialRecent});

  /// Test seam: seeds recent titles (may be an unmodifiable list,
  /// which must never break article navigation).
  final List<String>? debugInitialRecent;
  @override
  State<WickoraApp> createState() => _WickoraAppState();
}

class _WickoraAppState extends State<WickoraApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  Store? _store;
  ReadingTheme _theme = ReadingTheme.light;
  double _textScale = 1.0;
  String _lang = 'en';
  String _pdfQuality = 'standard'; // standard | high
  List<Article> _saved = [];
  List<String> _recent = [];
  int _tab = 0;

  Palette get pal => Palette.of(_theme);

  @override
  void initState() {
    super.initState();
    if (widget.debugInitialRecent != null) {
      _recent = List<String>.of(widget.debugInitialRecent!);
    }
    _boot();
  }

  Future<void> _boot() async {
    final store = await Store.open();
    final settings = await store.readJson('settings.json');
    final saved = await store.readJson('saved.json');
    final recent = await store.readJson('recent.json');
    if (!mounted) return;
    setState(() {
      _store = store;
      _theme = ReadingTheme.values.firstWhere(
        (t) => t.name == settings['theme'],
        orElse: () => ReadingTheme.light,
      );
      _textScale = (settings['textScale'] as num?)?.toDouble() ?? 1.0;
      _lang = (settings['lang'] as String?) ?? 'en';
      _pdfQuality = (settings['pdfQuality'] as String?) ?? 'standard';
      _saved = List<Article>.of(
        ((saved['articles'] as List?) ?? const []).map(
          (e) => Article.fromJson(e as Map<String, dynamic>),
        ),
      );
      // Mutable copy: _noteRecent removes/inserts. A cast of the
      // const empty list is unmodifiable and threw on every tap.
      _recent = List<String>.of(
        widget.debugInitialRecent ??
            ((recent['titles'] as List?) ?? const []).cast<String>(),
      );
    });
  }

  Future<void> _persistSettings() =>
      _store?.writeJson('settings.json', {
        'theme': _theme.name,
        'textScale': _textScale,
        'lang': _lang,
        'pdfQuality': _pdfQuality,
      }) ??
      Future.value();

  Future<void> _persistSaved() =>
      _store?.writeJson('saved.json', {
        'articles': _saved.map((a) => a.toJson()).toList(),
      }) ??
      Future.value();

  bool isSaved(Article a) => _saved.any((s) => s.key == a.key);

  void toggleSaved(Article a) {
    setState(() {
      if (isSaved(a)) {
        _saved.removeWhere((s) => s.key == a.key);
      } else {
        _saved.insert(
          0,
          a.copyWith(savedAt: DateTime.now().millisecondsSinceEpoch),
        );
      }
    });
    _persistSaved();
  }

  void _noteRecent(String title) {
    try {
      setState(() {
        _recent = List<String>.of(_recent)
          ..remove(title)
          ..insert(0, title);
        if (_recent.length > 12) _recent = _recent.sublist(0, 12);
      });
      _store?.writeJson('recent.json', {'titles': _recent});
    } catch (_) {
      // Recent-history bookkeeping must never block navigation.
    }
  }

  void openArticle(String title, {String? lang, Article? offline}) {
    // Push first via the navigator key; bookkeeping after, so a
    // storage/history failure can never swallow the tap.
    _navigatorKey.currentState?.push(
      MaterialPageRoute(
        builder: (_) => ArticlePage(
          title: title,
          lang: lang ?? _lang,
          offline: offline,
          pal: pal,
          textScale: _textScale,
          pdfQuality: _pdfQuality,
          isSaved: isSaved,
          onToggleSaved: toggleSaved,
          onOpen: openArticle,
          onLanguage: () => setState(() {
            _lang = _lang == 'en' ? 'ml' : 'en';
            _persistSettings();
          }),
          onAppearance: () => setState(() => _tab = 3),
        ),
      ),
    );
    _noteRecent(title);
  }

  @override
  Widget build(BuildContext context) {
    final p = pal;
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'Wickora',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        scaffoldBackgroundColor: p.bg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: p.ink,
          brightness: _theme == ReadingTheme.dark
              ? Brightness.dark
              : Brightness.light,
          surface: p.bg,
        ),
        fontFamilyFallback: _sansFallback,
        splashColor: p.highlight,
        highlightColor: p.highlight,
        focusColor: p.highlight,
        hoverColor: p.highlight,
        useMaterial3: true,
      ),
      home: Builder(
        builder: (context) {
          final pages = [
            HomePage(pal: p, lang: _lang, recent: _recent, onOpen: openArticle),
            SearchPage(pal: p, lang: _lang, onOpen: openArticle),
            SavedPage(
              pal: p,
              saved: _saved,
              onOpen: (a) => openArticle(a.title, lang: a.lang, offline: a),
              onRemove: toggleSaved,
            ),
            SettingsPage(
              pal: p,
              theme: _theme,
              textScale: _textScale,
              lang: _lang,
              onTheme: (t) => setState(() {
                _theme = t;
                _persistSettings();
              }),
              onTextScale: (v) => setState(() {
                _textScale = v;
                _persistSettings();
              }),
              onLang: (l) => setState(() {
                _lang = l;
                _persistSettings();
              }),
              pdfQuality: _pdfQuality,
              onPdfQuality: (q) => setState(() {
                _pdfQuality = q;
                _persistSettings();
              }),
            ),
          ];
          return Scaffold(
            body: SafeArea(child: pages[_tab]),
            bottomNavigationBar: _WordNav(
              pal: p,
              index: _tab,
              labels: const ['Home', 'Search', 'Saved', 'Settings'],
              onTap: (i) => setState(() => _tab = i),
            ),
          );
        },
      ),
    );
  }
}

class _WordNav extends StatelessWidget {
  const _WordNav({
    required this.pal,
    required this.index,
    required this.labels,
    required this.onTap,
  });
  final Palette pal;
  final int index;
  final List<String> labels;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: pal.bg,
        border: Border(top: BorderSide(color: pal.faint)),
      ),
      padding: const EdgeInsets.only(top: 10, bottom: 18),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: InkWell(
                onTap: () => onTap(i),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i == index ? pal.ink : Colors.transparent,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      labels[i],
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: i == index
                            ? FontWeight.w700
                            : FontWeight.w400,
                        color: i == index ? pal.ink : pal.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

Widget _pageHeader(Palette pal, String title, String sub) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(24, 28, 24, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontFamily: _serif,
            fontFamilyFallback: _serifFallback,
            fontSize: 40,
            fontWeight: FontWeight.w700,
            color: pal.ink,
          ),
        ),
        const SizedBox(height: 4),
        Text(sub, style: TextStyle(fontSize: 15, color: pal.muted)),
        const SizedBox(height: 18),
        Divider(color: pal.ink, thickness: 1.6, height: 1),
      ],
    ),
  );
}

Widget _wordButton(
  Palette pal,
  String label,
  VoidCallback onTap, {
  bool filled = true,
}) {
  return Material(
    color: filled ? pal.pill : Colors.transparent,
    shape: StadiumBorder(
      side: filled ? BorderSide.none : BorderSide(color: pal.ink, width: 1.4),
    ),
    child: InkWell(
      customBorder: const StadiumBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: filled ? pal.onPill : pal.ink,
          ),
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------- home

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.pal,
    required this.lang,
    required this.recent,
    required this.onOpen,
  });
  final Palette pal;
  final String lang;
  final List<String> recent;
  final ValueChanged<String> onOpen;
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Article? _featured;
  List<Article> _most = [];
  String? _error;
  bool _loading = true;

  // Inline search: results appear on Home itself.
  final _searchController = TextEditingController();
  Timer? _searchDebounce;
  List<SearchHit> _hits = [];
  bool _searching = false;
  String? _searchError;

  bool get _hasQuery => _searchController.text.trim().isNotEmpty;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String q) {
    _searchDebounce?.cancel();
    setState(() {});
    if (q.trim().isEmpty) {
      setState(() {
        _hits = [];
        _searchError = null;
        _searching = false;
      });
      return;
    }
    _searchDebounce = Timer(
      const Duration(milliseconds: 350),
      () => _runSearch(q),
    );
  }

  Future<void> _runSearch(String q) async {
    if (q.trim().isEmpty) return;
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final hits = await WikiApi.search(widget.lang, q.trim());
      if (!mounted) return;
      setState(() {
        _hits = hits;
        _searching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searchError = 'Search could not reach Wikipedia. $e';
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(HomePage old) {
    super.didUpdateWidget(old);
    if (old.lang != widget.lang) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (featured, most) = await WikiApi.feed(widget.lang);
      if (!mounted) return;
      setState(() {
        _featured = featured;
        _most = most;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not reach Wikipedia. Check your connection.\n$e';
      });
    }
  }

  Future<void> _random() async {
    try {
      final title = await WikiApi.randomTitle(widget.lang);
      if (mounted) widget.onOpen(title);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not reach Wikipedia. $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    return ListView(
      children: [
        _pageHeader(pal, 'Wickora', 'Wikipedia, made calm to read.'),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
          child: Container(
            height: 56,
            padding: const EdgeInsets.only(left: 22, right: 6),
            decoration: BoxDecoration(
              color: pal.greyPill,
              borderRadius: BorderRadius.circular(28),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    textInputAction: TextInputAction.search,
                    onChanged: _onSearchChanged,
                    onSubmitted: _runSearch,
                    style: TextStyle(fontSize: 17, color: pal.ink),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      hintText: 'Search Wikipedia',
                      hintStyle: TextStyle(color: pal.muted),
                    ),
                  ),
                ),
                if (_hasQuery)
                  _wordButton(pal, 'Clear', () {
                    _searchController.clear();
                    _onSearchChanged('');
                  }, filled: false),
                _wordButton(
                  pal,
                  'Search',
                  () => _runSearch(_searchController.text),
                ),
              ],
            ),
          ),
        ),
        if (_hasQuery) ...[
          if (_searching)
            Padding(
              padding: const EdgeInsets.only(top: 18),
              child: LinearProgressIndicator(color: pal.ink),
            ),
          if (_searchError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
              child: Text(
                _searchError!,
                style: TextStyle(fontSize: 15, color: pal.ink),
              ),
            ),
          if (!_searching && _searchError == null && _hits.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
              child: Text(
                'No results yet. Keep typing or tap Search.',
                style: TextStyle(fontSize: 15, color: pal.muted),
              ),
            ),
          for (final hit in _hits)
            _ArticleRow(
              pal: pal,
              title: hit.title,
              note: hit.snippet,
              onTap: () => widget.onOpen(hit.title),
            ),
          const SizedBox(height: 12),
        ],
        if (_loading)
          Padding(
            padding: const EdgeInsets.only(top: 64),
            child: Center(child: CircularProgressIndicator(color: pal.ink)),
          )
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_error!, style: TextStyle(fontSize: 16, color: pal.ink)),
                const SizedBox(height: 16),
                _wordButton(pal, 'Try again', _load),
              ],
            ),
          )
        else ...[
          if (_featured != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 30, 24, 12),
              child: Text(
                'FEATURED ARTICLE',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                  color: pal.muted,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Material(
                color: pal.highlight,
                borderRadius: BorderRadius.circular(24),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => widget.onOpen(_featured!.title),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_featured!.thumbnail != null)
                        Image.network(
                          _featured!.thumbnail!,
                          height: 190,
                          width: double.infinity,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                        ),
                      Padding(
                        padding: const EdgeInsets.all(22),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _featured!.title,
                              style: TextStyle(
                                fontFamily: _serif,
                                fontFamilyFallback: _serifFallback,
                                fontSize: 34,
                                fontWeight: FontWeight.w700,
                                color: pal.ink,
                              ),
                            ),
                            if (_featured!.description.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                _featured!.description,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: pal.muted,
                                ),
                              ),
                            ],
                            if (_featured!.extract.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Text(
                                _featured!.extract,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16,
                                  height: 1.45,
                                  color: pal.ink,
                                ),
                              ),
                            ],
                            const SizedBox(height: 18),
                            _wordButton(
                              pal,
                              'Read article',
                              () => widget.onOpen(_featured!.title),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          if (_most.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 34, 24, 6),
              child: Text(
                'MOST READ TODAY',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                  color: pal.muted,
                ),
              ),
            ),
            for (final a in _most)
              _ArticleRow(
                pal: pal,
                title: a.title,
                note: a.description,
                thumbnail: a.thumbnail,
                onTap: () => widget.onOpen(a.title),
              ),
          ],
        ],
        if (widget.recent.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 30, 24, 6),
            child: Text(
              'RECENTLY READ',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.4,
                color: pal.muted,
              ),
            ),
          ),
          for (final t in widget.recent.take(5))
            _ArticleRow(
              pal: pal,
              title: t,
              note: '',
              onTap: () => widget.onOpen(t),
            ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 36),
          child: Align(
            alignment: Alignment.centerLeft,
            child: _wordButton(pal, 'Random article', _random, filled: false),
          ),
        ),
      ],
    );
  }
}

class _ArticleRow extends StatelessWidget {
  const _ArticleRow({
    required this.pal,
    required this.title,
    required this.note,
    this.thumbnail,
    required this.onTap,
  });
  final Palette pal;
  final String title;
  final String note;
  final String? thumbnail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: pal.highlight,
        highlightColor: pal.highlight,
        child: Container(
          constraints: const BoxConstraints(minHeight: 64),
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 14),
          child: Row(
            children: [
              if (thumbnail != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(
                    thumbnail!,
                    width: 56,
                    height: 56,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox(width: 56),
                  ),
                ),
                const SizedBox(width: 16),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontFamily: _serif,
                        fontFamilyFallback: _serifFallback,
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        color: pal.ink,
                      ),
                    ),
                    if (note.isNotEmpty)
                      Text(
                        note,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: pal.muted),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- search

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.pal,
    required this.lang,
    required this.onOpen,
  });
  final Palette pal;
  final String lang;
  final ValueChanged<String> onOpen;
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  Timer? _debounce;
  List<SearchHit> _hits = [];
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() => _hits = []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _run(q));
  }

  Future<void> _run(String q) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final hits = await WikiApi.search(widget.lang, q.trim());
      if (!mounted) return;
      setState(() {
        _hits = hits;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Search could not reach Wikipedia. $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _pageHeader(
          pal,
          'Search',
          widget.lang == 'ml' ? 'Malayalam Wikipedia' : 'English Wikipedia',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 8),
          child: Container(
            height: 56,
            padding: const EdgeInsets.only(left: 22, right: 6),
            decoration: BoxDecoration(
              color: pal.greyPill,
              borderRadius: BorderRadius.circular(28),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    autofocus: false,
                    textInputAction: TextInputAction.search,
                    onChanged: _onChanged,
                    onSubmitted: _run,
                    style: TextStyle(fontSize: 17, color: pal.ink),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      hintText: 'Search Wikipedia',
                      hintStyle: TextStyle(color: pal.muted),
                    ),
                  ),
                ),
                _wordButton(pal, 'Search', () => _run(_controller.text)),
              ],
            ),
          ),
        ),
        if (_loading) LinearProgressIndicator(color: pal.ink),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(_error!, style: TextStyle(color: pal.ink)),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: _hits.length,
            itemBuilder: (_, i) => _ArticleRow(
              pal: pal,
              title: _hits[i].title,
              note: _hits[i].snippet,
              onTap: () => widget.onOpen(_hits[i].title),
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- saved

class SavedPage extends StatelessWidget {
  const SavedPage({
    super.key,
    required this.pal,
    required this.saved,
    required this.onOpen,
    required this.onRemove,
  });
  final Palette pal;
  final List<Article> saved;
  final ValueChanged<Article> onOpen;
  final ValueChanged<Article> onRemove;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        _pageHeader(pal, 'Saved', 'Kept on this phone. Read offline.'),
        if (saved.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
            child: Text(
              'Nothing saved yet. Open an article and tap Save.',
              style: TextStyle(fontSize: 16, height: 1.45, color: pal.muted),
            ),
          ),
        for (final a in saved)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () => onOpen(a),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          a.title,
                          style: TextStyle(
                            fontFamily: _serif,
                            fontFamilyFallback: _serifFallback,
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: pal.ink,
                          ),
                        ),
                        Text(
                          a.lang == 'ml' ? 'Malayalam' : 'English',
                          style: TextStyle(fontSize: 14, color: pal.muted),
                        ),
                      ],
                    ),
                  ),
                ),
                InkWell(
                  onTap: () => onRemove(a),
                  child: Text(
                    'Remove',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: pal.ink,
                      decoration: TextDecoration.underline,
                      decorationColor: pal.muted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 36),
      ],
    );
  }
}

// ---------------------------------------------------------------- settings

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.pal,
    required this.theme,
    required this.textScale,
    required this.lang,
    required this.onTheme,
    required this.onTextScale,
    required this.onLang,
    required this.pdfQuality,
    required this.onPdfQuality,
  });
  final Palette pal;
  final ReadingTheme theme;
  final double textScale;
  final String lang;
  final ValueChanged<ReadingTheme> onTheme;
  final ValueChanged<double> onTextScale;
  final ValueChanged<String> onLang;

  /// standard | high — image width used in downloaded PDFs.
  final String pdfQuality;
  final ValueChanged<String> onPdfQuality;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String _storageStatus = 'Checking…';
  bool _testingApi = false;
  List<ApiCheck> _apiChecks = const [];

  Palette get pal => widget.pal;
  ReadingTheme get theme => widget.theme;
  double get textScale => widget.textScale;
  String get lang => widget.lang;
  ValueChanged<ReadingTheme> get onTheme => widget.onTheme;
  ValueChanged<double> get onTextScale => widget.onTextScale;
  ValueChanged<String> get onLang => widget.onLang;

  @override
  void initState() {
    super.initState();
    _refreshStorageStatus();
  }

  String _statusText(String? status) => switch (status) {
    'granted' => 'Storage permission granted.',
    'not_needed' =>
      'No permission needed on this Android version — PDFs save '
          'through the system Downloads folder.',
    'denied' => 'Storage permission denied. PDFs may not save.',
    _ => 'Storage status unknown.',
  };

  Future<void> _refreshStorageStatus() async {
    try {
      final status = await _channel.invokeMethod<String>(
        'storagePermissionStatus',
      );
      if (mounted) setState(() => _storageStatus = _statusText(status));
    } catch (_) {
      if (mounted) {
        setState(
          () => _storageStatus =
              'PDFs save to Downloads/Wickora through the system '
              'Downloads folder.',
        );
      }
    }
  }

  Future<void> _testApi() async {
    setState(() {
      _testingApi = true;
      _apiChecks = const [];
    });
    final checks = await WikiApi.diagnostics(lang);
    if (mounted) {
      setState(() {
        _testingApi = false;
        _apiChecks = checks;
      });
    }
  }

  Future<void> _requestStorage() async {
    String? status;
    try {
      status = await _channel.invokeMethod<String>('requestStoragePermission');
    } catch (_) {
      status = null;
    }
    if (!mounted) return;
    setState(() => _storageStatus = _statusText(status));
    // Never silent: always explain the result, with next actions.
    final explanation = switch (status) {
      'not_needed' =>
        'This Android version grants Wickora access to '
            'Downloads/Wickora automatically, so there is no '
            'permission popup to show. PDFs save there directly.',
      'granted' =>
        'Storage permission is granted. PDFs save to '
            'Downloads/Wickora.',
      'denied' =>
        'Storage permission was denied. You can grant it in '
            'app settings, or test the download folder below.',
      _ =>
        'Storage status could not be read here. You can open '
            'app settings or test the download folder below.',
    };
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: pal.bg,
        title: Text(
          'Storage permission',
          style: TextStyle(color: pal.ink, fontWeight: FontWeight.w700),
        ),
        content: Text(
          explanation,
          style: TextStyle(color: pal.ink, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              await _testDownloadFolder();
            },
            child: Text(
              'Test download folder',
              style: TextStyle(color: pal.ink, fontWeight: FontWeight.w700),
            ),
          ),
          TextButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              try {
                await _channel.invokeMethod('openAppSettings');
              } catch (_) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Could not open app settings.'),
                    ),
                  );
                }
              }
            },
            child: Text(
              'Open app settings',
              style: TextStyle(color: pal.ink, fontWeight: FontWeight.w700),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('Close', style: TextStyle(color: pal.muted)),
          ),
        ],
      ),
    );
  }

  Future<void> _testDownloadFolder() async {
    try {
      final name = await _channel.invokeMethod<String>('testDownloadFolder');
      if (mounted) {
        setState(
          () => _storageStatus =
              'Download folder works: wrote $name to Downloads/Wickora.',
        );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download folder works: $name saved.')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _storageStatus = 'Download folder test failed. $e');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download folder test failed. $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget label(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 30, 24, 14),
      child: Text(
        t,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.4,
          color: pal.muted,
        ),
      ),
    );
    return ListView(
      children: [
        _pageHeader(pal, 'Settings', 'Reading, your way.'),
        label('THEME'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Wrap(
            spacing: 12,
            children: [
              _wordButton(
                pal,
                'Light',
                () => onTheme(ReadingTheme.light),
                filled: theme == ReadingTheme.light,
              ),
              _wordButton(
                pal,
                'Sepia',
                () => onTheme(ReadingTheme.sepia),
                filled: theme == ReadingTheme.sepia,
              ),
              _wordButton(
                pal,
                'Dark',
                () => onTheme(ReadingTheme.dark),
                filled: theme == ReadingTheme.dark,
              ),
            ],
          ),
        ),
        label('TEXT SIZE'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            children: [
              Text('A', style: TextStyle(fontSize: 15, color: pal.ink)),
              Expanded(
                child: Slider(
                  value: textScale,
                  min: 0.85,
                  max: 1.35,
                  divisions: 10,
                  activeColor: pal.ink,
                  onChanged: onTextScale,
                ),
              ),
              Text(
                'A',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: pal.ink,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
          child: Text(
            'The Moon is the only natural satellite of Earth.',
            style: TextStyle(
              fontSize: 18 * textScale,
              height: 1.5,
              color: pal.ink,
            ),
          ),
        ),
        label('LANGUAGE'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Wrap(
            spacing: 12,
            children: [
              _wordButton(
                pal,
                'English',
                () => onLang('en'),
                filled: lang == 'en',
              ),
              _wordButton(
                pal,
                'Malayalam',
                () => onLang('ml'),
                filled: lang == 'ml',
              ),
            ],
          ),
        ),
        label('DOWNLOADS'),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
          child: Text(
            'PDF image quality',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: pal.ink,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Wrap(
            spacing: 12,
            children: [
              _wordButton(
                pal,
                'Standard',
                () => widget.onPdfQuality('standard'),
                filled: widget.pdfQuality == 'standard',
              ),
              _wordButton(
                pal,
                'High',
                () => widget.onPdfQuality('high'),
                filled: widget.pdfQuality == 'high',
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          child: Text(
            widget.pdfQuality == 'high'
                ? 'High uses wider images in PDFs. Bigger files, '
                      'sharper print.'
                : 'Standard keeps PDF files smaller with clear images.',
            style: TextStyle(fontSize: 15, height: 1.45, color: pal.muted),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
          child: Text(
            'Download location: Downloads/Wickora',
            style: TextStyle(fontSize: 16, color: pal.ink),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Storage permission',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: pal.ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _storageStatus,
                style: TextStyle(fontSize: 15, height: 1.45, color: pal.muted),
              ),
              const SizedBox(height: 14),
              _wordButton(
                pal,
                'Request storage permission',
                _requestStorage,
                filled: false,
              ),
            ],
          ),
        ),
        label('API'),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
          child: Text(
            'Live data comes from ${WikiApiConfig.host(lang)} '
            '(official Wikipedia API).',
            style: TextStyle(fontSize: 15, height: 1.45, color: pal.muted),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Align(
            alignment: Alignment.centerLeft,
            child: _wordButton(
              pal,
              _testingApi ? 'Testing…' : 'Test Wikipedia connection',
              _testingApi ? () {} : _testApi,
              filled: false,
            ),
          ),
        ),
        for (final check in _apiChecks)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
            child: Text(
              '${check.ok ? '✓' : '✗'} ${check.name}: ${check.detail} '
              '(${check.millis} ms)',
              style: TextStyle(fontSize: 15, height: 1.45, color: pal.ink),
            ),
          ),
        label('ABOUT'),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 40),
          child: Text(
            'Wickora is an independent reader, not affiliated with '
            'Wikipedia or the Wikimedia Foundation. Article content '
            'comes from Wikipedia and is available under CC BY-SA.\n\n'
            'Design inspired by Mahsa Nasiri\'s Wikipedia redesign '
            'concept. Built by Aby Bijo.',
            style: TextStyle(fontSize: 15, height: 1.55, color: pal.muted),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- article

typedef OpenArticle = void Function(String, {String? lang, Article? offline});

class ArticlePage extends StatefulWidget {
  const ArticlePage({
    super.key,
    required this.title,
    required this.lang,
    this.offline,
    required this.pal,
    required this.textScale,
    this.pdfQuality = 'standard',
    required this.isSaved,
    required this.onToggleSaved,
    required this.onOpen,
    required this.onLanguage,
    required this.onAppearance,
    this.debugStayLoading = false,
  });

  /// Test seam: render the dedicated loading page without fetching.
  final bool debugStayLoading;
  final String title;
  final String lang;
  final Article? offline;
  final Palette pal;
  final double textScale;

  /// standard | high — from Settings > Downloads.
  final String pdfQuality;
  final bool Function(Article) isSaved;
  final ValueChanged<Article> onToggleSaved;
  final OpenArticle onOpen;
  final VoidCallback onLanguage;
  final VoidCallback onAppearance;
  @override
  State<ArticlePage> createState() => _ArticlePageState();
}

class _ArticlePageState extends State<ArticlePage> {
  Article? _article;
  List<Section> _sections = [];
  bool _savingPdf = false;
  String? _error;
  final _scroll = ScrollController();
  final Map<String, GlobalKey> _keys = {};
  String _current = 'Introduction';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_trackCurrent);
    if (widget.offline != null && widget.offline!.extract.isNotEmpty) {
      _setArticle(widget.offline!);
    } else if (!widget.debugStayLoading) {
      _load();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _setArticle(Article a) {
    _article = a;
    _sections = a.sections.isNotEmpty ? a.sections : parseSections(a.extract);
    _keys.clear();
    for (final s in _sections) {
      _keys[s.title] = GlobalKey();
      for (final c in s.children) {
        _keys[c.title] = GlobalKey();
      }
    }
    if (_sections.isNotEmpty) _current = _sections.first.title;
  }

  Future<void> _load() async {
    try {
      final a = await WikiApi.article(
        widget.lang,
        widget.title,
        onSummary: (summary) {
          if (mounted && _article == null) {
            setState(() => _setArticle(summary));
          }
        },
      ).timeout(WikiApiConfig.articleTimeout);
      if (!mounted) return;
      setState(() => _setArticle(a));
    } catch (e) {
      if (!mounted) return;
      if (widget.offline != null &&
          (widget.offline!.extract.isNotEmpty ||
              widget.offline!.sections.isNotEmpty)) {
        setState(() => _setArticle(widget.offline!));
      } else {
        setState(
          () => _error =
              'Could not load this article. Check your connection.\n\n$e',
        );
      }
    }
  }

  void _trackCurrent() {
    String? found;
    for (final s in _sections) {
      final ctx = _keys[s.title]?.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final y = box.localToGlobal(Offset.zero).dy;
      if (y < 320) found = s.title;
    }
    if (found != null && found != _current && mounted) {
      setState(() => _current = found!);
    }
  }

  void _jumpTo(String title) {
    final ctx = _keys[title]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
        alignment: 0.04,
      );
      setState(() => _current = title);
    }
  }

  Future<void> _platform(String method, [Map<String, dynamic>? args]) async {
    try {
      await _channel.invokeMethod(method, args);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('That action is not available.')),
        );
      }
    }
  }

  /// Download the full article as a clean A4 PDF: every section
  /// expanded, lead image at reading quality, no watermark.
  Future<void> _downloadPdf() async {
    final a = _article;
    if (a == null || _savingPdf) return;
    setState(() => _savingPdf = true);
    final sections = <Map<String, dynamic>>[];
    final imageWidth = widget.pdfQuality == 'high' ? 1600 : 800;
    String sized(String url) => url.replaceFirstMapped(
      RegExp(r'/(\d+)px-'),
      (m) => '/${imageWidth}px-',
    );
    void add(Section s) {
      sections.add({
        'heading': s.level > 1 ? s.title : '',
        'level': s.level,
        'paragraphs': s.paragraphs,
        'images': [
          for (final image in s.images)
            {'url': sized(image.url), 'caption': image.caption},
        ],
      });
      for (final c in s.children) {
        add(c);
      }
    }

    for (final s in _sections) {
      add(s);
    }
    try {
      final name = await _channel.invokeMethod<String>('savePdf', {
        'title': a.title,
        'description': a.description,
        'sourceUrl': a.url,
        'imageUrl': a.thumbnail == null ? '' : sized(a.thumbnail!),
        'imageWidth': imageWidth,
        'sections': sections,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('PDF saved to Downloads/Wickora: $name')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the PDF.')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingPdf = false);
    }
  }

  void _showContents() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ContentsSheet(
        pal: widget.pal,
        article: _article!,
        sections: _sections,
        current: _current,
        onJump: (t) {
          Navigator.of(context).pop();
          Future.delayed(const Duration(milliseconds: 120), () => _jumpTo(t));
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    if (_error != null) {
      return Scaffold(
        backgroundColor: pal.bg,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _wordButton(
                  pal,
                  'Back',
                  () => Navigator.of(context).pop(),
                  filled: false,
                ),
                const SizedBox(height: 40),
                Text(
                  widget.title,
                  style: TextStyle(
                    fontFamily: _serif,
                    fontFamilyFallback: _serifFallback,
                    fontSize: 34,
                    fontWeight: FontWeight.w700,
                    color: pal.ink,
                  ),
                ),
                const SizedBox(height: 16),
                Text(_error!, style: TextStyle(fontSize: 17, color: pal.ink)),
                const SizedBox(height: 18),
                _wordButton(pal, 'Try again', () {
                  setState(() => _error = null);
                  _load();
                }),
              ],
            ),
          ),
        ),
      );
    }
    if (_article == null) {
      return Scaffold(
        backgroundColor: pal.bg,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _wordButton(
                  pal,
                  'Back',
                  () => Navigator.of(context).pop(),
                  filled: false,
                ),
                const SizedBox(height: 48),
                Text(
                  widget.title,
                  style: TextStyle(
                    fontFamily: _serif,
                    fontFamilyFallback: _serifFallback,
                    fontSize: 40,
                    height: 1.1,
                    fontWeight: FontWeight.w700,
                    color: pal.ink,
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        color: pal.ink,
                        strokeWidth: 2.4,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Text(
                      'Loading article…',
                      style: TextStyle(fontSize: 16, color: pal.muted),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    final a = _article!;
    final saved = widget.isSaved(a);
    final heroHeight = MediaQuery.of(context).size.height * 0.38;
    return Scaffold(
      backgroundColor: pal.bg,
      body: Stack(
        children: [
          CustomScrollView(
            controller: _scroll,
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Lead image full-bleed to the top, fading into the page.
                    if (a.thumbnail != null)
                      SizedBox(
                        height: heroHeight,
                        width: double.infinity,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.network(
                              a.thumbnail!,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  Container(color: pal.greyPill),
                            ),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.black.withValues(alpha: 0.35),
                                    Colors.transparent,
                                    pal.bg,
                                  ],
                                  stops: const [0, 0.45, 1],
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      SizedBox(height: MediaQuery.of(context).padding.top + 84),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  a.title,
                                  style: TextStyle(
                                    fontFamily: _serif,
                                    fontFamilyFallback: _serifFallback,
                                    fontSize: 44,
                                    height: 1.08,
                                    fontWeight: FontWeight.w700,
                                    color: pal.ink,
                                  ),
                                ),
                                if (a.description.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    a.description,
                                    style: TextStyle(
                                      fontSize: 16,
                                      color: pal.muted,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 14),
                          // Edit gets its own place beside the title.
                          Tooltip(
                            message: 'Edit on Wikipedia',
                            child: Material(
                              color: pal.greyPill,
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: () => _platform('openUrl', {
                                  'url':
                                      'https://${a.lang}.wikipedia.org/w/index.php?title=${Uri.encodeComponent(a.title.replaceAll(' ', '_'))}&action=edit',
                                }),
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Icon(
                                    Icons.edit_outlined,
                                    size: 20,
                                    color: pal.ink,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Material(
                      color: pal.ink,
                      borderRadius: BorderRadius.circular(999),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: _savingPdf ? null : _downloadPdf,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 11,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.download_outlined,
                                size: 18,
                                color: pal.bg,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                _savingPdf ? 'Preparing PDF…' : 'Download PDF',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: pal.bg,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 130),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    for (final s in _sections) ...[
                      if (s.level > 1)
                        Padding(
                          key: _keys[s.title],
                          padding: const EdgeInsets.only(top: 30, bottom: 12),
                          child: Text(
                            s.title,
                            style: TextStyle(
                              fontFamily: _serif,
                              fontFamilyFallback: _serifFallback,
                              fontSize: 29,
                              fontWeight: FontWeight.w700,
                              color: pal.ink,
                            ),
                          ),
                        )
                      else
                        SizedBox(key: _keys[s.title], height: 0),
                      for (final para in s.paragraphs)
                        _Paragraph(
                          pal: pal,
                          text: para,
                          links: a.links,
                          textScale: widget.textScale,
                          boldLead: s.level == 1 && para == s.paragraphs.first,
                          leadWord: a.title,
                          onLink: (t) => widget.onOpen(t, lang: a.lang),
                        ),
                      for (final image in s.images)
                        _SectionImage(pal: pal, image: image),
                      for (final c in s.children) ...[
                        Padding(
                          key: _keys[c.title],
                          padding: const EdgeInsets.only(top: 24, bottom: 10),
                          child: Text(
                            c.title,
                            style: TextStyle(
                              fontFamily: _serif,
                              fontFamilyFallback: _serifFallback,
                              fontSize: 23,
                              fontWeight: FontWeight.w700,
                              color: pal.ink,
                            ),
                          ),
                        ),
                        for (final para in c.paragraphs)
                          _Paragraph(
                            pal: pal,
                            text: para,
                            links: a.links,
                            textScale: widget.textScale,
                            onLink: (t) => widget.onOpen(t, lang: a.lang),
                          ),
                        for (final image in c.images)
                          _SectionImage(pal: pal, image: image),
                      ],
                    ],
                    const SizedBox(height: 36),
                    Divider(color: pal.faint),
                    const SizedBox(height: 14),
                    Text(
                      'From Wikipedia, available under CC BY-SA. '
                      'Wickora is an independent reader.',
                      style: TextStyle(fontSize: 13, color: pal.muted),
                    ),
                  ]),
                ),
              ),
            ],
          ),
          // Floating controls over the hero.
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            left: 16,
            child: Row(
              children: [
                _floatCircle(
                  Icons.chevron_left,
                  'Back',
                  () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: 10),
                _floatCircle(
                  null,
                  'Wickora home',
                  () => Navigator.of(context).popUntil((r) => r.isFirst),
                  label: 'W',
                ),
              ],
            ),
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            right: 16,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xE6262628),
                borderRadius: BorderRadius.circular(26),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _floatIcon(
                    Icons.search,
                    'Search articles',
                    () => Navigator.of(context).pop(),
                  ),
                  _floatIcon(
                    Icons.layers_outlined,
                    'Saved articles',
                    () => Navigator.of(context).pop(),
                  ),
                  _floatIcon(Icons.account_circle_outlined, 'Settings', () {
                    widget.onAppearance();
                    Navigator.of(context).pop();
                  }),
                ],
              ),
            ),
          ),
          // Bottom bar: Contents is the main labelled action.
          Positioned(
            left: 16,
            right: 16,
            bottom: MediaQuery.of(context).padding.bottom + 14,
            child: Row(
              children: [
                Material(
                  color: pal.pill,
                  shape: const StadiumBorder(),
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: _showContents,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 15,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.list, size: 20, color: pal.onPill),
                          const SizedBox(width: 10),
                          Text(
                            'Contents',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: pal.onPill,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: pal.greyPill,
                      borderRadius: BorderRadius.circular(26),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _barIcon(Icons.translate, 'Language', pal, () {
                          widget.onLanguage();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Language switched for new articles.',
                              ),
                            ),
                          );
                        }),
                        _barIcon(
                          saved ? Icons.bookmark : Icons.bookmark_border,
                          saved ? 'Saved' : 'Save',
                          pal,
                          () => setState(() => widget.onToggleSaved(a)),
                        ),
                        _barIcon(
                          Icons.share_outlined,
                          'Share',
                          pal,
                          () => _platform('shareText', {
                            'text': '${a.title} — ${a.url}',
                          }),
                        ),
                        _barIcon(Icons.text_fields, 'Text size', pal, () {
                          widget.onAppearance();
                          Navigator.of(context).pop();
                        }),
                        _barIcon(
                          Icons.more_horiz,
                          'Open in Wikipedia',
                          pal,
                          () => _platform('openUrl', {'url': a.url}),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _floatCircle(
    IconData? icon,
    String tip,
    VoidCallback onTap, {
    String? label,
  }) {
    return Tooltip(
      message: tip,
      child: Material(
        color: const Color(0xE6262628),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 46,
            height: 46,
            child: Center(
              child: label != null
                  ? Text(
                      label,
                      style: const TextStyle(
                        fontFamily: _serif,
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    )
                  : Icon(icon, color: Colors.white, size: 24),
            ),
          ),
        ),
      ),
    );
  }

  Widget _floatIcon(IconData icon, String tip, VoidCallback onTap) {
    return Tooltip(
      message: tip,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Icon(icon, color: Colors.white, size: 21),
        ),
      ),
    );
  }

  Widget _barIcon(IconData icon, String tip, Palette pal, VoidCallback onTap) {
    return Tooltip(
      message: tip,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Icon(icon, color: pal.ink, size: 21),
        ),
      ),
    );
  }
}

/// In-article image with its caption, at reading width.
class _SectionImage extends StatelessWidget {
  const _SectionImage({required this.pal, required this.image});
  final Palette pal;
  final ArticleImage image;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Image.network(
              image.url,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),
          if (image.caption.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              image.caption,
              style: TextStyle(fontSize: 13.5, height: 1.4, color: pal.muted),
            ),
          ],
        ],
      ),
    );
  }
}

/// Body paragraph: near-black text, links as quiet grey underlines.
class _Paragraph extends StatelessWidget {
  const _Paragraph({
    required this.pal,
    required this.text,
    required this.links,
    required this.textScale,
    required this.onLink,
    this.boldLead = false,
    this.leadWord,
  });
  final Palette pal;
  final String text;
  final List<String> links;
  final double textScale;
  final ValueChanged<String> onLink;
  final bool boldLead;
  final String? leadWord;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(
      fontSize: 18.5 * textScale,
      height: 1.52,
      color: pal.ink,
      fontFamilyFallback: _sansFallback,
    );
    // Longest link titles first so multi-word links win.
    final sorted = [...links]..sort((a, b) => b.length.compareTo(a.length));
    final spans = <InlineSpan>[];
    var rest = text;
    var first = true;
    while (rest.isNotEmpty) {
      String? hit;
      var hitAt = -1;
      for (final link in sorted) {
        if (link.length < 3) continue;
        final at = rest.toLowerCase().indexOf(link.toLowerCase());
        if (at >= 0 && (hitAt < 0 || at < hitAt)) {
          // Require word-ish boundaries.
          final beforeOk =
              at == 0 || !RegExp(r'[A-Za-z]').hasMatch(rest[at - 1]);
          final end = at + link.length;
          final afterOk =
              end >= rest.length || !RegExp(r'[A-Za-z]').hasMatch(rest[end]);
          if (beforeOk && afterOk) {
            hit = link;
            hitAt = at;
            if (at == 0) break;
          }
        }
      }
      if (hit == null || hitAt < 0) {
        spans.add(TextSpan(text: rest, style: _maybeBold(base, first)));
        break;
      }
      if (hitAt > 0) {
        spans.add(
          TextSpan(
            text: rest.substring(0, hitAt),
            style: _maybeBold(base, first),
          ),
        );
      }
      final shown = rest.substring(hitAt, hitAt + hit.length);
      spans.add(
        TextSpan(
          text: shown,
          style: base.copyWith(
            decoration: TextDecoration.underline,
            decorationColor: pal.muted,
            decorationThickness: 1.1,
          ),
          recognizer: TapGestureRecognizer()..onTap = () => onLink(hit!),
        ),
      );
      rest = rest.substring(hitAt + hit.length);
      first = false;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: ConstrainedBox(
        // ~40 characters per line on a phone.
        constraints: const BoxConstraints(maxWidth: 400),
        child: RichText(text: TextSpan(children: spans)),
      ),
    );
  }

  TextStyle _maybeBold(TextStyle base, bool first) {
    if (boldLead && first && leadWord != null) {
      // Bold lead handled by caller text starting with "The <Title>";
      // keep simple: no-op beyond base to avoid splitting spans.
      return base;
    }
    return base;
  }
}

// ---------------------------------------------------------------- contents

class _ContentsSheet extends StatefulWidget {
  const _ContentsSheet({
    required this.pal,
    required this.article,
    required this.sections,
    required this.current,
    required this.onJump,
  });
  final Palette pal;
  final Article article;
  final List<Section> sections;
  final String current;
  final ValueChanged<String> onJump;
  @override
  State<_ContentsSheet> createState() => _ContentsSheetState();
}

class _ContentsSheetState extends State<_ContentsSheet> {
  final Set<String> _expanded = {};
  String _query = '';

  bool _matches(Section s) {
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return s.title.toLowerCase().contains(q) ||
        s.children.any((c) => c.title.toLowerCase().contains(q)) ||
        s.paragraphs.any((p) => p.toLowerCase().contains(q));
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    final height = MediaQuery.of(context).size.height * 0.86;
    final visible = widget.sections.where(_matches).toList();
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: pal.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 44,
            height: 5,
            decoration: BoxDecoration(
              color: pal.faint,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 18, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Contents',
                    style: TextStyle(
                      fontFamily: _serif,
                      fontFamilyFallback: _serifFallback,
                      fontSize: 32,
                      fontWeight: FontWeight.w700,
                      color: pal.ink,
                    ),
                  ),
                ),
                Material(
                  color: pal.greyPill,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => Navigator.of(context).pop(),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Icon(Icons.close, size: 20, color: pal.ink),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
              children: [
                for (final s in visible) ...[
                  _row(s),
                  if (_expanded.contains(s.title) || _query.isNotEmpty)
                    for (final c in s.children)
                      Padding(
                        padding: const EdgeInsets.only(left: 92),
                        child: InkWell(
                          onTap: () => widget.onJump(c.title),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            child: Text(
                              c.title,
                              style: TextStyle(fontSize: 16.5, color: pal.ink),
                            ),
                          ),
                        ),
                      ),
                ],
                if (visible.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No section matches that search.',
                      style: TextStyle(color: pal.muted),
                    ),
                  ),
              ],
            ),
          ),
          // Find in article, pinned within thumb reach.
          Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              8,
              16,
              MediaQuery.of(context).padding.bottom + 16,
            ),
            child: Container(
              height: 54,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                color: pal.greyPill,
                borderRadius: BorderRadius.circular(27),
              ),
              child: Row(
                children: [
                  Icon(Icons.search, size: 20, color: pal.muted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      onChanged: (v) => setState(() => _query = v.trim()),
                      style: TextStyle(fontSize: 16, color: pal.ink),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        hintText: 'Find in article',
                        hintStyle: TextStyle(color: pal.muted),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(Section s) {
    final pal = widget.pal;
    final here = s.title == widget.current;
    final subtitle = here
        ? 'You are here'
        : s.children.isEmpty
        ? ''
        : s.children.length <= 3
        ? s.children.map((c) => c.title).join(', ')
        : '${s.children.length} parts';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: here ? pal.highlight : Colors.transparent,
        borderRadius: BorderRadius.circular(18),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => widget.onJump(s.title),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: widget.article.thumbnail != null
                    ? Image.network(
                        widget.article.thumbnail!,
                        width: 52,
                        height: 52,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => _thumbFallback(s),
                      )
                    : _thumbFallback(s),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: pal.ink,
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, color: pal.muted),
                      ),
                  ],
                ),
              ),
              if (s.children.isNotEmpty)
                InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => setState(() {
                    _expanded.contains(s.title)
                        ? _expanded.remove(s.title)
                        : _expanded.add(s.title);
                  }),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Icon(
                      _expanded.contains(s.title)
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      color: pal.muted,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _thumbFallback(Section s) {
    return Container(
      width: 52,
      height: 52,
      color: widget.pal.greyPill,
      alignment: Alignment.center,
      child: Text(
        s.title.isEmpty ? 'W' : s.title[0],
        style: TextStyle(
          fontFamily: _serif,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: widget.pal.ink,
        ),
      ),
    );
  }
}

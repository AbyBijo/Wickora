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
    this.folderId,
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

  /// Saved-folder id, or null for the Saved root.
  final String? folderId;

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
    'folderId': folderId,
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
    folderId: j['folderId'] as String?,
  );

  Article copyWith({
    int? savedAt,
    String? folderId,
    bool clearFolder = false,
  }) => Article(
    title: title,
    lang: lang,
    description: description,
    extract: extract,
    thumbnail: thumbnail,
    links: links,
    images: images,
    sections: sections,
    savedAt: savedAt ?? this.savedAt,
    folderId: clearFolder ? null : (folderId ?? this.folderId),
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

/// A user folder inside Saved. Articles point at it via folderId;
/// folderId == null means the Saved root.
class SavedFolder {
  const SavedFolder(this.id, this.name);
  final String id;
  final String name;
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
  factory SavedFolder.fromJson(Map<String, dynamic> j) =>
      SavedFolder((j['id'] as String?) ?? '', (j['name'] as String?) ?? '');
}

/// Sort saved articles: recent | oldest | title.
List<Article> sortSaved(List<Article> items, String sort) {
  final out = List<Article>.of(items);
  switch (sort) {
    case 'title':
      out.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    case 'oldest':
      out.sort((a, b) => (a.savedAt ?? 0).compareTo(b.savedAt ?? 0));
    default:
      out.sort((a, b) => (b.savedAt ?? 0).compareTo(a.savedAt ?? 0));
  }
  return out;
}

/// PDF file name from the naming setup: title | titleWickora | wickoraTitle.
String pdfFileName(String title, String naming) {
  final clean = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').trim();
  final base = clean.isEmpty ? 'Wickora article' : clean;
  return switch (naming) {
    'titleWickora' => '$base - Wickora.pdf',
    'wickoraTitle' => 'Wickora - $base.pdf',
    _ => '$base.pdf',
  };
}

/// Wikipedia languages offered in Settings, with native names.
const wikiLanguages = <(String, String, String)>[
  ('en', 'English', 'English'),
  ('ml', 'Malayalam', 'മലയാളം'),
  ('hi', 'Hindi', 'हिन्दी'),
  ('ta', 'Tamil', 'தமிழ்'),
  ('te', 'Telugu', 'తెలుగు'),
  ('kn', 'Kannada', 'ಕನ್ನಡ'),
  ('bn', 'Bengali', 'বাংলা'),
  ('mr', 'Marathi', 'मराठी'),
  ('gu', 'Gujarati', 'ગુજરાતી'),
  ('pa', 'Punjabi', 'ਪੰਜਾਬੀ'),
  ('ur', 'Urdu', 'اردو'),
  ('ar', 'Arabic', 'العربية'),
  ('es', 'Spanish', 'Español'),
  ('fr', 'French', 'Français'),
  ('de', 'German', 'Deutsch'),
  ('pt', 'Portuguese', 'Português'),
  ('ru', 'Russian', 'Русский'),
  ('ja', 'Japanese', '日本語'),
  ('zh', 'Chinese', '中文'),
  ('it', 'Italian', 'Italiano'),
  ('nl', 'Dutch', 'Nederlands'),
  ('ko', 'Korean', '한국어'),
  ('id', 'Indonesian', 'Bahasa Indonesia'),
  ('tr', 'Turkish', 'Türkçe'),
  ('pl', 'Polish', 'Polski'),
  ('uk', 'Ukrainian', 'Українська'),
  ('fa', 'Persian', 'فارسی'),
  ('vi', 'Vietnamese', 'Tiếng Việt'),
  ('th', 'Thai', 'ไทย'),
  ('sv', 'Swedish', 'Svenska'),
];

String languageName(String code) {
  for (final l in wikiLanguages) {
    if (l.$1 == code) return l.$2;
  }
  return code;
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

  String fileKey(String url) {
    var name = url.split('/').last.split('?').first;
    name = name.replaceFirst(RegExp(r'^\d+px-'), '');
    return name.toLowerCase();
  }

  void addImage(String url, String caption) {
    if (url.isEmpty || !seenImages.add(fileKey(url))) return;
    final image = ArticleImage(url, caption);
    current.images.add(image);
    images.add(image);
  }

  // Split the body at h2/h3 headings, then walk each chunk in
  // document order. Chunking (instead of one token regex) is what
  // lets gallery, infobox-table and thumbnail images through:
  // every <img> in the chunk is collected, whatever wraps it.
  final headingRe = RegExp(
    r'<(h2|h3)\b[^>]*>(.*?)</\1>',
    dotAll: true,
    caseSensitive: false,
  );
  final chunks = <(int, String, String)>[]; // level, title, html
  var pos = 0;
  var level = 1;
  var title = 'Introduction';
  for (final m in headingRe.allMatches(body)) {
    chunks.add((level, title, body.substring(pos, m.start)));
    level = m.group(1)!.toLowerCase() == 'h2' ? 2 : 3;
    title = _htmlToText(m.group(2)!);
    pos = m.end;
  }
  chunks.add((level, title, body.substring(pos)));

  final imgRe = RegExp(r'<img\b[^>]*>', caseSensitive: false);
  final captionRe = RegExp(
    r'<figcaption\b[^>]*>(.*?)</figcaption>|<(?:div|span|td)[^>]*class="[^"]*(?:gallerytext|thumbcaption|infobox-caption)[^"]*"[^>]*>(.*?)</(?:div|span|td)>',
    dotAll: true,
    caseSensitive: false,
  );
  final paraRe = RegExp(
    r'<(p|li)\b[^>]*>(.*?)</\1>',
    dotAll: true,
    caseSensitive: false,
  );

  for (final (lvl, ttl, html) in chunks) {
    if (lvl == 1) {
      current = roots.first;
    } else {
      if (ttl.isEmpty) continue;
      final sec = Section(ttl, lvl, []);
      if (lvl == 2) {
        roots.add(sec);
        lastTop = sec;
      } else if (lastTop != null) {
        lastTop.children.add(sec);
      } else {
        roots.add(sec);
      }
      current = sec;
    }
    // Every image in the chunk, in order, with the nearest caption.
    for (final img in imgRe.allMatches(html)) {
      final tag = img.group(0)!;
      final cls = (_attr(tag, 'class') ?? '').toLowerCase();
      if (cls.contains('icon') || cls.contains('mw-file-element')) {
        // mw-file-element is the normal article image class; only
        // skip when it is also tiny (checked below).
        if (cls.contains('icon')) continue;
      }
      final width = int.tryParse(_attr(tag, 'width') ?? '') ?? 0;
      final height = int.tryParse(_attr(tag, 'height') ?? '') ?? 0;
      if ((width > 0 && width < 60) || (height > 0 && height < 40)) {
        continue; // icon / marker, not a photo
      }
      final url = _pickSrcset(
        _attr(tag, 'srcset'),
        _attr(tag, 'src') ?? _attr(tag, 'data-src'),
      );
      if (url.isEmpty) continue;
      final urlWidth =
          int.tryParse(RegExp(r'/(\d+)px-').firstMatch(url)?.group(1) ?? '') ??
          0;
      if (urlWidth > 0 && urlWidth < 60) continue;
      var caption = '';
      final ahead = html.substring(
        img.end,
        (img.end + 900).clamp(0, html.length),
      );
      final cap = captionRe.firstMatch(ahead);
      if (cap != null) {
        caption = _htmlToText(cap.group(1) ?? cap.group(2) ?? '');
      }
      if (caption.isEmpty) {
        final alt = (_attr(tag, 'alt') ?? '').trim();
        if (alt.length > 12 && !alt.toLowerCase().endsWith('.jpg')) {
          caption = alt;
        }
      }
      addImage(url, caption);
    }
    // Paragraphs and list items; skip figure-only and duplicates.
    String? lastPara;
    for (final m in paraRe.allMatches(html)) {
      final text = _htmlToText(m.group(2)!);
      if (text.length < 2 || text == lastPara) continue;
      lastPara = text;
      current.paragraphs.add(
        m.group(1)!.toLowerCase() == 'li' ? '• $text' : text,
      );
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

/// All persisted user settings, one object end to end.
class ReaderSettings {
  ReaderSettings({
    this.theme = 'light',
    this.textScale = 1.0,
    this.lang = 'en',
    this.pdfQuality = 'standard',
    this.pdfNaming = 'title',
    this.downloadDirUri = '',
    this.downloadDirName = '',
    this.onboardingDone = false,
    this.lineSpacing = 'normal',
    this.bodySerif = false,
    this.linkUnderline = true,
    this.justify = false,
    this.reduceAnimations = false,
    this.showImages = true,
    this.showFeatured = true,
    this.showMostRead = true,
    this.showOnThisDay = true,
    this.openLastArticle = false,
    this.savedView = 'list',
    this.savedSort = 'recent',
  });
  String theme;
  double textScale;
  String lang;
  String pdfQuality;
  String pdfNaming;
  String downloadDirUri;
  String downloadDirName;
  bool onboardingDone;
  String lineSpacing; // compact | normal | relaxed
  bool bodySerif;
  bool linkUnderline;
  bool justify;
  bool reduceAnimations;
  bool showImages;
  bool showFeatured;
  bool showMostRead;
  bool showOnThisDay;
  bool openLastArticle;
  String savedView; // list | grid
  String savedSort; // recent | oldest | title

  double get lineHeight => switch (lineSpacing) {
    'compact' => 1.35,
    'relaxed' => 1.72,
    _ => 1.52,
  };

  Map<String, dynamic> toJson() => {
    'theme': theme,
    'textScale': textScale,
    'lang': lang,
    'pdfQuality': pdfQuality,
    'pdfNaming': pdfNaming,
    'downloadDirUri': downloadDirUri,
    'downloadDirName': downloadDirName,
    'onboardingDone': onboardingDone,
    'lineSpacing': lineSpacing,
    'bodySerif': bodySerif,
    'linkUnderline': linkUnderline,
    'justify': justify,
    'reduceAnimations': reduceAnimations,
    'showImages': showImages,
    'showFeatured': showFeatured,
    'showMostRead': showMostRead,
    'showOnThisDay': showOnThisDay,
    'openLastArticle': openLastArticle,
    'savedView': savedView,
    'savedSort': savedSort,
  };

  factory ReaderSettings.fromJson(Map<String, dynamic> j) => ReaderSettings(
    theme: (j['theme'] as String?) ?? 'light',
    textScale: (j['textScale'] as num?)?.toDouble() ?? 1.0,
    lang: (j['lang'] as String?) ?? 'en',
    pdfQuality: (j['pdfQuality'] as String?) ?? 'standard',
    pdfNaming: (j['pdfNaming'] as String?) ?? 'title',
    downloadDirUri: (j['downloadDirUri'] as String?) ?? '',
    downloadDirName: (j['downloadDirName'] as String?) ?? '',
    onboardingDone: (j['onboardingDone'] as bool?) ?? false,
    lineSpacing: (j['lineSpacing'] as String?) ?? 'normal',
    bodySerif: (j['bodySerif'] as bool?) ?? false,
    linkUnderline: (j['linkUnderline'] as bool?) ?? true,
    justify: (j['justify'] as bool?) ?? false,
    reduceAnimations: (j['reduceAnimations'] as bool?) ?? false,
    showImages: (j['showImages'] as bool?) ?? true,
    showFeatured: (j['showFeatured'] as bool?) ?? true,
    showMostRead: (j['showMostRead'] as bool?) ?? true,
    showOnThisDay: (j['showOnThisDay'] as bool?) ?? true,
    openLastArticle: (j['openLastArticle'] as bool?) ?? false,
    savedView: (j['savedView'] as String?) ?? 'list',
    savedSort: (j['savedSort'] as String?) ?? 'recent',
  );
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
      'Wickora/1.5.0 (Android; contact: abybijo1978@gmail.com)';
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
  static final _feedCache =
      <String, _CacheEntry<(Article?, List<Article>, List<Article>)>>{};

  static void clearCaches() {
    _articleCache.clear();
    _searchCache.clear();
    _feedCache.clear();
  }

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
  static Future<(Article?, List<Article>, List<Article>)> feed(
    String lang,
  ) async {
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

  static Future<(Article?, List<Article>, List<Article>)> _fetchFeed(
    String lang,
  ) async {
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
    final onThisDay = <Article>[];
    final events = (data['onthisday'] as List?) ?? const [];
    for (final e in events.take(5)) {
      final pages = ((e as Map)['pages'] as List?) ?? const [];
      if (pages.isEmpty) continue;
      final m = pages.first as Map<String, dynamic>;
      onThisDay.add(
        Article(
          title: (m['normalizedtitle'] ?? m['title']) as String,
          lang: lang,
          description: (m['description'] as String?) ?? '',
          thumbnail: (m['thumbnail'] as Map?)?['source'] as String?,
        ),
      );
    }
    final result = (featured, most, onThisDay);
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
  const WickoraApp({
    super.key,
    this.debugInitialRecent,
    this.debugSkipOnboarding = false,
    this.debugForceOnboarding = false,
  });
  final bool debugSkipOnboarding;
  final bool debugForceOnboarding;

  /// Test seam: seeds recent titles (may be an unmodifiable list,
  /// which must never break article navigation).
  final List<String>? debugInitialRecent;
  @override
  State<WickoraApp> createState() => _WickoraAppState();
}

class _WickoraAppState extends State<WickoraApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  Store? _store;
  ReaderSettings _settings = ReaderSettings();
  bool _booted = false;
  List<Article> _saved = [];
  List<SavedFolder> _folders = [];
  List<String> _recent = [];
  int _tab = 0;

  Palette get pal => Palette.of(
    ReadingTheme.values.firstWhere(
      (t) => t.name == _settings.theme,
      orElse: () => ReadingTheme.light,
    ),
  );

  @override
  void initState() {
    super.initState();
    if (widget.debugInitialRecent != null) {
      _recent = List<String>.of(widget.debugInitialRecent!);
    }
    if (widget.debugSkipOnboarding || widget.debugForceOnboarding) {
      _booted = true;
      _settings.onboardingDone = !widget.debugForceOnboarding;
    }
    _boot();
  }

  Future<void> _boot() async {
    try {
      await _bootInner();
    } catch (_) {
      if (mounted) setState(() => _booted = true);
    }
  }

  Future<void> _bootInner() async {
    final store = await Store.open();
    final settings = await store.readJson('settings.json');
    final saved = await store.readJson('saved.json');
    final recent = await store.readJson('recent.json');
    if (!mounted) return;
    setState(() {
      _store = store;
      _settings = ReaderSettings.fromJson(settings);
      if (widget.debugSkipOnboarding) _settings.onboardingDone = true;
      if (widget.debugForceOnboarding) _settings.onboardingDone = false;
      _saved = List<Article>.of(
        ((saved['articles'] as List?) ?? const []).map(
          (e) => Article.fromJson(e as Map<String, dynamic>),
        ),
      );
      _folders = List<SavedFolder>.of(
        ((saved['folders'] as List?) ?? const [])
            .map((e) => SavedFolder.fromJson(e as Map<String, dynamic>))
            .where((f) => f.id.isNotEmpty),
      );
      _recent = List<String>.of(
        widget.debugInitialRecent ??
            ((recent['titles'] as List?) ?? const []).cast<String>(),
      );
      _booted = true;
    });
    if (_settings.openLastArticle && _recent.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) openArticle(_recent.first);
      });
    }
  }

  void _updateSettings(void Function(ReaderSettings) change) {
    setState(() => change(_settings));
    _store?.writeJson('settings.json', _settings.toJson());
  }

  Future<void> _persistSaved() =>
      _store?.writeJson('saved.json', {
        'articles': _saved.map((a) => a.toJson()).toList(),
        'folders': _folders.map((f) => f.toJson()).toList(),
      }) ??
      Future.value();

  bool isSaved(Article a) => _saved.any((s) => s.key == a.key);

  /// Plain Save: Saved root. Returns true when now saved.
  bool toggleSaved(Article a) {
    final was = isSaved(a);
    setState(() {
      if (was) {
        _saved.removeWhere((s) => s.key == a.key);
      } else {
        _saved.insert(
          0,
          a.copyWith(
            savedAt: DateTime.now().millisecondsSinceEpoch,
            clearFolder: true,
          ),
        );
      }
    });
    _persistSaved();
    return !was;
  }

  void addToFolder(Article a, String folderId) {
    setState(() {
      _saved.removeWhere((s) => s.key == a.key);
      _saved.insert(
        0,
        a.copyWith(
          savedAt: DateTime.now().millisecondsSinceEpoch,
          folderId: folderId,
        ),
      );
    });
    _persistSaved();
  }

  String createFolder(String name) {
    final id = 'f${DateTime.now().millisecondsSinceEpoch}';
    setState(() => _folders = [..._folders, SavedFolder(id, name)]);
    _persistSaved();
    return id;
  }

  void renameFolder(String id, String name) {
    setState(() {
      _folders = [
        for (final f in _folders)
          if (f.id == id) SavedFolder(id, name) else f,
      ];
    });
    _persistSaved();
  }

  void deleteFolder(String id) {
    setState(() {
      _folders = _folders.where((f) => f.id != id).toList();
      // Articles in a deleted folder return to the Saved root.
      _saved = [
        for (final a in _saved)
          if (a.folderId == id) a.copyWith(clearFolder: true) else a,
      ];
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
    _navigatorKey.currentState?.push(
      MaterialPageRoute(
        builder: (_) => ArticlePage(
          title: title,
          lang: lang ?? _settings.lang,
          offline: offline,
          pal: pal,
          settings: _settings,
          isSaved: isSaved,
          onToggleSaved: toggleSaved,
          folders: _folders,
          onAddToFolder: addToFolder,
          onCreateFolder: createFolder,
          onOpen: openArticle,
          onSettings: _updateSettings,
        ),
      ),
    );
    _noteRecent(title);
  }

  Future<void> _confirmLeave() async {
    final p = pal;
    final leave = await showDialog<bool>(
      context: _navigatorKey.currentContext ?? context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: p.bg,
        title: Text(
          'Are you sure you want to leave?',
          style: TextStyle(color: p.ink, fontWeight: FontWeight.w700),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('Stay', style: TextStyle(color: p.muted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              'Leave',
              style: TextStyle(color: p.ink, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
    if (leave == true) SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = pal;
    final reduceMotion =
        _settings.reduceAnimations || MediaQuery.disableAnimationsOf(context);
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'Wickora',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        scaffoldBackgroundColor: p.bg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: p.ink,
          brightness: _settings.theme == 'dark'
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
      home: !_booted
          ? Scaffold(
              backgroundColor: p.bg,
              body: Center(
                child: Text(
                  'W',
                  style: TextStyle(
                    fontFamily: _serif,
                    fontSize: 64,
                    fontWeight: FontWeight.w700,
                    color: p.ink,
                  ),
                ),
              ),
            )
          : !_settings.onboardingDone
          ? OnboardingPage(
              pal: p,
              onDone: () => _updateSettings((s) => s.onboardingDone = true),
            )
          : PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop) return;
                if (_tab != 0) {
                  setState(() => _tab = 0);
                } else {
                  _confirmLeave();
                }
              },
              child: Scaffold(
                body: SafeArea(
                  child: Stack(
                    children: [
                      for (var i = 0; i < 4; i++)
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: _tab != i,
                            child: AnimatedOpacity(
                              opacity: _tab == i ? 1 : 0,
                              duration: reduceMotion
                                  ? Duration.zero
                                  : const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              child: AnimatedSlide(
                                offset: _tab == i || reduceMotion
                                    ? Offset.zero
                                    : const Offset(0, 0.015),
                                duration: reduceMotion
                                    ? Duration.zero
                                    : const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                child: [
                                  HomePage(
                                    pal: p,
                                    lang: _settings.lang,
                                    recent: _recent,
                                    onOpen: openArticle,
                                    settings: _settings,
                                  ),
                                  SearchPage(
                                    pal: p,
                                    lang: _settings.lang,
                                    onOpen: openArticle,
                                  ),
                                  SavedPage(
                                    pal: p,
                                    saved: _saved,
                                    folders: _folders,
                                    settings: _settings,
                                    onSettings: _updateSettings,
                                    onOpen: (a) => openArticle(
                                      a.title,
                                      lang: a.lang,
                                      offline: a,
                                    ),
                                    onRemove: toggleSaved,
                                    onCreateFolder: createFolder,
                                    onRenameFolder: renameFolder,
                                    onDeleteFolder: deleteFolder,
                                  ),
                                  SettingsPage(
                                    pal: p,
                                    settings: _settings,
                                    onSettings: _updateSettings,
                                    onClearHistory: () {
                                      setState(() => _recent = []);
                                      _store?.writeJson('recent.json', {
                                        'titles': <String>[],
                                      });
                                    },
                                  ),
                                ][i],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                bottomNavigationBar: _WordNav(
                  pal: p,
                  index: _tab,
                  labels: const ['Home', 'Search', 'Saved', 'Settings'],
                  onTap: (i) => setState(() => _tab = i),
                ),
              ),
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
    required this.settings,
  });
  final Palette pal;
  final String lang;
  final List<String> recent;
  final ReaderSettings settings;
  final ValueChanged<String> onOpen;
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Article? _featured;
  List<Article> _most = [];
  List<Article> _onThisDay = [];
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
      final (featured, most, onThisDay) = await WikiApi.feed(widget.lang);
      if (!mounted) return;
      setState(() {
        _featured = featured;
        _most = most;
        _onThisDay = onThisDay;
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
          if (widget.settings.showFeatured && _featured != null) ...[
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
                      if (widget.settings.showImages &&
                          _featured!.thumbnail != null)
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
          if (widget.settings.showMostRead && _most.isNotEmpty) ...[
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
                thumbnail: widget.settings.showImages ? a.thumbnail : null,
                onTap: () => widget.onOpen(a.title),
              ),
          ],
        ],
        if (widget.settings.showOnThisDay && _onThisDay.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 34, 24, 6),
            child: Text(
              'ON THIS DAY',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.4,
                color: pal.muted,
              ),
            ),
          ),
          for (final a in _onThisDay)
            _ArticleRow(
              pal: pal,
              title: a.title,
              note: a.description,
              thumbnail: widget.settings.showImages ? a.thumbnail : null,
              onTap: () => widget.onOpen(a.title),
            ),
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

class SavedPage extends StatefulWidget {
  const SavedPage({
    super.key,
    required this.pal,
    required this.saved,
    required this.folders,
    required this.settings,
    required this.onSettings,
    required this.onOpen,
    required this.onRemove,
    required this.onCreateFolder,
    required this.onRenameFolder,
    required this.onDeleteFolder,
  });
  final Palette pal;
  final List<Article> saved;
  final List<SavedFolder> folders;
  final ReaderSettings settings;
  final void Function(void Function(ReaderSettings)) onSettings;
  final ValueChanged<Article> onOpen;
  final bool Function(Article) onRemove;
  final String Function(String) onCreateFolder;
  final void Function(String, String) onRenameFolder;
  final ValueChanged<String> onDeleteFolder;
  @override
  State<SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends State<SavedPage> {
  String? _openFolderId; // null = root view

  Palette get pal => widget.pal;

  Future<String?> _folderNameDialog(String title, [String initial = '']) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: pal.bg,
        title: Text(
          title,
          style: TextStyle(color: pal.ink, fontWeight: FontWeight.w700),
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: TextStyle(color: pal.ink),
          decoration: InputDecoration(
            hintText: 'Folder name',
            hintStyle: TextStyle(color: pal.muted),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('Cancel', style: TextStyle(color: pal.muted)),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: Text(
              'Save folder',
              style: TextStyle(color: pal.ink, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _articleTile(Article a, {required bool grid}) {
    final title = Text(
      a.title,
      maxLines: grid ? 3 : 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontFamily: _serif,
        fontFamilyFallback: _serifFallback,
        fontSize: grid ? 19 : 22,
        fontWeight: FontWeight.w700,
        color: pal.ink,
      ),
    );
    final meta = Text(
      languageName(a.lang),
      style: TextStyle(fontSize: 14, color: pal.muted),
    );
    final remove = InkWell(
      onTap: () => widget.onRemove(a),
      child: Padding(
        padding: const EdgeInsets.all(6),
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
    );
    if (grid) {
      return Container(
        decoration: BoxDecoration(
          color: pal.highlight,
          borderRadius: BorderRadius.circular(20),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => widget.onOpen(a),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.settings.showImages && a.thumbnail != null) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.network(
                      a.thumbnail!,
                      height: 84,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                title,
                const SizedBox(height: 4),
                meta,
                const Spacer(),
                Align(alignment: Alignment.centerLeft, child: remove),
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => widget.onOpen(a),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [title, meta],
              ),
            ),
          ),
          remove,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final grid = widget.settings.savedView == 'grid';
    final sort = widget.settings.savedSort;
    final openFolder = _openFolderId == null
        ? null
        : widget.folders.where((f) => f.id == _openFolderId).firstOrNull;
    final articles = sortSaved(
      widget.saved.where((a) => a.folderId == _openFolderId).toList(),
      sort,
    );
    return ListView(
      children: [
        _pageHeader(
          pal,
          openFolder?.name ?? 'Saved',
          openFolder == null
              ? 'Kept on this phone. Read offline.'
              : 'Folder inside Saved.',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              if (openFolder != null)
                _wordButton(
                  pal,
                  'Back to Saved',
                  () => setState(() => _openFolderId = null),
                  filled: false,
                ),
              _wordButton(pal, 'New folder', () async {
                final name = await _folderNameDialog('New folder');
                if (name != null && name.isNotEmpty) {
                  widget.onCreateFolder(name);
                }
              }, filled: false),
              _wordButton(
                pal,
                grid ? 'List view' : 'Grid view',
                () => widget.onSettings(
                  (s) => s.savedView = grid ? 'list' : 'grid',
                ),
                filled: false,
              ),
              for (final (value, label) in const [
                ('recent', 'Recent'),
                ('title', 'Title A–Z'),
                ('oldest', 'Oldest'),
              ])
                _wordButton(
                  pal,
                  label,
                  () => widget.onSettings((s) => s.savedSort = value),
                  filled: sort == value,
                ),
            ],
          ),
        ),
        if (openFolder == null && widget.folders.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 30, 24, 6),
            child: Text(
              'FOLDERS',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.4,
                color: pal.muted,
              ),
            ),
          ),
          for (final f in widget.folders)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              child: Row(
                children: [
                  Icon(Icons.folder_outlined, color: pal.ink),
                  const SizedBox(width: 14),
                  Expanded(
                    child: InkWell(
                      onTap: () => setState(() => _openFolderId = f.id),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            f.name,
                            style: TextStyle(
                              fontFamily: _serif,
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                              color: pal.ink,
                            ),
                          ),
                          Text(
                            '${widget.saved.where((a) => a.folderId == f.id).length} articles',
                            style: TextStyle(fontSize: 14, color: pal.muted),
                          ),
                        ],
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: () async {
                      final name = await _folderNameDialog(
                        'Rename folder',
                        f.name,
                      );
                      if (name != null && name.isNotEmpty) {
                        widget.onRenameFolder(f.id, name);
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Text(
                        'Rename',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: pal.ink,
                        ),
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: () => widget.onDeleteFolder(f.id),
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Text(
                        'Delete',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: pal.muted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
        if (articles.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
            child: Text(
              openFolder == null
                  ? 'Nothing saved yet. Open an article and tap Save.'
                  : 'This folder is empty. Use Add to folder on an article.',
              style: TextStyle(fontSize: 16, height: 1.45, color: pal.muted),
            ),
          )
        else if (grid)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 14,
                mainAxisSpacing: 14,
                childAspectRatio: 0.78,
              ),
              itemCount: articles.length,
              itemBuilder: (_, i) => _articleTile(articles[i], grid: true),
            ),
          )
        else
          for (final a in articles) _articleTile(a, grid: false),
        const SizedBox(height: 40),
      ],
    );
  }
}

// ---------------------------------------------------------------- settings

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.pal,
    required this.settings,
    required this.onSettings,
    required this.onClearHistory,
  });
  final Palette pal;
  final ReaderSettings settings;
  final void Function(void Function(ReaderSettings)) onSettings;
  final VoidCallback onClearHistory;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String _storageStatus = 'Checking…';
  Palette get pal => widget.pal;
  ReaderSettings get s => widget.settings;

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

  Future<void> _requestStorage() async {
    String? status;
    try {
      status = await _channel.invokeMethod<String>('requestStoragePermission');
    } catch (_) {
      status = null;
    }
    if (!mounted) return;
    setState(() => _storageStatus = _statusText(status));
    final explanation = switch (status) {
      'not_needed' =>
        'This Android version grants Wickora access to '
            'Downloads/Wickora automatically, so there is no '
            'permission popup to show. PDFs save there directly.',
      'granted' =>
        'Storage permission is granted. PDFs save to Downloads/Wickora.',
      'denied' =>
        'Storage permission was denied. You can grant it in app settings.',
      _ => 'Storage status could not be read here. Open app settings.',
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
              try {
                await _channel.invokeMethod('openAppSettings');
              } catch (_) {}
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

  Future<void> _pickDownloadDir() async {
    try {
      final picked = await _channel.invokeMapMethod<String, String>(
        'pickDownloadDirectory',
      );
      if (picked != null && (picked['uri'] ?? '').isNotEmpty) {
        widget.onSettings((st) {
          st.downloadDirUri = picked['uri']!;
          st.downloadDirName = picked['name'] ?? 'Chosen folder';
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open the folder picker.')),
        );
      }
    }
  }

  Widget _label(String t) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 34, 24, 14),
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

  Widget _choices(
    List<(String, String)> options,
    String current,
    ValueChanged<String> onPick,
  ) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final (value, label) in options)
          _wordButton(
            pal,
            label,
            () => onPick(value),
            filled: current == value,
          ),
      ],
    ),
  );

  Widget _toggle(String title, String sub, bool value, ValueChanged<bool> set) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: pal.ink,
                  ),
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      color: pal.muted,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _wordButton(
            pal,
            value ? 'On' : 'Off',
            () => set(!value),
            filled: value,
          ),
        ],
      ),
    );
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
    child: Text(
      text,
      style: TextStyle(fontSize: 15, height: 1.5, color: pal.muted),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        _pageHeader(pal, 'Settings', 'Reading, your way.'),
        _label('APPEARANCE'),
        _choices(
          const [('light', 'Light'), ('sepia', 'Sepia'), ('dark', 'Dark')],
          s.theme,
          (v) => widget.onSettings((st) => st.theme = v),
        ),
        _toggle(
          'Reduce animations',
          'Calmer tab and scrolling motion.',
          s.reduceAnimations,
          (v) => widget.onSettings((st) => st.reduceAnimations = v),
        ),
        _toggle(
          'Show images',
          'Turn off to save data.',
          s.showImages,
          (v) => widget.onSettings((st) => st.showImages = v),
        ),
        _label('READING'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            children: [
              Text('A', style: TextStyle(fontSize: 15, color: pal.ink)),
              Expanded(
                child: Slider(
                  value: s.textScale,
                  min: 0.85,
                  max: 1.35,
                  divisions: 10,
                  activeColor: pal.ink,
                  onChanged: (v) => widget.onSettings((st) => st.textScale = v),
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
              fontFamily: s.bodySerif ? _serif : null,
              fontSize: 18 * s.textScale,
              height: s.lineHeight,
              color: pal.ink,
            ),
          ),
        ),
        _note('Line spacing'),
        _choices(
          const [
            ('compact', 'Compact'),
            ('normal', 'Normal'),
            ('relaxed', 'Relaxed'),
          ],
          s.lineSpacing,
          (v) => widget.onSettings((st) => st.lineSpacing = v),
        ),
        _note('Body font'),
        _choices(
          const [('sans', 'Sans'), ('serif', 'Serif')],
          s.bodySerif ? 'serif' : 'sans',
          (v) => widget.onSettings((st) => st.bodySerif = v == 'serif'),
        ),
        _toggle(
          'Link underlines',
          'Quiet grey underline on article links.',
          s.linkUnderline,
          (v) => widget.onSettings((st) => st.linkUnderline = v),
        ),
        _toggle(
          'Justify text',
          'Straight edges on both sides.',
          s.justify,
          (v) => widget.onSettings((st) => st.justify = v),
        ),
        _label('HOME'),
        _toggle(
          'Featured article',
          '',
          s.showFeatured,
          (v) => widget.onSettings((st) => st.showFeatured = v),
        ),
        _toggle(
          'Most read today',
          '',
          s.showMostRead,
          (v) => widget.onSettings((st) => st.showMostRead = v),
        ),
        _toggle(
          'On this day',
          '',
          s.showOnThisDay,
          (v) => widget.onSettings((st) => st.showOnThisDay = v),
        ),
        _toggle(
          'Open last article on launch',
          'Return to your most recent article.',
          s.openLastArticle,
          (v) => widget.onSettings((st) => st.openLastArticle = v),
        ),
        _label('LANGUAGE'),
        _note(
          'Current: ${languageName(s.lang)} (${WikiApiConfig.host(s.lang)})',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final (code, name, native) in wikiLanguages)
                _wordButton(
                  pal,
                  native == name ? name : '$name · $native',
                  () => widget.onSettings((st) => st.lang = code),
                  filled: s.lang == code,
                ),
            ],
          ),
        ),
        _label('SAVED'),
        _note('Default view'),
        _choices(
          const [('list', 'List'), ('grid', 'Grid')],
          s.savedView,
          (v) => widget.onSettings((st) => st.savedView = v),
        ),
        _note('Default sort'),
        _choices(
          const [
            ('recent', 'Recent'),
            ('title', 'Title A–Z'),
            ('oldest', 'Oldest'),
          ],
          s.savedSort,
          (v) => widget.onSettings((st) => st.savedSort = v),
        ),
        _label('DOWNLOADS'),
        _note('PDF image quality'),
        _choices(
          const [('standard', 'Standard'), ('high', 'High')],
          s.pdfQuality,
          (v) => widget.onSettings((st) => st.pdfQuality = v),
        ),
        _note('PDF file naming'),
        _choices(
          const [
            ('title', 'Article title'),
            ('titleWickora', 'Title - Wickora'),
            ('wickoraTitle', 'Wickora - Title'),
          ],
          s.pdfNaming,
          (v) => widget.onSettings((st) => st.pdfNaming = v),
        ),
        _note(
          s.downloadDirUri.isEmpty
              ? 'Download folder: Downloads/Wickora'
              : 'Download folder: ${s.downloadDirName}',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          child: Wrap(
            spacing: 10,
            children: [
              _wordButton(
                pal,
                'Change download folder',
                _pickDownloadDir,
                filled: false,
              ),
              if (s.downloadDirUri.isNotEmpty)
                _wordButton(
                  pal,
                  'Use Downloads/Wickora',
                  () => widget.onSettings((st) {
                    st.downloadDirUri = '';
                    st.downloadDirName = '';
                  }),
                  filled: false,
                ),
            ],
          ),
        ),
        _label('STORAGE'),
        _note(_storageStatus),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _wordButton(
                pal,
                'Request storage permission',
                _requestStorage,
                filled: false,
              ),
              _wordButton(pal, 'Clear cache', () {
                WikiApi.clearCaches();
                PaintingBinding.instance.imageCache.clear();
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text('Cache cleared.')));
              }, filled: false),
              _wordButton(pal, 'Clear reading history', () {
                widget.onClearHistory();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Reading history cleared.')),
                );
              }, filled: false),
            ],
          ),
        ),
        _label('ABOUT'),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: pal.pill,
                  borderRadius: BorderRadius.circular(18),
                ),
                alignment: Alignment.center,
                child: Text(
                  'W',
                  style: TextStyle(
                    fontFamily: _serif,
                    fontSize: 42,
                    fontWeight: FontWeight.w700,
                    color: pal.onPill,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Wickora',
                style: TextStyle(
                  fontFamily: _serif,
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: pal.ink,
                ),
              ),
              Text(
                'Version 1.5.0',
                style: TextStyle(fontSize: 15, color: pal.muted),
              ),
              const SizedBox(height: 16),
              Text(
                'About the application\n\n'
                'Wickora is a calm Wikipedia reader: forty-character '
                'lines, quiet underlined links, Contents as the main '
                'labelled action, saved folders for offline reading, '
                'and clean PDF downloads with no watermark.\n\n'
                'Licences\n\n'
                'Article content comes from Wikipedia and is available '
                'under the Creative Commons Attribution-ShareAlike '
                'licence (CC BY-SA). Wickora is an independent reader, '
                'not affiliated with Wikipedia or the Wikimedia '
                'Foundation. Bundled fonts (Lora, Noto Serif Malayalam, '
                'Noto Sans Malayalam) are under the SIL Open Font '
                'Licence.',
                style: TextStyle(fontSize: 15, height: 1.55, color: pal.ink),
              ),
              const SizedBox(height: 22),
              Text(
                'About the developer',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: pal.ink,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Built by Aby Bijo.\n\n'
                'Inspiration: Mahsa Nasiri\'s Wikipedia redesign '
                'concept — line length around forty characters, quiet '
                'underline links, and a word label for the main action.',
                style: TextStyle(fontSize: 15, height: 1.55, color: pal.ink),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  _wordButton(pal, 'Inspiration reel', () async {
                    try {
                      await _channel.invokeMethod('openUrl', {
                        'url': 'https://www.instagram.com/reel/Dhn0woGvz9K/',
                      });
                    } catch (_) {}
                  }, filled: false),
                  _wordButton(
                    pal,
                    'Replay onboarding',
                    () => widget.onSettings((st) => st.onboardingDone = false),
                    filled: false,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 48),
      ],
    );
  }
}

// ---------------------------------------------------------------- onboarding

class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.pal, required this.onDone});
  final Palette pal;
  final VoidCallback onDone;
  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  int _page = 0;
  static const _pages = [
    (
      'Wickora',
      'Wikipedia, made calm to read. Lines near forty characters, '
          'quiet underlined links, and Contents as the main action.',
    ),
    (
      'Read your way',
      'Light, sepia and dark themes, text size from the article '
          'itself, and thirty Wikipedia languages.',
    ),
    (
      'Keep what matters',
      'Save articles into folders for offline reading, and download '
          'clean PDFs with every image — no watermark.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    final (title, body) = _pages[_page];
    return Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 40, 28, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  color: pal.pill,
                  borderRadius: BorderRadius.circular(20),
                ),
                alignment: Alignment.center,
                child: Text(
                  'W',
                  style: TextStyle(
                    fontFamily: _serif,
                    fontSize: 44,
                    fontWeight: FontWeight.w700,
                    color: pal.onPill,
                  ),
                ),
              ),
              const Spacer(),
              Text(
                title,
                style: TextStyle(
                  fontFamily: _serif,
                  fontSize: 42,
                  fontWeight: FontWeight.w700,
                  color: pal.ink,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                body,
                style: TextStyle(fontSize: 18, height: 1.55, color: pal.ink),
              ),
              const SizedBox(height: 28),
              Row(
                children: [
                  for (var i = 0; i < _pages.length; i++)
                    Container(
                      width: i == _page ? 26 : 8,
                      height: 8,
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                        color: i == _page ? pal.ink : pal.faint,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                ],
              ),
              const Spacer(),
              Row(
                children: [
                  _wordButton(pal, 'Skip', widget.onDone, filled: false),
                  const Spacer(),
                  _wordButton(
                    pal,
                    _page == _pages.length - 1 ? 'Start reading' : 'Next',
                    () {
                      if (_page == _pages.length - 1) {
                        widget.onDone();
                      } else {
                        setState(() => _page++);
                      }
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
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
    required this.settings,
    required this.isSaved,
    required this.onToggleSaved,
    required this.folders,
    required this.onAddToFolder,
    required this.onCreateFolder,
    required this.onOpen,
    required this.onSettings,
    this.debugStayLoading = false,
  });

  /// Test seam: render the dedicated loading page without fetching.
  final bool debugStayLoading;
  final String title;
  final String lang;
  final Article? offline;
  final Palette pal;
  final ReaderSettings settings;
  final bool Function(Article) isSaved;
  final bool Function(Article) onToggleSaved;
  final List<SavedFolder> folders;
  final void Function(Article, String) onAddToFolder;
  final String Function(String) onCreateFolder;
  final OpenArticle onOpen;
  final void Function(void Function(ReaderSettings)) onSettings;
  @override
  State<ArticlePage> createState() => _ArticlePageState();
}

class _ArticlePageState extends State<ArticlePage> {
  Article? _article;
  List<Section> _sections = [];
  bool _savingPdf = false;
  String? _error;
  final _scroll = ScrollController();
  final Map<Section, GlobalKey> _keys = {};
  bool _showTextCapsule = false;
  String _selectedText = '';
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
      _keys[s] = GlobalKey();
      for (final c in s.children) {
        _keys[c] = GlobalKey();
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
      final ctx = _keys[s]?.currentContext;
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

  void _jumpTo(Section section) {
    setState(() => _current = section.title);
    var attempts = 0;
    void tryJump() {
      if (!mounted) return;
      final ctx = _keys[section]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: widget.settings.reduceAnimations
              ? Duration.zero
              : const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
          alignment: 0.02,
        );
      } else if (attempts++ < 6) {
        WidgetsBinding.instance.addPostFrameCallback((_) => tryJump());
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => tryJump());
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
    final imageWidth = widget.settings.pdfQuality == 'high' ? 1600 : 800;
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
        'fileName': pdfFileName(a.title, widget.settings.pdfNaming),
        'downloadDirUri': widget.settings.downloadDirUri,
        'sections': sections,
      });
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('PDF saved: $name')));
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

  void _toast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }

  void _toggleSave(Article a) {
    final nowSaved = widget.onToggleSaved(a);
    setState(() {});
    _toast(nowSaved ? 'Article added to Saved' : 'Article removed from Saved');
  }

  Future<void> _showFolderPicker(Article a) async {
    final pal = widget.pal;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Container(
        decoration: BoxDecoration(
          color: pal.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          MediaQuery.of(sheetContext).padding.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Add to folder',
              style: TextStyle(
                fontFamily: _serif,
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: pal.ink,
              ),
            ),
            const SizedBox(height: 16),
            if (widget.folders.isEmpty)
              Text(
                'No folders yet. Create one below.',
                style: TextStyle(color: pal.muted, height: 1.45),
              ),
            for (final f in widget.folders)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.folder_outlined, color: pal.ink),
                title: Text(f.name, style: TextStyle(color: pal.ink)),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  widget.onAddToFolder(a, f.id);
                  setState(() {});
                  _toast('Article added to ${f.name}');
                },
              ),
            const SizedBox(height: 12),
            _wordButton(pal, 'New folder', () async {
              Navigator.of(sheetContext).pop();
              final controller = TextEditingController();
              final name = await showDialog<String>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  backgroundColor: pal.bg,
                  title: Text(
                    'New folder',
                    style: TextStyle(
                      color: pal.ink,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  content: TextField(
                    controller: controller,
                    autofocus: true,
                    style: TextStyle(color: pal.ink),
                    decoration: InputDecoration(
                      hintText: 'Folder name',
                      hintStyle: TextStyle(color: pal.muted),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: Text('Cancel', style: TextStyle(color: pal.muted)),
                    ),
                    TextButton(
                      onPressed: () =>
                          Navigator.of(dialogContext)
                              .pop(controller.text.trim()),
                      child: Text(
                        'Save folder',
                        style: TextStyle(
                          color: pal.ink,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              );
              if (name != null && name.isNotEmpty && mounted) {
                final id = widget.onCreateFolder(name);
                widget.onAddToFolder(a, id);
                setState(() {});
                _toast('Article added to $name');
              }
            }, filled: false),
          ],
        ),
      ),
    );
  }

  void _showOptions(Article a) {
    final pal = widget.pal;
    final saved = widget.isSaved(a);
    Widget option(String label, VoidCallback action) => ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        label,
        style: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: pal.ink,
        ),
      ),
      onTap: () {
        Navigator.of(context).pop();
        action();
      },
    );
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Container(
        decoration: BoxDecoration(
          color: pal.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          MediaQuery.of(sheetContext).padding.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Article options',
              style: TextStyle(
                fontFamily: _serif,
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: pal.ink,
              ),
            ),
            const SizedBox(height: 10),
            option(
              _savingPdf ? 'Preparing PDF…' : 'Download PDF',
              _downloadPdf,
            ),
            option(
              saved ? 'Remove from Saved' : 'Save article',
              () => _toggleSave(a),
            ),
            option('Add to folder', () => _showFolderPicker(a)),
            option(
              'Share',
              () => _platform('shareText', {'text': '${a.title} — ${a.url}'}),
            ),
            option(
              'Open in Wikipedia',
              () => _platform('openUrl', {'url': a.url}),
            ),
            option(
              'Edit on Wikipedia',
              () => _platform('openUrl', {
                'url':
                    'https://${a.lang}.wikipedia.org/w/index.php?title=${Uri.encodeComponent(a.title.replaceAll(' ', '_'))}&action=edit',
              }),
            ),
            const SizedBox(height: 8),
            Text(
              'Appearance',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
                color: pal.muted,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              children: [
                for (final (value, label) in const [
                  ('light', 'Light'),
                  ('sepia', 'Sepia'),
                  ('dark', 'Dark'),
                ])
                  _wordButton(pal, label, () {
                    Navigator.of(sheetContext).pop();
                    widget.onSettings((st) => st.theme = value);
                  }, filled: widget.settings.theme == value),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showFind() {
    final pal = widget.pal;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _FindSheet(
        pal: pal,
        sections: _sections,
        onJump: (section) {
          Navigator.of(sheetContext).pop();
          _jumpTo(section);
        },
      ),
    );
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
        onJump: (section) {
          Navigator.of(context).pop();
          _jumpTo(section);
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
          SelectionArea(
            onSelectionChanged: (content) =>
                _selectedText = content?.plainText ?? '',
            contextMenuBuilder: (menuContext, state) {
              return AdaptiveTextSelectionToolbar.buttonItems(
                anchors: state.contextMenuAnchors,
                buttonItems: [
                  ContextMenuButtonItem(
                    label: 'Copy',
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: _selectedText),
                      );
                      state.hideToolbar();
                      _toast('Copied');
                    },
                  ),
                  ContextMenuButtonItem(
                    label: 'Copy with source',
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(
                          text:
                              '$_selectedText\n\n— ${a.title}, Wikipedia\n'
                              '${a.url}\nAvailable under CC BY-SA.',
                        ),
                      );
                      state.hideToolbar();
                      _toast('Copied with source');
                    },
                  ),
                  ContextMenuButtonItem(
                    label: 'Select all',
                    onPressed: () => state.selectAll(),
                  ),
                ],
              );
            },
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Lead image full-bleed to the top, fading into the page.
                      if (widget.settings.showImages && a.thumbnail != null)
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
                        SizedBox(
                          height: MediaQuery.of(context).padding.top + 84,
                        ),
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
                                  _savingPdf
                                      ? 'Preparing PDF…'
                                      : 'Download PDF',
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
                            key: _keys[s],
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
                          SizedBox(key: _keys[s], height: 0),
                        for (final para in s.paragraphs)
                          _Paragraph(
                            pal: pal,
                            text: para,
                            links: a.links,
                            settings: widget.settings,
                            boldLead:
                                s.level == 1 && para == s.paragraphs.first,
                            leadWord: a.title,
                            onLink: (t) => widget.onOpen(t, lang: a.lang),
                          ),
                        if (widget.settings.showImages)
                          for (final image in s.images)
                            _SectionImage(pal: pal, image: image),
                        for (final c in s.children) ...[
                          Padding(
                            key: _keys[c],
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
                              settings: widget.settings,
                              onLink: (t) => widget.onOpen(t, lang: a.lang),
                            ),
                          if (widget.settings.showImages)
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
                  _floatIcon(Icons.search, 'Find in article', _showFind),
                  _floatIcon(
                    Icons.create_new_folder_outlined,
                    'Add to folder',
                    () => _showFolderPicker(a),
                  ),
                ],
              ),
            ),
          ),
          if (_showTextCapsule)
            Positioned(
              left: 16,
              right: 16,
              bottom: MediaQuery.of(context).padding.bottom + 86,
              child: Material(
                color: pal.bg,
                elevation: 6,
                borderRadius: BorderRadius.circular(28),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      _wordButton(pal, 'Smaller', () {
                        widget.onSettings(
                          (st) => st.textScale = (st.textScale - 0.05).clamp(
                            0.85,
                            1.35,
                          ),
                        );
                        setState(() {});
                      }, filled: false),
                      Expanded(
                        child: Slider(
                          value: widget.settings.textScale,
                          min: 0.85,
                          max: 1.35,
                          divisions: 10,
                          activeColor: pal.ink,
                          onChanged: (v) {
                            widget.onSettings((st) => st.textScale = v);
                            setState(() {});
                          },
                        ),
                      ),
                      Text(
                        '${(widget.settings.textScale * 100).round()}%',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: pal.ink,
                        ),
                      ),
                      const SizedBox(width: 10),
                      _wordButton(pal, 'Larger', () {
                        widget.onSettings(
                          (st) => st.textScale = (st.textScale + 0.05).clamp(
                            0.85,
                            1.35,
                          ),
                        );
                        setState(() {});
                      }, filled: false),
                    ],
                  ),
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
                          _toast(
                            'Reading in ${languageName(widget.settings.lang)}. '
                            'Change language in Settings.',
                          );
                        }),
                        _barIcon(
                          saved ? Icons.bookmark : Icons.bookmark_border,
                          saved ? 'Saved' : 'Save',
                          pal,
                          () => _toggleSave(a),
                        ),
                        _barIcon(
                          Icons.share_outlined,
                          'Share',
                          pal,
                          () => _platform('shareText', {
                            'text': '${a.title} — ${a.url}',
                          }),
                        ),
                        _barIcon(
                          Icons.text_fields,
                          'Text size',
                          pal,
                          () => setState(
                            () => _showTextCapsule = !_showTextCapsule,
                          ),
                        ),
                        _barIcon(
                          Icons.more_horiz,
                          'Article options',
                          pal,
                          () => _showOptions(a),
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
    required this.settings,
    required this.onLink,
    this.boldLead = false,
    this.leadWord,
  });
  final Palette pal;
  final String text;
  final List<String> links;
  final ReaderSettings settings;
  final ValueChanged<String> onLink;
  final bool boldLead;
  final String? leadWord;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(
      fontFamily: settings.bodySerif ? _serif : null,
      fontSize: 18.5 * settings.textScale,
      height: settings.lineHeight,
      color: pal.ink,
      fontFamilyFallback: settings.bodySerif ? _serifFallback : _sansFallback,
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
            decoration: settings.linkUnderline
                ? TextDecoration.underline
                : TextDecoration.none,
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
        child: RichText(
          textAlign: settings.justify ? TextAlign.justify : TextAlign.left,
          text: TextSpan(children: spans),
        ),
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
  final ValueChanged<Section> onJump;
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
                          onTap: () => widget.onJump(c),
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
        onTap: () => widget.onJump(s),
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

// ---------------------------------------------------------------- find

class _FindSheet extends StatefulWidget {
  const _FindSheet({
    required this.pal,
    required this.sections,
    required this.onJump,
  });
  final Palette pal;
  final List<Section> sections;
  final ValueChanged<Section> onJump;
  @override
  State<_FindSheet> createState() => _FindSheetState();
}

class _FindSheetState extends State<_FindSheet> {
  String _query = '';

  List<(Section, String)> get _results {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final out = <(Section, String)>[];
    void scan(Section s) {
      if (s.title.toLowerCase().contains(q)) out.add((s, s.title));
      for (final para in s.paragraphs) {
        final at = para.toLowerCase().indexOf(q);
        if (at >= 0) {
          final start = (at - 40).clamp(0, para.length);
          final end = (at + q.length + 60).clamp(0, para.length);
          out.add((s, '…${para.substring(start, end)}…'));
        }
      }
      for (final c in s.children) {
        scan(c);
      }
    }

    for (final s in widget.sections) {
      scan(s);
    }
    return out.take(40).toList();
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    final results = _results;
    return Container(
      height: MediaQuery.of(context).size.height * 0.8,
      decoration: BoxDecoration(
        color: pal.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Find in article',
                  style: TextStyle(
                    fontFamily: _serif,
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    color: pal.ink,
                  ),
                ),
                const SizedBox(height: 16),
                Container(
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
                          autofocus: true,
                          onChanged: (v) => setState(() => _query = v),
                          style: TextStyle(fontSize: 16, color: pal.ink),
                          decoration: InputDecoration(
                            border: InputBorder.none,
                            hintText: 'Search this article',
                            hintStyle: TextStyle(color: pal.muted),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 6, 24, 24),
              children: [
                if (_query.trim().isNotEmpty && results.isEmpty)
                  Text(
                    'No matches in this article.',
                    style: TextStyle(color: pal.muted),
                  ),
                for (final (section, snippet) in results)
                  InkWell(
                    onTap: () => widget.onJump(section),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            section.title,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: pal.ink,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            snippet,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(height: 1.4, color: pal.muted),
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
}

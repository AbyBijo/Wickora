import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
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
    this.offlineAt,
    this.offlineBytes,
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
  final int? offlineAt;
  final int? offlineBytes;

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
    'offlineAt': offlineAt,
    'offlineBytes': offlineBytes,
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
    offlineAt: j['offlineAt'] as int?,
    offlineBytes: j['offlineBytes'] as int?,
  );

  Article copyWith({
    int? savedAt,
    String? folderId,
    bool clearFolder = false,
    int? offlineAt,
    int? offlineBytes,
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
    offlineAt: offlineAt ?? this.offlineAt,
    offlineBytes: offlineBytes ?? this.offlineBytes,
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

/// Whether image preloading is allowed on [network]
/// ('wifi' | 'mobile' | 'other' | 'none') for [setting].
bool preloadAllowed(String setting, String network) => switch (setting) {
  'any' => network != 'none',
  'mobile' => network == 'mobile' || network == 'wifi',
  _ => network == 'wifi',
};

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
  SearchHit(this.title, this.snippet, {this.thumbnail});
  final String title;
  final String snippet;
  final String? thumbnail;
}

/// Parse generator=search / generator=categorymembers results
/// (prop=pageimages|description) into hits, in result order.
List<SearchHit> parseSearchHits(Map<String, dynamic> data) {
  final pages = ((data['query'] as Map?)?['pages'] as List?) ?? const [];
  final sorted = pages.whereType<Map>().toList()
    ..sort(
      (a, b) =>
          ((a['index'] as num?) ?? 0).compareTo((b['index'] as num?) ?? 0),
    );
  return [
    for (final page in sorted)
      if (page['title'] is String && page['missing'] != true)
        SearchHit(
          page['title'] as String,
          ((page['description'] as String?)?.trim().isNotEmpty ?? false)
              ? page['description'] as String
              : _htmlToText(page['extract'] as String? ?? ''),
          thumbnail: (page['thumbnail'] as Map?)?['source'] as String?,
        ),
  ];
}

/// Curated top-level Wikipedia categories for the Search tab.
/// English category names; on other languages the API simply
/// returns fewer or no members and the page says so plainly.
const browseCategories = <(String, String)>[
  ('Science', 'Experiments, theories and discoveries'),
  ('History', 'People and events that shaped the world'),
  ('Geography', 'Countries, cities, rivers and mountains'),
  ('Arts', 'Painting, music, film and literature'),
  ('Technology', 'Computers, engineering and inventions'),
  ('Sports', 'Games, athletes and competitions'),
  ('People', 'Lives worth reading about'),
  ('Nature', 'Animals, plants and the living world'),
  ('Culture', 'Traditions, food, festivals and beliefs'),
  ('Mathematics', 'Numbers, shapes and proofs'),
];

/// Version history shown in About > Changelog, newest first.
const changelogEntries = <(String, String, String, String)>[
  (
    '1.6.11',
    'Sandpaper',
    '1 Jan 2027',
    'Refinement only: real developer brand icons with email, '
        'animated home layout arrows, collapsed language lists, '
        'an Experimental disclaimer, aligned article controls, '
        'and articles that show text first while images follow '
        'in the background. Image preloading follows your '
        'network choice in Reading settings.',
  ),
  (
    '1.6.10',
    'Kerosene',
    '1 Jan 2027',
    'Article scrolling rebuilt for speed: long articles now '
        'build only what is on screen, images decode at reading '
        'size, and Contents still lands on deep subsections. '
        'Replay onboarding opens at once, Saved and Offline split '
        'the width evenly, back clears a Home search, and About '
        'links to the developer on GitHub, Instagram, the web '
        'and Buy Me a Coffee.',
  ),
  (
    '1.6.9',
    'Bell',
    '1 Jan 2027',
    'Reading position memory with Continue reading, optional auto '
        'theme by time, image quality, offline articles with their '
        'own Saved tab, daily article notification, home layout '
        'order, search history, link preview, contents side tab, '
        'haptics, backup and restore, article language pair with '
        'per-article translation, listen with text to speech, and '
        'an Experimental settings page.',
  ),
  (
    '1.6.1',
    'Steps, mended',
    '1 Jan 2027',
    'Contents navigation mended: tapping any section or '
        'subsection now scrolls to that exact part of the article. '
        'Find in article lands the same way.',
  ),
  (
    '1.6.0',
    'Steps',
    '1 Jan 2027',
    'Search results with thumbnails, browse categories in Search, '
        'settings categories each on their own page, icons on tabs '
        'with a show-icons setting, a clearer bottom tab bar, '
        'full-width folder sheet, cleaner Saved, and this changelog. '
        'The edit button is gone: Wickora is for reading.',
  ),
  (
    '1.5.0',
    'Old Wooden Shelf',
    '1 Jan 2027',
    'Saved folders with grid, list and sorting; find in article; '
        'copy and copy with source; thirty languages; onboarding; '
        'download folder and PDF naming choices; richer settings; '
        'every article image; Contents jumps that land; back '
        'returns Home before asking to leave.',
  ),
  (
    '1.0.2',
    'Iron Key',
    '1 Jan 2027',
    'Article taps fixed for good, a dedicated loading page, '
        'stronger Wikipedia API handling with caching and retries, '
        'and storage feedback that always answers.',
  ),
  (
    '1.0.1',
    'Lamp',
    '1 Jan 2027',
    'Splash screen, the official Wikipedia app API with inline '
        'section images and exact links, search on Home itself, and '
        'PDF downloads carrying section images.',
  ),
  (
    '1.0.0',
    'Paper Boat',
    '1 Jan 2027',
    'The first Wickora: Home, Search, the calm article reader '
        'with Contents, Saved for offline reading, and clean PDF '
        'downloads with no watermark.',
  ),
];

/// Rewrite a Wikimedia thumbnail URL to [width] px when possible.
String sizedImageUrl(String? url, int width) {
  if (url == null) return '';
  return url.replaceFirstMapped(RegExp(r'/(\d+)px-'), (m) => '/${width}px-');
}

/// Image width for a role at the chosen quality. Reduce-data forces low.
int imageWidthFor(String quality, String role, {bool reduceData = false}) {
  final q = reduceData ? 'low' : quality;
  return switch ((q, role)) {
    ('low', 'thumb') => 80,
    ('high', 'thumb') => 320,
    (_, 'thumb') => 160,
    ('low', 'hero') => 480,
    ('high', 'hero') => 1600,
    (_, 'hero') => 1024,
    ('low', _) => 320,
    ('high', _) => 1024,
    _ => 640,
  };
}

/// Theme name for [hour] under auto-theme-by-time.
String themeForHour(
  int hour, {
  required int dayStart,
  required int nightStart,
  bool sepiaEvening = false,
}) {
  if (hour >= nightStart || hour < dayStart) return 'dark';
  if (sepiaEvening && hour >= nightStart - 2) return 'sepia';
  return 'light';
}

/// Prepend [query] to search history, deduped, capped.
List<String> addSearchHistory(List<String> history, String query) {
  final q = query.trim();
  if (q.isEmpty) return List<String>.of(history);
  final out = List<String>.of(history)
    ..removeWhere((e) => e.toLowerCase() == q.toLowerCase())
    ..insert(0, q);
  return out.length > 20 ? out.sublist(0, 20) : out;
}

/// Where the reader left an article.
class ReadingPosition {
  const ReadingPosition({
    required this.title,
    required this.lang,
    required this.offset,
    this.section = '',
    this.progress = 0,
    this.updatedAt = 0,
    this.thumbnail,
    this.description = '',
  });
  final String title;
  final String lang;
  final double offset;
  final String section;
  final double progress;
  final int updatedAt;
  final String? thumbnail;
  final String description;
  String get key => '$lang:$title';
  bool get unfinished => progress > 0.02 && progress < 0.95;
  Map<String, dynamic> toJson() => {
    'title': title,
    'lang': lang,
    'offset': offset,
    'section': section,
    'progress': progress,
    'updatedAt': updatedAt,
    'thumbnail': thumbnail,
    'description': description,
  };
  factory ReadingPosition.fromJson(Map<String, dynamic> j) => ReadingPosition(
    title: (j['title'] as String?) ?? '',
    lang: (j['lang'] as String?) ?? 'en',
    offset: (j['offset'] as num?)?.toDouble() ?? 0,
    section: (j['section'] as String?) ?? '',
    progress: (j['progress'] as num?)?.toDouble() ?? 0,
    updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
    thumbnail: j['thumbnail'] as String?,
    description: (j['description'] as String?) ?? '',
  );
}

/// Split article text into speakable sentences.
List<String> splitSentences(String text) {
  final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (clean.isEmpty) return const [];
  return RegExp(r'[^.!?।]+[.!?।]?')
      .allMatches(clean)
      .map((m) => m.group(0)!.trim())
      .where((e) => e.length > 1)
      .toList();
}

/// Backup file envelope. Pure so it can be round-trip tested.
Map<String, dynamic> encodeBackup({
  required Map<String, dynamic> settings,
  required List<Article> saved,
  required List<SavedFolder> folders,
  required List<String> recent,
  required Map<String, dynamic> library,
}) => {
  'app': 'Wickora',
  'backupVersion': 1,
  'exportedAt': DateTime.now().millisecondsSinceEpoch,
  'settings': settings,
  'saved': saved.map((a) => a.toJson()).toList(),
  'folders': folders.map((f) => f.toJson()).toList(),
  'recent': recent,
  'library': library,
};

/// Validate + decode a backup; throws FormatException when invalid.
Map<String, dynamic> decodeBackup(String text) {
  final decoded = jsonDecode(text);
  if (decoded is! Map<String, dynamic> ||
      decoded['app'] != 'Wickora' ||
      decoded['settings'] is! Map ||
      decoded['saved'] is! List) {
    throw const FormatException('Not a Wickora backup file');
  }
  return decoded;
}

/// Central haptics: one helper, light taps only, never throws.
class Haptics {
  static bool enabled = true;
  static void tap() {
    if (!enabled) return;
    try {
      HapticFeedback.lightImpact();
    } catch (_) {}
  }
}

/// All persisted user settings, one object end to end.
class ReaderSettings extends ChangeNotifier {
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
    this.showTabIcons = true,
    this.autoTheme = false,
    this.autoDayStart = 7,
    this.autoNightStart = 19,
    this.autoSepiaEvening = false,
    this.imageQuality = 'standard',
    this.preloadImages = 'wifi',
    this.dailyNotif = false,
    this.dailyNotifHour = 8,
    this.dailyNotifMinute = 0,
    this.homeOrder = 'continue,featured,most,onthisday',
    this.showContinue = true,
    this.searchHistoryEnabled = true,
    this.contentsPosition = 'bottom',
    this.haptics = true,
    this.articlePrimaryLang = 'en',
    this.articleSecondaryLang = '',
    this.ttsSpeed = 1.0,
    this.expStartTab = 'off',
    this.expProgressBar = false,
    this.expFocusMode = false,
    this.expSwipeArticles = false,
    this.expAutoHistory = false,
    this.expCompactHome = false,
    this.expSerifEverywhere = false,
    this.expReduceData = false,
    this.lastTab = 0,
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
  bool showTabIcons;
  bool autoTheme;
  int autoDayStart;
  int autoNightStart;
  bool autoSepiaEvening;
  String imageQuality;
  String preloadImages; // mobile | wifi | any
  bool dailyNotif;
  int dailyNotifHour;
  int dailyNotifMinute;
  String homeOrder;
  bool showContinue;
  bool searchHistoryEnabled;
  String contentsPosition;
  bool haptics;
  String articlePrimaryLang;
  String articleSecondaryLang;
  double ttsSpeed;
  String expStartTab;
  bool expProgressBar;
  bool expFocusMode;
  bool expSwipeArticles;
  bool expAutoHistory;
  bool expCompactHome;
  bool expSerifEverywhere;
  bool expReduceData;
  int lastTab;

  void changed() => notifyListeners();

  double get lineHeight => switch (lineSpacing) {
    'compact' => 1.35,
    'relaxed' => 1.72,
    _ => 1.52,
  };

  bool get imagesVisible => showImages && !expReduceData;
  String img(String? url, String role) => sizedImageUrl(
    url,
    imageWidthFor(imageQuality, role, reduceData: expReduceData),
  );
  List<String> get homeSections {
    final parts = homeOrder.split(',').where((e) => e.isNotEmpty).toList();
    for (final k in ['continue', 'featured', 'most', 'onthisday']) {
      if (!parts.contains(k)) parts.add(k);
    }
    return parts;
  }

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
    'showTabIcons': showTabIcons,
    'autoTheme': autoTheme,
    'autoDayStart': autoDayStart,
    'autoNightStart': autoNightStart,
    'autoSepiaEvening': autoSepiaEvening,
    'imageQuality': imageQuality,
    'preloadImages': preloadImages,
    'dailyNotif': dailyNotif,
    'dailyNotifHour': dailyNotifHour,
    'dailyNotifMinute': dailyNotifMinute,
    'homeOrder': homeOrder,
    'showContinue': showContinue,
    'searchHistoryEnabled': searchHistoryEnabled,
    'contentsPosition': contentsPosition,
    'haptics': haptics,
    'articlePrimaryLang': articlePrimaryLang,
    'articleSecondaryLang': articleSecondaryLang,
    'ttsSpeed': ttsSpeed,
    'expStartTab': expStartTab,
    'expProgressBar': expProgressBar,
    'expFocusMode': expFocusMode,
    'expSwipeArticles': expSwipeArticles,
    'expAutoHistory': expAutoHistory,
    'expCompactHome': expCompactHome,
    'expSerifEverywhere': expSerifEverywhere,
    'expReduceData': expReduceData,
    'lastTab': lastTab,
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
    showTabIcons: (j['showTabIcons'] as bool?) ?? true,
    autoTheme: (j['autoTheme'] as bool?) ?? false,
    autoDayStart: (j['autoDayStart'] as num?)?.toInt() ?? 7,
    autoNightStart: (j['autoNightStart'] as num?)?.toInt() ?? 19,
    autoSepiaEvening: (j['autoSepiaEvening'] as bool?) ?? false,
    imageQuality: (j['imageQuality'] as String?) ?? 'standard',
    preloadImages: (j['preloadImages'] as String?) ?? 'wifi',
    dailyNotif: (j['dailyNotif'] as bool?) ?? false,
    dailyNotifHour: (j['dailyNotifHour'] as num?)?.toInt() ?? 8,
    dailyNotifMinute: (j['dailyNotifMinute'] as num?)?.toInt() ?? 0,
    homeOrder:
        (j['homeOrder'] as String?) ?? 'continue,featured,most,onthisday',
    showContinue: (j['showContinue'] as bool?) ?? true,
    searchHistoryEnabled: (j['searchHistoryEnabled'] as bool?) ?? true,
    contentsPosition: (j['contentsPosition'] as String?) ?? 'bottom',
    haptics: (j['haptics'] as bool?) ?? true,
    articlePrimaryLang: (j['articlePrimaryLang'] as String?) ?? 'en',
    articleSecondaryLang: (j['articleSecondaryLang'] as String?) ?? '',
    ttsSpeed: (j['ttsSpeed'] as num?)?.toDouble() ?? 1.0,
    expStartTab: (j['expStartTab'] as String?) ?? 'off',
    expProgressBar: (j['expProgressBar'] as bool?) ?? false,
    expFocusMode: (j['expFocusMode'] as bool?) ?? false,
    expSwipeArticles: (j['expSwipeArticles'] as bool?) ?? false,
    expAutoHistory: (j['expAutoHistory'] as bool?) ?? false,
    expCompactHome: (j['expCompactHome'] as bool?) ?? false,
    expSerifEverywhere: (j['expSerifEverywhere'] as bool?) ?? false,
    expReduceData: (j['expReduceData'] as bool?) ?? false,
    lastTab: (j['lastTab'] as num?)?.toInt() ?? 0,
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
      'Wickora/1.6.11 (Android; contact: abybijo1978@gmail.com)';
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
        'generator': 'search',
        'gsrsearch': query,
        'gsrnamespace': '0',
        'gsrlimit': '25',
        'prop': 'pageimages|description',
        'piprop': 'thumbnail',
        'pithumbsize': '160',
      }),
    ) as Map<String, dynamic>;
    final hits = parseSearchHits(data);
    _searchCache[cacheKey] = _CacheEntry(hits, DateTime.now());
    return hits;
  }

  /// Articles inside a Wikipedia category, with thumbnails.
  static Future<List<SearchHit>> categoryMembers(
    String lang,
    String category,
  ) async {
    final data = await _getJson(
      _api(lang, {
        'action': 'query',
        'generator': 'categorymembers',
        'gcmtitle': 'Category:$category',
        'gcmtype': 'page',
        'gcmnamespace': '0',
        'gcmlimit': '30',
        'prop': 'pageimages|description',
        'piprop': 'thumbnail',
        'pithumbsize': '160',
      }),
    ) as Map<String, dynamic>;
    return parseSearchHits(data);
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
    // Text first: summary and body fetch start together, never
    // one waiting on the other. Summary paints title/description
    // as soon as it lands; body text follows; images load after.
    final summaryFuture = () async {
      try {
        final summary = await _getJson(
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
        return summary;
      } catch (_) {
        return null;
      }
    }();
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
    final summary = await summaryFuture;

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

    // Parse off the UI thread: regex over a full article was
    // blocking first paint on long pages.
    final parsed = await compute(parseMobileHtml, html);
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

  /// Short summary for link preview.
  static Future<Article> summary(String lang, String title) async {
    final data = await _getJson(
      _rest(lang, 'page/summary/${_titlePath(title)}'),
    ) as Map<String, dynamic>;
    final titles = data['titles'] as Map<String, dynamic>?;
    return Article(
      title:
          (titles?['normalized'] as String?) ??
          (data['title'] as String?) ??
          title,
      lang: lang,
      description: (data['description'] as String?) ?? '',
      extract: (data['extract'] as String?) ?? '',
      thumbnail: (data['thumbnail'] as Map?)?['source'] as String?,
    );
  }

  /// Equivalent article title in [targetLang], or null.
  static Future<String?> langlink(
    String lang,
    String title,
    String targetLang,
  ) async {
    final data = await _getJson(
      _api(lang, {
        'action': 'query',
        'prop': 'langlinks',
        'lllang': targetLang,
        'lllimit': '1',
        'redirects': '1',
        'titles': title,
      }),
    ) as Map<String, dynamic>;
    final pages = ((data['query'] as Map?)?['pages'] as List?) ?? const [];
    if (pages.isEmpty) return null;
    final links = ((pages.first as Map)['langlinks'] as List?) ?? const [];
    if (links.isEmpty) return null;
    return (links.first as Map)['title'] as String?;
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
  Map<String, ReadingPosition> _positions = {};
  List<String> _searchHistory = [];
  List<Article> _offline = [];
  List<String> _history = [];
  Map<String, String> _articleLangMemory = {};
  Timer? _themeTimer;
  final _homeKey = GlobalKey<_HomePageState>();

  String get _effectiveTheme => _settings.autoTheme
      ? themeForHour(
          DateTime.now().hour,
          dayStart: _settings.autoDayStart,
          nightStart: _settings.autoNightStart,
          sepiaEvening: _settings.autoSepiaEvening,
        )
      : _settings.theme;

  Palette get pal => Palette.of(
    ReadingTheme.values.firstWhere(
      (t) => t.name == _effectiveTheme,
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

  @override
  void dispose() {
    _themeTimer?.cancel();
    super.dispose();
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
    final library = await store.readJson('library.json');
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
      _loadLibrary(library);
      Haptics.enabled = _settings.haptics;
      if (_settings.autoTheme) {
        _themeTimer = Timer.periodic(const Duration(minutes: 1), (_) {
          if (mounted) setState(() {});
        });
      }
      _tab = switch (_settings.expStartTab) {
        'search' => 1,
        'saved' => 2,
        'last' => _settings.lastTab.clamp(0, 3),
        _ => 0,
      };
      _booted = true;
    });
    if (_settings.openLastArticle && _recent.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) openArticle(_recent.first);
      });
    }
  }

  void _loadLibrary(Map<String, dynamic> library) {
    _positions = {
      for (final e in ((library['positions'] as List?) ?? const []))
        ReadingPosition.fromJson(e as Map<String, dynamic>)
            .key: ReadingPosition.fromJson(
          e,
        ),
    };
    _searchHistory = List<String>.of(
      ((library['searchHistory'] as List?) ?? const []).cast<String>(),
    );
    _offline = List<Article>.of(
      ((library['offline'] as List?) ?? const []).map(
        (e) => Article.fromJson(e as Map<String, dynamic>),
      ),
    );
    _history = List<String>.of(
      ((library['history'] as List?) ?? const []).cast<String>(),
    );
    _articleLangMemory = Map<String, String>.from(
      (library['articleLang'] as Map?)?.cast<String, String>() ?? const {},
    );
  }

  Map<String, dynamic> _libraryJson() => {
    'positions': _positions.values.map((e) => e.toJson()).toList(),
    'searchHistory': _searchHistory,
    'offline': _offline.map((a) => a.toJson()).toList(),
    'history': _history,
    'articleLang': _articleLangMemory,
  };

  Future<void> _persistLibrary() =>
      _store?.writeJson('library.json', _libraryJson()) ?? Future.value();

  void _savePosition(ReadingPosition pos) {
    _positions[pos.key] = pos;
    if (_positions.length > 60) {
      final sorted = _positions.values.toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _positions = {for (final e in sorted.take(60)) e.key: e};
    }
    _persistLibrary();
  }

  bool isOffline(Article a) => _offline.any((o) => o.key == a.key);

  bool toggleOffline(Article a) {
    final was = isOffline(a);
    setState(() {
      if (was) {
        _offline.removeWhere((o) => o.key == a.key);
      } else {
        final bytes = utf8.encode(jsonEncode(a.toJson())).length;
        _offline.insert(
          0,
          a.copyWith(
            offlineAt: DateTime.now().millisecondsSinceEpoch,
            offlineBytes: bytes,
          ),
        );
      }
    });
    _persistLibrary();
    return !was;
  }

  void deleteOffline(Article a) {
    setState(() => _offline.removeWhere((o) => o.key == a.key));
    _persistLibrary();
  }

  void _recordSearch(String q) {
    if (!_settings.searchHistoryEnabled) return;
    setState(() => _searchHistory = addSearchHistory(_searchHistory, q));
    _persistLibrary();
  }

  String exportBackupText() => const JsonEncoder.withIndent('  ').convert(
    encodeBackup(
      settings: _settings.toJson(),
      saved: _saved,
      folders: _folders,
      recent: _recent,
      library: _libraryJson(),
    ),
  );

  void importBackup(Map<String, dynamic> data) {
    setState(() {
      _settings = ReaderSettings.fromJson(
        (data['settings'] as Map).cast<String, dynamic>(),
      );
      _saved = List<Article>.of(
        ((data['saved'] as List?) ?? const []).map(
          (e) => Article.fromJson(e as Map<String, dynamic>),
        ),
      );
      _folders = List<SavedFolder>.of(
        ((data['folders'] as List?) ?? const []).map(
          (e) => SavedFolder.fromJson(e as Map<String, dynamic>),
        ),
      );
      _recent = List<String>.of(
        ((data['recent'] as List?) ?? const []).cast<String>(),
      );
      _loadLibrary(
        ((data['library'] as Map?) ?? const {}).cast<String, dynamic>(),
      );
      Haptics.enabled = _settings.haptics;
    });
    _store?.writeJson('settings.json', _settings.toJson());
    _persistSaved();
    _persistLibrary();
    _store?.writeJson('recent.json', {'titles': _recent});
    if (_settings.dailyNotif) {
      _channel
          .invokeMethod('scheduleDailyNotification', {
            'hour': _settings.dailyNotifHour,
            'minute': _settings.dailyNotifMinute,
            'title': 'Today on Wikipedia',
            'body': "Open Wickora for today's featured article.",
          })
          .catchError((_) => null);
    } else {
      _channel.invokeMethod('cancelDailyNotification').catchError((_) => null);
    }
  }

  void _updateSettings(void Function(ReaderSettings) change) {
    setState(() => change(_settings));
    Haptics.enabled = _settings.haptics;
    if (_settings.autoTheme && _themeTimer == null) {
      _themeTimer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!_settings.autoTheme) {
      _themeTimer?.cancel();
      _themeTimer = null;
    }
    _settings.changed();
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
    Haptics.tap();
    return !was;
  }

  void addToFolder(Article a, String folderId) {
    Haptics.tap();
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

  void openArticle(
    String title, {
    String? lang,
    Article? offline,
    List<String>? swipeTitles,
    bool replace = false,
  }) {
    if (offline == null && lang == null) {
      final remembered =
          _articleLangMemory['${_settings.articlePrimaryLang}:$title'];
      if (remembered != null && remembered.contains(':')) {
        final split = remembered.indexOf(':');
        lang = remembered.substring(0, split);
        title = remembered.substring(split + 1);
      }
    }
    final route = MaterialPageRoute(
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
        initialPosition: _positions['${lang ?? _settings.lang}:$title'],
        onPosition: _savePosition,
        isOffline: isOffline,
        onToggleOffline: toggleOffline,
        swipeTitles: swipeTitles,
        articleLangMemory: _articleLangMemory,
        onArticleLang: (key, value) {
          _articleLangMemory[key] = value;
          _persistLibrary();
        },
      ),
    );
    if (replace) {
      _navigatorKey.currentState?.pushReplacement(route);
    } else {
      _navigatorKey.currentState?.push(route);
    }
    _noteRecent(title);
    if (_settings.expAutoHistory) {
      setState(() {
        _history = List<String>.of(_history)
          ..remove(title)
          ..insert(0, title);
        if (_history.length > 100) _history = _history.sublist(0, 100);
      });
      _persistLibrary();
    }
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
          brightness: _effectiveTheme == 'dark'
              ? Brightness.dark
              : Brightness.light,
          surface: p.bg,
        ),
        fontFamily: _settings.expSerifEverywhere ? _serif : null,
        fontFamilyFallback: _settings.expSerifEverywhere
            ? _serifFallback
            : _sansFallback,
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
              reduceAnimations: _settings.reduceAnimations,
              onDone: () => _updateSettings((s) => s.onboardingDone = true),
            )
          : PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop) return;
                if (_tab == 0 && (_homeKey.currentState?.hasQuery ?? false)) {
                  _homeKey.currentState!.clearSearch();
                } else if (_tab != 0) {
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
                                    key: _homeKey,
                                    pal: p,
                                    lang: _settings.lang,
                                    recent: _recent,
                                    positions: _positions.values.toList(),
                                    onOpen: openArticle,
                                    settings: _settings,
                                  ),
                                  SearchPage(
                                    pal: p,
                                    lang: _settings.lang,
                                    settings: _settings,
                                    onOpen: openArticle,
                                    searchHistory: _searchHistory,
                                    onRecordSearch: _recordSearch,
                                    onClearSearchHistory: () {
                                      setState(() => _searchHistory = []);
                                      _persistLibrary();
                                    },
                                  ),
                                  SavedPage(
                                    pal: p,
                                    saved: _saved,
                                    folders: _folders,
                                    settings: _settings,
                                    onSettings: _updateSettings,
                                    onOpen: (a) =>
                                        openArticle(a.title, lang: a.lang),
                                    onOpenOffline: (a) => openArticle(
                                      a.title,
                                      lang: a.lang,
                                      offline: a,
                                    ),
                                    onRemove: toggleSaved,
                                    onCreateFolder: createFolder,
                                    onRenameFolder: renameFolder,
                                    onDeleteFolder: deleteFolder,
                                    offline: _offline,
                                    onDeleteOffline: deleteOffline,
                                    history: _history,
                                  ),
                                  SettingsPage(
                                    pal: p,
                                    palOf: () => pal,
                                    settings: _settings,
                                    onSettings: _updateSettings,
                                    onClearHistory: () {
                                      setState(() => _recent = []);
                                      _store?.writeJson('recent.json', {
                                        'titles': <String>[],
                                      });
                                    },
                                    onExportBackup: exportBackupText,
                                    onImportBackup: importBackup,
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
                  showIcons: _settings.showTabIcons,
                  onTap: (i) {
                    Haptics.tap();
                    setState(() => _tab = i);
                    _updateSettings((st) => st.lastTab = i);
                  },
                ),
              ),
            ),
    );
  }
}

/// Bottom tab bar on its own surface, clearly separated from the
/// Android navigation bar (gesture or three-button) by colour,
/// a top hairline and the system bottom inset.
class _WordNav extends StatelessWidget {
  const _WordNav({
    required this.pal,
    required this.index,
    required this.showIcons,
    required this.onTap,
  });
  final Palette pal;
  final int index;
  final bool showIcons;
  final ValueChanged<int> onTap;

  static const _tabs = <(String, IconData, IconData)>[
    ('Home', Icons.home_outlined, Icons.home),
    ('Search', Icons.search_outlined, Icons.search),
    ('Saved', Icons.bookmark_border, Icons.bookmark),
    ('Settings', Icons.settings_outlined, Icons.settings),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: pal.greyPill,
        border: Border(top: BorderSide(color: pal.faint)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: Row(
            children: [
              for (var i = 0; i < _tabs.length; i++) Expanded(child: _tab(i)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tab(int i) {
    final (label, icon, activeIcon) = _tabs[i];
    final selected = i == index;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? pal.bg : Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          splashColor: pal.highlight,
          highlightColor: pal.highlight,
          onTap: () => onTap(i),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: showIcons ? 7 : 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showIcons)
                  Icon(
                    selected ? activeIcon : icon,
                    size: 23,
                    color: selected ? pal.ink : pal.muted,
                  )
                else
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: selected ? pal.ink : Colors.transparent,
                    ),
                  ),
                SizedBox(height: showIcons ? 3 : 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: showIcons ? 12.5 : 15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? pal.ink : pal.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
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
    required this.positions,
    required this.onOpen,
    required this.settings,
  });
  final Palette pal;
  final String lang;
  final List<String> recent;
  final List<ReadingPosition> positions;
  final ReaderSettings settings;
  final OpenArticle onOpen;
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

  bool get hasQuery => _hasQuery;

  /// System back on Home while searching: clear back to dashboard.
  void clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    _onSearchChanged('');
  }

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

  List<Widget> _homeSection(String key, Palette pal) {
    final st = widget.settings;
    switch (key) {
      case 'continue':
        final items = widget.positions.where((e) => e.unfinished).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        if (!st.showContinue || items.isEmpty) return const [];
        return [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 30, 24, 6),
            child: Text(
              'CONTINUE READING',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.4,
                color: pal.muted,
              ),
            ),
          ),
          for (final e in items.take(5))
            _ArticleRow(
              pal: pal,
              title: e.title,
              note: e.section.isEmpty
                  ? '${(e.progress * 100).round()}% read'
                  : '${e.section} · ${(e.progress * 100).round()}% read',
              thumbnail: st.imagesVisible && e.thumbnail != null
                  ? st.img(e.thumbnail, 'thumb')
                  : null,
              compact: st.expCompactHome,
              onTap: () => widget.onOpen(e.title, lang: e.lang),
            ),
        ];
      case 'featured':
        return [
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
                      if (widget.settings.imagesVisible &&
                          _featured!.thumbnail != null)
                        Image.network(
                          widget.settings.img(_featured!.thumbnail, 'hero'),
                          cacheWidth:
                              (MediaQuery.sizeOf(context).width *
                                      MediaQuery.devicePixelRatioOf(context))
                                  .round(),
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
        ];
      case 'most':
        return [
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
        ];
      case 'onthisday':
        return [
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
        ];
      default:
        return const [];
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
              thumbnail: widget.settings.imagesVisible
                  ? widget.settings.img(hit.thumbnail, 'thumb')
                  : null,
              placeholder: widget.settings.imagesVisible,
              compact: widget.settings.expCompactHome,
              onTap: () => widget.onOpen(
                hit.title,
                swipeTitles: _hits.map((e) => e.title).toList(),
              ),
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
          for (final key in widget.settings.homeSections)
            ..._homeSection(key, pal),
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
    this.placeholder = false,
    this.compact = false,
    required this.onTap,
  });
  final Palette pal;
  final String title;
  final String note;
  final String? thumbnail;

  /// Keep a calm placeholder tile when there is no thumbnail, so
  /// search rows stay aligned.
  final bool placeholder;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          if (thumbnail != null) {
            precacheImage(
              NetworkImage(thumbnail!),
              context,
            ).then((_) {}, onError: (_) {});
          }
          onTap();
        },
        splashColor: pal.highlight,
        highlightColor: pal.highlight,
        child: Container(
          constraints: BoxConstraints(minHeight: compact ? 48 : 64),
          padding: EdgeInsets.fromLTRB(
            24,
            compact ? 8 : 14,
            24,
            compact ? 8 : 14,
          ),
          child: Row(
            children: [
              if (thumbnail != null || placeholder) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: thumbnail != null
                      ? Image.network(
                          thumbnail!,
                          cacheWidth:
                              ((compact ? 40 : 56) *
                                      MediaQuery.devicePixelRatioOf(context))
                                  .round(),
                          width: compact ? 40 : 56,
                          height: compact ? 40 : 56,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => _placeholderTile(),
                        )
                      : _placeholderTile(),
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
                        fontSize: compact ? 18 : 21,
                        fontWeight: FontWeight.w700,
                        color: pal.ink,
                      ),
                    ),
                    if (note.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.35,
                          color: pal.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _placeholderTile() {
    return Container(
      width: compact ? 40 : 56,
      height: compact ? 40 : 56,
      color: pal.greyPill,
      alignment: Alignment.center,
      child: Icon(Icons.article_outlined, size: 24, color: pal.muted),
    );
  }
}

// ---------------------------------------------------------------- search

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.pal,
    required this.lang,
    required this.settings,
    required this.onOpen,
    required this.searchHistory,
    required this.onRecordSearch,
    required this.onClearSearchHistory,
  });
  final Palette pal;
  final String lang;
  final ReaderSettings settings;
  final OpenArticle onOpen;
  final List<String> searchHistory;
  final ValueChanged<String> onRecordSearch;
  final VoidCallback onClearSearchHistory;
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  Timer? _debounce;
  List<SearchHit> _hits = [];
  bool _loading = false;
  String? _error;

  bool get _hasQuery => _controller.text.trim().isNotEmpty;

  static const _categoryIcons = <String, IconData>{
    'Science': Icons.science_outlined,
    'History': Icons.history_edu_outlined,
    'Geography': Icons.public_outlined,
    'Arts': Icons.palette_outlined,
    'Technology': Icons.memory_outlined,
    'Sports': Icons.sports_soccer_outlined,
    'People': Icons.people_outline,
    'Nature': Icons.eco_outlined,
    'Culture': Icons.theater_comedy_outlined,
    'Mathematics': Icons.calculate_outlined,
  };

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    setState(() {});
    if (q.trim().isEmpty) {
      setState(() {
        _hits = [];
        _error = null;
        _loading = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _run(q));
  }

  Future<void> _run(String q, {bool record = false}) async {
    if (q.trim().isEmpty) return;
    if (record) widget.onRecordSearch(q.trim());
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

  void _openCategory(String name) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CategoryPage(
          pal: widget.pal,
          lang: widget.lang,
          category: name,
          settings: widget.settings,
          onOpen: widget.onOpen,
        ),
      ),
    );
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
          '${languageName(widget.lang)} Wikipedia — search or browse.',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 8),
          child: Container(
            height: 56,
            padding: const EdgeInsets.only(left: 20, right: 6),
            decoration: BoxDecoration(
              color: pal.greyPill,
              borderRadius: BorderRadius.circular(28),
            ),
            child: Row(
              children: [
                Icon(Icons.search, size: 20, color: pal.muted),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _controller,
                    autofocus: false,
                    textInputAction: TextInputAction.search,
                    onChanged: _onChanged,
                    onSubmitted: (q) => _run(q, record: true),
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
                    _controller.clear();
                    _onChanged('');
                  }, filled: false),
                _wordButton(
                  pal,
                  'Search',
                  () => _run(_controller.text, record: true),
                ),
              ],
            ),
          ),
        ),
        if (_loading) LinearProgressIndicator(color: pal.ink),
        Expanded(child: _hasQuery ? _results(pal) : _categories(pal)),
      ],
    );
  }

  Widget _results(Palette pal) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(_error!, style: TextStyle(color: pal.ink, height: 1.45)),
      );
    }
    if (!_loading && _hits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
        child: Text(
          'No results yet. Keep typing or tap Search.',
          style: TextStyle(fontSize: 15, color: pal.muted),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: _hits.length,
      itemBuilder: (_, i) => _ArticleRow(
        pal: pal,
        title: _hits[i].title,
        note: _hits[i].snippet,
        thumbnail: widget.settings.imagesVisible
            ? widget.settings.img(_hits[i].thumbnail, 'thumb')
            : null,
        placeholder: widget.settings.imagesVisible,
        compact: widget.settings.expCompactHome,
        onTap: () => widget.onOpen(
          _hits[i].title,
          swipeTitles: _hits.map((e) => e.title).toList(),
        ),
      ),
    );
  }

  Widget _categories(Palette pal) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 32),
      children: [
        if (widget.settings.searchHistoryEnabled &&
            widget.searchHistory.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  'RECENT SEARCHES',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.4,
                    color: pal.muted,
                  ),
                ),
              ),
              _wordButton(
                pal,
                'Clear history',
                widget.onClearSearchHistory,
                filled: false,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final q in widget.searchHistory)
                _wordButton(pal, q, () {
                  _controller.text = q;
                  _onChanged(q);
                  _run(q, record: true);
                }, filled: false),
            ],
          ),
          const SizedBox(height: 28),
        ],
        Text(
          'BROWSE CATEGORIES',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.4,
            color: pal.muted,
          ),
        ),
        const SizedBox(height: 14),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: 1.28,
          ),
          itemCount: browseCategories.length,
          itemBuilder: (_, i) {
            final (name, sub) = browseCategories[i];
            return Material(
              color: pal.highlight,
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                splashColor: pal.greyPill,
                highlightColor: pal.greyPill,
                onTap: () => _openCategory(name),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        _categoryIcons[name] ?? Icons.category_outlined,
                        size: 26,
                        color: pal.ink,
                      ),
                      const Spacer(),
                      Text(
                        name,
                        style: TextStyle(
                          fontFamily: _serif,
                          fontFamilyFallback: _serifFallback,
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: pal.ink,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        sub,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.35,
                          color: pal.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Articles inside one Wikipedia category.
class CategoryPage extends StatefulWidget {
  const CategoryPage({
    super.key,
    required this.pal,
    required this.lang,
    required this.category,
    required this.settings,
    required this.onOpen,
  });
  final Palette pal;
  final String lang;
  final String category;
  final ReaderSettings settings;
  final OpenArticle onOpen;
  @override
  State<CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<CategoryPage> {
  List<SearchHit> _hits = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final hits = await WikiApi.categoryMembers(widget.lang, widget.category);
      if (!mounted) return;
      setState(() {
        _hits = hits;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not reach Wikipedia. $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    return Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
              child: _wordButton(
                pal,
                'Back',
                () => Navigator.of(context).pop(),
                filled: false,
              ),
            ),
            _pageHeader(
              pal,
              widget.category,
              '${languageName(widget.lang)} Wikipedia category.',
            ),
            if (_loading)
              Padding(
                padding: const EdgeInsets.only(top: 56),
                child: Center(child: CircularProgressIndicator(color: pal.ink)),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _error!,
                      style: TextStyle(color: pal.ink, height: 1.45),
                    ),
                    const SizedBox(height: 16),
                    _wordButton(pal, 'Try again', _load),
                  ],
                ),
              )
            else if (_hits.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 0),
                child: Text(
                  'No articles found in this category on '
                  '${languageName(widget.lang)} Wikipedia yet.',
                  style: TextStyle(color: pal.muted, height: 1.45),
                ),
              )
            else
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.only(top: 10, bottom: 28),
                  itemCount: _hits.length,
                  itemBuilder: (_, i) => _ArticleRow(
                    pal: pal,
                    title: _hits[i].title,
                    note: _hits[i].snippet,
                    thumbnail: widget.settings.imagesVisible
                        ? widget.settings.img(_hits[i].thumbnail, 'thumb')
                        : null,
                    placeholder: widget.settings.imagesVisible,
                    compact: widget.settings.expCompactHome,
                    onTap: () => widget.onOpen(
                      _hits[i].title,
                      swipeTitles: _hits.map((e) => e.title).toList(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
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
    required this.offline,
    required this.onOpenOffline,
    required this.onDeleteOffline,
    required this.history,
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
  final List<Article> offline;
  final ValueChanged<Article> onOpenOffline;
  final ValueChanged<Article> onDeleteOffline;
  final List<String> history;
  @override
  State<SavedPage> createState() => _SavedPageState();
}

class _SavedPageState extends State<SavedPage> {
  String? _openFolderId; // null = root view
  int _savedTab = 0; // 0 Saved, 1 Offline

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
                      cacheWidth: (220 * MediaQuery.devicePixelRatioOf(context))
                          .round(),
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

  List<Widget> _offlineSection() {
    if (widget.offline.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
          child: Text(
            'Nothing downloaded yet. Open an article and use '
            'Save offline in the top bar or article options.',
            style: TextStyle(fontSize: 16, height: 1.45, color: pal.muted),
          ),
        ),
      ];
    }
    String size(int? bytes) {
      if (bytes == null) return '';
      if (bytes < 1024) return '$bytes B';
      if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }

    return [
      for (final a in widget.offline)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
          child: Row(
            children: [
              Icon(Icons.offline_pin_outlined, size: 24, color: pal.ink),
              const SizedBox(width: 12),
              Expanded(
                child: InkWell(
                  onTap: () => widget.onOpenOffline(a),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        a.title,
                        style: TextStyle(
                          fontFamily: _serif,
                          fontFamilyFallback: _serifFallback,
                          fontSize: 21,
                          fontWeight: FontWeight.w700,
                          color: pal.ink,
                        ),
                      ),
                      Text(
                        '${languageName(a.lang)} · ${size(a.offlineBytes)}',
                        style: TextStyle(fontSize: 14, color: pal.muted),
                      ),
                    ],
                  ),
                ),
              ),
              InkWell(
                onTap: () => widget.onDeleteOffline(a),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Text(
                    'Delete',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: pal.ink,
                      decoration: TextDecoration.underline,
                      decorationColor: pal.muted,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final grid = widget.settings.savedView == 'grid';
    final sort = widget.settings.savedSort;
    final openFolder = _openFolderId == null
        ? null
        : widget.folders.where((f) => f.id == _openFolderId).firstOrNull;
    final articles = _savedTab == 1
        ? <Article>[]
        : sortSaved(
            widget.saved.where((a) => a.folderId == _openFolderId).toList(),
            sort,
          );
    return Stack(
      children: [
        ListView(
          children: [
            _pageHeader(
              pal,
              _savedTab == 1 ? 'Offline' : (openFolder?.name ?? 'Saved'),
              _savedTab == 1
                  ? 'Downloaded to this phone. No network needed.'
                  : openFolder == null
                  ? 'Kept on this phone, organised your way.'
                  : 'Folder inside Saved.',
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
              child: Container(
                height: 56,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: pal.greyPill,
                  borderRadius: BorderRadius.circular(28),
                ),
                child: Row(
                  children: [
                    for (final (index, label) in const [
                      (0, 'Saved'),
                      (1, 'Offline'),
                    ])
                      Expanded(
                        child: Material(
                          key: ValueKey('saved-tab-$label'),
                          color: _savedTab == index
                              ? pal.pill
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(24),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(24),
                            splashColor: pal.highlight,
                            highlightColor: pal.highlight,
                            onTap: () => setState(() => _savedTab = index),
                            child: Center(
                              child: Text(
                                label,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: _savedTab == index
                                      ? pal.onPill
                                      : pal.ink,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (_savedTab == 1) ..._offlineSection(),
            if (_savedTab == 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (openFolder != null)
                      _wordButton(
                        pal,
                        'Back to Saved',
                        () => setState(() => _openFolderId = null),
                        filled: false,
                      ),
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
            if (_savedTab == 0 &&
                openFolder == null &&
                widget.folders.isNotEmpty) ...[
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
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                  child: Material(
                    color: pal.highlight,
                    borderRadius: BorderRadius.circular(20),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      splashColor: pal.greyPill,
                      highlightColor: pal.greyPill,
                      onTap: () => setState(() => _openFolderId = f.id),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 12, 16),
                        child: Row(
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: pal.greyPill,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.folder_outlined,
                                size: 24,
                                color: pal.ink,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    f.name,
                                    style: TextStyle(
                                      fontFamily: _serif,
                                      fontFamilyFallback: _serifFallback,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w700,
                                      color: pal.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${widget.saved.where((a) => a.folderId == f.id).length} articles',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: pal.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            InkWell(
                              customBorder: const CircleBorder(),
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
                                padding: const EdgeInsets.all(8),
                                child: Icon(
                                  Icons.drive_file_rename_outline,
                                  size: 20,
                                  color: pal.muted,
                                  semanticLabel: 'Rename folder',
                                ),
                              ),
                            ),
                            InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () => widget.onDeleteFolder(f.id),
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                  color: pal.muted,
                                  semanticLabel: 'Delete folder',
                                ),
                              ),
                            ),
                            Icon(
                              Icons.chevron_right,
                              size: 20,
                              color: pal.muted,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
            if (articles.isNotEmpty && openFolder == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 30, 24, 2),
                child: Text(
                  widget.folders.isEmpty ? 'ARTICLES' : 'SAVED ARTICLES',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.4,
                    color: pal.muted,
                  ),
                ),
              ),
            if (_savedTab == 0 && articles.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
                child: Text(
                  openFolder == null
                      ? 'Nothing saved yet. Open an article and tap Save.'
                      : 'This folder is empty. Use Add to folder on an article.',
                  style: TextStyle(
                    fontSize: 16,
                    height: 1.45,
                    color: pal.muted,
                  ),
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
            if (_savedTab == 0 &&
                widget.settings.expAutoHistory &&
                widget.history.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 34, 24, 2),
                child: Text(
                  'HISTORY',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.4,
                    color: pal.muted,
                  ),
                ),
              ),
              for (final t in widget.history.take(20))
                _ArticleRow(
                  pal: pal,
                  title: t,
                  note: '',
                  compact: widget.settings.expCompactHome,
                  onTap: () => widget.onOpen(
                    Article(title: t, lang: widget.settings.lang),
                  ),
                ),
            ],
            const SizedBox(height: 110),
          ],
        ),
        if (_savedTab == 0)
          Positioned(
            right: 20,
            bottom: 18,
            child: Material(
              color: pal.pill,
              elevation: 5,
              shadowColor: Colors.black.withValues(alpha: 0.28),
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () async {
                  final name = await _folderNameDialog('New folder');
                  if (name != null && name.isNotEmpty) {
                    widget.onCreateFolder(name);
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 15,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add, size: 21, color: pal.onPill),
                      const SizedBox(width: 8),
                      Text(
                        'New folder',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: pal.onPill,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------- settings

/// Actual brand glyphs drawn at one size: GitHub Octocat,
/// Instagram camera, Buy Me a Coffee cup, and @ for email.
class _BrandIcon extends StatelessWidget {
  const _BrandIcon(this.kind, this.color);
  final String kind; // github | instagram | coffee | email
  final Color color;
  @override
  Widget build(BuildContext context) {
    if (kind == 'email') {
      return Text(
        '@',
        style: TextStyle(
          fontSize: 30,
          height: 1,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      );
    }
    return CustomPaint(
      size: const Size(30, 30),
      painter: _BrandPainter(kind, color),
    );
  }
}

class _BrandPainter extends CustomPainter {
  _BrandPainter(this.kind, this.color);
  final String kind;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4;
    final w = size.width, h = size.height;
    switch (kind) {
      case 'github':
        // Octocat: round head, pointed ears, sitting body/tail.
        final path = Path()
          ..moveTo(w * .22, h * .30)
          ..lineTo(w * .18, h * .08)
          ..lineTo(w * .38, h * .18)
          ..quadraticBezierTo(w * .50, h * .12, w * .62, h * .18)
          ..lineTo(w * .82, h * .08)
          ..lineTo(w * .78, h * .30)
          ..quadraticBezierTo(w * .88, h * .48, w * .80, h * .62)
          ..quadraticBezierTo(w * .86, h * .82, w * .68, h * .90)
          ..lineTo(w * .62, h * .78)
          ..lineTo(w * .56, h * .92)
          ..lineTo(w * .44, h * .92)
          ..lineTo(w * .38, h * .78)
          ..lineTo(w * .32, h * .90)
          ..quadraticBezierTo(w * .14, h * .82, w * .20, h * .62)
          ..quadraticBezierTo(w * .12, h * .48, w * .22, h * .30)
          ..close();
        canvas.drawPath(path, paint);
      case 'instagram':
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(w * .08, h * .08, w * .84, h * .84),
            Radius.circular(w * .26),
          ),
          stroke,
        );
        canvas.drawCircle(Offset(w / 2, h / 2), w * .20, stroke);
        canvas.drawCircle(Offset(w * .76, h * .24), 2.2, paint);
      case 'coffee':
        final cup = Path()
          ..moveTo(w * .16, h * .30)
          ..lineTo(w * .72, h * .30)
          ..lineTo(w * .66, h * .78)
          ..quadraticBezierTo(w * .64, h * .88, w * .54, h * .88)
          ..lineTo(w * .34, h * .88)
          ..quadraticBezierTo(w * .24, h * .88, w * .22, h * .78)
          ..close();
        canvas.drawPath(cup, paint);
        canvas.drawArc(
          Rect.fromLTWH(w * .66, h * .36, w * .28, h * .34),
          -1.2,
          2.4,
          false,
          stroke,
        );
        canvas.drawLine(
          Offset(w * .12, h * .95),
          Offset(w * .80, h * .95),
          stroke,
        );
    }
  }

  @override
  bool shouldRepaint(_BrandPainter old) =>
      old.kind != kind || old.color != color;
}

/// Collapsed language picker: a few rows, Show all with a
/// plain down chevron, and auto-retract once scrolled away.
class _LanguageGroup extends StatefulWidget {
  const _LanguageGroup({
    required this.pal,
    required this.selected,
    required this.labelOf,
    required this.onPick,
    this.includeSystem = false,
  });
  final Palette pal;
  final String selected;
  final String Function(String, String, String) labelOf;
  final ValueChanged<String> onPick;
  final bool includeSystem;
  @override
  State<_LanguageGroup> createState() => _LanguageGroupState();
}

class _LanguageGroupState extends State<_LanguageGroup> {
  bool _expanded = false;
  final _key = GlobalKey();

  bool _onScroll(ScrollNotification n) {
    if (!_expanded) return false;
    final ctx = _key.currentContext;
    final box = ctx?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return false;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    final viewH = MediaQuery.sizeOf(context).height;
    if (bottom < 0 || top > viewH) {
      setState(() => _expanded = false);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    final entries = <(String, String)>[
      if (widget.includeSystem) ('', 'System language'),
      for (final (code, name, native) in wikiLanguages)
        (code, widget.labelOf(code, name, native)),
    ];
    // Selected first so the collapsed rows always show it.
    entries.sort((a, b) {
      if (a.$1 == widget.selected) return -1;
      if (b.$1 == widget.selected) return 1;
      return 0;
    });
    final shown = _expanded ? entries : entries.take(8).toList();
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Padding(
        key: _key,
        padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final (code, label) in shown)
                  _wordButton(
                    pal,
                    label,
                    () => widget.onPick(code),
                    filled: widget.selected == code,
                  ),
              ],
            ),
            const SizedBox(height: 6),
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      size: 22,
                      color: pal.ink,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _expanded ? 'Show less' : 'Show all',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: pal.ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.pal,
    required this.palOf,
    required this.settings,
    required this.onSettings,
    required this.onClearHistory,
    required this.onExportBackup,
    required this.onImportBackup,
  });
  final Palette pal;

  /// Live palette, so a pushed settings sub-page follows theme
  /// changes made inside it.
  final Palette Function() palOf;
  final ReaderSettings settings;
  final void Function(void Function(ReaderSettings)) onSettings;
  final VoidCallback onClearHistory;
  final String Function() onExportBackup;
  final void Function(Map<String, dynamic>) onImportBackup;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _storageStatus = ValueNotifier<String>('Checking…');
  Palette get pal => widget.palOf();
  ReaderSettings get s => widget.settings;

  @override
  void initState() {
    super.initState();
    _refreshStorageStatus();
  }

  @override
  void dispose() {
    _storageStatus.dispose();
    super.dispose();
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
      _storageStatus.value = _statusText(status);
    } catch (_) {
      _storageStatus.value =
          'PDFs save to Downloads/Wickora through the system '
          'Downloads folder.';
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
    _storageStatus.value = _statusText(status);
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

  Future<void> _applyDailyNotification() async {
    if (!s.dailyNotif) {
      try {
        await _channel.invokeMethod('cancelDailyNotification');
      } catch (_) {}
      return;
    }
    String? permission;
    try {
      permission = await _channel.invokeMethod<String>(
        'requestNotificationPermission',
      );
    } catch (_) {}
    if (permission == 'denied') {
      widget.onSettings((st) => st.dailyNotif = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Notifications are off for Wickora. Allow them in '
              'app settings to use the daily article.',
            ),
          ),
        );
      }
      return;
    }
    var title = 'Today on Wikipedia';
    var body = 'Open Wickora for today\'s featured article.';
    try {
      final (featured, _, _) = await WikiApi.feed(s.lang);
      if (featured != null) {
        title = featured.title;
        body = featured.description.isEmpty
            ? 'Today\'s featured article on Wikipedia.'
            : featured.description;
      }
    } catch (_) {}
    try {
      await _channel.invokeMethod('scheduleDailyNotification', {
        'hour': s.dailyNotifHour,
        'minute': s.dailyNotifMinute,
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  Future<void> _exportBackup() async {
    try {
      final name = await _channel.invokeMethod<String>('exportTextFile', {
        'fileName': 'wickora-backup.json',
        'content': widget.onExportBackup(),
      });
      if (mounted && name != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Backup saved: $name')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the backup.')),
        );
      }
    }
  }

  Future<void> _importBackup() async {
    String? text;
    try {
      text = await _channel.invokeMethod<String>('importTextFile');
    } catch (_) {}
    if (text == null || text.isEmpty || !mounted) return;
    Map<String, dynamic> data;
    try {
      data = decodeBackup(text);
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That file is not a Wickora backup.')),
      );
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: pal.bg,
        title: Text(
          'Restore this backup?',
          style: TextStyle(color: pal.ink, fontWeight: FontWeight.w700),
        ),
        content: Text(
          'Saved articles, folders, settings and history on this '
          'phone will be replaced by the backup.',
          style: TextStyle(color: pal.ink, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('Cancel', style: TextStyle(color: pal.muted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              'Restore',
              style: TextStyle(color: pal.ink, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
    if (confirm == true) {
      widget.onImportBackup(data);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Backup restored.')));
      }
    }
  }

  String _timeLabel(int hour, int minute) {
    final h = hour % 12 == 0 ? 12 : hour % 12;
    final m = minute.toString().padLeft(2, '0');
    return '$h:$m ${hour < 12 ? 'AM' : 'PM'}';
  }

  Widget _hourRow(
    String title,
    int hour,
    int minute,
    void Function(int, int) set,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: pal.ink,
              ),
            ),
          ),
          _wordButton(pal, 'Earlier', () {
            final total = (hour * 60 + minute - 30) % (24 * 60);
            set(total ~/ 60, total % 60);
          }, filled: false),
          const SizedBox(width: 8),
          Text(
            _timeLabel(hour, minute),
            style: TextStyle(fontWeight: FontWeight.w700, color: pal.ink),
          ),
          const SizedBox(width: 8),
          _wordButton(pal, 'Later', () {
            final total = (hour * 60 + minute + 30) % (24 * 60);
            set(total ~/ 60, total % 60);
          }, filled: false),
        ],
      ),
    );
  }

  // ---------------------------------------------------------- pieces

  Widget _label(String t, {double top = 30}) => Padding(
    padding: EdgeInsets.fromLTRB(24, top, 24, 14),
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

  Widget _toggle(
    String title,
    String sub,
    bool value,
    ValueChanged<bool> set, {
    IconData? icon,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      child: Row(
        children: [
          if (icon != null) ...[
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: pal.greyPill,
                borderRadius: BorderRadius.circular(14),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 21, color: pal.ink),
            ),
            const SizedBox(width: 12),
          ],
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
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    sub,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      color: pal.muted,
                    ),
                  ),
                ],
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

  Widget _arrowButton(
    Palette pal,
    IconData icon,
    String tip,
    VoidCallback? onTap,
  ) {
    final enabled = onTap != null;
    return Tooltip(
      message: tip,
      child: Material(
        color: Colors.transparent,
        shape: StadiumBorder(
          side: BorderSide(color: enabled ? pal.ink : pal.faint),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 52,
            height: 44,
            child: Icon(icon, size: 24, color: enabled ? pal.ink : pal.faint),
          ),
        ),
      ),
    );
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
    child: Text(
      text,
      style: TextStyle(fontSize: 15, height: 1.5, color: pal.muted),
    ),
  );

  Widget _actionRow(
    IconData icon,
    String title,
    String sub,
    VoidCallback onTap,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      child: Material(
        color: pal.highlight,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          splashColor: pal.greyPill,
          highlightColor: pal.greyPill,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: pal.greyPill,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, size: 23, color: pal.ink),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: pal.ink,
                        ),
                      ),
                      if (sub.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          sub,
                          style: TextStyle(fontSize: 13.5, color: pal.muted),
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, size: 21, color: pal.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------- root

  void _openSection(
    String title,
    String subtitle,
    IconData icon,
    List<Widget> Function() content,
  ) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _SettingsSubPage(
          palOf: widget.palOf,
          settings: s,
          title: title,
          subtitle: subtitle,
          icon: icon,
          content: content,
        ),
      ),
    );
  }

  String get _themeName => s.theme[0].toUpperCase() + s.theme.substring(1);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: s,
      builder: (context, _) {
        final p = pal;
        final rows = <(IconData, String, String, List<Widget> Function())>[
          (
            Icons.palette_outlined,
            'Appearance',
            '$_themeName theme · tab icons ${s.showTabIcons ? 'on' : 'off'}',
            _appearanceContent,
          ),
          (
            Icons.menu_book_outlined,
            'Reading',
            'Text ${(s.textScale * 100).round()}% · ${s.lineSpacing} spacing',
            _readingContent,
          ),
          (
            Icons.dynamic_feed_outlined,
            'Home',
            'Featured, most read and on this day',
            _homeContent,
          ),
          (
            Icons.translate,
            'Language',
            '${languageName(s.lang)} Wikipedia',
            _languageContent,
          ),
          (
            Icons.bookmark_border,
            'Saved',
            '${s.savedView == 'grid' ? 'Grid' : 'List'} view · sorted by ${s.savedSort}',
            _savedContent,
          ),
          (
            Icons.download_outlined,
            'Downloads',
            s.downloadDirUri.isEmpty
                ? 'PDFs to Downloads/Wickora'
                : 'PDFs to ${s.downloadDirName}',
            _downloadsContent,
          ),
          (
            Icons.storage_outlined,
            'Storage',
            'Backup, permission, cache and history',
            _storageContent,
          ),
          (
            Icons.science_outlined,
            'Experimental',
            'Early features, all off by default',
            _experimentalContent,
          ),
          (
            Icons.info_outline,
            'About',
            'Version 1.6.11 — Sandpaper',
            _aboutContent,
          ),
        ];
        return ListView(
          padding: const EdgeInsets.only(bottom: 36),
          children: [
            _pageHeader(p, 'Settings', 'Reading, your way.'),
            const SizedBox(height: 10),
            for (final (icon, title, sub, content) in rows)
              _actionRow(
                icon,
                title,
                sub,
                () => _openSection(title, sub, icon, content),
              ),
          ],
        );
      },
    );
  }

  // ---------------------------------------------------------- sections

  List<Widget> _appearanceContent() => [
    _label('THEME', top: 22),
    _choices(
      const [('light', 'Light'), ('sepia', 'Sepia'), ('dark', 'Dark')],
      s.theme,
      (v) => widget.onSettings((st) => st.theme = v),
    ),
    _toggle(
      'Show icons on tabs',
      'Icons above Home, Search, Saved and Settings. Labels always stay.',
      s.showTabIcons,
      (v) => widget.onSettings((st) => st.showTabIcons = v),
      icon: Icons.tab_outlined,
    ),
    _toggle(
      'Reduce animations',
      'Calmer tab and scrolling motion.',
      s.reduceAnimations,
      (v) => widget.onSettings((st) => st.reduceAnimations = v),
      icon: Icons.animation_outlined,
    ),
    _toggle(
      'Show images',
      'Turn off to save data.',
      s.showImages,
      (v) => widget.onSettings((st) => st.showImages = v),
      icon: Icons.image_outlined,
    ),
    _toggle(
      'Auto theme by time',
      'Light by day, dark at night. Off by default; your manual '
          'theme returns when this is off.',
      s.autoTheme,
      (v) => widget.onSettings((st) => st.autoTheme = v),
      icon: Icons.schedule_outlined,
    ),
    if (s.autoTheme) ...[
      _note(
        'Auto theme is on. Manual theme buttons apply again when it is off.',
      ),
      _hourRow('Day starts', s.autoDayStart, 0, (h, m) {
        widget.onSettings((st) => st.autoDayStart = h);
      }),
      _hourRow('Night starts', s.autoNightStart, 0, (h, m) {
        widget.onSettings((st) => st.autoNightStart = h);
      }),
      _toggle(
        'Sepia evening',
        'Sepia for the two hours before night.',
        s.autoSepiaEvening,
        (v) => widget.onSettings((st) => st.autoSepiaEvening = v),
        icon: Icons.wb_twilight_outlined,
      ),
    ],
    _toggle(
      'Haptics',
      'A light tap on save, folder add and tab change.',
      s.haptics,
      (v) {
        widget.onSettings((st) => st.haptics = v);
        if (v) Haptics.tap();
      },
      icon: Icons.vibration_outlined,
    ),
  ];

  List<Widget> _readingContent() => [
    _label('TEXT SIZE', top: 22),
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
          fontFamilyFallback: s.bodySerif ? _serifFallback : _sansFallback,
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
      icon: Icons.link_outlined,
    ),
    _toggle(
      'Justify text',
      'Straight edges on both sides.',
      s.justify,
      (v) => widget.onSettings((st) => st.justify = v),
      icon: Icons.format_align_justify,
    ),
    _note('Image quality'),
    _choices(
      const [('low', 'Low'), ('standard', 'Standard'), ('high', 'High')],
      s.imageQuality,
      (v) => widget.onSettings((st) => st.imageQuality = v),
    ),
    _note('Preload images on'),
    _choices(
      const [
        ('mobile', 'Mobile Data'),
        ('wifi', 'Wi-Fi Only'),
        ('any', 'Any Network'),
      ],
      s.preloadImages,
      (v) => widget.onSettings((st) => st.preloadImages = v),
    ),
    _note(
      'Articles always show text first. Preloading only decides '
      'when pictures may load ahead in the background.',
    ),
    _note('Contents position'),
    _choices(
      const [('bottom', 'Bottom pill'), ('side', 'Side tab')],
      s.contentsPosition,
      (v) => widget.onSettings((st) => st.contentsPosition = v),
    ),
    _note('Listen speed'),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        children: [
          Expanded(
            child: Slider(
              value: s.ttsSpeed,
              min: 0.6,
              max: 1.6,
              divisions: 10,
              activeColor: pal.ink,
              onChanged: (v) => widget.onSettings((st) => st.ttsSpeed = v),
            ),
          ),
          Text(
            '${s.ttsSpeed.toStringAsFixed(1)}x',
            style: TextStyle(fontWeight: FontWeight.w700, color: pal.ink),
          ),
        ],
      ),
    ),
  ];

  List<Widget> _homeContent() => [
    _label('HOME SECTIONS', top: 22),
    _toggle(
      'Featured article',
      '',
      s.showFeatured,
      (v) => widget.onSettings((st) => st.showFeatured = v),
      icon: Icons.star_outline,
    ),
    _toggle(
      'Most read today',
      '',
      s.showMostRead,
      (v) => widget.onSettings((st) => st.showMostRead = v),
      icon: Icons.trending_up_outlined,
    ),
    _toggle(
      'On this day',
      '',
      s.showOnThisDay,
      (v) => widget.onSettings((st) => st.showOnThisDay = v),
      icon: Icons.today_outlined,
    ),
    _toggle(
      'Open last article on launch',
      'Return to your most recent article.',
      s.openLastArticle,
      (v) => widget.onSettings((st) => st.openLastArticle = v),
      icon: Icons.history_outlined,
    ),
    _toggle(
      'Continue reading',
      'Unfinished articles at your place in Home.',
      s.showContinue,
      (v) => widget.onSettings((st) => st.showContinue = v),
      icon: Icons.bookmark_added_outlined,
    ),
    _label('HOME LAYOUT ORDER'),
    // Rows glide to their new place; end arrows stay visible
    // but disabled, never disappearing.
    Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
      child: SizedBox(
        height: s.homeSections.length * 56,
        child: Stack(
          children: [
            for (var i = 0; i < s.homeSections.length; i++)
              AnimatedPositioned(
                key: ValueKey('home-order-${s.homeSections[i]}'),
                duration: s.reduceAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 380),
                curve: Curves.easeOutCubic,
                top: i * 56,
                left: 0,
                right: 0,
                height: 56,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        const {
                          'continue': 'Continue reading',
                          'featured': 'Featured article',
                          'most': 'Most read today',
                          'onthisday': 'On this day',
                        }[s.homeSections[i]]!,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: pal.ink,
                        ),
                      ),
                    ),
                    _arrowButton(
                      pal,
                      Icons.keyboard_arrow_up,
                      'Move up',
                      i > 0
                          ? () {
                              final order = s.homeSections;
                              final item = order.removeAt(i);
                              order.insert(i - 1, item);
                              widget.onSettings(
                                (st) => st.homeOrder = order.join(','),
                              );
                            }
                          : null,
                    ),
                    const SizedBox(width: 8),
                    _arrowButton(
                      pal,
                      Icons.keyboard_arrow_down,
                      'Move down',
                      i < s.homeSections.length - 1
                          ? () {
                              final order = s.homeSections;
                              final item = order.removeAt(i);
                              order.insert(i + 1, item);
                              widget.onSettings(
                                (st) => st.homeOrder = order.join(','),
                              );
                            }
                          : null,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
    _toggle(
      'Search history',
      'Recent searches in the Search tab.',
      s.searchHistoryEnabled,
      (v) => widget.onSettings((st) => st.searchHistoryEnabled = v),
      icon: Icons.manage_search_outlined,
    ),
    _toggle(
      'Daily article notification',
      'One quiet notification with the featured article.',
      s.dailyNotif,
      (v) {
        widget.onSettings((st) => st.dailyNotif = v);
        _applyDailyNotification();
      },
      icon: Icons.notifications_outlined,
    ),
    if (s.dailyNotif)
      _hourRow('Notification time', s.dailyNotifHour, s.dailyNotifMinute, (
        h,
        m,
      ) {
        widget.onSettings((st) {
          st.dailyNotifHour = h;
          st.dailyNotifMinute = m;
        });
        _applyDailyNotification();
      }),
  ];

  List<Widget> _languageContent() => [
    _label('APP LANGUAGE', top: 22),
    _note(
      'Current: ${languageName(s.lang)} (${WikiApiConfig.host(s.lang)}). '
      'Feed, search, categories and articles follow this language.',
    ),
    _LanguageGroup(
      pal: pal,
      selected: s.lang,
      labelOf: (code, name, native) =>
          native == name ? name : '$name · $native',
      onPick: (code) => widget.onSettings((st) => st.lang = code),
    ),
    _label('ARTICLE LANGUAGE PAIR'),
    _note(
      'The translate button on an article switches only that '
      'article between these two languages. The app language '
      'above never changes.',
    ),
    _note('Primary article language'),
    _LanguageGroup(
      pal: pal,
      selected: s.articlePrimaryLang,
      labelOf: (code, name, native) => name,
      onPick: (code) => widget.onSettings((st) => st.articlePrimaryLang = code),
    ),
    _note(
      'Secondary article language'
      '${s.articleSecondaryLang.isEmpty ? ' (system language)' : ''}',
    ),
    _LanguageGroup(
      pal: pal,
      selected: s.articleSecondaryLang,
      includeSystem: true,
      labelOf: (code, name, native) => name,
      onPick: (code) =>
          widget.onSettings((st) => st.articleSecondaryLang = code),
    ),
  ];

  List<Widget> _savedContent() => [
    _label('DEFAULT VIEW', top: 22),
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
  ];

  List<Widget> _downloadsContent() => [
    _label('PDF IMAGE QUALITY', top: 22),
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
        runSpacing: 10,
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
  ];

  List<Widget> _storageContent() => [
    ValueListenableBuilder<String>(
      valueListenable: _storageStatus,
      builder: (_, status, __) => _note(status),
    ),
    Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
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
            ScaffoldMessenger.of(context)
                .showSnackBar(const SnackBar(content: Text('Cache cleared.')));
          }, filled: false),
          _wordButton(pal, 'Export backup', _exportBackup, filled: false),
          _wordButton(pal, 'Restore backup', _importBackup, filled: false),
          _wordButton(pal, 'Clear reading history', () {
            widget.onClearHistory();
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Reading history cleared.')),
            );
          }, filled: false),
        ],
      ),
    ),
  ];

  void _showChangelog() {
    final p = pal;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width),
      builder: (sheetContext) => Container(
        width: double.infinity,
        height: MediaQuery.sizeOf(sheetContext).height * 0.86,
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            Center(
              child: Container(
                width: 44,
                height: 5,
                decoration: BoxDecoration(
                  color: p.faint,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Changelog',
                      style: TextStyle(
                        fontFamily: _serif,
                        fontFamilyFallback: _serifFallback,
                        fontSize: 32,
                        fontWeight: FontWeight.w700,
                        color: p.ink,
                      ),
                    ),
                  ),
                  Material(
                    color: p.greyPill,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => Navigator.of(sheetContext).pop(),
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Icon(Icons.close, size: 20, color: p.ink),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  24,
                  12,
                  24,
                  MediaQuery.of(sheetContext).padding.bottom + 28,
                ),
                children: [
                  for (final (version, name, date, changes) in changelogEntries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 26),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Version $version — $name',
                                  style: TextStyle(
                                    fontFamily: _serif,
                                    fontFamilyFallback: _serifFallback,
                                    fontSize: 21,
                                    fontWeight: FontWeight.w700,
                                    color: p.ink,
                                  ),
                                ),
                              ),
                              if (version == '1.6.11')
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.pill,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    'Current',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: p.onPill,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            date,
                            style: TextStyle(fontSize: 13.5, color: p.muted),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            changes,
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.55,
                              color: p.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _experimentalContent() => [
    Padding(
      padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: pal.highlight,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: pal.faint),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_rounded, size: 26, color: pal.ink),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Experimental features are still being developed '
                'and refined. They may behave unexpectedly or '
                'break certain features. If something misbehaves, '
                'turn the feature off and the app returns to '
                'normal. Your saved articles and settings stay '
                'safe either way.',
                style: TextStyle(fontSize: 14.5, height: 1.5, color: pal.ink),
              ),
            ),
          ],
        ),
      ),
    ),
    _label('START TAB'),
    _choices(
      const [
        ('off', 'Home (default)'),
        ('home', 'Home'),
        ('search', 'Search'),
        ('saved', 'Saved'),
        ('last', 'Last used'),
      ],
      s.expStartTab,
      (v) => widget.onSettings((st) => st.expStartTab = v),
    ),
    _toggle(
      'Reading progress bar',
      'A thin line showing how far through the article you are.',
      s.expProgressBar,
      (v) => widget.onSettings((st) => st.expProgressBar = v),
      icon: Icons.linear_scale_outlined,
    ),
    _toggle(
      'Focus mode',
      'Controls hide while reading; tap the article to show them.',
      s.expFocusMode,
      (v) => widget.onSettings((st) => st.expFocusMode = v),
      icon: Icons.center_focus_strong_outlined,
    ),
    _toggle(
      'Swipe between articles',
      'Swipe sideways through a list of articles.',
      s.expSwipeArticles,
      (v) => widget.onSettings((st) => st.expSwipeArticles = v),
      icon: Icons.swipe_outlined,
    ),
    _toggle(
      'Auto-save history',
      'Every article you open, listed in Saved.',
      s.expAutoHistory,
      (v) => widget.onSettings((st) => st.expAutoHistory = v),
      icon: Icons.history_outlined,
    ),
    _toggle(
      'Compact home',
      'Denser rows for fast scanning.',
      s.expCompactHome,
      (v) => widget.onSettings((st) => st.expCompactHome = v),
      icon: Icons.view_list_outlined,
    ),
    _toggle(
      'Serif everywhere',
      'Serif for interface text too.',
      s.expSerifEverywhere,
      (v) => widget.onSettings((st) => st.expSerifEverywhere = v),
      icon: Icons.font_download_outlined,
    ),
    _toggle(
      'Reduce data mode',
      'Small images, no feed pictures, text first.',
      s.expReduceData,
      (v) => widget.onSettings((st) => st.expReduceData = v),
      icon: Icons.data_saver_on_outlined,
    ),
  ];

  List<Widget> _aboutContent() {
    final p = pal;
    Widget heading(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 26, bottom: 8),
      child: Row(
        children: [
          Icon(icon, size: 20, color: p.ink),
          const SizedBox(width: 10),
          Text(
            text,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: p.ink,
            ),
          ),
        ],
      ),
    );
    Widget body(String text) =>
        Text(text, style: TextStyle(fontSize: 15, height: 1.55, color: p.ink));
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: p.pill,
                borderRadius: BorderRadius.circular(18),
              ),
              alignment: Alignment.center,
              child: Text(
                'W',
                style: TextStyle(
                  fontFamily: _serif,
                  fontSize: 42,
                  fontWeight: FontWeight.w700,
                  color: p.onPill,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Wickora',
              style: TextStyle(
                fontFamily: _serif,
                fontFamilyFallback: _serifFallback,
                fontSize: 30,
                fontWeight: FontWeight.w700,
                color: p.ink,
              ),
            ),
            Text(
              'Version 1.6.11 — Sandpaper',
              style: TextStyle(fontSize: 15, color: p.muted),
            ),
            heading(Icons.menu_book_outlined, 'About the application'),
            body(
              'Wickora is a calm Wikipedia reader: forty-character '
              'lines, quiet underlined links, Contents as the main '
              'labelled action, saved folders for offline reading, '
              'and clean PDF downloads with no watermark.',
            ),
            heading(Icons.gavel_outlined, 'Licences'),
            body(
              'Article content comes from Wikipedia and is available '
              'under the Creative Commons Attribution-ShareAlike '
              'licence (CC BY-SA). Wickora is an independent reader, '
              'not affiliated with Wikipedia or the Wikimedia '
              'Foundation. Bundled fonts (Lora, Noto Serif Malayalam, '
              'Noto Sans Malayalam) are under the SIL Open Font '
              'Licence.',
            ),
          ],
        ),
      ),
      _actionRow(
        Icons.history_outlined,
        'Changelog',
        'Every version, named and dated',
        _showChangelog,
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            heading(Icons.person_outline, 'About the developer'),
            // Name largest, both bold and centred.
            const SizedBox(height: 4),
            Center(
              child: Text(
                'Built with Love',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.ink,
                ),
              ),
            ),
            Center(
              child: Text(
                'Aby Bijo',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: _serif,
                  fontFamilyFallback: _serifFallback,
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  color: p.ink,
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 92,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (kind, label, url) in const [
                    ('github', 'GitHub', 'https://github.com/AbyBijo'),
                    (
                      'instagram',
                      'Instagram',
                      'https://www.instagram.com/aby_bijo/',
                    ),
                    ('email', 'Email', 'mailto:abybijo1978@gmail.com'),
                    ('coffee', 'Coffee', 'https://buymeacoffee.com/AbyBijo'),
                  ]) ...[
                    Expanded(
                      child: Material(
                        color: p.highlight,
                        borderRadius: BorderRadius.circular(20),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(20),
                          splashColor: p.greyPill,
                          highlightColor: p.greyPill,
                          onTap: () async {
                            try {
                              await _channel.invokeMethod('openUrl', {
                                'url': url,
                              });
                            } catch (_) {}
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 14,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _BrandIcon(kind, p.ink),
                                const SizedBox(height: 8),
                                Text(
                                  label,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: p.ink,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (label != 'Coffee') const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            heading(Icons.lightbulb_outline, 'Inspiration'),
            body(
              'Inspiration from Mahsa Nasiri, whose Wikipedia '
              'redesign concept set the reading principles: line '
              'length around forty characters, quiet underline '
              'links, and a word label for the main action.',
            ),
          ],
        ),
      ),
      _actionRow(
        Icons.camera_alt_outlined,
        'Mahsa Nasiri on Instagram',
        '@uidesignmahsa',
        () async {
          try {
            await _channel.invokeMethod('openUrl', {
              'url': 'https://www.instagram.com/uidesignmahsa/',
            });
          } catch (_) {}
        },
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: _wordButton(
            p,
            'Replay onboarding',
            () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (routeContext) => OnboardingPage(
                  pal: pal,
                  reduceAnimations: s.reduceAnimations,
                  onDone: () => Navigator.of(routeContext).pop(),
                ),
              ),
            ),
            filled: false,
          ),
        ),
      ),
    ];
  }
}

/// One settings category on its own page.
class _SettingsSubPage extends StatelessWidget {
  const _SettingsSubPage({
    required this.palOf,
    required this.settings,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.content,
  });
  final Palette Function() palOf;
  final ReaderSettings settings;
  final String title;
  final String subtitle;
  final IconData icon;
  final List<Widget> Function() content;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: settings,
      builder: (context, _) {
        final pal = palOf();
        return Scaffold(
          backgroundColor: pal.bg,
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 48),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _wordButton(
                      pal,
                      'Back',
                      () => Navigator.of(context).pop(),
                      filled: false,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 54,
                        height: 54,
                        decoration: BoxDecoration(
                          color: pal.greyPill,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        alignment: Alignment.center,
                        child: Icon(icon, size: 27, color: pal.ink),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                fontFamily: _serif,
                                fontFamilyFallback: _serifFallback,
                                fontSize: 34,
                                height: 1.1,
                                fontWeight: FontWeight.w700,
                                color: pal.ink,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitle,
                              style: TextStyle(
                                fontSize: 14.5,
                                color: pal.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
                  child: Divider(color: pal.ink, thickness: 1.6, height: 1),
                ),
                ...content(),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------- onboarding

class OnboardingPage extends StatefulWidget {
  const OnboardingPage({
    super.key,
    required this.pal,
    required this.onDone,
    this.reduceAnimations = false,
  });
  final Palette pal;
  final VoidCallback onDone;
  final bool reduceAnimations;
  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  int _page = 0;
  static const _pages = [
    (
      'Wickora',
      'This is your Wikipedia. Rebuilt in a way you actually '
          'want to read.',
    ),
    (
      'Read without fighting the page',
      'Even long articles stay easy to follow. Jump to the part '
          'you need, pick up where you stopped, and read in your '
          'own language.',
    ),
    (
      'Yours to keep',
      'Save what you want and come back to it. Read it later, '
          'even without internet. No account, and nothing watching '
          'you read.',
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
              AnimatedScale(
                scale: widget.reduceAnimations ? 1 : 1 + _page * 0.03,
                duration: widget.reduceAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 420),
                curve: Curves.easeOutCubic,
                child: AnimatedRotation(
                  turns: widget.reduceAnimations ? 0 : _page * 0.008,
                  duration: widget.reduceAnimations
                      ? Duration.zero
                      : const Duration(milliseconds: 420),
                  curve: Curves.easeOutCubic,
                  child: Container(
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
                ),
              ),
              const Spacer(),
              AnimatedSwitcher(
                duration: widget.reduceAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 380),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0.04, 0.02),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: Column(
                  key: ValueKey(_page),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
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
                      style: TextStyle(
                        fontSize: 18,
                        height: 1.55,
                        color: pal.ink,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
              Row(
                children: [
                  for (var i = 0; i < _pages.length; i++)
                    AnimatedContainer(
                      duration: widget.reduceAnimations
                          ? Duration.zero
                          : const Duration(milliseconds: 320),
                      curve: Curves.easeOutCubic,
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

typedef OpenArticle = void Function(
  String, {
  String? lang,
  Article? offline,
  List<String>? swipeTitles,
  bool replace,
});

/// One lazily-built unit of an article: a heading, a paragraph,
/// or an image. Flattening sections into blocks lets the article
/// list build only what is near the screen.
class _ArticleBlock {
  const _ArticleBlock.heading(this.section)
    : paragraph = null,
      image = null,
      paraIndex = -1,
      boldLead = false;
  const _ArticleBlock.para(
    this.paragraph,
    this.paraIndex, {
    this.boldLead = false,
  }) : section = null,
       image = null;
  const _ArticleBlock.image(this.image)
    : section = null,
      paragraph = null,
      paraIndex = -1,
      boldLead = false;
  final Section? section;
  final String? paragraph;
  final ArticleImage? image;
  final int paraIndex;
  final bool boldLead;
}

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
    this.initialPosition,
    this.onPosition,
    this.isOffline,
    this.onToggleOffline,
    this.swipeTitles,
    this.articleLangMemory = const {},
    this.onArticleLang,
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
  final ReadingPosition? initialPosition;
  final ValueChanged<ReadingPosition>? onPosition;
  final bool Function(Article)? isOffline;
  final bool Function(Article)? onToggleOffline;
  final List<String>? swipeTitles;
  final Map<String, String> articleLangMemory;
  final void Function(String, String)? onArticleLang;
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
  List<_ArticleBlock> _blocks = [];
  final Map<Section, int> _blockOfSection = {};
  double _lastTrackOffset = -999;
  bool _showTextCapsule = false;
  String _selectedText = '';
  String _current = 'Introduction';
  late String _lang;
  late String _title;
  bool _restoredPosition = false;
  bool _controlsVisible = true;
  double _progress = 0;
  bool _speaking = false;
  bool _imagesReady = false;
  Timer? _imagesTimer;
  int _speakingParagraph = -1;
  List<String> _ttsSentences = [];
  List<int> _ttsParagraphOf = [];

  @override
  void initState() {
    super.initState();
    _lang = widget.lang;
    _title = widget.title;
    _scroll.addListener(_trackCurrent);
    _scroll.addListener(_savePositionSoon);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'ttsProgress') {
        final index = (call.arguments as num?)?.toInt() ?? -1;
        if (mounted && index >= 0 && index < _ttsParagraphOf.length) {
          setState(() => _speakingParagraph = _ttsParagraphOf[index]);
        }
      } else if (call.method == 'ttsDone') {
        if (mounted) {
          setState(() {
            _speaking = false;
            _speakingParagraph = -1;
          });
        }
      }
      return null;
    });
    if (widget.offline != null && widget.offline!.extract.isNotEmpty) {
      _setArticle(widget.offline!);
      _imagesReady = true;
      _restorePosition();
    } else if (!widget.debugStayLoading) {
      _load();
    }
  }

  @override
  void dispose() {
    _positionTimer?.cancel();
    _imagesTimer?.cancel();
    _savePosition();
    if (_speaking) {
      _channel.invokeMethod('ttsStop').catchError((_) => null);
    }
    _scroll.dispose();
    super.dispose();
  }

  Timer? _positionTimer;
  void _savePositionSoon() {
    if (_scroll.hasClients && _scroll.position.maxScrollExtent > 0) {
      final p = (_scroll.offset / _scroll.position.maxScrollExtent).clamp(
        0.0,
        1.0,
      );
      if (widget.settings.expProgressBar &&
          (p - _progress).abs() > 0.005 &&
          mounted) {
        setState(() => _progress = p);
      }
    }
    _positionTimer?.cancel();
    _positionTimer = Timer(const Duration(milliseconds: 600), _savePosition);
  }

  void _savePosition() {
    final a = _article;
    if (a == null || !_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    widget.onPosition?.call(
      ReadingPosition(
        title: a.title,
        lang: a.lang,
        offset: _scroll.offset,
        section: _current,
        progress: max > 0 ? (_scroll.offset / max).clamp(0.0, 1.0) : 0,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        thumbnail: a.thumbnail,
        description: a.description,
      ),
    );
  }

  void _restorePosition() {
    if (_restoredPosition) return;
    _restoredPosition = true;
    final pos = widget.initialPosition;
    if (pos == null || pos.offset < 40) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(pos.offset.clamp(0, _scroll.position.maxScrollExtent));
    });
  }

  void _setArticle(Article a) {
    _article = a;
    _sections = a.sections.isNotEmpty ? a.sections : parseSections(a.extract);
    _keys.clear();
    _blocks = [];
    _blockOfSection.clear();
    var paraIndex = 0;
    void addSection(Section sec) {
      _keys[sec] = GlobalKey();
      _blockOfSection[sec] = _blocks.length;
      _blocks.add(_ArticleBlock.heading(sec));
      for (final para in sec.paragraphs) {
        _blocks.add(
          _ArticleBlock.para(
            para,
            paraIndex++,
            boldLead: sec.level == 1 && para == sec.paragraphs.first,
          ),
        );
      }
      if (widget.settings.imagesVisible) {
        for (final image in sec.images) {
          _blocks.add(_ArticleBlock.image(image));
        }
      }
    }

    for (final s in _sections) {
      addSection(s);
      for (final c in s.children) {
        addSection(c);
      }
    }
    if (_sections.isNotEmpty) _current = _sections.first.title;
  }

  /// Text paints first. Images follow in the background: at
  /// once (with precache) when the preload setting allows this
  /// network, otherwise after a short delay so reading starts
  /// without waiting on pictures. Nothing preloads by default
  /// beyond the Wi-Fi-only choice.
  Future<void> _scheduleImages(Article a) async {
    var network = 'none';
    try {
      network = await _channel.invokeMethod<String>('networkType') ?? 'none';
    } catch (_) {}
    if (!mounted) return;
    if (preloadAllowed(widget.settings.preloadImages, network)) {
      final urls = <String?>[
        a.thumbnail,
        for (final image in a.images.take(6)) image.url,
      ];
      for (final url in urls) {
        if (url == null || url.isEmpty) continue;
        precacheImage(
          NetworkImage(widget.settings.img(url, 'section')),
          context,
        ).catchError((_) {});
      }
      setState(() => _imagesReady = true);
    } else {
      _imagesTimer?.cancel();
      _imagesTimer = Timer(const Duration(milliseconds: 900), () {
        if (mounted) setState(() => _imagesReady = true);
      });
    }
  }

  Future<void> _load() async {
    try {
      final a = await WikiApi.article(
        _lang,
        _title,
        onSummary: (summary) {
          if (mounted && _article == null) {
            setState(() => _setArticle(summary));
          }
        },
      ).timeout(WikiApiConfig.articleTimeout);
      if (!mounted) return;
      setState(() => _setArticle(a));
      _restorePosition();
      _scheduleImages(a);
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
    if (!_scroll.hasClients) return;
    // Scroll guard: tracking every pixel rebuilds the page and
    // was part of the scroll lag. 32px steps are plenty.
    if ((_scroll.offset - _lastTrackOffset).abs() < 32) return;
    _lastTrackOffset = _scroll.offset;
    String? found;
    for (final s in _sections) {
      for (final section in [s, ...s.children]) {
        final ctx = _keys[section]?.currentContext;
        if (ctx == null) continue;
        final box = ctx.findRenderObject() as RenderBox?;
        if (box == null || !box.attached) continue;
        final y = box.localToGlobal(Offset.zero).dy;
        if (y < 320) found = section.title;
      }
    }
    if (found != null && found != _current && mounted) {
      setState(() => _current = found!);
    }
  }

  /// Estimated height of one block, used only to land near a
  /// heading that the lazy list has not built yet.
  double _estimateBlock(_ArticleBlock b, double width) {
    final st = widget.settings;
    if (b.section != null) {
      if (b.section!.level <= 1) return 0;
      return b.section!.level == 2 ? 78 : 62;
    }
    if (b.image != null) {
      final captionLines = b.image!.caption.isEmpty
          ? 0
          : (b.image!.caption.length / 42).ceil();
      return (width - 48) * 0.75 + 22 + captionLines * 19 + 8;
    }
    final charsPerLine = 43 / st.textScale;
    final lines = (b.paragraph!.length / charsPerLine).ceil().clamp(1, 999);
    return lines * 18.5 * st.textScale * st.lineHeight + 18;
  }

  double _estimateOffset(Section section, Article a) {
    final size = MediaQuery.sizeOf(context);
    final topPad = MediaQuery.paddingOf(context).top;
    var offset = (widget.settings.imagesVisible && a.thumbnail != null)
        ? size.height * 0.38
        : topPad + 84;
    offset += 6 + (a.title.length / 16).ceil() * 48;
    if (a.description.isNotEmpty) {
      offset += 6 + (a.description.length / 38).ceil() * 22;
    }
    offset += 18 + 44 + 20; // PDF button block
    final target = _blockOfSection[section] ?? 0;
    for (var i = 0; i < target && i < _blocks.length; i++) {
      offset += _estimateBlock(_blocks[i], size.width);
    }
    return offset;
  }

  /// Two-phase Contents/Find jump. Phase one scrolls to the
  /// estimated offset so the lazy list builds the heading;
  /// phase two corrects to the heading's real position.
  Future<void> _jumpTo(Section section) async {
    if (!mounted || _article == null) return;
    setState(() => _current = section.title);
    final topGap = MediaQuery.of(context).padding.top + 72;
    if (!_scroll.hasClients) return;
    final estimate = (_estimateOffset(section, _article!) - topGap).clamp(
      _scroll.position.minScrollExtent,
      _scroll.position.maxScrollExtent,
    );
    if (widget.settings.reduceAnimations) {
      _scroll.jumpTo(estimate);
    } else {
      await _scroll.animateTo(
        estimate,
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeOutCubic,
      );
    }
    for (var attempt = 0; attempt < 16; attempt++) {
      if (!mounted || !_scroll.hasClients) return;
      final ctx = _keys[section]?.currentContext;
      final box = ctx?.findRenderObject() as RenderBox?;
      if (box != null && box.attached) {
        final dy = box.localToGlobal(Offset.zero).dy;
        if ((dy - topGap).abs() <= 6) return;
        _scroll.jumpTo(
          (_scroll.offset + dy - topGap).clamp(
            _scroll.position.minScrollExtent,
            _scroll.position.maxScrollExtent,
          ),
        );
        await WidgetsBinding.instance.endOfFrame;
        continue;
      }
      // Heading still unbuilt: step one viewport toward the
      // estimate side and let the list build more.
      final dir = estimate >= _scroll.offset ? 1 : -1;
      _scroll.jumpTo(
        (_scroll.offset + dir * MediaQuery.sizeOf(context).height * 0.8).clamp(
          _scroll.position.minScrollExtent,
          _scroll.position.maxScrollExtent,
        ),
      );
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  Widget _selectionMenu(
    Article a,
    BuildContext menuContext,
    SelectableRegionState state,
  ) {
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        ContextMenuButtonItem(
          label: 'Copy',
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: _selectedText));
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
  }

  Widget _buildBlock(Article a, _ArticleBlock block, Palette pal) {
    final sec = block.section;
    if (sec != null) {
      if (sec.level <= 1) return SizedBox(key: _keys[sec], height: 0);
      return Padding(
        key: _keys[sec],
        padding: EdgeInsets.only(top: sec.level == 2 ? 30 : 24, bottom: 12),
        child: Text(
          sec.title,
          style: TextStyle(
            fontFamily: _serif,
            fontFamilyFallback: _serifFallback,
            fontSize: sec.level == 2 ? 29 : 23,
            fontWeight: FontWeight.w700,
            color: pal.ink,
          ),
        ),
      );
    }
    if (block.image != null) {
      return _SectionImage(
        pal: pal,
        image: block.image!,
        settings: widget.settings,
        deferred: !_imagesReady,
      );
    }
    // Selection is scoped to one paragraph: a SelectionArea over
    // the whole article made scrolling carry every paragraph.
    return SelectionArea(
      onSelectionChanged: (content) => _selectedText = content?.plainText ?? '',
      contextMenuBuilder: (menuContext, state) =>
          _selectionMenu(a, menuContext, state),
      child: _Paragraph(
        pal: pal,
        text: block.paragraph!,
        links: a.links,
        settings: widget.settings,
        boldLead: block.boldLead,
        leadWord: a.title,
        onLink: (t) => widget.onOpen(t, lang: a.lang),
        onLinkLongPress: _linkPreview,
        highlight: _speakingParagraph == block.paraIndex,
      ),
    );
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
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width),
      builder: (sheetContext) => Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: pal.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: EdgeInsets.fromLTRB(
          24,
          14,
          24,
          MediaQuery.of(sheetContext).padding.bottom + 26,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 5,
                decoration: BoxDecoration(
                  color: pal.faint,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(height: 18),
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
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: Icon(Icons.folder_outlined, color: pal.ink),
                title: Text(
                  f.name,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: pal.ink,
                  ),
                ),
                trailing: Icon(Icons.chevron_right, color: pal.muted),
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
    Widget option(IconData icon, String label, VoidCallback action) => ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(icon, size: 22, color: pal.ink),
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
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width),
      builder: (sheetContext) => Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: pal.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: EdgeInsets.fromLTRB(
          24,
          14,
          24,
          MediaQuery.of(sheetContext).padding.bottom + 26,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 5,
                decoration: BoxDecoration(
                  color: pal.faint,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(height: 18),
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
              Icons.download_outlined,
              _savingPdf ? 'Preparing PDF…' : 'Download PDF',
              _downloadPdf,
            ),
            option(
              saved ? Icons.bookmark : Icons.bookmark_border,
              saved ? 'Remove from Saved' : 'Save article',
              () => _toggleSave(a),
            ),
            option(
              Icons.create_new_folder_outlined,
              'Add to folder',
              () => _showFolderPicker(a),
            ),
            option(
              (widget.isOffline?.call(a) ?? false)
                  ? Icons.offline_pin
                  : Icons.offline_pin_outlined,
              (widget.isOffline?.call(a) ?? false)
                  ? 'Remove from Offline'
                  : 'Save offline',
              () => _toggleOffline(a),
            ),
            option(
              Icons.share_outlined,
              'Share',
              () => _platform('shareText', {'text': '${a.title} — ${a.url}'}),
            ),
            option(
              Icons.open_in_new_outlined,
              'Open in Wikipedia',
              () => _platform('openUrl', {'url': a.url}),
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

  void _toggleOffline(Article a) {
    final now = widget.onToggleOffline?.call(a) ?? false;
    Haptics.tap();
    setState(() {});
    if (now) {
      // Best effort: warm the image cache for offline viewing.
      for (final image in a.images.take(30)) {
        precacheImage(
          NetworkImage(image.url),
          context,
        ).then((_) {}, onError: (_) {});
      }
      if (a.thumbnail != null) {
        precacheImage(
          NetworkImage(a.thumbnail!),
          context,
        ).then((_) {}, onError: (_) {});
      }
    }
    _toast(now ? 'Saved offline on this phone' : 'Removed from Offline');
  }

  String get _secondaryLang {
    final chosen = widget.settings.articleSecondaryLang;
    if (chosen.isNotEmpty) return chosen;
    final system = Platform.localeName.split('_').first.toLowerCase();
    return wikiLanguages.any((l) => l.$1 == system) ? system : 'ml';
  }

  Future<void> _toggleArticleLanguage(Article a) async {
    final primary = widget.settings.articlePrimaryLang;
    final secondary = _secondaryLang;
    final target = a.lang == secondary ? primary : secondary;
    if (target == a.lang) {
      _toast('Primary and secondary languages are the same.');
      return;
    }
    _toast('Looking for ${languageName(target)}…');
    String? equivalent;
    try {
      equivalent = await WikiApi.langlink(a.lang, a.title, target);
    } catch (_) {}
    if (!mounted) return;
    if (equivalent == null) {
      _toast('No ${languageName(target)} version of this article.');
      return;
    }
    widget.onArticleLang?.call('${primary}:${a.title}', '$target:$equivalent');
    setState(() {
      _lang = target;
      _title = equivalent!;
      _article = null;
      _error = null;
      _restoredPosition = true;
    });
    _load();
  }

  List<String> get _paragraphs => [
    for (final s in _sections) ...[
      ...s.paragraphs,
      for (final c in s.children) ...c.paragraphs,
    ],
  ];

  Future<void> _toggleSpeech(Article a) async {
    if (_speaking) {
      try {
        await _channel.invokeMethod('ttsStop');
      } catch (_) {}
      setState(() {
        _speaking = false;
        _speakingParagraph = -1;
      });
      return;
    }
    _ttsSentences = [];
    _ttsParagraphOf = [];
    final paragraphs = _paragraphs;
    for (var i = 0; i < paragraphs.length; i++) {
      for (final sentence in splitSentences(paragraphs[i])) {
        _ttsSentences.add(sentence);
        _ttsParagraphOf.add(i);
      }
    }
    if (_ttsSentences.isEmpty) {
      _toast('Nothing to read aloud here.');
      return;
    }
    setState(() {
      _speaking = true;
      _speakingParagraph = 0;
    });
    try {
      await _channel.invokeMethod('ttsSpeak', {
        'sentences': _ttsSentences,
        'lang': a.lang,
        'speed': widget.settings.ttsSpeed,
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _speaking = false;
          _speakingParagraph = -1;
        });
        _toast('Text to speech is not available on this phone.');
      }
    }
  }

  Future<void> _linkPreview(String title) async {
    final pal = widget.pal;
    Article? summary;
    try {
      summary = await WikiApi.summary(_lang, title);
    } catch (_) {}
    if (!mounted) return;
    final a = summary;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width),
      builder: (sheetContext) => Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: pal.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: EdgeInsets.fromLTRB(
          24,
          14,
          24,
          MediaQuery.of(sheetContext).padding.bottom + 26,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 5,
                decoration: BoxDecoration(
                  color: pal.faint,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (a?.thumbnail != null && widget.settings.imagesVisible) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.network(
                      widget.settings.img(a!.thumbnail, 'thumb'),
                      cacheWidth: (72 * MediaQuery.devicePixelRatioOf(context))
                          .round(),
                      width: 72,
                      height: 72,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                    ),
                  ),
                  const SizedBox(width: 16),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        a?.title ?? title,
                        style: TextStyle(
                          fontFamily: _serif,
                          fontFamilyFallback: _serifFallback,
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          color: pal.ink,
                        ),
                      ),
                      if ((a?.description ?? '').isNotEmpty)
                        Text(
                          a!.description,
                          style: TextStyle(fontSize: 14, color: pal.muted),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if ((a?.extract ?? '').isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(
                a!.extract,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15.5, height: 1.5, color: pal.ink),
              ),
            ],
            const SizedBox(height: 18),
            _wordButton(pal, 'Open article', () {
              Navigator.of(sheetContext).pop();
              widget.onOpen(title, lang: _lang);
            }),
          ],
        ),
      ),
    );
  }

  void _swipeArticle(int direction) {
    final titles = widget.swipeTitles;
    if (titles == null || titles.length < 2) return;
    final index = titles.indexOf(_title);
    if (index < 0) return;
    final next = index + direction;
    if (next < 0 || next >= titles.length) {
      _toast(direction > 0 ? 'Last article in this list' : 'First article');
      return;
    }
    widget.onOpen(
      titles[next],
      lang: _lang,
      swipeTitles: titles,
      replace: true,
    );
  }

  Future<void> _showFind() async {
    final pal = widget.pal;
    final section = await showModalBottomSheet<Section>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width),
      builder: (sheetContext) => _FindSheet(
        pal: pal,
        sections: _sections,
        onJump: (section) => Navigator.of(sheetContext).pop(section),
      ),
    );
    if (section != null) await _jumpTo(section);
  }

  Future<void> _showContents() async {
    final section = await showModalBottomSheet<Section>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width),
      builder: (sheetContext) => _ContentsSheet(
        pal: widget.pal,
        article: _article!,
        sections: _sections,
        current: _current,
        onJump: (section) => Navigator.of(sheetContext).pop(section),
      ),
    );
    // The sheet future completes only after its closing animation,
    // so the scroll below is never fighting the sheet.
    if (section != null) await _jumpTo(section);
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
                    const SizedBox(width: 12),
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
    final focus = widget.settings.expFocusMode;
    final showControls = !focus || _controlsVisible;
    final heroHeight = MediaQuery.of(context).size.height * 0.38;
    return Scaffold(
      backgroundColor: pal.bg,
      body: Stack(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: focus
                ? () => setState(() => _controlsVisible = !_controlsVisible)
                : null,
            onHorizontalDragEnd: widget.settings.expSwipeArticles
                ? (details) {
                    final v = details.primaryVelocity ?? 0;
                    if (v < -350) _swipeArticle(1);
                    if (v > 350) _swipeArticle(-1);
                  }
                : null,
            // Lazy slivers: only blocks near the screen build.
            // The old eager Column built every paragraph, image
            // and link recognizer in the article up front, which
            // is what made long articles scroll like mud.
            child: CustomScrollView(
              controller: _scroll,
              scrollCacheExtent: const ScrollCacheExtent.pixels(1200),
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.settings.imagesVisible && a.thumbnail != null)
                        SizedBox(
                          height: heroHeight,
                          width: double.infinity,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (_imagesReady)
                                Image.network(
                                  widget.settings.img(a.thumbnail, 'hero'),
                                  fit: BoxFit.cover,
                                  cacheWidth:
                                      (MediaQuery.sizeOf(context).width *
                                              MediaQuery.devicePixelRatioOf(
                                                context,
                                              ))
                                          .round()
                                          .clamp(320, 1440),
                                  errorBuilder: (_, __, ___) =>
                                      Container(color: pal.greyPill),
                                )
                              else
                                Container(color: pal.greyPill),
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
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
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
                                ),
                                const SizedBox(width: 12),
                                Tooltip(
                                  message: _speaking
                                      ? 'Stop listening'
                                      : 'Listen to article',
                                  child: Material(
                                    color: pal.greyPill,
                                    shape: const CircleBorder(),
                                    child: InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: () => _toggleSpeech(a),
                                      child: Padding(
                                        padding: const EdgeInsets.all(12),
                                        child: Icon(
                                          _speaking
                                              ? Icons.stop_outlined
                                              : Icons.volume_up_outlined,
                                          size: 24,
                                          color: pal.ink,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (a.description.isNotEmpty) ...[
                              const SizedBox(height: 8),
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
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
                        child: Material(
                          color: pal.ink,
                          borderRadius: BorderRadius.circular(999),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: _savingPdf ? null : _downloadPdf,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 12,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.download_outlined,
                                    size: 20,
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
                    ],
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                  sliver: SliverList.builder(
                    itemCount: _blocks.length,
                    itemBuilder: (context, i) =>
                        RepaintBoundary(child: _buildBlock(a, _blocks[i], pal)),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 36, 24, 130),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Divider(color: pal.faint),
                        const SizedBox(height: 16),
                        Text(
                          'From Wikipedia, available under CC BY-SA. '
                          'Wickora is an independent reader.',
                          style: TextStyle(fontSize: 13, color: pal.muted),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (widget.settings.expProgressBar)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(
                value: _progress,
                minHeight: 3,
                color: pal.ink,
                backgroundColor: pal.faint,
              ),
            ),
          // Floating controls over the hero.
          if (showControls)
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
          if (showControls)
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
                    _floatIcon(
                      (widget.isOffline?.call(a) ?? false)
                          ? Icons.offline_pin
                          : Icons.offline_pin_outlined,
                      'Save offline',
                      () => _toggleOffline(a),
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
          if (showControls && widget.settings.contentsPosition == 'side')
            Positioned(
              right: 0,
              top: MediaQuery.of(context).size.height * 0.42,
              child: Material(
                color: pal.pill,
                borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(18),
                ),
                child: InkWell(
                  onTap: _showContents,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 18,
                    ),
                    child: RotatedBox(
                      quarterTurns: 3,
                      child: Text(
                        'Contents',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: pal.onPill,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          // Bottom bar: Contents is the main labelled action.
          if (showControls)
            Positioned(
              left: 16,
              right: 16,
              bottom: MediaQuery.of(context).padding.bottom + 14,
              child: Row(
                children: [
                  if (widget.settings.contentsPosition != 'side')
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
                  if (widget.settings.contentsPosition != 'side')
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
                          _barIcon(
                            Icons.translate,
                            'Switch article language',
                            pal,
                            () => _toggleArticleLanguage(a),
                          ),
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
          padding: const EdgeInsets.all(12),
          child: Icon(icon, color: Colors.white, size: 22),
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
        // Fixed 46x46 for every icon, three dots included, so
        // the row stays evenly justified.
        child: SizedBox(
          width: 46,
          height: 46,
          child: Center(child: Icon(icon, color: pal.ink, size: 22)),
        ),
      ),
    );
  }
}

/// In-article image with its caption, at reading width.
class _SectionImage extends StatelessWidget {
  const _SectionImage({
    required this.pal,
    required this.image,
    this.settings,
    this.deferred = false,
  });
  final Palette pal;
  final ArticleImage image;
  final ReaderSettings? settings;
  final bool deferred;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width - 48;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Reserved 4:3 space: the page never jumps when the
          // image arrives, and decode happens at reading width.
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: AspectRatio(
              aspectRatio: 4 / 3,
              child: deferred
                  ? Container(color: pal.greyPill)
                  : Image.network(
                      settings?.img(image.url, 'section') ?? image.url,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      cacheWidth:
                          (width * MediaQuery.devicePixelRatioOf(context))
                              .round()
                              .clamp(320, 1200),
                      loadingBuilder: (_, child, progress) => progress == null
                          ? child
                          : Container(color: pal.greyPill),
                      errorBuilder: (_, __, ___) => Container(
                        color: pal.greyPill,
                        child: Icon(
                          Icons.image_not_supported_outlined,
                          color: pal.muted,
                        ),
                      ),
                    ),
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

class _LinkRecognizer extends TapGestureRecognizer {
  _LinkRecognizer({required VoidCallback onTap, required this.onLongPress}) {
    this.onTap = onTap;
  }
  final VoidCallback onLongPress;
  Timer? _timer;
  @override
  void handleTapDown({required PointerDownEvent down}) {
    super.handleTapDown(down: down);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 500), () {
      onLongPress();
      resolve(GestureDisposition.rejected);
    });
  }

  @override
  void handleTapUp({
    required PointerDownEvent down,
    required PointerUpEvent up,
  }) {
    _timer?.cancel();
    super.handleTapUp(down: down, up: up);
  }

  @override
  void handleTapCancel({
    PointerCancelEvent? cancel,
    required PointerDownEvent down,
    required String reason,
  }) {
    _timer?.cancel();
    super.handleTapCancel(cancel: cancel, down: down, reason: reason);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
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
    this.onLinkLongPress,
    this.highlight = false,
    this.boldLead = false,
    this.leadWord,
  });
  final Palette pal;
  final String text;
  final List<String> links;
  final ReaderSettings settings;
  final ValueChanged<String> onLink;
  final ValueChanged<String>? onLinkLongPress;
  final bool highlight;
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
    // Longest link titles first so multi-word links win. The
    // sorted/lowercased link list is cached per article; the old
    // scan re-lowercased every link for every paragraph and
    // copied the remaining text on each hit.
    final prepared = _preparedLinks(links);
    final spans = <InlineSpan>[];
    final lower = text.toLowerCase();
    var pos = 0;
    bool boundary(int at, int len) {
      final beforeOk = at == 0 || !_isLetter(text[at - 1]);
      final end = at + len;
      final afterOk = end >= text.length || !_isLetter(text[end]);
      return beforeOk && afterOk;
    }

    while (pos < text.length) {
      String? hit;
      var hitAt = -1;
      for (final (link, linkLower) in prepared) {
        var at = lower.indexOf(linkLower, pos);
        while (at >= 0 && !boundary(at, link.length)) {
          at = lower.indexOf(linkLower, at + 1);
        }
        if (at >= 0 && (hitAt < 0 || at < hitAt)) {
          hit = link;
          hitAt = at;
          if (at == pos) break;
        }
      }
      if (hit == null || hitAt < 0) {
        spans.add(TextSpan(text: text.substring(pos), style: base));
        break;
      }
      if (hitAt > pos) {
        spans.add(TextSpan(text: text.substring(pos, hitAt), style: base));
      }
      final shown = text.substring(hitAt, hitAt + hit.length);
      final target = hit;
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
          recognizer: _LinkRecognizer(
            onTap: () => onLink(target),
            onLongPress: () => onLinkLongPress?.call(target),
          ),
        ),
      );
      pos = hitAt + hit.length;
    }
    if (spans.isEmpty) spans.add(TextSpan(text: text, style: base));
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: highlight
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 8)
          : EdgeInsets.zero,
      decoration: highlight
          ? BoxDecoration(
              color: pal.highlight,
              borderRadius: BorderRadius.circular(12),
            )
          : null,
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

  static final _linkCache = Expando<List<(String, String)>>();

  static List<(String, String)> _preparedLinks(List<String> links) {
    final cached = _linkCache[links];
    if (cached != null) return cached;
    final prepared = [
      for (final link in links)
        if (link.length >= 3) (link, link.toLowerCase()),
    ]..sort((a, b) => b.$1.length.compareTo(a.$1.length));
    _linkCache[links] = prepared;
    return prepared;
  }

  static bool _isLetter(String ch) {
    final c = ch.codeUnitAt(0);
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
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
      width: double.infinity,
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
                        sizedImageUrl(widget.article.thumbnail, 160),
                        cacheWidth:
                            (52 * MediaQuery.devicePixelRatioOf(context))
                                .round(),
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
      width: double.infinity,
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

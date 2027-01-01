import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wickora/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    final dir = Directory('/tmp/wickora-test');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('wickora/platform'), (
          call,
        ) async {
          if (call.method == 'getFilesDir') return '/tmp/wickora-test';
          return null;
        });
  });

  test('parseSections folds subsections under their section', () {
    const extract = '''
The Moon is the only natural satellite of Earth.

== Natural history ==
Intro to history.

=== Formation ===
It formed long ago.

=== Natural development ===
It changed slowly.

== Physical characteristics ==
Size and mass.
''';
    final sections = parseSections(extract);
    expect(sections.first.title, 'Introduction');
    final history = sections.firstWhere((s) => s.title == 'Natural history');
    expect(history.children.map((c) => c.title), [
      'Formation',
      'Natural development',
    ]);
    expect(sections.last.title, 'Physical characteristics');
  });

  testWidgets('home shows word-labelled navigation', (tester) async {
    await tester.pumpWidget(const WickoraApp(debugSkipOnboarding: true));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    // Let the feed request fail and its one retry finish.
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Wickora'), findsWidgets);
    expect(find.text('Home'), findsWidgets);
    expect(find.text('Search'), findsWidgets);
    expect(find.text('Saved'), findsWidgets);
    expect(find.text('Settings'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('parseMobileHtml extracts sections, links, images and captions', () {
    const html = """
<html><head><title>Moon</title></head><body>
<section><p>The <a href="./Moon">Moon</a> orbits <a href="/wiki/Earth">Earth</a>
&amp; reflects sunlight.<sup class="reference">[1]</sup></p>
<figure><img src="//upload.wikimedia.org/thumb/Moon.jpg/320px-Moon.jpg"
 srcset="//upload.wikimedia.org/thumb/Moon.jpg/320px-Moon.jpg 320w, //upload.wikimedia.org/thumb/Moon.jpg/800px-Moon.jpg 800w, //upload.wikimedia.org/thumb/Moon.jpg/1600px-Moon.jpg 1600w"
 width="320"><figcaption>The Moon &mdash; near side</figcaption></figure>
</section>
<section><h2>Natural history</h2><p>It formed from debris.</p>
<h3>Formation</h3><p>See <a href="./Giant-impact_hypothesis">the impact</a>
and <a href="./File:Moon.jpg">a file</a>.</p>
<figure><img src="https://upload.wikimedia.org/Apollo.jpg" width="640">
<figcaption>Apollo landing</figcaption></figure>
</section>
</body></html>
""";
    final result = parseMobileHtml(html);
    expect(result.sections.first.title, 'Introduction');
    expect(
      result.sections.first.paragraphs.single,
      contains('orbits Earth & reflects sunlight.'),
    );
    final history = result.sections.firstWhere(
      (s) => s.title == 'Natural history',
    );
    expect(history.children.single.title, 'Formation');
    expect(
      result.links,
      containsAll(['Moon', 'Earth', 'Giant-impact hypothesis']),
    );
    expect(result.links.any((l) => l.startsWith('File:')), isFalse);
    final lead = result.sections.first.images.single;
    expect(
      lead.url,
      'https://upload.wikimedia.org/thumb/Moon.jpg/800px-Moon.jpg',
    );
    expect(lead.caption, 'The Moon — near side');
    expect(history.children.single.images.single.caption, 'Apollo landing');
    expect(result.images.length, 2);
  });

  test('saved article JSON round-trips images and sections', () {
    final article = Article(
      title: 'Moon',
      lang: 'en',
      extract: 'text',
      images: const [ArticleImage('https://x/y.jpg', 'cap')],
      sections: [
        Section(
          'Introduction',
          1,
          ['Hello'],
          images: const [ArticleImage('https://x/y.jpg', 'cap')],
        ),
      ],
    );
    final restored = Article.fromJson(article.toJson());
    expect(restored.images.single.caption, 'cap');
    expect(restored.sections.single.paragraphs.single, 'Hello');
    final legacy = Article.fromJson({'title': 'Old', 'extract': 'body'});
    expect(legacy.images, isEmpty);
    expect(legacy.sections, isEmpty);
  });

  testWidgets(
    'tapping a recent article navigates even with unmodifiable recent list',
    (tester) async {
      await tester.pumpWidget(
        const WickoraApp(
          debugInitialRecent: ['Moon'],
          debugSkipOnboarding: true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 2));
      for (var i = 0; i < 6 && find.text('Moon').evaluate().isEmpty; i++) {
        await tester.drag(find.byType(ListView).first, const Offset(0, -300));
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(find.text('Moon'), findsWidgets);
      await tester.tap(find.text('Moon').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Dedicated article page reached: Back + title, loading or
      // error state (mock HTTP fails fast in tests).
      expect(find.text('Back'), findsOneWidget);
      expect(
        find.text('Loading article…').evaluate().isNotEmpty ||
            find.text('Try again').evaluate().isNotEmpty,
        isTrue,
      );
      expect(find.text('Moon'), findsWidgets);
      expect(tester.takeException(), isNull);
      // Flush HTTP retry timers before the test ends.
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets('article page loading state is a dedicated page', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ArticlePage(
          title: 'Kerala',
          lang: 'en',
          pal: Palette.light,
          settings: ReaderSettings(),
          isSaved: (_) => false,
          onToggleSaved: (_) => true,
          folders: const [],
          onAddToFolder: (_, __) {},
          onCreateFolder: (_) => 'f1',
          onOpen: (_, {lang, offline, swipeTitles, replace = false}) {},
          onSettings: (_) {},
          debugStayLoading: true,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Back'), findsOneWidget);
    expect(find.text('Kerala'), findsOneWidget);
    expect(find.text('Loading article…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  test('parser captures gallery, infobox and thumb images', () {
    const html = """
<body>
<table class="infobox"><tr><td><img src="//upload.wikimedia.org/Info.jpg" width="220">
<div class="infobox-caption">Infobox caption</div></td></tr></table>
<p>Lead text here.</p>
<ul class="gallery"><li><img src="//upload.wikimedia.org/G1.jpg" width="200">
<div class="gallerytext">Gallery one</div></li>
<li><img src="//upload.wikimedia.org/G2.jpg" width="200">
<div class="gallerytext">Gallery two</div></li></ul>
<div class="thumb"><img src="//upload.wikimedia.org/T.jpg" width="180">
<div class="thumbcaption">Thumb caption</div></div>
<img src="//upload.wikimedia.org/Icon.png" width="20">
<figure><img src="//upload.wikimedia.org/G1.jpg" width="200">
<figcaption>Duplicate</figcaption></figure>
<h2>Next</h2><p>More.</p>
<img src="//upload.wikimedia.org/Next.jpg" width="300">
</body>
""";
    final result = parseMobileHtml(html);
    final intro = result.sections.first;
    expect(intro.images.map((i) => i.caption), [
      'Infobox caption',
      'Gallery one',
      'Gallery two',
      'Thumb caption',
    ]);
    expect(result.images.length, 5);
    expect(result.sections.last.images.single.url, contains('Next.jpg'));
  });

  test('folders, sorting and pdf naming logic', () {
    final a = Article(title: 'Beta', lang: 'en', savedAt: 2, folderId: 'f1');
    final b = Article(title: 'alpha', lang: 'en', savedAt: 5);
    expect(sortSaved([a, b], 'recent').first.title, 'alpha');
    expect(sortSaved([a, b], 'oldest').first.title, 'Beta');
    expect(sortSaved([a, b], 'title').first.title, 'alpha');
    expect(Article.fromJson(a.toJson()).folderId, 'f1');
    expect(Article.fromJson({'title': 'Old'}).folderId, isNull);
    expect(
      SavedFolder.fromJson(const SavedFolder('f1', 'Space').toJson()).name,
      'Space',
    );
    expect(pdfFileName('Moon', 'title'), 'Moon.pdf');
    expect(pdfFileName('Moon', 'titleWickora'), 'Moon - Wickora.pdf');
    expect(pdfFileName('Moon', 'wickoraTitle'), 'Wickora - Moon.pdf');
    expect(wikiLanguages.length, 30);
    final settings = ReaderSettings.fromJson(
      ReaderSettings(lang: 'ml', savedView: 'grid').toJson(),
    );
    expect(settings.lang, 'ml');
    expect(settings.savedView, 'grid');
  });

  testWidgets('onboarding shows first run and finishes', (tester) async {
    await tester.pumpWidget(const WickoraApp(debugForceOnboarding: true));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(find.text('Skip'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pump();
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(find.text('Start reading'), findsOneWidget);
    await tester.tap(find.text('Start reading'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Home'), findsWidgets);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('back on home asks before leaving', (tester) async {
    await tester.pumpWidget(const WickoraApp(debugSkipOnboarding: true));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Are you sure you want to leave?'), findsOneWidget);
    await tester.tap(find.text('Stay'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Are you sure you want to leave?'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('text size capsule opens on article page', (tester) async {
    final article = Article(
      title: 'Moon',
      lang: 'en',
      extract: 'The Moon orbits Earth.',
      sections: [
        Section('Introduction', 1, ['The Moon orbits Earth.']),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ArticlePage(
          title: 'Moon',
          lang: 'en',
          offline: article,
          pal: Palette.light,
          settings: ReaderSettings(),
          isSaved: (_) => false,
          onToggleSaved: (_) => true,
          folders: const [],
          onAddToFolder: (_, __) {},
          onCreateFolder: (_) => 'f1',
          onOpen: (_, {lang, offline, swipeTitles, replace = false}) {},
          onSettings: (_) {},
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Text size'));
    await tester.pump();
    expect(find.text('Smaller'), findsOneWidget);
    expect(find.text('Larger'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
  });

  testWidgets('contents tap scrolls to a deep subsection', (tester) async {
    final filler = List.filled(6, 'reading ' * 60);
    final article = Article(
      title: 'Long article',
      lang: 'en',
      extract: 'Intro.',
      sections: [
        Section('Introduction', 1, filler),
        for (var i = 1; i <= 6; i++)
          Section(
            'Section $i',
            2,
            filler,
            children: [
              Section('Part $i one', 3, filler),
              Section(
                i == 6 ? 'Deep target' : 'Part $i two',
                3,
                i == 6 ? [...filler, 'needleword lives here.'] : filler,
              ),
            ],
          ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ArticlePage(
          title: 'Long article',
          lang: 'en',
          offline: article,
          pal: Palette.light,
          settings: ReaderSettings(),
          isSaved: (_) => false,
          onToggleSaved: (_) => true,
          folders: const [],
          onAddToFolder: (_, __) {},
          onCreateFolder: (_) => 'f1',
          onOpen: (_, {lang, offline, swipeTitles, replace = false}) {},
          onSettings: (_) {},
        ),
      ),
    );
    await tester.pump();
    // Lazy list: the deep heading is not even built yet.
    expect(find.text('Deep target'), findsNothing);
    await tester.tap(find.text('Contents'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Find in article'),
      'Deep target',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deep target').first);
    await tester.pumpAndSettle();
    final dy = tester.getTopLeft(find.text('Deep target')).dy;
    expect(dy, greaterThan(0));
    expect(dy, lessThan(320));
  });

  test('parseSearchHits keeps order, thumbnails and descriptions', () {
    final hits = parseSearchHits({
      'query': {
        'pages': [
          {
            'title': 'Kerala',
            'index': 2,
            'description': 'State in India',
            'thumbnail': {'source': 'https://upload.wikimedia.org/k.jpg'},
          },
          {'title': 'Moon', 'index': 1, 'extract': 'Natural satellite'},
          {'title': 'Missing', 'index': 3, 'missing': true},
        ],
      },
    });
    expect(hits.map((h) => h.title), ['Moon', 'Kerala']);
    expect(hits.first.snippet, 'Natural satellite');
    expect(hits.first.thumbnail, isNull);
    expect(hits.last.thumbnail, contains('k.jpg'));
    expect(browseCategories.length, 10);
    expect(changelogEntries.first.$1, '1.6.15');
    expect(changelogEntries.first.$2, 'First Light');
    final settings = ReaderSettings.fromJson(
      ReaderSettings(showTabIcons: false).toJson(),
    );
    expect(settings.showTabIcons, isFalse);
    expect(ReaderSettings().preloadImages, 'wifi');
    expect(preloadAllowed('wifi', 'wifi'), isTrue);
    expect(preloadAllowed('wifi', 'mobile'), isFalse);
    expect(preloadAllowed('mobile', 'mobile'), isTrue);
    expect(preloadAllowed('any', 'other'), isTrue);
    expect(preloadAllowed('any', 'none'), isFalse);
  });

  testWidgets('settings categories open own pages; tab icons toggle', (
    tester,
  ) async {
    await tester.pumpWidget(const WickoraApp(debugSkipOnboarding: true));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    // Tab icons visible by default.
    expect(find.byIcon(Icons.home), findsOneWidget);
    await tester.tap(find.text('Settings').last);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Reading'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Appearance'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('Show icons on tabs'), findsOneWidget);
    expect(find.text('Back'), findsOneWidget);
    // Turn tab icons off from inside the Appearance page.
    await tester.tap(find.text('On').first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Back'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byIcon(Icons.home), findsNothing);
    expect(find.byIcon(Icons.search_outlined), findsNothing);
    expect(find.text('Home'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('about shows version name and changelog sheet', (tester) async {
    await tester.pumpWidget(const WickoraApp(debugSkipOnboarding: true));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Settings').last);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.scrollUntilVisible(
      find.text('About'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('About'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Version 1.6.15 — First Light'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Changelog'),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Changelog'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Version 1.6.15 — First Light'), findsWidgets);
    expect(find.text('Current'), findsOneWidget);
    for (var i = 0; i < 5; i++) {
      await tester.drag(find.byType(ListView).last, const Offset(0, -700));
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.textContaining('Paper Boat'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('search tab shows browse categories', (tester) async {
    await tester.pumpWidget(const WickoraApp(debugSkipOnboarding: true));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Search').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('BROWSE CATEGORIES'), findsOneWidget);
    expect(find.text('Science'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 3));
  });

  test('new settings round-trip and experimental defaults off', () {
    final fresh = ReaderSettings();
    expect(fresh.autoTheme, isFalse);
    expect(fresh.dailyNotif, isFalse);
    expect(fresh.expStartTab, 'off');
    expect(fresh.expProgressBar, isFalse);
    expect(fresh.expFocusMode, isFalse);
    expect(fresh.expSwipeArticles, isFalse);
    expect(fresh.expAutoHistory, isFalse);
    expect(fresh.expCompactHome, isFalse);
    expect(fresh.expSerifEverywhere, isFalse);
    expect(fresh.expReduceData, isFalse);
    final changed = ReaderSettings(
      autoTheme: true,
      imageQuality: 'high',
      contentsPosition: 'side',
      homeOrder: 'most,featured,continue,onthisday',
      articlePrimaryLang: 'en',
      articleSecondaryLang: 'ml',
      expProgressBar: true,
    );
    final back = ReaderSettings.fromJson(changed.toJson());
    expect(back.autoTheme, isTrue);
    expect(back.imageQuality, 'high');
    expect(back.contentsPosition, 'side');
    expect(back.homeSections.first, 'most');
    expect(back.articleSecondaryLang, 'ml');
    expect(back.expProgressBar, isTrue);
  });

  test('backup JSON round-trip and validation', () {
    final backup = encodeBackup(
      settings: ReaderSettings(lang: 'ml').toJson(),
      saved: [Article(title: 'Moon', lang: 'en')],
      folders: const [SavedFolder('f1', 'Space')],
      recent: const ['Moon'],
      library: const {
        'searchHistory': ['moon'],
      },
    );
    final decoded = decodeBackup(jsonEncode(backup));
    expect(decoded['app'], 'Wickora');
    expect((decoded['saved'] as List).length, 1);
    expect(() => decodeBackup('{"app":"Other"}'), throwsFormatException);
    expect(() => decodeBackup('not json'), throwsFormatException);
  });

  test('search history dedupes and caps', () {
    var history = addSearchHistory(const [], 'Moon');
    history = addSearchHistory(history, 'Earth');
    history = addSearchHistory(history, 'moon');
    expect(history, ['moon', 'Earth']);
    expect(addSearchHistory(history, '  '), history);
  });

  test('reading position round-trip and unfinished logic', () {
    const pos = ReadingPosition(
      title: 'Moon',
      lang: 'en',
      offset: 1200,
      section: 'Orbit',
      progress: 0.4,
      updatedAt: 42,
    );
    final back = ReadingPosition.fromJson(pos.toJson());
    expect(back.key, 'en:Moon');
    expect(back.offset, 1200);
    expect(back.unfinished, isTrue);
  });

  test('auto theme hours and image quality widths', () {
    expect(themeForHour(10, dayStart: 7, nightStart: 19), 'light');
    expect(themeForHour(21, dayStart: 7, nightStart: 19), 'dark');
    expect(themeForHour(3, dayStart: 7, nightStart: 19), 'dark');
    expect(
      themeForHour(18, dayStart: 7, nightStart: 19, sepiaEvening: true),
      'sepia',
    );
    expect(imageWidthFor('low', 'hero'), 480);
    expect(imageWidthFor('high', 'thumb'), 320);
    expect(imageWidthFor('high', 'hero', reduceData: true), 480);
    expect(
      sizedImageUrl('https://x/320px-Moon.jpg', 80),
      'https://x/80px-Moon.jpg',
    );
  });

  test('sentence splitting for TTS', () {
    expect(splitSentences('One. Two? Three!'), ['One.', 'Two?', 'Three!']);
    expect(splitSentences(''), isEmpty);
  });

  testWidgets('fresh dataless start shows onboarding', (tester) async {
    await tester.pumpWidget(const WickoraApp());
    for (var i = 0; i < 10 && find.text('Skip').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(
      find.text(
        'This is your Wikipedia. Rebuilt in a way you actually '
        'want to read.',
      ),
      findsOneWidget,
    );
    expect(find.text('Skip'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('saved offline segmented halves; replay onboarding immediate', (
    tester,
  ) async {
    await tester.pumpWidget(const WickoraApp(debugSkipOnboarding: true));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Saved').last);
    await tester.pump(const Duration(milliseconds: 400));
    final savedSize = tester.getSize(
      find.byKey(const ValueKey('saved-tab-Saved')),
    );
    final offlineSize = tester.getSize(
      find.byKey(const ValueKey('saved-tab-Offline')),
    );
    expect(savedSize.width, offlineSize.width);
    expect(savedSize.height, greaterThanOrEqualTo(44));
    // Replay onboarding opens at once from About.
    await tester.tap(find.text('Settings').last);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.scrollUntilVisible(
      find.text('About'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('About'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.scrollUntilVisible(
      find.text('GitHub'),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Instagram'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Built with Love'), findsOneWidget);
    expect(find.text('Aby Bijo'), findsOneWidget);
    expect(find.text('Coffee'), findsOneWidget);

    for (
      var i = 0;
      i < 6 && find.text('Replay onboarding').evaluate().isEmpty;
      i++
    ) {
      await tester.drag(find.byType(ListView).last, const Offset(0, -350));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.ensureVisible(find.text('Replay onboarding'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.drag(find.byType(ListView).last, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Replay onboarding'));
    await tester.pumpAndSettle();
    expect(find.text('Skip'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('home search back returns to dashboard', (tester) async {
    await tester.pumpWidget(const WickoraApp(debugSkipOnboarding: true));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.enterText(
      find.widgetWithText(TextField, 'Search Wikipedia').first,
      'Moon',
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Clear'), findsWidgets);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Clear'), findsNothing);
    expect(find.text('Are you sure you want to leave?'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
  });
}

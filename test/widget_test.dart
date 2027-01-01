import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wickora/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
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
    await tester.pumpWidget(const WickoraApp());
    await tester.pump(const Duration(milliseconds: 300));
    // Let the feed request fail and its one retry finish.
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Wickora'), findsWidgets);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Search'), findsWidgets);
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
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
}

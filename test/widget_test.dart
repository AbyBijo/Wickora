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
    expect(find.text('Wickora'), findsWidgets);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Search'), findsWidgets);
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

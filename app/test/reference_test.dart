import 'dart:convert';

import 'package:flutter_readium/flutter_readium.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader_lab/navigation.dart';
import 'package:reader_lab/nnt_index.dart';
import 'package:reader_lab/theme.dart';

void main() {
  // Synthetic Readium manifest. No publication text or real file is required.
  final spine = [
    for (final (slug, _, _) in nntBooks)
      Link(href: 'OEBPS/Text/$slug.xhtml', type: 'application/xhtml+xml'),
  ];
  PublicationNavigation open({
    String digest = nntDigest,
    int version = 1,
    bool truncated = false,
  }) => PublicationNavigation(
    Publication(
      metadata: Metadata.fromJson({'title': 'Fixture'})!,
      readingOrder: truncated ? spine.skip(1).toList() : spine,
      tableOfContents: [Link(href: spine.first.href, title: 'Start')],
    ),
    Supplement.match(null, 'fixture', version, digest),
  );

  test('book-only NCX resolves exact chapters and sparse verses offline', () {
    final nav = open();
    expect(nav.contents.single.children, isEmpty);
    expect(nav.references, hasLength(27));
    final chapters = nav.references.expand((b) => b.children);
    expect(chapters, hasLength(260));
    expect(chapters.expand((c) => c.children), hasLength(7815));
    for (final entry in {
      'Joh 3:16': 'johannes-3-16',
      '  jN   3:16 ': 'johannes-3-16',
      'Handelinge 2:1': 'handelinge-2-1',
      '1 Kor 13': '1-korintiers-13',
      '1Kor 13:4': '1-korintiers-13-4',
      'Openbaring 21:4': 'openbaring-21-4',
    }.entries) {
      final locator = nav.lookup(entry.key)!.locator;
      expect(locator.locations!.fragments, [entry.value]);
      expect(locator.locations!.cssSelector, '[id="${entry.value}"]');
    }
    final saved = jsonEncode(nav.lookup('Joh 3:16')!.locator.toJson());
    final restored = Locator.fromJson(jsonDecode(saved))!;
    expect(restored.href, 'OEBPS/Text/johannes.xhtml');
    expect(
      restored.locations!.fragments,
      open().lookup('John 3:16')!.locator.locations!.fragments,
    );
  });

  test('absent verses, malformed queries and other editions fail closed', () {
    final nav = open();
    for (final input in [
      'Joh 3:14',
      'Joh 3:99',
      'Joh 3:',
      'Joh 3:1:2',
      'Joh 0',
      'Jo 3',
      'Joh',
      'Joh 3:${"1" * 100}',
    ]) {
      expect(nav.lookup(input), isNull, reason: input);
    }
    for (final other in [
      open(digest: 'changed'),
      open(version: 2),
      open(truncated: true),
    ]) {
      expect(other.references, isEmpty);
      expect(other.contents, isNotEmpty);
    }
  });

  testWidgets(
    'selection, feedback and cancellation leave the reader in control',
    (tester) async {
      final nav = open();
      final original = nav.lookup('Joh 3:16');
      ContentLocator? position = original;
      await tester.pumpWidget(
        MaterialApp(
          theme: kuraTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  position =
                      await chooseDestination(
                        context,
                        nav.references,
                        false,
                        references: nav,
                      ) ??
                      position;
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder item) async {
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Open'));
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration!.hintText,
        'John 3:16',
      );
      await tester.enterText(find.byType(TextField), 'Joh 3:14');
      await tap(find.byTooltip('Go to'));
      expect(find.text('Reference not found in this edition.'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(position, same(original));
      await tap(find.text('Open'));
      await tap(find.text('Matteus'));
      await tap(find.text('Chapter 1'));
      await tap(find.text('Verse 2'));
      expect(position, same(nav.lookup('Mt 1:2')));
      await tap(find.text('Open'));
      await tap(find.text('Matteus'));
      await tap(find.byTooltip('Go to Chapter 1'));
      expect(position, same(nav.lookup('Mt 1')));
      await tap(find.text('Open'));
      await tester.enterText(find.byType(TextField), '1 Kor 13');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(position, same(nav.lookup('1 Kor 13')));
    },
  );
}

import 'dart:convert';

import 'package:flutter_readium/flutter_readium.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader_lab/navigation.dart';

class _TrackedPublication extends Publication {
  _TrackedPublication({
    required super.metadata,
    required super.readingOrder,
    required super.tableOfContents,
  });

  final lookups = <String>[];

  @override
  Link? linkWithHref(String href) {
    lookups.add(href);
    return super.linkWithHref(href);
  }
}

void main() {
  const spine = Link(href: 'text.xhtml', type: 'application/xhtml+xml');
  const verse = Link(href: 'text.xhtml#v4', title: 'Vers vier');
  final book = Publication(
    metadata: Metadata.fromJson({'title': 'Test'})!,
    readingOrder: const [spine],
    tableOfContents: const [
      Link(
        href: '',
        title: 'Group',
        children: [
          Link(href: 'text.xhtml', title: 'Section', children: [verse]),
        ],
      ),
      Link(href: 'external.xhtml#v4'),
    ],
  );
  final data = {
    'file_id': 'file',
    'version': 1,
    'sha256': 'digest',
    'references': {
      'Bundel': {
        'Hoofstuk twee': {'Vier': verse.href},
      },
    },
  };
  Supplement? match(Object? input) =>
      Supplement.match(input, 'file', 1, 'digest');
  test('opening a flat EPUB resolves only the selected locator on demand', () {
    const last = Link(href: 'end.xhtml', type: 'application/xhtml+xml');
    const destination = Link(href: 'end.xhtml#v4', title: 'Last verse');
    final publication = _TrackedPublication(
      metadata: book.metadata,
      readingOrder: const [spine, last],
      tableOfContents: const [spine, destination],
    );
    final nav = PublicationNavigation(publication);
    final target = nav.contents.last.target as ReadingTarget;
    expect(publication.lookups, isEmpty);
    expect(target.locator.locations!.position, 2);
    expect(target.locator.locations!.cssSelector, '#v4');
    expect(target.locator.title, 'Last verse');
    expect(publication.lookups, ['end.xhtml']);
  });

  test('an unresolved fragment-bearing spine entry stays unavailable', () {
    const item = Link(
      href: 'text.xhtml#section',
      type: 'application/xhtml+xml',
    );
    final nav = PublicationNavigation(
      Publication(
        metadata: book.metadata,
        readingOrder: const [item],
        tableOfContents: const [verse],
      ),
    );
    expect(nav.contents, isEmpty);
  });

  test('nested contents retain groups, parent destinations and exact anchors across restart', () {
    final nav = PublicationNavigation(
      book,
      match(jsonDecode(jsonEncode(data))),
    );
    final group = nav.contents.single;
    expect(group.target, isNull);
    final section = group.children.single;
    expect(section.target, isA<ReadingTarget>());
    expect(section.id, isNot(group.id));
    final resolved = nav.references.single.children.single.children.single;
    expect(resolved.target, same(section.children.single.target));
    final location = (resolved.target as ReadingTarget).locator;
    expect(location.href, 'text.xhtml');
    expect(location.locations!.fragments, ['v4']);
    expect(location.locations!.cssSelector, '#v4');
    expect(PublicationNavigation(book).contents.single.id, group.id);
  });
  test(
    'unknown anchors, missing and stale indexes never override the spine',
    () {
      for (final input in [
        null,
        'nnt_bible_reference_index_v0_3',
        {...data, 'file_id': 'other'},
        {...data, 'version': 2},
        {...data, 'sha256': 'new'},
        {
          ...data,
          'references': {
            'B': {
              'C': {'V': 'text.xhtml#missing'},
            },
          },
        },
        {
          ...data,
          'references': {
            'B': {
              'C': {'V': 'https://example.invalid/'},
            },
          },
        },
      ]) {
        expect(PublicationNavigation(book, match(input)).references, isEmpty);
      }
      expect(
        PublicationNavigation(
          Publication(metadata: book.metadata, readingOrder: const [spine]),
        ).contents.single.target,
        isA<ReadingTarget>(),
      );
    },
  );
  test(
    'PDF outline and plain page destinations use one-based native positions',
    () {
      final pdf = Publication(
        metadata: Metadata.fromJson({
          'title': 'PDF',
          'numberOfPages': 12,
          'conformsTo': ['https://readium.org/webpub-manifest/profiles/pdf'],
        })!,
        readingOrder: const [Link(href: 'a.pdf', type: 'application/pdf')],
        tableOfContents: const [
          Link(href: 'a.pdf#page=11'),
          Link(href: 'a.pdf#page=13'),
        ],
      );
      final nav = PublicationNavigation(pdf);
      expect(
        (nav.contents.single.target as ReadingTarget)
            .locator
            .locations!
            .position,
        11,
      );
      expect(nav.page(0), isNull);
      expect(nav.page(13), isNull);
      final plain = PublicationNavigation(
        Publication(metadata: pdf.metadata, readingOrder: pdf.readingOrder),
      );
      expect(plain.contents, isEmpty);
      expect(plain.page(12)!.locator.locations!.fragments, ['page=12']);
    },
  );
  test(
    'supplied audio chapters require unique in-range timestamps and duration',
    () {
      const duration = Duration(seconds: 45);
      final index = match({
        ...data,
        'chapters': {'Later': 20000, 'Start': 0},
      })!;
      expect(
        (index.chapters(duration).last.target as AudioTarget).offset,
        const Duration(seconds: 20),
      );
      expect(index.chapters(null), isEmpty);
      expect(match(data)!.chapters(duration), isEmpty);
      for (final ms in [-1, 0, 45000, '5']) {
        expect(
          match({
            ...data,
            'chapters': {'Start': 0, 'Bad': ms},
          })!.chapters(duration),
          isEmpty,
        );
      }
    },
  );
  testWidgets('expand grouping nodes and activate a parent independently', (
    tester,
  ) async {
    final nav = PublicationNavigation(book);
    ContentLocator? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await chooseDestination(context, nav.contents, true);
              },
              child: const Text('Inhoud'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder item) async {
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Inhoud'));
    await tap(find.text('Group'));
    await tap(find.text('Section'));
    expect(find.text('Vers vier'), findsOneWidget);
    await tap(find.byTooltip('Gaan na Section'));
    expect(result, same(nav.contents.single.children.single.target));
  });
}

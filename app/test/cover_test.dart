import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reader_lab/cover.dart';

void main() {
  late Directory root;
  setUp(
    () async => root = await Directory.systemTemp.createTemp('kura-cover-test'),
  );
  tearDown(() async => root.delete(recursive: true));
  test('accepts only configured public HTTPS origin without URL credentials or parameters', () {
    final cache = CoverCache(origin: 'https://covers.example');
    expect(cache.allowed('https://covers.example/book.png'), isNotNull);
    for (final url in [
      null,
      'http://covers.example/a',
      'https://other.example/a',
      'https://user@covers.example/a',
      'https://covers.example/a?token=x',
      'https://covers.example/a#part',
    ]) {
      expect(cache.allowed(url), isNull);
    }
  });
  test('reads cached cover offline and rejects oversized responses', () async {
    var calls = 0;
    final cache = CoverCache(
      origin: 'https://covers.example',
      directory: () async => root,
      fetch: (_) async {
        calls++;
        return Uint8List.fromList([1, 2, 3]);
      },
    );
    expect(await cache.load('https://covers.example/a'), [1, 2, 3]);
    final offline = CoverCache(
      origin: 'https://covers.example',
      directory: () async => root,
      fetch: (_) async => throw const SocketException('offline'),
    );
    expect(await offline.load('https://covers.example/a'), [1, 2, 3]);
    expect(calls, 1);
    expect(await offline.load('https://covers.example/missing'), isNull);
    final oversized = CoverCache(
      origin: 'https://covers.example',
      directory: () async => root,
      fetch: (_) async => Uint8List(2 * 1024 * 1024 + 1),
    );
    expect(await oversized.load('https://covers.example/large'), isNull);
  });
  testWidgets('invalid URL shows fallback', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: PublicationCover(
          url: null,
          width: 48,
          height: 64,
          fallback: Text('No cover'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No cover'), findsOneWidget);
  });
}

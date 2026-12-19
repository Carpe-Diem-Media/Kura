import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader_lab/lab.dart' show ReadingLayoutMenu;
import 'package:reader_lab/library.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  for (final af in [false, true]) {
    testWidgets('layout choices at 150% text, Afrikaans: $af', (tester) async {
      bool? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: Scaffold(
              appBar: AppBar(
                actions: [
                  ReadingLayoutMenu(
                    af: af,
                    vertical: true,
                    enabled: true,
                    onSelected: (value) => selected = value,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip(af ? 'Leesrigting' : 'Reading layout'));
      await tester.pumpAndSettle();
      expect(
        find.text(af ? 'Blaai vertikaal' : 'Vertical scrolling'),
        findsOneWidget,
      );
      await tester.tap(
        find.text(af ? 'Blaai horisontaal' : 'Horizontal pages'),
      );
      await tester.pumpAndSettle();
      expect(selected, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  test('reading layout defaults to vertical and persists independently of positions', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(
      'CREATE TABLE positions (edition TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    final positions = Positions(db);
    final layout = ReadingLayout(db);
    await positions.save('edition', 'locator');
    expect(await layout.read(), isTrue);
    await layout.save(false);
    expect(await ReadingLayout(db).read(), isFalse);
    expect(await positions.read('edition'), 'locator');
    await layout.save(true);
    expect(await ReadingLayout(db).read(), isTrue);
  });
}

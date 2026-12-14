import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader_lab/account.dart';
import 'package:reader_lab/downloads.dart';
import 'package:reader_lab/session.dart';
import 'package:reader_lab/shell.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'account_test.dart' as fixture;

void main() {
  sqfliteFfiInit();
  testWidgets('navigation, search, formats and locked download removal', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({
      'installation': fixture.installation,
    });
    late Database db;
    late Directory root;
    late Account account;
    late Downloads downloads;
    await tester.runAsync(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      root = await Directory.systemTemp.createTemp('kura-shell-');
      account = Account(
        fixture.Fixture(),
        db,
        const FlutterSecureStorage(),
        fixture.key,
        () => fixture.issued,
      );
      downloads = Downloads(account, root);
      await downloads.init();
      await account.restore();
      await account.requestCode('reader@example.com');
      await account.verifyCode('reader@example.com', '123456');
    });
    final session = ReaderSession(downloads);
    final file = downloads.files.first;
    downloads.jobs[file.key] = Transfer(Stage.ready, file.size);
    downloads.activity[file.key] = 123;
    var af = false;
    Widget app() => MaterialApp(
      home: LibraryShell(
        account: account,
        session: session,
        af: af,
        setLanguage: (value) => af = value,
      ),
    );
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    semantics.dispose();
    expect(find.text('Continue'), findsOneWidget);
    expect(find.text('Veld'), findsOneWidget);
    await tester.tap(find.text('Library').last);
    await tester.pumpAndSettle();
    expect(find.text('Veld'), findsOneWidget);
    await tester.tap(find.text('Downloaded'));
    await tester.pump();
    expect(find.text('Veld'), findsOneWidget);
    await tester.tap(find.text('Audiobooks'));
    await tester.pump();
    expect(find.text('No books found.'), findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'no match');
    await tester.pump();
    expect(find.text('No books found.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Veld');
    await tester.pump();
    await tester.tap(find.text('Veld').last);
    await tester.pumpAndSettle();
    expect(find.text('Your formats'), findsOneWidget);
    expect(find.text('Read PDF'), findsOneWidget);
    expect(find.text('Listen MP3'), findsNothing);
    expect(find.text('Download EPUB'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    downloads.jobs[file.key] = Transfer(Stage.locked, 5);
    account.phase = Phase.locked;
    await tester.tap(find.text('Downloads').last);
    await tester.pumpAndSettle();
    expect(find.text('Locked download'), findsOneWidget);
    expect(find.text('Veld'), findsNothing);
    expect(find.text('Remove download'), findsOneWidget);
    await tester.runAsync(() async {
      downloads.remove(file.key);
      await downloads.settled;
    });
    await tester.pumpAndSettle();
    expect(find.text('No downloads yet.'), findsOneWidget);
    await tester.tap(find.text('Profile').last);
    await tester.pumpAndSettle();
    expect(find.text('Afrikaans'), findsOneWidget);
    af = true;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: LibraryShell(
            account: account,
            session: session,
            af: af,
            setLanguage: (value) => af = value,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Profiel'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
    downloads.dispose();
    account.dispose();
    await tester.runAsync(() async {
      await db.close();
      await root.delete(recursive: true);
    });
  });
}

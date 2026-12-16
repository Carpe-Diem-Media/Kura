import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader_lab/account.dart';
import 'package:reader_lab/downloads.dart';
import 'package:reader_lab/session.dart';
import 'package:reader_lab/shell.dart';
import 'package:reader_lab/theme.dart';
import 'package:reader_lab/catalogue.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'account_test.dart' as fixture;

class _LibraryAccount extends ChangeNotifier implements Account {
  _LibraryAccount(this.books);
  @override
  final List<Json> books;
  @override
  String get enrollment => 'fixture';
  @override
  bool get authorized => true;
  @override
  bool get onlineSession => false;
  @override
  Status get status => Status.current;
  @override
  Iterable<Json> get removalScopes =>
      books.expand((book) => (book['scopes'] as List).cast<Json>());
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  sqfliteFfiInit();
  testWidgets(
    'MG-04F-01 counts a ready PDF and audio edition as one offline publication',
    (tester) async {
      final book = fixture.response()['publications'].first as Json;
      final scopes = book['scopes'] as List;
      final pdf = scopes.single as Json;
      scopes.add({
        ...pdf,
        'id': 'audio-scope',
        'format': 'mp3',
        'file': {
          ...pdf['file'] as Json,
          'id': 'audio',
          'mime_type': 'audio/mpeg',
        },
      });
      final account = _LibraryAccount([book]);
      final downloads = Downloads(account, Directory.systemTemp);
      final session = ReaderSession(downloads);
      for (final file in downloads.files) {
        downloads.jobs[file.key] = Transfer(Stage.ready, file.size);
        downloads.activity[file.key] = 1;
      }
      expect(downloads.jobs, hasLength(2));
      await tester.pumpWidget(
        MaterialApp(
          theme: kuraTheme(),
          home: LibraryShell(
            account: account,
            session: session,
            af: true,
            setLanguage: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Lees'), findsOneWidget);
      expect(find.text('Luister'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      await tester.ensureVisible(find.text('Vanlyn beskikbaar'));
      await tester.tap(find.text('Vanlyn beskikbaar'));
      await tester.pumpAndSettle();
      expect(find.text('Luisterboeke'), findsOneWidget);
      expect(find.text('Alles'), findsOneWidget);
      expect(find.text('Soek volgens titel of skrywer'), findsOneWidget);
      expect(find.text('Veld'), findsOneWidget);
      expect(find.textContaining('PDF · Vanlyn beskikbaar'), findsOneWidget);
      expect(find.textContaining('MP3 · Vanlyn beskikbaar'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      account.dispose();
    },
  );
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
      theme: kuraTheme(),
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
    expect(find.byType(NavigationDestination), findsNWidgets(3));
    expect(find.text('Continue reading'), findsOneWidget);
    expect(find.text('Veld'), findsOneWidget);
    await tester.tap(find.text('Available offline'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Offline'))
          .selected,
      isTrue,
    );
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Veld'), findsOneWidget);
    await tester.tap(find.text('Offline'));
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
    expect(find.text('Read'), findsOneWidget);
    expect(find.text('Listen'), findsNothing);
    expect(find.text('Make available offline'), findsNothing);
    expect(find.textContaining('You still own the book'), findsOneWidget);
    downloads.jobs[file.key] = Transfer(Stage.downloading, 1);
    downloads.reconcile();
    await tester.pump();
    expect(find.textContaining('Preparing for offline use'), findsOneWidget);
    expect(find.text('Pause'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    downloads.jobs[file.key] = Transfer(Stage.failed);
    downloads.reconcile();
    await tester.pump();
    expect(find.textContaining('Preparation failed'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Read'), findsNothing);
    downloads.jobs[file.key] = Transfer(Stage.paused);
    downloads.reconcile();
    await tester.pump();
    expect(find.text('Resume'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    downloads.jobs[file.key] = Transfer(Stage.locked, 5);
    account.phase = Phase.locked;
    await tester.tap(find.text('Kura storage').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Access unavailable'), findsOneWidget);
    expect(find.text('Copy not currently accessible'), findsOneWidget);
    expect(find.text('Veld'), findsNothing);
    expect(find.text('Remove offline copy'), findsOneWidget);
    await tester.runAsync(() async {
      downloads.remove(file.key);
      await downloads.settled;
    });
    await tester.pumpAndSettle();
    expect(find.text('No offline copies yet.'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profile').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Language'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Language'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Language'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Afrikaans'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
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

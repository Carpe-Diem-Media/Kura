import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader_lab/lab.dart' show Listening;
import 'package:reader_lab/main.dart';
import 'package:reader_lab/shell.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Player extends Fake implements AudioPlayer {
  @override
  bool get playing => false;
  @override
  double get speed => 1.0;
  @override
  Duration get position => const Duration(seconds: 12);
  @override
  Duration get duration => const Duration(seconds: 45);
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  Stream<PlayerEvent> get playerEventStream => const Stream.empty();
}

void main() {
  sqfliteFfiInit();
  testWidgets('Profile language is saved and localizes system controls', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('kura-language-');
    databaseFactory = databaseFactoryFfi;
    FlutterSecureStorage.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => root.path,
    );
    addTearDown(() => root.deleteSync(recursive: true));
    await tester.pumpWidget(const Reader());
    // SQLite runs on a real isolate outside the widget test clock.
    for (
      var i = 0;
      i < 200 && find.byType(LibraryShell).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(find.byType(LibraryShell), findsOneWidget);
    BuildContext shell() => tester.element(find.byType(LibraryShell));
    expect(Localizations.localeOf(shell()), const Locale('en', 'ZA'));
    expect(MaterialLocalizations.of(shell()).backButtonTooltip, 'Back');
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Language'));
    await tester.tap(find.text('Language'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Afrikaans'));
    await tester.tap(find.text('Afrikaans'));
    final db = tester
        .widget<LibraryShell>(find.byType(LibraryShell))
        .account
        .db;
    await tester.runAsync(() async {
      expect(
        (await db.query(
          'preferences',
          where: 'key = ?',
          whereArgs: ['language'],
        )).single['value'],
        'af',
      );
    });
    await tester.pumpAndSettle();
    expect(find.text('Taal'), findsOneWidget);
    expect(find.text('Tuis'), findsOneWidget);
    expect(Localizations.localeOf(shell()), const Locale('af'));
    final labels = MaterialLocalizations.of(shell());
    expect(labels.backButtonTooltip, 'Terug');
    expect(labels.closeButtonTooltip, 'Maak toe');
    expect(labels.modalBarrierDismissLabel, 'Maak toe');
    expect(labels.selectAllButtonLabel, 'Kies alles');
    expect(labels.tabLabel(tabIndex: 1, tabCount: 3), 'Oortjie 1 van 3');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(db.close);
  });

  testWidgets(
    'audio controls describe playback position and speed in both languages',
    (tester) async {
      final player = _Player();
      for (final af in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: Listening(player, (_) async {}, 'Seine op see', af: af),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Seine op see'), findsOneWidget);
        expect(find.byTooltip(af ? 'Speel af' : 'Play'), findsOneWidget);
        await tester.ensureVisible(find.text('1.5×'));
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel(
            af ? 'Speelspoed: 1,5 keer' : 'Playback speed: 1.5 times',
          ),
          findsOneWidget,
        );
        expect(
          find.semantics.byValue(
            af ? 'Speelposisie: 0:00:12' : 'Playback position: 0:00:12',
          ),
          findsOne,
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

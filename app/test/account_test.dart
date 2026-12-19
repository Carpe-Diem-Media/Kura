import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader_lab/account.dart';
import 'package:reader_lab/catalogue.dart';
import 'package:reader_lab/shell.dart';
import 'package:reader_lab/theme.dart';
import 'package:reader_lab/reader_api.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const owner = '00000000-0000-7000-8000-000000000001';
const issued = 1800000000;
final installation = 'a' * 43;
final vectors = jsonDecode(File('test/offline.json').readAsStringSync());
final key = vectors['public'] as String;
Json response([int index = 0]) =>
    jsonDecode(jsonEncode(vectors['responses'][index]));

class Fixture extends ReaderApi {
  Fixture() : super(Uri.https('api.invalid'));
  String user = owner;
  String? lastToken;
  Json? verifyBody;
  String? verifyToken;
  int reads = 0;
  bool revoked = false;
  Json connectionReply = {'state': 'support'};
  Future<Json> Function() library = () async => response();
  @override
  Future<Json> request(
    String path, {
    Json? body,
    String? token,
    String? installation,
  }) async {
    lastToken = token;
    switch (path) {
      case '/v1/auth/otp/request':
      case '/v1/auth/email/request':
        expect(body!['email'], 'reader@example.com');
        return {};
      case '/v1/auth/otp/verify':
      case '/v1/auth/email/verify':
        verifyBody = body;
        verifyToken = token;
        expect(body!['email'], 'reader@example.com');
        expect(body['otp'], '123456');
        return {
          'account_id': user,
          'token_type': 'Bearer',
          'access_token': 'fixture',
          'expires_at': issued + 14 * 86400,
        };
      case '/v1/auth/connect':
        expect(token, 'fixture');
        if (body!['action'] == 'start') {
          return {
            'state': 'pending',
            'attempt': 'fixture-attempt',
            'url': 'https://kura-04d-wp.voelgoed.co.za/wp-admin/admin-post.php?action=kura_connect&ticket=fixture',
          };
        }
        expect(body['attempt'], 'fixture-attempt');
        if (body['action'] == 'cancel') return {'state': 'cancelled'};
        expect(body['otp'], '123456');
        return connectionReply;
      case '/v1/library':
        expect(token, 'fixture');
        expect(installation, 'a' * 43);
        reads++;
        return library();
      case '/v1/auth/logout':
        revoked = token == 'fixture';
        throw const SocketException('offline');
      default:
        throw StateError('Unexpected path');
    }
  }
}

class FaultVault extends FlutterSecureStorage {
  bool unavailable = false;

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (unavailable) throw StateError('Vault unavailable');
    await super.delete(key: key);
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (unavailable) throw StateError('Vault unavailable');
    await super.write(key: key, value: value);
  }
}

void main() {
  test(
    'browser confirmation uses the exact build origin and launch envelope',
    () {
      const store = 'https://store.example.com';
      const path =
          '/wp-admin/admin-post.php?action=kura_connect&ticket=abc_123-X';
      bool allowed(String url) =>
          validConnectionUrl(Uri.parse(url), release: true, store: store);
      expect(allowed('$store$path'), isTrue);
      expect(validConnectionUrl(Uri.parse('$store$path')), isFalse);
      for (final url in [
        'https://other.example.com$path',
        'https://reader@store.example.com$path',
        '$store$path&redirect=https://other.example.com',
        '$store$path#fragment',
        '$store$path&ticket=second',
        '$store/other$path',
      ]) {
        expect(allowed(url), isFalse);
      }
      const fixture = 'https://kura-04d-wp.voelgoed.co.za';
      expect(
        validConnectionUrl(
          Uri.parse('$fixture$path'),
          release: true,
          store: fixture,
        ),
        isFalse,
      );
      expect(
        validConnectionUrl(Uri.parse('$store$path'), release: true),
        isFalse,
      );
    },
  );

  sqfliteFfiInit();
  late Database db;
  late Fixture api;
  late Account model;
  late int time;
  late FaultVault vault;
  Account create() => Account(api, db, vault, key, () => time);
  Future<void> signIn() async {
    await model.requestCode('reader@example.com');
    await model.verifyCode('reader@example.com', '123456');
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'installation': installation});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    vault = FaultVault();
    api = Fixture();
    time = issued;
    model = create();
    await model.restore();
  });
  tearDown(() async {
    model.dispose();
    await db.close();
  });
  test('HTTPS wire contract rejects redirects and distinguishes denial from a transient error', () async {
    final calls = <http.Request>[];
    var status = 200;
    final client = ReaderApi(
      Uri.https('api.invalid'),
      clientFactory: () => MockClient((request) async {
        calls.add(request);
        return http.Response(
          status == 401 ? '{"error":"unauthorized"}' : '{}',
          status,
        );
      }),
    );
    await client.request(
      '/v1/auth/otp/request',
      body: {'email': 'reader@example.com'},
    );
    await client.request(
      '/v1/auth/otp/verify',
      body: {'email': 'reader@example.com', 'otp': '123456'},
    );
    await client.request(
      '/v1/library',
      token: 'fixture',
      installation: installation,
    );
    status = 204;
    await client.request('/v1/auth/logout', token: 'fixture');
    expect(calls.map((r) => r.method), ['POST', 'POST', 'GET', 'POST']);
    expect(
      calls.every(
        (r) => !r.followRedirects && r.url.scheme == 'https' && !r.url.hasQuery,
      ),
      isTrue,
    );
    expect(calls.first.headers['content-type'], contains('application/json'));
    expect(calls[2].headers['x-kura-installation'], installation);
    expect(calls[2].headers['authorization'], 'Bearer fixture');
    expect(calls.last.headers['authorization'], 'Bearer fixture');
    for (status in [302, 503, 401]) {
      await expectLater(
        client.request('/v1/library'),
        status == 401 ? throwsA(isA<Denied>()) : throwsFormatException,
      );
    }
  });
  test('only a Kura denial clears offline rights on an HTTP 403', () async {
    await signIn();
    var cleared = false;
    model.clearDownloads = () async {
      cleared = true;
    };
    var body = '<html>Temporarily blocked</html>';
    final client = ReaderApi(
      Uri.https('api.invalid'),
      clientFactory: () => MockClient((_) async => http.Response(body, 403)),
    );
    api.library = () => client.request('/v1/library');
    await model.refresh();
    expect(model.status, Status.offline);
    expect(model.authorized, isTrue);
    expect(
      AccountControls(model, false).message,
      contains('Your last saved library is still available.'),
    );
    expect(
      AccountControls(model, true).message,
      contains('Jou bestaande biblioteek is steeds beskikbaar.'),
    );
    expect(cleared, isFalse);
    expect(await vault.read(key: 'session'), isNotNull);
    body = '{"error":"forbidden"}';
    await model.refresh();
    expect(model.status, Status.denied);
    expect(
      AccountControls(model, true).message,
      'Toegang geweier. Meld asseblief weer aan.',
    );
    expect(model.authorized, isFalse);
    expect(cleared, isTrue);
    expect(await vault.read(key: 'session'), isNull);
  });
  test(
    'a session expiring during refresh does not erase offline rights',
    () async {
      await signIn();
      api.library = () async {
        time += 14 * 86400;
        throw Denied(401);
      };
      await model.refresh();
      expect(model.authorized, isTrue);
      expect(model.status, Status.expired);
    },
  );
  test(
    'a failed commit after verified access loss cannot revive old rights',
    () async {
      await signIn();
      await db.execute(
        "CREATE TRIGGER fail_write BEFORE INSERT ON library BEGIN SELECT RAISE(ABORT, 'fixture'); END",
      );
      api.library = () async => response(1);
      await model.refresh();
      expect(model.authorized, isFalse);
      expect(await vault.read(key: 'session'), isNull);
    },
  );
  test('random installation survives restart without a session', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final first = create();
    await first.restore();
    expect(first.installation, hasLength(43));
    expect(first.installation, isNot(randomId()));
    await model.restore();
    expect(model.installation, first.installation);
    first.dispose();
  });
  test(
    'claim, recovery and email change use the authenticated contract',
    () async {
      await model.requestCode('reader@example.com');
      await model.verifyCode(
        'reader@example.com',
        '123456',
        storeClaim: 'c' * 43,
        recover: true,
      );
      expect(model.account, owner);
      expect(api.verifyBody!['store_claim'], 'c' * 43);
      expect(api.verifyBody!['recover'], isTrue);
      expect(api.verifyToken, isNull);
      await model.requestCode('reader@example.com', change: true);
      expect(api.lastToken, 'fixture');
      await model.verifyCode('reader@example.com', '123456', oldOtp: '654321');
      expect(api.verifyBody!['old_otp'], '654321');
      expect(api.verifyToken, 'fixture');
      expect(model.account, owner);
      expect(model.authorized, isTrue);
    },
  );
  test('cancelled code and verification cannot install a session', () async {
    await model.requestCode('reader@example.com');
    model.cancel();
    await model.verifyCode('reader@example.com', '123456');
    expect(model.account, isNull);
    await signIn();
    expect(model.books.single['title'], 'Veld');
  });
  test('Offline signatures bind account, installation, complete scope and file metadata', () async {
    for (final change in <void Function(Json)>[
      (r) => r['complete'] = false,
      (r) => r['publications'] = [],
      (r) => r['offline_authorization']['signature'] = base64Encode(
        List.filled(64, 0),
      ),
      (r) => r['publications'][0]['scopes'][0]['id'] = owner,
      for (final field in ['id', 'version', 'sha256'])
        (r) => r['publications'][0]['scopes'][0]['file'][field] =
            field == 'version' ? 4 : 'changed',
    ]) {
      final modified = response();
      change(modified);
      await expectLater(
        Catalogue.verify(modified, owner, installation, key),
        throwsFormatException,
      );
    }
    await expectLater(
      Catalogue.verify(response(), 'other', installation, key),
      throwsFormatException,
    );
    await expectLater(
      Catalogue.verify(response(), owner, 'other', key),
      throwsFormatException,
    );
    await expectLater(
      Catalogue.verify(
        response(),
        owner,
        installation,
        base64Encode(List.filled(32, 0)),
      ),
      throwsA(anything),
    );
  });
  test(
    'offline restart, coalescing, failed updates, signed empty and denial',
    () async {
      await signIn();
      final restarted = create();
      await restarted.restore();
      expect(api.reads, 1);
      expect(restarted.books.single['title'], 'Veld');
      api.library = () async => throw const SocketException('offline');
      final launch = restarted.refresh();
      expect(restarted.refresh(), same(launch));
      await launch;
      expect(api.reads, 2);
      expect(restarted.authorized, isTrue);
      for (final broken in [
        <String, dynamic>{},
        response()..['publications'] = [],
      ]) {
        api.library = () async => broken;
        await restarted.refresh();
        expect(restarted.books, hasLength(1));
        expect(restarted.status, Status.offline);
      }
      api.library = () async => response(1);
      await restarted.refresh();
      expect(restarted.books, isEmpty);
      expect(restarted.status, Status.accessRemoved);
      expect(restarted.authorized, isTrue);
      await model.restore();
      expect(model.books, isEmpty);
      api.library = () async => throw Denied();
      await restarted.refresh();
      expect(restarted.status, Status.denied);
      expect(await vault.read(key: 'session'), isNull);
      expect(await db.query('library'), isEmpty);
      restarted.dispose();
    },
  );
  test('online expiry preserves offline access until expiry, clock rollback locks across restart', () async {
    await signIn();
    time += 14 * 86400;
    await model.refresh();
    expect(api.reads, 1);
    expect(model.authorized, isTrue);
    expect(
      AccountControls(model, true).message,
      'Meld weer aan om jou biblioteek by te werk.',
    );
    time = issued + 30 * 86400;
    await model.checkTime();
    expect(model.authorized, isFalse);
    expect(
      AccountControls(model, false).message,
      'Your offline access has expired. Sign in again to regain access.',
    );
    expect(
      AccountControls(model, true).message,
      'Jou vanlyn toegang het verval. Meld weer aan om toegang te kry.',
    );
    time = issued + 1;
    final restarted = create();
    await restarted.restore();
    expect(restarted.status, Status.clock);
    expect(restarted.authorized, isFalse);
    expect(await db.query('library'), hasLength(1));
    restarted.dispose();
  });
  test(
    'denial locks through failed deletes, restart and same-account enrollment',
    () async {
      await signIn();
      final old = (await db.query('library')).single;
      await db.execute(
        "CREATE TRIGGER block_delete BEFORE DELETE ON library BEGIN SELECT RAISE(ABORT, 'fixture'); END",
      );
      api.library = () async => throw Denied();
      await model.refresh();
      expect(model.status, Status.cleanupRequired);
      expect(model.phase, Phase.locked);
      expect(model.books, isEmpty);
      expect(await vault.read(key: 'session'), isNull);
      model.dispose();
      model = create();
      await model.restore();
      expect(model.status, Status.cleanupRequired);
      await signIn();
      expect(model.account, isNull);
      await db.execute('DROP TRIGGER block_delete');
      await model.logout();
      expect(model.phase, Phase.signedOut);
      api.library = () async => throw const SocketException('offline');
      await signIn();
      expect(model.account, owner);
      // Even if an old row survives, the new session cannot adopt it.
      await db.insert('library', old);
      model.dispose();
      model = create();
      await model.restore();
      expect(model.authorized, isFalse);
      api.library = () async => response();
      await model.refresh();
      expect(model.authorized, isTrue);
    },
  );

  test(
    'durable logout marker blocks a surviving bearer and catalogue until retry',
    () async {
      await signIn();
      vault.unavailable = true;
      await db.execute(
        "CREATE TRIGGER block_delete BEFORE DELETE ON library BEGIN SELECT RAISE(ABORT, 'fixture'); END",
      );
      final clearing = model.logout();
      expect(model.phase, Phase.locked);
      expect(model.status, Status.clearing);
      expect(model.authorized, isFalse);
      await clearing;
      expect(model.status, Status.cleanupRequired);
      expect(await vault.read(key: 'session'), isNotNull);
      expect(await db.query('library'), hasLength(1));
      model.dispose();
      model = create();
      await model.restore();
      await model.refresh();
      expect(api.reads, 1);
      expect(model.status, Status.cleanupRequired);
      expect(model.account, isNull);
      vault.unavailable = false;
      await db.execute('DROP TRIGGER block_delete');
      await model.logout();
      expect(model.phase, Phase.signedOut);
      expect(await vault.read(key: 'session'), isNull);
      expect(await db.query('library'), isEmpty);
      expect(await db.query('pending_logout'), isEmpty);
    },
  );

  test('no writable storage leaves logout explicitly unresolved', () async {
    await signIn();
    vault.unavailable = true;
    await db.execute('PRAGMA query_only = ON');
    await model.logout();
    expect(model.phase, Phase.locked);
    expect(model.status, Status.cleanupRequired);
    expect(model.authorized, isFalse);
    await db.execute('PRAGMA query_only = OFF');
    vault.unavailable = false;
    await model.logout();
    expect(model.phase, Phase.signedOut);
  });

  test('logout and account switch discard late responses', () async {
    await signIn();
    final started = Completer<void>();
    final pending = Completer<Json>();
    api.library = () {
      started.complete();
      return pending.future;
    };
    final old = model.refresh();
    await started.future;
    final logout = model.logout();
    expect(model.books, isEmpty);
    await logout;
    expect(await vault.read(key: 'session'), isNull);
    expect(api.revoked, isTrue);
    api.user = '00000000-0000-7000-8000-000000000009';
    api.library = () async => response();
    await signIn();
    pending.complete(response());
    await old;
    expect(model.account, api.user);
    expect(model.books, isEmpty);
    expect(await db.query('library'), isEmpty);
  });
  testWidgets('Back after requesting a code restores the profile controls', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: AccountControls(model, false))),
    );
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'reader@example.com');
    tester.testTextInput.hide();
    await tester.pump();
    await tester.ensureVisible(find.text('Send code'));
    await tester.tap(find.text('Send code'));
    await tester.pumpAndSettle();
    expect(model.codeSent, isTrue);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(model.phase, Phase.signedOut);
    expect(model.codeSent, isFalse);
    expect(find.text('Sign in'), findsOneWidget);
  });
  test('reassociation clears downloads and refuses the old signed library for the new UUID', () async {
    await signIn();
    final previous = model.enrollment;
    var cleared = false;
    model.clearDownloads = () async {
      cleared = true;
    };
    await model.connect('start', open: (uri) async => true);
    expect(model.pendingConnection, isTrue);
    api.connectionReply = {
      'state': 'connected',
      'session': {
        'token_type': 'Bearer',
        'account_id': '00000000-0000-7000-8000-000000000002',
        'access_token': 'fixture',
        'expires_at': issued + 86400,
      },
    };
    await model.connect('confirm', otp: '123456');
    expect(cleared, isTrue);
    expect(model.connected, isTrue);
    expect(model.enrollment, isNot(previous));
    expect(model.books, isEmpty);
    expect(await db.query('library'), isEmpty);
    final restored = create();
    await restored.restore();
    expect(restored.account, model.account);
    expect(restored.books, isEmpty);
    restored.dispose();
  });

  for (final af in [false, true]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets('Voelgoed confirmation af=$af scale=$scale', (tester) async {
        await tester.runAsync(signIn);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: kuraTheme(),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    ListenableBuilder(
                      listenable: model,
                      builder: (_, _) => ConnectPurchases(model, af),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(
          find.text(
            af ? 'Koppel Voelgoed-aankope' : 'Connect Voelgoed purchases',
          ),
          findsOneWidget,
        );
        await model.connect(
          'start',
          open: (uri) async => uri.host == 'kura-04d-wp.voelgoed.co.za',
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('90'), findsOneWidget);
        final confirm = find.text(
          af ? 'Bevestig koppeling' : 'Confirm connection',
        );
        expect(
          tester
              .widget<FilledButton>(
                find.ancestor(of: confirm, matching: find.byType(FilledButton)),
              )
              .onPressed,
          isNull,
        );
        await tester.enterText(find.byType(TextField), '123456');
        await tester.pumpAndSettle();
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(
          find.textContaining(af ? 'ondersteuning' : 'support'),
          findsOneWidget,
        );
        await model.connect('start', open: (_) async => true);
        await tester.pumpAndSettle();
        final cancel = find.text(af ? 'Kanselleer' : 'Cancel');
        await tester.ensureVisible(cancel);
        await tester.pumpAndSettle();
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        expect(
          find.textContaining(af ? 'gekanselleer' : 'cancelled'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
  testWidgets('native OTP form omits store claim and requires six digits', (
    tester,
  ) async {
    await tester.pumpWidget(MaterialApp(home: OtpPage(model, false)));
    expect(find.textContaining('valid for five minutes'), findsOneWidget);
    expect(find.textContaining('within 90 seconds'), findsNothing);
    expect(find.text('Link code (optional)'), findsNothing);
    expect(find.text('Sign me out of other sessions'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'reader@example.com');
    tester.testTextInput.hide();
    await tester.pump();
    await tester.ensureVisible(find.text('Send code'));
    await tester.tap(find.text('Send code'));
    await tester.pumpAndSettle();
    expect(model.codeSent, isTrue);
    await tester.ensureVisible(find.text('Six-digit code'));
    expect(find.text('Six-digit code'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Verify code'),
    );
    expect(button.onPressed, isNull);
    await tester.enterText(find.byType(TextField).last, '123456');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Verify code'),
          )
          .onPressed,
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('Afrikaans email change labels both codes at large text', (
    tester,
  ) async {
    await tester.runAsync(signIn);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            textScaler: TextScaler.linear(1.6),
            disableAnimations: true,
          ),
          child: OtpPage(model, true, change: true),
        ),
      ),
    );
    expect(find.text('Nuwe e-posadres'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'reader@example.com');
    await tester.pump();
    await tester.ensureVisible(find.text('Stuur kode'));
    await tester.tap(find.text('Stuur kode'));
    await tester.pumpAndSettle();
    expect(find.text('Kode gestuur na huidige e-posadres'), findsOneWidget);
    expect(find.text('Kode gestuur na nuwe e-posadres'), findsOneWidget);
    expect(find.text('Stuur ’n nuwe kode'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('bilingual controls and cancellation at large text', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: AccountControls(model, true),
          ),
        ),
      ),
    );
    expect(find.text('Meld aan'), findsOneWidget);
    await model.requestCode('reader@example.com');
    await tester.pump();
    expect(find.text('Kanselleer'), findsOneWidget);
    model.cancel();
    await tester.pump();
    expect(model.phase, Phase.signedOut);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: AccountControls(model, false))),
    );
    expect(find.text('Sign in'), findsOneWidget);
  });
}

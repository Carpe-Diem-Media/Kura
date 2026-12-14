import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader_lab/account.dart';
import 'package:reader_lab/catalogue.dart';
import 'package:reader_lab/shell.dart';
import 'package:reader_lab/reader_api.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const owner = '00000000-0000-7000-8000-000000000001';
const issued = 1800000000;
final installation = 'a' * 43;
final state = 'fixture.${'z' * 43}';
final link = 'https://reader.invalid/login#code=${'b' * 43}&state=$state';
final vectors = jsonDecode(File('test/offline.json').readAsStringSync());
final key = vectors['public'] as String;
Json response([int index = 0]) =>
    jsonDecode(jsonEncode(vectors['responses'][index]));

class Fixture extends ReaderApi {
  Fixture() : super(Uri.https('api.invalid'));
  String user = owner;
  String? challenge;
  int reads = 0;
  bool revoked = false;
  Future<Json> Function() library = () async => response();
  @override
  Future<Json> request(
    String path, {
    Json? body,
    String? token,
    String? installation,
  }) async {
    switch (path) {
      case '/v1/auth/start':
        challenge = body!['challenge'];
        expect(body.keys, ['challenge']);
        return {
          'state': state,
          'url':
              'https://wp.invalid/wp-admin/admin-post.php?action=kura_authorize&state=$state',
        };
      case '/v1/auth/exchange':
        expect(
          encode(sha256.convert(ascii.encode(body!['verifier'])).bytes),
          challenge,
        );
        expect(body['state'], state);
        expect(body['code'], 'b' * 43);
        return {
          'account_id': user,
          'token_type': 'Bearer',
          'access_token': 'fixture',
          'expires_at': issued + 14 * 86400,
        };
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
  sqfliteFfiInit();
  late Database db;
  late Fixture api;
  late Account model;
  late int time;
  late FaultVault vault;
  Account create() => Account(api, db, vault, key, () => time);
  Future<void> signIn() async {
    await model.start((url) async => url.host == 'wp.invalid');
    await model.callback(link);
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
    await client.request('/v1/auth/start', body: {'challenge': 'fixture'});
    await client.request('/v1/auth/exchange', body: {'state': 'fixture'});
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
  test('exact callback and state, cancellation, replay and recovery', () async {
    for (final invalid in [
      link.replaceFirst('https:', 'http:'),
      link.replaceFirst('invalid/', 'invalid:443/'),
      link.replaceFirst('/login', '/login/'),
      link.replaceFirst('#', '?'),
      '$link&state=$state',
      '${link}x',
    ]) {
      await model.start((_) async => true);
      await model.callback(invalid);
      expect(model.phase, Phase.signedOut);
      expect(model.status, Status.failed);
    }
    await model.start((_) async => true);
    model.cancel();
    await model.callback(link);
    expect(model.account, isNull);
    await signIn();
    await model.callback(link);
    expect(api.reads, 1);
    expect(model.books.single['title'], 'Veld');
  });
  test('OTP signatures bind account, installation, complete scope and file metadata', () async {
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
      }
      api.library = () async => response(1);
      await restarted.refresh();
      expect(restarted.books, isEmpty);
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
    time = issued + 30 * 86400;
    await model.checkTime();
    expect(model.authorized, isFalse);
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
  testWidgets('bilingual controls and ten-minute cancellation at large text', (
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
    await model.start((_) async => true);
    await tester.pump();
    expect(find.text('Kanselleer'), findsOneWidget);
    await tester.pump(const Duration(minutes: 10));
    expect(model.phase, Phase.signedOut);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: AccountControls(model, false))),
    );
    expect(find.text('Sign in'), findsOneWidget);
  });
}

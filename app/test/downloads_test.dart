import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reader_lab/account.dart';
import 'package:reader_lab/catalogue.dart';
import 'package:reader_lab/downloads.dart';
import 'package:reader_lab/library.dart';
import 'package:reader_lab/navigation.dart';
import 'package:reader_lab/reader_api.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'account_test.dart' show Fixture, installation, issued, owner, response;

class Api extends Fixture {
  late int Function() now;
  int calls = 0;
  bool denied = false;
  late Json metadata;
  @override
  Future<Json> request(
    String path, {
    Json? body,
    String? token,
    String? installation,
  }) async {
    if (!path.endsWith('/download')) {
      final result = await super.request(
        path,
        body: body,
        token: token,
        installation: installation,
      );
      if (path == '/v1/auth/otp/verify') {
        result['expires_at'] = now() + 14 * 86400;
      }
      return result;
    }
    expect(path, '/v1/files/${metadata['id']}/download');
    expect(token, 'fixture');
    calls++;
    if (denied) throw Denied();
    return {
      ...metadata,
      'file_id': metadata['id'],
      'url': 'https://object.invalid/$calls',
    };
  }
}

void main() {
  sqfliteFfiInit();
  late Database db;
  late Directory root;
  late Account model;
  late Downloads downloads;
  late PublicationFile file;
  late Api api;
  late int time, version;
  late String public;
  late List<int> data;
  late Future<http.StreamedResponse> Function(http.BaseRequest) send;
  final signer = Ed25519();
  late SimpleKeyPair pair;
  bool audioIndex = false;
  Future<Json> catalogue() async {
    final snapshot = response()..remove('offline_authorization');
    final scope = snapshot['publications'][0]['scopes'][0];
    api.metadata = scope['file']
      ..['sha256'] = sha256.convert(data).toString()
      ..['version'] = version
      ..['size_bytes'] = data.length;
    if (audioIndex) {
      scope['format'] = 'mp3';
      api.metadata['mime_type'] = 'audio/mpeg';
      api.metadata['navigation'] = {
        'file_id': api.metadata['id'],
        'sha256': api.metadata['sha256'],
        'version': version,
        'chapters': {'Begin': 0, 'Einde': 12000},
      };
    }
    final bytes = utf8.encode(
      jsonEncode({
        'iat': time,
        'exp': time + 30 * 86400,
        'sub': api.user,
        'installation': installation,
        'catalogue': snapshot,
      }),
    );
    final signature = await signer.sign(bytes, keyPair: pair);
    return {
      ...snapshot,
      'offline_authorization': {
        'payload': base64Encode(bytes),
        'signature': base64Encode(signature.bytes),
      },
    };
  }

  Future<void> restore() async {
    model = Account(api, db, const FlutterSecureStorage(), public, () => time);
    downloads = Downloads(
      model,
      root,
      clientFactory: () => MockClient.streaming((request, _) async {
        expect(request.method, 'GET');
        expect(request.headers.containsKey('authorization'), isFalse);
        expect(request.followRedirects, isFalse);
        expect(request.url.path, '/${api.calls}');
        return send(request);
      }),
    );
    await downloads.init();
    await model.restore();
    downloads.reconcile();
    await downloads.settled;
  }

  Future<void> login() async {
    await model.requestCode('reader@example.com');
    await model.verifyCode('reader@example.com', '123456');
  }

  Future<void> restart() async {
    downloads.dispose();
    model.dispose();
    await db.close();
    db = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
    await restore();
  }

  Future<void> run() async {
    downloads.start(file);
    await downloads.settled;
  }

  http.StreamedResponse reply(
    List<int> bytes, {
    int code = 200,
    String? range,
    int? length,
  }) => http.StreamedResponse(
    Stream.value(bytes),
    code,
    contentLength: length,
    headers: {'content-range': ?range},
  );
  Stage? stage() => downloads.jobs[file.key]?.stage;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'installation': installation});
    root = await Directory.systemTemp.createTemp();
    db = await databaseFactoryFfi.openDatabase('${root.path}/test.db');
    pair = await signer.newKeyPair();
    public = base64Encode((await pair.extractPublicKey()).bytes);
    time = issued;
    version = 1;
    audioIndex = false;
    data = [1, 2, 3, 4];
    api = Api()
      ..now = (() => time)
      ..library = catalogue;
    send = (_) async => reply(data);
    await restore();
    await login();
    file = downloads.files.single;
  });
  tearDown(() async {
    await downloads.settled;
    downloads.dispose();
    model.dispose();
    await db.close();
    await root.delete(recursive: true);
  });
  test(
    'fresh authorization, expired URL, interrupted range and duplicate taps',
    () async {
      send = (_) async => reply([], code: 403);
      downloads.start(file);
      await run();
      expect(api.calls, 1);
      expect(stage(), Stage.failed);
      send = (_) async => reply([1, 2]);
      await run();
      expect(stage(), Stage.failed);
      await restart();
      expect(stage(), Stage.paused);
      send = (request) async {
        expect(request.headers['range'], 'bytes=2-');
        return reply([3, 4], code: 206, range: 'bytes 2-3/4', length: 2);
      };
      await run();
      expect(stage(), Stage.ready);
      expect(api.calls, 3);
      expect(await (await downloads.open(file)).readAsBytes(), data);
    },
  );
  test('wrong range or length fails, full response replaces partial', () async {
    send = (_) async => reply([1]);
    await run();
    for (final range in [
      'bytes 0-3/4',
      'bytes 1-2/4',
      'bytes 1-3/5',
      'invalid',
    ]) {
      send = (_) async => reply([2, 3, 4], code: 206, range: range);
      await run();
      expect(stage(), Stage.failed);
    }
    send = (_) async => reply(data, length: 7);
    await run();
    expect(stage(), Stage.failed);
    send = (_) async => reply([...data, 5]);
    await run();
    expect(stage(), Stage.failed);
    send = (_) async => reply(data);
    await run();
    expect(stage(), Stage.ready);
  });
  test('metadata mismatch, denial and corruption never publish', () async {
    final original = api.metadata;
    for (final field in ['version', 'mime_type', 'size_bytes', 'sha256']) {
      api.metadata = {...original, field: 0};
      await run();
      expect(stage(), Stage.failed);
    }
    api.metadata = original;
    api.denied = true;
    await run();
    await model.refresh();
    expect(model.authorized, isTrue);
    expect(stage(), Stage.failed);
    api.denied = false;
    send = (_) async => reply([4, 3, 2, 1]);
    await run();
    expect(stage(), Stage.failed);
    expect(File('${root.path}/${file.key}.part').existsSync(), isFalse);
  });
  test('signed chapter index survives a local-only restart', () async {
    audioIndex = true;
    await model.refresh();
    file = downloads.files.single;
    await run();
    final reads = api.reads;
    await restart();
    final restored = downloads.files.single;
    await downloads.open(restored);
    final index = Supplement.match(
      restored.navigation,
      restored.id,
      restored.version,
      restored.digest,
    );
    expect(index!.chapters(const Duration(seconds: 20)).last.label, 'Einde');
    expect(api.reads, reads);
    expect(api.calls, 1);
  });
  test(
    'locked restart retains activity and permits only enrolled removal',
    () async {
      await run();
      final local = await downloads.open(file);
      await downloads.opened(file);
      final opened = downloads.activity[file.key];
      expect(opened, isNotNull);
      time = issued + 30 * 86400;
      await restart();
      expect(model.books, isEmpty);
      expect(downloads.activity[file.key], opened);
      expect(stage(), Stage.locked);
      const other = 'foreign.epub';
      downloads.jobs[other] = Transfer(Stage.locked);
      expect(downloads.ownedKeys, [file.key]);
      downloads.remove(other);
      downloads.remove(file.key);
      await downloads.settled;
      expect(local.existsSync(), isFalse);
      expect(downloads.jobs.remove(other)?.stage, Stage.locked);
      expect(downloads.ownedKeys, isEmpty);
      await model.logout();
      expect(downloads.activity, isEmpty);
      expect(await db.query('activity'), isEmpty);
    },
  );
  test(
    'offline restart, clock lock, expiry, renewal and on-open corruption',
    () async {
      await run();
      await restart();
      api.library = () async => throw const SocketException('offline');
      await model.refresh();
      final local = await downloads.open(file);
      time--;
      await model.checkTime();
      expect(stage(), Stage.locked);
      time = issued + 30 * 86400;
      await model.checkTime();
      await expectLater(downloads.open(file), throwsFormatException);
      api.library = catalogue;
      await login();
      await downloads.open(file);
      expect(api.calls, 1);
      await local.writeAsBytes([4, 3, 2, 1]);
      await expectLater(downloads.open(file), throwsFormatException);
      await downloads.settled;
      expect(local.existsSync(), isFalse);
    },
  );
  test(
    'same grant keeps bytes, replacement isolates position and withdraws file',
    () async {
      await run();
      final local = await downloads.open(file);
      await Positions(db).save(file.key, '42');
      await model.refresh();
      expect(stage(), Stage.ready);
      version++;
      await model.refresh();
      await downloads.settled;
      expect(local.existsSync(), isFalse);
      expect(await Positions(db).read(downloads.files.single.key), isNull);
      await expectLater(downloads.open(file), throwsFormatException);
    },
  );
  test('restart between rename and Ready drops uncommitted file', () async {
    await run();
    final local = await downloads.open(file);
    await db.update('downloads', {'stage': 'verifying'});
    await restart();
    expect(stage(), Stage.paused);
    expect(local.existsSync(), isFalse);
    await run();
    expect(stage(), Stage.ready);
  });
  test('storage failure is recoverable', () async {
    final obstruction = await Directory('${root.path}/${file.key}.part')
        .create();
    await run();
    expect(downloads.storageError, isTrue);
    expect(stage(), Stage.failed);
    await obstruction.delete();
    await run();
    expect(stage(), Stage.ready);
  });
  for (final action in ['pause', 'remove', 'logout', 'switch']) {
    test('$action invalidates a pending transfer', () async {
      final started = Completer<void>();
      final result = Completer<http.StreamedResponse>();
      send = (_) {
        started.complete();
        return result.future;
      };
      downloads.start(file);
      await started.future;
      Future<void>? pending;
      switch (action) {
        case 'pause':
          downloads.pause(file.key);
        case 'remove':
          downloads.remove(file.key);
        case 'logout':
          pending = model.logout();
        case 'switch':
          api.user = owner.replaceFirst('001', '009');
          pending = login();
          await pending;
      }
      result.complete(reply(data));
      await pending;
      await downloads.settled;
      expect(stage(), action == 'pause' ? Stage.paused : null);
      await expectLater(downloads.open(file), throwsFormatException);
    });
  }

  for (final action in ['logout', 'switch', 'replace', 'remove', 'expiry']) {
    test('reader and playback callbacks stop on $action', () async {
      await run();
      final guard = downloads.readerGuard(file);
      var stopped = false;
      void check() {
        if (!guard()) stopped = true;
      }

      downloads.addListener(check);
      await model.refresh();
      expect(stopped, isFalse);
      switch (action) {
        case 'logout':
          await model.logout();
        case 'switch':
          api.user = owner.replaceFirst('001', '009');
          await login();
        case 'replace':
          version++;
          await model.refresh();
        case 'remove':
          downloads.remove(file.key);
          await downloads.settled;
          await run();
        case 'expiry':
          time += 30 * 86400;
          await model.checkTime();
      }
      expect(stopped, isTrue);
      expect(guard(), isFalse);
      downloads.removeListener(check);
    });
  }

  test('range rejection starts over with a new grant', () async {
    send = (_) async => reply([1, 2]);
    await run();
    send = (request) async => request.headers.containsKey('range')
        ? reply([], code: 416)
        : reply(data);
    await run();
    expect(api.calls, 3);
    expect(stage(), Stage.ready);
  });

  test(
    'withdrawal during verification prevents a stale Ready record',
    () async {
      void cancel() {
        if (stage() == Stage.verifying) downloads.remove(file.key);
      }

      downloads.addListener(cancel);
      await run();
      await downloads.settled;
      expect(stage(), isNull);
      expect(await db.query('downloads'), isEmpty);
      expect(File('${root.path}/${file.key}').existsSync(), isFalse);
    },
  );
}

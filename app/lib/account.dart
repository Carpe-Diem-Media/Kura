import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';

import 'catalogue.dart';
import 'reader_api.dart';

enum Phase { signedOut, signingIn, active, locked }

enum Status {
  ready,
  syncing,
  current,
  offline,
  expired,
  denied,
  failed,
  clock,
  storage,
}

class Account extends ChangeNotifier {
  final ReaderApi api;
  final Database db;
  final FlutterSecureStorage vault;
  final String publicKey;
  final int Function() now;
  Account(this.api, this.db, this.vault, this.publicKey, this.now);

  Phase phase = Phase.signedOut;
  Status status = Status.ready;
  late String installation;
  Json? _session;
  Catalogue? _catalogue;
  int _generation = 0;
  int _lastSeen = 0;
  Future<void>? _pending;
  Timer? _deadline;
  Login? _login;
  Future<void> _writes = Future.value();

  String? get account => _session?['account_id'];
  bool get onlineSession => _session != null && now() < _session!['expires_at'];
  bool get clockBack => now() < _lastSeen;
  bool get authorized =>
      phase == Phase.active &&
      !clockBack &&
      _catalogue != null &&
      now() < _catalogue!.expires;
  List<Json> get books => authorized ? _catalogue!.books : const [];

  // Serialize secure writes so logout always follows any in-flight exchange.
  Future<void> _save(Json? value) {
    final generation = _generation;
    final previous = _session;
    Future<void> store(Json? session) => session == null
        ? vault.delete(key: 'session')
        : vault.write(key: 'session', value: jsonEncode(session));
    final result = _writes.then((_) async {
      if (value != null && generation != _generation) return;
      await store(value);
      if (value != null && generation != _generation) await store(previous);
    });
    _writes = result.catchError((_) {});
    return result;
  }

  Future<void> restore() async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS library (account TEXT PRIMARY KEY, snapshot TEXT NOT NULL, seen INTEGER NOT NULL)',
    );
    final saved = await vault.read(key: 'installation');
    installation = saved ?? randomId();
    if (saved == null) {
      await vault.write(key: 'installation', value: installation);
    }
    final raw = await vault.read(key: 'session');
    if (raw == null) return;
    _session = jsonDecode(raw) as Json;
    phase = Phase.locked;
    final rows = await db.query(
      'library',
      where: 'account = ?',
      whereArgs: [account],
    );
    if (rows.isNotEmpty) {
      final row = rows.single;
      try {
        _catalogue = await Catalogue.verify(
          jsonDecode(row['snapshot'] as String),
          account!,
          installation,
          publicKey,
        );
        _lastSeen = row['seen'] as int;
        require(_lastSeen >= _catalogue!.issued);
      } catch (_) {
        _catalogue = null;
        status = Status.failed;
      }
    }
    await checkTime();
  }

  Future<void> checkTime() async {
    if (_session == null || phase == Phase.signingIn) return;
    final current = now();
    if (current < _lastSeen) {
      phase = Phase.locked;
      status = Status.clock;
    } else if (_catalogue != null) {
      phase = current >= _catalogue!.expires ? Phase.locked : Phase.active;
      if (phase == Phase.locked || !onlineSession) status = Status.expired;
      _lastSeen = current;
      final generation = _generation;
      try {
        await db.rawUpdate(
          'UPDATE library SET seen = max(seen, ?) WHERE account = ?',
          [current, account],
        );
      } catch (_) {
        if (generation != _generation) return;
        phase = Phase.locked;
        status = Status.storage;
      }
    } else if (!onlineSession) {
      status = Status.expired;
    }
    notifyListeners();
  }

  Future<void> start(Future<bool> Function(Uri) launch) async {
    if (phase == Phase.signingIn) return;
    final generation = ++_generation;
    _pending = null;
    phase = Phase.signingIn;
    status = Status.ready;
    notifyListeners();
    _deadline = Timer(const Duration(minutes: 10), () => cancel(failed: true));
    try {
      final login = Login();
      final response = await api.request(
        '/v1/auth/start',
        body: {'challenge': login.challenge},
      );
      if (generation != _generation) return;
      final url = login.start(response);
      _login = login;
      if (!await launch(url) && generation == _generation) cancel(failed: true);
    } catch (_) {
      if (generation == _generation) cancel(failed: true);
    }
  }

  void cancel({bool failed = false}) {
    if (phase != Phase.signingIn) return;
    _deadline?.cancel();
    _generation++;
    _login = null;
    phase = _session == null ? Phase.signedOut : Phase.active;
    if (_session != null && !authorized) phase = Phase.locked;
    status = failed ? Status.failed : Status.ready;
    notifyListeners();
  }

  Future<void> callback(String link) async {
    final login = _login;
    if (login == null) return;
    _login = null;
    final generation = _generation;
    try {
      final result = await api.request(
        '/v1/auth/exchange',
        body: login.exchange(link),
      );
      if (generation != _generation) return;
      require(
        identifier(result['account_id']) &&
            result['token_type'] == 'Bearer' &&
            nonempty(result['access_token']) &&
            positive(result['expires_at']),
      );
      _deadline?.cancel();
      final previous = account;
      await _save(result);
      if (generation != _generation) return;
      if (previous != result['account_id']) {
        _catalogue = null;
        _lastSeen = 0;
      }
      _session = result;
      phase = Phase.active;
      if (!authorized) phase = Phase.locked;
      notifyListeners();
      if (previous != null && previous != account) {
        try {
          await db.delete(
            'library',
            where: 'account = ?',
            whereArgs: [previous],
          );
        } on DatabaseException {
          if (generation != _generation) return;
          status = Status.storage;
          notifyListeners();
        }
      }
      if (generation == _generation) await refresh();
    } catch (_) {
      if (generation == _generation) cancel(failed: true);
    }
  }

  Future<void> refresh() {
    if (_session == null || phase == Phase.signingIn) return Future.value();
    final generation = _generation;
    return _pending ??= _sync(generation).whenComplete(() {
      if (generation == _generation) _pending = null;
    });
  }

  Future<void> _sync(int generation) async {
    await checkTime();
    if (generation != _generation || !onlineSession) return;
    status = Status.syncing;
    notifyListeners();
    final owner = account!;
    try {
      final response = await api.request(
        '/v1/library',
        token: _session!['access_token'],
        installation: installation,
      );
      if (generation != _generation) return;
      final next = await Catalogue.verify(
        response,
        owner,
        installation,
        publicKey,
      );
      if (generation != _generation) return;
      final current = now();
      require(
        next.issued >= (_catalogue?.issued ?? 0) && current < next.expires,
      );
      // A repeated snapshot cannot lower a previously observed time.
      final floor = next.issued > (_catalogue?.issued ?? 0)
          ? next.issued
          : _lastSeen;
      final seen = current < floor ? floor : current;
      await db.transaction((txn) async {
        if (generation != _generation) return;
        await txn.insert('library', {
          'account': owner,
          'snapshot': jsonEncode(response),
          'seen': seen,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        require(generation == _generation);
      });
      if (generation != _generation) return;
      _catalogue = next;
      _lastSeen = seen;
      phase = clockBack ? Phase.locked : Phase.active;
      status = clockBack ? Status.clock : Status.current;
    } on DatabaseException {
      // The verified response may have removed rights. Never fall back to
      // the old authorization when the replacement could not be committed.
      if (generation != _generation) return;
      await logout(denied: true);
      if (_session == null) status = Status.storage;
    } on Denied catch (error) {
      if (generation != _generation) return;
      if (error.status == 401 && !onlineSession) {
        await checkTime();
      } else {
        await logout(denied: true);
      }
      return;
    } catch (_) {
      if (generation != _generation) return;
      status = clockBack ? Status.clock : Status.offline;
    }
    notifyListeners();
  }

  Future<void> logout({bool denied = false}) async {
    final owner = account;
    final token = _session?['access_token'];
    final generation = ++_generation;
    _deadline?.cancel();
    _login = null;
    _pending = null;
    _session = null;
    _catalogue = null;
    _lastSeen = 0;
    phase = denied ? Phase.locked : Phase.signedOut;
    status = denied ? Status.denied : Status.ready;
    notifyListeners();
    if (!denied && token != null) unawaited(_revoke(token));
    try {
      await Future.wait([
        _save(null),
        db.delete('library', where: 'account = ?', whereArgs: [owner]),
      ]);
    } catch (_) {
      if (generation == _generation) {
        status = Status.storage;
        notifyListeners();
      }
    }
  }

  Future<void> _revoke(String token) async {
    try {
      await api.request('/v1/auth/logout', token: token);
    } catch (_) {
      // Local logout is final. Never queue a bearer for a later retry.
    }
  }

  @override
  void dispose() {
    _deadline?.cancel();
    _generation++;
    super.dispose();
  }
}

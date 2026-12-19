import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';

import 'catalogue.dart';
import 'reader_api.dart';

const _fixtureStore = 'https://kura-04d-wp.voelgoed.co.za';
const _releaseStore = String.fromEnvironment('KURA_STORE_ORIGIN');

bool validConnectionUrl(
  Uri url, {
  bool release = kReleaseMode,
  String store = _releaseStore,
}) {
  final origin = release ? store : _fixtureStore;
  if (!url.isScheme('https') ||
      url.host.isEmpty ||
      url.userInfo.isNotEmpty ||
      url.origin != origin ||
      (release && url.host == Uri.parse(_fixtureStore).host)) {
    return false;
  }
  // Only the opaque launch envelope belongs in this browser request.
  return url.path == '/wp-admin/admin-post.php' &&
      !url.hasFragment &&
      RegExp(r'^action=kura_connect&ticket=[A-Za-z0-9_-]+$')
          .hasMatch(url.query);
}

enum Phase { signedOut, signingIn, active, locked }

enum Status {
  ready,
  syncing,
  current,
  accessRemoved,
  offline,
  expired,
  denied,
  failed,
  clock,
  storage,
  clearing,
  cleanupRequired,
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
  bool authBusy = false;
  bool codeSent = false;
  bool changingEmail = false;
  Future<void> _writes = Future.value();

  String? get account => _session?['account_id'];
  String get _cacheKey => '$account:${_session!['enrollment']}';
  bool get onlineSession => _session != null && now() < _session!['expires_at'];
  bool get clockBack => now() < _lastSeen;
  bool get authorized =>
      phase == Phase.active &&
      !clockBack &&
      _catalogue != null &&
      now() < _catalogue!.expires;
  List<Json> get books => authorized ? _catalogue!.books : const [];

  // Signature and enrollment still identify removable files after expiry.
  // Never use this projection to authorize a read.
  Iterable<Json> get removalScopes sync* {
    if (enrollment == null) return;
    for (final book in _catalogue?.books ?? const <Json>[]) {
      for (final scope in book['scopes'] as List) {
        if (scope['file'] != null) yield scope;
      }
    }
  }

  int get generation => _generation;
  String? get enrollment => _session == null ? null : _cacheKey;
  Future<void> Function()? clearDownloads;

  Future<Json> authorizeFile(String id) {
    require(
      onlineSession &&
          authorized &&
          books.any(
            (book) => (book['scopes'] as List).any(
              (scope) => scope['file']?['id'] == id,
            ),
          ),
    );
    return api.request(
      '/v1/files/$id/download',
      token: _session!['access_token'],
    );
  }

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
    await db.execute(
      'CREATE TABLE IF NOT EXISTS pending_logout (id INTEGER PRIMARY KEY)',
    );
    final saved = await vault.read(key: 'installation');
    installation = saved ?? randomId();
    if (saved == null) {
      await vault.write(key: 'installation', value: installation);
    }
    // Retry interrupted cleanup before accepting any stored credential.
    if ((await db.query('pending_logout')).isNotEmpty) {
      await logout();
      return;
    }
    final raw = await vault.read(key: 'session');
    if (raw == null) {
      final orphan = await db.query('library', columns: ['account'], limit: 1);
      if (orphan.isNotEmpty) await logout();
      return;
    }
    final session = jsonDecode(raw) as Json;
    // A vault cleanup marker or a legacy session cannot authorize a cache.
    if (!nonempty(session['enrollment'])) {
      await logout();
      return;
    }
    _session = session;
    phase = Phase.locked;
    final rows = await db.query(
      'library',
      where: 'account = ?',
      whereArgs: [_cacheKey],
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
          [current, _cacheKey],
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

  bool get connected =>
      _session?['connected'] == true || _catalogue?.connected == true;
  String? _attempt;
  bool get pendingConnection => _attempt != null;
  String connection = 'idle';

  Future<void> connect(
    String action, {
    String? otp,
    Future<bool> Function(Uri)? open,
  }) async {
    if (!onlineSession || authBusy || phase == Phase.signingIn) return;
    var generation = _generation;
    authBusy = true;
    notifyListeners();
    try {
      final reply = await api.request(
        '/v1/auth/connect',
        token: _session!['access_token'],
        body: {'action': action, 'attempt': ?_attempt, 'otp': ?otp},
      );
      if (generation != _generation) return;
      final state = reply['state'] as String;
      if (state == 'pending') {
        final url = Uri.parse(reply['url']);
        require(validConnectionUrl(url));
        _attempt = reply['attempt'] as String;
        require(await open!(url));
        if (generation != _generation) return;
      } else {
        _attempt = null;
      }
      connection = state;
      if (state == 'connected') {
        final replacement = reply['session'] as Json?;
        if (replacement != null) {
          require(
            identifier(replacement['account_id']) &&
                replacement['account_id'] != account &&
                replacement['token_type'] == 'Bearer' &&
                nonempty(replacement['access_token']) &&
                positive(replacement['expires_at']),
          );
          // Finish the existing logout barrier before another UUID can see local data.
          generation++;
          await logout(denied: true);
          if (generation != _generation || status != Status.denied) return;
          authBusy = true;
          replacement['enrollment'] = randomId();
        }
        final next = {...(replacement ?? _session!), 'connected': true};
        await _save(next);
        if (generation != _generation) return;
        _session = next;
        connection = action == 'start' ? 'already' : 'connected';
        await refresh();
      }
    } catch (_) {
      if (generation == _generation) {
        if (action == 'cancel' || action == 'start') _attempt = null;
        connection = 'failed';
      }
    } finally {
      if (generation == _generation) {
        authBusy = false;
        notifyListeners();
      }
    }
  }

  Future<void> requestCode(String email, {bool change = false}) async {
    if (authBusy ||
        status == Status.clearing ||
        status == Status.cleanupRequired ||
        (change && !onlineSession)) {
      return;
    }
    _attempt = null;
    connection = 'idle';
    final generation = ++_generation;
    _pending = null;
    authBusy = true;
    changingEmail = change;
    phase = Phase.signingIn;
    status = Status.ready;
    notifyListeners();
    try {
      await api.request(
        change ? '/v1/auth/email/request' : '/v1/auth/otp/request',
        body: {'email': email.trim()},
        token: change ? _session!['access_token'] : null,
      );
      if (generation != _generation) return;
      codeSent = true;
    } catch (_) {
      if (generation != _generation) return;
      status = Status.failed;
    } finally {
      if (generation == _generation) {
        authBusy = false;
        notifyListeners();
      }
    }
  }

  void cancel({bool failed = false}) {
    if (phase != Phase.signingIn) return;
    _generation++;
    authBusy = false;
    codeSent = false;
    changingEmail = false;
    phase = _session == null ? Phase.signedOut : Phase.active;
    if (_session != null && !authorized) phase = Phase.locked;
    status = failed ? Status.failed : Status.ready;
    notifyListeners();
  }

  Future<void> verifyCode(
    String email,
    String otp, {
    String? oldOtp,
    String? storeClaim,
    bool recover = false,
  }) async {
    if (phase != Phase.signingIn || !codeSent || authBusy) return;
    final generation = _generation;
    final change = changingEmail;
    authBusy = true;
    status = Status.ready;
    notifyListeners();
    try {
      final result = await api.request(
        change ? '/v1/auth/email/verify' : '/v1/auth/otp/verify',
        token: change ? _session!['access_token'] : null,
        body: {
          'email': email.trim(),
          'otp': otp,
          if (change) 'old_otp': oldOtp,
          if (!change && storeClaim != null && storeClaim.isNotEmpty)
            'store_claim': storeClaim,
          if (!change && recover) 'recover': true,
        },
      );
      if (generation != _generation) return;
      require(
        identifier(result['account_id']) &&
            result['token_type'] == 'Bearer' &&
            nonempty(result['access_token']) &&
            positive(result['expires_at']),
      );
      final previous = account;
      if (change) require(previous == result['account_id']);
      final oldKey = previous == null ? null : _cacheKey;
      result['enrollment'] = previous == result['account_id']
          ? _session!['enrollment']
          : randomId();
      await _save(result);
      if (generation != _generation) return;
      if (previous != result['account_id']) {
        _catalogue = null;
        _lastSeen = 0;
      }
      _session = result;
      codeSent = false;
      changingEmail = false;
      phase = Phase.active;
      if (!authorized) phase = Phase.locked;
      notifyListeners();
      if (previous != null && previous != account) {
        try {
          await db.delete('library', where: 'account = ?', whereArgs: [oldKey]);
        } on DatabaseException {
          if (generation != _generation) return;
          status = Status.storage;
          notifyListeners();
        }
      }
      if (generation == _generation) await refresh();
    } catch (_) {
      if (generation == _generation) status = Status.failed;
    } finally {
      if (generation == _generation) {
        authBusy = false;
        notifyListeners();
      }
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
          'account': _cacheKey,
          'snapshot': jsonEncode(response),
          'seen': seen,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        require(generation == _generation);
      });
      if (generation != _generation) return;
      // Only a committed, verified catalogue can confirm a loss of access.
      Set<String> scopeIds(Catalogue? catalogue) => {
        for (final book in catalogue?.books ?? const <Json>[])
          for (final scope in book['scopes'] as List) scope['id'] as String,
      };
      final removed = scopeIds(_catalogue)
          .difference(scopeIds(next))
          .isNotEmpty;
      if (next.connected && !connected) {
        _attempt = null;
        connection = 'already';
      }
      _catalogue = next;
      _lastSeen = seen;
      phase = clockBack ? Phase.locked : Phase.active;
      status = clockBack
          ? Status.clock
          : removed
          ? Status.accessRemoved
          : Status.current;
    } on DatabaseException {
      // The verified response may have removed rights. Never fall back to
      // the old authorization when the replacement could not be committed.
      if (generation != _generation) return;
      await logout(denied: true);
      if (status == Status.denied) status = Status.storage;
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
    if (status == Status.clearing) return;
    final token = _session?['access_token'];
    _attempt = null;
    connection = 'idle';
    final generation = ++_generation;
    authBusy = false;
    codeSent = false;
    changingEmail = false;
    _pending = null;
    _session = null;
    _catalogue = null;
    _lastSeen = 0;
    phase = Phase.locked;
    status = Status.clearing;
    notifyListeners();
    if (!denied && token != null) unawaited(_revoke(token));

    // Commit the barrier separately so interrupted cleanup is retried before
    // reading any session. Still clear the vault if SQLite is unavailable.
    try {
      await db.insert('pending_logout', {
        'id': 1,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    } catch (_) {
      // Either store can independently block restoration.
    }
    Future<void> clearSession() async {
      try {
        await _save(null);
      } catch (_) {
        // A failed delete need not leave a usable bearer in the vault.
        await _save({'pending_logout': true});
        rethrow;
      }
    }

    try {
      await Future.wait([
        clearSession(),
        db.delete('library'),
        if (clearDownloads != null) clearDownloads!(),
      ]);
      await db.delete('pending_logout');
      if (generation != _generation) return;
      phase = denied ? Phase.locked : Phase.signedOut;
      status = denied ? Status.denied : Status.ready;
    } catch (_) {
      if (generation != _generation) return;
      status = Status.cleanupRequired;
    }
    notifyListeners();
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
    _generation++;
    super.dispose();
  }
}

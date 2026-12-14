import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';

import 'account.dart';
import 'catalogue.dart';
import 'reader_api.dart';

enum Stage {
  queued,
  downloading,
  paused,
  failed,
  verifying,
  ready,
  locked,
  removed,
}

class PublicationFile {
  PublicationFile(this.owner, Json scope)
    : navigation = scope['file']['navigation'],
      format = scope['format'],
      id = scope['file']['id'],
      version = scope['file']['version'],
      size = scope['file']['size_bytes'],
      mime = scope['file']['mime_type'],
      digest = scope['file']['sha256'];
  final Object? navigation;
  final String owner, format, id, mime, digest;
  final int version, size;
  late final String key =
      '${sha256.convert(utf8.encode(jsonEncode([owner, id, version, size, mime, digest, format])))}.$format';

  Uri validate(Json grant) {
    require(
      grant['file_id'] == id &&
          grant['version'] == version &&
          grant['mime_type'] == mime &&
          grant['size_bytes'] == size &&
          grant['sha256'] == digest,
    );
    final url = Uri.parse(grant['url']);
    require(
      url.isScheme('https') &&
          url.host.isNotEmpty &&
          url.userInfo.isEmpty &&
          !url.hasFragment,
    );
    return url;
  }
}

class Transfer {
  Stage stage;
  int bytes;
  Transfer(this.stage, [this.bytes = 0]);
  final cancel = Completer<void>();
  http.Client? client;
  void stop() {
    if (!cancel.isCompleted) cancel.complete();
    client?.close();
  }
}

class Downloads extends ChangeNotifier {
  Downloads(this.account, this.root, {this.clientFactory = http.Client.new});
  final Account account;
  final Directory root;
  final http.Client Function() clientFactory;
  Database get db => account.db;
  final jobs = <String, Transfer>{};
  Future<void> _tail = Future.value();
  Future<void> get settled => _tail;
  bool storageError = false;
  static const timeout = Duration(seconds: 30);

  final activity = <String, int>{};
  Iterable<String> get ownedKeys => account.removalScopes
      .map((scope) => PublicationFile(account.enrollment!, scope).key)
      .where(jobs.containsKey);

  Future<void> opened(PublicationFile file) async {
    if (!owns(file)) return;
    final time = DateTime.now().microsecondsSinceEpoch;
    await db.insert('activity', {
      'edition': file.key,
      'opened': time,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (owns(file)) {
      activity[file.key] = time;
      notifyListeners();
    }
  }

  List<Json>? _snapshot;
  final _index = <String, PublicationFile>{};
  Iterable<PublicationFile> get files {
    final books = account.books;
    if (!identical(books, _snapshot)) {
      _snapshot = books;
      _index.clear();
      for (final file in _catalogueFiles(books)) {
        _index[file.key] = file;
      }
    }
    return _index.values;
  }

  Iterable<PublicationFile> _catalogueFiles(List<Json> books) sync* {
    for (final book in books) {
      for (final scope in book['scopes'] as List) {
        if (scope['file'] != null) {
          yield PublicationFile(account.enrollment!, scope);
        }
      }
    }
  }

  bool owns(PublicationFile file) =>
      files.isNotEmpty && _index.containsKey(file.key);
  File _file(String key, [bool partial = false]) {
    require(RegExp(r'^[a-f0-9]{64}\.(epub|pdf|mp3)$').hasMatch(key));
    return File('${root.path}/$key${partial ? ".part" : ""}');
  }

  Future<void> _delete(File file) async {
    if (await file.exists()) await file.delete();
  }

  Future<void> init() async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS downloads (id TEXT PRIMARY KEY, stage TEXT NOT NULL, bytes INTEGER NOT NULL)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS positions (edition TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS activity (edition TEXT PRIMARY KEY, opened INTEGER NOT NULL)',
    );
    // Earlier builds replaced the position row on each save. Keep that
    // ordering below timestamped opens without inventing historical dates.
    final previous = await db.rawQuery(
      'SELECT edition FROM positions ORDER BY rowid DESC',
    );
    for (final (rank, row) in previous.indexed) {
      activity[row['edition'] as String] = -rank;
    }
    for (final row in await db.query('activity')) {
      activity[row['edition'] as String] = row['opened'] as int;
    }
    for (final row in await db.query('downloads')) {
      final key = row['id'] as String;
      final stage = Stage.values.byName(row['stage'] as String);
      final complete = stage == Stage.ready || stage == Stage.locked;
      final job = jobs[key] = Transfer(
        complete ? Stage.locked : Stage.paused,
        row['bytes'] as int,
      );
      if (stage == Stage.removed || (complete && !await _file(key).exists())) {
        await _erase(key);
      } else if (!complete) {
        // A rename without a committed Ready record cannot publish a file.
        await _delete(_file(key));
        final part = _file(key, true);
        job.bytes = await part.exists() ? await part.length() : 0;
        await _store(key, job);
      }
    }
    account.clearDownloads = clear;
    account.addListener(reconcile);
  }

  Future<void> _store(String key, Transfer job, [Stage? stage]) async {
    await db.insert('downloads', {
      'id': key,
      'stage': (stage ?? job.stage).name,
      'bytes': job.bytes,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<bool> _record(String key, Transfer job) async {
    try {
      await _store(key, job);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _schedule(Future<void> Function() work) {
    _tail = _tail.then((_) => work()).catchError((Object _) {
      storageError = true;
      notifyListeners();
    });
  }

  void reconcile() {
    final valid = files.map((f) => f.key).toSet();
    for (final key in jobs.keys.toList()) {
      final job = jobs[key]!;
      if (account.authorized && !valid.contains(key)) {
        _remove(key);
      } else if (job.stage == Stage.ready || job.stage == Stage.locked) {
        final next = valid.contains(key) ? Stage.ready : Stage.locked;
        if (job.stage != next) {
          job.stage = next;
          _schedule(() => _store(key, job));
        }
      } else if (!valid.contains(key) || !account.onlineSession) {
        pause(key);
      }
    }
    notifyListeners();
  }

  Future<void> _erase(String key) async {
    await _delete(_file(key));
    await _delete(_file(key, true));
    await db.delete('downloads', where: 'id = ?', whereArgs: [key]);
    jobs.remove(key);
  }

  Future<void> clear() async {
    for (final key in jobs.keys.toList()) {
      _remove(key);
    }
    await _tail;
    if (jobs.isNotEmpty) throw const FileSystemException();
    await db.delete('positions');
    await db.delete('activity');
    activity.clear();
  }

  void remove(String key) {
    if (ownedKeys.contains(key)) _remove(key);
  }

  void _remove(String key) {
    final job = jobs[key];
    if (job == null) return;
    job.stop();
    job.stage = Stage.removed;
    notifyListeners();
    final marked = _record(key, job);
    _schedule(() async {
      if (jobs[key] != job) return;
      if (!await marked) await _store(key, job);
      await _erase(key);
      storageError = false;
      notifyListeners();
    });
  }

  void pause(String key) {
    final job = jobs[key];
    if (job == null ||
        ![
          Stage.queued,
          Stage.downloading,
          Stage.verifying,
        ].contains(job.stage)) {
      return;
    }
    job.stop();
    job.stage = Stage.paused;
    notifyListeners();
    final paused = _record(key, job);
    _schedule(() async {
      if (!await paused && jobs[key] == job) await _store(key, job);
    });
  }

  void start(PublicationFile file) {
    final key = file.key;
    final previous = jobs[key];
    if (!owns(file) ||
        !account.onlineSession ||
        (previous != null &&
            ![Stage.paused, Stage.failed].contains(previous.stage))) {
      return;
    }
    final job = jobs[key] = Transfer(Stage.queued, previous?.bytes ?? 0);
    final generation = account.generation;
    storageError = false;
    notifyListeners();
    // Record waiting jobs even while another file owns the network slot.
    final queued = _record(key, job);
    _schedule(() async {
      bool active() =>
          !job.cancel.isCompleted &&
          generation == account.generation &&
          account.onlineSession &&
          owns(file);
      void guard() => require(active());
      Future<void> change(Stage stage) async {
        guard();
        job.stage = stage;
        notifyListeners();
        await _store(key, job);
        guard();
      }

      final part = _file(key, true);
      final finalFile = _file(key);
      try {
        if (!await queued) throw const FileSystemException();
        guard();
        final grant = await account.authorizeFile(file.id);
        guard();
        final url = file.validate(grant);
        await change(Stage.downloading);
        await _receive(file, job, part, url, guard);
        await change(Stage.verifying);
        await _verify(part, file, guard);
        if (Platform.isIOS) {
          await const MethodChannel('kura/storage')
              .invokeMethod<void>('protect', part.path);
        }
        guard();
        await part.rename(finalFile.path);
        guard();
        await _store(key, job, Stage.ready);
        guard();
        job.stage = Stage.ready;
        notifyListeners();
      } catch (error) {
        if (job.cancel.isCompleted) return;
        final invalid =
            job.stage == Stage.verifying || job.stage == Stage.ready;
        job.stage = Stage.failed;
        storageError =
            error is FileSystemException ||
            error is DatabaseException ||
            error is PlatformException;
        notifyListeners();
        if (error is Denied && generation == account.generation) {
          unawaited(account.refresh());
        }
        if (invalid) {
          await _delete(part);
          await _delete(finalFile);
          job.bytes = 0;
        }
        await _store(key, job);
      } finally {
        job.client?.close();
      }
    });
  }

  Future<void> _receive(
    PublicationFile file,
    Transfer job,
    File part,
    Uri url,
    void Function() guard,
  ) async {
    var offset = await part.exists() ? await part.length() : 0;
    if (offset >= file.size) offset = 0;
    guard();
    final client = job.client = clientFactory();
    final request = http.AbortableRequest(
      'GET',
      url,
      abortTrigger: job.cancel.future,
    )..followRedirects = false;
    request.headers['Accept-Encoding'] = 'identity';
    if (offset > 0) request.headers['Range'] = 'bytes=$offset-';
    final response = await client.send(request).timeout(timeout);
    guard();
    if (offset > 0 && response.statusCode == 416) {
      client.close();
      await _delete(part);
      guard();
      final grant = await account.authorizeFile(file.id);
      guard();
      return _receive(file, job, part, file.validate(grant), guard);
    }
    final range = response.headers['content-range'];
    if (response.statusCode == 200) {
      require(range == null);
      offset = 0;
    } else {
      require(
        offset > 0 &&
            response.statusCode == 206 &&
            range == 'bytes $offset-${file.size - 1}/${file.size}',
      );
    }
    require(
      response.contentLength == null ||
          response.contentLength == file.size - offset,
    );
    if (Platform.isAndroid || Platform.isIOS) {
      final free = await const MethodChannel('kura/storage')
          .invokeMethod<int>('free');
      if (free == null || free < file.size - offset) {
        throw const FileSystemException();
      }
    }
    guard();
    job.bytes = offset;
    final output = await part.open(
      mode: offset == 0 ? FileMode.write : FileMode.append,
    );
    try {
      var saved = offset;
      await for (final chunk in response.stream.timeout(timeout)) {
        guard();
        require(job.bytes + chunk.length <= file.size);
        await output.writeFrom(chunk);
        guard();
        job.bytes += chunk.length;
        if (job.bytes - saved >= 262144) {
          await _store(file.key, job);
          saved = job.bytes;
        }
        notifyListeners();
      }
      await output.flush();
      require(job.bytes == file.size);
    } finally {
      await output.close();
    }
  }

  Future<void> _verify(
    File local,
    PublicationFile file,
    void Function() guard,
  ) async {
    require(await local.length() == file.size);
    final chunks = local.openRead().map((chunk) {
      guard();
      return chunk;
    });
    final digest = await sha256.bind(chunks).first;
    require(digest.toString() == file.digest);
  }

  // Capture both the enrollment generation and this particular download.
  // A remove followed by a fresh download cannot revive an old callback.
  bool Function() readerGuard(PublicationFile file) {
    final job = jobs[file.key];
    final generation = account.generation;
    return () =>
        job != null &&
        jobs[file.key] == job &&
        job.stage == Stage.ready &&
        generation == account.generation &&
        owns(file);
  }

  Future<File> open(PublicationFile file) async {
    final valid = readerGuard(file);
    require(valid());
    final local = _file(file.key);
    try {
      await _verify(local, file, () => require(valid()));
    } catch (_) {
      if (valid()) remove(file.key);
      rethrow;
    }
    require(valid());
    return local;
  }

  @override
  void dispose() {
    account.removeListener(reconcile);
    account.clearDownloads = null;
    for (final job in jobs.values) {
      job.stop();
    }
    super.dispose();
  }
}

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

enum Sample {
  book('boek.epub', 'Langs die see', 'EPUB'),
  bible('bundel.epub', 'Boeke en verse', 'EPUB'),
  guide('gids.pdf', 'Getykaart', 'PDF'),
  album('album.pdf', 'Kusalbum', 'PDF'),
  short('kort.mp3', 'Kort sein', 'MP3'),
  sound('klank.mp3', 'Seine op see', 'MP3');

  const Sample(this.file, this.title, this.format);
  final String file, title, format;
}

class Edition {
  const Edition(this.file, this.key);
  final File file;
  final String key;

  static Future<Edition> verify(
    Directory root,
    int profile,
    Sample sample,
  ) async {
    final file = File('${root.path}/lab/$profile/${sample.file}');
    final expected = (await File('${file.path}.sha256').readAsString()).trim();
    final hash = (await sha256.bind(file.openRead()).first).toString();
    if (hash != expected || await file.length() == 0) {
      throw const FormatException('Die lêer is beskadig.');
    }
    return Edition(file, '$profile/${sample.file}/$hash');
  }
}

class Positions {
  Positions(this.db);
  final Database db;

  static Future<Positions> open(Directory root) async => Positions(
    await openDatabase(
      '${root.path}/positions.db',
      version: 1,
      onCreate: (db, _) => db.execute(
        'CREATE TABLE positions (edition TEXT PRIMARY KEY, value TEXT NOT NULL)',
      ),
    ),
  );

  Future<String?> read(String key) async {
    final rows = await db.query(
      'positions',
      where: 'edition = ?',
      whereArgs: [key],
    );
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  Future<void> save(String key, String value) async {
    await db.insert('positions', {
      'edition': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}

/// Device-wide reader layout, shared across editions and independent of positions.
class ReadingLayout {
  ReadingLayout(this.db);
  final Database db;

  Future<bool> read() async {
    await db.execute(
      'CREATE TABLE IF NOT EXISTS preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    final rows = await db.query(
      'preferences',
      where: 'key = ?',
      whereArgs: ['reading_layout'],
    );
    return rows.isEmpty || rows.single['value'] != 'horizontal';
  }

  Future<void> save(bool vertical) async {
    await db.insert('preferences', {
      'key': 'reading_layout',
      'value': vertical ? 'vertical' : 'horizontal',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reader_lab/library.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kura-test-');
  });
  tearDown(() => root.delete(recursive: true));

  Future<File> seed(int profile, List<int> bytes) async {
    final file = File('${root.path}/lab/$profile/boek.epub');
    await file.create(recursive: true);
    await file.writeAsBytes(bytes);
    await File('${file.path}.sha256')
        .writeAsString(sha256.convert(bytes).toString());
    return file;
  }

  test(
    'identical content has separate profile positions and revisions reset them',
    () async {
      await seed(1, [1, 2]);
      final first = await Edition.verify(root, 1, Sample.book);
      await expectLater(
        Edition.verify(root, 2, Sample.book),
        throwsA(isA<FileSystemException>()),
      );
      await seed(2, [1, 2]);
      expect(
        (await Edition.verify(root, 2, Sample.book)).key,
        isNot(first.key),
      );
      await seed(1, [1, 2, 3]);
      expect(
        (await Edition.verify(root, 1, Sample.book)).key,
        isNot(first.key),
      );
    },
  );

  test('damaged, truncated and empty files cannot enter the reader', () async {
    final file = await seed(1, [1, 2, 3]);
    for (final bytes in [
      [1, 2, 4],
      [1, 2],
    ]) {
      await file.writeAsBytes(bytes);
      await expectLater(
        Edition.verify(root, 1, Sample.book),
        throwsFormatException,
      );
    }
    await seed(1, []);
    await expectLater(
      Edition.verify(root, 1, Sample.book),
      throwsFormatException,
    );
  });
}

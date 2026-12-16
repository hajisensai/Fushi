import 'dart:io';

import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_location_wipe.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'srsWipeFolderSrs deletes only fushi-srs and preserves sibling files',
    () async {
      final Directory root = await Directory.systemTemp.createTemp('srs_wipe_');
      addTearDown(() => root.delete(recursive: true));

      final Directory srsA = Directory(
        p.join(root.path, 'fushi-srs', 'col-a', 'v4'),
      );
      final Directory srsB = Directory(
        p.join(root.path, 'fushi-srs', 'col-b', 'v4'),
      );
      final Directory books = Directory(p.join(root.path, 'books'));
      await srsA.create(recursive: true);
      await srsB.create(recursive: true);
      await books.create(recursive: true);
      await File(p.join(srsA.path, 'meta.json')).writeAsString('{}');
      await File(p.join(srsB.path, 'meta.json')).writeAsString('{}');
      final File bookFile = File(p.join(books.path, 'novel.epub'));
      await bookFile.writeAsString('keep');

      final SrsFolderLocation loc = SrsFolderLocation(
        id: 'loc-1',
        path: root.path,
        sync: true,
        media: true,
        archive: false,
      );

      final int deletedColA = await srsWipeFolderSrs(loc, dir: 'col-a');
      expect(deletedColA, 1);
      expect(
        Directory(p.join(root.path, 'fushi-srs', 'col-a')).existsSync(),
        isFalse,
      );
      expect(
        Directory(p.join(root.path, 'fushi-srs', 'col-b')).existsSync(),
        isTrue,
      );
      expect(bookFile.existsSync(), isTrue);

      final int deletedRest = await srsWipeFolderSrs(loc);
      expect(deletedRest, 1);
      expect(
        Directory(p.join(root.path, 'fushi-srs', 'col-b')).existsSync(),
        isFalse,
      );
      expect(bookFile.existsSync(), isTrue);
    },
  );
}

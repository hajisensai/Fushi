import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/sync/locked_music_backup.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

void main() {
  test('拒绝越界路径、Windows 特殊文件名和数据流', () {
    for (final String name in <String>[
      '1/../escape',
      '1//abs',
      '1/C:/x',
      '/root',
      '1/file:stream',
      '1/con.txt',
      r'1/..\file',
      '1/dir./x',
      '1/NUL',
    ]) {
      expect(
        () => LockedMusicBackup.validatedParts(name),
        throwsFormatException,
      );
    }
  });

  test('大文件和字幕加密往返、拒绝覆盖、错密和篡改不留残件', () async {
    final Directory tmp = await Directory.systemTemp.createTemp('media-test-');
    addTearDown(() => tmp.delete(recursive: true));
    final Directory folder = await Directory(
      p.join(tmp.path, 'source'),
    ).create();
    final Directory destination = await Directory(
      p.join(tmp.path, 'restored'),
    ).create();
    // 用已存在的目录构造同一位置的另一种合法写法，不依赖符号链接权限。
    // macOS 上系统临时目录还可能自带 /var → /private/var 别名。
    final Directory restore = Directory(p.join(folder.path, '..', 'restored'));
    expect(
      await FileSystemEntity.identical(restore.path, destination.path),
      isTrue,
    );
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement(
      'INSERT INTO media_sources (id,label,media_kind,root_path,created_at) '
      "VALUES (1,'a','music',?,1),(2,'b','music',?,1)",
      <Object>[folder.path, restore.path],
    );
    await db.lockMusicSource(1);
    const String pass = 'example-phrase-23';
    const String text = 'private-text-fixture';
    final Uint8List audio = Uint8List(1048579)..last = 79;
    await File(p.join(folder.path, 'fixture.flac')).writeAsBytes(audio);
    await File(p.join(folder.path, 'sensitive-name.lrc')).writeAsString(text);
    final File archive = File(p.join(tmp.path, 'output.fmbak'));
    Future<int> create() => LockedMusicBackup.create(
      db: db,
      archivePath: archive.path,
      passphrase: pass,
    );
    Future<String> read(String key) => LockedMusicBackup.restore(
      archivePath: archive.path,
      parentDirectory: restore.path,
      passphrase: key,
    );
    expect(await create(), 2);
    final Uint8List original = await archive.readAsBytes();
    final String bytes = latin1.decode(original);
    for (final String secret in <String>[
      pass,
      text,
      folder.path,
      'sensitive-name.lrc',
    ]) {
      expect(bytes.contains(secret), isFalse);
    }
    await expectLater(create(), throwsA(isA<FileSystemException>()));
    expect(
      sha256.convert(await archive.readAsBytes()),
      sha256.convert(original),
    );
    await expectLater(read('incorrect-key-1234'), throwsA(anything));
    expect(restore.listSync(), isEmpty);
    final String root = await read(pass);
    expect(
      sha256.convert(
        await File(p.join(root, '1', 'fixture.flac')).readAsBytes(),
      ),
      sha256.convert(audio),
    );
    expect(
      await File(p.join(root, '1', 'sensitive-name.lrc')).readAsString(),
      text,
    );
    void expectOnlyRestoredDirectory() {
      final FileSystemEntity only = restore.listSync(followLinks: false).single;
      expect(only, isA<Directory>());
      expect(only.resolveSymbolicLinksSync(), root);
      expect(p.dirname(root), destination.resolveSymbolicLinksSync());
    }

    expectOnlyRestoredDirectory();
    original.last ^= 1;
    await archive.writeAsBytes(original);
    await expectLater(read(pass), throwsA(anything));
    expectOnlyRestoredDirectory();
    await archive.writeAsBytes(original.sublist(0, original.length - 50));
    await expectLater(read(pass), throwsA(anything));
    expectOnlyRestoredDirectory();
  });
}

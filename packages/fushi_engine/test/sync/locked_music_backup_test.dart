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
    final Directory restore = await Directory(
      p.join(tmp.path, 'restored'),
    ).create();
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
    original.last ^= 1;
    await archive.writeAsBytes(original);
    await expectLater(read(pass), throwsA(anything));
    expect(restore.listSync().single.path, root);
    await archive.writeAsBytes(original.sublist(0, original.length - 50));
    await expectLater(read(pass), throwsA(anything));
    expect(restore.listSync().single.path, root);
  });

  group('BUG-6255 归档路径编码与跨平台恢复映射', () {
    test('POSIX 合法但 Windows 禁用文件名可逆编码且通过 validatedParts', () {
      const List<String> cases = <String>[
        'Who Are You?.flac',
        'Live: 2019.mp3',
        'Vol. 1.',
        'AUX.mp3',
        'con.txt',
        '100% pure.mp3',
        'already%20escaped.flac',
        'trailing ',
      ];
      for (final String raw in cases) {
        final String encoded = LockedMusicBackup.encodeArchiveSegment(raw);
        expect(LockedMusicBackup.validatedParts('1/$encoded'), <String>[
          '1',
          encoded,
        ], reason: 'encoded "$raw" -> "$encoded" must satisfy validatedParts');
        expect(
          LockedMusicBackup.decodeArchiveSegment(encoded),
          raw,
          reason: 'round-trip must preserve "$raw" verbatim',
        );
      }
      // 编码后的穿越与非法转义一律拒绝。
      for (final String bad in <String>[
        '%2E%2E',
        '%2e',
        'a%2Fb',
        'a%00b',
        'bad%2',
        'bad%ZZ',
        '',
      ]) {
        expect(
          () => LockedMusicBackup.decodeArchiveSegment(bad),
          throwsFormatException,
          reason: bad,
        );
      }
    });

    test('POSIX 恢复保留原名；Windows 恢复确定性映射并消歧碰撞', () {
      final LockedMusicBackupRestorePathMapper posix =
          LockedMusicBackupRestorePathMapper(forWindows: false);
      expect(posix.mapParts(<String>['1', 'Who Are You?.flac']), <String>[
        '1',
        'Who Are You?.flac',
      ]);
      expect(posix.mapParts(<String>['1', 'Vol. 1.', 't.mp3']), <String>[
        '1',
        'Vol. 1.',
        't.mp3',
      ]);
      expect(posix.mapParts(<String>['1', 'AUX.mp3']), <String>[
        '1',
        'AUX.mp3',
      ]);
      expect(posix.mapParts(<String>['1', '100% pure.mp3']), <String>[
        '1',
        '100% pure.mp3',
      ]);

      final LockedMusicBackupRestorePathMapper win =
          LockedMusicBackupRestorePathMapper(forWindows: true);
      expect(win.mapParts(<String>['1', 'Who Are You?.flac']), <String>[
        '1',
        'Who Are You_.flac',
      ]);
      // 同一目录下映射到同名的另一个原文件自动带后缀消歧且保留扩展名。
      expect(win.mapParts(<String>['1', 'Who Are You*.flac']), <String>[
        '1',
        'Who Are You__2.flac',
      ]);
      expect(win.mapParts(<String>['1', 'Live: 2019.mp3']), <String>[
        '1',
        'Live_ 2019.mp3',
      ]);
      // 同一逻辑目录下的多个文件共用同一个映射后的目录名。
      expect(win.mapParts(<String>['1', 'Vol. 1.', 't.mp3']), <String>[
        '1',
        'Vol. 1_',
        't.mp3',
      ]);
      expect(win.mapParts(<String>['1', 'Vol. 1.', 'u.mp3']), <String>[
        '1',
        'Vol. 1_',
        'u.mp3',
      ]);
      expect(win.mapParts(<String>['1', 'AUX.mp3']), <String>['1', '_AUX.mp3']);
      expect(win.mapParts(<String>['1', '100% pure.mp3']), <String>[
        '1',
        '100% pure.mp3',
      ]);
      // 完全重复的原始条目拒绝。
      expect(
        () => win.mapParts(<String>['1', 'AUX.mp3']),
        throwsFormatException,
      );
    });

    test('collectBackupEntries：含字面百分号文件名正确编码，归档落在锁定根内被拒', () async {
      final Directory tmp = await Directory.systemTemp.createTemp(
        'media-pct-test-',
      );
      addTearDown(() => tmp.delete(recursive: true));
      final Directory folder = await Directory(
        p.join(tmp.path, 'source'),
      ).create();
      await File(
        p.join(folder.path, '100% pure.mp3'),
      ).writeAsString('percent-ok');
      final String archivePath = p.join(tmp.path, 'pct.fmbak');
      final ({
        List<({File file, String archiveName})> entries,
        List<String> skippedLinks,
      })
      collected = LockedMusicBackup.collectBackupEntries(<String>[
        folder.path,
      ], archivePath: archivePath);
      expect(collected.skippedLinks, isEmpty);
      expect(collected.entries, hasLength(1));
      expect(collected.entries.single.archiveName, '1/100%25 pure.mp3');
      expect(
        LockedMusicBackup.decodeArchiveSegment(
          collected.entries.single.archiveName.split('/')[1],
        ),
        '100% pure.mp3',
      );
      expect(
        () => LockedMusicBackup.collectBackupEntries(<String>[
          folder.path,
        ], archivePath: p.join(folder.path, 'inside.fmbak')),
        throwsFormatException,
      );
    });

    test('collectBackupEntries：锁定根是目录链接且目录内含符号链接时跳过链接不崩溃', () async {
      final Directory tmp = await Directory.systemTemp.createTemp(
        'media-link-test-',
      );
      addTearDown(() => tmp.delete(recursive: true));
      final Directory realRoot = await Directory(
        p.join(tmp.path, 'real_source'),
      ).create();
      final Directory outside = await Directory(
        p.join(tmp.path, 'outside'),
      ).create();
      await File(p.join(realRoot.path, 'song.mp3')).writeAsString('ok-audio');
      await File(
        p.join(outside.path, 'secret.txt'),
      ).writeAsString('do-not-pack');

      // 1) 目录内建一个指向外部目录的链接（Windows 上目录 Link 走 junction，无需特权）。
      bool childLinkCreated = false;
      try {
        Link(p.join(realRoot.path, 'linked_dir')).createSync(outside.path);
        childLinkCreated = true;
      } on FileSystemException {
        childLinkCreated = false;
      }
      // 2) 锁定根自身是一个指向 realRoot 的目录链接。
      String lockedRootPath = realRoot.path;
      try {
        final Link rootLink = Link(p.join(tmp.path, 'root_link'))
          ..createSync(realRoot.path);
        lockedRootPath = rootLink.path;
      } on FileSystemException {
        lockedRootPath = realRoot.path;
      }

      final ({
        List<({File file, String archiveName})> entries,
        List<String> skippedLinks,
      })
      collected = LockedMusicBackup.collectBackupEntries(<String>[
        lockedRootPath,
      ], archivePath: p.join(tmp.path, 'links.fmbak'));
      expect(
        collected.entries.map(
          (({File file, String archiveName}) e) => e.archiveName,
        ),
        <String>['1/song.mp3'],
      );
      if (childLinkCreated) {
        expect(collected.skippedLinks, <String>['linked_dir']);
      }
    });

    test('LockedMusicBackupFailure.unsupportedFile 携带相对路径', () {
      const LockedMusicBackupException error = LockedMusicBackupException(
        LockedMusicBackupFailure.unsupportedFile,
        path: 'disc1/control.fifo',
      );
      expect(error.failure, LockedMusicBackupFailure.unsupportedFile);
      expect(error.path, 'disc1/control.fifo');
      expect(error.toString(), contains('disc1/control.fifo'));
    });
  });
}

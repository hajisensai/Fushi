import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/sync/locked_music_backup.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsCore, SrsKernelOp;
import 'package:path/path.dart' as p;

const String _pass = 'example-phrase-23';

/// 改格式之前的写入端（FMBACK01）写出的真包：`1/100% 夜.flac`、`1/アルバム/01.lrc`。
final Uint8List _v1Archive = base64.decode(
  'Rk1CQUNLMDFmMzE3ZTk5YzQzOTZiYTU5NzdlN2RkNDRhOTM0NWJmMAAAAEBGU00yAAABAM'
  'eLFCAyulthaZaH/BMQqMYTDR4ct0QQ2Zt4+z1PDMWdfuXcSQaD8j4gU2uEImC9rHxIYyMX'
  'lIWEAAAAM0ZTTTIAAAEA8N5FFg4h7SBaGENW0qQxV4RfCtY+uUVkFF0DrbD0L5OzTpF9ac'
  'cJConldAAAAEZGU00yAAABAD12XwGU156LXVgBUaKf062f8RrnxK5e7gy1LfaG7f4nwg8E'
  'mzAXKTT+Bj9tV/mByiHuDykL31S+LDB2zSJrAAAANEZTTTIAAAEAAiGUfQx7bwpd4KUdGw'
  'DNGlSVxm8SSTh6/Z+9MYPS7ma23iW7tfu3bglZyPwAAAAtRlNNMgAAAQDQsmYjBaB+g2lV'
  'oQygGMwCHgofc6Y9yoAheIdDBTvWdV90gB5C',
);

Matcher _fails(LockedMusicBackupFailure failure) => throwsA(
  isA<LockedMusicBackupException>().having(
    (LockedMusicBackupException e) => e.failure,
    'failure',
    failure,
  ),
);

Future<Directory> _temp() async {
  final Directory dir = await Directory.systemTemp.createTemp('fmb-test-');
  addTearDown(() => dir.delete(recursive: true));
  return Directory(await dir.resolveSymbolicLinks());
}

Future<String> _restore(Directory temp, List<int> archive) async {
  final File file = File(p.join(temp.path, 'in.fmbak'));
  await file.writeAsBytes(archive);
  final Directory parent = Directory(p.join(temp.path, 'out'))..createSync();
  return LockedMusicBackup.restore(
    archivePath: file.path,
    parentDirectory: parent.path,
    passphrase: _pass,
  );
}

/// 按格式直接拼一个包：名字原样写进去，用来造写入端不会写的内容。
Future<Uint8List> _craft(
  Directory temp,
  Map<String, String> files, {
  int version = 2,
}) async {
  final Directory store = Directory(p.join(temp.path, 'key'))
    ..createSync(recursive: true);
  final SrsCore core = await SrsCore.openInBackground(store.path);
  try {
    final String salt = '0' * 32;
    final Object? key = core.sync2(SrsKernelOp.deriveKey, <String, Object?>{
      'passphrase': _pass,
      'salt': salt,
      'm': 65536,
      't': 3,
      'p': 1,
    }).map['key'];
    final BytesBuilder out = BytesBuilder()
      ..add(ascii.encode('FMBACK0$version$salt'));
    int index = 0;
    void frame(List<int> plain) {
      final Uint8List sealed = core
          .sync2(
            SrsKernelOp.seal,
            <String, Object?>{
              'key': key,
              'name': 'fushi-music-backup-v$version-${index++}',
            },
            <Uint8List>[Uint8List.fromList(plain)],
          )
          .files
          .single
          .$2;
      out
        ..add((ByteData(4)..setUint32(0, sealed.length)).buffer.asUint8List())
        ..add(sealed);
    }

    files.forEach((String name, String text) {
      final List<int> body = utf8.encode(text);
      frame(utf8.encode(jsonEncode(<Object>[name, body.length])));
      if (body.isNotEmpty) frame(body);
    });
    frame(utf8.encode('[]'));
    return out.takeBytes();
  } finally {
    await core.close();
  }
}

/// 解出来的全部文件：`/` 分隔的相对路径 → 正文。
Map<String, String> _tree(String root) => <String, String>{
  for (final File file in listTreeSync(root).whereType<File>())
    p.split(p.relative(file.path, from: root)).join('/'): file
        .readAsStringSync(),
};

LockedMusicBackupNames _names({
  bool strict = false,
  bool byteLimited = false,
  String Function(String name)? sameName,
}) {
  final Set<String> existing = <String>{};
  final String Function(String) fold = sameName ?? (String s) => s;
  return LockedMusicBackupNames(
    strict: strict,
    byteLimited: byteLimited,
    // add 回 false = 已经有了；真盘上文件随后就建，这里判完即登记。
    taken: (List<String> parts) => !existing.add(fold(parts.join('/'))),
  );
}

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
    Future<LockedMusicBackupReport> create() => LockedMusicBackup.create(
      db: db,
      archivePath: archive.path,
      passphrase: pass,
    );
    Future<String> read(String key) => LockedMusicBackup.restore(
      archivePath: archive.path,
      parentDirectory: restore.path,
      passphrase: key,
    );
    expect((await create()).files, 2);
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
    await expectLater(
      read('incorrect-key-1234'),
      _fails(LockedMusicBackupFailure.wrongPassphrase),
    );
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
    await expectLater(read(pass), _fails(LockedMusicBackupFailure.corrupt));
    expectOnlyRestoredDirectory();
    await archive.writeAsBytes(original.sublist(0, original.length - 50));
    await expectLater(read(pass), _fails(LockedMusicBackupFailure.truncated));
    expectOnlyRestoredDirectory();
  });

  group('包内名编码', () {
    const List<String> names = <String>[
      'a:b?*.flac',
      r'back\slash "q" <x>|y',
      '100% %2F.flac',
      'trailing. .',
      '...',
      'CON.txt',
      'nul',
      'tab\tline\n',
      'アルバム',
      'e\u0301.flac',
      '\u00e9.flac',
      '😀',
    ];

    test('各平台都合法、可原样还原', () {
      for (final String name in names) {
        final String encoded = LockedMusicBackup.encodeSegment(name);
        LockedMusicBackup.validatedParts('1/$encoded');
        expect(LockedMusicBackup.decodeSegment(encoded), name);
      }
      expect(LockedMusicBackup.encodeSegment('CON.txt'), '%43ON.txt');
      expect(LockedMusicBackup.encodeSegment('普通.flac'), '普通.flac');
    });

    test('写不出来的写法一律不认：分隔符、上级目录、多余与残缺的转义', () {
      for (final String encoded in <String>[
        '',
        '.',
        '..',
        '%2E%2E',
        '%2E.',
        '..%2Fx',
        '%2Fetc',
        'a%00b',
        '%41',
        '%5c',
        '100%',
        '%4',
      ]) {
        expect(
          () => LockedMusicBackup.decodeSegment(encoded),
          throwsFormatException,
          reason: encoded,
        );
      }
      for (final String raw in <String>['', '.', '..', 'a/b', 'a\x00']) {
        expect(
          () => LockedMusicBackup.encodeSegment(raw),
          throwsFormatException,
        );
      }
    });
  });

  group('落到目标目录的名字', () {
    test('收得下原名就用原名', () {
      expect(_names().place(<String>['1', 'a:b?.flac']), <String>[
        '1',
        'a:b?.flac',
      ]);
    });

    test('只收 Windows 名字的盘：改名，撞到一起加序号，目录名前后一致', () {
      final LockedMusicBackupNames names = _names(strict: true);
      expect(names.place(<String>['1', 'a?.flac']), <String>['1', 'a_.flac']);
      expect(names.place(<String>['1', 'a*.flac']), <String>['1', 'a__2.flac']);
      expect(names.place(<String>['1', 'x.', 'con.txt']), <String>[
        '1',
        'x_',
        '_con.txt',
      ]);
      expect(names.place(<String>['1', 'x.', r'..\up']), <String>[
        '1',
        'x_',
        '.._up',
      ]);
      expect(names.place(<String>['1', 'x_', 'y']), <String>['1', 'x__2', 'y']);
      expect(names.place(<String>['1', '...']), <String>['1', '_']);
    });

    test('大小写不分的盘：文件和目录各自加序号，不合并、不覆盖', () {
      final LockedMusicBackupNames names = _names(
        sameName: (String s) => s.toLowerCase(),
      );
      expect(names.place(<String>['1', 'Song.mp3']).last, 'Song.mp3');
      expect(names.place(<String>['1', 'song.mp3']).last, 'song_2.mp3');
      expect(names.place(<String>['1', 'Disc', 'a']), <String>[
        '1',
        'Disc',
        'a',
      ]);
      expect(names.place(<String>['1', 'disc', 'a']), <String>[
        '1',
        'disc_2',
        'a',
      ]);
      expect(names.place(<String>['1', 'disc', 'b'])[1], 'disc_2');
    });

    test('NFC / NFD 当同一个名字的盘：加序号', () {
      final LockedMusicBackupNames names = _names(
        sameName: (String s) => s.replaceAll('e\u0301', '\u00e9'),
      );
      expect(names.place(<String>['1', '\u00e9.mp3']).last, '\u00e9.mp3');
      expect(names.place(<String>['1', 'e\u0301.mp3']).last, 'e\u0301_2.mp3');
    });

    test('单段过长：截短主名、保留扩展名，不劈开字符，截后同名加序号', () {
      final String long = '😀' * 100;
      final LockedMusicBackupNames bytes = _names(byteLimited: true);
      final String first = bytes.place(<String>['1', '${long}a.flac']).last;
      final String second = bytes.place(<String>['1', '${long}b.flac']).last;
      expect(first, '${'😀' * 62}.flac');
      expect(second, '${'😀' * 62}_2.flac');
      expect(utf8.encode(first).length, lessThanOrEqualTo(255));
      final String units = _names().place(<String>['1', 'あ' * 300]).last;
      expect(units, 'あ' * 255);
    });

    test('同一个文件出现两次是坏包', () {
      final LockedMusicBackupNames names = _names()
        ..place(<String>['1', 'a.mp3']);
      expect(() => names.place(<String>['1', 'a.mp3']), throwsFormatException);
    });
  });

  test('旧版（FMBACK01）备份照常恢复', () async {
    final String root = await _restore(await _temp(), _v1Archive);
    expect(_tree(root), <String, String>{
      '1/100% 夜.flac': 'v1 audio',
      '1/アルバム/01.lrc': 'v1 lyrics',
    });
  });

  test('别的平台写的名字都解得出来：非法字符、保留名、大小写与规范化重名', () async {
    final Directory temp = await _temp();
    final Map<String, String> files = <String, String>{
      for (final (int i, String name) in <String>[
        'a?.flac',
        'a*.flac',
        'aux.txt',
        'dot.',
        'Song.mp3',
        'song.mp3',
        '\u00e9.lrc',
        'e\u0301.lrc',
        '音' * 200,
      ].indexed)
        '1/${LockedMusicBackup.encodeSegment(name)}': 'body $i',
    };
    final Map<String, String> tree = _tree(
      await _restore(temp, await _craft(temp, files)),
    );
    expect(tree.values.toSet(), files.values.toSet());
    expect(tree, hasLength(files.length));
  });

  test('包里的路径穿越解不出去', () async {
    final Directory temp = await _temp();
    for (final (String name, int version) in <(String, int)>[
      ('1/../../escape', 1),
      ('1/../../escape', 2),
      ('1/%2E%2E/%2E%2E/escape', 2),
      ('1/%2E%2E%2F%2E%2E%2Fescape', 2),
      ('1/..%5C..%5Cescape', 2),
      ('1/C%3A%2Fescape', 2),
      ('/escape', 2),
    ]) {
      final Uint8List archive = await _craft(temp, <String, String>{
        '1/ok.txt': 'ok',
        name: 'evil',
      }, version: version);
      // `..\..\escape` 在 POSIX 上只是一个怪名字，在 Windows 上改名，都留在目录里。
      if (name.contains('%5C')) {
        final Map<String, String> tree = _tree(await _restore(temp, archive));
        expect(tree.values, containsAll(<String>['ok', 'evil']));
      } else {
        await expectLater(
          _restore(temp, archive),
          _fails(LockedMusicBackupFailure.corrupt),
          reason: name,
        );
      }
      expect(
        temp
            .listSync(recursive: true)
            .where((FileSystemEntity e) => p.basename(e.path) == 'escape'),
        isEmpty,
        reason: name,
      );
      Directory(p.join(temp.path, 'out')).deleteSync(recursive: true);
    }
  });

  test('不认识的文件、更新的格式、截断、损坏各报各的，不留残件', () async {
    final Directory temp = await _temp();
    final Uint8List good = await _craft(temp, <String, String>{
      '1/a.txt': 'first',
      '1/b.txt': 'second',
    });
    Uint8List flipped(int at) => Uint8List.fromList(good)..[at] ^= 1;
    final List<(List<int>, LockedMusicBackupFailure)>
    cases = <(List<int>, LockedMusicBackupFailure)>[
      (<int>[], LockedMusicBackupFailure.unrecognized),
      (utf8.encode('PK not a backup'), LockedMusicBackupFailure.unrecognized),
      (ascii.encode('FMBA'), LockedMusicBackupFailure.truncated),
      (
        <int>[...ascii.encode('FMBACK03'), ...good.skip(8)],
        LockedMusicBackupFailure.newerFormat,
      ),
      (good.sublist(0, 20), LockedMusicBackupFailure.truncated),
      (good.sublist(0, 42), LockedMusicBackupFailure.truncated),
      (good.sublist(0, good.length - 1), LockedMusicBackupFailure.truncated),
      (flipped(good.length - 1), LockedMusicBackupFailure.corrupt),
      (<int>[...good, 0], LockedMusicBackupFailure.corrupt),
      // 版本号绑在认证数据里：把 v2 改标成 v1 解不开。
      (flipped(7)..[7] = 0x31, LockedMusicBackupFailure.wrongPassphrase),
    ];
    for (final (int i, (List<int> bytes, LockedMusicBackupFailure failure))
        in cases.indexed) {
      await expectLater(
        _restore(temp, bytes),
        _fails(failure),
        reason: 'case $i',
      );
      expect(
        Directory(p.join(temp.path, 'out')).listSync(),
        isEmpty,
        reason: 'case $i',
      );
    }
  });

  test('写 → 读：非法字符、规范化、深路径原样往返，链接不进包并计数', () async {
    final Directory temp = await _temp();
    final Directory source = Directory(p.join(temp.path, 'source'))
      ..createSync();
    final Directory outside = Directory(p.join(temp.path, 'outside'))
      ..createSync();
    File(p.join(outside.path, 'secret.txt')).writeAsStringSync('outside');
    final String deep = p.joinAll(<String>[
      for (int i = 0; i < 6; i++) '$i${'深' * 60}',
      'song.flac',
    ]);
    final Map<String, String> files = <String, String>{
      '100% %2F.flac': 'percent',
      '\u00e9.lrc': 'nfc',
      deep: 'deep',
      if (!Platform.isWindows) ...<String, String>{
        'a:b?*"<>|.flac': 'illegal',
        r'back\slash.': 'backslash',
        'con': 'reserved',
      },
    };
    files.forEach((String name, String text) {
      File(p.join(source.path, name))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    });
    final String link = p.join(source.path, 'link');
    if (Platform.isWindows) {
      // 目录联接不要管理员权限，软链接要。
      final ProcessResult made = await Process.run('cmd', <String>[
        '/c',
        'mklink',
        '/J',
        link,
        outside.path,
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
    } else {
      Link(link).createSync(outside.path);
    }
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement(
      'INSERT INTO media_sources (id,label,media_kind,root_path,created_at) '
      "VALUES (1,'a','music',?,1)",
      <Object>[source.path],
    );
    await db.lockMusicSource(1);
    final File archive = File(p.join(temp.path, 'o.fmbak'));
    final LockedMusicBackupReport report = await LockedMusicBackup.create(
      db: db,
      archivePath: archive.path,
      passphrase: _pass,
    );
    expect(report.files, files.length);
    expect(report.skipped, 1);
    final Uint8List bytes = archive.readAsBytesSync();
    expect(ascii.decode(bytes.sublist(0, 8)), 'FMBACK02');
    expect(_tree(await _restore(temp, bytes)), <String, String>{
      for (final MapEntry<String, String> e in files.entries)
        '1/${p.split(e.key).join('/')}': e.value,
    });
    // 解包前先摘掉联接，免得收尾的递归删除跟进去。
    if (Platform.isWindows) {
      Directory(link).deleteSync();
    } else {
      Link(link).deleteSync();
    }
  });

  test('总长超出包内上限：写备份时报路径太长，不留半个文件', () async {
    final Directory temp = await _temp();
    final String name = <String>[
      '1',
      for (int i = 0; i < 128; i++) 'd',
    ].join('/');
    expect(() => LockedMusicBackup.validatedParts(name), throwsFormatException);
    final Directory source = Directory(p.join(temp.path, 's'))..createSync();
    File(
        p.joinAll(<String>[
          source.path,
          for (int i = 0; i < 127; i++) 'd',
          'f',
        ]),
      )
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('x');
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement(
      'INSERT INTO media_sources (id,label,media_kind,root_path,created_at) '
      "VALUES (1,'a','music',?,1)",
      <Object>[source.path],
    );
    await db.lockMusicSource(1);
    final File archive = File(p.join(temp.path, 'o.fmbak'));
    await expectLater(
      LockedMusicBackup.create(
        db: db,
        archivePath: archive.path,
        passphrase: _pass,
      ),
      _fails(LockedMusicBackupFailure.pathTooLong),
    );
    expect(archive.existsSync(), isFalse);
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 有声书增量包：收端已有的文件不进包，装完却必须与整包装出来的一模一样；装不成时原来那
/// 一套一个字节都不动。
const String _book = 'GrowingBook';
const String _uid = 'srtbook_epub_GrowingBook';
const String _soloUid = 'solo-subtitle-book';

AudiobookPackageFile _fileOf(String text) {
  final List<int> bytes = utf8.encode(text);
  return AudiobookPackageFile(
    sha256: crypto.sha256.convert(bytes).toString(),
    size: bytes.length,
  );
}

/// 一侧：自己的库、自己的音频目录。
class _Side {
  _Side(this.dir)
    : db = FushiDatabase.forTesting(NativeDatabase.memory()),
      root = Directory(p.join(dir.path, 'audiobooks')) {
    service = SyncAssetPackageService(db: db);
  }

  final Directory dir;
  final FushiDatabase db;
  final Directory root;
  late final SyncAssetPackageService service;

  String identity(bool solo) => solo ? _soloUid : _book;

  /// 像制作台那样登记一本书：音频在用户目录里（不在版本目录），[tracks] = 文件名 → 内容。
  Future<void> author(
    Map<String, String> tracks, {
    required String subtitle,
    bool solo = false,
  }) async {
    final Directory src = Directory(p.join(dir.path, 'mine'))
      ..createSync(recursive: true);
    for (final MapEntry<String, String> e in tracks.entries) {
      final File f = File(p.join(src.path, e.key));
      if (!f.existsSync() || f.readAsStringSync() != e.value) {
        f.writeAsStringSync(e.value);
      }
    }
    final File srt = File(p.join(src.path, 'book.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\n$subtitle\n');
    final List<StoredPathElement> stored = rootRegistry.toStoredAll(<String>[
      for (final String name in tracks.keys) p.join(src.path, name),
    ]);
    if (!solo) {
      await db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: _book,
          audioRoot: Value(rootRegistry.toStored(src.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(stored),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(srt.path),
        ),
      );
    }
    final SrtBookRow? existing = await db.getSrtBookByUid(
      solo ? _soloUid : _uid,
    );
    await db.upsertSrtBook(
      SrtBooksCompanion.insert(
        id: existing == null ? const Value<int>.absent() : Value(existing.id),
        uid: solo ? _soloUid : _uid,
        title: 'Book',
        audioRoot: Value(rootRegistry.toStored(src.path)),
        audioPathsJson: Value<List<StoredPathElement>?>(stored),
        srtPath: rootRegistry.toStored(srt.path),
        importedAt: 1,
        bookKey: solo
            ? const Value<String>.absent()
            : const Value<String>(_book),
      ),
    );
  }

  Future<File> export(
    String name, {
    Set<AudiobookPackageFile> omit = const <AudiobookPackageFile>{},
    bool solo = false,
  }) => service.exportAudioDatabasePackage(
    bookKey: solo ? null : _book,
    srtBookUid: solo ? _soloUid : _uid,
    outputFile: File(p.join(dir.path, '$name.fushiaudio')),
    omit: omit,
  );

  Future<void> install(File package) => service.importAudioDatabasePackage(
    packageFile: package,
    audioDatabaseRoot: root,
  );

  Future<List<String>> audioPaths({bool solo = false}) async =>
      rootRegistry.localPathsOrEmpty(
        solo
            ? (await db.getSrtBookByUid(_soloUid))!.audioPathsJson!
            : (await db.getAudiobookByBookKey(_book))!.audioPathsJson!,
      );

  /// 本机这本书此刻的内容：各音频文件与字幕正文。
  Future<List<String>> contents({bool solo = false}) async {
    final SrtBookRow srt = (await db.getSrtBookByUid(solo ? _soloUid : _uid))!;
    return <String>[
      for (final String path in await audioPaths(solo: solo))
        File(path).readAsStringSync(),
      File(
        rootRegistry.localPathOrEmpty(srt.srtPath),
      ).readAsStringSync().trim().split('\n').last,
    ];
  }

  Future<Set<AudiobookPackageFile>> files({bool solo = false}) async =>
      (await service.audiobookFileDigests(identity(solo))).values.toSet();
}

Map<String, Object?> _manifest(File package) =>
    jsonDecode(
          utf8.decode(
            ZipDecoder()
                    .decodeBytes(package.readAsBytesSync())
                    .findFile('manifest.json')!
                    .content
                as List<int>,
          ),
        )
        as Map<String, Object?>;

List<String> _entries(File package) => <String>[
  for (final ArchiveFile f in ZipDecoder().decodeBytes(
    package.readAsBytesSync(),
  ))
    if (f.name != 'manifest.json') p.posix.basename(f.name),
];

void main() {
  late Directory tmp;
  late _Side sender;
  late _Side receiver;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_partial_');
    // 收下的纯字幕书会生成正文（EPUB 存储）。
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    sender = _Side(Directory(p.join(tmp.path, 'sender'))..createSync());
    receiver = _Side(Directory(p.join(tmp.path, 'receiver'))..createSync());
  });

  tearDown(() async {
    await sender.db.close();
    await receiver.db.close();
    enginePaths = const UninstalledEnginePaths();
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  for (final bool solo in <bool>[false, true]) {
    final String kind = solo ? '纯字幕书' : 'EPUB 有声书';

    test('$kind 补一章：包里只有新的一章和字幕，装完与整包一样', () async {
      await sender.author(
        <String, String>{'ch1.mp3': 'one', 'ch2.mp3': 'two'},
        subtitle: 'v1',
        solo: solo,
      );
      await receiver.install(await sender.export('full', solo: solo));
      await sender.author(
        <String, String>{
          'ch1.mp3': 'one',
          'ch2.mp3': 'two',
          'ch3.mp3': 'three',
        },
        subtitle: 'v2',
        solo: solo,
      );

      final File partial = await sender.export(
        'partial',
        omit: await receiver.files(solo: solo),
        solo: solo,
      );
      expect(_entries(partial), hasLength(2));
      expect(_entries(partial), contains('ch3.mp3'));
      expect(_manifest(partial)[kAudiobookPackageReuseKey], hasLength(2));

      await receiver.install(partial);
      expect(await receiver.contents(solo: solo), <String>[
        'one',
        'two',
        'three',
        'v2',
      ]);
      // 旧的一版已回收：沿用的文件不能跟着没了。
      final Set<String> versions = <String>{
        for (final String path in await receiver.audioPaths(solo: solo))
          p.dirname(path),
      };
      expect(versions, hasLength(1), reason: '新的一版自成一套');
      expect(
        Directory(versions.single).parent.listSync().whereType<Directory>(),
        hasLength(1),
        reason: '旧的一版回收掉',
      );
    });
  }

  test('按内容认：改了名、换了次序的章不重传', () async {
    await sender.author(<String, String>{
      'ch1.mp3': 'one',
      'ch2.mp3': 'two',
    }, subtitle: 'v1');
    await receiver.install(await sender.export('full'));
    await sender.author(<String, String>{
      'renamed.mp3': 'two',
      'other.mp3': 'one',
    }, subtitle: 'v1');

    final File partial = await sender.export(
      'partial',
      omit: await receiver.files(),
    );
    expect(_entries(partial), isEmpty, reason: '什么都不用传');
    await receiver.install(partial);
    expect(await receiver.contents(), <String>['two', 'one', 'v1']);
  });

  test('收端登记的是用户自己目录里的原件：复制，之后原地编辑原件不影响装好的那份', () async {
    await receiver.author(<String, String>{'ch1.mp3': 'one'}, subtitle: 'v1');
    await sender.author(<String, String>{
      'ch1.mp3': 'one',
      'ch2.mp3': 'two',
    }, subtitle: 'v2');
    await receiver.install(
      await sender.export('partial', omit: await receiver.files()),
    );

    final File mine = File(p.join(receiver.dir.path, 'mine', 'ch1.mp3'));
    expect(mine.existsSync(), isTrue, reason: '用户自己的文件从不删');
    final RandomAccessFile raw = mine.openSync(mode: FileMode.append)
      ..setPositionSync(0)
      ..writeStringSync('XXX');
    raw.closeSync();
    expect(await receiver.contents(), <String>['one', 'two', 'v2']);
  });

  test('收端已经没有包里指明的文件：拒绝，原来那一套不动', () async {
    await sender.author(<String, String>{'ch1.mp3': 'one'}, subtitle: 'v1');
    await receiver.install(await sender.export('full'));
    await sender.author(<String, String>{
      'ch1.mp3': 'one',
      'ch2.mp3': 'two',
    }, subtitle: 'v2');
    final File partial = await sender.export(
      'partial',
      omit: <AudiobookPackageFile>{_fileOf('one'), _fileOf('two')},
    );
    await expectLater(
      receiver.install(partial),
      throwsA(isA<AudiobookReuseMissingException>()),
    );
    expect(await receiver.contents(), <String>['one', 'v1']);
    expect(
      Directory(
        p.join(receiver.root.path, _book),
      ).listSync().whereType<Directory>(),
      hasLength(1),
      reason: '没装成的一版不留残件',
    );
  });

  test('收端根本没有这本书：拒绝，不落半本', () async {
    await sender.author(<String, String>{'ch1.mp3': 'one'}, subtitle: 'v1');
    final File partial = await sender.export(
      'partial',
      omit: <AudiobookPackageFile>{_fileOf('one')},
    );
    await expectLater(
      receiver.install(partial),
      throwsA(isA<AudiobookReuseMissingException>()),
    );
    expect(await receiver.db.getAudiobookByBookKey(_book), isNull);
  });

  /// 改写包：[edit] 改 manifest，[add] 另塞进去的条目。
  File tamper(
    File file,
    void Function(Map<String, Object?> manifest) edit, {
    Map<String, String> add = const <String, String>{},
  }) {
    final Map<String, Object?> manifest = _manifest(file);
    edit(manifest);
    final Archive out = Archive();
    void put(String name, List<int> bytes) =>
        out.addFile(ArchiveFile(name, bytes.length, bytes));
    put('manifest.json', utf8.encode(jsonEncode(manifest)));
    for (final ArchiveFile f in ZipDecoder().decodeBytes(
      file.readAsBytesSync(),
    )) {
      if (f.name != 'manifest.json') out.addFile(f);
    }
    for (final MapEntry<String, String> e in add.entries) {
      put('resources/${e.key}', utf8.encode(e.value));
    }
    return file..writeAsBytesSync(ZipEncoder().encode(out)!);
  }

  test('坏包：沿用的名字越界、形状不对、包里又带一份同名的，都拒绝且旧文件字节不变', () async {
    await sender.author(<String, String>{'ch1.mp3': 'one'}, subtitle: 'v1');
    await receiver.install(await sender.export('full'));
    final Object? good = _fileOf('one').toJson();
    final Set<AudiobookPackageFile> omit = <AudiobookPackageFile>{
      _fileOf('one'),
    };
    for (final Object? reuse in <Object?>[
      <String, Object?>{'../../ch1.mp3': good},
      <String, Object?>{r'..\ch1.mp3': good},
      <String, Object?>{'sub/ch1.mp3': good},
      <String, Object?>{'ch1.mp3': 'one'},
      <String, Object?>{
        'ch1.mp3': <String, Object?>{'sha256': 'nope', 'size': 3},
      },
      <Object?>['ch1.mp3'],
    ]) {
      final File bad = tamper(
        await sender.export('bad', omit: omit),
        (Map<String, Object?> m) => m[kAudiobookPackageReuseKey] = reuse,
      );
      await expectLater(
        receiver.install(bad),
        throwsA(isA<FormatException>()),
        reason: '$reuse',
      );
    }
    final File twice = tamper(
      await sender.export('twice', omit: omit),
      (Map<String, Object?> _) {},
      add: <String, String>{'ch1.mp3': 'EVIL'},
    );
    await expectLater(receiver.install(twice), throwsA(isA<FormatException>()));
    expect(await receiver.contents(), <String>['one', 'v1']);
    expect(
      tmp
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => p.basename(f.path) == 'ch1.mp3'),
      hasLength(2),
      reason: '发送端一份、收端一份，没有写到别处的',
    );
  });

  group('文件哈希', () {
    /// 刚写的文件不进缓存；把修改时刻拨回去，等于过了一阵子。
    void settle(File f) => f.setLastModifiedSync(DateTime(2026));

    File recordOf(File audio) =>
        File(p.join(audio.parent.path, kAudiobookDigestsFileName));

    test('比对过一次就记在版本目录里；文件变了不信记录，记录坏了就重算', () async {
      await sender.author(<String, String>{'ch1.mp3': 'one'}, subtitle: 'v1');
      await receiver.install(await sender.export('full'));
      final File audio = File((await receiver.audioPaths()).single);
      final File record = recordOf(audio);
      expect(record.existsSync(), isFalse, reason: '装整包时不为它多读一遍');
      settle(audio);
      await receiver.files();
      final Map<String, Object?> saved =
          jsonDecode(record.readAsStringSync()) as Map<String, Object?>;
      expect(AudiobookPackageFile.fromJson(saved['ch1.mp3']), _fileOf('one'));

      // 换个目录名 = 重启后内存里什么都没有：照记录回答，不重读。
      final Directory moved = audio.parent.renameSync(
        p.join(audio.parent.parent.path, 'rev-restarted'),
      );
      final File again = File(p.join(moved.path, 'ch1.mp3'));
      final AudiobookPackageFile marker = AudiobookPackageFile(
        sha256: 'a' * 64,
        size: 3,
      );
      (saved['ch1.mp3']! as Map<String, Object?>)['sha256'] = marker.sha256;
      recordOf(again).writeAsStringSync(jsonEncode(saved));
      expect(await digestAudiobookFiles(<String>[again.path]), {
        again.path: marker,
      });

      again.writeAsStringSync('changed');
      expect(await digestAudiobookFiles(<String>[again.path]), {
        again.path: _fileOf('changed'),
      });
      recordOf(again).writeAsStringSync('{half');
      again.writeAsStringSync('again');
      expect(await digestAudiobookFiles(<String>[again.path]), {
        again.path: _fileOf('again'),
      });
    });

    test('装增量包：沿用的文件把哈希一起带到新的一版', () async {
      await sender.author(<String, String>{'ch1.mp3': 'one'}, subtitle: 'v1');
      await receiver.install(await sender.export('full'));
      await sender.author(<String, String>{
        'ch1.mp3': 'one',
        'ch2.mp3': 'two',
      }, subtitle: 'v2');
      await receiver.install(
        await sender.export('partial', omit: await receiver.files()),
      );
      final File record = recordOf(File((await receiver.audioPaths()).first));
      final Map<String, Object?> saved =
          jsonDecode(record.readAsStringSync()) as Map<String, Object?>;
      expect(saved.keys, <String>['ch1.mp3']);
      expect(AudiobookPackageFile.fromJson(saved['ch1.mp3']), _fileOf('one'));
    });

    test('用户自己目录里的文件：不往那里写记录', () async {
      final File mine = File(p.join(tmp.path, 'mine.mp3'))
        ..writeAsStringSync('x');
      settle(mine);
      await digestAudiobookFiles(<String>[mine.path]);
      expect(recordOf(mine).existsSync(), isFalse);
    });

    test('不存在的文件不在结果里', () async {
      final File here = File(p.join(tmp.path, 'here'))..writeAsStringSync('x');
      expect(
        await digestAudiobookFiles(<String>[
          here.path,
          p.join(tmp.path, 'gone'),
          tmp.path,
          '',
        ]),
        {here.path: _fileOf('x')},
      );
    });
  });

  test('对端报来的清单：形状不对、过长都拒绝', () {
    final Object? good = _fileOf('one').toJson();
    expect(parseAudiobookPackageFiles(<Object?>[good, good]), hasLength(1));
    for (final Object? bad in <Object?>[
      null,
      'x',
      <Object?>[null],
      <Object?>[
        <String, Object?>{'sha256': 'A' * 64, 'size': 1},
      ],
      <Object?>[
        <String, Object?>{'sha256': 'a' * 64, 'size': -1},
      ],
      List<Object?>.filled(kAudiobookPartialMaxFiles + 1, good),
    ]) {
      expect(() => parseAudiobookPackageFiles(bad), throwsFormatException);
    }
  });

  test('准备好的包：同样的请求同一个 id，只认自己那本书，最多留若干份', () {
    final AudiobookPartialPlans plans = AudiobookPartialPlans(maxPlans: 2);
    final AudiobookPackageFile a = _fileOf('a');
    final AudiobookPackageFile b = _fileOf('b');
    final String first = plans.register('X', <AudiobookPackageFile>{a, b}).id;
    expect(plans.register('X', <AudiobookPackageFile>{b, a}).id, first);
    final String other = plans.register('Y', <AudiobookPackageFile>{a, b}).id;
    expect(other, isNot(first));
    expect(plans.of('Y', first), isNull, reason: '别的书的 id');
    expect(plans.of('X', first)?.omit, <AudiobookPackageFile>{a, b});
    // 刚用过 first：挤掉的是 other。
    expect(plans.register('Z', <AudiobookPackageFile>{a}).evicted, <String>[
      other,
    ]);
    expect(plans.of('Y', other), isNull);
    expect(plans.of('X', first), isNotNull);
  });
}

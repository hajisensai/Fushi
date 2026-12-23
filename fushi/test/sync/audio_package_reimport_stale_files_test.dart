import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:path/path.dart' as p;

import '../helpers/engine_storage_sandbox.dart';
import '../helpers/managed_file_reclaim.dart';

/// BUG-6374：本机已有的有声书再收到**新一版**包（互联 host 收到更新推送、client 重新
/// 下载 / 拉更新）时，[SyncAssetPackageService.importAudioDatabasePackage] 是原位解压，
/// 上一版里新一版不再引用的文件（改名 / 删掉的章节音频、换了名字的字幕与它的 token
/// sidecar、换掉的封面）以前永远留在本书目录里。写库后要把它们交给回收；本书目录之外的
/// 文件（「引用原文件」导入的用户原件）一个都不能碰。
FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

const String _bookKey = 'neko-book';
const String _pairedUid = 'srtbook_epub_$_bookKey';
const String _soloUid = 'srt-solo';

const String _srtText = '1\n00:00:00,000 --> 00:00:01,000\nhello\n';

void main() {
  useEngineStorageSandbox();

  late Directory temp;
  late FushiDatabase targetDb;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fushi-reimport-stale-');
    targetDb = _memDb();
  });

  tearDown(() async {
    await targetDb.close();
    try {
      await temp.delete(recursive: true);
    } on FileSystemException {
      // Windows 上偶有句柄未放：临时根留给系统清理，不让收尾失败盖掉用例结果。
    }
  });

  /// 发送端的一版书：独立的库与源目录（同一个 uid 在同一个库里 upsert 两次会撞 UNIQUE）。
  /// [bookKey] 为 null 时是纯 SRT（standalone）书，身份 = [_soloUid]。
  Future<File> exportVersion({
    required String version,
    required String? bookKey,
    required List<String> tracks,
    required String srt,
    bool sidecar = false,
    String? cover,
  }) async {
    final FushiDatabase db = _memDb();
    try {
      final Directory src = Directory(p.join(temp.path, 'source-$version'))
        ..createSync(recursive: true);
      final List<String> trackPaths = <String>[
        for (final String name in tracks)
          (File(
            p.join(src.path, name),
          )..writeAsStringSync('audio:$version:$name')).path,
      ];
      final File srtFile = File(p.join(src.path, srt))
        ..writeAsStringSync(_srtText);
      if (sidecar) {
        File(
          p.setExtension(srtFile.path, '.tokens.jsonl'),
        ).writeAsStringSync('{"t":["hello"],"o":[0]}\n');
      }
      final String? coverPath = cover == null
          ? null
          : (File(
              p.join(src.path, cover),
            )..writeAsStringSync('img:$version')).path;
      final String uid = bookKey == null ? _soloUid : 'srtbook_epub_$bookKey';
      if (bookKey != null) {
        await db.upsertAudiobook(
          AudiobooksCompanion.insert(
            bookKey: bookKey,
            audioRoot: Value(rootRegistry.toStored(src.path)),
            audioPathsJson: Value<List<StoredPath>?>(
              rootRegistry.toStoredAll(trackPaths),
            ),
            alignmentFormat: 'srt',
            alignmentPath: rootRegistry.toStored(srtFile.path),
          ),
        );
      }
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: uid,
          title: 'Book $version',
          audioRoot: Value(rootRegistry.toStored(src.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(trackPaths),
          ),
          srtPath: rootRegistry.toStored(srtFile.path),
          coverPath: Value(rootRegistry.toStoredNullable(coverPath)),
          importedAt: 1,
          bookKey: Value(bookKey ?? ''),
        ),
      );
      return await SyncAssetPackageService(db: db).exportAudioDatabasePackage(
        bookKey: bookKey,
        srtBookUid: uid,
        outputFile: File(p.join(temp.path, '$version.fushiaudio')),
      );
    } finally {
      await db.close();
    }
  }

  Future<File> srtBackedV1() => exportVersion(
    version: 'v1',
    bookKey: _bookKey,
    tracks: <String>['ch01.mp3', 'ch02.mp3'],
    srt: 'book.srt',
    sidecar: true,
    cover: 'cover.jpg',
  );

  Future<File> srtBackedV2() => exportVersion(
    version: 'v2',
    bookKey: _bookKey,
    tracks: <String>['part01.mp3', 'part02.mp3', 'part03.mp3'],
    srt: 'book-v2.srt',
    cover: 'cover.png',
  );

  Future<void> importInto(File package, Directory root) =>
      SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
        packageFile: package,
        audioDatabaseRoot: root,
      );

  /// 本书目录里（任意一层）的文件名。每一版装在自己的 `rev-*` 子目录里。
  List<String> namesIn(String dir) => <String>[
    for (final FileSystemEntity e in Directory(dir).listSync(recursive: true))
      if (e is File) p.basename(e.path),
  ]..sort();

  /// 库里这一版装在哪个子目录。
  Future<String> installedDir(String uid) async => p.dirname(
    rootRegistry.localPathOrEmpty(
      (await targetDb.getSrtBookByUid(uid))!.srtPath,
    ),
  );

  test('srt-backed：新一版不再引用的旧文件从本书目录里清掉，行指向新文件', () async {
    final Directory root = Directory(p.join(temp.path, 'audiobooks'));
    final String dir = p.join(root.path, _bookKey);

    await importInto(await srtBackedV1(), root);
    expect(
      namesIn(dir),
      unorderedEquals(<String>{
        'ch01.mp3',
        'ch02.mp3',
        'book.srt',
        'book.tokens.jsonl',
        'cover.jpg',
      }),
    );

    await importInto(await srtBackedV2(), root);

    expect(
      namesIn(dir),
      unorderedEquals(<String>{
        'part01.mp3',
        'part02.mp3',
        'part03.mp3',
        'book-v2.srt',
        'cover.png',
      }),
      reason: '旧章节音频、旧字幕与它的 token sidecar、旧封面都不该留下',
    );
    final String now = await installedDir(_pairedUid);
    expect(p.isWithin(dir, now), isTrue);
    final List<String> newTracks = <String>[
      p.join(now, 'part01.mp3'),
      p.join(now, 'part02.mp3'),
      p.join(now, 'part03.mp3'),
    ];
    final AudiobookRow book = (await targetDb.getAudiobookByBookKey(_bookKey))!;
    expect(rootRegistry.localPathsOrEmpty(book.audioPathsJson!), newTracks);
    expect(
      rootRegistry.localPathOrEmpty(book.alignmentPath),
      p.join(now, 'book-v2.srt'),
    );
    final SrtBookRow srt = (await targetDb.getSrtBookByUid(_pairedUid))!;
    expect(rootRegistry.localPathsOrEmpty(srt.audioPathsJson!), newTracks);
    expect(
      rootRegistry.localPathOrEmpty(srt.srtPath),
      p.join(now, 'book-v2.srt'),
    );
    expect(
      rootRegistry.localPathOrEmpty(srt.coverPath),
      p.join(now, 'cover.png'),
    );
    for (final String path in newTracks) {
      expect(File(path).readAsStringSync(), startsWith('audio:v2:'));
    }
  });

  test('旧行指着的本书目录之外的文件（引用导入的原件）原样保留', () async {
    final Directory root = Directory(p.join(temp.path, 'audiobooks'));
    final String dir = p.join(root.path, _bookKey);
    // 本机这本书：音频 / 字幕 / 封面是「引用原文件」导入的用户原件（在本书目录外），
    // 另有一个落在本书目录里的旧音频。
    final Directory originals = Directory(p.join(temp.path, 'my-library'))
      ..createSync(recursive: true);
    final File userTrack = File(p.join(originals.path, 'user01.mp3'))
      ..writeAsStringSync('user audio');
    final File userSrt = File(p.join(originals.path, 'user.srt'))
      ..writeAsStringSync(_srtText);
    final File userSidecar = File(p.join(originals.path, 'user.tokens.jsonl'))
      ..writeAsStringSync('{"t":["hello"],"o":[0]}\n');
    final File userCover = File(p.join(originals.path, 'user.jpg'))
      ..writeAsStringSync('user img');
    Directory(dir).createSync(recursive: true);
    final File managedTrack = File(p.join(dir, 'old-copy.mp3'))
      ..writeAsStringSync('old managed copy');
    final List<String> tracks = <String>[userTrack.path, managedTrack.path];
    await targetDb.upsertAudiobook(
      AudiobooksCompanion.insert(
        bookKey: _bookKey,
        audioRoot: Value(rootRegistry.toStored(originals.path)),
        audioPathsJson: Value<List<StoredPath>?>(
          rootRegistry.toStoredAll(tracks),
        ),
        alignmentFormat: 'srt',
        alignmentPath: rootRegistry.toStored(userSrt.path),
      ),
    );
    await targetDb.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: _pairedUid,
        title: 'Local',
        audioRoot: Value(rootRegistry.toStored(originals.path)),
        audioPathsJson: Value<List<StoredPath>?>(
          rootRegistry.toStoredAll(tracks),
        ),
        srtPath: rootRegistry.toStored(userSrt.path),
        coverPath: Value(rootRegistry.toStored(userCover.path)),
        importedAt: 1,
        bookKey: const Value(_bookKey),
      ),
    );

    await importInto(await srtBackedV2(), root);

    for (final File original in <File>[
      userTrack,
      userSrt,
      userSidecar,
      userCover,
    ]) {
      expect(
        original.existsSync(),
        isTrue,
        reason: '${original.path} 在本书目录外，是用户原件',
      );
    }
    expect(managedTrack.existsSync(), isFalse, reason: '本书目录里的旧音频新一版已不引用');
    final String now = await installedDir(_pairedUid);
    final AudiobookRow book = (await targetDb.getAudiobookByBookKey(_bookKey))!;
    expect(rootRegistry.localPathsOrEmpty(book.audioPathsJson!), <String>[
      p.join(now, 'part01.mp3'),
      p.join(now, 'part02.mp3'),
      p.join(now, 'part03.mp3'),
    ]);
  });

  test('纯 SRT（standalone）书：新一版不再引用的旧文件同样清掉', () async {
    final Directory root = Directory(p.join(temp.path, 'audiobooks'));
    final String dir = p.join(root.path, _soloUid);

    await importInto(
      await exportVersion(
        version: 'solo-v1',
        bookKey: null,
        tracks: <String>['a.mp3', 'b.mp3'],
        srt: 'solo.srt',
        sidecar: true,
        cover: 'solo.jpg',
      ),
      root,
    );
    expect(
      namesIn(dir),
      unorderedEquals(<String>{
        'a.mp3',
        'b.mp3',
        'solo.srt',
        'solo.tokens.jsonl',
        'solo.jpg',
      }),
    );

    await importInto(
      await exportVersion(
        version: 'solo-v2',
        bookKey: null,
        tracks: <String>['c.mp3'],
        srt: 'solo-v2.srt',
      ),
      root,
    );

    expect(namesIn(dir), unorderedEquals(<String>{'c.mp3', 'solo-v2.srt'}));
    final String now = await installedDir(_soloUid);
    final SrtBookRow row = (await targetDb.getSrtBookByUid(_soloUid))!;
    expect(rootRegistry.localPathsOrEmpty(row.audioPathsJson!), <String>[
      p.join(now, 'c.mp3'),
    ]);
    expect(
      rootRegistry.localPathOrEmpty(row.srtPath),
      p.join(now, 'solo-v2.srt'),
    );
    expect(row.coverPath, isNull);
  });

  test('同一个包再导入一次：仍被引用的文件一个都不删', () async {
    final Directory root = Directory(p.join(temp.path, 'audiobooks'));
    final String dir = p.join(root.path, _bookKey);
    final File package = await srtBackedV1();

    await importInto(package, root);
    final List<String> first = namesIn(dir);
    await importInto(package, root);

    expect(namesIn(dir), first);
    expect(
      first,
      unorderedEquals(<String>{
        'ch01.mp3',
        'ch02.mp3',
        'book.srt',
        'book.tokens.jsonl',
        'cover.jpg',
      }),
    );
    final AudiobookRow book = (await targetDb.getAudiobookByBookKey(_bookKey))!;
    for (final String path in rootRegistry.localPathsOrEmpty(
      book.audioPathsJson!,
    )) {
      expect(File(path).existsSync(), isTrue, reason: path);
    }
  });

  test('受管区域里不自己删：交给回收器，回收一轮后旧文件才消失（BUG-5825 单一删除者）', () async {
    final Directory docs = Directory(p.join(temp.path, 'documents'))
      ..createSync(recursive: true);
    final ManagedFileKeeper reclaim = installManagedFileReclaim(
      targetDb,
      documents: docs.path,
    );
    final Directory root = Directory(p.join(docs.path, 'audiobooks'));
    final String dir = p.join(root.path, _bookKey);

    await importInto(await srtBackedV1(), root);
    await reclaim.runPass();
    await importInto(await srtBackedV2(), root);

    final Set<String> stale = <String>{
      'ch01.mp3',
      'ch02.mp3',
      'book.srt',
      'book.tokens.jsonl',
      'cover.jpg',
    };
    expect(
      namesIn(dir).toSet().containsAll(stale),
      isTrue,
      reason: '受管区域只由回收器删，导入自己不删',
    );

    await reclaim.runPass();

    expect(
      namesIn(dir),
      unorderedEquals(<String>{
        'part01.mp3',
        'part02.mp3',
        'part03.mp3',
        'book-v2.srt',
        'cover.png',
      }),
    );
    expect(
      Directory(dir).listSync().whereType<Directory>().map(
        (Directory d) => p.basename(d.path),
      ),
      <String>[p.basename(await installedDir(_pairedUid))],
      reason: '旧版本的目录也一起收掉，不留空目录',
    );
  });
}

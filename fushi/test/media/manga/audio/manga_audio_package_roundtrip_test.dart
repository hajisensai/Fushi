import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:fushi/src/media/manga/audio/manga_audio_management.dart';

import 'package:crypto/crypto.dart' show sha1;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_annotate_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart'
    show registerMangaAudio;
import 'package:fushi/src/media/manga/audio/manga_audio_package_export.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_import.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_io.dart';
import 'package:fushi/src/media/package/media_package_io.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_compute/fushi_compute.dart' show ffcSha256Bytes;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_runner.dart'
    show MangaAnnotateRunSummary;
import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart';
import 'package:fushi_engine/utils/archive/media_package.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart'
    show kNativeZipInMemoryDeflateBytes;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

class _Session implements AudiobookSession {
  @override
  Future<void> stopIfPlayingAny(Iterable<String> bookKeys) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingRunner implements TtsRenderRunner {
  @override
  Future<({bool verified, List<TtsRenderFlag> flags})> run(
    TtsRenderJob job, {
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  }) async => throw const TtsRenderFailure('synthesis_failed');
}

class _Host implements AudioProductionHost {
  _Host(this.database, this.databaseDirectory);

  @override
  final FushiDatabase database;

  @override
  final Directory databaseDirectory;

  @override
  final AudiobookSessionHost audiobookHost = _SessionHost(_Session());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?> _block(String text) => <String, Object?>{
  'box': <int>[0, 0, 10, 10],
  'vertical': true,
  'font_size': 12,
  'lines': <String>[text],
};

const String _bookKey = 'vol-1';
const String _title = '第1巻';
const String _seriesName = 'テストシリーズ';

/// 源设备上一卷做好有声漫画的漫画：3 页页图、演出稿 3 句、成品 3 句已登记，
/// 在合集「テストシリーズ」里，系列档案给太郎指了声音。
Future<void> _seedSource(_Host host, Directory root) async {
  final FushiDatabase db = host.database;
  final Directory volDir = Directory(p.join(root.path, 'vol'))
    ..createSync(recursive: true);
  for (int i = 0; i < 3; i++) {
    File(p.join(volDir.path, 'p$i.jpg')).writeAsBytesSync(<int>[i, 1, 2, 3]);
  }
  File(p.join(volDir.path, 'manga.json')).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'ocr': <String, Object?>{
        'engine': 'test',
        'engine_signature': 'sig-1',
        'schema_version': 1,
      },
      'pages': <Object?>[
        <String, Object?>{
          'url': 'p0.jpg',
          'width': 100,
          'height': 100,
          'blocks': <Object?>[_block('おはよう'), _block('元気？')],
        },
        <String, Object?>{
          'url': 'p1.jpg',
          'width': 100,
          'height': 100,
          'blocks': <Object?>[_block('翌朝。')],
        },
        <String, Object?>{
          'url': 'p2.jpg',
          'width': 100,
          'height': 100,
          'blocks': <Object?>[_block('やあ')],
        },
      ],
    }),
  );
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: _bookKey,
      title: _title,
      epubPath: 'manga.json',
      extractDir: rootRegistry.toStored(volDir.path),
      // 漫画卷的 chapterCount 是页数（MangaImporter 落库约定）。
      chapterCount: 3,
      chaptersJson: '[]',
      importedAt: 1000,
      format: const Value<String>('manga'),
    ),
  );
  await mangaAudioScriptStoreFor(host).save(
    _bookKey,
    MangaAudioScript(
      engineSignature: 'sig-1',
      roster: <String, TtsCastCharacter>{
        '太郎': const TtsCastCharacter(name: '太郎'),
      },
      lines: <MangaScriptLine>[
        MangaScriptLine(
          page: 0,
          blocks: const <int>[0],
          speaker: '太郎',
          kind: CastLineKind.spoken,
        ),
        MangaScriptLine(
          page: 0,
          blocks: const <int>[1],
          speaker: kTtsUnknown,
          kind: CastLineKind.spoken,
        ),
        MangaScriptLine(
          page: 1,
          blocks: const <int>[0],
          speaker: kTtsNarrator,
          kind: CastLineKind.narration,
        ),
      ],
      annotatedPages: <int>{0, 1},
    ),
  );
  final File manifestFile = mangaRenderManifestFile(host, _bookKey);
  await manifestFile.parent.create(recursive: true);
  final List<(String, int, List<int>, String, CastLineKind)> rows =
      <(String, int, List<int>, String, CastLineKind)>[
        ('p0b0', 0, <int>[0], '太郎', CastLineKind.spoken),
        ('p0b1', 0, <int>[1], kTtsUnknown, CastLineKind.spoken),
        ('p1b0', 1, <int>[0], kTtsNarrator, CastLineKind.narration),
      ];
  for (final (String id, _, _, _, _) in rows) {
    await File(
      p.join(manifestFile.parent.path, '$id.m4a'),
    ).writeAsString('audio-$id');
  }
  final MangaRenderManifest manifest = MangaRenderManifest(
    pageCount: 3,
    engineSignature: 'sig-1',
    lines: <MangaRenderedLine>[
      for (final (
            String id,
            int page,
            List<int> blocks,
            String who,
            CastLineKind kind,
          )
          in rows)
        MangaRenderedLine(
          lineId: id,
          page: page,
          blocks: blocks,
          speaker: who,
          kind: kind,
          beatMs: 0,
          file: '$id.m4a',
          durationMs: 1200,
          text: 'text $id',
          voice: 'v1',
          seed: 0,
          shape: 'test-shape',
        ),
    ],
  );
  await manifest.save(manifestFile);
  await registerMangaAudio(
    db,
    bookKey: _bookKey,
    manifestFile: manifestFile,
    manifest: manifest,
  );
  final String uid = (await db.resolveEpubBookUid(_bookKey))!;
  final int collection = await db.createMediaCollection(_seriesName);
  await db.addToCollection(collection, MediaKind.epub, uid);
  await seriesCastStoreFor(host).update(
    '$kSeriesKeyCollectionPrefix$collection',
    (SeriesCastProfile profile) {
      profile.voices.byCharacter['太郎'] = 'voice-taro';
    },
  );
}

/// 只有一页的另一卷漫画（同一系列里没跟着导出的那一卷）。返回 bookKey。
Future<String> _seedOtherVolume(_Host host, Directory root) async {
  final Directory dir = Directory(p.join(root.path, 'vol2'))
    ..createSync(recursive: true);
  File(p.join(dir.path, 'manga.json')).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'pages': <Object?>[
        <String, Object?>{
          'url': 'p0.jpg',
          'width': 100,
          'height': 100,
          'blocks': <Object?>[_block('二巻目')],
        },
      ],
    }),
  );
  const String bookKey = 'vol-2';
  await host.database.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: '第2巻',
      epubPath: 'manga.json',
      extractDir: rootRegistry.toStored(dir.path),
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: 1000,
      format: const Value<String>('manga'),
    ),
  );
  return bookKey;
}

Uint8List _png(int side) => img.encodePng(img.Image(width: side, height: side));

/// 源设备的系列档案里：太郎从导出的这一卷起一张、从没导出的第 2 卷起一张，花子一张图片
/// 已经丢了的。
Future<void> _seedAvatars(_Host host, Directory root) async {
  final String other = await _seedOtherVolume(host, root);
  final String seriesKey = (await resolveSeriesKey(host, _bookKey))!;
  await host.database.addToCollection(
    seriesCollectionId(seriesKey)!,
    MediaKind.epub,
    (await host.database.resolveEpubBookUid(other))!,
  );
  final Directory dir = ttsCastAvatarDirFor(host)..createSync(recursive: true);
  File(p.join(dir.path, '111.png')).writeAsBytesSync(_png(8));
  File(p.join(dir.path, '222.png')).writeAsBytesSync(_png(16));
  await seriesCastStoreFor(host).update(seriesKey, (SeriesCastProfile profile) {
    final CastAvatars avatars = profile.voices.avatars;
    addCastAvatar(
      avatars,
      '太郎',
      const CastAvatar(file: '111.png', book: _bookKey, section: 1),
    );
    addCastAvatar(
      avatars,
      '太郎',
      CastAvatar(file: '222.png', book: other, section: 0),
    );
    addCastAvatar(
      avatars,
      '花子',
      const CastAvatar(file: 'gone.png', book: _bookKey, section: 0),
    );
  });
}

List<String> _avatarFiles(_Host host) {
  final Directory dir = ttsCastAvatarDirFor(host);
  return <String>[
    if (dir.existsSync())
      for (final FileSystemEntity e in dir.listSync()) p.basename(e.path),
  ]..sort();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late FushiDatabase sourceDb;
  late FushiDatabase targetDb;
  late _Host source;
  late _Host target;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('manga_pkg_');
    sourceDb = FushiDatabase.forTesting(NativeDatabase.memory());
    targetDb = FushiDatabase.forTesting(NativeDatabase.memory());
    source = _Host(sourceDb, Directory(p.join(tmp.path, 'a', 'db')));
    target = _Host(targetDb, Directory(p.join(tmp.path, 'b', 'db')));
    EpubStorage.debugBaseDirectoryOverride = p.join(tmp.path, 'b', 'books');
    await _seedSource(source, Directory(p.join(tmp.path, 'a')));
  });

  tearDown(() async {
    EpubStorage.debugBaseDirectoryOverride = null;
    await sourceDb.close();
    await targetDb.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('解绑保留音频，只有单独清理未登记的卷才回收本机文件', () async {
    final File file = mangaRenderManifestFile(source, _bookKey);
    Future<void> run(MangaAudioAction action) => manageMangaAudio(
      source,
      _bookKey,
      action,
      checkBusy: (String _) => null,
    );
    await expectLater(
      run(MangaAudioAction.cleanUnlinkedFiles),
      throwsA(isA<MangaAudioStillRegisteredException>()),
    );
    for (final MangaAudioAction action in MangaAudioAction.values) {
      for (final MangaVolumeBusy busy in MangaVolumeBusy.values) {
        await expectLater(
          manageMangaAudio(
            source,
            _bookKey,
            action,
            checkBusy: (String _) => busy,
          ),
          throwsA(isA<MangaVolumeBusyException>()),
        );
      }
    }
    expect(await sourceDb.getAudiobookByBookKey(_bookKey), isNotNull);
    await run(MangaAudioAction.unlink);
    expect(await sourceDb.getAudiobookByBookKey(_bookKey), isNull);
    expect(await file.exists(), isTrue);
    await run(MangaAudioAction.cleanUnlinkedFiles);
    expect(await file.exists(), isFalse);
    expect(
      await mangaAudioScriptStoreFor(source).fileFor(_bookKey).exists(),
      isTrue,
    );
  });

  Future<String> exportPackage({bool scriptOnly = false}) async {
    final MangaPackageExportPlan plan = await planMangaAudioPackageExport(
      source,
      <MangaPackageExportItem>[
        MangaPackageExportItem(_bookKey, scriptOnly: scriptOnly),
      ],
    );
    final String out = p.join(tmp.path, 'out$kMangaAudioPackageExtension');
    await runMangaAudioPackageExport(plan, outputPath: out, appLabel: 'test');
    return out;
  }

  test('导出后在另一台空库导入：新建同一卷、成品登记、系列选角带过去；撤销删干净', () async {
    final String path = await exportPackage();
    final MangaAudioPackageManifest manifest =
        await readMangaAudioPackageManifest(path);
    final MangaAudioPackageVolume packed = manifest.volumes.single;
    expect(packed.title, _title);
    expect(packed.pageCount, 3);
    expect(packed.audio!.lines, 3);
    expect(packed.audio!.active, isTrue);
    expect(manifest.series.single.title, _seriesName);
    expect(packed.voices, contains('voice-taro'));

    final MangaPackageImportPlan plan = await planMangaAudioPackageImport(
      target,
      path,
    );
    expect(plan.volumes.single.action, MangaPackageImportAction.create);
    expect(plan.needsConfirm, isFalse);

    final Map<String, Object?> result = await runMangaAudioPackageImport(
      target,
      plan,
      runId: 'r1',
    );
    expect(result['imported'], 1, reason: '$result');
    final Map<String, Object?> volume =
        (result['volumes']! as List<Object?>).single! as Map<String, Object?>;
    final String newKey = volume['bookKey']! as String;

    final EpubBookRow row = (await targetDb.getEpubBook(newKey))!;
    expect(row.title, _title);
    expect(row.format, 'manga');
    final List<String> pages = <String>[
      for (final FileSystemEntity e in Directory(
        rootRegistry.localPathOrEmpty(row.extractDir),
      ).listSync(recursive: true))
        if (e.path.endsWith('.jpg')) p.basename(e.path),
    ]..sort();
    expect(pages, <String>['p0.jpg', 'p1.jpg', 'p2.jpg']);

    final MangaAudioScript script = await mangaAudioScriptStoreFor(
      target,
    ).load(newKey);
    expect(script.lines, hasLength(3));
    final AudiobookRow? audiobook = await targetDb.getAudiobookByBookKey(
      newKey,
    );
    expect(audiobook, isNotNull);
    expect(await targetDb.getCuesForBook(newKey), hasLength(3));
    final MangaRenderManifest? rendered = await MangaRenderManifest.load(
      File(rootRegistry.localPathOrEmpty(audiobook!.alignmentPath)),
    );
    expect(rendered!.lines, hasLength(3));
    for (final MangaRenderedLine line in rendered.lines) {
      expect(
        await File(
          p.join(
            File(
              rootRegistry.localPathOrEmpty(audiobook.alignmentPath),
            ).parent.path,
            line.file,
          ),
        ).readAsString(),
        'audio-${line.lineId}',
      );
    }

    final String? seriesKey = await resolveSeriesKey(target, newKey);
    expect(seriesKey, isNotNull);
    final SeriesCastProfile profile = await seriesCastStoreFor(
      target,
    ).load(seriesKey!);
    expect(profile.voices.byCharacter['太郎'], 'voice-taro');
    expect(profile.members, contains(newKey));

    // 再导一次同一个包：认出本机同一卷，替换演出稿 / 成品要确认。
    final MangaPackageImportPlan again = await planMangaAudioPackageImport(
      target,
      path,
    );
    expect(again.volumes.single.action, MangaPackageImportAction.useExisting);
    expect(again.volumes.single.match.bookKey, newKey);
    expect(again.volumes.single.replacesAudio, isTrue);
    expect(again.needsConfirm, isTrue);

    final MediaPackageUndoResult undo = await revertMangaAudioPackageImport(
      target,
      'r1',
    );
    expect(undo.status, 'done', reason: undo.message);
    expect(await targetDb.getEpubBook(newKey), isNull);
    expect(await targetDb.getAudiobookByBookKey(newKey), isNull);
    expect(
      (await revertMangaAudioPackageImport(target, 'r1')).status,
      'superseded',
    );
  });

  test('导入到已有同一卷：替换成品后撤销恢复原来的演出稿与成品', () async {
    final String path = await exportPackage();
    // 目标机就是源机自己：卷已在、演出稿与成品都在。
    final File script = mangaAudioScriptStoreFor(source).fileFor(_bookKey);
    final String scriptBefore = await script.readAsString();
    final MangaPackageImportPlan plan = await planMangaAudioPackageImport(
      source,
      path,
    );
    expect(plan.volumes.single.action, MangaPackageImportAction.useExisting);
    expect(plan.volumes.single.match.bookKey, _bookKey);
    await mangaAudioScriptStoreFor(
      source,
    ).save(_bookKey, MangaAudioScript(engineSignature: 'sig-1'));
    final Map<String, Object?> result = await runMangaAudioPackageImport(
      source,
      plan,
      runId: 'r2',
    );
    expect(result['imported'], 1, reason: '$result');
    expect(
      (await mangaAudioScriptStoreFor(source).load(_bookKey)).lines,
      hasLength(3),
    );
    expect(await sourceDb.getCuesForBook(_bookKey), hasLength(3));

    final MangaAudioScript stale = await mangaAudioScriptStoreFor(
      source,
    ).load(_bookKey);
    final MediaPackageUndoResult undo = await revertMangaAudioPackageImport(
      source,
      'r2',
    );
    expect(undo.status, 'done', reason: undo.message);
    expect(
      (await mangaAudioScriptStoreFor(source).load(_bookKey)).lines,
      isEmpty,
      reason: '撤销回到导入前（导入前演出稿是空的那份）',
    );
    expect(
      await mangaAudioScriptStoreFor(source).saveIfCurrent(_bookKey, stale),
      isFalse,
      reason: '撤销必须使导入期间打开的复核会话失效',
    );
    expect(scriptBefore, isNotEmpty);
    expect(await sourceDb.getEpubBook(_bookKey), isNotNull, reason: '已有的卷不删');
  });

  /// 这一卷退下来过一页（一句旧台词与它的声音）。
  Future<File> retireOne(_Host host) async {
    final MangaRetiredStore store = mangaRetiredStoreFor(host);
    final MangaRetiredAudio audio = MangaRetiredAudio(
      updateId: 'u1',
      fromPage: 0,
      product: MangaAudioProduct.audio,
      row: const <String, Object?>{'f': 'u1/audio/old.m4a'},
    );
    await store.save(
      _bookKey,
      MangaRetiredContent(
        epoch: 'u1',
        pages: const <MangaRetiredPage>[
          MangaRetiredPage(
            updateId: 'u1',
            fromPage: 0,
            toPage: null,
            lines: <MangaRetiredLine>[],
          ),
        ],
        audio: <MangaRetiredAudio>[audio],
      ),
    );
    final File file = File(
      p.join(store.audioDirectoryFor(_bookKey).path, audio.file),
    );
    await file.create(recursive: true);
    return file;
  }

  test('本机退下来的旧台词与声音：不进导出的包；导入同一卷、撤销、清理成品都不动它', () async {
    final File kept = await retireOne(source);
    final String path = await exportPackage();
    final Directory unpacked = Directory(p.join(tmp.path, 'unpacked'));
    await extractMediaPackageZip(zipPath: path, outputDir: unpacked.path);
    for (final FileSystemEntity e in unpacked.listSync(recursive: true)) {
      expect(e.path, isNot(contains('old.m4a')));
      if (e is File && e.path.endsWith('.json')) {
        expect(e.readAsStringSync(), isNot(contains('old.m4a')));
      }
    }
    Future<void> intact() async {
      final MangaRetiredContent content = await mangaRetiredStoreFor(
        source,
      ).load(_bookKey);
      expect(content.pages, hasLength(1));
      expect(content.audio, hasLength(1));
      expect(await kept.exists(), isTrue);
    }

    final Map<String, Object?> result = await runMangaAudioPackageImport(
      source,
      await planMangaAudioPackageImport(source, path),
      runId: 'r-keep',
    );
    expect(result['imported'], 1, reason: '$result');
    await intact();
    expect(
      (await revertMangaAudioPackageImport(source, 'r-keep')).status,
      'done',
    );
    await intact();
    await manageMangaAudio(
      source,
      _bookKey,
      MangaAudioAction.unlink,
      checkBusy: (String _) => null,
    );
    await manageMangaAudio(
      source,
      _bookKey,
      MangaAudioAction.cleanUnlinkedFiles,
      checkBusy: (String _) => null,
    );
    await intact();
  });

  test('导入之后卷换过页号：撤销不把旧页号的演出稿与成品放回来', () async {
    final String path = await exportPackage();
    await runMangaAudioPackageImport(
      source,
      await planMangaAudioPackageImport(source, path),
      runId: 'r-moved',
    );
    await retireOne(source);
    final MediaPackageUndoResult undo = await revertMangaAudioPackageImport(
      source,
      'r-moved',
    );
    expect(undo.status, 'superseded', reason: undo.message);
  });

  test('撤销时卷在导入之后又被改过：卷留下，也留在原系列 / 合集里', () async {
    final String path = await exportPackage();
    final Map<String, Object?> result = await runMangaAudioPackageImport(
      target,
      await planMangaAudioPackageImport(target, path),
      runId: 'r5',
    );
    final String newKey =
        ((result['volumes']! as List<Object?>).single!
                as Map<String, Object?>)['bookKey']!
            as String;
    final String seriesKey = (await resolveSeriesKey(target, newKey))!;
    // 导入之后登记又被改过（重新生成 / 补句之类）。
    await targetDb.patchAudiobook(
      newKey,
      AudiobooksCompanion(
        audioRoot: Value<StoredPath?>(
          rootRegistry.toStoredNullable('changed-later'),
        ),
      ),
    );

    final MediaPackageUndoResult undo = await revertMangaAudioPackageImport(
      target,
      'r5',
    );
    expect(undo.status, 'superseded', reason: undo.message);
    expect(await targetDb.getEpubBook(newKey), isNotNull);
    expect(
      await resolveSeriesKey(target, newKey),
      seriesKey,
      reason: '留下的卷不能被摘出导入时进的合集',
    );
    expect(
      (await seriesCastStoreFor(target).load(seriesKey)).members,
      contains(newKey),
      reason: '系列档案不放回导入前，否则留下的卷从成员里消失',
    );
  });

  group('角色头像', () {
    Future<SeriesCastProfile> importInto(
      _Host host,
      String path,
      String runId,
    ) async {
      final Map<String, Object?> result = await runMangaAudioPackageImport(
        host,
        await planMangaAudioPackageImport(host, path),
        runId: runId,
      );
      expect(result['imported'], 1, reason: '$result');
      return seriesCastStoreFor(host).load(
        ((result['series']! as List<Object?>).single!
                as Map<String, Object?>)['seriesKey']!
            as String,
      );
    }

    /// 解开 [path]、让 [edit] 改系列档案与暂存目录，再打成一个新包。
    Future<String> rewrite(
      String path,
      void Function(Map<String, Object?> voices, Directory dir) edit,
    ) async {
      final Directory dir = Directory(p.join(tmp.path, 'rewrite'));
      await extractMediaPackageZip(zipPath: path, outputDir: dir.path);
      final File series = File(
        p.join(dir.path, 'series', 's1.series-cast.json'),
      );
      final Map<String, Object?> json =
          jsonDecode(series.readAsStringSync()) as Map<String, Object?>;
      edit(json['voices']! as Map<String, Object?>, dir);
      series.writeAsStringSync(jsonEncode(json));
      final String out = p.join(tmp.path, 'new$kMangaAudioPackageExtension');
      await writeMediaPackageZip(
        outputPath: out,
        entries: <MediaPackageZipEntry>[
          for (final FileSystemEntity e in dir.listSync(recursive: true))
            if (e is File)
              MediaPackageZipEntry.file(
                p.split(p.relative(e.path, from: dir.path)).join('/'),
                e.path,
              ),
        ],
      );
      return out;
    }

    test('图片随包走、起用卷章对得上；没导出的卷先等着，那一卷进了系列再对上；撤销清干净', () async {
      await _seedAvatars(source, Directory(p.join(tmp.path, 'a')));
      final String path = await exportPackage();
      final String series = (await readMediaPackageText(
        path,
        'series/s1.series-cast.json',
      ))!;
      for (final String leaked in <String>[_bookKey, 'vol-2', '111.png']) {
        expect(series, isNot(contains(leaked)), reason: '不带源设备的身份');
      }
      expect(series, isNot(contains('花子')), reason: '图片没了的不带');

      final SeriesCastProfile profile = await importInto(target, path, 'av');
      final String newKey = (await targetDb.getAllEpubBooks()).single.bookKey;
      expect(profile.voices.avatars.keys, <String>['太郎']);
      final List<CastAvatar> taro = profile.voices.avatars['太郎']!;
      final Directory dir = ttsCastAvatarDirFor(target);
      expect(taro, hasLength(2));
      expect(taro.first.book, newKey);
      expect(taro.first.section, 1);
      expect(
        ttsCastAvatarFile(dir, taro.first.file)!.readAsBytesSync(),
        _png(8),
      );
      expect(taro.last.origin?.title, '第2巻');
      expect(
        ttsCastAvatarFile(dir, taro.last.file)!.readAsBytesSync(),
        _png(16),
      );
      expect(_avatarFiles(target), hasLength(2));
      expect(
        castAvatarAt(taro, book: newKey, section: 0, volumes: <String>[newKey]),
        taro.first,
      );

      expect(
        (await revertMangaAudioPackageImport(target, 'av')).status,
        'done',
      );
      expect(_avatarFiles(target), isEmpty);
      expect(
        (await seriesCastStoreFor(
          target,
        ).load(profile.seriesKey)).voices.avatars,
        isEmpty,
      );

      // 再导一次，这回第 2 卷随后也进了书库。
      final SeriesCastProfile again = await importInto(target, path, 'av2');
      final String key = (await targetDb.getAllEpubBooks()).single.bookKey;
      final String other = await _seedOtherVolume(
        target,
        Directory(p.join(tmp.path, 'b')),
      );
      await loadTtsCastVolumes(target, key, again);
      expect(
        again.voices.avatars['太郎']!.last.isPending,
        isTrue,
        reason: '还不在这个系列里，排不了先后',
      );
      await targetDb.addToCollection(
        seriesCollectionId(again.seriesKey)!,
        MediaKind.epub,
        (await targetDb.resolveEpubBookUid(other))!,
      );
      await loadTtsCastVolumes(target, key, again);
      for (final SeriesCastProfile s in <SeriesCastProfile>[
        again,
        await seriesCastStoreFor(target).load(again.seriesKey),
      ]) {
        final CastAvatar resolved = s.voices.avatars['太郎']!.last;
        expect(resolved.isPending, isFalse);
        expect(resolved.book, other);
      }
    });

    test('本机同一起点已有的优先，用不上的图片不落盘；撤销放回原来的头像', () async {
      await _seedAvatars(source, Directory(p.join(tmp.path, 'a')));
      final String path = await exportPackage();
      final String seriesKey = (await resolveSeriesKey(source, _bookKey))!;
      Future<Map<String, Object?>> voices() async =>
          (await seriesCastStoreFor(source).load(seriesKey)).voices.toJson();
      final Map<String, Object?> before = await voices();
      final List<String> files = _avatarFiles(source);
      await importInto(source, path, 'same');
      expect(await voices(), before);
      expect(_avatarFiles(source), files);

      // 本机少了一张：导入只补这一张；撤销把档案和文件都放回导入前。
      await seriesCastStoreFor(source).update(
        seriesKey,
        (SeriesCastProfile s) => s.voices.avatars['太郎']!.removeAt(0),
      );
      final Map<String, Object?> partial = await voices();
      final SeriesCastProfile filled = await importInto(source, path, 'fill');
      expect(filled.voices.avatars['太郎'], hasLength(2));
      expect(_avatarFiles(source), hasLength(files.length + 1));
      expect(
        (await revertMangaAudioPackageImport(source, 'fill')).status,
        'done',
      );
      expect(await voices(), partial);
      expect(_avatarFiles(source), files);
    });

    test('旧包（有记录没图片）照常导入，记录不写进本机', () async {
      await _seedAvatars(source, Directory(p.join(tmp.path, 'a')));
      final String old = await rewrite(await exportPackage(), (
        Map<String, Object?> voices,
        Directory dir,
      ) {
        Directory(p.join(dir.path, 'cast')).deleteSync(recursive: true);
        voices['avatars'] = <String, Object?>{
          '太郎': <Object?>[
            <String, Object?>{'file': '111.png', 'book': 'v1', 'section': 1},
          ],
        };
      });
      final SeriesCastProfile profile = await importInto(target, old, 'old');
      expect(profile.voices.byCharacter['太郎'], 'voice-taro');
      expect(profile.voices.avatars, isEmpty);
      expect(_avatarFiles(target), isEmpty);
    });

    test('恶意包：越界名字、不认识的卷、不是图片的文件都不进本机', () async {
      await _seedAvatars(source, Directory(p.join(tmp.path, 'a')));
      final String evil = await rewrite(await exportPackage(), (
        Map<String, Object?> voices,
        Directory dir,
      ) {
        final String avatars = p.join(dir.path, 'cast', 'avatars');
        File(p.join(avatars, 'a3.png')).writeAsStringSync('not an image');
        File(p.join(avatars, 'other.png')).writeAsBytesSync(_png(8));
        voices['avatars'] = <String, Object?>{
          '太郎': <Object?>[
            for (final (int i, String file) in <String>[
              '../../volumes/v1/pages/p0.jpg',
              r'..\..\package.json',
              '/etc/passwd',
              'other.png',
              'A1.PNG',
              'a3.png',
              'a99.png',
            ].indexed)
              <String, Object?>{'file': file, 'book': 'v1', 'section': i},
            <String, Object?>{'file': 'a1.png', 'book': 'v9', 'section': 0},
            <String, Object?>{'file': 'a2.png', 'book': 'v1', 'section': 9},
          ],
        };
      });
      final SeriesCastProfile profile = await importInto(target, evil, 'evil');
      final CastAvatar only = profile.voices.avatars['太郎']!.single;
      expect(only.section, 9);
      expect(_avatarFiles(target), <String>[only.file]);
    });
  });

  test('落库中途出错：已落库的部分照样写进撤销日志、能撤干净', () async {
    await _seedAvatars(source, Directory(p.join(tmp.path, 'a')));
    final String path = await exportPackage();
    expect(await targetDb.getAllMediaCollections(), isEmpty);
    // 新建的合集在空库里 id = 1：把它的系列档案位置占成目录，系列这一步写档案必然失败。
    Directory(
      p.join(
        target.databaseDirectory.path,
        'tts_cast',
        '${sha1.convert(utf8.encode('${kSeriesKeyCollectionPrefix}1'))}'
            '.series-cast.json',
      ),
    ).createSync(recursive: true);
    await expectLater(
      runMangaAudioPackageImport(
        target,
        await planMangaAudioPackageImport(target, path),
        runId: 'r6',
      ),
      throwsA(isA<FileSystemException>()),
    );
    final List<EpubBookRow> books = await targetDb.getAllEpubBooks();
    expect(books, hasLength(1), reason: '卷已经落库');
    expect(_avatarFiles(target), isEmpty, reason: '档案没存成，不留孤儿图片');
    expect(await targetDb.getAllMediaCollections(), hasLength(1));

    final MediaPackageUndoResult undo = await revertMangaAudioPackageImport(
      target,
      'r6',
    );
    expect(undo.status, 'done', reason: undo.message);
    expect(await targetDb.getAllEpubBooks(), isEmpty);
    expect(await targetDb.getAllMediaCollections(), isEmpty);
  });

  test('只导出演出稿：包里没有成品，导入后有演出稿、不登记有声', () async {
    final String path = await exportPackage(scriptOnly: true);
    final MangaAudioPackageVolume packed = (await readMangaAudioPackageManifest(
      path,
    )).volumes.single;
    expect(packed.hasAudio, isFalse);
    final Map<String, Object?> result = await runMangaAudioPackageImport(
      target,
      await planMangaAudioPackageImport(target, path),
      runId: 'r3',
    );
    final String newKey =
        ((result['volumes']! as List<Object?>).single!
                as Map<String, Object?>)['bookKey']!
            as String;
    expect(
      (await mangaAudioScriptStoreFor(target).load(newKey)).lines,
      hasLength(3),
    );
    expect(await targetDb.getAudiobookByBookKey(newKey), isNull);
  });

  test('包里文件缺了：这一卷判坏、不落库', () async {
    final String path = await exportPackage();
    final MangaPackageImportPlan plan = await planMangaAudioPackageImport(
      target,
      path,
    );
    // 把一个音频条目换掉内容，清单不动。
    final String tampered = p.join(tmp.path, 'tampered.zip');
    await writeMediaPackageZip(
      outputPath: tampered,
      entries: <MediaPackageZipEntry>[
        MediaPackageZipEntry.bytes(
          kMangaAudioPackageManifestName,
          utf8.encode(plan.manifest.encode()),
        ),
      ],
    );
    final MangaPackageImportPlan bad = await planMangaAudioPackageImport(
      target,
      tampered,
    );
    final Map<String, Object?> result = await runMangaAudioPackageImport(
      target,
      bad,
      runId: 'r4',
    );
    expect(result['failed'], 1, reason: '$result');
    expect(
      ((result['volumes']! as List<Object?>).single!
          as Map<String, Object?>)['code'],
      'package_corrupt',
    );
    expect(await targetDb.getAllEpubBooks(), isEmpty);
  });

  test('同一个目标文件已有导出在写：任务表拒绝再起一个', () async {
    final MangaAudioPackageTasks tasks = MangaAudioPackageTasks();
    final Completer<void> gate = Completer<void>();
    final String out = p.join(tmp.path, 'same$kMangaAudioPackageExtension');
    final MangaAudioPackageTask first = tasks.start(
      kind: MangaAudioPackageTaskKind.export,
      path: out,
      run: (MangaAudioPackageTask task) async {
        await gate.future;
        return <String, Object?>{};
      },
    );
    expect(
      () => tasks.start(
        kind: MangaAudioPackageTaskKind.export,
        path: out,
        run: (MangaAudioPackageTask task) async => <String, Object?>{},
      ),
      throwsA(
        isA<MediaPackageException>().having(
          (MediaPackageException e) => e.code,
          'code',
          'export_running',
        ),
      ),
    );
    gate.complete();
    await first.whenDone;
    final MangaAudioPackageTask second = tasks.start(
      kind: MangaAudioPackageTaskKind.export,
      path: out,
      run: (MangaAudioPackageTask task) async => <String, Object?>{},
    );
    await second.whenDone;
    expect(second.status, MangaAudioPackageTaskStatus.done);
  });

  Future<int> mangaBookCount() async => (await targetDb.getAllEpubBooks())
      .where(
        (EpubBookRow r) => BookFormat.parseOrEpub(r.format) == BookFormat.manga,
      )
      .length;

  test('同一个包导两次（含换个文件名的副本）：在跑时第二次起不来；之后拿旧计划落库判 plan_stale，'
      '不建重复的卷（BUG-5337）', () async {
    final String path = await exportPackage();
    final String copy = p.join(tmp.path, 'copy$kMangaAudioPackageExtension');
    await File(path).copy(copy);
    final MangaPackageImportPlan first = await planMangaAudioPackageImport(
      target,
      path,
    );
    final MangaPackageImportPlan second = await planMangaAudioPackageImport(
      target,
      copy,
    );
    // 两份计划都是读包时定的：本机还没有这一卷，都判「新建」。
    expect(first.volumes.single.action, MangaPackageImportAction.create);
    expect(second.volumes.single.action, MangaPackageImportAction.create);

    final MangaAudioPackageTasks tasks = MangaAudioPackageTasks();
    final Completer<void> gate = Completer<void>();
    final List<String> created = <String>[];
    final List<bool> claimedWhileRunning = <bool>[];
    final MangaAudioPackageTask running = tasks.start(
      kind: MangaAudioPackageTaskKind.import,
      path: path,
      claims: mangaPackageImportClaims(first),
      run: (MangaAudioPackageTask task) async {
        await gate.future;
        return runMangaAudioPackageImport(
          target,
          first,
          runId: task.id.value,
          onCommit: task.markCommitting,
          onCreated: (String bookKey) {
            created.add(bookKey);
            task.claimVolume(bookKey);
            // 新建出来的卷从这一刻起算「正在导入」，别处判忙；任务自己不算。
            claimedWhileRunning
              ..add(identical(tasks.importingVolume(bookKey), task))
              ..add(tasks.importingVolume(bookKey, except: task) == null);
          },
        );
      },
    );
    Matcher importRunning() => throwsA(
      isA<MediaPackageException>().having(
        (MediaPackageException e) => e.code,
        'code',
        'import_running',
      ),
    );
    for (final (String file, MangaPackageImportPlan plan)
        in <(String, MangaPackageImportPlan)>[(path, first), (copy, second)]) {
      expect(
        () => tasks.start(
          kind: MangaAudioPackageTaskKind.import,
          path: file,
          claims: mangaPackageImportClaims(plan),
          run: (MangaAudioPackageTask task) async => <String, Object?>{},
        ),
        importRunning(),
      );
    }
    gate.complete();
    await running.whenDone;
    expect(running.status, MangaAudioPackageTaskStatus.done);
    expect(running.result!['imported'], 1, reason: '${running.result}');
    expect(created, hasLength(1));
    expect(claimedWhileRunning, <bool>[true, true]);
    expect(tasks.importingVolume(created.single), isNull, reason: '结束即释放');
    expect(await mangaBookCount(), 1);

    // 第一次结束后再用读包时那份「新建」计划落库：本机已经有这一卷，不再建。
    final Map<String, Object?> stale = await runMangaAudioPackageImport(
      target,
      second,
      runId: 'r2',
    );
    final Map<String, Object?> outcome =
        (stale['volumes']! as List<Object?>).single! as Map<String, Object?>;
    expect(stale['imported'], 0, reason: '$stale');
    expect(outcome['code'], 'plan_stale', reason: '$outcome');
    expect(await mangaBookCount(), 1);
  });

  test('导入占住的卷算忙：标注任务表与生成队列都拒收，判据排除导入自己；结束后放行（BUG-5337）', () async {
    const String key = 'vol-x';
    final MangaAudioPackageTasks packages = MangaAudioPackageTasks();
    final MangaAnnotateTasks annotate = MangaAnnotateTasks(
      runner:
          (
            MangaAnnotateRequest request,
            MangaAnnotateTaskSink sink,
            Future<void> cancelled,
          ) => Completer<MangaAnnotateRunSummary>().future,
      blocker: (String bookKey) =>
          mangaVolumePackageBlocker(bookKey, packages: packages),
    );
    final TtsRenderQueue queue = TtsRenderQueue(
      store: File(p.join(tmp.path, 'jobs.json')),
      workRoot: Directory(p.join(tmp.path, 'work')),
      runner: _FailingRunner(),
      admission: (String bookKey) =>
          mangaVolumePackageBlocker(bookKey, packages: packages) == null
          ? null
          : kMangaPackageImportingCode,
    );
    addTearDown(queue.close);
    MangaVolumeBusy? busy({MangaAudioPackageTask? except}) => mangaVolumeBusy(
      key,
      annotate: annotate,
      renderQueue: queue,
      packages: packages,
      except: except,
    );
    final MangaAnnotateRequest request = MangaAnnotateRequest.annotate(
      bookKey: key,
      provider: AiProviderConfig(
        id: 'p1',
        presetId: 'openai',
        name: 'Test',
        baseUrl: Uri.parse('https://example.invalid'),
      ),
    );

    final Completer<void> gate = Completer<void>();
    final MangaAudioPackageTask importing = packages.start(
      kind: MangaAudioPackageTaskKind.import,
      path: p.join(tmp.path, 'in$kMangaAudioPackageExtension'),
      claims: <String>{mangaPackageBookClaim(key)},
      run: (MangaAudioPackageTask task) async {
        await gate.future;
        return <String, Object?>{};
      },
    );
    expect(busy(), MangaVolumeBusy.importing);
    expect(busy(except: importing), isNull);
    expect(
      () => annotate.start(request),
      throwsA(
        isA<MangaVolumeBusyException>().having(
          (MangaVolumeBusyException e) => e.busy,
          'busy',
          MangaVolumeBusy.importing,
        ),
      ),
    );
    expect(annotate.isRunning(key), isFalse);
    await expectLater(
      queue.enqueue(
        bookKey: key,
        title: 't',
        presetId: 'v1',
        kind: TtsRenderJobKind.manga,
      ),
      throwsA(
        isA<TtsRenderRejected>().having(
          (TtsRenderRejected e) => e.reason,
          'reason',
          kMangaPackageImportingCode,
        ),
      ),
    );
    expect(queue.latestFor(key), isNull);

    gate.complete();
    await importing.whenDone;
    expect(busy(), isNull);
    annotate.start(request, announce: false);
    expect(busy(), MangaVolumeBusy.annotating);
    final TtsRenderJob job = await queue.enqueue(
      bookKey: key,
      title: 't',
      presetId: 'v1',
      kind: TtsRenderJobKind.manga,
    );
    expect(job.bookKey, key);
  });

  test('不是有声漫画包：计划阶段就报 not_package', () async {
    final File junk = File(p.join(tmp.path, 'junk$kMangaAudioPackageExtension'))
      ..writeAsStringSync('nope');
    await expectLater(
      planMangaAudioPackageImport(target, junk.path),
      throwsA(
        isA<MediaPackageException>().having(
          (MediaPackageException e) => e.code,
          'code',
          'package_invalid',
        ),
      ),
    );
  });

  test('导出单遍算摘要与写包 + 持有卷写锁：导出期间改盘仍得自洽包，写锁串行等待（BUG-6322）', () async {
    final MangaPackageExportPlan plan = await planMangaAudioPackageExport(
      source,
      const <MangaPackageExportItem>[MangaPackageExportItem(_bookKey)],
    );
    // 必须是清单里真有的一句，否则改它不影响包、测不出摘要与内容脱节。
    final File audioFile = File(
      p.join(mangaRenderManifestFile(source, _bookKey).parent.path, 'p0b0.m4a'),
    );
    expect(audioFile.existsSync(), isTrue);
    final String out = p.join(tmp.path, 'atomic$kMangaAudioPackageExtension');

    // 1) 在导出进行中（onProgress 回调里）模拟外部修改音频文件，单遍哈希+写包保证
    //    压缩包内字节与 package.json 的 SHA-256 严格一致，导入校验通过。
    bool mutated = false;
    final Completer<void> exportStarted = Completer<void>();
    bool gateWriterRan = false;
    bool exportFinished = false;
    Future<void>? queuedWrite;

    final Future<Map<String, Object?>> exportFuture =
        runMangaAudioPackageExport(
          plan,
          outputPath: out,
          appLabel: 'test',
          onProgress: (String phase, double? progress) {
            if (!exportStarted.isCompleted) {
              exportStarted.complete();
              // 2) 同时在 mangaAudioWriteGate 上发起并发写：必须等到导出释放卷锁后才运行。
              queuedWrite = mangaAudioWriteGate.run(_bookKey, () async {
                expect(exportFinished, isTrue, reason: '导出持有卷锁期间并发写不能抢先进入');
                gateWriterRan = true;
              });
            }
            if (!mutated && (progress ?? 0) > 0) {
              mutated = true;
              audioFile.writeAsBytesSync(<int>[9, 8, 7, 6, 5, 4, 3, 2, 1]);
            }
          },
        ).whenComplete(() => exportFinished = true);

    await exportFuture;
    await queuedWrite;
    expect(gateWriterRan, isTrue);

    final MangaPackageImportPlan importPlan = await planMangaAudioPackageImport(
      target,
      out,
    );
    final Map<String, Object?> imported = await runMangaAudioPackageImport(
      target,
      importPlan,
      runId: 'single-pass',
    );
    expect(imported['imported'], 1, reason: '$imported');
    expect(imported['failed'], 0, reason: '$imported');
  });

  test('等写锁期间成品被换过：包清单按锁内现状写，不带旧计划（BUG-6322）', () async {
    final MangaPackageExportPlan plan = await planMangaAudioPackageExport(
      source,
      const <MangaPackageExportItem>[MangaPackageExportItem(_bookKey)],
    );
    final File manifestFile = mangaRenderManifestFile(source, _bookKey);
    final Completer<void> release = Completer<void>();
    final Future<void> writer = mangaAudioWriteGate.run(_bookKey, () async {
      await release.future;
      final MangaRenderManifest old = (await MangaRenderManifest.load(
        manifestFile,
      ))!;
      await MangaRenderManifest(
        pageCount: old.pageCount,
        engineSignature: old.engineSignature,
        lines: old.lines.sublist(0, 2),
      ).save(manifestFile);
      await File(p.join(manifestFile.parent.path, 'p1b0.m4a')).delete();
    });
    final String out = p.join(tmp.path, 'replan$kMangaAudioPackageExtension');
    final Future<Map<String, Object?>> exporting = runMangaAudioPackageExport(
      plan,
      outputPath: out,
      appLabel: 'test',
    );
    release.complete();
    await writer;
    await exporting;
    expect(
      (await readMangaAudioPackageManifest(out)).volumes.single.audio!.lines,
      2,
    );
    final Map<String, Object?> imported = await runMangaAudioPackageImport(
      target,
      await planMangaAudioPackageImport(target, out),
      runId: 'replan',
    );
    expect(imported['imported'], 1, reason: '$imported');
  });

  test('超过内存上限的条目走临时文件：内容与 CRC 原样，摘要对得上（BUG-6322）', () async {
    const int size = kNativeZipInMemoryDeflateBytes + 12345;
    final Uint8List data = Uint8List(size);
    for (int i = 0; i < size; i++) {
      data[i] = (i * 31 + (i >> 9)) & 0xff;
    }
    final List<String> names = <String>['big.m4a', 'big.json'];
    for (final String name in names) {
      File(p.join(tmp.path, name)).writeAsBytesSync(data);
    }
    final String out = p.join(tmp.path, 'big.zip');
    int reported = 0;
    await writeMediaPackageZip(
      outputPath: out,
      entries: <MediaPackageZipEntry>[
        for (final String name in names)
          MediaPackageZipEntry.file(name, p.join(tmp.path, name), group: 'v1'),
      ],
      manifest: const MangaAudioPackageManifestWriter(
        MangaAudioPackageManifest(
          createdAt: 1,
          app: 'test',
          series: <MangaAudioPackageSeries>[],
          volumes: <MangaAudioPackageVolume>[
            MangaAudioPackageVolume(
              id: 'v1',
              title: 't',
              pageCount: 1,
              blocks: 0,
              ocr: '',
              content: '',
              voices: <String>[],
              files: MediaPackageFiles(count: 0, bytes: 0, sha256: ''),
            ),
          ],
        ),
      ),
      onBytes: (int n) => reported += n,
    );
    expect(reported, size * 2);
    final MediaPackageFiles files = (await readMangaAudioPackageManifest(
      out,
    )).volumes.single.files;
    expect(files.count, 2);
    expect(files.bytes, size * 2);
    final String digest = ffcSha256Bytes(data);
    expect(
      files.sha256,
      mediaPackageFilesDigest(<String, String>{
        for (final String name in names) name: digest,
      }),
    );
    // 解包逐条核对 CRC。
    final String unpacked = p.join(tmp.path, 'unpacked');
    await extractMediaPackageZip(zipPath: out, outputDir: unpacked);
    for (final String name in names) {
      expect(
        ffcSha256Bytes(File(p.join(unpacked, name)).readAsBytesSync()),
        digest,
      );
    }
  });

  test('导出占住的卷算忙（exporting）：标注任务表、生成队列与重叠包任务均拒收，结束后放行（BUG-6322）', () async {
    const String key = 'vol-exp';
    final MangaAudioPackageTasks packages = MangaAudioPackageTasks();
    final MangaAnnotateTasks annotate = MangaAnnotateTasks(
      runner:
          (
            MangaAnnotateRequest request,
            MangaAnnotateTaskSink sink,
            Future<void> cancelled,
          ) => Completer<MangaAnnotateRunSummary>().future,
      blocker: (String bookKey) =>
          mangaVolumePackageBlocker(bookKey, packages: packages),
    );
    final TtsRenderQueue queue = TtsRenderQueue(
      store: File(p.join(tmp.path, 'jobs_exp.json')),
      workRoot: Directory(p.join(tmp.path, 'work_exp')),
      runner: _FailingRunner(),
      admission: (String bookKey) =>
          mangaVolumePackageAdmissionCode(bookKey, packages: packages),
    );
    addTearDown(queue.close);
    MangaVolumeBusy? busy({MangaAudioPackageTask? except}) => mangaVolumeBusy(
      key,
      annotate: annotate,
      renderQueue: queue,
      packages: packages,
      except: except,
    );
    final MangaAnnotateRequest request = MangaAnnotateRequest.annotate(
      bookKey: key,
      provider: AiProviderConfig(
        id: 'p1',
        presetId: 'openai',
        name: 'Test',
        baseUrl: Uri.parse('https://example.invalid'),
      ),
    );

    final Completer<void> gate = Completer<void>();
    final MangaAudioPackageTask exporting = packages.start(
      kind: MangaAudioPackageTaskKind.export,
      path: p.join(tmp.path, 'out1$kMangaAudioPackageExtension'),
      claims: <String>{mangaPackageBookClaim(key)},
      run: (MangaAudioPackageTask task) async {
        await gate.future;
        return <String, Object?>{};
      },
    );
    expect(busy(), MangaVolumeBusy.exporting);
    expect(busy(except: exporting), isNull);
    expect(
      () => annotate.start(request),
      throwsA(
        isA<MangaVolumeBusyException>().having(
          (MangaVolumeBusyException e) => e.busy,
          'busy',
          MangaVolumeBusy.exporting,
        ),
      ),
    );
    await expectLater(
      queue.enqueue(
        bookKey: key,
        title: 't',
        presetId: 'v1',
        kind: TtsRenderJobKind.manga,
      ),
      throwsA(
        isA<TtsRenderRejected>().having(
          (TtsRenderRejected e) => e.reason,
          'reason',
          kMangaPackageExportingCode,
        ),
      ),
    );
    // 同一卷上重叠发起导入或导出都被拒绝。
    expect(
      () => packages.start(
        kind: MangaAudioPackageTaskKind.import,
        path: p.join(tmp.path, 'in$kMangaAudioPackageExtension'),
        claims: <String>{mangaPackageBookClaim(key)},
        run: (MangaAudioPackageTask task) async => <String, Object?>{},
      ),
      throwsA(
        isA<MediaPackageException>().having(
          (MediaPackageException e) => e.code,
          'code',
          'export_running',
        ),
      ),
    );
    expect(
      () => packages.start(
        kind: MangaAudioPackageTaskKind.export,
        path: p.join(tmp.path, 'out2$kMangaAudioPackageExtension'),
        claims: <String>{mangaPackageBookClaim(key)},
        run: (MangaAudioPackageTask task) async => <String, Object?>{},
      ),
      throwsA(
        isA<MediaPackageException>().having(
          (MediaPackageException e) => e.code,
          'code',
          'export_running',
        ),
      ),
    );

    gate.complete();
    await exporting.whenDone;
    expect(busy(), isNull);
    final TtsRenderJob job = await queue.enqueue(
      bookKey: key,
      title: 't',
      presetId: 'v1',
      kind: TtsRenderJobKind.manga,
    );
    expect(job.bookKey, key);
  });
}

/// 有声书会话域替身：只给出被测服务要停的那个会话。
class _SessionHost extends Fake implements AudiobookSessionHost {
  _SessionHost(this.audiobookSession);

  @override
  final AudiobookSession audiobookSession;
}

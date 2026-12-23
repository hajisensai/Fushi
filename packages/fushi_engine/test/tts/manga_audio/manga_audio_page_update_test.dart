// BUG-6339：漫画卷就地更新后，有声漫画按页号记的一切（演出稿、标注失败账本、未配音账本、
// 成品清单与音频文件名、库里的 cue 与续听位置）跟着内容相同的页换到新页号；图换过或被删掉
// 的页，旧台词与声音整页退下来留着、不再播。换页途中任何一步断电都能接着做完；正在标注 /
// 生成的卷这一轮不动。全程走真的来源扫描（app 与服务端共用的那一条路）。

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_relocation.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_registration.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_volume_gate.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart' show TtsCastSource;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 内容由 [seed] 决定的一张页图：不同 seed 是不同的图。
List<int> _png(int seed) {
  final img.Image image = img.Image(width: 8 + seed, height: 12);
  img.fill(image, color: img.ColorRgb8(seed * 20 % 256, 40, 90));
  return img.encodePng(image);
}

class _ScanHost implements LibraryScanHost {
  static final SourceScanLocks _locks = SourceScanLocks();

  @override
  LibraryHost get host => LibraryHost.server;

  @override
  bool get claimsUnsourcedRows => true;

  @override
  SourceScanActivityPort get activity => _locks;

  @override
  SourceTransportPort get transport => const LocalOnlySourceTransport();

  @override
  Future<void> beforeScan() async {}

  @override
  Future<String?> ensureSourceAccess(SourceLibraryRow source) async => null;

  @override
  String blockedMessage(SourceScanBlock block) => block.wireValue;

  @override
  DelegatedSourceScan? delegatedScanner(SourceLibraryKind kind) => null;

  @override
  PdfImportPort? get pdf => null;

  @override
  PureAudioHandoffPort? get pureAudio => null;

  @override
  Future<void> Function(int collectionId, String discRootPath)?
  get applyDiscArtwork => null;

  @override
  void onVideoGrouped(List<int> collectionIds) {}

  @override
  String get preferredSubtitleLanguage => '';

  @override
  SourceMissingPrune get prune => const SourceMissingPrune();
}

/// 宿主：[busy] 时说自己在标注；记下放开过谁的文件。
class _Gate implements MangaAudioVolumeGate {
  String? busy;
  final List<String> released = <String>[];

  @override
  String? busyReason(String bookKey) => busy;

  @override
  Future<void> releaseFiles(String bookKey) async => released.add(bookKey);

  @override
  Future<T> serialize<T>(String bookKey, Future<T> Function() body) => body();
}

/// 模拟进程在某一步没了：从那一步起每一步都抛，换页再也往前走不了，盘上停在当时的样子。
class _PowerCut implements Exception {
  const _PowerCut();
}

void main() {
  late Directory tmp;
  late Directory lib;
  late FushiDatabase db;
  late _Gate gate;
  late int source;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('manga_pages_');
    lib = Directory(p.join(tmp.path, 'lib'))..createSync();
    EpubStorage.debugBaseDirectoryOverride = p.join(tmp.path, 'books');
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    mangaAudioVolumeGate = gate = _Gate();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    source = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Manga',
        mediaKind: 'manga',
        rootPath: lib.path,
        transport: const Value<String>('local'),
        createdAt: 1,
      ),
    );
  });
  tearDown(() async {
    MangaAudioPageUpdates.debugOnStep = null;
    MangaAudioPageUpdates.debugForgetPending();
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    enginePaths = const UninstalledEnginePaths();
    mangaAudioVolumeGate = SoleMangaAudioVolumeGate();
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放滞后，临时目录留给系统清。
    }
  });

  File imageFile(String name) => File(p.join(lib.path, 'Vol 1', name));
  void page(String name, int seed) => imageFile(name)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(_png(seed));

  Future<void> scan() async {
    await SourceLibraryScanner(
      db,
      host: _ScanHost(),
      transcribeAudiobook: null,
      requestVideoContentFullHash: () {},
    ).scan((await db.getMediaSourceById(source))!);
    expect((await db.getMediaSourceById(source))!.lastScanError, isNull);
  }

  Future<EpubBookRow> book() async => (await db.getAllEpubBooks()).single;
  File jsonOf(EpubBookRow row) =>
      File(p.join(rootRegistry.localPathOrEmpty(row.extractDir), row.epubPath));
  MokuroPayload payloadOf(EpubBookRow row) =>
      parseMangaJson(jsonOf(row).readAsStringSync());

  Directory area(EngineStorageArea a) => Directory(a.pathUnder(tmp.path));
  MangaAudioScriptStore scripts() =>
      MangaAudioScriptStore(area(EngineStorageArea.ttsCast));
  MangaAnnotationLedgerStore ledgers() =>
      MangaAnnotationLedgerStore(area(EngineStorageArea.ttsCast));
  CastVoicingStore voicing() =>
      CastVoicingStore(area(EngineStorageArea.ttsCast));
  File ownManifest(String key) =>
      MangaRenderManifest.fileFor(area(EngineStorageArea.mangaAudio), key);

  /// 每页认出一个框，字是「字<图的 seed>」；[engine] = 有引擎签名（本机 OCR），否则像
  /// mokuro 卷那样按全卷内容算签名。
  void recognize(EpubBookRow row, {String? engine}) {
    final MokuroPayload payload = payloadOf(row);
    jsonOf(row).writeAsStringSync(
      jsonEncode(<String, Object?>{
        ...mangaPayloadToJson(
          MokuroPayload(
            images: <MokuroImage>[
              for (final MokuroImage image in payload.images)
                MokuroImage(
                  url: image.url,
                  size: image.size,
                  blocks: <MokuroBlock>[
                    MokuroBlock(
                      rectangle: const MokuroRect.fromLTRB(1, 1, 5, 9),
                      isVertical: true,
                      fontSize: 4,
                      zIndex: 0,
                      lines: <String>['字${image.size.width.toInt() - 8}'],
                    ),
                  ],
                ),
            ],
          ),
        ),
        if (engine != null)
          'ocr': <String, Object?>{
            'engine': 'local',
            'engine_signature': engine,
            'schema_version': 1,
          },
      }),
    );
  }

  /// 给 [pages] 页的卷做一整套有声产物，第 0 块一句，第 [editedPage] 页是用户手改的。
  /// 音频内容写成「声<图的 seed>」，这样挪错文件一眼看得出来。
  Future<EpubBookRow> produce({
    required List<int> seeds,
    int editedPage = 1,
    File? manifestFile,
    String? engine,
  }) async {
    for (int i = 0; i < seeds.length; i++) {
      page('00${i + 1}.png', seeds[i]);
    }
    await scan();
    final EpubBookRow row = await book();
    recognize(row, engine: engine);
    final String key = row.bookKey;
    final String signature = mangaPayloadOcrSignature(payloadOf(row));
    final MangaAudioScript script = MangaAudioScript(
      engineSignature: signature,
      lines: <MangaScriptLine>[
        for (int i = 0; i < seeds.length; i++)
          MangaScriptLine(
            page: i,
            blocks: const <int>[0],
            speaker: 'A',
            kind: CastLineKind.spoken,
            source: i == editedPage ? TtsCastSource.user : TtsCastSource.llm,
            say: i == editedPage ? '手改${seeds[i]}' : null,
          ),
      ],
      pages: <int, MangaPageDirective>{
        for (int i = 0; i < seeds.length; i++)
          i: MangaPageDirective(
            holdMs: 1000 + seeds[i],
            source: i == editedPage ? TtsCastSource.user : TtsCastSource.llm,
          ),
      },
      annotatedPages: <int>{for (int i = 0; i < seeds.length; i++) i},
    );
    await scripts().save(key, script);
    final MangaAnnotationLedger ledger = MangaAnnotationLedger();
    for (int i = 0; i < seeds.length; i++) {
      ledger.recordFailure(
        stage: MangaAnnotateStage.page,
        page: i,
        providerId: 'p',
        model: 'm',
        code: 'seed${seeds[i]}',
      );
    }
    ledger.recordFailure(
      stage: MangaAnnotateStage.roster,
      page: -1,
      providerId: 'p',
      model: 'm',
      code: 'network',
    );
    await ledgers().save(key, ledger);
    await voicing().update(key, (CastVoicingLedger l) {
      for (int i = 0; i < seeds.length; i++) {
        l.recordFailure(
          lineId: 'p${i}b0',
          text: '字',
          voice: 'v${seeds[i]}',
          code: 'x',
        );
      }
    });
    final File file = manifestFile ?? ownManifest(key);
    final MangaRenderManifest manifest = MangaRenderManifest(
      pageCount: seeds.length,
      engineSignature: signature,
      lines: <MangaRenderedLine>[
        for (int i = 0; i < seeds.length; i++)
          MangaRenderedLine(
            lineId: 'p${i}b0',
            page: i,
            blocks: const <int>[0],
            speaker: 'A',
            kind: CastLineKind.spoken,
            beatMs: 0,
            file: 'p${i}b0.m4a',
            durationMs: 1000,
            text: '字${seeds[i]}',
          ),
      ],
    );
    await manifest.save(file);
    for (int i = 0; i < seeds.length; i++) {
      File(
        p.join(file.parent.path, 'p${i}b0.m4a'),
      ).writeAsStringSync('声${seeds[i]}');
    }
    final AudiobookRepository repo = AudiobookRepository(db);
    await repo.ensureAudiobook(key);
    await repo.replaceAlignment(
      bookKey: key,
      format: kMangaAlignmentFormat,
      path: rootRegistry.toStored(file.absolute.path),
    );
    await repo.replaceAudio(
      bookKey: key,
      audioPaths: <String>[
        for (final MangaRenderedLine l in manifest.lines)
          mangaAudioLinePath(file.absolute, l),
      ],
    );
    await repo.saveCues(bookKey: key, cues: mangaAudioCues(key, manifest));
    return row;
  }

  /// 清单里每句「页 / 行身份 / 文件里的声音」。
  List<String> soundsOf(
    File manifestFile,
    MangaRenderManifest manifest,
  ) => <String>[
    for (final MangaRenderedLine l in manifest.lines)
      '${l.page} ${l.lineId} ${File(mangaAudioLinePath(manifestFile, l)).readAsStringSync()}',
  ];

  /// 库里每条 cue 的「页 / 文字 / 登记的那个文件里的声音」。
  Future<List<String>> cuesOf(String key) async {
    final AudiobookRepository repo = AudiobookRepository(db);
    final List<String> paths = (await repo.registrationForBook(
      key,
    ))!.audioPaths!;
    return <String>[
      for (final AudioCue c in await repo.cuesForBook(key))
        '${c.chapterHref} ${c.text} ${File(paths[c.audioFileIndex]).readAsStringSync()}',
    ];
  }

  test('中间插一页、后面的文件顺次改名：台词、账本、声音、cue、续听位置都对到新页号', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3]);
    final String key = row.bookKey;
    // 听到第 3 句的 400 毫秒处。
    await AudiobookRepository(
      db,
    ).updatePositionMs(bookKey: key, positionMs: 2400);

    // 001 后面插一页，原来的 002 / 003 改名成 003 / 004。
    page('004.png', 3);
    page('003.png', 2);
    page('002.png', 9);
    await scan();

    final MangaAudioScript script = await scripts().load(key);
    expect(
      script.lines.map((MangaScriptLine l) => (l.lineId, l.say, l.source)),
      <(String, String?, TtsCastSource)>[
        ('p0b0', null, TtsCastSource.llm),
        ('p2b0', '手改2', TtsCastSource.user),
        ('p3b0', null, TtsCastSource.llm),
      ],
    );
    expect(script.annotatedPages, <int>{0, 2, 3});
    expect(
      script.pages.map((int k, MangaPageDirective d) => MapEntry(k, d.holdMs)),
      <int, int>{0: 1001, 2: 1002, 3: 1003},
    );
    expect(script.retired, isEmpty);
    // mokuro 式的签名按全卷内容算，一定变；留下来的行没有因此整卷过期。
    expect(
      script.freshness(mangaPayloadOcrSignature(payloadOf(await book()))),
      MangaScriptFreshness.upToDate,
    );

    final MangaAnnotationLedger ledger = await ledgers().load(key);
    expect(
      <int, String>{
        for (final MangaAnnotateFailure f in ledger.failures.values)
          f.page: f.last!.code,
      },
      <int, String>{0: 'seed1', 2: 'seed2', 3: 'seed3', -1: 'network'},
    );
    expect(
      (await voicing().load(key)).entries.map(
        (String id, CastVoicingEntry e) => MapEntry(id, e.lastAttempt!.voice),
      ),
      <String, String>{'p0b0': 'v1', 'p2b0': 'v2', 'p3b0': 'v3'},
    );

    final File file = ownManifest(key);
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      file,
    ))!;
    expect(manifest.pageCount, 4);
    expect(
      manifest.engineSignature,
      mangaPayloadOcrSignature(payloadOf(await book())),
    );
    expect(soundsOf(file, manifest), <String>[
      '0 p0b0 声1',
      '2 p2b0 声2',
      '3 p3b0 声3',
    ]);
    expect(manifest.lines.map((MangaRenderedLine l) => l.file), <String>[
      'p0b0.m4a',
      'p2b0.m4a',
      'p3b0.m4a',
    ], reason: '文件名跟着行身份走：之后重生成第 1 页的句子不会盖掉别页的声音');
    expect(await cuesOf(key), <String>[
      'manga-page-0 字1 声1',
      'manga-page-2 字2 声2',
      'manga-page-3 字3 声3',
    ]);
    expect(await AudiobookRepository(db).readPositionMs(key), 2400);
    expect(gate.released, contains(key));
    expect(MangaAudioPageUpdates.isBlocked(key), isFalse);
    expect(
      <String>[
        for (final FileSystemEntity e in area(
          EngineStorageArea.ttsCast,
        ).listSync())
          if (e is Directory) e.path,
      ],
      isEmpty,
      reason: '做完就没有日志目录了',
    );
  });

  test('删掉一页：后面的跟上来，那一页的台词（含手改）与声音留着、不再播', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3]);
    final String key = row.bookKey;
    // 正听着要删掉的那一句。
    await AudiobookRepository(
      db,
    ).updatePositionMs(bookKey: key, positionMs: 1300);

    imageFile('002.png').deleteSync();
    await scan();

    final MangaAudioScript script = await scripts().load(key);
    expect(script.lines.map((MangaScriptLine l) => l.lineId), <String>[
      'p0b0',
      'p1b0',
    ]);
    final MangaRetiredPage retired = script.retired.single;
    expect((retired.fromPage, retired.toPage), (1, null));
    expect(script.retiredStateOf(retired), MangaRetiredState.pageDeleted);
    expect(retired.userEditedLines, 1);
    expect(retired.lines.single.line.say, '手改2');
    expect(retired.lines.single.text, '手改2');
    expect(retired.directive!.holdMs, 1002, reason: '用户给那一页定的停留也留着');

    final File file = ownManifest(key);
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      file,
    ))!;
    expect(soundsOf(file, manifest), <String>['0 p0b0 声1', '1 p1b0 声3']);
    final MangaRetiredAudio audio = manifest.retired.single;
    expect(audio.key, retired.key);
    expect(audio.file, startsWith('$kMangaRetiredAudioDirName/'));
    expect(File(p.join(file.parent.path, audio.file)).readAsStringSync(), '声2');
    expect(await cuesOf(key), <String>[
      'manga-page-0 字1 声1',
      'manga-page-1 字3 声3',
    ]);
    expect(
      await AudiobookRepository(db).readPositionMs(key),
      1000,
      reason: '那一句没了，从后面最近一句的开头接着听',
    );
  });

  test('同名换了图：那一页的旧台词与声音不挂在新图上，标成待重标；别页不动', () async {
    // 本机 OCR 的卷：签名只是引擎名，换图前后一模一样，不能靠它发现。
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3], engine: 'e1');
    final String key = row.bookKey;
    page('002.png', 7);
    await scan();

    MangaAudioScript script = await scripts().load(key);
    expect(script.lines.map((MangaScriptLine l) => l.lineId), <String>[
      'p0b0',
      'p2b0',
    ]);
    expect(script.annotatedPages, <int>{0, 2});
    expect(script.pagesAwaitingReannotation, <int>[1]);
    final MangaRetiredPage retired = script.retired.single;
    expect((retired.fromPage, retired.toPage), (1, 1));
    expect(retired.lines.single.line.say, '手改2');
    expect(script.pages[1]!.holdMs, 1002, reason: '用户给这个位置定的停留留在原位');
    final File file = ownManifest(key);
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      file,
    ))!;
    expect(soundsOf(file, manifest), <String>['0 p0b0 声1', '2 p2b0 声3']);
    expect(await cuesOf(key), hasLength(2));

    // 重新标注这一页：新台词进来，旧的仍留着备查。
    script.mergeAiPage(1, <MangaScriptLine>[
      MangaScriptLine(
        page: 1,
        blocks: const <int>[0],
        speaker: 'B',
        kind: CastLineKind.spoken,
      ),
    ]);
    await scripts().save(key, script);
    script = await scripts().load(key);
    expect(script.pagesAwaitingReannotation, isEmpty);
    expect(
      script.retiredStateOf(script.retired.single),
      MangaRetiredState.reannotated,
    );

    // 之后又在前面插了一页：待重标的位置继续跟着换算。
    page('000.png', 8);
    await scan();
    script = await scripts().load(key);
    expect(script.retired.single.toPage, 2);
    expect(script.lines.map((MangaScriptLine l) => l.lineId), <String>[
      'p1b0',
      'p2b0',
      'p3b0',
    ]);
  });

  test('没有退下来的内容的旧文件照常读，读写一遍不多出键', () {
    final Map<String, Object?> json = MangaAudioScript(
      lines: <MangaScriptLine>[
        MangaScriptLine(
          page: 0,
          blocks: const <int>[0],
          speaker: 'A',
          kind: CastLineKind.spoken,
        ),
      ],
    ).toJson();
    expect(json.containsKey('retired'), isFalse);
    expect(MangaAudioScript.fromJson(json).retired, isEmpty);
    final Map<String, Object?> manifest = MangaRenderManifest(
      pageCount: 1,
      lines: <MangaRenderedLine>[],
    ).toJson();
    expect(manifest.containsKey('retired'), isFalse);
    expect(MangaRenderManifest.fromJson(manifest)!.retired, isEmpty);
  });

  test('在任何一步断电，重启后都接着做完，结果与一次做完相同', () async {
    // 先数出一次完整的更新有多少步。
    final List<String> steps = <String>[];
    Future<List<String>> updateOnce({int? cutAt}) async {
      await produce(seeds: <int>[1, 2, 3, 4]);
      final String key = (await book()).bookKey;
      await AudiobookRepository(
        db,
      ).updatePositionMs(bookKey: key, positionMs: 2400);
      int n = 0;
      MangaAudioPageUpdates.debugOnStep = (String step) async {
        if (cutAt == null) steps.add(step);
        if (cutAt != null && n++ >= cutAt) throw const _PowerCut();
      };
      // 前面插一页（后面整串顺移）、第 2 页没了、第 4 页同名换图。
      page('005.png', 3);
      page('004.png', 9);
      page('003.png', 7);
      page('002.png', 1);
      page('001.png', 6);
      // 断在换目录之前时这一卷记成失败，不看这一轮的结论。
      await SourceLibraryScanner(
        db,
        host: _ScanHost(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
      ).scan((await db.getMediaSourceById(source))!);
      MangaAudioPageUpdates.debugOnStep = null;
      MangaAudioPageUpdates.debugForgetPending();
      // 重启：先接着做完，再扫一遍（目录没换成的那种由扫描重来）。
      await MangaAudioPageUpdates.settleAll(db);
      expect(MangaAudioPageUpdates.isBlocked(key), isFalse);
      await scan();

      final MangaAudioScript script = await scripts().load(key);
      final File file = ownManifest(key);
      final MangaRenderManifest manifest = (await MangaRenderManifest.load(
        file,
      ))!;
      final List<String> state = <String>[
        for (final MangaScriptLine l in script.lines) '${l.lineId} ${l.say}',
        for (final MangaRetiredPage r in script.retired)
          'retired ${r.fromPage}->${r.toPage} ${r.lines.single.text}',
        ...soundsOf(file, manifest),
        for (final MangaRetiredAudio r in manifest.retired)
          'retired ${r.fromPage} ${File(p.join(file.parent.path, r.file)).readAsStringSync()}',
        ...await cuesOf(key),
        '${await AudiobookRepository(db).readPositionMs(key)}',
        ...(await voicing().load(key)).entries.keys,
        '${(await ledgers().load(key)).failedPages}',
      ];
      final List<String> leftovers = <String>[
        for (final FileSystemEntity e in file.parent.listSync(recursive: true))
          if (e is Directory && p.basename(e.path) == '_moving') e.path,
        for (final FileSystemEntity e in area(
          EngineStorageArea.ttsCast,
        ).listSync())
          if (e is Directory) e.path,
      ];
      expect(leftovers, isEmpty);
      return state;
    }

    Future<void> reset() async {
      MangaAudioPageUpdates.debugForgetPending();
      for (final EpubBookRow row in await db.getAllEpubBooks()) {
        await db.deleteEpubBook(row.bookKey);
      }
      await db.customStatement('DELETE FROM source_entries');
      await db.customStatement('DELETE FROM audio_cues');
      await db.customStatement('DELETE FROM audiobooks');
      for (final String dir in <String>[
        'lib/Vol 1',
        'books',
        'tts_cast',
        'manga_audio',
      ]) {
        final Directory d = Directory(p.join(tmp.path, dir));
        if (d.existsSync()) d.deleteSync(recursive: true);
      }
    }

    final List<String> whole = await updateOnce();
    expect(
      whole,
      containsAll(<String>['retired 1->null 手改2', 'retired 3->3 字4']),
    );
    expect(steps.where((String s) => s == 'move').length, greaterThan(3));
    for (int cut = 0; cut < steps.length; cut++) {
      await reset();
      expect(
        await updateOnce(cutAt: cut),
        whole,
        reason: '断在第 $cut 步（${steps[cut]}）之后',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('正在标注 / 生成的卷这一轮不更新、不报失败，忙完下一轮照常更新', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2]);
    final String key = row.bookKey;
    page('003.png', 3);
    gate.busy = 'annotating';
    await scan();
    expect((await book()).chapterCount, 2);
    expect((await scripts().load(key)).lines, hasLength(2));

    gate.busy = null;
    await scan();
    expect((await book()).chapterCount, 3);
    expect((await MangaRenderManifest.load(ownManifest(key)))!.pageCount, 3);
  });

  test('换页期间这一卷算忙着；拿着换页前读出来的稿子存不回去', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2]);
    final String key = row.bookKey;
    final MangaAudioScript old = await scripts().load(key);
    final List<bool> blocked = <bool>[];
    MangaAudioPageUpdates.debugOnStep = (String _) async {
      blocked.add(MangaAudioPageUpdates.isBlocked(key));
      // 这时存进去的会被换好页号的那份盖掉：宁可拒绝，也不悄悄丢。
      expect(await scripts().saveIfCurrent(key, old), isFalse);
    };
    page('000.png', 5);
    await scan();
    expect(blocked, isNotEmpty);
    expect(blocked, everyElement(isTrue));
    expect(MangaAudioPageUpdates.isBlocked(key), isFalse);
    expect(await scripts().saveIfCurrent(key, old), isFalse);
    await expectLater(
      scripts().save(key, old),
      throwsA(isA<MangaAudioScriptRelocatedException>()),
    );
    expect(
      (await scripts().load(key)).lines.map((MangaScriptLine l) => l.lineId),
      <String>['p1b0', 'p2b0'],
    );
  });

  test('外部导入的清单所在的盘没接上：别的照常换，盘接回来后几次更新一起补上', () async {
    final Directory drive = Directory(p.join(tmp.path, 'drive'))..createSync();
    final File external = File(p.join(drive.path, 'manifest.json'));
    final EpubBookRow row = await produce(
      seeds: <int>[1, 2, 3],
      manifestFile: external,
    );
    final String key = row.bookKey;
    final Directory away = Directory('${drive.path}-away');
    drive.renameSync(away.path);

    page('000.png', 5);
    await scan();
    expect((await scripts().load(key)).lines.first.lineId, 'p1b0');
    expect(
      MangaAudioPageUpdates.isBlocked(key),
      isFalse,
      reason: '盘不在，不挡这一卷的标注与生成',
    );
    // 期间又删了一页，而且重启过。
    imageFile('002.png').deleteSync();
    await scan();
    MangaAudioPageUpdates.debugForgetPending();
    await MangaAudioPageUpdates.settleAll(db);

    away.renameSync(drive.path);
    expect(MangaAudioPageUpdates.isBlocked(key), isTrue);
    expect(await MangaAudioPageUpdates.settle(db, key), isTrue);
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      external,
    ))!;
    expect(manifest.pageCount, 3);
    expect(soundsOf(external, manifest), <String>['1 p1b0 声1', '2 p2b0 声3']);
    expect(await cuesOf(key), <String>[
      'manga-page-1 字1 声1',
      'manga-page-2 字3 声3',
    ]);
    expect(MangaAudioPageUpdates.isBlocked(key), isFalse);
  });

  test('外部清单里用户自己起的文件名不改，编号也不改，只换页号', () {
    final MangaManifestRelocation r = relocateMangaManifest(
      MangaRenderManifest(
        pageCount: 2,
        lines: <MangaRenderedLine>[
          for (int i = 0; i < 2; i++)
            MangaRenderedLine(
              lineId: 'cut-$i',
              page: i,
              blocks: const <int>[0],
              speaker: '',
              kind: CastLineKind.spoken,
              beatMs: 0,
              file: 'voices/$i.wav',
              durationMs: 10,
              text: '',
            ),
        ],
      ),
      MangaAudioPageChange(
        id: 'u',
        pages: MangaPageRelocation(
          newIndexOfOld: <int?>[1, null],
          matches: <MangaPageMatch>[MangaPageMatch.same, MangaPageMatch.gone],
          newPageCount: 2,
        ),
        oldOcrSignature: 'a',
        newOcrSignature: 'b',
        retiredPageBlocks: const <int, List<String>>{},
      ),
      ownsDirectory: false,
    );
    expect(r.moves, isEmpty);
    expect(
      (r.manifest.lines.single.lineId, r.manifest.lines.single.page),
      ('cut-0', 1),
    );
    expect(r.manifest.retired.single.file, 'voices/1.wav');
  });
}

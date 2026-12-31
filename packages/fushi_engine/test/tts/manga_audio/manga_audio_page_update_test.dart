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
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_runner.dart'
    show resetStaleMangaScript;
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_relocation.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_registration.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_renderer.dart'
    show isMangaRendererFileName;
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
  MangaRetiredStore retiredStore() => MangaRetiredStore(
    root: area(EngineStorageArea.ttsCast),
    audioRoot: area(EngineStorageArea.mangaAudio),
  );
  Future<MangaRetiredContent> retiredOf(String key) => retiredStore().load(key);

  /// 退下来的声音：「原来第几页 文件里的声音」。
  Future<List<String>> retiredSounds(String key) async => <String>[
    for (final MangaRetiredAudio a in (await retiredOf(key)).audio)
      '${a.fromPage} ${File(p.join(retiredStore().audioDirectoryFor(key).path, a.file)).readAsStringSync()}',
  ];

  Future<bool> owesExternal(String key) async =>
      MangaAudioPageUpdates.owesExternal(
        key,
        (await db.getAudiobookByBookKey(key))?.alignmentPath,
      );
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
    expect((await retiredOf(key)).pages, isEmpty);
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
    final MangaRetiredPage retired = (await retiredOf(key)).pages.single;
    expect((retired.fromPage, retired.toPage), (1, null));
    expect(
      MangaRetiredContent.stateOf(retired, script.annotatedPages),
      MangaRetiredState.pageDeleted,
    );
    expect(retired.userEditedLines, 1);
    expect(retired.lines.single.line.say, '手改2');
    expect(retired.lines.single.text, '手改2');
    expect(retired.directive!.holdMs, 1002, reason: '用户给那一页定的停留也留着');

    final File file = ownManifest(key);
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      file,
    ))!;
    expect(soundsOf(file, manifest), <String>['0 p0b0 声1', '1 p1b0 声3']);
    expect((await retiredOf(key)).audio.single.key, retired.key);
    expect(await retiredSounds(key), <String>['1 声2']);
    expect(
      <String>[
        for (final FileSystemEntity e in file.parent.listSync())
          p.basename(e.path),
      ],
      unorderedEquals(<String>['manifest.json', 'p0b0.m4a', 'p1b0.m4a']),
      reason: '成品目录里不留退下来的声音',
    );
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
    expect((await retiredOf(key)).pagesAwaiting(script.annotatedPages), <int>[
      1,
    ]);
    final MangaRetiredPage retired = (await retiredOf(key)).pages.single;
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
    final MangaRetiredContent left = await retiredOf(key);
    expect(left.pagesAwaiting(script.annotatedPages), isEmpty);
    expect(
      MangaRetiredContent.stateOf(left.pages.single, script.annotatedPages),
      MangaRetiredState.reannotated,
    );

    // 之后又在前面插了一页：待重标的位置继续跟着换算。
    page('000.png', 8);
    await scan();
    script = await scripts().load(key);
    expect((await retiredOf(key)).pages.single.toPage, 2);
    expect(script.lines.map((MangaScriptLine l) => l.lineId), <String>[
      'p1b0',
      'p2b0',
      'p3b0',
    ]);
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
        for (final MangaRetiredPage r in (await retiredOf(key)).pages)
          'retired ${r.fromPage}->${r.toPage} ${r.lines.single.text}',
        ...soundsOf(file, manifest),
        for (final String sound in await retiredSounds(key)) 'retired $sound',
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

  test('几张一模一样的隔页：前面删一页、后面全部改名，仍按顺序对应，不互相顶替', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 9, 9, 2, 9]);
    final String key = row.bookKey;
    final MangaAudioScript script = await scripts().load(key);
    for (int i = 0; i < script.lines.length; i++) {
      script.lines[i] = script.lines[i].copyWith(say: 'L$i');
    }
    await scripts().save(key, script);
    // 第 1 页删掉，后面的文件顺次改名：002.png 前后都是隔页，同名同内容却不是同一页。
    page('001.png', 9);
    page('002.png', 9);
    page('003.png', 2);
    page('004.png', 9);
    imageFile('005.png').deleteSync();
    await scan();
    expect(
      (await scripts().load(key)).lines.map((MangaScriptLine l) => l.say),
      <String>['L1', 'L2', 'L3', 'L4'],
    );
    expect((await retiredOf(key)).pages.single.fromPage, 0);
  });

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

    expect(await owesExternal(key), isTrue);
    // 欠着的只是那份清单：台词照样能改，补做时也不能拿旧快照盖回去。
    final MangaAudioScript edited = await scripts().load(key);
    edited.lines[0] = edited.lines[0].copyWith(
      say: 'USER-EDIT',
      source: TtsCastSource.user,
    );
    expect(await scripts().saveIfCurrent(key, edited), isTrue);
    away.renameSync(drive.path);
    expect(await MangaAudioPageUpdates.settle(db, key), isTrue);
    expect(await owesExternal(key), isFalse);
    expect((await scripts().load(key)).lines.first.say, 'USER-EDIT');
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      external,
    ))!;
    expect(manifest.pageCount, 3);
    expect(soundsOf(external, manifest), <String>['1 p1b0 声1', '2 p2b0 声3']);
    expect(await cuesOf(key), <String>[
      'manga-page-1 字1 声1',
      'manga-page-2 字3 声3',
    ]);
    expect(await retiredSounds(key), <String>['2 声2']);
  });

  /// 登记着外部清单、已经欠着一次换页（盘接回来了）的一卷。
  Future<(String, File)> owing() async {
    final Directory drive = Directory(p.join(tmp.path, 'drive'))..createSync();
    final File external = File(p.join(drive.path, 'manifest.json'));
    final EpubBookRow row = await produce(
      seeds: <int>[1, 2, 3],
      manifestFile: external,
    );
    final Directory away = Directory('${drive.path}-away');
    drive.renameSync(away.path);
    page('000.png', 5);
    imageFile('002.png').deleteSync();
    await scan();
    away.renameSync(drive.path);
    return (row.bookKey, external);
  }

  test('外部目录写不进去：只有那份清单欠着，演出稿照用；能写了再补上', () async {
    final (String key, File external) = await owing();
    // 占着清单的临时文件名，换清单那一步就写不进去（只读目录、断在中途是同一条路）。
    final Directory wall = Directory('${external.path}.tmp')..createSync();
    final String before = external.readAsStringSync();
    expect(await MangaAudioPageUpdates.settle(db, key), isTrue);
    expect(await MangaAudioPageUpdates.settle(db, key), isTrue);
    expect(MangaAudioPageUpdates.isBlocked(key), isFalse);
    expect(await owesExternal(key), isTrue);
    expect(external.readAsStringSync(), before, reason: '清单还是完整的旧版');
    final MangaAudioScript script = await scripts().load(key);
    expect(await scripts().saveIfCurrent(key, script), isTrue);

    wall.deleteSync();
    expect(await MangaAudioPageUpdates.settle(db, key), isTrue);
    expect(await owesExternal(key), isFalse);
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      external,
    ))!;
    expect(soundsOf(external, manifest), <String>['1 p1b0 声1', '2 p2b0 声3']);
    expect(await retiredSounds(key), <String>['1 声2']);
  });

  test('外部清单补到任何一步断电，重启后结果都一样', () async {
    Future<(List<String>, List<String>)> run(int? cutAt) async {
      final (String key, File external) = await owing();
      await AudiobookRepository(
        db,
      ).updatePositionMs(bookKey: key, positionMs: 2400);
      final List<String> steps = <String>[];
      MangaAudioPageUpdates.debugOnStep = (String step) async {
        steps.add(step);
        if (cutAt != null && steps.length > cutAt) throw const _PowerCut();
      };
      await MangaAudioPageUpdates.settle(db, key);
      MangaAudioPageUpdates.debugOnStep = null;
      MangaAudioPageUpdates.debugForgetPending();
      await MangaAudioPageUpdates.settleAll(db);
      expect(await owesExternal(key), isFalse);
      final MangaRenderManifest manifest = (await MangaRenderManifest.load(
        external,
      ))!;
      final List<String> state = <String>[
        ...soundsOf(external, manifest),
        ...await retiredSounds(key),
        ...await cuesOf(key),
        '${await AudiobookRepository(db).readPositionMs(key)}',
        for (final FileSystemEntity e in external.parent.listSync())
          p.basename(e.path),
      ];
      for (final EpubBookRow row in await db.getAllEpubBooks()) {
        await db.deleteEpubBook(row.bookKey);
      }
      await db.customStatement('DELETE FROM source_entries');
      await db.customStatement('DELETE FROM audio_cues');
      await db.customStatement('DELETE FROM audiobooks');
      MangaAudioPageUpdates.debugForgetPending();
      for (final String dir in <String>[
        'lib/Vol 1',
        'books',
        'tts_cast',
        'manga_audio',
        'drive',
      ]) {
        final Directory d = Directory(p.join(tmp.path, dir));
        if (d.existsSync()) d.deleteSync(recursive: true);
      }
      return (state, steps);
    }

    final (List<String> whole, List<String> steps) = await run(null);
    expect(whole, contains('1400'));
    expect(steps, contains('external-replaced'));
    for (int cut = 0; cut < steps.length; cut++) {
      expect((await run(cut)).$1, whole, reason: '断在 $cut（${steps[cut]}）');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('欠着的那份外部清单不是现在登记的：不动它；换回来再补', () async {
    final (String key, File external) = await owing();
    final String before = external.readAsStringSync();
    await AudiobookRepository(db).replaceAlignment(
      bookKey: key,
      format: kMangaAlignmentFormat,
      path: rootRegistry.toStored(ownManifest(key).absolute.path),
    );
    expect(await MangaAudioPageUpdates.settle(db, key), isTrue);
    expect(external.readAsStringSync(), before);
    // 又登记回来（撤销）：账还在，照样补。
    await AudiobookRepository(db).replaceAlignment(
      bookKey: key,
      format: kMangaAlignmentFormat,
      path: rootRegistry.toStored(external.absolute.path),
    );
    expect(await owesExternal(key), isTrue);
    expect(await MangaAudioPageUpdates.settle(db, key), isTrue);
    expect(await owesExternal(key), isFalse);
    expect((await MangaRenderManifest.load(external))!.pageCount, 3);
  });

  test('外部目录里碰巧同名的无关音频不覆盖、不删', () async {
    final Directory drive = Directory(p.join(tmp.path, 'drive'))..createSync();
    final File external = File(p.join(drive.path, 'manifest.json'));
    await produce(seeds: <int>[1, 2], manifestFile: external);
    final File mine = File(p.join(drive.path, 'p2b0.m4a'))
      ..writeAsStringSync('用户自己的');
    page('000.png', 5);
    await scan();
    expect(mine.readAsStringSync(), '用户自己的');
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      external,
    ))!;
    expect(soundsOf(external, manifest), <String>['1 p1b0 声1', '2 p2b0 声2']);
    for (final MangaRenderedLine l in manifest.lines) {
      expect(
        isMangaRendererFileName(l.file, <String>{l.lineId}),
        isTrue,
        reason: '${l.file} 之后还得认得出是 app 写的',
      );
    }
  });

  test('拷贝落位拷到一半被杀：还原回旧目录后产物不动，下一轮扫描再更新', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3]);
    final String key = row.bookKey;
    final Directory live = Directory(
      rootRegistry.localPathOrEmpty(row.extractDir),
    );
    final String oldJson = jsonOf(row).readAsStringSync();
    // 新版本备好、日志写下，落位走「拷贝 + 删源」，在拷完之前进程没了。
    final Directory staged = Directory(p.join(live.parent.path, '.tmp-1-0'))
      ..createSync();
    final String pages = p.posix.dirname(payloadOf(row).images.first.url);
    page('004.png', 3);
    page('003.png', 2);
    page('002.png', 9);
    for (final String name in <String>[
      '001.png',
      '002.png',
      '003.png',
      '004.png',
    ]) {
      final File to = File(p.join(staged.path, pages, name))
        ..parent.createSync(recursive: true);
      imageFile(name).copySync(to.path);
    }
    File(p.join(staged.path, 'manga.json')).writeAsStringSync(
      jsonEncode(
        mangaPayloadToJson(
          MokuroPayload(
            images: <MokuroImage>[
              for (int i = 1; i <= 4; i++)
                MokuroImage(
                  url: p.posix.join(pages, '00$i.png'),
                  size: const MokuroSize(9, 12),
                  blocks: const <MokuroBlock>[],
                ),
            ],
          ),
        ),
      ),
    );
    final MangaVolumeCarry carry = await carryMangaVolumeState(
      oldDir: live.path,
      stagedDir: staged.path,
    );
    expect(carry.pages.newIndexOfOld, <int>[0, 2, 3]);
    await MangaAudioPageUpdates.guarded<void>(
      db,
      key,
      () => MangaAudioPageUpdates.begin(
        db,
        bookKey: key,
        stagedDir: staged.path,
        carry: carry,
      ),
    );
    live.renameSync('${live.path}.bak-1700000000000');
    live.createSync();
    File(
      p.join(live.path, EpubStorage.kIncompleteMarkerFileName),
    ).writeAsStringSync('');
    // 标记先拷过来了，manga.json 还没有。
    File(
      p.join(staged.path, '.manga-audio-pages'),
    ).copySync(p.join(live.path, '.manga-audio-pages'));

    // 重启：清扫还没跑过。
    MangaAudioPageUpdates.debugForgetPending();
    EpubStorage.debugForgetSwept();
    await MangaAudioPageUpdates.adoptAll();
    expect(MangaAudioPageUpdates.isBlocked(key), isTrue);
    await MangaAudioPageUpdates.settleAll(db);
    expect(jsonOf(row).readAsStringSync(), oldJson, reason: '旧目录还原回来了');
    expect(MangaAudioPageUpdates.isBlocked(key), isFalse);
    expect(
      (await scripts().load(key)).lines.map((MangaScriptLine l) => l.lineId),
      <String>['p0b0', 'p1b0', 'p2b0'],
    );
    expect((await MangaRenderManifest.load(ownManifest(key)))!.pageCount, 3);

    await scan();
    expect(
      (await scripts().load(key)).lines.map((MangaScriptLine l) => l.lineId),
      <String>['p0b0', 'p2b0', 'p3b0'],
    );
  });

  test('半份目录收拾不掉：不下结论，日志留着、这一卷算忙', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2]);
    final String key = row.bookKey;
    MangaAudioPageUpdates.debugOnStep = (String step) async {
      if (step == 'settling') throw const _PowerCut();
    };
    page('000.png', 5);
    await scan();
    MangaAudioPageUpdates.debugOnStep = null;
    // 清扫已经跑过了，半份目录还在。
    final File incomplete = File(
      p.join(
        rootRegistry.localPathOrEmpty(row.extractDir),
        EpubStorage.kIncompleteMarkerFileName,
      ),
    )..writeAsStringSync('');
    await MangaAudioPageUpdates.settleAll(db);
    expect(MangaAudioPageUpdates.isBlocked(key), isTrue);
    expect((await scripts().load(key)).lines.first.lineId, 'p0b0');
    incomplete.deleteSync();
    await MangaAudioPageUpdates.settleAll(db);
    expect(MangaAudioPageUpdates.isBlocked(key), isFalse);
    expect((await scripts().load(key)).lines.first.lineId, 'p1b0');
  });

  test('图换过又换回原样：旧台词（含手改）与声音自动放回去', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3], engine: 'e1');
    final String key = row.bookKey;
    final List<String> cues = await cuesOf(key);
    page('002.png', 7);
    await scan();
    expect((await scripts().load(key)).lines, hasLength(2));

    // 换回来，前面又插了一页。
    page('002.png', 2);
    page('000.png', 8);
    await scan();
    final MangaAudioScript script = await scripts().load(key);
    expect(
      script.lines.map((MangaScriptLine l) => (l.lineId, l.say)),
      <(String, String?)>[('p1b0', null), ('p2b0', '手改2'), ('p3b0', null)],
    );
    expect(script.annotatedPages, <int>{1, 2, 3});
    expect(payloadOf(await book()).images[2].blocks.single.lines, <String>[
      '字2',
    ], reason: '台词锚在当时那一套文字框上');
    final File file = ownManifest(key);
    expect(soundsOf(file, (await MangaRenderManifest.load(file))!), <String>[
      '1 p1b0 声1',
      '2 p2b0 声2',
      '3 p3b0 声3',
    ]);
    expect(await cuesOf(key), hasLength(cues.length));
    final MangaRetiredContent left = await retiredOf(key);
    expect(left.pages, isEmpty);
    expect(left.audio, isEmpty);
    expect(retiredStore().audioDirectoryFor(key).existsSync(), isFalse);
  });

  test('删掉的页又加回来：放回去；那一页的停留也回来', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3]);
    final String key = row.bookKey;
    imageFile('002.png').deleteSync();
    await scan();
    page('002.png', 2);
    await scan();
    final MangaAudioScript script = await scripts().load(key);
    expect(script.lines.map((MangaScriptLine l) => l.say), <String?>[
      null,
      '手改2',
      null,
    ]);
    expect(script.pages[1]!.holdMs, 1002);
    expect(await cuesOf(key), <String>[
      'manga-page-0 字1 声1',
      'manga-page-1 字2 声2',
      'manga-page-2 字3 声3',
    ]);
    expect((await retiredOf(key)).pages, isEmpty);
  });

  test('那个位置已经有新台词：图换回来也不自动放回旧的', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3], engine: 'e1');
    final String key = row.bookKey;
    page('002.png', 7);
    await scan();
    final MangaAudioScript script = await scripts().load(key);
    script.mergeAiPage(1, <MangaScriptLine>[
      MangaScriptLine(
        page: 1,
        blocks: const <int>[0],
        speaker: 'B',
        kind: CastLineKind.spoken,
      ),
    ]);
    await scripts().save(key, script);
    page('002.png', 2);
    await scan();
    expect(
      (await scripts().load(key)).lines.map((MangaScriptLine l) => l.lineId),
      <String>['p0b0', 'p2b0'],
    );
    final MangaRetiredContent kept = await retiredOf(key);
    expect(kept.pages, hasLength(2));
    expect(kept.pages.first.lines.single.line.say, '手改2');
  });

  test('演出稿已经过期（给新图识别过文字）时图换回来：不放回去，重标也清不掉手改', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3]);
    final String key = row.bookKey;
    page('002.png', 7);
    await scan();
    recognize(await book());
    page('002.png', 2);
    await scan();
    final MangaAudioScript script = await scripts().load(key);
    expect(script.linesOnPage(1), isEmpty);
    resetStaleMangaScript(
      script,
      await ledgers().load(key),
      mangaPayloadOcrSignature(payloadOf(await book())),
    );
    final MangaRetiredPage kept = (await retiredOf(key)).pages.single;
    expect(kept.lines.single.line.say, '手改2');
    expect(kept.toPage, 1);
    expect(await retiredSounds(key), <String>['1 声2']);
  });

  /// 两页对调（页数、引擎签名都不变），登记着的外部清单没跟上。
  Future<(String, File, StoredPath)> swapped() async {
    final Directory drive = Directory(p.join(tmp.path, 'drive'))..createSync();
    final File external = File(p.join(drive.path, 'manifest.json'));
    final EpubBookRow row = await produce(
      seeds: <int>[1, 2, 3],
      manifestFile: external,
      engine: 'e1',
    );
    final Directory away = Directory('${drive.path}-away');
    drive.renameSync(away.path);
    page('001.png', 2);
    page('002.png', 1);
    await scan();
    away.renameSync(drive.path);
    return (
      row.bookKey,
      external,
      rootRegistry.toStored(external.absolute.path),
    );
  }

  test('重新导入欠着换页的外部清单：先补账；补不上时旧内容认得出来，欠账不勾销', () async {
    final (String key, File external, StoredPath stored) = await swapped();
    final Directory wall = Directory('${external.path}.tmp')..createSync();
    await MangaAudioPageUpdates.settleForImport(db, key, stored);
    final MangaRenderManifest old = (await MangaRenderManifest.load(external))!;
    expect(MangaAudioPageUpdates.isOutdatedExternal(key, stored, old), isTrue);
    // 用户在同一个路径上放了一份重做的：不是旧内容，也不再照旧账去挪它。
    final MangaRenderManifest redone = MangaRenderManifest.fromJson(
      <String, Object?>{
        ...old.toJson(),
        'lines': <Object?>[
          for (final MangaRenderedLine l in old.lines)
            <String, Object?>{
              ...l.toJson(),
              't': <String>['字2', '字1', '字3'][l.page],
            },
        ],
      },
    )!;
    expect(
      MangaAudioPageUpdates.isOutdatedExternal(key, stored, redone),
      isFalse,
    );
    wall.deleteSync();
    final String original = external.readAsStringSync();
    await redone.save(external);
    final String saved = external.readAsStringSync();
    await MangaAudioPageUpdates.settleForImport(db, key, stored);
    expect(external.readAsStringSync(), saved);
    expect(await owesExternal(key), isTrue);

    external.writeAsStringSync(original);
    await MangaAudioPageUpdates.settleForImport(db, key, stored);
    expect(
      soundsOf(external, (await MangaRenderManifest.load(external))!),
      <String>['0 p0b0 声2', '1 p1b0 声1', '2 p2b0 声3'],
    );
    expect(await owesExternal(key), isFalse);
  });

  test('欠着的外部清单现在没登记，用户重新导入它：清单先换好，登记换回来时 cue 也跟上', () async {
    final (String key, File external, StoredPath stored) = await swapped();
    final AudiobookRepository repo = AudiobookRepository(db);
    Future<void> point(File file) => repo.replaceAlignment(
      bookKey: key,
      format: kMangaAlignmentFormat,
      path: rootRegistry.toStored(file.absolute.path),
    );
    await point(ownManifest(key));
    await MangaAudioPageUpdates.settleForImport(db, key, stored);
    final MangaRenderManifest now = (await MangaRenderManifest.load(external))!;
    expect(soundsOf(external, now), <String>[
      '0 p0b0 声2',
      '1 p1b0 声1',
      '2 p2b0 声3',
    ]);
    expect(MangaAudioPageUpdates.isOutdatedExternal(key, stored, now), isFalse);
    // 没导入成、登记被撤销换了回来：库里还是旧的一组句子。
    await point(external);
    MangaAudioPageUpdates.debugForgetPending();
    await MangaAudioPageUpdates.settleAll(db);
    expect(await owesExternal(key), isFalse);
    expect(await cuesOf(key), <String>[
      '${mangaPageHref(0)} 字2 声2',
      '${mangaPageHref(1)} 字1 声1',
      '${mangaPageHref(2)} 字3 声3',
    ]);
  });

  test('外部清单：页回来时声音放回用户的清单里', () async {
    final Directory drive = Directory(p.join(tmp.path, 'drive'))..createSync();
    final File external = File(p.join(drive.path, 'manifest.json'));
    final EpubBookRow row = await produce(
      seeds: <int>[1, 2, 3],
      manifestFile: external,
    );
    final String key = row.bookKey;
    imageFile('002.png').deleteSync();
    await scan();
    expect(await retiredSounds(key), <String>['1 声2']);
    page('002.png', 2);
    await scan();
    expect(
      soundsOf(external, (await MangaRenderManifest.load(external))!),
      <String>['0 p0b0 声1', '1 p1b0 声2', '2 p2b0 声3'],
    );
    expect((await retiredOf(key)).pages, isEmpty);
  });

  test('外部清单离线期间那一页删了又加回来：接回来后声音还在原位，不留空条目', () async {
    final Directory drive = Directory(p.join(tmp.path, 'drive'))..createSync();
    final File external = File(p.join(drive.path, 'manifest.json'));
    final EpubBookRow row = await produce(
      seeds: <int>[1, 2, 3],
      manifestFile: external,
    );
    final String key = row.bookKey;
    final Directory away = Directory('${drive.path}-away');
    drive.renameSync(away.path);
    imageFile('002.png').deleteSync();
    await scan();
    page('002.png', 2);
    await scan();
    away.renameSync(drive.path);
    expect(await MangaAudioPageUpdates.settle(db, key), isTrue);
    expect(
      soundsOf(external, (await MangaRenderManifest.load(external))!),
      <String>['0 p0b0 声1', '1 p1b0 声2', '2 p2b0 声3'],
    );
    final MangaRetiredContent left = await retiredOf(key);
    expect(left.pages, isEmpty);
    expect(left.audio, isEmpty);
  });

  test('退下来的内容与演出稿、成品目录无关：那两份整份换掉也还在', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2, 3]);
    final String key = row.bookKey;
    page('002.png', 7);
    await scan();
    await scripts().save(key, MangaAudioScript());
    ownManifest(key).parent.deleteSync(recursive: true);
    expect((await retiredOf(key)).pages.single.lines.single.line.say, '手改2');
    expect(await retiredSounds(key), <String>['1 声2']);
    await retiredStore().discard(key, (await retiredOf(key)).pages.single.key);
    expect((await retiredOf(key)).pages, isEmpty);
    expect(retiredStore().audioDirectoryFor(key).existsSync(), isFalse);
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
      ),
      product: MangaAudioProduct.external,
      external: 'x',
    );
    expect(r.renames, isEmpty);
    expect(
      (r.manifest.lines.single.lineId, r.manifest.lines.single.page),
      ('cut-0', 1),
    );
    expect(r.retired.single.file, 'u/external/1.wav');
    expect(r.retiring.single, (from: 'voices/1.wav', to: 'u/external/1.wav'));
  });

  // 只改文字框里的字（`library.ocr.blocks.set`）：页与框都没动，按内容算的签名却变了。
  Future<bool> rewriteText(EpubBookRow row, {required bool commit}) =>
      MangaAudioPageUpdates.guarded(db, row.bookKey, () async {
        final MokuroPayload before = payloadOf(row);
        final Map<String, Object?> json =
            jsonDecode(jsonOf(row).readAsStringSync()) as Map<String, Object?>;
        final Map<String, Object?> block =
            (((json['pages']! as List<Object?>)[0]!
                            as Map<String, Object?>)['blocks']!
                        as List<Object?>)
                    .single!
                as Map<String, Object?>;
        block['lines'] = <String>['改'];
        final String after = jsonEncode(json);
        try {
          await MangaAudioPageUpdates.beginInPlace(
            db,
            bookKey: row.bookKey,
            pageCount: before.images.length,
            oldOcrSignature: mangaPayloadOcrSignature(before),
            newOcrSignature: mangaPayloadOcrSignature(parseMangaJson(after)),
          );
          if (commit) jsonOf(row).writeAsStringSync(after);
        } finally {
          await MangaAudioPageUpdates.finish(db, row.bookKey);
        }
        return commit;
      });

  test('就地改字：演出稿与成品清单的签名跟着换，台词、声音、cue 一句不动', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2]);
    final String key = row.bookKey;
    final List<String> cues = await cuesOf(key);
    final String old = mangaPayloadOcrSignature(payloadOf(row));

    await rewriteText(row, commit: true);

    final String now = mangaPayloadOcrSignature(payloadOf(row));
    expect(now, isNot(old));
    final MangaAudioScript script = await scripts().load(key);
    expect(script.freshness(now), MangaScriptFreshness.upToDate);
    expect(script.lines.map((MangaScriptLine l) => l.lineId), <String>[
      'p0b0',
      'p1b0',
    ]);
    final MangaRenderManifest manifest = (await MangaRenderManifest.load(
      ownManifest(key),
    ))!;
    expect(manifest.engineSignature, now);
    expect(soundsOf(ownManifest(key), manifest), <String>[
      '0 p0b0 声1',
      '1 p1b0 声2',
    ]);
    expect(await cuesOf(key), cues);
    expect((await retiredOf(key)).pages, isEmpty);
  });

  test('就地改字没写成：日志作废，签名还是旧的，这一卷没被卡住', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2]);
    final String old = mangaPayloadOcrSignature(payloadOf(row));
    await rewriteText(row, commit: false);
    expect(
      (await scripts().load(row.bookKey)).freshness(old),
      MangaScriptFreshness.upToDate,
    );
    expect(MangaAudioPageUpdates.isBlocked(row.bookKey), isFalse);
  });

  test('就地改字任何一步断电：重启后照日志做完', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2]);
    final String key = row.bookKey;
    MangaAudioPageUpdates.debugOnStep = (String step) async {
      if (step != 'planned') throw const _PowerCut();
    };
    try {
      await rewriteText(row, commit: true);
    } on _PowerCut {
      // 进程没了。
    }
    MangaAudioPageUpdates.debugOnStep = null;
    MangaAudioPageUpdates.debugForgetPending();
    await MangaAudioPageUpdates.settleAll(db);
    final String now = mangaPayloadOcrSignature(payloadOf(row));
    expect(
      (await scripts().load(key)).freshness(now),
      MangaScriptFreshness.upToDate,
    );
    expect(
      (await MangaRenderManifest.load(ownManifest(key)))!.engineSignature,
      now,
    );
  });

  test('有引擎签名的卷就地改字：签名不变，不写日志', () async {
    final EpubBookRow row = await produce(seeds: <int>[1, 2], engine: 'sig');
    final List<String> steps = <String>[];
    MangaAudioPageUpdates.debugOnStep = (String step) async => steps.add(step);
    await rewriteText(row, commit: true);
    expect(steps, isEmpty);
    expect(
      (await scripts().load(row.bookKey)).freshness('sig'),
      MangaScriptFreshness.upToDate,
    );
  });

  group('外来的文件名', () {
    late File victim;
    setUp(
      () => victim = File(p.join(tmp.path, 'home', 'victim.txt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('mine'),
    );

    for (final String slot in <String>['rename', 'retire', 'restore']) {
      for (final bool absolute in <bool>[true, false]) {
        test('换页日志的 $slot 指到成品目录外（绝对路径 $absolute）：整份作废', () async {
          final EpubBookRow row = await produce(seeds: <int>[1, 2, 3]);
          final String key = row.bookKey;
          MangaAudioPageUpdates.debugOnStep = (String step) async {
            if (step == 'prepared') throw const _PowerCut();
          };
          page('000.png', 9);
          await SourceLibraryScanner(
            db,
            host: _ScanHost(),
            transcribeAudiobook: null,
            requestVideoContentFullHash: () {},
          ).scan((await db.getMediaSourceById(source))!);
          MangaAudioPageUpdates.debugOnStep = null;
          final File journal = area(EngineStorageArea.ttsCast)
              .listSync(recursive: true)
              .whereType<File>()
              .singleWhere((File f) => p.basename(f.path) == 'journal.json');
          final Map<String, Object?> json =
              jsonDecode(journal.readAsStringSync()) as Map<String, Object?>;
          expect(json['state'], 'prepared');
          final Map<String, Object?> audio =
              (json['files']! as Map<String, Object?>)['audio']!
                  as Map<String, Object?>;
          final String out = absolute
              ? victim.path
              : p.relative(victim.path, from: ownManifest(key).parent.path);
          audio[slot] = <Object?>[
            ...audio[slot]! as List<Object?>,
            <String>[out, 'stolen.m4a'],
            <String>['p0b0.m4a', out],
          ];
          journal.writeAsStringSync(jsonEncode(json));
          MangaAudioPageUpdates.debugForgetPending();
          await MangaAudioPageUpdates.settleAll(db);
          expect(victim.readAsStringSync(), 'mine');
          expect(
            File(
              p.join(ownManifest(key).parent.path, 'stolen.m4a'),
            ).existsSync(),
            isFalse,
          );
          expect(journal.existsSync(), isFalse);
          expect(MangaAudioPageUpdates.isBlocked(key), isFalse);
        });
      }
    }

    test('成品清单里的文件名指到目录外：换页时不拷、不删它', () async {
      final EpubBookRow row = await produce(seeds: <int>[1, 2, 3]);
      final File file = ownManifest(row.bookKey);
      final Map<String, Object?> json =
          jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      ((json['lines']! as List<Object?>)[1]! as Map<String, Object?>)['f'] = p
          .relative(victim.path, from: file.parent.path);
      file.writeAsStringSync(jsonEncode(json));
      imageFile('002.png').deleteSync();
      await scan();
      expect(victim.readAsStringSync(), 'mine');
      expect(
        area(EngineStorageArea.mangaAudio)
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.readAsStringSync() == 'mine'),
        isEmpty,
      );
    });

    test('演出稿与账本的提交日志指到别处：整份作废', () async {
      final Directory cast = area(EngineStorageArea.ttsCast);
      await scripts().save('k', MangaAudioScript());
      final File script = scripts().fileFor('k');
      final String before = script.readAsStringSync();
      final File journal = File(
        p.join(
          cast.path,
          script.uri.pathSegments.last.replaceFirst(
            RegExp(r'\..*$'),
            '.manga-annotation.commit',
          ),
        ),
      );
      for (final String out in <String>[
        victim.path,
        p.relative(victim.path, from: cast.path),
      ]) {
        journal.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'version': 1,
            'files': <Object?>[
              <String, Object?>{
                'path': p.basename(script.path),
                'before': base64Encode(utf8.encode(before)),
                'after': base64Encode(utf8.encode('{}')),
              },
              <String, Object?>{
                'path': out,
                'before': base64Encode(utf8.encode('mine')),
              },
            ],
          }),
        );
        await scripts().load('k');
        expect(victim.readAsStringSync(), 'mine');
        expect(script.readAsStringSync(), before);
        expect(journal.existsSync(), isFalse);
      }
    });
  });
}

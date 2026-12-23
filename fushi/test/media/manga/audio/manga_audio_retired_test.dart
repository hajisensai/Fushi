// BUG-6339 app 侧：来源扫描换页时来问的占用口就是 app 的任务表；退下来的旧台词在演出稿页、
// 工作台都看得到，待重标的能直接重标，只有明确点了删除才连声音一起删。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_page_update_gate.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_retired_section.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_retired_service.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_page.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';
import 'package:fushi/src/media/manga/audio/manga_drama_track_service.dart';
import 'package:fushi/src/media/manga/audio/manga_drama_track_tasks.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrLanguage;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_relocation.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_drama_track.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart'
    show TtsRenderFailure;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

const String _key = 'manga';

class _Session implements AudiobookSession {
  final List<String> stopped = <String>[];

  @override
  Future<void> stopIfPlayingAny(Iterable<String> bookKeys) async =>
      stopped.addAll(bookKeys);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SessionHost extends Fake implements AudiobookSessionHost {
  _SessionHost(this.audiobookSession);

  @override
  final AudiobookSession audiobookSession;
}

class _Host implements AudioProductionHost {
  _Host(this.database, this.databaseDirectory, AudiobookSession session)
    : audiobookHost = _SessionHost(session);

  @override
  final FushiDatabase database;

  @override
  final Directory databaseDirectory;

  @override
  final AudiobookSessionHost audiobookHost;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MangaScriptLine _line(
  int page, {
  TtsCastSource source = TtsCastSource.llm,
  String? say,
}) => MangaScriptLine(
  page: page,
  blocks: const <int>[0],
  speaker: 'A',
  kind: CastLineKind.spoken,
  source: source,
  say: say,
);

MangaRenderedLine _rendered(int page, String file) => MangaRenderedLine(
  lineId: 'p${page}b0',
  page: page,
  blocks: const <int>[0],
  speaker: 'A',
  kind: CastLineKind.spoken,
  beatMs: 0,
  file: file,
  durationMs: 1000,
  text: '字',
);

/// 第 2 页图换过（一句手改的旧台词）、原第 4 页被删掉。
final MangaRetiredPage _changed = MangaRetiredPage(
  updateId: 'u1',
  fromPage: 1,
  toPage: 1,
  lines: <MangaRetiredLine>[
    MangaRetiredLine(
      line: _line(1, source: TtsCastSource.user, say: '手改的旧台词'),
      text: '手改的旧台词',
    ),
  ],
);
final MangaRetiredPage _deleted = MangaRetiredPage(
  updateId: 'u1',
  fromPage: 3,
  toPage: null,
  lines: <MangaRetiredLine>[MangaRetiredLine(line: _line(3), text: '删掉的页')],
);

MangaAudioScript _script() => MangaAudioScript(
  lines: <MangaScriptLine>[_line(0)],
  annotatedPages: <int>{0},
);

final MangaRetiredContent _retired = MangaRetiredContent(
  epoch: 'u1',
  pages: <MangaRetiredPage>[_changed, _deleted],
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  group('换页的占用口', () {
    late Directory tmp;
    late FushiDatabase db;
    late _Session session;
    late _Host host;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('manga_retired_');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      session = _Session();
      host = _Host(db, Directory(p.join(tmp.path, 'db')), session);
    });
    tearDown(() async {
      AppMangaAudioVolumeGate.activity = null;
      await db.close();
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('没有绑任务表的 isolate 不忙；绑了就按任务表答，广播剧匹配在跑也算忙', () async {
      const AppMangaAudioVolumeGate gate = AppMangaAudioVolumeGate();
      expect(gate.busyReason(_key), isNull);
      await gate.releaseFiles(_key);
      expect(session.stopped, isEmpty);

      bindMangaAudioPageUpdates(host);
      expect(gate.busyReason(_key), isNull);
      await gate.releaseFiles(_key);
      expect(session.stopped, contains(_key));

      final Completer<MangaDramaOutcome> running =
          Completer<MangaDramaOutcome>();
      final MangaDramaTask task = mangaDramaTrackTasksFor(host).start(
        volume: const MangaDramaVolume(
          bookKey: _key,
          pageCount: 1,
          units: <MangaDramaUnit>[],
          unitSource: MangaDramaUnitSource.ocr,
          ocrSignature: 's',
          language: AsrLanguage.japanese,
        ),
        audioPaths: const <String>['a.mp3'],
        run:
            ({
              required MangaDramaVolume volume,
              required List<String> audioPaths,
              required cancel,
              onProgress,
            }) => running.future,
      );
      expect(gate.busyReason(_key), 'drama');
      expect(gate.busyReason('别的卷'), isNull);
      running.completeError(StateError('stop'));
      await task.finished;
      expect(gate.busyReason(_key), isNull);
    });

    test('换页与手工编辑排同一条队：编辑写完之前不动', () async {
      final Completer<void> editing = Completer<void>();
      final List<String> order = <String>[];
      final Future<void> edit = mangaAudioWriteGate.run(_key, () async {
        await editing.future;
        order.add('edit');
      });
      final Future<void> update = const AppMangaAudioVolumeGate().serialize(
        _key,
        () async => order.add('update'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(order, isEmpty);
      editing.complete();
      await Future.wait(<Future<void>>[edit, update]);
      expect(order, <String>['edit', 'update']);
    });

    test('删除一页旧台词：连同它的声音一起删，演出稿、成品与别的页不动', () async {
      final MangaRetiredStore store = mangaRetiredStoreFor(host);
      await store.save(
        _key,
        MangaRetiredContent(
          epoch: 'u1',
          pages: _retired.pages,
          audio: <MangaRetiredAudio>[
            for (final int from in <int>[1, 3])
              MangaRetiredAudio(
                updateId: 'u1',
                fromPage: from,
                product: MangaAudioProduct.audio,
                row: _rendered(from, 'u1/audio/p${from}b0.m4a').toJson(),
              ),
          ],
        ),
      );
      File audio(int page) => File(
        p.join(store.audioDirectoryFor(_key).path, 'u1/audio/p${page}b0.m4a'),
      );
      for (final int page in <int>[1, 3]) {
        await audio(page).create(recursive: true);
      }
      final File product = File(
        p.join(mangaRenderManifestFile(host, _key).parent.path, 'p0b0.m4a'),
      );
      await product.create(recursive: true);

      await discardMangaRetiredPage(host, _key, _changed);

      final MangaRetiredContent left = await store.load(_key);
      expect(left.pages.map((MangaRetiredPage r) => r.key), <String>[
        _deleted.key,
      ]);
      expect(left.audio.single.key, _deleted.key);
      expect(left.epoch, 'u1');
      expect(audio(1).existsSync(), isFalse);
      expect(audio(3).existsSync(), isTrue);
      expect(product.existsSync(), isTrue);
    });

    test('外部清单还欠着换页：不播、不能按句改；重新导入旧的那份先补账，补不上就拒绝', () async {
      final EnginePaths installed = enginePaths;
      enginePaths = FixedEnginePaths(
        documents: host.databaseDirectory,
        support: host.databaseDirectory,
        temp: tmp,
      );
      addTearDown(() {
        enginePaths = installed;
        MangaAudioPageUpdates.debugForgetPending();
      });
      final File external = File(p.join(tmp.path, 'mine', 'manifest.json'));
      final StoredPath stored = rootRegistry.toStored(external.absolute.path);
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: _key,
          title: 'Vol 1',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(p.join(tmp.path, 'vol')),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
        ),
      );
      final MangaRenderManifest manifest = MangaRenderManifest(
        pageCount: 1,
        lines: <MangaRenderedLine>[_rendered(0, 'p0b0.m4a')],
      );
      await manifest.save(external);
      await File(p.join(external.parent.path, 'p0b0.m4a')).create();
      await registerMangaAudio(
        db,
        bookKey: _key,
        manifestFile: external,
        manifest: manifest,
      );
      expect(await loadMangaAudio(db, _key), isNotNull);
      expect(await mangaLineEditTarget(host, _key), isNotNull);

      final File debt = File(
        p.join(
          mangaAudioScriptStoreFor(host).root.path,
          '${p.basename(mangaRenderManifestFile(host, _key).parent.path)}'
              '.manga-pages',
          'external.json',
        ),
      );
      await debt.create(recursive: true);
      await debt.writeAsString(
        jsonEncode(<String, Object?>{
          'v': 1,
          'book': _key,
          'manifest': stored.encode(),
          'content': mangaExternalContentOf(
            mangaAudioCues(_key, manifest),
            <String>['p0b0.m4a'],
          ),
          'owed': <Object?>[
            <String, Object?>{
              'change': MangaAudioPageChange(
                id: 'u1',
                pages: MangaPageRelocation(
                  newIndexOfOld: <int?>[1],
                  matches: <MangaPageMatch>[MangaPageMatch.same],
                  newPageCount: 2,
                ),
                oldOcrSignature: 'a',
                newOcrSignature: 'b',
              ).toJson(),
              'restored': <String, int>{},
            },
          ],
        }),
      );
      // 盘没接上。
      final Directory away = await external.parent.rename(
        p.join(tmp.path, 'away'),
      );
      await MangaAudioPageUpdates.adoptAll();
      expect(await mangaExternalAudioOwed(db, _key), isTrue);
      expect(await loadMangaAudio(db, _key), isNull);
      expect(mangaVolumeBusyFor(host, _key), isNull, reason: '不挡标注与生成');
      await expectLater(
        mangaLineEditTarget(host, _key),
        throwsA(
          isA<TtsRenderFailure>().having(
            (TtsRenderFailure e) => e.code,
            'code',
            kMangaAudioExternalOwed,
          ),
        ),
      );

      // 盘接回来了却写不进去：同一份旧清单再导一次也不算数，欠账还在。
      await away.rename(external.parent.path);
      final Directory wall = await Directory('${external.path}.tmp').create();
      Future<MangaAudioImportResult> import() =>
          importMangaAudioManifest(db, bookKey: _key, manifestFile: external);
      expect(await import(), MangaAudioImportResult.pagesOutdated);
      await expectLater(
        registerMangaAudio(
          db,
          bookKey: _key,
          manifestFile: external,
          manifest: manifest,
        ),
        throwsStateError,
      );
      expect(await mangaExternalAudioOwed(db, _key), isTrue);
      expect(debt.existsSync(), isTrue);

      // 能写了：导入时先把它换到新页号，再登记。
      await wall.delete();
      expect(await import(), MangaAudioImportResult.imported);
      expect((await loadMangaAudio(db, _key))!.manifest.lines.single.page, 1);
      expect(await mangaExternalAudioOwed(db, _key), isFalse);
      expect(await loadMangaAudio(db, _key), isNotNull);
      expect(debt.existsSync(), isFalse);
    });

    test('全卷都待重标、一句能播的都没有：当成没有可播的成品，不起空会话', () async {
      final File file = mangaRenderManifestFile(host, _key);
      final AudiobookRepository repo = AudiobookRepository(db);
      await repo.ensureAudiobook(_key);
      await repo.replaceAlignment(
        bookKey: _key,
        format: kMangaAlignmentFormat,
        path: rootRegistry.toStored(file.absolute.path),
      );
      await MangaRenderManifest(
        pageCount: 1,
        lines: <MangaRenderedLine>[_rendered(0, 'p0b0.m4a')],
      ).save(file);
      expect(await loadMangaAudio(db, _key), isNotNull);
      await MangaRenderManifest(
        pageCount: 1,
        lines: <MangaRenderedLine>[],
      ).save(file);
      expect(await loadMangaAudio(db, _key), isNull);
    });
  });

  for (final bool glass in <bool>[false, true]) {
    testWidgets('演出稿页的一节（${glass ? 'Apple' : 'MD3'}）：列出每页情形，点开看旧台词，点删除才算删', (
      WidgetTester tester,
    ) async {
      int reannotated = 0;
      final List<bool> discarded = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
            textTheme: Typography.material2021().black,
            glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
            glassDesign: glass,
          ),
          home: FushiGlassScope(
            child: Scaffold(
              body: Builder(
                builder: (BuildContext context) => ListView(
                  children: <Widget>[
                    ...mangaRetiredRows(
                      _retired,
                      annotatedPages: const <int>{0},
                      onReannotate: () => reannotated++,
                      onOpen: (MangaRetiredPage page) async => discarded.add(
                        await showMangaRetiredPageDialog(
                          context,
                          page: page,
                          speakerLabel: (String s) => s,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('图换过，待重标 · 1 句旧台词 · 1 句是你改过的'), findsOneWidget);
      expect(find.text('页已删除，旧台词留着备查 · 1 句旧台词'), findsOneWidget);
      expect(find.text('原第 4 页'), findsOneWidget);

      await tester.tap(find.byKey(kMangaRetiredReannotateKey));
      expect(reannotated, 1);

      await tester.tap(find.byKey(mangaRetiredPageKey(_changed)));
      await tester.pumpAndSettle();
      expect(find.text('手改的旧台词'), findsOneWidget);
      await tester.tap(find.text(t.dialog_close));
      await tester.pumpAndSettle();
      expect(discarded, <bool>[false]);

      await tester.tap(find.byKey(mangaRetiredPageKey(_changed)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.manga_audio_retired_discard));
      await tester.pumpAndSettle();
      expect(discarded, <bool>[false, true]);
    });
  }

  test('工作台：待重标的页数进状态行，停在演出稿一步', () {
    final MangaAudioWorkbenchSnapshot s = mangaAudioWorkbenchSnapshotOf(
      const MokuroPayload(images: <MokuroImage>[]),
      _script(),
      language: 'ja',
      speakers: const <String>['A'],
      stale: false,
      hasAudio: true,
      retired: _retired,
    );
    expect(s.pagesAwaitingReannotation, 1);
    expect(mangaAudioWorkbenchStatusText(s), contains('1 页待重标'));
  });
}

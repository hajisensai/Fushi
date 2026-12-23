// BUG-6339 app 侧：来源扫描换页时来问的占用口就是 app 的任务表；退下来的旧台词在演出稿页、
// 工作台都看得到，待重标的能直接重标，只有明确点了删除才连声音一起删。

import 'dart:async';
import 'dart:io';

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
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_drama_track.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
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
  retired: <MangaRetiredPage>[_changed, _deleted],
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

    test('删除一页旧台词：连同它的声音一起删，别的页与外部音频不动', () async {
      await mangaAudioScriptStoreFor(host).save(_key, _script());
      final File file = mangaRenderManifestFile(host, _key);
      final MangaRenderManifest manifest = MangaRenderManifest(
        pageCount: 3,
        lines: <MangaRenderedLine>[_rendered(0, 'p0b0.m4a')],
        retired: <MangaRetiredAudio>[
          for (final (int from, String name) in <(int, String)>[
            (1, '$kMangaRetiredAudioDirName/u1/p1b0.m4a'),
            (1, '用户自己的.m4a'),
            (3, '$kMangaRetiredAudioDirName/u1/p3b0.m4a'),
          ])
            MangaRetiredAudio(
              updateId: 'u1',
              fromPage: from,
              row: _rendered(from, name).toJson(),
            ),
        ],
      );
      await manifest.save(file);
      File audio(String name) => File(p.join(file.parent.path, name));
      for (final String name in <String>[
        'p0b0.m4a',
        '用户自己的.m4a',
        '$kMangaRetiredAudioDirName/u1/p1b0.m4a',
        '$kMangaRetiredAudioDirName/u1/p3b0.m4a',
      ]) {
        await audio(name).create(recursive: true);
      }

      await discardMangaRetiredPage(host, _key, _changed);

      final MangaAudioScript script = await mangaAudioScriptStoreFor(
        host,
      ).load(_key);
      expect(script.retired.map((MangaRetiredPage r) => r.key), <String>[
        _deleted.key,
      ]);
      expect(script.lines, hasLength(1));
      final MangaRenderManifest after = (await MangaRenderManifest.load(file))!;
      expect(after.lines, hasLength(1));
      expect(after.retired.map((MangaRetiredAudio a) => a.key), <String>[
        _deleted.key,
      ]);
      expect(
        audio('$kMangaRetiredAudioDirName/u1/p1b0.m4a').existsSync(),
        isFalse,
      );
      expect(
        audio('$kMangaRetiredAudioDirName/u1/p3b0.m4a').existsSync(),
        isTrue,
      );
      expect(audio('用户自己的.m4a').existsSync(), isTrue);
      expect(audio('p0b0.m4a').existsSync(), isTrue);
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
        retired: <MangaRetiredAudio>[
          MangaRetiredAudio(
            updateId: 'u1',
            fromPage: 0,
            row: _rendered(
              0,
              '$kMangaRetiredAudioDirName/u1/p0b0.m4a',
            ).toJson(),
          ),
        ],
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
      final MangaAudioScript script = _script();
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
                    MangaAudioRetiredSection(
                      script: script,
                      onReannotate: () => reannotated++,
                      onOpen: (MangaRetiredPage page) async => discarded.add(
                        await showMangaRetiredPageDialog(
                          context,
                          script: script,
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

      await tester.tap(find.byKey(MangaAudioRetiredSection.reannotateKey));
      expect(reannotated, 1);

      await tester.tap(find.byKey(MangaAudioRetiredSection.pageKey(_changed)));
      await tester.pumpAndSettle();
      expect(find.text('手改的旧台词'), findsOneWidget);
      await tester.tap(find.text(t.dialog_close));
      await tester.pumpAndSettle();
      expect(discarded, <bool>[false]);

      await tester.tap(find.byKey(MangaAudioRetiredSection.pageKey(_changed)));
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
    );
    expect(s.pagesAwaitingReannotation, 1);
    expect(mangaAudioWorkbenchStatusText(s), contains('1 页待重标'));
  });
}

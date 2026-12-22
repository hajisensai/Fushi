import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_glossary_selector.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_drift_store.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_work_context_loader.dart';
import 'package:material_ui/material_ui.dart';

import '../../../helpers/fake_video_subtitle.dart';

/// 合集选一份专名表、单集继承 / 覆盖（反馈 6nGZMKyxke）：走真实弹窗与真实库。
void main() {
  for (final bool glass in <bool>[false, true]) {
    testWidgets('${glass ? 'Apple' : 'M3E'}：合集选表 → 单集继承；取消不改', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value<String>('a'),
          title: const Value<String>('A'),
          videoPath: Value<StoredPath?>(rootRegistry.toStored('/v/a.mkv')),
        ),
      );
      Future<int> collection(String name) => db
          .into(db.mediaCollections)
          .insert(MediaCollectionsCompanion.insert(name: name, createdAt: 1));
      final int c = await collection('C');
      final int other = await collection('Other');
      await db
          .into(db.mediaCollectionItems)
          .insert(
            MediaCollectionItemsCompanion.insert(
              collectionId: c,
              mediaType: 'video',
              entryKey: 'a',
            ),
          );
      await SubtitleGlossaryDriftStore(db).save(
        'collection:$other',
        const SubtitleGlossary(
          entries: <SubtitleGlossaryEntry>[SubtitleGlossaryEntry(ja: '唯')],
        ),
      );
      final AppVideoSubtitleService service = AppVideoSubtitleService(
        database: db,
        settings: FakeVideoSubtitleSettings(),
        jobRegistry: VideoRemoteJobRegistry(),
        jobsRoot: () async => Directory.systemTemp,
        mossPort: const ReadyModels(),
        asrModelPort: const ReadyModels(),
      );
      final SubtitleWorkContextLoader loader = SubtitleWorkContextLoader(db);
      final AppVideoSubtitleTarget season = AppVideoSubtitleTarget(
        title: 'C',
        work: (await loader.forCollection(c))!,
        episodes: const <AppVideoSubtitleEpisode>[],
        collectionId: c,
      );
      late BuildContext host;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
            glassDesign: glass,
          ),
          home: FushiGlassScope(
            child: Scaffold(
              body: Builder(
                builder: (BuildContext context) {
                  host = context;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );

      Future<AppVideoSubtitleTarget?> choose(
        AppVideoSubtitleTarget target,
        String option, {
        required String button,
      }) async {
        final Future<AppVideoSubtitleTarget?> result =
            showVideoSubtitleGlossarySelector(
              context: host,
              service: service,
              target: target,
            );
        await tester.pumpAndSettle();
        final Finder row = find.byKey(
          ValueKey<String>('video-subtitle-glossary-select-$option'),
        );
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pump();
        await tester.tap(find.text(button).last);
        await tester.pumpAndSettle();
        return result;
      }

      expect(
        await choose(season, 'collection:$other', button: 'Cancel'),
        isNull,
      );
      expect((await loader.forBook('a'))!.glossaryKey, isNull);

      final AppVideoSubtitleTarget? next = await choose(
        season,
        'collection:$other',
        button: 'Save',
      );
      expect(next!.work.effectiveGlossaryKey, 'collection:$other');
      expect(next.collectionId, c);
      expect(next.key, season.key, reason: '选表不换任务身份');
      expect(
        season.work.effectiveGlossaryKey,
        'collection:$c',
        reason: '已开跑的任务拿着旧目标，不受影响',
      );

      final SubtitleWorkContext inherited = (await loader.forBook('a'))!;
      expect(inherited.effectiveGlossaryKey, 'collection:$other');
      final AppVideoSubtitleTarget? single = await choose(
        AppVideoSubtitleTarget(
          title: 'A',
          work: inherited,
          episodes: const <AppVideoSubtitleEpisode>[],
          bookUid: 'a',
        ),
        'book:a',
        button: 'Save',
      );
      expect(single!.work.effectiveGlossaryKey, 'book:a');
      expect((await loader.forBook('a'))!.effectiveGlossaryKey, 'book:a');
      expect(
        (await loader.forCollection(c))!.effectiveGlossaryKey,
        'collection:$other',
      );
    });
  }

  test('没入库的文件与音乐没有可记选择的身份', () {
    const SubtitleWorkContext work = SubtitleWorkContext(
      workKey: 'folder:x',
      title: 'x',
    );
    expect(
      canSelectVideoSubtitleGlossary(
        const AppVideoSubtitleTarget(
          title: 'x',
          work: work,
          episodes: <AppVideoSubtitleEpisode>[],
          key: 'file:x',
        ),
      ),
      isFalse,
    );
  });
}

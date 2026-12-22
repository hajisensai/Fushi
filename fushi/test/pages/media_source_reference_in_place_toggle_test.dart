// 来源「引用原地」开关（拍板台 1DaVBFXQEIa）：书籍来源的行菜单切换，只改来源行
// configJson 的 `referenceInPlace`；网络来源 / 别的种类（开了也不会引用原件）不给入口。
// Material 与 Apple 两套各跑一遍。
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/media_sources_view.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  Future<int> addSource({
    String kind = 'book',
    String transport = 'local',
    String? configJson,
  }) => db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: 'Library',
      mediaKind: kind,
      transport: Value<String>(transport),
      rootPath: 'D:/Library',
      configJson: Value<String?>(configJson),
      createdAt: 1,
    ),
  );

  Future<void> pumpView(WidgetTester tester, SourceLibraryKind kind) async {
    final AppModel appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
        child: MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(420, 800)),
            child: Scaffold(
              body: SingleChildScrollView(child: MediaSourcesView(kind: kind)),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  Future<void> openMenu(WidgetTester tester, int source) async {
    await tester.tap(find.byKey(ValueKey<String>('media_source_menu_$source')));
    await tester.pumpAndSettle();
  }

  Finder toggleOf(int source) =>
      find.byKey(ValueKey<String>('media_source_reference_in_place_$source'));

  final TargetPlatformVariant platforms = TargetPlatformVariant(
    <TargetPlatform>{TargetPlatform.android, TargetPlatform.iOS},
  );

  testWidgets('book source row menu turns reference-in-place on and off', (
    WidgetTester tester,
  ) async {
    final int source = await addSource();
    await pumpView(tester, SourceLibraryKind.book);

    await openMenu(tester, source);
    expect(
      find.text(t.media_source_reference_in_place_enable),
      findsOneWidget,
      reason: '默认关',
    );
    await tester.tap(toggleOf(source));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    MediaSourceRow row = (await db.getMediaSourceById(source))!;
    expect(sourceReferenceInPlaceFromConfig(row.configJson), isTrue);
    expect(
      sourceReferencesAudioInPlace(
        transport: row.transport,
        configJson: row.configJson,
      ),
      isTrue,
    );

    await openMenu(tester, source);
    expect(
      find.text(t.media_source_reference_in_place_disable),
      findsOneWidget,
    );
    await tester.tap(toggleOf(source));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    row = (await db.getMediaSourceById(source))!;
    expect(sourceReferenceInPlaceFromConfig(row.configJson), isFalse);
    expect(row.configJson, isNull, reason: '关掉时删键，本地来源回到空配置');
  }, variant: platforms);

  testWidgets('OpenList 漫画可切换按需读取且不丢站点设置', (WidgetTester tester) async {
    const String base = 'https://example.org/openlist';
    final int id = await addSource(
      kind: 'manga',
      transport: 'alist',
      configJson: encodeSourceConfig(<String, Object?>{
        'host': 'example.org',
        'baseUrl': base,
      }),
    );
    await pumpView(tester, SourceLibraryKind.manga);
    for (final bool enabled in <bool>[true, false]) {
      await openMenu(tester, id);
      await tester.tap(
        find.byKey(ValueKey<String>('media-source-manga-index-$id')),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      final MediaSourceRow row = (await db.getMediaSourceById(id))!;
      expect(sourceIndexesManga(row.configJson), enabled);
      expect(decodeSourceConfig(row.configJson).string('baseUrl'), base);
    }
  }, variant: platforms);

  testWidgets('no entry where it could not take effect', (
    WidgetTester tester,
  ) async {
    final int remote = await addSource(
      transport: 'webdav',
      configJson: encodeSourceConfig(<String, Object?>{'host': 'nas'}),
    );
    final int bookmarked = await addSource(
      configJson: configWithSourceBookmark(null, 'Ym9va21hcms='),
    );
    await pumpView(tester, SourceLibraryKind.book);

    await openMenu(tester, remote);
    expect(toggleOf(remote), findsNothing, reason: '网络来源的音频不在本机');
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    await openMenu(tester, bookmarked);
    expect(toggleOf(bookmarked), findsNothing, reason: 'iOS 书签来源的访问窗口只撑一次扫描');
  }, variant: platforms);

  testWidgets('manga sources have no audiobook audio to reference', (
    WidgetTester tester,
  ) async {
    final int manga = await addSource(kind: 'manga');
    await pumpView(tester, SourceLibraryKind.manga);

    await openMenu(tester, manga);
    expect(toggleOf(manga), findsNothing);
  }, variant: platforms);
}

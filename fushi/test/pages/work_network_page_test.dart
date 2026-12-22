import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/links/media_link_editor_dialog.dart';
import 'package:fushi/src/media/links/media_link_entries.dart';
import 'package:fushi/src/media/links/work_graph_store.dart';
import 'package:fushi/src/media/links/work_network_viewport.dart';
import 'package:fushi/src/media/links/work_plans.dart';
import 'package:fushi/src/pages/implementations/work_network_page.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../media/links/work_links_test_seed.dart';

/// 关系网页（AI 库管家 spec §4.4）：节点 / 边 / 建议态渲染、焦点驱动的确认与打开、
/// 空态、窄屏与宽屏不溢出。交互一律经焦点遍历 + Enter，不点坐标。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    WorkGraphStore.debounce = Duration.zero;
  });

  tearDown(() async {
    WorkGraphStore.debounce = const Duration(milliseconds: 400);
    await db.close();
  });

  Future<void> pumpPage(
    WidgetTester tester,
    MediaLinkEndpoint endpoint, {
    Size size = const Size(1400, 900),
    List<MediaLinkEntry>? opened,
    Future<int> Function()? onInfer,
    ThemeData? theme,
    double textScale = 1,
    bool focusRoot = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final Widget page = WorkNetworkPage(
      database: db,
      endpoint: endpoint,
      onOpen: (MediaLinkEntry e) => opened?.add(e),
      onInfer: onInfer,
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: theme,
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            // 与 app 一致：焦点根在 Navigator 之外，恒定挂载、按开关生效。
            child: FushiFocusRoot(enabled: focusRoot, child: child!),
          ),
          home: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 主焦点是否落在 [target] 子树里。
  bool focusedWithin(Finder target) {
    final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) return false;
    for (final Element e in target.evaluate()) {
      if (identical(focused, e)) return true;
      bool hit = false;
      focused.visitAncestorElements((Element a) {
        if (identical(a, e)) {
          hit = true;
          return false;
        }
        return true;
      });
      if (hit) return true;
    }
    return false;
  }

  /// 按 Tab 走焦点直到落进 [target]（最多 [limit] 步）。
  Future<void> tabTo(
    WidgetTester tester,
    Finder target, {
    int limit = 60,
  }) async {
    for (int i = 0; i < limit; i++) {
      if (focusedWithin(target)) return;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    fail('Tab $limit 步内没走到 $target');
  }

  Finder node(String id) =>
      find.byKey(ValueKey<String>('work-network-node-$id'));

  testWidgets('节点按媒体分组画出（合集折叠、卫星、建议态），边带关系标签，图例列出分组与关系', (
    WidgetTester tester,
  ) async {
    final WorkLinksSeed seed = (await tester.runAsync(
      () => WorkLinksSeed.create(db),
    ))!;
    await pumpPage(tester, seed.anime);

    final String animeId =
        'video_collection-${collectionTagEntryKey(seed.animeId)}';
    for (final String id in <String>[
      'series-${seed.novelSeriesId}',
      'book-m1',
      animeId,
      'music_track-t1',
      'game-g',
    ]) {
      expect(node(id), findsOneWidget, reason: id);
    }
    expect(find.text('某小说 2'), findsNothing, reason: '同一合集的各卷折成一个节点');
    expect(
      find.byKey(const ValueKey<String>('work-network-edges')),
      findsOneWidget,
    );
    expect(
      find.byKey(
        ValueKey<String>(
          'work-network-edge-series-${seed.novelSeriesId}-adaptation-$animeId',
        ),
      ),
      findsOneWidget,
      reason: '第 1 卷 → 动画的改编边折到合集节点上',
    );
    expect(find.text(t.music_theme_song_role_op), findsOneWidget);
    for (final WorkMediaGroup g in <WorkMediaGroup>[
      WorkMediaGroup.novel,
      WorkMediaGroup.manga,
      WorkMediaGroup.anime,
      WorkMediaGroup.game,
      WorkMediaGroup.music,
    ]) {
      final Finder panel = find.byKey(
        ValueKey<String>('work-network-group-${g.name}'),
      );
      expect(panel, findsOneWidget, reason: g.name);
      expect(
        find.descendant(
          of: panel,
          matching: find.text('${workMediaGroupLabel(g)} · 1'),
        ),
        findsOneWidget,
      );
    }
    final Finder legend = find.byKey(
      const ValueKey<String>('work-network-legend'),
    );
    for (final String label in <String>[
      '小说',
      '漫画',
      '动画',
      '游戏',
      '音乐',
      t.media_link_relation_adaptation,
      t.media_link_relation_same_work,
      t.media_link_relation_theme_song,
      t.media_link_suggestions_title,
    ]) {
      expect(
        find.descendant(of: legend, matching: find.text(label)),
        findsOneWidget,
        reason: '图例：$label',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('建议边：焦点走到「确认」按 Enter，连接写成已确认', (WidgetTester tester) async {
    final WorkLinksSeed seed = (await tester.runAsync(
      () => WorkLinksSeed.create(db),
    ))!;
    await pumpPage(tester, seed.anime);

    final String animeId =
        'video_collection-${collectionTagEntryKey(seed.animeId)}';
    final Finder confirm = find.byKey(
      ValueKey<String>('work-network-confirm-game-g-$animeId'),
    );
    expect(confirm, findsOneWidget);
    await tabTo(tester, confirm);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    final MediaLinkRow row = (await tester.runAsync<MediaLinkRow?>(
      () => db.mediaLinkById(
        mediaLinkIdFor(
          MediaLinkRelation.sameWork,
          seed.anime,
          WorkLinksSeed.game,
        ),
      ),
    ))!;
    expect(mediaLinkStateOf(row), MediaLinkState.confirmed);
    await tester.pumpAndSettle();
    expect(confirm, findsNothing, reason: '确认后不再是建议边');
    expect(node('game-g'), findsOneWidget, reason: '游戏转成作品成员');
  });

  testWidgets('建议边：「不相关」写墓碑，节点消失', (WidgetTester tester) async {
    final WorkLinksSeed seed = (await tester.runAsync(
      () => WorkLinksSeed.create(db),
    ))!;
    await pumpPage(tester, seed.anime);
    final String animeId =
        'video_collection-${collectionTagEntryKey(seed.animeId)}';
    final Finder reject = find.byKey(
      ValueKey<String>('work-network-reject-game-g-$animeId'),
    );
    await tabTo(tester, reject);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    expect(node('game-g'), findsNothing);
  });

  testWidgets('节点可聚焦，Enter 经 onOpen 打开对应条目（合集节点开代表卷）', (
    WidgetTester tester,
  ) async {
    final WorkLinksSeed seed = (await tester.runAsync(
      () => WorkLinksSeed.create(db),
    ))!;
    final List<MediaLinkEntry> opened = <MediaLinkEntry>[];
    await pumpPage(tester, seed.anime, opened: opened);

    await tabTo(tester, node('series-${seed.novelSeriesId}'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(opened.single.endpoint, WorkLinksSeed.vol1);
    expect(opened.single.title, '某小说系列');
  });

  testWidgets('空态：只有自己一个节点时给说明与查找 / 手动添加入口', (WidgetTester tester) async {
    int inferred = 0;
    await pumpPage(tester, (
      kind: MediaLinkKind.game,
      key: 'lonely',
    ), onInfer: () async => ++inferred);
    expect(
      find.byKey(const ValueKey<String>('work-network-empty')),
      findsOneWidget,
    );
    expect(find.text(t.media_link_network_empty), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('work-network-add')),
      findsOneWidget,
    );
    final Finder infer = find.byKey(
      const ValueKey<String>('work-network-infer'),
    );
    await tabTo(tester, infer);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inferred, 1);
  });

  testWidgets('顶栏常驻「添加相关条目」与「查找相关作品」：节点多时也在，Enter 打开 / 触发', (
    WidgetTester tester,
  ) async {
    final WorkLinksSeed seed = (await tester.runAsync(
      () => WorkLinksSeed.create(db),
    ))!;
    int inferred = 0;
    await pumpPage(tester, seed.anime, onInfer: () async => ++inferred);
    expect(
      find.byKey(const ValueKey<String>('work-network-empty')),
      findsNothing,
    );
    final Finder infer = find.byKey(
      const ValueKey<String>('work-network-action-infer'),
    );
    final Finder add = find.byKey(
      const ValueKey<String>('work-network-action-add'),
    );
    expect(add, findsOneWidget);
    expect(infer, findsOneWidget);

    await tabTo(tester, infer);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inferred, 1);

    await tabTo(tester, add);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(MediaLinkEditorDialog), findsOneWidget);
    // 关系里有续作 / 外传（任意本机条目都能连成系列）。
    expect(find.text(t.media_link_relation_sequel), findsOneWidget);
    expect(find.text(t.media_link_relation_side_story), findsOneWidget);
  });

  testWidgets('系列：刮削的相关作品画出来，未入库的标「未入库」，边标续作', (WidgetTester tester) async {
    final WorkLinksSeed seed = (await tester.runAsync(
      () => WorkLinksSeed.create(db),
    ))!;
    await tester.runAsync(
      () => db.replaceSourceCollectionRelations(
        seed.animeId,
        'anidb',
        <CollectionRelationsCompanion>[
          CollectionRelationsCompanion.insert(
            collectionId: Value<int?>(seed.animeId),
            relationType: 'sequel',
            source: 'anidb',
            subjectId: '9001',
            title: '某动画 第二季',
          ),
        ],
      ),
    );
    await pumpPage(tester, seed.anime);
    expect(node('web-anidb-9001'), findsOneWidget);
    expect(find.text('某动画 第二季'), findsOneWidget);
    expect(
      find.text('${workMediaGroupLabel(WorkMediaGroup.anime)} · 2'),
      findsOneWidget,
      reason: '相关作品归进动画分组',
    );
    final String animeId =
        'video_collection-${collectionTagEntryKey(seed.animeId)}';
    expect(
      find.byKey(
        ValueKey<String>(
          'work-network-edge-$animeId-series_sequel-web-anidb-9001',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.text(t.media_link_relation_sequel),
      findsNWidgets(2),
      reason: '边标签 + 图例',
    );
    expect(tester.takeException(), isNull);
  });

  WorkNetworkViewController viewOf(WidgetTester tester) => tester
      .state<WorkNetworkViewportState>(find.byType(WorkNetworkViewport))
      .controller;

  Finder viewer() => find.byKey(const ValueKey<String>('work-network-viewer'));

  /// 动画节点连着 [count] 部未入库的剧场版。
  Future<WorkLinksSeed> seedWithMovies(WidgetTester tester, int count) async {
    final WorkLinksSeed seed = (await tester.runAsync(
      () => WorkLinksSeed.create(db),
    ))!;
    await tester.runAsync(
      () => db.replaceSourceCollectionRelations(
        seed.animeId,
        'anidb',
        <CollectionRelationsCompanion>[
          for (int i = 0; i < count; i++)
            CollectionRelationsCompanion.insert(
              collectionId: Value<int?>(seed.animeId),
              relationType: 'movie',
              source: 'anidb',
              subjectId: '${9000 + i}',
              title: '剧场版 $i',
            ),
        ],
      ),
    );
    return seed;
  }

  for (final Size size in <Size>[
    const Size(360, 640),
    const Size(780, 360),
    const Size(1600, 1000),
  ]) {
    testWidgets('${size.width.toInt()}×${size.height.toInt()}：首屏看见整张图、贴着画布顶边', (
      WidgetTester tester,
    ) async {
      final WorkLinksSeed seed = await seedWithMovies(tester, 20);
      await pumpPage(tester, seed.anime, size: size);
      expect(tester.takeException(), isNull);
      final Rect view = tester.getRect(viewer());
      final Rect canvas = tester.getRect(
        find.byKey(const ValueKey<String>('work-network-canvas')),
      );
      expect(canvas.top, closeTo(view.top, 1), reason: '顶部没有大块空白');
      expect(canvas.left, greaterThanOrEqualTo(view.left - 1));
      expect(canvas.right, lessThanOrEqualTo(view.right + 1));
      expect(canvas.bottom, lessThanOrEqualTo(view.bottom + 1));
      expect(viewOf(tester).fitted, isTrue);
    });
  }

  testWidgets('滚轮缩放以指针为定点；鼠标拖动平移；「回到全貌」复原', (WidgetTester tester) async {
    final WorkLinksSeed seed = await seedWithMovies(tester, 20);
    await pumpPage(tester, seed.anime);
    final WorkNetworkViewController view = viewOf(tester);
    final double fit = view.scale;
    final Rect area = tester.getRect(viewer());
    final Offset pointer = area.center;
    final Offset local = pointer - area.topLeft;
    final Offset scene = view.toScene(local);

    final TestPointer wheel = TestPointer(1, PointerDeviceKind.mouse);
    wheel.hover(pointer);
    for (int i = 0; i < 4; i++) {
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, -100)));
      await tester.pump();
    }
    expect(view.scale, greaterThan(fit * 1.5));
    expect(view.fitted, isFalse);
    expect((view.toScene(local) - scene).distance, lessThan(2));

    final Offset before = view.translation;
    final TestGesture mouse = await tester.startGesture(
      pointer,
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(-40, -30));
    await mouse.moveBy(const Offset(-40, -30));
    await tester.pump(const Duration(seconds: 1));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(view.translation.dx, lessThan(before.dx));
    expect(view.translation.dy, lessThan(before.dy));

    await tabTo(
      tester,
      find.byKey(const ValueKey<String>('work-network-fit')),
      limit: 120,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(view.scale, closeTo(fit, 1e-6));
    expect(view.fitted, isTrue);
  });

  testWidgets('触屏双指捏合缩放，拖过头也不会把图拖丢', (WidgetTester tester) async {
    final WorkLinksSeed seed = await seedWithMovies(tester, 20);
    await pumpPage(tester, seed.anime, size: const Size(400, 800));
    final WorkNetworkViewController view = viewOf(tester);
    final double fit = view.scale;
    final Offset c = tester.getCenter(viewer());
    final TestGesture a = await tester.startGesture(c - const Offset(20, 0));
    final TestGesture b = await tester.startGesture(c + const Offset(20, 0));
    for (int i = 0; i < 5; i++) {
      await a.moveBy(const Offset(-20, 0));
      await b.moveBy(const Offset(20, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    expect(view.scale, greaterThan(fit * 2));

    await tester.dragFrom(c, const Offset(5000, 5000));
    await tester.pumpAndSettle();
    expect(view.translation, Offset.zero, reason: '图的左上角停在画布左上角');
  });

  testWidgets('键盘：+ / - / 0 缩放，没有控件持焦时方向键平移', (WidgetTester tester) async {
    final WorkLinksSeed seed = await seedWithMovies(tester, 20);
    await pumpPage(tester, seed.anime);
    final WorkNetworkViewController view = viewOf(tester);
    final double fit = view.scale;
    for (int i = 0; i < 5; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    }
    await tester.pumpAndSettle();
    expect(view.scale, closeTo(fit * 1.25 * 1.25 * 1.25 * 1.25 * 1.25, 0.01));
    final Offset before = view.translation;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(view.translation.dx, lessThan(before.dx));
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    await tester.pumpAndSettle();
    expect(view.scale, closeTo(fit * 1.25 * 1.25 * 1.25 * 1.25, 0.01));
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.pumpAndSettle();
    expect(view.scale, closeTo(fit, 1e-6));
  });

  testWidgets('放大后焦点走到视口外的节点，画面跟过去；未入库节点 Enter 放大看', (
    WidgetTester tester,
  ) async {
    final WorkLinksSeed seed = await seedWithMovies(tester, 20);
    await pumpPage(tester, seed.anime);
    final WorkNetworkViewController view = viewOf(tester);
    for (int i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    }
    await tester.pumpAndSettle();
    final Rect area = tester.getRect(viewer()).inflate(1);
    for (final String id in <String>['web-anidb-9000', 'web-anidb-9019']) {
      await tabTo(tester, node(id), limit: 120);
      final Rect r = tester.getRect(node(id));
      expect(area.contains(r.topLeft), isTrue, reason: id);
      expect(area.contains(r.bottomRight), isTrue, reason: id);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(view.scale, greaterThanOrEqualTo(0.9));
  });

  testWidgets('手柄方向移焦：放大后画面跟着焦点走，并能走到缩放工具栏', (WidgetTester tester) async {
    final WorkLinksSeed seed = await seedWithMovies(tester, 20);
    await pumpPage(tester, seed.anime, focusRoot: true);
    final WorkNetworkViewController view = viewOf(tester);
    for (int i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    }
    await tester.pumpAndSettle();
    final Offset before = view.translation;
    final BuildContext context = tester.element(viewer());
    final Finder toolbar = find.byKey(
      const ValueKey<String>('work-network-zoom-in'),
    );

    /// 焦点所在的控件：最近的带字符串键的祖先（失败时看走到了哪）。
    String where() {
      final BuildContext? c = FocusManager.instance.primaryFocus?.context;
      String key = '?';
      c?.visitAncestorElements((Element e) {
        if (e.widget.key case final ValueKey<String> k) {
          key = k.value;
          return false;
        }
        return true;
      });
      return key;
    }

    final List<String> path = <String>[where()];
    for (int i = 0; i < 40 && !focusedWithin(toolbar); i++) {
      if (!gamepadMoveFocusInDirection(context, TraversalDirection.right)) {
        gamepadMoveFocusInDirection(context, TraversalDirection.down);
      }
      await tester.pumpAndSettle();
      path.add(where());
    }
    expect(view.translation, isNot(before), reason: '画面跟着焦点走：$path');
    expect(focusedWithin(toolbar), isTrue, reason: '一路向右下走到工具栏：$path');

    // 工具栏往上、页头往下，都先进画布里的节点，不互相直跳。
    final Finder canvas = find.byKey(
      const ValueKey<String>('work-network-canvas'),
    );
    gamepadMoveFocusInDirection(context, TraversalDirection.up);
    await tester.pumpAndSettle();
    expect(focusedWithin(canvas), isTrue, reason: '工具栏 ↑：${where()}');
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.pumpAndSettle();
    final Finder header = find.byKey(
      const ValueKey<String>('work-network-action-add'),
    );
    for (int i = 0; i < 20 && !focusedWithin(header); i++) {
      gamepadMoveFocusInDirection(context, TraversalDirection.up);
      await tester.pumpAndSettle();
    }
    expect(focusedWithin(header), isTrue, reason: '一路向上到页头：${where()}');
    gamepadMoveFocusInDirection(context, TraversalDirection.down);
    await tester.pumpAndSettle();
    expect(focusedWithin(canvas), isTrue, reason: '页头 ↓：${where()}');
  });

  for (final bool dark in <bool>[false, true]) {
    testWidgets('Apple 设计系统（${dark ? '深' : '浅'}色）与两倍字号下不溢出，图例与工具栏都在', (
      WidgetTester tester,
    ) async {
      final WorkLinksSeed seed = await seedWithMovies(tester, 6);
      final ThemeData theme = buildFushiThemeData(
        scheme: ColorScheme.fromSeed(
          seedColor: Colors.teal,
          brightness: dark ? Brightness.dark : Brightness.light,
        ),
        textTheme: dark
            ? Typography.material2021().white
            : Typography.material2021().black,
        glass: FushiGlassMaterial.minimal,
        glassDesign: true,
      );
      for (final Size size in <Size>[
        const Size(360, 640),
        const Size(1400, 900),
      ]) {
        await pumpPage(
          tester,
          seed.anime,
          size: size,
          theme: theme,
          textScale: 2,
        );
        expect(tester.takeException(), isNull, reason: '$size');
        expect(
          find.byKey(const ValueKey<String>('work-network-legend')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('work-network-fit')),
          findsOneWidget,
        );
        expect(tester.getSize(viewer()).height, greaterThan(150));
      }
    });
  }
}

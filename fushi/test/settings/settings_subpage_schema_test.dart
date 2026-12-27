import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi/src/settings/settings_schema_widgets.dart';
import 'package:fushi/src/settings/settings_search.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

/// C0（同步/互联 UI 排版重组的框架前置）：
/// * [SettingsNavigationItem.child] 子 schema 页——行是真正的 schema item，进搜索、
///   进覆盖遍历，不再靠 `bodySearchEntries` 手工登记（消掉那个特殊情况）。
/// * [SettingsStatusItem] 一等状态行——替换四处手拼的 `SettingsCustomItem`。
void main() {
  late SettingsContext sctx;
  int refreshes = 0;

  Future<void> pumpContext(WidgetTester tester, {Widget? child}) async {
    refreshes = 0;
    // 整页显隐（SettingsDestination.isVisible）按模块归属读 moduleVisibility，需要已装载的偏好。
    final _TestAppModel app = _TestAppModel();
    await wireMemoryPrefs(app, tester: tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) {
                sctx = SettingsContext(
                  context: context,
                  ref: ref,
                  readerSource: ReaderFushiSource.instance,
                  refresh: () => refreshes++,
                );
                return child ?? const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
  }

  SettingsDestination childPage({bool visible = true}) => SettingsDestination(
    id: SettingsDestinationId.syncBackup,
    title: '子页',
    icon: Icons.folder_outlined,
    visible: (_) => visible,
    sections: <SettingsSection>[
      SettingsSection(
        title: '分区',
        items: <SettingsItem>[
          SettingsSwitchItem(
            id: 'c.x',
            title: '子页开关',
            value: (_) => true,
            onChanged: (_, __) {},
          ),
        ],
      ),
      SettingsSection(
        items: <SettingsItem>[
          const SettingsStatusItem(
            id: 'c.status',
            title: '状态行',
            subtitle: '正在运行',
          ),
        ],
      ),
    ],
  );

  SettingsNavigationItem navTo(SettingsDestination Function() child) =>
      SettingsNavigationItem(id: 'p.sub', title: '进入子页', child: child);

  testWidgets('game receiver belongs to interconnect settings', (
    WidgetTester tester,
  ) async {
    await pumpContext(tester);
    final SettingsDestination destination = buildInterconnectDestination();
    final List<SettingsItem> entries = destination.sections
        .expand((SettingsSection section) => section.items)
        .where((SettingsItem item) => item.id == 'interconnect.game_stream')
        .toList();
    expect(entries, hasLength(1));
    expect(entries.single, isA<SettingsActionItem>());
    // Every platform can receive a stream, so the entry has no platform gate.
    expect(entries.single.isVisible(sctx), isTrue);
  });

  SettingsDestination parentPage(SettingsNavigationItem nav) =>
      SettingsDestination(
        id: SettingsDestinationId.syncBackup,
        title: 'Parent',
        icon: Icons.sync,
        sections: <SettingsSection>[
          SettingsSection(
            title: 'A',
            items: <SettingsItem>[
              SettingsSwitchItem(
                id: 'p.a',
                title: '父页开关',
                value: (_) => true,
                onChanged: (_, __) {},
              ),
              nav,
            ],
          ),
        ],
      );

  group('搜索索引递归进子页', () {
    testWidgets('子页的行进索引：destination 指顶层、subPagePath 记链、面包屑带子页名', (
      WidgetTester tester,
    ) async {
      await pumpContext(tester);
      final SettingsNavigationItem nav = navTo(childPage);
      final SettingsDestination parent = parentPage(nav);

      final List<SettingsSearchEntry> entries = flattenVisibleSettings(
        <SettingsDestination>[parent],
        sctx,
      );

      expect(entries.map((SettingsSearchEntry e) => e.item.id), <String>[
        'p.a',
        'p.sub',
        'c.x',
        'c.status',
      ]);
      final SettingsSearchEntry cx = entries.firstWhere(
        (SettingsSearchEntry e) => e.item.id == 'c.x',
      );
      expect(identical(cx.destination, parent), isTrue);
      expect(cx.subPagePath, <SettingsItem>[nav]);
      expect(cx.sectionTitle, '子页 › 分区');
      expect(settingsSearchLocation(cx), '子页 › 分区');
      final SettingsSearchEntry status = entries.firstWhere(
        (SettingsSearchEntry e) => e.item.id == 'c.status',
      );
      expect(status.sectionTitle, '子页', reason: '无题分区只显示子页名');
      expect(status.title, '状态行', reason: '状态行默认可搜');
      // 顶层行的既有语义不变：无路径、分区名原样。
      final SettingsSearchEntry pa = entries.firstWhere(
        (SettingsSearchEntry e) => e.item.id == 'p.a',
      );
      expect(pa.subPagePath, isEmpty);
      expect(pa.sectionTitle, 'A');
    });

    testWidgets('子页 visible=false：导航行仍可搜，子页里的行不进索引', (
      WidgetTester tester,
    ) async {
      await pumpContext(tester);
      final SettingsDestination parent = parentPage(
        navTo(() => childPage(visible: false)),
      );

      final List<String> ids = flattenVisibleSettings(<SettingsDestination>[
        parent,
      ], sctx).map((SettingsSearchEntry e) => e.item.id).toList();

      expect(ids, <String>['p.a', 'p.sub']);
    });

    testWidgets('子页里再套子页：路径按进入顺序累积', (WidgetTester tester) async {
      await pumpContext(tester);
      final SettingsNavigationItem inner = navTo(childPage);
      final SettingsNavigationItem outer = SettingsNavigationItem(
        id: 'p.mid',
        title: '中间页',
        child: () => SettingsDestination(
          id: SettingsDestinationId.syncBackup,
          title: '中间',
          icon: Icons.layers_outlined,
          sections: <SettingsSection>[
            SettingsSection(items: <SettingsItem>[inner]),
          ],
        ),
      );
      final SettingsDestination parent = parentPage(outer);

      final SettingsSearchEntry cx = flattenVisibleSettings(
        <SettingsDestination>[parent],
        sctx,
      ).firstWhere((SettingsSearchEntry e) => e.item.id == 'c.x');

      expect(cx.subPagePath, <SettingsNavigationItem>[outer, inner]);
      expect(cx.sectionTitle, '中间 › 子页 › 分区');
    });

    // BUG-6361：子页只有一块自绘列表、searchTitle 写的就是页名时，搜页名曾出两条一模
    // 一样的结果（导航行一条、列表一条）。同名行折进导航行，它的说明 / 分区标题 / 选项标签并过去。
    testWidgets('子页里与导航行同名的行折进导航行，它的搜索词仍可搜', (WidgetTester tester) async {
      await pumpContext(tester);
      final SettingsNavigationItem nav = SettingsNavigationItem(
        id: 'p.list.open',
        title: '按钮列表',
        child: () => SettingsDestination(
          id: SettingsDestinationId.syncBackup,
          title: '按钮列表',
          icon: Icons.list,
          bodySearchEntries: const <SettingsBodySearchEntry>[
            SettingsBodySearchEntry(
              id: 'p.list.body',
              title: '按钮列表',
              subtitle: '正文说明',
            ),
          ],
          sections: <SettingsSection>[
            SettingsSection(
              title: '列表分区',
              items: <SettingsItem>[
                SettingsCustomItem(
                  id: 'p.list',
                  searchTitle: '按钮列表',
                  subtitle: '拖动排序',
                  searchKeywords: (_) => <String>['收藏'],
                  builder: (_) => const SizedBox.shrink(),
                ),
                SettingsSwitchItem(
                  id: 'p.list.other',
                  title: '别的开关',
                  value: (_) => true,
                  onChanged: (_, __) {},
                ),
              ],
            ),
          ],
        ),
      );

      final List<SettingsSearchEntry> entries = flattenVisibleSettings(
        <SettingsDestination>[parentPage(nav)],
        sctx,
      );

      expect(
        entries.where((SettingsSearchEntry e) => e.title == '按钮列表'),
        hasLength(1),
      );
      final SettingsSearchEntry page = entries.singleWhere(
        (SettingsSearchEntry e) => e.title == '按钮列表',
      );
      expect(page.item.id, 'p.list.open', reason: '留导航行');
      for (final String term in <String>['收藏', '拖动排序', '列表分区', '正文说明']) {
        expect(
          filterSettingsEntries(
            entries,
            term,
          ).map((SettingsSearchEntry e) => e.item.id),
          contains('p.list.open'),
          reason: '被折的行的「$term」并进导航行',
        );
        expect(page.matchedDetail(term), term, reason: '结果行露出命中的那句');
      }
      expect(
        entries.map((SettingsSearchEntry e) => e.item.id),
        contains('p.list.other'),
        reason: '子页里别的行照常进索引',
      );
    });

    testWidgets('真实 schema：「查词弹窗按钮」搜页名只出一条', (WidgetTester tester) async {
      await pumpContext(tester);
      // 只取真实的导航行与它打开的真实子页：整个「制卡」分类的其余行要读 Anki 视图
      // 模型（Windows 上还会真发 AnkiConnect 请求），与本条无关。
      final SettingsNavigationItem nav =
          buildCardCreationDestination().sections
                  .expand((SettingsSection s) => s.items)
                  .singleWhere(
                    (SettingsItem i) =>
                        i.id == 'card_creation.popup_buttons.open',
                  )
              as SettingsNavigationItem;
      final List<SettingsSearchEntry> entries = flattenVisibleSettings(
        <SettingsDestination>[parentPage(nav)],
        sctx,
      );
      // 类规则：子页里的条目不得与打开它的导航行同名（那就是这一页本身）。
      expect(<String>[
        for (final SettingsSearchEntry e in entries)
          if (e.subPagePath.isNotEmpty && e.title == e.subPagePath.last.title)
            e.item.id,
      ], isEmpty);
      expect(
        entries
            .where(
              (SettingsSearchEntry e) =>
                  e.title == t.popup_header_buttons_title,
            )
            .map((SettingsSearchEntry e) => e.item.id),
        <String>['card_creation.popup_buttons.open'],
      );
    });
  });

  group('渲染', () {
    testWidgets('带 child 的导航行：点击推 SettingsDetailPage.subPage（不是 builder 页）', (
      WidgetTester tester,
    ) async {
      WidgetBuilder? pushed;
      await pumpContext(
        tester,
        child: Builder(
          builder: (BuildContext context) => SettingsSchemaItem(
            item: navTo(childPage),
            settingsContext: sctx,
            showIcons: false,
            routeBuilder: (BuildContext ctx, WidgetBuilder builder) {
              pushed = builder;
              return MaterialPageRoute<void>(
                builder: (_) => const SizedBox.shrink(),
              );
            },
          ),
        ),
      );

      await tester.tap(find.text('进入子页'));
      await tester.pump();

      expect(pushed, isNotNull, reason: '导航行必须经 routeBuilder 推页');
      final Widget page = pushed!(tester.element(find.byType(Scaffold)));
      expect(page, isA<SettingsDetailPage>());
      final SettingsDetailPage detail = page as SettingsDetailPage;
      expect(detail.destination, isNull);
      expect(detail.subPageBuilder, isNotNull);
      expect(detail.subPageBuilder!().title, '子页');
    });

    testWidgets('带 child 的导航行：子页弹回后 refresh 父页（实时摘要要重算，BUG-2586）', (
      WidgetTester tester,
    ) async {
      await pumpContext(
        tester,
        child: Builder(
          builder: (BuildContext context) => SettingsSchemaItem(
            item: navTo(childPage),
            settingsContext: sctx,
            showIcons: false,
            // ModalRoute 缓存页面内容：真 push 一页再 pop，父页不会自动重算
            // resolveSubtitle，只能靠导航行在返回后主动 refresh。
            routeBuilder: (BuildContext ctx, WidgetBuilder builder) =>
                MaterialPageRoute<void>(
                  builder: (BuildContext c) => Scaffold(
                    body: TextButton(
                      onPressed: () => Navigator.of(c).pop(),
                      child: const Text('返回父页'),
                    ),
                  ),
                ),
          ),
        ),
      );

      await tester.tap(find.text('进入子页'));
      await tester.pumpAndSettle();
      expect(find.text('返回父页'), findsOneWidget);
      expect(refreshes, 0, reason: '子页还开着，父页不该被刷');

      await tester.tap(find.text('返回父页'));
      await tester.pumpAndSettle();
      expect(find.text('进入子页'), findsOneWidget);
      expect(refreshes, 1, reason: '弹回后父页必须 refresh 一次');
    });

    testWidgets('状态行：标题 + 运行期副标题；无动作时不渲染按钮', (WidgetTester tester) async {
      int port = 41000;
      await pumpContext(
        tester,
        // sctx 在 Consumer 构建时才赋值：行必须在其之后的 Builder 里构造。
        child: Builder(
          builder: (BuildContext context) => SettingsSchemaItem(
            item: SettingsStatusItem(
              id: 's',
              title: '主机服务',
              subtitleBuilder: (_) => '端口 $port',
            ),
            settingsContext: sctx,
            showIcons: false,
            routeBuilder: (_, WidgetBuilder b) =>
                MaterialPageRoute<void>(builder: b),
          ),
        ),
      );

      expect(find.byType(AdaptiveSettingsRow), findsOneWidget);
      expect(find.text('主机服务'), findsOneWidget);
      expect(find.text('端口 41000'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('状态行：有动作时渲染行尾按钮，点击调 onAction 并 refresh', (
      WidgetTester tester,
    ) async {
      int calls = 0;
      await pumpContext(
        tester,
        child: Builder(
          builder: (BuildContext context) => SettingsSchemaItem(
            item: SettingsStatusItem(
              id: 's',
              title: '账号',
              subtitle: 'user@example.com',
              actionLabel: '退出',
              onAction: (_) async => calls++,
            ),
            settingsContext: sctx,
            showIcons: false,
            routeBuilder: (_, WidgetBuilder b) =>
                MaterialPageRoute<void>(builder: b),
          ),
        ),
      );

      expect(find.widgetWithText(FilledButton, '退出'), findsOneWidget);
      await tester.tap(find.text('退出'));
      await tester.pump();
      expect(calls, 1);
      expect(refreshes, 1);
    });

    testWidgets('状态行：有动作时必须有行级 onTap（否则方向导航到不了这一行，BUG-016）', (
      WidgetTester tester,
    ) async {
      // 上面那条用 tester.tap 点行尾按钮，对本条完全不敏感：有没有行级 onTap，
      // 鼠标点按钮都过。而 `AdaptiveSettingsRow` 里
      // `if (onTap == null) return content;` —— 没有 onTap 的行根本不包
      // _SettingsRowFocusTarget、不进 FushiFocusController 的注册表，而方向导航
      // 只走已注册目标。带行尾按钮却不给行级 onTap，键盘/手柄用户从上一行按 Down
      // 会整行被跳过，本面板下方再无目标时焦点还会跨 pane 落到左侧导航栏。
      int calls = 0;
      await pumpContext(
        tester,
        child: Builder(
          builder: (BuildContext context) => SettingsSchemaItem(
            item: SettingsStatusItem(
              id: 's',
              title: '主机服务',
              subtitle: '未启动',
              actionLabel: '重新生成 token',
              onAction: (_) async => calls++,
            ),
            settingsContext: sctx,
            showIcons: false,
            routeBuilder: (_, WidgetBuilder b) =>
                MaterialPageRoute<void>(builder: b),
          ),
        ),
      );

      final AdaptiveSettingsRow row = tester.widget<AdaptiveSettingsRow>(
        find.byType(AdaptiveSettingsRow),
      );
      expect(
        row.onTap,
        isNotNull,
        reason:
            '有行尾动作的状态行必须同时有行级 onTap —— 那是它进入'
            'FushiFocusController 注册表的唯一条件（BUG-016）',
      );

      // 行级 onTap 必须跑同一个动作：手柄 A / Enter 落在行上，用户预期与按按钮一致。
      await tester.tap(find.text('主机服务'));
      await tester.pump();
      expect(calls, 1);
      expect(refreshes, 1);
    });

    testWidgets('状态行：纯状态行（无动作）不得有行级 onTap', (WidgetTester tester) async {
      // 反向的一半：没有可执行动作的行不该成为焦点停靠点，否则方向导航会在一串
      // 只读状态行上空转。
      await pumpContext(
        tester,
        child: Builder(
          builder: (BuildContext context) => SettingsSchemaItem(
            item: const SettingsStatusItem(
              id: 's',
              title: '当前设备',
              subtitle: 'Windows',
            ),
            settingsContext: sctx,
            showIcons: false,
            routeBuilder: (_, WidgetBuilder b) =>
                MaterialPageRoute<void>(builder: b),
          ),
        ),
      );

      final AdaptiveSettingsRow row = tester.widget<AdaptiveSettingsRow>(
        find.byType(AdaptiveSettingsRow),
      );
      expect(row.onTap, isNull, reason: '纯状态行没有动作，不该是焦点停靠点');
    });
  });

  group('源码守卫：子页与状态行走框架，不走逃生口', () {
    String read(String path) {
      final File f = File(path);
      expect(f.existsSync(), isTrue, reason: '$path 不存在（请从 fushi/ 包根跑测试）');
      return f.readAsStringSync();
    }

    test('渲染分发：状态行有专属分支；child 导航行推 SettingsDetailPage.subPage', () {
      final String widgets = read(
        'lib/src/settings/settings_schema_widgets.dart',
      );
      // _status 现在额外接收 BuildContext（按设计系统分派状态行外观），
      // 契约仍是「状态行有专属分支」。
      expect(
        widgets,
        contains('SettingsStatusItem status => _status(context, status)'),
      );
      expect(widgets, contains('SettingsDetailPage.subPage(child)'));
    });

    test('搜索：索引递归进子页；命中后逐级推子页', () {
      expect(
        read('lib/src/settings/settings_search.dart'),
        contains('_flattenPageInto('),
      );
      // 「逐级推子页」已从主页抽到共享入口 openSettingsSearchEntry（窄屏 /
      // 子页页头搜索 / 宽屏主从三处共用），主页只负责调用它。
      expect(
        read('lib/src/settings/settings_search_sheet.dart'),
        contains('in entry.subPagePath'),
      );
      expect(
        read('lib/src/settings/settings_home_page.dart'),
        contains('openSettingsSearchEntry('),
      );
    });

    test('详情页：子页靠闭包取新鲜树，不按 id 到顶层找', () {
      final String page = read('lib/src/settings/settings_detail_page.dart');
      expect(page, contains('SettingsDetailPage.subPage('));
      expect(page, contains('if (subPage != null) return subPage();'));
    });
  });
}

class _TestAppModel extends AppModel {
  _TestAppModel() : super(testPlatformServices());
}

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/download_task_browser.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';

import '../helpers/download_task_browser_actions.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/shortcut_scope.dart';

DownloadTaskEntry _task(
  String id, {
  String? title,
  DownloadTaskKind kind = DownloadTaskKind.game,
  DownloadTaskStatus status = DownloadTaskStatus.active,
  int? createdAt,
  double? progress,
  String? collectionKey,
  String? collectionTitle,
  List<String> searchTerms = const <String>[],
}) => DownloadTaskEntry(
  id: id,
  title: title ?? id,
  kind: kind,
  status: status,
  createdAt: createdAt,
  progress: progress,
  collectionKey: collectionKey,
  collectionTitle: collectionTitle,
  searchTerms: searchTerms,
  builder: (BuildContext context) => DownloadTaskCard(
    key: ValueKey<String>(id),
    taskId: id,
    title: title ?? id,
    status: downloadTaskStatusLabel(status),
    progress: progress,
    details: Text('details-$id'),
  ),
);

List<String> _ids(List<DownloadTaskEntry> tasks) =>
    tasks.map((DownloadTaskEntry task) => task.id).toList();

Widget _host(
  List<DownloadTaskEntry> tasks, {
  double scale = 1,
  String? fontFamily,
  ThemeData? theme,
}) => TranslationProvider(
  child: withShortcutScope(
    MaterialApp(
      theme:
          theme ??
          ThemeData.dark(useMaterial3: true).copyWith(
            textTheme: ThemeData.dark().textTheme.apply(fontFamily: fontFamily),
          ),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: RepaintBoundary(
            key: const ValueKey<String>('download-browser-capture'),
            child: DownloadTaskBrowser(tasks: tasks),
          ),
        ),
      ),
    ),
  ),
);

/// 推过展开 / 折叠等一次性转场。在途任务的 MD3 Expressive 波浪进度条常驻
/// 流动动画，列表里有进行中进度时 pumpAndSettle 永远不会返回。
Future<void> _pumpPastTransitions(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

/// 批量栏里的「全选」。M3E 任务中心的状态分段第一项「All」与它同文案，
/// 按文本找会歧义，限定在 [BatchActionBar] 内。
final Finder _batchSelectAll = find.descendant(
  of: find.byType(BatchActionBar),
  matching: find.text(t.batch_select_all),
);

/// 批量用例要点到每一个动作：窗口取到操作栏能全部平铺的宽度（下载页左栏占掉约 290，
/// 窄了后面的动作会收进「⋯」；收纳本身由 batch_action_bar_test 与 360 宽用例管）。
const Size _batchViewport = Size(1600, 900);

void _viewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('type and status filters combine across download sources', () {
    final List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
      _task('torrent-game'),
      _task('http-game'),
      _task('pack-game', status: DownloadTaskStatus.paused),
      _task('video', kind: DownloadTaskKind.video),
      _task('manga', kind: DownloadTaskKind.manga),
    ];
    expect(
      _ids(
        selectDownloadTasks(
          tasks,
          kind: DownloadTaskKind.game,
          status: DownloadTaskStatus.active,
        ),
      ),
      <String>['http-game', 'torrent-game'],
    );
    expect(selectDownloadTasks(tasks, kind: DownloadTaskKind.novel), isEmpty);
  });

  testWidgets('左栏：状态与类型组合筛选，计数互相跟随，类型再点一次取消', (WidgetTester tester) async {
    _viewport(tester, const Size(1280, 1000));
    await tester.pumpWidget(
      _host(<DownloadTaskEntry>[
        _task('v1', kind: DownloadTaskKind.video),
        _task(
          'v2',
          kind: DownloadTaskKind.video,
          status: DownloadTaskStatus.queued,
        ),
        _task('n1', kind: DownloadTaskKind.novel),
        _task('b1', kind: DownloadTaskKind.audiobook),
      ]),
    );
    await _pumpPastTransitions(tester);
    Finder rail(String id) => find.byKey(ValueKey<String>('download-task-$id'));
    Finder countIn(String id, String count) =>
        find.descendant(of: rail(id), matching: find.text(count));
    Finder entry(String id) =>
        find.byKey(ValueKey<String>('download-entry-$id'));

    expect(rail('column'), findsOneWidget);
    expect(countIn('status-all', '4'), findsOneWidget);
    expect(countIn('kind-books', '2'), findsOneWidget, reason: '书与有声书合一项');
    expect(rail('kind-manga'), findsNothing, reason: '没有任务的类型不列');

    await tester.tap(rail('kind-video'));
    await _pumpPastTransitions(tester);
    expect(countIn('status-all', '2'), findsOneWidget);
    await tester.tap(rail('status-queued'));
    await _pumpPastTransitions(tester);
    expect(entry('v2'), findsOneWidget);
    expect(entry('v1'), findsNothing);
    expect(countIn('kind-books', '0'), findsOneWidget);

    await tester.tap(rail('kind-video'));
    await tester.pump();
    await tester.tap(rail('status-all'));
    await _pumpPastTransitions(tester);
    for (final String id in <String>['v1', 'v2', 'n1', 'b1']) {
      expect(entry(id), findsOneWidget, reason: id);
    }
  });

  // 直链、转录这类来源不能暂停，只能取消；取消归「管理」动作，来源占没占主操作位
  // 都得在菜单与详情里够得着。
  group('通用取消与来源自带主操作', () {
    DownloadTaskEntry cancellable({
      required VoidCallback onCancel,
      DownloadTaskQuickAction? quick,
      List<DownloadTaskMenuAction> menu = const <DownloadTaskMenuAction>[],
      Future<void> Function()? pause,
    }) => DownloadTaskEntry(
      id: 'a',
      title: 'Task a',
      kind: DownloadTaskKind.transcribe,
      status: DownloadTaskStatus.active,
      progress: 0.4,
      actions: DownloadTaskActions(
        pause: pause,
        cancel: () async => onCancel(),
      ),
      builder: (BuildContext context) => DownloadTaskCard(
        taskId: 'a',
        title: 'Task a',
        status: 'Running',
        progress: 0.4,
        quickAction: quick,
        menuActions: menu,
      ),
    );
    final Finder derivedPrimary = find.byKey(
      const ValueKey<String>('download-task-quick-cancel-a'),
    );
    final Finder detailPrimary = find.byKey(
      const ValueKey<String>('download-task-detail-quick-a'),
    );

    testWidgets('来源自带无关主操作：行菜单与详情里都能取消', (WidgetTester tester) async {
      _viewport(tester, const Size(1280, 900));
      int cancelled = 0;
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          cancellable(
            onCancel: () => cancelled++,
            quick: DownloadTaskQuickAction(
              key: const ValueKey<String>('own-read'),
              icon: Icons.book,
              tooltip: 'Read along',
              onPressed: () {},
            ),
          ),
        ]),
      );
      await _pumpPastTransitions(tester);
      expect(find.byKey(const ValueKey<String>('own-read')), findsOneWidget);
      expect(derivedPrimary, findsNothing);

      await openDownloadDetail(tester, 'a');
      expect(
        find.descendant(of: detailPrimary, matching: find.text('Read along')),
        findsOneWidget,
      );
      expect(downloadDetailAction('a', 'cancel'), findsOneWidget);
      await tester.tap(downloadDetailAction('a', 'cancel'));
      await _pumpPastTransitions(tester);
      expect(cancelled, 1);

      await openDownloadRowMenu(tester, 'a');
      expect(downloadRowMenuItem('a', 'cancel'), findsOneWidget);
      await tester.tap(downloadRowMenuItem('a', 'cancel'));
      await _pumpPastTransitions(tester);
      expect(cancelled, 2);
    });

    testWidgets('来源没给主操作：取消就是行尾主操作，详情不画第二颗', (WidgetTester tester) async {
      _viewport(tester, const Size(1280, 900));
      int cancelled = 0;
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[cancellable(onCancel: () => cancelled++)]),
      );
      await _pumpPastTransitions(tester);
      await tester.tap(derivedPrimary);
      await _pumpPastTransitions(tester);
      expect(cancelled, 1);

      await openDownloadDetail(tester, 'a');
      expect(
        find.descendant(
          of: detailPrimary,
          matching: find.text(t.dialog_cancel),
        ),
        findsOneWidget,
      );
      expect(downloadDetailAction('a', 'cancel'), findsNothing);
      await openDownloadRowMenu(tester, 'a');
      expect(downloadRowMenuItem('a', 'cancel'), findsOneWidget);
    });

    testWidgets('能暂停的来源：主操作是暂停，取消在菜单', (WidgetTester tester) async {
      _viewport(tester, const Size(1280, 900));
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          cancellable(onCancel: () {}, pause: () async {}),
        ]),
      );
      await _pumpPastTransitions(tester);
      expect(
        find.byKey(const ValueKey<String>('download-task-quick-pause-a')),
        findsOneWidget,
      );
      expect(derivedPrimary, findsNothing);
      await openDownloadRowMenu(tester, 'a');
      expect(downloadRowMenuItem('a', 'cancel'), findsOneWidget);
    });

    testWidgets('来源自己把取消当主操作并放进菜单（漫画）：不重复', (WidgetTester tester) async {
      _viewport(tester, const Size(1280, 900));
      int own = 0;
      int derived = 0;
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          cancellable(
            onCancel: () => derived++,
            pause: () async {},
            quick: DownloadTaskQuickAction(
              icon: Icons.close,
              tooltip: t.dialog_cancel,
              onPressed: () => own++,
            ),
            menu: <DownloadTaskMenuAction>[
              DownloadTaskMenuAction(
                id: 'cancel',
                icon: Icons.close,
                label: t.dialog_cancel,
                onSelected: () => own++,
              ),
            ],
          ),
        ]),
      );
      await _pumpPastTransitions(tester);
      await openDownloadDetail(tester, 'a');
      expect(detailPrimary, findsOneWidget);
      expect(downloadDetailAction('a', 'cancel'), findsNothing);
      await openDownloadRowMenu(tester, 'a');
      expect(downloadRowMenuItem('a', 'cancel'), findsOneWidget);
      await tester.tap(downloadRowMenuItem('a', 'cancel'));
      await _pumpPastTransitions(tester);
      expect(own, 1);
      expect(derived, 0);
    });
  });

  testWidgets('「需要处理」的重试只重试那些任务', (WidgetTester tester) async {
    _viewport(tester, const Size(1280, 1000));
    final List<String> retried = <String>[];
    DownloadTaskEntry retryable(String id, DownloadTaskStatus status) =>
        DownloadTaskEntry(
          id: id,
          title: id,
          kind: DownloadTaskKind.video,
          status: status,
          actions: DownloadTaskActions(retry: () async => retried.add(id)),
          builder: (_) => Text(id),
        );
    await tester.pumpWidget(
      _host(<DownloadTaskEntry>[
        retryable('bad', DownloadTaskStatus.attention),
        retryable('gone', DownloadTaskStatus.cancelled),
      ]),
    );
    await _pumpPastTransitions(tester);
    await tester.tap(
      find.byKey(
        const ValueKey<String>('download-task-status-attention-action'),
      ),
    );
    await _pumpPastTransitions(tester);
    expect(retried, <String>['bad']);
  });

  for (final DownloadTaskSort sort in <DownloadTaskSort>[
    DownloadTaskSort.created,
    DownloadTaskSort.progress,
  ]) {
    test(
      '$sort orders all sources and keeps unknown values last both ways',
      () {
        final List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
          _task('unknown'),
          _task('http', createdAt: 10, progress: 0.2),
          _task('torrent', createdAt: 30, progress: 0.8),
          _task('pack', createdAt: 20, progress: 0.5),
        ];
        expect(_ids(selectDownloadTasks(tasks, sort: sort)), <String>[
          'torrent',
          'pack',
          'http',
          'unknown',
        ]);
        expect(
          _ids(selectDownloadTasks(tasks, sort: sort, reverse: true)),
          <String>['http', 'pack', 'torrent', 'unknown'],
        );
        expect(
          tasks.first.id,
          'unknown',
          reason: 'Sorting must not mutate source queues',
        );
      },
    );
  }

  test('title and status ordering can both be reversed', () {
    final List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
      _task('z', title: 'Zebra', status: DownloadTaskStatus.attention),
      _task('a', title: 'alpha', status: DownloadTaskStatus.completed),
      _task('b', title: 'Beta', status: DownloadTaskStatus.paused),
    ];
    expect(
      _ids(selectDownloadTasks(tasks, sort: DownloadTaskSort.title)),
      <String>['a', 'b', 'z'],
    );
    expect(
      _ids(
        selectDownloadTasks(tasks, sort: DownloadTaskSort.title, reverse: true),
      ),
      <String>['z', 'b', 'a'],
    );
    expect(
      _ids(selectDownloadTasks(tasks, sort: DownloadTaskSort.status)),
      <String>['z', 'b', 'a'],
    );
    expect(
      _ids(
        selectDownloadTasks(
          tasks,
          sort: DownloadTaskSort.status,
          reverse: true,
        ),
      ),
      <String>['a', 'b', 'z'],
    );
  });

  test('search includes collection titles and source aliases', () {
    final List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
      _task(
        'clannad',
        collectionKey: 'key',
        collectionTitle: 'Key Collection',
        searchTerms: <String>['クラナド'],
      ),
      _task('air', collectionKey: 'key', collectionTitle: 'Key Collection'),
      _task('other'),
    ];
    expect(_ids(selectDownloadTasks(tasks, query: 'KEY collection')), <String>[
      'air',
      'clannad',
    ]);
    expect(_ids(selectDownloadTasks(tasks, query: 'クラナド')), <String>[
      'clannad',
    ]);
  });

  for (final bool eink in <bool>[false, true]) {
    testWidgets('选中的状态标签里，条数与标签文字同色（墨水屏 $eink）', (WidgetTester tester) async {
      _viewport(tester, const Size(480, 900));
      final ThemeData theme = buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        textTheme: const TextTheme(),
        eink: eink,
      );
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[_task('a')], theme: theme),
      );
      await _pumpPastTransitions(tester);

      Finder chip(DownloadTaskStatusFilter filter) =>
          find.byKey(ValueKey<String>('download-task-status-${filter.name}'));
      // 标签里依次是文字、条数。
      List<Color?> colors(DownloadTaskStatusFilter filter) => tester
          .renderObjectList<RenderParagraph>(
            find.descendant(of: chip(filter), matching: find.byType(RichText)),
          )
          .map((RenderParagraph p) => p.text.style?.color)
          .toList();
      final Color onSelected = eink
          ? theme.colorScheme.surface
          : theme.colorScheme.onPrimary;

      void expectSelected(
        DownloadTaskStatusFilter selected,
        DownloadTaskStatusFilter other,
      ) {
        expect(colors(selected), hasLength(2));
        for (final Color? color in colors(selected)) {
          expect(color, isSameColorAs(onSelected));
        }
        expect(colors(other).last, isNot(isSameColorAs(onSelected)));
      }

      expectSelected(
        DownloadTaskStatusFilter.values[0],
        DownloadTaskStatusFilter.values[1],
      );
      await tester.tap(chip(DownloadTaskStatusFilter.values[1]));
      await _pumpPastTransitions(tester);
      expectSelected(
        DownloadTaskStatusFilter.values[1],
        DownloadTaskStatusFilter.values[0],
      );
    });
  }

  testWidgets('collection collapse and search survive queue refresh', (
    WidgetTester tester,
  ) async {
    _viewport(tester, const Size(1000, 900));
    final List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
      _task('first', collectionKey: 'key', collectionTitle: 'Key Collection'),
      _task('second', collectionKey: 'key', collectionTitle: 'Key Collection'),
      _task('other'),
    ];
    await tester.pumpWidget(_host(tasks));
    await tester.pumpAndSettle();
    await groupDownloadTasksBy(tester, 'collection');

    final Finder group = find.byKey(
      const ValueKey<String>('download-group-collection:key'),
    );
    expect(find.text('first'), findsOneWidget);
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.text('first'), findsNothing);
    expect(find.text('other'), findsOneWidget);
    await searchDownloadTasks(tester, 'Key Collection');
    await tester.pumpWidget(
      _host(<DownloadTaskEntry>[
        ...tasks,
        _task('third', collectionKey: 'key', collectionTitle: 'Key Collection'),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.text('first'), findsNothing);
    expect(find.text('third'), findsNothing);
    expect(find.text('other'), findsNothing);
    expect(find.text('0 / 3'), findsOneWidget);
    expect(find.text('0%'), findsOneWidget);
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.text('first'), findsOneWidget);
    expect(find.text('third'), findsOneWidget);
    expect(find.text('other'), findsNothing);
  });

  testWidgets('Ctrl+F on a task card focuses the task search field '
      '(feedback zOC-x2RB4w)', (WidgetTester tester) async {
    _viewport(tester, const Size(1000, 900));
    final FocusNode cardFocus = FocusNode(debugLabel: 'task-card');
    addTearDown(cardFocus.dispose);
    final DownloadTaskEntry base = _task('alpha');
    final DownloadTaskEntry focusable = DownloadTaskEntry(
      id: base.id,
      title: base.title,
      kind: base.kind,
      status: base.status,
      builder: (BuildContext context) =>
          Focus(focusNode: cardFocus, child: base.builder(context)),
    );
    await tester.pumpWidget(_host(<DownloadTaskEntry>[focusable]));
    await tester.pumpAndSettle();
    await searchDownloadTasks(tester, 'alp');
    cardFocus.requestFocus();
    await tester.pump();
    final EditableText field = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('download-task-search')),
        matching: find.byType(EditableText),
      ),
    );
    expect(field.focusNode.hasFocus, isFalse);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(field.focusNode.hasFocus, isTrue);
    expect(
      field.controller.selection,
      const TextSelection(baseOffset: 0, extentOffset: 3),
    );
  });

  testWidgets('collapsed collection still shows overall progress', (
    WidgetTester tester,
  ) async {
    // 组一折叠，成员卡片连同各自的进度条一起消失。整数计数 completed/total 在
    // 「四条全在下载中」时恒为 0 / 4，看不出跑到哪了，所以组头自己带进度。
    _viewport(tester, const Size(1000, 900));
    final List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
      _task(
        'done',
        status: DownloadTaskStatus.completed,
        progress: 1,
        collectionKey: 'key',
        collectionTitle: 'Key Collection',
      ),
      _task(
        'half',
        progress: 0.5,
        collectionKey: 'key',
        collectionTitle: 'Key Collection',
      ),
      _task(
        'fresh',
        progress: 0,
        collectionKey: 'key',
        collectionTitle: 'Key Collection',
      ),
      // 进度未知：记 0，不许把它排除出分母。
      _task('unknown', collectionKey: 'key', collectionTitle: 'Key Collection'),
    ];
    await tester.pumpWidget(_host(tasks));
    await _pumpPastTransitions(tester);
    await groupDownloadTasksBy(tester, 'collection');

    final Finder progressBar = find.byKey(
      const ValueKey<String>('download-group-progress-collection:key'),
    );
    // 展开时明细就在下面，组头不重复画条。
    expect(progressBar, findsNothing);
    expect(find.text('38%'), findsOneWidget);
    expect(find.text('1 / 4'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('download-group-collection:key')),
    );
    await _pumpPastTransitions(tester);
    expect(find.text('half'), findsNothing);
    expect(progressBar, findsOneWidget);
    expect(
      tester.widget<FushiLinearProgressIndicator>(progressBar).value,
      closeTo(0.375, 1e-9),
    );
    expect(find.text('38%'), findsOneWidget);
    expect(find.text('1 / 4'), findsOneWidget);
  });

  testWidgets('fully completed collection drops the group progress bar', (
    WidgetTester tester,
  ) async {
    _viewport(tester, const Size(1000, 900));
    final List<DownloadTaskEntry> tasks = <DownloadTaskEntry>[
      _task(
        'done-a',
        status: DownloadTaskStatus.completed,
        progress: 1,
        collectionKey: 'key',
        collectionTitle: 'Key Collection',
      ),
      _task(
        'done-b',
        status: DownloadTaskStatus.completed,
        progress: 1,
        collectionKey: 'key',
        collectionTitle: 'Key Collection',
      ),
    ];
    await tester.pumpWidget(_host(tasks));
    await tester.pumpAndSettle();
    await groupDownloadTasksBy(tester, 'collection');

    await tester.tap(
      find.byKey(const ValueKey<String>('download-group-collection:key')),
    );
    await tester.pumpAndSettle();
    // '2 / 2' 在筛选栏也出现一次，这里只钉组头自己的两项。
    expect(find.text('100%'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey<String>('download-group-progress-collection:key'),
      ),
      findsNothing,
    );
  });

  test('group progress averages over every member, unknown counts as zero', () {
    List<DownloadTaskEntry> members(
      List<double?> values,
    ) => <DownloadTaskEntry>[
      for (int i = 0; i < values.length; i++) _task('t$i', progress: values[i]),
    ];
    expect(downloadGroupProgress(const <DownloadTaskEntry>[]), 0);
    expect(downloadGroupProgress(members(<double?>[1, null])), 0.5);
    expect(downloadGroupProgress(members(<double?>[1, 1])), 1);
    // 越界的观测值被夹住，不会把整组算成 >100%。
    expect(downloadGroupProgress(members(<double?>[2, 0])), 0.5);
    expect(
      downloadGroupProgress(<DownloadTaskEntry>[
        _task('c', status: DownloadTaskStatus.completed),
        _task('q', status: DownloadTaskStatus.queued),
      ]),
      0.5,
    );
  });

  testWidgets(
    'collapse all toggles collections and card details disclose independently',
    (WidgetTester tester) async {
      _viewport(tester, const Size(1000, 900));
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          _task(
            'first',
            collectionKey: 'key',
            collectionTitle: 'Key Collection',
          ),
          _task('second'),
        ]),
      );
      await tester.pumpAndSettle();
      expect(find.text('details-first'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey<String>('download-task-toggle-first')),
      );
      await tester.pumpAndSettle();
      expect(find.text('details-first'), findsOneWidget);
      expect(find.text('details-second'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey<String>('download-task-toggle-first')),
      );
      await tester.pumpAndSettle();
      expect(find.text('details-first'), findsNothing);
      await tapDownloadMore(tester, 'collapse');
      expect(find.byType(DownloadTaskCard), findsNothing);
      await tapDownloadMore(tester, 'collapse');
      expect(find.byType(DownloadTaskCard), findsNWidgets(2));
    },
  );

  for (final double scale in <double>[1, 2]) {
    testWidgets('360px browser and expanded card fit at text scale $scale', (
      WidgetTester tester,
    ) async {
      _viewport(tester, const Size(360, 1000));
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          _task(
            'long',
            title: 'A long game title with many words and editions',
            progress: 0.37,
            collectionKey: 'long-collection',
            collectionTitle:
                'A collection with a particularly long descriptive title',
          ),
        ], scale: scale),
      );
      await _pumpPastTransitions(tester);
      expect(tester.takeException(), isNull);
      // 2.0 字号下 360 宽一屏未必放得下第一行：先滚到那一行再打开详情，溢出断言照旧覆盖整条路径。
      final Finder toggle = find.byKey(
        const ValueKey<String>('download-task-toggle-long'),
      );
      await tester.scrollUntilVisible(
        toggle,
        200,
        scrollable: find
            .descendant(
              of: find.byKey(
                const PageStorageKey<String>('download-task-list'),
              ),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await _pumpPastTransitions(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(toggle);
      await _pumpPastTransitions(tester);
      expect(find.text('details-long'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('renders a desktop preview for visual inspection', (
    WidgetTester tester,
  ) async {
    _viewport(tester, const Size(1200, 900));
    // Visual evidence only: load readable local fonts when available, without
    // requiring Windows fonts on CI or changing behavior-test font metrics.
    String? previewFont;
    await tester.runAsync(() async {
      final FontLoader icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
      final String? windows = Platform.environment['WINDIR'];
      if (windows != null) {
        final File font = File('$windows/Fonts/segoeui.ttf');
        if (await font.exists()) {
          final FontLoader text = FontLoader('DownloadPreview')
            ..addFont(font.readAsBytes().then(ByteData.sublistView));
          await text.load();
          previewFont = 'DownloadPreview';
        }
      }
    });
    await tester.pumpWidget(
      _host(<DownloadTaskEntry>[
        _task(
          'torrent',
          title: 'CLANNAD',
          progress: 0.43,
          collectionKey: 'key',
          collectionTitle: 'Key Collection',
        ),
        _task(
          'http',
          title: 'AIR',
          status: DownloadTaskStatus.completed,
          progress: 1,
          collectionKey: 'key',
          collectionTitle: 'Key Collection',
        ),
        _task(
          'pack',
          title: 'Recommended novels',
          kind: DownloadTaskKind.novel,
          status: DownloadTaskStatus.paused,
          progress: 0.2,
        ),
      ], fontFamily: previewFont),
    );
    await _pumpPastTransitions(tester);
    expect(tester.takeException(), isNull);
    final RenderRepaintBoundary boundary = tester
        .renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey<String>('download-browser-capture')),
        );
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage();
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final File output = File('../.codex-test/download-task-browser.png');
        await output.parent.create(recursive: true);
        await output.writeAsBytes(data!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  });

  group('多选批量操作', () {
    DownloadTaskEntry actionable(
      String id, {
      required DownloadTaskActions actions,
    }) => DownloadTaskEntry(
      id: id,
      title: id,
      kind: DownloadTaskKind.video,
      status: DownloadTaskStatus.active,
      actions: actions,
      builder: (BuildContext context) => DownloadTaskCard(
        key: ValueKey<String>(id),
        taskId: id,
        title: id,
        status: 'x',
        details: Text('details-$id'),
      ),
    );

    Future<void> enterSelection(WidgetTester tester) async {
      await tapDownloadMore(tester, 'select');
    }

    testWidgets('默认不在选择态；点「选择」才出现勾选框与操作栏', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[_task('a'), _task('b')]),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BatchActionBar), findsNothing);
      expect(find.byType(Checkbox), findsNothing);

      await enterSelection(tester);
      expect(find.byType(BatchActionBar), findsOneWidget);
      expect(find.byType(Checkbox), findsNWidgets(2));
    });

    testWidgets('选择态下点整行只切换选中，不触发卡片自身的按钮', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      int cardTaps = 0;
      final DownloadTaskEntry trap = DownloadTaskEntry(
        id: 'trap',
        title: 'trap',
        kind: DownloadTaskKind.video,
        status: DownloadTaskStatus.active,
        builder: (BuildContext context) => TextButton(
          key: const ValueKey<String>('trap-button'),
          onPressed: () => cardTaps++,
          child: const Text('danger'),
        ),
      );
      await tester.pumpWidget(_host(<DownloadTaskEntry>[trap]));
      await tester.pumpAndSettle();
      await enterSelection(tester);

      // warnIfMissed: false 是**被测行为本身**：选择态下 IgnorePointer 罩住卡片，
      // 这一 tap 打不到按钮才是对的，命中了反而说明回归了。
      await tester.tap(
        find.byKey(const ValueKey<String>('trap-button')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(cardTaps, 0, reason: '选择态里卡片按钮必须让位，否则勾选会变成删除');
      expect(
        tester
            .widget<Checkbox>(glassUnwrap<Checkbox>(find.byType(Checkbox)))
            .value,
        isTrue,
        reason: '这一下应该被算作「勾选这一行」',
      );
    });

    testWidgets('批量重试只作用于支持重试的条目，不支持的单独计数', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      final List<String> retried = <String>[];
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          actionable(
            'has-retry',
            actions: DownloadTaskActions(
              retry: () async => retried.add('has-retry'),
            ),
          ),
          actionable('no-retry', actions: DownloadTaskActions.none),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-retry')),
      );
      await tester.pumpAndSettle();

      expect(retried, <String>['has-retry']);
      expect(find.textContaining(t.download_batch_done(n: 1)), findsOneWidget);
      expect(
        find.textContaining(t.download_batch_unsupported(n: 1)),
        findsOneWidget,
        reason: '「不支持」要和「失败」分开说：再点一百次也一样',
      );
    });

    testWidgets('批量有失败时提示条可点开逐条看任务名与原因（BUG-5212）', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          actionable('fine', actions: DownloadTaskActions(retry: () async {})),
          actionable(
            'broken',
            actions: DownloadTaskActions(
              retry: () async => throw StateError('torrent gone'),
            ),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-retry')),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining(t.download_batch_failed(n: 1)),
        findsOneWidget,
      );
      await tester.tap(find.text(t.download_batch_failed_details));
      await tester.pumpAndSettle();

      final Finder dialog = find.byKey(
        const ValueKey<String>('download_batch_failures_dialog'),
      );
      expect(dialog, findsOneWidget);
      expect(
        find.descendant(of: dialog, matching: find.text('broken')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining('torrent gone'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('fine')),
        findsNothing,
      );
    });

    testWidgets('批量全部成功时提示条不带「查看原因」', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          actionable('fine', actions: DownloadTaskActions(retry: () async {})),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-retry')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining(t.download_batch_done(n: 1)), findsOneWidget);
      expect(find.text(t.download_batch_failed_details), findsNothing);
    });

    testWidgets('选中集里没有条目支持某动作时按钮禁用', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          actionable(
            'only-clear',
            actions: DownloadTaskActions(clear: () async {}),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<FushiIconButton>(
              find.byKey(const ValueKey<String>('download-batch-clear')),
            )
            .enabled,
        isTrue,
      );
      expect(
        tester
            .widget<FushiIconButton>(
              find.byKey(const ValueKey<String>('download-batch-pause')),
            )
            .enabled,
        isFalse,
        reason: '单跑道队列没有暂停态，摆一个点了没反应的按钮比没有更糟',
      );
    });

    testWidgets('全选 / 反选以当前可见集合为域（被搜索筛掉的不算）', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      final List<String> cleared = <String>[];
      DownloadTaskEntry clearable(String id) => DownloadTaskEntry(
        id: id,
        title: id,
        kind: DownloadTaskKind.video,
        status: DownloadTaskStatus.active,
        actions: DownloadTaskActions(clear: () async => cleared.add(id)),
        builder: (BuildContext context) => DownloadTaskCard(
          key: ValueKey<String>(id),
          taskId: id,
          title: id,
          status: 'x',
          details: Text('details-$id'),
        ),
      );
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[clearable('alpha'), clearable('beta')]),
      );
      await tester.pumpAndSettle();
      await searchDownloadTasks(tester, 'alpha');
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-clear')),
      );
      await tester.pumpAndSettle();

      expect(cleared, <String>['alpha'], reason: '被搜索筛掉的 beta 不该被「全选」卷进来');
    });

    testWidgets('批量操作栏在 360 逻辑像素宽不溢出', (WidgetTester tester) async {
      _viewport(tester, const Size(360, 720));
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          actionable(
            'a',
            actions: DownloadTaskActions(
              retry: () async {},
              clear: () async {},
            ),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      // 窄屏「全选」只剩图标。
      await tester.tap(find.byKey(const ValueKey<String>('batch_select_all')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('多选批量：审查发现的回归', () {
    DownloadTaskEntry entry(
      String id, {
      required DownloadTaskActions actions,
      String? collectionKey,
    }) => DownloadTaskEntry(
      id: id,
      title: id,
      kind: DownloadTaskKind.video,
      status: DownloadTaskStatus.active,
      actions: actions,
      collectionKey: collectionKey,
      collectionTitle: collectionKey,
      builder: (BuildContext context) => DownloadTaskCard(
        key: ValueKey<String>(id),
        taskId: id,
        title: id,
        status: 'x',
        details: Text('details-$id'),
      ),
    );

    Future<void> enterSelection(WidgetTester tester) async {
      await tapDownloadMore(tester, 'select');
    }

    testWidgets('折叠分组里的成员不被「全选」卷进来', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      final List<String> cleared = <String>[];
      DownloadTaskEntry member(String id, String group) => entry(
        id,
        collectionKey: group,
        actions: DownloadTaskActions(clear: () async => cleared.add(id)),
      );
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          member('shown', 'group-a'),
          member('hidden-1', 'group-b'),
          member('hidden-2', 'group-b'),
        ]),
      );
      await tester.pumpAndSettle();
      await groupDownloadTasksBy(tester, 'collection');

      // 折叠 group-b：它的两个成员不再渲染。
      await tester.tap(
        find.byKey(const ValueKey<String>('download-group-collection:group-b')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('hidden-1')), findsNothing);

      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-clear')),
      );
      await tester.pumpAndSettle();

      expect(cleared, <String>['shown'], reason: '屏幕上看不见的条目被批量删掉，用户没有任何机会发现');
    });

    testWidgets('没有条目真能删文件时不摆出「同时删除文件」勾选框', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          entry(
            'no-file-delete',
            actions: DownloadTaskActions(
              delete: ({required bool deleteFiles}) async {},
              // deletesFiles 默认 false：槽位在（条目删得掉），但盘上的数据删不掉。
            ),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-delete')),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(t.download_task_delete_files),
        findsNothing,
        reason: '兑现不了就不显示：勾了以为盘清干净了，而数据还在',
      );
      expect(
        find.textContaining(t.download_batch_delete_confirm(n: 1)),
        findsOneWidget,
      );
    });

    testWidgets('确认框取消 → 一条都不删', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      int deleted = 0;
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          entry(
            'a',
            actions: DownloadTaskActions(
              delete: ({required bool deleteFiles}) async => deleted++,
              deletesFiles: true,
            ),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-delete')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.dialog_cancel).last);
      await tester.pumpAndSettle();

      expect(deleted, 0);
    });

    testWidgets('勾了「同时删除文件」→ 每条 delete 都收到 true', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      final List<bool> seen = <bool>[];
      DownloadTaskEntry deletable(String id) => entry(
        id,
        actions: DownloadTaskActions(
          delete: ({required bool deleteFiles}) async => seen.add(deleteFiles),
          deletesFiles: true,
        ),
      );
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[deletable('a'), deletable('b')]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-delete')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.download_task_delete_files));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.dialog_delete).last);
      await tester.pumpAndSettle();

      expect(seen, <bool>[true, true]);
    });

    testWidgets('批量执行期间按钮禁用（连点不会跑两遍）', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      int runs = 0;
      final Completer<void> hold = Completer<void>();
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          entry(
            'slow',
            actions: DownloadTaskActions(
              retry: () async {
                runs++;
                await hold.future;
              },
            ),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(_batchSelectAll);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-retry')),
      );
      await tester.pump();
      expect(
        tester
            .widget<FushiIconButton>(
              find.byKey(const ValueKey<String>('download-batch-retry')),
            )
            .enabled,
        isFalse,
        reason: '整批跑着的时候再点一下就是整批跑两遍',
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('download-batch-retry')),
        warnIfMissed: false,
      );
      await tester.pump();
      hold.complete();
      await tester.pumpAndSettle();
      expect(runs, 1);
    });

    testWidgets('选择态下卡片按钮连焦点都拿不到（手柄/键盘路径）', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      int cardTaps = 0;
      final FocusNode cardButtonFocus = FocusNode();
      addTearDown(cardButtonFocus.dispose);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          DownloadTaskEntry(
            id: 'trap',
            title: 'trap',
            kind: DownloadTaskKind.video,
            status: DownloadTaskStatus.active,
            builder: (BuildContext context) => TextButton(
              focusNode: cardButtonFocus,
              onPressed: () => cardTaps++,
              child: const Text('danger'),
            ),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);

      // IgnorePointer 只挡指针；焦点要靠 ExcludeFocus 才拦得住。
      cardButtonFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(
        cardButtonFocus.hasFocus,
        isFalse,
        reason: '焦点能落进卡片按钮的话，方向键走过去按 Enter 就把任务删了',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(cardTaps, 0);
    });

    testWidgets('360 宽下批量栏真的渲染出来且六个动作都在', (WidgetTester tester) async {
      _viewport(tester, const Size(360, 720));
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          entry('a', actions: DownloadTaskActions(retry: () async {})),
        ]),
      );
      await tester.pumpAndSettle();
      await enterSelection(tester);
      await tester.tap(find.byKey(const ValueKey<String>('batch_select_all')));
      await tester.pumpAndSettle();

      expect(find.byType(BatchActionBar), findsOneWidget);
      // 放不下的动作收在「⋯」里。
      await tester.tap(find.byKey(const ValueKey<String>('batch_more')));
      await tester.pumpAndSettle();
      for (final String id in <String>[
        'resume',
        'pause',
        'retry',
        'cancel',
        'clear',
        'delete',
      ]) {
        expect(
          find.byKey(ValueKey<String>('download-batch-$id')),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    });
  });

  group('整组删除', () {
    DownloadTaskEntry member(
      String id,
      String group, {
      DownloadTaskActions actions = const DownloadTaskActions(),
    }) => DownloadTaskEntry(
      id: id,
      title: id,
      kind: DownloadTaskKind.video,
      status: DownloadTaskStatus.completed,
      actions: actions,
      collectionKey: group,
      collectionTitle: group,
      builder: (BuildContext context) => DownloadTaskCard(
        key: ValueKey<String>(id),
        taskId: id,
        title: id,
        status: 'x',
        details: Text('details-$id'),
      ),
    );

    testWidgets('组头删除作用于整组（含折叠成员），不碰别的组', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      final List<String> deleted = <String>[];
      DownloadTaskActions deletable(String id) => DownloadTaskActions(
        delete: ({required bool deleteFiles}) async => deleted.add(id),
        deletesFiles: true,
      );
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          member('a1', 'group-a', actions: deletable('a1')),
          member('b1', 'group-b', actions: deletable('b1')),
          member('b2', 'group-b', actions: deletable('b2')),
        ]),
      );
      await tester.pumpAndSettle();
      await groupDownloadTasksBy(tester, 'collection');

      // 先折叠 group-b：组头删除说的是「这一组」，折叠不该改变范围。
      await tester.tap(
        find.byKey(const ValueKey<String>('download-group-collection:group-b')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('b1')), findsNothing);

      await tester.tap(
        find.byKey(
          const ValueKey<String>('download-group-delete-collection:group-b'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(t.download_batch_delete_confirm(n: 2)),
        findsOneWidget,
        reason: '确认框必须写明整组的真实条数',
      );
      await tester.tap(find.text(t.dialog_delete).last);
      await tester.pumpAndSettle();

      expect(deleted, <String>['b1', 'b2']);
    });

    testWidgets('组里混着不可删条目时确认框的 N 只算可删的', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      final List<String> deleted = <String>[];
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          member('plain', 'g'),
          member(
            'del',
            'g',
            actions: DownloadTaskActions(
              delete: ({required bool deleteFiles}) async => deleted.add('del'),
            ),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await groupDownloadTasksBy(tester, 'collection');

      await tester.tap(
        find.byKey(
          const ValueKey<String>('download-group-delete-collection:g'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(t.download_batch_delete_confirm(n: 1)),
        findsOneWidget,
      );
      await tester.tap(find.text(t.dialog_delete).last);
      await tester.pumpAndSettle();
      expect(deleted, <String>['del']);
    });

    testWidgets('组里没有可删条目时不摆删除按钮；选择态下也不摆', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          member('plain', 'group-plain'),
          member(
            'deletable',
            'group-del',
            actions: DownloadTaskActions(
              delete: ({required bool deleteFiles}) async {},
            ),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      await groupDownloadTasksBy(tester, 'collection');

      expect(
        find.byKey(
          const ValueKey<String>(
            'download-group-delete-collection:group-plain',
          ),
        ),
        findsNothing,
      );
      final Finder groupDelete = find.byKey(
        const ValueKey<String>('download-group-delete-collection:group-del'),
      );
      expect(groupDelete, findsOneWidget);

      await tapDownloadMore(tester, 'select');
      expect(groupDelete, findsNothing, reason: '选择态里删除走批量栏');
    });

    for (final double scale in <double>[1, 2]) {
      testWidgets('360 宽、文字放大 $scale 下组头带删除按钮不溢出', (WidgetTester tester) async {
        _viewport(tester, const Size(360, 800));
        await tester.pumpWidget(
          _host(<DownloadTaskEntry>[
            for (int i = 0; i < 12; i++)
              member(
                'm$i',
                'Re：从零开始的异世界生活 第四季 丧失篇',
                actions: DownloadTaskActions(
                  delete: ({required bool deleteFiles}) async {},
                ),
              ),
          ], scale: scale),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        // 窄屏的分组在「⋯」里，点开第二层再选。
        await groupDownloadTasksBy(tester, 'collection');
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('清除已完成', () {
    // 混合来源：每条记下被调了什么，断言「勾 / 不勾」各自只动该动的条目。
    late List<String> calls;

    DownloadTaskEntry entry(
      String id, {
      DownloadTaskStatus status = DownloadTaskStatus.completed,
      bool clear = false,
      bool delete = false,
      bool deletesFiles = false,
      bool seeding = false,
      bool removesLibrary = false,
      String? collectionKey,
    }) => DownloadTaskEntry(
      id: id,
      title: id,
      kind: DownloadTaskKind.video,
      status: status,
      seeding: seeding,
      collectionKey: collectionKey,
      collectionTitle: collectionKey,
      actions: DownloadTaskActions(
        clear: clear ? () async => calls.add('clear:$id') : null,
        delete: delete
            ? ({required bool deleteFiles}) async =>
                  calls.add('delete:$id:$deleteFiles')
            : null,
        deletesFiles: deletesFiles,
        deleteFilesRemovesLibraryEntries: removesLibrary,
      ),
      builder: (BuildContext context) => DownloadTaskCard(
        key: ValueKey<String>(id),
        taskId: id,
        title: id,
        status: 'x',
        details: Text('details-$id'),
      ),
    );

    /// 直链成品（只能清记录）/ video job 成品（只能连文件删，正在做种）/ 扩展源
    /// 成品（只能连文件删）/ 老 host 代下载成品（删不了文件、也没有清记录）/
    /// 进行中与失败的任务（不是「已完成」，一律不碰）。
    List<DownloadTaskEntry> mixed() => <DownloadTaskEntry>[
      entry('direct', clear: true),
      entry(
        'video',
        delete: true,
        deletesFiles: true,
        seeding: true,
        removesLibrary: true,
      ),
      entry('ext', delete: true, deletesFiles: true),
      entry('remote-old', delete: true),
      entry(
        'running',
        status: DownloadTaskStatus.active,
        clear: true,
        delete: true,
        deletesFiles: true,
      ),
      entry('failed', status: DownloadTaskStatus.attention, clear: true),
    ];

    final Finder deleteFilesRow = find.byKey(
      const ValueKey<String>('download-clear-completed-delete-files'),
    );
    final Finder confirm = find.byKey(
      const ValueKey<String>('download-clear-completed-confirm'),
    );

    setUp(() => calls = <String>[]);

    testWidgets('确认框写明数量与各类例外，且「同时删除文件」默认不勾', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(_host(mixed()));
      await tester.pumpAndSettle();
      await tapDownloadMore(tester, 'clearCompleted');

      expect(
        find.textContaining(t.download_clear_completed_confirm(n: 4)),
        findsOneWidget,
        reason: '只数已完成的 4 条，进行中 / 失败的不算',
      );
      expect(
        find.textContaining(
          t.download_clear_completed_confirm_needs_delete(n: 2),
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          t.download_clear_completed_confirm_keeps_files(n: 1),
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          t.download_clear_completed_confirm_unsupported(n: 1),
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(t.download_clear_completed_confirm_seeding(n: 1)),
        findsOneWidget,
      );
      expect(deleteFilesRow, findsOneWidget);
      expect(
        tester
            .widget<FushiCheckbox>(
              find.descendant(
                of: deleteFilesRow,
                matching: find.byType(FushiCheckbox),
              ),
            )
            .value,
        isFalse,
      );

      // 取消：什么都不动。
      await tester.tap(find.text(t.dialog_cancel).last);
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
    });

    testWidgets('不勾：有清记录能力的只清记录，只能连文件删的保持不动', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(_host(mixed()));
      await tester.pumpAndSettle();
      await tapDownloadMore(tester, 'clearCompleted');
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(calls, <String>[
        'clear:direct',
      ], reason: 'video job / 扩展源的 delete 会联动删库行、摘种子，不能拿来冒充清记录');
      expect(
        find.textContaining(t.download_clear_completed_result_cleared(n: 1)),
        findsOneWidget,
      );
      expect(
        find.textContaining(t.download_clear_completed_result_untouched(n: 3)),
        findsOneWidget,
      );
    });

    testWidgets('勾选：能删文件的连文件删，删不了的只清记录，两样都不行的不动', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(_host(mixed()));
      await tester.pumpAndSettle();
      await tapDownloadMore(tester, 'clearCompleted');
      await tester.tap(deleteFilesRow);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(
        calls,
        unorderedEquals(<String>[
          'delete:video:true',
          'delete:ext:true',
          'clear:direct',
        ]),
        reason: '老 host 的 delete 删不删数据由它自己决定，勾了也不碰',
      );
      expect(
        find.textContaining(
          t.download_clear_completed_result_files_deleted(n: 2),
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(t.download_clear_completed_result_kept_files(n: 1)),
        findsOneWidget,
      );
      expect(
        find.textContaining(t.download_clear_completed_result_untouched(n: 1)),
        findsOneWidget,
      );
    });

    testWidgets('勾选且含 video job 时才说明视频会从媒体库移除', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      final Finder note = find.text(
        t.download_clear_completed_confirm_removes_library,
      );
      await tester.pumpWidget(_host(mixed()));
      await tester.pumpAndSettle();
      await tapDownloadMore(tester, 'clearCompleted');
      expect(note, findsNothing, reason: '不勾不会删库条目，不该提前说');
      await tester.tap(deleteFilesRow);
      await tester.pumpAndSettle();
      expect(note, findsOneWidget);
      await tester.tap(deleteFilesRow);
      await tester.pumpAndSettle();
      expect(note, findsNothing);
      await tester.tap(find.text(t.dialog_cancel).last);
      await tester.pumpAndSettle();

      // 只有扩展源成品（删文件不联动删库）：勾了也不说。
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          entry('ext-only', delete: true, deletesFiles: true),
        ]),
      );
      await tester.pumpAndSettle();
      await tapDownloadMore(tester, 'clearCompleted');
      await tester.tap(deleteFilesRow);
      await tester.pumpAndSettle();
      expect(note, findsNothing);
      expect(calls, isEmpty);
    });

    testWidgets('没有一条能删文件时不摆勾选框', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          entry('direct-a', clear: true),
          entry('direct-b', clear: true),
        ]),
      );
      await tester.pumpAndSettle();
      await tapDownloadMore(tester, 'clearCompleted');
      expect(deleteFilesRow, findsNothing);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(
        calls,
        unorderedEquals(<String>['clear:direct-a', 'clear:direct-b']),
      );
    });

    testWidgets('没有已完成任务时不显示入口', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          entry('failed', status: DownloadTaskStatus.attention, clear: true),
          entry('cancelled', status: DownloadTaskStatus.cancelled, clear: true),
        ]),
      );
      await tester.pumpAndSettle();
      await openDownloadMoreMenu(tester);
      expect(downloadMoreItem('select'), findsOneWidget);
      expect(downloadMoreItem('clearCompleted'), findsNothing);
    });

    testWidgets('折叠分组里的已完成任务不被卷进来', (WidgetTester tester) async {
      _viewport(tester, _batchViewport);
      await tester.pumpWidget(
        _host(<DownloadTaskEntry>[
          entry('shown', clear: true, collectionKey: 'group-a'),
          entry('hidden', clear: true, collectionKey: 'group-b'),
        ]),
      );
      await tester.pumpAndSettle();
      await groupDownloadTasksBy(tester, 'collection');

      await tester.tap(
        find.byKey(const ValueKey<String>('download-group-collection:group-b')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('hidden')), findsNothing);

      await tapDownloadMore(tester, 'clearCompleted');
      expect(
        find.textContaining(t.download_clear_completed_confirm(n: 1)),
        findsOneWidget,
      );
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(calls, <String>['clear:shown']);
    });
  });
}

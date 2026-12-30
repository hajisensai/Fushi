import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/games_library_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';

import '../helpers/dart_decl_ast.dart' show DartSource;
import '../helpers/test_platform_services.dart';

/// BUG-1911：「刚开始下载的、下载一半的应该也进到库里面占位。否则不知道是否加入了，
/// 毕竟发现已经获取到对应的名称和封面了」（用户 2026-08-28）。
///
/// **刻意不往 `Galgames` 表写占位行**：那张表的 `exePath` 是 NOT NULL、且没有任何状态列
/// ——一行存在就等于「本机有一个可启动的 exe」。为占位造一行意味着要么写个假路径，
/// 要么加 schema 列 + 迁移，还得回答「下载失败/取消后这行归谁删」「同步与墓碑怎么算」。
/// 而下载队列本身就是这些条目此刻的唯一真相源，并且随手带着用户说的那两样东西
/// （`item.title` / `item.coverUrl`）。所以占位是**渲染**出来的、不是**存**出来的：
/// 下载完成走既有入库路径落成真条目，失败/取消则自然消失。
DiscoveryResourceItem _item({
  required String title,
  DiscoveryMediaKind kind = DiscoveryMediaKind.game,
  String? coverUrl,
}) => DiscoveryResourceItem(
  sourceId: 'alist-demo',
  title: title,
  id: title,
  kind: kind,
  payloadKind: DiscoveryPayloadKind.httpFile,
  coverUrl: coverUrl,
);

DiscoveryDownloadTask _task({
  required String title,
  DiscoveryMediaKind kind = DiscoveryMediaKind.game,
  DiscoveryDownloadStatus status = DiscoveryDownloadStatus.running,
  int receivedBytes = 0,
  int? totalBytes,
  String? coverUrl,
}) => DiscoveryDownloadTask.forTesting(
  item: _item(title: title, kind: kind, coverUrl: coverUrl),
  status: status,
  receivedBytes: receivedBytes,
  totalBytes: totalBytes,
);

/// 队列可注入的 [AppModel]：真队列（真 `enqueue` / 真 `tasks` / 真 notify），只是
/// payload 解析永不完成，任务因此稳定停在「在途」——库页要的正是这个状态。
class _QueuedAppModel extends AppModel {
  _QueuedAppModel() : super(testPlatformServices());

  @override
  DiscoveryHost createDiscoveryHost() => _QueuedDiscovery(this);

  late final DiscoveryDownloadQueue _queue = DiscoveryDownloadQueue(
    resolvePayload: (DiscoveryResourceItem item) =>
        Completer<DiscoveryPayload>().future,
    importer: (DiscoveryDownloadTask task, File file) async =>
        const DiscoveryImportOutcome(),
  );
}

class _QueuedDiscovery extends DiscoveryHost {
  _QueuedDiscovery(this._owner) : super(_owner);

  final _QueuedAppModel _owner;

  @override
  DiscoveryDownloadQueue get discoveryDownloadQueue => _owner._queue;
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  group('pendingGameDownloads', () {
    test('只收「游戏域 + 尚未结束」的任务', () {
      final List<DiscoveryDownloadTask> tasks = <DiscoveryDownloadTask>[
        _task(title: '在下', status: DiscoveryDownloadStatus.running),
        _task(title: '排队', status: DiscoveryDownloadStatus.queued),
        _task(title: '重试', status: DiscoveryDownloadStatus.waitingRetry),
        // 已完成的会走既有入库路径变成真条目，再占位就是重复。
        _task(title: '完成', status: DiscoveryDownloadStatus.done),
        _task(title: '失败', status: DiscoveryDownloadStatus.failed),
        _task(title: '取消', status: DiscoveryDownloadStatus.cancelled),
        // 别的媒体域的下载不该出现在游戏库里。
        _task(title: '一本书', kind: DiscoveryMediaKind.novel),
      ];

      expect(
        pendingGameDownloads(
          tasks,
        ).map((DiscoveryDownloadTask t) => t.item.title).toList(),
        <String>['在下', '排队', '重试'],
      );
    });
  });

  group('gameDownloadBlockTasks', () {
    test('下载块列「游戏域 + 在途」加上失败的，完成 / 取消 / 别的域不列', () {
      final List<DiscoveryDownloadTask> tasks = <DiscoveryDownloadTask>[
        _task(title: '在下', status: DiscoveryDownloadStatus.running),
        _task(title: '排队', status: DiscoveryDownloadStatus.queued),
        _task(title: '重试', status: DiscoveryDownloadStatus.waitingRetry),
        _task(title: '完成', status: DiscoveryDownloadStatus.done),
        // 失败是用户必须知道的真实状态（重试 / 清除在下载页），不能悄悄消失。
        _task(title: '失败', status: DiscoveryDownloadStatus.failed),
        _task(title: '取消', status: DiscoveryDownloadStatus.cancelled),
        _task(title: '一本书', kind: DiscoveryMediaKind.novel),
      ];

      expect(
        gameDownloadBlockTasks(
          tasks,
        ).map((DiscoveryDownloadTask t) => t.item.title).toList(),
        <String>['在下', '排队', '重试', '失败'],
      );
    });
  });

  group('pendingGameDownloadLabel', () {
    test('下载中有总大小时是「下载中 · 百分比」', () {
      expect(
        pendingGameDownloadLabel(
          _task(title: 'x', receivedBytes: 250, totalBytes: 1000),
        ),
        '${t.game_library_downloading} · 25%',
      );
    });

    test('总大小未知时退回「下载中」而不是显示 NaN/0%', () {
      expect(
        pendingGameDownloadLabel(_task(title: 'x')),
        t.game_library_downloading,
      );
      expect(gameDownloadProgress(_task(title: 'x')), isNull);
    });

    test('排队 / 重试 / 失败各有自己的文案', () {
      expect(
        pendingGameDownloadLabel(
          _task(title: 'x', status: DiscoveryDownloadStatus.queued),
        ),
        t.game_library_download_queued,
      );
      expect(
        pendingGameDownloadLabel(
          _task(title: 'x', status: DiscoveryDownloadStatus.waitingRetry),
        ),
        t.game_library_download_retrying,
      );
      expect(
        pendingGameDownloadLabel(
          _task(title: 'x', status: DiscoveryDownloadStatus.failed),
        ),
        t.game_library_download_failed,
      );
    });
  });

  Future<void> pumpBlock(
    WidgetTester tester,
    List<DiscoveryDownloadTask> tasks, {
    VoidCallback? onOpen,
    double width = 900,
  }) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: FushiFocusRoot(
            child: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: width,
                  child: GameDownloadsBlock(tasks: tasks, onOpen: onOpen),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('下载块：头行项数 + 外部来源标，逐项是发现页名称 + 真实状态 + 进度条', (
    WidgetTester tester,
  ) async {
    await pumpBlock(tester, <DiscoveryDownloadTask>[
      _task(title: '9-nine-', receivedBytes: 500, totalBytes: 1000),
      _task(title: '坏了', status: DiscoveryDownloadStatus.failed),
    ]);

    expect(find.text(t.game_library_downloads_title(n: 2)), findsOneWidget);
    expect(
      find.text(t.download_source_external),
      findsOneWidget,
      reason: '第三方资源站来源要保留风险提示（10-09）',
    );
    expect(
      find.text('9-nine-'),
      findsOneWidget,
      reason: '名称必须来自发现页条目 —— 用户正是靠它确认「加进来了」',
    );
    expect(find.text('${t.game_library_downloading} · 50%'), findsOneWidget);
    expect(find.text(t.game_library_download_failed), findsOneWidget);
    final FushiLinearProgressIndicator bar = tester
        .widget<FushiLinearProgressIndicator>(
          find.byType(FushiLinearProgressIndicator),
        );
    expect(bar.value, closeTo(0.5, 0.001), reason: '只有下载中的那项画进度条');
    // 没给入口（iOS 商店合规没有下载中心 / 宿主没接）时不画「打开下载」。
    expect(
      find.byKey(const ValueKey<String>('games_downloads_open')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('「打开下载 ›」可用焦点 + Enter 触发', (WidgetTester tester) async {
    int opened = 0;
    await pumpBlock(tester, <DiscoveryDownloadTask>[
      _task(title: '9-nine-'),
    ], onOpen: () => opened++);

    final Finder open = find.byKey(
      const ValueKey<String>('games_downloads_open'),
    );
    expect(open, findsOneWidget);
    final FocusNode node = Focus.of(
      tester.element(
        find.descendant(of: open, matching: find.byType(Text)).first,
      ),
    );
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(opened, 1);
  });

  testWidgets('窄屏放不下时横向滑动，不挤压条目', (WidgetTester tester) async {
    await pumpBlock(tester, <DiscoveryDownloadTask>[
      for (int i = 0; i < 4; i++) _task(title: 'game-$i'),
    ], width: 360);

    expect(
      find.byKey(const ValueKey<String>('games_downloads_strip')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有封面时不崩，退回按标题生成的封面', (WidgetTester tester) async {
    await pumpBlock(tester, <DiscoveryDownloadTask>[_task(title: '无封面')]);

    expect(tester.takeException(), isNull);
    expect(find.byType(FushiGeneratedCover), findsOneWidget);
  });

  test('占位是渲染出来的，不是往 Galgames 表写假行（BUG-1911）', () {
    final String page = File(
      'lib/src/pages/implementations/games_library_page.dart',
    ).readAsStringSync();

    // 库页必须跟着下载队列刷新，否则占位卡不会随进度更新/消失。
    // 经 StateResourceScope 的 listenTo 登记（BUG-5604）：dispose 与挂载失败共用
    // 一份撤销，页面销毁后队列不再持有回调。
    expect(
      RegExp(
        r'listenTo\(\s*EngineListenable\(\s*_appModel\.discoveryHost\.discoveryDownloadQueue\s*\),\s*_refresh,',
      ).hasMatch(page),
      isTrue,
      reason: '监听必须登记解绑，否则页面销毁后队列还持有回调',
    );

    // 占位路径绝不能碰写库原语 —— 那正是本条刻意避开的设计。
    final DartSource ast = DartSource.library(
      'lib/src/pages/implementations/games_library_page.dart',
    );
    final String body = <String>[
      ast.bodyCode('pendingGameDownloads'),
      ast.bodyCode('gameDownloadBlockTasks'),
      ast.typeCode('GameDownloadsBlock'),
      ast.typeCode('_GameDownloadItem'),
    ].join('\n');
    for (final String writer in <String>[
      'upsertGalgame(',
      'addAll(',
      'setGames(',
      'newGalgameEntryFromExe(',
    ]) {
      expect(
        body.contains(writer),
        isFalse,
        reason:
            '占位不得调用写库原语 $writer —— Galgames.exePath 是 NOT NULL，'
            '为占位造行等于埋下孤儿数据',
      );
    }
  });

  // ---------------------------------------------------------------------------
  // 真 [GamesLibraryPage] 的三条渲染分支：占位与「库里有什么 / 筛出了什么」正交。
  //
  // 首版把占位 sliver 挂在网格构造内部，于是 `_games.isEmpty`（空态）和
  // `visible.isEmpty`（无匹配态）这两条分支上占位整个消失——而空库首次下载恰恰
  // 是用户提这条需求的场景本身（「否则不知道是否加入了」）。纯函数测不到它：
  // `pendingGameDownloads` 在坏版本里照样返回正确的列表，坏的是谁去渲染它。
  // ---------------------------------------------------------------------------
  group('GamesLibraryPage 占位与库内容并列', () {
    late Directory tmpDir;

    Future<_QueuedAppModel> buildModel(List<GalgameEntry> games) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final PreferencesRepository prefsRepo = PreferencesRepository(db);
      await prefsRepo.loadFromDb();
      tmpDir = Directory.systemTemp.createTempSync('fushi_games_pending_');
      addTearDown(() {
        try {
          tmpDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final _QueuedAppModel appModel = _QueuedAppModel()
        ..wireLocalAudioForTesting(
          prefsRepo: prefsRepo,
          databaseDirectory: tmpDir,
        )
        ..wireDatabaseForTesting(db);
      await appModel.setGalgames(games);
      return appModel;
    }

    /// 真入队一条游戏下载（走 [DiscoveryDownloadQueue.enqueue]，不是伪造 tasks）。
    void enqueueGame(_QueuedAppModel appModel, String title) {
      final bool added = appModel.discoveryHost.discoveryDownloadQueue.enqueue(
        _item(title: title),
        destinationDir: tmpDir.path,
      );
      expect(added, isTrue, reason: '入队失败的话后面断言的「占位可见」就是空转');
    }

    Future<void> pumpPage(WidgetTester tester, _QueuedAppModel appModel) async {
      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      FushiToast.navigatorKey = navKey;
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[appProvider.overrideWith((_) => appModel)],
          child: TranslationProvider(
            child: MaterialApp(
              navigatorKey: navKey,
              home: const FushiFocusRoot(child: GamesLibraryPage()),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    GalgameEntry game(String id, String name) => GalgameEntry(
      id: id,
      name: name,
      exePath: 'Z:\\$id\\$name.exe',
      workdir: 'Z:\\$id',
      addedAt: DateTime(2026),
    );

    testWidgets('空库 + 在途下载：占位与空态同屏，占位不被空态吃掉', (WidgetTester tester) async {
      final _QueuedAppModel appModel = await buildModel(<GalgameEntry>[]);
      enqueueGame(appModel, '9-nine-');
      await pumpPage(tester, appModel);

      expect(
        find.text(t.game_empty),
        findsOneWidget,
        reason: '库确实是空的，空态引导必须还在',
      );
      expect(
        find.byKey(const ValueKey<String>('games_pending_downloads')),
        findsOneWidget,
        reason: '空库首次下载正是用户提这条需求的场景，占位必须在场',
      );
      expect(find.text('9-nine-'), findsOneWidget, reason: '占位卡要显示发现页拿到的名称');
    });

    testWidgets('筛选后无匹配 + 在途下载：占位与无匹配态同屏', (WidgetTester tester) async {
      final _QueuedAppModel appModel = await buildModel(<GalgameEntry>[
        game('g1', 'alpha'),
      ]);
      enqueueGame(appModel, 'beta-downloading');
      await pumpPage(tester, appModel);
      // 先确认未筛选时库内容在场，避免下面的断言在「页面根本没渲染」上假绿。
      expect(find.text('alpha'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'zzz-no-such-game');
      await tester.pump();

      expect(find.text('alpha'), findsNothing, reason: '搜索必须真的把库条目筛掉');
      expect(
        find.text(t.game_no_match),
        findsOneWidget,
        reason: '库里有东西只是被筛掉了，必须是无匹配态而不是空态',
      );
      expect(
        find.byKey(const ValueKey<String>('games_pending_downloads')),
        findsOneWidget,
        reason: '在途下载还不在库里，本就不该被库的筛选条件筛掉',
      );
      expect(find.text('beta-downloading'), findsOneWidget);
    });

    testWidgets('库里有匹配项 + 在途下载：占位排在库内容之前', (WidgetTester tester) async {
      final _QueuedAppModel appModel = await buildModel(<GalgameEntry>[
        game('g1', 'alpha'),
      ]);
      enqueueGame(appModel, 'beta-downloading');
      await pumpPage(tester, appModel);

      expect(find.text('alpha'), findsOneWidget);
      expect(find.text('beta-downloading'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('beta-downloading')).dy,
        lessThan(tester.getTopLeft(find.text('alpha')).dy),
        reason: '用户刚点完下载，第一眼要能确认「加进来了」',
      );
    });
  });
}

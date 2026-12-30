import 'dart:async';
import 'dart:convert' show base64Decode;
import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/floating_ball/app_floating_ball_host.dart';
import 'package:fushi/src/floating_ball/floating_ball_channel.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart';
import 'package:fushi/src/floating_ball/floating_ball_scene.dart';
import 'package:fushi/src/lookup/global_lookup_channel.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/global_lookup_render.dart' show OverlayNotice;
import 'package:fushi/src/lookup/main_window_excursion.dart'
    show LookupCardSuspension, OverlayExcursionContext;
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart'
    show OverlayMiningHandler;
import 'package:fushi/src/media/audiobook/floating_lyric_lookup_host.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_clip.dart'
    show CrossAppAudioSnapshot;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/ocr/google_lens_screen_ocr.dart';
import 'package:fushi/src/ocr/local_screen_ocr.dart';
import 'package:fushi/src/ocr/screen_ocr_engine.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi/src/pages/implementations/feedback/feedback_center_page.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/feedback/feedback_service.dart';
import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_floating_ball.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart'
    show DesktopLookupService, MainWindowPlacement, MainWindowPresentation;
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/inert_profile_repository.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/real_until.dart';

class _ReadyAppModel extends AppModel {
  _ReadyAppModel() : super(testPlatformServices()) {
    themeNotifier = _ReadyAppModelTheme();
  }

  @override
  bool get isInitialised => true;
}

/// [_ReadyAppModel] 覆写的 [ThemeNotifier] 成员。
class _ReadyAppModelTheme extends Fake
    with ChangeNotifier
    implements ThemeNotifier {
  // 桩没有主题子系统；宿主读它决定球要不要动画。
  @override
  bool get einkMode => false;
}

/// 两份配置（Default 激活中 + Lapis）的配置仓库桩：只答视图模型首装与悬浮球
/// 「切换配置」要读的几样。
class _TwoProfilesRepository extends InertProfileRepository {
  _TwoProfilesRepository()
    : super(
        profiles: const <ProfileRow>[
          ProfileRow(id: 1, name: 'Default', createdAt: 0, updatedAt: 0),
          ProfileRow(id: 2, name: 'Lapis', createdAt: 0, updatedAt: 0),
        ],
      );
}

/// 只记下切到了哪份配置的视图模型（真切换要整套 Anki / 偏好重装，不是这里测的）。
class _RecordingProfileViewModel extends ProfileViewModel {
  _RecordingProfileViewModel(ProfileRepository repo)
    : super(repo, () async {}, ProfileDraftCoordinator());

  final List<int> switched = <int>[];

  @override
  Future<void> switchProfile(int profileId) async => switched.add(profileId);
}

ReaderHeaderAction _action(String key) => ReaderHeaderAction(
  key: ValueKey<String>(key),
  icon: Icons.play_arrow,
  label: key,
  onPressed: () {},
);

/// 视频场景：登记播放 / 暂停与收藏两颗专属按钮。
Widget _videoScene() => FloatingBallScene(
  scope: FloatingBallScope.video,
  actions: <String, ReaderHeaderAction>{
    'play_pause': _action('scene_play_pause'),
    'favorite': _action('scene_favorite'),
  },
);

void main() {
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late _ReadyAppModel appModel;
  late Directory storeDir;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    FloatingBallSceneRegistry.instance.debugReset();
    FloatingLyricLookupNotifier.instance.debugReset();
    DesktopLookupService.instance.clearPending();
    // 通道回调是进程级一次性安装：不重置的话后面的用例里原生消息会打到前一个
    // 用例已销毁的宿主上。
    FloatingBallChannel.debugResetHandler();
    pendingExternalLookup.value = null;
    pendingSystemOcrSetup.value = false;
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_floating_ball');
    appModel = _ReadyAppModel()
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir)
      ..wireDatabaseForTesting(db);
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
  });

  Future<void> pumpHost(
    WidgetTester tester, {
    Widget? home,
    List<Override> extraOverrides = const <Override>[],
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => appModel),
          ...extraOverrides,
        ],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: appModel.navigatorKey,
            navigatorObservers: <NavigatorObserver>[floatingBallRouteObserver],
            home: Scaffold(body: home ?? const SizedBox()),
            builder: (BuildContext context, Widget? child) =>
                Stack(children: <Widget>[child!, const AppFloatingBallHost()]),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder ball() =>
      find.byKey(const ValueKey<String>('fushi_app_floating_ball'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<void> expand(WidgetTester tester) async {
    await tester.tap(byKey('fushi_reader_floating_ball_icon'));
    await tester.pumpAndSettle();
  }

  testWidgets('默认开着应用内悬浮球；没有场景的页面只有全局按钮', (WidgetTester tester) async {
    await pumpHost(tester);
    expect(ball(), findsOneWidget);
    await expand(tester);
    expect(byKey('floating_ball_action_lookup'), findsOneWidget);
    expect(byKey('floating_ball_action_clipboard'), findsOneWidget);
    // 截屏识字：移动端都有，桌面要有全局查词卡（反馈 3cmHoDVrjN）。
    expect(
      byKey('floating_ball_action_screen_ocr'),
      Platform.isAndroid ||
              Platform.isIOS ||
              (isDesktopSystemBallPlatform &&
                  GlobalLookupController.isSupported)
          ? findsOneWidget
          : findsNothing,
    );
    // 拍照查词只有 Android / iOS 有（桌面没有相机入口）。
    expect(
      byKey('floating_ball_action_camera_ocr'),
      Platform.isAndroid || Platform.isIOS ? findsOneWidget : findsNothing,
    );
    // 应用外查词（独立查词窗）在应用内出厂不勾：在 Fushi 里它与「查词」重复。
    expect(byKey('floating_ball_action_popup_lookup'), findsNothing);
    // 立即同步出厂不勾（多数人没配同步），要在设置里自己勾上。
    expect(byKey('floating_ball_action_sync'), findsNothing);
    // 反馈出厂勾上、各平台都有（打开反馈中心并附当前画面截图）。
    expect(byKey('floating_ball_action_feedback'), findsOneWidget);
  });

  testWidgets('设置里关掉应用内悬浮球：不画球', (WidgetTester tester) async {
    await prefs.setFloatingBallInApp(false);
    await pumpHost(tester, home: _videoScene());
    await tester.pump();
    expect(ball(), findsNothing);
  });

  testWidgets('出厂：场景专属按钮排在全局按钮前面', (WidgetTester tester) async {
    await pumpHost(tester, home: _videoScene());
    await tester.pump();
    await expand(tester);
    final Finder play = byKey('scene_play_pause');
    final Finder lookup = byKey('floating_ball_action_lookup');
    expect(play, findsOneWidget);
    expect(byKey('scene_favorite'), findsOneWidget);
    expect(lookup, findsOneWidget);
    // 竖排：列表里越靠前越在上面。
    expect(tester.getCenter(play).dy, lessThan(tester.getCenter(lookup).dy));
    // 媒体页出厂只带「查词」与「反馈」：与当前视频无关的应用外入口不进来（截图
    // 反馈：漫画页一长列应用外按钮）。
    expect(byKey('floating_ball_action_feedback'), findsOneWidget);
    for (final String id in <String>[
      'popup_lookup',
      'clipboard',
      'screen_ocr',
      'camera_ocr',
    ]) {
      expect(byKey('floating_ball_action_$id'), findsNothing, reason: id);
    }
  });

  testWidgets('只显示为当前场景勾选的按钮', (WidgetTester tester) async {
    await prefs.setFloatingBallButtons(FloatingBallScope.video, <String>[
      'favorite',
      'clipboard',
    ]);
    await pumpHost(tester, home: _videoScene());
    await tester.pump();
    await expand(tester);
    expect(byKey('scene_favorite'), findsOneWidget);
    expect(byKey('floating_ball_action_clipboard'), findsOneWidget);
    expect(byKey('scene_play_pause'), findsNothing);
    expect(byKey('floating_ball_action_lookup'), findsNothing);
  });

  testWidgets('各场景的勾选互不影响', (WidgetTester tester) async {
    // 「其它页面」只留剪贴板，视频场景仍按出厂（专属按钮 + 查词）。
    await prefs.setFloatingBallButtons(FloatingBallScope.general, <String>[
      'clipboard',
    ]);
    await pumpHost(tester, home: _videoScene());
    await tester.pump();
    await expand(tester);
    expect(byKey('scene_play_pause'), findsOneWidget);
    expect(byKey('floating_ball_action_lookup'), findsOneWidget);
    expect(byKey('floating_ball_action_clipboard'), findsNothing);
  });

  testWidgets('切换配置按钮：文案仍是「切换配置」，当前配置名只进悬停提示', (WidgetTester tester) async {
    // 回归（PR #2565 审查）：按钮文案曾被换成当前配置名，标签胶囊里只剩
    // 「Default」，看不出按下去是「切换」。
    await prefs.setFloatingBallButtons(FloatingBallScope.general, <String>[
      'switch_profile',
    ]);
    await prefs.setFloatingBallShowLabels(true);
    final ProfileRepository repo = _TwoProfilesRepository();
    await pumpHost(
      tester,
      extraOverrides: <Override>[
        profileRepositoryProvider.overrideWith((Ref ref) => repo),
        profileViewModelProvider.overrideWith(
          (Ref ref) => _RecordingProfileViewModel(repo),
        ),
      ],
    );
    await tester.pumpAndSettle();
    await expand(tester);
    final ReaderHeaderAction action = tester
        .widget<ReaderFloatingBall>(find.byType(ReaderFloatingBall))
        .actions
        .singleWhere(
          (ReaderHeaderAction a) =>
              a.key ==
              const ValueKey<String>('floating_ball_action_switch_profile'),
        );
    expect(action.label, t.floating_ball_action_switch_profile);
    expect(
      action.tooltipText,
      t.floating_ball_action_switch_profile_tooltip(name: 'Default'),
    );
    expect(find.text(t.floating_ball_action_switch_profile), findsOneWidget);
    expect(find.text('Default'), findsNothing, reason: '配置名不当按钮文案');
  });

  testWidgets('勾选了但页面此刻没提供的专属按钮跳过', (WidgetTester tester) async {
    await prefs.setFloatingBallButtons(FloatingBallScope.manga, <String>[
      'chapters',
      'next',
    ]);
    await pumpHost(
      tester,
      home: FloatingBallScene(
        scope: FloatingBallScope.manga,
        actions: <String, ReaderHeaderAction>{'next': _action('scene_next')},
      ),
    );
    await tester.pump();
    await expand(tester);
    expect(byKey('scene_next'), findsOneWidget);
  });

  testWidgets('一颗按钮都不剩就不画球', (WidgetTester tester) async {
    await prefs.setFloatingBallButtons(
      FloatingBallScope.general,
      const <String>[],
    );
    await pumpHost(tester);
    expect(ball(), findsNothing);
  });

  testWidgets('剪贴板查词把剪贴板文字交给应用内查词弹窗', (WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async => call.method == 'Clipboard.getData'
          ? <String, Object?>{'text': ' 猫 '}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpHost(tester);
    await expand(tester);
    await tester.tap(byKey('floating_ball_action_clipboard'));
    await tester.pump();
    // 整段文字走主窗查词页（源文本条显示全文），不是下标 0 的单词查词。
    expect(DesktopLookupService.instance.pendingText, '猫');
    expect(FloatingLyricLookupNotifier.instance.consume(), isNull);
  });

  testWidgets('立即同步走与设置页同一个手动同步入口（已有同步在跑时只提示）', (WidgetTester tester) async {
    // 已有一轮同步在跑：统一入口第一步就返回 busy 并提示，不碰同步通道——用它
    // 证明按钮接的是 runManualSyncWithFeedback 而不是另起一套。
    syncInProgress.value = true;
    addTearDown(() => syncInProgress.value = false);
    await prefs.setFloatingBallButtons(FloatingBallScope.general, <String>[
      'sync',
    ]);
    await pumpHost(tester);
    await expand(tester);
    await tester.tap(byKey('floating_ball_action_sync'));
    await tester.pump();
    expect(find.text(t.sync_now_busy), findsOneWidget);
  });

  testWidgets('反馈按钮打开反馈中心', (WidgetTester tester) async {
    await prefs.setFloatingBallButtons(FloatingBallScope.general, <String>[
      'feedback',
    ]);
    // 反馈中心读排行榜账户（开发者入口）与本机回执：换成不联网的测试实例。
    final LeaderboardService board = LeaderboardService(
      database: () => throw StateError('no database'),
      supportRoot: () async => storeDir,
      profileId: () async => 1,
      httpClientFactory: () async => MockClient(
        (http.Request _) async => http.Response('{"items":[]}', 200),
      ),
    );
    await pumpHost(
      tester,
      extraOverrides: <Override>[
        leaderboardServiceProvider.overrideWith((Ref _) => board),
        feedbackServiceProvider.overrideWith(
          (Ref _) => FeedbackService(
            supportRoot: () async => storeDir,
            client: board.feedbackClient,
          ),
        ),
      ],
    );
    await expand(tester);
    await tester.tap(byKey('floating_ball_action_feedback'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(FeedbackCenterPage), findsOneWidget);
  });

  testWidgets('场景勾选里去掉反馈：球上没有反馈按钮', (WidgetTester tester) async {
    await prefs.setFloatingBallButtons(FloatingBallScope.general, <String>[
      'lookup',
    ]);
    await pumpHost(tester);
    await expand(tester);
    expect(byKey('floating_ball_action_feedback'), findsNothing);
  });

  testWidgets('球外的空白处点击照常落到底下页面', (WidgetTester tester) async {
    int taps = 0;
    await pumpHost(
      tester,
      home: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
        child: const SizedBox.expand(),
      ),
    );
    expect(ball(), findsOneWidget);
    await tester.tapAt(const Offset(40, 40));
    expect(taps, 1);
  });

  // BUG-3781：底下页面用 Listener 计数，模拟阅读器正文 WebView（Windows fork 的
  // 指针转发就是一层 Listener，不进手势竞技场，只要被命中就收到按下）。球被点中时
  // 整个宿主必须向根 Stack 报「已命中」，按下不能再落到下层页面。
  testWidgets('BUG-3781：点球展开 / 收起，按下不落到底下页面', (WidgetTester tester) async {
    int pageDowns = 0;
    await pumpHost(
      tester,
      home: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => pageDowns++,
        child: const SizedBox.expand(),
      ),
    );
    expect(ball(), findsOneWidget);
    await expand(tester);
    expect(pageDowns, 0, reason: '点球展开：按下被球吃掉，不该到正文');
    // 展开后球变成关闭钮、整球回到视口内：再点一下收起，同样不该到正文。
    await expand(tester);
    expect(pageDowns, 0, reason: '点展开态的球收起：同样不该到正文');
    // 对照：球外空白照常落到页面，证明计数器本身是通的。
    await tester.tapAt(const Offset(40, 40));
    expect(pageDowns, 1);
  });

  testWidgets('场景要求隐藏时不画球', (WidgetTester tester) async {
    await pumpHost(
      tester,
      home: const FloatingBallScene(
        scope: FloatingBallScope.video,
        actions: <String, ReaderHeaderAction>{},
        hideBall: true,
      ),
    );
    await tester.pump();
    expect(ball(), findsNothing);
  });

  testWidgets('BUG-2906：原生报系统 OCR 模型未就绪 → 就绪后弹出模型配置，而不是只提示', (
    WidgetTester tester,
  ) async {
    // 通道回调只在有系统球 / 截屏识字的平台装；测试机按桌面装上。
    debugDesktopSystemBallPlatformOverride = true;
    addTearDown(() => debugDesktopSystemBallPlatformOverride = null);
    // Android 原生侧：模型还没由 Play 服务取下。
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      kSystemOcrChannel,
      (MethodCall call) async => call.method == 'modelStatus'
          ? <String, Object?>{'status': 'missing'}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        kSystemOcrChannel,
        null,
      ),
    );
    await pumpHost(tester);
    expect(find.text(t.ocr_system_model_title), findsNothing);

    final ByteData message = const StandardMethodCodec().encodeMethodCall(
      const MethodCall('openSystemOcrSetup'),
    );
    await tester.runAsync(() async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        FloatingBallChannel.channel.name,
        message,
        (_) {},
      );
    });
    await tester.pump();
    await tester.pumpAndSettle();
    expect(pendingSystemOcrSetup.value, isFalse);
    expect(find.text(t.ocr_system_model_title), findsOneWidget);
    expect(find.text(t.ocr_system_model_missing), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('system_ocr_setup_download')),
      findsOneWidget,
    );
  });

  testWidgets('外部查词（深链 / App Intent）在就绪后交给查词弹窗', (WidgetTester tester) async {
    await pumpHost(tester);
    deliverExternalLookup(' 犬 ');
    await tester.pump();
    await tester.pump();
    expect(pendingExternalLookup.value, isNull);
    expect(DesktopLookupService.instance.pendingText, '犬');
  });

  testWidgets('关闭键只收起这一页：弹对话框仍收着，离开再回来自动恢复，不改设置', (WidgetTester tester) async {
    await pumpHost(tester, home: _videoScene());
    await tester.pump();
    await expand(tester);
    final Finder close = byKey('floating_ball_action_close');
    expect(close, findsOneWidget);
    // 离球最远：比任何勾选的按钮都靠上。
    expect(
      tester.getCenter(close).dy,
      lessThan(tester.getCenter(byKey('scene_play_pause')).dy),
    );
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(ball(), findsNothing);
    expect(prefs.floatingBallInApp, isTrue, reason: '「这次不要，之后要」：不动设置');

    // 同一页上弹对话框：人还在这页，球仍收着。
    final NavigatorState nav = appModel.navigatorKey.currentState!;
    showDialog<void>(
      context: nav.context,
      builder: (BuildContext context) => const AlertDialog(content: Text('d')),
    );
    await tester.pumpAndSettle();
    expect(ball(), findsNothing);
    nav.pop();
    await tester.pumpAndSettle();
    expect(ball(), findsNothing);

    // 离开这一页（进别的页面）：恢复。
    nav.push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const Scaffold(body: SizedBox()),
      ),
    );
    await tester.pumpAndSettle();
    expect(ball(), findsOneWidget);

    // 回到视频页：也照常在（这次关掉的已经过去了）。
    nav.pop();
    await tester.pumpAndSettle();
    expect(ball(), findsOneWidget);
  });

  /// 把 app 切到后台再切回来（按真实的生命周期顺序逐级走）。
  Future<void> backgroundAndReturn(WidgetTester tester) async {
    for (final AppLifecycleState state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
  }

  testWidgets('自动恢复含应用内：本页关掉的球从后台回到 Fushi 时恢复', (WidgetTester tester) async {
    await pumpHost(tester, home: _videoScene());
    await tester.pump();
    await expand(tester);
    await tester.tap(byKey('floating_ball_action_close'));
    await tester.pumpAndSettle();
    expect(ball(), findsNothing);

    await backgroundAndReturn(tester);
    expect(ball(), findsOneWidget);
    expect(prefs.floatingBallInApp, isTrue);
  });

  testWidgets('不自动恢复：关闭即关掉「应用内显示」，换页、回到 Fushi 都不回来', (
    WidgetTester tester,
  ) async {
    await prefs.setFloatingBallAutoRestore(FloatingBallAutoRestore.off);
    await pumpHost(tester, home: _videoScene());
    await tester.pump();
    await expand(tester);
    await tester.tap(byKey('floating_ball_action_close'));
    await tester.pumpAndSettle();
    expect(ball(), findsNothing);
    expect(prefs.floatingBallInApp, isFalse);

    appModel.navigatorKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const Scaffold(body: SizedBox()),
      ),
    );
    await tester.pumpAndSettle();
    expect(ball(), findsNothing);
    await backgroundAndReturn(tester);
    expect(ball(), findsNothing);
  });

  testWidgets('本页关掉球后把自动恢复改成「不自动恢复」：关闭落定为关掉「应用内显示」，回到 Fushi 不再出现', (
    WidgetTester tester,
  ) async {
    await pumpHost(tester, home: _videoScene());
    await tester.pump();
    await expand(tester);
    await tester.tap(byKey('floating_ball_action_close'));
    await tester.pumpAndSettle();
    expect(ball(), findsNothing);
    expect(prefs.floatingBallInApp, isTrue);

    debugLatestClosedBallSettle = null;
    await tester.runAsync(() async {
      await prefs.setFloatingBallAutoRestore(FloatingBallAutoRestore.off);
      expect(debugLatestClosedBallSettle, isNotNull, reason: '应当落定这次关闭');
      await debugLatestClosedBallSettle;
    });
    await tester.pumpAndSettle();
    expect(prefs.floatingBallInApp, isFalse, reason: '按新选项落定这次关闭');

    await backgroundAndReturn(tester);
    expect(ball(), findsNothing);
  });

  test('自动恢复三态：持久化值往返，未知值回落出厂「仅应用内」', () async {
    expect(prefs.floatingBallAutoRestore, FloatingBallAutoRestore.inApp);
    for (final FloatingBallAutoRestore value
        in FloatingBallAutoRestore.values) {
      await prefs.setFloatingBallAutoRestore(value);
      expect(prefs.floatingBallAutoRestore, value);
    }
    expect(
      FloatingBallAutoRestore.fromStorage('bogus'),
      FloatingBallAutoRestore.inApp,
    );
    expect(FloatingBallAutoRestore.both.restoresSystem, isTrue);
    expect(FloatingBallAutoRestore.inApp.restoresSystem, isFalse);
    expect(FloatingBallAutoRestore.inApp.restoresInApp, isTrue);
    expect(FloatingBallAutoRestore.off.restoresInApp, isFalse);
  });

  group('页面把必需入口托付给球（阅读器关掉顶栏和底栏）', () {
    /// 阅读器场景：登记返回 / 设置 / 开回栏 + 播放键；[pinned] 为 true 时前三颗
    /// 固定在球上。
    Widget readerScene({required bool pinned}) => FloatingBallScene(
      scope: FloatingBallScope.reader,
      pinnedIds: pinned
          ? const <String>['back', 'settings', 'toolbars']
          : const <String>[],
      actions: <String, ReaderHeaderAction>{
        'back': _action('scene_back'),
        'settings': _action('scene_settings'),
        'toolbars': _action('scene_toolbars'),
        'audiobookPlayPause': _action('scene_play_pause'),
      },
    );

    testWidgets('不看勾选、排在最上；没有关闭键；勾选全关也照样有球', (WidgetTester tester) async {
      await prefs.setFloatingBallButtons(FloatingBallScope.reader, <String>[
        'audiobookPlayPause',
        'settings',
      ]);
      await pumpHost(tester, home: readerScene(pinned: true));
      await tester.pump();
      await expand(tester);
      expect(byKey('floating_ball_action_close'), findsNothing);
      final List<double> ys = <String>[
        'scene_back',
        'scene_settings',
        'scene_toolbars',
        'scene_play_pause',
      ].map((String k) => tester.getCenter(byKey(k)).dy).toList();
      for (int i = 1; i < ys.length; i++) {
        expect(ys[i - 1], lessThan(ys[i]), reason: '固定按钮在上、勾选的在下');
      }
      // 勾选里也有「设置」：不重复出现。
      expect(byKey('scene_settings'), findsOneWidget);

      await prefs.setFloatingBallButtons(
        FloatingBallScope.reader,
        const <String>[],
      );
      await tester.pumpAndSettle();
      expect(ball(), findsOneWidget, reason: '球是此刻唯一的返回 / 设置入口');
    });

    testWidgets('本页先前点过「关闭」：接管一开始球立即回来', (WidgetTester tester) async {
      final ValueNotifier<bool> pinned = ValueNotifier<bool>(false);
      addTearDown(pinned.dispose);
      await pumpHost(
        tester,
        home: ValueListenableBuilder<bool>(
          valueListenable: pinned,
          builder: (BuildContext context, bool value, Widget? child) =>
              readerScene(pinned: value),
        ),
      );
      await tester.pump();
      await expand(tester);
      await tester.tap(byKey('floating_ball_action_close'));
      await tester.pumpAndSettle();
      expect(ball(), findsNothing);

      pinned.value = true;
      await tester.pumpAndSettle();
      expect(ball(), findsOneWidget);

      // 接管结束（栏开回来）：关闭键回来了，而且不会沿用接管前的那次「关闭」。
      pinned.value = false;
      await tester.pumpAndSettle();
      expect(ball(), findsOneWidget);
      await expand(tester);
      expect(byKey('floating_ball_action_close'), findsOneWidget);
    });

    testWidgets('设置里关掉应用内悬浮球：照样不画（页面据此不关栏）', (WidgetTester tester) async {
      await prefs.setFloatingBallInApp(false);
      await pumpHost(tester, home: readerScene(pinned: true));
      await tester.pump();
      expect(ball(), findsNothing);
    });
  });

  test('原生系统球的图标表：每个全局按钮与应用内同一颗，外加打开 / 关闭', () {
    final Map<String, int> icons = floatingBallNativeIcons();
    for (final FloatingBallGlobalAction action
        in FloatingBallGlobalAction.values) {
      expect(
        icons[action.storageValue],
        floatingBallGlobalActionIcon(action).codePoint,
        reason: '${action.storageValue} 在原生球上要画成应用内同一颗图标',
      );
    }
    expect(icons['open_app'], kFloatingBallOpenAppIcon.codePoint);
    expect(icons['close'], kFloatingBallCloseIcon.codePoint);
    expect(floatingBallNativeLabels()['ball'], isNotEmpty);
  });

  test('原生系统球的配色取当前主题的 M3E 角色（墨水屏降级为描边无填色）', () {
    const ColorScheme scheme = ColorScheme.light(
      surface: Color(0xFF101112),
      onSurface: Color(0xFF202122),
      primary: Color(0xFF303132),
      primaryContainer: Color(0xFF404142),
      onPrimaryContainer: Color(0xFF505152),
      secondaryContainer: Color(0xFF606162),
      onSecondaryContainer: Color(0xFF707172),
      onPrimary: Color(0xFF808182),
    );
    expect(floatingBallNativeColors(scheme), <String, int>{
      'surface': 0xFF101112,
      'onSurface': 0xFF202122,
      'primary': 0xFF303132,
      'ballContainer': 0xFF404142,
      'onBallContainer': 0xFF505152,
      'buttonContainer': 0xFF606162,
      'onButtonContainer': 0xFF707172,
      'outline': 0x00000000,
      'ballOpen': 0xFF303132,
      'onBallOpen': 0xFF808182,
    });
    expect(floatingBallNativeColors(scheme, eink: true), <String, int>{
      'surface': 0xFF101112,
      'onSurface': 0xFF202122,
      'primary': 0xFF303132,
      'ballContainer': 0xFF101112,
      'onBallContainer': 0xFF202122,
      'buttonContainer': 0xFF101112,
      'onButtonContainer': 0xFF202122,
      'outline': 0xFF202122,
      'ballOpen': 0xFF101112,
      'onBallOpen': 0xFF202122,
    });
  });

  // 桌面应用外球：平台门走测试缝，任何平台（含 Linux CI）都跑这组。
  group('桌面应用外球', () {
    late List<MethodCall> calls;
    late _RecordingActionTarget target;

    /// 原生侧的桩：记下每次调用；[takeClosed] / [startReply] 给
    /// `takeSystemBallClosedByUser` / `startSystemBall` 一个可控的回话（竞态用例
    /// 靠它把起球闭包卡在对应的 await 上）。
    ///
    /// 可控回话的 Completer 必须在 `tester.runAsync` 里建：fake zone 里建的
    /// Completer 完成时把回调排进 fake zone 的微任务队列，要等 runAsync 结束后
    /// 的下一次 pump 才冲刷——闭包在观察窗内根本醒不过来，断言就成了空壳。
    void mockNative(
      WidgetTester tester, {
      Future<bool> Function()? takeClosed,
      Future<bool> Function()? startReply,
      bool started = true,
    }) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        FloatingBallChannel.channel,
        (MethodCall call) async {
          calls.add(call);
          return switch (call.method) {
            'startSystemBall' =>
              startReply == null ? started : await startReply(),
            'takeSystemBallClosedByUser' =>
              takeClosed == null ? false : await takeClosed(),
            _ => null,
          };
        },
      );
    }

    setUp(() {
      calls = <MethodCall>[];
      debugLatestSystemBallSync = null;
      target = _RecordingActionTarget();
      debugDesktopSystemBallPlatformOverride = true;
      // 「应用外查词」「截屏识字」要全局查词覆盖窗；不钉住的话 Linux CI 上
      // isSupported 为 false，这两项被隐藏（本机 Windows 恒真，所以本地绿）。
      GlobalLookupController.platformOverride = true;
      desktopSystemBallActionTarget = target;
    });

    tearDown(() {
      debugDesktopSystemBallPlatformOverride = null;
      GlobalLookupController.platformOverride = null;
      desktopSystemBallActionTarget = const DesktopSystemBallActionTarget();
      FloatingBallChannel.debugResetHandler();
    });

    List<MethodCall> starts() => <MethodCall>[
      for (final MethodCall c in calls)
        if (c.method == 'startSystemBall') c,
    ];

    List<String> startedActions(MethodCall start) => <String>[
      for (final Object? a
          in (start.arguments as Map<Object?, Object?>)['actions']!
              as List<Object?>)
        a! as String,
    ];

    /// 在真实异步里等 [done] 成立（起球要画图标 PNG、读球面资源，只在真实
    /// zone 里走得完）。
    Future<void> waitFor(bool Function() done) async {
      await untilReal(done, what: 'done()');
    }

    /// 原生报一条消息给 Dart（点了按钮 / 吸附了位置）。
    Future<void> fromNative(
      WidgetTester tester,
      String method,
      Map<String, Object?> args,
    ) async {
      final ByteData message = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, args),
      );
      await tester.runAsync(() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          FloatingBallChannel.channel.name,
          message,
          (_) {},
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }

    testWidgets('打开开关即起原生球，带已着色图标 PNG、球面与存盘位置；吸附后落库', (
      WidgetTester tester,
    ) async {
      mockNative(tester);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await prefs.setFloatingBallSystemPosition('left', 0.4);
      await pumpHost(tester);
      await tester.runAsync(() async {
        await prefs.setFloatingBallSystem(true);
        await waitFor(() => starts().isNotEmpty);
      });
      await tester.pump();
      final MethodCall start = starts().last;
      final Map<Object?, Object?> args =
          start.arguments as Map<Object?, Object?>;
      // 桌面应用外球的按钮：查词 / 应用外查词（查选区）/ 剪贴板 / 截屏识字。
      expect(startedActions(start), <String>[
        'lookup',
        'popup_lookup',
        'clipboard',
        'screen_ocr',
      ]);
      final Map<Object?, Object?> images =
          args['iconImages']! as Map<Object?, Object?>;
      expect(
        images.keys.toSet(),
        containsAll(<String>['lookup', 'clipboard', 'open_app', 'close']),
      );
      expect((args['ballImage']! as Uint8List).length, greaterThan(100));
      expect(args['dock'], 'left');
      expect(args['fraction'], 0.4);
      expect(
        (args['colors']! as Map<Object?, Object?>).keys,
        contains('primary'),
      );

      // 原生报吸附后的位置：Dart 落库。
      await fromNative(tester, 'systemBallPositionChanged', <String, Object?>{
        'dock': 'right',
        'fraction': 0.8,
      });
      expect(prefs.floatingBallSystemDock, 'right');
      expect(prefs.floatingBallSystemVerticalFraction, 0.8);

      // 关掉开关：停原生球。
      await tester.runAsync(() => prefs.setFloatingBallSystem(false));
      await tester.pump();
      expect(calls.last.method, 'stopSystemBall');
    });

    testWidgets('查词模块关着：应用外球只不下发「查词」（打开查词页），应用外查词与截屏识字照常；模块打开后重新同步补上', (
      WidgetTester tester,
    ) async {
      mockNative(tester);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await prefs.setModuleEnabled(ModuleId.lookup, false);
      await pumpHost(tester);
      await tester.runAsync(() async {
        await prefs.setFloatingBallSystem(true);
        await waitFor(() => starts().isNotEmpty);
      });
      await tester.pump();
      // BUG-4846：查词模块只关查词页入口，覆盖窗上的查词能力不跟着消失。
      expect(startedActions(starts().last), <String>[
        'popup_lookup',
        'clipboard',
        'screen_ocr',
      ]);

      await tester.runAsync(() async {
        await prefs.setModuleEnabled(ModuleId.lookup, true);
        await waitFor(() => starts().length >= 2);
      });
      await tester.pump();
      expect(startedActions(starts().last), <String>[
        'lookup',
        'popup_lookup',
        'clipboard',
        'screen_ocr',
      ]);
    });

    bool tookClosedFlag() =>
        calls.any((MethodCall c) => c.method == 'takeSystemBallClosedByUser');

    testWidgets('起球途中关掉开关：发 stop，醒来的起球闭包不再把球拉起来', (WidgetTester tester) async {
      late Completer<bool> take;
      mockNative(tester, takeClosed: () => take.future);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await pumpHost(tester);
      await tester.runAsync(() async {
        take = Completer<bool>();
        await prefs.setFloatingBallSystem(true);
        final Future<void> sync = debugLatestSystemBallSync!;
        await waitFor(tookClosedFlag);
        // 起球闭包卡在第一个 await 上时，用户关了开关。
        await prefs.setFloatingBallSystem(false);
        take.complete(false);
        // 闭包醒来会画图标、读球面（桌面分支），再走到 start 前的门：等它真的
        // 跑完再断言。
        await sync;
      });
      await tester.pump();
      expect(
        calls.map((MethodCall c) => c.method),
        contains('stopSystemBall'),
        reason: '签名还没落时关开关也要停',
      );
      expect(starts(), isEmpty, reason: '过期的起球闭包不得再调 start');
    });

    testWidgets('start 回话前关掉开关：过期代不记签名，再打开同样配置照常起球', (
      WidgetTester tester,
    ) async {
      late Completer<bool> firstStart;
      mockNative(
        tester,
        startReply: () =>
            starts().length == 1 ? firstStart.future : Future<bool>.value(true),
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await pumpHost(tester);
      await tester.runAsync(() async {
        firstStart = Completer<bool>();
        await prefs.setFloatingBallSystem(true);
        final Future<void> first = debugLatestSystemBallSync!;
        await waitFor(() => starts().isNotEmpty);
        // 原生还在建窗，用户关了开关；随后原生回报「起来了」。
        await prefs.setFloatingBallSystem(false);
        firstStart.complete(true);
        await first;
        // 再打开：配置与上一代一模一样。
        await prefs.setFloatingBallSystem(true);
        await debugLatestSystemBallSync;
      });
      await tester.pump();
      expect(
        starts(),
        hasLength(2),
        reason: '过期代若记下签名，这次同样配置的起球会被当成已下发跳过——开关开着却没有球',
      );
    });

    testWidgets('一次性「用户关过系统球」标记落在已过期的那一代：照样关掉开关，不再起球', (
      WidgetTester tester,
    ) async {
      final List<Completer<bool>> takes = <Completer<bool>>[];
      mockNative(
        tester,
        takeClosed: () {
          final Completer<bool> c = Completer<bool>();
          takes.add(c);
          return c.future;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await pumpHost(tester);
      await tester.runAsync(() async {
        await prefs.setFloatingBallSystem(true);
        final Future<void> gen1 = debugLatestSystemBallSync!;
        await waitFor(() => takes.isNotEmpty);
        // 第一代还在等标记的回话，配置变了：第二代起球，也去取标记。
        await prefs.setFloatingBallButtons(FloatingBallScope.system, <String>[
          'clipboard',
        ]);
        final Future<void> gen2 = debugLatestSystemBallSync!;
        await waitFor(() => takes.length >= 2);
        // Android 读即清：原生先回第一代 true（标记已清），第二代只剩 false。
        takes[0].complete(true);
        await gen1;
        takes[1].complete(false);
        await gen2;
      });
      await tester.pump();
      expect(prefs.floatingBallSystem, isFalse, reason: '用户在系统球上点过关闭');
      expect(starts(), isEmpty, reason: '不得违背用户刚做的「关闭」把球拉起来');
    });

    /// 开着应用外球、等第一次起球落地。
    Future<void> startSystemBall(WidgetTester tester) async {
      await pumpHost(tester);
      await tester.runAsync(() async {
        await prefs.setFloatingBallSystem(true);
        await debugLatestSystemBallSync;
      });
      await tester.pump();
      expect(starts(), hasLength(1));
    }

    for (final String actionId in <String>['popup_lookup', 'screen_ocr']) {
      testWidgets(
        'system $actionId OFF→ON updates native actions in isolation',
        (WidgetTester tester) async {
          mockNative(tester);
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(FloatingBallChannel.channel, null),
          );
          const List<String> allActions = <String>[
            'lookup',
            'popup_lookup',
            'clipboard',
            'screen_ocr',
          ];
          await startSystemBall(tester);
          expect(startedActions(starts().single), allActions);

          final List<String> remaining = allActions
              .where((String id) => id != actionId)
              .toList();
          await tester.runAsync(() async {
            await prefs.setFloatingBallButtons(
              FloatingBallScope.system,
              remaining,
            );
            await debugLatestSystemBallSync;
          });
          await tester.pump();
          expect(starts(), hasLength(2));
          expect(
            startedActions(starts().last),
            remaining,
            reason: 'only $actionId disappears from the actual native payload',
          );

          await tester.runAsync(() async {
            await prefs.setFloatingBallButtons(
              FloatingBallScope.system,
              allActions,
            );
            await debugLatestSystemBallSync;
          });
          await tester.pump();
          expect(starts(), hasLength(3));
          expect(
            startedActions(starts().last),
            allActions,
            reason:
                '$actionId returns without changing the other native actions',
          );
        },
      );
    }

    testWidgets('应用外球截屏识字语言跟随默认内容语言，改了就重发给原生', (WidgetTester tester) async {
      mockNative(tester);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await startSystemBall(tester);
      Object? ocrLanguageOf(MethodCall call) =>
          (call.arguments as Map<Object?, Object?>)['ocrLanguage'];
      expect(ocrLanguageOf(starts().single), 'ja', reason: '没设默认内容语言时回落日语');

      await tester.runAsync(() async {
        await prefs.setDefaultContentLanguage('zh-Hans');
        await debugLatestSystemBallSync;
      });
      await tester.pump();
      expect(starts(), hasLength(2));
      expect(ocrLanguageOf(starts().last), 'zh-Hans');
    });

    testWidgets('出厂「仅应用内」：用户在应用外球上点关闭 → 关掉「应用外显示」', (
      WidgetTester tester,
    ) async {
      mockNative(tester);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await startSystemBall(tester);
      await fromNative(tester, 'systemBallClosedByUser', <String, Object?>{});
      expect(prefs.floatingBallSystem, isFalse);
      expect(prefs.floatingBallInApp, isTrue, reason: '应用内球按「仅应用内」恢复');
    });

    testWidgets('「不自动恢复」：在应用外球上点关闭 → 应用内外两个显示开关一起关', (
      WidgetTester tester,
    ) async {
      mockNative(tester);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await prefs.setFloatingBallAutoRestore(FloatingBallAutoRestore.off);
      await startSystemBall(tester);
      expect(prefs.floatingBallInApp, isTrue);
      await fromNative(tester, 'systemBallClosedByUser', <String, Object?>{});
      expect(prefs.floatingBallSystem, isFalse);
      expect(prefs.floatingBallInApp, isFalse, reason: '回到 Fushi 不应再看到同一颗球');
    });

    testWidgets('自动恢复「应用内外」：关闭不动开关，回到 Fushi 时重新起球', (
      WidgetTester tester,
    ) async {
      mockNative(tester);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await prefs.setFloatingBallAutoRestore(FloatingBallAutoRestore.both);
      await startSystemBall(tester);
      await fromNative(tester, 'systemBallClosedByUser', <String, Object?>{});
      expect(prefs.floatingBallSystem, isTrue, reason: '只关这一次，不动设置');

      // 关着期间配置变化（换主题 / 改按钮）不能把球拉起来。
      await tester.runAsync(() async {
        await prefs.setFloatingBallButtons(FloatingBallScope.system, <String>[
          'clipboard',
        ]);
        await debugLatestSystemBallSync;
      });
      await tester.pump();
      expect(starts(), hasLength(1));

      // 主窗失焦再拿回焦点（桌面只到 inactive）：算回到 Fushi。
      // 起球闭包要在真实 zone 里跑完（见 mockNative 的说明）。
      await tester.runAsync(() async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await debugLatestSystemBallSync;
      });
      await tester.pump();
      expect(starts(), hasLength(2));
      expect(startedActions(starts().last), <String>['clipboard']);
    });

    testWidgets('关掉应用外球后把自动恢复改成不含应用外：关闭落定为关掉「应用外显示」，回到 Fushi 不再起球', (
      WidgetTester tester,
    ) async {
      mockNative(tester);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await prefs.setFloatingBallAutoRestore(FloatingBallAutoRestore.both);
      await startSystemBall(tester);
      await fromNative(tester, 'systemBallClosedByUser', <String, Object?>{});
      expect(prefs.floatingBallSystem, isTrue);

      debugLatestClosedBallSettle = null;
      await tester.runAsync(() async {
        await prefs.setFloatingBallAutoRestore(FloatingBallAutoRestore.off);
        expect(debugLatestClosedBallSettle, isNotNull, reason: '应当落定这次关闭');
        await debugLatestClosedBallSettle;
        await debugLatestSystemBallSync;
      });
      await tester.pump();
      expect(prefs.floatingBallSystem, isFalse, reason: '按新选项落定这次关闭');

      await tester.runAsync(() async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await debugLatestSystemBallSync;
      });
      await tester.pump();
      expect(starts(), hasLength(1), reason: '不得按旧选项把关掉的球拉起来');
      expect(prefs.floatingBallSystem, isFalse);
    });

    testWidgets('自动恢复「应用内外」：启动时读到「用户关过」标记 → 照常起球、不关开关', (
      WidgetTester tester,
    ) async {
      mockNative(tester, takeClosed: () async => true);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await prefs.setFloatingBallAutoRestore(FloatingBallAutoRestore.both);
      await pumpHost(tester);
      // 起球闭包要在真实 zone 里跑完（见 mockNative 的说明），所以在这里开开关
      // 触发首次起球；它读到的仍是「主引擎不在时用户关过」的一次性标记。
      await tester.runAsync(() async {
        await prefs.setFloatingBallSystem(true);
        await debugLatestSystemBallSync;
      });
      await tester.pump();
      expect(prefs.floatingBallSystem, isTrue);
      expect(starts(), hasLength(1), reason: '打开 Fushi 即自动恢复');
    });

    testWidgets('连续两次同步、先发的闭包后醒：以最新配置为准，旧闭包作废', (WidgetTester tester) async {
      final List<Completer<bool>> takes = <Completer<bool>>[];
      mockNative(
        tester,
        takeClosed: () {
          final Completer<bool> c = Completer<bool>();
          takes.add(c);
          return c.future;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await pumpHost(tester);
      await tester.runAsync(() async {
        await prefs.setFloatingBallSystem(true);
        final Future<void> gen1 = debugLatestSystemBallSync!;
        await waitFor(() => takes.isNotEmpty);
        // 第一代还卡着，用户改了按钮：第二代起球。
        await prefs.setFloatingBallButtons(FloatingBallScope.system, <String>[
          'clipboard',
        ]);
        final Future<void> gen2 = debugLatestSystemBallSync!;
        await waitFor(() => takes.length >= 2);
        // 第二代先醒、先起完；第一代后醒。
        takes[1].complete(false);
        await gen2;
        takes[0].complete(false);
        await gen1;
      });
      await tester.pump();
      expect(starts(), hasLength(1), reason: '旧代不得再起一次盖掉新配置');
      expect(startedActions(starts().single), <String>['clipboard']);
    });

    testWidgets('原生回报起不来：不记签名，同样的配置下次同步会再试', (WidgetTester tester) async {
      mockNative(tester, started: false);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await pumpHost(tester);
      await tester.runAsync(() async {
        await prefs.setFloatingBallSystem(true);
        await waitFor(() => starts().isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        // 与球无关的偏好变化触发一次同步：配置没变，但上次没起来，得再试。
        await prefs.setFloatingBallInApp(false);
        await waitFor(() => starts().length >= 2);
      });
      await tester.pump();
      expect(starts(), hasLength(2));
    });

    group('应用在前台且应用内球开着：应用外球让位', () {
      /// 下发给原生的让位值序列（`setAppForeground` 的 foreground 参数）。
      List<bool> yields() => <bool>[
        for (final MethodCall c in calls)
          if (c.method == 'setAppForeground')
            (c.arguments as Map<Object?, Object?>)['foreground']! as bool,
      ];

      Future<void> lifecycle(
        WidgetTester tester,
        List<AppLifecycleState> states,
      ) async {
        await tester.runAsync(() async {
          for (final AppLifecycleState state in states) {
            tester.binding.handleAppLifecycleStateChanged(state);
          }
          await debugLatestSystemBallSync;
        });
        await tester.pump();
      }

      void clearNative(WidgetTester tester) => addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        );
        // 别把绑定留在后台给后面的用例。
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });

      testWidgets('起球前先下发让位：前台起的球首帧就不显示', (WidgetTester tester) async {
        mockNative(tester);
        clearNative(tester);
        await startSystemBall(tester);
        final int yieldAt = calls.indexWhere(
          (MethodCall c) => c.method == 'setAppForeground',
        );
        final int startAt = calls.indexWhere(
          (MethodCall c) => c.method == 'startSystemBall',
        );
        expect(yieldAt, isNot(-1));
        expect(yieldAt, lessThan(startAt), reason: '让位值要先于 start 到原生');
        expect(yields(), <bool>[true]);
      });

      testWidgets('失焦 / 最小化露面，回到前台再让位', (WidgetTester tester) async {
        mockNative(tester);
        clearNative(tester);
        await startSystemBall(tester);
        // 桌面主窗失焦只到 inactive：用户在用别的程序，应用外球该露面。
        await lifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
        ]);
        expect(yields(), <bool>[true, false]);
        await lifecycle(tester, <AppLifecycleState>[AppLifecycleState.resumed]);
        expect(yields(), <bool>[true, false, true]);
        // 最小化（inactive → hidden）：露面；重复的显隐值不重复下发。
        await lifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
        ]);
        expect(yields(), <bool>[true, false, true, false]);
        expect(starts(), hasLength(1), reason: '只改显隐，不重起球');
      });

      testWidgets('关掉「应用内显示」：前台也保留应用外球；再打开恢复让位', (WidgetTester tester) async {
        mockNative(tester);
        clearNative(tester);
        await startSystemBall(tester);
        await tester.runAsync(() async {
          await prefs.setFloatingBallInApp(false);
          await debugLatestSystemBallSync;
        });
        await tester.pump();
        expect(yields(), <bool>[true, false]);
        expect(ball(), findsNothing);
        await lifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        expect(yields(), <bool>[true, false], reason: '应用内球关着，前后台都露面');
        await tester.runAsync(() async {
          await prefs.setFloatingBallInApp(true);
          await debugLatestSystemBallSync;
        });
        await tester.pump();
        expect(yields(), <bool>[true, false, true]);
        expect(prefs.floatingBallSystem, isTrue, reason: '两颗球的开关互不影响');
      });

      testWidgets('BUG-3687 本场景按钮全取消（应用内球不画）：应用外球不让位；勾回按钮再让位', (
        WidgetTester tester,
      ) async {
        mockNative(tester);
        clearNative(tester);
        await startSystemBall(tester);
        expect(yields(), <bool>[true]);
        await tester.runAsync(() async {
          await prefs.setFloatingBallButtons(
            FloatingBallScope.general,
            const <String>[],
          );
          await debugLatestSystemBallSync;
        });
        await tester.pump();
        await tester.pump();
        expect(ball(), findsNothing);
        expect(yields(), <bool>[
          true,
          false,
        ], reason: '应用内一颗球都不画时应用外球还让位 = Fushi 里一颗球都没有');
        expect(prefs.floatingBallInApp, isTrue, reason: '不动开关');
        await tester.runAsync(() async {
          await prefs.setFloatingBallButtons(
            FloatingBallScope.general,
            const <String>['lookup'],
          );
          await debugLatestSystemBallSync;
        });
        await tester.pump();
        await tester.pump();
        expect(ball(), findsOneWidget);
        expect(yields(), <bool>[true, false, true]);
      });

      testWidgets('用户关掉应用外球：前后台切换不会把它打开', (WidgetTester tester) async {
        mockNative(tester);
        clearNative(tester);
        await startSystemBall(tester);
        await tester.runAsync(() async {
          await prefs.setFloatingBallSystem(false);
          await debugLatestSystemBallSync;
        });
        await tester.pump();
        expect(calls.last.method, 'stopSystemBall');
        final int before = calls.length;
        await lifecycle(tester, <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        expect(calls.sublist(before), isEmpty, reason: '没起球就不起、不发显隐');
        expect(prefs.floatingBallSystem, isFalse);
        expect(prefs.floatingBallInApp, isTrue);
      });
    });

    group('动作分发', () {
      setUp(() {
        target.overlayAvailable = true;
      });

      /// 原生消息的处理链跑在 [WidgetTester.runAsync] 的真实异步区里：对话框关掉后
      /// 它的后续（切配置）也在那边续上，要让真实时间走一下再 pump。
      Future<void> settleNativeChain(WidgetTester tester) async {
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }

      Future<void> tapAction(
        WidgetTester tester,
        String id, {
        List<double> anchor = const <double>[1800, 900, 1896, 996],
      }) async {
        await fromNative(tester, 'systemBallAction', <String, Object?>{
          'id': id,
          'anchor': anchor,
        });
        // 截屏识字先等「应用内球已藏起」那一帧再截，截完的识别链在下一轮真实异步里走。
        if (id == 'screen_ocr') await settleNativeChain(tester);
      }

      void mockClipboard(WidgetTester tester, String text) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (MethodCall call) async => call.method == 'Clipboard.getData'
              ? <String, Object?>{'text': text}
              : null,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
      }

      testWidgets('查词：唤起主窗并请求打开查词页、聚焦搜索框', (WidgetTester tester) async {
        await pumpHost(tester);
        final int before = appModel.homeDictionaryTabRequest.value.seq;
        await tapAction(tester, 'lookup');
        expect(target.log, <String>['front']);
        expect(appModel.homeDictionaryTabRequest.value.seq, before + 1);
        expect(appModel.homeDictionaryTabRequest.value.focusSearch, isTrue);
      });

      testWidgets('应用外查词：查前台程序的选区，不唤起主窗', (WidgetTester tester) async {
        await pumpHost(tester);
        await tapAction(tester, 'popup_lookup');
        expect(target.log, <String>['selection']);
      });

      testWidgets('剪贴板：整段文字走覆盖窗整句路径，锚点按物理像素交出（不当逻辑像素再乘 DPR）', (
        WidgetTester tester,
      ) async {
        mockClipboard(tester, ' 猫が好き ');
        await pumpHost(tester);
        await tapAction(tester, 'clipboard');
        // 拍板 design-clipboard-overlay-whole：整段文字交给覆盖窗的整句入口（卡片顶部
        // 源文本条显示全文），不是按「已分好的词」查的 lookupText。
        expect(target.log, <String>['lookupWholeText']);
        final _LookupTextCall call = target.lookups.single;
        expect(call.text, '猫が好き');
        expect(call.anchorScreenRect, isNull, reason: '逻辑像素通道不得带锚点');
        expect(
          call.physicalPlacement?.anchorScreenRect,
          const Rect.fromLTRB(1800, 900, 1896, 996),
        );
        // 拍板 design-cross-app-audio-desktop：应用外的剪贴板文字，查词这一刻钉住
        // 其他应用刚播的声音，默认制卡路径据此带句子音频。
        expect(call.sentenceAudio, isNotNull);
        // 应用外不抢前台：不唤起主窗，也不进主窗查词页。
        expect(DesktopLookupService.instance.pendingText, isNull);
      });

      // BUG-6296：球上的动作没有结果可给时必须说出来，不许静默返回。
      testWidgets('剪贴板没有文字：覆盖窗里提示，不唤起主窗', (WidgetTester tester) async {
        mockClipboard(tester, '  ');
        await pumpHost(tester);
        await tapAction(tester, 'clipboard');
        expect(target.log, <String>['notice']);
        expect(target.notices.single.title, t.floating_ball_clipboard_empty);
      });

      for (final String id in <String>['popup_lookup', 'screen_ocr']) {
        testWidgets('$id：覆盖窗没起来时唤起主窗说明', (WidgetTester tester) async {
          target.overlayAvailable = false;
          await pumpHost(tester);
          await tapAction(tester, id);
          expect(target.log, <String>['front']);
          await tester.pump();
          expect(find.text(t.lookup_overlay_unavailable), findsOneWidget);
        });
      }

      testWidgets('剪贴板：覆盖窗不可用时退回主窗，走整句查词路径', (WidgetTester tester) async {
        target.overlayAvailable = false;
        mockClipboard(tester, ' 猫が好き ');
        await pumpHost(tester);
        await tapAction(tester, 'clipboard');
        expect(target.log, <String>['front']);
        expect(target.lookups, isEmpty);
        // 整段文字进主窗查词页（源文本条显示全文），不是下标 0 的单词查词。
        expect(DesktopLookupService.instance.pendingText, '猫が好き');
        expect(FloatingLyricLookupNotifier.instance.consume(), isNull);
      });

      testWidgets('立即同步：唤起主窗再走手动同步入口（结果提示在主窗里）', (WidgetTester tester) async {
        syncInProgress.value = true;
        addTearDown(() => syncInProgress.value = false);
        await pumpHost(tester);
        await tapAction(tester, 'sync');
        expect(target.log, <String>['front']);
        expect(find.text(t.sync_now_busy), findsOneWidget);
      });

      testWidgets('Android 系统球推来的 openSync：就绪后走手动同步入口', (
        WidgetTester tester,
      ) async {
        syncInProgress.value = true;
        addTearDown(() => syncInProgress.value = false);
        await pumpHost(tester);
        await fromNative(tester, 'openSync', const <String, Object?>{});
        await tester.pump();
        expect(pendingSync.value, isFalse);
        expect(find.text(t.sync_now_busy), findsOneWidget);
      });

      group('切换配置', () {
        late _RecordingProfileViewModel profileVm;

        List<Override> profileOverrides() {
          final ProfileRepository repo = _TwoProfilesRepository();
          final _RecordingProfileViewModel vm = _RecordingProfileViewModel(
            repo,
          );
          profileVm = vm;
          return <Override>[
            profileRepositoryProvider.overrideWith((Ref ref) => repo),
            profileViewModelProvider.overrideWith((Ref ref) => vm),
          ];
        }

        /// 原生桩：`showProfileMenu` 回 [picked]（null = 用户关掉了菜单），其余只记录。
        void mockProfileMenu(WidgetTester tester, int? picked) {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            FloatingBallChannel.channel,
            (MethodCall call) async {
              calls.add(call);
              return switch (call.method) {
                'showProfileMenu' => picked,
                'startSystemBall' => true,
                'takeSystemBallClosedByUser' => false,
                _ => null,
              };
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(FloatingBallChannel.channel, null),
          );
        }

        /// 原生 → Dart 的一次调用，取回 Dart 的回值（[fromNative] 丢掉了回话）。
        Future<Object?> askDart(
          WidgetTester tester,
          String method, [
          Object? args,
        ]) async {
          const StandardMethodCodec codec = StandardMethodCodec();
          Object? result;
          await tester.runAsync(() async {
            final Completer<ByteData?> reply = Completer<ByteData?>();
            await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
              FloatingBallChannel.channel.name,
              codec.encodeMethodCall(MethodCall(method, args)),
              reply.complete,
            );
            final ByteData? data = await reply.future;
            result = data == null ? null : codec.decodeEnvelope(data);
          });
          await tester.pump();
          return result;
        }

        testWidgets('桌面系统球：在球旁弹原生配置菜单、原地切，不唤起主窗', (WidgetTester tester) async {
          await pumpHost(tester, extraOverrides: profileOverrides());
          mockProfileMenu(tester, 2);
          await tapAction(tester, 'switch_profile');
          await settleNativeChain(tester);
          expect(target.log, isEmpty, reason: '用户在别的程序里，主窗不动');
          final MethodCall menu = calls.lastWhere(
            (MethodCall c) => c.method == 'showProfileMenu',
          );
          final Map<Object?, Object?> args =
              menu.arguments as Map<Object?, Object?>;
          expect(args['items'], <Map<String, Object?>>[
            <String, Object?>{'id': 1, 'label': 'Default', 'checked': true},
            <String, Object?>{'id': 2, 'label': 'Lapis', 'checked': false},
          ]);
          expect(args['anchor'], <double>[1800, 900, 1896, 996]);
          expect(profileVm.switched, <int>[2]);
          expect(find.text('Lapis'), findsNothing, reason: '不弹应用内对话框');
        });

        testWidgets('桌面系统球：选当前配置或关掉菜单都不切', (WidgetTester tester) async {
          await pumpHost(tester, extraOverrides: profileOverrides());
          mockProfileMenu(tester, 1);
          await tapAction(tester, 'switch_profile');
          await settleNativeChain(tester);
          mockProfileMenu(tester, null);
          await tapAction(tester, 'switch_profile');
          await settleNativeChain(tester);
          expect(profileVm.switched, isEmpty);
          expect(target.log, isEmpty);
        });

        testWidgets('Android 系统球：原生要菜单、选一项后 Dart 原地切并回 Toast 文案', (
          WidgetTester tester,
        ) async {
          await pumpHost(tester, extraOverrides: profileOverrides());
          expect(await askDart(tester, 'getProfileMenu'), <Object?>[
            <Object?, Object?>{'id': 1, 'label': 'Default', 'checked': true},
            <Object?, Object?>{'id': 2, 'label': 'Lapis', 'checked': false},
          ]);
          expect(
            await askDart(tester, 'switchProfileTo', <String, Object?>{
              'id': 2,
            }),
            t.floating_ball_profile_switched(name: 'Lapis'),
          );
          expect(profileVm.switched, <int>[2]);
          expect(
            await askDart(tester, 'switchProfileTo', <String, Object?>{
              'id': 99,
            }),
            t.profile_switch_failed,
            reason: '菜单给出后配置被删掉了',
          );
          expect(profileVm.switched, <int>[2]);
        });

        testWidgets('宿主重建后原生回调转给新宿主（不打到已销毁的旧 State 上）', (
          WidgetTester tester,
        ) async {
          // 同一个 ProviderScope 里换掉宿主（新手引导结束换树时就是这样）：旧
          // State 销毁、新 State 挂上，原生回调只装过一次。
          final ValueNotifier<int> generation = ValueNotifier<int>(0);
          addTearDown(generation.dispose);
          await tester.pumpWidget(
            ProviderScope(
              overrides: <Override>[
                appProvider.overrideWith((Ref ref) => appModel),
                ...profileOverrides(),
              ],
              child: TranslationProvider(
                child: MaterialApp(
                  navigatorKey: appModel.navigatorKey,
                  navigatorObservers: <NavigatorObserver>[
                    floatingBallRouteObserver,
                  ],
                  home: const Scaffold(body: SizedBox()),
                  builder: (BuildContext context, Widget? child) =>
                      ValueListenableBuilder<int>(
                        valueListenable: generation,
                        builder: (BuildContext context, int g, Widget? _) =>
                            Stack(
                              children: <Widget>[
                                child!,
                                AppFloatingBallHost(key: ValueKey<int>(g)),
                              ],
                            ),
                      ),
                ),
              ),
            ),
          );
          await tester.pump();
          generation.value++;
          await tester.pump();
          expect(await askDart(tester, 'getProfileMenu'), hasLength(2));
          expect(
            await askDart(tester, 'switchProfileTo', <String, Object?>{
              'id': 2,
            }),
            t.floating_ball_profile_switched(name: 'Lapis'),
          );
          expect(profileVm.switched, <int>[2]);
        });

        testWidgets('Android 主引擎不在时排队的 openProfileSwitch：就绪后在主窗弹配置列表', (
          WidgetTester tester,
        ) async {
          await pumpHost(tester, extraOverrides: profileOverrides());
          await fromNative(
            tester,
            'openProfileSwitch',
            const <String, Object?>{},
          );
          await tester.pumpAndSettle();
          expect(pendingProfileSwitch.value, isFalse);
          expect(find.text('Default'), findsOneWidget);
          await tester.tap(find.text('Lapis'));
          await settleNativeChain(tester);
          expect(profileVm.switched, <int>[2]);
          expect(find.text('Lapis'), findsNothing, reason: '选完对话框关掉');
        });
      });

      group('截屏识字', () {
        /// 横排一行「吾輩は猫」：截图像素 (100,200)–(500,250)，每字 100 宽。
        const SystemOcrTextLine line = SystemOcrTextLine(
          text: '吾輩は猫',
          rect: Rect.fromLTRB(100, 200, 500, 250),
          isVertical: false,
        );
        final Uint8List png = Uint8List.fromList(<int>[1, 2, 3]);

        /// 原生桩：`startScreenOcrCapture` 回 [capture]，其余只记录。
        void mockCapture(
          WidgetTester tester,
          Map<String, Object?> capture, {
          void Function()? onCapture,
        }) {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            FloatingBallChannel.channel,
            (MethodCall call) async {
              calls.add(call);
              if (call.method == 'startScreenOcrCapture') onCapture?.call();
              return switch (call.method) {
                'startScreenOcrCapture' => capture,
                'startSystemBall' => true,
                'takeSystemBallClosedByUser' => false,
                _ => null,
              };
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(FloatingBallChannel.channel, null),
          );
        }

        MethodCall lastCall(String method) =>
            calls.lastWhere((MethodCall c) => c.method == method);

        bool called(String method) =>
            calls.any((MethodCall c) => c.method == method);

        Map<Object?, Object?> argsOf(String method) =>
            lastCall(method).arguments as Map<Object?, Object?>;

        Future<void> startOcr(WidgetTester tester) async {
          mockCapture(tester, <String, Object?>{
            'png': png,
            // 第二块显示器：左上 (1920, 0)。
            'screen': <double>[1920, 0, 3840, 1080],
          });
          target.onRecognize = (Uint8List bytes) async {
            expect(bytes, png);
            return const SystemOcrPageResult(
              lines: <SystemOcrTextLine>[line],
              imageWidth: 1920,
              imageHeight: 1080,
            );
          };
          await pumpHost(tester);
          await tapAction(tester, 'screen_ocr');
        }

        testWidgets('先收起查词卡再截屏（带球锚点），识别后把行框交给冻结层', (WidgetTester tester) async {
          await startOcr(tester);
          expect(target.log, <String>['dismiss', 'recognize']);
          final Map<Object?, Object?> start = argsOf('startScreenOcrCapture');
          expect(start['anchor'], <double>[1800, 900, 1896, 996]);
          expect(
            (start['labels']! as Map<Object?, Object?>).keys,
            containsAll(<String>['recognizing', 'hint', 'close']),
          );
          expect(
            (start['colors']! as Map<Object?, Object?>).keys,
            contains('primary'),
          );
          final Map<Object?, Object?> update = argsOf('updateScreenOcrOverlay');
          expect(update['lines'], <List<double>>[
            <double>[100, 200, 500, 250],
          ]);
          expect(update['message'], isNull);
        });

        testWidgets('应用内球的截屏识字：先藏球（连同展开的按钮）再截整块屏，截完放回', (
          WidgetTester tester,
        ) async {
          bool? ballOnScreenAtCapture;
          target.onRecognize = (Uint8List bytes) async =>
              const SystemOcrPageResult(
                lines: <SystemOcrTextLine>[line],
                imageWidth: 1920,
                imageHeight: 1080,
              );
          mockCapture(tester, <String, Object?>{
            'png': png,
            'screen': <double>[0, 0, 1920, 1080],
          }, onCapture: () => ballOnScreenAtCapture = tester.any(ball()));
          await pumpHost(tester);
          await expand(tester);
          expect(byKey('floating_ball_action_screen_ocr'), findsOneWidget);
          await tester.tap(byKey('floating_ball_action_screen_ocr'));
          await settleNativeChain(tester);
          expect(called('startScreenOcrCapture'), isTrue);
          expect(ballOnScreenAtCapture, isFalse, reason: '球会被拍进截图');
          expect(argsOf('startScreenOcrCapture')['anchor'], isNull);
          expect(target.log, <String>['dismiss', 'recognize']);
          expect(argsOf('updateScreenOcrOverlay')['lines'], <List<double>>[
            <double>[100, 200, 500, 250],
          ]);
          expect(ball(), findsOneWidget);
        });

        testWidgets('默认内容语言没设时截屏识字用日语识别器', (WidgetTester tester) async {
          await startOcr(tester);
          expect(target.recognizeLanguages, <String>['ja']);
        });

        testWidgets('默认内容语言设成中文时截屏识字跟着用中文识别器', (WidgetTester tester) async {
          await prefs.setDefaultContentLanguage('zh-Hans');
          await startOcr(tester);
          expect(target.recognizeLanguages, <String>['zh-Hans']);
        });

        testWidgets('原生回带取帧诊断（HDR 显示器走 scRGB / 回落 GDI）时记进诊断日志', (
          WidgetTester tester,
        ) async {
          const String note =
              'hdr capture failed, fell back to gdi: DuplicateOutput1 hr=0x887A0004';
          mockCapture(tester, <String, Object?>{
            'png': png,
            'screen': <double>[0, 0, 1920, 1080],
            'diagnostic': note,
          });
          target.onRecognize = (Uint8List bytes) async =>
              const SystemOcrPageResult(
                lines: <SystemOcrTextLine>[line],
                imageWidth: 1920,
                imageHeight: 1080,
              );
          await pumpHost(tester);
          await tapAction(tester, 'screen_ocr');
          expect(
            ErrorLogService.instance.diagnosticEntries.any(
              (ErrorLogEntry e) =>
                  e.source == 'floating_ball.screen_ocr_capture' &&
                  e.error == note,
            ),
            isTrue,
          );
          // 诊断不影响流程：照常识别并把行框交给冻结层。
          expect(target.log, <String>['dismiss', 'recognize']);
        });

        test('DesktopScreenOcrCapture.fromWire 读出成功与失败两侧的 diagnostic', () {
          final DesktopScreenOcrCapture ok = DesktopScreenOcrCapture.fromWire(
            <Object?, Object?>{
              'png': png,
              'screen': <double>[0, 0, 10, 10],
              'diagnostic': 'hdr dxgi fp16',
            },
          );
          expect(ok.png, png);
          expect(ok.diagnostic, 'hdr dxgi fp16');
          final DesktopScreenOcrCapture failed =
              DesktopScreenOcrCapture.fromWire(<Object?, Object?>{
                'error': 'capture_failed',
                'diagnostic': 'x',
              });
          expect(failed.error, DesktopScreenOcrCapture.captureFailed);
          expect(failed.diagnostic, 'x');
          expect(
            DesktopScreenOcrCapture.fromWire(<Object?, Object?>{
              'png': png,
              'screen': <double>[0, 0, 10, 10],
            }).diagnostic,
            isNull,
          );
        });

        testWidgets('点在字上：查从这个字起的后缀、整行作句子，卡锚在该字的屏幕物理像素框', (
          WidgetTester tester,
        ) async {
          await startOcr(tester);
          // 第三个字「は」：x 300..400。
          await fromNative(tester, 'screenOcrTap', <String, Object?>{
            'x': 350.0,
            'y': 220.0,
          });
          final _LookupTextCall call = target.lookups.single;
          expect(call.text, 'は猫');
          expect(call.sentence, '吾輩は猫');
          expect(call.anchorScreenRect, isNull, reason: '逻辑像素通道不得带锚点');
          // 截图像素 + 显示器左上 (1920, 0)。
          expect(
            call.physicalPlacement?.anchorScreenRect,
            const Rect.fromLTRB(2220, 200, 2320, 250),
          );
          expect(called('stopScreenOcr'), isFalse, reason: '查词时冻结层留着');
          // 反馈 Gz7z6Y6Mbr：制卡走带截图卡图的委托，而不是默认的无图路径。
          expect(call.miningHandler, isNotNull);
        });

        testWidgets('反馈 Eemf0HOZhj：识别分段耗时与点中的那行原文记进诊断日志', (
          WidgetTester tester,
        ) async {
          await startOcr(tester);
          final ErrorLogEntry timing = ErrorLogService
              .instance
              .diagnosticEntries
              .lastWhere(
                (ErrorLogEntry e) =>
                    e.source == 'floating_ball.screen_ocr_timing',
              );
          expect(
            timing.error,
            allOf(
              matches(RegExp(r'capture=\d+ms recognize=\d+ms')),
              contains('image=1920x1080'),
              contains('png=3B'),
              contains('lines=1'),
            ),
          );
          await fromNative(tester, 'screenOcrTap', <String, Object?>{
            'x': 350.0,
            'y': 220.0,
          });
          final ErrorLogEntry tap = ErrorLogService.instance.diagnosticEntries
              .lastWhere(
                (ErrorLogEntry e) => e.source == 'floating_ball.screen_ocr_tap',
              );
          expect(
            tap.error,
            // BUG-4323 起再带词框数、截图里的字框与换算到屏幕的查词卡锚点
            // （这块显示器左上角在 (1920,0)，所以锚点 = 字框右移 1920）。
            'point=(350,220) line=[100,200,500,250] vertical=false '
            'charIndex=2 segments=0 char=[300,200,400,250] '
            'anchor=[2220,200,2320,250] text="吾輩は猫"',
          );
        });

        testWidgets(
          '反馈 Eemf0HOZhj：引擎跟随全局（出厂本机模型）而模型没下载 → 设备自带、按屏幕截图识别',
          (WidgetTester tester) async {
            target.modelReady = false;
            await startOcr(tester);
            final SystemOcrPlatform? engine = target.recognizeEngines.single;
            expect(engine, isA<MethodChannelSystemOcr>());
            expect(
              (engine! as MethodChannelSystemOcr).screenText,
              isTrue,
              reason: 'Apple 据此走行识别 + 逐字框，不对整屏做文档版面分析',
            );
            expect(
              ErrorLogService.instance.diagnosticEntries
                  .lastWhere(
                    (ErrorLogEntry e) =>
                        e.source == 'floating_ball.screen_ocr_timing',
                  )
                  .error,
              startsWith('engine=systemOcr '),
            );
          },
          // screenOcrHasSystemEngine（screen_ocr_engine.dart）的条件直接写在这里：派发层
          // 只读得到本文件里的平台检查，写成别的文件里的 getter 时它不知道这条只在
          // Windows / macOS 上跑（dist_platform_gate_guard_test）。
          skip: !(Platform.isMacOS || Platform.isWindows || Platform.isAndroid),
        );

        testWidgets('反馈 Eemf0HOZhj：截屏识字单独选了 Google Lens → 交给 Lens 识别器', (
          WidgetTester tester,
        ) async {
          await prefs.setScreenOcrEngine(ScreenOcrEngineSetting.googleLens);
          await startOcr(tester);
          expect(target.recognizeEngines.single, isA<GoogleLensScreenOcr>());
        });

        testWidgets('反馈 Eemf0HOZhj：全局 OCR 引擎选了 Google Lens、截屏识字跟随全局 → Lens', (
          WidgetTester tester,
        ) async {
          await prefs.setMangaOcrEnginePreference(
            MangaOcrEnginePreference.googleLens.key,
          );
          await startOcr(tester);
          expect(target.recognizeEngines.single, isA<GoogleLensScreenOcr>());
        });

        group('决定 4BBSaB12zj：Android 截屏识字跟随引擎设置', () {
          /// 原生发一条带回话的消息，返回 Dart 的回话。
          Future<Object?> askNative(
            WidgetTester tester,
            String method, [
            Object? args,
          ]) async {
            Object? reply;
            await tester.runAsync(() async {
              final ByteData message = const StandardMethodCodec()
                  .encodeMethodCall(MethodCall(method, args));
              final Completer<ByteData?> done = Completer<ByteData?>();
              await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
                FloatingBallChannel.channel.name,
                message,
                done.complete,
              );
              final ByteData? data = await done.future;
              reply = data == null
                  ? null
                  : const StandardMethodCodec().decodeEnvelope(data);
            });
            return reply;
          }

          testWidgets('全局引擎是本机模型且已就绪 → 回 localModel，帧交给本机模型识别、行按原生形状回去', (
            WidgetTester tester,
          ) async {
            await prefs.setMangaOcrEnginePreference(
              MangaOcrEnginePreference.localOnnx.key,
            );
            target.modelReady = true;
            target.onRecognize = (Uint8List bytes) async =>
                const SystemOcrPageResult(
                  lines: <SystemOcrTextLine>[
                    SystemOcrTextLine(
                      text: '吾輩は猫',
                      rect: Rect.fromLTRB(100.4, 200, 500, 250.6),
                      isVertical: false,
                      segments: <SystemOcrTextSegment>[
                        SystemOcrTextSegment(
                          start: 0,
                          length: 2,
                          rect: Rect.fromLTRB(100, 200, 300, 250),
                        ),
                        SystemOcrTextSegment(
                          start: 2,
                          length: 2,
                          rect: Rect.fromLTRB(300, 200, 500, 250),
                        ),
                      ],
                    ),
                    // 无面积的行不交给原生。
                    SystemOcrTextLine(
                      text: 'x',
                      rect: Rect.fromLTRB(10, 10, 10, 20),
                      isVertical: false,
                    ),
                  ],
                  imageWidth: 1080,
                  imageHeight: 2400,
                );
            await pumpHost(tester);
            expect(
              await askNative(tester, 'screenOcrEngine'),
              <String, Object?>{'engine': 'localModel'},
            );
            final Object? reply = await askNative(
              tester,
              'recognizeScreenOcrFrame',
              <String, Object?>{
                'png': png,
                'engine': 'localModel',
                'fallback': false,
              },
            );
            expect(target.recognizeEngines.single, isA<LocalScreenOcr>());
            expect(reply, <String, Object?>{
              'lines': <Object?>[
                <String, Object?>{
                  'text': '吾輩は猫',
                  'rect': <int>[100, 200, 500, 251],
                  'vertical': false,
                  'segments': <Object?>[
                    <int>[0, 2, 100, 200, 300, 250],
                    <int>[2, 2, 300, 200, 500, 250],
                  ],
                  // BUG-5494：随行下发所在文本块（查词跨 OCR 折行接续文）。
                  'blockText': '吾輩は猫',
                  'blockOffset': 0,
                  'blockRect': <int>[100, 200, 500, 251],
                },
              ],
            });
          });

          testWidgets('截屏识字单独选了 Lens 但没同意上传 → 回提示并让原生拉起 Fushi，同意框在那里问', (
            WidgetTester tester,
          ) async {
            await prefs.setScreenOcrEngine(ScreenOcrEngineSetting.googleLens);
            target.lensConsent = false;
            await pumpHost(tester);
            final Object? reply = await askNative(tester, 'screenOcrEngine');
            expect(reply, <String, Object?>{
              'message': t.floating_ball_ocr_lens_consent_needed,
              'openApp': true,
            });
            expect(target.log, contains('askLensConsent'));
            expect(target.log, isNot(contains('recognize')));
            // 手机上的同意框不说「整块显示器」。
            expect(target.askedLensScenes, <GoogleLensDisclosureScene>[
              GoogleLensDisclosureScene.mobileScreens,
            ]);
            // 反馈 zkQylCmcKq：同意框得用带 Navigator 的 context 弹，否则真机上抛
            // 「context that does not include a Navigator」，框弹不出来。
            expect(target.lensConsentContextHasNavigator, <bool>[true]);
          });

          testWidgets('BUG-4508：ML Kit 报不可用后的本机模型重试，模型也没就绪 → unavailable、不识别', (
            WidgetTester tester,
          ) async {
            target.modelReady = false;
            await pumpHost(tester);
            final Object? reply = await askNative(
              tester,
              'recognizeScreenOcrFrame',
              <String, Object?>{
                'png': png,
                'engine': 'localModel',
                'fallback': true,
              },
            );
            expect(reply, <String, Object?>{'unavailable': true});
            expect(target.recognizeEngines, isEmpty);
          });

          testWidgets('BUG-4508：ML Kit 报不可用后的本机模型重试，模型已就绪 → 交给本机模型识别、行回原生', (
            WidgetTester tester,
          ) async {
            // 全局 / 截屏识字引擎都留默认：重试走的是原生点名的 localModel，不看设置。
            target.modelReady = true;
            target.onRecognize = (Uint8List bytes) async =>
                const SystemOcrPageResult(
                  lines: <SystemOcrTextLine>[
                    SystemOcrTextLine(
                      text: '猫',
                      rect: Rect.fromLTRB(10, 20, 60, 70),
                      isVertical: true,
                    ),
                  ],
                  imageWidth: 720,
                  imageHeight: 1600,
                );
            await pumpHost(tester);
            final Object? reply = await askNative(
              tester,
              'recognizeScreenOcrFrame',
              <String, Object?>{
                'png': png,
                'engine': 'localModel',
                'fallback': true,
              },
            );
            expect(target.recognizeEngines.single, isA<LocalScreenOcr>());
            expect(reply, <String, Object?>{
              'lines': <Object?>[
                <String, Object?>{
                  'text': '猫',
                  'rect': <int>[10, 20, 60, 70],
                  'vertical': true,
                  'segments': <Object?>[],
                  'blockText': '猫',
                  'blockOffset': 0,
                  'blockRect': <int>[10, 20, 60, 70],
                },
              ],
            });
          });

          testWidgets('识别器报本机模型没下载（非重试）→ 回「请下载模型」文案', (
            WidgetTester tester,
          ) async {
            target.onRecognize = (Uint8List bytes) async =>
                throw const SystemOcrUnavailableException(
                  kSystemOcrModelUnavailableReason,
                );
            await pumpHost(tester);
            final Object? reply = await askNative(
              tester,
              'recognizeScreenOcrFrame',
              <String, Object?>{
                'png': png,
                'engine': 'localModel',
                'fallback': false,
              },
            );
            expect(reply, <String, Object?>{
              'message': t.floating_ball_ocr_model_missing,
            });
          });

          testWidgets('BUG-4790：识别中原生按流程编号取消 → 立刻回 cancelled；别的编号的取消不碰它', (
            WidgetTester tester,
          ) async {
            final Completer<void> started = Completer<void>();
            final Completer<SystemOcrPageResult> slow =
                Completer<SystemOcrPageResult>();
            target.onRecognize = (Uint8List bytes) {
              started.complete();
              return slow.future;
            };
            await pumpHost(tester);

            Future<Object?> send(String method, Object? args) async {
              final Completer<ByteData?> done = Completer<ByteData?>();
              await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
                FloatingBallChannel.channel.name,
                const StandardMethodCodec().encodeMethodCall(
                  MethodCall(method, args),
                ),
                done.complete,
              );
              final ByteData? data = await done.future;
              return data == null
                  ? null
                  : const StandardMethodCodec().decodeEnvelope(data);
            }

            Object? reply;
            bool replied = false;
            await tester.runAsync(() async {
              final Future<Object?> pending =
                  send('recognizeScreenOcrFrame', <String, Object?>{
                    'png': png,
                    'engine': 'localModel',
                    'fallback': false,
                    'flow': 7,
                  }).then((Object? value) {
                    replied = true;
                    return value;
                  });
              await started.future;
              // 上一次流程残留的取消：不碰这一次。
              await send('cancelScreenOcrRecognition', <String, Object?>{
                'flow': 6,
              });
              await Future<void>.delayed(Duration.zero);
              expect(replied, isFalse);
              await send('cancelScreenOcrRecognition', <String, Object?>{
                'flow': 7,
              });
              reply = await pending;
              // 被抛下的识别晚到的结果不再回给原生（也不报错）。
              slow.complete(
                const SystemOcrPageResult(
                  lines: <SystemOcrTextLine>[],
                  imageWidth: 1,
                  imageHeight: 1,
                ),
              );
              await Future<void>.delayed(Duration.zero);
            });
            expect(reply, <String, Object?>{'cancelled': true});
            expect(target.recognizeEngines.single, isA<LocalScreenOcr>());
          });
        });

        testWidgets('Lens 还没同意上传：先在主窗里问，这次不截屏', (WidgetTester tester) async {
          await prefs.setScreenOcrEngine(ScreenOcrEngineSetting.googleLens);
          target.lensConsent = false;
          await startOcr(tester);
          expect(target.log, <String>['front', 'askLensConsent']);
          expect(target.askedLensScenes, <GoogleLensDisclosureScene>[
            GoogleLensDisclosureScene.desktopScreens,
          ]);
          expect(target.lensConsentContextHasNavigator, <bool>[true]);
          expect(called('startScreenOcrCapture'), isFalse);
          expect(target.recognizeEngines, isEmpty);
        });

        testWidgets('点在字外：关冻结层并收起查词卡；之后的点击不再查词', (WidgetTester tester) async {
          await startOcr(tester);
          target.log.clear();
          await fromNative(tester, 'screenOcrTap', <String, Object?>{
            'x': 1000.0,
            'y': 900.0,
          });
          expect(called('stopScreenOcr'), isTrue);
          expect(target.log, <String>['dismiss']);
          await fromNative(tester, 'screenOcrTap', <String, Object?>{
            'x': 350.0,
            'y': 220.0,
          });
          expect(target.lookups, isEmpty);
        });

        testWidgets('原生报冻结层被关掉：收起查词卡，不再回 stop', (WidgetTester tester) async {
          await startOcr(tester);
          target.log.clear();
          await fromNative(
            tester,
            'screenOcrDismissed',
            const <String, Object?>{},
          );
          expect(target.log, <String>['dismiss']);
          expect(called('stopScreenOcr'), isFalse);
        });

        group('反馈 6RETmKY1TH：框选截图结束后不把主窗留在前台', () {
          /// 1×1 透明 PNG：框选页要真解码卡图，[png] 那三个字节解不出来。
          final Uint8List tinyPng = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhf'
            'DwAChwGA60e6kgAAAABJRU5ErkJggg==',
          );

          /// 开「制卡时框选截图」→ 截屏识字 → 点字 → 在卡上点「+」：委托推出框选页。
          /// 返回委托的回包 Future（框选页关掉才完成；包一层 record，免得 async 把它压平）。
          Future<({Future<Map<String, Object?>> reply})> mineWithFramePicker(
            WidgetTester tester,
          ) async {
            await prefs.setScreenOcrCardFrameOnMine(true);
            mockCapture(tester, <String, Object?>{
              'png': tinyPng,
              'screen': <double>[0, 0, 1920, 1080],
            });
            target.onRecognize = (Uint8List bytes) async =>
                const SystemOcrPageResult(
                  lines: <SystemOcrTextLine>[line],
                  imageWidth: 1920,
                  imageHeight: 1080,
                );
            await pumpHost(tester);
            await tapAction(tester, 'screen_ocr');
            expect(
              target.presentationCaptures,
              1,
              reason: '冻结层抢前台之前就要记下主窗位置与用户前台',
            );
            await fromNative(tester, 'screenOcrTap', <String, Object?>{
              'x': 350.0,
              'y': 220.0,
            });
            final OverlayMiningHandler handler =
                target.lookups.single.miningHandler!;
            target.log.clear();
            final Future<Map<String, Object?>> reply = handler(
              fields: <String, String>{'expression': '猫'},
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            return (reply: reply);
          }

          testWidgets('框选页放弃：主窗放回最小化、前台还给原程序、查词卡放回原位', (
            WidgetTester tester,
          ) async {
            target.presentation = const MainWindowPresentation(
              placement: MainWindowPlacement.minimized,
              foregroundApp: 0x2468,
            );
            final Future<Map<String, Object?>> reply =
                (await mineWithFramePicker(tester)).reply;
            expect(called('stopScreenOcr'), isTrue);
            // 查词卡是收起（留着 WebView 与 route）而不是关掉；主窗这时才拉到前台。
            expect(target.log, <String>['suspend', 'front']);
            appModel.navigatorKey.currentState!.pop(false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            final Map<String, Object?> result = await reply;
            expect(result['cancelled'], isTrue);
            expect(target.log, <String>[
              'suspend',
              'front',
              'settle:minimized',
              'restore:${target.suspendedGeneration}:${0x2468}',
            ]);
          });

          testWidgets('反馈 uEnwXmBIR0：点字查词带上借主窗的上下文——冻结层之前记的主窗状态、先收冻结层', (
            WidgetTester tester,
          ) async {
            const MainWindowPresentation before = MainWindowPresentation(
              placement: MainWindowPlacement.minimized,
              foregroundApp: 99,
            );
            target.presentation = before;
            await prefs.setScreenOcrCardFrameOnMine(false);
            mockCapture(tester, <String, Object?>{
              'png': tinyPng,
              'screen': <double>[0, 0, 1920, 1080],
            });
            target.onRecognize = (Uint8List bytes) async =>
                const SystemOcrPageResult(
                  lines: <SystemOcrTextLine>[line],
                  imageWidth: 1920,
                  imageHeight: 1080,
                );
            await pumpHost(tester);
            await tapAction(tester, 'screen_ocr');
            await fromNative(tester, 'screenOcrTap', <String, Object?>{
              'x': 350.0,
              'y': 220.0,
            });
            final OverlayExcursionContext excursion =
                target.lookups.single.excursion!;
            expect(excursion.presentation, same(before));
            expect(called('stopScreenOcr'), isFalse);
            await tester.runAsync(() async => excursion.prepare!());
            expect(called('stopScreenOcr'), isTrue, reason: '冻结层盖满屏幕，会挡住主窗');
          });

          testWidgets('主窗原来收在托盘：框完再藏回托盘', (WidgetTester tester) async {
            target.presentation = const MainWindowPresentation(
              placement: MainWindowPlacement.hidden,
              foregroundApp: 77,
            );
            final Future<Map<String, Object?>> reply =
                (await mineWithFramePicker(tester)).reply;
            appModel.navigatorKey.currentState!.pop(false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            await reply;
            expect(target.log.sublist(2), <String>[
              'settle:hidden',
              'restore:${target.suspendedGeneration}:77',
            ]);
          });

          testWidgets('查词卡收不起来：退回关卡，主窗留在前台说结果（不放回）', (
            WidgetTester tester,
          ) async {
            target.suspendSucceeds = false;
            final Future<Map<String, Object?>> reply =
                (await mineWithFramePicker(tester)).reply;
            expect(target.log, <String>['suspend', 'dismiss', 'front']);
            appModel.navigatorKey.currentState!.pop(false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            await reply;
            expect(target.log, <String>['suspend', 'dismiss', 'front']);
          });
        });

        testWidgets('没装对应语言的识别器（默认日语）：冻结层提示去装语言，点任意处退出', (
          WidgetTester tester,
        ) async {
          mockCapture(tester, <String, Object?>{
            'png': png,
            'screen': <double>[0, 0, 1920, 1080],
          });
          target.onRecognize = (Uint8List bytes) async =>
              throw const SystemOcrUnavailableException(
                kSystemOcrLanguageUnavailableReason,
              );
          await pumpHost(tester);
          await tapAction(tester, 'screen_ocr');
          final Map<Object?, Object?> update = argsOf('updateScreenOcrOverlay');
          expect(
            update['message'],
            t.floating_ball_ocr_language_pack_missing(language: '日本語 (ja)'),
          );
          expect(update['lines'], isEmpty);
          await fromNative(tester, 'screenOcrTap', <String, Object?>{
            'x': 10.0,
            'y': 10.0,
          });
          expect(called('stopScreenOcr'), isTrue);
        });

        testWidgets('Linux 本机 OCR 模型没下载：冻结层提示去设置里下载', (
          WidgetTester tester,
        ) async {
          mockCapture(tester, <String, Object?>{
            'png': png,
            'screen': <double>[0, 0, 1920, 1080],
          });
          target.onRecognize = (Uint8List bytes) async =>
              throw const SystemOcrUnavailableException(
                kSystemOcrModelUnavailableReason,
              );
          await pumpHost(tester);
          await tapAction(tester, 'screen_ocr');
          final Map<Object?, Object?> update = argsOf('updateScreenOcrOverlay');
          expect(update['message'], t.floating_ball_ocr_model_missing);
          expect(update['lines'], isEmpty);
        });

        testWidgets('默认内容语言是中文且没装中文识别器：提示里写的是中文', (WidgetTester tester) async {
          await prefs.setDefaultContentLanguage('zh-Hans');
          mockCapture(tester, <String, Object?>{
            'png': png,
            'screen': <double>[0, 0, 1920, 1080],
          });
          target.onRecognize = (Uint8List bytes) async =>
              throw const SystemOcrUnavailableException(
                kSystemOcrLanguageUnavailableReason,
              );
          await pumpHost(tester);
          await tapAction(tester, 'screen_ocr');
          expect(
            argsOf('updateScreenOcrOverlay')['message'],
            t.floating_ball_ocr_language_pack_missing(
              language: '简体中文 (zh-Hans)',
            ),
          );
        });

        testWidgets('没识别到字：冻结层上直接说', (WidgetTester tester) async {
          mockCapture(tester, <String, Object?>{
            'png': png,
            'screen': <double>[0, 0, 1920, 1080],
          });
          await pumpHost(tester);
          await tapAction(tester, 'screen_ocr');
          expect(
            argsOf('updateScreenOcrOverlay')['message'],
            t.floating_ball_ocr_empty,
          );
        });

        testWidgets('没有屏幕录制权限：不识别，唤起主窗提示去系统设置授权', (WidgetTester tester) async {
          mockCapture(tester, <String, Object?>{'error': 'permission_denied'});
          await pumpHost(tester);
          await tapAction(tester, 'screen_ocr');
          expect(target.log, <String>['dismiss', 'front']);
          await tester.pump();
          expect(
            find.text(t.floating_ball_ocr_screen_permission),
            findsOneWidget,
          );
          expect(called('updateScreenOcrOverlay'), isFalse);
        });

        testWidgets('截图途中被作废（Linux 异步 portal）：静默收场，不唤起主窗、不报失败', (
          WidgetTester tester,
        ) async {
          mockCapture(tester, <String, Object?>{'error': 'cancelled'});
          await pumpHost(tester);
          await tapAction(tester, 'screen_ocr');
          expect(target.log, <String>['dismiss']);
          await tester.pump();
          expect(find.text(t.floating_ball_ocr_failed), findsNothing);
          expect(called('updateScreenOcrOverlay'), isFalse);
        });
      });

      testWidgets('打开 Fushi：只唤起主窗', (WidgetTester tester) async {
        await pumpHost(tester);
        final int before = appModel.homeDictionaryTabRequest.value.seq;
        await tapAction(tester, 'open_app');
        expect(target.log, <String>['front']);
        expect(appModel.homeDictionaryTabRequest.value.seq, before);
      });
    });
  });

  // BUG-2911：iOS 横屏左右安全区对称，只避让灵动岛那一侧。平台门走测试缝，
  // 任何平台都跑这组。
  group('BUG-2911 iOS 横屏外壳边', () {
    const Size window = Size(869, 399.7);
    const double inset = 61.6;
    late Object? nativeEdge;
    late int queries;

    setUp(() {
      debugSensorHousingEdgePlatformOverride = true;
      nativeEdge = 'left';
      queries = 0;
    });

    tearDown(() {
      debugSensorHousingEdgePlatformOverride = null;
      FloatingBallChannel.debugResetHandler();
    });

    /// iPhone 17 Pro 横屏实测窗口与安全区；原生查询回 [nativeEdge]。
    Future<void> pumpLandscape(WidgetTester tester, String dock) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = window;
      tester.view.viewPadding = const FakeViewPadding(
        left: inset,
        right: inset,
        bottom: 19.9,
      );
      addTearDown(tester.view.reset);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        FloatingBallChannel.channel,
        (MethodCall call) async {
          if (call.method != 'sensorHousingEdge') return null;
          queries++;
          return nativeEdge;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          FloatingBallChannel.channel,
          null,
        ),
      );
      await prefs.setFloatingBallPosition(dock, 0.5);
      await pumpHost(tester);
      await tester.pumpAndSettle();
    }

    /// 原生在界面方向变化时推来的新外壳边。
    Future<void> pushEdge(WidgetTester tester, String? edge) async {
      final ByteData message = const StandardMethodCodec().encodeMethodCall(
        MethodCall('sensorHousingEdgeChanged', edge),
      );
      await tester.runAsync(() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          FloatingBallChannel.channel.name,
          message,
          (_) {},
        );
      });
      await tester.pumpAndSettle();
    }

    Rect ballRect(WidgetTester tester) =>
        tester.getRect(byKey('fushi_reader_floating_ball_icon'));

    testWidgets('外壳在左：右停靠收起球贴屏幕右缘；推来「右」后改为避让右侧', (WidgetTester tester) async {
      await pumpLandscape(tester, 'right');
      expect(queries, 1, reason: '首次取值走查询');
      expect(ballRect(tester).right, greaterThan(window.width));

      // 横屏左 ↔ 右翻转：窗口尺寸与安全区都不变，查询也不再发生（原生若被
      // 重查仍会答旧的 left），只有推送能把球挪出灵动岛底下。
      await pushEdge(tester, 'right');
      expect(queries, 1);
      expect(ballRect(tester).right, lessThan(window.width - inset + 20));
    });

    testWidgets('外壳在左：左停靠球仍避让 inset；推来「右」后左侧贴边', (WidgetTester tester) async {
      await pumpLandscape(tester, 'left');
      expect(ballRect(tester).left, greaterThan(inset - 20));

      await pushEdge(tester, 'right');
      expect(ballRect(tester).left, lessThan(0));

      // 原生说不知道（方向未知）：两侧都避让。
      await pushEdge(tester, null);
      expect(ballRect(tester).left, greaterThan(inset - 20));
    });
  });

  group('静止态零无变化重建（BUG-5583 / #5589）', () {
    testWidgets('场景快照未变、无挂起请求清空回 false 时均不再触发额外排帧', (
      WidgetTester tester,
    ) async {
      await pumpHost(tester);
      await tester.pumpAndSettle();
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);

      // 1) 无变化的路由/场景通知不排帧。
      FloatingBallSceneRegistry.instance.routeChanged();
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      FloatingBallSceneRegistry.instance.notifyListeners();
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);

      // 2) pendingOpenLookupPage 置 true 排一次重建，帧后 _flushOpenLookupPage 把它
      //    清回 false 时不应再触发多余的二次排帧。
      pendingOpenLookupPage.value = true;
      expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(pendingOpenLookupPage.value, isFalse);
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    });
  });
}

class _LookupTextCall {
  _LookupTextCall(
    this.text,
    this.anchorScreenRect,
    this.physicalPlacement, {
    this.sentence = '',
    this.miningHandler,
    this.sentenceAudio,
    this.excursion,
  });

  final OverlayExcursionContext? excursion;
  final String text;
  final String sentence;
  final OverlayMiningHandler? miningHandler;
  final Future<CrossAppAudioSnapshot?>? sentenceAudio;
  final Rect? anchorScreenRect;
  final GlobalLookupPhysicalPlacement? physicalPlacement;
}

/// 记下宿主把每颗按钮分发到了哪条路、带了什么参数。
class _RecordingActionTarget extends DesktopSystemBallActionTarget {
  bool overlayAvailable = true;
  final List<String> log = <String>[];
  final List<_LookupTextCall> lookups = <_LookupTextCall>[];

  @override
  bool get overlayLookupAvailable => overlayAvailable;

  @override
  Future<void> lookupSelection() async => log.add('selection');

  final List<OverlayNotice> notices = <OverlayNotice>[];

  @override
  Future<bool> showNotice(OverlayNotice notice) async {
    log.add('notice');
    notices.add(notice);
    return true;
  }

  @override
  Future<bool> lookupWholeText(
    String text, {
    GlobalLookupPhysicalPlacement? physicalPlacement,
    Future<CrossAppAudioSnapshot?>? sentenceAudio,
  }) async {
    log.add('lookupWholeText');
    lookups.add(
      _LookupTextCall(
        text,
        null,
        physicalPlacement,
        sentenceAudio: sentenceAudio,
      ),
    );
    return true;
  }

  @override
  Future<bool> lookupText(
    String text, {
    String sentence = '',
    Rect? anchorScreenRect,
    GlobalLookupPhysicalPlacement? physicalPlacement,
    OverlayMiningHandler? miningHandler,
    Future<CrossAppAudioSnapshot?>? sentenceAudio,
    OverlayExcursionContext? excursion,
  }) async {
    log.add('lookupText');
    lookups.add(
      _LookupTextCall(
        text,
        anchorScreenRect,
        physicalPlacement,
        sentence: sentence,
        miningHandler: miningHandler,
        sentenceAudio: sentenceAudio,
        excursion: excursion,
      ),
    );
    return true;
  }

  /// 截屏识字的识别结果（测试按需替换成抛错 / 空结果）。
  Future<SystemOcrPageResult> Function(Uint8List png) onRecognize =
      (Uint8List png) async => const SystemOcrPageResult(
        lines: <SystemOcrTextLine>[],
        imageWidth: 1,
        imageHeight: 1,
      );

  /// 每次截屏识字交给系统 OCR 的语言（按调用顺序）。
  final List<String> recognizeLanguages = <String>[];

  /// 每次截屏识字宿主交来的识别器（按调用顺序）。
  final List<SystemOcrPlatform?> recognizeEngines = <SystemOcrPlatform?>[];

  /// 本机 OCR 模型是否就绪（截屏识字引擎「跟随全局」解析用）。默认没下载：不碰
  /// 真实模型目录。
  bool modelReady = false;

  @override
  Future<bool> localModelReady(SystemOcrPlatform Function() localModel) async =>
      modelReady;

  /// 本设备是否已同意把截屏发给 Google Lens。
  bool lensConsent = true;

  @override
  Future<bool> hasLensConsent({
    required GoogleLensDisclosureScene scene,
  }) async => lensConsent;

  /// 每次弹 Lens 同意框用的场景（文案）。
  final List<GoogleLensDisclosureScene> askedLensScenes =
      <GoogleLensDisclosureScene>[];

  /// 每次弹 Lens 同意框时传进来的 context 之上有没有根 Navigator。
  final List<bool> lensConsentContextHasNavigator = <bool>[];

  @override
  Future<bool> askLensConsent(
    BuildContext context, {
    required GoogleLensDisclosureScene scene,
  }) async {
    log.add('askLensConsent');
    askedLensScenes.add(scene);
    // 真实实现（showFushiConfirmDialog）要从这个 context 找根 Navigator；宿主自己的
    // context 在 Navigator 平级、找不到（反馈 zkQylCmcKq）。
    lensConsentContextHasNavigator.add(
      Navigator.maybeOf(context, rootNavigator: true) != null,
    );
    return false;
  }

  @override
  Future<SystemOcrPageResult> recognize(
    Uint8List png, {
    required String language,
    SystemOcrPlatform? engine,
  }) async {
    log.add('recognize');
    recognizeLanguages.add(language);
    recognizeEngines.add(engine);
    return onRecognize(png);
  }

  @override
  Future<void> dismissLookup() async => log.add('dismiss');

  @override
  Future<void> bringMainWindowToFront() async => log.add('front');

  /// [captureMainWindowPresentation] 回的呈现状态（反馈 6RETmKY1TH）。
  MainWindowPresentation? presentation = const MainWindowPresentation(
    placement: MainWindowPlacement.onScreen,
  );

  /// [captureMainWindowPresentation] 被调了几次（不进 [log]：既有截屏用例按 log 断言）。
  int presentationCaptures = 0;

  @override
  Future<MainWindowPresentation?> captureMainWindowPresentation() async {
    presentationCaptures++;
    return presentation;
  }

  @override
  Future<void> settleMainWindowPresentation(
    MainWindowPresentation presentation,
  ) async => log.add('settle:${presentation.placement.name}');

  /// 查词卡收不收得起来。
  bool suspendSucceeds = true;

  /// [suspendLookup] 发出去的 generation。
  final int suspendedGeneration = 4242;

  @override
  Future<LookupCardSuspension?> suspendLookup() async {
    log.add('suspend');
    return suspendSucceeds
        ? LookupCardSuspension(
            route: GlobalLookupChannel.currentRoute,
            generation: suspendedGeneration,
          )
        : null;
  }

  @override
  Future<bool> restoreLookup(
    LookupCardSuspension suspension, {
    int? returnForeground,
  }) async {
    log.add('restore:${suspension.generation}:$returnForeground');
    return true;
  }
}

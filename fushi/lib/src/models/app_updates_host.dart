import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/updates/release_model.dart' show UpdateChannel;
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/feedback/feedback_reply_pref.dart';
import 'package:fushi/src/feedback/feedback_reply_state.dart'
    show decodeFeedbackNotificationPayload;
import 'package:fushi/src/media/listening_reminder.dart'
    show kListeningReminderNotificationPayload;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart' show updateFeedEnabledPref;
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi/src/updates/local_update_notifier.dart';
import 'package:fushi/src/updates/update_check_scheduler.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/updates/update_notifier.dart';
import 'package:fushi/src/updates/usage_heartbeat.dart';

/// 系统通知点击后要跳的界面入口。界面层的函数由装配方（`AppModel`）注入：本文件在
/// `models/` 下，闭包不能连到页面（`import_cycle_guard_test`）。
@immutable
class AppUpdateNotificationRoutes {
  const AppUpdateNotificationRoutes({
    required this.navigatorContext,
    required this.bringMainWindowToFront,
    required this.openFeedbackTicket,
    required this.openUpdatesCenter,
    required this.openUpdateFeedEntry,
  });

  /// 全局 Navigator 的当前上下文；没有（启动早期）为 null。
  final BuildContext? Function() navigatorContext;

  /// 把主窗唤到前台（Windows 的 toast 激活只回调进程，不会替我们拉起主窗）。
  final Future<void> Function() bringMainWindowToFront;

  /// 那条反馈的详情页。
  final Future<void> Function(BuildContext context, String feedbackId)
  openFeedbackTicket;

  /// 更新中心。
  final Future<void> Function(BuildContext context, UpdateFeedService feed)
  openUpdatesCenter;

  /// 一条更新的落点（番剧 = 播放该集）。
  final Future<void> Function(BuildContext context, UpdateFeedEntryRow entry)
  openUpdateFeedEntry;
}

/// [AppUpdatesHost] 对宿主（AppModel）的最小接口：每次用到时现读当前这一代的连接、
/// 偏好仓库与就绪状态（不在构造时绑定某一代）。
abstract interface class AppUpdatesContext {
  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 当前这一代的偏好仓库。
  PreferencesRepository get prefsRepo;

  /// 库会话是否已开（换库窗口里为 false）。装载状态：经本接口的读取同样进 ready-check 账本。
  @loadState
  bool get isDatabaseReady;
}

/// 更新提醒这一域（架构重构 F7 第二轮）：本进程唯一的系统通知后端、更新中心的投递服务
/// （[feed]）、后台更新检查调度、安装统计心跳、系统通知点击路由。
///
/// 进程级、懒：弹窗词典与悬浮词典是另外两个 entry point，它们也可能间接走到会投递的
/// 代码路径，所以「谁用谁建」，用不到的进程一分钱不花。[feed] 握着当代连接与偏好仓库，
/// 随库会话换代（登记在 [ownerScope] 给出的那一代上）。
///
/// 依赖由构造参数注入（当代连接 / 偏好 / 就绪状态经 [AppUpdatesContext] 现读，生命周期
/// 是现取的闭包）；在线源宿主相关的
/// 探针表由装配方给（[probes]），本类只负责把它们登记成库上的后台工作、按开关门控、排期。
class AppUpdatesHost {
  AppUpdatesHost({
    required AppUpdatesContext context,
    required ResourceScope Function() ownerScope,
    required Map<UpdateFeedKind, UpdateProbe> Function(UpdateFeedService feed)
    probes,
    required Set<UpdateFeedKind> Function() extensionKinds,
    required String Function() executableVersion,
    required UpdateChannel Function() channel,
    required AppUpdateNotificationRoutes routes,
  }) : _context = context,
       _ownerScope = ownerScope,
       _probes = probes,
       _extensionKinds = extensionKinds,
       _executableVersion = executableVersion,
       _channel = channel,
       _routes = routes;

  final AppUpdatesContext _context;

  /// 当前这一代的偏好仓库（每次现读）。
  PreferencesRepository get _prefs => _context.prefsRepo;
  final ResourceScope Function() _ownerScope;
  final Map<UpdateFeedKind, UpdateProbe> Function(UpdateFeedService feed)
  _probes;
  final Set<UpdateFeedKind> Function() _extensionKinds;
  final String Function() _executableVersion;
  final UpdateChannel Function() _channel;
  final AppUpdateNotificationRoutes _routes;

  /// v101 统一更新提醒。四个投递方（番剧订阅检查、漫画库刷新、扩展检查、app 版本检查）
  /// 与更新页共用这一份。它握着这一代的连接与偏好仓库：随这一代丢弃，下一代按新连接懒建。
  final OwnedSlot<UpdateFeedService> _feedSlot = OwnedSlot<UpdateFeedService>(
    'updateFeedService',
    (UpdateFeedService feed) => feed.dispose(),
  );

  /// 当代的更新中心投递服务。
  UpdateFeedService get feed => _feedSlot.obtain(
    _ownerScope(),
    () => UpdateFeedService(
      database: _context.database,
      prefs: _prefs,
      notifier: systemNotifier,
      notificationText: localizedUpdateNotificationText,
    )..watchSettledNotifications(),
  );

  /// 本进程唯一的系统通知后端（更新提醒、反馈回复提醒、连续收听提醒共用）。
  ///
  /// 必须只有一份：`flutter_local_notifications` 的插件是进程内单例，点击回调只有
  /// 一个槽位，谁最后 `initialize` 谁赢——两个消费方各建一份，先建的那方的通知点了
  /// 就没反应。所以点击统一进 [_onSystemNotificationResponse]，按载荷分派。
  UpdateNotifier get systemNotifier =>
      _systemNotifier ??= LocalUpdateNotifier.isSupportedPlatform
      ? LocalUpdateNotifier(
          appName: 'Fushi',
          androidChannelName: t.notification_channel_updates,
          groupTitle: t.updates_notification_header,
          onResponse: _onSystemNotificationResponse,
        )
      : const NoopUpdateNotifier();
  UpdateNotifier? _systemNotifier;

  /// 固定载荷的通知由谁接：发通知的那一方把自己的落点登记进来（载荷 → 打开什么）。
  final Map<String, Future<void> Function(BuildContext context)>
  notificationHandlers =
      <String, Future<void> Function(BuildContext context)>{};

  /// 用户点了系统通知。先把窗口唤到前台。连续收听提醒 → 到此为止。反馈回复通知 → 那条
  /// 反馈的详情；其余是更新提醒：本体 / 「打开」→ 那条更新的落点（番剧 = 播放该集）；
  /// 「查看更新」/ 载荷解不出 / 条目已被清 → 更新中心。
  Future<void> _onSystemNotificationResponse(
    UpdateNotificationResponse response,
  ) async {
    await _routes.bringMainWindowToFront();
    // 连续收听提醒：唤到前台就是全部（提醒本身已经在通知里说完了）。
    if (response.payload == kListeningReminderNotificationPayload) return;
    final BuildContext? context = _routes.navigatorContext();
    if (context == null || !context.mounted) return;
    if (notificationHandlers[response.payload]
        case final Future<void> Function(BuildContext) handler) {
      await handler(context);
      return;
    }
    final String? feedbackId = decodeFeedbackNotificationPayload(
      response.payload,
    );
    if (feedbackId != null) {
      await _routes.openFeedbackTicket(context, feedbackId);
      return;
    }
    if (!_context.isDatabaseReady) return;
    final UpdateNotificationPayload? payload = UpdateNotificationPayload.decode(
      response.payload,
    );
    final UpdateFeedEntryRow? entry =
        payload == null || response.actionId == kUpdateNotificationActionViewAll
        ? null
        : await _context.database.getUpdateFeedEntry(payload.entryId);
    if (!context.mounted) return;
    if (entry == null) {
      await _routes.openUpdatesCenter(context, feed);
      return;
    }
    // 与更新中心页同序：先标已读（「点开过」不取决于跳转成败），再跳。
    await feed.markSeen(<String>[entry.entryId]);
    if (!context.mounted) return;
    await _routes.openUpdateFeedEntry(context, entry);
  }

  /// 「打开落点」按钮的文案，按域。
  static String _openActionLabel(UpdateFeedKind kind) => switch (kind) {
    UpdateFeedKind.videoEpisode => t.updates_notification_open_video_episode,
    UpdateFeedKind.mangaChapter => t.updates_notification_open_manga_chapter,
    UpdateFeedKind.mangaExtension ||
    UpdateFeedKind.animeExtension ||
    UpdateFeedKind.novelExtension =>
      t.updates_notification_open_manga_extension,
    UpdateFeedKind.appRelease => t.updates_notification_open_app_release,
  };

  /// 通知文案的本地化外壳。服务层默认实现只组装结构（那一层要能在纯 Dart 单测里
  /// 跑，slang 的 `t` 需要 Flutter binding），这里补上句子与按钮。
  ///
  /// 正文 = 副标题 · 发布时刻（`MM-dd HH:mm`，本地化无关——toast 一行放不下
  /// 长格式，17 种语言一致）；多条时「第一条 等 N 项」。时刻只在**单条**时进正文：
  /// 汇总条的时刻属于谁说不清。
  static UpdateNotificationText localizedUpdateNotificationText(
    UpdateFeedKind kind,
    List<UpdateFeedDraft> fresh,
  ) {
    final UpdateFeedDraft first = fresh.first;
    final String openLabel = _openActionLabel(kind);
    final String viewAllLabel = t.updates_notification_view_all;
    if (fresh.length == 1) {
      final int? publishedAt = first.publishedAt;
      final String body = <String>[
        if (first.subtitle case final String subtitle when subtitle.isNotEmpty)
          subtitle,
        if (publishedAt != null)
          _shortMoment(DateTime.fromMillisecondsSinceEpoch(publishedAt)),
      ].join(' · ');
      return UpdateNotificationText(
        title: first.title,
        body: body,
        openLabel: openLabel,
        viewAllLabel: viewAllLabel,
      );
    }
    final String firstLine = first.subtitle == null || first.subtitle!.isEmpty
        ? first.title
        : '${first.title} · ${first.subtitle}';
    return UpdateNotificationText(
      title: first.title,
      body: t.updates_notification_summary(
        first: firstLine,
        count: fresh.length - 1,
      ),
      openLabel: openLabel,
      viewAllLabel: viewAllLabel,
    );
  }

  /// `MM-dd HH:mm`：[FushiTimeFormat.dayKey] 去掉年份 + [FushiTimeFormat.hourMinute]。
  static String _shortMoment(DateTime time) =>
      '${FushiTimeFormat.dayKey(time).substring(5)} '
      '${FushiTimeFormat.hourMinute(time)}';

  UpdateCheckScheduler? _scheduler;
  UsageHeartbeat? _heartbeat;

  /// 启动后台更新检查（番剧新集、漫画新章、各扩展域）与安装统计心跳。幂等，重复调用不再
  /// 起第二个定时器。
  ///
  /// **app 版本不在这里**：启动期的 `UpdateChecker.scheduleCheck` 已经在查，那条链路顺手
  /// 把结果投给更新中心即可（见 home_page 的 onUpdateAvailable），再排一个定时器只会重复
  /// 请求。各域探针怎么建（要不要为后台检查拉起在线源宿主）由装配方的 [probes] 决定。
  void startUpdateChecks() {
    if (_scheduler != null) return;
    final UpdateFeedService feed = this.feed;
    final PreferencesRepository prefs = _prefs;
    // 通知后端在这里（HomePage 已就绪、navigator 已存在）初始化：点击回调与
    // 冷启动回放都要有可跳转的 context。
    // 反馈回复提醒共用同一个通知后端：更新提醒的系统通知关着、反馈回复开着时，
    // 点击回调与冷启动回放也得挂上，否则点反馈通知拉起的 app 不会跳到那条反馈。
    unawaited(
      feed.warmUpNotifier(
        otherConsumers: feedbackReplyNotificationsEnabled(prefs),
      ),
    );
    final UpdateCheckScheduler scheduler = UpdateCheckScheduler(
      db: _context.database,
      // 番剧新集域只看 `video_library_auto_update`，不看提醒开关（见
      // [updateCheckKindGate]）。
      isKindEnabled: updateCheckKindGate(
        videoLibraryAutoUpdate: () => _prefs.videoLibraryAutoUpdate,
        notifyEnabled: (UpdateFeedKind kind) =>
            _prefs.get(updateFeedEnabledPref(kind)),
      ),
      // BUG-5387 审查遗留：后台更新探针都是后台写手（联网查新集 / 新章节并写库、
      // 投递更新中心），统一登记成当前库的后台工作——换库时关库等它们停稳，在途
      // 请求随关库中断。
      probes: _asDatabaseWork(_probes(feed)),
      // 自动更新开着时：各扩展域在启动这一轮无视 24 小时间隔照查——自动安装
      // 只在「刚启动、还没碰过在线源」时做，被推迟的更新要在下次启动兑现。
      dueOnStart: prefs.mihonExtensionAutoUpdate
          ? _extensionKinds()
          : const <UpdateFeedKind>{},
    );
    _scheduler = scheduler;
    scheduler.start();
    // 安装统计心跳（iOS / 关了开关时它自己不发）：与更新检查同生命周期。
    final UsageHeartbeat heartbeat = UsageHeartbeat.forFushi(
      prefs: prefs,
      executableVersion: _executableVersion(),
      channel: () => _channel().name,
    );
    _heartbeat = heartbeat;
    heartbeat.start();
  }

  /// 停掉 [startUpdateChecks] 起的调度器与心跳（随 AppModel 一起释放；停完可再 start）。
  void dispose() {
    final UpdateCheckScheduler? scheduler = _scheduler;
    final UsageHeartbeat? heartbeat = _heartbeat;
    _scheduler = null;
    _heartbeat = null;
    unawaited(scheduler?.stop());
    unawaited(heartbeat?.stop());
  }

  /// 把每个更新探针包成「当前库的后台工作」（见 [FushiDatabase.runBackgroundWork]）。
  /// 每次跑探针时才取连接：换过库后跑的探针登记在新库上。
  Map<UpdateFeedKind, UpdateProbe> _asDatabaseWork(
    Map<UpdateFeedKind, UpdateProbe> probes,
  ) => <UpdateFeedKind, UpdateProbe>{
    for (final MapEntry<UpdateFeedKind, UpdateProbe> entry in probes.entries)
      entry.key: () => _context.database.runBackgroundWork<void>(
        'updates.${entry.key.name}',
        (DatabaseWorkToken _) => entry.value(),
      ),
  };
}

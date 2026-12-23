/// 统一更新提醒的服务层：**唯一**的投递入口与消费入口（v101）。
///
/// 四个域（番剧新集 / 漫画新章 / 漫画扩展新版 / app 新版）只调 [publishBatch]，
/// 剩下的事——开关过滤、幂等、系统通知合并、已读——全在这里，各域不再各写一遍。
library;

import 'dart:async' show StreamSubscription, unawaited;
import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        UpdateFeedEntriesCompanion,
        UpdateFeedEntryRow,
        ContractError;

import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kUpdateSystemNotificationsEnabledPref, updateFeedEnabledPref;
import 'package:fushi_engine/updates/notice_state_ledger.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi_engine/updates/update_feed_port.dart';
// 纯数据与端口住在引擎（依赖方向 app → 引擎，见 update_feed_port.dart）；
// 这里 re-export 让既有调用点照旧只 import 本文件。
export 'package:fushi_engine/updates/update_feed_port.dart'
    show UpdateFeedDraft, UpdateFeedPublisher;
import 'package:fushi/src/updates/update_notifier.dart';

/// 一次投递的结果。域侧一般不用看，[newEntries] 供调用方写日志或做后续动作。
class UpdateFeedPublishResult {
  const UpdateFeedPublishResult({
    required this.newEntries,
    required this.notificationSent,
  });

  /// 本轮**第一次**出现的事件（已经投递过的不在内）。
  final List<UpdateFeedDraft> newEntries;

  /// 是否真的发出了系统通知（开关关、权限被拒、无新事件时为 false）。
  final bool notificationSent;

  bool get hasNew => newEntries.isNotEmpty;
}

/// 更新提醒服务。
///
/// 生命周期：随 `AppModel` 一份，进程内单例。它**不自己起定时器**——什么时候去
/// 检查是各域自己的事（番剧走既有订阅检查节奏、漫画走库更新调度、app 走启动检查），
/// 这里只负责「发现了之后怎么办」。把调度也塞进来会让这一层同时owning四种完全
/// 不同的节奏，而那四种节奏本来就该由最懂它的域来定。
/// 投递实现：端口定义在引擎侧（[UpdateFeedPublisher]），依赖方向 app → 引擎。
/// 显式 implements 是有意的——不写的话，端口签名将来改了这里不会被编译器拦住。
class UpdateFeedService implements UpdateFeedPublisher {
  UpdateFeedService({
    required FushiDatabase database,
    required PreferencesRepository prefs,
    UpdateNotifier notifier = const NoopUpdateNotifier(),
    DateTime Function() now = DateTime.now,
    UpdateNotificationText Function(UpdateFeedKind, List<UpdateFeedDraft>)?
    notificationText,
  }) : _db = database,
       _prefs = prefs,
       _notifier = notifier,
       _now = now,
       _notificationText = notificationText ?? updateNotificationText;

  final FushiDatabase _db;
  final PreferencesRepository _prefs;
  final UpdateNotifier _notifier;
  final DateTime Function() _now;

  /// 通知文案组装。默认是 [updateNotificationText]（纯结构、无 i18n）；装配处
  /// （`AppModel`）注入带 slang `t` 的实现，把「3 部作品更新」这类句子本地化。
  /// 走注入而不是在这里 import `t`：这一层要能在纯 Dart 单测里跑，slang 的 `t`
  /// 需要 Flutter binding。
  final UpdateNotificationText Function(UpdateFeedKind, List<UpdateFeedDraft>)
  _notificationText;

  /// 通知后端只初始化一次；null = 还没初始化过。
  bool? _notifierReady;

  /// 系统权限的最近一次查询结果；null = 还没查过。启动期 [warmUpNotifier] 与
  /// [enableSystemNotifications] 之后刷新，设置页的开关同步读它。
  bool? _permissionGranted;

  /// 本进程内发过、还没撤的通知：通知 id → 域与它说的那几条。[markAllSeen] 撤通知时要
  /// 知道该域挂着哪些（分组通知的 id 由组名派生，事先不可枚举）；条目在别的设备上看过 /
  /// 清掉时要知道哪条通知已经没事可说（[cancelSettledNotifications]）。
  final Map<int, ({UpdateFeedKind kind, Set<String> entryIds})> _shown =
      <int, ({UpdateFeedKind kind, Set<String> entryIds})>{};

  StreamSubscription<void>? _settledWatch;

  /// 开始跟着条目表撤掉已经没事可说的系统通知（见 [cancelSettledNotifications]）。
  /// 幂等；配 [dispose]。
  void watchSettledNotifications() {
    _settledWatch ??= watchChanged().listen(
      (_) => unawaited(cancelSettledNotifications()),
    );
  }

  Future<void> dispose() async {
    await _settledWatch?.cancel();
    _settledWatch = null;
  }

  /// 撤掉说的条目全都看过或清掉了的那些系统通知。条目在配对设备上被看过 / 清掉时，状态
  /// 经同步直接落到条目表（不经过本服务），通知栏那条由这里跟上。
  Future<void> cancelSettledNotifications() async {
    // 查库期间可能又发了新通知（同一个 id 也可能换成说别的条目）：只处理查之前就挂着、
    // 到现在也没换过的那些。
    final Map<int, ({UpdateFeedKind kind, Set<String> entryIds})> shown =
        Map<int, ({UpdateFeedKind kind, Set<String> entryIds})>.of(_shown);
    if (shown.isEmpty) return;
    final Set<String> unseen = <String>{
      for (final UpdateFeedEntryRow row in await _db.updateFeedEntriesWhere(
        entryIds: <String>{
          for (final ({UpdateFeedKind kind, Set<String> entryIds}) s
              in shown.values)
            ...s.entryIds,
        },
        unseenOnly: true,
      ))
        row.entryId,
    };
    for (final MapEntry<int, ({UpdateFeedKind kind, Set<String> entryIds})> e
        in shown.entries) {
      if (e.value.entryIds.any(unseen.contains)) continue;
      if (!identical(_shown[e.key]?.entryIds, e.value.entryIds)) continue;
      _shown.remove(e.key);
      await _notifier.cancel(e.key);
    }
  }

  /// 系统通知总开关（用户偏好）。默认开；关掉后仍照常投递、照常出红点。
  ///
  /// 只是偏好的一半：真能不能发还要系统点头（[systemNotificationsGranted]）。
  /// 设置页显示 [systemNotificationsActive]，发通知也以它为准。
  bool get systemNotificationsEnabled =>
      _prefs.get(kUpdateSystemNotificationsEnabledPref);

  /// 系统当前允不允许发（最近一次查询的结果；没查过按不允许）。
  bool get systemNotificationsGranted => _permissionGranted ?? false;

  /// 偏好开着 **且** 系统已授权——设置页开关显示的就是这个值。开关只有一种
  /// 「开」：两边都开；缺任一边都显示为关，用户再打开就是一次申请。
  bool get systemNotificationsActive =>
      systemNotificationsEnabled && systemNotificationsGranted;

  /// 用户关掉「系统通知」。不碰系统权限（撤回权限只能在系统设置里做）。
  Future<void> disableSystemNotifications() async {
    await _prefs.set(kUpdateSystemNotificationsEnabledPref, false);
  }

  /// 用户打开「系统通知」——**这是唯一会弹系统权限对话框的地方**。偏好先写开，
  /// 再向系统申请；被拒的话偏好仍是开的，但 [systemNotificationsActive] 为假，
  /// 开关显示为关，下次再打开就再申请一次（系统「不再询问」之后申请立即返回
  /// 拒绝，用户得去系统设置授权）。返回申请后的最终状态。
  Future<bool> enableSystemNotifications() async {
    await _prefs.set(kUpdateSystemNotificationsEnabledPref, true);
    _notifierReady ??= await _notifier.ensureReady();
    if (_notifierReady != true) return _permissionGranted = false;
    return _permissionGranted = await _notifier.requestPermission();
  }

  /// **只查询**系统此刻允不允许发通知（不弹框），并刷新 [systemNotificationsGranted]。
  /// 新手引导的权限步骤用它显示现状：用户可能刚从系统设置里改完回来。
  Future<bool> refreshSystemNotificationsGranted() async {
    _notifierReady ??= await _notifier.ensureReady();
    if (_notifierReady != true) return _permissionGranted = false;
    return _permissionGranted = await _notifier.hasPermission();
  }

  /// 启动期把通知后端初始化好：注册点击回调、回放「被通知冷启动」的那次点击、
  /// 让上个进程留下的通知能被撤销。没有这一步，回调只在本进程**第一次发通知**
  /// 时才挂上——重启后点昨晚那条「播放」什么都不发生。总开关关着就不初始化。
  ///
  /// **不申请权限，只查询**：这里跑在 HomePage 就绪那一帧，用户没做任何动作。
  /// 权限申请只在 [enableSystemNotifications]（BUG-2498）。
  ///
  /// [otherConsumers]：同一个通知后端还有别的消费方开着系统通知（反馈回复提醒）。
  /// 那时即便更新提醒的总开关关着也要初始化——点击回调只有这一个，不挂上，点反馈
  /// 通知冷启动的那次点击就丢了。
  Future<void> warmUpNotifier({bool otherConsumers = false}) async {
    if (!systemNotificationsEnabled && !otherConsumers) return;
    _notifierReady ??= await _notifier.ensureReady();
    if (_notifierReady != true) return;
    // 冷启动点击只在这里回放：别的 ensureReady 入口（发通知、打开开关）都可能
    // 晚上几小时，那时回放旧点击是莫名其妙的跳转。
    await _notifier.replayLaunchResponse();
    _permissionGranted = await _notifier.hasPermission();
  }

  /// 投递一批事件。**同一域**的一批合成**一条**汇总通知。
  ///
  /// 为什么必须是批量入口：一轮订阅检查落 12 集是常态，逐条发通知等于把通知栏
  /// 刷屏。做成 List 入参后「一条」只是「一批里有一条」的特例，不需要额外分支。
  ///
  /// 关掉的域在这里就被整批丢弃——不投递、不出红点、不通知。「投递了但不提醒」
  /// 会让更新页里堆满用户明确说过不关心的东西。
  ///
  /// 在配对设备上已经看过的按已读落库、不提醒；已经清掉的（不分在哪台设备上清的）不再
  /// 投递（反馈 Zb7o3jYFLb）——同一条通知处理过一次就够了。
  @override
  Future<UpdateFeedPublishResult> publishBatch(
    UpdateFeedKind kind,
    List<UpdateFeedDraft> drafts,
  ) async {
    // 域开关直接按类型化键读（[updateFeedEnabledPref]，默认全开——用户装了订阅
    // 功能就是想被告知）；读写入口只有这把键，service 不另包一层方法。
    if (drafts.isEmpty || !_prefs.get(updateFeedEnabledPref(kind))) {
      return const UpdateFeedPublishResult(
        newEntries: <UpdateFeedDraft>[],
        notificationSent: false,
      );
    }
    for (final UpdateFeedDraft draft in drafts) {
      if (draft.kind != kind) {
        throw ContractError.value(
          draft.kind,
          'drafts',
          'publishBatch 的 drafts 必须与 kind 同域（通知按域合并，混域会把两个域的'
              '更新算进同一条通知）',
        );
      }
    }
    final List<UpdateFeedDraft> fresh = await _insert(kind, drafts);
    if (fresh.isEmpty) {
      return const UpdateFeedPublishResult(
        newEntries: <UpdateFeedDraft>[],
        notificationSent: false,
      );
    }
    // 按通知组拆：同组一条汇总（番剧域 = 一部作品一条），无组的整域一条。
    // 组在 [drafts] 里首次出现的顺序即通知顺序，稳定可断言。
    final Map<String?, List<UpdateFeedDraft>> byGroup =
        <String?, List<UpdateFeedDraft>>{};
    for (final UpdateFeedDraft draft in fresh) {
      byGroup
          .putIfAbsent(draft.notificationGroup, () => <UpdateFeedDraft>[])
          .add(draft);
    }
    bool sent = false;
    for (final MapEntry<String?, List<UpdateFeedDraft>> group
        in byGroup.entries) {
      sent = await _sendNotification(kind, group.key, group.value) || sent;
    }
    return UpdateFeedPublishResult(newEntries: fresh, notificationSent: sent);
  }

  /// 落库，返回要当成「新出现、未读」的那些。读账本与插入在同一个事务里：对端状态的落地
  /// 不会夹在中间，漏掉刚插进去的这几条。
  Future<List<UpdateFeedDraft>> _insert(
    UpdateFeedKind kind,
    List<UpdateFeedDraft> drafts,
  ) => _db.transaction(() async {
    final int discoveredAt = _now().millisecondsSinceEpoch;
    final NoticeStateLedger ledger = await NoticeStateLedger.load(
      _db,
      nowMs: discoveredAt,
    );
    final List<UpdateFeedDraft> fresh = <UpdateFeedDraft>[];
    for (final UpdateFeedDraft draft in drafts) {
      final NoticeVerdict verdict = ledger.verdictFor(
        kind: kind,
        targetKey: draft.targetKey,
        detailJson: draft.detailJson,
      );
      if (verdict is NoticeCleared) {
        await ledger.keepCleared(
          kind: kind,
          targetKey: draft.targetKey,
          detailJson: draft.detailJson,
        );
        continue;
      }
      final bool inserted = await _db.insertUpdateFeedEntry(
        UpdateFeedEntriesCompanion.insert(
          entryId: draft.entryId,
          kind: kind.dbValue,
          targetKey: draft.targetKey,
          title: draft.title,
          subtitle: Value<String?>(draft.subtitle),
          detailJson: Value<String?>(draft.detailJson),
          discoveredAt: discoveredAt,
          seenAt: Value<int?>(switch (verdict) {
            NoticeSeenElsewhere(:final int seenAt) => seenAt,
            _ => null,
          }),
        ),
      );
      if (inserted && verdict is NoticeFresh) fresh.add(draft);
    }
    return fresh;
  });

  /// 单条投递的糖（[publishBatch] 的一元特例）。
  Future<UpdateFeedPublishResult> publish(UpdateFeedDraft draft) =>
      publishBatch(draft.kind, <UpdateFeedDraft>[draft]);

  Future<bool> _sendNotification(
    UpdateFeedKind kind,
    String? group,
    List<UpdateFeedDraft> fresh,
  ) async {
    if (!systemNotificationsEnabled) return false;
    _notifierReady ??= await _notifier.ensureReady();
    if (_notifierReady != true) return false;
    // 每次发前问一次系统（用户可能在系统设置里改过），顺手刷新缓存。
    final bool granted = await _notifier.hasPermission();
    _permissionGranted = granted;
    if (!granted) return false;
    final UpdateNotificationText text = _notificationText(kind, fresh);
    final UpdateFeedDraft first = fresh.first;
    final int id = updateNotificationId(kind, group);
    _shown[id] = (
      kind: kind,
      entryIds: <String>{for (final UpdateFeedDraft d in fresh) d.entryId},
    );
    final int? publishedAt = first.publishedAt;
    await _notifier.notify(
      UpdateNotification(
        id: id,
        title: text.title,
        body: text.body,
        // 载荷指向组内第一条：点通知就落到它（番剧 = 播这一集）。
        payload: UpdateNotificationPayload(
          kind: kind,
          entryId: first.entryId,
        ).encode(),
        imagePath: first.imagePath,
        timestamp: publishedAt == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(publishedAt),
        actions: <UpdateNotificationAction>[
          if (text.openLabel case final String label)
            UpdateNotificationAction(
              id: kUpdateNotificationActionOpen,
              label: label,
            ),
          if (text.viewAllLabel case final String label)
            UpdateNotificationAction(
              id: kUpdateNotificationActionViewAll,
              label: label,
            ),
        ],
      ),
    );
    return true;
  }

  /// 未读计数，按域。域无未读时**键不出现**。
  Future<Map<UpdateFeedKind, int>> unseenCounts() async {
    final Map<String, int> raw = await _db.unseenUpdateFeedCountsByKind();
    return <UpdateFeedKind, int>{
      for (final MapEntry<String, int> e in raw.entries)
        if (UpdateFeedKind.fromDbValue(e.key) case final UpdateFeedKind kind)
          kind: e.value,
    };
  }

  /// 未读总数（侧栏红点）。
  Future<int> unseenTotal() async {
    final Map<UpdateFeedKind, int> counts = await unseenCounts();
    return counts.values.fold<int>(0, (int a, int b) => a + b);
  }

  Future<List<UpdateFeedEntryRow>> entries({
    Set<UpdateFeedKind> kinds = const <UpdateFeedKind>{},
    bool unseenOnly = false,
    int limit = 200,
  }) => _db.updateFeedEntriesPage(
    kinds: <String>{for (final UpdateFeedKind k in kinds) k.dbValue},
    unseenOnly: unseenOnly,
    limit: limit,
  );

  /// 按主键取一条（不存在 = null）。
  Future<UpdateFeedEntryRow?> entry(String entryId) =>
      _db.getUpdateFeedEntry(entryId);

  /// 用户看过了 [entryIds]：标已读并记账，配对设备上的同一条也会变成已读。
  Future<void> markSeen(Iterable<String> entryIds) =>
      _markSeen(entryIds: entryIds);

  /// [entryIds] 被本机上的另一条结果取代（后台自动更新装上了那个新版）：只在本机标已读。
  /// 不是用户看过，别的设备上那件事还等着处理，不记账。
  Future<void> markSuperseded(Iterable<String> entryIds) =>
      _db.markUpdateFeedEntriesSeen(
        entryIds,
        seenAt: _now().millisecondsSinceEpoch,
      );

  Future<void> _markSeen({Iterable<String>? entryIds, UpdateFeedKind? kind}) =>
      _db.transaction(() async {
        final int now = _now().millisecondsSinceEpoch;
        final List<UpdateFeedEntryRow> rows = await _db.updateFeedEntriesWhere(
          entryIds: entryIds,
          kind: kind?.dbValue,
          unseenOnly: true,
        );
        if (rows.isEmpty) return;
        await _db.markUpdateFeedEntriesSeen(<String>[
          for (final UpdateFeedEntryRow row in rows) row.entryId,
        ], seenAt: now);
        await (await NoticeStateLedger.load(
          _db,
          nowMs: now,
        )).recordSeenHere(rows);
      });

  /// 全部标已读；[kind] 非空时只标该域，并撤掉该域挂着的系统通知（用户已经在
  /// 应用内看过了，通知栏还挂着就是重复打扰）。
  Future<void> markAllSeen({UpdateFeedKind? kind}) async {
    await _markSeen(kind: kind);
    await _cancelNotifications(kind);
  }

  /// 清空更新记录（含未读）；[kind] 非空时只清该域，并撤掉该域挂着的系统通知
  /// ——条目都没了，通知栏那条点进去也落不到任何东西。
  ///
  /// 清掉的同一条不再投递，哪怕那件事仍然成立（例如还没装的那个 app 版本）；出了更新的
  /// 版本、新的一集是另一条，照常提醒。配对设备上的同一条也一起清掉，规则相同
  /// （[NoticeStateLedger.verdictFor]）。返回删除条数。
  Future<int> clear({UpdateFeedKind? kind}) async {
    final int removed = await _db.transaction(() async {
      final List<UpdateFeedEntryRow> rows = await _db.updateFeedEntriesWhere(
        kind: kind?.dbValue,
      );
      if (rows.isEmpty) return 0;
      await (await NoticeStateLedger.load(
        _db,
        nowMs: _now().millisecondsSinceEpoch,
      )).recordClearedHere(rows);
      return _db.deleteUpdateFeedEntries(<String>[
        for (final UpdateFeedEntryRow row in rows) row.entryId,
      ]);
    });
    await _cancelNotifications(kind);
    return removed;
  }

  /// 撤系统通知；[kind] 为 null = 全部域。
  Future<void> _cancelNotifications(UpdateFeedKind? kind) async {
    final List<UpdateFeedKind> kinds = kind == null
        ? UpdateFeedKind.values
        : <UpdateFeedKind>[kind];
    for (final UpdateFeedKind k in kinds) {
      // 域级固定 id 总撤（上个进程留下的那条不在 [_shown] 里）；分组 id 撤本
      // 进程发过的。
      final int baseId = updateNotificationId(k, null);
      final List<int> shown = <int>[
        for (final MapEntry<int, ({UpdateFeedKind kind, Set<String> entryIds})>
            e
            in _shown.entries)
          if (e.value.kind == k) e.key,
      ];
      shown.forEach(_shown.remove);
      await _notifier.cancel(baseId);
      for (final int id in shown) {
        if (id != baseId) await _notifier.cancel(id);
      }
    }
  }

  /// 清掉过老的**已读**条目（未读的一条不动，见 DAO 注释）。启动时跑一次即可。
  Future<int> pruneSeen({Duration retention = kUpdateFeedSeenRetention}) =>
      _db.pruneSeenUpdateFeedEntries(
        seenBefore: _now().subtract(retention).millisecondsSinceEpoch,
      );

  Stream<void> watchChanged() => _db.watchUpdateFeedChanged();
}

/// 域 → 系统通知的固定 id（v101 起就是这四个值，跨版本稳定：撤销要按同一个
/// id 找到上个进程发出的那条）。
const Map<UpdateFeedKind, int> kUpdateNotificationBaseIds =
    <UpdateFeedKind, int>{
      UpdateFeedKind.videoEpisode: 9101,
      UpdateFeedKind.mangaChapter: 9102,
      UpdateFeedKind.mangaExtension: 9103,
      UpdateFeedKind.appRelease: 9104,
      UpdateFeedKind.animeExtension: 9105,
      // 追加：不动既有值（M1 小说插件更新提醒）。
      UpdateFeedKind.novelExtension: 9106,
    };

/// 通知 id：无组 = 域固定 id；有组 = 域序号占高 4 位 + 组名 FNV-1a 哈希占低
/// 28 位（Android 通知 id 是 32 位有符号 int，取正数范围）。同域同组恒同 id，
/// 所以「A 又更新了」替换而不是叠加；不用 `String.hashCode`——它不保证跨进程
/// 稳定，撤不到上个进程发的那条。
int updateNotificationId(UpdateFeedKind kind, String? group) {
  if (group == null) return kUpdateNotificationBaseIds[kind]!;
  int hash = 0x811C9DC5;
  for (final int unit in group.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xFFFFFFFF;
  }
  return ((kind.index + 1) << 28) | (hash & 0x0FFFFFFF);
}

/// 通知按钮 id：打开那条更新的落点（视频 = 播放该集，漫画 = 作品页，扩展 =
/// 扩展页，app = 发布页）。点通知本体与它同义。
const String kUpdateNotificationActionOpen = 'open';

/// 通知按钮 id：进更新中心。
const String kUpdateNotificationActionViewAll = 'view_all';

/// 通知点击载荷：只带身份，落点从数据库还原（`getUpdateFeedEntry`），通知里不
/// 复制一份 detailJson——那份可能在发出后被域侧更新。
class UpdateNotificationPayload {
  const UpdateNotificationPayload({required this.kind, required this.entryId});

  final UpdateFeedKind kind;
  final String entryId;

  String encode() =>
      jsonEncode(<String, String>{'kind': kind.dbValue, 'entryId': entryId});

  /// 解不出（旧版本发的裸 `kind.dbValue`、损坏）返回 null，调用方退到更新中心。
  static UpdateNotificationPayload? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return null;
      final UpdateFeedKind? kind = UpdateFeedKind.fromDbValue(
        decoded['kind'] as String? ?? '',
      );
      final String? entryId = decoded['entryId'] as String?;
      if (kind == null || entryId == null) return null;
      return UpdateNotificationPayload(kind: kind, entryId: entryId);
    } on FormatException {
      return null;
    }
  }
}

/// 解一条更新的 `detailJson`（本机自己写的）。坏掉只可能是版本间格式漂移——
/// 那时「打不开 / 不显示」比崩掉好，返回空表。
Map<String, Object?> decodeUpdateFeedDetail(String? json) {
  if (json == null || json.isEmpty) return const <String, Object?>{};
  try {
    final Object? decoded = jsonDecode(json);
    return decoded is Map<String, Object?>
        ? decoded
        : const <String, Object?>{};
  } on FormatException {
    return const <String, Object?>{};
  }
}

/// 通知的标题与正文。纯数据，便于单测直接断言文案组装规则。
class UpdateNotificationText {
  const UpdateNotificationText({
    required this.title,
    required this.body,
    this.openLabel,
    this.viewAllLabel,
  });

  final String title;
  final String body;

  /// 「打开落点」按钮文案；null = 不放按钮（默认纯结构实现没有 i18n，给 null）。
  final String? openLabel;

  /// 「查看更新」按钮文案；null 同上。
  final String? viewAllLabel;
}

/// 通知文案的组装规则（纯函数）。
///
/// 一条时给具体作品名 + 副标题；多条时给「第一部 等 N 项」——把每一项都拼进正文
/// 在 12 集的常态下会被系统截断成一堆省略号，还不如只说清「有几项、从哪开始」。
///
/// **刻意不在这里查 i18n**：这一层要能在纯 Dart 单测里跑，而 slang 的 `t` 需要
/// Flutter binding。调用方（`UpdateFeedService` 的使用者）负责本地化外壳，这里
/// 只组装结构——当前实现取 draft 自带的、已本地化好的 title/subtitle。
UpdateNotificationText updateNotificationText(
  UpdateFeedKind kind,
  List<UpdateFeedDraft> fresh,
) {
  final UpdateFeedDraft first = fresh.first;
  if (fresh.length == 1) {
    return UpdateNotificationText(
      title: first.title,
      body: first.subtitle ?? '',
    );
  }
  final String firstLine = first.subtitle == null
      ? first.title
      : '${first.title} · ${first.subtitle}';
  return UpdateNotificationText(
    title: first.title,
    body: '$firstLine +${fresh.length - 1}',
  );
}

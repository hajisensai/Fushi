/// 远程复习库（docs/specs/2026-11-01-srs-remote-review-design.md）：已配对设备不下载卡组，直接在互联主机的
/// 复习库上复习。客户端的 [SrsDbStore] 换成一个把每次调用转发到主机的实现，复习页 / 笔记编辑 / 牌组设置 /
/// 浏览等页面原样运行，功能与在本机复习一致；排队、排程（含 RWKV）、模板渲染、写入都在主机的 [SrsDbStore] 上做。
///
/// 这里是两端共用的部分（线格式 V2 第 5 代，复习库协议 4；协商见 srs_remote_generation.dart）：
/// - 线格式（[SrsRemoteWire]）：实体（笔记 / 笔记类型 / 牌组）搬主机内核读命令算好的视图 `{id, e, v, f?}`
///   （[SrsKernelView]：修改记录、寄存器 + 视图、笔记的字段正文），就是本机库自己读出来的那一份；客户端经与本机
///   同一份解码得到视图，不物化、不重算（D31）。版本标签另走：笔记类型引用 `{id, tag}`、信封里的牌组树标签 `tt`
///   （都取内核 `entity_views` 的 `tag`，视图一变必变），客户端据此判断缓存的视图还新不新。
/// - ID 一律是主机集合里的规范 ID：主机内核对请求里的 ID 先归一；客户端的内置实体 ID（默认牌组、两个内置笔记类型）
///   不自己派生，取回包信封里主机给的那一份（`ids`），归一经主机的 `canonical_ids`（[SrsRemoteStoreService] 的
///   `canonicalIds`）。
/// - 主机侧服务（[SrsRemoteStoreService]）：按操作名分派到当前 profile 的 [SrsDbStore]，写操作按客户端请求 id 幂等。
///   远程对端是不可信输入：操作表就是白名单（只开远程复习页面用到的读与复习写），主机替客户端发出的内核命令只限
///   策略里标了 `remote` 的那几条（`srs_kernel_op_policy.dart`）；身份 / 绑定 / 导入导出 / 清除 / 同步 / 加解密类命令没有任何入口。
///   唯一例外是永久删除「已删除的笔记」：另一条端点、逐台授权（[SrsRemoteStoreService.purge]）。
///
/// 路由在 `FushiSyncServer`（srs_remote_store_routes.dart），鉴权由它的 middleware 统一做。
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart'
    show FushiCardItem, kFushiCardDefaultBackItems, kFushiCardDefaultFrontItems;
import 'package:fushi_core/fushi_core.dart'
    show InvariantError, SrsCardCacheRow;
import 'package:fushi_engine/srs/srs_canonical_ids.dart'
    show srsCanonicalIdIn, srsCanonicalIdMap;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_edit_history.dart';
import 'package:fushi_engine/srs/srs_entity_views.dart';
import 'package:fushi_engine/srs/srs_kernel_op_policy.dart';
import 'package:fushi_engine/srs/srs_fushi_card_native_media.dart'
    show SrsCardNativeFallback, SrsCardNativeFallbackCode;
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_purge.dart' show kSrsPurgeChunk;
import 'package:fushi_engine/srs/srs_rwkv_scheduling.dart';
import 'package:fushi_engine/srs/srs_trash.dart'
    show SrsTrashPurge, srsPurgeTrash;
import 'package:fushi_srs/fushi_srs.dart';
import 'package:meta/meta.dart' show visibleForTesting;

part 'srs_collection_ops.dart';

/// host 在 `GET /api/capabilities` 声明的能力位。
const String kSrsRemoteStoreCapability = 'srsRemoteStoreV1';

/// 端点前缀（`POST <前缀>call`、`GET <前缀>media/<名字>`）。
const String kSrsRemoteStorePathPrefix = '/api/srs/remote/';

/// 请求体里客户端设备此刻的 UTC 偏移（分钟）的键：主机按它算这次调用的「今天」（[SrsDbStore.withDeviceOffset]）。
///
/// 向后兼容（不改能力位）：旧客户端不带 → 主机照旧用自己的偏移；旧主机不认这个键 → 忽略（路由只读已知键），
/// 同样按主机的偏移算。
const String kSrsRemoteDeviceOffsetKey = 'tz';

/// 主机接受的设备偏移范围（分钟，含两端）：现实时区 UTC−12:00 … UTC+14:00。
const int kSrsRemoteDeviceOffsetMinMin = -12 * 60;
const int kSrsRemoteDeviceOffsetMinMax = 14 * 60;

/// [offsetMin] 在现实时区范围内时原样返回，否则 null（越界不当成任何时区：调用方回落到主机自己的偏移）。
int? srsRemoteDeviceOffset(int? offsetMin) =>
    offsetMin != null &&
        offsetMin >= kSrsRemoteDeviceOffsetMinMin &&
        offsetMin <= kSrsRemoteDeviceOffsetMinMax
    ? offsetMin
    : null;

/// 远程复习库的失败：[code] 是给客户端的机读码，[status] 是 HTTP 状态。
class SrsRemoteStoreError implements Exception {
  const SrsRemoteStoreError(this.status, this.code, [this.detail]);

  final int status;
  final String code;

  /// 主机上的原始异常文字（只用于日志，界面按 [code] 出文案）。
  final String? detail;

  /// 作答时这张卡在主机上已经变了（别的设备 / 主机自己复习过、被删、被挂起）。
  static const String stale = 'stale';

  /// 主机期间切换了配置：写入不能落进另一份配置。
  static const String profileChanged = 'profile_changed';

  /// 复习模块没开。
  static const String unavailable = 'unavailable';

  /// 请求体不合契约。
  static const String badRequest = 'bad_request';

  /// 主机主人没有允许这台设备远程永久删除（HTTP 403）。
  static const String purgeNotGranted = 'purge_not_granted';

  /// 不认识的操作名。
  static const String unknownOp = 'unknown_op';

  /// 主机上执行时抛了异常（参数在主机上不成立，如卡已不存在）。
  static const String failed = 'failed';

  /// 主机的回包不合契约（客户端判定，主机不发这个码）：多半是两端版本不一致。见 [SrsRemoteWireError]。
  static const String badResponse = 'bad_response';

  /// 两端的远程复习线格式不是同一代（HTTP 426，srs_remote_generation.dart）：新代主机收到 V1 请求、或 V2 请求
  /// 带的代号不对。
  static const String upgradeRequired = 'upgrade_required';

  /// 主机正在把复习库迁移到新代（HTTP 503）：迁移完成前不提供复习。
  static const String migrating = 'migrating';

  /// 主机迁移复习库失败（HTTP 503）：要在主机上处理，客户端重试没有用。
  static const String migrationFailed = 'migration_failed';

  @override
  String toString() =>
      'SrsRemoteStoreError($status, $code${detail == null ? '' : ', $detail'})';
}

/// 线格式解码失败：对端发来的 JSON 不合契约（缺字段、类型不对、认不得的枚举值）。[path] 指出是哪一处
/// （如 `deckSummaries[3].b.limit`），[cause] 是下游解析器抛的原始异常（有的话）。
///
/// 两端共用同一批解码器：主机解请求体时它落成 400 [SrsRemoteStoreError.badRequest]
/// （[SrsRemoteStoreService.call]），客户端解回包时落成 [SrsRemoteStoreError.badResponse]
/// （`SrsRemoteStore`）。解码器里不留未校验的 `as`：不合契约一律走到这里，不漏成 `TypeError`。
class SrsRemoteWireError implements Exception {
  const SrsRemoteWireError(this.path, [this.cause]);

  final String path;
  final Object? cause;

  @override
  String toString() =>
      'SrsRemoteWireError($path${cause == null ? '' : ': $cause'})';
}

/// 线格式的取值校验：类型不对一律抛 [SrsRemoteWireError]（带路径）。路径只在出错时拼。
abstract final class _J {
  static Never bad(String at, [Object? cause]) =>
      throw SrsRemoteWireError(at, cause);

  static Map<String, Object?> map(Object? v, String at) {
    if (v is Map<String, Object?>) return v;
    if (v is! Map) bad(at);
    final Map<String, Object?> out = <String, Object?>{};
    for (final MapEntry<Object?, Object?> e in v.entries) {
      final Object? k = e.key;
      if (k is! String) bad(at);
      out[k] = e.value;
    }
    return out;
  }

  static List<Object?> list(Object? v, String at) =>
      v is List<Object?> ? v : bad(at);

  static String str(Object? v, String at) => v is String ? v : bad(at);

  static String? optStr(Object? v, String at) => v == null ? null : str(v, at);

  static int integer(Object? v, String at) => v is int ? v : bad(at);

  static int? optInt(Object? v, String at) => v == null ? null : integer(v, at);

  static List<String> strings(Object? v, String at) {
    final List<Object?> l = list(v, at);
    return <String>[for (int i = 0; i < l.length; i++) str(l[i], '$at[$i]')];
  }

  static Map<String, String> strMap(Object? v, String at) => <String, String>{
    for (final MapEntry<String, Object?> e in map(v, at).entries)
      e.key: str(e.value, '$at.${e.key}'),
  };

  /// 交给别处的解析器（`fromJson` / 物化内核）：它们按自己的契约读，读不了抛的类型 / 格式错误在这里
  /// 归成 [SrsRemoteWireError]，带上路径与原始异常。只转换，不吞：调用方照常收到异常。
  static T guard<T>(String at, T Function() parse) {
    try {
      return parse();
    } on TypeError catch (e) {
      bad(at, e);
    } on FormatException catch (e) {
      bad(at, e);
    } on ArgumentError catch (e) {
      bad(at, e);
    } on StateError catch (e) {
      bad(at, e);
    }
  }
}

/// 主机集合里根上内置实体的规范 ID（信封的 `ids`：`{deck, lapis, fushi}`）。客户端不按 uid 派生，用这一份。
typedef SrsRemoteRootIds = ({
  String defaultDeck,
  String lapis,
  String fushiCard,
});

/// 一次回包的信封（[SrsRemoteStoreService.call] 的回包里 `result` 之外的部分）。缺的字段为 null，
/// 客户端沿用上次的值。[collection] 是主机这份 profile 绑定的集合（`col`），[roots] 是根上内置实体的规范 ID（`ids`）。
typedef SrsRemoteEnvelope = ({
  String? profile,
  String? collection,
  SrsRemoteRootIds? roots,
  int? revision,
  String? fingerprint,
  String? treeTag,
  bool rwkvReady,
  SrsRwkvStatus? rwkvStatus,
  String? device,
  int? nowMs,
  String? timeSource,
});

/// 笔记类型引用 `{id, tag}`（客户端按 tag 判断缓存的视图还新不新）。
typedef SrsRemoteTypeRef = ({String id, String tag});

/// `cardDetail` 的回包（笔记按内核视图、笔记类型按引用搬）。
typedef SrsRemoteCardDetail = ({
  SrsCardCacheRow card,
  SrsKernelView note,
  SrsRemoteTypeRef type,
  String? templateId,
  String deckName,
});

/// `sourceTypeOf` 的回包：[type] 与另两项互斥。[mixed] = 笔记不是同一个类型；[missing] = 不存在的笔记 ID。
typedef SrsRemoteSourceType = ({
  SrsRemoteTypeRef? type,
  bool mixed,
  String? missing,
});

/// `previewNoteTypeChange` 的回包：只有卡片计数（BUG-5940：以前逐条笔记带着全部新字段值过线）。
typedef SrsRemoteNoteTypeChange = ({
  SrsRemoteTypeRef from,
  SrsRemoteTypeRef to,
  int linkedCards,
  int droppedCards,
});

/// 线格式（两端共用；编码在主机，解码在客户端，请求体的几个结构反过来）。解码器只用 [_J] 取值：
/// 不合契约抛 [SrsRemoteWireError]，参数 `at` 是出错时报告的路径前缀。
abstract final class SrsRemoteWire {
  // ---------------------------------------------------------------- 信封

  static SrsRemoteEnvelope envelopeFrom(Map<String, Object?> m) => (
    profile: _J.optStr(m['profile'], 'profile'),
    collection: _J.optStr(m['col'], 'col'),
    roots: rootIdsFrom(m['ids']),
    revision: _J.optInt(m['rev'], 'rev'),
    fingerprint: _J.optStr(m['fp'], 'fp'),
    treeTag: _J.optStr(m['tt'], 'tt'),
    rwkvReady: m['rwkv'] == true,
    rwkvStatus: rwkvStatusFrom(m['rk']),
    device: _J.optStr(m['dev'], 'dev'),
    nowMs: _J.optInt(m['now'], 'now'),
    timeSource: _J.optStr(m['ts'], 'ts'),
  );

  /// 信封的 `ids`：`{deck, lapis, fushi}`；缺 = null（沿用上次）。
  static Map<String, Object?> rootIds(SrsRemoteRootIds r) => <String, Object?>{
    'deck': r.defaultDeck,
    'lapis': r.lapis,
    'fushi': r.fushiCard,
  };

  static SrsRemoteRootIds? rootIdsFrom(Object? v) {
    if (v == null) return null;
    final Map<String, Object?> m = _J.map(v, 'ids');
    return (
      defaultDeck: _J.str(m['deck'], 'ids.deck'),
      lapis: _J.str(m['lapis'], 'ids.lapis'),
      fushiCard: _J.str(m['fushi'], 'ids.fushi'),
    );
  }

  /// 主机 RWKV 的准备状态 `{p: 阶段名, d, t, e?}`（信封的 `rk`）：远程复习页「等 RWKV」时显示进度 / 错误用。
  /// 错误只搬文本。
  static Map<String, Object?> rwkvStatus(SrsRwkvStatus s) => <String, Object?>{
    'p': s.phase.name,
    'd': s.done,
    't': s.total,
    if (s.error != null) 'e': '${s.error}',
  };

  /// [rwkvStatus] 的逆。缺（老主机 / 主机没有 RWKV 运行时）→ null；阶段名不认识（更新的主机）→ 也当没有，
  /// 客户端退回只看 `rwkv` 布尔。
  static SrsRwkvStatus? rwkvStatusFrom(Object? v) {
    if (v == null) return null;
    final Map<String, Object?> m = _J.map(v, 'rk');
    final String name = _J.str(m['p'], 'rk.p');
    for (final SrsRwkvPhase phase in SrsRwkvPhase.values) {
      if (phase.name != name) continue;
      return SrsRwkvStatus(
        phase,
        done: _J.optInt(m['d'], 'rk.d') ?? 0,
        total: _J.optInt(m['t'], 'rk.t') ?? 0,
        error: _J.optStr(m['e'], 'rk.e'),
      );
    }
    return null;
  }

  // ---------------------------------------------------------------- 标量

  static String stringFrom(Object? json, [String at = 'result']) =>
      _J.str(json, at);

  static int intFrom(Object? json, [String at = 'result']) =>
      _J.integer(json, at);

  static List<String> stringsFrom(Object? json, [String at = 'result']) =>
      _J.strings(json, at);

  static Map<String, String> stringMapFrom(
    Object? json, [
    String at = 'result',
  ]) => _J.strMap(json, at);

  // ---------------------------------------------------------------- 实体

  static List<Object?> editItems(List<SrsEditItem> items) => <Object?>[
    for (final SrsEditItem e in items)
      <Object?>[utf8.decode(e.json), e.serverTime],
  ];

  static List<SrsEditItem> editItemsFrom(Object? json, [String at = 'edits']) {
    if (json == null) return const <SrsEditItem>[];
    final List<Object?> l = _J.list(json, at);
    return <SrsEditItem>[
      for (int i = 0; i < l.length; i++)
        if (l[i] case [final String item, final int? serverTime])
          SrsEditItem.stored(Uint8List.fromList(utf8.encode(item)), serverTime)
        else
          _J.bad('$at[$i]'),
    ];
  }

  /// 一个内核视图 `{id, e, v, f?}`：`e` 是修改记录（[editItems]），`v` 是内核算好的那一项（寄存器 + 视图）原样，
  /// `f` 是笔记的字段正文（别的类不带）。
  static Map<String, Object?> kernelView(SrsKernelView v) => <String, Object?>{
    'id': v.id,
    'e': editItems(v.edits),
    'v': v.view,
    'f': ?v.fields,
  };

  static SrsKernelView kernelViewFrom(Object? json, [String at = 'view']) {
    final Map<String, Object?> m = _J.map(json, at);
    return SrsKernelView(
      id: _J.str(m['id'], '$at.id'),
      edits: editItemsFrom(m['e'], '$at.e'),
      view: _J.map(m['v'], '$at.v'),
      fields: m['f'] == null ? null : _J.strMap(m['f'], '$at.f'),
    );
  }

  static List<SrsKernelView> kernelViewsFrom(
    Object? json, [
    String at = 'result',
  ]) {
    final List<Object?> l = _J.list(json, at);
    return <SrsKernelView>[
      for (int i = 0; i < l.length; i++) kernelViewFrom(l[i], '$at[$i]'),
    ];
  }

  static Map<String, Object?> typeRef(SrsRemoteTypeRef r) => <String, Object?>{
    'id': r.id,
    'tag': r.tag,
  };

  static SrsRemoteTypeRef typeRefFrom(Object? json, [String at = 'type']) {
    final Map<String, Object?> m = _J.map(json, at);
    return (id: _J.str(m['id'], '$at.id'), tag: _J.str(m['tag'], '$at.tag'));
  }

  /// 笔记类型引用列表；null = 空。
  static List<SrsRemoteTypeRef> typeRefsFrom(
    Object? json, [
    String at = 'result',
  ]) {
    if (json == null) return const <SrsRemoteTypeRef>[];
    final List<Object?> l = _J.list(json, at);
    return <SrsRemoteTypeRef>[
      for (int i = 0; i < l.length; i++) typeRefFrom(l[i], '$at[$i]'),
    ];
  }

  // 内核视图 → 视图：与本机库同一份解码（[SrsKernelView.deck] / `noteType` / `note`）。视图不合形（主机回了
  // 本构建解不了的东西）归成 [SrsRemoteWireError]。

  static List<SrsNoteView> notesFrom(List<SrsKernelView> views) => _J.guard(
    'notes',
    () => <SrsNoteView>[for (final SrsKernelView v in views) v.note()],
  );

  static List<SrsNoteTypeView> noteTypesFrom(List<SrsKernelView> views) =>
      _J.guard(
        'noteTypes',
        () => <SrsNoteTypeView>[
          for (final SrsKernelView v in views) v.noteType,
        ],
      );

  static SrsDeckTree deckTreeFrom(List<SrsKernelView> views) => _J.guard(
    'deckTree',
    () =>
        SrsDeckTree(<SrsDeckView>[for (final SrsKernelView v in views) v.deck]),
  );

  /// 一个实体的修改记录 → 寄存器（与本机读 `edits` 同一个内核）。
  static SrsEntityEdits entityEditsOf(
    List<SrsEditItem> items, [
    String at = 'edits',
  ]) => _J.guard(at, () => srsEntityEditsOf(<List<SrsEditItem>>[items])).single;

  static SrsEntityRecord entityRecordFrom(Object? json, String at) {
    final Map<String, Object?> m = _J.map(json, at);
    return _J.guard(at, () => SrsEntityRecord.fromJson(m));
  }

  static List<SrsEntityRecord> entityRecordsFrom(Object? json, String at) {
    if (json == null) return const <SrsEntityRecord>[];
    final List<Object?> l = _J.list(json, at);
    return <SrsEntityRecord>[
      for (int i = 0; i < l.length; i++) entityRecordFrom(l[i], '$at[$i]'),
    ];
  }

  // ---------------------------------------------------------------- 复习

  static Map<String, Object?> dayContext(SrsDayContext d) => <String, Object?>{
    'off': d.utcOffsetMin,
    'roll': d.rolloverHour,
  };

  static SrsDayContext dayContextFrom(Object? json, [String at = 'result']) {
    final Map<String, Object?> m = _J.map(json, at);
    return SrsDayContext(
      utcOffsetMin: _J.integer(m['off'], '$at.off'),
      rolloverHour: _J.integer(m['roll'], '$at.roll'),
    );
  }

  static Map<String, Object?> todayReviews(SrsTodayReviewSummary s) =>
      <String, Object?>{'n': s.count, 'ms': s.durationMs, 'again': s.again};

  static SrsTodayReviewSummary todayReviewsFrom(
    Object? json, [
    String at = 'result',
  ]) {
    final Map<String, Object?> m = _J.map(json, at);
    return SrsTodayReviewSummary(
      count: _J.integer(m['n'], '$at.n'),
      durationMs: _J.integer(m['ms'], '$at.ms'),
      again: _J.integer(m['again'], '$at.again'),
    );
  }

  static Map<String, Object?> dueCost(SrsDueCosts c) => c.toJson();

  static SrsDueCosts dueCostFrom(Object? json, [String at = 'result']) {
    final Map<String, Object?> m = _J.map(json, at);
    return SrsDueCosts(
      all: _dueCostOf(m['all'], '$at.all'),
      roots: <String, SrsDueCost>{
        for (final MapEntry<String, Object?> e
            in _J.map(m['roots'], '$at.roots').entries)
          e.key: _dueCostOf(e.value, '$at.roots.${e.key}'),
      },
    );
  }

  static SrsDueCost _dueCostOf(Object? json, String at) {
    final Map<String, Object?> m = _J.map(json, at);
    return SrsDueCost(
      newMs: _J.integer(m['new'], '$at.new'),
      learnMs: _J.integer(m['learn'], '$at.learn'),
      reviewMs: _J.integer(m['review'], '$at.review'),
      samples: _J.integer(m['samples'], '$at.samples'),
    );
  }

  /// 牌组行：牌组视图只带 ID，客户端从它缓存的牌组树里取（[SrsRemoteStoreService] 的回包总带树的标签）。
  static Map<String, Object?> summary(SrsDeckSummary s) => <String, Object?>{
    'deck': s.deck.id,
    'name': s.fullName,
    'depth': s.depth,
    'parent': s.parentId,
    'n': s.newCount,
    'l': s.learnCount,
    'r': s.reviewCount,
    'b': <String, Object?>{
      'limit': s.newBudget.limit,
      'allowed': s.newBudget.allowed,
      'rb': s.newBudget.reviewBudget,
      'why': s.newBudget.reason?.name,
    },
    'total': s.totalCards,
    'rp': s.rwkvPending,
    'rs': s.rwkvScheduled,
    'rm': ?s.reviewMinutesLeft,
    're': ?s.reviewEligible,
  };

  /// 牌组行；null = 没有这个牌组，或它不在 [tree] 里（树与摘要之间主机删了它）。
  static SrsDeckSummary? summaryFrom(
    Object? json,
    SrsDeckTree tree, [
    String at = 'result',
  ]) {
    if (json == null) return null;
    final Map<String, Object?> m = _J.map(json, at);
    final SrsDeckView? deck = tree[_J.str(m['deck'], '$at.deck')];
    if (deck == null) return null;
    final Map<String, Object?> b = _J.map(m['b'], '$at.b');
    return SrsDeckSummary(
      deck: deck,
      fullName: _J.str(m['name'], '$at.name'),
      depth: _J.integer(m['depth'], '$at.depth'),
      parentId: _J.optStr(m['parent'], '$at.parent'),
      newCount: _J.integer(m['n'], '$at.n'),
      learnCount: _J.integer(m['l'], '$at.l'),
      reviewCount: _J.integer(m['r'], '$at.r'),
      newBudget: SrsNewCardBudget(
        limit: _J.integer(b['limit'], '$at.b.limit'),
        allowed: _J.integer(b['allowed'], '$at.b.allowed'),
        reviewBudget: _J.integer(b['rb'], '$at.b.rb'),
        reason: _budgetReason(_J.optStr(b['why'], '$at.b.why'), '$at.b.why'),
      ),
      totalCards: _J.integer(m['total'], '$at.total'),
      rwkvPending: m['rp'] == true,
      rwkvScheduled: m['rs'] == true,
      reviewMinutesLeft: _J.optInt(m['rm'], '$at.rm'),
      reviewEligible: _J.optInt(m['re'], '$at.re'),
    );
  }

  static SrsNewCardBudgetReason? _budgetReason(String? name, String at) {
    if (name == null) return null;
    for (final SrsNewCardBudgetReason r in SrsNewCardBudgetReason.values) {
      if (r.name == name) return r;
    }
    _J.bad(at);
  }

  /// 牌组行列表（先序）。不在 [tree] 里的行跳过（见 [summaryFrom]）。
  static List<SrsDeckSummary> summariesFrom(
    Object? json,
    SrsDeckTree tree, [
    String at = 'result',
  ]) {
    final List<Object?> l = _J.list(json, at);
    return <SrsDeckSummary>[
      for (int i = 0; i < l.length; i++)
        ?summaryFrom(_J.map(l[i], '$at[$i]'), tree, '$at[$i]'),
    ];
  }

  /// 一台主机牌组摘要的本机缓存（复习首页「已配对设备」落盘的格式）：牌组树的视图 + 牌组行，
  /// 与线格式同一套编码，读回时经同一套校验（[deckCacheFrom]）。
  static Map<String, Object?> deckCache(
    List<SrsKernelView> tree,
    List<SrsDeckSummary> decks,
  ) => <String, Object?>{
    'tree': <Object?>[for (final SrsKernelView v in tree) kernelView(v)],
    'decks': <Object?>[for (final SrsDeckSummary d in decks) summary(d)],
  };

  static List<SrsDeckSummary> deckCacheFrom(
    Object? json, [
    String at = 'cache',
  ]) {
    final Map<String, Object?> m = _J.map(json, at);
    final SrsDeckTree tree = deckTreeFrom(
      kernelViewsFrom(m['tree'], '$at.tree'),
    );
    return summariesFrom(m['decks'], tree, '$at.decks');
  }

  static Map<String, Object?> study(SrsStudyState s) => <String, Object?>{
    'sum': summary(s.summary),
    'next': s.next,
    'after': s.after,
    'wake': ?s.wakeIn?.inMilliseconds,
    if (s.custom != null)
      'custom': <String, Object?>{
        'left': s.custom!.left,
        'learn': s.custom!.learn,
      },
  };

  static SrsStudyState? studyFrom(
    Object? json,
    SrsDeckTree tree, [
    String at = 'result',
  ]) {
    if (json == null) return null;
    final Map<String, Object?> m = _J.map(json, at);
    final SrsDeckSummary? sum = summaryFrom(m['sum'], tree, '$at.sum');
    if (sum == null) return null;
    final Object? custom = m['custom'];
    return SrsStudyState(
      summary: sum,
      next: _J.optStr(m['next'], '$at.next'),
      after: _J.optStr(m['after'], '$at.after'),
      wakeIn: switch (_J.optInt(m['wake'], '$at.wake')) {
        final int ms => Duration(milliseconds: ms),
        null => null,
      },
      custom: custom == null
          ? null
          : SrsCustomStudyProgress(
              left: _J.integer(
                _J.map(custom, '$at.custom')['left'],
                '$at.custom.left',
              ),
              learn: _J.integer(
                _J.map(custom, '$at.custom')['learn'],
                '$at.custom.learn',
              ),
            ),
    );
  }

  static Map<String, Object?>? customStudy(SrsCustomStudy? c) => c == null
      ? null
      : <String, Object?>{
          'mode': c.mode.wire,
          'since': c.sinceMs,
          'days': c.days,
          'limit': c.limit,
          'states': <String>[
            for (final SrsCustomStudyState s in c.states) s.wire,
          ],
          'tags': c.tags,
          if (c.source != null) 'source': c.source,
          if (c.notes != null) 'notes': c.notes,
        };

  static SrsCustomStudy? customStudyFrom(Object? json, [String at = 'custom']) {
    if (json == null) return null;
    final Map<String, Object?> m = _J.map(json, at);
    final List<String> states = m['states'] == null
        ? const <String>[]
        : _J.strings(m['states'], '$at.states');
    final String mode = _J.str(m['mode'], '$at.mode');
    return SrsCustomStudy(
      mode:
          <SrsCustomStudyMode?>[
            for (final SrsCustomStudyMode x in SrsCustomStudyMode.values)
              if (x.wire == mode) x,
          ].firstOrNull ??
          _J.bad('$at.mode'),
      sinceMs: _J.integer(m['since'], '$at.since'),
      days: _J.optInt(m['days'], '$at.days') ?? 1,
      limit: _J.optInt(m['limit'], '$at.limit') ?? 100,
      states: <SrsCustomStudyState>{
        for (final SrsCustomStudyState s in SrsCustomStudyState.values)
          if (states.contains(s.wire)) s,
      },
      tags: m['tags'] == null
          ? const <String>[]
          : _J.strings(m['tags'], '$at.tags'),
      source: _J.optStr(m['source'], '$at.source'),
      notes: m['notes'] == null ? null : _J.strings(m['notes'], '$at.notes'),
    );
  }

  static Map<String, Object?> preview(SrsAnswerPreview p) => <String, Object?>{
    'plan': <String, Object?>{
      for (final MapEntry<int, SrsScheduleResult> e in p.plan.byRating.entries)
        '${e.key}': e.value.toJson(),
    },
    'mem': p.memoryBefore?.toJson(),
    'alg': p.algorithm.wire,
    'params': p.params,
    'now': p.nowMs,
    'ts': p.timeSource.wire,
  };

  static SrsAnswerPreview previewFrom(Object? json, [String at = 'result']) {
    final Map<String, Object?> m = _J.map(json, at);
    final List<Object?> params = _J.list(m['params'], '$at.params');
    return SrsAnswerPreview(
      plan: SrsAnswerPlan(<int, SrsScheduleResult>{
        for (final MapEntry<String, Object?> e
            in _J.map(m['plan'], '$at.plan').entries)
          int.tryParse(e.key) ?? _J.bad('$at.plan.${e.key}'): _J.guard(
            '$at.plan.${e.key}',
            () => SrsScheduleResult.fromJson(
              _J.map(e.value, '$at.plan.${e.key}'),
            ),
          ),
      }),
      memoryBefore: _J.guard('$at.mem', () => SrsMemory.fromJson(m['mem'])),
      algorithm:
          SrsAlgorithm.tryParse(_J.optStr(m['alg'], '$at.alg')) ??
          _J.bad('$at.alg'),
      params: <double>[
        for (int i = 0; i < params.length; i++)
          switch (params[i]) {
            final num v => v.toDouble(),
            _ => _J.bad('$at.params[$i]'),
          },
      ],
      nowMs: _J.integer(m['now'], '$at.now'),
      timeSource: SrsTimeSource.parse(_J.optStr(m['ts'], '$at.ts')),
    );
  }

  static Map<String, Object?> rendered(SrsRenderedCard r) => <String, Object?>{
    'q': r.question,
    'a': r.answer,
    'css': r.css,
    'empty': r.isEmpty,
    'fields': r.fields,
    'defs': r.fushiCardDefinitions,
    'front': <Object?>[
      for (final FushiCardItem x in r.fushiCardFront) x.toJson(),
    ],
    'back': <Object?>[
      for (final FushiCardItem x in r.fushiCardBack) x.toJson(),
    ],
    // 整面 WebView 的原因（反馈 O5YDP27Xko）：客户端据此记诊断、外观页显示原因。
    if (r.nativeFallback case final SrsCardNativeFallback f)
      'nfb': <String, Object?>{'code': f.code.name, 'detail': f.detail},
    // 运行时媒体别名（BUG-5950）：只在有时发；客户端在本地把别名换成本机名再按本机名取媒体。
    if (r.mediaAliases.isNotEmpty) 'ma': r.mediaAliases.toWire(),
    if (r.nsfw) 'nsfw': true,
  };

  static SrsRenderedCard? renderedFrom(Object? json, [String at = 'result']) {
    if (json == null) return null;
    final Map<String, Object?> m = _J.map(json, at);
    return SrsRenderedCard(
      question: _J.str(m['q'], '$at.q'),
      answer: _J.str(m['a'], '$at.a'),
      css: _J.str(m['css'], '$at.css'),
      isEmpty: m['empty'] == true,
      fields: _J.strMap(m['fields'], '$at.fields'),
      fushiCardDefinitions: _J.optStr(m['defs'], '$at.defs'),
      // 旧对端不发布局（它只在模板与代码定义逐字一致时才给 defs，即默认布局）：两面都按默认。
      // 认不得的布局项跳过（[FushiCardItem.fromJson] 返回 null）。
      fushiCardFront: m['front'] == null
          ? kFushiCardDefaultFrontItems
          : _layoutFrom(m['front'], '$at.front'),
      fushiCardBack: m['back'] == null
          ? kFushiCardDefaultBackItems
          : _layoutFrom(m['back'], '$at.back'),
      nativeFallback: _nativeFallbackFrom(m['nfb'], '$at.nfb'),
      // 老主机不发 `ma`：没有别名。
      mediaAliases: m['ma'] == null
          ? SrsMediaAliases.empty
          : _J.guard('$at.ma', () => SrsMediaAliases.fromWire(m['ma'])),
      nsfw: m['nsfw'] == true,
    );
  }

  /// `nfb`：主机侧没走原生的原因。老主机不发（null，客户端按
  /// [SrsCardNativeFallbackCode.remoteUnknown]）；更新的主机发了本端不认识的类别时同样按
  /// remoteUnknown，原类别名并进说明，不丢信息。
  static SrsCardNativeFallback? _nativeFallbackFrom(Object? json, String at) {
    if (json == null) return null;
    final Map<String, Object?> m = _J.map(json, at);
    final String code = _J.str(m['code'], '$at.code');
    final String detail = _J.optStr(m['detail'], '$at.detail') ?? '';
    final SrsCardNativeFallbackCode? known = SrsCardNativeFallbackCode.values
        .asNameMap()[code];
    return known != null
        ? SrsCardNativeFallback(known, detail)
        : SrsCardNativeFallback(
            SrsCardNativeFallbackCode.remoteUnknown,
            detail.isEmpty ? code : '$code: $detail',
          );
  }

  static List<FushiCardItem> _layoutFrom(Object? json, String at) {
    final List<Object?> l = _J.list(json, at);
    return <FushiCardItem>[
      for (int i = 0; i < l.length; i++)
        ?_J.guard('$at[$i]', () => FushiCardItem.fromJson(l[i])),
    ];
  }

  static SrsCardCacheRow? cardRowFrom(Object? json, [String at = 'result']) {
    if (json == null) return null;
    final Map<String, Object?> m = _J.map(json, at);
    return _J.guard(at, () => SrsCardCacheRow.fromJson(m));
  }

  static List<SrsCardCacheRow> cardRowsFrom(
    Object? json, [
    String at = 'result',
  ]) {
    final List<Object?> l = _J.list(json, at);
    return <SrsCardCacheRow>[
      for (int i = 0; i < l.length; i++)
        cardRowFrom(l[i], '$at[$i]') ?? _J.bad('$at[$i]'),
    ];
  }

  static SrsRemoteCardDetail? cardDetailFrom(
    Object? json, [
    String at = 'result',
  ]) {
    if (json == null) return null;
    final Map<String, Object?> m = _J.map(json, at);
    return (
      card: cardRowFrom(m['card'], '$at.card') ?? _J.bad('$at.card'),
      note: kernelViewFrom(m['note'], '$at.note'),
      type: typeRefFrom(m['type'], '$at.type'),
      templateId: _J.optStr(m['tpl'], '$at.tpl'),
      deckName: _J.str(m['deckName'], '$at.deckName'),
    );
  }

  static SrsReviewLog logFrom(Object? json, [String at = 'result']) {
    final Map<String, Object?> m = _J.map(json, at);
    return _J.guard(at, () => SrsReviewLog.fromJson(m));
  }

  static List<SrsReviewLog> logsFrom(Object? json, [String at = 'result']) {
    final List<Object?> l = _J.list(json, at);
    return <SrsReviewLog>[
      for (int i = 0; i < l.length; i++) logFrom(l[i], '$at[$i]'),
    ];
  }

  /// `answerAndStudy` 的回包：这次作答的日志 + 作答后重排的队。
  static SrsAnswerOutcome answerFrom(
    Object? json,
    SrsDeckTree tree, [
    String at = 'result',
  ]) {
    final Map<String, Object?> m = _J.map(json, at);
    return SrsAnswerOutcome(
      logFrom(m['log'], '$at.log'),
      studyFrom(m['study'], tree, '$at.study'),
    );
  }

  static SrsCardHistory historyFrom(Object? json, [String at = 'result']) {
    final Map<String, Object?> m = _J.map(json, at);
    return _J.guard(at, () => SrsCardHistory.fromWire(m));
  }

  /// 一个实体的修改历史；null = 空。
  static List<SrsHistoryEntry> historyEntriesFrom(
    Object? json, [
    String at = 'result',
  ]) {
    if (json == null) return const <SrsHistoryEntry>[];
    final List<Object?> l = _J.list(json, at);
    return <SrsHistoryEntry>[
      for (int i = 0; i < l.length; i++)
        _J.guard(
          '$at[$i]',
          () => SrsHistoryEntry.fromJson(_J.map(l[i], '$at[$i]')),
        ),
    ];
  }

  static SrsFieldEdit editFrom(Object? json, [String at = 'result']) {
    final Map<String, Object?> m = _J.map(json, at);
    return _J.guard(at, () => SrsFieldEdit.fromJson(m));
  }

  static List<SrsFieldEdit> editsFrom(Object? json, [String at = 'result']) {
    final List<Object?> l = _J.list(json, at);
    return <SrsFieldEdit>[
      for (int i = 0; i < l.length; i++) editFrom(l[i], '$at[$i]'),
    ];
  }

  static List<Object?> editSpecs(List<SrsEditSpec> specs) => <Object?>[
    for (final SrsEditSpec s in specs)
      <Object?>[s.kind.wire, s.entityId, s.key, s.value],
  ];

  static List<SrsEditSpec> editSpecsFrom(Object? json, [String at = 'specs']) {
    final List<Object?> l = _J.list(json, at);
    return <SrsEditSpec>[
      for (int i = 0; i < l.length; i++)
        if (l[i] case [
          final Object? kind,
          final String id,
          final String key,
          final Object? value,
        ])
          SrsEditSpec(kindFrom(kind, '$at[$i][0]'), id, key, value)
        else
          _J.bad('$at[$i]'),
    ];
  }

  static SrsEntityKind kindFrom(Object? wire, [String at = 'kind']) =>
      SrsEntityKind.tryParse(_J.optStr(wire, at)) ?? _J.bad(at);

  /// `syncConflicts` 的回包：每个冲突 `[kind, id, key]` + 涉及实体的修改记录。
  static Map<String, Object?> conflicts(SrsRemoteConflicts c) =>
      <String, Object?>{
        'items': <Object?>[
          for (final (SrsEntityKind kind, String id, String key) in c.items)
            <Object?>[kind.wire, id, key],
        ],
        'edits': <String, Object?>{
          for (final MapEntry<String, List<SrsEditItem>> e in c.edits.entries)
            e.key: editItems(e.value),
        },
      };

  static SrsRemoteConflicts conflictsFrom(
    Object? json, [
    String at = 'result',
  ]) {
    final Map<String, Object?> m = _J.map(json, at);
    final List<Object?> items = _J.list(m['items'], '$at.items');
    return (
      items: <(SrsEntityKind, String, String)>[
        for (int i = 0; i < items.length; i++)
          if (items[i] case [
            final String kind,
            final String id,
            final String key,
          ])
            (kindFrom(kind, '$at.items[$i][0]'), id, key)
          else
            _J.bad('$at.items[$i]'),
      ],
      edits: <String, List<SrsEditItem>>{
        for (final MapEntry<String, Object?> e
            in _J.map(m['edits'], '$at.edits').entries)
          e.key: editItemsFrom(e.value, '$at.edits.${e.key}'),
      },
    );
  }

  /// 冲突的寄存器在本机按同一个内核算出。修改记录里找不到该键寄存器的冲突跳过（期间已被解决）。
  static List<(SrsEntityKind, String, SrsRegister)> conflictRegisters(
    SrsRemoteConflicts c, [
    String at = 'result',
  ]) {
    final Map<String, SrsEntityEdits> edits = <String, SrsEntityEdits>{
      for (final MapEntry<String, List<SrsEditItem>> e in c.edits.entries)
        e.key: entityEditsOf(e.value, '$at.edits.${e.key}'),
    };
    return <(SrsEntityKind, String, SrsRegister)>[
      for (final (SrsEntityKind kind, String id, String key) in c.items)
        if (edits['${kind.wire}/$id']?[key] case final SrsRegister reg)
          (kind, id, reg),
    ];
  }

  static Map<String, Object?> sourceType(SrsRemoteSourceType r) =>
      <String, Object?>{
        if (r.type case final SrsRemoteTypeRef t) 'type': typeRef(t),
        if (r.mixed) 'mixed': true,
        if (r.missing case final String id) 'missing': id,
      };

  static SrsRemoteSourceType sourceTypeFrom(
    Object? json, [
    String at = 'result',
  ]) {
    final Map<String, Object?> m = _J.map(json, at);
    final Object? type = m['type'];
    final Object? mixed = m['mixed'];
    final Object? missing = m['missing'];
    final SrsRemoteSourceType r = (
      type: type == null ? null : typeRefFrom(type, '$at.type'),
      mixed: mixed == null
          ? false
          : (mixed == true ? true : _J.bad('$at.mixed')),
      missing: missing == null ? null : _J.str(missing, '$at.missing'),
    );
    final int answers =
        (r.type == null ? 0 : 1) +
        (r.mixed ? 1 : 0) +
        (r.missing == null ? 0 : 1);
    if (answers != 1) _J.bad(at);
    return r;
  }

  static Map<String, Object?> trash(SrsTrashPage p) => <String, Object?>{
    'n': p.total,
    'notes': <Object?>[
      for (final SrsTrashEntry e in p.entries)
        <String, Object?>{
          'id': e.noteId,
          'type': e.noteTypeId,
          'deck': e.deckId,
          'deletedAt': e.deletedAt,
          'label': e.label,
          'media': e.hasMedia,
          'pending': e.pendingDecision,
        },
    ],
  };

  static SrsTrashPage trashFrom(Object? json, [String at = 'result']) {
    final Map<String, Object?> page = _J.map(json, at);
    int i = 0;
    return (
      total: _J.integer(page['n'], '$at.n'),
      entries: <SrsTrashEntry>[
        for (final Object? v in _J.list(page['notes'], '$at.notes'))
          () {
            final String here = '$at.notes[${i++}]';
            final Map<String, Object?> m = _J.map(v, here);
            return SrsTrashEntry(
              noteId: _J.str(m['id'], '$here.id'),
              noteTypeId: _J.str(m['type'], '$here.type'),
              deckId: _J.optStr(m['deck'], '$here.deck'),
              deletedAt: _J.integer(m['deletedAt'], '$here.deletedAt'),
              label: _J.str(m['label'], '$here.label'),
              hasMedia: m['media'] == true,
              pendingDecision: m['pending'] == true,
            );
          }(),
      ],
    );
  }

  static Map<String, Object?> noteStates(Map<String, SrsNoteState> states) =>
      <String, Object?>{
        for (final MapEntry<String, SrsNoteState> e in states.entries)
          e.key: <String, Object?>{
            'type': e.value.noteTypeId,
            'tags': e.value.tags,
            'deletedAt': e.value.deletedAt,
            'createdAt': e.value.createdAt,
          },
      };

  static Map<String, SrsNoteState> noteStatesFrom(
    Object? json, [
    String at = 'result',
  ]) => <String, SrsNoteState>{
    for (final MapEntry<String, Object?> e in _J.map(json, at).entries)
      e.key: () {
        final String here = '$at.${e.key}';
        final Map<String, Object?> m = _J.map(e.value, here);
        return SrsNoteState(
          noteTypeId: _J.str(m['type'], '$here.type'),
          tags: _J.strings(m['tags'], '$here.tags'),
          deletedAt: _J.optInt(m['deletedAt'], '$here.deletedAt'),
          createdAt: _J.integer(m['createdAt'], '$here.createdAt'),
        );
      }(),
  };

  static Map<String, Object?> noteTypeChange(SrsRemoteNoteTypeChange c) =>
      <String, Object?>{
        'from': typeRef(c.from),
        'to': typeRef(c.to),
        'linked': c.linkedCards,
        'dropped': c.droppedCards,
      };

  static SrsRemoteNoteTypeChange noteTypeChangeFrom(
    Object? json, [
    String at = 'result',
  ]) {
    final Map<String, Object?> m = _J.map(json, at);
    return (
      from: typeRefFrom(m['from'], '$at.from'),
      to: typeRefFrom(m['to'], '$at.to'),
      linkedCards: _J.integer(m['linked'], '$at.linked'),
      droppedCards: _J.integer(m['dropped'], '$at.dropped'),
    );
  }

  /// `extendTodayLimits` 的回包：今天放宽后的新卡 / 复习上限。
  static ({int newCards, int reviews}) extendedLimitsFrom(
    Object? json, [
    String at = 'result',
  ]) {
    final Map<String, Object?> m = _J.map(json, at);
    return (
      newCards: _J.integer(m['n'], '$at.n'),
      reviews: _J.integer(m['r'], '$at.r'),
    );
  }

  static Map<String, Object?> sync2Result(SrsSync2Result r) =>
      <String, Object?>{
        'json': r.json,
        'files': <Object?>[
          for (final (String path, Uint8List bytes) in r.files)
            <Object?>[path, base64Encode(bytes)],
        ],
      };

  static SrsSync2Result sync2ResultFrom(Object? json, [String at = 'result']) {
    final Map<String, Object?> m = _J.map(json, at);
    final List<Object?> files = m['files'] == null
        ? const <Object?>[]
        : _J.list(m['files'], '$at.files');
    return SrsSync2Result(m['json'], <(String, Uint8List)>[
      for (int i = 0; i < files.length; i++)
        if (files[i] case [final String path, final String bytes])
          (path, _J.guard('$at.files[$i]', () => base64Decode(bytes)))
        else
          _J.bad('$at.files[$i]'),
    ]);
  }
}

/// 一次分派的参数读取（缺 / 类型不对一律 400）。
class _Args {
  _Args(this._m);

  final Map<String, Object?> _m;

  Never _bad() =>
      throw const SrsRemoteStoreError(400, SrsRemoteStoreError.badRequest);

  Object? raw(String key) => _m[key];

  String str(String key) {
    final Object? v = _m[key];
    return v is String ? v : _bad();
  }

  String? optStr(String key) {
    final Object? v = _m[key];
    if (v == null) return null;
    return v is String ? v : _bad();
  }

  int integer(String key) {
    final Object? v = _m[key];
    return v is int ? v : _bad();
  }

  int? optInt(String key) {
    final Object? v = _m[key];
    if (v == null) return null;
    return v is int ? v : _bad();
  }

  bool flag(String key) => _m[key] == true;

  /// 实体种类：远程只开复习库里的牌组 / 笔记类型 / 笔记 / 卡；`profile`（profile 级设置实体）与不认识的一律 400。
  SrsEntityKind kind(String key) => srsRemoteEntityKind(_m[key]);

  List<String> strings(String key) {
    final Object? v = _m[key];
    if (v == null) return const <String>[];
    if (v is! List) _bad();
    return <String>[for (final Object? s in v) s is String ? s : _bad()];
  }

  Map<String, String>? optStrMap(String key) {
    final Object? v = _m[key];
    if (v == null) return null;
    if (v is! Map) _bad();
    final Map<String, String> out = <String, String>{};
    for (final MapEntry<Object?, Object?> e in v.entries) {
      final Object? k = e.key;
      final Object? value = e.value;
      if (k is! String || value is! String) _bad();
      out[k] = value;
    }
    return out;
  }

  Map<String, Object?> map(String key) => _J.map(_m[key], key);
}

/// 远程可以点名的实体种类（[_Args.kind]、编辑规格、撤销凭据）：不含 `profile`——那是 profile 级设置（翻日时刻等），
/// 只由本机写（`SrsRemoteStore.setDayRolloverHour` 同口径）。
const Set<SrsEntityKind> kSrsRemoteEntityKinds = <SrsEntityKind>{
  SrsEntityKind.deck,
  SrsEntityKind.noteType,
  SrsEntityKind.note,
  SrsEntityKind.card,
};

/// [wire] 是 [kSrsRemoteEntityKinds] 里的种类就返回它，否则 400 [SrsRemoteStoreError.badRequest]。
SrsEntityKind srsRemoteEntityKind(Object? wire) {
  final SrsEntityKind? k = wire is String ? SrsEntityKind.tryParse(wire) : null;
  if (k == null || !kSrsRemoteEntityKinds.contains(k)) {
    throw const SrsRemoteStoreError(400, SrsRemoteStoreError.badRequest);
  }
  return k;
}

/// 替远程客户端发一条内核命令：[request] 是线上来的 `{"op": ..., ...}`。命令不在内核目录里、或宿主策略没放行
/// （[SrsKernelOpPolicy.remote]：只读的实体视图 / 归一 / 修改历史与浏览会话命令）的 400，不进 store。主机替远程发的
/// 内核命令只经这一处（`editHistory`、`browseCommand`）。测试直接调它核对闸门本身。
@visibleForTesting
Future<SrsSync2Result> srsRemoteKernelCommand(
  SrsDbStore store,
  Map<String, Object?> request,
) async {
  final SrsKernelOp? op = SrsKernelOp.tryParse(request['op']);
  if (op == null || !op.policy.remote) {
    throw const SrsRemoteStoreError(400, SrsRemoteStoreError.badRequest);
  }
  final Map<String, Object?> args = <String, Object?>{...request}..remove('op');
  return op.session == SrsKernelOpSession.browse
      ? store.browseCommand(op, args)
      : store.sync2Command(op, args);
}

/// 一个操作在主机上的处理函数：请求经目录解成 [Req]，结果经目录编回线上。
final class _Handler<Req, Res> {
  const _Handler(this.op, this.run);

  final SrsCollectionOp<Req, Res> op;
  final Future<Res> Function(SrsDbStore store, Req request) run;

  Future<Object?> call(SrsDbStore store, Map<String, Object?> args) async =>
      op.encodeResult(await run(store, op.decodeRequest(args)));
}

/// 主机提供的一份 profile（握手回包 `profiles` 里的一项）：[name] 是给人看的名字（取不到为空），[notes] 是用户笔记数。
class SrsRemoteServedProfile {
  const SrsRemoteServedProfile({
    required this.uid,
    this.name = '',
    this.notes = 0,
  });

  factory SrsRemoteServedProfile.fromJson(Map<String, Object?> json) =>
      SrsRemoteServedProfile(
        uid: json['uid']! as String,
        name: (json['name'] as String?) ?? '',
        notes: (json['notes'] as num?)?.toInt() ?? 0,
      );

  final String uid;
  final String name;
  final int notes;

  Map<String, Object?> toJson() => <String, Object?>{
    'uid': uid,
    'name': name,
    'notes': notes,
  };
}

/// 主机的库因代际状态打不开（[SrsStoreOpenBlocked]）时给客户端的机读码（HTTP 503）：迁移失败 / 只剩封存旧库 /
/// 旁边另有没迁移的旧库要在主机上处理 → [SrsRemoteStoreError.migrationFailed]；还没迁移（等主机上的用户点升级）/
/// 别的进程正在迁移 → [SrsRemoteStoreError.migrating]。客户端重试前者没有用，后者等一会儿再来。
SrsRemoteStoreError srsRemoteOpenBlockedError(SrsStoreOpenBlocked e) =>
    switch (e) {
      SrsStoreNotMigrated(
        state: SrsGenState.migrationFailed || SrsGenState.sealedOldOnly,
      ) ||
      SrsStoreLegacyUnmigrated() => SrsRemoteStoreError(
        503,
        SrsRemoteStoreError.migrationFailed,
        '$e',
      ),
      SrsStoreNotMigrated() || SrsStoreMigrating() => SrsRemoteStoreError(
        503,
        SrsRemoteStoreError.migrating,
        '$e',
      ),
    };

/// 主机侧服务：每个请求现取当前 profile 的 [SrsDbStore]（配置切换 / 模块开关即时生效）。读库时抛
/// [SrsStoreOpenBlocked]（库在换代途中）的，按 [srsRemoteOpenBlockedError] 回机读码，不当成「复习模块没开」。
class SrsRemoteStoreService {
  ///
  /// 一台主机可以同时提供几份 profile（无头服务端：一门语言一份）：[readProfile] 按客户端点名的 uid 取那份库
  /// （没提供 = 只有 [readStore] 那一份，桌面 host 就是这样）；[profiles] 列出提供的全部 profile，随握手（`hello`）
  /// 一起回给客户端（`profiles: [{uid, name, notes}]`），客户端据此直接打开自己那份或让用户选。[readStore] 是
  /// 客户端不点名时的默认 profile。没有「写后回调」：宿主订阅库自己的变更流（[SrsDbStore.changes]）。
  SrsRemoteStoreService({
    required Future<SrsDbStore?> Function() readStore,
    required Future<Uint8List?> Function(String name) readMedia,
    Future<SrsDbStore?> Function(String profileUid)? readProfile,
    Future<List<SrsRemoteServedProfile>> Function()? profiles,
    Future<bool> Function(String peerToken)? mayPurge,
    int idempotencyCapacity = 256,
  }) : _readStore = readStore,
       _readMedia = readMedia,
       _readProfile = readProfile,
       _profiles = profiles,
       _mayPurge = mayPurge,
       _capacity = idempotencyCapacity;

  final Future<SrsDbStore?> Function() _readStore;
  final Future<Uint8List?> Function(String name) _readMedia;
  final Future<SrsDbStore?> Function(String profileUid)? _readProfile;
  final Future<List<SrsRemoteServedProfile>> Function()? _profiles;

  /// 持这个专属口令的已配对设备此刻有没有远程永久删除的授权；宿主没接 = 谁都不行。
  final Future<bool> Function(String peerToken)? _mayPurge;
  final int _capacity;

  /// 写操作幂等缓存：客户端请求 id → 回包（最近 [_capacity] 次，按插入顺序淘汰）。
  final LinkedHashMap<String, Map<String, Object?>> _done =
      LinkedHashMap<String, Map<String, Object?>>();

  /// 同一请求 id 并发重发时等第一次的结果，不各写一次。
  final Map<String, Future<Map<String, Object?>>> _inFlight =
      <String, Future<Map<String, Object?>>>{};

  /// 牌组树标签的缓存（每份 profile 一条，按 [SrsDbStore.deckTreeKey]）。
  final Map<String, ({String key, String tag})> _treeTags =
      <String, ({String key, String tag})>{};

  /// 卡面引用的媒体字节；名字不合法 / 不存在时 null。
  Future<Uint8List?> media(String name) => _readMedia(name);

  /// 持 [peerToken] 的设备此刻能不能 [purge]（界面据此给不给按钮；真正的判定在每次 [purge] 里）。
  Future<bool> mayPurge(String peerToken) async =>
      await _mayPurge?.call(peerToken) ?? false;

  /// 替一台设备永久删除「已删除的笔记」（[srsPurgeTrash]：只清还在清单里的，不能恢复）。主机主人没在主机上给它单独
  /// 打开过授权就 403 [SrsRemoteStoreError.purgeNotGranted]，每次请求现查。
  ///
  /// 不走操作表：[SrsCollectionOp] 与内核命令策略（`SrsKernelOpPolicy.remote`）照旧一律不放清除，任何拿着普通凭据的
  /// 调用方经 [call] 都到不了这里。一次至多 [kSrsPurgeChunk] 条——正好一笔，写进去的那一刻与查授权之间没有别的块。
  /// 同一请求重发是安全的：已经清掉的不在清单里。安全重建留着的旧库不在这里清（回份数）；独占媒体由主机下次维护时收。
  Future<SrsTrashPurge> purge({
    required String peerToken,
    required String profile,
    required String collection,
    required List<String> notes,
  }) async {
    if (!await mayPurge(peerToken)) {
      throw const SrsRemoteStoreError(403, SrsRemoteStoreError.purgeNotGranted);
    }
    if (notes.isEmpty || notes.length > kSrsPurgeChunk) {
      throw const SrsRemoteStoreError(400, SrsRemoteStoreError.badRequest);
    }
    final SrsDbStore store = await _storeOf(profile, collection);
    return _guarded(
      () => srsPurgeTrash(store, notes, kept: SrsPurgeKept.leave),
    );
  }

  /// 执行一次调用。[profile] 是客户端以为的 profile（读操作可为 null = 握手，不核对；写操作必须带，
  /// 主机切了配置时拒绝写入，不靠客户端自觉）；[request] 是写操作的幂等 id。
  ///
  /// [deviceOffsetMin]：客户端设备此刻的 UTC 偏移（分钟，[kSrsRemoteDeviceOffsetKey]）。「今天」的时区取用户手上那台
  /// 设备：给了且在现实时区范围内（[srsRemoteDeviceOffset]）时这次调用按它算日界（每日上限、到期计数、作答日志
  /// 记下的偏移）；不给（旧客户端）或越界时按主机自己的偏移算，与旧协议一致。翻日时刻照旧取 profile 同步的那一份。
  ///
  /// [collection]：客户端握手时看到的集合（信封的 `col`）。读写操作带了而主机这份 profile 此刻绑定的集合不是它（期间
  /// 并入 / 认领换了集合，客户端手里的 ID 与缓存都按旧集合）→ 409 [SrsRemoteStoreError.profileChanged]，客户端重新
  /// 握手，不把写入落到它没见过的集合上。
  ///
  /// 回包：`{profile, col, ids, rev, fp, tt, now, ts, rwkv, rk, dev, result}`——`col` 是这份 profile 绑定的集合，
  /// `ids` 是根上内置实体的规范 ID（[SrsRemoteWire.rootIds]），`rev` / `fp` 是主机的修订号与统计指纹，
  /// `tt` 是牌组树标签（客户端据此判断缓存的树还新不新），`now` / `ts` 是主机此刻的复习时钟，`rwkv` / `rk` 是
  /// 主机 RWKV 是否就绪与它的准备状态（[SrsRemoteWire.rwkvStatus]；主机没有 RWKV 运行时不带 `rk`），`dev` 是主机
  /// 在集合里的设备号。
  Future<Map<String, Object?>> call({
    required String? profile,
    required String op,
    required Map<String, Object?> args,
    String? request,
    String? collection,
    int? deviceOffsetMin,
  }) {
    final int? offset = srsRemoteDeviceOffset(deviceOffsetMin);
    final SrsCollectionOp<Object?, Object?>? spec = SrsCollectionOp.tryParse(
      op,
    );
    if (spec == null) {
      return Future<Map<String, Object?>>.error(
        const SrsRemoteStoreError(404, SrsRemoteStoreError.unknownOp),
      );
    }
    // 读操作也核对集合：中间一次读看到换了集合就 409，客户端不会在读里悄悄换成新集合、再拿旧集合的 ID
    // 落写（写带的 `col` 是握手时那一份，读不更新它）。
    if (!spec.write) return _run(spec, profile, args, offset, collection);
    if (request == null ||
        request.isEmpty ||
        profile == null ||
        profile.isEmpty) {
      return Future<Map<String, Object?>>.error(
        const SrsRemoteStoreError(400, SrsRemoteStoreError.badRequest),
      );
    }
    final Map<String, Object?>? done = _done[request];
    if (done != null) return Future<Map<String, Object?>>.value(done);
    final Future<Map<String, Object?>>? running = _inFlight[request];
    if (running != null) return running;
    final Future<Map<String, Object?>> future = _run(
      spec,
      profile,
      args,
      offset,
      collection,
    );
    _inFlight[request] = future;
    return future
        .then((Map<String, Object?> out) {
          _done[request] = out;
          while (_done.length > _capacity) {
            _done.remove(_done.keys.first);
          }
          return out;
        })
        .whenComplete(() => _inFlight.remove(request));
  }

  Future<Map<String, Object?>> _run(
    SrsCollectionOp<Object?, Object?> spec,
    String? profile,
    Map<String, Object?> args,
    int? deviceOffsetMin,
    String? collection,
  ) async {
    final SrsDbStore store = await _storeOf(profile, collection);
    final _Handler<Object?, Object?> handler = _handlers[spec]!;
    final Object? result = await _guarded(
      () => deviceOffsetMin == null
          ? handler(store, args)
          : store.withDeviceOffset(deviceOffsetMin, () => handler(store, args)),
    );
    final (int nowMs, SrsTimeSource source) = store.now();
    return <String, Object?>{
      'profile': store.profileUid,
      'col': store.sync2Collection,
      'ids': SrsRemoteWire.rootIds((
        defaultDeck: store.defaultDeckId,
        lapis: store.lapisNoteTypeId,
        fushiCard: store.fushiCardNoteTypeId,
      )),
      'rev': store.revision,
      'fp': store.contentFingerprint,
      'tt': await _treeTag(store),
      'now': nowMs,
      'ts': source.wire,
      'rwkv': store.rwkv?.ready ?? false,
      if (store.rwkv case final SrsRwkvStatusSource source)
        'rk': SrsRemoteWire.rwkvStatus(source.status),
      'dev': store.sync2Device,
      'result': result,
      // 握手回报这台主机支持的全部操作（客户端据此判断某个能力在不在，不靠试错）。
      if (spec == SrsCollectionOp.hello)
        kSrsRemoteOpsKey: SrsCollectionOp.wireNames,
      if (spec == SrsCollectionOp.hello && _profiles != null)
        'profiles': <Map<String, Object?>>[
          for (final SrsRemoteServedProfile p in await _profiles()) p.toJson(),
        ],
    };
  }

  /// 现取 [profile]（null = 主机默认）那份库，并核对它此刻绑的集合还是客户端握手时看到的 [collection]（null = 不核对）。
  Future<SrsDbStore> _storeOf(String? profile, String? collection) async {
    final Future<SrsDbStore?> Function(String)? byUid = _readProfile;
    final SrsDbStore? store = await _open(profile, byUid);
    if (store == null) {
      // 点名的 profile 主机不（再）提供了：与「主机切了 profile」同一个错误，客户端重新握手。
      if (profile != null && byUid != null) {
        throw const SrsRemoteStoreError(
          409,
          SrsRemoteStoreError.profileChanged,
        );
      }
      throw const SrsRemoteStoreError(503, SrsRemoteStoreError.unavailable);
    }
    if (profile != null && profile != store.profileUid) {
      throw const SrsRemoteStoreError(409, SrsRemoteStoreError.profileChanged);
    }
    if (collection != null && collection != store.sync2Collection) {
      throw const SrsRemoteStoreError(409, SrsRemoteStoreError.profileChanged);
    }
    return store;
  }

  /// 跑一段对库的调用，把主机上的异常换成给客户端的机读码。
  static Future<T> _guarded<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on SrsRemoteStoreError {
      rethrow;
    } on SrsRemoteWireError catch (e) {
      throw SrsRemoteStoreError(400, SrsRemoteStoreError.badRequest, '$e');
    } on ArgumentError catch (e) {
      // 只接 store 的参数校验（找不到 / 越界）。复习内核加载不了抛的是 `NativeLibraryUnavailableError`
      // （`Error`，不是 `ArgumentError`；开库 / 查符号的 `ArgumentError` 在加载器与绑定层就换掉了），
      // 不落进这里，原样抛给 host 的总出口。
      throw SrsRemoteStoreError(400, SrsRemoteStoreError.failed, '$e');
    } on SrsCoreClosedException catch (e) {
      // 执行途中主机关了这份库（换库 / 切 profile）：Dart 侧已关与内核报 `CLOSED` 是同一个类型，同一个回包。
      throw SrsRemoteStoreError(409, SrsRemoteStoreError.failed, '$e');
    } on SrsStoreUnusableException catch (e) {
      // 副本已作废（被换掉 / 写失败重读也失败）：与关库同一种「稍后重试」。
      throw SrsRemoteStoreError(409, SrsRemoteStoreError.failed, '$e');
    } on StateError catch (e) {
      throw SrsRemoteStoreError(409, SrsRemoteStoreError.failed, '$e');
    }
  }

  /// 现取这次调用的库：点名的 profile 走 [byUid]，否则默认那份。库在换代途中按 [srsRemoteOpenBlockedError] 回机读码。
  Future<SrsDbStore?> _open(
    String? profile,
    Future<SrsDbStore?> Function(String)? byUid,
  ) async {
    try {
      return profile != null && byUid != null
          ? await byUid(profile)
          : await _readStore();
    } on SrsStoreOpenBlocked catch (e) {
      throw srsRemoteOpenBlockedError(e);
    }
  }

  /// 牌组树的版本标签（信封的 `tt`）：各牌组实体视图标签拼起来，任何一个牌组的视图变了它就变。
  Future<String> _treeTag(SrsDbStore store) async {
    final String key = store.deckTreeKey;
    final ({String key, String tag})? c = _treeTags[store.profileUid];
    if (c != null && c.key == key) return c.tag;
    final List<String> tags = <String>[
      for (final SrsEntityView v in await store.entityViews(SrsEntityKind.deck))
        '${v.id}=${v.tag}',
    ]..sort();
    final String tag = tags.join(';');
    if (store.deckTreeKey == key) {
      _treeTags[store.profileUid] = (key: key, tag: tag);
    }
    return tag;
  }

  static Future<List<SrsRemoteTypeRef>> _typeRefs(
    SrsDbStore store,
    Iterable<String> ids,
  ) async => <SrsRemoteTypeRef>[
    for (final SrsEntityView v in await store.entityViews(
      SrsEntityKind.noteType,
      ids: ids,
    ))
      (id: v.id, tag: v.tag),
  ];

  static Future<SrsRemoteCardDetail?> _detail(
    SrsDbStore store,
    String cardId,
  ) async {
    final SrsCardDetail? d = await store.cardDetail(cardId);
    if (d == null) return null;
    return (
      card: d.card,
      note: (await store.kernelNoteViews(SrsNoteIdChunk.one(d.note.id))).single,
      type: (await _typeRefs(store, <String>[d.noteType.id])).single,
      templateId: d.template?.id,
      deckName: d.deckName,
    );
  }

  static Future<SrsRemoteConflicts> _conflicts(
    SrsDbStore s,
    SrsEntityRef? entity,
  ) async {
    final List<(SrsEntityKind, String, SrsRegister)> all = await s
        .syncConflicts(entity: entity);
    // 涉及的实体按类收齐，每类一次 entity_views 批量取（不按冲突逐个取整份视图）。
    final Map<SrsEntityKind, Set<String>> byKind =
        <SrsEntityKind, Set<String>>{};
    for (final (SrsEntityKind kind, String id, _) in all) {
      (byKind[kind] ??= <String>{}).add(id);
    }
    final Map<String, List<SrsEditItem>> edits = <String, List<SrsEditItem>>{};
    for (final MapEntry<SrsEntityKind, Set<String>> e in byKind.entries) {
      // 视图按规范 ID 回来（别名类只回一份）：冲突里的 ID 先归一，再按规范 ID 对回。
      final Map<String, String> canonical = await srsCanonicalIdMap(
        e.value,
        s.canonicalIds,
      );
      final Map<String, SrsEntityView> got = <String, SrsEntityView>{
        for (final SrsEntityView v in await s.entityViews(
          e.key,
          ids: canonical.values,
        ))
          v.id: v,
      };
      for (final String id in e.value) {
        final SrsEntityView? v = got[srsCanonicalIdIn(canonical, id)];
        edits['${e.key.wire}/$id'] = v == null
            ? const <SrsEditItem>[]
            : srsEntityViewEdits(v);
      }
    }
    return (
      items: <(SrsEntityKind, String, String)>[
        for (final (SrsEntityKind kind, String id, SrsRegister r) in all)
          (kind, id, r.key),
      ],
      edits: edits,
    );
  }

  /// 主机的分派表：目录里的每个操作绑一个处理函数。`switch` 对 [SrsCollectionOp] 穷举——目录加了操作而这里
  /// 没绑，编译不过；每一臂绑的必须是它自己那个操作（[_handlers] 建表时核对，绑错了第一次调用就抛）。
  /// 远程对端是不可信输入：这张表就是白名单，[SrsDbStore] 的其余成员没有入口。
  static _Handler<Object?, Object?> _handlerOf(
    SrsCollectionOp<Object?, Object?> op,
  ) => switch (op) {
    // ------------------------------------------------------------ 读
    SrsCollectionOp.hello => _Handler<void, void>(
      SrsCollectionOp.hello,
      (SrsDbStore s, void _) async {},
    ),
    SrsCollectionOp.rwkvStart => _Handler<bool, void>(
      SrsCollectionOp.rwkvStart,
      (SrsDbStore s, bool force) async {
        // 不等它跑完，状态随之后每次回包的 `rk` 回来。
        if (s.rwkv case final SrsRwkvStatusSource source) {
          source.start(force: force).ignore();
        }
      },
    ),
    SrsCollectionOp.dayContext => _Handler<void, SrsDayContext>(
      SrsCollectionOp.dayContext,
      (SrsDbStore s, void _) => s.dayContext(),
    ),
    SrsCollectionOp.deckTree => _Handler<void, List<SrsKernelView>>(
      SrsCollectionOp.deckTree,
      (SrsDbStore s, void _) => s.kernelDeckViews(),
    ),
    SrsCollectionOp.deckSummaries => _Handler<void, List<SrsDeckSummary>>(
      SrsCollectionOp.deckSummaries,
      (SrsDbStore s, void _) => s.deckSummaries(),
    ),
    SrsCollectionOp.limitUnitLegacyDecks => _Handler<void, List<String>>(
      SrsCollectionOp.limitUnitLegacyDecks,
      (SrsDbStore s, void _) async =>
          (await s.limitUnitLegacyDecks()).toList()..sort(),
    ),
    SrsCollectionOp.todayReviewSummary => _Handler<void, SrsTodayReviewSummary>(
      SrsCollectionOp.todayReviewSummary,
      (SrsDbStore s, void _) => s.todayReviewSummary(),
    ),
    SrsCollectionOp.dueCost => _Handler<void, SrsDueCosts>(
      SrsCollectionOp.dueCost,
      (SrsDbStore s, void _) => s.dueCost(),
    ),
    SrsCollectionOp.deckSummary => _Handler<String, SrsDeckSummary?>(
      SrsCollectionOp.deckSummary,
      (SrsDbStore s, String deck) => s.deckSummary(deck),
    ),
    SrsCollectionOp.studyState => _Handler<SrsStudyQuery, SrsStudyState?>(
      SrsCollectionOp.studyState,
      (SrsDbStore s, SrsStudyQuery q) =>
          s.studyState(q.deck, exclude: q.exclude, custom: q.custom),
    ),
    SrsCollectionOp.cardRow => _Handler<String, SrsCardCacheRow?>(
      SrsCollectionOp.cardRow,
      (SrsDbStore s, String card) => s.cardRow(card),
    ),
    SrsCollectionOp.cardRows => _Handler<List<String>, List<SrsCardCacheRow>>(
      SrsCollectionOp.cardRows,
      (SrsDbStore s, List<String> cards) => s.cardRows(cards),
    ),
    SrsCollectionOp.cardsOfNote => _Handler<String, List<SrsCardCacheRow>>(
      SrsCollectionOp.cardsOfNote,
      (SrsDbStore s, String note) => s.cardsOfNote(note),
    ),
    SrsCollectionOp.cardDetail => _Handler<String, SrsRemoteCardDetail?>(
      SrsCollectionOp.cardDetail,
      _detail,
    ),
    SrsCollectionOp.renderCard =>
      _Handler<SrsRenderCardRequest, SrsRenderedCard?>(
        SrsCollectionOp.renderCard,
        (SrsDbStore s, SrsRenderCardRequest r) =>
            s.renderCard(r.card, tts: r.tts),
      ),
    SrsCollectionOp.preview => _Handler<String, SrsAnswerPreview>(
      SrsCollectionOp.preview,
      (SrsDbStore s, String card) => s.preview(card),
    ),
    SrsCollectionOp.notes => _Handler<List<String>, List<SrsKernelView>>(
      SrsCollectionOp.notes,
      // 请求解码已按 [kSrsNoteViewsMax] 收（[SrsCollectionOp.notes]），这里至多一块。
      (SrsDbStore s, List<String> ids) async => <SrsKernelView>[
        for (final SrsNoteIdChunk c in SrsNoteIdChunk.split(ids))
          ...await s.kernelNoteViews(c),
      ],
    ),
    SrsCollectionOp.noteTypeRefs =>
      _Handler<List<String>, List<SrsRemoteTypeRef>>(
        SrsCollectionOp.noteTypeRefs,
        _typeRefs,
      ),
    SrsCollectionOp.allNoteTypeRefs => _Handler<void, List<SrsRemoteTypeRef>>(
      SrsCollectionOp.allNoteTypeRefs,
      (SrsDbStore s, void _) async => _typeRefs(s, <String>[
        for (final SrsNoteTypeView t in await s.noteTypes()) t.id,
      ]),
    ),
    SrsCollectionOp.noteTypeViews =>
      _Handler<List<String>, List<SrsKernelView>>(
        SrsCollectionOp.noteTypeViews,
        (SrsDbStore s, List<String> ids) => s.kernelNoteTypeViews(ids),
      ),
    SrsCollectionOp.history => _Handler<String, SrsCardHistory>(
      SrsCollectionOp.history,
      (SrsDbStore s, String card) => s.history(card),
    ),
    SrsCollectionOp.entityEdits => _Handler<SrsEntityRef, List<SrsEditItem>>(
      SrsCollectionOp.entityEdits,
      (SrsDbStore s, SrsEntityRef e) async {
        final List<SrsEntityView> v = await s.entityViews(
          e.kind,
          ids: <String>[e.id],
        );
        return v.isEmpty ? const <SrsEditItem>[] : srsEntityViewEdits(v.single);
      },
    ),
    SrsCollectionOp.expandFields =>
      _Handler<SrsExpandFieldsRequest, Map<String, String>>(
        SrsCollectionOp.expandFields,
        (SrsDbStore s, SrsExpandFieldsRequest r) =>
            s.expandFields(r.fields, dropMissing: r.dropMissing),
      ),
    SrsCollectionOp.syncConflicts =>
      _Handler<SrsEntityRef?, SrsRemoteConflicts>(
        SrsCollectionOp.syncConflicts,
        _conflicts,
      ),
    SrsCollectionOp.instantDueCardIds => _Handler<void, List<String>?>(
      SrsCollectionOp.instantDueCardIds,
      (SrsDbStore s, void _) async => (await s.instantDueCardIds())?.toList(),
    ),
    SrsCollectionOp.instantRecallNow => _Handler<void, Map<String, double>?>(
      SrsCollectionOp.instantRecallNow,
      (SrsDbStore s, void _) => s.instantRecallNow(),
    ),
    SrsCollectionOp.instantRecallAt =>
      _Handler<SrsRecallAtRequest, List<double>?>(
        SrsCollectionOp.instantRecallAt,
        (SrsDbStore s, SrsRecallAtRequest r) =>
            s.instantRecallAt(r.cardId, r.atMs),
      ),
    SrsCollectionOp.previewNoteTypeChange =>
      _Handler<SrsNoteTypeChangeRequest, SrsRemoteNoteTypeChange>(
        SrsCollectionOp.previewNoteTypeChange,
        (SrsDbStore s, SrsNoteTypeChangeRequest r) async {
          final SrsNoteTypeChangePreview p = await s.previewNoteTypeChange(
            noteIds: r.noteIds,
            targetTypeId: r.targetTypeId,
            templateMap: r.templateMap,
          );
          return (
            from: (await _typeRefs(s, <String>[p.from.id])).single,
            to: (await _typeRefs(s, <String>[p.to.id])).single,
            linkedCards: p.linkedCards,
            droppedCards: p.droppedCards,
          );
        },
      ),
    // 主机替远程发的内核命令只经 [srsRemoteKernelCommand]（宿主策略的 `remote` 闸）。
    SrsCollectionOp.editHistory =>
      _Handler<SrsEntityRef, List<SrsHistoryEntry>>(
        SrsCollectionOp.editHistory,
        (SrsDbStore s, SrsEntityRef e) async {
          final SrsSync2Result r = await srsRemoteKernelCommand(
            s,
            <String, Object?>{
              'op': SrsKernelOp.history.wire,
              'kind': e.kind.wire,
              'entity': e.id,
            },
          );
          return SrsRemoteWire.historyEntriesFrom(r.json);
        },
      ),
    SrsCollectionOp.canonicalIds => _Handler<List<String>, List<String>>(
      SrsCollectionOp.canonicalIds,
      (SrsDbStore s, List<String> ids) => s.canonicalIds(ids),
    ),
    SrsCollectionOp.deviceNames => _Handler<void, Map<String, String>>(
      SrsCollectionOp.deviceNames,
      (SrsDbStore s, void _) => s.sync2DeviceNames(),
    ),
    SrsCollectionOp.noteStates =>
      _Handler<List<String>, Map<String, SrsNoteState>>(
        SrsCollectionOp.noteStates,
        (SrsDbStore s, List<String> ids) => s.noteStates(ids),
      ),
    SrsCollectionOp.sourceTypeOf => _Handler<List<String>, SrsRemoteSourceType>(
      SrsCollectionOp.sourceTypeOf,
      (SrsDbStore s, List<String> ids) async {
        try {
          final SrsNoteTypeView t = await s.sourceTypeOf(ids);
          return (
            type: (await _typeRefs(s, <String>[t.id])).single,
            mixed: false,
            missing: null,
          );
        } on ArgumentError catch (e) {
          if (e.name == 'noteId' && e.invalidValue is String) {
            return (
              type: null,
              mixed: false,
              missing: e.invalidValue as String,
            );
          }
          return (type: null, mixed: true, missing: null);
        }
      },
    ),
    SrsCollectionOp.noteIdsOfType =>
      _Handler<SrsNoteIdsOfTypeRequest, List<String>>(
        SrsCollectionOp.noteIdsOfType,
        (SrsDbStore s, SrsNoteIdsOfTypeRequest r) =>
            s.noteIdsOfType(r.type, limit: r.limit),
      ),
    SrsCollectionOp.trash => _Handler<SrsTrashRequest, SrsTrashPage>(
      SrsCollectionOp.trash,
      (SrsDbStore s, SrsTrashRequest r) =>
          s.trash(ids: r.ids, limit: r.limit, offset: r.offset),
    ),
    SrsCollectionOp.browseCommand => _Handler<SrsBrowseRequest, SrsSync2Result>(
      SrsCollectionOp.browseCommand,
      (SrsDbStore s, SrsBrowseRequest r) => srsRemoteKernelCommand(
        s,
        <String, Object?>{...r.args, 'op': r.op.wire},
      ),
    ),
    // ------------------------------------------------------------ 写
    SrsCollectionOp.answerAndStudy =>
      _Handler<SrsAnswerRequest, SrsAnswerOutcome>(
        SrsCollectionOp.answerAndStudy,
        (SrsDbStore s, SrsAnswerRequest r) async {
          // 核对基准与记日志是内核的一条命令（`apply` 的 `expectLast`）：否则两步之间主机本机（或另一台客户端）
          // 作答落库，同一张卡会记两条日志——基准要防的正是这个。
          try {
            return await s.answerAndStudy(
              r.card,
              r.rating,
              // 日志存真实用时（不封 60 秒，封顶在统计聚合处做：kSrsMaxAnswerDurationMs），只去掉负数。
              durationMs: r.durationMs < 0 ? 0 : r.durationMs,
              questionMs: r.questionMs,
              studyDeckId: r.deck,
              custom: r.custom,
              expectBase: r.checkBase ? (lastLogId: r.base) : null,
            );
          } on SrsStaleCardError {
            throw const SrsRemoteStoreError(409, SrsRemoteStoreError.stale);
          }
        },
      ),
    SrsCollectionOp.undo => _Handler<({String card, String log}), bool>(
      SrsCollectionOp.undo,
      (SrsDbStore s, ({String card, String log}) r) => s.undo(r.card, r.log),
    ),
    SrsCollectionOp.resetCard => _Handler<String, void>(
      SrsCollectionOp.resetCard,
      (SrsDbStore s, String card) async {
        await s.resetCard(card);
      },
    ),
    SrsCollectionOp.resetCardWithReceipt => _Handler<String, String?>(
      SrsCollectionOp.resetCardWithReceipt,
      (SrsDbStore s, String card) => s.resetCard(card),
    ),
    SrsCollectionOp.resetCards => _Handler<List<String>, List<SrsReviewLog>>(
      SrsCollectionOp.resetCards,
      (SrsDbStore s, List<String> cards) => s.resetCards(cards),
    ),
    SrsCollectionOp.setDueDays =>
      _Handler<Map<String, int>, List<SrsReviewLog>>(
        SrsCollectionOp.setDueDays,
        (SrsDbStore s, Map<String, int> days) => s.setDueDays(days),
      ),
    SrsCollectionOp.extendTodayLimits =>
      _Handler<
        ({String deck, int newCards, int reviews}),
        ({int newCards, int reviews})
      >(
        SrsCollectionOp.extendTodayLimits,
        (SrsDbStore s, ({String deck, int newCards, int reviews}) r) =>
            s.extendTodayLimits(
              r.deck,
              newCards: r.newCards,
              reviews: r.reviews,
            ),
      ),
    SrsCollectionOp.changeNoteType => _Handler<SrsNoteTypeChangeRequest, void>(
      SrsCollectionOp.changeNoteType,
      (SrsDbStore s, SrsNoteTypeChangeRequest r) async {
        await s.changeNoteType(
          noteIds: r.noteIds,
          targetTypeId: r.targetTypeId,
          fieldMap: r.fieldMap,
          templateMap: r.templateMap,
        );
      },
    ),
    SrsCollectionOp.migrateLegacyLapis => _Handler<SrsLegacyLapisRequest, int>(
      SrsCollectionOp.migrateLegacyLapis,
      (SrsDbStore s, SrsLegacyLapisRequest r) => s.migrateLegacyLapis(
        r.source,
        noteIds: r.notes,
        targetDeckId: r.deck,
      ),
    ),
    SrsCollectionOp.rescheduleDeck => _Handler<String, int>(
      SrsCollectionOp.rescheduleDeck,
      (SrsDbStore s, String deck) => s.rescheduleDeck(deck),
    ),
    SrsCollectionOp.createNote => _Handler<SrsCreateNoteRequest, String>(
      SrsCollectionOp.createNote,
      (SrsDbStore s, SrsCreateNoteRequest r) => s.createNote(
        noteTypeId: r.type,
        fieldsById: r.fields,
        deckId: r.deck,
        tags: r.tags,
        source: r.source,
        guid: r.guid,
        createdAt: r.createdAt,
      ),
    ),
    SrsCollectionOp.updateNote => _Handler<SrsUpdateNoteRequest, void>(
      SrsCollectionOp.updateNote,
      (SrsDbStore s, SrsUpdateNoteRequest r) async {
        await s.updateNote(r.note, fieldsById: r.fields, tags: r.tags);
      },
    ),
    SrsCollectionOp.deleteNote => _Handler<String, void>(
      SrsCollectionOp.deleteNote,
      (SrsDbStore s, String note) async {
        await s.deleteNote(note);
      },
    ),
    SrsCollectionOp.restoreNote => _Handler<String, void>(
      SrsCollectionOp.restoreNote,
      (SrsDbStore s, String note) async {
        await s.restoreNote(note);
      },
    ),
    SrsCollectionOp.setSuspended => _Handler<({String card, bool value}), void>(
      SrsCollectionOp.setSuspended,
      (SrsDbStore s, ({String card, bool value}) r) async {
        await s.setSuspended(r.card, r.value);
      },
    ),
    SrsCollectionOp.buryUntil => _Handler<({String card, int? day}), void>(
      SrsCollectionOp.buryUntil,
      (SrsDbStore s, ({String card, int? day}) r) async {
        await s.buryUntil(r.card, r.day);
      },
    ),
    SrsCollectionOp.setFlag => _Handler<({String card, int flag}), void>(
      SrsCollectionOp.setFlag,
      (SrsDbStore s, ({String card, int flag}) r) async {
        await s.setFlag(r.card, r.flag);
      },
    ),
    SrsCollectionOp.moveCard => _Handler<({String card, String deck}), void>(
      SrsCollectionOp.moveCard,
      (SrsDbStore s, ({String card, String deck}) r) async {
        await s.moveCard(r.card, r.deck);
      },
    ),
    SrsCollectionOp.editFields =>
      _Handler<SrsEditFieldsRequest, List<SrsFieldEdit>?>(
        SrsCollectionOp.editFields,
        (SrsDbStore s, SrsEditFieldsRequest r) =>
            s.editFields(r.kind, r.id, r.values, machine: r.machine),
      ),
    SrsCollectionOp.editFieldsBatch =>
      _Handler<List<SrsFieldChange>, List<SrsFieldEdit>>(
        SrsCollectionOp.editFieldsBatch,
        (SrsDbStore s, List<SrsFieldChange> changes) =>
            s.editFieldsBatch(changes),
      ),
    SrsCollectionOp.editFieldsUndoable =>
      _Handler<List<SrsFieldChange>, SrsEditUndo>(
        SrsCollectionOp.editFieldsUndoable,
        (SrsDbStore s, List<SrsFieldChange> changes) =>
            s.editFieldsUndoable(changes),
      ),
    SrsCollectionOp.revertEdits => _Handler<SrsEditUndo, SrsEditUndoResult>(
      SrsCollectionOp.revertEdits,
      (SrsDbStore s, SrsEditUndo undo) => s.revertEdits(undo),
    ),
    SrsCollectionOp.writeEdits =>
      _Handler<List<SrsEditSpec>, List<SrsFieldEdit>>(
        SrsCollectionOp.writeEdits,
        (SrsDbStore s, List<SrsEditSpec> specs) => s.writeEdits(specs),
      ),
    SrsCollectionOp.undoLogs => _Handler<List<(String, String)>, int>(
      SrsCollectionOp.undoLogs,
      (SrsDbStore s, List<(String, String)> targets) => s.undoLogs(targets),
    ),
    SrsCollectionOp.resetDeckParams => _Handler<String, void>(
      SrsCollectionOp.resetDeckParams,
      (SrsDbStore s, String deck) => s.resetDeckParams(deck),
    ),
  };

  static final Map<
    SrsCollectionOp<Object?, Object?>,
    _Handler<Object?, Object?>
  >
  _handlers = <SrsCollectionOp<Object?, Object?>, _Handler<Object?, Object?>>{
    for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values)
      op: debugHandlerOpOf(op) == op
          ? _handlerOf(op)
          : throw InvariantError(
              'SrsRemoteStoreService: ${op.name} is bound to '
              '${debugHandlerOpOf(op).name}',
            ),
  };

  /// [op] 那一臂实际绑的操作（守卫测试核对每一臂绑的都是自己）。
  @visibleForTesting
  static SrsCollectionOp<Object?, Object?> debugHandlerOpOf(
    SrsCollectionOp<Object?, Object?> op,
  ) => _handlerOf(op).op;
}

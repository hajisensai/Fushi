/// 互联 host 的「内容订阅」面（`/api/subscriptions`）：订阅在 host 上创建、由 host
/// 自己的 `VideoDownloadSubscriptionService` 周期检查并投进 host 的下载管线。
///
/// 与 `/api/downloads` 同一决策：wire 只带**内容身份**（标题 / 搜索词 / 资源 provider /
/// 发现页身份快照），**后端绑定四元组**（backendKind / backendProfileId / fingerprint /
/// category）与落地源 `targetSourceId` 一律由 host 用自己的身份覆写——客户端传来的
/// 指纹是它自己那台机器的下载后端，写进 host 的订阅行只会让 host 管线在
/// `_validateBackendBinding` 把每条任务打进 needsAttention。
library;

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';

/// 创建请求（POST body）。必填四项；其余可空，`identityJson` 是发现页身份快照
/// （`encodeVideoMediaReference`），有则订阅检查用它做原名/别名/交叉 ID 匹配。
class HostSubscriptionCreateRequest {
  const HostSubscriptionCreateRequest({
    required this.title,
    required this.searchQuery,
    required this.mediaKind,
    required this.resourceProvider,
    this.subscriptionId,
    this.mode,
    this.identityJson,
    this.metadataProvider,
    this.externalId,
    this.discoveryCategory,
    this.year,
    this.season,
    this.coverUrl,
    this.filterJson = '{}',
    this.startAfterEpisode,
    this.subtitlePolicy = 'bestEffort',
  });

  factory HostSubscriptionCreateRequest.fromJson(Map<String, dynamic> json) {
    String str(String key) => (json[key] ?? '').toString().trim();
    String? opt(String key) {
      final String v = str(key);
      return v.isEmpty ? null : v;
    }

    int? intOf(String key) {
      final Object? v = json[key];
      if (v is num) return v.toInt();
      return int.tryParse('${v ?? ''}');
    }

    final String title = str('title');
    final String searchQuery = str('searchQuery');
    final String mediaKind = str('mediaKind');
    final String resourceProvider = str('resourceProvider');
    if (title.isEmpty) throw const FormatException('title required');
    if (searchQuery.isEmpty) {
      throw const FormatException('searchQuery required');
    }
    if (mediaKind != 'movie' && mediaKind != 'tv') {
      throw const FormatException('mediaKind must be movie or tv');
    }
    if (resourceProvider.isEmpty) {
      throw const FormatException('resourceProvider required');
    }
    final String? mode = opt('mode');
    if (mode != null && mode != 'oneShot' && mode != 'ongoing') {
      throw const FormatException('mode must be oneShot or ongoing');
    }
    final String subtitlePolicy = opt('subtitlePolicy') ?? 'bestEffort';
    if (!kVideoDownloadSubscriptionSubtitlePolicies.contains(subtitlePolicy)) {
      throw const FormatException(
        'subtitlePolicy must be none / bestEffort / required',
      );
    }
    final String? metadataProvider = opt('metadataProvider');
    final String? externalId = opt('externalId');
    // 表级 CHECK：两者同为 NULL 或同非 NULL。
    if ((metadataProvider == null) != (externalId == null)) {
      throw const FormatException(
        'metadataProvider and externalId must be given together',
      );
    }
    final String? subscriptionId = opt('subscriptionId');
    if (subscriptionId != null) validateHostSubscriptionId(subscriptionId);
    final Object? filter = json['filterJson'];
    return HostSubscriptionCreateRequest(
      title: title,
      searchQuery: searchQuery,
      mediaKind: mediaKind,
      resourceProvider: resourceProvider,
      subscriptionId: subscriptionId,
      mode: mode,
      identityJson: opt('identityJson'),
      metadataProvider: metadataProvider,
      externalId: externalId,
      discoveryCategory: opt('discoveryCategory'),
      year: intOf('year'),
      season: intOf('season'),
      coverUrl: opt('coverUrl'),
      filterJson: filter is String && filter.trim().isNotEmpty ? filter : '{}',
      startAfterEpisode: intOf('startAfterEpisode'),
      subtitlePolicy: subtitlePolicy,
    );
  }

  final String title;
  final String searchQuery;

  /// `movie` | `tv`。
  final String mediaKind;

  /// 持久化 provider id（`<providerId>:<instanceId>`，见 `persistedVideoResourceProviderId`）。
  final String resourceProvider;

  /// 客户端可传发现页派生的稳定 id（幂等：同一作品重复订阅只 upsert 一行）；缺省 host 生成。
  final String? subscriptionId;

  /// `oneShot` | `ongoing`；缺省 movie → oneShot，其余 ongoing。
  final String? mode;
  final String? identityJson;
  final String? metadataProvider;
  final String? externalId;
  final String? discoveryCategory;
  final int? year;
  final int? season;
  final String? coverUrl;
  final String filterJson;
  final int? startAfterEpisode;
  final String subtitlePolicy;

  String get effectiveMode =>
      mode ?? (mediaKind == 'movie' ? 'oneShot' : 'ongoing');

  /// 线上形状（互联客户端 `InterconnectSubscriptionClient.create` 发的就是它）：与
  /// [HostSubscriptionCreateRequest.fromJson] 互逆，客户端的序列化与 host 的解析 / 操作
  /// 声明是同一个类型，不会各写一份再分叉（`subscription_ops_contract_test.dart` 把它的
  /// 输出喂给三个宿主）。
  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'searchQuery': searchQuery,
    'mediaKind': mediaKind,
    'resourceProvider': resourceProvider,
    'subscriptionId': ?subscriptionId,
    'mode': ?mode,
    'identityJson': ?identityJson,
    'metadataProvider': ?metadataProvider,
    'externalId': ?externalId,
    'discoveryCategory': ?discoveryCategory,
    'year': ?year,
    'season': ?season,
    'coverUrl': ?coverUrl,
    'filterJson': filterJson,
    'startAfterEpisode': ?startAfterEpisode,
    'subtitlePolicy': subtitlePolicy,
  };
}

/// 订阅 id 的唯一判据（三个宿主的路径参数与新建请求里客户端给的 `subscriptionId` 都过它）：
/// 不能为空、不能带 `/` 或 `..`——id 会进日志、拼进路径，宿主之间对它的口径必须一致。
/// 不合格抛 [FormatException]（各宿主回 400）。
String validateHostSubscriptionId(String id) {
  if (id.trim().isEmpty) {
    throw const FormatException('subscriptionId must not be empty');
  }
  if (id.contains('/') || id.contains('..')) {
    throw const FormatException('subscriptionId must not contain "/" or ".."');
  }
  return id;
}

/// host 拒绝请求的结构化原因（客户端按 `reason` 分流：`provider_unavailable` 给
/// 「host 上没有这个索引器」文案并附 `available`）。
class HostSubscriptionRejected implements Exception {
  const HostSubscriptionRejected(this.status, this.reason, this.message);
  final int status;
  final String reason;
  final String message;

  @override
  String toString() => '$reason: $message';
}

/// 订阅来源的显示面：新建表单的来源下拉（显示名，不暴露 BT 站接口格式）与列表里每条
/// 订阅的来源显示名。下拉值经 [resolve] 换回持久化 provider id。
class SubscriptionProviderCatalog {
  const SubscriptionProviderCatalog({
    required this.options,
    required String? Function(String persisted) labelOf,
    required String Function(String value) resolve,
  }) : _labelOf = labelOf,
       _resolve = resolve;

  /// 下拉项（`{value, label}`）。
  final List<Map<String, String>> options;

  final String? Function(String persisted) _labelOf;
  final String Function(String value) _resolve;

  /// 持久化 provider id 的显示名；null = 这台 host 上已没有可用的对应来源。
  String? labelOf(String persisted) => _labelOf(persisted);

  /// 下拉值（或直接给的持久化 provider id）→ 持久化 provider id。认不出的下拉值抛
  /// [FormatException]。
  String resolve(String value) => _resolve(value);
}

/// host 侧实现（无头服务端与 app 当 host 都是 `PipelineSubscriptionHost`）。三个挂载面
/// （互联、服务端 admin、app 控制通道）经 `buildSubscriptionOps` 调同一个对象。
abstract interface class HostSubscriptionHost {
  /// 能力位：`{supported, providers: [ids], backend}`；未接线/无下载后端 → supported=false。
  Future<Map<String, Object?>> capability();

  Future<List<VideoDownloadSubscriptionRow>> list();

  /// 每条订阅的 item 状态计数（`{subscriptionId: {status: count}}`）。
  Future<Map<String, Map<String, int>>> itemCounts();

  /// 传入固定的宿主，读取、校验与写入在同一数据库事务内完成。涉及下载管线
  /// 的副作用延至提交后，失败回滚时不派发。
  Future<T> atomicWrite<T>(Future<T> Function(HostSubscriptionHost host) write);

  /// 可撤销新建必须用 [insertOnly]，不能把同一稳定 id 的旧行当作新建撤销。
  Future<VideoDownloadSubscriptionRow> create(
    HostSubscriptionCreateRequest request, {
    bool insertOnly = false,
  });

  Future<void> setEnabled(String subscriptionId, bool enabled);

  /// [subscriptionId] 为 null = 立刻检查所有到期/全部订阅。
  Future<void> checkNow(String? subscriptionId);

  Future<void> delete(String subscriptionId);

  /// 一条订阅的逐集历史（季 / 集 / 发现时刻序）。未知 id → [HostSubscriptionRejected] 404。
  Future<List<VideoDownloadSubscriptionItemRow>> items(String subscriptionId);

  /// 编辑订阅规则（窄合并，只写 [edit] 里给出的白名单列）。未知 id → 404。
  Future<VideoDownloadSubscriptionRow> update(
    String subscriptionId,
    VideoDownloadSubscriptionRuleEdit edit,
  );

  /// 来源的显示面（现算：索引器改了跟着变）。
  SubscriptionProviderCatalog providerCatalog();

  /// [sourceId] 能不能当订阅的目标库（编辑时改目标库用）。
  Future<bool> acceptsTargetSource(int sourceId);
}

/// 编辑订阅的白名单列（[HostSubscriptionHost.update]）。每列 `absent` = 不动；
/// 构造时校验取值，非法直接抛 [FormatException]。
class VideoDownloadSubscriptionRuleEdit {
  VideoDownloadSubscriptionRuleEdit({
    this.searchQuery = const Value<String>.absent(),
    this.startAfterEpisode = const Value<int?>.absent(),
    this.subtitlePolicy = const Value<String>.absent(),
    this.targetSourceId = const Value<int?>.absent(),
    this.filterJson = const Value<String>.absent(),
  }) {
    if (searchQuery.present && searchQuery.value.trim().isEmpty) {
      throw const FormatException('searchQuery must not be empty');
    }
    final int? start = startAfterEpisode.present
        ? startAfterEpisode.value
        : null;
    if (start != null && start < 0) {
      throw const FormatException('startAfterEpisode must be >= 0');
    }
    if (subtitlePolicy.present &&
        !kVideoDownloadSubscriptionSubtitlePolicies.contains(
          subtitlePolicy.value,
        )) {
      throw const FormatException(
        'subtitlePolicy must be none / bestEffort / required',
      );
    }
    if (filterJson.present && jsonDecode(filterJson.value) is! Map) {
      throw const FormatException('filterJson must be a JSON object');
    }
  }

  final Value<String> searchQuery;
  final Value<int?> startAfterEpisode;
  final Value<String> subtitlePolicy;
  final Value<int?> targetSourceId;
  final Value<String> filterJson;

  bool get isEmpty =>
      !searchQuery.present &&
      !startAfterEpisode.present &&
      !subtitlePolicy.present &&
      !targetSourceId.present &&
      !filterJson.present;
}

/// 订阅字幕策略的合法取值（与表列 / 创建请求同一组）。
const Set<String> kVideoDownloadSubscriptionSubtitlePolicies = <String>{
  'none',
  'bestEffort',
  'required',
};

/// wire 编码（客户端 `HostSubscription.fromJson` 的镜像；只挑 UI 要的列，
/// 后端四元组不出 wire——它是 host 内部事）。
Map<String, Object?> videoDownloadSubscriptionToWire(
  VideoDownloadSubscriptionRow row, {
  Map<String, int>? itemCounts,
}) => <String, Object?>{
  'subscriptionId': row.subscriptionId,
  'title': row.title,
  'searchQuery': row.searchQuery,
  'mediaKind': row.mediaKind,
  'mode': row.mode,
  'resourceProvider': row.resourceProvider,
  'metadataProvider': row.metadataProvider,
  'externalId': row.externalId,
  'discoveryCategory': row.discoveryCategory,
  'year': row.year,
  'season': row.season,
  'coverUrl': row.coverUrl,
  'startAfterEpisode': row.startAfterEpisode,
  'subtitlePolicy': row.subtitlePolicy,
  'enabled': row.enabled,
  'nextCheckAt': row.nextCheckAt,
  'lastCheckedAt': row.lastCheckedAt,
  'lastMatchedAt': row.lastMatchedAt,
  'fulfilledAt': row.fulfilledAt,
  'retryCount': row.retryCount,
  'lastError': row.lastError,
  'createdAt': row.createdAt,
  'updatedAt': row.updatedAt,
  if (itemCounts != null) 'itemCounts': itemCounts,
};

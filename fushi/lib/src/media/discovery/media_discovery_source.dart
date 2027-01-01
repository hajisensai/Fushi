/// 发现源契约：一个源 = 一个本类实现（nyaa / AList 站 / Mihon 适配…）。
///
/// 加源零框架改动：实现本类 + 在组装点注册进 `MediaDiscoveryService` 即可。
/// 失败语义沿用全仓统一的 `ProviderBatchResult` / `ExternalProviderFailure`
/// （脱敏、部分成功），与视频发现/资源 provider 同一套，不再发明新错误形状。
library;

import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/external_provider.dart';

/// 源在服务端支持的一档质量过滤（发现页「⋯」列出）。
class DiscoveryQualityFilter {
  const DiscoveryQualityFilter({required this.index, required this.label});

  /// 选中时持久化的档位（`discoveryNyaaQualityFilter`）。
  final int index;

  /// 菜单文案（已本地化）。
  final String label;
}

/// 种子里挑不出要的那个文件（合集种子只下其中一卷时）。
class DiscoveryTorrentSelectionException extends FormatException {
  const DiscoveryTorrentSelectionException(super.message);
}

abstract class MediaDiscoverySource {
  const MediaDiscoverySource();

  /// 稳定 id（持久化「默认源选择」「源开关」偏好用；改名即断档，别改）。
  String get id;

  /// UI 展示名（源站名，不走 i18n——站名没有译名）。
  String get displayName;

  /// 聚合展示顺序：小者靠前。
  int get priority;

  /// 本源是否由**用户自配**（地址/账号来自偏好，条目自带 `enabled` 开关）。
  ///
  /// 登记进注册表的源都是 true（安装包不带内置源）；停用的条目不登记。
  bool get isUserConfigured => false;

  DiscoveryCapabilities get capabilities;

  /// 服务端质量过滤的各档（第一档 = 默认）；空 = 本源不支持。
  List<DiscoveryQualityFilter> get qualityFilters =>
      const <DiscoveryQualityFilter>[];

  /// 浏览本源的 [kinds] 时，用户需要知道的一句话限制（已本地化，列表上方弱化显示）；
  /// null = 没有。
  String? hintFor(Iterable<DiscoveryMediaKind> kinds) => null;

  /// 关键词搜索。[DiscoveryCapabilities.supportsSearch] 为 false 的源不会被调到。
  Future<ProviderBatchResult<DiscoveryResultPage>> search(
    DiscoveryRequest request,
  );

  /// 目录浏览（[DiscoveryRequest.path] null = 根）。默认不支持；目录型源
  /// （AList）覆写。声明了 [DiscoveryCapabilities.supportsBrowse] 却不覆写
  /// 本方法属于实现 bug，返回的 unsupported 失败会直接亮在源徽标上。
  Future<ProviderBatchResult<DiscoveryResultPage>> browse(
    DiscoveryRequest request,
  ) async {
    return ProviderBatchResult<DiscoveryResultPage>.failure(
      ExternalProviderFailure(
        providerId: id,
        operation: 'browse',
        kind: ExternalProviderFailureKind.unsupported,
        message: 'source does not support directory browse',
      ),
    );
  }

  /// 下载前把条目物化成可执行 payload。默认直接返回列表阶段随条目带的
  /// payload；直链带临期签名、列表阶段给不出 URL 的源（AList `/api/fs/get`）
  /// 覆写本方法在**下载时**取直链——晚 resolve 是刻意的：早取的签名等到
  /// 用户点下载时可能已过期。
  Future<DiscoveryPayload> resolvePayload(DiscoveryResourceItem item) async {
    final DiscoveryPayload? payload = item.payload;
    if (payload == null) {
      throw ExternalProviderFailure(
        providerId: id,
        operation: 'resolvePayload',
        kind: ExternalProviderFailureKind.unsupported,
        message: 'item carries no payload and source does not resolve lazily',
      );
    }
    return payload;
  }

  /// [item] 能不能不下载就在线播放（行尾给「在线播放」，由 `DiscoveryHost.streamAudiobook`
  /// 建书）。默认不能。
  bool canStream(DiscoveryResourceItem item) => false;

  /// 释放源持有的连接资源。幂等；服务关闭时统一调。
  void close() {}
}

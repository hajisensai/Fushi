/// 在线源的三个内容域，以及「这一域在本机能不能用」的唯一组合门。
///
/// 在线源能不能用要同时过两道门：
/// - **合规门**（[StoreRestrictedCapability]）：iOS 商店构建不带在线源宿主；
/// - **宿主平台门**：Mihon / Aniyomi 要有 Mihon 运行时（Android 原生 / 桌面 sidecar），
///   LNReader 要有 headless WebView。
///
/// 2026-12（架构重构 M3，审计 online-gate-two-axes）之前这两道门由每个消费端自己拼：
/// 视频、小说各有一个组合函数，漫画没有，各入口有的只问合规、有的只问平台——新入口
/// 只问其一照样能编过，失败是静默的。现在组合只写在 [OnlineSourceKind.availability]，
/// 消费端只问它（或 [OnlineSourceKind.isAvailable]）；`lib/src` 里在宿主内部与
/// 装配处之外直接引用平台门（含 `MihonRuntimeFactory.usesDesktopSidecar`）由守卫
/// `test/build/online_source_gate_guard_test.dart` 拦下。
///
/// 同一个枚举也是 AI 操作目录 `--kind manga|anime|novel` 与「浏览」模块的域：原先
/// `OnlineCtlKind`（ops）与 `OnlineSourcesDomain`（浏览页）是同一概念的两份枚举。
/// [name] 是 ops 对外的 `kind` 字段值，**不可改名**。
/// [MihonMediaKind] 仍是 Mihon 宿主内部的持久化枚举（`manga_extension*.media_kind`
/// 列，冻结），由 [mihonKind] 映射。
library;

import 'dart:io' show Platform;

import 'package:fushi/src/media/online/host/mihon_media_kind.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/restricted/mihon_feature.dart';

/// 一个在线源域在本机的可用性。
enum OnlineSourceAvailability {
  /// 合规门与宿主平台门都过。
  available,

  /// 本平台构建按商店合规不带这一域的在线源宿主（iOS）。ops 报 `rejected`。
  storeRestricted,

  /// 合规上允许，但本平台没有这一域的宿主运行时。ops 报 `unsupported`。
  noHost,
}

/// 有在线源的三个内容域。游戏没有扩展系统，不在此列。
///
/// 值的顺序就是「浏览」模块域选择条的顺序。
enum OnlineSourceKind {
  /// LNReader 小说插件。
  novel(
    capability: StoreRestrictedCapability.onlineNovelSource,
    module: ModuleId.books,
    hostName: 'LNReader 插件运行时',
    complianceName: '在线小说源',
    hasHostlessSources: false,
  ),

  /// Mihon 漫画扩展。
  manga(
    capability: StoreRestrictedCapability.onlineMangaSource,
    module: ModuleId.manga,
    hostName: 'Mihon 扩展宿主',
    complianceName: '在线漫画源',
    // 内置的 mokuro.moe 是个网站、不需要扩展宿主：没有 Mihon 宿主的平台（Linux 无
    // JRE 时也一样走这条）漫画域照样出现，扩展相关的节自己换成「本平台不可用」。
    hasHostlessSources: true,
  ),

  /// Aniyomi 视频扩展（与漫画共用 Mihon 运行时）。
  anime(
    capability: StoreRestrictedCapability.onlineVideoSource,
    module: ModuleId.video,
    hostName: 'Aniyomi 扩展宿主',
    complianceName: '在线视频源',
    hasHostlessSources: false,
  );

  const OnlineSourceKind({
    required this.capability,
    required this.module,
    required this.hostName,
    required this.complianceName,
    required this.hasHostlessSources,
  });

  /// 这一域对应的合规能力。
  final StoreRestrictedCapability capability;

  /// 所属功能模块：关掉库模块，它的在线来源一并不出。
  final ModuleId module;

  /// 宿主运行时的名字（ops 报「本平台没有 X」用）。
  final String hostName;

  /// 合规能力的名字（ops 报「本平台构建不提供 X（商店合规）」用）。
  final String complianceName;

  /// 这一域有不需要宿主运行时的内置来源（漫画的 mokuro.moe）。
  final bool hasHostlessSources;

  /// Mihon 宿主内部的生态（持久化 `media_kind`）；小说不走 Mihon，为 null。
  MihonMediaKind? get mihonKind => switch (this) {
    OnlineSourceKind.novel => null,
    OnlineSourceKind.manga => MihonMediaKind.manga,
    OnlineSourceKind.anime => MihonMediaKind.anime,
  };

  /// Mihon 生态 → 内容域。
  static OnlineSourceKind ofMihon(MihonMediaKind kind) => switch (kind) {
    MihonMediaKind.manga => OnlineSourceKind.manga,
    MihonMediaKind.anime => OnlineSourceKind.anime,
  };

  /// 合规门 × 宿主平台门。唯一组合处。
  OnlineSourceAvailability get availability {
    if (!capability.isAvailable) {
      return OnlineSourceAvailability.storeRestricted;
    }
    final bool hostSupported = switch (this) {
      OnlineSourceKind.novel => _lnReaderRuntimeSupported,
      OnlineSourceKind.manga ||
      OnlineSourceKind.anime => mihonFeature.orNull?.hostSupported ?? false,
    };
    return hostSupported
        ? OnlineSourceAvailability.available
        : OnlineSourceAvailability.noHost;
  }

  /// 这一域的在线源宿主在本机可用（两道门都过）。读 `OnlineSourcesHost.mihonManager` /
  /// `animeMihonManager` / `novelSourceHost` 前必须先过它：没有宿主的平台上
  /// 这些 getter 直接抛。
  bool get isAvailable => availability == OnlineSourceAvailability.available;

  /// 「浏览」模块与库页的来源 / 扩展子标签里这一域该不该出现：宿主可用，或合规上
  /// 允许且有不需要宿主的内置来源（[hasHostlessSources]）。
  bool get isDomainAvailable => switch (availability) {
    OnlineSourceAvailability.available => true,
    OnlineSourceAvailability.noHost => hasHostlessSources,
    OnlineSourceAvailability.storeRestricted => false,
  };
}

/// LNReader 插件的运行时平台门：插件跑在 headless WebView 里。
///
/// Linux 走 vendored 的 WPE WebKit 后端（`packages/flutter_inappwebview_linux`，
/// 含 `HeadlessInAppWebView`）。WPE 是发行版运行时可选依赖：目标机没装、或不允许
/// 非特权 user namespace 时，宿主启动抛 `LinuxWebViewUnavailableException`（带
/// 「缺什么、装什么」），经浏览页的错误态展示给用户，而不是把整个入口藏掉——
/// 这个门是同步的，问不到运行时加载结果。
bool get _lnReaderRuntimeSupported =>
    Platform.isAndroid ||
    Platform.isWindows ||
    Platform.isMacOS ||
    Platform.isLinux;

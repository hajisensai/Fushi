/// 在线源宿主的扩展生态契约：仓库 / 目录 / 已装扩展 / 安装 / 更新（M1，
/// online-host-twin-stacks）。
///
/// 漫画 / 视频（Mihon，`MihonManager(kind)`）与小说（LNReader，`LnReaderManager`）
/// 以前各有一套 Manager API、扩展页、已装源段和更新探针，UI 直接依赖具体
/// Manager，于是 URL 归一化、镜像回退、错误态、乐观排序、更新提醒这些修复总是
/// 只落在一边。这里把「扩展生态管理」收成一个跨宿主的契约，分三层能力：
///
/// - **通用**（[OnlineSourceHost]）：仓库增改删刷新、目录、已装扩展、启停、
///   卸载、更新判据、批量安装、读失败态。共享 UI（扩展目录 / 仓库页 / 已装源段）、
///   更新探针、ops 只认这一层。
/// - **Mihon 专属**（[VerifiedInstallSourceHost]）：单条安装必须先拿签名信任提案、
///   用户看过指纹再 commit——契约上**没有**直接安装的入口，任何通用代码都绕不过
///   这道确认。
/// - **LNReader 专属**（[DirectInstallSourceHost]）：插件是纯 JS、没有签名，单条
///   安装就是下载落盘。
///
/// 新增一个宿主只需实现其中一个子类型，并在 `AppModel._extensionHostsForUpdateCheck`
/// 登记（带它跑在哪个运行时上，见 `online_host_usage.dart`）。
///
/// **不在本契约里的**：「已装源」这一层（源的启停 / 置顶 / 排序）。Mihon 的源
/// 单位是扩展里的一个源（一个扩展多个源），LNReader 一个插件就是一个源，单位
/// 不同，不能借扩展层的方法；UI 经 `InstalledSourcesSpec` 回调注入，ops 仍按宿主
/// 分支。收成契约第二层见 BUG-5694。
library;

import 'package:flutter/foundation.dart';

import 'package:fushi/src/media/online/host/online_source_attention.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';

/// 一个扩展仓库（宿主无关的只读视图）。
@immutable
class ExtensionStoreEntry {
  const ExtensionStoreEntry({
    required this.indexUrl,
    required this.name,
    this.lastError,
    this.enabled = true,
    this.lastSyncAt,
  });

  /// 仓库索引地址，也是仓库身份。
  final String indexUrl;

  /// 显示名（可能为空，显示时退回地址的 host）。
  final String name;

  /// 最近一次刷新的错误；null = 没出错。
  final String? lastError;

  /// 仓库是否启用（LNReader 仓库没有停用态，恒为 true）。
  final bool enabled;

  /// 最近一次成功同步的时间（毫秒时间戳）；宿主不记录或还没同步过时为 null。
  final int? lastSyncAt;
}

/// 仓库目录里的一个可装扩展。[raw] 是宿主自己的条目对象，宿主专属的 UI
/// （Mihon 的源列表 / 预览）从它取。
@immutable
class ExtensionCatalogEntry<C> {
  const ExtensionCatalogEntry({
    required this.raw,
    required this.id,
    required this.name,
    required this.language,
    required this.version,
    required this.versionKey,
    required this.storeUrl,
    required this.searchTerms,
    this.iconUrl = '',
    this.site = '',
    this.nsfw = false,
    this.downloadCount,
    this.versionCode,
    this.libVersion,
  });

  final C raw;

  /// 扩展身份（Mihon = 包名，LNReader = 插件 id）。
  final String id;
  final String name;

  /// 语言（显示形态，原样保留：LNReader 是「English」「日本語」这类名字，折成
  /// 小写就显示成「english」）。筛选 / 分组一律用 [languageKey]。
  final String language;

  /// 语言的比较键（小写）：仓库里大小写不统一时筛选项不分裂。
  String get languageKey => language.toLowerCase();

  /// 给人看的版本号。
  final String version;

  /// 更新提醒用的稳定版本令牌（Mihon = versionCode，LNReader = 版本号串）：
  /// 进更新中心条目 id，跨版本不可改形。
  final String versionKey;

  /// Mihon 的整数 versionCode；LNReader 没有，为 null。
  final int? versionCode;

  /// 来源仓库的索引地址。
  final String storeUrl;

  /// 搜索可匹配的条目自身字段（名字、id、源名 / 站点…）。**不放**仓库级共享
  /// 字段：同仓库每条都一样，搜一个词整仓命中（BUG-1441）。
  final List<String> searchTerms;
  final String iconUrl;

  /// 主站地址（有就显示 host）。
  final String site;
  final bool nsfw;

  /// 公开下载量；null = 仓库没有公开计数。
  final int? downloadCount;

  /// 扩展所依赖的宿主 API 版本（Mihon 的 extensions-lib 版本）；宿主没有这一
  /// 概念时为 null。
  final String? libVersion;
}

/// 一个已装扩展（宿主无关的只读视图）。
@immutable
class InstalledExtensionEntry<I> {
  const InstalledExtensionEntry({
    required this.raw,
    required this.id,
    required this.name,
    required this.language,
    required this.version,
    required this.enabled,
    required this.searchTerms,
    this.iconUrl = '',
    this.site = '',
    this.storeUrl,
    this.libVersion,
  });

  final I raw;
  final String id;
  final String name;

  /// 语言（显示形态），与 [ExtensionCatalogEntry.language] 同一值域。
  final String language;

  /// 语言的比较键（小写），与 [ExtensionCatalogEntry.languageKey] 同一值域。
  String get languageKey => language.toLowerCase();
  final String version;
  final bool enabled;
  final List<String> searchTerms;
  final String iconUrl;
  final String site;

  /// 来源仓库；本地导入的扩展为 null。
  final String? storeUrl;

  /// 与 [ExtensionCatalogEntry.libVersion] 同一值域。
  final String? libVersion;
}

/// 一次批量安装 / 更新的结果。三档互斥，加起来等于试过的条数（被取消时会少——
/// 取消点之后的一条都没试，不算进任何一档）。键都是扩展 id。
@immutable
class ExtensionBulkReport {
  const ExtensionBulkReport({
    required this.installed,
    required this.skipped,
    required this.failed,
    this.failureCodes = const <String, String>{},
  });

  /// 这一轮真正装上（或升级）的扩展 id。
  final List<String> installed;

  /// 跳过的 id：已经装过、不需要更新，或正被另一条流程装着。
  final List<String> skipped;

  /// id → 失败原因。逐条独立，不影响同批其它扩展。
  final Map<String, String> failed;

  /// id → 机读错误码（只有宿主运行时异常有码）。后台自动更新据此判「换了签名」
  /// 这类必须用户亲自处理的失败，不解析人读文本。
  final Map<String, String> failureCodes;

  int get attempted => installed.length + skipped.length + failed.length;
}

/// [OnlineSourceHost.sourceTally]。
typedef OnlineSourceTally = ({int total, int enabled});

/// 扩展正被另一条安装 / 卸载流程占着（[OnlineSourceHost.uninstallExtension]、
/// [DirectInstallSourceHost.install]、[VerifiedInstallSourceHost.prepareStoreInstall]
/// 在入口原子地占用，被占时抛它）。ops 映射成 409，批量安装记进
/// [ExtensionBulkReport.skipped]。
class ExtensionBusyException implements Exception {
  const ExtensionBusyException(this.id);

  /// 被占着的扩展 id。
  final String id;

  @override
  String toString() =>
      'ExtensionBusyException: $id is being installed or uninstalled';
}

/// 批量安装的逐条进度回调。
typedef ExtensionBulkProgress<C> =
    void Function(int done, int total, C current);

/// 在线源宿主的扩展生态契约（通用层）。见库注释。
sealed class OnlineSourceHost<C, I> implements Listenable {
  /// 这个宿主的扩展新版投递到哪个更新中心域。
  UpdateFeedKind get updateFeedKind;

  /// 完整就绪（幂等）：本地状态 + 第一轮仓库刷新（是否刷新由宿主的构造参数定，
  /// 单测构造的宿主不碰外网）。由宿主的持有者（`AppModel`）发起，共用 UI 不调它。
  Future<void> initialise();

  /// 只等本地状态（仓库 / 已装列表读出来），不发网络请求。共用扩展段与已装源
  /// 列表在 `initState`（构建期）里调它，据此从骨架切到真实内容，所以实现**不得**
  /// 在调用的同步段里通知监听者（否则已建好的祖先在构建期 setState）。失败时
  /// 可能抛（Mihon 读库）或落进 [loadError]（LNReader）。
  Future<void> ensureLocalReady();

  /// 本地状态此刻已经读完（成功，或读失败已落进 [loadError]）。UI 在
  /// `initState` 里据此同步决定要不要画骨架：宿主早就就绪时（再次进页、宿主
  /// 由 `AppModel` 早早建好）不闪一帧骨架，也不依赖一个已完成 future 的回调。
  bool get isLocalReady;

  /// 本地状态没读出来（LNReader 的旧状态导入 / 状态表读取失败等）；null = 正常。非 null
  /// 时仓库 / 已装列表是空占位，UI 必须显示错误态而不是「还没有…」空态。
  Object? get loadError;

  /// 仓库刷新 / 仓库改动进行中。
  bool get loading;

  /// 最近一次宿主操作失败的消息（只记下、不抛给调用方的那类失败，扩展页顶部
  /// 显示）；null = 没有。失败一律直接抛给调用方的宿主恒为 null。
  String? get error;

  List<ExtensionStoreEntry> get extensionStores;

  /// 当前目录（所有仓库合并；不落盘，进程重启后要等刷新）。
  List<ExtensionCatalogEntry<C>> get extensionCatalog;

  List<InstalledExtensionEntry<I>> get installedExtensions;

  /// 已装且来源仓库里版本更高的目录条目（每个扩展至多一条）。角标、「一键更新」、
  /// 更新提醒、ops 共用这一判据。
  List<ExtensionCatalogEntry<C>> get extensionUpdates;

  /// 单条安装 / 升级 [id] 时装目录里的哪一条：同一个扩展出现在多个仓库时由宿主
  /// 定取哪条（Mihon 取 versionCode 最高的，与「有更新」同一口径）。目录里没有
  /// 这个扩展时为 null。
  ExtensionCatalogEntry<C>? installCandidate(String id);

  /// 这个扩展正被某条安装 / 卸载流程占着（UI 据此转圈、禁用按钮）。
  ///
  /// 只用来**显示**。「检查空闲 → 动手」不能拆成两步：中间任何一个 await 都会让
  /// 另一条流程插进来。占用由宿主的安装 / 卸载入口自己原子地拿（[uninstallExtension]、
  /// [DirectInstallSourceHost.install]、[VerifiedInstallSourceHost.prepareStoreInstall]），
  /// 被占时抛 [ExtensionBusyException]；调用方不另外占用。
  bool isExtensionBusy(String id);

  /// 加一个仓库。地址经 `checkExtensionStoreUrl` 归一化与校验；明文 http 必须由
  /// 调用方拿到用户同意后传 [allowInsecure]。
  Future<void> addStore(String url, {bool allowInsecure = false});

  /// 改仓库地址（位置与启用态不变）。
  Future<void> editStore(
    String fromIndexUrl,
    String url, {
    bool allowInsecure = false,
  });

  Future<void> removeStore(String indexUrl);

  Future<void> refreshStores();

  /// 只重新拉 [indexUrl] 这一个仓库；其它仓库的目录原样留着。与 [refreshStores] 共用
  /// 同一条在途刷新，不会并行写。
  Future<void> refreshStore(String indexUrl);

  /// 已装来源的行数与其中开着的（与已装来源列表同一口径：Mihon 把同扩展同名的多个
  /// 语言版本算一个）。没就绪时是 0，先看 [isLocalReady]。
  OnlineSourceTally get sourceTally;

  /// 哪些来源此刻要用户登录 / 过验证，见 [OnlineSourceAttentionBoard]。
  OnlineSourceAttentionBoard get attention;

  Future<void> setExtensionEnabled(I extension, bool enabled);

  /// 卸载。[clearData] 为 true 时连同源的登录态 / 偏好 / 插件存储一起删
  /// （两种宿主同一语义，默认保留）。
  ///
  /// 整个卸载期间占住这个扩展（[isExtensionBusy] 为真）；它已被别的安装 / 卸载
  /// 流程占着时立即抛 [ExtensionBusyException]，什么都不动。
  Future<void> uninstallExtension(I extension, {bool clearData = false});

  /// 逐条装 [targets]（用户已在批量确认框里点过头）。[upgrade] 为 true 时只升级
  /// 已装的；为 false 时只装未装的。每条之前读 [isCancelled]。单条失败只进
  /// [ExtensionBulkReport.failed]。
  Future<ExtensionBulkReport> installMany(
    List<C> targets, {
    required bool upgrade,
    ExtensionBulkProgress<C>? onProgress,
    bool Function()? isCancelled,
  });

  /// 把 [extensionUpdates] 里 id 落在 [only]（null = 全部）中的升级装上：
  /// `installMany(upgrade: true)`。给只拿得到契约视图、拿不到具体条目类型的
  /// 调用方（更新探针、ops）用——它们手里的 `List<C>` 类型参数已经擦成
  /// `Object?`，直接调 [installMany] 会在运行时撞协变检查。
  Future<ExtensionBulkReport> installUpdates({
    Set<String>? only,
    bool Function()? isCancelled,
  });
}

/// [OnlineSourceHost.installUpdates] 的选取（宿主实现共用）。
List<C> extensionUpdateTargets<C, I>(
  OnlineSourceHost<C, I> host,
  Set<String>? only,
) => <C>[
  for (final ExtensionCatalogEntry<C> entry in host.extensionUpdates)
    if (only == null || only.contains(entry.id)) entry.raw,
];

/// 单条安装无需额外确认的宿主（LNReader：纯 JS 插件、没有签名）。
abstract class DirectInstallSourceHost<C, I> extends OnlineSourceHost<C, I> {
  /// 装 / 升级一条。整个安装期间占住这个扩展；已被占着时抛
  /// [ExtensionBusyException]（与 [uninstallExtension] 同一语义）。
  Future<void> install(C entry);
}

/// 签名信任提案里给人 / 给 ops 看的部分（宿主无关）。
abstract interface class VerifiedInstallProposal {
  /// 包里的扩展名。
  String get extensionName;

  /// 包里的版本号（给人看的）。
  String get version;

  /// 签名者证书指纹（SHA-256）。
  String get signerSha256;

  /// 这个签名者此前已被用户信任过。为 false 时 commit 必须显式 `trustSigner`。
  bool get signerTrusted;
}

/// 单条安装必须先经签名信任提案的宿主（Mihon）。
///
/// 安装分两步，中间必须有用户看过指纹的确认：[prepareStoreInstall] 下载并校验，
/// 产出提案 [P]；确认后 [commitInstall]，放弃则 [discardProposal]。契约上没有
/// 一步到位的 `install`，通用代码只能走批量（[installMany]，升级从不顺手信任
/// 新签名）。
///
/// 占用与 [uninstallExtension]、[DirectInstallSourceHost.install] 同一语义，只是
/// 跨两步：[prepareStoreInstall] 在入口原子地占住这个扩展（已被占着时立即抛
/// [ExtensionBusyException]，什么都不下），提案活着期间一直占着（含中间的签名
/// 确认框 / 试用预览），[commitInstall]（无论成败）或 [discardProposal] 释放。
/// 调用方不另外占用。
///
/// 「拿到提案后必须走到 commit 或 discard 之一」不靠调用方自觉：生产代码只经
/// 作用域入口 [withStoreInstallProposal] 拿提案，作用域结束时没结清的提案一律
/// 丢弃（复审：ops 在拿到提案、进入 commit / discard 之前解析参数抛了 400，
/// 提案就一直占着包名，之后对这个扩展的安装 / 卸载全是 409，要重启才恢复）。
/// [prepareStoreInstall] 因此只给作用域与单测用。
abstract class VerifiedInstallSourceHost<
  C,
  I,
  P extends VerifiedInstallProposal
>
    extends OnlineSourceHost<C, I> {
  /// 下载并校验 [entry]，产出提案并占住这个扩展。生产代码改走
  /// [withStoreInstallProposal]。
  @visibleForTesting
  Future<P> prepareStoreInstall(C entry);

  /// 落地提案。无论成败都结清它（释放占用；失败时删掉暂存的包）：失败后提案
  /// 作废，要重试得重新拿提案。
  Future<void> commitInstall(P proposal, {required bool trustSigner});

  /// 放弃一个还没结清的提案（删暂存包、释放占用）；已结清的提案上是空操作。
  Future<void> discardProposal(P proposal);

  /// 提案作用域：[prepareStoreInstall] 拿到提案后交给 [body]（看指纹、确认、
  /// [commitInstall]……），[body] 结束（返回或抛出）时提案若还没结清就
  /// [discardProposal]。准备阶段抛出（含扩展正被占着的 [ExtensionBusyException]）
  /// 时 [body] 不会被调用。宿主混入 [VerifiedInstallProposalScope] 取得唯一实现，
  /// 不各写一份。
  Future<R> withStoreInstallProposal<R>(
    C entry,
    Future<R> Function(P proposal) body,
  );
}

/// [VerifiedInstallSourceHost.withStoreInstallProposal] 的唯一实现。宿主以
/// `implements VerifiedInstallSourceHost` 接契约（它们另有父类），拿不到抽象类
/// 里的具体方法，于是放进混入。
mixin VerifiedInstallProposalScope<C, P extends VerifiedInstallProposal> {
  /// 见 [VerifiedInstallSourceHost.prepareStoreInstall]：生产代码只经
  /// [withStoreInstallProposal] 拿提案（同库内的作用域调用不受此标注限制）。
  @visibleForTesting
  Future<P> prepareStoreInstall(C entry);

  Future<void> discardProposal(P proposal);

  Future<R> withStoreInstallProposal<R>(
    C entry,
    Future<R> Function(P proposal) body,
  ) => settleInstallProposal(prepareStoreInstall(entry), body, discardProposal);
}

/// 提案作用域的实现（[VerifiedInstallSourceHost.withStoreInstallProposal] 与宿主
/// 自己的其它提案来源共用）：等 [prepared] 拿到提案，交给 [body]，结束时
/// [discard]（对已结清的提案是空操作）。[body] 抛出时丢弃失败不盖住原始错误：
/// 暂存包删不掉只是留个残骸，宿主下次启动会清。
Future<R> settleInstallProposal<P, R>(
  Future<P> prepared,
  Future<R> Function(P proposal) body,
  Future<void> Function(P proposal) discard,
) async {
  final P proposal = await prepared;
  final R result;
  try {
    result = await body(proposal);
  } catch (_) {
    try {
      await discard(proposal);
    } on Object {
      // 见上：原始错误优先。
    }
    rethrow;
  }
  await discard(proposal);
  return result;
}

/// 把宿主自己的列表映射成契约视图并按源列表身份缓存：源列表不变（同一个
/// List 实例）时不重建，UI 每帧取也不分配。
class HostViewCache<S, V> {
  HostViewCache(this._map);

  final List<V> Function(List<S> source) _map;
  List<S>? _source;
  List<V> _view = const <Never>[];

  List<V> of(List<S> source) {
    if (identical(source, _source)) return _view;
    _source = source;
    return _view = List<V>.unmodifiable(_map(source));
  }
}

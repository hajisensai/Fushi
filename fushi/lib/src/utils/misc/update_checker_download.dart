part of 'update_transfer.dart';

/// 单个候选 URL 的尝试超时。`HttpClient.connectionTimeout` 只管「建立 TCP 连接」
/// 那一跳；某个镜像 TCP 连上却挂起不返回时，需要这个整体超时把它判死、回退到下一个，
/// 否则一个坏镜像就能拖垮整轮检查（BUG-277）。
/// TODO-808：从 15s 压到 8s——死镜像「连上即挂、不返 body」更快判死，串行回退更快；
/// 首字节已由 [_kFirstByteTimeout]（5s）单独快判，8s 仍足够喂活但慢的源。
const Duration kUpdatePerAttemptTimeout = Duration(seconds: 8);
const Duration _kDownloadDiagnosticsInterval = Duration(milliseconds: 500);

/// 多线程分片下载默认并发连接数（TODO-596）。clamp 1..[_kMaxDownloadConnections]。
/// 8 条、切 16 片是用户 2027-01-01 定的。来源因并发限流（429）时那一片排回队尾退避
/// 重试，不会拖垮整包（见 [SegmentedDownloader]）。硬编码，不暴露设置。
const int _kDefaultDownloadConnections =
    SegmentedDownloader.kDefaultDownloadConcurrency;

/// 每条连接平均分到几片：8 条连接切 16 片，先下完的接着领，不在末尾退成一条慢连接。
const int _kDefaultPartsPerConnection = 2;

/// 单个分片的最小字节数（默认 4 MiB）。文件 < 2*minSegment 时多线程无收益、反而多付
/// 握手开销，门控退化单连接（见 [DownloadPlan.forConnections]）。
const int _kDefaultMinSegmentBytes = DownloadPlan.kDefaultMinPartBytes;

/// 单个分片最终下载失败前的有界重试次数（指数退避）。耗尽仍失败 → orchestrator 抛出，
/// 由 [_downloadUpdateAssetUncoalesced] 整体退回单流逐源（绝不半成品 promote）。
const int _kSegmentMaxAttempts = 3;

/// 打开一次下载请求。与通用下载引擎同形（[ResumableDownloadOpen]），单流 / 分片两条
/// 路共用同一个注入点与测试替身。
typedef UpdateDownloadOpen = ResumableDownloadOpen;

/// 一次下载请求的响应（通用下载引擎的响应类型）。
typedef UpdateDownloadResponse = ResumableDownloadResponse;

typedef UpdateDownloadSourceFailure =
    void Function(String url, Object error, StackTrace stack);

typedef UpdateDownloadDiagnosticsCallback =
    void Function(UpdateDownloadDiagnostics diagnostics);

class UpdateDownloadDiagnostics {
  const UpdateDownloadDiagnostics({
    required this.sourceUrl,
    required this.sourceHost,
    required this.receivedBytes,
    required this.totalBytes,
    required this.bytesPerSecond,
    required this.resumeOutcome,
  });

  final String sourceUrl;
  final String sourceHost;
  final int receivedBytes;
  final int? totalBytes;
  final double? bytesPerSecond;

  /// 本次下载相对已有 `.part` 断点的处置。[DownloadResumeOutcome.none] 表示
  /// 「没有可报的续传事实」（全新下载 / 首响应未到），UI 据此不渲染续传行。
  final DownloadResumeOutcome resumeOutcome;
}

final Map<String, Future<File>> _activeUpdateDownloads =
    <String, Future<File>>{};
var _downloadStagingCounter = 0;

@visibleForTesting
class UpdateDownloadPaths {
  const UpdateDownloadPaths({
    required this.file,
    required this.partFile,
    required this.metadataFile,
    required this.ownerFile,
    required this.stagingRoot,
  });

  factory UpdateDownloadPaths.forAsset(
    Directory updatesDir,
    UpdateAsset asset,
  ) {
    final String fallbackName = _fileNameFromUrl(asset.url);
    final String name = safeUpdateAssetFileName(
      asset.name.isNotEmpty ? asset.name : fallbackName,
    );
    return UpdateDownloadPaths(
      file: File('${updatesDir.path}${Platform.pathSeparator}$name'),
      partFile: File('${updatesDir.path}${Platform.pathSeparator}$name.part'),
      metadataFile: File(
        '${updatesDir.path}${Platform.pathSeparator}$name.meta.json',
      ),
      ownerFile: File(
        '${updatesDir.path}${Platform.pathSeparator}$name.owner.json',
      ),
      stagingRoot: Directory(
        '${updatesDir.path}${Platform.pathSeparator}.$name.staging',
      ),
    );
  }

  final File file;
  final File partFile;
  final File metadataFile;
  final File ownerFile;
  final Directory stagingRoot;
}

class _UpdateDownloadStagingPaths {
  const _UpdateDownloadStagingPaths({
    required this.directory,
    required this.file,
    required this.partFile,
    required this.metadataFile,
  });

  final Directory directory;
  final File file;
  final File partFile;
  final File metadataFile;
}

/// 更新资产落盘名：取叶子名 → [safeWindowsFileName]（G1 收敛；GitHub 资产名本就
/// 不含非法字符，现实输入下与旧手写版逐字节一致）→ 折叠连续 `-` → 去首尾 `.`/空格。
@visibleForTesting
String safeUpdateAssetFileName(String name) {
  final String leaf = name.replaceAll(r'\', '/').split('/').last.trim();
  final String sanitized = safeWindowsFileName(
    leaf,
  ).replaceAll(RegExp(r'-{2,}'), '-').replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  return sanitized.isEmpty ? 'fushi-update.bin' : sanitized;
}

/// updates 目录下一个待清理判定的条目（纯数据，便于纯函数测试）。
class UpdateDirEntry {
  const UpdateDirEntry({
    required this.name,
    required this.isDirectory,
    required this.modified,
  });

  /// 叶子名（不含目录前缀）。
  final String name;
  final bool isDirectory;
  final DateTime modified;
}

/// 更新下载产生的临时/元数据文件后缀。完整安装包（无这些后缀的普通文件）才是
/// 占空间的大头，旧的需要按 mtime 回收（TODO-1010）。
const List<String> _kUpdateTempFileSuffixes = <String>[
  '.part',
  '.meta.json',
  '.owner.json',
];

bool _isUpdateTempFileName(String name) {
  for (final String suffix in _kUpdateTempFileSuffixes) {
    if (name.endsWith(suffix)) return true;
  }
  return false;
}

/// 纯函数（TODO-1010 / TODO-1149）：给定 updates 目录条目列表，挑出**应删除的旧完整
/// 安装包**与**过期的 `.staging` 下载暂存根目录**。
///
/// 根因：下载完成的安装包（`fushi-x.y.z-windows-setup.exe` / `.apk` / `.AppImage` …）落在
/// updates 目录后，旧版历史只清临时文件（`.part`/`.meta.json`/`.owner.json`），完整
/// 产物**从不回收**，每升级一版就多堆一个几十~几百 MB 的包（TODO-1010）；同理下载
/// promote（[_promoteCompleteDownload]）只删内层 `{id}` 子目录、留下的空
/// `.<安装包名>.staging` 根从不被确定性回收，长期堆几十上百个空目录（TODO-1149，此前
/// 本函数跳过所有目录、内联的空根删除是被吞的 best-effort）。此函数按 mtime 一并挑出
/// 过期的完整安装包 + `.staging` 根，保证不会无限堆积。
///
/// 安全约束：
/// - 普通文件：只回收**不是临时/元数据文件**的项（临时文件由既有清理路径分管）。
/// - 目录：**只**回收名字以 `.staging` 结尾的下载暂存根（按目录自身 mtime，与安装包
///   同策）；其它任何目录一律不碰（绝不误删用户数据）。root mtime 在子目录增删时刷新，
///   活跃下载的根为今日→保留，无活动 >7 天 / promote 后空根→回收。
/// - 排除 [activeAssetFileName]（当前正在下载/即将安装、可复用的包）。
/// - 排除 [handoffInstallerFileName]（Windows 待重启安装的 handoff 安装包）。
/// - 排除 [markerFileName]（handoff 标记 JSON 本身）。
/// - 数量优先（TODO-1149）：安装包按 mtime 降序保留最新 [keepNewestInstallers] 个、
///   `.staging` 根保留最新 [keepNewestStaging] 个；**超出名额的无视 [cutoff] 一并回收**
///   （高频下载 7 天内也不再无界堆积），再叠加早于 [cutoff] 的一并回收。preserved
///   （active/handoff/marker）永不回收，但仍占最新名额（keepNewest 语义"含 handoff"）。
///
/// 返回应删除的叶子名列表（调用方按名字后缀区分：`.staging` 递归删目录，其余删文件），
/// 保持确定性顺序。
List<String> selectStaleUpdateArtifacts({
  required List<UpdateDirEntry> entries,
  required DateTime cutoff,
  int keepNewestInstallers = 2,
  int keepNewestStaging = 1,
  String? activeAssetFileName,
  String? handoffInstallerFileName,
  String markerFileName = 'update-handoff.json',
}) {
  final Set<String> preserved = <String>{
    markerFileName,
    if (activeAssetFileName != null && activeAssetFileName.isNotEmpty)
      activeAssetFileName,
    if (handoffInstallerFileName != null && handoffInstallerFileName.isNotEmpty)
      handoffInstallerFileName,
  };
  // 分两类分别回收（TODO-1149）：完整安装包（普通文件、非临时/元数据）与 `.staging`
  // 下载暂存根（目录）。各按自身 mtime 降序 + 各自的保留名额封顶，互不干扰——其它任何
  // 目录一律不碰（绝不误删用户数据）。
  final List<UpdateDirEntry> installers = <UpdateDirEntry>[];
  final List<UpdateDirEntry> stagingDirs = <UpdateDirEntry>[];
  for (final UpdateDirEntry entry in entries) {
    if (entry.isDirectory) {
      if (entry.name.endsWith('.staging')) stagingDirs.add(entry);
      continue;
    }
    if (_isUpdateTempFileName(entry.name)) continue;
    installers.add(entry);
  }
  final List<String> stale = <String>[];
  _selectStaleByCountAndAge(
    candidates: installers,
    keepNewest: keepNewestInstallers,
    cutoff: cutoff,
    preserved: preserved,
    out: stale,
  );
  _selectStaleByCountAndAge(
    candidates: stagingDirs,
    keepNewest: keepNewestStaging,
    cutoff: cutoff,
    preserved: preserved,
    out: stale,
  );
  return stale;
}

/// **纯函数（TODO-1149）**：一类候选（安装包或 `.staging` 根）的「数量 + 时间」回收选择。
///
/// 把 [candidates] 按 mtime 降序（同刻用名字兜底，保证确定性、不依赖 listSync 顺序），
/// 保留最新 [keepNewest] 个；其余**超出名额的无视 [cutoff] 一并回收**（高频下载 7 天内
/// 也不再无界堆积），再叠加早于 [cutoff] 的一并回收。[preserved] 里的项永不回收，但仍
/// 占据最新名额，使 keepNewest 的语义「含 handoff 待装 / 当前活跃包」。回收项追加进 [out]。
void _selectStaleByCountAndAge({
  required List<UpdateDirEntry> candidates,
  required int keepNewest,
  required DateTime cutoff,
  required Set<String> preserved,
  required List<String> out,
}) {
  final List<UpdateDirEntry> sorted = <UpdateDirEntry>[...candidates];
  sorted.sort((UpdateDirEntry a, UpdateDirEntry b) {
    final int byTime = b.modified.compareTo(a.modified);
    return byTime != 0 ? byTime : a.name.compareTo(b.name);
  });
  final int keep = keepNewest < 0 ? 0 : keepNewest;
  for (int i = 0; i < sorted.length; i++) {
    final UpdateDirEntry entry = sorted[i];
    if (preserved.contains(entry.name)) continue;
    final bool beyondKeep = i >= keep;
    final bool tooOld = entry.modified.isBefore(cutoff);
    if (beyondKeep || tooOld) out.add(entry.name);
  }
}

/// **纯函数（TODO-1089）**：Windows 更新握手确认「已成功安装到目标版本」后，挑出应
/// **立即回收**的那一个安装包路径。
///
/// 根因：旧逻辑安装成功只删 `update-handoff.json` 标记，被它安装的 setup.exe 从不在
/// 安装成功那一刻回收——只能等 [selectStaleUpdateArtifacts] 的 7 天 GC 兜底，而那个 GC
/// 又只在下一次「更新检查」触发时才跑（关闭自动检查 / `neverRemind` 短路时永不跑），
/// 于是用户升级后 `updates` 目录里那个几百 MB 的安装包一直残留（BUG-517）。安装成功是
/// 该安装包生命周期的确定终点，此刻就是删它最正确的时机，不该拖到 GC。
///
/// 安全约束（消除误删风险）：
/// - [installed] 必须为 true（仅安装成功分支删；失败/未完成保留供重试与诊断）。
/// - [installerPath] 非空。
/// - 归一化后该文件必须位于 [updatesDirPath] 之下且是**直属文件**——绝不删 updates 目录
///   之外或更深子目录里的任意路径（安装包本就落在 updates 根，越界即视为不可信记录，
///   保守不删）。
///
/// 返回可安全删除的**绝对安装包路径**；任一约束不满足返回 null（调用方据此跳过删除）。
String? installerToDeleteAfterSuccessfulHandoff({
  required bool installed,
  required String? installerPath,
  required String updatesDirPath,
}) {
  if (!installed) return null;
  if (installerPath == null || installerPath.isEmpty) return null;
  final String installer = _normalizeUpdatePathForCompare(installerPath);
  final String root = _normalizeUpdatePathForCompare(updatesDirPath);
  if (root.isEmpty) return null;
  final String rootWithSep = '$root/';
  if (!installer.startsWith(rootWithSep)) return null;
  // installer 位于 updates 根目录，还需确保它是「直属文件」而非更深子目录里的东西——
  // 安装包由 [UpdateDownloadPaths.forAsset] 落在 updates 根，深层路径不是它的产物。
  final String relative = installer.substring(rootWithSep.length);
  if (relative.isEmpty || relative.contains('/')) return null;
  return installerPath;
}

/// **纯函数（TODO-1149）**：Windows 更新握手确认「已成功安装」后，挑出应**立即回收**的
/// 那个下载 `.staging` 暂存根目录路径（与 [installerToDeleteAfterSuccessfulHandoff] 的
/// 安装包回收配套）。
///
/// 根因：下载完成 promote（[_promoteCompleteDownload]）只删内层 `{id}` 子目录，留下空的
/// `.<安装包名>.staging` 根；handoff 成功旧逻辑只删安装包 .exe（TODO-1089），这个空根靠
/// 7 天 GC 兜底，而 GC 只在检查更新 / 启动 reconcile 才跑——于是每装一版就残留一个空
/// `.staging` 根，长期堆几十上百个（updates 目录实况）。安装成功是该下载暂存的确定终点，
/// 此刻连它一起清最正确。
///
/// 安全约束（同 [installerToDeleteAfterSuccessfulHandoff]，消除误删风险）：
/// - [installed] 必须为 true；[installerPath] 非空。
/// - 安装包必须是 [updatesDirPath] 下的**直属文件**（越界 / 更深子目录 → 不可信 → 返 null）。
/// - 返回的 staging 根按 [UpdateDownloadPaths.forAsset] 命名规则由安装包叶子名重建
///   （`.<叶子名>.staging`，恒为 updates 根直属、恒以 `.staging` 结尾），保留原始路径
///   大小写；调用方据此递归删除该目录。
///
/// 任一约束不满足返回 null（调用方跳过）。
String? stagingDirToDeleteAfterSuccessfulHandoff({
  required bool installed,
  required String? installerPath,
  required String updatesDirPath,
}) {
  if (!installed) return null;
  if (installerPath == null || installerPath.isEmpty) return null;
  final String installer = _normalizeUpdatePathForCompare(installerPath);
  final String root = _normalizeUpdatePathForCompare(updatesDirPath);
  if (root.isEmpty) return null;
  final String rootWithSep = '$root/';
  if (!installer.startsWith(rootWithSep)) return null;
  final String relative = installer.substring(rootWithSep.length);
  if (relative.isEmpty || relative.contains('/')) return null;
  // 安装包是 updates 根直属文件；其下载暂存根是同级 `.<叶子名>.staging`。用原始入参重建
  // 以保留真实磁盘大小写（leaf 已由上面的越界守卫保证不含分隔符，无法穿越目录）。
  final String leaf = installerPath.replaceAll(r'\', '/').split('/').last;
  if (leaf.isEmpty) return null;
  final String base = _stripTrailingPathSeparators(updatesDirPath);
  return '$base${Platform.pathSeparator}.$leaf.staging';
}

/// 去掉路径尾部的所有分隔符（`/` 与 `\`，用 codeUnit 判定：0x2F=`/`，0x5C=`\`），
/// 规避字面反斜杠在正则/字符串里的转义歧义。
String _stripTrailingPathSeparators(String path) {
  var end = path.length;
  while (end > 0) {
    final int code = path.codeUnitAt(end - 1);
    if (code == 0x2F || code == 0x5C) {
      end--;
    } else {
      break;
    }
  }
  return path.substring(0, end);
}

/// 归一化路径用于「是否在 updates 目录下」的前缀比较：反斜杠转正斜杠、去尾部斜杠，
/// Windows 大小写不敏感故统一小写（其余平台保持原样，避免破坏区分大小写的文件系统）。
String _normalizeUpdatePathForCompare(String path) {
  final String slashed = path
      .replaceAll(r'\', '/')
      .replaceAll(RegExp(r'/+$'), '');
  return Platform.isWindows ? slashed.toLowerCase() : slashed;
}

/// TODO-1010 fail-safe 决策（纯函数，可测）：当 handoff marker 文件存在但无法解析
/// 出有效记录（JSON 损坏被 `WindowsUpdateHandoff.read` 吞成 null，或读取本身抛错）
/// 时，返回 `true` 表示**本轮跳过完整安装包回收**。
///
/// 根因：marker 存在意味着可能有一个待重启安装的安装包需要被排除，但解析失败让我们
/// 拿不到这份排除名单。若照常清理就会把待装包（mtime>7 天）误删，破坏重启安装握手。
/// 因此宁可保守跳过本轮完整包回收，也不降级成「无保护清理」。
///
/// - marker 不存在（`markerExists=false`）→ 没有需要保护的待装包 → 不跳过（`false`）。
/// - marker 存在且记录已解析（`recordResolved=true`）→ 排除名单可信 → 不跳过（`false`）。
/// - marker 存在但记录未解析（`recordResolved=false`）→ 名单不可信 → 跳过（`true`）。
bool shouldSkipFullPackageCleanup({
  required bool markerExists,
  required bool recordResolved,
}) {
  return markerExists && !recordResolved;
}

Future<File> downloadUpdateAsset({
  required UpdateAsset asset,
  required String version,
  required Directory updatesDir,
  required List<String> candidateUrls,
  required UpdateDownloadOpen openUrl,
  int connectionCount = _kDefaultDownloadConnections,
  int partsPerConnection = _kDefaultPartsPerConnection,
  int minSegmentBytes = _kDefaultMinSegmentBytes,
  String? pinnedCandidateUrl,
  void Function(double value)? onProgress,
  UpdateDownloadDiagnosticsCallback? onDiagnostics,
  UpdateDownloadSourceFailure? onSourceFailure,
  UpdateDownloadCancellation? cancellation,
}) async {
  final String activeKey = _activeDownloadKey(updatesDir, asset, version);
  final Future<File>? activeDownload = _activeUpdateDownloads[activeKey];
  cancellation?.throwIfCancelled();
  if (activeDownload != null) {
    final File completed = await activeDownload;
    cancellation?.throwIfCancelled();
    return completed;
  }

  // BUG-2714：切到后台时 Android 会杀进程，自动更新下到一半就断。下载期间挂
  // 保活前台服务（与互联下载等其它来源经同一个 hub 汇总，互不撤对方的保活）。
  final DownloadKeepAlive keepAlive = downloadKeepAliveHub.lease(
    'update:$activeKey',
  );
  final String keepAliveTitle = t.update_download_notification_title(
    version: version,
  );
  unawaited(
    keepAlive.update(
      title: keepAliveTitle,
      text: t.download_task_status_downloading,
    ),
  );
  void reportProgress(double value) {
    onProgress?.call(value);
    final int percent = (value.clamp(0.0, 1.0) * 100).floor();
    unawaited(
      keepAlive.update(
        title: keepAliveTitle,
        text: '${t.download_task_status_downloading} · $percent%',
        percent: percent,
      ),
    );
  }

  final Future<File> download = _downloadUpdateAssetUncoalesced(
    asset: asset,
    version: version,
    updatesDir: updatesDir,
    candidateUrls: candidateUrls,
    openUrl: openUrl,
    connectionCount: connectionCount,
    partsPerConnection: partsPerConnection,
    minSegmentBytes: minSegmentBytes,
    pinnedCandidateUrl: pinnedCandidateUrl,
    onProgress: reportProgress,
    onDiagnostics: onDiagnostics,
    onSourceFailure: onSourceFailure,
    cancellation: cancellation,
  );
  _activeUpdateDownloads[activeKey] = download;
  try {
    final File downloaded = await download;
    cancellation?.throwIfCancelled();
    // 每条返回路径（复用 / promote / 新下载）都已按 asset.sha256Digest 校验过内容；
    // 把这个发布方公布的哈希登记给安装层（BUG-3567：Windows 提权安装只认它）。第三方镜像
    // 转述的哈希不登记：它和恶意包可以出自同一个镜像，不能当管理员权限的凭据（BUG-6474）。
    final String? publishedDigest = asset.sha256Digest;
    if (publishedDigest != null && asset.metadataTrusted) {
      UpdateDownloadTrust.recordVerified(downloaded, publishedDigest);
    }
    return downloaded;
  } finally {
    unawaited(keepAlive.stop());
    if (identical(_activeUpdateDownloads[activeKey], download)) {
      _activeUpdateDownloads.remove(activeKey);
    }
  }
}

String _activeDownloadKey(
  Directory updatesDir,
  UpdateAsset asset,
  String version,
) => '${updatesDir.absolute.path}|$version|${asset.name}|${asset.url}';

Future<File> _downloadUpdateAssetUncoalesced({
  required UpdateAsset asset,
  required String version,
  required Directory updatesDir,
  required List<String> candidateUrls,
  required UpdateDownloadOpen openUrl,
  required int connectionCount,
  required int partsPerConnection,
  int minSegmentBytes = _kDefaultMinSegmentBytes,
  String? pinnedCandidateUrl,
  void Function(double value)? onProgress,
  UpdateDownloadDiagnosticsCallback? onDiagnostics,
  UpdateDownloadSourceFailure? onSourceFailure,
  UpdateDownloadCancellation? cancellation,
}) async {
  await updatesDir.create(recursive: true);
  final UpdateDownloadPaths paths = UpdateDownloadPaths.forAsset(
    updatesDir,
    asset,
  );
  final _UpdateDownloadMetadata? metadata = await _UpdateDownloadMetadata.read(
    paths.metadataFile,
  );

  if (await _isReusableCompleteDownload(paths.file, asset, version, metadata)) {
    onProgress?.call(1);
    return paths.file;
  }

  if (await paths.file.exists()) {
    await _deleteFile(paths.file);
  }

  if (metadata == null || !metadata.matches(asset, version)) {
    await _deleteFile(paths.partFile);
    await _deleteFile(paths.metadataFile);
  }

  final _UpdateDownloadStagingPaths stagingPaths = await _resolveStagingPaths(
    paths,
    asset,
    version,
  );
  if (metadata != null && metadata.matches(asset, version)) {
    await _seedStagingFromLegacyPart(
      paths,
      stagingPaths,
      asset,
      version,
      metadata,
    );
  }

  final List<UpdateDownloadAttemptFailure> failures =
      <UpdateDownloadAttemptFailure>[];

  // 多连接分片（TODO-596）：全部候选进**同一份**计划，由引擎的选源账本按实测吞吐派片、
  // 某家失败就冷却换家（BUG-5673：不再先赛跑选一家、再单源分片）。偏好档见
  // [_updateSourcePreference]：钉住的来源先用，中转镜像只在首选来源都连不上时才派片。
  // 只在「真会分片」时进：并发 > 1、尺寸切得出多片、没有单流续传残留（续传接着单流
  // 走，换路只会让 If-Range 失配重下）。
  final _UpdateDownloadMetadata? segMetadata =
      await _UpdateDownloadMetadata.read(stagingPaths.metadataFile);
  final File? alreadyComplete = await _promotePartIfComplete(
    paths,
    stagingPaths,
    asset,
    version,
    segMetadata,
  );
  if (alreadyComplete != null) {
    onProgress?.call(1);
    return alreadyComplete;
  }
  final int? knownSize = asset.sizeBytes ?? segMetadata?.sizeBytes;
  final bool sizePermitsSegmentation =
      knownSize == null ||
      DownloadPlan.partCountForConnections(
            totalBytes: knownSize,
            connectionCount: connectionCount,
            partsPerConnection: partsPerConnection,
            minPartBytes: minSegmentBytes,
          ) >
          1;
  // 探针结论同时喂给分片账本与单流退路：探针已经为某个来源白等过一次首字节超时，
  // 分片阶段与单流阶段都不再为它付第二次。
  DownloadSourceProbeReport? probe;
  // 分片进度被作废、改走单流从头下：如实报给界面（「从头重下」），不装作全新下载。
  bool segmentedProgressDiscarded = false;
  if (connectionCount > 1 &&
      sizePermitsSegmentation &&
      await _resumeOffsetForPart(
            stagingPaths.partFile,
            asset,
            version,
            segMetadata,
          ) ==
          0) {
    cancellation?.throwIfCancelled();
    final Map<String, int> sourcePreference = _updateSourcePreference(
      candidateUrls,
      pinnedCandidateUrl: pinnedCandidateUrl,
    );
    await _deleteLegacySegmentFiles(stagingPaths);
    final DownloadSourceProbeReport report = await probeDownloadSources(
      open: openUrl,
      urls: candidateUrls,
      sourcePreference: sourcePreference,
      firstByteTimeout: _dlTimeouts.firstByte,
    );
    probe = report;
    cancellation?.throwIfCancelled();
    try {
      final File? segmented = await _downloadSegmented(
        asset: asset,
        version: version,
        paths: paths,
        stagingPaths: stagingPaths,
        candidateUrls: candidateUrls,
        sourcePreference: sourcePreference,
        probe: report,
        openUrl: openUrl,
        metadata: segMetadata,
        connectionCount: connectionCount,
        partsPerConnection: partsPerConnection,
        minSegmentBytes: minSegmentBytes,
        cancellation: cancellation,
        onProgress: onProgress,
        onDiagnostics: onDiagnostics,
        onProgressDiscarded: () => segmentedProgressDiscarded = true,
      );
      if (segmented != null) return segmented;
      // null = 分不了片（分片半截已丢弃）：落下方单流逐个候选。
    } on UpdateDownloadCancelledException {
      rethrow;
    } on _SegmentedUpdateStalledException catch (stalled) {
      // 网络断了，已下的片留在盘上：报失败，下次从这里续。此时退单流只会把进度清零。
      onSourceFailure?.call(candidateUrls.first, stalled.cause, stalled.stack);
      Error.throwWithStackTrace(stalled.cause, stalled.stack);
    } catch (e, stack) {
      if (cancellation?.isCancelled ?? false) {
        throw const UpdateDownloadCancelledException();
      }
      // 完整性错（大小 / sha256 不符，引擎已删坏档）：记一笔，走单流逐源重下。分片计划
      // 把多家来源的字节拼进同一个文件，认不出是哪家给了坏字节；只有逐源单流能把一个
      // 坏镜像隔离出来，让健康的来源把包下对。
      segmentedProgressDiscarded = true;
      failures.add(
        UpdateDownloadAttemptFailure(
          url: candidateUrls.first,
          error: e,
          stack: stack,
        ),
      );
      onSourceFailure?.call(candidateUrls.first, e, stack);
    }
  }

  // 单流（不支持 Range / 小文件 / 续传 / 分片失败）：按候选序逐个尝试——用户钉住的来源
  // 恒在首位，中转镜像在后（[downloadUrlCandidates] 的序就是偏好序）；探针判为连不上的
  // 挪到最后，不再从它们开始逐个等首字节超时。
  for (final String url
      in probe?.reachableFirst(candidateUrls) ?? candidateUrls) {
    cancellation?.throwIfCancelled();
    try {
      final _UpdateDownloadMetadata? currentMetadata =
          await _UpdateDownloadMetadata.read(stagingPaths.metadataFile);
      final File? promoted = await _promotePartIfComplete(
        paths,
        stagingPaths,
        asset,
        version,
        currentMetadata,
      );
      if (promoted != null) {
        onProgress?.call(1);
        return promoted;
      }
      final int resumeOffset = await _resumeOffsetForPart(
        stagingPaths.partFile,
        asset,
        version,
        currentMetadata,
      );
      return await _downloadCandidateSingle(
        asset: asset,
        version: version,
        paths: paths,
        stagingPaths: stagingPaths,
        url: url,
        openUrl: openUrl,
        metadata: currentMetadata,
        resumeOffset: resumeOffset,
        onProgress: onProgress,
        onDiagnostics: onDiagnostics,
        restarted: segmentedProgressDiscarded,
      );
    } on Exception catch (e, stack) {
      // 只接业务失败（网络 / HTTP / 文件）：原生库加载失败（校验哈希走原生）换下一个镜像也一样，
      // 不收进 failures，照原样抛出。
      // TODO-808：用户取消会经 abort 强断在途连接，使当前候选抛出 socket/HTTP 错误
      // 被收进 failures。若已取消（含最后一个候选——其后没有下一个边界来 throwIfCancelled），
      // 立即抛出取消异常收尾为「已取消」，而非把强断当成 update_network_failure 误报。
      if (cancellation?.isCancelled ?? false) {
        throw const UpdateDownloadCancelledException();
      }
      failures.add(
        UpdateDownloadAttemptFailure(url: url, error: e, stack: stack),
      );
      onSourceFailure?.call(url, e, stack);
    }
  }
  // 全候选失败：抛出**最具诊断价值**的那个错误——[selectRepresentativeDownloadFailure]
  // 优先锚定直连失败（真问题=需代理），不被列表末尾死镜像 host-lookup 污染（详见其 doc）。
  final UpdateDownloadAttemptFailure? representative =
      selectRepresentativeDownloadFailure(failures, directUrl: asset.url);
  Error.throwWithStackTrace(
    representative?.error ?? Exception('All download sources failed'),
    representative?.stack ?? StackTrace.current,
  );
}

/// 单连接续传下载一个候选 url（TODO-819 已下沉到通用 [ResumableDownloader]）。
///
/// 本函数只保留 update_checker 专属的外层包装：① 流前把校验器写进 staging metadata
/// （供跨候选 [_promotePartIfComplete] 复用）② 把引擎的 received/total/resume/restart
/// 信号重建成 [UpdateDownloadDiagnostics]（多镜像 UI 需要 host/速度/续传徽标）③ 引擎
/// 把完成文件落到 staging.file 后，沿用现有 [_promoteCompleteDownload] 做 staging→final
/// 两段原子 rename + owner/metadata 清理。Range/.part/416/200/size+sha 校验全部由引擎
/// 负责，行为与下沉前逐条一致（由 update_checker_download_resume_test 守卫）。
Future<File> _downloadCandidateSingle({
  required UpdateAsset asset,
  required String version,
  required UpdateDownloadPaths paths,
  required _UpdateDownloadStagingPaths stagingPaths,
  required String url,
  required UpdateDownloadOpen openUrl,
  required _UpdateDownloadMetadata? metadata,
  required int resumeOffset,
  void Function(double value)? onProgress,
  UpdateDownloadDiagnosticsCallback? onDiagnostics,
  bool restarted = false,
}) async {
  final String sourceHost = hostLabelForUpdateUrl(url);
  final Stopwatch diagnosticsStopwatch = Stopwatch()..start();
  var lastDiagnosticsElapsed = -_kDownloadDiagnosticsInterval.inMilliseconds;
  var speedStartBytes = resumeOffset;
  // 首响应到达前结论未定：先按 none 报（UI 不渲染续传行），onMeta 到了再改写。
  var resumeOutcome = restarted
      ? DownloadResumeOutcome.restartedFromZero
      : DownloadResumeOutcome.none;

  void reportDiagnostics({
    required int receivedBytes,
    required int? totalBytes,
    required bool force,
  }) {
    final UpdateDownloadDiagnosticsCallback? callback = onDiagnostics;
    if (callback == null) return;
    final int elapsed = diagnosticsStopwatch.elapsedMilliseconds;
    if (!force &&
        elapsed - lastDiagnosticsElapsed <
            _kDownloadDiagnosticsInterval.inMilliseconds) {
      return;
    }
    lastDiagnosticsElapsed = elapsed;
    callback(
      UpdateDownloadDiagnostics(
        sourceUrl: url,
        sourceHost: sourceHost,
        receivedBytes: receivedBytes,
        totalBytes: totalBytes,
        bytesPerSecond: updateDownloadBytesPerSecond(
          startedBytes: speedStartBytes,
          receivedBytes: receivedBytes,
          elapsed: diagnosticsStopwatch.elapsed,
        ),
        resumeOutcome: resumeOutcome,
      ),
    );
  }

  reportDiagnostics(
    receivedBytes: resumeOffset,
    totalBytes: asset.sizeBytes ?? metadata?.sizeBytes,
    force: true,
  );

  // 续传校验器：把已有 metadata 的 etag/lastModified 透给引擎做 If-Range。
  final ResumableDownloadState? resumeState = metadata == null
      ? null
      : ResumableDownloadState(
          etag: metadata.etag,
          lastModified: metadata.lastModified,
        );

  // 引擎拿到首响应后回写：① 重建续传/重启诊断标志（影响速度起点）② 把
  // 校验器 + 探得总大小落进 staging metadata，供跨候选 promote 复用。
  Future<void> persistStagingMetadata(ResumableDownloadMetaInfo info) async {
    final _UpdateDownloadMetadata nextMetadata = _UpdateDownloadMetadata(
      version: version,
      name: asset.name,
      url: asset.url,
      sizeBytes: asset.sizeBytes ?? info.totalBytes,
      etag: info.etag ?? metadata?.etag,
      lastModified: info.lastModified ?? metadata?.lastModified,
      sha256Digest: asset.sha256Digest,
    );
    await nextMetadata.write(stagingPaths.metadataFile);
  }

  // 引擎首响应回调是同步的；metadata 写盘是异步的。先记下待写 metadata，引擎流式
  // 写盘前 await 它落地（与下沉前「先写 metadata 再开 sink」时序一致）。
  Future<void>? pendingMetadataWrite;

  final ResumableDownloader downloader = ResumableDownloader(
    url: url,
    destination: stagingPaths.file,
    partFile: stagingPaths.partFile,
    open: openUrl,
    expectedSize: asset.sizeBytes ?? metadata?.sizeBytes,
    expectedSha256: asset.sha256Digest,
    resumeState: resumeState,
    firstByteTimeout: _dlTimeouts.firstByte,
    bodyTimeout: _dlTimeouts.body,
    onMeta: (ResumableDownloadMetaInfo info) {
      resumeOutcome =
          restarted && info.resumeOutcome == DownloadResumeOutcome.none
          ? DownloadResumeOutcome.restartedFromZero
          : info.resumeOutcome;
      if (info.resumeOutcome == DownloadResumeOutcome.restartedFromZero) {
        speedStartBytes = 0;
      }
      pendingMetadataWrite = persistStagingMetadata(info);
      final int? total = asset.sizeBytes ?? info.totalBytes;
      if (total != null && total > 0) {
        onProgress?.call(info.writeOffset / total);
      } else {
        onProgress?.call(0);
      }
      reportDiagnostics(
        receivedBytes: info.writeOffset,
        totalBytes: total,
        force: true,
      );
    },
    onProgress: (int received, int? total) async {
      // 首个进度回调出现在 metadata 写盘后：流式开始前确保已落地。
      final Future<void>? write = pendingMetadataWrite;
      if (write != null) {
        pendingMetadataWrite = null;
        await write;
      }
      if (total != null && total > 0) {
        onProgress?.call(received / total);
      }
      reportDiagnostics(
        receivedBytes: received,
        totalBytes: total,
        force: false,
      );
    },
  );

  final File completedInStaging = await downloader.download();
  // 兜底：极小响应可能无进度回调，确保 metadata 已落地。
  final Future<void>? write = pendingMetadataWrite;
  if (write != null) {
    pendingMetadataWrite = null;
    await write;
  }

  // 引擎已做 size+sha 校验并落到 staging.file；重新组装完成 metadata（带实际大小）
  // 后走现有 staging→final 两段 promote（保 owner/metadata 清理语义不变）。
  final int actualSize = await completedInStaging.length();
  final _UpdateDownloadMetadata? written = await _UpdateDownloadMetadata.read(
    stagingPaths.metadataFile,
  );
  final _UpdateDownloadMetadata completeMetadata =
      (written ??
              _UpdateDownloadMetadata(
                version: version,
                name: asset.name,
                url: asset.url,
                sizeBytes: asset.sizeBytes,
                etag: metadata?.etag,
                lastModified: metadata?.lastModified,
                sha256Digest: asset.sha256Digest,
              ))
          .copyWith(
            sizeBytes: (written?.sizeBytes ?? asset.sizeBytes) ?? actualSize,
          );

  // staging.file 是引擎 rename 出来的最终文件；_promoteCompleteDownload 期望从
  // staging.partFile rename，故把它重命名回 partFile 名再交给现有 promote。
  await completedInStaging.rename(stagingPaths.partFile.path);
  final File promoted = await _promoteCompleteDownload(
    paths,
    stagingPaths,
    completeMetadata,
  );
  onProgress?.call(1);
  reportDiagnostics(
    receivedBytes: actualSize,
    totalBytes: completeMetadata.sizeBytes,
    force: true,
  );
  return promoted;
}

/// 分片路径（[SegmentedDownloader]）在 staging 目录里的落盘文件：预分配的整包半截与
/// 按片记的进度。与单流续传的 `partFile` 分开放——预分配文件的长度就是总长，单流
/// 续传若把它当断点会直接续到末尾。
File _segmentedPartFile(_UpdateDownloadStagingPaths stagingPaths) =>
    File('${stagingPaths.partFile.path}.segments');

File _segmentedProgressFile(_UpdateDownloadStagingPaths stagingPaths) =>
    File('${stagingPaths.partFile.path}.segments.json');

/// 分片下载因网络不通停下，已下的片仍然有效、留在盘上等下次续传（BUG-7043）。
/// [cause] 是真正的网络错误，调用方原样抛给界面。
class _SegmentedUpdateStalledException implements Exception {
  const _SegmentedUpdateStalledException(this.cause, this.stack);
  final Object cause;
  final StackTrace stack;
}

/// 丢弃分片路径的半截与进度。只在它们**确实没用了**时调：来源分不了片、服务端换包。
/// 网络不通不算，见 [_SegmentedUpdateStalledException]。
Future<void> _discardSegmentedProgress(
  _UpdateDownloadStagingPaths stagingPaths,
) async {
  await _deleteFile(_segmentedPartFile(stagingPaths));
  await _deleteFile(_segmentedProgressFile(stagingPaths));
}

/// 一次性迁移：旧版分片路径把各段写成 `<name>.part.<i>`、每次开工先清掉，跨次不续。
/// 新引擎不认这种形态，遇到就删（staging 目录由旧版留下、被本版沿用时才会有）。
Future<void> _deleteLegacySegmentFiles(
  _UpdateDownloadStagingPaths stagingPaths,
) async {
  try {
    if (!await stagingPaths.directory.exists()) return;
    final RegExp legacy = RegExp(r'\.part\.\d+$');
    await for (final FileSystemEntity entity in stagingPaths.directory.list()) {
      if (entity is File && legacy.hasMatch(entity.path)) {
        await _deleteFile(entity);
      }
    }
  } catch (e, stack) {
    ErrorLogService.instance.log('UpdateChecker.legacySegments', e, stack);
  }
}

/// 分片计划里各候选的偏好档（[DownloadSource.preference]，越小越先）：用户在设置里
/// 钉住的来源 0；首选来源（官网 Cloudflare / GitHub 直连，[UpdateOrigin.trusted]）1；
/// 中转镜像 2——用户 2026-10-18 拍板「中转只在连不上 Cloudflare 与 GitHub
/// 时才启用」。档内谁快派给谁由引擎账本按实测吞吐决定。
Map<String, int> _updateSourcePreference(
  List<String> candidateUrls, {
  String? pinnedCandidateUrl,
}) => <String, int>{
  for (final String url in candidateUrls)
    url: url == pinnedCandidateUrl
        ? 0
        : UpdateOrigin.of(url).trusted
        ? 1
        : 2,
};

/// **多连接分片下载（TODO-596）**，引擎是通用的 [SegmentedDownloader]（与推荐包同一套：
/// 预分配单文件随机写、按片持久化进度跨进程续传、各来源各自的 `If-Range` 同版本约束、
/// 取够即断、按实测吞吐跨来源派片）。这里只做自更新专属的外层：探针拿总长与校验子 →
/// 全部候选进一份计划 → 写 staging metadata → 跑引擎 → 进度 / 诊断换算 →
/// staging→final promote。
///
/// [probe] 是调用方按偏好档逐档并发做完的探针（[probeDownloadSources]），原样交给引擎
/// 当选源账本的初始状态：连不上 / 分不了片的来源一开始就降档，每个来源最多付一次首字节
/// 超时。偏好序里第一个回 206 的来源定下总长；各来源的校验子来自探针，没探到的由引擎在
/// 各自首个 206 上记下。返回 null = 分不了片，调用方退单流：没有来源支持 Range、总长
/// 未知、切不出多片、下到一半服务端换包、还没收到任何字节就失败；已收的进度若因此作废，
/// 先回调 [onProgressDiscarded]。已经收到字节后网络不通 → 抛
/// [_SegmentedUpdateStalledException]，半截与进度留着下次续，不退单流。
/// 用户取消 → 抛 [UpdateDownloadCancelledException]，同样留着。
/// 完整性（大小 / sha256）不符 → 引擎删档并抛错。
Future<File?> _downloadSegmented({
  required UpdateAsset asset,
  required String version,
  required UpdateDownloadPaths paths,
  required _UpdateDownloadStagingPaths stagingPaths,
  required List<String> candidateUrls,
  required Map<String, int> sourcePreference,
  required DownloadSourceProbeReport probe,
  required UpdateDownloadOpen openUrl,
  required _UpdateDownloadMetadata? metadata,
  required int connectionCount,
  required int partsPerConnection,
  required int minSegmentBytes,
  required void Function() onProgressDiscarded,
  UpdateDownloadCancellation? cancellation,
  void Function(double value)? onProgress,
  UpdateDownloadDiagnosticsCallback? onDiagnostics,
}) async {
  Future<bool> hasSavedProgress() => SegmentedDownloader.hasSavedProgress(
    _segmentedProgressFile(stagingPaths),
  );
  Future<void> discardProgress() async {
    if (await hasSavedProgress()) onProgressDiscarded();
    await _discardSegmentedProgress(stagingPaths);
  }

  final List<String> probeOrder = <String>[...candidateUrls]
    ..sort(
      (String a, String b) =>
          (sourcePreference[a] ?? 0).compareTo(sourcePreference[b] ?? 0),
    );
  final String? probedUrl = probe.firstRangedIn(probeOrder);
  // 没有来源回 206。有来源明说不支持 Range、或盘上没有可续的片 → 分不了片，退单流。
  // 只是此刻全连不上而盘上有上次的片 → 照原计划续，别把它们丢给从零开始的单流。
  if (probedUrl == null &&
      (probe.rangeUnsupported.isNotEmpty || !await hasSavedProgress())) {
    await discardProgress();
    return null;
  }
  final RangedDownloadProbe? probed = probe.ranged[probedUrl];
  final int? total =
      probed?.totalBytes ?? asset.sizeBytes ?? metadata?.sizeBytes;
  if (total == null || total <= 0) return null;
  final DownloadPlan plan = DownloadPlan.forConnections(
    urls: candidateUrls,
    totalBytes: total,
    connectionCount: connectionCount,
    partsPerConnection: partsPerConnection,
    minPartBytes: minSegmentBytes,
    sha256: asset.sha256Digest,
    version: version,
    sourcePreference: sourcePreference,
  );
  if (plan.isSinglePart) return null;

  final _UpdateDownloadMetadata segMetadata = _UpdateDownloadMetadata(
    version: version,
    name: asset.name,
    url: asset.url,
    sizeBytes: asset.sizeBytes ?? total,
    etag: probed?.validator ?? metadata?.etag,
    lastModified: metadata?.lastModified,
    sha256Digest: asset.sha256Digest,
  );
  await segMetadata.write(stagingPaths.metadataFile);

  // 诊断里的「来源」= 最近一次领片的那家（多来源并拉时随账本派片变化）。
  String activeUrl = probedUrl ?? probeOrder.first;
  final Stopwatch stopwatch = Stopwatch()..start();
  var lastDiagnosticsMs = -_kDownloadDiagnosticsInterval.inMilliseconds;
  int? startedBytes;
  var lastReported = 0.0; // 对外 onProgress 单调非减（坏片清零 / 重写不回跳）。

  void report(int received, {bool force = false}) {
    startedBytes ??= received;
    final double fraction = (received / total).clamp(0.0, 1.0);
    if (fraction > lastReported) lastReported = fraction;
    onProgress?.call(lastReported);
    final UpdateDownloadDiagnosticsCallback? callback = onDiagnostics;
    if (callback == null) return;
    final int elapsed = stopwatch.elapsedMilliseconds;
    if (!force &&
        elapsed - lastDiagnosticsMs <
            _kDownloadDiagnosticsInterval.inMilliseconds) {
      return;
    }
    lastDiagnosticsMs = elapsed;
    final int resumedFrom = startedBytes ?? 0;
    callback(
      UpdateDownloadDiagnostics(
        sourceUrl: activeUrl,
        sourceHost: hostLabelForUpdateUrl(activeUrl),
        receivedBytes: received,
        totalBytes: total,
        bytesPerSecond: updateDownloadBytesPerSecond(
          startedBytes: resumedFrom,
          receivedBytes: received,
          elapsed: stopwatch.elapsed,
        ),
        resumeOutcome: resumedFrom > 0
            ? DownloadResumeOutcome.resumed
            : DownloadResumeOutcome.none,
      ),
    );
  }

  final SegmentedDownloader downloader = SegmentedDownloader(
    plan: plan,
    destination: stagingPaths.file,
    partFile: _segmentedPartFile(stagingPaths),
    progressFile: _segmentedProgressFile(stagingPaths),
    open: openUrl,
    concurrency: connectionCount.clamp(1, DownloadPlan.kMaxConnections),
    // 每片至少让每个候选各试一次：首选来源全挂时还轮得到中转镜像。
    maxAttemptsPerPart: math.max(_kSegmentMaxAttempts, candidateUrls.length),
    sourceProbe: probe,
    onSourcePicked: (String url) => activeUrl = url,
    firstByteTimeout: _dlTimeouts.firstByte,
    bodyTimeout: _dlTimeouts.body,
    isCancelled: () => cancellation?.isCancelled ?? false,
    retryBackoff: (int attempt) =>
        Duration(milliseconds: 200 * (1 << (attempt > 4 ? 4 : attempt))),
    onProgress: (int received, int _) => report(received),
  );

  final File completedInStaging;
  try {
    completedInStaging = await downloader.download();
  } on SegmentedDownloadCancelledException {
    throw const UpdateDownloadCancelledException();
  } on ResumableDownloadIntegrityException {
    // 引擎已删坏档。完整性错不是「这个源不支持分片」，不在这里当门控退化吞掉：交给外层
    // 记进失败表，再走单流逐源重下（理由见外层 catch）。
    rethrow;
  } catch (e, stack) {
    if (cancellation?.isCancelled ?? false) {
      throw const UpdateDownloadCancelledException();
    }
    if (e is SegmentedDownloadPartException &&
        !e.sourcesUnusable &&
        await hasSavedProgress()) {
      throw _SegmentedUpdateStalledException(e.cause, stack);
    }
    // 来源分不了片 / 服务端换包 / 一个字节都没收到：丢掉分片半截，退单流整体重下。
    ErrorLogService.instance.log('UpdateChecker.segmentFailed', e, stack);
    debugPrint('[Fushi] segmented download failed, fall back single: $e');
    await discardProgress();
    return null;
  }

  // 引擎已做 size+sha 校验并落到 staging.file；交给 staging→final 两段 promote。
  final int actualSize = await completedInStaging.length();
  final _UpdateDownloadMetadata completeMetadata = segMetadata.copyWith(
    sizeBytes: segMetadata.sizeBytes ?? actualSize,
  );
  await completedInStaging.rename(stagingPaths.partFile.path);
  final File promoted = await _promoteCompleteDownload(
    paths,
    stagingPaths,
    completeMetadata,
  );
  lastReported = 1.0;
  report(total, force: true);
  return promoted;
}

Future<UpdateDownloadResponse> openUpdateHttpDownload(
  HttpClient client,
  Uri uri,
  Map<String, String> headers,
  String version,
) async {
  final HttpClientRequest request = await client.getUrl(uri);
  request.headers.set('User-Agent', 'Fushi/$version');
  for (final MapEntry<String, String> entry in headers.entries) {
    request.headers.set(entry.key, entry.value);
  }
  final HttpClientResponse response = await request.close();
  final Map<String, String> responseHeaders = <String, String>{};
  response.headers.forEach((String name, List<String> values) {
    if (values.isNotEmpty) responseHeaders[name] = values.join(',');
  });
  return UpdateDownloadResponse(
    statusCode: response.statusCode,
    headers: responseHeaders,
    stream: response,
  );
}

Future<_UpdateDownloadStagingPaths> _resolveStagingPaths(
  UpdateDownloadPaths paths,
  UpdateAsset asset,
  String version,
) async {
  final _UpdateDownloadOwner? owner = await _UpdateDownloadOwner.read(
    paths.ownerFile,
  );
  if (owner != null &&
      owner.matches(asset, version) &&
      _isStagingDirectoryUnderRoot(paths, owner.directoryPath)) {
    final _UpdateDownloadStagingPaths owned = _stagingPathsForDirectory(
      paths,
      Directory(owner.directoryPath),
    );
    if (await owned.directory.exists()) return owned;
  }

  final _UpdateDownloadStagingPaths stagingPaths = await _createStagingPaths(
    paths,
  );
  await _writeStagingOwnerBestEffort(
    paths,
    _UpdateDownloadOwner(
      version: version,
      name: asset.name,
      url: asset.url,
      directoryPath: stagingPaths.directory.path,
    ),
  );
  return stagingPaths;
}

Future<void> _writeStagingOwnerBestEffort(
  UpdateDownloadPaths paths,
  _UpdateDownloadOwner owner,
) async {
  try {
    await owner.write(paths.ownerFile);
  } catch (e, stack) {
    ErrorLogService.instance.log('UpdateChecker.writeDownloadOwner', e, stack);
    debugPrint('[Fushi] write update download owner failed: $e');
  }
}

Future<_UpdateDownloadStagingPaths> _createStagingPaths(
  UpdateDownloadPaths paths,
) async {
  final int counter = _downloadStagingCounter++;
  final String id = '${DateTime.now().microsecondsSinceEpoch}-$pid-$counter';
  final Directory directory = Directory(
    '${paths.stagingRoot.path}${Platform.pathSeparator}$id',
  );
  await directory.create(recursive: true);
  return _stagingPathsForDirectory(paths, directory);
}

_UpdateDownloadStagingPaths _stagingPathsForDirectory(
  UpdateDownloadPaths paths,
  Directory directory,
) {
  final String name = updatePathLeafName(paths.file.path);
  return _UpdateDownloadStagingPaths(
    directory: directory,
    file: File('${directory.path}${Platform.pathSeparator}$name'),
    partFile: File('${directory.path}${Platform.pathSeparator}$name.part'),
    metadataFile: File(
      '${directory.path}${Platform.pathSeparator}$name.meta.json',
    ),
  );
}

bool _isStagingDirectoryUnderRoot(
  UpdateDownloadPaths paths,
  String directoryPath,
) {
  final String root = paths.stagingRoot.absolute.path;
  final String directory = Directory(directoryPath).absolute.path;
  final String normalizedRoot = Platform.isWindows ? root.toLowerCase() : root;
  final String normalizedDirectory = Platform.isWindows
      ? directory.toLowerCase()
      : directory;
  return normalizedDirectory == normalizedRoot ||
      normalizedDirectory.startsWith(
        '$normalizedRoot${Platform.pathSeparator}',
      );
}

Future<void> _seedStagingFromLegacyPart(
  UpdateDownloadPaths paths,
  _UpdateDownloadStagingPaths stagingPaths,
  UpdateAsset asset,
  String version,
  _UpdateDownloadMetadata metadata,
) async {
  if (!metadata.matches(asset, version)) return;
  try {
    if (!await paths.partFile.exists()) return;
    final int length = await paths.partFile.length();
    if (length <= 0) return;
    final int? expectedSize = asset.sizeBytes ?? metadata.sizeBytes;
    if (expectedSize != null && length >= expectedSize) {
      if (!await _isValidCompleteDownload(paths.partFile, asset, metadata)) {
        return;
      }
    }
    await stagingPaths.directory.create(recursive: true);
    await paths.partFile.copy(stagingPaths.partFile.path);
    await metadata.write(stagingPaths.metadataFile);
  } on Exception catch (e, stack) {
    ErrorLogService.instance.log(
      'UpdateChecker.seedLegacyDownloadPart',
      e,
      stack,
    );
    debugPrint('[Fushi] seed legacy update part failed: $e');
  }
}

Future<File?> _promotePartIfComplete(
  UpdateDownloadPaths paths,
  _UpdateDownloadStagingPaths stagingPaths,
  UpdateAsset asset,
  String version,
  _UpdateDownloadMetadata? metadata,
) async {
  if (metadata == null || !metadata.matches(asset, version)) return null;
  if (!await _isValidCompleteDownload(stagingPaths.partFile, asset, metadata)) {
    return null;
  }
  return _promoteCompleteDownload(paths, stagingPaths, metadata);
}

Future<int> _resumeOffsetForPart(
  File partFile,
  UpdateAsset asset,
  String version,
  _UpdateDownloadMetadata? metadata,
) async {
  if (metadata == null || !metadata.matches(asset, version)) {
    await _deleteFile(partFile);
    return 0;
  }
  if (!await partFile.exists()) return 0;
  final int length = await partFile.length();
  if (length <= 0) return 0;
  final int? expectedSize = asset.sizeBytes ?? metadata.sizeBytes;
  if (expectedSize != null && length >= expectedSize) {
    await _deleteFile(partFile);
    return 0;
  }
  return length;
}

Future<File> _promoteCompleteDownload(
  UpdateDownloadPaths paths,
  _UpdateDownloadStagingPaths stagingPaths,
  _UpdateDownloadMetadata metadata,
) async {
  await stagingPaths.file.parent.create(recursive: true);
  if (await stagingPaths.file.exists()) {
    await _deleteFile(stagingPaths.file);
  }
  final File completed = await stagingPaths.partFile.rename(
    stagingPaths.file.path,
  );

  await paths.file.parent.create(recursive: true);
  try {
    if (await paths.file.exists()) {
      await paths.file.delete();
    }
    final File promoted = await completed.rename(paths.file.path);
    await metadata.write(paths.metadataFile);
    await _deleteFile(paths.partFile);
    await _deleteFile(paths.ownerFile);
    await _deleteFile(stagingPaths.metadataFile);
    await _deleteDirectory(stagingPaths.directory);
    // TODO-1149 根因修复：删掉内层 `{id}` 子目录后，若 `.{name}.staging` 根已空则一并
    // 删除，从源头消灭空 staging 根堆积（此前根从不在 promote 删，只靠 GC 兜底，而 GC
    // 的目录名解析 bug 又让它长期不生效）。
    await _pruneEmptyStagingRoot(paths.stagingRoot);
    return promoted;
  } catch (e, stack) {
    ErrorLogService.instance.log('UpdateChecker.promoteDownload', e, stack);
    debugPrint('[Fushi] promote update download failed: $e');
    await metadata.write(stagingPaths.metadataFile);
    await _deleteFile(paths.partFile);
    await _deleteFile(paths.ownerFile);
    // 失败分支保留 completed 于内层子目录，根非空 → 下面是安全 no-op；根若已空也顺带清。
    await _pruneEmptyStagingRoot(paths.stagingRoot);
    return completed;
  }
}

/// promote 删掉内层 `{id}` 子目录后，若 `.{name}.staging` 根已空则删除它（TODO-1149）。
/// best-effort：根不存在 / 非空（并发下载 / 失败分支残留文件）/ 删除失败都安全跳过，留给
/// 下次 GC 按 mtime 兜底。
Future<void> _pruneEmptyStagingRoot(Directory stagingRoot) async {
  try {
    if (!await stagingRoot.exists()) return;
    final bool empty = await stagingRoot.list().isEmpty;
    if (empty) await stagingRoot.delete();
  } catch (_) {
    // Best-effort cleanup only.
  }
}

Future<bool> _isReusableCompleteDownload(
  File file,
  UpdateAsset asset,
  String version,
  _UpdateDownloadMetadata? metadata,
) async {
  if (metadata != null && !metadata.matches(asset, version)) return false;
  if (metadata == null && asset.sha256Digest == null) return false;
  return _isValidCompleteDownload(file, asset, metadata);
}

Future<bool> _isValidCompleteDownload(
  File file,
  UpdateAsset asset,
  _UpdateDownloadMetadata? metadata,
) async {
  if (!await file.exists()) return false;
  final int length = await file.length();
  if (length <= 0) return false;
  final int? expectedSize = asset.sizeBytes ?? metadata?.sizeBytes;
  if (expectedSize != null && length != expectedSize) return false;
  final String? expectedDigest = asset.sha256Digest ?? metadata?.sha256Digest;
  if (expectedDigest != null) {
    final String digest = await _sha256OfFile(file);
    if (digest != expectedDigest) return false;
  }
  return true;
}

Future<String> _sha256OfFile(File file) => ffcSha256File(file.path);

int? _parsePositiveInt(String? value) {
  if (value == null) return null;
  final int? parsed = int.tryParse(value.trim());
  return parsed != null && parsed >= 0 ? parsed : null;
}

String _fileNameFromUrl(String url) {
  try {
    final Uri uri = Uri.parse(url);
    if (uri.pathSegments.isNotEmpty) {
      return uri.pathSegments.last;
    }
  } catch (_) {
    // Fall through to the generic fallback.
  }
  return 'fushi-update.bin';
}

String updatePathLeafName(String path) =>
    path.replaceAll(r'\', '/').split('/').last;

Future<void> _deleteFile(File file) async {
  try {
    if (await file.exists()) await file.delete();
  } catch (_) {
    // Best-effort cleanup only.
  }
}

Future<void> _deleteDirectory(Directory directory) async {
  try {
    if (await directory.exists()) await directory.delete(recursive: true);
  } catch (_) {
    // Best-effort cleanup only.
  }
}

class _UpdateDownloadOwner {
  const _UpdateDownloadOwner({
    required this.version,
    required this.name,
    required this.url,
    required this.directoryPath,
  });

  final String version;
  final String name;
  final String url;
  final String directoryPath;

  bool matches(UpdateAsset asset, String version) {
    return this.version == version && name == asset.name && url == asset.url;
  }

  static Future<_UpdateDownloadOwner?> read(File file) async {
    try {
      if (!await file.exists()) return null;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      final Object? version = decoded['version'];
      final Object? name = decoded['name'];
      final Object? url = decoded['url'];
      final Object? directoryPath = decoded['directoryPath'];
      if (version is! String ||
          name is! String ||
          url is! String ||
          directoryPath is! String ||
          directoryPath.isEmpty) {
        return null;
      }
      return _UpdateDownloadOwner(
        version: version,
        name: name,
        url: url,
        directoryPath: directoryPath,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> write(File file) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'version': version,
        'name': name,
        'url': url,
        'directoryPath': directoryPath,
      }),
      flush: true,
    );
  }
}

class _UpdateDownloadMetadata {
  const _UpdateDownloadMetadata({
    required this.version,
    required this.name,
    required this.url,
    required this.sizeBytes,
    required this.etag,
    required this.lastModified,
    required this.sha256Digest,
  });

  factory _UpdateDownloadMetadata.fromJson(Map<String, dynamic> json) {
    return _UpdateDownloadMetadata(
      version: json['version'] as String? ?? '',
      name: json['name'] as String? ?? '',
      url: json['url'] as String? ?? '',
      sizeBytes: _jsonInt(json['sizeBytes']),
      etag: json['etag'] as String?,
      lastModified: json['lastModified'] as String?,
      sha256Digest: normalizeSha256Digest(json['sha256Digest']),
    );
  }

  final String version;
  final String name;
  final String url;
  final int? sizeBytes;
  final String? etag;
  final String? lastModified;
  final String? sha256Digest;

  static Future<_UpdateDownloadMetadata?> read(File file) async {
    try {
      if (!await file.exists()) return null;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      return _UpdateDownloadMetadata.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  bool matches(UpdateAsset asset, String expectedVersion) {
    if (version != expectedVersion) return false;
    if (name != asset.name) return false;
    if (url != asset.url) return false;
    if (asset.sizeBytes != null && sizeBytes != asset.sizeBytes) return false;
    if (asset.sha256Digest != null && sha256Digest != asset.sha256Digest) {
      return false;
    }
    return true;
  }

  _UpdateDownloadMetadata copyWith({
    int? sizeBytes,
    String? etag,
    String? lastModified,
    String? sha256Digest,
  }) {
    return _UpdateDownloadMetadata(
      version: version,
      name: name,
      url: url,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      etag: etag ?? this.etag,
      lastModified: lastModified ?? this.lastModified,
      sha256Digest: sha256Digest ?? this.sha256Digest,
    );
  }

  Future<void> write(File file) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'version': version,
        'name': name,
        'url': url,
        'sizeBytes': sizeBytes,
        'etag': etag,
        'lastModified': lastModified,
        'sha256Digest': sha256Digest,
      }),
      flush: true,
    );
  }
}

int? _jsonInt(Object? value) {
  if (value is int && value >= 0) return value;
  if (value is num && value >= 0) return value.toInt();
  if (value is String) return _parsePositiveInt(value);
  return null;
}

/// 下载速率（字节/秒）：只算本次运行新收到的字节，续传起点不计入。
double? updateDownloadBytesPerSecond({
  required int startedBytes,
  required int receivedBytes,
  required Duration elapsed,
}) {
  if (elapsed <= Duration.zero) return null;
  final int delta = receivedBytes - startedBytes;
  if (delta <= 0) return 0;
  return delta * Duration.microsecondsPerSecond / elapsed.inMicroseconds;
}

/// 本进程**亲手**按发布方公布的 SHA-256 校验通过的更新包（BUG-3567）。
///
/// 安装包落在用户可写的 updates 目录，旁边的 `.meta.json` 同样可写，都不能当「这个文件
/// 已校验」的凭据；只有下载引擎在本进程里刚核过的结论可信。下载完成（或复用已完成的
/// 下载）且资产带有公布的哈希时由下载层登记；安装层据此决定能否把安装器经 UAC 提权，
/// 并把这个哈希交给 launcher 在锁住文件后复核。进程内状态：重启后清空，届时重新下载 /
/// 复用会再走一遍校验并重新登记。
abstract final class UpdateDownloadTrust {
  static final Map<String, String> _verified = <String, String>{};

  static String _key(String path) => File(path).absolute.path.toLowerCase();

  /// 下载层：[file] 已按 [sha256Digest]（发布方公布的值）校验通过。
  static void recordVerified(File file, String sha256Digest) {
    // 只收已规范化的裸 hex（下载层传的是 UpdateAsset.sha256Digest）：带 `sha256:`
    // 前缀或格式不对的值说明调用方没走规范化，宁可不登记也不放宽提权凭据。
    final String digest = sha256Digest.trim().toLowerCase();
    if (!isSha256Hex(digest)) return;
    _verified[_key(file.path)] = digest;
  }

  /// 安装层：[file] 在本进程里按公布哈希校验过的话返回那个哈希，否则 null。
  static String? verifiedSha256For(File file) => _verified[_key(file.path)];

  @visibleForTesting
  static void debugReset() => _verified.clear();
}

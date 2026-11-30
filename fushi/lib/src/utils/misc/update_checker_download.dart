part of 'update_checker.dart';

/// 单个候选 URL 的尝试超时。`HttpClient.connectionTimeout` 只管「建立 TCP 连接」
/// 那一跳；某个镜像 TCP 连上却挂起不返回时，需要这个整体超时把它判死、回退到下一个，
/// 否则一个坏镜像就能拖垮整轮检查（BUG-277）。
/// TODO-808：从 15s 压到 8s——死镜像「连上即挂、不返 body」更快判死，串行回退更快；
/// 首字节已由 [_kFirstByteTimeout]（5s）单独快判，8s 仍足够喂活但慢的源。
const Duration _kPerAttemptTimeout = Duration(seconds: 8);
const Duration _kDownloadDiagnosticsInterval = Duration(milliseconds: 500);

/// 多线程分片下载默认并发连接数（TODO-596）。clamp 1..[_kMaxDownloadConnections]。
/// 镜像/GitHub 对象存储共享出口 IP 易触发 429/403 限流，4 是经验上「加速明显但不易被
/// 限流」的折中；首版硬编码不暴露设置（YAGNI）。
const int _kDefaultDownloadConnections = 4;
const int _kMaxDownloadConnections = 8;

/// 单个分片的最小字节数（默认 4 MiB）。文件 < 2*minSegment 时多线程无收益、反而多付
/// 握手开销，门控退化单连接（见 [planDownloadSegments]）。
const int _kDefaultMinSegmentBytes = 4 * 1024 * 1024;

/// 单个分片最终下载失败前的有界重试次数（指数退避）。耗尽仍失败 → orchestrator 抛出，
/// 由 [_downloadCandidate] 整体退回单线程路径（绝不半成品 promote）。
const int _kSegmentMaxAttempts = 3;

typedef UpdateDownloadOpen =
    Future<UpdateDownloadResponse> Function(
      Uri uri,
      Map<String, String> headers,
    );

typedef UpdateDownloadSourceFailure =
    void Function(String url, Object error, StackTrace stack);

typedef UpdateDownloadDiagnosticsCallback =
    void Function(UpdateDownloadDiagnostics diagnostics);

@visibleForTesting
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
class UpdateDownloadResponse {
  const UpdateDownloadResponse({
    required this.statusCode,
    required this.headers,
    required this.stream,
  });

  factory UpdateDownloadResponse.bytes({
    required int statusCode,
    required List<int> body,
    Map<String, String> headers = const <String, String>{},
  }) {
    return UpdateDownloadResponse(
      statusCode: statusCode,
      headers: headers,
      stream: Stream<List<int>>.value(body),
    );
  }

  final int statusCode;
  final Map<String, String> headers;
  final Stream<List<int>> stream;

  String? header(String name) => _headerValue(headers, name);
}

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
@visibleForTesting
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
@visibleForTesting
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
@visibleForTesting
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
@visibleForTesting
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
@visibleForTesting
bool shouldSkipFullPackageCleanup({
  required bool markerExists,
  required bool recordResolved,
}) {
  return markerExists && !recordResolved;
}

@visibleForTesting
Future<File> downloadUpdateAsset({
  required UpdateAsset asset,
  required String version,
  required Directory updatesDir,
  required List<String> candidateUrls,
  required UpdateDownloadOpen openUrl,
  int connectionCount = _kDefaultDownloadConnections,
  int minSegmentBytes = _kDefaultMinSegmentBytes,
  String? pinnedCandidateUrl,
  void Function(double value)? onProgress,
  UpdateDownloadDiagnosticsCallback? onDiagnostics,
  UpdateDownloadSourceFailure? onSourceFailure,
  UpdateDownloadCancellation? cancellation,
}) async {
  final String activeKey = _activeDownloadKey(updatesDir, asset, version);
  final Future<File>? activeDownload = _activeUpdateDownloads[activeKey];
  if (activeDownload != null) return activeDownload;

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
    // 每条返回路径（复用 / promote / 新下载）都已按 asset.sha256Digest 校验过内容；
    // 把这个发布方公布的哈希登记给安装层（BUG-3567：Windows 提权安装只认它）。
    final String? publishedDigest = asset.sha256Digest;
    if (publishedDigest != null) {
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
  int connectionCount = 1,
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

  // 候选并发竞速选源（TODO-683，实现 + 门控见 race part orderedCandidatesAfterRace）。
  final List<String> orderedCandidates = await orderedCandidatesAfterRace(
    candidateUrls: candidateUrls,
    asset: asset,
    stagingPaths: stagingPaths,
    connectionCount: connectionCount,
    minSegmentBytes: minSegmentBytes,
    metadata: metadata,
    openUrl: openUrl,
    pinnedCandidateUrl: pinnedCandidateUrl,
  );

  final List<UpdateDownloadAttemptFailure> failures =
      <UpdateDownloadAttemptFailure>[];
  for (final String url in orderedCandidates) {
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
      return await _downloadCandidate(
        asset: asset,
        version: version,
        paths: paths,
        stagingPaths: stagingPaths,
        url: url,
        openUrl: openUrl,
        metadata: currentMetadata,
        resumeOffset: resumeOffset,
        connectionCount: connectionCount,
        minSegmentBytes: minSegmentBytes,
        onProgress: onProgress,
        onDiagnostics: onDiagnostics,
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

/// **纯函数**：一个分片的闭区间字节范围 `[start, end]`。[end] 为 null 表示「到文件末尾」
/// （未知总大小时的单段开放区间，等价单线程整体下载）。
@visibleForTesting
class DownloadSegment {
  const DownloadSegment(this.start, this.end);

  /// 分片起始字节偏移（含）。
  final int start;

  /// 分片结束字节偏移（含）；null = 文件末尾（开放区间）。
  final int? end;

  /// 该段已知长度（end 非 null 时），未知返回 null。
  int? get length => end == null ? null : end! - start + 1;
}

/// **纯函数（TODO-596）**：把一个已知 [totalBytes] 的下载切成 N 个互不重叠、首尾相接、
/// 覆盖整文件的闭区间分片，供多线程 Range 并发下载。
///
/// **门控（消除特殊情况，任一命中 → 返回单段 = 退化单线程）**：
///   1. [totalBytes] == null（无 Content-Length / asset.sizeBytes）→ 单段开放区间
///      `[0, null]`，调用方按现有单连接体顺序下载。
///   2. clamp 后连接数 <= 1 → 单段闭区间 `[0, total-1]`。
///   3. [totalBytes] < 2*[minSegmentBytes]（小文件多线程无收益）→ 单段闭区间。
///
/// 否则按 `segments = clamp(connectionCount, 1, max)`，但再受 [minSegmentBytes] 约束
/// （`total / minSegmentBytes` 上限），保证不切出比 minSegment 还小的段。每段大小
/// `total ~/ segments`，末段吸收余数。这是「能切就切、不能切就退」的叠加层，不引入特例
/// 分支到调用方——单段返回值让多线程与单线程走同一聚合逻辑。
@visibleForTesting
List<DownloadSegment> planDownloadSegments({
  required int? totalBytes,
  int connectionCount = _kDefaultDownloadConnections,
  int minSegmentBytes = _kDefaultMinSegmentBytes,
}) {
  if (totalBytes == null || totalBytes <= 0) {
    return const <DownloadSegment>[DownloadSegment(0, null)];
  }
  final int safeMinSegment = minSegmentBytes < 1 ? 1 : minSegmentBytes;
  int connections = connectionCount;
  if (connections < 1) connections = 1;
  if (connections > _kMaxDownloadConnections) {
    connections = _kMaxDownloadConnections;
  }
  // 小文件 / 单连接 / 切完比 minSegment 还小 → 退化单段闭区间。
  if (connections <= 1 || totalBytes < 2 * safeMinSegment) {
    return <DownloadSegment>[DownloadSegment(0, totalBytes - 1)];
  }
  final int maxByMinSegment = totalBytes ~/ safeMinSegment;
  final int segmentCount = connections < maxByMinSegment
      ? connections
      : maxByMinSegment;
  if (segmentCount <= 1) {
    return <DownloadSegment>[DownloadSegment(0, totalBytes - 1)];
  }
  final int baseSize = totalBytes ~/ segmentCount;
  final List<DownloadSegment> segments = <DownloadSegment>[];
  int start = 0;
  for (int i = 0; i < segmentCount; i++) {
    final bool isLast = i == segmentCount - 1;
    final int end = isLast ? totalBytes - 1 : start + baseSize - 1;
    segments.add(DownloadSegment(start, end));
    start = end + 1;
  }
  return segments;
}

Future<File> _downloadCandidate({
  required UpdateAsset asset,
  required String version,
  required UpdateDownloadPaths paths,
  required _UpdateDownloadStagingPaths stagingPaths,
  required String url,
  required UpdateDownloadOpen openUrl,
  required _UpdateDownloadMetadata? metadata,
  required int resumeOffset,
  int connectionCount = 1,
  int minSegmentBytes = _kDefaultMinSegmentBytes,
  void Function(double value)? onProgress,
  UpdateDownloadDiagnosticsCallback? onDiagnostics,
  bool restarted = false,
}) async {
  // 多线程分片入口（TODO-596）：仅当请求并发 > 1、且不是从断点续传/重启路径进来时，
  // 先尝试对**当前 url** 分段并发。任一门控不满足或分段失败 → 返回 null，落到下方现有
  // 单连接体（restarted/resumeOffset 的精密逻辑完全不动）。源回退仍由外层
  // _downloadUpdateAssetUncoalesced 的 candidateUrls 循环负责，此处不重做源选择。
  //
  // **已知 size 预门控**：size（asset / 续传 metadata）已知且切不出多段（小文件）时，
  // 根本不进 orchestrator、不发探针——保证小文件单线程路径零额外请求（不破坏现有
  // 单线程行为与续传测试）。size 未知（纯 GFW 302 无 Content-Length）才让探针去拿
  // 总大小。
  final int? knownSize = asset.sizeBytes ?? metadata?.sizeBytes;
  final bool sizePermitsSegmentation =
      knownSize == null ||
      planDownloadSegments(
            totalBytes: knownSize,
            connectionCount: connectionCount,
            minSegmentBytes: minSegmentBytes,
          ).length >
          1;
  if (connectionCount > 1 &&
      resumeOffset == 0 &&
      !restarted &&
      sizePermitsSegmentation) {
    final File? segmented = await _downloadSegmented(
      asset: asset,
      version: version,
      paths: paths,
      stagingPaths: stagingPaths,
      url: url,
      openUrl: openUrl,
      metadata: metadata,
      connectionCount: connectionCount,
      minSegmentBytes: minSegmentBytes,
      onProgress: onProgress,
      onDiagnostics: onDiagnostics,
    );
    if (segmented != null) return segmented;
    // null = 门控退化或并发失败：清理可能残留的分段文件，落单线程整体重下。
    await _cleanupSegmentFiles(stagingPaths);
  }
  return _downloadCandidateSingle(
    asset: asset,
    version: version,
    paths: paths,
    stagingPaths: stagingPaths,
    url: url,
    openUrl: openUrl,
    metadata: metadata,
    resumeOffset: resumeOffset,
    onProgress: onProgress,
    onDiagnostics: onDiagnostics,
    restarted: restarted,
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
    open: (Uri uri, Map<String, String> headers) => openUrl(uri, headers).then(
      (UpdateDownloadResponse r) => ResumableDownloadResponse(
        statusCode: r.statusCode,
        headers: r.headers,
        stream: r.stream,
      ),
    ),
    expectedSize: asset.sizeBytes ?? metadata?.sizeBytes,
    expectedSha256: asset.sha256Digest,
    resumeState: resumeState,
    firstByteTimeout: _dlTimeouts.firstByte,
    bodyTimeout: _dlTimeouts.body,
    onMeta: (ResumableDownloadMetaInfo info) {
      resumeOutcome = info.resumeOutcome;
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

/// 一段并发分片下载的临时文件 `partFile.<i>`。
File _segmentPartFile(_UpdateDownloadStagingPaths stagingPaths, int index) =>
    File('${stagingPaths.partFile.path}.$index');

/// 删除某次分段尝试可能残留的 `partFile.<i>`（退化单线程 / 重试前的清理）。
/// best-effort：扫 staging 目录里所有 `*.part.<n>` 文件，不依赖记住段数。
Future<void> _cleanupSegmentFiles(
  _UpdateDownloadStagingPaths stagingPaths,
) async {
  try {
    if (!await stagingPaths.directory.exists()) return;
    final RegExp pattern = RegExp(r'\.part\.\d+$');
    await for (final FileSystemEntity entity in stagingPaths.directory.list()) {
      if (entity is File && pattern.hasMatch(entity.path)) {
        await _deleteFile(entity);
      }
    }
  } catch (e, stack) {
    ErrorLogService.instance.log('UpdateChecker.cleanupSegments', e, stack);
    debugPrint('[Fushi] cleanup segment files failed: $e');
  }
}

/// **多线程分片下载 orchestrator（TODO-596）**。只对**当前 [url]** 展开并发分片，不重做
/// 源选择——整体多源回退仍由外层 [_downloadUpdateAssetUncoalesced] 的 candidateUrls 循环
/// 负责（拿到 null 退单线程体；单线程体抛错时外层换源）。
///
/// 流程：① 探针 `Range: bytes=0-0`（带 If-Range，单字节，BUG-534）读 Content-Range 总大小 + ETag；返 200 /
/// 无总大小 / 切完只剩单段 → null 退单线程。② [planDownloadSegments] 按 total +
/// [connectionCount] + [minSegmentBytes] 切 N>1 个闭区间。③ 各段独立 `Range: start-end`
/// + 同一 If-Range 并发写 `partFile.<i>`，每段 [_kPerAttemptTimeout] 超时 +
/// [_kSegmentMaxAttempts] 退避重试；任一段返 200（If-Range 不匹配=镜像换后端）→ 整体放弃
/// 退单线程，避免 concat 后 sha256 失败。④ 全段完成 → 流式 concat 进 [stagingPaths.partFile]
/// → [_isValidCompleteDownload]（size+sha256）→ [_promoteCompleteDownload] 原子 rename。
///
/// 任一段重试耗尽、ETag 不一致、门控不满足 → null（绝不 promote 半成品），调用方退单线程。
Future<File?> _downloadSegmented({
  required UpdateAsset asset,
  required String version,
  required UpdateDownloadPaths paths,
  required _UpdateDownloadStagingPaths stagingPaths,
  required String url,
  required UpdateDownloadOpen openUrl,
  required _UpdateDownloadMetadata? metadata,
  required int connectionCount,
  required int minSegmentBytes,
  void Function(double value)? onProgress,
  UpdateDownloadDiagnosticsCallback? onDiagnostics,
}) async {
  final Uri uri = Uri.parse(url);
  final String? ifRange = metadata?.etag ?? metadata?.lastModified;

  // ---- 1. 探针：拿总大小 + 该后端的 ETag（用作 If-Range 一致性验证器）----
  // BUG-534：探针只为读 `Content-Range: bytes 0-0/TOTAL`，用单字节 `bytes=0-0`。
  // `bytes=0-` 会把整个安装包当开放区间返回，后面 `probe.stream.drain` 会把整包下完
  // 丢弃——流量在跑却不上报进度，UI 卡在「正在连接下载源」。单字节探针 drain 瞬间完成。
  final Map<String, String> probeHeaders = <String, String>{
    HttpHeaders.rangeHeader: 'bytes=0-0',
    if (ifRange != null && ifRange.isNotEmpty)
      HttpHeaders.ifRangeHeader: ifRange,
  };
  final UpdateDownloadResponse probe;
  try {
    probe = await openUrl(uri, probeHeaders).timeout(_dlTimeouts.firstByte);
  } catch (_) {
    // 探针失败：让调用方走单线程（其错误处理/换源更完整），不在此吞掉换源职责。
    return null;
  }
  if (probe.statusCode != HttpStatus.partialContent) {
    await probe.stream.drain<void>();
    return null; // 源不支持 Range（200/其它）→ 退单线程。
  }
  final int? total =
      _contentRangeTotal(probe.header(HttpHeaders.contentRangeHeader)) ??
      asset.sizeBytes ??
      metadata?.sizeBytes;
  await probe.stream.drain<void>(); // 探针 body 丢弃；正式分段统一闭区间重取。
  // 验证器：优先探针返回的 ETag/Last-Modified，回退已有 metadata 的，让所有段 If-Range 一致。
  final String? validator =
      probe.header(HttpHeaders.etagHeader) ??
      probe.header(HttpHeaders.lastModifiedHeader) ??
      ifRange;

  final List<DownloadSegment> segments = planDownloadSegments(
    totalBytes: total,
    connectionCount: connectionCount,
    minSegmentBytes: minSegmentBytes,
  );
  if (total == null || segments.length <= 1) {
    return null; // 门控：未知大小 / 小文件 / 不值得切 → 退单线程。
  }

  // ---- 2. 写分段 metadata（保留校验所需的 size/etag/digest）----
  final _UpdateDownloadMetadata segMetadata = _UpdateDownloadMetadata(
    version: version,
    name: asset.name,
    url: asset.url,
    sizeBytes: asset.sizeBytes ?? total,
    etag: probe.header(HttpHeaders.etagHeader) ?? metadata?.etag,
    lastModified:
        probe.header(HttpHeaders.lastModifiedHeader) ?? metadata?.lastModified,
    sha256Digest: asset.sha256Digest,
  );

  // ---- 3. 并发下载各段 ----
  await _cleanupSegmentFiles(stagingPaths); // 清掉上一轮可能残留的分段文件。
  final String sourceHost = hostLabelForUpdateUrl(url);
  final Stopwatch stopwatch = Stopwatch()..start();
  var lastDiagnosticsMs = -_kDownloadDiagnosticsInterval.inMilliseconds;
  // 进度唯一真相源：每段当前已落盘字节数（per-segment）。进度 = 各段之和，
  // 不做「加 delta / 减 segWritten」的对称记账——重试删段时只把该段槽重置回真实
  // 落盘字节（0），从根上消除 TODO-596 的加减不对称（重复计 → >100%/135% + 闪烁）。
  // 单 isolate 顺序执行回调，写槽无需锁。
  final List<int> segmentBytes = List<int>.filled(segments.length, 0);
  var etagMismatch = false; // 任一段返回 200（If-Range 不匹配）→ 整体退化。
  var lastReported = 0.0; // 对外 onProgress 单调非减的水位线（消除回跳闪烁）。

  int receivedTotalBytes() =>
      segmentBytes.fold<int>(0, (int acc, int b) => acc + b);

  void reportProgress({bool force = false}) {
    final int receivedTotal = receivedTotalBytes();
    if (total > 0) {
      // 防御性 clamp(0,1) + 单调非减：即便上游记账异常也不会 >100% 或回跳。
      final double clamped = (receivedTotal / total).clamp(0.0, 1.0);
      if (clamped > lastReported) lastReported = clamped;
      onProgress?.call(lastReported);
    }
    final UpdateDownloadDiagnosticsCallback? callback = onDiagnostics;
    if (callback == null) return;
    final int elapsed = stopwatch.elapsedMilliseconds;
    if (!force &&
        elapsed - lastDiagnosticsMs <
            _kDownloadDiagnosticsInterval.inMilliseconds) {
      return;
    }
    lastDiagnosticsMs = elapsed;
    callback(
      UpdateDownloadDiagnostics(
        sourceUrl: url,
        sourceHost: sourceHost,
        receivedBytes: receivedTotal,
        totalBytes: total,
        bytesPerSecond: updateDownloadBytesPerSecond(
          startedBytes: 0,
          receivedBytes: receivedTotal,
          elapsed: stopwatch.elapsed,
        ),
        // 分片路径开工先 _cleanupSegmentFiles，跨次续传在这条路上不存在（段级续传
        // 只在本次运行内的重试里生效），且门控要求 resumeOffset == 0 —— 恒 none。
        resumeOutcome: DownloadResumeOutcome.none,
      ),
    );
  }

  reportProgress(force: true);

  /// 下载单个分片到 `partFile.<index>`，有界重试。返回该段最终写入字节数；
  /// 抛 [_SegmentRangeUnsupported] 表示 If-Range 不匹配（200，需整体退化，不重试）。
  Future<int> downloadOneSegment(int index, DownloadSegment segment) async {
    final File segFile = _segmentPartFile(stagingPaths, index);
    Object? lastError;
    StackTrace? lastStack;
    for (var attempt = 0; attempt < _kSegmentMaxAttempts; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(
          Duration(milliseconds: 200 * (1 << (attempt - 1))),
        );
      }
      // 分段级续传：该段已写 L 字节则从 start+L 续（沿用 If-Range 验证器）。
      var segWritten = 0;
      if (await segFile.exists()) {
        segWritten = await segFile.length();
        final int? segLen = segment.length;
        if (segLen != null && segWritten >= segLen) return segWritten; // 段满。
      }
      // 该段槽对齐到当前真实落盘字节（续传起点）；后续 onChunk 在此基础上累加。
      segmentBytes[index] = segWritten;
      final int reqStart = segment.start + segWritten;
      final Map<String, String> headers = <String, String>{
        HttpHeaders.rangeHeader:
            'bytes=$reqStart-${segment.end != null ? '${segment.end}' : ''}',
        if (validator != null && validator.isNotEmpty)
          HttpHeaders.ifRangeHeader: validator,
      };
      try {
        final int written = await _runSegmentRequest(
          openUrl: openUrl,
          uri: uri,
          headers: headers,
          segFile: segFile,
          appendOffset: segWritten,
          onChunk: (int delta) {
            segmentBytes[index] += delta;
            reportProgress();
          },
        );
        return written;
      } on _SegmentRangeUnsupported {
        rethrow; // 200/If-Range 不匹配：重试同后端无意义，交上层整体退化。
      } catch (e, stack) {
        lastError = e;
        lastStack = stack;
        // 删半截文件下次从头：段槽归零，反映该段真实落盘字节（重试不重复计）。
        segmentBytes[index] = 0;
        await _deleteFile(segFile);
      }
    }
    Error.throwWithStackTrace(
      lastError ?? Exception('segment $index failed'),
      lastStack ?? StackTrace.current,
    );
  }

  final List<Future<int>> futures = <Future<int>>[
    for (int i = 0; i < segments.length; i++)
      downloadOneSegment(i, segments[i]),
  ];
  try {
    await Future.wait(futures);
  } on _SegmentRangeUnsupported {
    etagMismatch = true;
  } catch (e, stack) {
    // 某段重试耗尽：整体退化单线程（清理分段，调用方重下）。
    ErrorLogService.instance.log('UpdateChecker.segmentFailed', e, stack);
    debugPrint('[Fushi] segmented download failed, fall back single: $e');
    await _cleanupSegmentFiles(stagingPaths);
    return null;
  }
  if (etagMismatch) {
    // ETag 不一致（镜像共享 IP 轮换后端）→ 放弃分段，退单线程整体重下。
    debugPrint('[Fushi] segment ETag/If-Range mismatch, fall back single');
    await _cleanupSegmentFiles(stagingPaths);
    return null;
  }

  // ---- 4. 按序 concat → 校验 → promote ----
  try {
    await _concatSegments(stagingPaths, segments.length);
  } catch (e, stack) {
    ErrorLogService.instance.log('UpdateChecker.concatSegments', e, stack);
    debugPrint('[Fushi] concat segments failed, fall back single: $e');
    await _cleanupSegmentFiles(stagingPaths);
    await _deleteFile(stagingPaths.partFile);
    return null;
  }
  await _cleanupSegmentFiles(stagingPaths);

  final int actualSize = await stagingPaths.partFile.length();
  final _UpdateDownloadMetadata completeMetadata = segMetadata.copyWith(
    sizeBytes: segMetadata.sizeBytes ?? actualSize,
  );
  await completeMetadata.write(stagingPaths.metadataFile);
  if (!await _isValidCompleteDownload(
    stagingPaths.partFile,
    asset,
    completeMetadata,
  )) {
    await _deleteFile(stagingPaths.partFile);
    throw Exception('download integrity check failed: ${asset.name}');
  }

  final File promoted = await _promoteCompleteDownload(
    paths,
    stagingPaths,
    completeMetadata,
  );
  // 全段成功 + 校验 + promote 完成：各段槽对齐到末偏移使进度收尾到 1.0
  // （reportProgress 内 clamp+单调，水位线保持一致，不绕过防护层直接喂 1）。
  for (int i = 0; i < segments.length; i++) {
    final int? segLen = segments[i].length;
    if (segLen != null) segmentBytes[i] = segLen;
  }
  lastReported = 1.0;
  reportProgress(force: true);
  return promoted;
}

/// 内部哨兵异常：分片请求返回 200（服务器忽略 Range 或 If-Range 不匹配），需整体退化。
class _SegmentRangeUnsupported implements Exception {
  const _SegmentRangeUnsupported();
}

/// 发一次分片请求并把 body 流式追加写入 [segFile]（[appendOffset] > 0 时 append）。
/// 返回本次写入后该段总字节数。206 正常；200（含 If-Range 不匹配）抛
/// [_SegmentRangeUnsupported]；其它状态码抛 [HttpException]。
Future<int> _runSegmentRequest({
  required UpdateDownloadOpen openUrl,
  required Uri uri,
  required Map<String, String> headers,
  required File segFile,
  required int appendOffset,
  required void Function(int delta) onChunk,
}) async {
  final UpdateDownloadResponse response = await openUrl(
    uri,
    headers,
  ).timeout(_dlTimeouts.firstByte);
  if (response.statusCode == HttpStatus.ok) {
    await response.stream.drain<void>();
    throw const _SegmentRangeUnsupported();
  }
  if (response.statusCode != HttpStatus.partialContent) {
    await response.stream.drain<void>();
    throw HttpException(
      'segment request failed (${response.statusCode}): $uri',
    );
  }
  final IOSink sink = segFile.openWrite(
    mode: appendOffset > 0 ? FileMode.append : FileMode.write,
  );
  var written = appendOffset;
  try {
    await for (final List<int> chunk in response.stream.timeout(
      _dlTimeouts.body,
    )) {
      sink.add(chunk);
      written += chunk.length;
      onChunk(chunk.length);
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
  return written;
}

/// 按序把 `partFile.0..N-1` 流式 concat 进 [stagingPaths.partFile]（不整文件进内存）。
/// 缺段或某段空 → 抛异常，交调用方退化。
Future<void> _concatSegments(
  _UpdateDownloadStagingPaths stagingPaths,
  int segmentCount,
) async {
  await _deleteFile(stagingPaths.partFile);
  final IOSink sink = stagingPaths.partFile.openWrite(mode: FileMode.write);
  try {
    for (int i = 0; i < segmentCount; i++) {
      final File segFile = _segmentPartFile(stagingPaths, i);
      if (!await segFile.exists()) {
        throw FileSystemException('missing segment part', segFile.path);
      }
      await sink.addStream(segFile.openRead());
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
}

Future<UpdateDownloadResponse> _openHttpDownload(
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

/// 更新包下载 / 清理目录 `<根>/updates`。清理会删其中非临时文件，根必须只属于 Fushi
/// （BUG-4118：非 Windows 曾用共享临时根，Linux 上即 `/tmp`）。
Future<Directory> _updatesDirectoryForCurrentPlatform() =>
    AppPaths.areaDirectory(
      Platform.isWindows
          ? AppStorageArea.updateDownloads
          : AppStorageArea.updateDownloadsCache,
    );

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
  final String name = _leafName(paths.file.path);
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

int? _contentRangeTotal(String? value) {
  final RegExpMatch? match = _contentRangeMatch(value);
  if (match == null) return null;
  final String total = match.group(3)!;
  return total == '*' ? null : int.tryParse(total);
}

RegExpMatch? _contentRangeMatch(String? value) {
  if (value == null) return null;
  return RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$').firstMatch(value.trim());
}

String? _headerValue(Map<String, String> headers, String name) {
  final String lowerName = name.toLowerCase();
  for (final MapEntry<String, String> entry in headers.entries) {
    if (entry.key.toLowerCase() == lowerName) return entry.value;
  }
  return null;
}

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

String _leafName(String path) => path.replaceAll(r'\', '/').split('/').last;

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
      sha256Digest: _normalizeSha256(json['sha256Digest']),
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

String? _normalizeSha256(Object? value) {
  if (value is! String) return null;
  final String normalized = value.trim().toLowerCase();
  final String digest = normalized.startsWith('sha256:')
      ? normalized.substring('sha256:'.length)
      : normalized;
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) ? digest : null;
}

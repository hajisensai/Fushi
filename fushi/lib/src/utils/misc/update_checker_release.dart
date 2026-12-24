part of 'update_checker.dart';

/// 发布仓。改名 Fushi 后主名走新仓；GitHub 对仓库名大小写不敏感（实测
/// `raw.githubusercontent.com/JestJS/Jest/...` 与 `jestjs/jest` 同为 200），故沿用
/// 小写字面量，与仓库显示名 `Fushi` 无冲突。
const String kGitHubRepo = 'hajisensai/fushi';

/// 改名前的仓名，作回退位。**两个作用**：① 仓库还没实际改名的窗口期里，新构建靠它
/// 仍能查到更新（[kGitHubRepoFallbacks] 会逐个试）；② 真改名后它由 GitHub 永久
/// 重定向兜底。
///
/// 取代了更早的 `hdjsadgfwtg/hibiki`——那个不是独立仓库，是本仓的**旧账号名**
/// （`gh repo view hdjsadgfwtg/hibiki` 解析出的 nameWithOwner 就是
/// `hajisensai/hibiki`），一直靠同一套重定向工作；留着它只是多一跳同目标的链路，
/// 而 `hajisensai/hibiki` 是单跳、更近的名字。顺带说明这套重定向早已在生产验证过：
/// 旧账号名连 `raw.githubusercontent.com/.../update-manifest/latest-stable.json`
/// 都能 200，正是 GFW 下唯一可成功的那条检查路径。（那是当时的文件名；现在清单按产品族
/// 分文件，本体读的是带 `-fushi` 后缀的那份，见 [kFushiManifestSuffix]。）
const String kLegacyGitHubRepo = 'hajisensai/hibiki';

@visibleForTesting
const List<String> kGitHubRepoFallbacks = <String>[
  kGitHubRepo,
  kLegacyGitHubRepo,
];

@visibleForTesting
class UpdateReleaseSelection {
  const UpdateReleaseSelection({
    required this.release,
    required this.version,
    required this.releaseNotes,
    required this.asset,
  });

  final Map<String, dynamic> release;
  final String version;
  final String releaseNotes;
  final UpdateAsset? asset;

  String? get htmlUrl => release['html_url'] as String?;
  String? get downloadUrl => asset?.url;
}

class UpdateChecker {
  UpdateChecker._();

  /// 按目标版本互斥的更新流：「发现新版本」对话框（开着）→ 下载 → 安装，整段算
  /// 一条流。启动期自动检查弹出对话框的同时，更新中心 toast 也发出去了，用户点
  /// toast 会触发第二轮检查——不做版本级互斥就是两个对话框叠在一起（BUG-2487）。
  static final Map<String, Future<void>> _activeUpdateFlows =
      <String, Future<void>>{};

  /// 正开着「发现新版本」对话框的版本：同版本再来一轮检查时，对话框本身就是答案，
  /// 什么都不用再弹；不在这里的活跃流 = 正在下载/安装，给一句「正在下载」。
  static final Set<String> _openUpdateDialogVersions = <String>{};

  static String _updateFlowKey(String version) => 'update|$version';

  /// 在途的下载会话（按 [_updateFlowKey]，与 [_activeUpdateFlows] 同 key）。会话自己在
  /// 构造时登记、dispose 时注销（[_UpdateDownloadSession]）。BUG-5168：浮层点「隐藏」
  /// 后会话仍在跑，再次「检查更新」靠这张表找回它、把浮层重新拉起来。
  static final Map<String, _UpdateDownloadSession> _activeDownloadSessions =
      <String, _UpdateDownloadSession>{};

  /// 把在途下载的浮层重新显示出来（BUG-5168）。[version] 为 null 时找任一在本机有
  /// 浮层、且目标版本属于 [channel] 的在途会话（HBK-AUDIT-230：手动检查先定通道再
  /// 唤回，别的通道的下载不截走这次检查）。返回 true = 已拉起；false = 没有匹配的在途
  /// 下载，或它在本机没有浮层。
  static bool revealActiveDownload({String? version, UpdateChannel? channel}) {
    if (version != null) {
      return _activeDownloadSessions[_updateFlowKey(version)]?.reveal() ??
          false;
    }
    for (final _UpdateDownloadSession session
        in _activeDownloadSessions.values) {
      if (channel != null && session.channel != channel) continue;
      if (session.reveal()) return true;
    }
    return false;
  }

  /// 同版本流已在途时的反馈：下载中 → 把（可能被隐藏的）浮层拉回来；本机没有浮层
  /// 可拉时才退回一句「正在下载」。
  static void _showActiveDownload(BuildContext context, String version) {
    if (revealActiveDownload(version: version)) return;
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(t.update_downloading)));
  }

  /// [version] 已有对话框在屏 / 下载安装在途时给出反馈并返回 true；否则 false。
  static bool _notifyIfUpdateFlowActive(BuildContext context, String version) {
    if (!_activeUpdateFlows.containsKey(_updateFlowKey(version))) return false;
    if (!_openUpdateDialogVersions.contains(version)) {
      _showActiveDownload(context, version);
    }
    return true;
  }

  @visibleForTesting
  static bool notifyIfUpdateFlowActiveForTest(
    BuildContext context,
    String version,
  ) => _notifyIfUpdateFlowActive(context, version);

  /// 当前在途的检查阶段中断令牌（TODO-821）。`_check` 进入时登记，退出时清空。
  /// 同一时刻只跑一轮检查（`scheduleCheck` 走 post-frame 单次触发），单个足矣。
  static UpdateCheckCancellation? _activeCheckCancellation;

  /// 集成测试专用：置位后 [scheduleCheck] 直接短路，本进程不再发起任何更新检查。
  ///
  /// 焦点驱动 itest 与启动期自动检查是真实网络竞速：检查成功会弹「发现新版本」
  /// [DialogRoute]，其 ModalScope 抢走 primary focus，页面焦点断言随机失败
  /// （iOS 模拟器实测复现）。事后 [cancelActiveCheck] 无法根治——scheduleCheck
  /// 经 post-frame 才启动 `_check`，home 首帧当口取消时令牌还未登记（no-op），
  /// 而 `neverRemind` 是调用时刻已捕获的参数。集成测试与 app 同 isolate，测试在
  /// `app.main()` 之前置位本旗标即可确定性排除整轮检查。生产路径永不置位。
  @visibleForTesting
  static bool disableAutoCheckForTesting = false;

  /// 调度一轮更新检查（post-frame 单次触发）。
  ///
  /// TODO-898：新增可选结果回调，默认 `null` = 自动检查路径字节级零变化。
  /// - [onUpToDate]：检查完成且**无可更新版本**时触发（覆盖 `_check` 三条等价
  ///   「无更新」早退：无匹配 release / tag 为空 / 已是最新）。手动按钮据此给反馈。
  /// - [onError]：检查抛错（网络等）时触发。
  ///
  /// 返回 `Future<void>`，在整轮检查（含 post-frame 调度 + `_check` 全程）完成后
  /// 完成，供调用方（如手动按钮）`await` 后复位防连点旗标。旧调用忽略返回值即可，
  /// 向后兼容。
  static Future<void> scheduleCheck(
    BuildContext context,
    String currentVersion, {
    // BUG-457/BUG-816-类：本机平台构建号（Android=versionCode，桌面=raw build number）。
    // beta/debug 通道下若本机安装的是无预发布后缀的 `X.Y.Z`（如本地 `flutter build` 出的
    // release 包，versionName 直接取 pubspec `1.2.0`），用它还原本机 release sequence 再比较，
    // 否则同基预发布（`1.2.0-debug.7920`）在 semver 下永远 < `1.2.0`、永判「已是最新」。
    String? currentBuildNumber,
    bool neverRemind = false,
    bool autoInstall = false,
    bool betaChannel = false,
    bool debugChannel = false,
    String customProxy = '',
    void Function()? onUpToDate,
    void Function(Object error)? onError,
    // v101：确认有可更新版本时触发，供更新中心投递提醒（此前这条事实只活在紧接着
    // 弹出的对话框里，点掉就没了）。同步回调：投递不该挡更新流程，异步的自己 unawaited。
    void Function(String version, String? releaseUrl)? onUpdateAvailable,
    // TODO-1024 / BUG-479：缓存优先 + 后台静默刷新。`cacheWriter` 在一次成功网络检查
    // 拿到最新 tag 后把结果写回缓存（供下次「检查更新」乐观即时反馈）。乐观读由调用方
    // 直接读 `appModel.prefsRepo.updateCheckCache`（不经此参数）。默认 null = 不接缓存（旧调用零变化）。
    UpdateCheckCacheWriter? cacheWriter,
    // TODO-898 必修2：仅测试注入 fake「拉 release」函数指针，生产恒 null。
    @visibleForTesting
    Future<List<Map<String, dynamic>>> Function(
      HttpClient client,
      UpdateChannel channel,
    )?
    fetchReleasesForTesting,
  }) {
    // 集成测试短路：见 [disableAutoCheckForTesting]。
    if (disableAutoCheckForTesting) return Future<void>.value();
    // 任何测试 harness 下自动短路：生产 `runApp` 的 binding 一定是
    // [WidgetsFlutterBinding]；flutter_test / integration_test 的 binding
    // （TestWidgetsFlutterBinding 及其子类）都不是它的子类。启动期自动更新检查
    // 是真实网络 + 可能弹 [DialogRoute] 抢焦点（BUG-1043），任何自动化测试里都
    // 不应发生；逐测试置位旗标无法覆盖 71 个 itest 且对新增测试不设防。
    if (WidgetsBinding.instance is! WidgetsFlutterBinding) {
      return Future<void>.value();
    }
    final UpdateChannel channel = debugChannel
        ? UpdateChannel.debug
        : betaChannel
        ? UpdateChannel.beta
        : UpdateChannel.stable;
    // BUG-846「谁后用谁」：算出本机 release sequence（beta/debug 版本串已带 `-<channel>.<seq>`
    // 直接取；无后缀 `X.Y.Z`（正式版包 / 本地 build）用平台构建号反解），透到比较层做跨轨
    // 序号全序比较。**不再**把本机版本伪造成 `<base>-<channel>.<seq>` 串——那会把真正的正式版
    // 安装误标成预发布轨，触发正式↔调试来回更新（BUG-846 乒乓根因）。
    final int? currentReleaseSeq = currentReleaseSequence(
      version: currentVersion,
      buildNumber: currentBuildNumber,
    );
    final Completer<void> completer = Completer<void>();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _check(
        context,
        currentVersion,
        currentReleaseSeq: currentReleaseSeq,
        neverRemind: neverRemind,
        autoInstall: autoInstall,
        channel: channel,
        customProxy: customProxy,
        onUpToDate: onUpToDate,
        onError: onError,
        onUpdateAvailable: onUpdateAvailable,
        cacheWriter: cacheWriter,
        fetchReleases: fetchReleasesForTesting,
      ).whenComplete(() {
        if (!completer.isCompleted) completer.complete();
      });
    });
    return completer.future;
  }

  static Future<void> _cleanupOldApks(
    String _, {
    String? activeAssetFileName,
  }) async {
    try {
      final Directory updatesDir = await updatesDirectoryForCurrentPlatform();
      if (!updatesDir.existsSync()) return;
      final DateTime cutoff = DateTime.now().subtract(const Duration(days: 7));

      // TODO-1010：保护 Windows 待重启安装的 handoff 安装包——若存在 handoff 标记，
      // 它指向的安装包正等下次启动安装，绝不能当旧包回收。
      //
      // fail-safe（根因修复）：`WindowsUpdateHandoff.read` 在 marker JSON 损坏时
      // 内部吞掉 FormatException 返回 null——与「根本没有 marker」无法区分。若按
      // null 当作「无排除名单」照常清理，待重启安装包就会因 mtime>7 天被误删，
      // 破坏重启安装握手。因此：marker 文件存在但 read 拿不到记录 = 排除名单不可信，
      // 这一轮直接跳过完整包回收（保守保留），不降级成「无保护清理」。
      final File markerFile = WindowsUpdateHandoff.markerFile(updatesDir);
      final bool markerExists = markerFile.existsSync();
      String? handoffInstallerName;
      WindowsUpdateHandoffRecord? handoffRecord;
      try {
        handoffRecord = await WindowsUpdateHandoff.read(markerFile);
        if (handoffRecord != null && handoffRecord.installerPath.isNotEmpty) {
          handoffInstallerName = handoffRecord.installerPath
              .replaceAll(r'\', '/')
              .split('/')
              .last;
        }
      } catch (e) {
        debugPrint('[UpdateChecker] cleanup read handoff failed: $e');
        // 读取本身抛错（不只 read 内部吞掉的 FormatException）= 同样拿不到名单。
        handoffRecord = null;
      }
      final bool skipFullPackageCleanup = shouldSkipFullPackageCleanup(
        markerExists: markerExists,
        recordResolved: handoffRecord != null,
      );

      final List<UpdateDirEntry> dirEntries = <UpdateDirEntry>[];
      for (final FileSystemEntity entity in updatesDir.listSync()) {
        // TODO-1149 根因修复：目录条目的 `entity.uri.pathSegments.last` 恒为空串（Dart
        // 给目录 URI 补尾斜杠），此前使 `.staging` 根永不匹配 `.endsWith('.staging')`、
        // GC 形同虚设。改用按 `.path` 取叶子名，目录/文件一致可靠。
        final String name = updatePathLeafName(entity.path);
        if (entity is Directory) {
          // TODO-1149：目录也带**真实 mtime** 进 GC 决策——`.staging` 下载暂存根按自身
          // mtime 与安装包同策由 selectStaleUpdateArtifacts 一并回收（活跃下载 root mtime
          // 为今日→保留；promote 后残留的空根 / 无活动 >7 天→回收）。旧逻辑传 epoch-0 假
          // mtime 并在此内联删子目录，空根只靠被吞的 best-effort `deleteSync` 兜底，从不被
          // 确定性回收，导致空 `.staging` 根无限堆积。
          dirEntries.add(
            UpdateDirEntry(
              name: name,
              isDirectory: true,
              modified: entity.statSync().modified,
            ),
          );
          continue;
        }
        if (entity is! File) continue;
        dirEntries.add(
          UpdateDirEntry(
            name: name,
            isDirectory: false,
            modified: entity.statSync().modified,
          ),
        );
        // 既有职责：清理过期的临时/元数据文件（.part/.meta.json/.owner.json）。
        final bool isTemporary =
            name.endsWith('.part') ||
            name.endsWith('.meta.json') ||
            name.endsWith('.owner.json');
        if (!isTemporary) continue;
        if (entity.statSync().modified.isBefore(cutoff)) {
          try {
            entity.deleteSync();
          } catch (e) {
            debugPrint('[UpdateChecker] cleanup delete failed: $e');
          }
        }
      }

      // TODO-1010 根因修复：回收过期的**完整安装包**（旧版本 .exe/.apk/.AppImage…）。
      // 历史清理只删临时文件，完整产物从不回收，每升级一版多堆一个，长期到数 GB。
      // 纯函数挑出待删项；排除 handoff 待装包与 marker 自身（无 active asset，因为
      // 清理发生在选出本轮 asset 之前——下载阶段会自行复用/重下当前版本）。
      //
      // fail-safe bail-out：marker 存在但记录未解析出来（损坏）时跳过本轮
      // 完整包回收，以免误删待重启安装包。临时/元数据清理上面已做（不依赖排除名单）；
      // `.staging` 暂存根回收现随完整包 GC 一并按 mtime 处理（TODO-1149），marker 损坏时
      // 一并保守跳过本轮，下一轮正常清理（暂存根是下载 scratch，多留一轮无害）。
      if (skipFullPackageCleanup) {
        debugPrint(
          '[UpdateChecker] handoff marker present but unreadable; '
          'skipping full-package cleanup this pass (fail-safe)',
        );
        return;
      }
      final List<String> stale = selectStaleUpdateArtifacts(
        entries: dirEntries,
        cutoff: cutoff,
        activeAssetFileName: activeAssetFileName,
        handoffInstallerFileName: handoffInstallerName,
      );
      for (final String name in stale) {
        final String path = '${updatesDir.path}${Platform.pathSeparator}$name';
        try {
          // `.staging` 暂存根是目录，递归删；其余是完整安装包文件（TODO-1149）。
          if (name.endsWith('.staging')) {
            Directory(path).deleteSync(recursive: true);
          } else {
            File(path).deleteSync();
          }
        } catch (e) {
          debugPrint('[UpdateChecker] cleanup stale artifact failed: $e');
        }
      }
    } catch (e) {
      debugPrint('[UpdateChecker] cleanup scan failed: $e');
    }
  }

  static Future<void> _check(
    BuildContext context,
    String currentVersion, {
    // BUG-846「谁后用谁」：本机 release sequence（跨轨全序比较用）。null = 取不到（同基保守）。
    int? currentReleaseSeq,
    bool neverRemind = false,
    bool autoInstall = false,
    UpdateChannel channel = UpdateChannel.stable,
    String customProxy = '',
    void Function()? onUpToDate,
    void Function(Object error)? onError,
    void Function(String version, String? releaseUrl)? onUpdateAvailable,
    // TODO-1024 / BUG-479：成功拿到最新 tag 后把结果写回缓存（供下次乐观显示）。默认
    // null = 不写缓存（旧调用字节级零变化）。
    UpdateCheckCacheWriter? cacheWriter,
    // TODO-898 必修2：可测 seam = 可选注入的「拉 release」函数指针。默认 null →
    // 走现有 _fetchReleasesForChannel（生产路径零改动，不拆 _check 网络层）；
    // 测试传 fake fetcher 即可覆盖三回调路径，不触网络。
    Future<List<Map<String, dynamic>>> Function(
      HttpClient client,
      UpdateChannel channel,
    )?
    fetchReleases,
    PlatformUpdater? platformUpdater,
  }) async {
    final PlatformUpdater updater =
        platformUpdater ?? updaterForCurrentPlatform();
    if (!updater.supportsUpdateCheck) return;
    // Flatpak：通道由已安装的 branch 决定（portal 只能更新它），覆盖设置。
    channel = updater.installedChannel ?? channel;
    final bool canInstall = updater.supportsInAppInstall;
    // 不能自装的平台忽略 autoInstall（无意义），但仍可「检查→打开发布页」。
    if (neverRemind && !(canInstall && autoInstall)) return;
    HttpClient? client;
    final UpdateCheckCancellation cancellation = UpdateCheckCancellation();
    _activeCheckCancellation = cancellation;
    try {
      await _cleanupOldApks(currentVersion);
      client = createTrustedHttpClient();
      // TODO-808：检查阶段建连超时同步压到 10s（与下载一致），死镜像更快判死、回退更快。
      client.connectionTimeout = const Duration(seconds: 10);
      // 走系统/环境代理：用户开着 clash/v2ray 时检查请求经其出口直连 api.github.com
      // （纯 GFW 下唯一可成功路径，BUG-292）。无代理则等价直连，不破坏镜像回退。
      await applyAppProxy(client, userProxy: customProxy);

      // TODO-821：把「强断在途连接」回调登记进检查中断令牌——`cancelActiveCheck()` 被调时
      // 立即 close(force: true) 断开所有在途 socket，正在 await 的并发候选请求即刻抛错跳出，
      // 不再等建连/首字节/body 超时走完。finally 的 client.close() 与此关两次幂等。
      final HttpClient abortClient = client;
      cancellation.registerAbort(() => abortClient.close(force: true));

      final List<Map<String, dynamic>> releases =
          await (fetchReleases ?? _fetchReleasesForChannel)(client, channel);
      final UpdateReleaseSelection? selection =
          await selectUpdateReleaseForCurrentPlatform(
            releases,
            currentVersion: currentVersion,
            currentReleaseSeq: currentReleaseSeq,
            channel: channel,
            updater: updater,
          );
      if (selection == null) {
        // 无匹配 release = 等价「无可更新版本」（TODO-898）。
        onUpToDate?.call();
        return;
      }
      final Map<String, dynamic> json = selection.release;

      // TODO-1205：判更新/显示/下载/退避一律用 selection.version（= 所选平台 asset
      // 自身版本，已在 selection 里按 asset 版本判定回填），而非顶层 tag（全平台最大
      // seq）——否则落后平台会「顶层 6636 但安卓装 6621」无限提示死循环（BUG-1205）。
      final String version = selection.version;
      if (version.isEmpty) {
        // 无有效版本 = 等价「无可更新版本」（TODO-898，防御性）。
        onUpToDate?.call();
        return;
      }

      // TODO-1024 / BUG-479：写回缓存供下次「检查更新」乐观即时显示。TODO-1205：latestTag
      // 用 per-平台 effective 版本（与主判定同源），避免乐观提示显示顶层 6636 而实际只能
      // 装 6621 的误导。写缓存失败不影响检查流程，吞掉并记日志即可。
      if (cacheWriter != null) {
        final UpdateCheckCacheEntry entry = UpdateCheckCacheEntry(
          lastCheckEpochMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          latestTag: version,
          htmlUrl: (json['html_url'] as String?) ?? '',
          channel: channel,
        );
        try {
          await cacheWriter(entry);
        } catch (e) {
          debugPrint('[UpdateChecker] write update cache failed: $e');
        }
      }

      // selection 非空即已按 asset 版本判定为「比本机新」；这里保留防御性再判一次。
      // BUG-846：远端 seq 用所选 release 顶层 releaseSequence（正式版无预发布串靠它），
      // 本机 seq 用透传下来的 currentReleaseSeq，与选择阶段同源。
      if (!isUpdateVersionNewer(
        version,
        currentVersion,
        channel,
        remoteSeq: json['releaseSequence'] as int?,
        localSeq: currentReleaseSeq,
      )) {
        // 已是最新（TODO-898）。
        onUpToDate?.call();
        return;
      }

      // 唯一已确认「有更新、版本号是多少」的位置（通道过滤/跨轨比较/选 asset 都跑完）。
      try {
        onUpdateAvailable?.call(version, json['html_url'] as String?);
      } on Object catch (_) {}

      final releaseBody = json['body'] as String? ?? '';

      // 用 selection 里已按平台/ABI 选定的同一个 asset，不再重选（免重读设备 ABI）。
      final UpdateAsset? asset = selection.asset;
      final String? downloadUrl = asset?.url;

      // 无适配本平台的 asset（iOS / 未实现桌面 / 该 release 没传本平台包）→ 前往
      // 本平台的分发入口（iOS = TestFlight / App Store / 发布页，其余 = 发布页）。
      if (downloadUrl == null) {
        final String? htmlUrl = json['html_url'] as String?;
        if (htmlUrl != null) {
          if (!context.mounted) return;
          if (_notifyIfUpdateFlowActive(context, version)) return;
          final UpdateLanding landing = await updater.resolveDownloadLanding(
            htmlUrl,
          );
          if (!context.mounted) return;
          _showFallbackDialog(context, version, releaseBody, landing, htmlUrl);
        }
        return;
      }
      // TODO-1197/1198：Windows 自动安装死循环防护。装不成的安装器（WebView2 /
      // libmpv 占用致 Inno DeleteFile code5）会 exit→重启→又被自动装，无限循环。
      // 下载前先读 handoff 标记：若这个**确切目标版本**上一轮握手没装成（标记仍在），
      // 退避——改弹手动确认对话框让用户自行决定，不再静默重下重启。换成新版本会重置
      // 退避（见 WindowsUpdateHandoff.shouldBackOffAutoInstall）。读标记出错则 fail-open
      // 照常自动装，绝不「一次失败就永久不更新」。TODO-1205：candidateVersion 用
      // selection.version（与 marker 的 targetVersion = WindowsUpdater.apply 写入的版本同源，不错位）。
      // TODO-1197/1198 泛化到 macOS（Phase 3）：Windows 靠 Inno DeleteFile code5
      // 死循环，macOS 靠 zip 替换失败死循环，两者同策——同一目标版本上一轮握手没
      // 落地就退回手动确认，不再静默重下重启。各平台读各自的握手标记。
      // 只有第三方镜像答了这次检查时同样退回手动确认：装哪一版是镜像说的，不能替用户装
      // （BUG-6474）。
      final bool installUnattended =
          canInstall &&
          autoInstall &&
          asset!.metadataTrusted &&
          !await _shouldBackOffAutoInstall(updater, version);
      if (!context.mounted) return;
      if (_notifyIfUpdateFlowActive(context, version)) return;
      if (installUnattended) {
        _downloadAndInstall(
          context,
          asset!,
          version,
          updater,
          customProxy: customProxy,
        );
      } else if (canInstall) {
        _showUpdateDialog(
          context,
          version,
          releaseBody,
          asset!,
          updater,
          customProxy: customProxy,
        );
      } else {
        // 能检查但不能自装（本期 iOS/Linux）：弹「前往下载」→ 本平台分发入口。
        final String? htmlUrl = json['html_url'] as String?;
        if (htmlUrl != null) {
          final UpdateLanding landing = await updater.resolveDownloadLanding(
            htmlUrl,
          );
          if (!context.mounted) return;
          _showFallbackDialog(context, version, releaseBody, landing, htmlUrl);
        }
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log('UpdateChecker.check', e, stack);
      debugPrint('[Fushi] update check failed: $e');
      onError?.call(e); // TODO-898：手动检查失败反馈。
    } finally {
      // TODO-821：先注销 abort 回调（避免后续 cancel 误关已释放的 client），清空在途令牌，
      // 再常规关闭。中断路径已 close(force: true)，这里再 close() 幂等无害。
      cancellation.clearAbort();
      if (identical(_activeCheckCancellation, cancellation)) {
        _activeCheckCancellation = null;
      }
      client?.close();
    }
  }

  /// 测试缝：[scheduleCheck] 在测试 binding 下恒短路，这里直接跑一轮生产的 [_check]。
  @visibleForTesting
  static Future<void> checkForTest(
    BuildContext context, {
    required String currentVersion,
    required bool autoInstall,
    required PlatformUpdater updater,
    required List<Map<String, dynamic>> releases,
  }) => _check(
    context,
    currentVersion,
    autoInstall: autoInstall,
    platformUpdater: updater,
    fetchReleases: (HttpClient _, UpdateChannel __) async => releases,
  );

  /// **检查阶段中断入口（TODO-821）**：强断当前在途的更新检查（若有）。卡在「正在连接
  /// 更新源」时由调用方（如页面退出 / 生命周期）调用，立即 close(force: true) 断开在途
  /// 检查连接，使整轮检查即刻收尾而非干等超时。无在途检查则 no-op。
  static void cancelActiveCheck() {
    _activeCheckCancellation?.cancel();
  }

  /// TODO-1197/1198：自动安装跨重启失败退避判据。问 [updater]：[candidateVersion] 这个
  /// 确切版本上一轮的交接是否没落地（标记仍在）；是则调用方退回手动确认对话框，打断
  /// 自动安装死循环。读标记出错 → false（fail-open，绝不因读不到标记而永久不更新）。
  static Future<bool> _shouldBackOffAutoInstall(
    PlatformUpdater updater,
    String candidateVersion,
  ) async {
    try {
      final Directory updatesDir = await updatesDirectoryForCurrentPlatform();
      return await updater.shouldBackOffAutoInstall(
        version: candidateVersion,
        updatesDir: updatesDir,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'UpdateChecker.autoInstallBackoff',
        e,
        stack,
      );
      debugPrint('[Fushi] auto-install backoff check failed: $e');
      return false;
    }
  }

  /// 多镜像回退的更新检查请求（BUG-277）。生成「直连 + 官网 + 各 gh 代理前缀」候选列表
  /// （[updateCheckUrls]），交给可注入核心 [fetchFirstSuccessfulBody] 逐个尝试：任一
  /// 返回 HTTP 200 即整体成功，单点不可达/超时自动回退下一个，全失败才返回 null。
  /// 每个候选带 [kUpdatePerAttemptTimeout] 整体超时，避免坏镜像拖垮整轮检查。
  ///
  /// [directOnly] 只走直连：GitHub API 的响应没有签名，启用清单验签后只有直连的 TLS 能
  /// 证明它没被改过。[accept] 逐候选把关（不收 = 这个候选失败，竞速继续），一个返回假
  /// 内容的快镜像不会挡住其余候选。
  static Future<UpdateCheckResponse?> _httpGetString(
    HttpClient client,
    String url, {
    Map<String, String> headers = const {},
    bool directOnly = false,
    bool Function(String body)? accept,
  }) {
    return fetchFirstSuccessfulBody(
      directOnly ? <String>[url] : updateCheckUrls(url),
      fetch: (String u) async {
        final String? body = await _fetchOne(client, u, headers);
        return body == null || (accept != null && !accept(body)) ? null : body;
      },
      onFailure: (String host, Object? error) {
        // 网络类失败（连不上/超时/TLS 握手）记一条可读的 i18n 摘要、不带堆栈，
        // 让用户在日志里看到「连不上哪个源」而不被原始堆栈噪音淹没；其它异常
        // （解析/逻辑错误）才是真问题，连堆栈一起记。
        if (error == null || isExpectedUpdateNetworkFailure(error)) {
          // TODO-1083：多镜像 failover 中途单个镜像连不上是**预期路径**（全失败才是真
          // 失败），当应用错误刷进报错日志纯属噪声。降级为诊断/取证——仍随上传带走供排障，
          // 但不进用户可见错误计数/正文（真解析/逻辑错走下面的 log()）。
          ErrorLogService.instance.logDiagnostic(
            'UpdateChecker.httpGet',
            t.update_network_failure(
              host: host,
              reason: describeUpdateNetworkFailureReason(error),
            ),
          );
        } else {
          ErrorLogService.instance.log('UpdateChecker.httpGet', error);
        }
        debugPrint('[Fushi] update check failed ($host): $error');
      },
    );
  }

  static Future<UpdateCheckResponse?> _httpGetStringFromGitHubRepos(
    HttpClient client,
    String Function(String repo) urlForRepo, {
    Map<String, String> headers = const {},
    bool directOnly = false,
  }) async {
    for (final String repo in kGitHubRepoFallbacks) {
      final UpdateCheckResponse? response = await _httpGetString(
        client,
        urlForRepo(repo),
        headers: headers,
        directOnly: directOnly,
      );
      if (response != null) return response;
    }
    return null;
  }

  /// 单个候选 URL 的一次抓取：HTTP 200 返回响应体，否则返回 null（让回退继续）。
  /// 带 [kUpdatePerAttemptTimeout] 整体超时——TCP 连上却挂起的镜像会被判死并回退。
  static Future<String?> _fetchOne(
    HttpClient client,
    String url,
    Map<String, String> headers,
  ) async {
    Future<String?> attempt() async {
      final HttpClientRequest request = await client.getUrl(Uri.parse(url));
      // 官网的信任只到 fushi.moe 本身：它把请求转去别处（Worker 出错时会 302 到 GitHub）就算
      // 没取到，不跟过去。
      if (UpdateOrigin.of(url) == UpdateOrigin.official) {
        request.followRedirects = false;
      }
      for (final MapEntry<String, String> e in headers.entries) {
        request.headers.set(e.key, e.value);
      }
      final HttpClientResponse response = await request.close();
      if (response.statusCode == 200) {
        return response.transform(utf8.decoder).join();
      }
      await response.drain<void>();
      return null;
    }

    return attempt().timeout(kUpdatePerAttemptTimeout);
  }

  /// BUG-846 嵌套合集拉取：越激进的通道合集越大，beta/debug 用户要能收到更新的正式版/
  /// 更高基版本，永不掉队。按 [channelsAdmittedBy] 把本通道接纳的每个轨道各拉一次
  /// （stable→[stable]；beta→[stable,beta]；debug→[stable,beta,debug]）并合并——上层
  /// [selectUpdateReleaseForCurrentPlatform] 会按「最新优先」排序后择一，对多轨并集透明。
  ///
  /// [publicKeys] 非空 = 已启用清单签名（BUG-6456）：清单必须验签通过；回退只走直连的
  /// GitHub API；没有公布哈希的包去掉——下载仍可能经镜像，没有哈希就挡不住被换的包。
  static Future<List<Map<String, dynamic>>> _fetchReleasesForChannel(
    HttpClient client,
    UpdateChannel channel, {
    List<String> publicKeys = kUpdateManifestPublicKeys,
  }) async {
    final List<Map<String, dynamic>> merged = <Map<String, dynamic>>[];
    for (final UpdateChannel track in channelsAdmittedBy(channel)) {
      merged.addAll(
        await _fetchReleasesForExactChannel(client, track, publicKeys),
      );
    }
    if (publicKeys.isEmpty) return merged;
    return <Map<String, dynamic>>[
      for (final Map<String, dynamic> release in merged)
        <String, dynamic>{
          ...release,
          'assets': <Map<String, dynamic>>[
            for (final Map<String, dynamic> asset
                in (release['assets'] as List<dynamic>? ?? <dynamic>[])
                    .whereType<Map<String, dynamic>>())
              if (UpdateAsset.fromReleaseAsset(asset).sha256Digest != null)
                asset,
          ],
        },
    ];
  }

  @visibleForTesting
  static Future<List<Map<String, dynamic>>> fetchReleasesForChannelForTest(
    HttpClient client,
    UpdateChannel channel, {
    required List<String> publicKeys,
  }) => _fetchReleasesForChannel(client, channel, publicKeys: publicKeys);

  /// 单一轨道 [channel] 的 release 拉取（BUG-846 前的既有逻辑原样保留，仅从
  /// [_fetchReleasesForChannel] 抽出以便按合集并集复用）。
  static Future<List<Map<String, dynamic>>> _fetchReleasesForExactChannel(
    HttpClient client,
    UpdateChannel channel,
    List<String> publicKeys,
  ) async {
    final bool signed = publicKeys.isNotEmpty;
    if (channel == UpdateChannel.stable) {
      // BUG-846「谁后用谁」：正式版**优先**读 `latest-stable.json` 镜像清单——它顶层带
      // `releaseSequence`（CI `merge_update_manifest.py` 写入），是客户端唯一能拿到正式版
      // release sequence 的来源，据此才能与同基预发布按「谁后构建谁赢」比较。**回退**到原
      // 302 跳转 / API 直连（拿不到 seq，同基保守不 churn）。手动 GitHub Release 未发 manifest
      // 时自然走回退，fail-open。
      final Map<String, dynamic>? manifestRelease =
          await _fetchChannelReleaseFromManifest(client, channel, publicKeys);
      if (manifestRelease != null) {
        return <Map<String, dynamic>>[manifestRelease];
      }
      // 302 跳转只拿得到 tag，合成的包没有哈希，启用验签后不能用。
      final Map<String, dynamic>? release = signed
          ? await _fetchStableReleaseViaApi(client, directOnly: true)
          : await _fetchStableRelease(client);
      return release == null
          ? const <Map<String, dynamic>>[]
          : <Map<String, dynamic>>[release];
    }

    // beta/debug：**优先**读 CI 发到 `update-manifest` 孤儿分支的镜像清单
    // （TODO-705 方案 A）。`raw.githubusercontent.com` 经公共 gh 代理可透传
    // （与 stable 的 302 跳转同理，纯 GFW 无代理也能成功），而原 `api.github.com/.../releases`
    // 列表 API 经任何镜像都被 403（BUG-292），故 manifest 是 GFW 下 beta/debug 检查的
    // 唯一可成功路径。**回退**到 `api.github.com` 直连（有 VPN/系统代理时更权威、带真实
    // assets/notes），两条路返回值都是「与 GitHub API 同构的 release map 列表」，对上层
    // [selectUpdateReleaseForCurrentPlatform] 完全透明——纯叠加，不破坏既有行为。
    final Map<String, dynamic>? manifestRelease =
        await _fetchChannelReleaseFromManifest(client, channel, publicKeys);
    if (manifestRelease != null) {
      return <Map<String, dynamic>>[manifestRelease];
    }

    final UpdateCheckResponse? response = await _httpGetStringFromGitHubRepos(
      client,
      (String repo) =>
          'https://api.github.com/repos/$repo/releases?per_page=20',
      headers: {'Accept': 'application/vnd.github+json'},
      directOnly: signed,
    );
    if (response == null) return const <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[
      for (final Map<String, dynamic> release
          in (jsonDecode(response.body) as List<dynamic>)
              .whereType<Map<String, dynamic>>())
        if (releaseMatchesUpdateChannel(release, channel))
          admitFetchedRelease(release, trusted: response.origin.trusted),
    ];
  }

  /// beta/debug 镜像清单读取（TODO-705 方案 A）：取该通道的 `latest-<channel>.json`
  /// （[manifestUrlForChannel]，经 [updateCheckUrls] 自带镜像回退），解析成与 GitHub API
  /// 同构的 release map（[buildReleaseFromManifest]）。任一镜像成功且能解析出合法
  /// release 即返回；URL 全失败、JSON 畸形、schemaVersion 不识别或重建后不匹配本通道
  /// → 返 null（调用方回退 `api.github.com` 直连）。
  static Future<Map<String, dynamic>?> _fetchChannelReleaseFromManifest(
    HttpClient client,
    UpdateChannel channel,
    List<String> publicKeys,
  ) async {
    for (final MapEntry<String, String> candidate in manifestUrlsForChannel(
      channel,
    ).entries) {
      if (publicKeys.isNotEmpty) {
        final Map<String, dynamic>? release = await _fetchSignedRelease(
          client,
          channel,
          manifestUrl: candidate.value,
          repo: candidate.key,
          publicKeys: publicKeys,
        );
        if (release != null) return release;
        continue;
      }
      final UpdateCheckResponse? response = await _httpGetString(
        client,
        candidate.value,
      );
      if (response == null) continue;
      final Map<String, dynamic>? release = buildReleaseFromManifest(
        response.body,
        repo: candidate.key,
      );
      if (release == null) continue;
      if (!releaseMatchesUpdateChannel(release, channel)) continue;
      final Map<String, dynamic> admitted = admitFetchedRelease(
        release,
        trusted: response.origin.trusted,
      );
      // 地址全都不在本仓库的清单不可用，照「没拿到清单」走后面的回退。
      if ((admitted['assets'] as List<dynamic>).isEmpty) continue;
      return admitted;
    }
    return null;
  }

  /// 取一份签名清单并重建 release；没有候选给出可用的签名清单时返回 null。
  ///
  /// 通道匹配和重放下限在竞速里逐候选判，通道不对的清单不能抬高本通道的下限。
  ///
  /// 验签通过的内容出自发布方，从哪个镜像取来都一样，所以按可信放行（[admitFetchedRelease]）：
  /// 自动安装、提权哈希、经镜像下载包都随之可用。
  static Future<Map<String, dynamic>?> _fetchSignedRelease(
    HttpClient client,
    UpdateChannel channel, {
    required String manifestUrl,
    required String repo,
    required List<String> publicKeys,
  }) async {
    ({Map<String, dynamic> release, int signedAtMs})? open(String envelope) {
      final ({String body, int signedAtMs}) signed = openSignedUpdateManifest(
        envelope,
        publicKeys: publicKeys,
      );
      final int floor = signedManifestFloor(
        updateManifestFloorReader(),
        channel,
      );
      if (signed.signedAtMs < floor) return null;
      final Map<String, dynamic>? release = buildReleaseFromManifest(
        signed.body,
        repo: repo,
      );
      if (release == null || !releaseMatchesUpdateChannel(release, channel)) {
        return null;
      }
      final Map<String, dynamic> admitted = admitFetchedRelease(
        release,
        trusted: true,
      );
      if ((admitted['assets'] as List<dynamic>).isEmpty) return null;
      return (release: admitted, signedAtMs: signed.signedAtMs);
    }

    final UpdateCheckResponse? response = await _httpGetString(
      client,
      signedManifestUrl(manifestUrl),
      accept: (String body) => open(body) != null,
    );
    // 竞速期间另一轮检查可能抬高了下限，这里再判一次。
    final ({Map<String, dynamic> release, int signedAtMs})? accepted =
        response == null ? null : open(response.body);
    if (accepted == null) return null;
    final String stored = updateManifestFloorReader();
    final String raised = raiseSignedManifestFloor(
      stored,
      channel,
      accepted.signedAtMs,
    );
    if (raised != stored) {
      try {
        await updateManifestFloorWriter(raised);
      } catch (e, stack) {
        // 清单本身已验签，下限写不进去不该让人收不到更新。
        ErrorLogService.instance.log('UpdateChecker.manifestFloor', e, stack);
      }
    }
    return accepted.release;
  }

  /// stable 通道检查（TODO-404 根因修复）：**优先**走 `github.com/.../releases/latest`
  /// 的 302 网页跳转拿最新 tag（公共 gh 代理可透传，纯 GFW 无代理也能成功），据 tag +
  /// 命名规则重建一个与 API 同构的 release map（[buildStableReleaseFromTag]）；**回退**到
  /// 原 `api.github.com` 直连（有 VPN/系统代理时更权威、还带真实 assets/release notes）。
  ///
  /// 两条路返回值结构一致，对上层 [_fetchReleasesForChannel] /
  /// [selectUpdateReleaseForCurrentPlatform] 完全透明——纯叠加，不破坏既有行为。
  static Future<Map<String, dynamic>?> _fetchStableRelease(
    HttpClient client,
  ) async {
    final _StableRedirectTag? redirect = await _fetchStableTagViaRedirect(
      client,
    );
    if (redirect != null) {
      final Map<String, dynamic> release = buildStableReleaseFromTag(
        redirect.tag,
        repo: redirect.repo,
      );
      if (releaseMatchesUpdateChannel(release, UpdateChannel.stable)) {
        return admitFetchedRelease(release, trusted: redirect.origin.trusted);
      }
    }
    return _fetchStableReleaseViaApi(client);
  }

  /// 原 `api.github.com/.../releases/latest` 直连路径（保留作 302 失败后的回退）。
  static Future<Map<String, dynamic>?> _fetchStableReleaseViaApi(
    HttpClient client, {
    bool directOnly = false,
  }) async {
    final UpdateCheckResponse? response = await _httpGetStringFromGitHubRepos(
      client,
      (String repo) => 'https://api.github.com/repos/$repo/releases/latest',
      headers: {'Accept': 'application/vnd.github+json'},
      directOnly: directOnly,
    );
    if (response == null) return null;
    final Map<String, dynamic> release =
        jsonDecode(response.body) as Map<String, dynamic>;
    if (!releaseMatchesUpdateChannel(release, UpdateChannel.stable)) {
      return null;
    }
    return admitFetchedRelease(release, trusted: response.origin.trusted);
  }

  /// 逐候选（[updateCheckUrls]：直连优先 + 各 gh 代理前缀兜底）请求
  /// `releases/latest`，**关重定向跟随**读 3xx 的 `Location` 头，解析出 stable
  /// 最新 tag；任一候选拿到合法 tag 即整体成功，全失败返 null（TODO-404）。
  ///
  /// 复用 [fetchFirstSuccessfulBody] 保持「直连恒首位 / 逐镜像回退 / 任一成功即成功 /
  /// 全失败才失败 / 失败记日志」不变式（与 [_httpGetString] 同一范式）。
  static Future<_StableRedirectTag?> _fetchStableTagViaRedirect(
    HttpClient client,
  ) async {
    for (final String repo in kGitHubRepoFallbacks) {
      final UpdateCheckResponse? tag = await fetchFirstSuccessfulBody(
        updateCheckUrls(stableReleasesLatestUrlForRepo(repo)),
        fetch: (String u) => _fetchRedirectTagOne(client, u),
        onFailure: (String host, Object? error) {
          if (error == null || isExpectedUpdateNetworkFailure(error)) {
            // TODO-1083：见上——预期的镜像不可达降级为诊断，不进用户可见报错日志。
            ErrorLogService.instance.logDiagnostic(
              'UpdateChecker.redirectTag',
              t.update_network_failure(
                host: host,
                reason: describeUpdateNetworkFailureReason(error),
              ),
            );
          } else {
            ErrorLogService.instance.log('UpdateChecker.redirectTag', error);
          }
          debugPrint('[Fushi] update redirect-tag failed ($host): $error');
        },
      );
      if (tag != null) {
        return _StableRedirectTag(
          repo: repo,
          tag: tag.body,
          origin: tag.origin,
        );
      }
    }
    return null;
  }

  /// 单个候选 URL 的「读 302 → 解析 tag」一次尝试：关闭重定向跟随，3xx 且
  /// `Location` 头能解析出合法 tag 才返回该 tag（非 null = 成功），否则返 null（让回退
  /// 继续）。带 [kUpdatePerAttemptTimeout] 整体超时——TCP 连上却挂起的镜像会被判死并回退。
  static Future<String?> _fetchRedirectTagOne(
    HttpClient client,
    String url,
  ) async {
    Future<String?> attempt() async {
      final HttpClientRequest request = await client.getUrl(Uri.parse(url));
      // 关重定向跟随：我们要的是 302 本身的 Location，而非跟到目标网页拿一坨 HTML。
      request.followRedirects = false;
      final HttpClientResponse response = await request.close();
      final int code = response.statusCode;
      final String? location = response.headers.value(
        HttpHeaders.locationHeader,
      );
      await response.drain<void>();
      if (code >= 300 && code < 400) {
        return parseLatestTagFromRedirectLocation(location);
      }
      return null;
    }

    return attempt().timeout(kUpdatePerAttemptTimeout);
  }

  static Future<void> _showUpdateDialog(
    BuildContext context,
    String version,
    String releaseNotes,
    UpdateAsset asset,
    PlatformUpdater updater, {
    String customProxy = '',
  }) {
    // 对话框与随后的下载安装在同一条版本流里：对话框开着时同版本的第二轮检查
    // 不会再弹一个；点「下载」后流仍持有，直到安装收尾。
    return _runExclusiveUpdateFlow(_updateFlowKey(version), () async {
      bool download = false;
      await _showUpdateDialogExclusive(
        context,
        version,
        (ctx) => UpdateAvailableDialog(
          version: version,
          releaseNotes: releaseNotes,
          primaryLabel: t.update_download,
          onPrimary: () {
            download = true;
            Navigator.of(ctx).pop();
          },
        ),
      );
      if (!download || !context.mounted) return;
      await _runDownloadAndInstall(
        context,
        asset,
        version,
        updater,
        customProxy: customProxy,
      );
    });
  }

  /// 弹一个「发现新版本」对话框并在它开着期间把 [version] 登记进
  /// [_openUpdateDialogVersions]。
  static Future<void> _showUpdateDialogExclusive(
    BuildContext context,
    String version,
    WidgetBuilder builder,
  ) async {
    _openUpdateDialogVersions.add(version);
    try {
      await showAppDialog<void>(context: context, builder: builder);
    } finally {
      _openUpdateDialogVersions.remove(version);
    }
  }

  /// 本平台没有可应用内安装的包时的对话框：主按钮打开 [landing]（iOS 上可能是
  /// TestFlight / App Store），[releaseHtmlUrl] 是 GitHub 发布页。
  ///
  /// 主按钮不落在发布页时额外给一个「发布页」次要入口：GitHub Release 里的未签名
  /// ipa 是侧载用户唯一的取包处，主按钮改指商店后不能把这条路一起掐掉。
  static Future<void> _showFallbackDialog(
    BuildContext context,
    String version,
    String releaseNotes,
    UpdateLanding landing,
    String releaseHtmlUrl,
  ) {
    final bool showReleasePageAction =
        landing.kind != UpdateLandingKind.releasePage;
    return _runExclusiveUpdateFlow(
      _updateFlowKey(version),
      () => _showUpdateDialogExclusive(
        context,
        version,
        (ctx) => UpdateAvailableDialog(
          version: version,
          releaseNotes: releaseNotes,
          primaryLabel: updateLandingActionLabel(landing.kind),
          onPrimary: () {
            Navigator.of(ctx).pop();
            launchUrl(
              Uri.parse(landing.url),
              mode: LaunchMode.externalApplication,
            );
          },
          secondaryLabel: showReleasePageAction
              ? t.update_release_page_open
              : null,
          onSecondary: showReleasePageAction
              ? () {
                  Navigator.of(ctx).pop();
                  launchUrl(
                    Uri.parse(releaseHtmlUrl),
                    mode: LaunchMode.externalApplication,
                  );
                }
              : null,
        ),
      ),
    );
  }

  static Future<void> _downloadAndInstall(
    BuildContext context,
    UpdateAsset asset,
    String version,
    PlatformUpdater updater, {
    String customProxy = '',
  }) async {
    return _runExclusiveUpdateFlow(
      _updateFlowKey(version),
      () => _runDownloadAndInstall(
        context,
        asset,
        version,
        updater,
        customProxy: customProxy,
      ),
      onAlreadyActive: () => _showActiveDownload(context, version),
    );
  }

  @visibleForTesting
  static Future<void> runExclusiveUpdateFlowForTest(
    String key,
    Future<void> Function() start, {
    void Function()? onAlreadyActive,
  }) {
    return _runExclusiveUpdateFlow(
      key,
      start,
      onAlreadyActive: onAlreadyActive,
    );
  }

  static Future<void> _runExclusiveUpdateFlow(
    String key,
    Future<void> Function() start, {
    void Function()? onAlreadyActive,
  }) async {
    final Future<void>? activeFlow = _activeUpdateFlows[key];
    if (activeFlow != null) {
      onAlreadyActive?.call();
      return activeFlow;
    }

    final Future<void> flow = Future<void>.sync(start);
    _activeUpdateFlows[key] = flow;
    try {
      await flow;
    } finally {
      if (identical(_activeUpdateFlows[key], flow)) {
        _activeUpdateFlows.remove(key);
      }
    }
  }

  /// BUG-427/TODO-852: the Android-only install-permission resume/retry net.
  ///
  /// [updater.apply] is invoked with the already-downloaded, already-validated
  /// [apkFile]. If it throws [PlatformException] with code
  /// `INSTALL_PERMISSION_REQUIRED` (Android API 26+ without "install unknown
  /// apps" permission), we hide the download overlay (without removing it, so
  /// the session stays alive), prompt the user, and on confirm recurse with the
  /// SAME [apkFile] — never re-downloading. Any other error rethrows so the
  /// caller's catch keeps the original "download failed" handling. Cancelling
  /// the prompt returns normally (the apk stays cached for a later attempt).
  static Future<void> _applyWithInstallRetry({
    required BuildContext context,
    required PlatformUpdater updater,
    required File apkFile,
    required String version,
    required ValueNotifier<bool> overlayVisible,
    required ValueNotifier<String> status,
  }) async {
    try {
      await updater.apply(apkFile, version);
    } on PlatformException catch (e) {
      if (e.code != 'INSTALL_PERMISSION_REQUIRED') rethrow;
      // Hide (do not remove) the overlay so the prompt is unobstructed while
      // the download session — including the cached apk — stays alive.
      overlayVisible.value = false;
      // BUG-427/TODO-852: the user may return from the system "install unknown
      // apps" setting after an Activity rebuild; bail if the context is gone
      // before driving any dialog/overlay off it.
      if (!context.mounted) return;
      final bool retry = await _promptInstallPermissionRetry(context);
      if (!retry) return;
      // Re-check after the (async) prompt: the Activity could have been rebuilt
      // while the dialog was up before we recurse and show the overlay again.
      if (!context.mounted) return;
      // Restore the overlay/installing status and retry with the SAME apk.
      overlayVisible.value = true;
      status.value = t.update_installing;
      await _applyWithInstallRetry(
        context: context,
        updater: updater,
        apkFile: apkFile,
        version: version,
        overlayVisible: overlayVisible,
        status: status,
      );
    }
  }

  /// BUG-427/TODO-852: ask the user to grant the install permission and retry.
  /// Returns true to retry, false to give up (apk stays cached). Guards against
  /// an unmounted context (the user may return from the system setting after an
  /// Activity rebuild, which would otherwise make showAppDialog throw).
  static Future<bool> _promptInstallPermissionRetry(
    BuildContext context,
  ) async {
    if (!context.mounted) return false;
    final bool? retry = await showAppDialog<bool>(
      context: context,
      builder: (_) => const InstallPermissionRetryDialog(),
    );
    return retry ?? false;
  }

  /// BUG-427/TODO-852: drive [_applyWithInstallRetry] from a widget test
  /// without a full download session (mirrors [runExclusiveUpdateFlowForTest]).
  @visibleForTesting
  static Future<void> applyWithInstallRetryForTest({
    required BuildContext context,
    required PlatformUpdater updater,
    required File apkFile,
    required String version,
    required ValueNotifier<bool> overlayVisible,
    required ValueNotifier<String> status,
  }) {
    return _applyWithInstallRetry(
      context: context,
      updater: updater,
      apkFile: apkFile,
      version: version,
      overlayVisible: overlayVisible,
      status: status,
    );
  }

  static Future<void> _runDownloadAndInstall(
    BuildContext context,
    UpdateAsset asset,
    String version,
    PlatformUpdater updater, {
    String customProxy = '',
  }) async {
    if (updater is PackageManagedUpdater) {
      return _runManagedInstall(context, version, updater);
    }
    // 下载浮层 + 取消令牌（TODO-683/738）与互联远程触发共用同一个会话，见
    // [_UpdateDownloadSession]（update_checker_headless.dart）。
    final _UpdateDownloadSession session = _UpdateDownloadSession(
      version: version,
    )..showIn(Overlay.of(context));
    final UpdateDownloadCancellation cancellation = session.cancellation;

    HttpClient? client;
    try {
      client = _newUpdateHttpClient();
      // 下载同样走系统/环境代理（与检查一致）：直连/镜像不通时经用户代理出口下载。
      // 手填代理同检查阶段优先（TODO-871/862）：全部下载入口都把 customProxy 透到这里。
      await applyAppProxy(client, userProxy: customProxy);

      // TODO-808：把「强断在途连接」回调登记进取消令牌——用户点「取消」时立即
      // close(force: true) 断开所有在途 socket，正在 await 的建连/读流即刻抛错跳出，
      // 不再等当前候选首字节/段超时走完。finally 的 client.close() 与此关两次幂等。
      final HttpClient abortClient = client;
      cancellation.registerAbort(() => abortClient.close(force: true));

      final DownloadedUpdate result = await _downloadAssetForInstall(
        client: client,
        asset: asset,
        version: version,
        updater: updater,
        customProxy: customProxy,
        session: session,
        onProgress: session.onProgress,
        onDiagnostics: session.onDiagnostics,
        onSourceNotice: session.onSourceNotice,
      );

      if (!await session.confirmHandoff()) return;
      session.beginInstall();

      // BUG-427/TODO-852: on Android API 26+ without install permission the
      // native installApk throws PlatformException(INSTALL_PERMISSION_REQUIRED)
      // (the user is routed to the system setting). Wrap apply so that case is
      // handled in-place — keep the download session (overlay/notifiers/apk)
      // alive and let the user retry with the SAME already-downloaded apk —
      // instead of falling through to the catch below, showing
      // update_download_failed, and tearing the session + apk down (forcing a
      // re-download). Any other failure rethrows and follows the original path.
      if (context.mounted) {
        await _applyWithInstallRetry(
          context: context,
          updater: updater,
          apkFile: result.file,
          version: result.target.version,
          overlayVisible: session.overlayVisible,
          status: session.status,
        );
      } else {
        // Context torn down during download: fall back to a plain install
        // (no permission-retry UI possible without a live context). Any
        // PlatformException here surfaces through the catch below as before.
        await updater.apply(result.file, result.target.version);
      }
    } on UpdateDownloadCancelledException {
      // 用户主动取消（TODO-738）：不是失败，不记错误日志、不弹「下载失败」。
      debugPrint('[Fushi] update download cancelled by user');
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(FushiSnackBar(content: Text(t.update_cancelled)));
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'UpdateChecker.downloadAndInstall',
        e,
        stack,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text('${t.update_download_failed}: $e')),
        );
      }
    } finally {
      // TODO-808：先注销 abort 回调（避免 cancel 误关下一个 client），再常规关闭。
      // 取消路径已 close(force: true)，这里再 close() 幂等无害。
      cancellation.clearAbort();
      client?.close();
      session.dispose();
    }
  }

  /// 包管理器取回 + 部署（Flatpak），同一个下载浮层显示进度、「取消」停止等待；
  /// 部署完成后启动新版并退出本进程。
  static Future<void> _runManagedInstall(
    BuildContext context,
    String version,
    PackageManagedUpdater updater,
  ) async {
    final _UpdateDownloadSession session = _UpdateDownloadSession(
      version: version,
    );
    try {
      await HeadlessUpdateFlow._stageInSession(
        session,
        version: version,
        updater: updater,
        overlay: Overlay.of(context),
        onProgress: (_) {},
      );
      if (!await session.confirmHandoff()) return;
      session.beginInstall();
      await updater.restartIntoStagedUpdate(version);
    } on UpdateDownloadCancelledException {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(FushiSnackBar(content: Text(t.update_cancelled)));
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('UpdateChecker.managedInstall', e, stack);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(describeManagedInstallFailure(e))),
        );
      }
    } finally {
      session.dispose();
    }
  }

  /// 一个 asset 的实际下载 + 404 换 URL 重试 + 下载后 GC（UI 流与互联 host 远程更新
  /// 共用；反馈 Pp8XPyve0N 之前它是 [_runDownloadAndInstall] 里的闭包）。进度 / 诊断 /
  /// 来源降级通告经回调交给调用方，本函数不碰任何界面。
  static Future<DownloadedUpdate> _downloadAssetForInstall({
    required HttpClient client,
    required UpdateAsset asset,
    required String version,
    required PlatformUpdater updater,
    required String customProxy,
    required _UpdateDownloadSession session,
    required void Function(double value) onProgress,
    void Function(UpdateDownloadDiagnostics value)? onDiagnostics,
    void Function(String? notice)? onSourceNotice,
  }) async {
    final Directory updatesDir = await updatesDirectoryForCurrentPlatform();
    // 一个 asset 的实际下载（多镜像回退 + 分片 + 续传 + 校验全在引擎里）。抽成闭包，
    // 以便 TODO-1123 的「下载 404 → 重取 manifest 换新 URL 单次重试」复用同一套
    // 进度/诊断/取消接线，而不复制下载参数。
    final UpdateDownloadCancellation cancellation = session.cancellation;
    Future<File> downloadAsset(UpdateDownloadTarget target) {
      cancellation.throwIfCancelled();
      // 候选计划一次算清：候选序 + 用户所选来源钉在哪个候选上（钉住的来源在分片
      // 计划里是最优偏好档，见 _updateSourcePreference）+ 所选来源是否根本不适用于本资产。
      final UpdateDownloadPlan plan = resolveUpdateDownloadPlan(
        target.asset.url,
        allowRelays: mayDownloadViaRelay(target.asset, updater),
      );
      final String? notice = updateDownloadSourceUnavailableNotice(plan);
      onSourceNotice?.call(notice);
      if (notice != null) {
        ErrorLogService.instance.logDiagnostic(
          'UpdateChecker.download',
          notice,
        );
      }
      return downloadUpdateAsset(
        asset: target.asset,
        version: target.version,
        updatesDir: updatesDir,
        candidateUrls: plan.candidates,
        pinnedCandidateUrl: plan.pinnedUrl,
        openUrl: (Uri uri, Map<String, String> headers) =>
            openUpdateHttpDownload(client, uri, headers, target.version),
        onProgress: onProgress,
        onDiagnostics: (UpdateDownloadDiagnostics value) =>
            onDiagnostics?.call(value),
        onSourceFailure: (String url, Object error, StackTrace stack) {
          if (isExpectedUpdateNetworkFailure(error)) {
            // TODO-1083：预期的镜像不可达降级为诊断，不进用户可见报错日志。
            ErrorLogService.instance.logDiagnostic(
              'UpdateChecker.download',
              t.update_network_failure(
                host: hostLabelForUpdateUrl(url),
                reason: describeUpdateNetworkFailureReason(error),
              ),
            );
          } else {
            ErrorLogService.instance.log(
              'UpdateChecker.download',
              error,
              stack,
            );
          }
          debugPrint('[Fushi] download source failed ($url): $error');
        },
        cancellation: cancellation,
      );
    }

    // TODO-1123 / BUG-539 根因兜底：debug 通道的 rolling tag prune 竞态下，「检查」阶段
    // 解析出的 asset.url 可能在真正下载前被 CI 删掉 → 404。此时不再直接失败，而是重取一次
    // manifest（重走 selectAsset）拿到新 URL，与旧不同则用新 URL 单次重试。只重试一次，
    // 避免无限循环；重取仍 404 或拿不到新 URL 才把错误冒泡走原有失败路径。
    final DownloadedUpdate result = await downloadAssetWithStaleRetry(
      target: (version: version, asset: asset),
      onReplacement: session.claimReplacement,
      download: downloadAsset,
      reResolveAsset: () => _reResolveDownloadAsset(
        client: client,
        version: version,
        updater: updater,
        customProxy: customProxy,
      ),
    );

    // TODO-1149：下载完成即回收同通道旧包 / 残留 staging 根（不等下次 GC / 启动 reconcile）。
    // protect 刚下好的这个包（activeAssetFileName）——它正等安装 / handoff，绝不能被回收。
    // best-effort：GC 全程 try/catch 吞异常，失败绝不影响安装流程。
    await _cleanupOldApks(
      result.target.version,
      activeAssetFileName: updatePathLeafName(result.file.path),
    );
    cancellation.throwIfCancelled();
    return result;
  }

  /// 更新检查 / 下载用的出站 client（TODO-808：建连超时从 30s 压到 10s——死镜像 TCP
  /// 连不上时更快判死、串行回退更快）。本机 UI 流与互联远程触发
  /// （update_checker_headless.dart）共用；代理由调用方 `applyAppProxy` 现场接上。
  static HttpClient _newUpdateHttpClient() => createTrustedHttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 60);

  /// **可测的下载编排（TODO-1123 / BUG-539）**：先用 [target] 下载；若失败被
  /// [isStaleAssetDownloadFailure] 判为 404（rolling tag prune 竞态导致手里 URL 过期），
  /// 调 [reResolveAsset] 重取一次 manifest 拿到新 asset，仅当新 URL 与旧不同才用它**单次**
  /// 重试下载。非 404 失败、重取拿不到新 asset、或新 URL 与旧相同 → 原样冒泡原错误
  /// （用户仍看到既有「下载失败」处理）。只重试一次，绝不无限循环。
  ///
  /// 用注入的 [download] / [reResolveAsset] 闭包承载 HTTP，纯逻辑可单测（无需真网络）。
  @visibleForTesting
  static Future<DownloadedUpdate> downloadAssetWithStaleRetry({
    required UpdateDownloadTarget target,
    required Future<File> Function(UpdateDownloadTarget target) download,
    required Future<UpdateDownloadTarget?> Function() reResolveAsset,
    void Function(UpdateDownloadTarget target)? onReplacement,
  }) async {
    try {
      return (file: await download(target), target: target);
    } catch (error, stack) {
      if (!isStaleAssetDownloadFailure(error)) {
        Error.throwWithStackTrace(error, stack);
      }
      debugPrint(
        '[Fushi] download asset 404 (stale manifest?); re-resolving manifest',
      );
      final UpdateDownloadTarget? fresh = await reResolveAsset();
      if (fresh == null ||
          fresh.asset.url == target.asset.url ||
          (target.asset.metadataTrusted && !fresh.asset.metadataTrusted)) {
        // 重取拿不到新 asset，或 URL 未变（asset 真被删且 manifest 尚未更新）——
        // 无可重试的新目标，冒泡原始 404 走既有失败路径。原来的包可信、重取只拿到镜像说的也算
        // 拿不到：这条流可能是自动安装，不能中途换包（BUG-6474）。
        Error.throwWithStackTrace(error, stack);
      }
      debugPrint('[Fushi] retrying download with re-resolved asset url');
      onReplacement?.call(fresh);
      return (file: await download(fresh), target: fresh);
    }
  }

  /// **生产 re-resolve（TODO-1123 / BUG-539）**：下载 404 后重取本通道 release，重走
  /// [selectUpdateReleaseForCurrentPlatform] 拿到当前 [updater] 平台的最新 asset。
  ///
  /// 通道由 [version] 推断（[channelForUpdateVersion]，下载路径不显式携带 channel）。重取
  /// 用同一个已配代理的 [client]（走 [_fetchReleasesForChannel] 的镜像 manifest 优先 + API
  /// 回退）。任何失败/无匹配 → 返 null（调用方据此冒泡原始 404）。
  static Future<UpdateDownloadTarget?> _reResolveDownloadAsset({
    required HttpClient client,
    required String version,
    required PlatformUpdater updater,
    required String customProxy,
  }) async {
    try {
      final UpdateChannel channel = channelForUpdateVersion(version);
      final List<Map<String, dynamic>> releases =
          await _fetchReleasesForChannel(client, channel);
      // BUG-846：重选可能推进到下一版本；本机 seq 从下载目标 [version] 串自取
      // （预发布串自带 seq；正式版无 buildNumber 上下文 → null → 同基保守，不影响换 URL）。
      final UpdateReleaseSelection? selection =
          await selectUpdateReleaseForCurrentPlatform(
            releases,
            currentVersion: version,
            currentReleaseSeq: currentReleaseSequence(
              version: version,
              buildNumber: null,
            ),
            channel: channel,
            updater: updater,
          );
      final UpdateAsset? asset = selection?.asset;
      if (selection == null || asset == null) return null;
      return (version: selection.version, asset: asset);
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log('UpdateChecker.reResolveAsset', e, stack);
      debugPrint('[Fushi] re-resolve download asset failed: $e');
      return null;
    }
  }

  /// 启动时对账上一轮应用内安装的跨进程交接（Windows launcher / macOS 换包脚本）：先
  /// 兜底回收过期旧包，再交给本平台安装器的 [PlatformUpdater.reconcileHandoff] 对账并
  /// 回收本平台残留，门面只把与平台无关的结果渲染成对话框。没有交接的平台什么都不做。
  static Future<void> reconcilePendingInstallerHandoff(
    BuildContext context,
    String currentVersion,
  ) async {
    final PlatformUpdater updater = updaterForCurrentPlatform();
    if (!updater.hasInstallerHandoff) return;
    if (!canShowDialogFromContext(context)) {
      const String message =
          'dialog navigator unavailable before handoff marker reconcile';
      ErrorLogService.instance.log('UpdateChecker.installerHandoff', message);
      debugPrint('[Fushi] update handoff reconcile deferred: $message');
      return;
    }
    try {
      // BUG-533 根因修复：完整安装包的兜底 GC（`_cleanupOldApks` 的过期完整包回收，
      // TODO-1010）此前**只**在「检查更新」路径触发；用户关闭自动检查 / neverRemind
      // 短路时它永不跑，于是每升级一版残留的旧安装包（几百 MB）在 updates 目录里无限
      // 堆积。把兜底 GC 挂到每次启动的交接对账入口——不依赖任何用户动作，确定性回收
      // 历史堆积，也补回交接成功后一次性删除失败的漏网包。GC 自带交接待装包保护。
      await _cleanupOldApks(currentVersion);

      final Directory updatesDir = await updatesDirectoryForCurrentPlatform();
      final UpdateHandoffOutcome? outcome = await updater.reconcileHandoff(
        currentVersion: currentVersion,
        updatesDir: updatesDir,
      );
      if (outcome == null || !context.mounted) return;
      await showAppDialog<void>(
        context: context,
        barrierDismissible: outcome.installed,
        builder: (_) => UpdateHandoffResultDialog(outcome: outcome),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('UpdateChecker.installerHandoff', e, stack);
      debugPrint('[Fushi] update handoff reconcile failed: $e');
    }
  }

  static bool canShowDialogFromContext(BuildContext context) {
    if (!context.mounted) return false;
    final NavigatorState? navigator = Navigator.maybeOf(
      context,
      rootNavigator: true,
    );
    return navigator != null && navigator.mounted;
  }
}

/// stable 通道 release 列表页「最新版」入口。GitHub 对它返回 302 → 真实
/// `.../releases/tag/<tag>` 网页（**不是** API），公共 gh 代理会原样透传这个 302
/// （实测 ghfast.top 返回 302），所以纯 GFW 无代理用户也能从 `Location` 头解析出最新 tag
/// （TODO-404 / BUG-292）。与 `_fetchReleasesForChannel` 打的 `api.github.com` 形成
/// 对比：那个被镜像 403、检查注定失败。
const String kStableReleasesLatestUrl =
    'https://github.com/$kGitHubRepo/releases/latest';
const String kLegacyStableReleasesLatestUrl =
    'https://github.com/$kLegacyGitHubRepo/releases/latest';

@visibleForTesting
String stableReleasesLatestUrlForRepo(String repo) =>
    'https://github.com/$repo/releases/latest';

/// release 资产下载基址（`releases/download/<tag>/<name>` 拼在其后）。下载阶段经
/// [updateCheckUrls] 套镜像前缀；这些「下载」路径镜像真正可用（BUG-292）。
const String _kReleaseDownloadBase =
    'https://github.com/$kGitHubRepo/releases/download';

String _releaseDownloadBaseForRepo(String repo) {
  if (repo == kGitHubRepo) return _kReleaseDownloadBase;
  return 'https://github.com/$repo/releases/download';
}

/// **纯函数**：从 `releases/latest` 的 302 `Location` 头解析最新 tag。
///
/// [location] 形如 `https://github.com/owner/repo/releases/tag/v0.4.1`，也可能被镜像
/// 改写成 `https://ghfast.top/https://github.com/.../releases/tag/v0.4.1`、相对路径
/// `/owner/repo/releases/tag/v0.4.1`、或带 `?`/`#` 查询片段。安全做法：**只认
/// `releases/tag/<tag>` 这一段、丢弃域名**（防镜像把域名改写成钓鱼站后我们误信），用
/// `normalizeReleaseVersionTag` 归一化校验（非版本串返 null）。无 `releases/tag/` 段、
/// tag 段非合法版本、或入参为空 → 返 null（调用方回退 API 直连）。
@visibleForTesting
String? parseLatestTagFromRedirectLocation(String? location) {
  if (location == null) return null;
  final RegExpMatch? match = RegExp(
    r'releases/tag/(v?[^/?#]+)',
  ).firstMatch(location);
  if (match == null) return null;
  final String rawTag = Uri.decodeComponent(match.group(1)!);
  final String? normalized = normalizeReleaseVersionTag(rawTag);
  if (normalized == null || normalized.isEmpty) return null;
  // 把原始 tag 串保留下来交给下游（download URL 用原始 tag 段，含可能的前导 v），
  // 但调用方拿到这里的 [normalized] 仅用于「是否更新」判断；tag 段单独由
  // [buildStableReleaseFromTag] 处理。返回原始 tag 段（trim 后）以便拼下载 URL。
  return rawTag.trim();
}

/// **纯函数**：把 302 解析出的 stable [tag] 重建成与 GitHub API release 同构的 map，
/// 让它能直接喂给现有 [selectUpdateReleaseForCurrentPlatform] / `selectAsset` 整条链路，
/// 不在更新流程里另搞一套特例分支（TODO-404）。
///
/// 302 网页跳转拿不到 API 的 `assets` 清单与 `body`（release notes），故：
/// * `prerelease: false`、`draft: false`、`tag_name: <tag>` —— 让 stable 通道匹配通过。
/// * `assets`：用 [synthesizeStableAssetNames] 按命名规则重建（Android 全 ABI + Windows
///   setup），`browser_download_url` 拼 `releases/download/<tag>/<name>`，由 `selectAsset`
///   按平台/设备 ABI 自行挑。
/// * `body: ''`、`html_url`：notes 缺失时上层自然退化到「打开发布页」对话框。
@visibleForTesting
Map<String, dynamic> buildStableReleaseFromTag(
  String tag, {
  String repo = kGitHubRepo,
}) {
  final String trimmedTag = tag.trim();
  final String version = normalizeReleaseVersionTag(trimmedTag) ?? '';
  final List<Map<String, dynamic>> assets = <Map<String, dynamic>>[
    for (final String name in synthesizeStableAssetNames(version))
      <String, dynamic>{
        'name': name,
        'browser_download_url':
            '${_releaseDownloadBaseForRepo(repo)}/$trimmedTag/$name',
      },
  ];
  return <String, dynamic>{
    'tag_name': trimmedTag,
    'prerelease': false,
    'draft': false,
    'body': '',
    'html_url': '${stableReleasesHtmlUrlForRepo(repo)}/tag/$trimmedTag',
    'assets': assets,
  };
}

/// **纯函数**：镜像清单 [tag] 这一版的包实际挂在哪个 GitHub release 上（BUG-5579）。
///
/// 清单顶层 `tag` 是**版本印记**（`v3.4.0-debug.32865+8e2fbbf`），不一定是 release 的
/// git tag：调试版全挂在滚动 release `fushi-debug-rolling` 上，按版本印记拼出的
/// `releases/tag/<印记>` 是 404（iOS 侧载 / 不能自装的平台「打开发布页」就落在这里）。
/// 包的 `browser_download_url`（`…/releases/download/<release tag>/<name>`）才是包的
/// 真实所在，发布页 tag 从它取：优先与顶层 [tag] 同版的包，没有再看任意一个包；
/// 一个都解析不出（非 GitHub 下载地址）才退回 [tag] 本身。
@visibleForTesting
String manifestReleasePageTag(String tag, List<Map<String, dynamic>> assets) {
  String? releaseTagOf(Map<String, dynamic> asset) {
    final Object? url = asset['browser_download_url'];
    if (url is! String) return null;
    final RegExpMatch? match = _kReleaseDownloadTagPattern.firstMatch(url);
    final String? releaseTag = match?.group(1);
    return releaseTag == null || releaseTag.isEmpty ? null : releaseTag;
  }

  for (final Map<String, dynamic> asset in assets) {
    if (asset['tag'] != tag) continue;
    final String? releaseTag = releaseTagOf(asset);
    if (releaseTag != null) return releaseTag;
  }
  for (final Map<String, dynamic> asset in assets) {
    final String? releaseTag = releaseTagOf(asset);
    if (releaseTag != null) return releaseTag;
  }
  return tag;
}

final RegExp _kReleaseDownloadTagPattern = RegExp(
  r'/releases/download/([^/?#]+)/',
);

/// stable release 网页基址（`tag/<tag>` 拼其后，作为 fallback「打开发布页」目标）。
const String _kStableReleasesHtmlUrl =
    'https://github.com/$kGitHubRepo/releases';

String stableReleasesHtmlUrlForRepo(String repo) {
  if (repo == kGitHubRepo) return _kStableReleasesHtmlUrl;
  return 'https://github.com/$repo/releases';
}

/// 镜像清单文件名的**产品族**后缀（BUG-1481）。
///
/// 文件名必须是 `f(产品族, 通道)`，只按通道分会出人命：改名过渡期有两个产品从**同一个
/// GitHub 仓库**发版——桥包 `app.hibiki.reader`（bridge 分支）和本体 `app.fushi.reader`。
/// 一个仓库只有一条 `update-manifest` 分支，于是两族写进同一个文件；CI
/// `merge_update_manifest.py` 的单调 seq 守卫（TODO-1173）再把顶层 release 永久判给
/// commit 数更高的那一族，另一族的客户端从此读到的 version/tag/assets 全不是自己的，
/// 自更新**不可能成功**。
///
/// 历史文件名 `latest-<channel>.json` **冻结给 hibiki 族**：已在野的 Hibiki 客户端
/// （v1.2.0 及更早）把那个 URL 编译进了包里，改不动。Fushi 从未发过 stable/beta，
/// 让路成本为零，所以是 Fushi 换名。CI 侧真值在 `tool/publish_update_manifest.sh` 的
/// `MANIFEST_PRODUCT_SUFFIX`，两侧由
/// `fushi/test/tools/update_manifest_product_split_test.dart` 钉死。
const String kFushiManifestSuffix = '-fushi';

/// CI 发到 `update-manifest` 孤儿分支的镜像清单本通道文件名前缀（TODO-705）。
/// 路径是 `raw.githubusercontent.com/<repo>/update-manifest/latest-<channel>-fushi.json`：
/// `raw` 资源经公共 gh 代理可透传（[updateCheckUrls] 套镜像前缀），是
/// 纯 GFW 下 beta/debug 检查唯一可成功路径（`api.github.com/.../releases` 列表被镜像 403）。
const String kBetaManifestUrl =
    'https://raw.githubusercontent.com/$kGitHubRepo/update-manifest/latest-beta$kFushiManifestSuffix.json';
const String kLegacyBetaManifestUrl =
    'https://raw.githubusercontent.com/$kLegacyGitHubRepo/update-manifest/latest-beta$kFushiManifestSuffix.json';

/// debug 通道镜像清单（见 [kBetaManifestUrl]）。
const String kDebugManifestUrl =
    'https://raw.githubusercontent.com/$kGitHubRepo/update-manifest/latest-debug$kFushiManifestSuffix.json';
const String kLegacyDebugManifestUrl =
    'https://raw.githubusercontent.com/$kLegacyGitHubRepo/update-manifest/latest-debug$kFushiManifestSuffix.json';

/// 调试版流水线数据（`tool/gen_debug_pulse.py` 推到同一 `update-manifest` 分支，契约见
/// `docs/specs/2026-11-10-debug-pulse.md`）。走与镜像清单同一条 raw + 镜像通道，国内可达。
/// 只有 Fushi 族有，没有旧库回退。
const String kDebugPulseUrl =
    'https://raw.githubusercontent.com/$kGitHubRepo/update-manifest/debug-pulse$kFushiManifestSuffix.json';

/// stable 通道镜像清单（BUG-846「谁后用谁」）。CI `publish_update_manifest.sh` 的 formal 分支
/// 已生成 `latest-stable.json`（`merge_update_manifest.py` 写顶层 `releaseSequence`）。客户端读它
/// 才能拿到正式版 release sequence，与同基预发布按「谁后构建谁赢」比较；读不到（手动 GitHub
/// Release 未发 manifest）则回退 302 跳转（无 seq，同基保守不 churn）。与 beta/debug 同构。
/// **注意**：`latest-stable.json`（无后缀）是老 Hibiki 客户端的 URL，本体不得再读写它
/// （BUG-1481，见 [kFushiManifestSuffix]）。
const String kStableManifestUrl =
    'https://raw.githubusercontent.com/$kGitHubRepo/update-manifest/latest-stable$kFushiManifestSuffix.json';
const String kLegacyStableManifestUrl =
    'https://raw.githubusercontent.com/$kLegacyGitHubRepo/update-manifest/latest-stable$kFushiManifestSuffix.json';

/// 已接受过的签名清单的签名时刻（防重放，[signedManifestFloor]），由 AppModel 接到偏好。
String Function() updateManifestFloorReader = () => '';
Future<void> Function(String value) updateManifestFloorWriter =
    (String value) async {};

/// CI 生成镜像清单时识别的 schema 版本（TODO-705）。客户端只认该版本；
/// 未来结构不兼容的变更递增该号，旧客户端不识别则安全回退 API 直连。
const int kUpdateManifestSchemaVersion = 1;

/// **纯函数**：按通道返回镜像清单 URL（TODO-705 / BUG-846）。三通道均有 manifest
/// （stable 读它拿正式版 seq；读不到再回退 302）。
@visibleForTesting
String? manifestUrlForChannel(UpdateChannel channel) {
  final Map<String, String> urls = manifestUrlsForChannel(channel);
  if (urls.isEmpty) return null;
  return urls.values.first;
}

@visibleForTesting
Map<String, String> manifestUrlsForChannel(UpdateChannel channel) {
  return switch (channel) {
    UpdateChannel.beta => const <String, String>{
      kGitHubRepo: kBetaManifestUrl,
      kLegacyGitHubRepo: kLegacyBetaManifestUrl,
    },
    UpdateChannel.debug => const <String, String>{
      kGitHubRepo: kDebugManifestUrl,
      kLegacyGitHubRepo: kLegacyDebugManifestUrl,
    },
    UpdateChannel.stable => const <String, String>{
      kGitHubRepo: kStableManifestUrl,
      kLegacyGitHubRepo: kLegacyStableManifestUrl,
    },
  };
}

/// **纯函数**：把 CI 发到 `update-manifest` 分支的 `latest-<channel>.json` 原始响应体
/// 重建成与 GitHub API release 同构的 map，让它能直接喂给现有
/// [selectUpdateReleaseForCurrentPlatform] / `selectAsset` 整条链路，不在更新流程里另搭
/// 一套特例分支（TODO-705 方案 A，与 [buildStableReleaseFromTag] 同范式）。
///
/// manifest JSON 由 CI 生成，含：`schemaVersion`/`version`/`tag`/`prerelease`/`channel`/
/// `notes`/`assets[{name, browser_download_url, size, sha256}]`。重建映射：
/// * `tag_name: <tag>`、`prerelease: <prerelease>`、`draft: false` —— 让通道匹配通过。
/// * `body: <notes>` —— 从 manifest 恢复 release notes。
/// * `assets`：每项保留 `name` + **`browser_download_url`**（[UpdateAsset.fromReleaseAsset]
///   只读这个键，非 manifest 的 `url` 字段），由 `selectAsset` 按平台/设备 ABI 自行挑。
/// * `html_url`：拼发布页作为 fallback「打开发布页」目标。
///
/// **安全回退**：JSON 畸形 / 非对象 / `schemaVersion` 不等于 [kUpdateManifestSchemaVersion] /
/// 缺 `tag` / `assets` 缺合法项 → 返 null（调用方回退 API 直连，不报错）。
@visibleForTesting
Map<String, dynamic>? buildReleaseFromManifest(
  String body, {
  String repo = kGitHubRepo,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {
    return null;
  }
  if (decoded is! Map<String, dynamic>) return null;

  final Object? schemaVersion = decoded['schemaVersion'];
  if (schemaVersion is! int || schemaVersion != kUpdateManifestSchemaVersion) {
    return null;
  }

  final Object? tagRaw = decoded['tag'];
  if (tagRaw is! String) return null;
  final String tag = tagRaw.trim();
  if (tag.isEmpty) return null;

  final String body0 = decoded['notes'] is String
      ? decoded['notes'] as String
      : '';
  final bool prerelease = decoded['prerelease'] == true;
  // TODO-1205 / BUG-846：透传顶层 `releaseSequence`（CI `merge_update_manifest.py` 写的
  // 全平台最大 seq）。正式版无预发布串带不了 seq，跨轨「谁后用谁」比较全靠它。
  final Object? topReleaseSeq = decoded['releaseSequence'];

  final List<Map<String, dynamic>> assets = <Map<String, dynamic>>[];
  final Object? assetsRaw = decoded['assets'];
  if (assetsRaw is List<dynamic>) {
    for (final Object? entry in assetsRaw) {
      if (entry is! Map<String, dynamic>) continue;
      final Object? name = entry['name'];
      final Object? downloadUrl = entry['browser_download_url'];
      if (name is! String || name.isEmpty) continue;
      if (downloadUrl is! String || downloadUrl.isEmpty) continue;
      final Map<String, dynamic> asset = <String, dynamic>{
        'name': name,
        'browser_download_url': downloadUrl,
      };
      // TODO-1205：透传 CI `merge_update_manifest.py` `_stamp` 写的 per-asset 印记（version/
      // tag/releaseSequence）。之前只留 name+url 丢了它们，客户端只能用顶层 tag（全平台
      // 最大 seq）判更新，落后平台被误判死循环；下游 UpdateAsset 读 version 按 asset 版本判。
      final Object? assetVersion = entry['version'];
      if (assetVersion is String && assetVersion.trim().isNotEmpty) {
        asset['version'] = assetVersion.trim();
      }
      final Object? assetTag = entry['tag'];
      if (assetTag is String && assetTag.trim().isNotEmpty) {
        asset['tag'] = assetTag.trim();
      }
      final Object? assetSeq = entry['releaseSequence'];
      if (assetSeq is int) {
        asset['releaseSequence'] = assetSeq;
      }
      // 包带的用户库 schema：选包时拒绝比本机低的（装上会因「库比程序新」打不开）。
      final Object? assetDbSchema = entry['dbSchemaVersion'];
      if (assetDbSchema is int) {
        asset['dbSchemaVersion'] = assetDbSchema;
      }
      // 下载校验与 Windows 提权安装都靠这份哈希，丢了就等于没有校验（BUG-6455）。
      // 格式由 UpdateAsset.fromReleaseAsset 统一规范化。
      for (final String key in const <String>['size', 'sha256']) {
        if (entry[key] != null) asset[key] = entry[key];
      }
      assets.add(asset);
    }
  }
  if (assets.isEmpty) return null;

  return <String, dynamic>{
    'tag_name': tag,
    'prerelease': prerelease,
    'draft': false,
    'body': body0,
    'html_url':
        '${stableReleasesHtmlUrlForRepo(repo)}/tag/'
        '${manifestReleasePageTag(tag, assets)}',
    if (topReleaseSeq is int) 'releaseSequence': topReleaseSeq,
    'assets': assets,
  };
}

/// [url] 是否是本仓库（含改名前的仓名）某个 release 上名为 [name] 的资产的 GitHub 直链。
@visibleForTesting
bool isOwnReleaseAssetUrl(String name, String url) {
  final Uri? uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host != 'github.com' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  final List<String> segments = uri.pathSegments;
  return segments.length == 6 &&
      kGitHubRepoFallbacks.contains(
        '${segments[0]}/${segments[1]}'.toLowerCase(),
      ) &&
      segments[2] == 'releases' &&
      segments[3] == 'download' &&
      segments[4].isNotEmpty &&
      !segments[4].contains('/') &&
      segments[5] == name;
}

/// 拉到的 release 进入选包之前的唯一关口，清单 / GitHub API / 302 三条来源都经它：
///
/// * 丢掉下载地址不在本仓库 release 上的资产，发布页地址同样只认本仓库——这些字段来自网络，
///   决定用户装什么、打开哪个网页；
/// * 给每个资产盖上来源印记（[kAssetMetadataTrustedKey]）。[trusted] = 响应的来源可信
///   （[UpdateOrigin.trusted]），或清单已验签；第三方镜像转述的为 false，此后只提示、不自动安装，见 [UpdateAsset.metadataTrusted]
///   的各个读取处。漏经本关口的 release 没有印记，按不可信处理。
@visibleForTesting
Map<String, dynamic> admitFetchedRelease(
  Map<String, dynamic> release, {
  required bool trusted,
}) {
  final Object? page = release['html_url'];
  return <String, dynamic>{
    ...release,
    'html_url': page is String && _isOwnReleasePageUrl(page)
        ? page
        : '$_kStableReleasesHtmlUrl/tag/${release['tag_name']}',
    'assets': <Map<String, dynamic>>[
      for (final Map<String, dynamic> asset
          in (release['assets'] as List<dynamic>? ?? const <dynamic>[])
              .whereType<Map<String, dynamic>>())
        if ((asset['name'], asset['browser_download_url']) case (
          final String name,
          final String url,
        ) when isOwnReleaseAssetUrl(name, url))
          <String, dynamic>{...asset, kAssetMetadataTrustedKey: trusted},
    ],
  };
}

bool _isOwnReleasePageUrl(String url) => kGitHubRepoFallbacks.any(
  (String repo) =>
      url.toLowerCase().startsWith('https://github.com/$repo/releases/'),
);

/// [asset] 能否经第三方镜像下载：手里有可信哈希，或系统安装时自己验签。
@visibleForTesting
bool mayDownloadViaRelay(UpdateAsset asset, PlatformUpdater updater) =>
    (asset.metadataTrusted && asset.sha256Digest != null) ||
    updater.systemVerifiesPackage;

class _StableRedirectTag {
  const _StableRedirectTag({
    required this.repo,
    required this.tag,
    required this.origin,
  });

  final String repo;
  final String tag;
  final UpdateOrigin origin;
}

@visibleForTesting
Future<UpdateReleaseSelection?> selectUpdateReleaseForCurrentPlatform(
  List<Map<String, dynamic>> releases, {
  required String currentVersion,
  // BUG-846「谁后用谁」：本机 release sequence（跨轨全序比较用）。null = 取不到（同基保守）。
  int? currentReleaseSeq,
  required UpdateChannel channel,
  required PlatformUpdater updater,
  // 本机用户库 schema。远端 asset 带的 `dbSchemaVersion` 比它低就不是可装的更新：装上后
  // 用户库比程序新，app 拒绝打开（FushiDatabaseDowngradeException）。默认取本构建常量——
  // 程序能跑到检查更新这一步，库就已经是这个版本。
  int localDbSchemaVersion = kFushiDbSchemaVersion,
}) async {
  // BUG-846：合集是多轨并集（beta/debug 用户会同时拿到 stable/beta/debug 的 latest），
  // 必须先按「最新优先」排序再取第一个可用于本平台的更新，否则按拉取顺序会误选更旧的
  // release（如 beta 用户 beta 轨已到 1.3.0-beta.1，却因 stable 1.2.0 排在前而误选 1.2.0）。
  // 排序键=「谁后构建谁赢」：基版本降序 → 同基按 release sequence 降序（三通道同尺，正式版
  // seq 从 manifest 顶层 releaseSequence 取，预发布 seq 即版本串尾号）。与 isUpdateVersionNewer
  // 同尺，消除「排序偏预发布轨 vs 判据偏正式版」不一致这个乒乓根源。
  final List<Map<String, dynamic>> ordered =
      releases
          .where(
            (Map<String, dynamic> r) => releaseEligibleForChannel(r, channel),
          )
          .toList()
        ..sort((Map<String, dynamic> a, Map<String, dynamic> b) {
          final String va =
              normalizeReleaseVersionTag(a['tag_name'] as String? ?? '') ?? '';
          final String vb =
              normalizeReleaseVersionTag(b['tag_name'] as String? ?? '') ?? '';
          // 降序：新的在前。seq 从各自 release map 顶层取（正式版 302 回退无 → null）。
          final int recency = compareReleaseRecency(
            vb,
            va,
            seqA: b['releaseSequence'] as int?,
            seqB: a['releaseSequence'] as int?,
          );
          if (recency != 0) return recency;
          // 同一次构建（同基同序号）出了多个轨道的包：优先用户自己的轨道，不让用户在
          // 同版本下被悄悄换到另一条发布通道。稳定排序保原序时合集里排在前面的 stable
          // 会胜出，把 debug 通道用户换进正式版（2026-10-18 用户实测 3.0.0 vs
          // 3.0.0-debug.19763）。复习（`ModuleId.srs`）现在各轨道都有、不按轨道屏蔽。
          return releaseTrackRank(
            vb,
            channel,
          ).compareTo(releaseTrackRank(va, channel));
        });

  UpdateReleaseSelection? fallback;
  for (final Map<String, dynamic> release in ordered) {
    final String? topVersion = normalizeReleaseVersionTag(
      release['tag_name'] as String? ?? '',
    );
    if (topVersion == null || topVersion.isEmpty) continue;
    // 粗过滤：顶层 tag 是全平台最大 seq（TODO-1173），连它都不比本机新，
    // 本 release 对任何平台都无更新。保留这层既避开 up-to-date 时多余的 selectAsset。
    // BUG-846：远端 seq 用本 release 顶层 releaseSequence（正式版无预发布串靠它）。
    if (!isUpdateVersionNewer(
      topVersion,
      currentVersion,
      channel,
      remoteSeq: release['releaseSequence'] as int?,
      localSeq: currentReleaseSeq,
    )) {
      continue;
    }

    final List<Map<String, dynamic>> assetMaps =
        (release['assets'] as List<dynamic>? ?? <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .toList(growable: false);
    // BUG-846：asset 命名按 release **自身所属轨道**过滤（stable 包无 `-debug.` 后缀，
    // debug 包才有），故 selectAsset 传 release 自身轨道而非用户通道——否则 debug 用户
    // 处理并入合集的 stable release 时，会因 stable 包不含 `-debug.` 后缀被误拒、选不到包。
    // 「这个 release 属于哪个合集」的准入已由 releaseEligibleForChannel 在上面把关。
    final UpdateChannel releaseTrack = channelForUpdateVersion(topVersion);
    final UpdateAsset? asset = await updater.selectAsset(
      assetMaps,
      channel: releaseTrack,
    );

    // TODO-1205：用**所选 asset 自身版本**判更新 + 显示，而非顶层 tag（全平台最大 seq）。
    // 顶层 6636 但安卓 asset=6621==本机时，用顶层会「有更新」→装回 6621→再提示的死循环。
    // 无版本印记（API/合成 stable/旧 manifest）→ fail-open 回退顶层。平台通用，非安卓特例。
    final String? assetVersion = asset == null
        ? null
        : normalizeReleaseVersionTag(asset.version ?? '');
    final String effectiveVersion = assetVersion ?? topVersion;
    if (asset != null &&
        !isUpdateVersionNewer(
          effectiveVersion,
          currentVersion,
          channel,
          remoteSeq: release['releaseSequence'] as int?,
          localSeq: currentReleaseSeq,
        )) {
      // 顶层更新但本平台 asset 已是本机版本（或更旧）→ 对本机不是更新，跳过。
      continue;
    }

    // 不论发布序号 / 基版本怎么判，带的用户库 schema 比本机低的包一律不推：装上后库比
    // 程序新、打不开。典型：调试版用户已迁到新 schema，正式版从更早的提交构建
    // （或序号 / 清单缺失时退回基版本比较）。
    final int? assetDbSchema = asset?.dbSchemaVersion;
    if (assetDbSchema != null && assetDbSchema < localDbSchemaVersion) {
      continue;
    }

    final UpdateReleaseSelection selection = UpdateReleaseSelection(
      release: release,
      version: effectiveVersion,
      releaseNotes: release['body'] as String? ?? '',
      asset: asset,
    );
    if (asset != null) return selection;
    // Self-installing platforms must ignore wrong-platform releases instead of
    // treating independent Android/Windows workflow run numbers as comparable.
    if (!updater.supportsInAppInstall) fallback ??= selection;
  }
  return fallback;
}

/// 「本版新内容」页数据源（拉取本仓库历史发布说明）：拉取本仓库全部
/// GitHub releases（含各版本 `tag_name` / `published_at` / Markdown `body` /
/// `prerelease` 标记 / `html_url`），复用与「检查更新」完全相同的私有 HTTP 管线
/// （[UpdateChecker._httpGetStringFromGitHubRepos]）——自动继承多镜像回退、系统/自定义
/// 代理注入（[applyAppProxy]）、每候选整体超时、`kGitHubRepoFallbacks` 旧库回退。
/// `draft` 草稿被过滤（未发布，用户不该看到）。
///
/// ⚠️ `api.github.com/.../releases` 列表 API 经任何公共 gh 代理都会 403（BUG-292），
/// 且无 302 网页等价物，故纯 GFW 无代理环境会拿到空列表；网络/解析异常同样收敛为
/// 空列表（记诊断日志、不抛）。返回空列表对 UI 一律等价于「无数据」，调用方给
/// 「拉取失败/请检查网络或代理」空态并提供「打开发布页」逃生口即可。
Future<List<Map<String, dynamic>>> fetchAllGitHubReleases({
  String customProxy = '',
  int perPage = 30,
}) async {
  final HttpClient client = createTrustedHttpClient()
    ..connectionTimeout = const Duration(seconds: 10);
  try {
    await applyAppProxy(client, userProxy: customProxy);
    final UpdateCheckResponse? response =
        await UpdateChecker._httpGetStringFromGitHubRepos(
          client,
          (String repo) =>
              'https://api.github.com/repos/$repo/releases?per_page=$perPage',
          headers: const <String, String>{
            'Accept': 'application/vnd.github+json',
          },
        );
    if (response == null) return const <Map<String, dynamic>>[];
    return parseGitHubReleasesResponse(response.body);
  } catch (e, stack) {
    ErrorLogService.instance.log('fetchAllGitHubReleases', e, stack);
    return const <Map<String, dynamic>>[];
  } finally {
    client.close();
  }
}

/// 拉调试版流水线数据（[kDebugPulseUrl]）的原始响应体。复用检查更新的私有 HTTP
/// 管线：直连 + 镜像并发竞速、系统 / 自定义代理、每候选超时。全失败返回 null（调用方
/// 显示「拉取失败」），异常收敛为 null 并记日志。
Future<String?> fetchDebugPulseBody({String customProxy = ''}) async {
  final HttpClient client = createTrustedHttpClient()
    ..connectionTimeout = const Duration(seconds: 10);
  try {
    await applyAppProxy(client, userProxy: customProxy);
    return (await UpdateChecker._httpGetString(client, kDebugPulseUrl))?.body;
  } catch (e, stack) {
    ErrorLogService.instance.log('fetchDebugPulseBody', e, stack);
    return null;
  } finally {
    client.close();
  }
}

/// 解析 GitHub `releases` 列表 API 响应体（[fetchAllGitHubReleases] 的纯解析核心，
/// 抽出便于单测）：期望顶层是 release 对象数组，逐元素保留 `Map`，只留
/// [isAppVersionRelease]（与检查更新同一判据：tag 是版本号、非草稿）——同仓库里只挂资产的
/// `vendored-binaries` / `flutter-engine-*` / 模型等 release 不是 app 版本，不进发布说明；
/// 顶层非数组（如错误对象 `{"message":...}`）返回空列表。**不吞 JSON 语法
/// 错误**——`jsonDecode` 抛出交由调用方的 try 收敛为空列表并记日志。
@visibleForTesting
List<Map<String, dynamic>> parseGitHubReleasesResponse(String body) {
  final dynamic decoded = jsonDecode(body);
  if (decoded is! List) return const <Map<String, dynamic>>[];
  return decoded
      .whereType<Map<String, dynamic>>()
      .where(isAppVersionRelease)
      .toList(growable: false);
}

part of 'update_checker.dart';

/// 一次更新下载在本机上的界面状态：进度 / 状态文案 / 诊断 / 来源降级通告 / 浮层可见性，
/// 外加取消令牌与下载浮层本身。
///
/// 本机「发现新版本 → 下载」（[UpdateChecker._runDownloadAndInstall]）与互联远程触发
/// （[HeadlessUpdateFlow.downloadAndApply]，反馈 Pp8XPyve0N）共用这一份：两条流在本机
/// 上看到的是同一个下载浮层、同一个「取消」按钮——远程触发不另写一套界面，host 上正在
/// 阅读 / 播放的人也能看见并中止一次别的设备发起的更新。
class _UpdateDownloadSession {
  /// [cancellation] 由调用方给时与调用方共享同一个取消令牌（控制通道
  /// `fushi_cli update cancel` 与浮层「取消」按的是同一个）。
  ///
  /// 会话按 [version] 登记进 [UpdateChecker._activeDownloadSessions]，[dispose] 时注销
  /// （BUG-5168）：浮层点「隐藏」后，再点「检查更新」要能把这一个会话的浮层拉回来，
  /// 而不是只回一句「正在下载」、进度再也看不到。
  _UpdateDownloadSession({
    required String version,
    UpdateDownloadCancellation? cancellation,
  }) : _registryKey = UpdateChecker._updateFlowKey(version),
       channel = channelForUpdateVersion(version),
       // 体感快修（TODO-683）：进下载前显「正在连接更新源…」，首个进度/诊断信号到达再翻
       // 「正在下载更新…」。GFW 下坏候选累积超时期间不再让用户盯着「下载中 0%」误以为卡死。
       status = ValueNotifier<String>(t.update_connecting),
       cancellation = cancellation ?? UpdateDownloadCancellation() {
    _statusController = UpdateDownloadStatusController(status);
    UpdateChecker._activeDownloadSessions[_registryKey] = this;
  }

  final String _registryKey;

  /// 这次下载的目标版本属于哪条更新时间线（HBK-AUDIT-230）。手动「检查更新」只拉回
  /// 与它要查的通道相同的会话：stable 下载在途时，调试版面板显式按 debug 查，不能被
  /// stable 浮层截走。
  UpdateChannel channel;
  String? _replacementKey;
  bool _installing = false;

  /// 旧版本流程仍须互斥，重选后也要占住新版本，直到整个安装交接结束。
  void claimReplacement(UpdateDownloadTarget target) {
    cancellation.throwIfCancelled();
    final String key = UpdateChecker._updateFlowKey(target.version);
    if (key == _registryKey) return;
    if (UpdateChecker._activeUpdateFlows.containsKey(key)) {
      throw StateError('update flow for ${target.version} already active');
    }
    UpdateChecker._activeUpdateFlows[key] =
        UpdateChecker._activeUpdateFlows[_registryKey]!;
    UpdateChecker._activeDownloadSessions[key] = this;
    _replacementKey = key;
    channel = channelForUpdateVersion(target.version);
  }

  /// 装更新会结束本进程：有不可中断的任务在跑先问一句（问的时候收起浮层，不挡着框）。
  /// false = 用户要等任务做完；下好的包留着，下次「检查更新」直接用。
  Future<bool> confirmHandoff() async {
    if (!UserExitGate.wouldAsk) return true;
    final bool shown = overlayVisible.value;
    overlayVisible.value = false;
    final bool confirmed = await UserExitGate.confirmExit();
    if (confirmed) overlayVisible.value = shown;
    return confirmed;
  }

  /// 交接只在这里发生。即使取消发生在哈希、改名或清理期间，也不能进入安装器。
  void beginInstall() {
    cancellation.throwIfCancelled();
    _installing = true;
    cancellation.clearAbort();
    _entry?.markNeedsBuild();
    status.value = t.update_installing;
  }

  final ValueNotifier<double> progress = ValueNotifier<double>(0);
  final ValueNotifier<String> status;
  late final UpdateDownloadStatusController _statusController;
  final ValueNotifier<UpdateDownloadDiagnostics?> diagnostics =
      ValueNotifier<UpdateDownloadDiagnostics?>(null);

  /// 「本次没用上你选的下载来源」通告：所选来源对某些资产解析不出候选（旧仓库直链 /
  /// 第三方 host / 镜像前缀已下线）时行为上照常回退，但降级必须看得见，否则用户会以为
  /// 自己锁定了 Cloudflare（见 [UpdateDownloadPlan.preferenceUnavailable]）。
  final ValueNotifier<String?> sourceNotice = ValueNotifier<String?>(null);
  final ValueNotifier<bool> overlayVisible = ValueNotifier<bool>(true);

  /// 取消令牌（TODO-738）：浮层「取消」按下后置位，下载引擎在候选边界看到即中断。
  final UpdateDownloadCancellation cancellation;
  OverlayEntry? _entry;

  /// 把下载浮层插进 [overlay]（一个会话只插一次）。
  void showIn(OverlayState overlay) {
    if (_entry != null) return;
    final OverlayEntry entry = OverlayEntry(
      builder: (BuildContext _) => ValueListenableBuilder<bool>(
        valueListenable: overlayVisible,
        builder: (BuildContext _, bool visible, Widget? __) {
          if (!visible) return const SizedBox.shrink();
          return _DownloadOverlay(
            progress: progress,
            status: status,
            notice: sourceNotice,
            diagnostics: diagnostics,
            onHide: () => overlayVisible.value = false,
            onCancel: _installing ? null : requestCancel,
          );
        },
      ),
    );
    _entry = entry;
    overlay.insert(entry);
  }

  /// 把点过「隐藏」的浮层重新显示出来（进度等状态都在会话里，原样保留）。
  /// 返回 false = 这个会话在本机没有浮层（互联远程触发时 host 没给 overlay），调用方
  /// 照旧给文字反馈。
  bool reveal() {
    if (_entry == null) return false;
    overlayVisible.value = true;
    return true;
  }

  /// 立即给反馈：置「正在取消…」并请求取消；引擎在下一个候选边界中断。
  void requestCancel() {
    if (_installing) return;
    cancellation.cancel();
    status.value = t.update_cancelling;
  }

  /// 首个真实进度（>0 = 已有字节落盘）才翻「下载中」；onProgress(0) 是请求前的初始
  /// 占位，不能据它过早翻、否则 connecting 几乎不可见（失去体感意义）。
  void onProgress(double value) {
    if (value > 0) _statusController.onFirstByte();
    progress.value = value;
  }

  /// 诊断里 receivedBytes>0 同样表示已有字节到达，作为翻「下载中」的等价信号
  /// （某些路径 diagnostics 比 onProgress 先携带非零字节，如续传起点）。
  void onDiagnostics(UpdateDownloadDiagnostics value) {
    if (value.receivedBytes > 0) _statusController.onFirstByte();
    diagnostics.value = value;
  }

  void onSourceNotice(String? notice) => sourceNotice.value = notice;

  void dispose() {
    if (identical(UpdateChecker._activeDownloadSessions[_registryKey], this)) {
      UpdateChecker._activeDownloadSessions.remove(_registryKey);
    }
    final String? replacement = _replacementKey;
    if (replacement != null &&
        identical(UpdateChecker._activeDownloadSessions[replacement], this)) {
      UpdateChecker._activeDownloadSessions.remove(replacement);
      UpdateChecker._activeUpdateFlows.remove(replacement);
    }
    _entry?.remove();
    _entry = null;
    progress.dispose();
    status.dispose();
    diagnostics.dispose();
    sourceNotice.dispose();
    overlayVisible.dispose();
  }
}

/// 测试缝：在 [overlay] 里开一个真实的下载会话浮层（与生产同一个
/// [_UpdateDownloadSession]，同样按 [version] 登记），返回它的取消令牌、进度入口与
/// 收尾函数。
@visibleForTesting
({
  UpdateDownloadCancellation cancellation,
  void Function(double progress) onProgress,
  void Function() beginInstall,
  void Function(UpdateDownloadTarget target) claimReplacement,
  void Function() dispose,
})
showUpdateDownloadSessionForTest(
  OverlayState overlay, {
  String version = 'test',
}) {
  final _UpdateDownloadSession session = _UpdateDownloadSession(
    version: version,
  )..showIn(overlay);
  return (
    cancellation: session.cancellation,
    onProgress: session.onProgress,
    beginInstall: session.beginInstall,
    claimReplacement: session.claimReplacement,
    dispose: session.dispose,
  );
}

/// 一次「查新版本」的结果（[HeadlessUpdateFlow.checkAvailableUpdate]）。
class HeadlessUpdateCheck {
  const HeadlessUpdateCheck({
    required this.version,
    required this.asset,
    required this.releaseNotes,
    required this.htmlUrl,
  });

  /// 本平台可装的版本（per-平台 effective 版本，与「发现新版本」对话框同源）。
  final String version;

  /// null = 有新版但本平台没有可应用内安装的包。
  final UpdateAsset? asset;

  /// 更新说明（release body，Markdown）。
  final String releaseNotes;

  /// 发布页 URL。
  final String? htmlUrl;
}

/// 版本取选包器的有效版本，旧清单中的资产可能没有独立版本字段。
typedef UpdateDownloadTarget = ({String version, UpdateAsset asset});

/// 同一个结果贯穿下载、缓存、回执和安装，404 重选不能只替换文件。
typedef DownloadedUpdate = ({UpdateDownloadTarget target, File file});

/// 这次更新要由本机的人在对话框里发起（[HeadlessUpdateFlow.downloadAndApply]）。
class UpdateNeedsLocalConfirmation implements Exception {
  const UpdateNeedsLocalConfirmation();

  @override
  String toString() => t.update_confirm_on_device;
}

/// 不经「发现新版本」对话框的更新入口（互联 host 远程更新，反馈 Pp8XPyve0N）。
///
/// 与本机 UI 流同一条拉取 / 选包 / 比较链路、同一把版本级互斥锁、同一条下载引擎与
/// 同一个下载浮层（[_UpdateDownloadSession]），只是由别的设备发起、没有调用方 context。
abstract final class HeadlessUpdateFlow {
  /// 查一次本平台可装的新版本（不弹任何对话框）。
  ///
  /// 与 [UpdateChecker.scheduleCheck] 同一条链路（`_fetchReleasesForChannel` →
  /// [selectUpdateReleaseForCurrentPlatform] → [isUpdateVersionNewer]）。返回 null =
  /// 已是最新 / 没有匹配 release；asset 为 null = 有新版但本平台没有可应用内安装的包。
  /// 网络失败照常抛出。
  static Future<({String version, UpdateAsset? asset})?>
  resolveAvailableUpdate({
    required String currentVersion,
    String? currentBuildNumber,
    required UpdateChannel channel,
    String customProxy = '',
    PlatformUpdater? updater,
  }) async {
    final HeadlessUpdateCheck? check = await checkAvailableUpdate(
      currentVersion: currentVersion,
      currentBuildNumber: currentBuildNumber,
      channel: channel,
      customProxy: customProxy,
      updater: updater,
    );
    if (check == null) return null;
    return (version: check.version, asset: check.asset);
  }

  /// 同 [resolveAvailableUpdate]，另带更新说明与发布页（控制通道 `update check`）。
  /// [cacheWriter] 非 null 时与 [UpdateChecker.scheduleCheck] 一样把结果写回检查缓存
  /// （设置页「立即检查更新」下次的乐观提示读它）。
  static Future<HeadlessUpdateCheck?> checkAvailableUpdate({
    required String currentVersion,
    String? currentBuildNumber,
    required UpdateChannel channel,
    String customProxy = '',
    PlatformUpdater? updater,
    UpdateCheckCacheWriter? cacheWriter,
  }) async {
    final PlatformUpdater platformUpdater =
        updater ?? updaterForCurrentPlatform();
    channel = platformUpdater.installedChannel ?? channel;
    final int? localSeq = currentReleaseSequence(
      version: currentVersion,
      buildNumber: currentBuildNumber,
    );
    final HttpClient client = UpdateChecker._newUpdateHttpClient();
    try {
      await applyAppProxy(client, userProxy: customProxy);
      final List<Map<String, dynamic>> releases =
          await UpdateChecker._fetchReleasesForChannel(client, channel);
      final UpdateReleaseSelection? selection =
          await selectUpdateReleaseForCurrentPlatform(
            releases,
            currentVersion: currentVersion,
            currentReleaseSeq: localSeq,
            channel: channel,
            updater: platformUpdater,
          );
      if (selection == null || selection.version.isEmpty) return null;
      if (cacheWriter != null) {
        await cacheWriter(
          UpdateCheckCacheEntry(
            lastCheckEpochMs: DateTime.now().toUtc().millisecondsSinceEpoch,
            latestTag: selection.version,
            htmlUrl: selection.htmlUrl ?? '',
            channel: channel,
          ),
        );
      }
      if (!isUpdateVersionNewer(
        selection.version,
        currentVersion,
        channel,
        remoteSeq: selection.release['releaseSequence'] as int?,
        localSeq: localSeq,
      )) {
        return null;
      }
      return HeadlessUpdateCheck(
        version: selection.version,
        asset: selection.asset,
        releaseNotes: selection.releaseNotes,
        htmlUrl: selection.htmlUrl,
      );
    } finally {
      client.close();
    }
  }

  /// [version] 这一版是否已有更新流在途（对话框开着 / 正在下载安装）。
  static bool isActive(String version) => UpdateChecker._activeUpdateFlows
      .containsKey(UpdateChecker._updateFlowKey(version));

  /// 下载并安装 [asset]。
  ///
  /// [overlay] 非 null 时在本机显示与 UI 流同一个下载浮层：本机的人看得见进度，也能点
  /// 「取消」中止（取消以 [UpdateDownloadCancelledException] 抛给调用方）。桌面 apply
  /// 会退出本进程由安装器接班重启；Android apply 拉起系统安装确认（缺「安装未知应用」
  /// 权限时抛 `INSTALL_PERMISSION_REQUIRED`，原样抛给调用方）。已有同版本流在途时抛
  /// [StateError]。包信息只有第三方镜像给出（[UpdateAsset.metadataTrusted] 为 false）时抛
  /// [UpdateNeedsLocalConfirmation]：这条流没有本机的人确认，不能装镜像说的包（BUG-6474）。
  static Future<void> downloadAndApply({
    required UpdateAsset asset,
    required String version,
    required PlatformUpdater updater,
    String customProxy = '',
    OverlayState? overlay,
    required void Function(double progress) onProgress,
    required void Function(UpdateDownloadTarget target) onInstalling,
  }) {
    if (!asset.metadataTrusted) throw const UpdateNeedsLocalConfirmation();
    if (isActive(version)) {
      throw StateError('update flow for $version already active');
    }
    return UpdateChecker._runExclusiveUpdateFlow(
      UpdateChecker._updateFlowKey(version),
      () async {
        final _UpdateDownloadSession session = _UpdateDownloadSession(
          version: version,
        );
        try {
          if (updater is PackageManagedUpdater) {
            await _stageInSession(
              session,
              version: version,
              updater: updater,
              overlay: overlay,
              onProgress: onProgress,
            );
            UserExitGate.refuseUnattended();
            session.beginInstall();
            onInstalling((version: version, asset: asset));
            await updater.restartIntoStagedUpdate(version);
            return;
          }
          final DownloadedUpdate result = await _downloadInSession(
            session,
            asset: asset,
            version: version,
            updater: updater,
            customProxy: customProxy,
            overlay: overlay,
            onProgress: onProgress,
          );
          UserExitGate.refuseUnattended();
          session.beginInstall();
          onInstalling(result.target);
          await updater.apply(result.file, result.target.version);
        } finally {
          session.dispose();
        }
      },
    );
  }

  /// 只下载、不安装（控制通道 `update download`）：与 [downloadAndApply] 同一条下载
  /// 引擎、同一把版本级互斥锁、同一个下载浮层；安装另由 [PlatformUpdater.apply] 接
  /// （`update install`）。
  ///
  /// [cancellation] 与浮层「取消」共用：任一处取消都以
  /// [UpdateDownloadCancelledException] 抛给调用方。已有同版本流在途时抛 [StateError]。
  static Future<DownloadedUpdate> download({
    required UpdateAsset asset,
    required String version,
    required PlatformUpdater updater,
    String customProxy = '',
    OverlayState? overlay,
    UpdateDownloadCancellation? cancellation,
    required void Function(double progress) onProgress,
  }) async {
    if (isActive(version)) {
      throw StateError('update flow for $version already active');
    }
    DownloadedUpdate? outFile;
    await UpdateChecker._runExclusiveUpdateFlow(
      UpdateChecker._updateFlowKey(version),
      () async {
        final _UpdateDownloadSession session = _UpdateDownloadSession(
          version: version,
          cancellation: cancellation,
        );
        try {
          outFile = await _downloadInSession(
            session,
            asset: asset,
            version: version,
            updater: updater,
            customProxy: customProxy,
            overlay: overlay,
            onProgress: onProgress,
          );
        } finally {
          session.dispose();
        }
      },
    );
    cancellation?.throwIfCancelled();
    return outFile!;
  }

  /// 包管理器平台（[PackageManagedUpdater]，Linux Flatpak）的「下载」= 包管理器拉取并
  /// 部署，新版下次启动生效（控制通道 `update download`）。与 [download] 同一把版本级
  /// 互斥锁、同一个下载浮层：app 里的更新对话框与控制通道不会对同一版并发发起两次
  /// portal `Update`（portal 对第二次直接回 "Already installing"）。
  ///
  /// [cancellation] 与浮层「取消」共用。已有同版本流在途时抛 [StateError]。
  static Future<void> stage({
    required String version,
    required PackageManagedUpdater updater,
    OverlayState? overlay,
    UpdateDownloadCancellation? cancellation,
    required void Function(double progress) onProgress,
  }) {
    if (isActive(version)) {
      throw StateError('update flow for $version already active');
    }
    return UpdateChecker._runExclusiveUpdateFlow(
      UpdateChecker._updateFlowKey(version),
      () async {
        final _UpdateDownloadSession session = _UpdateDownloadSession(
          version: version,
          cancellation: cancellation,
        );
        try {
          await _stageInSession(
            session,
            version: version,
            updater: updater,
            overlay: overlay,
            onProgress: onProgress,
          );
        } finally {
          session.dispose();
        }
      },
    );
  }

  /// [downloadAndApply] / [stage] 共用的包管理器部署段（浮层、进度接线、取消）。
  static Future<void> _stageInSession(
    _UpdateDownloadSession session, {
    required String version,
    required PackageManagedUpdater updater,
    required OverlayState? overlay,
    required void Function(double progress) onProgress,
  }) async {
    if (overlay != null && overlay.mounted) session.showIn(overlay);
    await updater.stage(
      version,
      onProgress: (double value) {
        session.onProgress(value);
        onProgress(value);
      },
      cancellation: session.cancellation,
    );
    session.cancellation.throwIfCancelled();
  }

  /// [downloadAndApply] / [download] 共用的下载段（浮层、代理、强断、进度接线）。
  static Future<DownloadedUpdate> _downloadInSession(
    _UpdateDownloadSession session, {
    required UpdateAsset asset,
    required String version,
    required PlatformUpdater updater,
    required String customProxy,
    required OverlayState? overlay,
    required void Function(double progress) onProgress,
  }) async {
    if (overlay != null && overlay.mounted) session.showIn(overlay);
    final UpdateDownloadCancellation cancellation = session.cancellation;
    final HttpClient client = UpdateChecker._newUpdateHttpClient();
    try {
      await applyAppProxy(client, userProxy: customProxy);
      cancellation.registerAbort(() => client.close(force: true));
      return await UpdateChecker._downloadAssetForInstall(
        client: client,
        asset: asset,
        version: version,
        updater: updater,
        customProxy: customProxy,
        session: session,
        onProgress: (double value) {
          session.onProgress(value);
          onProgress(value);
        },
        onDiagnostics: session.onDiagnostics,
        onSourceNotice: session.onSourceNotice,
      );
    } finally {
      cancellation.clearAbort();
      client.close();
    }
  }
}

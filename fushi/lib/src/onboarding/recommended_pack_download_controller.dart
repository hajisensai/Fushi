import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/onboarding/recommended_pack.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 老用户磁盘上遗留的推荐包处于什么状态。
///
/// 推荐包已下线（拍板 pr5087-minibar-import）：不再下载、续传或导入，只剩「盘上有
/// 遗留文件，给个删除入口」。所以只有三态，没有「下载中」。
enum RecommendedPackDownloadStage {
  /// 盘上没有任何推荐包文件。
  idle,

  /// 盘上躺着一截没下完的半截包（旧版取消 / 失败 / 下载途中关进程留下的）。
  paused,

  /// 盘上躺着一份下完整的包（旧版没来得及导入）。
  downloaded,
}

/// 删除体替身让文件占用、部分删除及并发时序可确定性复现。
typedef RecommendedPackDeletionRunner =
    Future<bool> Function(Directory packDir);

/// 遗留推荐包的**所有权持有者**（挂在 `AppModel` 上，生命周期与 app 一致）：
/// 启动时按磁盘现状定阶段（[prepareDiskState]），首页迷你条据此显隐，用户点删除时
/// 经 [deletePack] 清掉整个包目录。不下载、不导入。
class RecommendedPackDownloadController {
  RecommendedPackDownloadController({
    required Directory Function() packDirectory,
    RecommendedPackDeletionRunner? deletionRunner,
    void Function(String message, ToastSeverity severity)? showOutcome,
  }) : _packDirectory = packDirectory,
       _deletionRunner = deletionRunner ?? _deletePackArtifacts,
       _showOutcome = showOutcome ?? _defaultShowOutcome;

  static void _defaultShowOutcome(String message, ToastSeverity severity) {
    FushiToast.show(
      msg: message,
      severity: severity,
      toastLength: Toast.LENGTH_LONG,
    );
  }

  /// 包目录解析器（`<appDirectory>/recommended_pack`）。**惰性**：controller 在
  /// `AppModel` 字段初始化时就构造，那时 `appDirectory` 还没定。
  final Directory Function() _packDirectory;

  final RecommendedPackDeletionRunner _deletionRunner;
  final void Function(String message, ToastSeverity severity) _showOutcome;

  static Future<bool> _deletePackArtifacts(Directory dir) =>
      RecommendedPackDisk.deletePackDirectory(dir, reason: 'deletePack');

  /// 在第一次 await 前抢占，直到文件操作完全收尾才释放。
  bool _diskOperationRunning = false;
  final ValueNotifier<bool> isDeleting = ValueNotifier<bool>(false);

  /// 当前阶段。迷你条订阅它决定显示什么。
  final ValueNotifier<RecommendedPackDownloadStage> stage =
      ValueNotifier<RecommendedPackDownloadStage>(
        RecommendedPackDownloadStage.idle,
      );

  /// 盘上遗留的半截字节数（仅 [RecommendedPackDownloadStage.paused] 有意义）。
  final ValueNotifier<int> receivedBytes = ValueNotifier<int>(0);

  /// 最近一次删除失败的原因；null = 无错。
  final ValueNotifier<String?> error = ValueNotifier<String?>(null);

  /// 用户已把首页迷你条**收起**（本次会话内）。只收这一条，不删文件；下次启动
  /// 盘上还有就还会出现——要它彻底消失走删除。
  final ValueNotifier<bool> miniBarDismissed = ValueNotifier<bool>(false);

  /// 已 dispose。异步收尾回来写 notifier 前的门（写已 dispose 的
  /// [ValueNotifier] 会抛 "used after being disposed"）。
  bool _disposed = false;

  Directory get packDir => _packDirectory();

  /// 盘上有遗留包文件（半截或完整）。迷你条据此显隐。
  bool get isActive => stage.value != RecommendedPackDownloadStage.idle;

  /// 无条件按磁盘定阶段。
  void _settleStageFromDisk() {
    if (_disposed) return;
    if (RecommendedPackDisk.hasCompletedFileIn(packDir)) {
      stage.value = RecommendedPackDownloadStage.downloaded;
      return;
    }
    final int partial = RecommendedPackDisk.partialBytesIn(packDir);
    if (partial > 0 || RecommendedPackDisk.hasArtifactsIn(packDir)) {
      receivedBytes.value = partial;
      stage.value = RecommendedPackDownloadStage.paused;
      return;
    }
    receivedBytes.value = 0;
    stage.value = RecommendedPackDownloadStage.idle;
  }

  /// 启动收尾：先删旧版已导入打标的残包，再按磁盘现状定阶段。
  Future<void> prepareDiskState() async {
    if (_disposed || _diskOperationRunning) return;
    _diskOperationRunning = true;
    try {
      await RecommendedPackDisk.cleanupIfImported(packDir);
      if (_disposed) return;
      _settleStageFromDisk();
    } finally {
      _diskOperationRunning = false;
    }
  }

  /// 删掉盘上遗留的推荐包（半截或完整），阶段随之落回 [idle]，迷你条消失。
  ///
  /// 「收起」（[dismissMiniBar]）与「删除」是两件不同的事：收起只活一个会话，而阶段
  /// 是按磁盘现状推的，只要文件还在，迷你条就每次启动都回来。
  ///
  /// 返回是否真的删掉了。删不掉（占用 / 权限）时阶段照旧——那是磁盘的事实，UI 不该
  /// 因为用户点了按钮就宣布包已经没了。
  Future<bool> deletePack() async {
    if (!isActive || _disposed || _diskOperationRunning) return false;
    _diskOperationRunning = true;
    isDeleting.value = true;
    error.value = null;
    try {
      bool deleted;
      try {
        deleted = await _deletionRunner(packDir);
      } catch (_) {
        deleted = false;
      }
      if (_disposed) return deleted;
      _settleStageFromDisk();
      // A runner must not hide remnants even if it reports success.
      deleted = deleted && !RecommendedPackDisk.hasArtifactsIn(packDir);
      if (!deleted) {
        error.value = t.onboarding_pack_discard_failed;
        miniBarDismissed.value = false;
        _showOutcome(t.onboarding_pack_discard_failed, ToastSeverity.error);
      }
      return deleted;
    } finally {
      _diskOperationRunning = false;
      if (!_disposed) isDeleting.value = false;
    }
  }

  /// 收起首页那条迷你条（本次会话内）。
  void dismissMiniBar() => miniBarDismissed.value = true;

  void dispose() {
    // 先立门再 dispose：in-flight 的删除收尾回来会写 notifier。
    _disposed = true;
    isDeleting.dispose();
    stage.dispose();
    receivedBytes.dispose();
    error.dispose();
    miniBarDismissed.dispose();
  }
}

/// 解 RAR 时本机没有可用的 7-Zip（没装或太旧）：问用户要不要下载一份钉死版本，下载、
/// 校验、落位后导入接着跑。启动时装到 [SevenZipProvisioning.provider]，导入链路唯一的
/// 解包点 `ArchiveUnpacker` 经它要 7-Zip——书 / 漫画 / 发现页下载三处入口都走这一处。
///
/// 哪些平台能下只看钉死表 `kSevenZipTool` 里有没有本机的发行包（桌面三端有，移动端
/// 没有），这里不写平台判断；没有发行包的平台 [AppSevenZipProvisioner.provision] 直接
/// 返回 null，导入按原样报「需要 7-Zip」。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/archive/seven_zip_tool.dart';
import 'package:fushi_engine/utils/net/app_http.dart' show createAppHttpClient;
import 'package:fushi_engine/utils/tools/pinned_tool.dart';

/// 弹确认 / 下载对话框：返回装好的可执行文件路径；用户不要或没装成返回 null。
typedef SevenZipDownloadAsker =
    Future<String?> Function(
      SevenZipProvisionRequest request,
      PinnedToolPackage package,
    );

/// app 的 7-Zip 来源。
final class AppSevenZipProvisioner implements SevenZipProvisioner {
  AppSevenZipProvisioner({
    required PinnedToolInstaller installer,
    required SevenZipDownloadAsker ask,
    PinnedTool tool = kSevenZipTool,
  }) : _installer = installer,
       _ask = ask,
       _tool = tool;

  /// 装进 `<数据根>/external_tools`（[AppStorageArea.externalTools]），下载走全应用代理；
  /// 用 [navigatorKey] 当前的上下文弹 [showSevenZipDownloadDialog]，没有可用上下文
  /// （app 还没起来 / 已在后台退出）按「不要」处理。
  factory AppSevenZipProvisioner.forNavigator(
    GlobalKey<NavigatorState> navigatorKey,
  ) {
    final PinnedToolInstaller installer = PinnedToolInstaller(
      root: () async => Directory(
        AppStorageArea.externalTools.pathUnder(
          (await AppPaths.supportRootDirectory()).path,
        ),
      ),
      httpClientFactory: createAppHttpClient,
    );
    return AppSevenZipProvisioner(
      installer: installer,
      ask: (SevenZipProvisionRequest request, PinnedToolPackage package) async {
        final BuildContext? context = navigatorKey.currentContext;
        if (context == null || !context.mounted) return null;
        return showSevenZipDownloadDialog(
          context: context,
          request: request,
          package: package,
          version: kSevenZipTool.version,
          install:
              ({
                required void Function(int received, int total) onProgress,
                required PinnedToolInstallCancel cancel,
              }) => installer.install(
                kSevenZipTool,
                onProgress: onProgress,
                cancel: cancel,
              ),
        );
      },
    );
  }

  final PinnedToolInstaller _installer;
  final SevenZipDownloadAsker _ask;
  final PinnedTool _tool;

  /// 同一时刻只开一个对话框：批量导入里几个 RAR 会并发来要。
  Future<void> _promptChain = Future<void>.value();

  /// 用户说过几次「不要」（或没装成）。排队时记下当时的值，轮到时变了就不再问——
  /// 那是同一批里排在后面的包，用户刚刚答过。
  int _declines = 0;

  @override
  Future<String?> installed() => _installer.installedExecutable(_tool);

  @override
  Future<String?> provision(SevenZipProvisionRequest request) {
    final PinnedToolPackage? package = _installer.packageOf(_tool);
    if (package == null) return Future<String?>.value();
    final int declinesWhenQueued = _declines;
    final Completer<String?> done = Completer<String?>();
    _promptChain = _promptChain.then((_) async {
      try {
        final String? ready = await installed();
        if (ready != null || _declines != declinesWhenQueued) {
          done.complete(ready);
          return;
        }
        final String? path = await _ask(request, package);
        if (path == null) _declines++;
        done.complete(path);
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }
}

/// 一次安装（对话框按「下载」时调）：进度回调 + 取消句柄，返回可执行文件路径，
/// 失败抛 [PinnedToolInstallException]。
typedef SevenZipInstallRunner =
    Future<String> Function({
      required void Function(int received, int total) onProgress,
      required PinnedToolInstallCancel cancel,
    });

/// 弹 7-Zip 下载对话框：返回装好的可执行文件路径；取消返回 null。
Future<String?> showSevenZipDownloadDialog({
  required BuildContext context,
  required SevenZipProvisionRequest request,
  required PinnedToolPackage package,
  required String version,
  required SevenZipInstallRunner install,
}) => showAppDialog<String>(
  context: context,
  builder: (_) => SevenZipDownloadDialog(
    request: request,
    package: package,
    version: version,
    install: install,
  ),
);

/// 确认 → 下载进度 →（失败可重试）。装好自动关闭并把路径交回。
class SevenZipDownloadDialog extends StatefulWidget {
  const SevenZipDownloadDialog({
    super.key,
    required this.request,
    required this.package,
    required this.version,
    required this.install,
  });

  final SevenZipProvisionRequest request;
  final PinnedToolPackage package;
  final String version;
  final SevenZipInstallRunner install;

  @override
  State<SevenZipDownloadDialog> createState() => _SevenZipDownloadDialogState();
}

class _SevenZipDownloadDialogState extends State<SevenZipDownloadDialog> {
  /// 进行中的安装；null = 还没开始 / 上一次已结束。
  PinnedToolInstallCancel? _running;
  int _received = 0;
  PinnedToolInstallException? _failure;

  @override
  void dispose() {
    // 对话框被关掉（返回键 / 点遮罩）时下载不留在后台跑。
    _running?.cancel();
    super.dispose();
  }

  Future<void> _download() async {
    final PinnedToolInstallCancel cancel = PinnedToolInstallCancel();
    setState(() {
      _running = cancel;
      _received = 0;
      _failure = null;
    });
    try {
      final String path = await widget.install(
        cancel: cancel,
        onProgress: (int received, int _) {
          if (mounted && _running == cancel) {
            setState(() => _received = received);
          }
        },
      );
      if (mounted) Navigator.of(context).pop(path);
    } on PinnedToolInstallException catch (e) {
      if (!mounted || _running != cancel) return;
      if (e.failure == PinnedToolInstallFailure.cancelled) {
        Navigator.of(context).pop();
        return;
      }
      setState(() {
        _running = null;
        _failure = e;
      });
    }
  }

  String _failureText(PinnedToolInstallException e) {
    final String detail = e.detail ?? e.failure.name;
    return switch (e.failure) {
      PinnedToolInstallFailure.network =>
        t.archive_tool_download_failed_network(detail: detail),
      PinnedToolInstallFailure.integrity =>
        t.archive_tool_download_failed_integrity,
      PinnedToolInstallFailure.disk => t.archive_tool_download_failed_disk(
        detail: detail,
      ),
      PinnedToolInstallFailure.extract || PinnedToolInstallFailure.cancelled =>
        t.archive_tool_download_failed_extract(detail: detail),
    };
  }

  @override
  Widget build(BuildContext context) {
    final Duration motion = fushiMotionDuration(context, FushiMotion.short);
    final String name = p.basename(widget.request.archivePath);
    final int total = widget.package.sizeBytes;
    final bool running = _running != null;
    final PinnedToolInstallException? failure = _failure;
    final bool downloaded = _received >= total;
    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(icon: FushiIcons.download),
      title: Text(t.archive_tool_download_title),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            widget.request.rejectedVersion == null
                ? t.archive_tool_download_message_missing(name: name)
                : t.archive_tool_download_message_outdated(name: name),
          ),
          const SizedBox(height: 12),
          Text(
            t.archive_tool_download_detail(
              version: widget.version,
              size: FushiByteFormat.bytes(total),
              source: Uri.parse(widget.package.url).host,
            ),
          ),
          FushiAnimatedSize(
            duration: motion,
            curve: FushiMotion.standard,
            child: AnimatedSwitcher(
              duration: motion,
              child: running
                  ? Padding(
                      key: const ValueKey<String>('seven-zip-progress'),
                      padding: const EdgeInsets.only(top: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          FushiLinearProgressIndicator(
                            value: downloaded ? null : _received / total,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            downloaded
                                ? t.archive_tool_download_installing
                                : t.archive_tool_download_progress(
                                    received: FushiByteFormat.bytes(_received),
                                    total: FushiByteFormat.bytes(total),
                                  ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    )
                  : failure != null
                  ? Padding(
                      key: const ValueKey<String>('seven-zip-failure'),
                      padding: const EdgeInsets.only(top: 12),
                      child: FushiInlineNotice(
                        severity: FushiNoticeSeverity.error,
                        message: _failureText(failure),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ),
        ],
      ),
      actions: <Widget>[
        FushiDialogAction(
          key: const ValueKey<String>('seven-zip-cancel'),
          label: t.dialog_cancel,
          onPressed: () {
            final PinnedToolInstallCancel? cancel = _running;
            if (cancel == null) {
              Navigator.of(context).pop();
            } else {
              cancel.cancel();
            }
          },
        ),
        FushiDialogAction(
          key: const ValueKey<String>('seven-zip-download'),
          label: failure != null
              ? t.archive_tool_download_retry
              : t.archive_tool_download_action,
          kind: FushiDialogActionKind.primary,
          onPressed: running ? null : _download,
        ),
      ],
    );
  }
}

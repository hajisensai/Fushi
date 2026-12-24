import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/media/downloads/download_preferences.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 下载后端配置引导。
///
/// 「请先配置下载后端」以前只是一句话 + 一个「去设置」按钮：用户被丢进整页
/// 下载设置（后端、限速、上传、做种、内存、连接数、代理……几十个字段），要自己
/// 认出哪几个是**现在**必须填的。本对话框把这段路收成一步——只问「谁来下载」，
/// 只显示所选后端**必填**的那几个字段，配完当场就能用。
///
/// 内置引擎排在第一位：它是 [QbConnectionConfig.backendAuto] 在有引擎的平台上的
/// 解析结果，也是唯一不需要用户另外装软件的选项。外接 qBittorrent 排第二。
///
/// 纯 UI + AppModel 写入；不做导航，调用方拿返回值决定要不要重算前置条件。
class DownloadBackendSetupDialog extends StatefulWidget {
  const DownloadBackendSetupDialog({
    required this.appModel,
    super.key,
    this.embeddedSupportedOverride,
  });

  final AppModel appModel;

  /// 仅测试注入：覆盖「本平台是否有内置引擎」的判据（同
  /// `TorrentSettingsSection.embeddedSupportedOverride`）。null = 问 AppModel。
  final bool? embeddedSupportedOverride;

  @override
  State<DownloadBackendSetupDialog> createState() =>
      _DownloadBackendSetupDialogState();
}

class _DownloadBackendSetupDialogState
    extends State<DownloadBackendSetupDialog> {
  late final QbConnectionConfig _initial = effectiveTorrentConfig(
    widget.appModel.prefsRepo.qbConnectionConfig,
  );

  late final bool _embeddedSupported =
      widget.embeddedSupportedOverride ??
      widget.appModel.downloadCenter.full.supportsEmbeddedTorrent;

  /// 当前选中的后端。初值走 [QbConnectionConfig.resolveBackend]，所以
  /// 「从没配过」（backend = auto）在有内置引擎的平台上开屏即停在内置引擎，
  /// 用户直接点「完成」就配好了。
  late String _backend = _initial.resolveBackend(
    embeddedSupported: _embeddedSupported,
  );

  late final TextEditingController _urlCtrl = TextEditingController(
    text: _initial.baseUrl,
  );
  late final TextEditingController _userCtrl = TextEditingController(
    text: _initial.username,
  );
  late final TextEditingController _passCtrl = TextEditingController(
    text: _initial.password,
  );

  bool _probing = false;
  bool _saving = false;

  /// 运行库在、但下载服务还没备好内置引擎路径时，正在等服务起来。
  bool _serviceStarting = false;

  @override
  void initState() {
    super.initState();
    _startDownloadServiceIfNeeded();
  }

  /// 反馈 cliIUL82nf：运行库可用而服务没起（会话中途刚开「浏览」/ 启动还没跑完）
  /// 不是「缺运行库」。这里走 AppModel 的唯一启动入口把服务补起来，落地后按真实
  /// 就绪状态重画；起不来（模块关着 / 启动抛错）就如实说「下载服务没有运行」。
  void _startDownloadServiceIfNeeded() {
    final AppModel appModel = widget.appModel;
    if (!_embeddedSupported ||
        appModel.downloadCenter.full.isEmbeddedTorrentReady ||
        !appModel.downloadCenter.full.isEmbeddedTorrentRuntimeAvailable) {
      return;
    }
    _serviceStarting = true;
    appModel.downloadCenter.full.ensureDownloadCenterRunning().whenComplete(() {
      if (mounted) setState(() => _serviceStarting = false);
    });
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  bool get _isEmbedded => _backend == QbConnectionConfig.backendEmbedded;

  /// 外接 qb 的地址是否**能解析出后端身份**。
  ///
  /// 判据必须是 `normalizeQbBackendAddress` 本身，不能是「非空」：qb 用户最常见
  /// 的手输形式 `127.0.0.1:8080` / `localhost:8080` 没有 scheme，会被它判非法。
  /// 用「非空」放行的话，用户点完「完成」→ 落库 → 调用方解析身份抛
  /// ArgumentError → 被当成「未配置」再弹一次本对话框，字段原样、没有任何提示，
  /// 用户永远走不出去——正是本对话框要消灭的那种死路。
  bool get _qbAddressValid =>
      normalizeQbBackendAddress(_urlCtrl.text).isNotEmpty;

  /// 地址栏的错误提示：只在用户已经填了内容却解析不出身份时给。空框不报错——
  /// 那是「还没填」，不是「填错了」。
  String? get _urlErrorText => _urlCtrl.text.trim().isEmpty || _qbAddressValid
      ? null
      : t.download_backend_qb_url_invalid;

  /// 当前选择是否已经可用：内置引擎要宿主真就绪（缺 DLL 的包、或下载服务没起时
  /// 配了也下不了），外接 qb 要有能解析出身份的地址。判据与 `torrentBackendReady`
  /// 同源。
  bool get _canFinish {
    if (_saving) return false;
    if (_isEmbedded) {
      return widget.appModel.downloadCenter.full.isEmbeddedTorrentReady;
    }
    return _qbAddressValid;
  }

  QbConnectionConfig _composed() => _initial.copyWith(
    backend: _backend,
    baseUrl: _urlCtrl.text.trim(),
    username: _userCtrl.text.trim(),
    password: _passCtrl.text,
  );

  /// 测试连接：用**对话框里当前填的值**建后端，而不是已保存的配置——否则用户
  /// 填完还没保存就点测试，测的是上一份配置，结果与所见不符。
  Future<void> _probeConnection() async {
    if (_probing) return;
    setState(() => _probing = true);
    final TorrentBackend backend = widget.appModel.downloadCenter.full
        .createTorrentBackend(_composed());
    final TorrentProbeOutcome probe;
    try {
      probe = await backend.probeConnection();
    } finally {
      backend.close();
    }
    final String? version = probe.version;
    final String? failure = probe.failure;
    if (!mounted) return;
    setState(() => _probing = false);
    final String message;
    if (version != null) {
      message = t.download_test_connection_ok(version: version);
    } else if (failure != null && failure.isNotEmpty) {
      message = t.download_test_connection_failed_reason(message: failure);
    } else {
      message = t.download_test_connection_failed;
    }
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(FushiSnackBar(content: Text(message)));
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    bool done = false;
    try {
      await widget.appModel.downloadCenter.full.setQbConnectionConfig(
        _composed(),
      );
      // 后端刚变，管线 runtime 要跟着重建：上一次启动因为没有可用后端而失败时
      // service 会留 null，不重建的话配完仍然是「后端未配置」。
      await widget.appModel.downloadCenter.reloadVideoDownloadPipelineRuntime();
      done = true;
    } finally {
      // _saving 同时禁用「完成」和「取消」。落库抛异常时不复位，两个按钮就一起
      // 永久变灰，对话框只剩点遮罩这一条出路。成功路径不复位——马上就 pop 了。
      if (!done && mounted) setState(() => _saving = false);
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    String? hint,
    String? errorText,
    bool obscure = false,
    TextInputType? keyboard,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FushiTextFieldControl(
        controller: controller,
        obscureText: obscure,
        keyboardType: keyboard,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          errorText: errorText,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
        onChanged: (String _) => setState(() {}),
      ),
    );
  }

  Widget _note(ThemeData theme, String text, {bool warning = false}) {
    // 警告走共享提示条（语义只上在图标色上），不再整段红字。
    if (warning) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: FushiInlineNotice(
          severity: FushiNoticeSeverity.warning,
          message: text,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: warning
              ? theme.colorScheme.error
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 内置引擎的状态行：缺运行库 / 服务启动中 / 服务没运行 / 就绪（显示下载根）。
  /// 「缺少运行库」只看 [DownloadCenterHost.isEmbeddedTorrentRuntimeAvailable]，绝不拿
  /// 服务就绪判据去推断 DLL 在不在。
  Widget _embeddedStatus(ThemeData theme, String saveRoot) {
    final AppModel appModel = widget.appModel;
    if (!appModel.downloadCenter.full.isEmbeddedTorrentRuntimeAvailable) {
      return _note(
        theme,
        t.download_backend_embedded_unavailable,
        warning: true,
      );
    }
    if (!appModel.downloadCenter.full.isEmbeddedTorrentReady) {
      if (_serviceStarting) {
        return _note(theme, t.download_backend_embedded_service_starting);
      }
      return _note(
        theme,
        t.download_backend_embedded_service_unavailable,
        warning: true,
      );
    }
    if (saveRoot.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(t.download_save_root_title, style: theme.textTheme.labelMedium),
        const SizedBox(height: 2),
        _note(theme, saveRoot),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String saveRoot = widget.appModel.downloadCenter.downloadSaveRoot;
    // 走设计系统的对话框壳，**不能**用 AlertDialog：后者把内容裹进
    // IntrinsicWidth，而后端选择器 [FushiSegmentedStrip] 内部是 LayoutBuilder
    // （不支持被问固有尺寸），两者相遇当场 assert。
    return FushiDialogFrame(
      maxWidth: 460,
      maxHeightFactor: 0.82,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.download_backend_setup_title,
        leadingIcon: Icons.download_outlined,
        scrollable: true,
        bodyPadding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _note(theme, t.download_backend_setup_intro),
            if (_embeddedSupported)
              FushiSegmentedStrip<String>(
                segments: <ButtonSegment<String>>[
                  ButtonSegment<String>(
                    value: QbConnectionConfig.backendEmbedded,
                    label: Text(t.video_setting_torrent_backend_embedded),
                  ),
                  ButtonSegment<String>(
                    value: QbConnectionConfig.backendQbittorrent,
                    label: Text(t.video_setting_torrent_backend_qb),
                  ),
                ],
                selected: _backend,
                onChanged: (String value) => setState(() => _backend = value),
              )
            else
              _note(theme, t.download_backend_unsupported_note),
            const SizedBox(height: 12),
            if (_isEmbedded) ...<Widget>[
              _note(theme, t.download_backend_embedded_hint),
              // 「启动中」→「就绪 / 没运行」是同一位置的状态切换：交叉淡入，
              // 不让下载根一行凭空跳出来。
              AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                child: KeyedSubtree(
                  key: ValueKey<String>(
                    '${widget.appModel.downloadCenter.full.isEmbeddedTorrentRuntimeAvailable}/'
                    '${widget.appModel.downloadCenter.full.isEmbeddedTorrentReady}/'
                    '$_serviceStarting',
                  ),
                  child: _embeddedStatus(theme, saveRoot),
                ),
              ),
            ] else ...<Widget>[
              _note(theme, t.download_backend_qb_hint),
              _field(
                controller: _urlCtrl,
                label: t.video_setting_qb_url,
                hint: t.video_setting_qb_url_hint,
                errorText: _urlErrorText,
                keyboard: TextInputType.url,
              ),
              _field(controller: _userCtrl, label: t.video_setting_qb_username),
              _field(
                controller: _passCtrl,
                label: t.video_setting_qb_password,
                obscure: true,
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: FushiOutlinedButton.icon(
                  onPressed: _probing || _urlCtrl.text.trim().isEmpty
                      ? null
                      : _probeConnection,
                  icon: _probing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: FushiCircularProgressIndicator(strokeWidth: 2),
                        )
                      : const FushiIcon(Icons.network_check, size: 18),
                  label: Text(t.download_test_connection),
                ),
              ),
            ],
          ],
        ),
        footer: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            FushiTextButton(
              onPressed: _saving
                  ? null
                  : () => Navigator.of(context).pop(false),
              child: Text(t.dialog_cancel),
            ),
            SizedBox(width: tokens.spacing.gap),
            FushiFilledButton(
              onPressed: _canFinish ? _finish : null,
              child: Text(t.dialog_done),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「下载后端未配置」的统一出口：**直接弹配置引导**，而不是把用户支去设置页
/// 自己找字段。返回 true = 用户配完了（调用方据此重算前置条件 / 重试原动作）。
Future<bool> promptDownloadBackendSetup({
  required BuildContext context,
  required AppModel appModel,
}) async {
  final bool? done = await showAppDialog<bool>(
    context: context,
    builder: (BuildContext _) => DownloadBackendSetupDialog(appModel: appModel),
  );
  return done ?? false;
}

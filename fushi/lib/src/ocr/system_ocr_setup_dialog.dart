/// 系统 OCR 模型配置弹窗（BUG-2906）。
///
/// 识别报「模型未就绪」时，只丢一句提示是死胡同——用户不知道模型归谁管、该去哪配。
/// 这里把它变成可操作的一步：先查状态，缺模型就请 Google Play 服务立即下载；Play
/// 服务本身有问题的，能修的给系统修复入口，修不了的如实说。
library;

import 'dart:async';

import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiDialogHeroIcon, FushiHeroTone;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

/// 弹出系统 OCR 模型配置。弹窗打开时自己查一次状态。
Future<void> showSystemOcrSetupDialog(
  BuildContext context, {
  required String language,
  SystemOcrModelSetup setup = const MethodChannelSystemOcr(),
}) => showAppDialog<void>(
  context: context,
  builder: (BuildContext context) =>
      SystemOcrSetupDialog(language: language, setup: setup),
);

/// 弹窗所处的阶段。
enum SystemOcrSetupPhase {
  checking,
  missing,
  downloading,
  ready,
  failed,
  playServicesMissing,
  playServicesDisabled,
  playServicesUpdateRequired,
  playServicesUpdating,
  playServicesInvalid,
  playServicesUnavailable,
}

/// 由模型状态得出弹窗阶段。
SystemOcrSetupPhase systemOcrSetupPhaseFor(SystemOcrModelStatus status) =>
    switch (status) {
      SystemOcrModelStatus.ready => SystemOcrSetupPhase.ready,
      SystemOcrModelStatus.missing => SystemOcrSetupPhase.missing,
      SystemOcrModelStatus.playServicesMissing =>
        SystemOcrSetupPhase.playServicesMissing,
      SystemOcrModelStatus.playServicesDisabled =>
        SystemOcrSetupPhase.playServicesDisabled,
      SystemOcrModelStatus.playServicesUpdateRequired =>
        SystemOcrSetupPhase.playServicesUpdateRequired,
      SystemOcrModelStatus.playServicesUpdating =>
        SystemOcrSetupPhase.playServicesUpdating,
      SystemOcrModelStatus.playServicesInvalid =>
        SystemOcrSetupPhase.playServicesInvalid,
      SystemOcrModelStatus.playServicesUnavailable =>
        SystemOcrSetupPhase.playServicesUnavailable,
    };

/// 这一阶段要不要指向本机模型（BUG-4705）：只在设备根本没有可用 Play 服务时——
/// 与 [SystemOcrModelStatus.playServicesAbsent] 同一组状态。停用 / 版本旧 / 正在更新
/// 都是点一下就能修好的，那时推替代方案反而把用户从一步之遥的修复上引开。
bool systemOcrSetupPhaseOffersLocalModel(SystemOcrSetupPhase phase) =>
    switch (phase) {
      SystemOcrSetupPhase.playServicesMissing ||
      SystemOcrSetupPhase.playServicesInvalid ||
      SystemOcrSetupPhase.playServicesUnavailable => true,
      _ => false,
    };

/// 弹窗里给反馈人截图用的诊断行：原始码 + 本机 / 需要的 Play 服务版本（BUG-4199）。
String systemOcrPlayServicesDiagnosticsText(
  SystemOcrPlayServicesDiagnostics diagnostics,
) {
  final String? name = diagnostics.installedVersionName;
  final int? code = diagnostics.installedVersionCode;
  final String installed = switch ((name, code)) {
    (final String n, final int c) => '$n ($c)',
    (final String n, null) => n,
    (null, final int c) => '$c',
    (null, null) => t.ocr_system_model_play_services_version_not_found,
  };
  return t.ocr_system_model_play_services_diagnostics(
    code: '${diagnostics.connectionResult}',
    installed: installed,
    required: '${diagnostics.requiredVersionCode}',
  );
}

class SystemOcrSetupDialog extends StatefulWidget {
  const SystemOcrSetupDialog({
    super.key,
    required this.language,
    required this.setup,
  });

  final String language;
  final SystemOcrModelSetup setup;

  @override
  State<SystemOcrSetupDialog> createState() => _SystemOcrSetupDialogState();
}

class _SystemOcrSetupDialogState extends State<SystemOcrSetupDialog> {
  SystemOcrSetupPhase _phase = SystemOcrSetupPhase.checking;
  String _error = '';
  SystemOcrPlayServicesDiagnostics? _playServices;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  void _set(
    SystemOcrSetupPhase phase, {
    String error = '',
    SystemOcrPlayServicesDiagnostics? playServices,
  }) {
    if (!mounted) return;
    setState(() {
      _phase = phase;
      _error = error;
      _playServices = playServices;
    });
  }

  void _apply(SystemOcrModelReport report) => _set(
    systemOcrSetupPhaseFor(report.status),
    playServices: report.playServices,
  );

  Future<void> _check() async {
    _set(SystemOcrSetupPhase.checking);
    try {
      _apply(await widget.setup.modelStatus(widget.language));
    } catch (error) {
      _set(SystemOcrSetupPhase.failed, error: _describe(error));
    }
  }

  Future<void> _download() async {
    _set(SystemOcrSetupPhase.downloading);
    try {
      await widget.setup.installModel(widget.language);
      _set(SystemOcrSetupPhase.ready);
    } on SystemOcrPlayServicesException catch (error) {
      _apply(error.report);
    } catch (error) {
      _set(SystemOcrSetupPhase.failed, error: _describe(error));
    }
  }

  /// 安装 / 更新：系统对话框把用户带去 Play 商店。
  Future<void> _resolvePlayServices() async {
    await widget.setup.resolvePlayServices();
    // 不管系统对话框怎么收场，以重新查到的状态为准。
    await _check();
  }

  /// 被停用：只能去 Play 服务的应用详情页启用；回来后由用户点「重新检查」。
  Future<void> _openPlayServicesSettings() async {
    try {
      await widget.setup.openPlayServicesSettings();
    } catch (error) {
      _set(SystemOcrSetupPhase.failed, error: _describe(error));
    }
  }

  static String _describe(Object error) => error is PlatformException
      ? (error.message ?? error.code)
      : error.toString();

  @override
  Widget build(BuildContext context) {
    final bool busy =
        _phase == SystemOcrSetupPhase.checking ||
        _phase == SystemOcrSetupPhase.downloading;
    final String message = switch (_phase) {
      SystemOcrSetupPhase.checking => t.ocr_system_model_checking,
      SystemOcrSetupPhase.missing => t.ocr_system_model_missing,
      SystemOcrSetupPhase.downloading => t.ocr_system_model_downloading,
      SystemOcrSetupPhase.ready => t.ocr_system_model_ready,
      SystemOcrSetupPhase.failed => t.ocr_system_model_failed(error: _error),
      SystemOcrSetupPhase.playServicesMissing =>
        t.ocr_system_model_play_services_missing,
      SystemOcrSetupPhase.playServicesDisabled =>
        t.ocr_system_model_play_services_disabled,
      SystemOcrSetupPhase.playServicesUpdateRequired =>
        t.ocr_system_model_play_services_update_required,
      SystemOcrSetupPhase.playServicesUpdating =>
        t.ocr_system_model_play_services_updating,
      SystemOcrSetupPhase.playServicesInvalid =>
        t.ocr_system_model_play_services_invalid,
      SystemOcrSetupPhase.playServicesUnavailable =>
        t.ocr_system_model_play_services_unavailable,
    };
    final SystemOcrPlayServicesDiagnostics? diagnostics = _playServices;
    // 设备根本没有可用的 Play 服务时，系统 OCR 在这台设备上修不好（BUG-4705）：
    // 不能只说「跑不了」，要给出能用的替代——不依赖 Play 服务的本机模型。
    final bool offerLocalModel = systemOcrSetupPhaseOffersLocalModel(_phase);
    final Widget recheck = FushiFilledButton(
      key: const ValueKey<String>('system_ocr_setup_recheck'),
      onPressed: () => unawaited(_check()),
      child: Text(t.ocr_system_model_recheck),
    );
    // 被停用时主按钮去设置页，回来后还得能重新查：放一个次要的「重新检查」。
    final Widget? secondary = _phase == SystemOcrSetupPhase.playServicesDisabled
        ? FushiTextButton(
            key: const ValueKey<String>('system_ocr_setup_recheck'),
            onPressed: () => unawaited(_check()),
            child: Text(t.ocr_system_model_recheck),
          )
        : null;
    final Widget? primary = switch (_phase) {
      SystemOcrSetupPhase.missing => FushiFilledButton(
        key: const ValueKey<String>('system_ocr_setup_download'),
        onPressed: () => unawaited(_download()),
        child: Text(t.ocr_system_model_download),
      ),
      SystemOcrSetupPhase.failed => FushiFilledButton(
        key: const ValueKey<String>('system_ocr_setup_retry'),
        onPressed: () => unawaited(_check()),
        child: Text(t.retry),
      ),
      SystemOcrSetupPhase.playServicesMissing => FushiFilledButton(
        key: const ValueKey<String>('system_ocr_setup_install_play_services'),
        onPressed: () => unawaited(_resolvePlayServices()),
        child: Text(t.ocr_system_model_play_services_install),
      ),
      SystemOcrSetupPhase.playServicesUpdateRequired => FushiFilledButton(
        key: const ValueKey<String>('system_ocr_setup_update_play_services'),
        onPressed: () => unawaited(_resolvePlayServices()),
        child: Text(t.ocr_system_model_play_services_update),
      ),
      SystemOcrSetupPhase.playServicesDisabled => FushiFilledButton(
        key: const ValueKey<String>('system_ocr_setup_open_play_services'),
        onPressed: () => unawaited(_openPlayServicesSettings()),
        child: Text(t.ocr_system_model_play_services_open_settings),
      ),
      SystemOcrSetupPhase.playServicesUpdating => recheck,
      _ => null,
    };
    final _StatusTone tone = switch (_phase) {
      SystemOcrSetupPhase.ready => _StatusTone.success,
      SystemOcrSetupPhase.failed ||
      SystemOcrSetupPhase.playServicesInvalid ||
      SystemOcrSetupPhase.playServicesUnavailable => _StatusTone.error,
      SystemOcrSetupPhase.missing ||
      SystemOcrSetupPhase.playServicesMissing ||
      SystemOcrSetupPhase.playServicesDisabled ||
      SystemOcrSetupPhase.playServicesUpdateRequired ||
      SystemOcrSetupPhase.playServicesUpdating => _StatusTone.attention,
      _ => _StatusTone.neutral,
    };
    return FushiAlertDialog(
      // M3E：饼干形 hero 图标按阶段换色（错误 = errorContainer）。
      icon: FushiDialogHeroIcon(
        icon: FushiIcons.ocr,
        tone: tone == _StatusTone.error
            ? FushiHeroTone.destructive
            : (tone == _StatusTone.success
                  ? FushiHeroTone.primary
                  : FushiHeroTone.neutral),
      ),
      title: Text(t.ocr_system_model_title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _StatusBlock(tone: tone, busy: busy, message: message),
          if (offerLocalModel) ...<Widget>[
            const SizedBox(height: 12),
            Text(
              t.ocr_system_model_local_alternative,
              key: const ValueKey<String>('system_ocr_setup_local_alternative'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
          if (diagnostics != null) ...<Widget>[
            const SizedBox(height: 12),
            FushiSelectableText(
              systemOcrPlayServicesDiagnosticsText(diagnostics),
              key: const ValueKey<String>('system_ocr_setup_diagnostics'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t.dialog_close),
        ),
        if (secondary != null) secondary,
        if (primary != null) primary,
      ],
    );
  }
}

enum _StatusTone { neutral, attention, success, error }

/// 当前阶段的状态块：M3E tonal 色块（检查中 / 下载中 = 中性，缺模型 / 可修复 =
/// tertiaryContainer，就绪 = primaryContainer，失败 = errorContainer），阶段切换时
/// 底色走 effects 弹簧过渡、高度走 spatial 弹簧；左侧是进度环或语义图标。
class _StatusBlock extends StatelessWidget {
  const _StatusBlock({
    required this.tone,
    required this.busy,
    required this.message,
  });

  final _StatusTone tone;
  final bool busy;
  final String message;

  @override
  Widget build(BuildContext context) {
    final _StatusBlockStyle style = _StatusBlockStyle.of(context, tone);
    final Color bg = style.background;
    final Color fg = style.foreground;
    final IconData icon = switch (tone) {
      _StatusTone.success => FushiIcons.success,
      _StatusTone.error => FushiIcons.error,
      _StatusTone.attention => FushiIcons.download,
      _StatusTone.neutral => FushiIcons.info,
    };
    final FushiMotionScheme motion = context.fushiMotion;
    final Widget block = AnimatedContainer(
      duration: motion.effectsDefault.duration,
      curve: motion.effectsDefault.curve,
      padding: style.padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: FushiM3eShape.cardRadius,
      ),
      child: Row(
        children: <Widget>[
          if (busy)
            const SizedBox.square(
              dimension: 24,
              child: FushiCircularProgressIndicator(strokeWidth: 3),
            )
          else
            FushiIcon(icon, size: 24, color: fg),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              message,
              key: const ValueKey<String>('system_ocr_setup_message'),
              style: TextStyle(color: fg),
            ),
          ),
        ],
      ),
    );
    // 「减少动态效果」下时长为零：零时长的 AnimatedSize 在布局里换尺寸时会同步把
    // 动画推到终点、在自己的 performLayout 里重新弄脏自己（断言 "RenderAnimatedSize
    // was mutated in its own performLayout"）。没有动画就不套它。
    if (motion.spatialDefault.duration == Duration.zero) return block;
    return FushiAnimatedSize(
      duration: motion.spatialDefault.duration,
      curve: motion.spatialDefault.curve,
      alignment: Alignment.topCenter,
      child: block,
    );
  }
}

/// 状态块的样式契约：MD3 按色调铺色调容器 + 16 内边距；Apple 不铺底（透明、正文
/// 前景、无内边距），状态只靠图标与文字。
@immutable
class _StatusBlockStyle implements FushiSkinStyle {
  const _StatusBlockStyle({
    required this.background,
    required this.foreground,
    required this.padding,
  });

  factory _StatusBlockStyle.of(BuildContext context, _StatusTone tone) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return fushiStyleBySkin<_StatusBlockStyle>(
      context,
      material: () {
        final (Color bg, Color fg) = switch (tone) {
          _StatusTone.neutral => (
            cs.secondaryContainer,
            cs.onSecondaryContainer,
          ),
          _StatusTone.attention => (
            cs.tertiaryContainer,
            cs.onTertiaryContainer,
          ),
          _StatusTone.success => (cs.primaryContainer, cs.onPrimaryContainer),
          _StatusTone.error => (cs.errorContainer, cs.onErrorContainer),
        };
        return _StatusBlockStyle(
          background: bg,
          foreground: fg,
          padding: const EdgeInsets.all(16),
        );
      },
      apple: () => _StatusBlockStyle(
        background: Colors.transparent,
        foreground: cs.onSurface,
        padding: EdgeInsets.zero,
      ),
    );
  }

  final Color background;
  final Color foreground;
  final EdgeInsets padding;
}

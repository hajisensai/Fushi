/// 「导出有声书（M4B）」设置分组：导出行 + 进度条 + 取消行。
///
/// 制作页与「已附加有声书」对话框以前各自抄一份「导出中 / 进度」状态与 `_export`；
/// 收成这一个组件，导出状态、进度文案（重新编码第几个文件）与取消只有一处。
/// 外观全部走公共组件（[AdaptiveSettingsSection] / [AdaptiveSettingsRow] /
/// [FushiLinearProgressIndicator]），两套设计系统由它们分流；进度与取消行出现时走
/// [FushiStaggeredEntrance] 的错峰入场。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/tts/render/tts_render_queue.dart'
    show TtsRenderCancelToken;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_m4b_export_flow.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_audiobook_export.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 导出分组。键以 [keyPrefix] 起头：分组 `<prefix>`、导出行 `<prefix>-run`、进度
/// `<prefix>-progress`、取消行 `<prefix>-cancel`。
class AudiobookM4bExportSection extends StatefulWidget {
  const AudiobookM4bExportSection({
    super.key,
    required this.database,
    required this.bookKey,
    required this.keyPrefix,
    this.title,
    this.enabled = true,
    this.onBusyChanged,
  });

  final FushiDatabase database;
  final String bookKey;
  final String keyPrefix;

  /// 导出文件名用的书名；null 取库里的书名。
  final String? title;

  /// 为 false 时导出行不可点（例如对话框正在导入）。
  final bool enabled;

  /// 导出开始 / 结束时回调（父级据此锁住会冲突的操作）。
  final ValueChanged<bool>? onBusyChanged;

  @override
  State<AudiobookM4bExportSection> createState() =>
      _AudiobookM4bExportSectionState();
}

class _AudiobookM4bExportSectionState extends State<AudiobookM4bExportSection> {
  bool _exporting = false;
  bool _aacCompatibility = false;
  AudiobookExportProgress? _progress;
  TtsRenderCancelToken? _cancel;

  /// 切换导出中状态。卸载后不再 setState，但仍通知父级（父级的锁要解开）。
  void _setBusy(bool busy, [TtsRenderCancelToken? cancel]) {
    _exporting = busy;
    _cancel = busy ? cancel : null;
    _progress = null;
    if (mounted) setState(() {});
    widget.onBusyChanged?.call(busy);
  }

  Future<void> _export() async {
    if (_exporting) return;
    final TtsRenderCancelToken cancel = TtsRenderCancelToken();
    try {
      await runAudiobookM4bExport(
        context: context,
        database: widget.database,
        bookKey: widget.bookKey,
        title: widget.title,
        cancel: cancel,
        aacCompatibility: _aacCompatibility,
        onStart: () => _setBusy(true, cancel),
        onProgress: (AudiobookExportProgress progress) {
          if (mounted) setState(() => _progress = progress);
        },
      );
    } finally {
      if (_exporting) _setBusy(false);
    }
  }

  /// 确认框还开着：导出尚未开始，不显示进度与取消（取消由确认框负责）。
  bool get _awaitingConfirmation =>
      _progress?.phase == AudiobookExportPhase.awaitingConfirmation;

  String get _subtitle {
    if (!_exporting || _awaitingConfirmation) {
      return t.audiobook_studio_export_hint;
    }
    final AudiobookExportProgress? progress = _progress;
    if (progress != null &&
        progress.phase == AudiobookExportPhase.reencoding &&
        progress.filesTotal > 0) {
      return t.audiobook_export_reencode_running(
        done: progress.filesDone + 1,
        total: progress.filesTotal,
      );
    }
    return t.audiobook_studio_export_running;
  }

  @override
  Widget build(BuildContext context) {
    final double inset = FushiDesignTokens.of(context).spacing.rowHorizontal;
    final String prefix = widget.keyPrefix;
    final TtsRenderCancelToken? cancel = _cancel;
    return AdaptiveSettingsSection(
      key: ValueKey<String>(prefix),
      children: <Widget>[
        AdaptiveSettingsSwitchRow(
          title: t.audiobook_export_aac_compatibility,
          subtitle: t.audiobook_export_aac_compatibility_hint,
          value: _aacCompatibility,
          onChanged: _exporting || !widget.enabled
              ? null
              : (bool v) => setState(() => _aacCompatibility = v),
        ),
        AdaptiveSettingsRow(
          key: ValueKey<String>('$prefix-run'),
          icon: FushiIcons.download,
          showIcon: true,
          title: t.audiobook_studio_export,
          subtitle: _subtitle,
          onTap: _exporting || !widget.enabled
              ? null
              : () => unawaited(_export()),
        ),
        if (_exporting && !_awaitingConfirmation)
          FushiStaggeredEntrance(
            key: ValueKey<String>('$prefix-progress'),
            index: 0,
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
              child: FushiLinearProgressIndicator(value: _progress?.fraction),
            ),
          ),
        if (_exporting && !_awaitingConfirmation && cancel != null)
          FushiStaggeredEntrance(
            index: 1,
            child: AdaptiveSettingsRow(
              key: ValueKey<String>('$prefix-cancel'),
              icon: FushiIcons.stop,
              showIcon: true,
              title: t.audiobook_studio_cancel,
              onTap: cancel.isCancelled ? null : _requestCancel,
            ),
          ),
      ],
    );
  }

  void _requestCancel() {
    final TtsRenderCancelToken? cancel = _cancel;
    if (cancel == null) return;
    setState(cancel.cancel);
  }
}

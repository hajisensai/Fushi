/// 「设置 › 模型 › 视频日语字幕」子页：分段方式、MOSS 后端、MOSS 运行库与模型的
/// 状态与下载。
///
/// 放成「语音转录」旁边的独立一行而不是塞进那一页：语音转录子页是模型管理正文
/// （`AsrModelsSettingsSection`）独占的页，不挂 schema 分组（守卫
/// `test/settings/settings_schema_information_architecture_test.dart`，避免卡片套卡片）。
///
/// 偏好全部设备本地（`SyncRepository.deviceLocalPrefKeys`）：能不能跑 MOSS 取决于这台
/// 机器的显卡。AI 校对的开关不放这里：它要先说明会发送什么（面板首次开启时弹），
/// 设置页 / `config set` 那条路绕得过说明。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/video/subtitle/video_subtitle_generate_sheet.dart'
    show videoSubtitleMossProblemText;
import 'package:fushi/src/media/video/subtitle/video_subtitle_model_ports.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_moss_cli.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';

/// MOSS 只有 Windows / Linux 的 audio.cpp 构建（spec 第 4 节平台矩阵）。
bool get videoSubtitleMossPlatformSupported =>
    Platform.isWindows || Platform.isLinux;

String videoSubtitleSegmenterLabel(VideoSubtitleSegmenterMode mode) =>
    switch (mode) {
      VideoSubtitleSegmenterMode.auto => t.video_subtitle_ai_segmenter_auto,
      VideoSubtitleSegmenterMode.moss => t.video_subtitle_ai_segmenter_moss,
      VideoSubtitleSegmenterMode.window => t.video_subtitle_ai_segmenter_window,
    };

String videoSubtitleMossBackendLabel(MossBackendPreference backend) =>
    switch (backend) {
      MossBackendPreference.auto => t.video_subtitle_ai_moss_backend_auto,
      MossBackendPreference.cuda => 'CUDA',
      MossBackendPreference.vulkan => 'Vulkan',
      MossBackendPreference.cpu => 'CPU',
    };

/// 子页本体。**零参、构造期只读 i18n 常量**（schema 按 locale 缓存）。
SettingsDestination buildVideoSubtitleModelsDestination() {
  return SettingsDestination(
    id: SettingsDestinationId.models,
    visible: (_) => isAsrSupported,
    title: t.video_subtitle_ai_settings_title,
    icon: FushiIcons.subtitles,
    sections: <SettingsSection>[
      SettingsSection(
        id: 'models.video_subtitle.section.segmenter',
        presentation: SettingsSectionPresentation.alwaysExpanded,
        footer: t.video_subtitle_ai_settings_footer,
        items: <SettingsItem>[
          SettingsSegmentedItem<VideoSubtitleSegmenterMode>(
            id: 'models.video_subtitle.segmenter',
            title: t.video_subtitle_ai_segmenter_label,
            subtitle: t.video_subtitle_ai_segmenter_hint,
            icon: FushiIcons.subtitles,
            options: <SettingsSegmentOption<VideoSubtitleSegmenterMode>>[
              for (final VideoSubtitleSegmenterMode mode
                  in VideoSubtitleSegmenterMode.values)
                SettingsSegmentOption<VideoSubtitleSegmenterMode>(
                  value: mode,
                  label: videoSubtitleSegmenterLabel(mode),
                ),
            ],
            selected: (SettingsContext c) =>
                c.appModel.prefsRepo.videoSubtitleSegmenter,
            onChanged: (SettingsContext c, VideoSubtitleSegmenterMode v) =>
                c.appModel.prefsRepo.setVideoSubtitleSegmenter(v),
            defaultValue: VideoSubtitleSegmenterMode.auto,
          ),
          SettingsSegmentedItem<MossBackendPreference>(
            id: 'models.video_subtitle.moss_backend',
            title: t.video_subtitle_ai_moss_backend_label,
            subtitle: t.video_subtitle_ai_moss_backend_hint,
            icon: FushiIcons.modelTraining,
            visible: (_) => videoSubtitleMossPlatformSupported,
            options: <SettingsSegmentOption<MossBackendPreference>>[
              for (final MossBackendPreference backend
                  in MossBackendPreference.values)
                SettingsSegmentOption<MossBackendPreference>(
                  value: backend,
                  label: videoSubtitleMossBackendLabel(backend),
                ),
            ],
            selected: (SettingsContext c) =>
                c.appModel.prefsRepo.videoSubtitleMossBackend,
            onChanged: (SettingsContext c, MossBackendPreference v) =>
                c.appModel.prefsRepo.setVideoSubtitleMossBackend(v),
            defaultValue: MossBackendPreference.auto,
          ),
          SettingsCustomItem(
            id: 'models.video_subtitle.moss_files',
            searchTitle: t.video_subtitle_ai_moss_files,
            visible: (_) => videoSubtitleMossPlatformSupported,
            cliAction: videoSubtitleMossFilesCliAction(),
            builder: (SettingsContext c) => VideoSubtitleMossSettingsRow(
              backend: c.appModel.prefsRepo.videoSubtitleMossBackend,
            ),
          ),
        ],
      ),
    ],
  );
}

/// MOSS 运行库与模型的状态行：已就绪 / 缺多少 + 下载（带进度）。
class VideoSubtitleMossSettingsRow extends StatefulWidget {
  const VideoSubtitleMossSettingsRow({
    super.key,
    required this.backend,
    this.port = const AppVideoSubtitleMossPort(),
  });

  final MossBackendPreference backend;
  final VideoSubtitleMossPort port;

  @override
  State<VideoSubtitleMossSettingsRow> createState() =>
      _VideoSubtitleMossSettingsRowState();
}

class _VideoSubtitleMossSettingsRowState
    extends State<VideoSubtitleMossSettingsRow> {
  VideoSubtitleMossState? _state;
  ModelAssetProgress? _download;

  /// 下载 / 删除失败（一直显示到下一次操作或切后端）。
  String? _error;

  /// 读状态失败；下一次读成功就清掉（否则首次读失败后整行停在错误上、也没有下载钮）。
  String? _statusError;

  /// 本机已落盘的 MOSS 文件字节（所有后端 + 权重）；0 = 没有可删的。
  int _diskBytes = 0;
  bool _deleting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    // 下载归全应用登记表（kZZmXQBv7E）：离开设置页再回来接回进行中的那条。
    final Stream<ModelAssetProgress>? running = widget.port.resumeEnsure();
    if (running != null) {
      _download = _starting;
      unawaited(_follow(running));
    }
  }

  static const ModelAssetProgress _starting = ModelAssetProgress(
    receivedBytes: 0,
    totalBytes: null,
    currentItem: null,
    cancelling: false,
  );

  @override
  void didUpdateWidget(VideoSubtitleMossSettingsRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.backend != widget.backend) {
      _error = null;
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    try {
      final VideoSubtitleMossState state = await widget.port.status(
        widget.backend,
      );
      final int disk = await widget.port.diskBytes();
      if (mounted) {
        setState(() {
          _state = state;
          _diskBytes = disk;
          _statusError = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _statusError = '$error');
    }
  }

  Future<void> _ensure() {
    setState(() {
      _error = null;
      _download = _starting;
    });
    return _follow(widget.port.ensure(widget.backend));
  }

  /// 跟一条 MOSS 下载的进度；离开页面只摘掉监听，下载本身继续。
  Future<void> _follow(Stream<ModelAssetProgress> download) async {
    try {
      await for (final ModelAssetProgress e in download) {
        if (!mounted) return;
        setState(() => _download = e);
      }
    } on ModelAssetCancelled {
      // 别处取消了：不算失败，下面重查一遍状态。
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
    if (!mounted) return;
    setState(() => _download = null);
    await _refresh();
  }

  /// 删除：确认框写清会释放多少，删完重新读状态。
  Future<void> _delete() async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.video_subtitle_ai_moss_delete,
      message: t.video_subtitle_ai_moss_delete_confirm(
        size: FushiByteFormat.bytes(_diskBytes),
      ),
      confirmLabel: t.video_subtitle_ai_moss_delete,
      cancelLabel: t.cancel,
      icon: FushiIcons.delete,
      destructive: true,
      nearTrigger: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _deleting = true;
      _error = null;
    });
    try {
      await widget.port.delete();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _deleting = false);
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final VideoSubtitleMossState? state = _state;
    final ModelAssetProgress? download = _download;
    final String? error = _error ?? _statusError;
    final String subtitle =
        error ??
        (state == null
            ? t.video_subtitle_ai_moss_checking
            : state.unavailableReason != null
            ? videoSubtitleMossProblemText(
                VideoSubtitleMossProblem(
                  code: state.unavailableCode,
                  reason: state.unavailableReason!,
                ),
              )
            : state.ready
            ? t.video_subtitle_ai_moss_ready
            : t.video_subtitle_ai_moss_missing(
                size: FushiByteFormat.bytes(state.remainingBytes),
              ));
    final bool canDownload =
        state != null &&
        !state.ready &&
        state.unavailableReason == null &&
        download == null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AdaptiveSettingsRow(
          key: const ValueKey<String>('video-subtitle-moss-files'),
          title: t.video_subtitle_ai_moss_files,
          subtitle: subtitle,
          icon: FushiIcons.download,
          trailing: canDownload
              ? FushiOutlinedButton(
                  key: const ValueKey<String>(
                    'video-subtitle-moss-files-download',
                  ),
                  onPressed: () => unawaited(_ensure()),
                  child: Text(t.audiobook_transcribe_model_download),
                )
              : null,
        ),
        // 删除：盘上有任何 MOSS 文件就给（含别的后端的运行库、下了一半的残留）。
        if (_diskBytes > 0 && download == null)
          AdaptiveSettingsRow(
            key: const ValueKey<String>('video-subtitle-moss-files-delete-row'),
            title: t.video_subtitle_ai_moss_delete,
            subtitle: FushiByteFormat.bytes(_diskBytes),
            icon: FushiIcons.delete,
            trailing: FushiTextButton(
              key: const ValueKey<String>('video-subtitle-moss-files-delete'),
              onPressed: _deleting ? null : () => unawaited(_delete()),
              child: Text(t.video_subtitle_ai_moss_delete),
            ),
          ),
        if (download != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: FushiLinearProgressIndicator(value: download.fraction),
          ),
      ],
    );
  }
}

/// 「模型」分类里的入口行（语音转录旁边）。
SettingsNavigationItem videoSubtitleModelsNavigationItem() =>
    SettingsNavigationItem(
      id: 'models.video_subtitle',
      title: t.video_subtitle_ai_settings_title,
      subtitle: t.video_subtitle_ai_settings_summary,
      icon: FushiIcons.subtitles,
      visible: (_) => isAsrSupported,
      child: buildVideoSubtitleModelsDestination,
    );

/// `models.video_subtitle.moss_files` 上的控制通道动作。
SettingsCliAction videoSubtitleMossFilesCliAction({
  VideoSubtitleMossPort port = const AppVideoSubtitleMossPort(),
}) => SettingsCliAction(
  params: const <SettingsCliParam>[
    SettingsCliParam(
      'op',
      help:
          'status = 查看状态与下载进度（缺省）；download = 后台下载缺的运行库与模型；'
          'delete = 删除本机全部 MOSS 文件（需 --yes）',
      required: false,
    ),
  ],
  confirmWhen: (Map<String, String> args) => args['op']?.trim() == 'delete',
  run: (SettingsContext c, Map<String, String> args) => videoSubtitleMossForCli(
    port,
    c.prefs.videoSubtitleMossBackend,
    args['op'],
  ),
);

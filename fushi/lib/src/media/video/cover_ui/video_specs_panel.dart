/// 作品详情页的技术规格区块（v95）。
///
/// 呈现粒度**跟着数据粒度走**：规格属于文件，不属于作品。所以完整规格表只出现在
/// 「一个文件 = 一部作品」的地方（单文件作品详情页、某一集的媒体信息弹窗）；合集
/// 详情页的作品级信息区**刻意不放**——一个合集十几集，各集分辨率/音轨可以完全不同，
/// 在作品级摆一份规格必然是在骗人（挑第一集还是最常见的？都不对）。合集里逐集看，
/// 走集卡上的 [VideoSpecsInlineLine] 与集卡菜单的媒体信息弹窗。
///
/// 注意 slang 的 `t`：`Translations.of(context)` 返回的是 library-private 类型，
/// **不能写成字段/参数类型**（只能 `final t = ...` 靠推断）。所以下面每个需要文案的
/// widget 都在自己的 `build` 里取一次 t，而不是层层传递。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/discovery/discovery_format.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi/src/media/video/video_playback_info.dart';
import 'package:fushi/src/media/video/video_specs_display.dart';
import 'package:fushi/src/media/video/video_specs_service.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

/// 完整规格表：分辨率 / 动态范围 / 编码 / 色深 / 帧率 / 码率 / 音轨 / 字幕轨。
///
/// 规格未探到时**整块不渲染**（返回 SizedBox.shrink），不显示「加载中」骨架——探测
/// 通常几十毫秒就回来，先闪一个骨架再换成内容比直接出现更晃眼。
class VideoSpecsPanel extends StatefulWidget {
  const VideoSpecsPanel({
    required this.service,
    required this.filePath,
    this.showTitle = true,
    super.key,
  });

  /// 规格服务；null = 宿主没提供（测试或未接线），整块不渲染也不探测。
  final VideoSpecsService? service;

  final String? filePath;

  /// 是否显示「媒体信息」小标题（弹窗里已有标题栏，就不重复）。
  final bool showTitle;

  @override
  State<VideoSpecsPanel> createState() => _VideoSpecsPanelState();
}

class _VideoSpecsPanelState extends State<VideoSpecsPanel> {
  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(VideoSpecsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath ||
        oldWidget.service != widget.service) {
      _resolve();
    }
  }

  void _resolve() {
    final VideoSpecsService? service = widget.service;
    final String? path = widget.filePath;
    if (service == null || path == null || path.isEmpty) return;
    // 详情页只有一个文件，值得直接 resolve（而不是排队）——用户就是为看它才点进来。
    service.resolve(path);
  }

  @override
  Widget build(BuildContext context) {
    final VideoSpecsService? service = widget.service;
    final String? path = widget.filePath;
    if (service == null || path == null || path.isEmpty) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: service,
      builder: (BuildContext context, Widget? _) =>
          _buildPanel(context, service.specsFor(path)),
    );
  }

  Widget _buildPanel(BuildContext context, VideoProbeFacts? facts) {
    if (facts == null) return const SizedBox.shrink();

    final t = Translations.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    final List<(String, String)> rows = <(String, String)>[
      for (final (VideoSpecField field, String value) in videoSpecsFields(
        facts,
      ))
        (
          switch (field) {
            VideoSpecField.resolution => t.video_specs_resolution,
            VideoSpecField.dynamicRange => t.video_specs_dynamic_range,
            VideoSpecField.videoCodec => t.video_specs_video_codec,
            VideoSpecField.bitDepth => t.video_specs_bit_depth,
            VideoSpecField.frameRate => t.video_specs_frame_rate,
            VideoSpecField.bitrate => t.video_specs_bitrate,
            VideoSpecField.audioTracks => t.video_specs_audio_tracks,
            VideoSpecField.subtitleTracks => t.video_specs_subtitle_tracks,
          },
          value,
        ),
    ];

    final List<TrackDisplay> audio = facts.audioTracks
        .map(audioTrackDisplay)
        .toList();
    final List<TrackDisplay> subtitles = facts.subtitleTracks
        .map(subtitleTrackDisplay)
        .toList();

    if (rows.isEmpty && audio.isEmpty && subtitles.isEmpty) {
      return const SizedBox.shrink();
    }

    // 按内容收高：作对话框内容（FushiAlertDialog 的滚动外壳）时有界高度下也不撑满。
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (widget.showTitle) ...<Widget>[
          Text(
            t.video_specs_title,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          SizedBox(height: tokens.spacing.gap),
        ],
        for (final (String label, String value) in rows)
          _SpecRow(label: label, value: value),
        if (audio.isNotEmpty)
          _TrackRow(label: t.video_specs_audio_tracks, tracks: audio),
        if (subtitles.isNotEmpty)
          _TrackRow(label: t.video_specs_subtitle_tracks, tracks: subtitles),
      ],
    );
  }
}

/// 媒体信息弹窗。只在挂载期间采样，上一轮完成后才安排下一轮。
/// 节目切换时不复用旧值，未知值与实测的零秒缓冲分开显示。
class VideoPlaybackSpecs extends StatefulWidget {
  const VideoPlaybackSpecs({required this.read, super.key});

  final Future<VideoPlaybackInfo?> Function() read;

  @override
  State<VideoPlaybackSpecs> createState() => _VideoPlaybackSpecsState();
}

class _VideoPlaybackSpecsState extends State<VideoPlaybackSpecs> {
  Timer? _next;
  VideoPlaybackInfo? _info;

  @override
  void initState() {
    super.initState();
    unawaited(_sample());
  }

  Future<void> _sample() async {
    final VideoPlaybackInfo? info = await widget.read();
    if (!mounted) return;
    setState(() => _info = info);
    _next = Timer(const Duration(seconds: 1), _sample);
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final int? width = _info?.stats.videoWidth;
    final int? height = _info?.stats.videoHeight;
    final int? bytes = _info?.fileBytes;
    final double? fps = _info?.stats.containerFps;
    final double? buffer = _info?.stats.demuxerCacheSeconds;
    const String unknown = '—';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _SpecRow(
          label: t.video_specs_resolution,
          value: width != null && width > 0 && height != null && height > 0
              ? '$width×$height'
              : unknown,
        ),
        _SpecRow(
          label: t.video_specs_video_codec,
          value: _info?.codec ?? unknown,
        ),
        _SpecRow(
          label: t.video_specs_frame_rate,
          value:
              formatFrameRate(fps == null ? null : (fps * 1000).round()) ??
              unknown,
        ),
        _SpecRow(
          label: t.video_specs_bitrate,
          value: formatBitrate(_info?.stats.videoBitrate) ?? unknown,
        ),
        _SpecRow(
          label: t.video_specs_buffer,
          value: buffer != null && buffer >= 0
              ? '${buffer.toStringAsFixed(1)} s'
              : unknown,
        ),
        _SpecRow(
          label: t.video_specs_file_size,
          value: bytes != null && bytes > 0
              ? formatDiscoveryBytes(bytes)
              : unknown,
        ),
      ],
    );
  }
}

/// 一行 label / value，与合集详情页既有事实行同款排布（116px label 列）。
class _SpecRow extends StatelessWidget {
  const _SpecRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 116,
            child: Text(
              label,
              style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
          Expanded(child: FushiSelectableText(value, style: text.bodySmall)),
        ],
      ),
    );
  }
}

/// 音轨 / 字幕轨行：一条轨道一行，标志位跟在名字后面。
class _TrackRow extends StatelessWidget {
  const _TrackRow({required this.label, required this.tracks});

  final String label;
  final List<TrackDisplay> tracks;

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final TextTheme text = Theme.of(context).textTheme;
    final ColorScheme colors = Theme.of(context).colorScheme;

    String line(TrackDisplay track) {
      final List<String> flags = <String>[
        if (track.isDefault) t.video_specs_track_default,
        if (track.isCommentary) t.video_specs_track_commentary,
        if (track.isForced) t.video_specs_track_forced,
      ];
      return flags.isEmpty
          ? track.headline
          : '${track.headline}（${flags.join('、')}）';
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 116,
            child: Text(
              label,
              style: text.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final TrackDisplay track in tracks)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: FushiSelectableText(
                      line(track),
                      style: text.bodySmall,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 一行紧凑规格，给集卡状态行用：`1080p · HDR10 · HEVC`。
class VideoSpecsInlineLine extends StatefulWidget {
  const VideoSpecsInlineLine({
    required this.service,
    required this.filePath,
    this.style,
    super.key,
  });

  /// 规格服务；null = 宿主没提供，整行不渲染也不探测。
  final VideoSpecsService? service;

  final String? filePath;
  final TextStyle? style;

  @override
  State<VideoSpecsInlineLine> createState() => _VideoSpecsInlineLineState();
}

class _VideoSpecsInlineLineState extends State<VideoSpecsInlineLine> {
  @override
  void initState() {
    super.initState();
    _prime();
  }

  @override
  void didUpdateWidget(VideoSpecsInlineLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath ||
        oldWidget.service != widget.service) {
      _unprime(oldWidget.service);
      _prime();
    }
  }

  @override
  void dispose() {
    _unprime(widget.service);
    super.dispose();
  }

  /// 本 widget 当前持有的路径（已 retain 过的那个），用于换路径 / 卸载时精确撤回。
  String? _held;

  void _prime() {
    final VideoSpecsService? service = widget.service;
    final String? path = widget.filePath;
    if (service == null || path == null || path.isEmpty) return;
    service.retain(path);
    _held = path;
    service.prime(<String>[path]);
  }

  /// 撤回 [_prime] 的 retain。**必须走 [_held] 而不是当前 `widget.filePath`**：
  /// didUpdateWidget 里要撤的是**旧**路径，而那时 widget 已经换成新的了。
  void _unprime(VideoSpecsService? service) {
    final String? held = _held;
    if (held == null) return;
    _held = null;
    service?.release(held);
  }

  @override
  Widget build(BuildContext context) {
    final VideoSpecsService? service = widget.service;
    final String? path = widget.filePath;
    if (service == null || path == null || path.isEmpty) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: service,
      builder: (BuildContext context, Widget? _) {
        final String? summary = videoSpecsInlineSummary(service.specsFor(path));
        // 未探到时不占位：集卡高度是钳死的，多一行会把简介挤掉。
        if (summary == null) return const SizedBox.shrink();
        return Text(
          summary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style:
              widget.style ??
              Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        );
      },
    );
  }
}

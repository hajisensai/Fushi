import 'package:flutter/foundation.dart' show immutable;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show kRemoteVideoQualityAuto, kRemoteVideoQualityOriginal;

// 画质菜单：画质侧栏与控制通道（`config run video.player.quality_entry`）共用的唯一
// 数据源。页面把当前播放的画质相关状态拍成 [VideoQualityMenuInput]，
// [buildVideoQualityMenu] 算出分组、顺序、选中与禁用；侧栏只渲染它，控制通道只
// 列它、按 [VideoQualityChoice.id] 查它，两边点选都经 [VideoQualityChoice.kind] +
// [VideoQualityChoice.index] 分派到同一组切档函数。
//
// 纯数据层，与设计系统无关（图标 / 配色由侧栏按 [VideoQualityChoiceRole] 映射）。

/// 一档属于哪条切档路径（决定点选后调哪个切档函数）。
enum VideoQualityChoiceKind {
  /// 视频源扩展的线路 / 媒体服务器同一集的多个版本。
  stream('stream'),

  /// 媒体服务器 / 互联的服务端转码档。
  server('server'),

  /// YouTube 分离流的各档。
  youtube('youtube'),

  /// HLS master 的码率档。
  hls('hls');

  const VideoQualityChoiceKind(this.idPrefix);

  /// [VideoQualityChoice.id] 的分组前缀。
  final String idPrefix;
}

/// 一档在列表里的角色（侧栏据此选图标）。
enum VideoQualityChoiceRole {
  /// 一条线路 / 一个版本。
  route,

  /// 「自动」。
  auto,

  /// 「原画」（服务端不转码）。
  original,

  /// 具体一档码率 / 分辨率。
  preset,
}

/// 画质菜单里的一档。
@immutable
class VideoQualityChoice {
  const VideoQualityChoice({
    required this.kind,
    required this.index,
    required this.role,
    required this.label,
    required this.selected,
    this.subtitle,
    this.enabled = true,
  });

  final VideoQualityChoiceKind kind;

  /// 交给切档函数的下标：「自动」= -1（服务端为 [kRemoteVideoQualityAuto]），
  /// 「原画」= [kRemoteVideoQualityOriginal]，其余为该组列表里的下标。
  final int index;

  final VideoQualityChoiceRole role;
  final String label;
  final String? subtitle;
  final bool selected;

  /// false = 侧栏里置灰、控制通道拒绝（例：YouTube 分离音轨被拒时的各档）。
  final bool enabled;

  /// 控制通道用的稳定 id（同一次播放内）：`<分组>:auto` / `server:original` /
  /// `<分组>:<下标>`。由 [kind] + [role] + [index] 派生，不另存。
  String get id =>
      '${kind.idPrefix}:${switch (role) {
        VideoQualityChoiceRole.auto => 'auto',
        VideoQualityChoiceRole.original => 'original',
        VideoQualityChoiceRole.route || VideoQualityChoiceRole.preset => '$index',
      }}';

  @override
  bool operator ==(Object other) =>
      other is VideoQualityChoice &&
      other.kind == kind &&
      other.index == index &&
      other.role == role &&
      other.label == label &&
      other.subtitle == subtitle &&
      other.selected == selected &&
      other.enabled == enabled;

  @override
  int get hashCode =>
      Object.hash(kind, index, role, label, subtitle, selected, enabled);

  @override
  String toString() =>
      'VideoQualityChoice($id, $label${selected ? ', selected' : ''}'
      '${enabled ? '' : ', disabled'})';
}

/// 菜单里的一组（侧栏组与组之间画分隔线；[header] 非空时组前有小标题）。
@immutable
class VideoQualitySection {
  const VideoQualitySection({required this.choices, this.header});

  final String? header;
  final List<VideoQualityChoice> choices;
}

/// 画质菜单此刻的全部档位。
@immutable
class VideoQualityMenu {
  const VideoQualityMenu({
    this.sections = const <VideoQualitySection>[],
    this.notice,
    this.loading = false,
  });

  final List<VideoQualitySection> sections;

  /// 列表上方的说明（例：分离音轨被拒，各档已禁用）。
  final String? notice;

  /// YouTube 档位还在解析，稍后再问会更全。
  final bool loading;

  /// 按显示顺序摊平的各档。
  List<VideoQualityChoice> get choices => <VideoQualityChoice>[
    for (final VideoQualitySection s in sections) ...s.choices,
  ];

  /// 按 [VideoQualityChoice.id] 查一档；没有为 null。
  VideoQualityChoice? choiceById(String id) {
    for (final VideoQualitySection s in sections) {
      for (final VideoQualityChoice c in s.choices) {
        if (c.id == id) return c;
      }
    }
    return null;
  }
}

/// 媒体服务器 / 互联的服务端转码档快照。
@immutable
class VideoQualityServerInput {
  const VideoQualityServerInput({
    required this.presetLabels,
    required this.selectedIndex,
    required this.offersOriginal,
    this.originalSubtitle,
  });

  final List<String> presetLabels;

  /// 当前档：[kRemoteVideoQualityAuto] / [kRemoteVideoQualityOriginal] / 下标。
  final int selectedIndex;
  final bool offersOriginal;

  /// 「原画」行的副标题（源码率，知道时）。
  final String? originalSubtitle;
}

/// 页面拍下的画质相关状态（[buildVideoQualityMenu] 的全部输入）。
@immutable
class VideoQualityMenuInput {
  const VideoQualityMenuInput({
    this.server,
    this.streamLabels = const <String>[],
    this.streamIndex = -1,
    this.isYoutube = false,
    this.youtubeLabels = const <String>[],
    this.youtubeIndex = -1,
    this.youtubeLoading = false,
    this.separatedAudioRefused = false,
    this.hlsLabels = const <String>[],
    this.hlsIndex = -1,
  });

  /// 非 null = 媒体服务器 / 互联播放。
  final VideoQualityServerInput? server;

  /// 可换的线路 / 版本（只有一条时页面传空：没有可换的）。
  final List<String> streamLabels;
  final int streamIndex;

  final bool isYoutube;
  final List<String> youtubeLabels;
  final int youtubeIndex;
  final bool youtubeLoading;

  /// 本集分离音轨已被拒：YouTube 各档都得挂同一条被拒的音频流，全部禁用。
  final bool separatedAudioRefused;

  final List<String> hlsLabels;

  /// -1 = 自动（master ABR）。
  final int hlsIndex;
}

/// 按优先级（媒体服务器 > 扩展线路 > YouTube > HLS）算出画质菜单。
///
/// - 媒体服务器：同一集有多个版本时版本组在最上（带「版本」小标题），下面是
///   「自动」/「原画」/ 各转码档（换版本与换档互不覆盖）。
/// - 扩展线路：各线路；当前线路是 HLS master 时码率档另成一组接在下面。
/// - YouTube：「自动」+ 各档；分离音轨被拒时全部禁用并带说明；解析中且还没有
///   档位时为空菜单 + [VideoQualityMenu.loading]。
/// - HLS：「自动」+ 各码率档；没有档位时为空菜单。
VideoQualityMenu buildVideoQualityMenu(VideoQualityMenuInput input) {
  final VideoQualityServerInput? server = input.server;
  if (server != null) {
    return VideoQualityMenu(
      sections: <VideoQualitySection>[
        if (input.streamLabels.isNotEmpty)
          VideoQualitySection(
            header: t.media_server_versions,
            choices: _streamChoices(input),
          ),
        VideoQualitySection(
          choices: <VideoQualityChoice>[
            VideoQualityChoice(
              kind: VideoQualityChoiceKind.server,
              index: kRemoteVideoQualityAuto,
              role: VideoQualityChoiceRole.auto,
              label: t.video_quality_auto,
              selected: server.selectedIndex == kRemoteVideoQualityAuto,
            ),
            if (server.offersOriginal)
              VideoQualityChoice(
                kind: VideoQualityChoiceKind.server,
                index: kRemoteVideoQualityOriginal,
                role: VideoQualityChoiceRole.original,
                label: t.video_quality_original,
                subtitle: server.originalSubtitle,
                selected: server.selectedIndex == kRemoteVideoQualityOriginal,
              ),
            for (int i = 0; i < server.presetLabels.length; i++)
              VideoQualityChoice(
                kind: VideoQualityChoiceKind.server,
                index: i,
                role: VideoQualityChoiceRole.preset,
                label: server.presetLabels[i],
                selected: server.selectedIndex == i,
              ),
          ],
        ),
      ],
    );
  }
  if (input.streamLabels.isNotEmpty) {
    return VideoQualityMenu(
      sections: <VideoQualitySection>[
        VideoQualitySection(choices: _streamChoices(input)),
        if (input.hlsLabels.isNotEmpty)
          VideoQualitySection(choices: _hlsChoices(input)),
      ],
    );
  }
  if (input.isYoutube) {
    if (input.youtubeLabels.isEmpty) {
      return VideoQualityMenu(loading: input.youtubeLoading);
    }
    final bool refused = input.separatedAudioRefused;
    return VideoQualityMenu(
      notice: refused ? t.video_quality_separated_audio_refused : null,
      loading: input.youtubeLoading,
      sections: <VideoQualitySection>[
        VideoQualitySection(
          choices: <VideoQualityChoice>[
            VideoQualityChoice(
              kind: VideoQualityChoiceKind.youtube,
              index: -1,
              role: VideoQualityChoiceRole.auto,
              label: t.video_quality_auto,
              selected: input.youtubeIndex == -1,
              enabled: !refused,
            ),
            for (int i = 0; i < input.youtubeLabels.length; i++)
              VideoQualityChoice(
                kind: VideoQualityChoiceKind.youtube,
                index: i,
                role: VideoQualityChoiceRole.preset,
                label: input.youtubeLabels[i],
                selected: input.youtubeIndex == i,
                enabled: !refused,
              ),
          ],
        ),
      ],
    );
  }
  if (input.hlsLabels.isEmpty) return const VideoQualityMenu();
  return VideoQualityMenu(
    sections: <VideoQualitySection>[
      VideoQualitySection(choices: _hlsChoices(input)),
    ],
  );
}

List<VideoQualityChoice> _streamChoices(VideoQualityMenuInput input) =>
    <VideoQualityChoice>[
      for (int i = 0; i < input.streamLabels.length; i++)
        VideoQualityChoice(
          kind: VideoQualityChoiceKind.stream,
          index: i,
          role: VideoQualityChoiceRole.route,
          label: input.streamLabels[i],
          selected: input.streamIndex == i,
        ),
    ];

List<VideoQualityChoice> _hlsChoices(VideoQualityMenuInput input) =>
    <VideoQualityChoice>[
      VideoQualityChoice(
        kind: VideoQualityChoiceKind.hls,
        index: -1,
        role: VideoQualityChoiceRole.auto,
        label: t.video_quality_auto,
        selected: input.hlsIndex == -1,
      ),
      for (int i = 0; i < input.hlsLabels.length; i++)
        VideoQualityChoice(
          kind: VideoQualityChoiceKind.hls,
          index: i,
          role: VideoQualityChoiceRole.preset,
          label: input.hlsLabels[i],
          selected: input.hlsIndex == i,
        ),
    ];

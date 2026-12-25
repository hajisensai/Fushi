/// 「手动指定季集」（集级 UserVerified）——Shoko `CrossRef_AniDB_TMDB_Episode`
/// 里用户逐集手动改链接并保留的用户面。
///
/// 挂在合集详情页集卡的上下文菜单上：从规范作品已有的季 / 集里选一个，写
/// `video_episode_binding_overrides`（刮削时最高优先级，AniDB 集级链接与文件名
/// 解析都不再动它）并**立刻**把分集行改绑过去
/// （[FushiDatabase.pinVideoEpisode]），不等下一次刮削。
library;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';

/// 打开季集选择框并在确认后写库 + 立刻改绑。返回是否改了。
///
/// [workId] 是合集的规范作品行；还没刮出季集时给提示、不弹框。
Future<bool> pinVideoEpisodeBinding({
  required BuildContext context,
  required FushiDatabase database,
  required int workId,
  required String bookUid,
}) async {
  final List<VideoMetadataSeasonEpisodes> loaded = await database
      .getVideoMetadataSeasonsWithEpisodes(workId);
  final List<VideoMetadataSeasonRow> seasons = <VideoMetadataSeasonRow>[
    for (final VideoMetadataSeasonEpisodes s in loaded) s.season,
  ];
  final Map<int, List<VideoMetadataEpisodeRow>> episodesBySeason =
      <int, List<VideoMetadataEpisodeRow>>{
        for (final VideoMetadataSeasonEpisodes s in loaded)
          if (s.episodes.isNotEmpty) s.season.seasonNumber: s.episodes,
      };
  if (!context.mounted) return false;
  if (episodesBySeason.isEmpty) {
    FushiToast.show(
      msg: t.collection_episode_link_unavailable,
      severity: ToastSeverity.info,
    );
    return false;
  }
  // 对话框开着的时候卡片可能被刮削换了编号：记下列出来的每一集是谁，保存时按内容找。
  final Map<(int, int), VideoEpisodeRef> refs = <(int, int), VideoEpisodeRef>{
    for (final VideoEpisodeRef ref in (await database.videoEpisodeRefs(<int>[
      for (final List<VideoMetadataEpisodeRow> rows in episodesBySeason.values)
        for (final VideoMetadataEpisodeRow row in rows) row.id,
    ])).values)
      ref.key: ref,
  };
  final (int, int)? pinned = (await database.getPinnedVideoEpisodes(<String>[
    bookUid,
  ]))[bookUid];
  final List<VideoMetadataEpisodeRow> bound = await database
      .getVideoMetadataEpisodesByBook(bookUid);
  if (!context.mounted) return false;
  (int, int)? initial;
  if (pinned != null) {
    initial = pinned;
  } else if (bound.firstOrNull case final VideoMetadataEpisodeRow row) {
    final VideoMetadataSeasonRow? season = seasons
        .where((VideoMetadataSeasonRow s) => s.id == row.seasonId)
        .firstOrNull;
    if (season != null) initial = (season.seasonNumber, row.episodeNumber);
  }
  final _BindingChoice? picked = await showAppDialog<_BindingChoice>(
    context: context,
    builder: (BuildContext context) => _VideoEpisodeBindingDialog(
      episodesBySeason: episodesBySeason,
      initial: initial,
      canClear: pinned != null,
    ),
  );
  if (picked == null || !context.mounted) return false;
  if (picked.clear) {
    await database.clearVideoEpisodeBindingOverride(bookUid);
    if (!context.mounted) return true;
    FushiToast.show(
      msg: t.collection_episode_link_cleared,
      severity: ToastSeverity.info,
    );
    return true;
  }
  final VideoEpisodeRef? ref = refs[picked.key!];
  final bool saved =
      ref != null &&
      await database.pinVideoEpisode(bookUid: bookUid, picked: ref);
  if (!context.mounted) return saved;
  if (!saved) {
    // 挑的那一集刚被刮削从卡片上拿掉：什么都没写，按现在的卡片重新选。
    return pinVideoEpisodeBinding(
      context: context,
      database: database,
      workId: workId,
      bookUid: bookUid,
    );
  }
  FushiToast.show(
    msg: t.collection_episode_link_saved,
    severity: ToastSeverity.success,
  );
  return true;
}

/// 对话框返回值：`clear` = 清除手动指定；否则 [key] 为选中的 (季, 集)。
class _BindingChoice {
  const _BindingChoice.pick(this.key) : clear = false;
  const _BindingChoice.clear() : key = null, clear = true;
  final (int, int)? key;
  final bool clear;
}

class _VideoEpisodeBindingDialog extends StatefulWidget {
  const _VideoEpisodeBindingDialog({
    required this.episodesBySeason,
    required this.initial,
    required this.canClear,
  });

  final Map<int, List<VideoMetadataEpisodeRow>> episodesBySeason;
  final (int, int)? initial;
  final bool canClear;

  @override
  State<_VideoEpisodeBindingDialog> createState() =>
      _VideoEpisodeBindingDialogState();
}

class _VideoEpisodeBindingDialogState
    extends State<_VideoEpisodeBindingDialog> {
  late final List<int> _seasons = widget.episodesBySeason.keys.toList()..sort();

  /// 文件现在绑的那一集还在卡片里：以它为初值。没有绑定、或旧编号已不在卡片上时没有
  /// 初值，要用户自己选一集才能保存——替他选第一集，直接按保存就钉错了。
  late final bool _initialListed =
      widget.episodesBySeason[widget.initial?.$1]?.any(
        (VideoMetadataEpisodeRow e) => e.episodeNumber == widget.initial!.$2,
      ) ??
      false;
  late int _season = widget.episodesBySeason.containsKey(widget.initial?.$1)
      ? widget.initial!.$1
      : _seasons.first;
  late int? _episode = _initialListed ? widget.initial!.$2 : null;

  List<VideoMetadataEpisodeRow> get _episodes =>
      widget.episodesBySeason[_season] ?? const <VideoMetadataEpisodeRow>[];

  @override
  Widget build(BuildContext context) {
    final int? episode = _episode;
    final ColorScheme cs = Theme.of(context).colorScheme;
    return FushiAlertDialog(
      icon: const FushiIcon(FushiIcons.link),
      title: Text(t.collection_episode_link_manual),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              t.collection_episode_link_hint,
              style: context.fushiType.bodyMedium.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FushiDropdownButtonFormField<int>(
              key: const ValueKey<String>('video-episode-link-season'),
              value: _season,
              items: <DropdownMenuItem<int>>[
                for (final int season in _seasons)
                  DropdownMenuItem<int>(
                    value: season,
                    child: Text(
                      t.collection_episode_link_season(number: season),
                    ),
                  ),
              ],
              onChanged: (int? value) {
                if (value == null || value == _season) return;
                setState(() {
                  _season = value;
                  _episode = null;
                });
              },
            ),
            const SizedBox(height: 12),
            FushiDropdownButtonFormField<int>(
              key: const ValueKey<String>('video-episode-link-episode'),
              value: episode,
              isExpanded: true,
              items: <DropdownMenuItem<int>>[
                for (final VideoMetadataEpisodeRow row in _episodes)
                  DropdownMenuItem<int>(
                    value: row.episodeNumber,
                    child: Text(
                      <String>[
                        t.collection_episode_link_episode(
                          number: row.episodeNumber,
                        ),
                        if (row.title?.trim().isNotEmpty ?? false)
                          row.title!.trim(),
                      ].join(' · '),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (int? value) {
                if (value == null) return;
                setState(() => _episode = value);
              },
            ),
          ],
        ),
      ),
      actions: <Widget>[
        if (widget.canClear)
          FushiDialogAction(
            label: t.collection_episode_link_clear,
            onPressed: () =>
                Navigator.pop(context, const _BindingChoice.clear()),
          ),
        FushiDialogAction(
          label: t.dialog_cancel,
          onPressed: () => Navigator.pop(context),
        ),
        FushiDialogAction(
          kind: FushiDialogActionKind.primary,
          label: t.dialog_save,
          onPressed: episode == null
              ? null
              : () => Navigator.pop(
                  context,
                  _BindingChoice.pick((_season, episode)),
                ),
        ),
      ],
    );
  }
}

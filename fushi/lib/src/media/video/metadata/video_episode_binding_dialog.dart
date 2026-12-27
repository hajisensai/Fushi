/// 「手动指定季集」（集级 UserVerified）——Shoko `CrossRef_AniDB_TMDB_Episode`
/// 里用户逐集手动改链接并保留的用户面。
///
/// 挂在合集详情页集卡的上下文菜单上：从规范作品已有的季 / 集里选一个，写
/// `video_episode_binding_overrides`（刮削时最高优先级，AniDB 集级链接与文件名
/// 解析都不再动它）并**立刻**把分集行改绑过去
/// （[FushiDatabase.pinVideoEpisode]），不等下一次刮削。
///
/// 同一个框里也能给整个目录指定季号（`video_directory_seasons`，[assignDirectorySeason]）：
/// 目录里现有和以后新增的视频都算那一季，集号仍看文件名。绑定要重新刮削才跟着更新，由调用方
/// 在 `onDirectorySeasonChanged` 里发起。
library;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:path/path.dart' as p;

/// 打开季集选择框并在确认后写库 + 立刻改绑。返回是否改了。
///
/// [workId] 是合集的规范作品行；还没刮出季集时只能给目录指定季号，目录也没有（网络地址）时给
/// 提示、不弹框。[onDirectorySeasonChanged] 收到目录指定、改、取消之后季号变了的文件。
Future<bool> pinVideoEpisodeBinding({
  required BuildContext context,
  required FushiDatabase database,
  required int? workId,
  required String bookUid,
  required void Function(Set<String> bookUids) onDirectorySeasonChanged,
}) async {
  final List<VideoMetadataSeasonEpisodes> loaded = workId == null
      ? const <VideoMetadataSeasonEpisodes>[]
      : await database.getVideoMetadataSeasonsWithEpisodes(workId);
  final List<VideoMetadataSeasonRow> seasons = <VideoMetadataSeasonRow>[
    for (final VideoMetadataSeasonEpisodes s in loaded) s.season,
  ];
  final Map<int, List<VideoMetadataEpisodeRow>> episodesBySeason =
      <int, List<VideoMetadataEpisodeRow>>{
        for (final VideoMetadataSeasonEpisodes s in loaded)
          if (s.episodes.isNotEmpty) s.season.seasonNumber: s.episodes,
      };
  if (!context.mounted) return false;
  final _DirectoryChoices? directory = await _directoryChoicesOf(
    database,
    bookUid,
  );
  if (!context.mounted) return false;
  if (episodesBySeason.isEmpty && directory == null) {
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
      directory: directory,
    ),
  );
  if (picked == null || !context.mounted) return false;
  if (picked.directory case final StoredPath changedDirectory) {
    final int? season = picked.directorySeason;
    final List<String> changed = await assignDirectorySeason(
      database,
      directory: changedDirectory,
      seasonNumber: season,
    );
    if (changed.isNotEmpty) onDirectorySeasonChanged(changed.toSet());
    if (!context.mounted) return true;
    FushiToast.show(
      msg: season == null
          ? t.collection_episode_link_directory_cleared
          : t.collection_episode_link_directory_saved(number: season),
      severity: season == null ? ToastSeverity.info : ToastSeverity.success,
    );
    return true;
  }
  if (picked.clear) {
    await database.clearVideoEpisodeBindingOverride(bookUid);
    // 取消单集指定后，这个文件重新归所在目录的季号管。
    if (directory?.current != null) onDirectorySeasonChanged(<String>{bookUid});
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
      onDirectorySeasonChanged: onDirectorySeasonChanged,
    );
  }
  FushiToast.show(
    msg: t.collection_episode_link_saved,
    severity: ToastSeverity.success,
  );
  return true;
}

/// 这个文件所在目录的季号指定。
typedef _DirectoryChoices = ({
  /// 可以指定季号的目录（文件所在的目录；原盘成员是整张盘）。
  StoredPath target,

  /// 目录下现有的视频数。
  int videos,

  /// 现在管着这个文件的目录指定，可能来自上层目录；没有为 null。
  DirectorySeasonAssignment? current,
});

Future<_DirectoryChoices?> _directoryChoicesOf(
  FushiDatabase database,
  String bookUid,
) async {
  final VideoLibrarySnapshot library = await VideoLibraryProjection.of(
    database,
  ).current();
  final StoredPath? path = library.byUid[bookUid]?.videoPath;
  final StoredPath? target = path == null ? null : assignableDirectoryOf(path);
  if (target == null) return null;
  return (
    target: target,
    videos: AssignedDirectorySeasons.videosUnder(target, library.rows),
    current: (await AssignedDirectorySeasons.load(
      database,
    )).assignmentFor(path),
  );
}

String _directoryName(StoredPath directory) {
  final String local = rootRegistry.localPathOrEmpty(directory);
  final String name = p.basename(local);
  return name.isEmpty ? local : name;
}

/// 对话框返回值：清除手动指定、选中的 (季, 集) [key]，或给 [directory] 指定
/// [directorySeason]（null = 取消）。
class _BindingChoice {
  const _BindingChoice.pick(this.key)
    : clear = false,
      directory = null,
      directorySeason = null;
  const _BindingChoice.clear()
    : key = null,
      clear = true,
      directory = null,
      directorySeason = null;
  const _BindingChoice.directory(StoredPath this.directory, int season)
    : key = null,
      clear = false,
      directorySeason = season;
  const _BindingChoice.clearDirectory(StoredPath this.directory)
    : key = null,
      clear = false,
      directorySeason = null;
  final (int, int)? key;
  final bool clear;
  final StoredPath? directory;
  final int? directorySeason;
}

class _VideoEpisodeBindingDialog extends StatefulWidget {
  const _VideoEpisodeBindingDialog({
    required this.episodesBySeason,
    required this.initial,
    required this.canClear,
    required this.directory,
  });

  final Map<int, List<VideoMetadataEpisodeRow>> episodesBySeason;
  final (int, int)? initial;
  final bool canClear;
  final _DirectoryChoices? directory;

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
      : (_seasons.firstOrNull ?? 1);
  late int? _episode = _initialListed ? widget.initial!.$2 : null;

  /// 「应用到整个目录」。卡片还没有季集时只有这一种指定。
  late bool _wholeDirectory = _seasons.isEmpty;

  /// 给目录指定的季号，不限于卡片上已有的季。
  late String _directorySeason = (widget.directory?.current?.season ?? _season)
      .toString();

  List<VideoMetadataEpisodeRow> get _episodes =>
      widget.episodesBySeason[_season] ?? const <VideoMetadataEpisodeRow>[];

  @override
  Widget build(BuildContext context) {
    final int? episode = _episode;
    final int? directorySeason = _wholeDirectory
        ? int.tryParse(_directorySeason.trim(), radix: 10)
        : null;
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
            if (_wholeDirectory)
              _directorySeasonField()
            else ...<Widget>[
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
            if (widget.directory case final _DirectoryChoices directory)
              ..._directorySection(directory, cs),
          ],
        ),
      ),
      actions: <Widget>[
        if (widget.canClear && (!_wholeDirectory || _seasons.isEmpty))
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
          onPressed: _wholeDirectory
              ? directorySeason == null || directorySeason < 0
                    ? null
                    : () => Navigator.pop(
                        context,
                        _BindingChoice.directory(
                          widget.directory!.target,
                          directorySeason,
                        ),
                      )
              : episode == null
              ? null
              : () => Navigator.pop(
                  context,
                  _BindingChoice.pick((_season, episode)),
                ),
        ),
      ],
    );
  }

  Widget _directorySeasonField() => AdaptiveSettingsTextField(
    key: const ValueKey<String>('video-episode-link-directory-season'),
    labelText: t.collection_episode_link_directory_number,
    initialValue: _directorySeason,
    keyboardType: TextInputType.number,
    onChanged: (String value) => setState(() => _directorySeason = value),
  );

  List<Widget> _directorySection(_DirectoryChoices directory, ColorScheme cs) =>
      <Widget>[
        const SizedBox(height: 16),
        SettingsFieldGroup(
          bottomSpacing: 0,
          fields: <Widget>[
            AdaptiveSettingsSwitchRow(
              key: const ValueKey<String>('video-episode-link-directory'),
              title: t.collection_episode_link_directory_apply,
              subtitle: t.collection_episode_link_directory_hint(
                name: _directoryName(directory.target),
                count: directory.videos,
              ),
              value: _wholeDirectory,
              // 卡片还没有季集，逐集指定无从选起。
              onChanged: _seasons.isEmpty
                  ? null
                  : (bool value) => setState(() => _wholeDirectory = value),
            ),
          ],
        ),
        if (directory.current case final DirectorySeasonAssignment current) ...[
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  t.collection_episode_link_directory_current(
                    name: _directoryName(current.directory),
                    number: current.season,
                  ),
                  style: context.fushiType.bodyMedium.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FushiTextButton(
                onPressed: () => Navigator.pop(
                  context,
                  _BindingChoice.clearDirectory(current.directory),
                ),
                child: Text(t.collection_episode_link_directory_clear),
              ),
            ],
          ),
        ],
      ];
}

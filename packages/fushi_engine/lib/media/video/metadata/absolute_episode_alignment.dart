/// 按总集号命名的续作文件（`[26]..[37]`）↔ 条目内集号 `1..12` 的对齐。
///
/// 单条目资料源（Bangumi 一个 subject = 一季）的分集按条目内集号 `1..n` 编排，同时
/// 给出这一集的总集号 [VideoMetadataEpisode.absoluteNumber]。文件名用的是哪一套编号
/// 只看文件自己说不清，所以只在本地集号**放不进**条目内编号、又都落在资料源给出的
/// 总集号范围里时才折算；两套都说得通时按条目内集号处理，不猜。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart'
    show localEpisodeKeyFor;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart'
    show LocalEpisodeKey;

/// 需要从总集号折算成条目内集号的成员：`bookUid -> (season, 条目内集号)`。
///
/// 本地编号取 [fileKeys]（季号线索已经判定过）；不给时按路径解析。[skip] 里的成员编号已有
/// 结论（原盘序 / 识别词偏移），不参与、不改动。
/// [season] 是已经重映射到本地季号的那一季。
Map<String, (int, int)> resolveAbsoluteEpisodeOverrides({
  required List<VideoBookRow> members,
  required VideoMetadataSeason season,
  Map<String, LocalEpisodeKey>? fileKeys,
  Set<String> skip = const <String>{},
}) {
  final Set<int> subjectNumbers = <int>{};
  final Map<int, int> numberByAbsolute = <int, int>{};
  for (final VideoMetadataEpisode episode in season.episodes) {
    subjectNumbers.add(episode.episodeNumber);
    if (episode.absoluteNumber case final int absolute) {
      // 同一总集号指向两集：编号本身有歧义，不折算。
      if (numberByAbsolute.containsKey(absolute)) {
        return const <String, (int, int)>{};
      }
      numberByAbsolute[absolute] = episode.episodeNumber;
    }
  }
  if (numberByAbsolute.entries.every(
    (MapEntry<int, int> entry) => entry.key == entry.value,
  )) {
    return const <String, (int, int)>{};
  }

  final Map<String, int> locals = <String, int>{};
  for (final VideoBookRow member in members) {
    if (skip.contains(member.bookUid)) continue;
    final (int, int)? key =
        (fileKeys == null
                ? localEpisodeKeyFor(
                    member,
                    const <String, (int, int)>{},
                    AssignedDirectorySeasons.none,
                  )
                : fileKeys[member.bookUid])
            ?.key;
    if (key != null && key.$1 == season.seasonNumber) {
      locals[member.bookUid] = key.$2;
    }
  }
  if (locals.values.every(subjectNumbers.contains) ||
      !locals.values.every(numberByAbsolute.containsKey)) {
    return const <String, (int, int)>{};
  }
  return <String, (int, int)>{
    for (final MapEntry<String, int> entry in locals.entries)
      entry.key: (season.seasonNumber, numberByAbsolute[entry.value]!),
  };
}

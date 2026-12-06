/// 音乐来源成员（`source_entries` 里 `media_type = music` 的行）的代表曲目选法。
///
/// 一个文件一行成员，但 CUE 整轨文件的多首曲目共用同一个文件（同一个 `rel_path`）。成员
/// 行的 `media_uid` 记哪一首，运行期扫描收尾（app `MusicLibraryScanner`）与 v183
/// `e3/backfill` 回填必须同一个选法，否则迁移后第一次扫描会把 `media_uid` 改写一遍，
/// 回填还可能挑中软删的那首、把仍在的文件记成缺失。两边都只调这里。
library;

/// 一首候选曲目：`music_tracks.track_uid` 与是否已软删（`deleted_at` 非空）。
typedef MusicSourceMemberCandidate = ({String trackUid, bool softDeleted});

/// [a] 是否比 [b] 更该当成员行的代表：未软删的优先，其次 `track_uid` 小的（按 Dart
/// [String.compareTo]，与数据库排序规则无关）。
bool musicSourceMemberPrefers(
  MusicSourceMemberCandidate a,
  MusicSourceMemberCandidate b,
) {
  if (a.softDeleted != b.softDeleted) return !a.softDeleted;
  return a.trackUid.compareTo(b.trackUid) < 0;
}

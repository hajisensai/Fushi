import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';

/// 发布名（种子标题 / 种子里的文件名）说的是第几季。
///
/// 名字上明写的季号照用。作品名末尾只有一个裸数字的（`Show 2 - 01`）只是线索，可能就是作品名
/// （`Babylon 5 - 01`），BUG-6452。下载之前没有资料可逐集核对，按这部作品自己的情况判，订阅、
/// 去重与整理都问这一份，结论才不会互相打架——打架就会把已有的集再下一遍，或把同一季的文件
/// 分到两个目录：
///
/// 1. 库里同一个名字的文件已经刮削绑定过：照绑定的结论；
/// 2. 用户 / 订阅要的正是那一季：是季号；
/// 3. 这部作品现有的文件在那一季、第 1 季一个都没有：跟着已有的文件走（旧版本把数字一律当
///    季号，落过盘的不能改口）；
/// 4. 连着数字的整串就是作品名：不是季号；
/// 5. 都没有：当季号。
class VideoReleaseSeasons {
  VideoReleaseSeasons({
    Iterable<String> titles = const <String>[],
    this.verdicts = const <(String, int), bool>{},
    this.occupied = const <int>{},
  }) : titles = <String>{...TitleNormalizer.normalizeAll(titles.toList())}
         ..remove('');

  const VideoReleaseSeasons._(this.titles, this.verdicts, this.occupied);

  static const VideoReleaseSeasons none = VideoReleaseSeasons._(
    <String>{},
    <(String, int), bool>{},
    <int>{},
  );

  /// 作品的名字，归一化过。
  final Set<String> titles;

  /// (去掉数字的作品名（归一化）, 数字) → 已经得出的结论。
  final Map<(String, int), bool> verdicts;

  /// 现有文件所在的季。
  final Set<int> occupied;

  static (String, int) clueKey(String title, int number) =>
      (TitleNormalizer.normalize(title), number);

  /// [title] 末尾的 [number] 是不是季号。[requested] 是用户 / 订阅要的那一季。
  bool isSeason(String title, int number, {int? requested}) {
    if (verdicts[clueKey(title, number)] case final bool verdict) {
      return verdict;
    }
    if (requested == number) return true;
    if (occupied.contains(number) && !occupied.contains(1)) return true;
    return !titles.contains(TitleNormalizer.normalize('$title $number'));
  }

  /// 名字里有依据的季号；没写、或末尾的数字其实是作品名时为 null。
  int? writtenSeasonOf(VideoNameInfo info, {int? requested}) =>
      info.season ??
      switch (info.trailingSeason) {
        final int number
            when isSeason(info.series, number, requested: requested) =>
          number,
        _ => null,
      };

  /// 最终按第几季：[writtenSeasonOf]，没有就按要的那一季，再没有按第 1 季。
  ///
  /// 判定数字是作品名时，「要的那一季」若正是那个数字，同样是旧版本从名字里读出来的，不作数。
  int seasonOf(VideoNameInfo info, {int? requested}) =>
      writtenSeasonOf(info, requested: requested) ??
      (requested == info.trailingSeason ? null : requested) ??
      1;

  VideoReleaseSeasons withEvidence({
    Map<(String, int), bool> verdicts = const <(String, int), bool>{},
    Iterable<int> occupied = const <int>[],
  }) => VideoReleaseSeasons._(
    titles,
    <(String, int), bool>{...this.verdicts, ...verdicts},
    <int>{...this.occupied, ...occupied},
  );
}

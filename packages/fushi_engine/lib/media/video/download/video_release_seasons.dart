import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/scraper/work_names.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';

/// 发布名（种子标题 / 种子里的文件名）说的是第几季。
///
/// 下载之前没有资料可逐集核对，订阅、去重与整理都问这一份，结论才不会互相打架——打架就会把
/// 已有的集再下一遍，或把同一季的文件分到两个目录。这里只管发布名的编号；它对应资料里的哪一季
/// 哪一集由 `VideoEpisodeNumbering` 换算。
///
/// 作品名末尾只有一个裸数字的（`Show 2 - 01` / `Babylon 5 - 01`）分两步，不混在一起：数字是不是
/// 作品名的一部分先看名字（[WorkNames]），名字说明不了的看已有的文件（[isSeason]）；是作品名的
/// 就等于没写季号，按用户要的那一季。
class VideoReleaseSeasons {
  const VideoReleaseSeasons({
    this.names = WorkNames.none,
    this.plainTitles = const <String>{},
    this.settled = const <(String, int), bool>{},
  });

  final WorkNames names;

  /// 这部作品已有的文件里，末尾不带裸数字的作品名（[plainTitlesOf]）。
  final Set<String> plainTitles;

  /// 换上一条任务自己的 [settled]。
  VideoReleaseSeasons withSettled(Map<(String, int), bool> settled) =>
      VideoReleaseSeasons(
        names: names,
        plainTitles: plainTitles,
        settled: settled,
      );

  /// 这条任务自己已经落过库的整理意图：(作品名, 末尾数字) → 当时当没当季号。崩溃重放要算出
  /// 同一组目标，所以盖过 [names]。
  final Map<(String, int), bool> settled;

  static (String, int) clueKey(String title, int number) =>
      (TitleNormalizer.normalize(title), number);

  /// 发布名末尾裸数字的 [clueKey]；没有时为 null。
  static (String, int)? clueOf(VideoNameInfo info) =>
      switch (info.trailingSeason) {
        null => null,
        final int number => clueKey(info.series, number),
      };

  /// [fileNames] 里末尾不带裸数字的作品名，已归一化。
  static Set<String> plainTitlesOf(Iterable<String> fileNames) => <String>{
    ...TitleNormalizer.normalizeAll(<String>[
      for (final VideoNameInfo info in parseVideoFilenames(fileNames.toList()))
        if (info.trailingSeason == null) info.series,
    ]),
  }..remove('');

  /// [title] 末尾的 [number] 当不当季号。名字说明不了时看手上有没有同名、不带数字的文件：有
  /// `Show - 01` 在，`Show 2 - 01` 就是续作；没有就按作品名（`Kaiju No. 8`）。
  bool isSeason(String title, int number) =>
      settled[clueKey(title, number)] ??
      names.isSeasonNumber(title, number) ??
      plainTitles.contains(TitleNormalizer.normalize(title));

  /// 作品自己的名字带着 [number]：文件上写着「第 [number] 季」时，那个数字可能是从名字里来的。
  bool nameCarries(int number) =>
      names.mentions(number) ||
      names.headsBefore(number).any((String head) => !isSeason(head, number));

  /// 名字里有依据的季号；没写、或末尾的数字其实是作品名时为 null。
  int? writtenSeasonOf(VideoNameInfo info) =>
      info.season ??
      switch (info.trailingSeason) {
        final int number when isSeason(info.series, number) => number,
        _ => null,
      };

  /// 最终按第几季：[writtenSeasonOf]，没有就按 [requested]（用户 / 订阅要的那一季），再没有按
  /// 第 1 季。
  int seasonOf(VideoNameInfo info, {int? requested}) =>
      writtenSeasonOf(info) ?? requested ?? 1;
}

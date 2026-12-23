// DVD 特典按扫描导入的规则入库，与蓝光 `ensureBlurayDiscTitlesInLibrary` 的特典分支
// 同一规则：带来源、名字取 `<盘名> - T<nn>`、**不进盘合集**（单片盘进了合集就变成多
// 成员合集）；随后由索引器（`discMemberExtras`）挂到正片作品下。已有的行只补缺
// （来源为空才补），幂等，不动用户改过的标题与进度。

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/dvd/dvd_disc.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';

/// [disc] 上的特典 [titlePaths]（须是 [DvdDisc.extras] 里的成员路径）按扫描导入的
/// 规则入库，返回与入参同序的库行。不在 [DvdDisc.extras] 里的路径被忽略。
Future<List<VideoBookRow>> ensureDvdDiscExtrasInLibrary(
  FushiDatabase db, {
  required DvdDisc disc,
  required List<String> titlePaths,
  int? sourceId,
}) async {
  final Map<String, DvdTitle> extraByPath = <String, DvdTitle>{
    for (final DvdTitle t in disc.extras) normalizeVideoPath(t.titlePath): t,
  };
  final List<String> paths = <String>[
    for (final String path in titlePaths)
      if (extraByPath.containsKey(normalizeVideoPath(path))) path,
  ];
  if (paths.isEmpty) return const <VideoBookRow>[];
  // 身份（同路径复用 / 新建 + 无归属认领）由入库单一入口定，整批一个事务。
  final List<VideoAdmissionOutcome> outcomes = await VideoLibraryIntake(db)
      .admitDiscTitles(<DiscTitleAdmission>[
        for (final String path in paths)
          DiscTitleAdmission(
            path: path,
            prepare: videoRowDraft(
              VideoRowDraft(title: extraByPath[normalizeVideoPath(path)]!.name),
            ),
          ),
      ], sourceId: sourceId);
  final List<String> uids = <String>[
    for (final VideoAdmissionOutcome outcome in outcomes)
      outcome.admittedOrThrow.bookUid,
  ];
  final Map<String, VideoBookRow> rows = await db.videoBooksByUids(uids);
  return <VideoBookRow>[for (final String uid in uids) rows[uid]!];
}

/// The library row of DVD title [titlePath] (`<disc>/VIDEO_TS/TITLE_nn.dvdtitle`)
/// that the disc menu just started: the DVD counterpart of
/// `ensureBlurayTitleInLibrary`. An imported title (main feature / episode /
/// extra) returns its existing row; a title the importer filtered out (menu-only
/// short titles) is added by the extras rule (`<disc name> - T<nn>`, the disc's
/// source, not in the disc collection). Returns null when [titlePath] is not a
/// title of a readable DVD.
Future<VideoBookRow?> ensureDvdTitleInLibrary(
  FushiDatabase db,
  String titlePath,
) async {
  final String? root = dvdDiscRootForTitlePath(titlePath);
  final int? number = dvdTitleNumberForPath(titlePath);
  if (root == null || number == null) return null;
  final VideoBookRepository repo = VideoBookRepository(db);
  final String key = normalizeVideoPath(titlePath);
  final String rootKey = normalizeVideoPath(root);
  int? sourceId;
  for (final VideoBookRow row in await repo.listAll()) {
    if (normalizeVideoPath(rootRegistry.localPathOrEmpty(row.videoPath)) ==
        key) {
      return row;
    }
    final String? rowRoot = dvdDiscRootForTitlePath(
      rootRegistry.localPathOrEmpty(row.videoPath),
    );
    if (sourceId == null &&
        rowRoot != null &&
        normalizeVideoPath(rowRoot) == rootKey) {
      sourceId = row.sourceId;
    }
  }
  // Reading the disc proves the title exists before a row is made for it.
  final DvdDisc? disc = await readDvdDisc(root);
  if (disc == null) return null;
  DvdTitleCandidate? candidate;
  for (final DvdTitleCandidate c in disc.candidates) {
    if (c.entry.titleNumber == number) candidate = c;
  }
  if (candidate == null) return null;
  DvdTitle? extra;
  for (final DvdTitle t in disc.extras) {
    if (t.titleNumber == number) extra = t;
  }
  extra ??= DvdTitle(
    entry: candidate.entry,
    discRootPath: disc.rootPath,
    name: dvdExtraTitleName(disc.name, number),
    isMainFeature: false,
    duration: candidate.duration,
    cellIds: candidate.cellIds,
  );
  final List<VideoBookRow> rows = await ensureDvdDiscExtrasInLibrary(
    db,
    disc: DvdDisc(
      rootPath: disc.rootPath,
      name: disc.name,
      discId: disc.discId,
      vmg: disc.vmg,
      titles: disc.titles,
      candidates: disc.candidates,
      extras: <DvdTitle>[extra],
      volumeLabel: disc.volumeLabel,
    ),
    titlePaths: <String>[titlePath],
    sourceId: sourceId,
  );
  return rows.isEmpty ? null : rows.single;
}

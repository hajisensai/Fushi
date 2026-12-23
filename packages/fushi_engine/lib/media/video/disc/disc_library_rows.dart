/// 库里一张原盘（蓝光 / DVD，文件夹盘根或 `.iso` 镜像）上的视频行。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:path/path.dart' as p;

/// 盘根是 [discRootPath] 的标题 / 特典行。只读这张盘的行（按路径前缀走索引），每次都是
/// 库里此刻的内容：导入一张盘的各步边写边问它，不必整表读视频库，也没有要失效的快照。
Future<List<VideoBookRow>> videoRowsOnDisc(
  FushiDatabase db,
  String discRootPath,
) async {
  final String root = normalizeVideoPath(discRootPath);
  // 盘目录里面可能另挂着来源根：那里的成员在库内是另一个前缀，成员目录要单独换算。
  final Set<StoredPath> directories = <StoredPath>{
    rootRegistry.toStored(discRootPath),
    rootRegistry.toStored(p.join(discRootPath, 'BDMV', 'PLAYLIST')),
    rootRegistry.toStored(p.join(discRootPath, 'VIDEO_TS')),
  };
  final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
    for (final VideoBookRow row in await db.videoBooksUnderStoredPaths(
      directories,
    ))
      if (discRootForMemberPath(rootRegistry.localPathOrEmpty(row.videoPath))
          case final String owner when normalizeVideoPath(owner) == root)
        row.bookUid: row,
  };
  return rows.values.toList();
}

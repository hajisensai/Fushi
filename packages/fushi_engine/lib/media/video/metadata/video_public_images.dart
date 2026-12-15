/// 视频刮削资料图里「可以公开出站」的那部分的唯一判据。
///
/// `video_metadata_images.remoteUrl` 不全是公开地址：媒体服务器（Jellyfin / Emby /
/// 飞牛 / Plex）自带资料的图行（provider = `mediaserver`，BUG-5477）存的是用户自己服务器
/// 的地址（去了令牌，仍带私有主机名 / 条目 id）。本机显示可以用它，但任何发到本机以外的
/// 路径（排行榜书架封面、Discord 动态封面、以后的分享卡 / 互联 / 服务端……）都只能经这里取，
/// 不另写 provider 过滤。
library;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataProviderKind;

/// 作品封面图的 kind（新行叫 `cover`；旧行可能仍叫 `poster`）。
const List<String> kVideoCoverImageKinds = <String>['cover', 'poster'];

/// 这一行资料图的 `remoteUrl` 能否发到本机以外（媒体服务器的图不能）。
bool videoMetadataImageIsPublic(VideoMetadataImageRow row) =>
    row.provider != VideoMetadataProviderKind.mediaserver.name;

/// 作品 → 可公开的封面图远端地址（按 position、id 升序，未做 URL 校验，由调用方按各自
/// 出站口径取第一个合格的）。[workId] 给了只查这一部，否则查全部作品。
Future<Map<int, List<String>>> publicVideoCoverUrls(
  FushiDatabase db, {
  int? workId,
}) async {
  final List<VideoMetadataImageRow> rows =
      await (db.select(db.videoMetadataImages)
            ..where(
              ($VideoMetadataImagesTable i) =>
                  (workId == null
                      ? i.workId.isNotNull()
                      : i.workId.equals(workId)) &
                  i.kind.isIn(kVideoCoverImageKinds),
            )
            ..orderBy(<OrderClauseGenerator<$VideoMetadataImagesTable>>[
              ($VideoMetadataImagesTable i) =>
                  OrderingTerm(expression: i.position),
              ($VideoMetadataImagesTable i) => OrderingTerm(expression: i.id),
            ]))
          .get();
  final Map<int, List<String>> out = <int, List<String>>{};
  for (final VideoMetadataImageRow r in rows) {
    if (!videoMetadataImageIsPublic(r)) continue;
    (out[r.workId!] ??= <String>[]).add(r.remoteUrl);
  }
  return out;
}

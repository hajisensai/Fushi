/// 视频下载落地的受管来源规则（唯一实现）：哪些来源能当下载目标、默认用哪一个。
///
/// 番剧选种、对端代下载、`dl` 命令、旧订阅的最后一次导入（宿主步骤
/// `n1/legacy_plans_final`，那一刻偏好仓库还没加载）共用这一套，不各写一份。
library;

import 'dart:io';

import 'package:collection/collection.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as path;

/// 默认下载来源的偏好键（0 = 尚未选择）。
const String kVideoDownloadTargetSourceIdPrefKey =
    'video_download_target_source_id';

/// [db] 里当前设备可访问的本地受管视频来源（本地传输、绝对路径、目录存在）。
Future<List<MediaSourceRow>> managedVideoDownloadSourcesIn(
  FushiDatabase db,
) async {
  final List<MediaSourceRow> sources = await db.getMediaSourcesByKind('video');
  return sources
      .where(
        (MediaSourceRow source) =>
            source.transport == 'local' &&
            path.isAbsolute(source.rootPath) &&
            Directory(source.rootPath).existsSync(),
      )
      .toList(growable: false);
}

/// 默认下载来源：用户选的 [preferred] 还在 [sources] 里就用它，否则第一个；一个都
/// 没有 → null。
MediaSourceRow? pickDefaultVideoDownloadSource(
  List<MediaSourceRow> sources, {
  required int? preferred,
}) =>
    sources.firstWhereOrNull(
      (MediaSourceRow source) => source.id == preferred,
    ) ??
    sources.firstOrNull;

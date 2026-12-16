/// 视频发现「搜作品 → 搜资源（种子）→ 入队下载」的操作声明（拍板台 q0otHl9KCO：CLI / 控制通道
/// 补番）。实现在 app `fushi/lib/src/ops/ctl_video_discovery_routes.dart`（`bind`），CLI 命令在
/// `commands/video_discovery_commands.dart`（`video discover / resources / get` 与动画口径
/// 的 `anime search / torrents / get`，同一组操作），都引用这里的同一个对象。
///
/// 这是视频发现页、资源搜索页与「下载动画」对话框共用的那条确定性路径：入队一律交给下载
/// 管线（`enqueueLocalVideoDownload`），任务出现在下载中心，撤销 = 取消这个任务
/// （[AppDownloadOps.cancel]）；CLI 侧对应 `dl cancel <jobId>` / `dl rm <jobId>`。
///
/// op id 与路径沿用迁移前的手写路由（id 已持久化进操作记录 `ai_agent_actions.op_id`）。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class VideoDiscoveryOps {
  /// 路由根。
  static const String root = '/api/admin/video/discovery';

  /// 发现分类（`all` = 不限）。
  static const List<String> categories = <String>[
    'anime',
    'tv',
    'movie',
    'all',
  ];

  /// 资源的包形态过滤值。
  static const List<String> packScopes = <String>['all', 'batch', 'single'];

  /// 入队的字幕策略。
  static const List<String> subtitlePolicies = <String>[
    'none',
    'bestEffort',
    'required',
  ];

  static const OpParam searchQuery = OpParam.string(
    'q',
    description: 'Search text.',
    required: true,
  );

  static const OpParam searchCategory = OpParam.string(
    'category',
    description: 'anime, tv, movie or all (default all).',
    enumValues: categories,
  );

  static const OpParam searchPage = OpParam.integer(
    'page',
    description: 'Result page (1-based).',
    min: 1,
  );

  static const OpSpec search = OpSpec(
    id: 'video.discovery.search',
    method: 'GET',
    pattern: '$root/search',
    summary:
        'Search anime / TV / movie works in the discovery sources. Returns '
        'opaque work ids valid during this app run only.',
    params: <OpParam>[searchQuery, searchCategory, searchPage],
  );

  static const OpParam workId = OpParam.string(
    'id',
    description: 'Work id from video.discovery.search.',
    required: true,
    inPath: true,
  );

  static const OpParam resourcesQuery = OpParam.string(
    'q',
    description: 'Override the search text.',
  );

  static const OpParam resourcesEpisode = OpParam.integer(
    'episode',
    description:
        'Only keep resources that cover this episode (single releases of '
        'that episode, ranges / season packs that include it, and releases '
        'whose title names no episode).',
    min: 1,
  );

  static const OpParam resourcesPack = OpParam.string(
    'pack',
    description:
        'batch = only multi-episode packs (episode range or season pack), '
        'single = only single-episode or unnumbered releases, all (default).',
    enumValues: packScopes,
  );

  static const OpSpec resources = OpSpec(
    id: 'video.discovery.resources',
    method: 'GET',
    pattern: '$root/works/:id/resources',
    summary:
        'Search downloadable resources (torrents) for a discovered work. '
        'Returns opaque resource ids for video.discovery.acquire, valid during '
        'this app run only. Each resource carries what is needed to pick one: '
        'size, seeders / leechers / completed, resolution, release group, '
        'indexer trusted / remake flags, info hash, publish time and the '
        'episode scope parsed from its title (episodes.kind: single, range, '
        'season or unknown; pack = several episodes). Each resource also '
        'carries burnedInSubtitles (subtitles hard-coded into the picture, '
        'e.g. 内嵌 / 硬字幕 / HardSub) and dubOnly (dubbed audio without the '
        'original track); those are listed last. For language learning, do '
        'not recommend them: prefer original-language releases with soft '
        '(embedded track / external) subtitles, and only offer a flagged '
        'one when nothing else exists, saying why.',
    params: <OpParam>[workId, resourcesQuery, resourcesEpisode, resourcesPack],
  );

  static const OpParam resourceId = OpParam.string(
    'id',
    description: 'Resource id from video.discovery.resources.',
    required: true,
  );

  static const OpParam acquireSourceId = OpParam.integer(
    'sourceId',
    description: 'Target video source id (default: preferred source).',
  );

  static const OpParam acquireSubtitles = OpParam.string(
    'subtitles',
    description: 'Subtitle policy: none, bestEffort (default) or required.',
    enumValues: subtitlePolicies,
  );

  static const OpSpec acquire = OpSpec(
    id: 'video.discovery.acquire',
    method: 'POST',
    pattern: '$root/acquire',
    summary:
        'Queue a resource for download into a managed video source. Returns the '
        'download job id (track with the downloads ops). Errors use the same '
        'codes as the downloads ops: 409 action_required when the download '
        'backend needs setup, 409 conflict when it is already queued. Undo '
        'cancels the job and deletes its partial data (a finished download '
        'is kept).',
    risk: OpRisk.write,
    longRunning: true,
    params: <OpParam>[resourceId, acquireSourceId, acquireSubtitles],
  );
}

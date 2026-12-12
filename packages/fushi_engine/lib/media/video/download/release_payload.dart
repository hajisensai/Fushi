/// 一条下载任务下来的发布载荷是什么形态：`video_download_jobs.release_payload` 列（v184）
/// 的类型化视图。
///
/// 形态在整理阶段（materialize）由整理计划一次认定（[ReleasePayload.ofPlan] /
/// [ReleasePayload.ofLegacyVideoCount]），与整理意图一起落库；之后的入库、字幕、删除、
/// 补救只读 `job.releasePayload` 做穷尽 `switch`，不再各自从文件行反推「是不是原盘」
/// 「有没有同包并列作品」「是不是多部电影」。
///
/// 列里存的字符串是**冻结的持久格式**（`loose` / `disc` / `siblingWorks` /
/// `collectionPack`），只在这里编解码一次；v184 迁移按同一组判据给存量任务回填
/// （`fushi_core` 的 `migrations/v184_release_payload.dart`）。
library;

import 'package:fushi_core/fushi_core.dart'
    show VideoDownloadJobFileRow, VideoDownloadJobRow;

import 'package:fushi_engine/media/video/download/video_download_organizer.dart'
    show
        VideoOrganizationKind,
        VideoOrganizationPlan,
        VideoOrganizationFilePlan;

/// 一条任务的发布载荷形态。
sealed class ReleasePayload {
  const ReleasePayload();

  /// 从持久值还原；认不出的值（行被改坏或来自更新的版本）返回 null，由读取方按
  /// 「缺载荷」处理（[VideoDownloadJobReleasePayload.releasePayloadOrNull]）。
  static ReleasePayload? parse(String? stored) => switch (stored) {
    LooseReleasePayload._stored => const LooseReleasePayload(),
    DiscReleasePayload._stored => const DiscReleasePayload(),
    SiblingWorksReleasePayload._stored => const SiblingWorksReleasePayload(),
    CollectionPackReleasePayload._stored =>
      const CollectionPackReleasePayload(),
    _ => null,
  };

  /// 受管视频（或旧计划）的整理计划认出的形态。判据（第一条命中即定）：
  ///
  /// 1. 只有整盘落位的原盘、没有散装视频 → [DiscReleasePayload]（旧计划从不整盘落位）；
  /// 2. 剧集计划里有同包并列作品（[VideoOrganizationFilePlan.siblingWork]）→
  ///    [SiblingWorksReleasePayload]；
  /// 3. 电影计划里不止一部正片 → [CollectionPackReleasePayload]；
  /// 4. 其余 → [LooseReleasePayload]。
  factory ReleasePayload.ofPlan(VideoOrganizationPlan plan) {
    final List<VideoOrganizationFilePlan> videos = <VideoOrganizationFilePlan>[
      for (final VideoOrganizationFilePlan file in plan.files)
        if (file.jobFileKind == 'video') file,
    ];
    if (videos.isEmpty && plan.discs.isNotEmpty) {
      return const DiscReleasePayload();
    }
    return switch (plan.kind) {
      VideoOrganizationKind.episodic
          when videos.any((VideoOrganizationFilePlan f) => f.siblingWork) =>
        const SiblingWorksReleasePayload(),
      VideoOrganizationKind.movie when videos.length > 1 =>
        const CollectionPackReleasePayload(),
      _ => const LooseReleasePayload(),
    };
  }

  /// 旧 JSON 计划原地核对后的形态：电影任务多于一部视频是合集，其余散装（旧计划不认
  /// 原盘、不分并列作品）。
  factory ReleasePayload.ofLegacyVideoCount({
    required bool movie,
    required int videoCount,
  }) => movie && videoCount > 1
      ? const CollectionPackReleasePayload()
      : const LooseReleasePayload();

  /// 落库的持久值（冻结格式）。
  String get stored;

  /// 入库时有没有散装视频文件要逐个建条目（只有原盘的载荷没有）。
  bool get hasLooseVideos => switch (this) {
    DiscReleasePayload() => false,
    LooseReleasePayload() ||
    SiblingWorksReleasePayload() ||
    CollectionPackReleasePayload() => true,
  };

  /// [row] 是不是同包并列作品的正片：只有 [SiblingWorksReleasePayload] 里「`video` 行、
  /// 没有集号」的行是（受管剧集任务里整理器只给认出集号的正片写 `video`，认不出的进
  /// `Extras/` 成 `extra`，所以这个组合在别的形态里不会出现）。下游据此分流：入库按目录
  /// 单独建合集、不进任务合集；字幕不拿任务身份给它配；刮削只认任务合集。
  bool isSiblingWork(VideoDownloadJobFileRow row) => switch (this) {
    SiblingWorksReleasePayload() => row.kind == 'video' && row.episode == null,
    LooseReleasePayload() ||
    DiscReleasePayload() ||
    CollectionPackReleasePayload() => false,
  };

  @override
  String toString() => 'ReleasePayload($stored)';
}

/// 散装：一部作品的逐集文件，或单部正片（可能另带整盘落位的原盘）。
final class LooseReleasePayload extends ReleasePayload {
  const LooseReleasePayload();

  static const String _stored = 'loose';

  @override
  String get stored => _stored;

  @override
  bool operator ==(Object other) => other is LooseReleasePayload;

  @override
  int get hashCode => _stored.hashCode;
}

/// 原盘：只有整盘落位的蓝光 / DVD / 镜像（BUG-4245），没有散装视频；入库按盘走。
final class DiscReleasePayload extends ReleasePayload {
  const DiscReleasePayload();

  static const String _stored = 'disc';

  @override
  String get stored => _stored;

  @override
  bool operator ==(Object other) => other is DiscReleasePayload;

  @override
  int get hashCode => _stored.hashCode;
}

/// 补完作品：剧集合集包里夹带另一部作品的正片（并列作品，kg41f2PGdC）。并列作品的
/// 行见 [ReleasePayload.isSiblingWork]。
final class SiblingWorksReleasePayload extends ReleasePayload {
  const SiblingWorksReleasePayload();

  static const String _stored = 'siblingWorks';

  @override
  String get stored => _stored;

  @override
  bool operator ==(Object other) => other is SiblingWorksReleasePayload;

  @override
  int get hashCode => _stored.hashCode;
}

/// 合集：一颗种子里多部电影（BUG-2007），逐部入库，主片沿用任务标题。
final class CollectionPackReleasePayload extends ReleasePayload {
  const CollectionPackReleasePayload();

  static const String _stored = 'collectionPack';

  @override
  String get stored => _stored;

  @override
  bool operator ==(Object other) => other is CollectionPackReleasePayload;

  @override
  int get hashCode => _stored.hashCode;
}

/// 任务行上已落库的发布载荷。
extension VideoDownloadJobReleasePayload on VideoDownloadJobRow {
  /// 整理阶段写下的形态；还没整理（或不落视频库的形态）为 null，值认不出也为 null。
  ReleasePayload? get releasePayloadOrNull =>
      ReleasePayload.parse(releasePayload);
}

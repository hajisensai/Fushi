import 'ledger.dart';

/// `fushi_loop_db_reads` 的账。规则说明见 `lib/src/rules/loop_db_reads.dart`。
///
/// 手里有一串键就一次读齐：有批量版的单条读口不许出现在循环里。
/// kind = 单条读口的方法名。
abstract final class LoopDbReads {
  static const String ruleName = 'fushi_loop_db_reads';

  /// 单条读口 → 该用的批量读口。新增一对「单条 + 批量」就在这里登记。
  ///
  /// `getMediaCollectionById` 不登记：它在循环里几乎都是合集搬动 / 合并 / 归类的逐步
  /// 编辑，前一步会改名、清空甚至删掉后一步要看的合集，必须读现值。
  static const Map<String, String> batchOf = <String, String>{
    'getVideoBookByBookUid':
        'videoBooksByUids (or getCollectionVideoBooks for the members of one '
        'collection)',
    'getByBookUid': 'getByBookUids (or getCollectionVideos)',
    'getVideoScrapeMeta': 'getVideoScrapeMetaForBooks',
    'getMediaImagesForBook': 'getMediaImagesForBooks',
    'getItemImages': 'getItemImagesForEntries',
    'getVideoMetadataWorkByBook': 'getVideoMetadataWorksFor',
    'getVideoMetadataWorkByCollection': 'getVideoMetadataWorksFor',
    'getVideoMetadataEpisodes': 'getVideoMetadataSeasonsWithEpisodes',
    'getVideoMetadataEpisodesByBook': 'getVideoMetadataEpisodesOfBooks',
    'getVideoMetadataProviderIdentities':
        'getVideoMetadataIdentitiesOfWorks / getVideoMetadataCastRows',
    'getVideoMetadataImages':
        'getVideoMetadataImagesOfWorks / getVideoMetadataImagesOfEpisodes',
    'getVideoMetadataPerson': 'getVideoMetadataPeopleByKeys',
    'getVideoMetadataCharacter': 'getVideoMetadataCharactersByKeys',
    'loadVideoMetadataWork': 'loadVideoMetadataWorks',
    'getEpubBookByUid': 'getEpubBooksByUids',
    'resolveEpubBookKeyByUid': 'resolveEpubBookKeysForMembers',
    'getSrtBookByUid': 'getSrtBooksByUids',
    'videoTagAddedAtByName': 'allVideoTagAddedAtByName',
    'tagTombstonesByName': 'allTagTombstonesByName',
  };

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: const <String>[
      'fushi/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
    ],
    kinds: batchOf.keys.toSet(),
    allowances: const <Allowance>[
      // ALLOWANCES-BEGIN
      Allowance(
        'fushi/lib/src/media/video/media_server/media_server_library.dart',
        'getByBookUid',
        1,
        '逐个叶子联网取作品并入库，前一部剧入库后同剧的叶子要看到新行才跳过',
      ),
      Allowance(
        'fushi/lib/src/media/video/online/anime_source_library.dart',
        'getByBookUid',
        1,
        '逐集发起下载 / 登记之间有长耗时等待，登记前读当下的行',
      ),
      Allowance(
        'fushi/lib/src/models/app_model.dart',
        'getVideoBookByBookUid',
        1,
        '逐个视频向媒体服务器要身份再上报，两项之间有网络往返',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/home_video_page.dart',
        'getVideoBookByBookUid',
        1,
        '闭包只在用户确认批量改语言时逐项「读旧值再写」，留作撤销，条数是选中的散卡数',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_history/books.part.dart',
        'getSrtBookByUid',
        1,
        '同上',
      ),
      Allowance(
        'fushi/lib/src/sync/sync_orchestrator/stream_videos.part.dart',
        'getVideoBookByBookUid',
        1,
        '逐条 PUT 之间有网络往返，发布前重读当下的行，防把刚删的视频发布出去',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/library/video_library_maintenance.dart',
        'getVideoBookByBookUid',
        1,
        '封面写锁内重读当前指针，用快照会盖掉用户刚手选的封面',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/metadata/video_metadata_database_store.dart',
        'getVideoMetadataEpisodes',
        2,
        '落库逐季写分集、写完取回新行 id，下一季的写依赖上一季已落库',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/metadata/video_source_metadata_indexer.dart',
        'getVideoMetadataWorkByBook',
        1,
        '逐作品索引期间别的写手（在线刮削、别端同步）会改作品行，判「还没建档」要读现值',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/metadata/video_source_metadata_indexer.dart',
        'getVideoMetadataWorkByCollection',
        1,
        '同上',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/subtitle/download_subtitle_retry.dart',
        'getVideoBookByBookUid',
        1,
        '同一视频可有多条字幕任务，后一条要看到前一条刚写的主字幕源',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/subtitle/library_subtitle_fill.dart',
        'getVideoBookByBookUid',
        1,
        '撤销逐项在事务里重读：用户改过字幕选择的不动',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/video_content_fingerprint.dart',
        'getVideoBookByBookUid',
        2,
        '存量：来源重扫按 uid 逐个取，待改 videoBooksByUids',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/video_library_intake.dart',
        'getVideoBookByBookUid',
        1,
        '存量：入库逐条认领，待改 videoBooksByUids',
      ),
      Allowance(
        'packages/fushi_engine/lib/sync/video_metadata_work_target.dart',
        'getVideoMetadataWorkByBook',
        1,
        '逐条落库前比新旧，前一条的 apply 可能连带改别的作品行',
      ),
      Allowance(
        'packages/fushi_engine/lib/sync/video_metadata_work_target.dart',
        'getVideoMetadataWorkByCollection',
        1,
        '同上',
      ),
      // ALLOWANCES-END
    ],
  );
}

import 'ledger.dart';

/// `fushi_batch_db_writes` 的账。规则说明见 `lib/src/rules/batch_db_writes.dart`。
///
/// 一批条目一次写完：有批量写口的 `FushiDatabase` 单条写口不许出现在循环里。
/// kind = 单条写口的方法名。
abstract final class BatchDbWrites {
  static const String ruleName = 'fushi_batch_db_writes';

  /// 单条写口 → 该用的批量写口。新增一对「单条 + 批量」就在这里登记。
  static const Map<String, String> batchOf = <String, String>{
    'addToCollection': 'addAllToCollection',
    'addToCollectionRaw': 'addAllToCollection',
    'removeFromCollection': 'removeAllFromCollection',
    'removeFromCollectionRaw': 'removeAllFromCollection',
    'removeFromCollectionAutomatically': 'removeAllFromCollectionAutomatically',
    'removeEntryFromAllCollections': 'removeEntriesFromAllCollections',
    'adoptRemoteCollectionMember': 'adoptRemoteCollectionMembers',
    'setEpubBookCompleted': 'setEpubBooksCompleted',
    'updateVideoDownloadJobFile': 'writeVideoDownloadJobFiles',
    'upsertVideoDownloadJobFile': 'writeVideoDownloadJobFiles',
    'setPref': 'setPrefs',
    'deletePref': 'deletePrefs',
    'setPrefIfNewer': 'setPrefsIfNewer',
    'deleteEpubBook': 'deleteEpubBooks',
    'deleteVideoBook': 'deleteVideoBooks',
    'upsertGalgame': 'upsertGalgames',
    'confirmMediaLink': 'confirmMediaLinks',
    'removeMediaLink': 'removeMediaLinks',
    'updateVideoDownloadSubscription': 'updateVideoDownloadSubscriptions',
    'deleteSyncBaseline': 'deleteSyncBaselines',
    'addTagToVideoBook': 'addTagToVideoBooks',
    'removeTagFromVideoBook': 'removeTagFromVideoBooks',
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
      Allowance(
        'packages/fushi_engine/lib/media/video/download/video_download_pipeline/'
            'library_video_stages.part.dart',
        'updateVideoDownloadJobFile',
        1,
        '伴随件逐个在磁盘上改名，改完一个就得把新位置落库：攒到最后写，中途被杀掉时'
            '已搬走的文件在库里还指着旧位置',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/video_library_intake.dart',
        'addToCollection',
        1,
        '同一个条目加进若干个不同的合集（循环的是合集，每个合集只加一条），'
            '批量写口是「一个合集加一批成员」，用不上',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/source_library/book_library_prune.dart',
        'deleteEpubBook',
        2,
        '逐本删行再收它的正文副本，一本失败只记错并跳过，其余照删；'
            '整批一个事务会让一本坏书挡住全部',
      ),
      Allowance(
        'fushi/lib/src/media/media_source.dart',
        'setPrefIfNewer',
        1,
        '按顺序找第一个还留着旧键的来源，搬完一条就返回，循环里最多写一次',
      ),
      Allowance(
        'fushi/lib/src/sync/deletion_push_ledger.dart',
        'deleteSyncBaseline',
        1,
        '同一个 key 在固定三个维度各删一行，批量写口是「一个维度删一批 key」，用不上',
      ),
      Allowance(
        'packages/fushi_core/lib/src/database/database_video_domain.part.dart',
        'addTagToVideoBook',
        1,
        '给同一条视频打几个不同的标签（循环的是标签），批量写口是「一个标签打给一批视频」，用不上',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/video_book_repository.dart',
        'addTagToVideoBook',
        1,
        '给同一条视频打几个不同的标签（循环的是标签），批量写口是「一个标签打给一批视频」，用不上',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/video_library_intake.dart',
        'addTagToVideoBook',
        1,
        '给同一条视频打几个不同的标签（循环的是标签），批量写口是「一个标签打给一批视频」，用不上',
      ),
    ],
  );
}

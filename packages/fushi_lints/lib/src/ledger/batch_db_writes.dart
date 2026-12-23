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
    'addAllToCollection': 'addAllToCollections',
    'createMediaCollection': 'createMediaCollections',
    'reorderCollectionItemsAutomatically': 'reorderCollectionsAutomatically',
    'removeFromCollection': 'removeAllFromCollection',
    'removeFromCollectionRaw': 'removeAllFromCollection',
    'removeFromCollectionAutomatically': 'removeAllFromCollectionAutomatically',
    'removeEntryFromAllCollections': 'removeEntriesFromAllCollections',
    'adoptRemoteCollectionMember': 'adoptRemoteCollectionMembers',
    'setEpubBookCompleted': 'setEpubBooksCompleted',
    'updateVideoDownloadJobFile': 'writeVideoDownloadJobFiles',
    'upsertVideoDownloadJobFile': 'writeVideoDownloadJobFiles',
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
        'packages/fushi_engine/lib/media/collections/collection_merge.dart',
        'addAllToCollection',
        1,
        '逐个源合集并进同一个目标：下一个源要看到上一个并完后的成员、墓碑与分组键',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/collections/library_organize/library_organize_apply.dart',
        'addAllToCollection',
        2,
        '一条整理提案一步、各自记账可单独撤销；后一条看得到前一条写完的库',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/collections/library_organize/library_organize_apply.dart',
        'createMediaCollection',
        4,
        '同上：建合集与撤销重建都按单条提案进行，查重要看到前一条的结果',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/collections/library_organize/organize_convergence.dart',
        'addAllToCollection',
        1,
        '逐个被删合集找接手者：下一个的接手者可能就是上一个刚重建 / 刚吸收分组键的',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/collections/library_organize/organize_convergence.dart',
        'createMediaCollection',
        1,
        '同上',
      ),
      Allowance(
        'packages/fushi_engine/lib/sync/collection_sync_engine.dart',
        'createMediaCollection',
        1,
        '同步按清单逐个合集裁决并落地，每个合集另有自己的成员镜像与墓碑替换',
      ),
      Allowance(
        'packages/fushi_engine/lib/media/video/download/video_download_pipeline/'
            'library_video_stages.part.dart',
        'updateVideoDownloadJobFile',
        1,
        '伴随件逐个在磁盘上改名，改完一个就得把新位置落库：攒到最后写，中途被杀掉时'
            '已搬走的文件在库里还指着旧位置',
      ),
    ],
  );
}

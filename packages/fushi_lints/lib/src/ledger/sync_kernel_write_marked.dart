import 'ledger.dart';

/// `fushi_sync_kernel_write_marked` 的账。规则说明见
/// `lib/src/rules/sync_kernel_write_marked.dart`。
///
/// 2026-12-02 新增（架构重构 B7 第 4 次复审）：「这个 DAO 写不写同步内核的表」从定义处
/// 派生，给 `fushi_backup_merge_kernel_tables` 认。内核表集合与标注类名都在
/// `backup_merge_kernel_tables.dart` 的 `BackupMergeKernelTables` 写一次。写内核表的
/// 声明没有豁免：新增时 fushi_core 里每个写内核表的声明都已标上。
///
/// 2026-12-02 第 6 次复审：作用域从 fushi_core 扩到所有能拿到 `FushiDatabase` 的包
/// （`BackupMergeKernelTables.markedPackages`）——fushi_engine / 应用里包一层再写内核表
/// 的函数以前不要求标注，备份合并调它就绕过了 `fushi_backup_merge_kernel_tables`。
/// 没说是哪张表的 drift 表对象（`TableInfo` 等）交给写入口、对 `dynamic` 接收者调到与
/// 带标注成员同名的成员，同样要表态。
///
/// 2026-12-02 第 5 次复审：表名运行时才定的写入也要表态（[dynamicKind]）。通用写入
/// helper 的表名形参标 `@writtenTableName`（判据挪到调用处）；表名来自固定的非内核表清单、
/// 又不经形参的，登记在下面，理由写明写的是哪些表。
abstract final class SyncKernelWriteMarks {
  static const String ruleName = 'fushi_sync_kernel_write_marked';

  /// 声明体写了内核表（或调用了带标注的声明），自己却没带 `@writesSyncKernelTable`。
  static const String unmarkedKind = 'unmarked_kernel_write';

  /// 声明带了 `@writesSyncKernelTable`，体里却找不到任何写内核表的证据——标注会把读的
  /// DAO 也挡在备份合并之外，多标与漏标一样要改。
  static const String unneededKind = 'unneeded_kernel_write_mark';

  /// 写入的表名运行时才定（写语句的目标表名求不出，或给 `@writtenTableName` 形参传了
  /// 求不出的名字），声明却没表态：既没把表名经自己的 `@writtenTableName` 形参交给调用方，
  /// 也没带 `@writesSyncKernelTable`。确实只写非内核表的，在下面登记成动态表名写入，理由
  /// 写明写的是哪些表。
  static const String dynamicKind = 'unmarked_dynamic_table_write';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'packages/fushi_core/lib/src/database/database_music_identity.part.dart',
      dynamicKind,
      1,
      '_rewriteAliasedReference：曲目 uid 并号时按 kMusicTrackUidReferences 逐表改写'
          '引用，表名取自那张常量清单（music_* 表、video_theme_song_spans、'
          'mined_sentences 等），没有同步内核的表。',
    ),
    Allowance(
      'packages/fushi_core/lib/src/database/database_video_domain.part.dart',
      dynamicKind,
      1,
      'purgeDanglingVideoBookRefs：按循环里的字面量清单（collection_relations、'
          'video_episode_binding_overrides、video_collection_section_overrides、'
          'media_images、video_scrape_meta、video_metadata_works）删悬空 book_uid 行，'
          '没有同步内核的表。',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 与 BackupMergeKernelTables.markedPackages 一一对应（测试守）。
    scope: <String>[
      'packages/fushi_core/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_audio/lib/',
      'packages/fushi_anki/lib/',
      'packages/fushi_dictionary/lib/',
      'packages/fushi_music/lib/',
      'packages/fushi_rwkv/lib/',
      'packages/fushi_server/lib/',
      'fushi/lib/',
    ],
    kinds: <String>{unmarkedKind, unneededKind, dynamicKind},
    allowances: exemptions,
  );
}

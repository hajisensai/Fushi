import 'ledger.dart';

/// `fushi_backup_merge_kernel_tables` 的账。规则说明见
/// `lib/src/rules/backup_merge_kernel_tables.dart`。
///
/// 2026-12-01 迁入（架构重构 B7 复审，BUG-5722）：取代
/// `fushi/test/sync/backup_merge_kernel_test.dart` 里读源码文本的守卫。2026-12-02（B7 第 4 次
/// 复审）：写内核表的 DAO 改从定义处派生（`fushi_core` 的 `@writesSyncKernelTable` 标注，
/// 由 `fushi_sync_kernel_write_marked` 规则逼着标全），不再按方法名猜；内核表补全成清单类
/// 种类落地的全部表（合集行、私密 / NSFW / 上锁时钟与解锁口令）。
abstract final class BackupMergeKernelTables {
  static const String ruleName = 'fushi_backup_merge_kernel_tables';

  /// 字符串（常量求值之后；求不出的插值 / 拼接段当通配）里出现内核表的 SQL 名。
  static const String sqlKind = 'kernel_table_sql';

  /// 静态类型是内核表的 drift 表对象或它的 Companion（任何写法：`_db.mediaLinks`、
  /// 别名变量、`into(t)` 的实参……）。
  static const String tableObjectKind = 'kernel_table_object';

  /// 引用（调用 / 拆下 / 读 getter）带 [writeMarkClass] 标注的声明——写内核表的 DAO。
  /// 标注从定义处派生（`fushi_sync_kernel_write_marked` 逼着 fushi_core 里每个写内核表的
  /// 声明都带上），不按方法名或接收者猜。
  static const String daoKind = 'kernel_table_dao';

  /// 走同步内核落地的表：SQL 名 → drift 表类名（`tables.dart` 里的 `Table` 子类；生成的
  /// `$<名>Table` 继承它，Companion 是 `<名>Companion`）。清单类同步种类落地的全部表——
  /// 合集（行、成员、成员 / 合集墓碑）、标签（标签、挂载、挂载墓碑，私密 / NSFW / 上锁
  /// 时钟，解锁口令）、作品图谱。全仓只在这里写一次。
  static const Map<String, String> kernelTables = <String, String>{
    'media_collections': 'MediaCollections',
    'media_collection_items': 'MediaCollectionItems',
    'collection_member_tombstones': 'CollectionMemberTombstones',
    'tag_assignments': 'TagAssignments',
    'book_tags': 'BookTags',
    'book_tag_membership_tombstones': 'BookTagMembershipTombstones',
    'media_privacy_flags': 'MediaPrivacyFlags',
    'media_nsfw_flags': 'MediaNsfwFlags',
    'media_locked_flags': 'MediaLockedFlags',
    'media_lock_credentials': 'MediaLockCredentials',
    'media_links': 'MediaLinks',
  };

  /// 表类、数据库类与写标注所在的包（库 URI 前缀）。
  static const String corePackage = 'package:fushi_core/';

  /// 写内核表的声明必须带标注的包（库 URI 前缀）：fushi_core 本身与所有能拿到
  /// `FushiDatabase` 的包（依赖 fushi_core 的 package、应用本体）。备份合并能调用到的
  /// 声明都在这里面，包外间接写内核表的包装 / helper 也逃不过标注
  /// （`fushi_sync_kernel_write_marked` 的作用域与它一一对应，
  /// `test/sync_kernel_write_marked_test.dart` 守）。
  static const List<String> markedPackages = <String>[
    'package:fushi_core/',
    'package:fushi_engine/',
    'package:fushi_audio/',
    'package:fushi_anki/',
    'package:fushi_dictionary/',
    'package:fushi_music/',
    'package:fushi_rwkv/',
    'package:fushi_server/',
    'package:fushi/',
  ];

  /// 同步内核的落地函数（库 URI → 顶层函数名）：备份合并合完清单只经它们写内核表，
  /// 它们照实带 `@writesSyncKernelTable`，由 `fushi_backup_merge_kernel_tables` 按这张
  /// 具名白名单放行。全仓只在这里写一次。
  static const Map<String, String> kernelLandings = <String, String>{
    'package:fushi_engine/sync/collection_sync_engine.dart':
        'applyCollectionLocalChanges',
    'package:fushi_engine/sync/tag_sync.dart': 'applyTagManifest',
    'package:fushi_engine/sync/media_link_sync.dart': 'applyMediaLinkManifest',
  };

  /// 「写内核表」标注的类名（`packages/fushi_core/lib/src/database/sync_kernel_write.dart`，
  /// 用常量 `writesSyncKernelTable` 标注）。
  static const String writeMarkClass = 'WritesSyncKernelTable';

  /// 「这个形参给出要写的表名」标注的类名（同一文件，用常量 `writtenTableName` 标在通用
  /// 写入 helper 的表名形参上）：调用方传给它的表名决定调用方写不写内核表。
  static const String tableNameMarkClass = 'WrittenTableName';

  /// SQL 字符串命中至少要有这么多个内核表名的字符落在已知（非通配）片段上：通配段
  /// 前后各一个字母不算拼出了表名。
  static const int minLiteralChars = 5;

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      sqlKind,
      1,
      '备份新建的合集带过备份里的建行时刻与封面借用（UPDATE media_collections SET '
          'created_at, cover_source）：在线同步不同步这两样（封面是设备本地路径），清单'
          '表达不了；只写本次新建的合集行，不碰成员 / 墓碑 / 序。',
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
      daoKind,
      2,
      'reconcileEpubCollectionMemberKeys：备份用 SQL 插书绕过了 insertEpubBook 的入口'
          '自愈，插完书把透传成员行升格成本机 uid（与在线同步落书同一个 DAO）；'
          'setMediaPrivate：备份带进来的条目在源设备属于隐私来源、本机没有承接的隐私来源'
          '时补作品级私密标记，与本机删隐私来源（deleteMediaSource）同一个用户意图 DAO，'
          '不是合并对侧的私密时钟（那经 applyTagManifest 按时钟落地）。',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/src/sync/backup_merge/'],
    kinds: <String>{sqlKind, tableObjectKind, daoKind},
    allowances: exemptions,
  );
}

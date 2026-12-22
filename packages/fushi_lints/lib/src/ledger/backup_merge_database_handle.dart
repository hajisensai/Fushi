import 'ledger.dart';

/// `fushi_backup_merge_database_handle` 的账。规则说明见
/// `lib/src/rules/backup_merge_database_handle.dart`。
///
/// 2026-12-02（架构重构 B7 收口）：取代 `fushi_backup_merge_kernel_tables` 与
/// `fushi_sync_kernel_write_marked`。「备份合并只经内核落地函数写同步内核的表」不再按写法
/// 追（DAO 标注、包装层、动态表名、接口派发），改成结构：备份合并引擎只拿门面
/// （`fushi/lib/src/sync/backup_merge_target.dart` 的 `BackupMergeTarget` /
/// `BackupMergeSource`），本规则只守「引擎里没有数据库句柄」这一件事。没有豁免。
///
/// 2026-12-02（PR #4747 复审）：只查「手里有没有句柄」挡不住自己内部持库、对外不露句柄
/// 类型的包装层（全局 host、`appOpContext` → `AppModel` → 服务、
/// `runAutomaticLibraryOrganize` 这类全局入口）——引擎 import 进来直接调就写了内核表。
/// 所以引擎能看见什么也收进结构：引擎作用域的 import 只许是 [wholeLibraryImports] 与
/// [namedImports] 里点名的，其余一律 [importKind]，同样零豁免。
abstract final class BackupMergeDatabaseHandle {
  static const String ruleName = 'fushi_backup_merge_database_handle';

  /// 引擎作用域里出现数据库类型的值或类型注解（`FushiDatabase`、drift 的
  /// `DatabaseConnectionUser` / `QueryExecutor` / `DatabaseConnection` / `Batch`、
  /// sqlite3 的 `CommonDatabase`，及其子类型）。
  static const String handleKind = 'database_handle';

  /// 动态调用（接收者 / 被调函数的静态类型是 `dynamic` 或 `Function`）：数据库句柄被
  /// 擦成 `Object` / `dynamic` 再调，类型就看不见了。
  static const String dynamicKind = 'dynamic_invocation';

  /// 引擎作用域里的 import 不在白名单里（或点名库没用 `show` / `show` 了没点名的符号），
  /// 以及 `part` / `part of`（分部文件会借用作用域外那个库的 import）。
  static const String importKind = 'import';

  /// 引擎可以整库 import 的库（按解析后的库 URI）：`dart:convert`（纯编解码）与门面库
  /// （它的公开面就是引擎能碰的全部写入口，审查只看那一个文件）。
  static const Set<String> wholeLibraryImports = <String>{
    'dart:convert',
    'package:fushi/src/sync/backup_merge_target.dart',
  };

  /// 引擎只能按符号点名 import 的库（解析后的库 URI → 允许 `show` 的名字）：import 必须带
  /// `show`、不许 `hide`，`show` 的每个名字都得在这里。
  ///
  /// 收进来的只有纯值 / 纯函数 / 不带全局状态的类型：常量、枚举、行数据类、清单值类型、
  /// 只算不写的静态函数。要库才能动的入口（`applyTagManifest(db, …)`、
  /// `GameIdentityIndex.load(db)`、`ManifestKind.apply(db, …)`）引擎手里没有库，调不到；
  /// 自己持库的包装层、全局入口、服务一个都不在这里。新增一项 = 审查这一行。
  static const Map<String, Set<String>> namedImports = <String, Set<String>>{
    'package:drift/drift.dart': <String>{'QueryRow', 'Variable'},
    'package:fushi/src/models/audio_source_config.dart': <String>{
      'AudioSourceKind',
    },
    'package:fushi/src/models/preference_keys.dart': <String>{
      'kProfileFallbackIdPrefKey',
      'kWorkProfileSessionPrefKey',
    },
    // 组合阶段 6 的备份合并规则：设置树（不可变值）与旧 category → pref 键的纯映射。
    'package:fushi/src/profile/combo/fushi_settings_tree.dart': <String>{
      'fushiSettingsTree',
      'normalizeLegacySettingKey',
    },
    'package:fushi/src/sync/backup_path_rebase.dart': <String>{
      'joinPrefTag',
      'splitPrefTag',
    },
    'package:fushi/src/sync/settings_sync.dart': <String>{
      'PortableSettingValue',
      'PortableSettingsPolicy',
      'settingsToAdopt',
    },
    'package:fushi_audio/fushi_audio.dart': <String>{
      'AbsentLocally',
      'AdoptedProgressWrite',
      'FavoriteSentence',
      'ReaderCharAnchor',
      'ReaderProgressGuard',
      'SourceNewer',
    },
    'package:fushi_core/fushi_core.dart': <String>{
      'MangaChapterStateRow',
      'MediaCollectionRow',
      'MediaKind',
      'MediaLinkKind',
      'MediaPrivacyClock',
      'StoredPath',
      'SyncDeletionTombstoneRow',
      'SyncTombstoneKind',
      'TagHostKind',
      'capFutureSyncStampSql',
      'compareSyncStamps',
      'isWebHistorySuppressed',
      'kActivityMediaGame',
      'kRemoteMangaIndexMetadata',
      'newerSyncStamp',
      'syncStampNewer',
      'syncStampNewerSql',
      'trustedStoredSyncStampSql',
    },
    'package:fushi_engine/media/override_title_key.dart': <String>{
      'kOverrideTitleKeyMarker',
    },
    'package:fushi_engine/media/video/anime_source_video_path.dart': <String>{
      'kAnimeSourceVideoPathScheme',
    },
    'package:fushi_engine/media/video/strm_file.dart': <String>{
      'isNetworkOnlyVideoPath',
      'kNetworkStreamSchemes',
      'kSourceLibrarySftpScheme',
    },
    'package:fushi_engine/profile/combo/combo_rows.dart': <String>{
      'ComboRole',
      'decodeComboRows',
      'kComboRoleKey',
    },
    'package:fushi_engine/profile/combo/combo_share.dart': <String>{
      'mergeComboProfileRows',
    },
    'package:fushi_engine/profile/combo/settings_tree.dart': <String>{
      'SettingKey',
      'SettingsTree',
      'kComboSyntheticCategory',
    },
    'package:fushi_engine/profile/profile_document.dart': <String>{
      'uniqueProfileNameAmong',
    },
    'package:fushi_engine/sync/aggregate_merge_service.dart': <String>{
      'AggregateMergeService',
    },
    'package:fushi_engine/sync/collection_book_identity_index.dart': <String>{
      'CollectionBookIdentityIndex',
    },
    'package:fushi_engine/sync/collection_manifest.dart': <String>{
      'CollectionManifest',
      'CollectionManifestEntry',
      'CollectionManifestMember',
    },
    'package:fushi_engine/sync/collection_sync_engine.dart': <String>{
      'CollectionSyncEngine',
      'CollectionSyncOutcome',
    },
    'package:fushi_engine/sync/game_identity_index.dart': <String>{
      'GameIdentityAmbiguous',
      'GameIdentityConflicting',
      'GameIdentityIndex',
      'GameIdentityMatched',
      'GameIdentityResolution',
      'GameIdentityUnknown',
    },
    'package:fushi_engine/sync/kinds/manifest_kind.dart': <String>{
      'BookFinishMarksManifestKind',
      'CollectionsManifestKind',
      'HostedManifestKind',
      'ManifestKind',
      'MediaLinksManifestKind',
      'NoticeStatesManifestKind',
      'OnlineLibraryManifestKind',
      'TagsManifestKind',
      'VideoArchiveMarksManifestKind',
    },
    'package:fushi_engine/sync/kinds/sync_kind.dart': <String>{
      'SyncKind',
      'SyncKindId',
      'kSyncKinds',
    },
    'package:fushi_engine/sync/local_audio_library_store.dart': <String>{
      'kLocalAudioCopyDbName',
    },
    'package:fushi_engine/sync/media_link_sync.dart': <String>{
      'MediaLinkManifest',
      'MediaLinkManifestEntry',
      'MediaLinkWireEndpoint',
      'mediaLinkManifestMissingFrom',
    },
    'package:fushi_engine/sync/sync_manifest_codec.dart': <String>{
      'CanonicalJsonManifest',
    },
    'package:fushi_engine/sync/tag_sync.dart': <String>{
      'TagManifest',
      'TagManifestEntry',
      'tagManifestMissingFrom',
    },
  };

  /// drift / sqlite3 里「能执行语句」的类型（库 URI 前缀 → 类名）：本身或超类型是其中之一
  /// 的值就是数据库句柄。
  static const Map<String, Set<String>> handleTypes = <String, Set<String>>{
    'package:drift/': <String>{
      'DatabaseConnectionUser',
      'QueryExecutor',
      'DatabaseConnection',
      'Batch',
    },
    'package:sqlite3/': <String>{'CommonDatabase', 'CommonPreparedStatement'},
  };

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/src/sync/backup_merge/'],
    kinds: <String>{handleKind, dynamicKind, importKind},
    allowances: exemptions,
  );
}

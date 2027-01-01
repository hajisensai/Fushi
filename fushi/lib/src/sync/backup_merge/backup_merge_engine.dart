import 'dart:convert';

// 本库能 import 什么由 fushi_backup_merge_database_handle 的白名单定（
// packages/fushi_lints/lib/src/ledger/backup_merge_database_handle.dart）：门面整库可用，
// 其余库逐个符号点名、必须 show。
import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:fushi/src/models/audio_source_config.dart' show AudioSourceKind;
import 'package:fushi/src/models/preference_keys.dart'
    show kProfileFallbackIdPrefKey, kWorkProfileSessionPrefKey;
import 'package:fushi/src/profile/combo/fushi_settings_tree.dart'
    show fushiSettingsTree, normalizeLegacySettingKey;
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi/src/sync/backup_path_rebase.dart'
    show joinPrefTag, splitPrefTag;
import 'package:fushi/src/sync/settings_sync.dart'
    show PortableSettingValue, PortableSettingsPolicy, settingsToAdopt;
import 'package:fushi_audio/fushi_audio.dart'
    show
        AbsentLocally,
        AdoptedProgressWrite,
        FavoriteSentence,
        ReaderCharAnchor,
        ReaderProgressGuard,
        SourceNewer;
import 'package:fushi_core/fushi_core.dart'
    show
        MangaChapterStateRow,
        MediaCollectionRow,
        MediaKind,
        MediaLinkKind,
        MediaPrivacyClock,
        SyncDeletionTombstoneRow,
        StoredPath,
        SyncTombstoneKind,
        TagHostKind,
        capFutureSyncStampSql,
        compareSyncStamps,
        isWebHistorySuppressed,
        kActivityMediaGame,
        kRemoteMangaIndexMetadata,
        newerSyncStamp,
        syncStampNewer,
        syncStampNewerSql,
        trustedStoredSyncStampSql;
import 'package:fushi_engine/media/override_title_key.dart'
    show kOverrideTitleKeyMarker;
import 'package:fushi_engine/media/video/anime_source_video_path.dart'
    show kAnimeSourceVideoPathScheme;
import 'package:fushi_engine/media/video/strm_file.dart'
    show
        isNetworkOnlyVideoPath,
        kNetworkStreamSchemes,
        kSourceLibrarySftpScheme;
import 'package:fushi_engine/profile/combo/combo_rows.dart'
    show ComboRole, decodeComboRows, kComboRoleKey;
import 'package:fushi_engine/profile/combo/combo_share.dart'
    show mergeComboProfileRows;
import 'package:fushi_engine/profile/profile_document.dart'
    show uniqueProfileNameAmong;
import 'package:fushi_engine/profile/combo/settings_tree.dart'
    show SettingKey, SettingsTree, kComboSyntheticCategory;
import 'package:fushi_engine/sync/aggregate_merge_service.dart'
    show AggregateMergeService;
import 'package:fushi_engine/sync/collection_book_identity_index.dart'
    show CollectionBookIdentityIndex;
import 'package:fushi_engine/sync/collection_manifest.dart'
    show CollectionManifest, CollectionManifestEntry, CollectionManifestMember;
import 'package:fushi_engine/sync/collection_sync_engine.dart'
    show CollectionSyncEngine, CollectionSyncOutcome;
import 'package:fushi_engine/sync/game_identity_index.dart'
    show
        GameIdentityAmbiguous,
        GameIdentityConflicting,
        GameIdentityIndex,
        GameIdentityMatched,
        GameIdentityResolution,
        GameIdentityUnknown;
import 'package:fushi_engine/sync/kinds/manifest_kind.dart'
    show
        BookFinishMarksManifestKind,
        CollectionsManifestKind,
        HostedManifestKind,
        ManifestKind,
        MediaLinksManifestKind,
        NoticeStatesManifestKind,
        OnlineLibraryManifestKind,
        TagsManifestKind,
        VideoArchiveMarksManifestKind;
import 'package:fushi_engine/sync/kinds/sync_kind.dart'
    show SyncKind, SyncKindId, kSyncKinds;
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show kLocalAudioCopyDbName;
import 'package:fushi_engine/sync/media_link_sync.dart'
    show
        MediaLinkManifest,
        MediaLinkManifestEntry,
        MediaLinkWireEndpoint,
        mediaLinkManifestMissingFrom;
import 'package:fushi_engine/sync/sync_manifest_codec.dart'
    show CanonicalJsonManifest;
import 'package:fushi_engine/sync/tag_sync.dart'
    show TagManifest, TagManifestEntry, tagManifestMissingFrom;

/// 备份合并的只读部分：导入确认对话框的预览（[preview]）与合并共用的阻挡集合 / 可达
/// 判据 / 源行查询。
///
/// 只拿本库的只读面 [BackupMergeReader]：预览在合并事务之外、直接 ATTACH 到活库上跑，
/// 它不落库由类型保证（[BackupMergeReader] 上没有写入口），不靠实现自觉。合并
/// （[BackupMergeEngine]）在这之上拿可写的 [BackupMergeTarget]，预览计数与实际落地用的
/// 是这里同一份判据。
class BackupMergePreviewer {
  BackupMergePreviewer(
    BackupMergeReader reader, {
    String srcAlias = 'mergesrc',
    Set<StoredPath> carriedVideoSourcePaths = const <StoredPath>{},
    bool fillMissingOnly = false,
    Set<String> excludedBookKeys = const <String>{},
  }) : _reader = reader,
       _srcAlias = srcAlias,
       _fillMissingOnly = fillMissingOnly,
       _excludedBookKeys = excludedBookKeys,
       _carriedVideoSourcePaths = carriedVideoSourcePaths;

  /// 本库的只读面。
  final BackupMergeReader _reader;

  /// 备份库在本库连接上 ATTACH 的别名。
  final String _srcAlias;

  /// 只补缺（「从覆盖导入前的快照恢复书库」用）：只插入本机缺的行，**不改任何既有
  /// 行**——跳过全部 LWW / MAX-union 的 UPDATE、源库删除碑与合集身份合并。默认关 =
  /// 备份合并导入的一贯语义（进度 LWW、统计 MAX-union）。
  final bool _fillMissingOnly;

  /// 这次合并里按删除墓碑同样处理的书（bookKey）：书库行、阅读进度、有声书 /
  /// 字幕书行一律不落。「从覆盖前快照恢复书库」用它跳过书文件已不在盘上的书——
  /// 插回来只是打不开的空壳（维护者 2026-11-16）。空 = 只认 `book_tombstones`。
  final Set<String> _excludedBookKeys;

  /// 「这本书不得落进本库」：src 行的 bookKey 表达式 [keyExpr] 不在阻挡集合（删除墓碑 +
  /// [_excludedBookKeys]）里的条件。
  ///
  /// 阻挡集合只有这一份实现：合并里的书库行、srt、audio_cues、有声书位置、阅读位置，
  /// 和只读的预览（[preview]，在合并事务之外跑）都用它，预览计数与实际落地按同一个
  /// 集合判。排除集合以一个参数（JSON 数组，`json_each` 展开）绑定，不依赖只在合并
  /// 事务里存在的临时表，也不随排除的书数增加绑定变量的个数。[excluded] 是要绑到
  /// 那一个 `?` 上的值。
  ({String sql, String excluded}) _notBlockedBookKey(String keyExpr) => (
    sql:
        '$keyExpr NOT IN (SELECT book_key FROM book_tombstones) '
        'AND $keyExpr NOT IN (SELECT value FROM json_each(?))',
    excluded: jsonEncode(_excludedBookKeys.toList(growable: false)),
  );

  /// The `video_books.video_path` values (as [StoredPath], compared against the
  /// source DB's stored text) whose file actually travelled inside the backup
  /// (= the packed video entries of `BackupMeta.externalFiles`, normalised by
  /// the restore service — format-1 `videoFiles` mapped through the same
  /// converter as the blob's v183, `fushi-src://` re-keyed onto this device —
  /// or the snapshot's still-reachable videos). A merged `video_books` row is
  /// only materialised when it is REACHABLE on this device: either a streaming
  /// book (its `video_path` is a network stream URL — http(s) / rtsp … —
  /// self-contained, re-opens by URL) or a local-file book whose file is in this
  /// set (so `_copyTreeIfAbsent` lands it and `_relocatePackedPaths` re-points
  /// it). A local video whose file never
  /// travelled would otherwise import as a dead "empty video" shell that can
  /// never play (TODO-1261). The preview counter applies the SAME predicate so
  /// the confirm dialog's "will add N" matches what the merge actually inserts.
  final Set<StoredPath> _carriedVideoSourcePaths;

  /// SQL fragment (on the src alias `s`) selecting only REACHABLE video rows —
  /// streaming URLs plus local files carried by the backup. Empty carried set →
  /// streaming only. Callers append this to the row's own NOT EXISTS guard.
  String get _reachableVideoPredicate {
    final StringBuffer buf = StringBuffer('($_networkOnlyVideoPathSql');
    if (_carriedVideoSourcePaths.isNotEmpty) {
      final String placeholders = List<String>.filled(
        _carriedVideoSourcePaths.length,
        '?',
      ).join(', ');
      buf.write(' OR s.video_path IN ($placeholders)');
    }
    buf.write(')');
    return buf.toString();
  }

  /// 「网络流视频行」的 SQL 片段（src 别名 `s`）：[kNetworkStreamSchemes] 每个协议一条
  /// `s.video_path LIKE '<scheme>://%'`，OR 起来。与导出侧
  /// `BackupService._isStreamingVideoPath`（= [isNetworkOnlyVideoPath]）是**同一判据**
  /// ——http(s) 之外，IPTV 频道的 rtsp / rtmp / udp … 地址同样自包含、按 URL 重开，
  /// 不需要随包文件；本地 `.strm` 是磁盘上的真实文件，照常走「随包文件」分支。
  /// SQLite 的 LIKE 对 ASCII 大小写不敏感，与 Dart 侧的小写化比较一致。协议集是
  /// 编译期常量、只含小写字母，直接拼进 SQL 不涉及转义（`_` / `%` 都不出现）。
  /// 在线视频源入库集（`anime-source://`，起播时向扩展取流）与来源库 SFTP 条目
  /// （`sftp://`，起播时经回环中继取字节）同属网络行。
  static final String _networkOnlyVideoPathSql = <String>[
    ...kNetworkStreamSchemes,
    kAnimeSourceVideoPathScheme,
    kSourceLibrarySftpScheme,
  ].map((String scheme) => "s.video_path LIKE '$scheme://%'").join(' OR ');

  /// Positional args matching the `?` placeholders in [_reachableVideoPredicate]
  /// (the carried local-file paths, in a stable order). Same order as the set is
  /// iterated when the predicate's placeholders are built.
  ///
  /// The predicate runs on the source DB's raw `video_path` column, so the args
  /// are the stored text ([StoredPath.encode]) — a local absolute path never
  /// equals it (BUG-5788 class: raw SQL on a path column).
  List<String> get _reachableVideoArgs => <String>[
    for (final StoredPath path in _carriedVideoSourcePaths) path.encode(),
  ];

  /// 本次预览 / 合并比较时间戳用的「现在」（毫秒）。只取一次，预览计数与合并的 LWW 语句同一口径。
  late final int _nowMs = DateTime.now().millisecondsSinceEpoch;

  /// 备份合并的 LWW 判据（BUG-5612）：src 行的戳 [srcStamp] 严格新于目标行的戳
  /// [targetStamp]（两者都是 SQL 列表达式）。就是同步侧 [syncStampNewer] 的 SQL 版
  /// [syncStampNewerSql]——超出未来余量的毒戳（时钟走快的设备写下的）按 0 比较：备份
  /// 里的毒戳不会压住本机真实的较新值，本机已有的毒戳也会被备份里的正常值盖掉
  /// （自愈）；平局保留本机。
  String _srcStampNewer(String srcStamp, String targetStamp) =>
      syncStampNewerSql(srcStamp, targetStamp, nowMs: _nowMs);

  /// Read-only estimate of what [BackupMergeEngine.merge] would change, for the import confirm
  /// dialog (TODO-1195 part B). Runs no mutations and opens no transaction, so
  /// the caller may ATTACH the backup DB to the LIVE connection and call this
  /// before deciding to import. Counts the user-meaningful deltas: books that
  /// would newly appear (epub + video + audiobook, excluding tombstoned keys)
  /// and reading positions that would be inserted or advanced by LWW.
  Future<BackupMergePreview> preview() async {
    final int epub = await _countMissing(
      'epub_books',
      'book_key',
      skipBookTombstones: true,
    );
    final int video = await _countMissingVideoBooks();
    final int audio = await _countMissing(
      'audiobooks',
      'book_key',
      skipBookTombstones: true,
    );
    final int positions =
        await _countReaderPositionChanges() +
        await _countMangaChapterStateChanges();
    return BackupMergePreview(
      newEpubBooks: epub,
      newVideoBooks: video,
      newAudiobooks: audio,
      updatedReaderPositions: positions,
    );
  }

  /// Counts src rows whose [keyColumn] is absent from the target (and, when
  /// [skipBookTombstones], not tombstoned) — mirrors [_insertMissing]'s WHERE.
  Future<int> _countMissing(
    String table,
    String keyColumn, {
    bool skipBookTombstones = false,
  }) async {
    final ({String sql, String excluded})? guard = skipBookTombstones
        ? _notBlockedBookKey('s.$keyColumn')
        : null;
    final row = await _reader
        .select(
          'SELECT COUNT(*) AS c FROM $_srcAlias.$table AS s '
          'WHERE NOT EXISTS (SELECT 1 FROM $table AS t '
          'WHERE t.$keyColumn = s.$keyColumn)'
          '${guard == null ? '' : ' AND ${guard.sql}'}',
          variables: <Variable<Object>>[
            if (guard != null) Variable<String>(guard.excluded),
          ],
        )
        .getSingle();
    return row.data['c'] as int;
  }

  /// Counts `video_books` rows the merge would ADD: absent from the target AND
  /// REACHABLE ([_reachableVideoPredicate]) — streaming books or local files the
  /// backup carried. Mirrors [_insertMissingVideoBooks]'s WHERE exactly so the
  /// preview's "will add N" equals what the merge actually inserts (TODO-1261).
  Future<int> _countMissingVideoBooks() async {
    final row = await _reader
        .select(
          'SELECT COUNT(*) AS c FROM $_srcAlias.video_books AS s '
          'WHERE NOT EXISTS (SELECT 1 FROM video_books AS t '
          'WHERE t.book_uid = s.book_uid) '
          'AND $_reachableVideoPredicate',
          variables: _reachableVideoArgs
              .map((String p) => Variable<String>(p))
              .toList(),
        )
        .getSingle();
    return row.data['c'] as int;
  }

  /// v82 双侧 JOIN 换键：src 子表行的 book_uid（源库随机 uid）经
  /// src.epub_books（uid→book_key）→ 本库 epub_books（book_key→uid）换成本库
  /// uid。JOIN 不上（SRT 等非 epub 域，两库键同为派生串仍可比；或书还没插进
  /// 来）COALESCE 回落原值。表达式内的 `s` 是调用方 SQL 里的 src 行别名。
  String get _srcBookUidRekey =>
      "COALESCE((SELECT tb.uid FROM epub_books AS tb WHERE tb.uid != '' "
      'AND tb.book_key = (SELECT sb.book_key FROM $_srcAlias.epub_books AS sb '
      "WHERE sb.uid = s.book_uid AND sb.uid != '')), s.book_uid)";

  /// 墓碑 guard 键仍冻结在 book_key：src 行的 uid 反查 src 库 book_key，
  /// 非 epub 域回落键值本身。
  String get _srcBookKeyForTombstone =>
      'COALESCE((SELECT sb.book_key FROM $_srcAlias.epub_books AS sb '
      "WHERE sb.uid = s.book_uid AND sb.uid != ''), s.book_uid)";

  /// Counts reader positions the merge would touch: the progress store's own
  /// verdict on [_srcReaderPositionWrites] against the live rows (dry run, no
  /// writes) — the same rule [_mergeReaderPositions] commits with.
  Future<int> _countReaderPositionChanges() async =>
      _reader.countReaderPositionLandings(await _srcReaderPositionWrites());

  /// 漫画章状态的合并会落几章：章状态仓对 [_srcMangaChapterStates] 的裁决（只算不写），与
  /// [BackupMergeEngine._mergeMangaChapterStates] 同一套分派与裁决。
  Future<int> _countMangaChapterStateChanges() async =>
      _reader.countMangaChapterLandings(
        await _srcMangaChapterStates(),
        guard: _progressGuard,
      );

  /// 进度类外来写入的落地条件：「只补缺」合并只落本机没有的，否则备份那份严格较新才落。
  ReaderProgressGuard get _progressGuard =>
      _fillMissingOnly ? const AbsentLocally() : const SourceNewer();

  /// src 库的漫画章状态，book_uid 经 [_srcBookUidRekey] 换成本库 uid，交给章状态仓（BUG-5841：
  /// 裁决、按书的形态分派与落地广播只在仓里）。删除墓碑与用户在导入对话框里排除的书一律
  /// 不落（[_notBlockedBookKey]，与阅读位置同一个阻挡集合）。戳原值交出，截断在仓里。
  Future<List<MangaChapterStateRow>> _srcMangaChapterStates() async {
    final ({String sql, String excluded}) guard = _notBlockedBookKey(
      _srcBookKeyForTombstone,
    );
    final List<QueryRow> rows = await _reader
        .select(
          'SELECT $_srcBookUidRekey AS book_uid, s.chapter_key, s.last_page, '
          's.last_fraction, s.page_count, s.read_at, s.updated_at, s.viewed_at '
          'FROM $_srcAlias.manga_chapter_states AS s '
          'WHERE ${guard.sql}',
          variables: <Variable<Object>>[Variable<String>(guard.excluded)],
        )
        .get();
    return <MangaChapterStateRow>[
      for (final QueryRow r in rows)
        MangaChapterStateRow(
          bookUid: r.read<String>('book_uid'),
          chapterKey: r.read<String>('chapter_key'),
          lastPage: r.read<int>('last_page'),
          lastFraction: r.read<int>('last_fraction'),
          pageCount: r.read<int?>('page_count'),
          readAt: r.read<int?>('read_at'),
          updatedAt: r.read<int>('updated_at'),
          viewedAt: r.read<int?>('viewed_at'),
        ),
    ];
  }

  /// src 库的阅读位置，逐行换成交给进度仓的外来写入（BUG-5655：裁决只在进度仓）。
  ///
  /// v82 起 book_uid 经 [_srcBookUidRekey] 双侧换键（两库随机 uid 不可直比）；删除墓碑
  /// 与用户在导入对话框里排除的书（[_excludedBookKeys]）的位置一律不落（TODO-1195
  /// part B，[_notBlockedBookKey]）。预览（[_countReaderPositionChanges]）与合并
  /// （[_mergeReaderPositions]）走这同一份查询，预览计数与实际落地按同一个阻挡集合。来源时刻是 src 行的 `updated_at`（原值交出，毒戳的比较
  /// 与截断在进度仓）；「只补缺」合并（[_fillMissingOnly]）只落本库没有的书。
  Future<List<AdoptedProgressWrite>> _srcReaderPositionWrites() async {
    final ({String sql, String excluded}) guard = _notBlockedBookKey(
      _srcBookKeyForTombstone,
    );
    final List<QueryRow> rows = await _reader
        .select(
          'SELECT $_srcBookUidRekey AS book_uid, s.section_index, '
          's.norm_char_offset, s.char_offset, s.updated_at '
          'FROM $_srcAlias.reader_positions AS s '
          'WHERE ${guard.sql}',
          variables: <Variable<Object>>[Variable<String>(guard.excluded)],
        )
        .get();
    return <AdoptedProgressWrite>[
      for (final QueryRow r in rows)
        AdoptedProgressWrite(
          bookUid: r.read<String>('book_uid'),
          sectionIndex: r.read<int>('section_index'),
          normCharOffset: r.read<int>('norm_char_offset'),
          charAnchor: r.read<int>('char_offset') >= 0
              ? ReaderCharAnchor.exact(r.read<int>('char_offset'))
              : ReaderCharAnchor.none,
          sourceStamp: r.read<int>('updated_at'),
          guard: _progressGuard,
        ),
    ];
  }
}

/// ATTACH-then-upsert merge engine for backup "merge" import (TODO-888).
///
/// The current device DB is the live target; a backup DB (already migrated to
/// the current schema and ATTACHed as [_srcAlias]) is the source. Every table
/// is merged row-by-row by its BUSINESS key, never by autoincrement `id` (two
/// DBs' ids collide and carry no cross-device meaning). The whole run executes
/// inside ONE [FushiDatabase.transaction] so a mid-merge failure rolls the
/// target back to byte-for-byte its pre-merge state (the caller also keeps a
/// `pre-merge.bak` copy as a belt-and-braces net).
///
/// Conflict resolution mirrors the existing sync semantics:
/// - content lists (books / videos / dictionaries / audio) -> push-only UNION.
/// - progress (reader positions) -> each src row is committed to the reader
///   progress store (`ReaderProgressStore.commitAll`, `SourceNewer`; fill-only
///   merges `AbsentLocally`) in the merge transaction: the store owns the LWW
///   rule and its future-stamp discipline (BUG-5612 / BUG-5655), and every
///   landing is broadcast to open readers like any other writer's.
/// - the other LWW tables compare with the sync side's future-stamp rule
///   ([_srcStampNewer] / [_landedStamp], BUG-5612): a poisoned future stamp
///   counts as 0 and is capped when landed, so it never pins a row forever.
/// - statistics (reading / video / hourly / mining / lookup+mine counters) ->
///   per-bucket MAX-union, so re-importing the same backup is idempotent and
///   never double-counts.
/// - favorites / mined sentences / activity events -> dedupe-UNION (both kept,
///   duplicates dropped).
/// - galgames -> push-only UNION keyed by the cross-device game identity online
///   sync uses ([GameIdentityIndex]: scrape ids, exe path, titles, raw id — see
///   [_buildGameIdMap]); every game-keyed child row (sources, sessions, study
///   segments, activity rows, collection members, tags, work-graph endpoints)
///   is remapped through that one map.
/// - favorite SENTENCES (the `favorite_sentences` table since v166; a
///   preference JSON blob before) -> content dedupe-UNION, delegated to
///   [AggregateMergeService] (identity is the content key, not the local id).
/// - profiles -> UNION by name with cross-DB id REMAPPING for every child row
///   referencing the autoincrement id.
/// - manifest sync kinds (collections / tags / media links, see
///   [backupMergeCoverageOf]) -> NOT hand-written SQL: the backup's manifest is
///   materialised with the online-sync loader and landed through the same
///   kernel and applier as online sync — [_applyKernelKinds]. Tags and work-graph
///   links carry per-fact clocks and merge exactly like online sync; collections
///   merge union-only (member rows carry no add time, so without a shared
///   baseline the backup's removals cannot be told from later re-adds).
///
/// The aggregate MAX-union / dedupe-union families are the relational
/// projection of the pure folds defined in [AggregateMergeService]; that class
/// is the single source of truth for those semantics and is what online sync
/// (TODO-1056 phase B/C) calls directly on materialised snapshots. The
/// favorite-sentence pref blob is merged here by literally calling that pure
/// service, so its logic lives in exactly one place.
///
/// Device-local rows are deliberately skipped: `media_sources` (device-local
/// scan paths), `sync_baselines` (would corrupt later incremental sync fork
/// detection), the five durable video-download tables (backend fingerprints,
/// local paths and schedule leases), and device-local sync prefs
/// (`SyncRepository.deviceLocalPrefKeys`). Rows that DO travel but carry an
/// integer FK into a skipped table (`epub_books` / `video_books.source_id` →
/// `media_sources`) get that FK remapped by the referenced row's cross-device
/// identity, or NULL when this device has no such row — never the src integer
/// verbatim ([_buildSourceIdMap], guarded by
/// [_assertIntegerForeignKeysRemapped], BUG-5392).
class BackupMergeEngine extends BackupMergePreviewer {
  /// [target] 是本库的门面（[BackupMergeTarget]）：引擎不持有数据库，同步内核的表只经
  /// 门面上的内核落地函数写（架构重构 B7 收口）。
  BackupMergeEngine(
    BackupMergeTarget target, {
    required BackupMergeSource source,
    super.srcAlias,
    super.carriedVideoSourcePaths,
    Set<String>? enabledCategoryNames,
    bool adoptSourcePreferences = false,
    bool mergePortableSettings = false,
    super.fillMissingOnly,
    super.excludedBookKeys,
  }) : _target = target,
       _source = source,
       _mergePortableSettings = mergePortableSettings,
       _enabledCategoryNames = enabledCategoryNames,
       _adoptSourcePreferences = adoptSourcePreferences,
       super(target);

  final BackupMergeTarget _target;

  /// 备份库的只读视图（[BackupMergeSource]）：与 [_srcAlias] 是同一份库，由调用方开、
  /// 迁到当前 schema、在合并结束后关。
  final BackupMergeSource _source;

  /// 是否把源库的 `preferences` 整体接管过来（**只有同机换包名的迁移**该开）。
  ///
  /// 平时关着是对的：备份 merge 的语义是「把**另一台**设备的内容并进来，不动
  /// 本机设置」。但迁移不是那个场景——它是同一台机器、同一个用户、只换了包名，
  /// 用户期望「一切原样搬过来」。关着的后果是实测过的：11.4GB 库迁移成功后
  /// `preferences` 只剩 21 行，且没有一条是用户设置（阅读器、视频、Anki、
  /// 快捷键、界面、互联、同步后端全丢），因为下面那四处点名的 pref 合并
  /// （收藏句 / 有声书位置 / 音频来源 / 书名 override）就是 merge 对
  /// `preferences` 的全部处理，
  /// 而迁移声明的 `BackupCategory.settings` 在这条路径上从来没有消费方。
  final bool _adoptSourcePreferences;

  /// 备份页「合并导入时包含设置」（反馈 AWp-0BtDDv）：把源库里的**可移植**设置
  /// （`PortableSettingsPolicy`）按修改时刻 LWW 并进来。默认关 = 合并导入一贯的
  /// 「不动本机设置」。
  final bool _mergePortableSettings;

  /// src 行落进本库时写的戳：截到 [capFutureSyncStampSql]，毒戳不随合并扩散进本库。
  String _landedStamp(String srcStamp) =>
      capFutureSyncStampSql(srcStamp, nowMs: _nowMs);

  /// 聚合里「最新的那只戳」（[column] 是非 NULL 整数列）：与 [newerSyncStamp] /
  /// [compareSyncStamps] 同一全序——先比可信值（毒戳按 0），可信值全为 0 时再取原始最大。
  /// 几块碑合到同一个键上时，正常碑压过毒戳碑，而不是让 `MAX` 选中毒戳再截成「现在」。
  String _newestSrcStamp(String column) {
    final String trusted = trustedStoredSyncStampSql(column, nowMs: _nowMs);
    return '(CASE WHEN MAX($trusted) > 0 THEN MAX($trusted) '
        'ELSE MAX($column) END)';
  }

  /// Per-category merge gate (the `BackupCategory.name`s the user kept ticked in
  /// the import dialog); null = merge every category (legacy full merge). Only
  /// the user-facing content categories are gated here — favorites / tags /
  /// profiles / history rows have no dialog toggle and always merge.
  final Set<String>? _enabledCategoryNames;

  /// Whether category [name] (a `BackupCategory.name`) should be merged.
  bool _wants(String name) =>
      _enabledCategoryNames == null || _enabledCategoryNames.contains(name);

  /// Content-config preference keys carrying the local-audio registry (their
  /// referenced `.db` files travel in the backup), merged by
  /// [_mergeAudioSourcePrefs] instead of being dropped as device settings.
  static const List<String> _audioSourcePrefKeys = <String>[
    'local_audio_dbs',
    'audio_source_configs',
  ];

  /// Runs the whole merge inside a single transaction. The backup DB must
  /// already be ATTACHed as [_srcAlias] on the target's connection by the caller.
  ///
  /// 复习数据不在这里并：它落进另一个文件（新代库 `srs4.db`，内核的连接），两个文件不能一起原子提交。调用方在主库
  /// 事务**提交之后**另走 [mergeSrsIntoLocal]（主库回滚时复习一行都没写；复习落库本身幂等，中途失败重跑即收敛）。
  Future<void> merge() async {
    await _mergeMainDatabase(await _materializeSourceManifests());
  }

  Future<void> _mergeMainDatabase(_SourceManifests source) async {
    await _target.transaction(() async {
      // 书 / 视频行的 source_id 是两库各自的 media_sources 自增 id，先建好
      // src → 本机来源的身份映射，插行时逐行换（BUG-5392）。
      await _buildSourceIdMap();
      // Content categories are gated by the import dialog's per-category
      // selection (merge mode). Rows with no dialog toggle (favorites / tags /
      // profiles / history / collections) always merge — they carry no bulk
      // content and their FK/EXISTS guards no-op harmlessly when their owners
      // were skipped.
      if (_wants('books')) {
        await _insertMissingEpubBooks();
        // srt_books dedups on `uid` but must honour the deleted book's tombstone
        // via its own `book_key` — else deleting a book then merging an old
        // backup resurrects an orphan srt row (no epub) = an "empty book".
        await _insertMissing(
          BackupMergeTable.srtBooks,
          'uid',
          skipBookTombstones: true,
          tombstoneKeyColumn: 'book_key',
        );
      }
      if (_wants('videos')) await _insertMissingVideoBooks();
      if (_wants('dictionary')) {
        await _insertMissing(BackupMergeTable.dictionaryMetadata, 'name');
      }
      if (_wants('audiobooks')) {
        await _insertMissing(
          BackupMergeTable.audiobooks,
          'book_key',
          skipBookTombstones: true,
        );
        await _insertAudioCues();
      }
      // Game identity map (src game id → target game id) is built for EVERY
      // merge: it is what every game-keyed child row (tags / study segments /
      // activity rows / sessions) resolves through, whether or not the games
      // category itself is ticked. Ticking games additionally inserts the
      // unmatched src games (extending the map) + their scrape snapshots.
      await _buildGameIdMap(source.games);
      if (_wants('games')) {
        await _insertMissingGalgames();
      }
      if (_wants('progress')) {
        await _mergeReaderPositions();
        // 排在 [_insertMissingVideoBooks] 之后：新插入的视频行由触发器建了零值进度
        // 行，这里按戳盖上备份里的断点 / 看完标记。
        await _mergeVideoProgress();
        await _mergeMangaChapterStates();
      }
      // v105：Profile 先于统计并入——段 / 游玩会话经 [_profileMapTable] 落到本机
      // 对应的 Profile，src 独有的 Profile 得先建出来，统计才有归属可落。
      await _mergeProfilesAndChildren();
      if (_wants('statistics')) {
        await _mergeReadingStatistics();
        await _mergeVideoWatchStatistics();
        // 阅读时段表 v67 起多一维 format（备份 DB 在 ATTACH 前已迁到当前
        // schema，两侧必有此列）；视频时段表仍是 {dateKey, hour} 两维。
        await _mergeHourlyLogs(
          BackupMergeTable.readingHourlyLogs,
          'reading_time_ms',
          keyColumns: const <String>['date_key', 'hour', 'format'],
        );
        await _mergeHourlyLogs(
          BackupMergeTable.videoHourlyLogs,
          'watch_time_ms',
          keyColumns: const <String>['date_key', 'hour'],
        );
        await _mergeMiningStatistics();
        await _mergeLookupMiningCounters();
        await _mergeMinedSentences();
        await _mergeActivityEvents();
        // v92：学习事实段按 uid LWW + 按身份墓碑（与 legacy 统计家族并行、互不触碰）。
        await _mergeStudySegments();
        // 游玩会话事实随统计类别走：src 的 game_id 经 [_buildGameIdMap] 落到
        // 目标库对应的游戏行上（2026-09 用户推翻旧的「游戏不参与合并」决策）。
        await _mergeGalgameSessions();
      }
      // 收藏词与收藏句同属用户收藏内容（BUG-2421），不受「统计」勾选开关控制。
      await _mergeFavoriteWords();
      await _mergeFavoriteSentences();
      // 清单类同步种类（合集 / 标签 / 作品图谱）没有对话框开关、总是合并，与在线同步
      // 同一个内核落地：内容行、游戏映射都已就位，宿主解析得到（[_applyKernelKinds]）。
      await _applyKernelKinds(source);
      // v80：media_items → media_open_history，PK 是 (media_source, media_id)
      // 双列，_insertMissing 的单键形装不下，展开写。
      await _target.write(
        BackupMergeTable.mediaOpenHistory,
        'INSERT INTO media_open_history '
        '(media_type, media_source, media_id, opened_at, position, duration, '
        'snapshot_json) '
        'SELECT media_type, media_source, media_id, opened_at, position, '
        'duration, snapshot_json FROM $_srcAlias.media_open_history AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM media_open_history AS t '
        'WHERE t.media_source = s.media_source AND t.media_id = s.media_id)',
      );
      await _insertMissing(BackupMergeTable.searchHistoryItems, 'unique_key');
      await _insertMissing(BackupMergeTable.ankiMappings, 'label');
      if (_wants('progress')) {
        await _mergeBookmarks();
        await _mergeAudiobookProgress();
        await _mergeWebBrowserHistory();
        await _mergeWebBrowserBookmarks();
      }
      // v82：书自定义 CSS / 图片揭开状态（uid 键 LWW）。无 dialog toggle——
      // 存在性 guard 让「书没随备份来」时自然 no-op（与 collections/tags 同规）。
      await _mergeBookCustomCss();
      await _mergeMangaReaderOverrides();
      await _mergeRevealedImages();
      // BUG-1488：用户给书改的名字（override_title pref）是内容，跟着书走。
      await _mergeOverrideTitlePrefs();
      if (_wants('localAudio')) await _mergeAudioSourcePrefs();
      if (_wants('music')) await _mergeMusicUserData();
      // 迁移专用，放在全部点名 pref 合并之后：那几处是「按内容语义合并」（可能
      // 覆盖/取较新），这里只补它们没管的 key，不能反过来盖掉它们的结果。
      if (_mergePortableSettings && _wants('settings')) {
        await _mergePortableSettingsFromSource();
      }
      if (_adoptSourcePreferences) {
        await _adoptMissingPreferences();
        await _adoptMissingAudiobookPlaybackSettings();
      }
      // 本机曲库并掉过重复曲目（v145）：合进来的歌单项 / 歌词 / 播放记录 / 收藏句可能
      // 还挂着败者 uid（别的设备或旧备份），按别名表改指胜者。放在全部合并之后。
      await _target.applyMusicTrackUidAliases();
      // BUG-5290：合进来的播放流快照可能带旧版本落的服务器凭据（备份库迁移到当前
      // schema 时已清洗过一遍；同版本 / 外来拼出的备份不走迁移），合并后再清洗一次。
      if (_wants('music')) await _target.scrubMusicPlayEventCredentials();
      // 合进来的较新远程曲目行可能清了入库时刻（别的设备移出过）：本机有离线副本（v175，
      // 设备本地的事实）的放回曲库，副本文件从不因合并被删。
      if (_wants('music')) {
        await _target.reconcileMusicServerDownloadsIntoLibrary(
          at: DateTime.now().millisecondsSinceEpoch,
        );
      }
      await _target.dropScratch(BackupMergeScratchTable.gameMap);
      await _target.dropScratch(BackupMergeScratchTable.gameAmbiguous);
      await _target.dropScratch(BackupMergeScratchTable.sourceMap);
      await _target.dropScratch(BackupMergeScratchTable.profileMap);
    });
  }

  /// 在备份库上物化清单类种类的清单（架构重构 B7）：与在线同步读本机清单是同一个
  /// loader（[HostedManifestKind.loadLocal]），只是读的是另一份库。
  ///
  /// 读的是调用方交来的只读视图（[_source]），在主库事务开始**之前**读完：备份库在合并
  /// 期间不变，物化与落地之间没有竞态。
  ///
  /// 物化的是跨端身份（书 wire 键、合集自然键、游戏跨端身份），所以两库各自的自增
  /// id 不需要映射表。游戏端点（合集成员的裸 `galgames.id`、标签宿主与作品图谱端点的
  /// 跨端身份）落地前统一按 [_buildGameIdMap] 的对号换成本机游戏（[_GameRemap]）：那张
  /// 映射本身就是 [GameIdentityIndex] 在两库上的对号（拍板台
  /// `design-b7-backup-game-identity`，2026-12-02 已拍板），一次合并里每一行游戏数据都
  /// 落到同一款本机游戏上。
  Future<_SourceManifests> _materializeSourceManifests() async {
    final Map<SyncKindId, CanonicalJsonManifest> manifests =
        <SyncKindId, CanonicalJsonManifest>{};
    for (final SyncKind kind in kSyncKinds) {
      if (backupMergeCoverageOf(kind.id) is! BackupMergeViaKernel) continue;
      manifests[kind.id] = switch (kind.manifest) {
        final HostedManifestKind<CanonicalJsonManifest> hosted =>
          await _source.loadManifest(hosted),
        _ => throw StateError(
          'backup merge: ${kind.id.name} is declared kernel-merged but has '
          'no hosted manifest kind',
        ),
      };
    }
    final CollectionBookIdentityIndex ids = await _source
        .collectionBookIdentityIndex();
    final Map<(String, String), _CollectionCarry> carry =
        <(String, String), _CollectionCarry>{};
    final List<MediaCollectionRow> collections = List<MediaCollectionRow>.of(
      await _source.allMediaCollections(),
    )..sort((MediaCollectionRow a, MediaCollectionRow b) => a.id - b.id);
    for (final MediaCollectionRow c in collections) {
      final String? cover = c.coverSource;
      final int bar = cover?.indexOf('|') ?? -1;
      carry.putIfAbsent(
        (c.name, c.collectionType),
        () => _CollectionCarry(
          createdAt: c.createdAt,
          coverMediaType: bar > 0 ? cover!.substring(0, bar) : null,
          coverWireKey: bar > 0
              ? ids.wireKey(cover!.substring(0, bar), cover.substring(bar + 1))
              : null,
          coverVerbatim: bar > 0 ? null : cover,
        ),
      );
    }
    return _SourceManifests(
      manifests,
      carry,
      await _source.gameIdentityIndex(),
    );
  }

  /// 清单类种类按登记表顺序落地（合集先于标签 / 作品图谱：后两者的合集宿主要先存在）。
  /// 每种都是在线同步的同一个落地函数（跨设备时间戳纪律在落地原语里，[_nowMs] 同一口径）；
  /// 备份只决定自己的三件事：
  /// - 合集按「只并集」模式并（没有共同基线，[CollectionSyncEngine.mergeUnionOnly]）；
  ///   备份里的手动序严格更新时采纳、平手保留本机，只补缺模式下不采纳（拍板台
  ///   `design-b7-backup-collection-order`，2026-12-02 已拍板）；
  /// - 游戏端点按备份合并的游戏对号换成本机游戏（[_GameRemap]）；
  /// - 标签与在线同步同一语义：备份里的加入 / 移除、私密 / NSFW / 上锁时钟与解锁口令都按
  ///   时钟并进本机（拍板台 `design-b7-backup-tag-clocks`，2026-12-02 已拍板；毒戳纪律在
  ///   落地原语里）；只补缺模式下滤掉本机已有的知识（`…MissingFrom`），本机已有的一样
  ///   不改。
  Future<void> _applyKernelKinds(_SourceManifests source) async {
    final _GameRemap games = _GameRemap(
      source.games,
      await _target.gameIdentityIndex(),
      await _readGameIdMap(),
    );
    for (final SyncKind kind in kSyncKinds) {
      final CanonicalJsonManifest? src = source.manifests[kind.id];
      if (src == null) continue;
      switch (kind.manifest!) {
        case CollectionsManifestKind():
          await _applyCollections(src as CollectionManifest, source.carry);
        case TagsManifestKind():
          final TagManifest tags = games.tags(src as TagManifest);
          await _target.applyTagManifest(
            _fillMissingOnly
                ? tagManifestMissingFrom(
                    tags,
                    await _target.loadLocalTagManifest(),
                  )
                : tags,
            nowMs: _nowMs,
          );
        case MediaLinksManifestKind():
          final MediaLinkManifest links = games.mediaLinks(
            src as MediaLinkManifest,
          );
          await _target.applyMediaLinkManifest(
            _fillMissingOnly
                ? mediaLinkManifestMissingFrom(
                    links,
                    await _target.loadLocalMediaLinkManifest(),
                  )
                : links,
            nowMs: _nowMs,
          );
        case OnlineLibraryManifestKind():
          throw StateError('online library is not merged from backups');
        case BookFinishMarksManifestKind():
          throw StateError('book finish marks are not merged from backups');
        case NoticeStatesManifestKind():
          throw StateError('notice states are not merged from backups');
        case VideoArchiveMarksManifestKind():
          throw StateError('video archive marks are not merged from backups');
      }
    }
  }

  /// 合集：备份清单里的游戏成员（裸 src `galgames.id`）经 [_gameMapTable] 换成本机
  /// 游戏、落不了地的丢掉；再与本机清单「只并集」合并，变更集经在线同步同一个应用器
  /// [applyCollectionLocalChanges] 落地。
  ///
  /// 同步清单表达不了的两样由备份自己带（[_CollectionCarry]）：新建合集的创建时刻与
  /// 封面借用（在线同步不同步这两样：封面是设备本地路径）。空合集由清单自己表达
  /// （[CollectionManifestEntry.createdEmptyAt]，BUG-5715），与在线同步同一判据。
  Future<void> _applyCollections(
    CollectionManifest src,
    Map<(String, String), _CollectionCarry> carry,
  ) async {
    final Map<String, String> gameIdMap = await _readGameIdMap();
    final String game = MediaKind.game.dbValue;
    final CollectionManifest remote = CollectionManifest(
      collections: <CollectionManifestEntry>[
        for (final CollectionManifestEntry e in src.collections)
          e.copyWith(
            members: <CollectionManifestMember>[
              for (final CollectionManifestMember m in e.members)
                if (m.mediaType != game)
                  m
                else if (gameIdMap[m.entryKey] case final String dst)
                  CollectionManifestMember(
                    mediaType: m.mediaType,
                    entryKey: dst,
                    sortIndex: m.sortIndex,
                    pinned: m.pinned,
                  ),
            ],
          ),
      ],
    );
    await _target.reconcileEpubCollectionMemberKeys();
    final Set<(String, String)> before = <(String, String)>{
      for (final MediaCollectionRow c in await _target.allMediaCollections())
        (c.name, c.collectionType),
    };
    final CollectionSyncOutcome outcome = CollectionSyncEngine.mergeUnionOnly(
      local: await _target.loadLocalCollectionManifest(),
      remote: remote,
      adoptRemoteOrder: !_fillMissingOnly,
      ruleOrder: await _target.loadBookSeriesRuleOrder(),
      nowMs: _nowMs,
    );
    await _target.applyCollectionChanges(outcome.changes);
    final CollectionBookIdentityIndex ids = await _target
        .collectionBookIdentityIndex();
    for (final MediaCollectionRow c in await _target.allMediaCollections()) {
      final (String, String) key = (c.name, c.collectionType);
      if (before.contains(key)) continue;
      final _CollectionCarry? from = carry[key];
      if (from == null) continue;
      final String? cover = switch (from.coverMediaType) {
        null => from.coverVerbatim,
        final String type when type == game =>
          gameIdMap[from.coverWireKey!] == null
              ? null
              : '$type|${gameIdMap[from.coverWireKey!]}',
        final String type => '$type|${ids.localKey(type, from.coverWireKey!)}',
      };
      await _target.carryCollectionCreation(
        c.id,
        createdAt: from.createdAt,
        coverSource: cover,
      );
    }
  }

  /// TEMP table `(src_id, dst_id)`：src `media_sources.id` → 本机代表**同一个
  /// 来源**的 `media_sources.id`。连接级，[merge] 结束时删除。
  static final String _sourceMapTable = BackupMergeScratchTable.sourceMap.sql;

  /// 建 [_sourceMapTable]（BUG-5392）。`media_sources` 是设备本地的扫描根，合并
  /// 不搬它；但 `epub_books` / `video_books` 的 `source_id` 是指向它的**自增整数**
  /// 外键，两库的 id 互不相干，原样搬进来就挂到本机碰巧同号的另一个来源上（或
  /// 悬空）。来源的跨库身份是 `(media_kind, transport, root_path)`——与覆盖导入
  /// 回填下载任务目标来源（`BackupRestoreService._reboundSourceIdSql`）同一判据；
  /// `root_path` 落库时已按 `normalizeSourceRootPath` 归一，直接比字符串。多个本机
  /// 候选取最小 id，结果确定。映射不到的 src 来源不进表，行上的 `source_id` 落 NULL
  /// （见 [_mappedSourceIdSql]）。
  Future<void> _buildSourceIdMap() async {
    await _target.dropScratch(BackupMergeScratchTable.sourceMap);
    await _target.createScratch(BackupMergeScratchTable.sourceMap);
    _srcHasSources = await _srcTableExists('media_sources');
    if (!_srcHasSources) return;
    _srcSourcesHavePrivacy = await _srcColumnExists(
      'media_sources',
      'is_private',
    );
    await _target.write(
      BackupMergeScratchTable.sourceMap,
      'INSERT INTO $_sourceMapTable (src_id, dst_id) '
      'SELECT s.id, MIN(t.id) FROM $_srcAlias.media_sources AS s '
      'JOIN media_sources AS t ON t.media_kind = s.media_kind '
      'AND t.transport = s.transport AND t.root_path = s.root_path '
      'GROUP BY s.id',
    );
  }

  /// src 库有没有 `media_sources` 表（手搓的旧库可能没有）。[_buildSourceIdMap] 写。
  bool _srcHasSources = false;

  /// src 库的 `media_sources` 有没有 `is_private` 列（v140）。[_buildSourceIdMap] 写。
  bool _srcSourcesHavePrivacy = false;

  /// src 行（别名 `s`）的 `source_id` 换成本机来源 id 的 SQL 表达式：映射到了用本机
  /// 那一行，src 本就无来源 / 本机没有同一个来源时为 NULL——绝不落 src 的整数 id。
  String get _mappedSourceIdSql => _srcHasSources
      ? '(SELECT m.dst_id FROM $_sourceMapTable AS m '
            'WHERE m.src_id = s.source_id)'
      : 'NULL';

  /// 「src 行原本有来源、本机却没有同一个来源」的 SQL 条件（别名 `s`）。这类行的
  /// 来源归属在本机等同于「来源已移除」，按 [FushiDatabase.deleteMediaSource] 的
  /// 语义保留来源留下的意图（视频的分组方式、隐私来源的私密）。
  String get _sourceDroppedSql =>
      's.source_id IS NOT NULL AND $_mappedSourceIdSql IS NULL';

  /// 跨库整搬一张表之前的结构守卫（BUG-5392）：表里每个指向**整数主键**（自增
  /// id，只在本库内有意义）的外键列都必须在 [remapped] 里——也就是调用方已经
  /// 显式换过。新 schema 给被整搬的表加了这种外键而合并没跟上时，这里大声失败
  /// （整个合并事务回滚），而不是把别的库的 id 静默落进来。指向文本键（book_key /
  /// book_uid 这类跨库稳定身份）的外键不受限。
  Future<void> _assertIntegerForeignKeysRemapped(
    String table, {
    Set<String> remapped = const <String>{},
  }) async {
    for (final QueryRow fk
        in await _target
            .select("SELECT * FROM pragma_foreign_key_list('$table')")
            .get()) {
      final String from = fk.read<String>('from');
      if (remapped.contains(from)) continue;
      final String refTable = fk.read<String>('table');
      final String? refColumn = fk.readNullable<String>('to');
      final bool pointsAtIntegerKey =
          (await _target
                  .select("SELECT * FROM pragma_table_info('$refTable')")
                  .get())
              .any(
                (QueryRow c) =>
                    c.read<int>('pk') > 0 &&
                    (refColumn == null ||
                        c.read<String>('name') == refColumn) &&
                    c.read<String>('type').toUpperCase().contains('INT'),
              );
      if (pointsAtIntegerKey) {
        throw StateError(
          'BackupMergeEngine: $table.$from references the local integer key '
          '$refTable.${refColumn ?? 'rowid'} and would be copied verbatim from '
          'the backup DB; remap it by a cross-device identity first.',
        );
      }
    }
  }

  /// 本次合并新插入、而它在 src 设备上属于**隐私来源**、本机又没有同一个隐私
  /// 来源承接的条目：照 [FushiDatabase.deleteMediaSource] 的做法写作品级私密
  /// 标记，「别上排行榜」的意图跟着条目走，不因换了设备突然公开。本机已有该作品
  /// 的私密时钟行（用户在本机表过态）就不动。[insertedKeys] 是插入前算好的
  /// 候选（src 隐私来源下、这次会插入的行的键）。
  Future<void> _carrySourcePrivacy(
    TagHostKind kind,
    String table,
    String keyColumn,
    List<String> insertedKeys,
  ) async {
    if (insertedKeys.isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    for (final String key in insertedKeys) {
      final QueryRow? row = await _target
          .select(
            'SELECT 1 FROM $table AS t WHERE t.$keyColumn = ? '
            'AND NOT EXISTS (SELECT 1 FROM media_sources AS ts '
            'WHERE ts.id = t.source_id AND ts.is_private = 1)',
            variables: <Variable<Object>>[Variable<String>(key)],
          )
          .getSingleOrNull();
      if (row == null) continue;
      // 本机对这个作品表过态（私密时钟有任一只戳）就不动；时钟经门面的读 DAO 读。
      final MediaPrivacyClock clock = await _target.mediaPrivacyClock(
        kind,
        key,
      );
      if (clock.privateAt != null || clock.clearedAt != null) continue;
      await _target.setMediaPrivate(kind, key, at: now);
    }
  }

  /// 「这次会插入、且 src 来源是隐私来源」的 src 行键（别名 `s`，[whereSql] 与
  /// 插入语句的 WHERE 逐字相同，[args] 是它的占位参数）。
  Future<List<String>> _privateSourceKeysToInsert(
    String table,
    String keyColumn,
    String whereSql,
    List<Object?> args,
  ) async {
    if (!_srcHasSources || !_srcSourcesHavePrivacy) return const <String>[];
    final List<QueryRow> rows = await _target
        .select(
          'SELECT s.$keyColumn AS k FROM $_srcAlias.$table AS s '
          'JOIN $_srcAlias.media_sources AS ss ON ss.id = s.source_id '
          'AND ss.is_private = 1 '
          'WHERE $whereSql',
          variables: args
              .map((Object? a) => Variable<String>(a as String?))
              .toList(),
        )
        .get();
    return rows.map((QueryRow r) => r.read<String>('k')).toList();
  }

  /// TEMP table `(src_id, dst_id)` mapping every src `galgames.id` that has a
  /// counterpart on this device to that counterpart's id. Connection-local and
  /// dropped at the end of [merge].
  static final String _gameMapTable = BackupMergeScratchTable.gameMap.sql;

  /// TEMP table `(src_id, dst_id, is_new)`：src `profiles.id` → 本机对应的 Profile id
  /// （[_buildProfileMap]）。Profile 的绑定、设置与统计归属都只经它落，不再各自按名字连。
  static final String _profileMapTable = BackupMergeScratchTable.profileMap.sql;

  /// TEMP table `(src_id)` of the src games whose identity is ambiguous on this
  /// device ([GameIdentityAmbiguous]: no key hits exactly one local game, some
  /// key hits several — the user has the work in the library more than once).
  /// They are neither mapped nor inserted: inserting would add a third copy,
  /// mapping would guess which copy. Their game-keyed child rows have no host
  /// and are skipped, like the rows of unticked games.
  static final String _gameAmbiguousTable =
      BackupMergeScratchTable.gameAmbiguous.sql;

  /// Builds [_gameMapTable] — the ONE cross-device game identity every
  /// game-keyed row of this merge resolves through. It is the identity online
  /// sync uses, [GameIdentityIndex] (decision `design-b7-backup-game-identity`,
  /// 2026-12-02): each src game publishes its wire identity on the backup's
  /// index [srcGames] (scrape ids `vndb:` / `bgm:` / `dlsite:`, normalised exe
  /// path, titles, then the raw id as the last alias) and is resolved on this
  /// device's index exactly like an online peer's identity — the same raw id
  /// is the same game (even when it was re-scraped to another entry since the
  /// backup; this device's row and scrape snapshots win), else the first key
  /// that is unique here decides, a hard scrape-id conflict refuses the match.
  ///
  /// The resolution keeps its three misses apart ([GameIdentityResolution]):
  /// unknown and conflicting src games stay out of the map until
  /// [_insertMissingGalgames] inserts them as new games — the raw-id level
  /// guarantees their id is free here; ambiguous ones go to
  /// [_gameAmbiguousTable] and are never inserted. While games are unticked
  /// nothing is inserted, so unmatched games' child rows have no host and are
  /// skipped instead of dangling.
  Future<void> _buildGameIdMap(GameIdentityIndex srcGames) async {
    await _target.dropScratch(BackupMergeScratchTable.gameMap);
    await _target.dropScratch(BackupMergeScratchTable.gameAmbiguous);
    await _target.createScratch(BackupMergeScratchTable.gameMap);
    await _target.createScratch(BackupMergeScratchTable.gameAmbiguous);
    final GameIdentityIndex local = await _target.gameIdentityIndex();
    final List<QueryRow> srcIds = await _target
        .select('SELECT id FROM $_srcAlias.galgames')
        .get();
    for (final QueryRow row in srcIds) {
      final String srcId = row.read<String>('id');
      final ({String key, List<String> aliases}) identity = srcGames
          .wireIdentity(srcId);
      switch (local.resolve(<String>[identity.key, ...identity.aliases])) {
        case GameIdentityMatched(:final String id):
          await _target.write(
            BackupMergeScratchTable.gameMap,
            'INSERT INTO $_gameMapTable (src_id, dst_id) VALUES (?, ?)',
            args: <Object?>[srcId, id],
          );
        case GameIdentityAmbiguous():
          await _target.write(
            BackupMergeScratchTable.gameAmbiguous,
            'INSERT INTO $_gameAmbiguousTable (src_id) VALUES (?)',
            args: <Object?>[srcId],
          );
        case GameIdentityUnknown() || GameIdentityConflicting():
          break;
      }
    }
  }

  /// Galgames push-only UNION: inserts every src game that [_buildGameIdMap]
  /// found unknown or conflicting here (keeping its src id — the id is a stable
  /// string minted once, not an autoincrement, and [GameIdentityIndex.resolve]
  /// matches any src id that already exists here, so it is free), extends the
  /// map with the identity mapping for the rows that now exist here, then unions `galgame_sources` under the remapped game id
  /// (the target keeps its own snapshot for a `(game, source)` it already has).
  /// `cover_path` is inserted verbatim: it is a logical path
  /// (`fushi-root://documents/game_covers/<id>.<ext>`) and the cover tree lands
  /// in this device's same area, so it resolves as-is (the kept src id keeps
  /// the file name valid).
  Future<void> _insertMissingGalgames() async {
    await _assertIntegerForeignKeysRemapped('galgames');
    final List<String> cols = await _allColumns('galgames');
    final String colList = cols.join(', ');
    await _target.write(
      BackupMergeTable.galgames,
      'INSERT INTO galgames ($colList) '
      'SELECT $colList FROM $_srcAlias.galgames AS s '
      'WHERE NOT EXISTS '
      '(SELECT 1 FROM $_gameMapTable AS m WHERE m.src_id = s.id) '
      'AND NOT EXISTS '
      '(SELECT 1 FROM $_gameAmbiguousTable AS a WHERE a.src_id = s.id)',
    );
    // Only ids that now exist here: an ambiguous src game was not inserted and
    // must not map onto itself (its child rows would dangle).
    await _target.write(
      BackupMergeScratchTable.gameMap,
      'INSERT OR IGNORE INTO $_gameMapTable (src_id, dst_id) '
      'SELECT s.id, s.id FROM $_srcAlias.galgames AS s '
      'WHERE EXISTS (SELECT 1 FROM galgames AS t WHERE t.id = s.id)',
    );
    // OR IGNORE: several src games can map to ONE target game (duplicate
    // library entries on the source), yielding the same (game, source) twice
    // within this single INSERT — the PK then keeps the first.
    await _target.write(
      BackupMergeTable.galgameSources,
      'INSERT OR IGNORE INTO galgame_sources '
      '(game_id, source, external_id, data_json, score, rank, fetched_at) '
      'SELECT m.dst_id, ss.source, ss.external_id, ss.data_json, ss.score, '
      'ss.rank, ss.fetched_at '
      'FROM $_srcAlias.galgame_sources AS ss '
      'JOIN $_gameMapTable AS m ON m.src_id = ss.game_id '
      'WHERE NOT EXISTS (SELECT 1 FROM galgame_sources AS t '
      'WHERE t.game_id = m.dst_id AND t.source = ss.source)',
    );
  }

  /// Play-session facts dedupe-UNION under the remapped game id. Natural key =
  /// `(game, start_ms, end_ms)`: a session is one launch with an exact start
  /// and end instant, so re-importing the same backup is idempotent. Src
  /// sessions whose game has no host on this device are skipped (never a
  /// dangling `game_id`).
  ///
  /// v105：`profile_id` 经 [_profileMapJoin] 落到本机对应 Profile 的 id；src 里没有
  /// 归属（0）的行落进当前激活 Profile。
  Future<void> _mergeGalgameSessions() async {
    final String profileId = await _mappedProfileId('pm');
    // v189：来源（手动补记）随行带过来，否则补记会在这台设备上变成正常游玩。
    await _writeWithAddedColumn(
      BackupMergeTable.galgameSessions,
      column: 'device_id',
      missing: "''",
      (String deviceId) =>
          'INSERT INTO galgame_sessions '
          '(game_id, start_ms, end_ms, duration_seconds, date_key, profile_id, '
          'device_id) '
          'SELECT m.dst_id, s.start_ms, s.end_ms, s.duration_seconds, s.date_key, '
          '$profileId, $deviceId '
          'FROM $_srcAlias.galgame_sessions AS s '
          'JOIN $_gameMapTable AS m ON m.src_id = s.game_id '
          '${_profileMapJoin('s', 'pm')}'
          'WHERE NOT EXISTS (SELECT 1 FROM galgame_sessions AS t '
          'WHERE t.game_id = m.dst_id AND t.start_ms = s.start_ms '
          'AND t.end_ms = s.end_ms)',
    );
  }

  /// v105：把 src 行（别名 [s]，列 `profile_id`）的 Profile 经 [_profileMapTable]
  /// 映射到本机 `profiles.id` 的 LEFT JOIN 片段（映射表别名 [pm]）。src 里
  /// profile_id = 0 / Profile 已删 / 合并后被删掉的孤儿匿名组合的行 [pm] 侧为 NULL。
  static String _profileMapJoin(String s, String pm) =>
      'LEFT JOIN $_profileMapTable AS $pm ON $pm.src_id = $s.profile_id ';

  /// v105：配合 [_profileMapJoin] 的目标 profile_id 表达式——映射到了用映射的本机
  /// Profile，否则落当前激活 Profile（`_mergeProfilesAndChildren` 已先建出 src 独有的
  /// Profile，所以只有 src 无归属的行会走兜底）。
  Future<String> _mappedProfileId(String pm) async {
    final int active = await _target.resolveActiveProfileId();
    return 'COALESCE($pm.dst_id, $active)';
  }

  /// SQL fragment (src alias [s]) resolving a `media_kind`/`media_key` pair to
  /// this device's key: game keys go through [_gameMapTable] (LEFT JOIN alias
  /// [m], see [_gameMapJoin]); every other kind is its own cross-device key.
  static String _mappedMediaKey(String s, String m) =>
      'COALESCE($m.dst_id, $s.media_key)';

  /// LEFT JOIN of [_gameMapTable] as [m] for the game rows of src alias [s]
  /// (`media_kind` column [kindColumn]). Non-game rows get a NULL [m] side.
  String _gameMapJoin(String s, String m, {String kindColumn = 'media_kind'}) =>
      'LEFT JOIN $_gameMapTable AS $m '
      "ON $s.$kindColumn = '$kActivityMediaGame' AND $m.src_id = $s.media_key ";

  /// WHERE fragment keeping every non-game row plus the game rows whose host
  /// resolved through the map (an unmatched game row would dangle).
  static String _hasHost(
    String s,
    String m, {
    String kindColumn = 'media_kind',
  }) => "($s.$kindColumn <> '$kActivityMediaGame' OR $m.dst_id IS NOT NULL)";

  /// Every column of [table] (quoted), for tables whose primary key is a
  /// stable business string rather than an autoincrement `id`.
  Future<List<String>> _allColumns(String table) async {
    final rows = await _target
        .select("SELECT * FROM pragma_table_info('$table')")
        .get();
    return rows.map((r) => '"${r.data['name'] as String}"').toList();
  }

  /// 把源库里的可移植设置按修改时刻并进来（反馈 AWp-0BtDDv）。
  ///
  /// 判定与落库都和同步页「同步设置」是同一份：[settingsToAdopt] 选出该采纳的项（本机
  /// 没有、或备份那份**严格更新**，毒戳按 0、采纳时截戳），[applyAdoptedSettings] 经
  /// [FushiDatabase.setPrefIfNewer] 落库。放在点名内容 pref 合并之后：判定已把那几类
  /// 内容键排除在外，两者不会争同一行。
  Future<void> _mergePortableSettingsFromSource() async {
    final List<QueryRow> rows = await _target
        .select(
          'SELECT "key", "value", "updated_at" FROM $_srcAlias.preferences',
        )
        .get();
    final Map<String, PortableSettingValue> source =
        <String, PortableSettingValue>{
          for (final QueryRow r in rows)
            if (PortableSettingsPolicy.isPortable(r.read<String>('key')))
              r.read<String>('key'): PortableSettingValue(
                r.read<String>('value'),
                r.read<int>('updated_at'),
              ),
        };
    final Map<String, PortableSettingValue> adopt = settingsToAdopt(
      local: await _target.loadLocalPortableSettings(),
      remote: source,
      nowMs: _nowMs,
    );
    await _target.applyAdoptedSettings(adopt, nowMs: _nowMs);
  }

  /// 把源库里**本机还没有**的 `preferences` 行补进来（insert-if-absent）。
  ///
  /// 只补不覆盖是刻意的，而且是这个操作能安全存在的前提：目标库是刚建的新包，
  /// 已经写入了属于**它自己**的标记（`prefs_version`、`first_time_setup`、
  /// `active_profile_id`、各种 `*_migrated`）。这些描述的是「本库处于什么状态」，
  /// 拿老包的值去盖会让新库自称成另一个 schema 状态，是真正会毁库的一步。
  /// `NOT EXISTS` 守卫天然把它们挡在外面，同时放行老包独有的用户设置。
  ///
  /// 但「本库还没有」挡不住**值是源库自增 id** 的键：profiles 按名字合并、id 重新
  /// 分配，源库的 id 原样落进本库只会指向另一份（或不存在的）配置。这类键见
  /// [mergeSkippedLocalIdPrefKeys]，一律不接管。
  Future<void> _adoptMissingPreferences() async {
    final List<String> skipped = mergeSkippedLocalIdPrefKeys();
    final String placeholders = List<String>.filled(
      skipped.length,
      '?',
    ).join(', ');
    await _target.write(
      BackupMergeTable.preferences,
      'INSERT INTO preferences ("key", "value") '
      'SELECT s."key", s."value" FROM $_srcAlias.preferences AS s '
      'WHERE s."key" NOT IN ($placeholders) '
      'AND NOT EXISTS '
      '(SELECT 1 FROM preferences AS t WHERE t."key" = s."key")',
      args: skipped,
    );
  }

  /// Column names of [table] excluding autoincrement `id` (so INSERT...SELECT
  /// lets SQLite assign fresh ids). Both DBs are at the current schema so the
  /// target's column set matches src.
  Future<List<String>> _columnsExceptId(String table) async {
    final rows = await _target
        .select("SELECT * FROM pragma_table_info('$table')")
        .get();
    return rows
        .map((r) => r.data['name'] as String)
        .where((String c) => c != 'id')
        // Quote identifiers so SQL reserved words (order / key / value / ...)
        // used as column names don't break the generated statements.
        .map((String c) => '"$c"')
        .toList();
  }

  /// UNION push-only: insert every src row whose [keyColumn] value is not
  /// already present in the target. Explicit column list (minus `id`) so SQLite
  /// assigns fresh autoincrement ids and never reuses the src id.
  ///
  /// [skipBookTombstones] additionally excludes any src row whose book key is
  /// tombstoned in the target — i.e. the user deleted that book on this device,
  /// so an old backup must never resurrect it (TODO-1195 part B). The tombstoned
  /// column is [keyColumn] by default, but a table that dedups on a non-book-key
  /// column (e.g. `srt_books` dedups on `uid` yet carries its own `book_key`)
  /// passes [tombstoneKeyColumn] so the guard still matches `book_tombstones`.
  /// Overwrite import does not go through here.
  Future<void> _insertMissing(
    BackupMergeTable table,
    String keyColumn, {
    bool skipBookTombstones = false,
    String? tombstoneKeyColumn,
  }) async {
    await _assertIntegerForeignKeysRemapped(table.sql);
    final List<String> cols = await _columnsExceptId(table.sql);
    final String colList = cols.join(', ');
    final ({String sql, String excluded})? guard = skipBookTombstones
        ? _notBlockedBookKey('s.${tombstoneKeyColumn ?? keyColumn}')
        : null;
    await _target.write(
      table,
      'INSERT INTO ${table.sql} ($colList) '
      'SELECT $colList FROM $_srcAlias.${table.sql} AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM ${table.sql} AS t '
      'WHERE t.$keyColumn = s.$keyColumn)'
      '${guard == null ? '' : ' AND ${guard.sql}'}',
      args: <Object?>[if (guard != null) guard.excluded],
    );
  }

  /// epub_books 专用 insert-missing（v82）：uid 列不能直搬——两库各自生成的
  /// `book_<rowid>_<epoch>` 形 uid 可能撞本库 partial 唯一索引，撞上会炸掉整个
  /// merge 事务。撞时按同命名空间重生成（src rowid + 当前 epoch + `_m` 后缀，
  /// 批内唯一；万一再撞由唯一索引大声失败，绝不静默错配）。
  Future<void> _insertMissingEpubBooks() async {
    await _assertIntegerForeignKeysRemapped(
      'epub_books',
      remapped: const <String>{'source_id'},
    );
    final List<String> cols = await _columnsExceptId('epub_books');
    final String colList = cols.join(', ');
    final String selList = cols
        .map((String c) {
          // BUG-5392：source_id 是 src 库 media_sources 的自增 id，按来源身份换成
          // 本机 id，映射不到落 NULL（= 手动导入、无来源）。
          if (c == '"source_id"') return _mappedSourceIdSql;
          if (c != '"uid"') return 's.$c';
          return "CASE WHEN s.uid != '' AND EXISTS "
              "(SELECT 1 FROM epub_books AS e WHERE e.uid = s.uid AND e.uid != '') "
              "THEN 'book_' || s.rowid || '_' || strftime('%s','now') || '_m' "
              'ELSE s.uid END';
        })
        .join(', ');
    final ({String sql, String excluded}) guard = _notBlockedBookKey(
      's.book_key',
    );
    // 网络漫画的索引占位行（正文从没下载过）只有来源能给它内容：来源在本机没有对应行时
    // 不搬，否则落成一张永远打不开、还占着书名的卡片（同视频 TODO-1261 的空壳）。
    final String notOrphanPlaceholder =
        "NOT (s.format = 'manga' AND s.source_metadata IS NOT NULL "
        "AND s.source_metadata = '$kRemoteMangaIndexMetadata' "
        'AND $_mappedSourceIdSql IS NULL)';
    final String where =
        'NOT EXISTS (SELECT 1 FROM epub_books AS t '
        'WHERE t.book_key = s.book_key) '
        'AND $notOrphanPlaceholder '
        'AND ${guard.sql}';
    final List<String> privateKeys = await _privateSourceKeysToInsert(
      'epub_books',
      'book_key',
      where,
      <Object?>[guard.excluded],
    );
    await _target.write(
      BackupMergeTable.epubBooks,
      'INSERT INTO epub_books ($colList) '
      'SELECT $selList FROM $_srcAlias.epub_books AS s '
      'WHERE $where',
      args: <Object?>[guard.excluded],
    );
    await _carrySourcePrivacy(
      TagHostKind.epub,
      'epub_books',
      'book_key',
      privateKeys,
    );
  }

  /// Inserts every backup `video_books` row the target lacks, but ONLY when it
  /// is REACHABLE on this device ([_reachableVideoPredicate]): a streaming book
  /// (self-contained network stream URL) or a local file the backup actually
  /// carried.
  /// A local-file video whose file never travelled is skipped so it never lands
  /// as a dead "empty video" shell that can't play (TODO-1261). `video_books`
  /// has no autoincrement id (PK is `book_uid`), so its columns travel as-is —
  /// except `source_id`, an integer FK into the device-local `media_sources`,
  /// which is remapped by source identity ([_buildSourceIdMap], BUG-5392).
  /// The playback progress is NOT on this row (第 3 批 H1：`video_progress`）：
  /// it merges under the progress category in [_mergeVideoProgress].
  Future<void> _insertMissingVideoBooks() async {
    await _assertIntegerForeignKeysRemapped(
      'video_books',
      remapped: const <String>{'source_id'},
    );
    final List<String> cols = await _columnsExceptId('video_books');
    final String colList = cols.join(', ');
    // BUG-5392：source_id 按来源身份换成本机 id（映射不到落 NULL）。来源在本机
    // 没有对应行时，等同「来源已移除」：照 [FushiDatabase.deleteMediaSource] 把
    // src 来源的分组方式（作品 / 目录）落到行上——有来源时分组以来源设置为准，
    // 来源没了就靠这一列保住，否则视频会换一种分组方式归组。
    final String groupingWhenDropped = _srcHasSources
        ? 'CASE WHEN $_sourceDroppedSql THEN COALESCE('
              '(SELECT ss.video_grouping_mode FROM $_srcAlias.media_sources '
              'AS ss WHERE ss.id = s.source_id), s.video_grouping_mode) '
              'ELSE s.video_grouping_mode END'
        : 's.video_grouping_mode';
    final String selList = cols
        .map(
          (String c) => switch (c) {
            '"source_id"' => _mappedSourceIdSql,
            '"video_grouping_mode"' => groupingWhenDropped,
            _ => 's.$c',
          },
        )
        .join(', ');
    final String where =
        'NOT EXISTS (SELECT 1 FROM video_books AS t '
        'WHERE t.book_uid = s.book_uid) '
        'AND $_reachableVideoPredicate';
    final List<String> privateKeys = await _privateSourceKeysToInsert(
      'video_books',
      'book_uid',
      where,
      _reachableVideoArgs,
    );
    await _target.write(
      BackupMergeTable.videoBooks,
      'INSERT INTO video_books ($colList) '
      'SELECT $selList FROM $_srcAlias.video_books AS s '
      'WHERE $where',
      args: _reachableVideoArgs,
    );
    await _carrySourcePrivacy(
      TagHostKind.video,
      'video_books',
      'book_uid',
      privateKeys,
    );
  }

  /// [_gameMapTable] 读成 Dart 映射（src game id → 本机 game id），给逐行 Dart
  /// 侧合并（合集成员）用；SQL 侧合并直接 JOIN 该表。
  Future<Map<String, String>> _readGameIdMap() async {
    final List<QueryRow> rows = await _target
        .select('SELECT src_id, dst_id FROM $_gameMapTable')
        .get();
    return <String, String>{
      for (final QueryRow r in rows)
        r.read<String>('src_id'): r.read<String>('dst_id'),
    };
  }

  /// 写 [table]，其中 [column] 是后来的版本才加的列：备份里有就取源行 `s` 的值，旧备份没有
  /// 就取 [missing]（SQL 表达式）。[sql] 收到该用的表达式、给出整条写入语句。
  Future<void> _writeWithAddedColumn(
    BackupMergeTable table,
    String Function(String value) sql, {
    required String column,
    required String missing,
  }) async {
    final bool present = await _srcColumnExists(table.sql, column);
    await _target.write(table, sql(present ? 's.$column' : missing));
  }

  /// src(备份)库的 [table] 是否有 [column] 列。合并写入的表用 [BackupMergeTable.sql]
  /// 点名，不另写一份表名。
  Future<bool> _srcColumnExists(String table, String column) async {
    final List<QueryRow> rows = await _target
        .select("SELECT * FROM pragma_table_info('$table', '$_srcAlias')")
        .get();
    return rows.any((QueryRow r) => r.read<String>('name') == column);
  }

  /// src(备份)库是否有名为 [table] 的表（防旧备份缺合集表时 SELECT 崩溃）。
  Future<bool> _srcTableExists(String table) async {
    final QueryRow? row = await _target
        .select(
          'SELECT 1 FROM $_srcAlias.sqlite_master '
          "WHERE type = 'table' AND name = ?",
          variables: <Variable<Object>>[Variable<String>(table)],
        )
        .getSingleOrNull();
    return row != null;
  }

  /// AudioCues: import only cues for book_keys with no existing cues in the
  /// target (idempotent, no duplicate streams).
  Future<void> _insertAudioCues() async {
    await _assertIntegerForeignKeysRemapped('audio_cues');
    final List<String> cols = await _columnsExceptId('audio_cues');
    final String colList = cols.join(', ');
    // TODO-1195 part B: never bring back a deleted book's cues.
    final ({String sql, String excluded}) guard = _notBlockedBookKey(
      's.book_key',
    );
    await _target.write(
      BackupMergeTable.audioCues,
      'INSERT INTO audio_cues ($colList) '
      'SELECT $colList FROM $_srcAlias.audio_cues AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM audio_cues AS t '
      'WHERE t.book_key = s.book_key) '
      'AND ${guard.sql}',
      args: <Object?>[guard.excluded],
    );
  }

  /// Reader positions: every src row goes through the progress store in this
  /// merge transaction (`ReaderProgressStore.commitAll`, BUG-5655) — the store
  /// decides (source strictly newer, poisoned stamps count as 0, landed stamp
  /// capped) and broadcasts each landing; no LWW of its own here.
  Future<void> _mergeReaderPositions() async {
    await _target.commitReaderPositions(await _srcReaderPositionWrites());
  }

  /// 视频进度（第 3 批 H1，`video_progress`）按 `(video_uid, episode_index)` 合并。
  ///
  /// 断点按 `position_at`、看完标记按 `completed_stamp_at` 各自 LWW，与
  /// `VideoProgressStore.mergePosition` / `mergeCompleted` 同一口径：严格较新者胜；
  /// 断点平局取较大位置（戳不动）。比较用 [_srcStampNewer] 的可信戳，落地戳截到
  /// [_landedStamp]。播放时刻（`played_at`）随断点走：src 断点胜出就连同它的播放时刻
  /// 一起落（截到同一未来余量），平局不动——与 `VideoProgressStore.mergeFrom` 同口径，
  /// 合集续播锚点不会因合并错位（BUG-1542）。片长是文件事实，本机未知时补上。
  ///
  /// 只并「能落到本机的」进度：src 里有视频行的 uid（本地视频）要本机也有这行视频
  /// （[_insertMissingVideoBooks] 没落下来的视频不留孤儿进度）；src 里没有视频行的
  /// uid 是远端条目，照并。
  ///
  /// [_fillMissingOnly]：只补缺——本机没有的行插入，本机「空白」的行（触发器建的
  /// 零值行：无断点、无播放时刻、无看完标记、两个戳都是 0）按 src 整行补上，其余既有行
  /// 不动。
  Future<void> _mergeVideoProgress() async {
    const String match =
        's.video_uid = video_progress.video_uid '
        'AND s.episode_index = video_progress.episode_index';
    final String eligible =
        '(NOT EXISTS (SELECT 1 FROM $_srcAlias.video_books AS sb '
        'WHERE sb.book_uid = s.video_uid) '
        'OR EXISTS (SELECT 1 FROM video_books AS tb '
        'WHERE tb.book_uid = s.video_uid))';
    String fromSrc(String expr) =>
        '(SELECT $expr FROM $_srcAlias.video_progress AS s WHERE $match)';
    final String landedPositionAt = _landedStamp('s.position_at');
    final String landedCompletedStamp = _landedStamp('s.completed_stamp_at');
    final String landedPlayedAt = _landedStamp('s.played_at');

    await _target.write(
      BackupMergeTable.videoProgress,
      'INSERT INTO video_progress (video_uid, episode_index, position_ms, '
      'position_at, played_at, duration_ms, completed_at, completed_stamp_at) '
      'SELECT s.video_uid, s.episode_index, s.position_ms, $landedPositionAt, '
      '$landedPlayedAt, s.duration_ms, s.completed_at, $landedCompletedStamp '
      'FROM $_srcAlias.video_progress AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM video_progress AS t '
      'WHERE t.video_uid = s.video_uid AND t.episode_index = s.episode_index) '
      'AND $eligible',
    );

    if (_fillMissingOnly) {
      await _target.write(
        BackupMergeTable.videoProgress,
        'UPDATE video_progress SET '
        'position_ms = ${fromSrc('s.position_ms')}, '
        'position_at = ${fromSrc(landedPositionAt)}, '
        'played_at = ${fromSrc(landedPlayedAt)}, '
        'duration_ms = COALESCE(duration_ms, ${fromSrc('s.duration_ms')}), '
        'completed_at = ${fromSrc('s.completed_at')}, '
        'completed_stamp_at = ${fromSrc(landedCompletedStamp)} '
        'WHERE position_ms = 0 AND position_at = 0 AND played_at IS NULL '
        'AND completed_at IS NULL AND completed_stamp_at = 0 '
        'AND EXISTS (SELECT 1 FROM $_srcAlias.video_progress AS s '
        'WHERE $match AND $eligible)',
      );
      return;
    }

    // 断点：src 严格较新 → 位置、戳与播放时刻一起落。
    await _target.write(
      BackupMergeTable.videoProgress,
      'UPDATE video_progress SET '
      'position_ms = ${fromSrc('s.position_ms')}, '
      'position_at = ${fromSrc(landedPositionAt)}, '
      'played_at = ${fromSrc(landedPlayedAt)} '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.video_progress AS s '
      'WHERE $match AND $eligible '
      'AND ${_srcStampNewer('s.position_at', 'video_progress.position_at')})',
    );
    // 断点平局：取较大位置，戳不动（newestVideoPosition 的平局规则）。
    final String trustedSrcAt = trustedStoredSyncStampSql(
      's.position_at',
      nowMs: _nowMs,
    );
    final String trustedTargetAt = trustedStoredSyncStampSql(
      'video_progress.position_at',
      nowMs: _nowMs,
    );
    await _target.write(
      BackupMergeTable.videoProgress,
      'UPDATE video_progress SET position_ms = ${fromSrc('s.position_ms')} '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.video_progress AS s '
      'WHERE $match AND $eligible AND $trustedSrcAt = $trustedTargetAt '
      'AND s.position_ms > video_progress.position_ms)',
    );
    // 看完标记（含显式取消）：src 的标记戳严格较新 → 看完时刻与戳一起落。
    final String completedNewer = _srcStampNewer(
      's.completed_stamp_at',
      'video_progress.completed_stamp_at',
    );
    await _target.write(
      BackupMergeTable.videoProgress,
      'UPDATE video_progress SET '
      'completed_at = ${fromSrc('s.completed_at')}, '
      'completed_stamp_at = ${fromSrc(landedCompletedStamp)} '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.video_progress AS s '
      'WHERE $match AND $eligible AND $completedNewer)',
    );
    // 片长：文件事实，本机未知时补上。
    await _target.write(
      BackupMergeTable.videoProgress,
      'UPDATE video_progress SET duration_ms = ${fromSrc('s.duration_ms')} '
      'WHERE duration_ms IS NULL '
      'AND EXISTS (SELECT 1 FROM $_srcAlias.video_progress AS s '
      'WHERE $match AND $eligible AND s.duration_ms IS NOT NULL)',
    );
  }

  /// 漫画章状态（v183 起漫画的进度只在章状态上，随「进度」类别走）经章状态仓落地
  /// （BUG-5841）：章节式作品经它的按章落地、单章作品那一章转交书级进度仓，裁决（备份那一章
  /// 严格较新 / 「只补缺」时本机没有）、截戳与向开着的阅读器会话广播落地都在仓里——合并时
  /// 开着的那一章收到落地，关书 flush 不会把并进来的更新章状态盖回去。与
  /// [_mergeReaderPositions] 同一纪律，没有自己的 LWW SQL。
  Future<void> _mergeMangaChapterStates() async {
    await _target.commitMangaChapterStates(
      await _srcMangaChapterStates(),
      guard: _progressGuard,
    );
  }

  /// ReadingStatistics MAX-union per {title, dateKey} bucket. Grouping is by
  /// {title, date_key} so a dateKey with many titles is never folded into one.
  Future<void> _mergeReadingStatistics() async {
    await _target.write(
      BackupMergeTable.readingStatistics,
      'INSERT INTO reading_statistics '
      '(title, date_key, characters_read, reading_time_ms, '
      'last_statistic_modified) '
      'SELECT title, date_key, characters_read, reading_time_ms, '
      'last_statistic_modified FROM $_srcAlias.reading_statistics AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM reading_statistics AS t '
      'WHERE t.title = s.title AND t.date_key = s.date_key) '
      // TODO-1204 后续：用户删过该书统计（book 墓碑）→ 旧备份不得复活它。
      'AND s.title NOT IN (SELECT title FROM statistics_tombstones '
      "WHERE source_type = 'book')",
    );
    if (_fillMissingOnly) return;
    await _target.write(
      BackupMergeTable.readingStatistics,
      'UPDATE reading_statistics SET '
      'characters_read = MAX(characters_read, ('
      'SELECT s.characters_read FROM $_srcAlias.reading_statistics AS s '
      'WHERE s.title = reading_statistics.title '
      'AND s.date_key = reading_statistics.date_key)), '
      'reading_time_ms = MAX(reading_time_ms, ('
      'SELECT s.reading_time_ms FROM $_srcAlias.reading_statistics AS s '
      'WHERE s.title = reading_statistics.title '
      'AND s.date_key = reading_statistics.date_key)), '
      'last_statistic_modified = MAX(last_statistic_modified, ('
      'SELECT s.last_statistic_modified FROM $_srcAlias.reading_statistics AS s '
      'WHERE s.title = reading_statistics.title '
      'AND s.date_key = reading_statistics.date_key)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.reading_statistics AS s '
      'WHERE s.title = reading_statistics.title '
      'AND s.date_key = reading_statistics.date_key)',
    );
  }

  /// VideoWatchStatistics MAX-union。v39 合并键 = (mergeKey, dateKey)，其中
  /// mergeKey = book_uid（新行）/ 'title:'+title（迁移遗留 NULL-uid 行回退）——
  /// 同名不同视频各行独立合并，不再按裸 (title,dateKey) 互相吞并。备份源可能是
  /// v39 前导出（无 book_uid 列值 → NULL → 回退 title 键，与旧行为一致）。
  /// 'title:' 前缀防 NULL 回退键与真实 uid 空间相撞（uid 形如 'video/...'）。
  static const String _watchKeyT = "COALESCE(t.book_uid, 'title:' || t.title)";
  static const String _watchKeyS = "COALESCE(s.book_uid, 'title:' || s.title)";

  Future<void> _mergeVideoWatchStatistics() async {
    await _target.write(
      BackupMergeTable.videoWatchStatistics,
      'INSERT INTO video_watch_statistics '
      '(title, book_uid, date_key, subtitle_chars, watch_time_ms, '
      'last_modified) '
      'SELECT title, book_uid, date_key, subtitle_chars, watch_time_ms, '
      'last_modified '
      'FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM video_watch_statistics AS t '
      'WHERE $_watchKeyT = $_watchKeyS AND t.date_key = s.date_key) '
      // TODO-1204 后续：用户删过该视频统计（video 墓碑）→ 旧备份不得复活它。
      'AND s.title NOT IN (SELECT title FROM statistics_tombstones '
      "WHERE source_type = 'video')",
    );
    if (_fillMissingOnly) return;
    await _target.write(
      BackupMergeTable.videoWatchStatistics,
      'UPDATE video_watch_statistics AS t SET '
      'subtitle_chars = MAX(t.subtitle_chars, ('
      'SELECT s.subtitle_chars FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE $_watchKeyS = $_watchKeyT '
      'AND s.date_key = t.date_key)), '
      'watch_time_ms = MAX(t.watch_time_ms, ('
      'SELECT s.watch_time_ms FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE $_watchKeyS = $_watchKeyT '
      'AND s.date_key = t.date_key)), '
      'last_modified = MAX(t.last_modified, ('
      'SELECT s.last_modified FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE $_watchKeyS = $_watchKeyT '
      'AND s.date_key = t.date_key)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.video_watch_statistics AS s '
      'WHERE $_watchKeyS = $_watchKeyT '
      'AND s.date_key = t.date_key)',
    );
  }

  /// Hourly logs MAX-union per [keyColumns]（阅读表 {date_key, hour, format}，
  /// 视频表 {date_key, hour}）。[valueColumn] is the single duration column
  /// (reading_time_ms / watch_time_ms).
  Future<void> _mergeHourlyLogs(
    BackupMergeTable table,
    String valueColumn, {
    required List<String> keyColumns,
  }) async {
    final String keyList = keyColumns.join(', ');
    final String tEqS = keyColumns
        .map((String c) => 't.$c = s.$c')
        .join(' AND ');
    final String sEqTable = keyColumns
        .map((String c) => 's.$c = ${table.sql}.$c')
        .join(' AND ');
    await _target.write(
      table,
      'INSERT INTO ${table.sql} ($keyList, $valueColumn) '
      'SELECT $keyList, $valueColumn FROM $_srcAlias.${table.sql} AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM ${table.sql} AS t '
      'WHERE $tEqS)',
    );
    if (_fillMissingOnly) return;
    await _target.write(
      table,
      'UPDATE ${table.sql} SET '
      '$valueColumn = MAX($valueColumn, ('
      'SELECT s.$valueColumn FROM $_srcAlias.${table.sql} AS s '
      'WHERE $sEqTable)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.${table.sql} AS s '
      'WHERE $sEqTable)',
    );
  }

  /// MiningStatistics MAX-union per {sourceType, dateKey} -- MAX, never SUM, so
  /// a re-import of the same backup stays idempotent (mirrors setMiningCount).
  Future<void> _mergeMiningStatistics() async {
    await _target.write(
      BackupMergeTable.miningStatistics,
      'INSERT INTO mining_statistics (source_type, date_key, "count") '
      'SELECT source_type, date_key, "count" FROM $_srcAlias.mining_statistics '
      'AS s WHERE NOT EXISTS (SELECT 1 FROM mining_statistics AS t '
      'WHERE t.source_type = s.source_type AND t.date_key = s.date_key)',
    );
    if (_fillMissingOnly) return;
    await _target.write(
      BackupMergeTable.miningStatistics,
      'UPDATE mining_statistics SET "count" = MAX("count", ('
      'SELECT s."count" FROM $_srcAlias.mining_statistics AS s '
      'WHERE s.source_type = mining_statistics.source_type '
      'AND s.date_key = mining_statistics.date_key)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.mining_statistics AS s '
      'WHERE s.source_type = mining_statistics.source_type '
      'AND s.date_key = mining_statistics.date_key)',
    );
  }

  /// LookupMiningCounters MAX-union（TODO-1204；v76 起身份感知）。
  ///
  /// v76 把 book_key 收进唯一键 {book_key, title, source_type, date_key} 后，
  /// 同 title 可以有多行（per-uid 行 + '' 无身份行），旧的三列键合并会双向出错：
  /// src 身份行被 NOT EXISTS 静默丢弃；UPDATE 把同 title 每一行抬到标量子查询值
  /// → 计数膨胀且不确定。修法与 [_mergeVideoWatchStatistics] 的 v39 身份感知
  /// **完全同律**：桶身份 = 表唯一键（'' 无身份桶就是普通桶，只与对侧的 '' 桶
  /// MAX 合并，绝不跨桶比较/塌缩）——INSERT 缺失桶、逐列 MAX 既有桶，重导幂等。
  /// src 侧在 ATTACH 前已迁到当前 schema（book_key 已 NOT NULL），COALESCE 仅
  /// 防御性归一。
  ///
  /// 迁移边界的已知精度限制（与 v39 watch 合并同款、同理由）：同一段活动在两侧
  /// 落在不同桶里（一侧迁移回填出身份、另一侧仍是 '' 桶）时按两个桶各自并入，
  /// 汇总可能偏高——桶间归属不可判，宁可保留全部数据也不瞎塌；展示层的身份分组
  /// 会把歧义 '' 桶按 unique-title 判据归并或单列。
  ///
  /// This has NO book_tombstones guard (per-title activity, not per-book_key
  /// content), but DOES honour statistics_tombstones (TODO-1204 后续): once the
  /// user explicitly deleted a book/video's stats in the stats page, an old
  /// backup must not resurrect its lookup/mine counters. The INSERT below skips
  /// tombstoned (title, source_type); the UPDATE only touches buckets the
  /// target already has (deleted buckets are gone), so it needs no guard.
  Future<void> _mergeLookupMiningCounters() async {
    const String srcKey = "COALESCE(s.book_key, '')";
    await _target.write(
      BackupMergeTable.lookupMiningCounters,
      'INSERT INTO lookup_mining_counters '
      '(book_key, title, source_type, date_key, lookup_count, mine_count) '
      'SELECT $srcKey, title, source_type, date_key, '
      'lookup_count, mine_count '
      'FROM $_srcAlias.lookup_mining_counters AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM lookup_mining_counters AS t '
      'WHERE t.book_key = $srcKey AND t.title = s.title '
      'AND t.source_type = s.source_type AND t.date_key = s.date_key) '
      // TODO-1204 后续：用户删过该 (title, sourceType) 统计 → 旧备份不得复活其计数。
      'AND NOT EXISTS (SELECT 1 FROM statistics_tombstones st '
      'WHERE st.title = s.title AND st.source_type = s.source_type)',
    );
    if (_fillMissingOnly) return;
    await _target.write(
      BackupMergeTable.lookupMiningCounters,
      'UPDATE lookup_mining_counters SET '
      'lookup_count = MAX(lookup_count, ('
      'SELECT s.lookup_count FROM $_srcAlias.lookup_mining_counters AS s '
      'WHERE $srcKey = lookup_mining_counters.book_key '
      'AND s.title = lookup_mining_counters.title '
      'AND s.source_type = lookup_mining_counters.source_type '
      'AND s.date_key = lookup_mining_counters.date_key)), '
      'mine_count = MAX(mine_count, ('
      'SELECT s.mine_count FROM $_srcAlias.lookup_mining_counters AS s '
      'WHERE $srcKey = lookup_mining_counters.book_key '
      'AND s.title = lookup_mining_counters.title '
      'AND s.source_type = lookup_mining_counters.source_type '
      'AND s.date_key = lookup_mining_counters.date_key)) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.lookup_mining_counters AS s '
      'WHERE $srcKey = lookup_mining_counters.book_key '
      'AND s.title = lookup_mining_counters.title '
      'AND s.source_type = lookup_mining_counters.source_type '
      'AND s.date_key = lookup_mining_counters.date_key)',
    );
  }

  /// FavoriteWords dedupe-UNION by {expression, reading, sourceType} (declared
  /// unique key -> the duplicate is dropped, the earlier createdAt kept).
  Future<void> _mergeFavoriteWords() async {
    if (!await _srcTableExists('favorite_words')) return;
    final List<String> cols = await _columnsExceptId('favorite_words');
    final String colList = cols.join(', ');
    await _target.write(
      BackupMergeTable.favoriteWords,
      'INSERT INTO favorite_words ($colList) '
      'SELECT $colList FROM $_srcAlias.favorite_words AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM favorite_words AS t '
      'WHERE t.expression = s.expression AND t.reading = s.reading '
      'AND t.source_type = s.source_type)',
    );
  }

  /// v128 内置浏览器历史：按 url 并集（与聚合快照 `mergeWebHistory` 同律：次数取大、
  /// 最近访问取大、标题跟较新的访问走）。本机删过的（被本机 `webhistory` 墓碑压制，判据
  /// [isWebHistorySuppressed]）不从旧备份复活——与 book_tombstones「旧备份不复活已删」
  /// 同一纪律，读的是**本机**墓碑。
  Future<void> _mergeWebBrowserHistory() async {
    if (!await _srcTableExists('web_browser_history')) return;
    final Map<String, int> tombstones = <String, int>{
      for (final SyncDeletionTombstoneRow row
          in await _target.syncDeletionTombstonesOfType(
            SyncTombstoneKind.webhistory.dbValue,
          ))
        row.itemKey: row.deletedAt,
    };
    final List<QueryRow> rows = await _target
        .select(
          'SELECT url, title, last_visited_at, visit_count '
          'FROM $_srcAlias.web_browser_history',
        )
        .get();
    for (final QueryRow r in rows) {
      final String url = r.read<String>('url');
      final int lastVisitedAt = r.read<int>('last_visited_at');
      if (isWebHistorySuppressed(
        url: url,
        lastVisitedAt: lastVisitedAt,
        tombstones: tombstones,
      )) {
        continue;
      }
      await _target.mergeWebBrowserHistoryEntry(
        url: url,
        title: r.read<String>('title'),
        lastVisitedAt: lastVisitedAt,
        visitCount: r.read<int>('visit_count'),
      );
    }
  }

  /// v128 内置浏览器书签 / 文件夹：按 uid LWW 并入（父级按 uid 换成本机 id，父级先落），
  /// 本机墓碑严格压制（`deletedAt > updatedAt`）的不复活。
  Future<void> _mergeWebBrowserBookmarks() async {
    if (!await _srcTableExists('web_browser_bookmarks')) return;
    final Map<String, int> tombstones = <String, int>{
      for (final SyncDeletionTombstoneRow row
          in await _target.syncDeletionTombstonesOfType(
            SyncTombstoneKind.webbookmark.dbValue,
          ))
        row.itemKey: row.deletedAt,
    };
    final List<QueryRow> rows = await _target
        .select(
          'SELECT s.uid, s.title, s.url, p.uid AS parent_uid, s.position, '
          's.created_at, s.updated_at '
          'FROM $_srcAlias.web_browser_bookmarks AS s '
          'LEFT JOIN $_srcAlias.web_browser_bookmarks AS p ON p.id = s.parent_id',
        )
        .get();
    final List<QueryRow> pending = <QueryRow>[
      for (final QueryRow r in rows)
        if ((tombstones[r.read<String>('uid')] ?? 0) <=
            r.read<int>('updated_at'))
          r,
    ];
    final Set<String> inBackup = <String>{
      for (final QueryRow r in pending) r.read<String>('uid'),
    };
    final Set<String> placed = <String>{};
    Future<void> place(QueryRow r) async {
      await _target.upsertWebBrowserBookmarkFromSync(
        uid: r.read<String>('uid'),
        title: r.read<String>('title'),
        url: r.read<String?>('url'),
        parentUid: r.read<String?>('parent_uid'),
        position: r.read<int>('position'),
        createdAt: r.read<int>('created_at'),
        updatedAt: r.read<int>('updated_at'),
      );
      placed.add(r.read<String>('uid'));
    }

    bool progressed = true;
    while (pending.isNotEmpty && progressed) {
      progressed = false;
      for (final QueryRow r in List<QueryRow>.of(pending)) {
        final String? parent = r.read<String?>('parent_uid');
        if (parent != null &&
            inBackup.contains(parent) &&
            !placed.contains(parent)) {
          continue;
        }
        await place(r);
        pending.remove(r);
        progressed = true;
      }
    }
    for (final QueryRow r in pending) {
      await place(r);
    }
  }

  /// MinedSentences have NO unique constraint, so INSERT OR IGNORE would never
  /// dedupe. Dedupe by content fingerprint {source, date_key, expression,
  /// reading, created_at} via NOT EXISTS (select-then-insert at SQL scope).
  ///
  /// v191 起释义在另外三张表里、按历史行 id 挂着，所以先给要搬的行定好新 id（接着本机用过
  /// 的最大 id 往后发，与 AUTOINCREMENT 同一结果），历史行、释义、样式引用照这张对照表搬。
  /// 样式按内容哈希对齐：本机已有同一份的不再插。
  Future<void> _mergeMinedSentences() async {
    const BackupMergeScratchTable map = BackupMergeScratchTable.minedMap;
    await _target.createScratch(map);
    try {
      await _target.write(
        map,
        'INSERT INTO ${map.sql} (src_id, dst_id) '
        'SELECT s.id, row_number() OVER (ORDER BY s.id) + max('
        'coalesce((SELECT max(id) FROM mined_sentences), 0), '
        "coalesce((SELECT seq FROM main.sqlite_sequence WHERE name = 'mined_sentences'), 0)) "
        'FROM $_srcAlias.mined_sentences AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM mined_sentences AS t '
        'WHERE t.source = s.source AND t.date_key = s.date_key '
        'AND t.expression = s.expression AND t.reading = s.reading '
        'AND t.created_at = s.created_at)',
      );
      final String colList = (await _columnsExceptId(
        'mined_sentences',
      )).join(', ');
      await _target.write(
        BackupMergeTable.minedSentences,
        'INSERT INTO mined_sentences (id, $colList) '
        'SELECT m.dst_id, $colList FROM ${map.sql} AS m '
        'JOIN $_srcAlias.mined_sentences AS s ON s.id = m.src_id '
        'ORDER BY m.dst_id',
      );
      await _target.write(
        BackupMergeTable.minedGlossaries,
        'INSERT INTO mined_glossaries (mined_sentence_id, markup) '
        'SELECT m.dst_id, g.markup FROM ${map.sql} AS m '
        'JOIN $_srcAlias.mined_glossaries AS g '
        'ON g.mined_sentence_id = m.src_id',
      );
      await _target.write(
        BackupMergeTable.minedGlossaryStyles,
        'INSERT INTO mined_glossary_styles (content_hash, css) '
        'SELECT y.content_hash, y.css '
        'FROM $_srcAlias.mined_glossary_styles AS y '
        'WHERE y.id IN (SELECT r.style_id FROM ${map.sql} AS m '
        'JOIN $_srcAlias.mined_glossary_style_refs AS r '
        'ON r.mined_sentence_id = m.src_id) '
        'AND NOT EXISTS (SELECT 1 FROM mined_glossary_styles AS t '
        'WHERE t.content_hash = y.content_hash)',
      );
      await _target.write(
        BackupMergeTable.minedGlossaryStyleRefs,
        'INSERT INTO mined_glossary_style_refs '
        '(mined_sentence_id, position, style_id) '
        'SELECT m.dst_id, r.position, t.id FROM ${map.sql} AS m '
        'JOIN $_srcAlias.mined_glossary_style_refs AS r '
        'ON r.mined_sentence_id = m.src_id '
        'JOIN $_srcAlias.mined_glossary_styles AS y ON y.id = r.style_id '
        'JOIN mined_glossary_styles AS t ON t.content_hash = y.content_hash',
      );
    } finally {
      await _target.dropScratch(map);
    }
  }

  /// ActivityEvents dedupe-UNION（session 粒度事实流，与 [_mergeMinedSentences]
  /// 同形：无唯一约束，按内容指纹 NOT EXISTS 去重插入）。
  ///
  /// 自然键 = {event_type, media_type, title, timestamp_ms}：timestamp_ms 是
  /// session 落库的精确毫秒时刻，同型、同媒体、同题、同毫秒即同一事件——重导
  /// 同一备份幂等，两台设备各自的真实 session 几乎不可能四元全撞。media_key
  /// 刻意不进键：它是 nullable 的打开锚点（书=bookKey、视频=bookUid），跨库/
  /// 跨版本身份空间可能不同，进键会把同一事件在两侧判成两条。行本身原样搬运
  /// （含 media_key），dateKey 与 timestamp_ms 同行同源，无需重算。
  ///
  /// 不产投影：activity 行只是时间线事实，投影表（reading_statistics 等）由
  /// 上面各自的 MAX-union 独立合并，绝不从这里派生（防双计）。
  ///
  /// 无 statistics_tombstones 守卫：activity 删除对称性是尚未拍板的独立任务
  /// （P4 B2——本地删除路径 deleteActivityEventsForTitle 目前零生产调用方），
  /// 本地都不删，合并侧守卫没有语义可对齐；B2 落地时同步补。
  ///
  /// 代价：target 无 {event_type, ...} 复合索引，NOT EXISTS 对每条 src 行走
  /// 全表扫描（O(src×target)）。activity 是 session 粒度（每天几行~几十行），
  /// 年级数据也在万行内，SQLite 毫秒级，不值得为 merge 加索引。
  /// v92 学习事实段（`study_segments`）+ 按身份墓碑（`study_segment_tombstones`）。
  ///
  /// 语义与在线同步 [AggregateMergeService.mergeStudySegments] /
  /// [AggregateMergeService.arbitrateStudySegments] 完全一致，只是写成 SQL：
  ///  ① 墓碑并集取 max deletedAt（碑戳只增不减，永不退场）；
  ///  ② 段按 uid：目标没有 → 插；两边都有且 src.updated_at 严格更新 → 整行覆盖
  ///     （LWW，同值重放 no-op）；
  ///  ③ 删掉目标里被（合并后）墓碑压制的段（`start_at < deleted_at`，
  ///     BUG-2214 / BUG-2220：删除之前开始的段出局，之后开始的存活）。
  /// 游戏段 / 碑的 media_key 是 src 的 galgames.id，经 [_gameMapTable] 落到本机
  /// 对应游戏；没有宿主的游戏行跳过（不造悬空键）。
  /// 旧备份（v92 前）没有这两张表：ATTACH 前已迁到当前 schema，两侧必有表。
  ///
  /// v105：段与碑都带 `profile_id`，经 [_profileMapJoin] 落到本机对应 Profile 的
  /// id（src 无归属的落当前激活 Profile）；LWW 覆盖**不改**已有段的归属（与 DAO
  /// `upsertStudySegmentsIfNewer` 同律）；碑只压同 Profile 的段。
  Future<void> _mergeStudySegments() async {
    final String key = _mappedMediaKey('s', 'm');
    final String join = _gameMapJoin('s', 'm');
    final String hasHost = _hasHost('s', 'm');
    final String profileJoin = _profileMapJoin('s', 'pm');
    final String profileId = await _mappedProfileId('pm');
    // 只补缺：不引入源库的删除碑（会删掉本机既有段）。
    if (!_fillMissingOnly) {
      // 几个 src 游戏可能映射到同一个本机游戏 → 同 (profile, kind, key) 多条碑，取最新
      // （[_newestSrcStamp]：与内核 `mergeStudyTombstones` 同一判据，毒戳碑不压正常碑）。
      // 碑戳与段戳同一毒戳纪律（[_srcStampNewer] / [_landedStamp]，与 DAO
      // `upsertStudySegmentTombstone` 同口径）：备份里的未来删除戳截断后落地，不会
      // 把删除之后才开始的段一并压掉；本机已存的毒戳碑被备份里的正常碑盖掉。
      await _target.write(
        BackupMergeTable.studySegmentTombstones,
        'INSERT OR IGNORE INTO study_segment_tombstones '
        '(profile_id, media_kind, media_key, deleted_at) '
        'SELECT $profileId, s.media_kind, $key, '
        '${_landedStamp(_newestSrcStamp('s.deleted_at'))} '
        'FROM $_srcAlias.study_segment_tombstones AS s $join$profileJoin'
        'WHERE $hasHost '
        'GROUP BY $profileId, s.media_kind, $key',
      );
      await _target.write(
        BackupMergeTable.studySegmentTombstones,
        'UPDATE study_segment_tombstones SET deleted_at = ('
        'SELECT ${_landedStamp(_newestSrcStamp('s.deleted_at'))} '
        'FROM $_srcAlias.study_segment_tombstones AS s $join$profileJoin'
        'WHERE $profileId = study_segment_tombstones.profile_id '
        'AND s.media_kind = study_segment_tombstones.media_kind '
        'AND $key = study_segment_tombstones.media_key '
        'AND ${_srcStampNewer('s.deleted_at', 'study_segment_tombstones.deleted_at')}) '
        'WHERE EXISTS (SELECT 1 '
        'FROM $_srcAlias.study_segment_tombstones AS s $join$profileJoin'
        'WHERE $profileId = study_segment_tombstones.profile_id '
        'AND s.media_kind = study_segment_tombstones.media_kind '
        'AND $key = study_segment_tombstones.media_key '
        'AND ${_srcStampNewer('s.deleted_at', 'study_segment_tombstones.deleted_at')})',
      );
    }
    final List<String> cols = <String>[
      'uid',
      'device_id',
      'media_kind',
      'media_key',
      'format',
      'title',
      'start_at',
      'end_at',
      'date_key',
      'hour',
      'duration_ms',
      'chars',
      'pages',
      'lookups',
      'updated_at',
      'profile_id',
    ];
    // v178 前的备份没有 lookups 列：按 0 并入（那时查词全在按天计数表里）。
    final bool srcHasLookups = await _srcColumnExists(
      BackupMergeTable.studySegments.sql,
      'lookups',
    );
    String srcCol(String c) => switch (c) {
      'media_key' => '$key AS media_key',
      'profile_id' => '$profileId AS profile_id',
      'lookups' when !srcHasLookups => '0 AS lookups',
      'updated_at' => '${_landedStamp('s.updated_at')} AS updated_at',
      _ => 's.$c',
    };
    final String colList = cols.join(', ');
    final String srcColList = cols.map(srcCol).join(', ');
    await _target.write(
      BackupMergeTable.studySegments,
      'INSERT INTO study_segments ($colList) '
      'SELECT $srcColList FROM $_srcAlias.study_segments AS s $join$profileJoin'
      'WHERE $hasHost '
      'AND NOT EXISTS (SELECT 1 FROM study_segments AS t WHERE t.uid = s.uid)',
    );
    // 归属不随 LWW 改：profile_id 不在 SET 列里。
    final String setClause = cols
        .where((String c) => c != 'uid' && c != 'profile_id')
        .map(
          (String c) =>
              '$c = (SELECT ${srcCol(c)} FROM $_srcAlias.study_segments AS s '
              '${c == 'media_key' ? join : ''}'
              'WHERE s.uid = study_segments.uid)',
        )
        .join(', ');
    if (!_fillMissingOnly) {
      await _target.write(
        BackupMergeTable.studySegments,
        'UPDATE study_segments SET $setClause '
        'WHERE EXISTS (SELECT 1 FROM $_srcAlias.study_segments AS s $join'
        'WHERE s.uid = study_segments.uid AND $hasHost '
        'AND ${_srcStampNewer('s.updated_at', 'study_segments.updated_at')})',
      );
    }
    await _target.write(
      BackupMergeTable.studySegments,
      'DELETE FROM study_segments WHERE EXISTS ('
      'SELECT 1 FROM study_segment_tombstones AS t '
      'WHERE t.profile_id = study_segments.profile_id '
      'AND t.media_kind = study_segments.media_kind '
      'AND t.media_key = study_segments.media_key '
      'AND t.deleted_at > study_segments.start_at)',
    );
  }

  /// ActivityEvents dedupe-UNION（语义见 [_mergeStudySegments] 上方的成段说明）。
  /// game 行的 media_key 是 src 的 galgames.id：经 [_gameMapTable] 落到本机游戏；
  /// 带 key 却无宿主的跳过，legacy 的无 key（只有 title）行原样并入。
  Future<void> _mergeActivityEvents() async {
    final List<String> cols = await _columnsExceptId('activity_events');
    final String colList = cols.join(', ');
    final String key = _mappedMediaKey('s', 'm');
    final String srcColList = cols
        .map((String c) => c == '"media_key"' ? '$key AS media_key' : 's.$c')
        .join(', ');
    await _target.write(
      BackupMergeTable.activityEvents,
      'INSERT INTO activity_events ($colList) '
      'SELECT $srcColList FROM $_srcAlias.activity_events AS s '
      '${_gameMapJoin('s', 'm', kindColumn: 'media_type')}'
      "WHERE (s.media_type <> '$kActivityMediaGame' OR s.media_key IS NULL "
      'OR m.dst_id IS NOT NULL) '
      'AND NOT EXISTS (SELECT 1 FROM activity_events AS t '
      'WHERE t.event_type = s.event_type AND t.media_type = s.media_type '
      'AND t.title = s.title AND t.timestamp_ms = s.timestamp_ms)',
    );
  }

  /// Favorite SENTENCES dedupe-UNION（v166 起是 `favorite_sentences` 表；备份库在
  /// ATTACH 前已迁到当前 schema，旧备份偏好里的 JSON 列表已由 v166 搬进表）。去重
  /// 并集只由纯函数 [AggregateMergeService.mergeFavoriteSentences] 决定（与在线同步
  /// 同一语义），结果整表写回（与现有内容相同则不写）。
  ///
  /// 备份没有收藏句 = 不动本机。跑在合并事务里，失败随整个合并回滚。
  Future<void> _mergeFavoriteSentences() async {
    if (!await _srcTableExists('favorite_sentences')) return;
    final List<FavoriteSentence> remote = <FavoriteSentence>[
      for (final QueryRow row
          in await _target
              .select('SELECT * FROM $_srcAlias.favorite_sentences')
              .get())
        _target.favoriteSentenceFromRow(row.data),
    ];
    if (remote.isEmpty) return;
    await _target.replaceFavoriteSentences(
      AggregateMergeService.mergeFavoriteSentences(
        await _target.favoriteSentences(),
        remote,
      ),
    );
  }

  /// 每份 src Profile 的 `profile_settings` 落到 [_profileMapTable] 映射到的本机那份（组合阶段 6 的备份合并规则，设计
  /// `docs/specs/2026-11-23-combo-settings-tree-design.md` §4.4，规则本体在引擎
  /// [mergeComboProfileRows]）：本机默认组合保持默认；对端的默认组合 / 整份快照按本机默认组合
  /// diff 成普通组合；两边同名的组合单独设置的叶子取并集、都拆了的叶子整组以本机为准（叶子是
  /// 原子的，不逐键混拼）；对端的共享复习库指针不带进来。本机还不是组合格式（迁移前）时照旧
  /// 「本机有的键保留、缺的键补」。映射到合并时新建的那份（`is_new`）按本机没有对应的落。
  ///
  /// 本机默认组合的值取它的行（它是激活配置时行是上次切走 / 快照时的值）：只用来判对端哪些
  /// 叶子与本机默认不同，不改本机任何设置值。
  Future<void> _mergeProfileSettings() async {
    final SettingsTree tree = fushiSettingsTree;
    final Map<int, Map<SettingKey, String>> srcRows =
        <int, Map<SettingKey, String>>{};
    for (final QueryRow r
        in await _target
            .select(
              'SELECT profile_id, category, "key", "value" '
              'FROM $_srcAlias.profile_settings',
            )
            .get()) {
      (srcRows[r.read<int>('profile_id')] ??=
          <SettingKey, String>{})[SettingKey(
        r.read<String>('category'),
        r.read<String>('key'),
      )] = r.read<String>(
        'value',
      );
    }
    int? localDefaultId;
    for (final QueryRow r
        in await _target
            .select(
              'SELECT profile_id FROM profile_settings '
              'WHERE category = ? AND "key" = ? AND "value" = ?',
              variables: <Variable<Object>>[
                Variable<String>(kComboSyntheticCategory),
                Variable<String>(kComboRoleKey),
                Variable<String>(ComboRole.defaults.wire),
              ],
            )
            .get()) {
      final int id = r.read<int>('profile_id');
      if (localDefaultId == null || id < localDefaultId) localDefaultId = id;
    }
    final bool comboWorld = localDefaultId != null;
    Future<Map<SettingKey, String>> localRowsOf(int id) async =>
        _normalizedProfileRows(<SettingKey, String>{
          for (final QueryRow r
              in await _target
                  .select(
                    'SELECT category, "key", "value" FROM profile_settings '
                    'WHERE profile_id = ?',
                    variables: <Variable<Object>>[Variable<int>(id)],
                  )
                  .get())
            SettingKey(r.read<String>('category'), r.read<String>('key')): r
                .read<String>('value'),
        }, comboWorld: comboWorld);
    final Map<SettingKey, String>? localDefaultValues = localDefaultId == null
        ? null
        : decodeComboRows(tree, await localRowsOf(localDefaultId)).values;

    for (final QueryRow r
        in await _target
            .select(
              'SELECT m.src_id, m.dst_id, m.is_new, s.uid '
              'FROM $_profileMapTable AS m '
              'JOIN $_srcAlias.profiles AS s ON s.id = m.src_id',
            )
            .get()) {
      final int targetId = r.read<int>('dst_id');
      final Map<SettingKey, String>? merged = mergeComboProfileRows(
        tree: tree,
        local: r.read<int>('is_new') != 0 ? null : await localRowsOf(targetId),
        incoming: _normalizedProfileRows(
          srcRows[r.read<int>('src_id')] ?? const <SettingKey, String>{},
          comboWorld: comboWorld,
        ),
        incomingUid: r.readNullable<String>('uid'),
        localDefaultValues: localDefaultValues,
      );
      if (merged == null) continue;
      await _target.write(
        BackupMergeTable.profileSettings,
        'DELETE FROM profile_settings WHERE profile_id = ?',
        args: <Object?>[targetId],
      );
      for (final MapEntry<SettingKey, String> e in merged.entries) {
        await _target.write(
          BackupMergeTable.profileSettings,
          'INSERT INTO profile_settings (profile_id, category, "key", "value") '
          'VALUES (?, ?, ?, ?)',
          args: <Object?>[targetId, e.key.category, e.key.key, e.value],
        );
      }
    }
  }

  /// 组合格式的库里，存量快照的旧 category（`dictionary` / `reader`）换成今天落到的 pref 键再比较
  /// （与 `ComboRepository.rowsOf` 同一映射，撞键时新式行优先）；迁移前的库原样保留行。
  static Map<SettingKey, String> _normalizedProfileRows(
    Map<SettingKey, String> rows, {
    required bool comboWorld,
  }) {
    if (!comboWorld) return rows;
    final Map<SettingKey, String> modern = <SettingKey, String>{};
    final Map<SettingKey, String> legacy = <SettingKey, String>{};
    for (final MapEntry<SettingKey, String> e in rows.entries) {
      final SettingKey k = normalizeLegacySettingKey(e.key);
      (identical(k, e.key) ? modern : legacy)[k] = e.value;
    }
    return <SettingKey, String>{...legacy, ...modern};
  }

  /// Profile 与三张绑定表并入：先由 [_buildProfileMap] 定下每份 src Profile 落到本机哪份（需要
  /// 新建的先建出来），设置与绑定再一律经 [_profileMapTable] 换成本机 id（Profiles.id 是自增的，
  /// 不换的话子表会悬空 / 串到别的 Profile 上）。
  Future<void> _mergeProfilesAndChildren() async {
    await _buildProfileMap();
    await _mergeProfileSettings();
    await _target.write(
      BackupMergeTable.mediaTypeProfiles,
      'INSERT INTO media_type_profiles (media_type, profile_id) '
      'SELECT smtp.media_type, pm.dst_id '
      'FROM $_srcAlias.media_type_profiles AS smtp '
      'JOIN $_profileMapTable AS pm ON pm.src_id = smtp.profile_id '
      'WHERE NOT EXISTS (SELECT 1 FROM media_type_profiles AS m '
      'WHERE m.media_type = smtp.media_type)',
    );
    await _target.write(
      BackupMergeTable.bookProfiles,
      'INSERT INTO book_profiles (book_key, profile_id) '
      'SELECT sbp.book_key, pm.dst_id '
      'FROM $_srcAlias.book_profiles AS sbp '
      'JOIN $_profileMapTable AS pm ON pm.src_id = sbp.profile_id '
      'WHERE NOT EXISTS (SELECT 1 FROM book_profiles AS m '
      'WHERE m.book_key = sbp.book_key)',
    );
    await _target.write(
      BackupMergeTable.languageProfiles,
      'INSERT INTO language_profiles (language_tag, profile_id) '
      'SELECT slp.language_tag, pm.dst_id '
      'FROM $_srcAlias.language_profiles AS slp '
      'JOIN $_profileMapTable AS pm ON pm.src_id = slp.profile_id '
      'WHERE NOT EXISTS (SELECT 1 FROM language_profiles AS m '
      'WHERE m.language_tag = slp.language_tag)',
    );
    await _dropUnboundWorkLocalCombos();
  }

  /// 建 [_profileMapTable]：每份 src Profile 对上本机哪份，对不上的按名字新建（重名加后缀）。
  ///
  /// * 作品上的匿名组合（`role = work_local`）**不按名字对**——它的名字只是建它时取的显示名，
  ///   两部不同作品的匿名组合完全可能同名。它按自己挂的作品（`book_profiles.book_key`）对：本机
  ///   同一部作品挂着匿名组合就是同一份（设置按叶子规则合并），否则新建一份（与本机同名时改名
  ///   去重）。新建的那份所挂作品在本机已挂别的组合时绑定落空，由 [_dropUnboundWorkLocalCombos]
  ///   删掉。
  /// * 其它 Profile（命名组合、默认组合、迁移前的存量快照）照旧按名字对上本机同名的那份；
  ///   同名的只有本机的匿名组合时不并进去（同样新建、改名去重），不把一部作品的匿名组合变成
  ///   别处也在用的组合。
  Future<void> _buildProfileMap() async {
    await _target.createScratch(BackupMergeScratchTable.profileMap);
    String roleJoin(String settingsTable) =>
        'LEFT JOIN $settingsTable AS r ON r.profile_id = p.id '
        'AND r.category = ? AND r."key" = ? ';
    final List<Variable<Object>> roleVars = <Variable<Object>>[
      Variable<String>(kComboSyntheticCategory),
      Variable<String>(kComboRoleKey),
    ];
    final String workLocal = ComboRole.workLocal.wire;

    final Set<String> takenNames = <String>{};
    final Map<String, int> localNamedIdByName = <String, int>{};
    for (final QueryRow r
        in await _target
            .select(
              'SELECT p.id, p.name, r."value" AS role FROM profiles AS p '
              '${roleJoin('profile_settings')}',
              variables: roleVars,
            )
            .get()) {
      final String name = r.read<String>('name');
      takenNames.add(name);
      if (r.readNullable<String>('role') != workLocal) {
        localNamedIdByName[name] = r.read<int>('id');
      }
    }
    final Map<String, int> localWorkLocalIdByBook = <String, int>{
      for (final QueryRow r
          in await _target
              .select(
                'SELECT b.book_key, b.profile_id FROM book_profiles AS b '
                'JOIN profile_settings AS r ON r.profile_id = b.profile_id '
                'AND r.category = ? AND r."key" = ? AND r."value" = ?',
                variables: <Variable<Object>>[
                  ...roleVars,
                  Variable<String>(workLocal),
                ],
              )
              .get())
        r.read<String>('book_key'): r.read<int>('profile_id'),
    };
    final Map<int, List<String>> srcBooksOf = <int, List<String>>{};
    for (final QueryRow r
        in await _target
            .select(
              'SELECT book_key, profile_id FROM $_srcAlias.book_profiles '
              'ORDER BY book_key',
            )
            .get()) {
      (srcBooksOf[r.read<int>('profile_id')] ??= <String>[]).add(
        r.read<String>('book_key'),
      );
    }

    for (final QueryRow r
        in await _target
            .select(
              'SELECT p.id, p.name, p.created_at, p.updated_at, '
              'r."value" AS role FROM $_srcAlias.profiles AS p '
              '${roleJoin('$_srcAlias.profile_settings')}'
              'ORDER BY p.id',
              variables: roleVars,
            )
            .get()) {
      final int srcId = r.read<int>('id');
      final String name = r.read<String>('name');
      int? dstId;
      if (r.readNullable<String>('role') == workLocal) {
        for (final String book in srcBooksOf[srcId] ?? const <String>[]) {
          dstId = localWorkLocalIdByBook[book];
          if (dstId != null) break;
        }
      } else {
        dstId = localNamedIdByName[name];
      }
      final bool isNew = dstId == null;
      if (dstId == null) {
        final String landed = uniqueProfileNameAmong(takenNames, name);
        takenNames.add(landed);
        await _target.write(
          BackupMergeTable.profiles,
          'INSERT INTO profiles (name, created_at, updated_at) '
          'VALUES (?, ?, ?)',
          args: <Object?>[
            landed,
            r.read<int>('created_at'),
            r.read<int>('updated_at'),
          ],
        );
        dstId =
            (await _target
                    .select(
                      'SELECT id FROM profiles WHERE name = ?',
                      variables: <Variable<Object>>[Variable<String>(landed)],
                    )
                    .getSingle())
                .read<int>('id');
      }
      await _target.write(
        BackupMergeScratchTable.profileMap,
        'INSERT INTO $_profileMapTable (src_id, dst_id, is_new) '
        'VALUES (?, ?, ?)',
        args: <Object?>[srcId, dstId, if (isNew) 1 else 0],
      );
    }
  }

  /// 作品上直接拆出的匿名组合（`role = work_local`）只靠绑定存在：它不进配置列表
  /// （引擎 `listedComboProfiles`），没有绑定就看不见也删不掉。三张绑定表都按「本机已有的路由键为准」
  /// 合并，对端那份所挂的作品在本机已挂别的组合时它就落空——绑定合完后，没有任何绑定行引用的
  /// 匿名组合一并删掉（与 `ProfileRepository` 撤绑时删孤儿同一判据；在合并事务里，排在经
  /// [_profileMapTable] 落统计之前，删掉的那份同时移出映射表）。
  Future<void> _dropUnboundWorkLocalCombos() async {
    final List<int> orphans = <int>[
      for (final QueryRow r
          in await _target
              .select(
                'SELECT ps.profile_id FROM profile_settings AS ps '
                'WHERE ps.category = ? AND ps."key" = ? AND ps."value" = ? '
                'AND NOT EXISTS (SELECT 1 FROM book_profiles AS b '
                'WHERE b.profile_id = ps.profile_id) '
                'AND NOT EXISTS (SELECT 1 FROM media_type_profiles AS m '
                'WHERE m.profile_id = ps.profile_id) '
                'AND NOT EXISTS (SELECT 1 FROM language_profiles AS l '
                'WHERE l.profile_id = ps.profile_id)',
                variables: <Variable<Object>>[
                  Variable<String>(kComboSyntheticCategory),
                  Variable<String>(kComboRoleKey),
                  Variable<String>(ComboRole.workLocal.wire),
                ],
              )
              .get())
        r.read<int>('profile_id'),
    ];
    for (final int id in orphans) {
      await _target.write(
        BackupMergeTable.profileSettings,
        'DELETE FROM profile_settings WHERE profile_id = ?',
        args: <Object?>[id],
      );
      await _target.write(
        BackupMergeTable.profiles,
        'DELETE FROM profiles WHERE id = ?',
        args: <Object?>[id],
      );
      // 映射到它的 src Profile 名下的统计改落兜底（当前激活 Profile），不挂到删掉的 id 上。
      await _target.write(
        BackupMergeScratchTable.profileMap,
        'DELETE FROM $_profileMapTable WHERE dst_id = ?',
        args: <Object?>[id],
      );
    }
  }

  /// Bookmarks dedupe-union by {book_uid, section_index, norm_char_offset,
  /// created_at}, existence-guarded on epub_books(uid) so a bookmark for a book
  /// the backup omitted is skipped（v82 换键后 guard 语义不变）. 两边都有的书签，用户
  /// 标题 / 备注（v188）按 `text_edited_at` LWW 整组取较新的一侧，位置与 label 不动。
  Future<void> _mergeBookmarks() async {
    final List<String> cols = await _columnsExceptId('bookmarks');
    final String colList = cols.join(', ');
    final String selList = cols
        .map(
          (String c) => switch (c) {
            '"book_uid"' => _srcBookUidRekey,
            '"text_edited_at"' => _landedStamp('s.text_edited_at'),
            _ => 's.$c',
          },
        )
        .join(', ');
    await _target.write(
      BackupMergeTable.bookmarks,
      'INSERT INTO bookmarks ($colList) '
      'SELECT $selList FROM $_srcAlias.bookmarks AS s '
      'WHERE EXISTS '
      '(SELECT 1 FROM epub_books AS b '
      "WHERE b.uid = $_srcBookUidRekey AND b.uid != '') "
      'AND NOT EXISTS (SELECT 1 FROM bookmarks AS t '
      'WHERE t.book_uid = $_srcBookUidRekey '
      'AND t.section_index = s.section_index '
      'AND t.norm_char_offset = s.norm_char_offset '
      'AND t.created_at = s.created_at)',
    );
    if (_fillMissingOnly) return;
    // 同一身份在备份里有多行时取戳最新的一行（确定性，不靠扫描次序）。
    final String sameBookmark =
        '$_srcBookUidRekey = bookmarks.book_uid '
        'AND s.section_index = bookmarks.section_index '
        'AND s.norm_char_offset = bookmarks.norm_char_offset '
        'AND s.created_at = bookmarks.created_at';
    final String newer = _srcStampNewer(
      's.text_edited_at',
      'bookmarks.text_edited_at',
    );
    await _target.write(
      BackupMergeTable.bookmarks,
      'UPDATE bookmarks SET (custom_title, note, text_edited_at) = '
      '(SELECT s.custom_title, s.note, ${_landedStamp('s.text_edited_at')} '
      'FROM $_srcAlias.bookmarks AS s WHERE $sameBookmark AND $newer '
      'ORDER BY s.text_edited_at DESC, s.id DESC LIMIT 1) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.bookmarks AS s '
      'WHERE $sameBookmark AND $newer)',
    );
  }

  /// v82：书自定义 CSS LWW 合并（per {book_uid, relative_path}，updatedAt 取
  /// 较新；重置墓碑 deleted 行同样传播）。此前该表不进 merge（src 静默丢弃）。
  /// 音乐用户数据（v130，「音乐」类别）：
  /// - 歌单：按 `playlist_uid` LWW（`updated_at` 大者胜，含软删）；备份胜出的歌单
  ///   整组替换条目（条目没有独立身份，顺序就是内容）。歌单在列表里的手动次序（v192）
  ///   另按 `sort_order_at` LWW。
  /// - 歌词：按 (track_uid, source) LWW（`updated_at`）。
  /// - MV 绑定：按 (track_uid, kind, ref) LWW（`updated_at`）。
  /// - 播放流：按 (track_uid, started_at) 去重并集。
  /// - 远程曲目（v148）：按 `track_uid` LWW（`updated_at`，含「移出音乐库」）。
  /// 曲目身份是内容派生 uid，两边同一首歌同一个 uid，无需重映射。
  Future<void> _mergeMusicUserData() async {
    if (await _srcTableExists('music_playlists')) {
      await _target.createScratch(BackupMergeScratchTable.musicPlaylists);
      await _target.write(
        BackupMergeScratchTable.musicPlaylists,
        'INSERT INTO temp.merge_music_pl (uid) '
        'SELECT s.playlist_uid FROM $_srcAlias.music_playlists AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_playlists AS t '
        'WHERE t.playlist_uid = s.playlist_uid '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')}))',
      );
      // 列表里的手动次序是 v192 加的列；旧备份没有就只并内容，本机次序不动。
      final bool srcHasOrder = await _srcColumnExists(
        BackupMergeTable.musicPlaylists.sql,
        'sort_order_at',
      );
      await _target.write(
        BackupMergeTable.musicPlaylists,
        'INSERT INTO music_playlists '
        '(playlist_uid, name, rules_json, created_at, updated_at, deleted_at'
        '${srcHasOrder ? ', sort_order, sort_order_at' : ''}) '
        'SELECT s.playlist_uid, s.name, s.rules_json, s.created_at, '
        '${_landedStamp('s.updated_at')}, s.deleted_at'
        '${srcHasOrder ? ', s.sort_order, ${_landedStamp('s.sort_order_at')}' : ''} '
        'FROM $_srcAlias.music_playlists AS s '
        'WHERE s.playlist_uid IN (SELECT uid FROM temp.merge_music_pl) '
        'ON CONFLICT (playlist_uid) DO UPDATE SET name = excluded.name, '
        'rules_json = excluded.rules_json, updated_at = excluded.updated_at, '
        'deleted_at = excluded.deleted_at',
      );
      if (srcHasOrder) {
        // 列表里的手动次序（v192）有自己的戳，与歌单内容分开比：上面命中已有歌单时不带
        // 次序，这里再按 sort_order_at 取较新的一方。
        final String newerOrder =
            's.playlist_uid = music_playlists.playlist_uid '
            'AND s.sort_order_at IS NOT NULL '
            'AND (music_playlists.sort_order_at IS NULL OR '
            '${_srcStampNewer('s.sort_order_at', 'music_playlists.sort_order_at')})';
        await _target.write(
          BackupMergeTable.musicPlaylists,
          'UPDATE music_playlists SET (sort_order, sort_order_at) = '
          '(SELECT s.sort_order, ${_landedStamp('s.sort_order_at')} '
          'FROM $_srcAlias.music_playlists AS s WHERE $newerOrder) '
          'WHERE EXISTS (SELECT 1 FROM $_srcAlias.music_playlists AS s '
          'WHERE $newerOrder)',
        );
      }
      if (await _srcTableExists('music_playlist_entries')) {
        await _target.write(
          BackupMergeTable.musicPlaylistEntries,
          'DELETE FROM music_playlist_entries WHERE playlist_uid IN '
          '(SELECT uid FROM temp.merge_music_pl)',
        );
        await _target.write(
          BackupMergeTable.musicPlaylistEntries,
          'INSERT INTO music_playlist_entries '
          '(playlist_uid, track_uid, position, added_at) '
          'SELECT s.playlist_uid, s.track_uid, s.position, s.added_at '
          'FROM $_srcAlias.music_playlist_entries AS s '
          'WHERE s.playlist_uid IN (SELECT uid FROM temp.merge_music_pl) '
          'ORDER BY s.playlist_uid, s.position',
        );
      }
      await _target.dropScratch(BackupMergeScratchTable.musicPlaylists);
    }
    if (await _srcTableExists('music_remote_tracks')) {
      // 远程曲目（v148）：歌单条目可能引用它们，与歌单同一类别。按 track_uid LWW：元数据
      // 与入库状态（library_added_at，移出曲库时置 NULL）一起取较新的一方；created_at 留
      // 先到的那份。v149 的 cover_ref / album_id / artist_refs 随元数据一起走（备份库合并前
      // 已迁到当前版本，列一定在）；服务器曲目的行本身不含凭据，跨设备合并安全。
      await _target.write(
        BackupMergeTable.musicRemoteTracks,
        'INSERT INTO music_remote_tracks (track_uid, kind, source_key, '
        'item_id, title, artist, album, duration_ms, cover_url, cover_ref, '
        'album_id, artist_refs, library_added_at, created_at, updated_at) '
        'SELECT s.track_uid, s.kind, s.source_key, s.item_id, s.title, '
        's.artist, s.album, s.duration_ms, s.cover_url, s.cover_ref, '
        's.album_id, s.artist_refs, s.library_added_at, '
        's.created_at, ${_landedStamp('s.updated_at')} '
        'FROM $_srcAlias.music_remote_tracks AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_remote_tracks AS t '
        'WHERE t.track_uid = s.track_uid '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')})) '
        'ON CONFLICT (track_uid) DO UPDATE SET '
        'kind = excluded.kind, source_key = excluded.source_key, '
        'item_id = excluded.item_id, title = excluded.title, '
        'artist = excluded.artist, album = excluded.album, '
        'duration_ms = excluded.duration_ms, cover_url = excluded.cover_url, '
        'cover_ref = excluded.cover_ref, album_id = excluded.album_id, '
        'artist_refs = excluded.artist_refs, '
        'library_added_at = excluded.library_added_at, '
        'updated_at = excluded.updated_at',
      );
    }
    if (await _srcTableExists('music_lyrics')) {
      await _target.write(
        BackupMergeTable.musicLyrics,
        'INSERT INTO music_lyrics (track_uid, source, format, raw, '
        'timeline_cache, timeline_version, offset_ms, timing_quality, '
        'is_user_edited, updated_at) '
        'SELECT s.track_uid, s.source, s.format, s.raw, s.timeline_cache, '
        's.timeline_version, s.offset_ms, s.timing_quality, s.is_user_edited, '
        '${_landedStamp('s.updated_at')} FROM $_srcAlias.music_lyrics AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_lyrics AS t '
        'WHERE t.track_uid = s.track_uid AND t.source = s.source '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')})) '
        'ON CONFLICT (track_uid, source) DO UPDATE SET '
        'format = excluded.format, raw = excluded.raw, '
        'timeline_cache = excluded.timeline_cache, '
        'timeline_version = excluded.timeline_version, '
        'offset_ms = excluded.offset_ms, '
        'timing_quality = excluded.timing_quality, '
        'is_user_edited = excluded.is_user_edited, '
        'updated_at = excluded.updated_at',
      );
    }
    if (await _srcTableExists('music_videos')) {
      await _target.write(
        BackupMergeTable.musicVideos,
        'INSERT INTO music_videos (track_uid, kind, ref, offset_ms, '
        'confidence, is_user_bound, updated_at) '
        'SELECT s.track_uid, s.kind, s.ref, s.offset_ms, s.confidence, '
        's.is_user_bound, ${_landedStamp('s.updated_at')} '
        'FROM $_srcAlias.music_videos AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_videos AS t '
        'WHERE t.track_uid = s.track_uid AND t.kind = s.kind '
        'AND t.ref = s.ref '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')})) '
        'ON CONFLICT (track_uid, kind, ref) DO UPDATE SET '
        'offset_ms = excluded.offset_ms, confidence = excluded.confidence, '
        'is_user_bound = excluded.is_user_bound, '
        'updated_at = excluded.updated_at',
      );
    }
    if (await _srcTableExists('music_play_events')) {
      // v139 起事件带播放项快照与来源（在线曲目的最近播放全靠它）；备份已迁到当前
      // schema，列检查只防手工拼出的旧库。
      const List<String> snapshotColumns = <String>[
        'path',
        'cue_start_ms',
        'cue_end_ms',
        'title',
        'artist',
        'album',
        'album_uid',
        'duration_ms',
        'cover_path',
        'source_kind',
        'source_id',
        'source_title',
        'source_cover',
      ];
      final bool srcHasSnapshot = await _srcColumnExists(
        BackupMergeTable.musicPlayEvents.sql,
        'source_cover',
      );
      final String extraCols = srcHasSnapshot
          ? ', ${snapshotColumns.join(', ')}'
          : '';
      final String extraSel = srcHasSnapshot
          ? ', ${snapshotColumns.map((String c) => 's.$c').join(', ')}'
          : '';
      await _target.write(
        BackupMergeTable.musicPlayEvents,
        'INSERT INTO music_play_events '
        '(track_uid, started_at, listened_ms, completed$extraCols) '
        'SELECT s.track_uid, s.started_at, s.listened_ms, s.completed$extraSel '
        'FROM $_srcAlias.music_play_events AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_play_events AS t '
        'WHERE t.track_uid = s.track_uid AND t.started_at = s.started_at)',
      );
    }
    if (await _srcTableExists('music_resume_points')) {
      // 逐曲断点（v146）：同一首两边都有时按 updated_at 取较新的一方。删除不同步（听完
      // 就删行、没有墓碑）：本机已听完删掉的，合并一份更旧的备份会让旧断点回来——只是
      // 下次打开从那里接着放，可接受。
      await _target.write(
        BackupMergeTable.musicResumePoints,
        'INSERT INTO music_resume_points '
        '(track_uid, position_ms, duration_ms, updated_at) '
        'SELECT s.track_uid, s.position_ms, s.duration_ms, '
        '${_landedStamp('s.updated_at')} '
        'FROM $_srcAlias.music_resume_points AS s '
        'WHERE NOT EXISTS (SELECT 1 FROM music_resume_points AS t '
        'WHERE t.track_uid = s.track_uid '
        'AND NOT (${_srcStampNewer('s.updated_at', 't.updated_at')})) '
        'ON CONFLICT (track_uid) DO UPDATE SET '
        'position_ms = excluded.position_ms, '
        'duration_ms = excluded.duration_ms, '
        'updated_at = excluded.updated_at',
      );
    }
  }

  Future<void> _mergeBookCustomCss() async {
    if (!await _srcTableExists('book_custom_css')) return;
    await _target.write(
      BackupMergeTable.bookCustomCss,
      'INSERT INTO book_custom_css '
      '(book_uid, relative_path, content, deleted, updated_at) '
      'SELECT $_srcBookUidRekey, s.relative_path, s.content, s.deleted, '
      '${_landedStamp('s.updated_at')} FROM $_srcAlias.book_custom_css AS s '
      'WHERE EXISTS '
      '(SELECT 1 FROM epub_books AS b '
      "WHERE b.uid = $_srcBookUidRekey AND b.uid != '') "
      'AND NOT EXISTS (SELECT 1 FROM book_custom_css AS t '
      'WHERE t.book_uid = $_srcBookUidRekey '
      'AND t.relative_path = s.relative_path)',
    );
    if (_fillMissingOnly) return;
    await _target.write(
      BackupMergeTable.bookCustomCss,
      'UPDATE book_custom_css SET '
      'content = (SELECT s.content FROM $_srcAlias.book_custom_css AS s '
      'WHERE $_srcBookUidRekey = book_custom_css.book_uid '
      'AND s.relative_path = book_custom_css.relative_path), '
      'deleted = (SELECT s.deleted FROM $_srcAlias.book_custom_css AS s '
      'WHERE $_srcBookUidRekey = book_custom_css.book_uid '
      'AND s.relative_path = book_custom_css.relative_path), '
      'updated_at = (SELECT ${_landedStamp('s.updated_at')} '
      'FROM $_srcAlias.book_custom_css AS s '
      'WHERE $_srcBookUidRekey = book_custom_css.book_uid '
      'AND s.relative_path = book_custom_css.relative_path) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.book_custom_css AS s '
      'WHERE $_srcBookUidRekey = book_custom_css.book_uid '
      'AND s.relative_path = book_custom_css.relative_path '
      'AND ${_srcStampNewer('s.updated_at', 'book_custom_css.updated_at')})',
    );
  }

  /// v109：漫画按作品覆盖设置 LWW 合并（按稳定 uid 换键）。
  Future<void> _mergeMangaReaderOverrides() async {
    if (!await _srcTableExists('manga_reader_overrides')) return;
    await _target.write(
      BackupMergeTable.mangaReaderOverrides,
      'INSERT INTO manga_reader_overrides '
      '(book_uid, overrides_json, updated_at, deleted) '
      'SELECT $_srcBookUidRekey, s.overrides_json, '
      '${_landedStamp('s.updated_at')}, s.deleted '
      'FROM $_srcAlias.manga_reader_overrides AS s '
      'WHERE EXISTS (SELECT 1 FROM epub_books AS b '
      "WHERE b.uid = $_srcBookUidRekey AND b.uid != '') "
      'AND NOT EXISTS (SELECT 1 FROM manga_reader_overrides AS t '
      'WHERE t.book_uid = $_srcBookUidRekey)',
    );
    if (_fillMissingOnly) return;
    await _target.write(
      BackupMergeTable.mangaReaderOverrides,
      'UPDATE manga_reader_overrides SET '
      'overrides_json = (SELECT s.overrides_json FROM '
      '$_srcAlias.manga_reader_overrides AS s '
      'WHERE $_srcBookUidRekey = manga_reader_overrides.book_uid), '
      'deleted = (SELECT s.deleted FROM $_srcAlias.manga_reader_overrides AS s '
      'WHERE $_srcBookUidRekey = manga_reader_overrides.book_uid), '
      'updated_at = (SELECT ${_landedStamp('s.updated_at')} '
      'FROM $_srcAlias.manga_reader_overrides AS s '
      'WHERE $_srcBookUidRekey = manga_reader_overrides.book_uid) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.manga_reader_overrides AS s '
      'WHERE $_srcBookUidRekey = manga_reader_overrides.book_uid '
      'AND ${_srcStampNewer('s.updated_at', 'manga_reader_overrides.updated_at')})',
    );
  }

  /// v82：图片揭开状态合并（per {book_uid, image_key}，revealedAt 取较新；
  /// 语义上「任一端揭开即揭开」，union + LWW 刷新时刻）。此前不进 merge。
  Future<void> _mergeRevealedImages() async {
    if (!await _srcTableExists('revealed_images')) return;
    await _target.write(
      BackupMergeTable.revealedImages,
      'INSERT INTO revealed_images (book_uid, image_key, revealed_at) '
      'SELECT $_srcBookUidRekey, s.image_key, s.revealed_at '
      'FROM $_srcAlias.revealed_images AS s '
      'WHERE EXISTS '
      '(SELECT 1 FROM epub_books AS b '
      "WHERE b.uid = $_srcBookUidRekey AND b.uid != '') "
      'AND NOT EXISTS (SELECT 1 FROM revealed_images AS t '
      'WHERE t.book_uid = $_srcBookUidRekey AND t.image_key = s.image_key)',
    );
    if (_fillMissingOnly) return;
    await _target.write(
      BackupMergeTable.revealedImages,
      'UPDATE revealed_images SET '
      'revealed_at = (SELECT s.revealed_at '
      'FROM $_srcAlias.revealed_images AS s '
      'WHERE $_srcBookUidRekey = revealed_images.book_uid '
      'AND s.image_key = revealed_images.image_key) '
      'WHERE EXISTS (SELECT 1 FROM $_srcAlias.revealed_images AS s '
      'WHERE $_srcBookUidRekey = revealed_images.book_uid '
      'AND s.image_key = revealed_images.image_key '
      'AND s.revealed_at > revealed_images.revealed_at)',
    );
  }

  /// 有声书播放位置（`audiobook_progress`，逐本的内容，不是设备设置）：UNION
  /// push-only——本机没有的书补上备份里的位置，本机已有的位置不动（v182 合并偏好行
  /// 的同一语义）。
  ///
  /// 与书库行同一道「这本书不得落进本库」闸（[_notBlockedBookKey]：删除墓碑 +
  /// `excludedBookKeys`）：被挡住的书，它的进度也不落，否则恢复后留下没有书的孤儿
  /// 进度，按同一 key 重新导入时还会捡回删除前的旧进度。progress key 对普通有声书
  /// 就是 bookKey，对字幕书是 `srt_books.uid`，经源库 `srt_books` 换成该行的
  /// `book_key` 再比。
  Future<void> _mergeAudiobookProgress() async {
    final ({String sql, String excluded}) guard = _notBlockedBookKey(
      'COALESCE((SELECT sb.book_key FROM $_srcAlias.srt_books AS sb '
      'WHERE sb.uid = s.progress_key), s.progress_key)',
    );
    await _target.write(
      BackupMergeTable.audiobookProgress,
      'INSERT INTO audiobook_progress (progress_key, position_ms, position_at) '
      'SELECT s.progress_key, s.position_ms, ${_landedStamp('s.position_at')} '
      'FROM $_srcAlias.audiobook_progress AS s '
      'WHERE NOT EXISTS (SELECT 1 FROM audiobook_progress AS t '
      'WHERE t.progress_key = s.progress_key) '
      'AND ${guard.sql}',
      args: <Object?>[guard.excluded],
    );
  }

  /// 有声书逐本播放设置（`audiobook_playback_settings`）是设备设置：与偏好表同一律，
  /// 平时不合并；只有同机换包名的迁移（[_adoptSourcePreferences]）补本机没有的行
  /// （v182 时这些是偏好键，走的正是 [_adoptMissingPreferences] 的 insert-if-absent）。
  Future<void> _adoptMissingAudiobookPlaybackSettings() => _insertMissing(
    BackupMergeTable.audiobookPlaybackSettings,
    'progress_key',
  );

  /// 用户给书改的名字（BUG-1488）。
  ///
  /// 改名不写 `epub_books.title`（那一列派生主键 `bookKey`，改列 = 换身份），而是
  /// 往 `preferences` 写一行 `…override_title://fushi://book/<bookKey>` 覆盖。
  /// 于是它撞上了本引擎「preferences 是设备设置 → 不合并」的默认律：母设备改过名
  /// 的书合并到子设备后，子设备显示的仍是导入时的原始书名。它和有声书播放位置
  /// 一样是**内容**（跟着书走，不是这台设备的偏好），必须合并。
  ///
  /// 裁决 last-write-wins（BUG-1502），与 [_mergeReaderPositions] /
  /// [_mergeRevealedImages] 同形：insert-missing + update-strictly-newer 两条语句。
  /// 比较键是 v84 新增的 `preferences.updated_at`。
  ///
  /// 平局（`>` 不成立）保留本机。旧备份的行经 merge 前的 schema 迁移拿到
  /// `updated_at = 0`（备份库先被开一次升到当前 schema，见
  /// `BackupRestoreService.mergeRestoreBackup` 的第 2 步），于是与本机存量行平局 →
  /// 行为逐字等于本轮之前的 insert-if-absent，零回归；而任一侧真正改过一次名
  /// （戳 > 0）之后立刻胜出，母设备的第二次改名终于能并进来。
  Future<void> _mergeOverrideTitlePrefs() async {
    await _target.write(
      BackupMergeTable.preferences,
      'INSERT INTO preferences ("key", "value", "updated_at") '
      'SELECT s."key", s."value", ${_landedStamp('s."updated_at"')} '
      'FROM $_srcAlias.preferences AS s '
      "WHERE instr(s.\"key\", '$kOverrideTitleKeyMarker') > 0 "
      'AND NOT EXISTS (SELECT 1 FROM preferences AS t WHERE t."key" = s."key")',
    );
    if (_fillMissingOnly) return;
    await _target.write(
      BackupMergeTable.preferences,
      'UPDATE preferences SET '
      '"value" = (SELECT s."value" FROM $_srcAlias.preferences AS s '
      'WHERE s."key" = preferences."key"), '
      '"updated_at" = (SELECT ${_landedStamp('s."updated_at"')} '
      'FROM $_srcAlias.preferences AS s '
      'WHERE s."key" = preferences."key") '
      "WHERE instr(preferences.\"key\", '$kOverrideTitleKeyMarker') > 0 "
      'AND EXISTS (SELECT 1 FROM $_srcAlias.preferences AS s '
      'WHERE s."key" = preferences."key" '
      'AND ${_srcStampNewer('s."updated_at"', 'preferences."updated_at"')})',
    );
  }

  /// The audio-source registry prefs are CONTENT config, not device settings:
  /// the local-audio `.db` files they reference DO travel in the backup (packed
  /// under `localAudio/` and copied by [BackupRestoreService.mergeRestoreBackup]),
  /// so their config must travel too — otherwise the restored files are orphaned
  /// and "音频来源" is silently lost on a merge (the pref-non-merge default
  /// dropped them).
  ///
  /// * Device has none / an empty list (a fresh app writes an empty `[]`
  ///   placeholder, so a bare NOT-EXISTS on the key is not enough): adopt the
  ///   backup's raw value verbatim (typed prefix preserved).
  /// * Device has its own list: keep every local entry as-is (order = priority,
  ///   never clobbered) and APPEND only the backup's FILE-BACKED local-audio
  ///   entries this device does not have yet (see [_unionLocalAudioEntries]).
  ///   Before this union the whole backup list was skipped as soon as the device
  ///   had any entry (e.g. the always-present `fushiRemote` row once the user
  ///   touched audio settings), so merging the recommended pack copied its
  ///   `local_audio_*.db` files yet never registered them — the pack's
  ///   pronunciation audio silently never worked.
  ///
  /// The paths need no re-homing here: a format-2 blob stores logical paths
  /// (`fushi-root://support/local_audio/<name>`, resolved on this device), and
  /// a format-1 (v182) blob was converted by the single v182 → v183 rule when
  /// it was migrated (`_migrateBackupBlob` → `V182LocalAudioCopies`), before
  /// this merge reads it.
  Future<void> _mergeAudioSourcePrefs() async {
    for (final String key in _audioSourcePrefKeys) {
      final String? src = await _readPrefValue(key, isSrc: true);
      if (_isEmptyListPref(src)) continue; // backup carries no audio sources
      final String? local = await _readPrefValue(key, isSrc: false);
      final String? next = _isEmptyListPref(local)
          ? src
          : _unionLocalAudioEntries(
              local: local!,
              src: src!,
              onlyLocalAudioKind: key == 'audio_source_configs',
            );
      if (next == null || next == local) continue;
      await _target.write(
        BackupMergeTable.preferences,
        'INSERT OR REPLACE INTO preferences ("key", "value") VALUES (?, ?)',
        args: <Object?>[key, next],
      );
    }
  }

  /// Internal local-audio copies are named `local_audio_<digits>.db`
  /// ([kLocalAudioCopyDbName]) and land in the library directory with the SAME
  /// name on every device, so the filename is their identity across machines
  /// (timestamp + pid naming makes two different files with one name
  /// practically impossible).
  static final RegExp _internalLocalAudioName = kLocalAudioCopyDbName;

  /// Identity of a local-audio registry entry's [path]: the filename for an
  /// internal copy (paths differ per device, the name does not), the full path
  /// for an external reference. Null when there is no usable path.
  static String? _localAudioIdentity(Object? path) {
    if (path is! String || path.isEmpty) return null;
    final String name = path.replaceAll(r'\', '/').split('/').last;
    return _internalLocalAudioName.hasMatch(name) ? name : path;
  }

  /// Appends to the device's [local] list (a PrefCodec-tagged JSON list) every
  /// entry of the backup's [src] list that points at a local-audio DB the
  /// device does not already register. [onlyLocalAudioKind] restricts the
  /// typed `audio_source_configs` union to `kind: localAudio` rows — remote /
  /// built-in sources are this device's own settings and are never imported by
  /// a merge. Entries without a path are skipped (nothing to point at). Returns
  /// [local] unchanged when nothing is added or either value is unparsable
  /// (never clobber local with a guess).
  static String _unionLocalAudioEntries({
    required String local,
    required String src,
    required bool onlyLocalAudioKind,
  }) {
    final ({String tag, String body}) localSplit = splitPrefTag(local);
    try {
      final Object? localDecoded = jsonDecode(localSplit.body);
      final Object? srcDecoded = jsonDecode(splitPrefTag(src).body);
      if (localDecoded is! List || srcDecoded is! List) return local;
      bool isLocalAudio(Object? e) =>
          !onlyLocalAudioKind ||
          (e is Map && e['kind'] == AudioSourceKind.localAudio.wireName);
      final Set<String> have = <String>{
        for (final Object? e in localDecoded)
          if (e is Map && isLocalAudio(e)) ?_localAudioIdentity(e['path']),
      };
      final List<Object?> added = <Object?>[];
      for (final Object? e in srcDecoded) {
        if (e is! Map || !isLocalAudio(e)) continue;
        final String? id = _localAudioIdentity(e['path']);
        if (id == null || !have.add(id)) continue;
        added.add(e);
      }
      if (added.isEmpty) return local;
      return joinPrefTag(
        localSplit.tag,
        jsonEncode(<Object?>[...localDecoded, ...added]),
      );
    } on FormatException {
      return local;
    }
  }

  /// Reads an arbitrary preference [key] value from the target ([isSrc] false)
  /// or the ATTACHed src ([isSrc] true); null when the row is absent.
  Future<String?> _readPrefValue(String key, {required bool isSrc}) async {
    final String table = isSrc ? '$_srcAlias.preferences' : 'preferences';
    final rows = await _target
        .select(
          'SELECT "value" FROM $table WHERE "key" = ?',
          variables: <Variable<Object>>[Variable<String>(key)],
        )
        .get();
    if (rows.isEmpty) return null;
    return rows.first.data['value'] as String?;
  }

  /// Whether a typed list-pref value is absent or an empty list. Tolerates the
  /// typed prefix (`s:`/`j:`) by parsing from the first `[`; a value we cannot
  /// parse as a non-empty list counts as empty (never worth clobbering with).
  static bool _isEmptyListPref(String? raw) {
    if (raw == null || raw.isEmpty) return true;
    final int i = raw.indexOf('[');
    if (i < 0) return true;
    try {
      final dynamic decoded = jsonDecode(raw.substring(i));
      return decoded is! List || decoded.isEmpty;
    } catch (_) {
      return true;
    }
  }
}

/// 备份库视图上物化出来的清单类种类清单（[BackupMergeEngine._materializeSourceManifests]）。
/// 备份清单里的游戏端点 → 本机游戏：备份侧跨端身份先在备份库的索引上解回备份的
/// `galgames.id`，再经 [BackupMergeEngine._gameMapTable] 的映射（[GameIdentityIndex]
/// 对号 + 本次新插入的游戏）换成本机游戏，最后写成本机游戏的跨端身份交给同步落地函数。
/// 与游戏行、会话、学习段等全部游戏数据同一张映射。对不上号的端点整条丢掉（宁缺毋错）。
final class _GameRemap {
  _GameRemap(this._src, this._dst, this._srcToDst);

  final GameIdentityIndex _src;
  final GameIdentityIndex _dst;
  final Map<String, String> _srcToDst;

  ({String key, List<String> aliases})? _remap(Iterable<String> keys) {
    final String? srcId = _src.resolve(keys).matchedId;
    final String? dstId = srcId == null ? null : _srcToDst[srcId];
    return dstId == null ? null : _dst.wireIdentity(dstId);
  }

  TagManifest tags(TagManifest m) => TagManifest(
    tags: m.tags,
    lockCredential: m.lockCredential,
    entries: <TagManifestEntry>[
      for (final TagManifestEntry e in m.entries)
        if (e.kind != TagHostKind.game.dbValue)
          e
        else if (_remap(e.allKeys)
            case final ({String key, List<String> aliases}) id)
          TagManifestEntry(
            kind: e.kind,
            key: id.key,
            aliases: id.aliases,
            addedAt: e.addedAt,
            tombstones: e.tombstones,
            privacy: e.privacy,
            nsfw: e.nsfw,
            locked: e.locked,
          ),
    ],
  );

  MediaLinkManifest mediaLinks(MediaLinkManifest m) => MediaLinkManifest(
    links: <MediaLinkManifestEntry>[
      for (final MediaLinkManifestEntry e in m.links)
        if ((_endpoint(e.from), _endpoint(e.to)) case (
          final MediaLinkWireEndpoint from,
          final MediaLinkWireEndpoint to,
        ))
          e.withEndpoints(from: from, to: to),
    ],
  );

  MediaLinkWireEndpoint? _endpoint(MediaLinkWireEndpoint e) {
    if (e.kind != MediaLinkKind.game.dbValue) return e;
    final ({String key, List<String> aliases})? id = _remap(e.allKeys);
    return id == null
        ? null
        : MediaLinkWireEndpoint(kind: e.kind, key: id.key, aliases: id.aliases);
  }
}

final class _SourceManifests {
  const _SourceManifests(this.manifests, this.carry, this.games);

  final Map<SyncKindId, CanonicalJsonManifest> manifests;

  /// 备份库的游戏身份索引：把清单里备份侧的游戏跨端身份解回备份的 `galgames.id`
  /// （[_GameRemap]）。
  final GameIdentityIndex games;

  /// 备份里每个合集（自然键）的创建时刻与封面借用：同步清单不带这两样，备份新建合集
  /// 时随行带过来。封面借用的条目键已换成跨端身份（epub 是 wire 书键）。
  final Map<(String, String), _CollectionCarry> carry;
}

final class _CollectionCarry {
  const _CollectionCarry({
    required this.createdAt,
    required this.coverMediaType,
    required this.coverWireKey,
    required this.coverVerbatim,
  });

  final int createdAt;

  /// `cover_source` 是 `<mediaType>|<entryKey>` 借用形时的种类与跨端条目键。
  final String? coverMediaType;
  final String? coverWireKey;

  /// 不是借用形的 `cover_source`（自有封面路径 / NULL），原样带。
  final String? coverVerbatim;
}

/// 同步种类登记表里一个种类在备份合并导入里怎么落（架构重构 B7）。
///
/// 每个 [SyncKindId] 都必须在 [backupMergeCoverageOf] 里有一个结论（穷尽 switch：新增
/// 种类不表态就编不过）。[BackupMergeViaKernel] 的种类由 [BackupMergeEngine] 自动在备份
/// 库视图上物化清单、经同步内核落地——新增一个清单类种类，登记进来就参与备份合并。
sealed class BackupMergeCoverage {
  const BackupMergeCoverage();
}

/// 与在线同步同一个清单内核落地（[ManifestKind]）。
final class BackupMergeViaKernel extends BackupMergeCoverage {
  const BackupMergeViaKernel();
}

/// 备份合并自己的关系型步骤：内容行只增并集、统计 MAX 并集、进度 LWW 等。判据与同步
/// 侧共用（时间戳纪律 [syncStampNewerSql]、[AggregateMergeService]、[settingsToAdopt]），
/// 输入是 ATTACH 的另一份库。[step] 写明是哪一步。
///
/// [kernelPending]：这个种类在同步侧已经有内核（寄存器 / 聚合合并），备份这一步本该
/// 迁过去、还没迁——写登记了的 BUG 号（`BUG-<n>`）。有内核的种类不许无条件自写 SQL：
/// 要么走内核，要么带着跟踪号（`backup_merge_kernel_test.dart` 守）。
final class BackupMergeOwnStep extends BackupMergeCoverage {
  const BackupMergeOwnStep(this.step, {this.kernelPending});

  final String step;
  final String? kernelPending;
}

/// 不进备份合并。[reason] 写明为什么。
final class BackupMergeExcluded extends BackupMergeCoverage {
  const BackupMergeExcluded(this.reason);

  final String reason;
}

/// [id] 在备份合并导入里的落法（见 [BackupMergeCoverage]）。
BackupMergeCoverage backupMergeCoverageOf(SyncKindId id) => switch (id) {
  SyncKindId.rootSpillPrune => const BackupMergeExcluded(
    'housekeeping of a sync root; a backup has no sync root',
  ),
  SyncKindId.serviceConfig => const BackupMergeExcluded(
    'handed down by an interconnect host; not user content',
  ),
  SyncKindId.sourceShare => const BackupMergeExcluded(
    'served live by an interconnect host; nothing stored to merge',
  ),
  SyncKindId.bookRecovery => const BackupMergeExcluded(
    're-downloads books this device lost from a sync peer; the backup '
    'carries the book rows and files themselves (bookContent)',
  ),
  SyncKindId.bookContent => const BackupMergeOwnStep(
    'push-only union of epub_books / srt_books (+ carried files)',
  ),
  SyncKindId.bookProgress => const BackupMergeOwnStep(
    'reader_positions through ReaderProgressStore.commitAll (the same '
    'verdict and landing as online sync, BUG-5655); bookmarks union '
    '(aggregate family, still own SQL)',
    kernelPending: 'BUG-5721',
  ),
  SyncKindId.mangaChapterProgress => const BackupMergeOwnStep(
    'manga_chapter_states through MangaProgressStore.adoptBackupStates '
    '(per-shape owner verdict and landing broadcast, BUG-5841)',
    kernelPending: 'BUG-5721',
  ),
  SyncKindId.dictionaries => const BackupMergeOwnStep(
    'push-only union of dictionary_metadata (+ carried files)',
  ),
  SyncKindId.localAudio => const BackupMergeOwnStep(
    'local-audio registry prefs union (_mergeAudioSourcePrefs)',
  ),
  SyncKindId.fonts => const BackupMergeOwnStep(
    'font files travel in the backup tree, copied if absent',
  ),
  SyncKindId.audiobookFiles => const BackupMergeOwnStep(
    'push-only union of audiobooks / audio_cues (+ carried files)',
  ),
  SyncKindId.videoFiles => const BackupMergeOwnStep(
    'push-only union of reachable video_books (+ carried files)',
  ),
  SyncKindId.videoProgress => const BackupMergeOwnStep(
    'video_progress position / completed LWW (_mergeVideoProgress)',
    kernelPending: 'BUG-5721',
  ),
  SyncKindId.audiobookProgress => const BackupMergeOwnStep(
    'audiobook_progress union (_mergeAudiobookProgress)',
    kernelPending: 'BUG-5721',
  ),
  SyncKindId.aggregate => const BackupMergeOwnStep(
    'statistics MAX-union, study segments LWW, favorites dedupe-union — '
    'the relational projection of AggregateMergeService',
    kernelPending: 'BUG-5721',
  ),
  SyncKindId.settings => const BackupMergeOwnStep(
    'portable settings through settingsToAdopt / applyAdoptedSettings '
    '(opt-in: mergePortableSettings)',
  ),
  SyncKindId.onlineLibrary => const BackupMergeExcluded(
    'online-source entries are book / video rows; they travel with '
    'bookContent / videoFiles',
  ),
  SyncKindId.collections => const BackupMergeViaKernel(),
  SyncKindId.tags => const BackupMergeViaKernel(),
  SyncKindId.mediaLinks => const BackupMergeViaKernel(),
  SyncKindId.bookFinishMarks => const BackupMergeExcluded(
    'the mark pair (completed_at + completed_stamp_at) lives on epub_books, '
    'which bookContent copies row-wise for books this device lacks; books '
    'both sides already have keep their local mark (the kernel lands into '
    'epub_books, the direct-write table bookContent owns)',
  ),
  SyncKindId.noticeStates => const BackupMergeExcluded(
    'device-local tables on both sides (sync_baselines ledger, '
    'update_feed_entries projection): neither travels in a backup',
  ),
  SyncKindId.videoArchiveMarks => const BackupMergeExcluded(
    'archived_at travels row-wise with the video_books rows this device lacks '
    '(videoFiles); the sync ledger is a device-local preference that never '
    'leaves the device in a backup, and the marks come back from sync peers',
  ),
  SyncKindId.videoMetadata => const BackupMergeOwnStep(
    'scrape metadata rides on the video_books rows',
  ),
  SyncKindId.deletionTombstones => const BackupMergeOwnStep(
    "this device's book_tombstones gate every content insert; a backup's "
    'own tombstones are not imported (no causal baseline)',
  ),
  SyncKindId.pendingMines => const BackupMergeExcluded(
    'device-local queue (mergeSkippedDeviceLocalTableNames)',
  ),
};

/// 值是**本库**自增 id 的偏好键：接管源库偏好（同机换包名迁移）时不能照搬——
/// profiles 按名字合并、id 重新分配，源库的 id 在本库指向的是别的配置。
/// 整份恢复不受影响（那时 profiles 表与这些键来自同一个库，彼此一致）。
List<String> mergeSkippedLocalIdPrefKeys() => List<String>.unmodifiable(
  const <String>[kProfileFallbackIdPrefKey, kWorkProfileSessionPrefKey],
);

/// Tables that a merge import must never copy from its attached backup DB.
///
/// [BackupMergeEngine.merge] is an explicit allowlist of content operations;
/// this catalog makes the negative contract reviewable and lets tests guard a
/// future generic-table merge from accidentally admitting device-bound work.
List<String> mergeSkippedDeviceLocalTableNames() =>
    List<String>.unmodifiable(const <String>[
      'fushi_paired_peers',
      'sync_baselines',
      'manga_extension_stores',
      'manga_extensions',
      'manga_online_sources',
      'manga_source_preferences',
      'manga_trusted_signers',
      'video_download_jobs',
      'video_download_job_files',
      'video_download_job_subtitles',
      'video_download_subscriptions',
      'video_download_subscription_items',
      'web_mine_queue',
      // v95：ffprobe 规格探测缓存。键是本机绝对路径、内容是本机文件的实测结果，
      // 换台设备既命不中也可能与对端的同名文件规格不同——必须现探，不能合并进来。
      'video_file_specs',
      // v101：统一更新提醒的事件流。「这台设备还没告诉过用户」是本机状态——
      // 对端已读的条目在本机同样该提醒一次，合并进来只会让本机漏提醒。
      'update_feed_entries',
      // v103：漫画下载队列。任务指向的是本机磁盘上的章目录（半成品），另一台
      // 设备既没有那份目录也不该替它续跑，合并进来只会造一堆永远跑不完的任务。
      'manga_download_jobs',
      // v116：设备端待发制卡队列。载荷文件只在本机 <support>/pending_mine_queue/，
      // 补发目标也是本机配置的后端——合并进来只会造出没有载荷、发不出去的空行。
      'pending_mine_queue',
      // v124：AI 整理记录，设备本地。
      'library_organize_runs',
      'library_organize_changes',
      // v136：AI 助手对话与操作记录，设备本地，见 2026-10-26 设计稿 §5.3。
      'ai_agent_sessions',
      'ai_agent_actions',
      // v128：内置浏览器标签页会话 / 最近关闭 / 下载记录，设备本地（会话与最近关闭
      // 描述这台设备开着什么；下载记录指向本机磁盘上的文件）。
      'web_browser_session_tabs',
      'web_browser_closed_tabs',
      'web_browser_downloads',
      // v130 音乐曲库目录：本机重扫产物（绝对路径），设备本地。音乐用户数据走
      // [BackupMergeEngine._mergeMusicUserData]。
      'music_track_credits',
      'music_tracks',
      'music_albums',
      'music_artists',
      'music_disc_sources',
      // v131：OP / ED 声纹比对缓存——本机文件的实测结果，必须本机重算。
      'video_theme_song_spans',
      // v163：作品图谱 AI 裁决缓存——本机配的模型给的结论，设备本地。
      'media_link_ai_verdicts',
      // v165：视频内容指纹——本机文件算出来的，必须本机重算。
      'video_content_fingerprints',
      // v172：本地 MV 自动匹配缓存——本机文件算出来的，必须本机重算。
      'music_video_prints',
      'music_video_match_files',
      'music_video_match_checks',
      // v185：自动导入歌单的列表文件指纹——本机那份文件的事实，设备本地。
      'music_playlist_file_imports',
      // v135：游戏 VNDB 配音表缓存——本机取得的缓存，按需重取。
      'game_voice_casts',
      // v133：音乐刮削三表（键含本机路径派生的 track_uid），设备本地。
      'music_scrape_meta',
      'music_metadata_raw_snapshots',
      'music_locked_fields',
      // v145：曲目 uid 别名（本机曲库合并重复行的记录），设备本地。
      'music_track_uid_aliases',
      // v137：字幕书与远端音频的绑定。服务器配置 id 只在本机设置里有意义，合并进来
      // 只会造出指向不存在服务器的绑定。
      'remote_audio_bindings',
      // v194：书架条目与媒体服务器条目的归属。账号只在本机登录着，对齐基线也只描述本机
      // 这份位置；位置本身另有自己的合并规则。
      'media_server_book_links',
      // v187：互联 host 的 progress-only 记录——client 重建，合并进来会给本机种下别处
      // host 替别的 client 记的进度。
      'progress_only_books',
      'progress_only_positions',
      'progress_only_manga_series',
      'progress_only_manga_chapters',
      // v153：服务器托管词典的本机目录。键含本机配对的 hostId（老配对是本机记的服务器
      // 地址），目录列由本机刷新建立；顺序 / 开关随配置快照走，不靠备份合并。
      'remote_dictionary_metadata',
    ]);

/// Read-only summary of what a backup MERGE import would change on this device
/// (TODO-1195 part B), shown in the import confirm dialog. Produced by
/// [BackupMergeEngine.preview]; counts only the user-meaningful deltas.
class BackupMergePreview {
  const BackupMergePreview({
    required this.newEpubBooks,
    required this.newVideoBooks,
    required this.newAudiobooks,
    required this.updatedReaderPositions,
  });

  /// EPUB books present in the backup but not on this device (and not
  /// tombstoned), that the merge would add.
  final int newEpubBooks;

  /// Video books the merge would add.
  final int newVideoBooks;

  /// Audiobooks the merge would add (their EPUB shell is counted in
  /// [newEpubBooks]; this is the audio-alignment rows).
  final int newAudiobooks;

  /// Reading positions the merge would insert or advance (LWW).
  final int updatedReaderPositions;

  /// Total books that would newly appear on the shelf (EPUB + video).
  int get newBooks => newEpubBooks + newVideoBooks;
}

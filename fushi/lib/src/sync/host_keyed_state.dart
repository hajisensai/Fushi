/// 按 host 记账的状态的**单一登记源**与键归并（批 3 B5）。
///
/// 本机凡是以 host 身份（`HostIdentity.key` / `HostIdentity.baselineTag`，即
/// `InterconnectSyncBackend.connectedHostIdentity` 那个值）作键落库的状态，都在
/// [kHostKeyedStates] 里登记一项。app 启动时（`SyncRepository.settleHostKeys`）与
/// 配对列表每次写入时，`SyncRepository` 按 [hostKeyMerges] 算出的归并（别名 → 规范键、前任键 → 现键、
/// 凭据作用域基线槽 → hostId 槽）在同一主库事务里逐项执行 [mergeHostKeyedState]，
/// 同一事务里把复习库那一半记成持久待办（[kHostKeyAfterCommitPendingPrefKey]），提交后由
/// [runPendingHostKeyAfterCommit] 交给复习库、做完才摘掉：
/// 升级前就按旧口径（每条地址各自的伪 id）落库的键、学到 / 认领到真实 hostId 时换掉的
/// 键都并进规范键，读侧只认规范键，不留读时归一的第二套口径。不自造 id。
///
/// 写入方一侧：按 host 读改写一律经 `SyncRepository.updateHostKeyedState`
/// （`host_keyed_scope.dart`）——在库事务里（与归并互斥）把会话开头拿到的键按现读的
/// 配对账本规范化，host 已不在就放弃；存储按 host 新建条目的 API 只收 `HostKeyedScope`。
/// 同步基线另由会话 pin（`InterconnectSyncBackend.checkHostPin`）作废换了作用域的在途写，
/// 前任基线槽每次归并都列出。
///
/// 守卫 `fushi/test/sync/host_keyed_state_registry_guard_test.dart`：用到 host 身份键的
/// 每个文件都要在那张表里写明它碰的是哪几项状态（或「不落库」），状态名必须在这里登记；
/// 新增一类按 host 记账的状态没登记 → 守卫红。
///
/// 本文件是叶子（只依赖 fushi_core / fushi_engine 与几个纯编解码文件）：
/// `sync_repository.dart` import 它，闭包里不许长出 app 上层。
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:fushi/src/profile/remote_dictionary_profile_meta.dart'
    show remoteDictionaryHostIdOfProfileKey, remoteDictionaryProfileKey;
import 'package:fushi/src/sync/hidden_remote_book.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart';
import 'package:fushi/src/sync/remote_library_source.dart'
    show kInterconnectRemoteLibrarySourceId;
import 'package:fushi/src/sync/source_share_ledger.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/profile/profile_document.dart'
    show kProfileSettingCategoryRemoteDictionaryMeta;
import 'package:fushi_engine/srs/sync2/srs_host_directory.dart'
    show srsInterconnectLocationIds;
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart' show remoteScopedKey;

/// 一项按 host 记账的状态怎么跟着键归并走。
enum HostKeyedStateHandling {
  /// 与配对列表同库，[HostKeyedState.merge] 在归并事务里搬键。
  merged,

  /// 不落库 / 只是缓存（进程内可达性、回执、封面缓存命名空间……）：键变了只是重新
  /// 探测 / 重新下载，没有要搬的。
  transient,

  /// 独立存储，配对列表的归并事务提交后按同一批键归并。
  afterCommit,
}

/// [kHostKeyedStates] 的一项。
final class HostKeyedState {
  const HostKeyedState.merged(
    this.name, {
    required Future<void> Function(FushiDatabase db, HostKeyMerge merge)
    this.merge,
  }) : handling = HostKeyedStateHandling.merged,
       afterCommit = null,
       note = null;

  const HostKeyedState.transient(this.name, {required String this.note})
    : handling = HostKeyedStateHandling.transient,
      merge = null,
      afterCommit = null;

  const HostKeyedState.afterCommit(
    this.name, {
    required Future<bool> Function(FushiDatabase, Map<String, String>)
    this.afterCommit,
  }) : handling = HostKeyedStateHandling.afterCommit,
       merge = null,
       note = null;

  /// 守卫表里引用的名字。
  final String name;

  final HostKeyedStateHandling handling;

  /// [HostKeyedStateHandling.merged] 的搬键实现（在调用方的库事务里跑，不自开事务）。
  final Future<void> Function(FushiDatabase db, HostKeyMerge merge)? merge;

  /// [HostKeyedStateHandling.afterCommit] 的执行器：收「旧 host 键 → 新 host 键」的
  /// 完整映射（多次归并已复合好，见 [kHostKeyAfterCommitPendingPrefKey]）。返回 true =
  /// 这批已在独立存储里做完；返回 false = 本进程没装配执行方（辅助进程、测试的内存库），
  /// 待办原样留着等装配了执行方的进程消费。执行失败直接抛，待办同样留着。
  final Future<bool> Function(FushiDatabase, Map<String, String>)? afterCommit;

  /// transient 的理由。
  final String? note;
}

/// 偏好 `hidden_remote_books`（「仅从本机移除」的远端书，`PreferencesRepository`
/// 缓存读它）。
const String kHiddenRemoteBooksPrefKey = 'hidden_remote_books';

/// 偏好 `srs_sync2_disabled_locations`（复习同步 v2 里这台设备关掉的位置，JSON 字符串
/// 数组，元素是位置身份；`PreferencesRepository.srsDisabledLocationsKey`）。
const String kSrsDisabledLocationsPrefKey = 'srs_sync2_disabled_locations';

/// 偏好 `srs_sync2_location_keys`（复习同步 v2 各位置的端到端加密密钥，JSON：位置身份 →
/// 密钥；`PreferencesRepository.srsLocationKeysKey`）。
const String kSrsLocationKeysPrefKey = 'srs_sync2_location_keys';

/// 全部按 host 记账的状态。新增一类就在这里加一项，并在守卫表里登记写它的文件。
const List<HostKeyedState> kHostKeyedStates = <HostKeyedState>[
  HostKeyedState.merged(
    'remoteDictionaryCatalog',
    merge: _mergeRemoteDictionaryMetadata,
  ),
  HostKeyedState.merged(
    'profileRemoteDictionaryMeta',
    merge: _mergeProfileRemoteDictionaryKeys,
  ),
  HostKeyedState.merged('syncBaselineSlots', merge: _mergeSyncBaselineSlots),
  HostKeyedState.merged('sourceShareLedger', merge: _mergeSourceShareLedger),
  HostKeyedState.merged('hiddenRemoteBooks', merge: _mergeHiddenRemoteBooks),
  HostKeyedState.merged('audiobookRevisions', merge: _mergeAudiobookRevisions),
  HostKeyedState.merged('srsLocationPrefs', merge: _mergeSrsLocationPrefs),
  HostKeyedState.afterCommit(
    'srsSyncDirectory',
    afterCommit: _renameSrsDirectories,
  ),
  HostKeyedState.transient(
    'sessionIdentity',
    note: '会话身份、基线作用域 pin、查词回执 / 可达性、词典目录刷新节流：进程内，每次按规范键现算。',
  ),
  HostKeyedState.transient(
    'videoRemoteCoverCache',
    note: '视频遥控封面磁盘缓存的命名空间：键变了只是重新下载封面。',
  ),
];

/// 复习库的持有者随数据库会话更换；不同入口临时构造的 SyncRepository 用同一个写口。
/// 只在主进程装配，测试的内存主库不必为此打开原生复习库。
typedef SrsDirectoryRenamer =
    Future<void> Function(Map<String, String> locations);

final Expando<SrsDirectoryRenamer> _renamers = Expando<SrsDirectoryRenamer>();

void bindSrsDirectoryRenamer(FushiDatabase db, SrsDirectoryRenamer rename) {
  _renamers[db] = rename;
}

/// 没装配改名器 = 这个进程不负责复习库（辅助进程 / 内存库）：返回 false，待办留给主进程。
Future<bool> _renameSrsDirectories(
  FushiDatabase db,
  Map<String, String> keyRenames,
) async {
  final SrsDirectoryRenamer? rename = _renamers[db];
  if (rename == null) return false;
  final Map<String, String> locations = <String, String>{};
  for (final MapEntry<String, String> e in keyRenames.entries) {
    final List<String> from = srsInterconnectLocationIds(e.key);
    final List<String> into = srsInterconnectLocationIds(e.value);
    for (int i = 0; i < from.length; i++) {
      locations[from[i]] = into[i];
    }
  }
  if (locations.isNotEmpty) await rename(locations);
  return true;
}

/// 偏好 `host_key_after_commit_pending`：主库已提交、独立存储（[HostKeyedStateHandling.afterCommit]）
/// 还没跟上的键归并待办。JSON：状态名 → { 旧 host 键 → 新 host 键 }。
///
/// 与配对列表、主库里的搬键写在**同一个事务**里（[mergeHostKeyedState]），所以「主库换了键、
/// 独立存储还在旧键下」这件事本身是持久化的：提交后的执行（[runPendingHostKeyAfterCommit]）
/// 失败、或本进程根本没有执行方，待办都留着，下一次写口 / 启动时重放，不靠配对行上的
/// 标记反推（那只覆盖得到地址别名，前任 hostId、凭据作用域槽这类归并推不回来）。
const String kHostKeyAfterCommitPendingPrefKey =
    'host_key_after_commit_pending';

/// 把 [incoming] 复合进 [pending]：已有 a→b、新来 b→c 时 a 直接指向 c；自指的项丢掉。
Map<String, String> composeHostKeyRenames(
  Map<String, String> pending,
  Map<String, String> incoming,
) {
  final Map<String, String> out = <String, String>{
    for (final MapEntry<String, String> e in pending.entries)
      e.key: incoming[e.value] ?? e.value,
    ...incoming,
  };
  out.removeWhere((String from, String into) => from == into);
  return out;
}

Future<Map<String, Map<String, String>>> _readAfterCommitPending(
  FushiDatabase db,
) async {
  final Map<String, Object?>? raw = _decodeObject(
    await db.getPrefTyped<String>(kHostKeyAfterCommitPendingPrefKey, ''),
  );
  if (raw == null) {
    // 待办本身是本机自己写的；读不出来说明库损坏，不能当作「没有待办」静默清空。
    throw const FormatException(
      'host_key_after_commit_pending is not a JSON object',
    );
  }
  return <String, Map<String, String>>{
    for (final MapEntry<String, Object?> e in raw.entries)
      if (e.value is Map)
        e.key: <String, String>{
          for (final MapEntry<Object?, Object?> r
              in (e.value! as Map<Object?, Object?>).entries)
            if (r.key is String && r.value is String)
              r.key! as String: r.value! as String,
        },
  };
}

Future<void> _writeAfterCommitPending(
  FushiDatabase db,
  Map<String, Map<String, String>> pending,
) async {
  pending.removeWhere((String _, Map<String, String> m) => m.isEmpty);
  await db.setPrefTyped<String>(
    kHostKeyAfterCommitPendingPrefKey,
    pending.isEmpty ? '' : jsonEncode(pending),
  );
}

/// 每个库一条串行链：同一库上的两次重放不并发执行同一批改名，A→B、B→C 也不会颠倒。
final Expando<Future<void>> _afterCommitTails = Expando<Future<void>>();

/// 把主库里登记的提交后待办交给各独立存储执行；做完的那几项（按值比对，期间又追加 / 复合
/// 过的不动）在一个新事务里摘掉。没有执行方的状态原样留着。某个执行方抛错时其余状态照常
/// 尝试，最后把第一个错误抛给调用方（待办都还在）。
///
/// 由配对写口提交后、启动归并（[SyncRepository.settleHostKeys]）调用；不能在主库事务里调用。
Future<void> runPendingHostKeyAfterCommit(FushiDatabase db) {
  final Future<void> previous = _afterCommitTails[db] ?? Future<void>.value();
  final Future<void> run = previous
      .catchError((Object _) {})
      .then((_) => _runPendingHostKeyAfterCommit(db));
  _afterCommitTails[db] = run;
  return run;
}

Future<void> _runPendingHostKeyAfterCommit(FushiDatabase db) async {
  final Map<String, Map<String, String>> pending =
      await _readAfterCommitPending(db);
  if (pending.isEmpty) return;
  Object? firstError;
  StackTrace? firstStack;
  final Map<String, Map<String, String>> done = <String, Map<String, String>>{};
  for (final HostKeyedState state in kHostKeyedStates) {
    final Map<String, String>? renames = pending[state.name];
    if (renames == null || renames.isEmpty || state.afterCommit == null) {
      continue;
    }
    try {
      if (await state.afterCommit!(db, renames)) done[state.name] = renames;
    } catch (e, stack) {
      firstError ??= e;
      firstStack ??= stack;
    }
  }
  if (done.isNotEmpty) {
    await db.transaction<void>(() async {
      final Map<String, Map<String, String>> now =
          await _readAfterCommitPending(db);
      for (final MapEntry<String, Map<String, String>> d in done.entries) {
        final Map<String, String>? left = now[d.key];
        if (left == null) continue;
        d.value.forEach((String from, String into) {
          if (left[from] == into) left.remove(from);
        });
      }
      await _writeAfterCommitPending(db, now);
    });
  }
  if (firstError != null) {
    Error.throwWithStackTrace(firstError, firstStack!);
  }
}

/// 把 [merges] 逐项、逐个登记状态执行完。必须在调用方的库事务里调用（见库注释）；
/// 任何一步抛错整个事务回滚，下次启动 / 写入重来。幂等：旧键名下没有行时是空操作。
Future<void> mergeHostKeyedState(
  FushiDatabase db,
  List<HostKeyMerge> merges,
) async {
  for (final HostKeyMerge merge in merges) {
    for (final HostKeyedState state in kHostKeyedStates) {
      final Future<void> Function(FushiDatabase, HostKeyMerge)? run =
          state.merge;
      if (run != null) await run(db, merge);
    }
  }
  // 独立存储的那一半在提交后做：待办与上面的搬键同一事务落盘。
  final Map<String, String> renames = <String, String>{
    for (final HostKeyMerge merge in merges)
      for (final String from in merge.keys) from: merge.into.key,
  };
  if (renames.isEmpty) return;
  final Map<String, Map<String, String>> pending =
      await _readAfterCommitPending(db);
  for (final HostKeyedState state in kHostKeyedStates) {
    if (state.handling != HostKeyedStateHandling.afterCommit) continue;
    pending[state.name] = composeHostKeyRenames(
      pending[state.name] ?? const <String, String>{},
      renames,
    );
  }
  await _writeAfterCommitPending(db, pending);
}

Future<void> _mergeRemoteDictionaryMetadata(
  FushiDatabase db,
  HostKeyMerge merge,
) async {
  final String to = merge.into.key;
  for (final String from in merge.keys) {
    final Set<String> taken = <String>{
      for (final RemoteDictionaryMetaRow r in await (db.select(
        db.remoteDictionaryMetadata,
      )..where((t) => t.hostId.equals(to))).get())
        r.name,
    };
    if (taken.isNotEmpty) {
      await (db.delete(
        db.remoteDictionaryMetadata,
      )..where((t) => t.hostId.equals(from) & t.name.isIn(taken))).go();
    }
    await (db.update(db.remoteDictionaryMetadata)
          ..where((t) => t.hostId.equals(from)))
        .write(RemoteDictionaryMetadataCompanion(hostId: Value<String>(to)));
  }
}

Future<void> _mergeProfileRemoteDictionaryKeys(
  FushiDatabase db,
  HostKeyMerge merge,
) async {
  final List<ProfileSettingRow> rows =
      await (db.select(db.profileSettings)..where(
            (t) =>
                t.category.equals(kProfileSettingCategoryRemoteDictionaryMeta),
          ))
          .get();
  final Set<String> existing = <String>{
    for (final ProfileSettingRow r in rows) '${r.profileId}\u0000${r.key}',
  };
  for (final ProfileSettingRow r in rows) {
    final String? host = remoteDictionaryHostIdOfProfileKey(r.key);
    if (host == null || !merge.keys.contains(host)) continue;
    final String name = r.key.substring(host.length + 1);
    final String target = remoteDictionaryProfileKey(merge.into.key, name);
    if (!existing.add('${r.profileId}\u0000$target')) {
      // 规范键名下已有这一行（或本轮已从另一个别名搬来）：以它为准。
      await (db.delete(
        db.profileSettings,
      )..where((t) => t.id.equals(r.id))).go();
    } else {
      await (db.update(db.profileSettings)..where((t) => t.id.equals(r.id)))
          .write(ProfileSettingsCompanion(key: Value<String>(target)));
    }
  }
}

Future<void> _mergeSyncBaselineSlots(
  FushiDatabase db,
  HostKeyMerge merge,
) async {
  for (final String tag in merge.baselineTags) {
    final String suffix = '@$tag';
    final Set<String> dimensions = <String>{
      for (final SyncBaselineRow r in await (db.select(
        db.syncBaselines,
      )..where((t) => t.dimension.like('%$suffix'))).get())
        if (r.dimension.endsWith(suffix)) r.dimension,
    };
    for (final String source in dimensions) {
      final String logical = source.substring(0, source.length - suffix.length);
      await moveSyncBaselineRows(
        db,
        source,
        remoteScopedKey(logical, merge.into.baselineTag),
      );
    }
  }
}

/// 账本走它自己的编解码（[SourceShareLedger.mergeKeys]），与来源共享同步读写的是同一套，
/// 不另读原始偏好串。
Future<void> _mergeSourceShareLedger(
  FushiDatabase db,
  HostKeyMerge merge,
) async {
  await SourceShareLedger.mergeKeys(db, from: merge.keys, into: merge.into.key);
}

/// 「仅从本机移除」清单：互联来源的 [HiddenRemoteBook.sourceHost] 从旧键改成规范键；
/// 改完与规范键名下已有的同一本书重复时留先出现的那条。读写与
/// `PreferencesRepository.hiddenRemoteBooks` 同一编码（`setPrefTyped<String>`）。
Future<void> _mergeHiddenRemoteBooks(
  FushiDatabase db,
  HostKeyMerge merge,
) async {
  final String raw = await db.getPrefTyped<String>(
    kHiddenRemoteBooksPrefKey,
    '',
  );
  if (raw.isEmpty) return;
  final List<HiddenRemoteBook> books = decodeHiddenRemoteBooks(raw);
  bool changed = false;
  final Set<String> seen = <String>{};
  final List<HiddenRemoteBook> next = <HiddenRemoteBook>[];
  for (final HiddenRemoteBook b in books) {
    HiddenRemoteBook book = b;
    if (b.sourceId == kInterconnectRemoteLibrarySourceId &&
        merge.keys.contains(b.sourceHost)) {
      changed = true;
      book = HiddenRemoteBook(
        sourceId: b.sourceId,
        remoteId: b.remoteId,
        title: b.title,
        sourceHost: merge.into.key,
        sourceLabel: b.sourceLabel,
        hiddenAt: b.hiddenAt,
      );
    }
    if (seen.add(book.key)) next.add(book);
  }
  if (!changed) return;
  await db.setPrefTyped<String>(
    kHiddenRemoteBooksPrefKey,
    encodeHiddenRemoteBooks(next),
  );
}

/// 互联有声书下载版本记录：来源 `interconnect|<host 键>` 的 host 段从旧键改成规范键。
/// 读写与 `RemoteAudiobookRevisionStore` 同一编码（原始偏好串）。
Future<void> _mergeAudiobookRevisions(
  FushiDatabase db,
  HostKeyMerge merge,
) async {
  final String raw =
      await db.getPref(kInterconnectAudiobookRevisionsPrefKey) ?? '';
  if (raw.isEmpty) return;
  final Map<String, RemoteAudiobookRevisionRecord> records =
      decodeRemoteAudiobookRevisions(raw);
  final Set<String> fromSources = <String>{
    for (final String from in merge.keys)
      '$kInterconnectRemoteLibrarySourceId|$from',
  };
  final String intoSource =
      '$kInterconnectRemoteLibrarySourceId|${merge.into.key}';
  bool changed = false;
  final Map<String, RemoteAudiobookRevisionRecord> next =
      <String, RemoteAudiobookRevisionRecord>{};
  for (final MapEntry<String, RemoteAudiobookRevisionRecord> e
      in records.entries) {
    if (!fromSources.contains(e.value.sourceId)) {
      next[e.key] = e.value;
      continue;
    }
    changed = true;
    next[e.key] = RemoteAudiobookRevisionRecord(
      sourceId: intoSource,
      revision: e.value.revision,
    );
  }
  if (!changed) return;
  await db.setPref(
    kInterconnectAudiobookRevisionsPrefKey,
    encodeRemoteAudiobookRevisions(next),
  );
}

/// 复习同步 v2 按位置身份（`interconnect:<host 键>`，开了混淆再加 `obfuscated:` 前缀）
/// 记的两条设备本地偏好，旧键的位置身份改成规范键的：
///
/// - 关掉的位置（[kSrsDisabledLocationsPrefKey]）：任一旧键或规范键关着 → 规范键关着。
///   这个清单只记「关」，规范键不在里面不代表用户在那里选过「开」；宁可多关一个（用户
///   在复习同步页一键打开），也不把整个复习库传给用户明确关掉的 host。
/// - 加密密钥（[kSrsLocationKeysPrefKey]）：旧键名下的密钥彼此相同、且规范键下没有密钥
///   或就是同一把 → 搬到规范键（旧键的条目随之去掉）。否则（旧键之间不一致、或规范键下
///   另有一把）是冲突：**不搬也不删**，旧位置身份下的条目原样留着。密钥是设备本地凭据，
///   不进备份，删了就找不回来；规范键下那把未必是对的，留着旧的，用户还能从这份偏好里
///   找回。读侧只认规范键，留着的旧条目不会被拿去解别的数据；规范键下没有密钥时下一轮
///   按「需要口令」请用户输入。
///
/// 待忘清单（`srs_sync2_forget_pending`）只记文件夹位置（`folder:<id>`，见
/// `PreferencesRepository.removeSrsFolderLocation`），不含互联位置，不在这里搬。
Future<void> _mergeSrsLocationPrefs(
  FushiDatabase db,
  HostKeyMerge merge,
) async {
  final List<String> intoIds = srsInterconnectLocationIds(merge.into.key);
  final List<List<String>> fromIds = <List<String>>[
    for (final String from in merge.keys) srsInterconnectLocationIds(from),
  ];

  final String disabledRaw = await db.getPrefTyped<String>(
    kSrsDisabledLocationsPrefKey,
    '',
  );
  final List<String>? disabled = _decodeStringList(disabledRaw);
  if (disabled != null) {
    final Set<String> next = <String>{...disabled};
    bool changed = false;
    for (int variant = 0; variant < intoIds.length; variant++) {
      for (final List<String> ids in fromIds) {
        if (next.remove(ids[variant])) {
          changed = true;
          next.add(intoIds[variant]);
        }
      }
    }
    if (changed) {
      await db.setPrefTyped<String>(
        kSrsDisabledLocationsPrefKey,
        jsonEncode(next.toList()..sort()),
      );
    }
  }

  final String keysRaw = await db.getPrefTyped<String>(
    kSrsLocationKeysPrefKey,
    '',
  );
  final Map<String, Object?>? keys = _decodeObject(keysRaw);
  if (keys != null) {
    bool changed = false;
    for (int variant = 0; variant < intoIds.length; variant++) {
      final String into = intoIds[variant];
      final List<String> found = <String>[
        for (final List<String> ids in fromIds)
          if (keys.containsKey(ids[variant])) ids[variant],
      ];
      if (found.isEmpty) continue;
      final Set<String> distinct = <String>{
        for (final String id in found) jsonEncode(keys[id]),
        if (keys.containsKey(into)) jsonEncode(keys[into]),
      };
      // 冲突：不搬也不删（见上）。
      if (distinct.length != 1) continue;
      keys[into] ??= keys[found.first];
      for (final String id in found) {
        keys.remove(id);
      }
      changed = true;
    }
    if (changed) {
      await db.setPrefTyped<String>(kSrsLocationKeysPrefKey, jsonEncode(keys));
    }
  }
}

/// 偏好里的 JSON 字符串数组；空串当空清单，坏值 → null（不动它，读侧同样当空）。
List<String>? _decodeStringList(String raw) {
  if (raw.isEmpty) return const <String>[];
  try {
    final Object? j = jsonDecode(raw);
    if (j is! List) return null;
    return <String>[
      for (final Object? e in j)
        if (e is String && e.isNotEmpty) e,
    ];
  } on FormatException {
    return null;
  }
}

/// 偏好里的 JSON 对象；空串当空表，坏值 → null（不动它，读侧同样当空）。
Map<String, Object?>? _decodeObject(String raw) {
  if (raw.isEmpty) return <String, Object?>{};
  try {
    final Object? j = jsonDecode(raw);
    if (j is! Map) return null;
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> e in j.entries)
        if (e.key is String) e.key! as String: e.value,
    };
  } on FormatException {
    return null;
  }
}

/// 存储维度 [source] 的同步基线行按 move 规则并入 [target] 后删除：目标行不存在或与
/// 源行相等 → 照搬；目标行已存在且不同 → 两行都删（谁新不可考，宁可这一条首轮无
/// 基线，两端不同判冲突，不丢数据）。不自开事务：调用方负责（无后缀旧行的领养
/// `ensureBaselinesAdopted`、键归并 [mergeHostKeyedState]）。
Future<void> moveSyncBaselineRows(
  FushiDatabase db,
  String source,
  String target,
) async {
  final Map<String, int> legacy = await db.getSyncBaselinesForDimension(source);
  if (legacy.isEmpty) return;
  final Map<String, int> existing = await db.getSyncBaselinesForDimension(
    target,
  );
  await db.setSyncBaselines(target, <String, int>{
    for (final MapEntry<String, int> row in legacy.entries)
      if (!existing.containsKey(row.key)) row.key: row.value,
  });
  await db.deleteSyncBaselines(target, <String>[
    for (final MapEntry<String, int> row in legacy.entries)
      if (existing[row.key] case final int kept when kept != row.value) row.key,
  ]);
  await db.deleteSyncBaselines(source, legacy.keys);
}

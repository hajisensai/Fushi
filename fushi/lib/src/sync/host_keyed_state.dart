/// 按 host 记账的状态的**单一登记源**与键归并（批 3 B5）。
///
/// 本机凡是以 host 身份（`HostIdentity.key` / `HostIdentity.baselineTag`，即
/// `InterconnectSyncBackend.connectedHostIdentity` 那个值）作键落库的状态，都在
/// [kHostKeyedStates] 里登记一项。配对列表每次加载 / 写入时，
/// `SyncRepository` 按 [hostKeyMerges] 算出的归并（别名 → 规范键、前任键 → 现键、
/// 凭据作用域基线槽 → hostId 槽）在**同一个库事务**里逐项执行 [mergeHostKeyedState]：
/// 升级前就按旧口径（每条地址各自的伪 id）落库的键、学到 / 认领到真实 hostId 时换掉的
/// 键都并进规范键，读侧只认规范键，不留读时归一的第二套口径。不自造 id。
///
/// 守卫 `fushi/test/sync/host_keyed_state_registry_guard_test.dart`：用到 host 身份键的
/// 每个文件都要在那张表里写明它碰的是哪几项状态（或「不落库」），状态名必须在这里登记；
/// 新增一类按 host 记账的状态没登记 → 守卫红。
///
/// 本文件是叶子（只依赖 fushi_core / fushi_engine 与几个纯编解码文件）：
/// `sync_repository.dart` import 它，闭包里不许长出 app 上层。
library;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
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
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart' show remoteScopedKey;

/// 一项按 host 记账的状态怎么跟着键归并走。
enum HostKeyedStateHandling {
  /// 与配对列表同库，[HostKeyedState.merge] 在归并事务里搬键。
  merged,

  /// 不落库 / 只是缓存（进程内可达性、回执、封面缓存命名空间……）：键变了只是重新
  /// 探测 / 重新下载，没有要搬的。
  transient,

  /// 落在配对列表所在库之外、此处够不到的存储；[HostKeyedState.note] 写明
  /// 登记的 BUG 与根本方案。
  pending,
}

/// [kHostKeyedStates] 的一项。
final class HostKeyedState {
  const HostKeyedState.merged(
    this.name, {
    required Future<void> Function(FushiDatabase db, HostKeyMerge merge)
    this.merge,
    this.cachedPrefKeys = const <String>{},
  }) : handling = HostKeyedStateHandling.merged,
       note = null;

  const HostKeyedState.transient(this.name, {required String this.note})
    : handling = HostKeyedStateHandling.transient,
      merge = null,
      cachedPrefKeys = const <String>{};

  const HostKeyedState.pending(this.name, {required String this.note})
    : handling = HostKeyedStateHandling.pending,
      merge = null,
      cachedPrefKeys = const <String>{};

  /// 守卫表里引用的名字。
  final String name;

  final HostKeyedStateHandling handling;

  /// [HostKeyedStateHandling.merged] 的搬键实现（在调用方的库事务里跑，不自开事务）。
  final Future<void> Function(FushiDatabase db, HostKeyMerge merge)? merge;

  /// 这项状态里经 `PreferencesRepository` 内存缓存读的偏好行：归并改了库之后，持有
  /// 缓存的一方要按行重读（[hostKeyedStateMergedRevision]）。
  final Set<String> cachedPrefKeys;

  /// transient 的理由 / pending 的 BUG 编号与根本方案。
  final String? note;
}

/// 偏好 `hidden_remote_books`（「仅从本机移除」的远端书，`PreferencesRepository`
/// 缓存读它）。
const String kHiddenRemoteBooksPrefKey = 'hidden_remote_books';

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
  HostKeyedState.merged(
    'hiddenRemoteBooks',
    merge: _mergeHiddenRemoteBooks,
    cachedPrefKeys: <String>{kHiddenRemoteBooksPrefKey},
  ),
  HostKeyedState.merged('audiobookRevisions', merge: _mergeAudiobookRevisions),
  HostKeyedState.pending(
    'srsSyncDirectory',
    note:
        'BUG-5720：复习库同步目录键 `interconnect:<HostIdentity.key>` 存在 Rust SRS '
        'store（sync2_locations），不在配对列表所在的库事务内；根本方案是给内核加'
        '「目录键改名」命令，由归并事务提交后调用（要重编五端原生库）。',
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

/// 归并事务改过库、且涉及 [HostKeyedState.cachedPrefKeys] 时自增。持有偏好缓存的一方
/// （`AppModel`）据此按行重读这些键；与 `SyncRepository.fushiClientUrlsRevision` 同一
/// 范式（进程内广播，消费方重读真值）。
final ValueNotifier<int> hostKeyedStateMergedRevision = ValueNotifier<int>(0);

/// 全部 [HostKeyedState.cachedPrefKeys]。
Set<String> get hostKeyedCachedPrefKeys => <String>{
  for (final HostKeyedState s in kHostKeyedStates) ...s.cachedPrefKeys,
};

/// 把 [merges] 逐项、逐个登记状态执行完。必须在调用方的库事务里调用（见库注释）；
/// 任何一步抛错整个事务回滚，下次加载 / 写入重来。幂等：旧键名下没有行时是空操作。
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

/// 账本走它自己的编解码（[SourceShareLedger.load] / [SourceShareLedger.save]），与
/// 来源共享同步读写的是同一套，不另读原始偏好串。
Future<void> _mergeSourceShareLedger(
  FushiDatabase db,
  HostKeyMerge merge,
) async {
  final SourceShareLedger ledger = await SourceShareLedger.load(db);
  bool changed = false;
  for (final String from in merge.keys) {
    final Map<String, SourceShareLedgerEntry>? legacy = ledger.hosts.remove(
      from,
    );
    if (legacy == null) continue;
    changed = true;
    final Map<String, SourceShareLedgerEntry> into = ledger.hosts.putIfAbsent(
      merge.into.key,
      () => <String, SourceShareLedgerEntry>{},
    );
    for (final MapEntry<String, SourceShareLedgerEntry> e in legacy.entries) {
      into.putIfAbsent(e.key, () => e.value);
    }
  }
  if (changed) await ledger.save(db);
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
  for (final MapEntry<String, int> row in legacy.entries) {
    final int? existing = await db.getSyncBaseline(row.key, target);
    if (existing == null) {
      await db.setSyncBaseline(row.key, target, row.value);
    } else if (existing != row.value) {
      await db.deleteSyncBaseline(row.key, target);
    }
    await db.deleteSyncBaseline(row.key, source);
  }
}

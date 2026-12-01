/// 领养真实 hostId（批 3 B5）：一台老 host（凭据作用域，[CredentialScopeIdentity]）第一次
/// 报出真实 hostId 时，把本机按旧身份记账的状态一次搬到 hostId 名下。
///
/// 调用点只有一个：[SyncRepository.updateFushiClientUrls]（配对列表唯一的读-改-写口）
/// 算出 [hostIdentityAdoptions] 非空时，在**同一个库事务**里先写配对列表、再跑这里。
/// 任何一步失败整个事务回滚，配对列表也不落盘，下次学到 hostId 时重来；同一份数据再跑
/// 一遍是空操作（源键已经没有行）。
///
/// 按 host 记账、与配对列表同库的状态逐类登记在 [_adopters]：
///
/// - 服务器词典目录行 `remote_dictionary_metadata.host_id`（地址伪 id → hostId）；
///   hostId 名下已有同名行时以它为准，删掉伪 id 那行。
/// - 各配置快照里的词典配置行（`remote_dictionary_meta` 类，键 `<host>/<真名>`）；
///   目标键已存在时同上。
/// - 同步基线的凭据作用域槽（`<维度>@<凭据标签>` → `<维度>@<hostId 标签>`），按
///   [moveSyncBaselineRows] 的 move 规则并入（与读时并入的 `predecessorTags` 同一规则）。
/// - 来源共享账本（[kSourceShareLedgerPrefKey]，按 host 键分账）。
///
/// 本文件是叶子（只依赖 fushi_core / fushi_engine）：配对列表的写口在
/// `sync_repository.dart`，而 `models/` 下的仓库 import 它，闭包里不许长出 app 上层。
library;

import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/profile/profile_document.dart'
    show kProfileSettingCategoryRemoteDictionaryMeta;
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart'
    show kSourceShareLedgerPrefKey;
import 'package:fushi_engine/sync/sync_channel_scope.dart' show remoteScopedKey;

/// 一次领养：旧身份（凭据作用域）→ 真实 hostId。
typedef HostIdentityAdoption = ({
  CredentialScopeIdentity from,
  HostIdIdentity to,
});

typedef _Adopter =
    Future<void> Function(FushiDatabase db, HostIdentityAdoption adoption);

/// 与配对列表同库、按 host 身份记账的全部状态。新增一类按 host 记账的状态就在这里
/// 加一项，否则那台老 host 学到 hostId 后这类状态成孤儿。
const List<_Adopter> _adopters = <_Adopter>[
  _adoptRemoteDictionaryMetadata,
  _adoptProfileRemoteDictionaryKeys,
  _adoptSyncBaselineSlots,
  _adoptSourceShareLedger,
];

/// 把 [adoptions] 逐个搬完。必须在调用方的库事务里调用（见库注释）。
Future<void> adoptRealHostIds(
  FushiDatabase db,
  List<HostIdentityAdoption> adoptions,
) async {
  for (final HostIdentityAdoption adoption in adoptions) {
    for (final _Adopter adopt in _adopters) {
      await adopt(db, adoption);
    }
  }
}

Future<void> _adoptRemoteDictionaryMetadata(
  FushiDatabase db,
  HostIdentityAdoption adoption,
) async {
  final String from = adoption.from.key;
  final String to = adoption.to.key;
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

Future<void> _adoptProfileRemoteDictionaryKeys(
  FushiDatabase db,
  HostIdentityAdoption adoption,
) async {
  final String prefix = '${adoption.from.key}/';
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
    if (!r.key.startsWith(prefix)) continue;
    final String name = r.key.substring(prefix.length);
    if (name.isEmpty || name.contains('/')) continue;
    final String target = '${adoption.to.key}/$name';
    if (existing.contains('${r.profileId}\u0000$target')) {
      await (db.delete(
        db.profileSettings,
      )..where((t) => t.id.equals(r.id))).go();
    } else {
      await (db.update(db.profileSettings)..where((t) => t.id.equals(r.id)))
          .write(ProfileSettingsCompanion(key: Value<String>(target)));
    }
  }
}

Future<void> _adoptSyncBaselineSlots(
  FushiDatabase db,
  HostIdentityAdoption adoption,
) async {
  final String suffix = '@${adoption.from.baselineTag}';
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
      remoteScopedKey(logical, adoption.to.baselineTag),
    );
  }
}

Future<void> _adoptSourceShareLedger(
  FushiDatabase db,
  HostIdentityAdoption adoption,
) async {
  final String? raw = await db.getPref(kSourceShareLedgerPrefKey);
  if (raw == null || raw.isEmpty) return;
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return;
  }
  if (decoded is! Map<String, Object?>) return;
  final Object? legacy = decoded[adoption.from.key];
  if (legacy == null) return;
  final Map<String, Object?> next = Map<String, Object?>.of(decoded)
    ..remove(adoption.from.key);
  next.putIfAbsent(adoption.to.key, () => legacy);
  await db.setPref(kSourceShareLedgerPrefKey, jsonEncode(next));
}

/// 存储维度 [source] 的同步基线行按 move 规则并入 [target] 后删除：目标行不存在或与
/// 源行相等 → 照搬；目标行已存在且不同 → 两行都删（谁新不可考，宁可这一条首轮无
/// 基线，两端不同判冲突，不丢数据）。不自开事务：调用方负责（读时并入的
/// `ensureBaselinesAdopted` 每一对、领养事务 [adoptRealHostIds]）。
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

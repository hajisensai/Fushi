/// 删 Profile 时级联清理它的复习（SRS）数据（反馈 8TaOy2i-lL 现象 3，所有者 2026-10-27 拍板方案 A）。
///
/// `srs.db` 是所有 profile 共用的一个文件，行按 `profiles.uid` 归属；主库的外键级联管不到它。这里：
///
/// 1. **统计**（[impactOf]）：确认框写明会连带删掉多少卡、多少复习记录——数字由 Rust 一次读出
///    （native/fushi_fsrs/src/store/profile_data.rs）。
/// 2. **先备份**（[prepare]）：用现有的 `.fushisrs` 导出（`srsExportFushiSrs`，操作 + 被引用的媒体）落到
///    `<documents>/srs_profile_backups/`，文件名带 profile 名与时刻，作为撤销途径；备份失败就抛
///    [ProfileDeletionBackupException]，删除中止、什么都不动。
/// 3. **再清**（[ProfileDeletionCleanup.run]，`profiles` 行删掉之后）：Rust 一条命令在一个事务里删光这个 uid 在
///    每张 `srs_*` / `sync2_*` 表里的行；再删 `srs_media/<uid>`（媒体与释义样式同目录）和这个 uid 的 RWKV 快照。
///    远端存储位置上已同步的集合不动（只删本机）；别的设备靠离开通知得知（`srs_profile_departure.dart`：清完把
///    一条离开记录放进本机发件箱，之后的同步轮次在各位置上投递，对端提醒它的用户——不替对端删任何数据）。
/// 4. **存量**（[sweepOrphans]）：进 Profile 管理时扫一次 srs.db 里不属于任何现存 profile 的 uid，同样先备份再清；
///    收尾（`srsFinishOrphanSweep`，内核一条命令）再清表里已经没有行、只剩 `srs_meta` 键的无主 uid 的键，和没有
///    任何操作引用的 `sync2_deps`；全部清完在 srs.db 记下完成标记，之后不再扫。标记换过两次键（BUG-4463
///    `profile_orphan_sweep_v2`：BUG-4292 之前采用 / 并入的手抄删除留下的残留；`…_v3`：只剩 meta 键的 uid 与孤立的
///    `sync2_deps`），已扫过的库各再扫一次。进行中并入涉及的 uid 不算无主。
///
/// 删数据的那一刻，这个 uid 的副本（[SrsDbStore]）先 [SrsDbStore.retire]：在途写入做完、之后的写入一律失败，
/// 不会有迟到的写把行写回一个已删的 uid。所有对共用写连接的操作都排进当前副本的独占区：Rust 命令在写连接上是
/// savepoint，夹进别的副本开着的事务里就会随它回滚。
library;

import 'dart:io';

import 'package:fushi_srs/fushi_srs.dart'
    show FsrsEngine, SrsColumns, SrsStringColumn;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart' show ProfileRow;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_profile_data.dart';
import 'package:fushi_engine/srs/srs_profile_departure.dart';
import 'package:fushi_engine/srs/srs_reads.dart' show srsReadLib;
import 'package:fushi_engine/srs/srs_rwkv_attach.dart'
    show srsDeleteRwkvSnapshots;
import 'package:fushi_engine/srs/srs_profile_merge.dart'
    show
        SrsPendingProfileMerge,
        kSrsProfileMergeMarkerPrefix,
        srsPendingProfileMerges;
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_fushisrs.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/profile/profile_deletion_cascade.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_generation_kind.dart'
    show isSrsGenerationBlocked;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/sync/sync_repository.dart';

/// [SrsProfileCleanup] 的依赖（测试注入）。
class SrsProfileCleanupDeps {
  const SrsProfileCleanupDeps({
    required this.storage,
    required this.activeStore,
    required this.deviceId,
    required this.engine,
    required this.supportRoot,
    required this.backupRoot,
    this.releaseForeign = _noForeignStores,
    this.recordDeparture = _noDeparture,
    this.clock = DateTime.now,
  });

  static Future<void> _noDeparture(SrsProfileDeparture departure) async {}

  static Future<void> _noForeignStores(String profileUid) async {}

  /// 本机 srs.db；没有（从没用过复习）为 null，不凭空建库。
  final Future<SrsStorage?> Function() storage;

  /// 当前 profile 的副本；复习模块关着时为 null。
  final Future<SrsDbStore?> Function() activeStore;

  final Future<String> Function() deviceId;

  /// 排程内核：为非激活的 profile 另开副本时用（[SrsDbStore.open] 必带）。
  final FsrsEngine Function() engine;

  /// `srs_media` / `srs_rwkv` 所在的支持目录。
  final Future<Directory> Function() supportRoot;

  /// 删除前备份的落点。
  final Future<Directory> Function() backupRoot;

  /// 作废浏览器扩展为这个 uid 开着的复习副本（`SrsProfileStores.release`）：本清理要为它另开一份
  /// 副本，同一个 uid 不能同时有两份活副本。
  final Future<void> Function(String profileUid) releaseForeign;

  /// 清完之后记下离开记录（`SrsProfileDepartures.record`）：同步对端据此得到提醒。
  final Future<void> Function(SrsProfileDeparture departure) recordDeparture;

  final DateTime Function() clock;
}

/// 删 Profile 的复习数据级联清理。
class SrsProfileCleanup implements ProfileDeletionCascade {
  SrsProfileCleanup(this._deps);

  final SrsProfileCleanupDeps _deps;

  @override
  Future<ProfileDeletionImpact> impactOf(ProfileRow profile) async {
    final String? uid = _uidOf(profile);
    if (uid == null) return const ProfileDeletionImpact.none();
    return (await _scan(uid)).impact;
  }

  @override
  Future<ProfileDeletionCleanup> prepare(ProfileRow profile) async {
    final String? uid = _uidOf(profile);
    if (uid == null) return _NoCleanup.instance;
    return _prepareUid(uid, label: profile.name, profileName: profile.name);
  }

  @override
  Future<int> sweepOrphans(List<ProfileRow> live) async {
    final Set<String> liveUids = <String>{
      for (final ProfileRow r in live) ?_uidOf(r),
    };
    // 主库一个 profile 都读不出来时绝不能把 srs.db 当成全部无主。
    if (liveUids.isEmpty) return 0;
    final SrsStorage? storage;
    try {
      storage = await _openStorage();
    } on ProfileDeletionSrsUnavailableException catch (e) {
      // 库在换代途中（要升级 / 上次升级没完成 / 别的进程在升级……）：这时没有可扫的新代库，复习页自己会把状态
      // 摆给用户。什么都不扫、不记标记，升级完下次进来再扫（BUG-5275：这里原先每进一次页面就报一次错）。
      // 库真的打不开（不是换代状态）照常抛给调用方记日志。
      if (isSrsGenerationBlocked(e.cause)) return 0;
      rethrow;
    }
    if (storage == null) return 0;
    final SrsStoredProfiles stored = await srsStoredProfiles(storage.core);
    if (stored.orphanSweptAt != null) return 0;
    // 没做完的并入（srs_profile_merge.dart）：改主库 uid 之前目标 uid、之后旧 uid 都不在主库里，却是并入还要用的
    // 数据（旧 uid 那份要等第二遍并入收完才删）。它们不算无主；有这种 uid 时也不记完成标记，等并入做完再扫。
    final Set<String> merging = await _mergingUids(storage);
    final List<String> orphans = <String>[
      for (final String uid in stored.uids)
        if (!liveUids.contains(uid) && !merging.contains(uid)) uid,
    ];
    for (final String uid in orphans) {
      final ProfileDeletionCleanup cleanup = await _prepareUid(
        uid,
        label: 'orphan-${uid.length > 8 ? uid.substring(0, 8) : uid}',
        // 无主数据：profile 行早就没了，名字无从得知。
        profileName: '',
      );
      await cleanup.run();
    }
    // 收尾：表里已经没有任何行、只剩 srs_meta 键的无主 uid（旧版删除实现留下的 `…/<uid>/…` 键；没有行就没有可备份
    // 的东西，也不为它开副本），和没有任何操作引用的 sync2_deps。判定与删除在内核的一个 savepoint 里；进行中并入
    // 的 uid 同样不动，那时也不记完成标记。
    final SrsOrphanSweepRest rest = await srsFinishOrphanSweep(
      storage.core,
      _deps.clock().millisecondsSinceEpoch,
      keep: <String>{...liveUids, ...merging},
      mark: merging.isEmpty,
    );
    return orphans.length + rest.metaUids.length;
  }

  /// srs.db 里记着进行中并入（`profile_merge/<旧 uid>` 标记）的旧 uid 与目标 uid。标记值读不懂时旧 uid 照样算上
  /// （宁可少清）。
  static Future<Set<String>> _mergingUids(SrsStorage storage) async {
    final Set<String> out = <String>{
      for (final SrsPendingProfileMerge m in await srsPendingProfileMerges(
        storage.core,
      )) ...<String>[m.oldUid, m.newUid],
    };
    // 标记值读不懂的（[srsPendingProfileMerges] 跳过它）：旧 uid 照样算上。
    final SrsColumns marks = (await srsReadLib(
      storage.core,
      'profile_merges',
    )).table;
    final SrsStringColumn keys = marks.strings('key');
    for (int i = 0; i < marks.rows; i++) {
      out.add(keys[i].substring(kSrsProfileMergeMarkerPrefix.length));
    }
    return out;
  }

  static String? _uidOf(ProfileRow profile) {
    final String? uid = profile.uid;
    return uid == null || uid.isEmpty ? null : uid;
  }

  Future<Directory> _mediaDir(String uid) async =>
      SrsMediaStore.directoryFor(await _deps.supportRoot(), uid);

  /// 打开本机 srs.db；打不开（换代状态 [SrsStoreOpenBlocked] 等任何原因）一律包成
  /// [ProfileDeletionSrsUnavailableException]：统计、备份都做不了，删除要明确中止并告诉用户原因，而不是让原始
  /// 异常逃出按钮回调、确认框不弹（BUG-5275）。
  Future<SrsStorage?> _openStorage() async {
    try {
      return await _deps.storage();
    } on Object catch (e, stack) {
      Error.throwWithStackTrace(
        ProfileDeletionSrsUnavailableException(e),
        stack,
      );
    }
  }

  Future<_Scan> _scan(String uid) async {
    final SrsStorage? storage = await _openStorage();
    final SrsProfileFootprint footprint = storage == null
        ? const SrsProfileFootprint.empty()
        : await srsProfileFootprint(storage.core, uid);
    final bool hasMedia = (await _mediaDir(uid)).existsSync();
    return _Scan(
      storage: storage,
      footprint: footprint,
      impact: ProfileDeletionImpact(
        srsNotes: footprint.notes,
        srsCards: footprint.cards,
        srsReviews: footprint.reviews,
        hasSrsData: !footprint.isEmpty || hasMedia,
      ),
    );
  }

  Future<ProfileDeletionCleanup> _prepareUid(
    String uid, {
    required String label,
    required String profileName,
  }) async {
    final _Scan scan = await _scan(uid);
    if (!scan.impact.hasSrsData) return _NoCleanup.instance;
    final SrsStorage? storage = scan.storage;
    final Directory mediaDir = await _mediaDir(uid);
    if (storage == null || scan.footprint.isEmpty) {
      // 库里没有它的行，只剩媒体目录：没有任何笔记引用这些文件，也就没有可备份的复习数据。
      return _SrsCleanup(
        owner: this,
        uid: uid,
        storage: null,
        store: null,
        mediaDir: mediaDir,
        impact: scan.impact,
        backupPath: null,
        collection: null,
        membership: null,
      );
    }
    final SrsDbStore store;
    final File backup;
    try {
      final SrsDbStore? active = await _deps.activeStore();
      final bool isActive = active != null && active.profileUid == uid;
      if (!isActive) await _deps.releaseForeign(uid);
      store = isActive
          ? active
          : await SrsDbStore.open(
              core: storage.core,
              profileUid: uid,
              deviceId: await _deps.deviceId(),
              engine: _deps.engine(),
            );
      backup = await _backupFile(label);
      await srsExportFushiSrs(store, backup, mediaRoot: mediaDir);
    } on Object catch (e, stack) {
      Error.throwWithStackTrace(ProfileDeletionBackupException(e), stack);
    }
    // 这份 profile 在同步集合里的身份（位置目录名 + 本机设备）：清完之后行都没了，现在记下，供离开通知用。
    // 备份已经导出成功，读设备名失败只丢提醒里的名字（取空串），不能算成「备份失败」中止删除。
    final String? dir = store.sync2Dir;
    final String? device = store.sync2Device;
    _Membership? membership;
    if (dir != null && device != null) {
      String deviceName = '';
      try {
        final Object? name = (await store.sync2DeviceInfo())['name'];
        if (name is String) deviceName = name;
      } catch (e, stack) {
        ErrorLogService.instance.log('SrsProfileCleanup.deviceName', e, stack);
      }
      membership = _Membership(
        dir: dir,
        device: device,
        deviceName: deviceName,
        profileName: profileName,
      );
    }
    return _SrsCleanup(
      owner: this,
      uid: uid,
      storage: storage,
      store: store,
      mediaDir: mediaDir,
      impact: scan.impact,
      backupPath: backup.path,
      // 给用户看的规模、导出的备份都是这个集合的：删的时候让内核核对 profile 此刻还绑着它（确认之后改绑 / 并入过
      // 就报错、什么都不删，G9-5 `profile_purge`）。
      collection: store.sync2Collection,
      membership: membership,
    );
  }

  /// `<备份根>/fushi-review-<profile 名>-<yyyyMMdd-HHmmss>.fushisrs`；同一秒撞名时加序号。
  Future<File> _backupFile(String label) async {
    final Directory root = await _deps.backupRoot();
    await root.create(recursive: true);
    final DateTime c = _deps.clock();
    String two(int v) => v.toString().padLeft(2, '0');
    final String stamp =
        '${c.year}${two(c.month)}${two(c.day)}-'
        '${two(c.hour)}${two(c.minute)}${two(c.second)}';
    final String name = safeWindowsFileName(label).trim();
    final String base =
        'fushi-review-${name.isEmpty ? 'profile' : name}-$stamp';
    File f = File(p.join(root.path, '$base.$kSrsFushiSrsExtension'));
    for (int n = 2; f.existsSync(); n++) {
      f = File(p.join(root.path, '$base-$n.$kSrsFushiSrsExtension'));
    }
    return f;
  }

  /// 本机这个 uid 在每一档模型下的 RWKV 排程快照（[srsDeleteRwkvSnapshots]）。
  Future<void> _deleteRwkvSnapshots(String uid) async =>
      srsDeleteRwkvSnapshots(await _deps.supportRoot(), uid);
}

class _Scan {
  const _Scan({
    required this.storage,
    required this.footprint,
    required this.impact,
  });

  final SrsStorage? storage;
  final SrsProfileFootprint footprint;
  final ProfileDeletionImpact impact;
}

/// 被删 profile 在同步集合里的身份（准备时读出）。
class _Membership {
  const _Membership({
    required this.dir,
    required this.device,
    required this.deviceName,
    required this.profileName,
  });

  final String dir;
  final String device;
  final String deviceName;
  final String profileName;
}

class _NoCleanup implements ProfileDeletionCleanup {
  const _NoCleanup();

  static const _NoCleanup instance = _NoCleanup();

  @override
  String? get backupPath => null;

  @override
  ProfileDeletionImpact get impact => const ProfileDeletionImpact.none();

  @override
  Future<void> run() async {}
}

class _SrsCleanup implements ProfileDeletionCleanup {
  _SrsCleanup({
    required this.owner,
    required this.uid,
    required this.storage,
    required this.store,
    required this.mediaDir,
    required this.impact,
    required this.backupPath,
    required this.collection,
    required this.membership,
  });

  final SrsProfileCleanup owner;
  final String uid;
  final SrsStorage? storage;
  final SrsDbStore? store;
  final Directory mediaDir;
  @override
  final ProfileDeletionImpact impact;
  @override
  final String? backupPath;

  /// 准备时 profile 绑着的集合（用户确认删的就是它）；null = 库里没有它的行，不删库。
  final String? collection;

  /// 它在同步集合里的身份；null = 库里没有它的行（从没进过任何集合）。
  final _Membership? membership;

  @override
  Future<void> run() async {
    final SrsStorage? s = storage;
    final SrsDbStore? target = store;
    if (s != null && target != null) {
      await target.retire(
        () => srsPurgeProfileRows(s.core, uid, collection: collection),
      );
    }
    if (mediaDir.existsSync()) await mediaDir.delete(recursive: true);
    await owner._deleteRwkvSnapshots(uid);
    final _Membership? m = membership;
    if (m != null) {
      // 离开记账只是给对端的提醒：此刻数据已不可逆删完，记账 IO 失败只记日志、不能让删除报失败
      // （否则用户拿不到备份路径）。丢的只是这一次提醒。
      try {
        await owner._deps.recordDeparture(
          SrsProfileDeparture(
            dir: m.dir,
            device: m.device,
            deviceName: m.deviceName,
            profileName: m.profileName,
            at: owner._deps.clock().millisecondsSinceEpoch,
          ),
        );
      } catch (e, stack) {
        ErrorLogService.instance.log('SrsProfileCleanup.departure', e, stack);
      }
    }
  }
}

/// App 装配：srs.db 只在复习模块开着、或文件已经存在时打开（同备份导出，[AppModel.srsStorageForBackup]）。
SrsProfileCleanup srsProfileCleanupFor(Ref ref) => SrsProfileCleanup(
  SrsProfileCleanupDeps(
    storage: () => ref.read(appProvider).srsStorageForBackup(),
    activeStore: () async => ref.read(srsModuleEnabledProvider)
        ? ref.read(srsStoreProvider.future)
        : null,
    deviceId: () =>
        SyncRepository(ref.read(appProvider).database).getOrCreateDeviceId(),
    engine: () => ref.read(srsEngineProvider),
    supportRoot: () => ref.read(srsSupportRootProvider)(),
    backupRoot: AppPaths.srsProfileBackupsDirectory,
    releaseForeign: (String uid) =>
        ref.read(srsProfileStoresProvider).release(uid),
    recordDeparture: (SrsProfileDeparture departure) =>
        ref.read(srsProfileDeparturesProvider).record(departure),
  ),
);

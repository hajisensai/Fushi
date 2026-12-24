/// 手动「合并进共享库」的 app 侧编排（拍板台 design-srs-shared-library 方案 a，组合阶段 5；设计
/// `docs/specs/2026-11-23-combo-settings-tree-design.md` §4.3）。
///
/// 合并本身在内核（`srs_collection_merge.dart` → native/fushi_fsrs/src/store/gen4/cmd/collection_merge.rs，一个写事务）。
/// 这里只做内核做不了的几件事，顺序有讲究：
///
/// 1. **媒体先拷**：独立库的媒体与释义样式在 `srs_media/<独立库 uid>`，共享库读 `srs_media/<共享库 uid>`。按名字拷过去
///    （文件名按内容寻址，同名即同内容，已有的不覆盖）。拷失败整个中止，内核一行没动。
/// 2. **作废独立库的副本**：激活副本正看着它就在它的最后一段独占区里发内核命令（[SrsDbStore.retire]），否则作废浏览器
///    扩展为它开的副本——之后再经旧副本写它都明确失败，不会有迟到的写把它的集合重新建出来。
/// 3. **内核合并**（`collection_merge`）：成功后库里记了墓碑 `collection_merged/<独立库 uid>`。
/// 4. **组合恢复继承**：调用方给的 [SrsLibraryMerger.merge] 的 `restoreInheritance`（在配置变更锁里撤掉那个组合的
///    `srs.library` 拆分），之后它制卡 / 复习都落共享库。
/// 5. **删墓碑**，再删独立库的媒体目录与 RWKV 快照。
///
/// **别的设备上跟随**：设备 1 合并之后，设备 2 收到共享库的段，内核据共享库里受信的 `Join` 认出「本机这个独立库已被
/// 并掉」（`collection_merges` 的 `joined`）。设备 2 主进程在同样的时机（[SrsLibraryMerger.finishPending]）对本机组合仍拆着
/// 这个独立库、且共享库就是并它的那份的，按 1～5 同样的顺序做一次**跟随合并**（`follow`：不算冲突、不写回——裁决已在
/// 设备 1 作为共享库里的修改发布，寄存器按 HLC 收敛；设备 2 上还没发出去的独立库操作随并集进共享库）。不再弹确认框。
///
/// 3 与 4 之间被杀：墓碑留着，主进程下次装载配置列表（`ProfileViewModel` 装载完成后）与进配置管理页时
/// [SrsLibraryMerger.finishPending] 补做 4、5（数据早就在共享库里）。补做之前墓碑让内核拒绝给独立库的 uid 另建空集合
/// （`identity` 报错），经它的打开 / 制卡明确失败，不会把新卡写进收尾后看不见的孤儿集合。4 之后、5 之前被杀同理
/// （恢复继承是幂等的）。只读的辅助进程（查词弹窗等）不补做。复习页正看着共享库时合并经那份副本发（`sync2Command`）：回包的
/// `bindingChanged` 让它的缓存整份作废、重取身份；浏览器扩展为两边开着的副本一律作废，下次用时按新库重开。
///
/// 本文件只收注入的依赖（[SrsLibraryMergeDeps]），不 import AppModel / Riverpod provider：读 AppModel 的装配
/// （[SrsLibraryMergeDeps] 怎么从 provider 取）在 `profile_view_model.dart` 的 `profileViewModelProvider` 里。
/// 冲突确认框只依赖这里的数据类型——这里再接回 AppModel 就把本文件和确认框一起拖进 lib/ 最大 import 环
/// （BUG-5423，`import_cycle_guard_test.dart`）。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show ProfileRow;
import 'package:fushi_engine/profile/combo/combo_srs_library.dart';
import 'package:fushi_engine/srs/srs_collection_merge.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_profile_data.dart'
    show srsRunLibraryCommand;
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_rwkv_attach.dart'
    show srsDeleteRwkvSnapshots;
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show copyFileAtomically;
import 'package:fushi_srs/fushi_srs.dart' show SrsKernelOp;
import 'package:path/path.dart' as p;

export 'package:fushi_engine/srs/srs_collection_merge.dart'
    show
        SrsMergeChoice,
        SrsMergeConflict,
        SrsMergeFieldDiff,
        SrsMergePreview,
        SrsMergeResult,
        SrsMergeSide;

/// 合并时复习库此刻打不开（模块关着 / 换代中）。
class SrsLibraryMergeUnavailableException implements Exception {
  const SrsLibraryMergeUnavailableException();

  @override
  String toString() => 'SrsLibraryMergeUnavailableException';
}

/// 预览之后组合的复习库归属变了（那个组合已不再拆独立库、共享库换了宿主）：要重新预览。
class SrsLibraryMergeStaleException implements Exception {
  const SrsLibraryMergeStaleException(this.profileId);

  final int profileId;

  @override
  String toString() => 'SrsLibraryMergeStaleException($profileId)';
}

/// 一次合并的对象：组合 [profileId] 拆出的独立库 [fromUid] 并进共享库 [intoUid]，与合并前的预览。
class SrsLibraryMergePlan {
  const SrsLibraryMergePlan({
    required this.profileId,
    required this.profileName,
    required this.fromUid,
    required this.intoUid,
    required this.preview,
  });

  final int profileId;
  final String profileName;
  final String fromUid;
  final String intoUid;
  final SrsMergePreview preview;
}

/// [SrsLibraryMerger] 的依赖（测试注入）。
class SrsLibraryMergeDeps {
  const SrsLibraryMergeDeps({
    required this.storage,
    required this.activeStore,
    required this.releaseForeign,
    required this.supportRoot,
    required this.libraries,
    required this.profiles,
    required this.isMainProcess,
    this.clock = DateTime.now,
  });

  /// 本机 srs.db；没有（模块关着、从没用过复习）为 null。
  final Future<SrsStorage?> Function() storage;

  /// App 激活的复习副本（复习页正看的那份库）；模块关着为 null。
  final Future<SrsDbStore?> Function() activeStore;

  /// 作废浏览器扩展为 [profileUid] 开着的副本（`SrsProfileStores.release`）。
  final Future<void> Function(String profileUid) releaseForeign;

  /// `srs_media` / `srs_rwkv` 所在的支持目录。
  final Future<Directory> Function() supportRoot;

  /// 此刻的复习库归属（`loadComboSrsLibraries`）。
  final Future<ComboSrsLibraries> Function() libraries;

  /// 此刻的全部配置。
  final Future<List<ProfileRow>> Function() profiles;

  /// 本进程是主进程（srs.db 可写）。辅助进程不补做收尾（[SrsLibraryMerger.finishPending]）。
  final bool Function() isMainProcess;

  final DateTime Function() clock;
}

/// 手动合并进共享库（见库文档）。
class SrsLibraryMerger {
  SrsLibraryMerger(this._deps);

  final SrsLibraryMergeDeps _deps;

  /// 组合 [profileId] 拆出的独立库要并进的共享库：(独立库 uid, 共享库 uid)；它没有独立库（没拆 / 拆了却设回共享 /
  /// 共享库待定 / 独立库就是共享库那份）时 null。
  static ({String from, String into})? endpointsOf(
    ComboSrsLibraries libraries,
    int profileId,
  ) {
    final String? into = libraries.sharedUid;
    if (into == null) return null;
    for (final ComboSrsLibrary l in libraries.libraries) {
      if (!l.shared && l.ownerProfileId == profileId && l.uid != into) {
        return (from: l.uid, into: into);
      }
    }
    return null;
  }

  Future<SrsStorage> _openStorage() async {
    final SrsStorage? storage = await _deps.storage();
    if (storage == null) throw const SrsLibraryMergeUnavailableException();
    return storage;
  }

  /// 组合 [profileId] 的合并预览；它没有独立库时 null。
  Future<SrsLibraryMergePlan?> plan(int profileId) async {
    final ({String from, String into})? ends = endpointsOf(
      await _deps.libraries(),
      profileId,
    );
    if (ends == null) return null;
    String name = '';
    for (final ProfileRow r in await _deps.profiles()) {
      if (r.id == profileId) name = r.name;
    }
    final SrsStorage storage = await _openStorage();
    return SrsLibraryMergePlan(
      profileId: profileId,
      profileName: name,
      fromUid: ends.from,
      intoUid: ends.into,
      preview: await srsCollectionMergePreview(
        storage.core,
        from: ends.from,
        into: ends.into,
      ),
    );
  }

  /// 按 [plan] 合并（见库文档的顺序）。[resolutions]：冲突笔记 → 保留哪一边，没列的保留共享库。
  /// [restoreInheritance]：撤掉组合 [SrsLibraryMergePlan.profileId] 的 `srs.library` 拆分（调用方在配置变更锁里给）。
  ///
  /// 预览之后归属变了抛 [SrsLibraryMergeStaleException]、复习库打不开抛 [SrsLibraryMergeUnavailableException]，
  /// 都什么都没改。
  Future<SrsMergeResult> merge(
    SrsLibraryMergePlan plan,
    Map<String, SrsMergeChoice> resolutions, {
    required Future<void> Function() restoreInheritance,
  }) async {
    final ({String from, String into})? ends = endpointsOf(
      await _deps.libraries(),
      plan.profileId,
    );
    if (ends == null ||
        ends.from != plan.fromUid ||
        ends.into != plan.intoUid) {
      throw SrsLibraryMergeStaleException(plan.profileId);
    }
    return _run(
      await _openStorage(),
      from: plan.fromUid,
      into: plan.intoUid,
      resolutions: resolutions,
      follow: false,
      restoreInheritance: restoreInheritance,
    );
  }

  /// 库文档第 1～5 步（手动合并与跟随共用）。
  Future<SrsMergeResult> _run(
    SrsStorage storage, {
    required String from,
    required String into,
    required Map<String, SrsMergeChoice> resolutions,
    required bool follow,
    required Future<void> Function() restoreInheritance,
  }) async {
    final Directory support = await _deps.supportRoot();
    await _copyMissing(
      SrsMediaStore.directoryFor(support, from),
      SrsMediaStore.directoryFor(support, into),
    );
    final int now = _deps.clock().millisecondsSinceEpoch;
    final Map<String, Object?> args = srsCollectionMergeArgs(
      from: from,
      into: into,
      nowMs: now,
      resolutions: resolutions,
      follow: follow,
    );
    Future<SrsMergeResult> direct() async => SrsMergeResult.fromJson(
      await srsRunLibraryCommand(
        storage.core,
        SrsKernelOp.collectionMerge,
        args,
      ),
    );
    final SrsDbStore? active = await _deps.activeStore();
    final SrsMergeResult result;
    if (active != null && active.profileUid == from) {
      // 正看着独立库：在它最后一段独占区里并，之后它作废（库没了）。
      await _deps.releaseForeign(into);
      result = await active.retire(
        direct,
        reason: 'library $from was merged into $into',
      );
    } else if (active != null && active.isUsable && active.profileUid == into) {
      // 正看着共享库：经它发，回包的 `bindingChanged` 让它的缓存整份作废、重取身份（多了 Join、盐与并进来的内容）。
      await _deps.releaseForeign(from);
      result = SrsMergeResult.fromJson(
        (await active.sync2Command(SrsKernelOp.collectionMerge, args)).map,
      );
    } else {
      await _deps.releaseForeign(from);
      await _deps.releaseForeign(into);
      result = await direct();
    }
    await _finish(storage, from, restoreInheritance);
    return result;
  }

  /// 补做内核已并完、组合还没恢复继承的合并（墓碑），再跟随别的设备上已做的合并（库文档「别的设备上跟随」）。
  /// [restoreInheritance]：撤掉组合 id 的 `srs.library` 拆分（调用方在配置变更锁里给）。复习库打不开、或不是主进程时
  /// 什么都不做。返回收尾 / 跟随了几条。
  ///
  /// 只跟随「本机组合此刻仍把这个独立库拆出来、且共享库就是并它的那份」的：组合已恢复继承（数据早在共享库）、共享库换了
  /// 宿主（并它的不是本机此刻的共享库）、或没有组合拆着它的，都不动——那是不同的归属，不替用户合并。
  Future<int> finishPending({
    required Future<void> Function(int profileId) restoreInheritance,
  }) async {
    if (!_deps.isMainProcess()) return 0;
    final SrsStorage? storage = await _deps.storage();
    if (storage == null) return 0;
    final SrsCollectionMergeState state = await srsCollectionMergeState(
      storage.core,
    );
    if (state.isEmpty) return 0;
    final List<ProfileRow> profiles = await _deps.profiles();
    int done = 0;
    for (final SrsPendingCollectionMerge m in state.merges) {
      await _finish(storage, m.from, () async {
        for (final ProfileRow r in profiles) {
          if (r.uid == m.from) await restoreInheritance(r.id);
        }
      });
      done++;
    }
    if (state.joined.isEmpty) return done;
    final ComboSrsLibraries libraries = await _deps.libraries();
    for (final SrsJoinedElsewhere j in state.joined) {
      for (final ProfileRow r in profiles) {
        if (r.uid != j.from) continue;
        final ({String from, String into})? ends = endpointsOf(libraries, r.id);
        if (ends == null || ends.from != j.from || ends.into != j.into) {
          continue;
        }
        await _run(
          storage,
          from: j.from,
          into: j.into,
          resolutions: const <String, SrsMergeChoice>{},
          follow: true,
          restoreInheritance: () => restoreInheritance(r.id),
        );
        done++;
      }
    }
    return done;
  }

  /// 库文档第 4、5 步：恢复继承 → 删墓碑 → 删独立库的媒体目录与 RWKV 快照（数据都已在共享库里）。
  Future<void> _finish(
    SrsStorage storage,
    String from,
    Future<void> Function() restoreInheritance,
  ) async {
    await restoreInheritance();
    await srsFinishCollectionMerge(storage.core, from);
    final Directory support = await _deps.supportRoot();
    final Directory media = SrsMediaStore.directoryFor(support, from);
    if (media.existsSync()) await media.delete(recursive: true);
    await srsDeleteRwkvSnapshots(support, from);
  }

  /// 把 [from] 下的文件按相对路径拷进 [into]；[into] 里已有的不覆盖（文件名按内容寻址）。
  /// 比来源短的不算已有：同名必同内容，短了就是以前拷到一半留下的（BUG-6481）。
  static Future<void> _copyMissing(Directory from, Directory into) async {
    if (!from.existsSync()) return;
    await for (final FileSystemEntity e in listTree(from.path)) {
      if (e is! File) continue;
      final File target = File(
        p.join(into.path, p.relative(e.path, from: from.path)),
      );
      if (target.existsSync() && target.lengthSync() >= e.lengthSync()) {
        continue;
      }
      await copyFileAtomically(e, target);
    }
  }
}

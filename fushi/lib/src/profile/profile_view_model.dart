import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/prefs/pref_providers.dart';
import 'package:fushi/src/profile/combo/combo_repository.dart'
    show ComboDocument, ComboMigrationReport;
import 'package:fushi/src/profile/profile_deletion_cascade.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/combo/combo_editing.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/profile/combo/fushi_settings_tree.dart'
    show FushiComboNode;
import 'package:fushi/src/profile/combo/srs_library_resolver.dart'
    show loadComboSrsLibraries;
import 'package:fushi/src/srs/srs_gen4_migration_controller.dart'
    show srsGen4IsMainProcessProvider;
import 'package:fushi/src/srs/srs_library_merge.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_profile_cleanup.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// Serializes Profile application with temporary draft persistence.
///
/// A scope check on its own is racy: Profile application may start after Save
/// checks the scope, or Save may run against an intermediate AppModel while a
/// Profile is being applied. Both operations therefore use this same lock.
class ProfileDraftCoordinator {
  Object _draftScope = Object();
  Future<void> _tail = Future<void>.value();

  Object get draftScope => _draftScope;

  /// 正在切换去的目标配置（乐观标签）。它挂在这个跨重建存活的协调器上而不是视图
  /// 模型里：切换的应用回调会失效 `ankiRepositoryProvider`，整个视图模型随之重建，
  /// 新实例从零开始；目标放在这里，新旧实例都读得到、也都收得到清除通知。
  final ValueNotifier<ProfileRow?> pendingSwitchTarget =
      ValueNotifier<ProfileRow?>(null);

  void invalidateDrafts() {
    _draftScope = Object();
  }

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final Future<void> previous = _tail;
    final Completer<void> release = Completer<void>();
    _tail = release.future;

    return (() async {
      await previous;
      try {
        return await action();
      } finally {
        release.complete();
      }
    })();
  }

  Future<T> runProfileChange<T>(Future<T> Function() action) {
    return _runProfileMutation((_ProfileDraftMutation mutation) async {
      mutation.invalidateDrafts();
      return action();
    });
  }

  Future<T> _runProfileMutation<T>(
    Future<T> Function(_ProfileDraftMutation mutation) action,
  ) {
    return _exclusive(() async {
      final _ProfileDraftMutation mutation = _ProfileDraftMutation(this);
      try {
        return await action(mutation);
      } finally {
        mutation.finish();
      }
    });
  }

  Future<bool> saveDraftIfCurrent(
    Object expectedScope,
    Future<void> Function() save,
  ) {
    return _exclusive(() async {
      if (!identical(expectedScope, _draftScope)) return false;
      await save();
      return true;
    });
  }
}

class _ProfileDraftMutation {
  _ProfileDraftMutation(this._coordinator);

  final ProfileDraftCoordinator _coordinator;
  bool _invalidatesDrafts = false;

  void invalidateDrafts() {
    if (_invalidatesDrafts) return;
    _invalidatesDrafts = true;
    _coordinator.invalidateDrafts();
  }

  void finish() {
    if (!_invalidatesDrafts) return;
    // A dialog opened while settings were being applied observed an
    // intermediate AppModel and must not survive the completed change.
    _coordinator.invalidateDrafts();
  }
}

class ProfileUiState {
  const ProfileUiState({
    this.profiles = const [],
    this.activeProfileId = -1,
    this.mediaTypeBindings = const {},
    this.languageBindings = const {},
    this.isLoading = false,
    this.pendingProfile,
  });
  final List<ProfileRow> profiles;
  final int activeProfileId;
  final Map<String, int> mediaTypeBindings;

  /// 语言绑定：key = 归一化语言标签（`ja` / `zh-Hant`），value = profileId。
  /// 与 [mediaTypeBindings] 不同，它是**开放值域**——没有固定枚举可以铺死，UI 只
  /// 能列出已有绑定 + 一个添加入口。
  final Map<String, int> languageBindings;
  final bool isLoading;

  /// 切换已发起、尚未结束时的目标配置；展示用，不代表已落库的激活配置。
  final ProfileRow? pendingProfile;

  ProfileRow? get activeProfile {
    for (final p in profiles) {
      if (p.id == activeProfileId) return p;
    }
    return profiles.isNotEmpty ? profiles.first : null;
  }

  /// 悬浮球「切换配置」胶囊等要展示的配置：切换中是目标配置（切换要做快照、应用、
  /// 重载词典，是秒级的，期间不能还显示旧配置名），否则是激活配置；装载中为 null。
  ProfileRow? get displayProfile =>
      pendingProfile ?? (isLoading ? null : activeProfile);

  ProfileUiState withPendingProfile(ProfileRow? pending) => ProfileUiState(
    profiles: profiles,
    activeProfileId: activeProfileId,
    mediaTypeBindings: mediaTypeBindings,
    languageBindings: languageBindings,
    isLoading: isLoading,
    pendingProfile: pending,
  );

  ProfileUiState copyWith({
    List<ProfileRow>? profiles,
    int? activeProfileId,
    Map<String, int>? mediaTypeBindings,
    Map<String, int>? languageBindings,
    bool? isLoading,
  }) => ProfileUiState(
    profiles: profiles ?? this.profiles,
    activeProfileId: activeProfileId ?? this.activeProfileId,
    mediaTypeBindings: mediaTypeBindings ?? this.mediaTypeBindings,
    languageBindings: languageBindings ?? this.languageBindings,
    isLoading: isLoading ?? this.isLoading,
    pendingProfile: pendingProfile,
  );
}

class ProfileViewModel extends StateNotifier<ProfileUiState>
    implements ComboEditing {
  ProfileViewModel(
    this._repo,
    this._onProfileApplied,
    this._profileDraftCoordinator, {
    ProfileDeletionCascade? deletionCascade,
    SrsLibraryMerger? libraryMerger,
    Future<void> Function()? onWorkScopeSettled,
  }) : _deletionCascade = deletionCascade,
       _libraryMerger = libraryMerger,
       _onWorkScopeSettled = onWorkScopeSettled ?? _noWorkScopeReload,
       super(
         ProfileUiState(
           pendingProfile: _profileDraftCoordinator.pendingSwitchTarget.value,
         ),
       ) {
    _profileDraftCoordinator.pendingSwitchTarget.addListener(
      _onPendingSwitchTargetChanged,
    );
    unawaited(_initialLoad());
    // BUG-3148：别处（互联下载 / 对端上传入站）写进 profiles 表的新配置，列表要跟着
    // 刷新，不必等重启。只重读列表本身——激活 id 与绑定的切换都经本类，不受影响。
    _profilesChanged = _repo.watchProfilesChanged().listen((_) {
      unawaited(_refreshProfileList());
    });
  }

  StreamSubscription<void>? _profilesChanged;

  void _onPendingSwitchTargetChanged() {
    if (!mounted) return;
    state = state.withPendingProfile(
      _profileDraftCoordinator.pendingSwitchTarget.value,
    );
  }

  Future<void> _refreshProfileList() async {
    final List<ProfileRow> profiles = await _repo.getListedProfiles();
    if (!mounted) return;
    state = state.copyWith(profiles: profiles);
  }

  @override
  void dispose() {
    _profilesChanged?.cancel();
    _profileDraftCoordinator.pendingSwitchTarget.removeListener(
      _onPendingSwitchTargetChanged,
    );
    _repo.snapshotCurrentSettings(state.activeProfileId).catchError((Object e) {
      debugPrint('[profile] snapshot on dispose failed: $e');
    });
    super.dispose();
  }

  final ProfileRepository _repo;
  final Future<void> Function() _onProfileApplied;
  final ProfileDraftCoordinator _profileDraftCoordinator;

  /// 作品级配置会话变化后，等 App 按新会话重读完内存缓存（`AppModel.workProfileScopeSettled`）。
  final Future<void> Function() _onWorkScopeSettled;

  static Future<void> _noWorkScopeReload() async {}

  /// 删 Profile 时连带清理的、主库外键级联管不到的数据（复习数据在 srs.db）；null = 不清（测试）。
  final ProfileDeletionCascade? _deletionCascade;

  /// 手动把组合拆出的独立复习库并进共享库（组合阶段 5）；null = 不支持（测试）。
  final SrsLibraryMerger? _libraryMerger;

  Future<void> _load() async {
    state = state.copyWith(isLoading: true);
    await _repo.ensureDefaultProfile();
    final profiles = await _repo.getListedProfiles();
    final activeId = await _repo.getActiveProfileId();
    final bindings = await _repo.getAllMediaTypeBindings();
    final languageBindings = await _repo.getAllLanguageBindings();
    state = ProfileUiState(
      profiles: profiles,
      activeProfileId: activeId,
      mediaTypeBindings: bindings,
      languageBindings: languageBindings,
      pendingProfile: _profileDraftCoordinator.pendingSwitchTarget.value,
    );
  }

  Future<void> reload() => _load();

  /// 首次装载做完（成败都算）：此后 [ProfileUiState.activeProfileId] 是真实的激活配置，不再是初值 -1。
  ///
  /// 按激活配置打开东西的 provider（`srsStoreProvider`）先等它再读 id：否则装载期间读到 -1、自己解析一次打开，
  /// 装载完成 id 变成真实值时又整个重建一遍。
  Future<void> get loaded => _loaded.future;
  final Completer<void> _loaded = Completer<void>();

  /// 构造时的首次装载：失败照旧作为未处理错误报出（不吞），只保证 [loaded] 一定完成。
  Future<void> _initialLoad() async {
    try {
      await _load();
    } finally {
      _loaded.complete();
    }
    await _restoreLegacyBindingFallback();
    // 「合并进共享复习库」内核已并完、组合还没恢复继承（进程在两步之间被杀）：装载完就补做，不等用户进配置管理页——
    // 补做之前那个组合的复习库打不开（内核拒绝给被并掉的独立库另建空集合）。失败记日志，进配置管理页时再试。
    try {
      await finishPendingSrsLibraryMerges();
    } on Object catch (e, stack) {
      ErrorLogService.instance.log(
        'ProfileViewModel.finishSrsLibraryMerges',
        e,
        stack,
      );
    }
  }

  /// 反馈 kEFPY4cuKZ：进入一部作品（阅读器 / 视频 / 漫画开页、gal hook 会话开始）。
  ///
  /// 取作品 / 媒体类型 / 语言三个绑定层（[ProfileRepository.resolveBindingLayers]），逐叶子
  /// 按 作品 → 媒体类型 → 语言 → 默认组合 解析（组合模型，拍板台 design-combo-node-split），
  /// 作为**会话作用域的覆盖层**装进 [WorkProfileScope]：阅读样式与字体、有声书悬浮字幕样式、
  /// 主题、视频字幕样式、Anki 牌组 / 复习制卡目标、查词词典按解析结果生效（清单见
  /// [WorkProfileSession]），App 的激活配置与全局偏好一概不动。没有不同于激活配置的绑定层时
  /// 撤掉 [owner] 之前的那层。离开作品调
  /// [leaveWorkSession]；没有页面生命周期的会话传 [endWhen]（每次 `listenable` 通知时问
  /// `ended`，为 true 即离开）。
  ///
  /// [languageTag]：该条目的**内容语言**原始串，由 repository 归一；拿不到就不传——绝不要
  /// 拿全局默认内容语言来填（理由见 [ProfileRepository.resolveProfileId] 的文档）。
  ///
  /// 非致命：失败只记日志（并按「无绑定」撤层），绝不打断调用方的加载链。返回时按新会话
  /// 重读的阅读器 / 偏好缓存已就绪（[_onWorkScopeSettled]）。
  Future<void> enterWorkSession({
    required Object owner,
    String? bookUid,
    String? languageTag,
    required ProfileMediaKind mediaType,
    ({Listenable listenable, bool Function() ended})? endWhen,
  }) async {
    final WorkProfileScope scope = WorkProfileScope.instance;
    final bool installed = await scope.enterCombos(
      owner: owner,
      repository: _repo,
      resolveLayers: () => _repo.resolveBindingLayers(
        bookUid: bookUid,
        languageTag: languageTag,
        mediaType: mediaType,
      ),
      context: bookUid == null
          ? null
          : WorkComboContext(
              bookUid: bookUid,
              mediaType: mediaType,
              languageTag: languageTag,
            ),
    );
    if (!installed) return;
    if (endWhen != null) {
      scope.leaveWhen(owner, endWhen.listenable, endWhen.ended);
    }
    await _onWorkScopeSettled();
  }

  /// 离开 [owner] 进入的作品：撤掉它的作品级配置覆盖层（全局配置本来就没动过）。
  void leaveWorkSession(Object owner) => WorkProfileScope.instance.leave(owner);

  /// 旧版「绑定直接切换激活配置」留下的回退点：升级前停在某部作品的绑定配置上的用户，
  /// 激活配置还是那部作品的配置。启动时一次性回到他们自己选的那份，并清掉回退点——此后
  /// 作品级配置只是会话覆盖层，不再产生回退点。
  Future<void> _restoreLegacyBindingFallback() async {
    final int? fallbackId = await _repo.getFallbackProfileId();
    if (fallbackId == null) return;
    await _profileDraftCoordinator._runProfileMutation((
      _ProfileDraftMutation mutation,
    ) async {
      final int? current = await _repo.getFallbackProfileId();
      if (current == null) return;
      await _repo.setFallbackProfileId(null);
      final List<ProfileRow> profiles = await _repo.getAllProfiles();
      final bool exists = profiles.any((ProfileRow p) => p.id == current);
      if (exists && current != await _repo.getActiveProfileId()) {
        await _switchLocked(mutation, current);
      }
    });
  }

  /// 用户手动切换：这是新的「自己选的配置」，作废绑定留下的回退点。清回退点与
  /// 切换在同一把锁里，不会被并发的绑定应用夹在中间。
  @override
  Future<void> switchProfile(int profileId) async {
    // 乐观标签：用户一点选就显示目标配置名，不等排队 / 快照 / 应用这些秒级步骤。
    ProfileRow? target;
    for (final ProfileRow p in state.profiles) {
      if (p.id == profileId) target = p;
    }
    final ValueNotifier<ProfileRow?> pending =
        _profileDraftCoordinator.pendingSwitchTarget;
    if (target != null) pending.value = target;
    try {
      await _profileDraftCoordinator._runProfileMutation((
        _ProfileDraftMutation mutation,
      ) async {
        await _repo.setFallbackProfileId(null);
        await _switchLocked(mutation, profileId);
      });
    } finally {
      // 成功：激活 id 已是目标；失败：已回滚——两种都回到读激活配置。
      if (identical(pending.value, target)) pending.value = null;
    }
  }

  /// 切换激活配置的本体；只能在配置变更锁里调用（[mutation] 就是那把锁的凭据）。
  Future<void> _switchLocked(
    _ProfileDraftMutation mutation,
    int profileId,
  ) async {
    mutation.invalidateDrafts();
    final int previousActiveId = state.activeProfileId;
    await _repo.snapshotCurrentSettings(previousActiveId);
    await _repo.setActiveProfileId(profileId);
    // state.activeProfileId 只代表「已生效」的配置：应用完成前编辑器草稿、删除判据等仍按
    // 旧配置走。切换期间要显示目标配置名的地方（悬浮球「切换配置」胶囊）读
    // [ProfileUiState.displayProfile]，由 [ProfileDraftCoordinator.pendingSwitchTarget] 驱动。
    try {
      await _repo.applyProfile(profileId);
    } catch (_) {
      // 应用失败：落库的激活 id 回到切换前，别停在没真正生效的配置上。
      await _repo.setActiveProfileId(previousActiveId);
      rethrow;
    }
    state = state.copyWith(activeProfileId: profileId);
    await _onProfileApplied();
  }

  /// 撤销切换也必须按配置锁 → 主库事务顺序进入，不能先拿主库再排队等配置锁。
  Future<bool> restoreActiveProfile(int expected, int previous) =>
      _profileDraftCoordinator._runProfileMutation((
        _ProfileDraftMutation mutation,
      ) async {
        final bool restored = await _repo.inProfileTransaction(() async {
          if (await _repo.getActiveProfileId() != expected ||
              await _repo.getProfileById(previous) == null) {
            return false;
          }
          if (previous == expected) return true;
          mutation.invalidateDrafts();
          await _repo.snapshotCurrentSettings(expected);
          await _repo.setActiveProfileId(previous);
          await _repo.applyProfile(previous);
          return true;
        });
        if (restored && previous != expected) {
          state = state.copyWith(activeProfileId: previous);
          await _onProfileApplied();
        }
        return restored;
      });

  /// 互联「下载配置」：把收到的配置作为**新**配置落地（不覆盖任何既有配置），再走
  /// 与配置选择器同一条 [switchProfile] 切过去（issue #1997，所有者 2026-10-09 拍板：
  /// 下载完直接生效，不再让用户自己去「配置管理」里切）。
  ///
  /// 切换前的规矩与手动切换完全一致：当前配置的实时设置先快照回它自己那一份，在飞的
  /// 设置草稿随配置代次一起作废，切换后 [_onProfileApplied] 刷新偏好缓存 / 词典 /
  /// 阅读器设置。返回新配置的 id。
  Future<int> importAndSwitchProfile(String json) async {
    final int id = await importProfile(json);
    await switchProfile(id);
    return id;
  }

  /// 创建、复制的真实 id 和后态在同一个事务中取得，避免通过列表差集猜新 id。
  Future<int> writeNewProfile(
    String name, {
    int? copyFrom,
    Map<String, Object?>? undo,
  }) => _profileDraftCoordinator._runProfileMutation((
    _ProfileDraftMutation mutation,
  ) async {
    if (copyFrom == null) mutation.invalidateDrafts();
    final int written = await _repo.inProfileTransaction(() async {
      if (copyFrom == null && undo != null) {
        undo['previousId'] = await _repo.getActiveProfileId();
      }
      final int id = copyFrom == null
          ? await _createLocked(name)
          : await _copyLocked(copyFrom, name);
      if (undo != null) {
        undo['id'] = id;
        undo['expected'] = await _repo.profileUndoSignature(id);
      }
      return id;
    });
    state = state.copyWith(
      profiles: await _repo.getListedProfiles(),
      activeProfileId: await _repo.getActiveProfileId(),
    );
    return written;
  });

  Future<void> createProfile(String name) async {
    await writeNewProfile(name);
  }

  Future<int> _createLocked(String name) async {
    await _repo.snapshotCurrentSettings(await _repo.getActiveProfileId());
    final int id = await _repo.createProfile(name);
    await _repo.snapshotCurrentSettings(id);
    await _repo.setActiveProfileId(id);
    return id;
  }

  Future<void> copyProfile(int sourceId, String newName) async {
    await writeNewProfile(newName, copyFrom: sourceId);
  }

  Future<int> _copyLocked(int sourceId, String newName) async {
    if (sourceId == await _repo.getActiveProfileId()) {
      await _repo.snapshotCurrentSettings(sourceId);
    }
    return _repo.copyProfile(sourceId, newName);
  }

  Future<void> renameProfile(int id, String name) async {
    await _repo.renameProfile(id, name);
    state = state.copyWith(profiles: await _repo.getListedProfiles());
  }

  /// 删掉 [id] 会连带删掉的数据规模（确认框用）。[id] 承载共享复习库时抛
  /// [ProfileHostsSharedSrsLibraryException]（确认框写明原因、删除键不可点）。
  Future<ProfileDeletionImpact> deletionImpact(int id) async {
    if (await _repo.hostsSharedSrsLibrary(id)) {
      throw ProfileHostsSharedSrsLibraryException(id);
    }
    final ProfileDeletionCascade? cascade = _deletionCascade;
    if (cascade == null) return const ProfileDeletionImpact.none();
    final ProfileRow? target = _profileById(await _repo.getAllProfiles(), id);
    if (target == null) return const ProfileDeletionImpact.none();
    return cascade.impactOf(target);
  }

  /// 删 Profile，连带它在 srs.db 里的复习数据与媒体目录（反馈 8TaOy2i-lL）：先备份（失败抛
  /// [ProfileDeletionBackupException]，什么都不删），再删 `profiles` 行（主库外键级联其余），最后清复习数据。
  /// 承载共享复习库的那份不删，抛 [ProfileHostsSharedSrsLibraryException]。
  /// 只剩一个 Profile 或 [id] 不存在时不删，返回 null。
  Future<ProfileDeletionOutcome?> deleteProfile(int id) =>
      _profileDraftCoordinator._runProfileMutation((
        _ProfileDraftMutation mutation,
      ) async {
        final List<ProfileRow> before = await _repo.getAllProfiles();
        final ProfileRow? target = _profileById(before, id);
        if (target == null || before.length <= 1) return null;
        // 承载共享复习库的那份不删（备份 / 清理都不开始）。
        if (await _repo.hostsSharedSrsLibrary(id)) {
          throw ProfileHostsSharedSrsLibraryException(id);
        }
        final ProfileDeletionCleanup? cleanup = await _deletionCascade?.prepare(
          target,
        );

        // This repository read must happen after acquiring the same lock used
        // by switch/create/Save. State may still describe the previous Profile
        // while an earlier switch has already updated the repository.
        final int previousActiveId = await _repo.getActiveProfileId();
        final bool deletesActiveProfile = id == previousActiveId;
        if (deletesActiveProfile) {
          mutation.invalidateDrafts();
        }

        await _repo.deleteProfile(id);
        final profiles = await _repo.getListedProfiles();
        final activeId = await _repo.getActiveProfileId();
        state = state.copyWith(profiles: profiles, activeProfileId: activeId);
        if (deletesActiveProfile && activeId != previousActiveId) {
          await _onProfileApplied();
        }
        // 行删掉、当前 Profile 已切走之后再清：被删的若是当前 Profile，它的副本此刻才不再被界面使用。
        await cleanup?.run();
        return ProfileDeletionOutcome(
          impact: cleanup?.impact ?? const ProfileDeletionImpact.none(),
          backupPath: cleanup?.backupPath,
        );
      });

  /// 一次性存量扫描：清掉 srs.db 里不属于任何现存 Profile 的复习数据（先备份；扫完记标记，之后不再扫）。
  /// 进 Profile 管理时调用。失败时标记不写（下次进来再扫），错误照常抛给调用方。返回清掉的无主 uid 数。
  Future<int> sweepOrphanProfileData() async {
    final ProfileDeletionCascade? cascade = _deletionCascade;
    if (cascade == null) return 0;
    return _profileDraftCoordinator._runProfileMutation(
      (_ProfileDraftMutation _) async =>
          cascade.sweepOrphans(await _repo.getAllProfiles()),
    );
  }

  /// 组合 [id] 拆出的独立复习库并进共享库的预览（冲突表）；它没有独立库时 null。复习库打不开抛
  /// [SrsLibraryMergeUnavailableException]。
  Future<SrsLibraryMergePlan?> srsLibraryMergePlan(int id) async =>
      _libraryMerger?.plan(id);

  /// 按 [plan] 把独立复习库并进共享库（[resolutions]：冲突笔记保留哪一边，没列的保留共享库），之后组合 [plan] 的
  /// `srs.library` 恢复继承。在配置变更锁里做：快照写回不会把撤掉的拆分写回来。
  Future<SrsMergeResult> mergeSrsLibraryIntoShared(
    SrsLibraryMergePlan plan,
    Map<String, SrsMergeChoice> resolutions,
  ) {
    final SrsLibraryMerger? merger = _libraryMerger;
    if (merger == null) {
      throw StateError('merging review libraries is not wired');
    }
    return _profileDraftCoordinator._runProfileMutation(
      (_ProfileDraftMutation _) => merger.merge(
        plan,
        resolutions,
        restoreInheritance: () => _restoreSrsLibrary(plan.profileId),
      ),
    );
  }

  /// 补做内核已并完、组合还没恢复继承的合并（进 Profile 管理时与存量扫描一起调）。返回收尾了几条。
  Future<int> finishPendingSrsLibraryMerges() async {
    final SrsLibraryMerger? merger = _libraryMerger;
    if (merger == null) return 0;
    return _profileDraftCoordinator._runProfileMutation(
      (_ProfileDraftMutation _) =>
          merger.finishPending(restoreInheritance: _restoreSrsLibrary),
    );
  }

  Future<void> _restoreSrsLibrary(int profileId) =>
      _repo.combos.restoreInheritanceOf(profileId, FushiComboNode.srsLibrary);

  // ── 组合编辑（拍板台 design-combo-node-split 阶段 6）──────────────────
  //
  // 都在配置变更锁里做：激活配置的拆分 / 恢复要先把活偏好写回它，和切换配置的快照不能交错。

  /// 组合编辑页的数据（[ProfileRepository.loadComboEditor]）。
  @override
  Future<ComboEditorData?> loadComboEditor(int profileId) =>
      _repo.loadComboEditor(profileId);

  /// 「单独设置」节点 [nodeId]（复制此刻的生效值）。值不变，不用重新应用。
  @override
  Future<void> splitComboNode(int profileId, String nodeId) =>
      editComboNode(profileId, nodeId, split: true);

  @override
  Future<void> restoreComboNode(int profileId, String nodeId) =>
      editComboNode(profileId, nodeId, split: false);

  /// 「拆成独立复习库」。复习库列表随 `profile_settings` 变更自己重算（`srsLibrariesProvider`）。
  @override
  Future<void> splitComboSrsLibrary(int profileId) =>
      _profileDraftCoordinator._runProfileMutation(
        (_ProfileDraftMutation _) => _repo.splitComboSrsLibrary(profileId),
      );

  /// 作品的「最终生效值」表（[ProfileRepository.loadWorkComboTable]）。
  @override
  Future<WorkComboTable> loadWorkComboTable({
    required String bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
  }) => _repo.loadWorkComboTable(
    bookUid: bookUid,
    languageTag: languageTag,
    mediaType: mediaType,
  );

  /// 作品上直接「单独设置」节点 [nodeId]（[ProfileRepository.splitWorkNode]）。
  @override
  Future<void> splitWorkNode({
    required String bookUid,
    String? languageTag,
    required ProfileMediaKind? mediaType,
    required String nodeId,
    required String anonymousName,
  }) => editWorkComboNode(
    bookUid: bookUid,
    nodeId: nodeId,
    split: true,
    languageTag: languageTag,
    mediaType: mediaType,
    anonymousName: anonymousName,
  );

  @override
  Future<void> restoreWorkNode({
    required String bookUid,
    required String nodeId,
  }) => editWorkComboNode(bookUid: bookUid, nodeId: nodeId, split: false);

  /// 在配置锁和主库事务内采集真正的写前、写后拆分。UI 和控制通道共用。
  Future<void> editComboNode(
    int id,
    String node, {
    required bool split,
    void Function(ComboDocument, ComboDocument)? onChange,
  }) => _profileDraftCoordinator._runProfileMutation((
    _ProfileDraftMutation mutation,
  ) async {
    final bool applied = await _repo.inProfileTransaction(() async {
      final ComboDocument? before = onChange == null
          ? null
          : await _repo.comboSplitsOf(id);
      bool apply = false;
      if (split) {
        await _repo.splitComboNode(id, node);
      } else {
        apply = await _repo.restoreComboNode(id, node);
        if (apply) {
          mutation.invalidateDrafts();
          await _repo.applyProfile(id);
        }
      }
      if (before != null) onChange!(before, await _repo.comboSplitsOf(id));
      return apply;
    });
    if (applied) await _onProfileApplied();
  });

  Future<void> editWorkComboNode({
    required String bookUid,
    required String nodeId,
    required bool split,
    String? languageTag,
    ProfileMediaKind? mediaType,
    String? anonymousName,
    void Function(WorkComboSnapshot, WorkComboSnapshot)? onChange,
  }) => _profileDraftCoordinator._runProfileMutation(
    (_ProfileDraftMutation _) => _repo.inProfileTransaction(() async {
      final WorkComboSnapshot? before = onChange == null
          ? null
          : await _repo.workComboSnapshotOf(bookUid);
      if (split) {
        await _repo.splitWorkNode(
          bookUid: bookUid,
          languageTag: languageTag,
          mediaType: mediaType,
          nodeId: nodeId,
          anonymousName: anonymousName!,
        );
      } else {
        await _repo.restoreWorkNode(bookUid: bookUid, nodeId: nodeId);
      }
      if (before != null) {
        onChange!(before, await _repo.workComboSnapshotOf(bookUid));
      }
    }),
  );

  Future<bool> restoreComboFields(
    int id,
    String node,
    ComboDocument before,
    ComboDocument expected,
  ) => _profileDraftCoordinator._runProfileMutation((
    _ProfileDraftMutation mutation,
  ) async {
    final bool? apply = await _repo.inProfileTransaction(() async {
      final bool? reapply = await _repo.restoreComboFields(
        id,
        node,
        before,
        expected,
      );
      if (reapply == true) {
        mutation.invalidateDrafts();
        await _repo.applyProfile(id);
      }
      return reapply;
    });
    if (apply == true) await _onProfileApplied();
    return apply != null;
  });

  Future<bool> restoreWorkComboFields(
    String book,
    String node,
    WorkComboSnapshot before,
    WorkComboSnapshot expected,
  ) => _profileDraftCoordinator._runProfileMutation(
    (_ProfileDraftMutation _) =>
        _repo.restoreWorkComboFields(book, node, before, expected),
  );

  /// 作品上的匿名组合「存成组合」，之后出现在配置列表里。
  @override
  Future<void> saveWorkComboAs({
    required String bookUid,
    required String name,
  }) async {
    await _profileDraftCoordinator._runProfileMutation(
      (_ProfileDraftMutation _) =>
          _repo.saveWorkComboAs(bookUid: bookUid, name: name),
    );
    if (!mounted) return;
    state = state.copyWith(profiles: await _repo.getListedProfiles());
  }

  static ProfileRow? _profileById(List<ProfileRow> profiles, int id) {
    for (final ProfileRow p in profiles) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<void> setMediaTypeBinding(
    ProfileMediaKind mediaType,
    int? profileId,
  ) async {
    if (profileId == null) {
      await _repo.removeMediaTypeBinding(mediaType);
    } else {
      await _repo.setMediaTypeBinding(mediaType, profileId);
    }
    state = state.copyWith(
      mediaTypeBindings: await _repo.getAllMediaTypeBindings(),
    );
  }

  /// 绑定 / 解绑一种内容语言（[profileId] 为 null 即解绑）。[languageTag] 传任意
  /// 形态的 BCP-47 串，归一在 repository 层做。
  Future<void> setLanguageBinding(String languageTag, int? profileId) async {
    if (profileId == null) {
      await _repo.removeLanguageBinding(languageTag);
    } else {
      await _repo.setLanguageBinding(languageTag, profileId);
    }
    state = state.copyWith(
      languageBindings: await _repo.getAllLanguageBindings(),
    );
  }

  /// 本库最近一次组合迁移的报告（配置管理页「组合迁移报告」行）；没有时 null。
  Future<ComboMigrationReport?> comboMigrationReport() =>
      _repo.loadComboMigrationReport();

  Future<void> saveCurrentSettingsToActiveProfile() async {
    await _repo.snapshotCurrentSettings(state.activeProfileId);
  }

  /// 把指定 Profile 序列化成可分享的 JSON（凭据已剔除、字体绝对路径已剥离）。
  /// [fontsRootDirectory] 是本机 `custom_fonts/` 根，用于 A1 字体路径剥离。
  Future<String> exportProfile(int profileId, {String? fontsRootDirectory}) =>
      _repo.exportProfileToJson(
        profileId,
        fontsRootDirectory: fontsRootDirectory,
      );

  /// 从导出 JSON 导回一个 Profile。坏文件在写 DB 前抛 [ProfileImportException]。
  ///
  /// 默认新建 Profile（重名加后缀）；overwrite 模式覆盖 [targetProfileId]。
  /// 导入后刷新 Profile 列表；若覆盖的是当前激活 Profile，立即 [applyProfile]
  /// 并触发 [_onProfileApplied] 让设置生效。
  Future<int> importProfile(
    String json, {
    ProfileImportMode mode = ProfileImportMode.createNew,
    int? targetProfileId,
    Map<String, Object?>? undo,
  }) => _profileDraftCoordinator._runProfileMutation((
    _ProfileDraftMutation mutation,
  ) async {
    bool applied = false;
    final int writtenId = await _repo.inProfileTransaction(() async {
      final int active = await _repo.getActiveProfileId();
      if (mode == ProfileImportMode.overwrite &&
          targetProfileId != null &&
          undo != null) {
        undo['content'] = await _repo.exportProfileToJson(targetProfileId);
      }
      final int id = await _repo.importProfileFromJson(
        json,
        mode: mode,
        targetProfileId: targetProfileId,
      );
      if (mode == ProfileImportMode.overwrite && id == active) {
        mutation.invalidateDrafts();
        await _repo.applyProfile(id);
        applied = true;
      }
      if (undo != null) {
        undo['id'] = id;
        undo['expected'] = await _repo.profileUndoSignature(id);
      }
      return id;
    });
    state = state.copyWith(profiles: await _repo.getListedProfiles());
    if (applied) await _onProfileApplied();
    return writtenId;
  });

  /// AI 只可撤销它自己留下的状态。检查和写入在同一主库事务，整段还与
  /// 切换、导入和草稿保存互斥。独立复习库只要已有数据就保留，不执行级联清理。
  Future<bool> undoProfileWrite(Map<String, Object?> receipt) =>
      _profileDraftCoordinator._runProfileMutation((
        _ProfileDraftMutation mutation,
      ) async {
        final int id = receipt['id']! as int;
        final String expected = receipt['expected']! as String;
        final String? content = receipt['content'] as String?;
        final int? previous = receipt['previousId'] as int?;
        if (content == null) {
          final ProfileRow? target = await _repo.getProfileById(id);
          if (target == null || await _repo.hostsSharedSrsLibrary(id)) {
            return false;
          }
          final ProfileDeletionImpact? impact = await _deletionCascade
              ?.impactOf(target);
          if (impact?.hasSrsData == true) return false;
        }
        bool applied = false;
        final bool restored = await _repo.inProfileTransaction(() async {
          if (await _repo.profileUndoSignature(id) != expected) return false;
          final int active = await _repo.getActiveProfileId();
          if (content != null) {
            await _repo.importProfileFromJson(
              content,
              mode: ProfileImportMode.overwrite,
              targetProfileId: id,
            );
            if (active == id) {
              mutation.invalidateDrafts();
              await _repo.applyProfile(id);
              applied = true;
            }
          } else {
            if ((await _repo.getAllProfiles()).length <= 1 ||
                await _repo.hostsSharedSrsLibrary(id)) {
              return false;
            }
            if (previous != null) {
              if (active != id ||
                  previous == id ||
                  await _repo.getProfileById(previous) == null) {
                return false;
              }
              mutation.invalidateDrafts();
              await _repo.setActiveProfileId(previous);
              await _repo.applyProfile(previous);
              applied = true;
            } else if (active == id) {
              return false;
            }
            await _repo.deleteProfile(id);
          }
          return true;
        });
        if (!restored) return false;
        state = state.copyWith(
          profiles: await _repo.getListedProfiles(),
          activeProfileId: await _repo.getActiveProfileId(),
        );
        if (applied) await _onProfileApplied();
        return true;
      });
}

final fushiDatabaseProvider = Provider<FushiDatabase>((ref) {
  final appModel = ref.watch(appProvider);
  return appModel.database;
});

final profileRepositoryProvider = Provider<ProfileRepository>((ref) {
  final db = ref.watch(fushiDatabaseProvider);
  // 裸本机仓库（默认 = live Anki 设置存储）：快照 / 应用配置读写的是**激活配置**的 live
  // 设置，绝不能经制卡链（[ankiRepositoryProvider] 读的是叠了作品会话的存储）——否则在书里
  // 切配置会把作品配置的牌组快照进激活配置。
  final ankiRepo = ref.watch(platformServicesProvider).createAnkiRepository();
  return ProfileRepository(
    db,
    ankiRepo,
    // BUG-1994：回插被旧 prune 删掉的词典行时，「装没装」只认磁盘目录。
    isDictionaryInstalled: ref.read(appProvider).isDictionaryInstalledOnDisk,
    // 组合迁移（ensureDefaultProfile 里归一，旧备份恢复后也在这里收敛）。
    srsUserData: ref.read(appProvider).comboSrsUserData,
    comboMigrationBackupDirectory: AppModel.comboMigrationBackupDirectory,
    // 辅助进程（`:popup` 等）只读：组合格式的一次性改写只由主进程做。
    normalizesCombos: !ref.read(appProvider).isAuxiliaryProcess,
  );
});

/// 临时 UI 草稿所绑定的 Profile 应用代次。
///
/// 它刻意独立于 [ProfileViewModel] 的异步初始加载：首次加载期间
/// `activeProfileId` 会从 -1 变成真实 id，但 AppModel 并未切换 Profile，
/// 因而不应误杀用户刚输入的草稿。只有真正应用/替换 Profile 的操作才轮换
/// 这个对象。它还串行化 Profile 应用与草稿保存，封住单次 scope guard 后的
/// 异步交叉写入窗口。
final profileDraftCoordinatorProvider = Provider<ProfileDraftCoordinator>(
  (ref) => ProfileDraftCoordinator(),
);

final profileViewModelProvider =
    StateNotifierProvider<ProfileViewModel, ProfileUiState>((ref) {
      final repo = ref.watch(profileRepositoryProvider);
      final ProfileDraftCoordinator profileDraftCoordinator = ref.watch(
        profileDraftCoordinatorProvider,
      );
      // 另一个进程 / engine 改过偏好（常驻的 `:popup` / 悬浮词典）：激活配置可能被主 app
      // 切走了，本视图模型里的配置列表与激活 id 都要重读（fiwDIpFep7）。本进程自己切配置
      // 不走这条——那是本视图模型正在做的事。
      ref.watch(prefsSnapshotEpochProvider(PrefsSnapshotCause.crossProcess));
      // 配置已写进 `preferences`：发一次「偏好快照替换」。从偏好派生的一切（主题、快捷键、
      // Anki 后端与仓库链、词典元数据、统计日界……）各自登记过，由 [PrefsCore] 重放——
      // 这里没有、也不该有「切完要刷新谁」的名单。
      Future<void> onApplied() => ref
          .read(preferencesRepositoryProvider)
          .refreshFromDb(PrefsSnapshotCause.profileSwitch);

      // 游戏会话的进入在启动之后才发起，那时本 provider 可能已因切配置重建、本 ref 已失效，
      // 所以经容器（比单个 provider 活得长）去取 App。取值仍是用到时才取：构建视图模型
      // 不顺带建 AppModel——只看配置列表的宿主（查词弹窗顶栏的制卡目标按钮等）不依赖它。
      final ProviderContainer container = ref.container;
      return ProfileViewModel(
        repo,
        onApplied,
        profileDraftCoordinator,
        deletionCascade: srsProfileCleanupFor(ref),
        libraryMerger: _srsLibraryMergerFor(ref),
        onWorkScopeSettled: () =>
            container.read(preferencesRepositoryProvider).core.settled,
      );
    });

/// 手动「合并进共享复习库」的 App 装配：srs.db 只在复习模块开着、或文件已经存在时打开（同删配置的级联清理）。
/// 放在这里而不是 `srs_library_merge.dart`：那边只收注入的依赖，不 import AppModel（BUG-5423）。
SrsLibraryMerger _srsLibraryMergerFor(Ref ref) => SrsLibraryMerger(
  SrsLibraryMergeDeps(
    storage: () => ref.read(appProvider).srsStorageForBackup(),
    activeStore: () async => ref.read(srsModuleEnabledProvider)
        ? ref.read(srsStoreProvider.future)
        : null,
    releaseForeign: (String uid) =>
        ref.read(srsProfileStoresProvider).release(uid),
    supportRoot: () => ref.read(srsSupportRootProvider)(),
    libraries: () => loadComboSrsLibraries(ref.read(appProvider).database),
    profiles: () => ref.read(appProvider).database.getAllProfiles(),
    isMainProcess: () => ref.read(srsGen4IsMainProcessProvider),
  ),
);

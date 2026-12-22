/// 复习库安全重建（拍板 pr5320-ask2）的 app 侧装配：任务与发现都在 engine 的 [SrsRebuildService]（与无头服务端同一份），这里只给它
/// app 的锁、位置与媒体目录，并在复习页里问用户。
///
/// - **要核对哪些位置**（[srsRebuildChannelLocations] + [SrsSyncScheduler.runRebuild]）：此刻启用着的全部同步通道、本机当互联主机时
///   自己的目录、用户加的文件夹。配置过却连不上的通道也算在内（拦下），不能当它不存在就换库；用户在「存储位置」里关掉的不算。
/// - **锁**：与常规同步互斥（先 [runExclusiveWithSync] 后调度器的串行队列，同常规轮次）。期间别的同步排队等它，答题与编辑照常落本机库。
/// - **发现别的设备重建好的库**：每一份只弹窗问一次（记在偏好里），没答应的留在「同步与历史」里随时可以切换。跟过去之前内核核对
///   出本机独有的内容、或里面有本机没确认的设备写的东西，再把数目与设备给用户看一次。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:fushi_engine/srs/srs_rebuild_manifest.dart';
import 'package:fushi_engine/srs/srs_rebuild_service.dart';
import 'package:fushi_engine/srs/srs_unavailable.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart' show kSrsRebuildAskedPref;
import 'package:fushi/src/srs/srs_directory_key.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_sync_scheduler.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 当前复习库的重建状态：做到一半的、保留着的旧库。库没就绪 = null。任务结束 / 换回 / 删除之后由
/// [SrsRebuildController] 的 `onLibrariesChanged` 作废重读。
final AutoDisposeFutureProvider<SrsRebuildState?> srsRebuildStateProvider =
    FutureProvider.autoDispose<SrsRebuildState?>((
      AutoDisposeFutureProviderRef<SrsRebuildState?> ref,
    ) async {
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      return store == null ? null : srsRebuildState(store);
    });

/// 连不上、认不出身份的通道位置的 id 前缀（后面是后端种类）。
const String kSrsUnreachableChannelPrefix = 'channel:';

/// 启用着的同步通道作为重建要核对的位置。[typeLabel] 给连不上的那些一个人读名。
Future<List<SrsRebuildLocation>> srsRebuildChannelLocations(
  SyncRepository repo, {
  required bool Function(String locationId) disabled,
  required SrsLocationKey? Function(String locationId) keyOf,
  required String Function(SyncBackendType type) typeLabel,
}) async {
  final List<SrsRebuildLocation> out = <SrsRebuildLocation>[];
  for (final SyncChannel c in await enabledSyncChannelBackends(repo)) {
    final SyncRemote backend = c.backend;
    String? key;
    bool signedIn = false;
    Object failure = StateError('the account at this location is not known');
    try {
      await backend.restoreAuth(repo);
      signedIn = await backend.isAuthenticated;
      if (signedIn) key = await srsDirectoryKeyOf(backend, repo);
    } on Exception catch (e) {
      failure = e;
    }
    if (key == null) {
      if (!signedIn && !await repo.hasStoredBackendConfig(c.type)) continue;
      out.add(
        SrsRebuildLocation(
          id: '$kSrsUnreachableChannelPrefix${c.type.name}',
          title: typeLabel(c.type),
          open: () async => throw SyncBackendError('$failure'),
        ),
      );
      continue;
    }
    if (disabled(key)) continue;
    out.add(
      SrsRebuildLocation(
        id: key,
        open: () async => srsLocationBackendOf(backend),
        key: keyOf(key),
        hostSupportsRebuild: srsRebuildHostCheck(backend),
      ),
    );
  }
  return out;
}

/// app 里的重建任务、发现与询问；界面听它（任务 / 发现变了就通知）。
class SrsRebuildController extends ChangeNotifier {
  SrsRebuildController({
    required Future<SrsDbStore?> Function() readStore,
    required Future<Directory?> Function() readMediaRoot,
    required SrsSyncScheduler Function() sync,
    required Future<List<SrsRebuildLocation>> Function() channels,
    required Future<String> Function(SrsDbStore store) profileName,
    required PreferencesRepository Function() prefs,
    required BuildContext? Function() dialogContext,
    required bool Function() canAsk,
    void Function()? onLibrariesChanged,
    Future<T> Function<T>(Future<T> Function() body)? exclusive,
    this.lookEvery = SrsRebuildService.kLookEvery,
  }) : _readStore = readStore,
       _readMediaRoot = readMediaRoot,
       _sync = sync,
       _channels = channels,
       _profileName = profileName,
       _prefs = prefs,
       _dialogContext = dialogContext,
       _canAsk = canAsk,
       _onLibrariesChanged = onLibrariesChanged,
       _exclusive = exclusive ?? runExclusiveWithSync;

  final Future<SrsDbStore?> Function() _readStore;
  final Future<Directory?> Function() _readMediaRoot;
  final SrsSyncScheduler Function() _sync;
  final Future<List<SrsRebuildLocation>> Function() _channels;
  final Future<String> Function(SrsDbStore store) _profileName;
  final PreferencesRepository Function() _prefs;

  /// 弹窗用的 context；此刻没有界面 = null。
  final BuildContext? Function() _dialogContext;

  /// 用户此刻在复习标签页、没在答题：可以打断他问一句。
  final bool Function() _canAsk;
  final void Function()? _onLibrariesChanged;
  final Future<T> Function<T>(Future<T> Function() body) _exclusive;

  /// 同一个位置隔多久才再看一次（测试给零）。
  final Duration lookEvery;

  late final SrsRebuildService service = SrsRebuildService(
    openStore: _requireStore,
    run:
        <T>(
          Future<T> Function(SrsLibraryRebuild rebuild) body, {
          required void Function(SrsRebuildProgress progress) onProgress,
          required bool Function() shouldStop,
        }) => _exclusive(() async {
          final SrsDbStore store = await _requireStore();
          return _sync().runRebuild(
            body,
            store: store,
            channels: await _channels(),
            mediaRoot: await _readMediaRoot(),
            profileName: await _profileName(store),
            onProgress: onProgress,
            shouldStop: shouldStop,
          );
        }),
    exclusive: (Future<void> Function() body) =>
        _exclusive(() => _sync().exclusively(body)),
    onChanged: _changed,
    lookEvery: lookEvery,
    onError: (Object e, StackTrace stack) =>
        ErrorLogService.instance.log('SrsRebuild', e, stack),
  );

  Future<SrsDbStore> _requireStore() async {
    final SrsDbStore? s = await _readStore();
    if (s == null) throw const SrsUnavailableException.noStore();
    return s;
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  SrsRebuildEnd? _endSeen;

  void _changed() {
    if (_disposed) return;
    final SrsRebuildEnd? end = service.job.end;
    if (!service.job.running && !identical(end, _endSeen)) {
      _onLibrariesChanged?.call();
    }
    _endSeen = end;
    notifyListeners();
  }

  String? _profile;

  /// 对着 [store] 这份库的任务与发现：换了配置就把上一份库的清掉。
  SrsRebuildService serviceFor(SrsDbStore store) {
    if (_profile != store.profileUid && !service.job.running) {
      final bool had = _profile != null;
      _profile = store.profileUid;
      if (had) service.reset();
    }
    return service;
  }

  /// 一个位置同步成功之后（在同步锁里）：看有没有别的设备重建好的，有就在合适的时候问用户。
  Future<void> look(
    String locationId,
    SyncAssetStore location,
    SrsDbStore store,
  ) async {
    await serviceFor(store).look(locationId, location, store);
    maybeAsk();
  }

  Set<String> get _asked => <String>{
    for (final String c in _prefs().get(kSrsRebuildAskedPref).split(','))
      if (c.isNotEmpty) c,
  };

  bool _asking = false;

  /// 发现了没问过的重建库、用户又在复习页闲着：问一次。
  void maybeAsk() {
    final SrsRebuildManifest? m = service.found;
    final SrsRebuildTarget? at = service.foundFor;
    if (m == null || at == null || _asking || _disposed || service.job.running)
      return;
    if (!_canAsk() || _asked.contains(m.collection)) return;
    final BuildContext? context = _dialogContext();
    if (context == null || !context.mounted) return;
    unawaited(() async {
      try {
        await askFollow(context, at, m);
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log('SrsRebuild.ask', e, stack);
      }
    }());
  }

  /// 问 [at] 这份库要不要跟到 [m]；答应了就跟，途中要用户看的再问一次。
  Future<void> askFollow(
    BuildContext context,
    SrsRebuildTarget at,
    SrsRebuildManifest m,
  ) async {
    if (_asking) return;
    _asking = true;
    try {
      final bool ok = await showFushiConfirmDialog(
        context: context,
        title: t.srs_rebuild_found_title,
        message: <String>[
          srsRebuildFoundText(m),
          if (!m.authorTrusted) t.srs_rebuild_found_untrusted,
          t.srs_rebuild_found_body,
        ].join('\n\n'),
        confirmLabel: t.srs_rebuild_found_switch,
        cancelLabel: t.srs_sync_profile_conflict_later,
        icon: FushiIcons.cloudSync,
      );
      await _prefs().set(
        kSrsRebuildAskedPref,
        <String>{..._asked, m.collection}.join(','),
      );
      if (ok) await _follow(at, m.collection);
    } finally {
      _asking = false;
    }
  }

  /// 用户给 [at] 这份库点了「重建」（或接着做）。
  Future<void> start(SrsRebuildTarget at) async {
    final SrsRebuildEnd end = await _attempt(() async {
      serviceFor(await _requireStore());
      return service.start(at);
    });
    if (end case SrsRebuildEnded(
      outcome: SrsRebuildFollow(:final SrsRebuildManifest manifest),
    )) {
      // 别的设备先重建好了：不另建一份，问用户跟不跟。
      final BuildContext? context = _dialogContext();
      if (context != null && context.mounted) {
        await askFollow(context, at, manifest);
      }
      return;
    }
    _report(end);
  }

  /// 把等用户看的（[SrsRebuildService.review]）再给他看一次；没有就从头跟。
  Future<void> resumeFollow(BuildContext context) async {
    final SrsRebuildTarget? at = service.foundFor;
    if (at == null) return;
    final SrsRebuildReview? r = service.review;
    if (r == null) {
      final SrsRebuildManifest? m = service.found;
      if (m != null) await askFollow(context, at, m);
      return;
    }
    if (_asking) return;
    _asking = true;
    try {
      await _confirmReview(context, at, r);
    } finally {
      _asking = false;
    }
  }

  Future<void> _follow(
    SrsRebuildTarget at,
    String collection, {
    String? reviewed,
  }) async {
    final SrsRebuildEnd end = await _attempt(
      () => service.follow(at, collection, reviewed: reviewed),
    );
    if (end case SrsRebuildEnded(outcome: final SrsRebuildReview r)) {
      final BuildContext? context = _dialogContext();
      if (context == null || !context.mounted || !_canAsk()) {
        FushiToast.show(
          msg: t.srs_rebuild_review_pending,
          severity: ToastSeverity.warning,
        );
        return;
      }
      await _confirmReview(context, at, r);
      return;
    }
    _report(end);
  }

  /// 本机独有的与没确认的设备给用户看；确认只对这一次看到的算数（[SrsRebuildReview.code]）。
  Future<void> _confirmReview(
    BuildContext context,
    SrsRebuildTarget at,
    SrsRebuildReview r,
  ) async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.srs_rebuild_review_title,
      message: srsRebuildReviewText(r),
      confirmLabel: t.srs_rebuild_review_action,
      cancelLabel: t.srs_sync_profile_conflict_later,
      icon: FushiIcons.warning,
      destructive: r.changesContent,
    );
    if (ok) await _follow(at, r.collection, reviewed: r.code);
  }

  Future<SrsRebuildEnd> _attempt(Future<SrsRebuildEnd> Function() run) async {
    try {
      return await run();
    } on Exception catch (e) {
      return SrsRebuildFailed(e);
    }
  }

  void _report(SrsRebuildEnd end) {
    final (String, ToastSeverity) said = switch (end) {
      SrsRebuildCancelled() => (t.srs_rebuild_cancelled, ToastSeverity.info),
      SrsRebuildFailed(
        error: SrsRebuildChanged() || SrsRebuildNothingFound(),
      ) =>
        (t.srs_rebuild_changed, ToastSeverity.warning),
      SrsRebuildFailed(error: SrsRebuildInProgress()) => (
        t.srs_rebuild_running,
        ToastSeverity.warning,
      ),
      SrsRebuildFailed(:final Object error) => (
        t.srs_rebuild_failed(error: '$error'),
        ToastSeverity.error,
      ),
      SrsRebuildEnded(:final SrsRebuildOutcome outcome) => switch (outcome) {
        SrsRebuildSwitched() => (t.srs_rebuild_done, ToastSeverity.success),
        SrsRebuildWaiting() => (
          t.srs_rebuild_blocked_title,
          ToastSeverity.warning,
        ),
        SrsRebuildBusy() ||
        SrsRebuildFollow() ||
        SrsRebuildReview() => (t.srs_rebuild_busy, ToastSeverity.warning),
      },
    };
    FushiToast.show(msg: said.$1, severity: said.$2);
  }

  Future<void> cancel(SrsRebuildTarget at) => service.cancel(at);

  /// [at]（确认时给用户看的那份库）换回保留的旧库 / 删掉保留的旧库 [collections]；[SrsRebuildInProgress]、[SrsRebuildChanged]
  /// 与失败由调用方提示。
  Future<void> revert(
    SrsRebuildTarget at,
    String collection, {
    String? reviewed,
  }) async {
    await service.revert(at, collection, reviewed: reviewed);
    _onLibrariesChanged?.call();
  }

  /// [at] 这份库里等用户决定的：先同步，看过最新的（[reviewed]）才清掉。
  Future<int> clearPending(SrsRebuildTarget at, {String? reviewed}) async {
    try {
      return await service.clearPending(at, reviewed: reviewed);
    } finally {
      _onLibrariesChanged?.call();
    }
  }

  /// [at] 这份库里等用户决定的留着、不再问。
  Future<int> keepPending(
    SrsRebuildTarget at, {
    required String reviewed,
  }) async {
    final int n = await service.keepPending(at, reviewed: reviewed);
    _onLibrariesChanged?.call();
    return n;
  }

  Future<int> discard(SrsRebuildTarget at, List<String> collections) async {
    final int n = await service.discard(at, collections);
    _onLibrariesChanged?.call();
    return n;
  }
}

/// 「在 X 上重建 · 笔记 N、复习 M」。设备名是对方自报的，只显示。
String srsRebuildFoundText(SrsRebuildManifest m) =>
    '${t.srs_rebuild_found_row(device: m.deviceName.isEmpty ? t.srs_sync_departure_unknown_device : m.deviceName)}\n'
    '${t.srs_rebuild_found_counts(notes: m.notes, reviews: m.reviews)}';

String srsRebuildReviewText(SrsRebuildReview r) => <String>[
  if (r.losesContent)
    t.srs_rebuild_review_missing(
      notes: r.missing['notes'] ?? 0,
      edits: r.missing['edits'] ?? 0,
      reviews: r.missing['reviews'] ?? 0,
      lookups: r.missing['lookups'] ?? 0,
      changed: r.missing['changed'] ?? 0,
    ),
  if (r.returning > 0) t.srs_rebuild_review_returning(count: r.returning),
  if (r.rewritten > 0) t.srs_rebuild_review_rewritten(count: r.rewritten),
  if (r.untrusted.isNotEmpty)
    t.srs_rebuild_review_untrusted(
      names: <String>[
        for (final SrsRebuildAuthor a in r.untrusted)
          a.name.isEmpty ? t.srs_sync_departure_unknown_device : a.name,
      ].join(', '),
    ),
].join('\n\n');

String srsRebuildStepText(SrsRebuildProgress? p) => switch (p?.step) {
  null || SrsRebuildStep.check => t.srs_rebuild_step_check,
  SrsRebuildStep.build => t.srs_rebuild_step_build,
  SrsRebuildStep.upload => t.srs_rebuild_step_upload,
  SrsRebuildStep.verify => t.srs_rebuild_step_verify,
  SrsRebuildStep.media => t.srs_rebuild_step_media,
  SrsRebuildStep.switching => t.srs_rebuild_step_switching,
};

String srsRebuildBlockText(SrsRebuildBlock b) => switch (b) {
  SrsRebuildBlock.offline => t.srs_rebuild_block_offline,
  SrsRebuildBlock.hostTooOld => t.srs_rebuild_block_host_old,
  SrsRebuildBlock.needsKey => t.srs_rebuild_block_needs_key,
  SrsRebuildBlock.notVerified => t.srs_rebuild_block_not_verified,
};

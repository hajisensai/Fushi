/// 复习库安全重建的宿主共用层（拍板 pr5320-ask2）：一次只跑一个任务、记着进度与结果、记着在同步位置上发现的别的设备重建好的
/// 库。app 的设置页与弹窗、无头服务端的自动跟随、控制通道（`srs.rebuild.*`）都只经它，不各自拼一套。
///
/// - 做什么在 `srs_library_rebuild.dart`，本层不碰内容；宿主给 [SrsRebuildRunner]：在自己的同步互斥里、带着此刻启用的
///   全部位置建一个 [SrsLibraryRebuild]。
/// - 发现（[look]）：每轮同步成功之后由宿主调，隔 [lookEvery] 才真的去看一次。清单没有签名，发现了只是记下来：app 问用户，
///   服务端按「没有独有内容才自动跟过去」办。
/// - 旧库一律保留；删除只有 [discard]（用户确认过）。
library;

import 'dart:async';

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:fushi_engine/srs/srs_rebuild_manifest.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';

/// 互联主机在 `GET /api/capabilities` 声明的能力位：它认得重建库的命名空间（通知、改名、清理都跟得上），别的设备才可以经它
/// 重建。没有这个键的主机要先升级。
const String kSrsRebuildCapability = 'srsRebuildV1';

/// 在宿主的同步互斥里跑一次 [body]。
typedef SrsRebuildRunner =
    Future<SrsRebuildOutcome> Function(
      Future<SrsRebuildOutcome> Function(SrsLibraryRebuild rebuild) body, {
      required void Function(SrsRebuildProgress progress) onProgress,
      required bool Function() shouldStop,
    });

/// 在做哪一件。
enum SrsRebuildAction { rebuild, follow }

/// 一次任务怎么结束的。
sealed class SrsRebuildEnd {
  const SrsRebuildEnd();
}

final class SrsRebuildEnded extends SrsRebuildEnd {
  const SrsRebuildEnded(this.outcome);

  final SrsRebuildOutcome outcome;
}

/// 用户取消了；暂存的那份已经丢掉。
final class SrsRebuildCancelled extends SrsRebuildEnd {
  const SrsRebuildCancelled();
}

final class SrsRebuildFailed extends SrsRebuildEnd {
  const SrsRebuildFailed(this.error);

  final Object error;
}

/// 任务此刻的样子（不可变，界面与控制通道都只读它）。
class SrsRebuildJob {
  const SrsRebuildJob({
    this.action,
    this.running = false,
    this.cancelling = false,
    this.progress,
    this.end,
  });

  /// 正在做 / 上次做的；本进程还没做过为 null。
  final SrsRebuildAction? action;
  final bool running;
  final bool cancelling;
  final SrsRebuildProgress? progress;

  /// 上次怎么结束的；在跑时为 null。
  final SrsRebuildEnd? end;

  Map<String, Object?> toJson() => <String, Object?>{
    'running': running,
    'action': ?action?.name,
    if (cancelling) 'cancelling': true,
    if (progress case final SrsRebuildProgress p
        when running) ...<String, Object?>{
      'step': p.step.name,
      'location': ?p.location?.id,
      if (p.total > 0) ...<String, Object?>{'done': p.done, 'total': p.total},
    },
    if (end case final SrsRebuildEnd e) 'result': srsRebuildEndJson(e),
  };
}

/// 缺原文的媒体在回包里最多列几个名字（`count` 是总数）。
const int kSrsRebuildMissingMediaListed = 100;

/// 结果的机读形状。
Map<String, Object?> srsRebuildEndJson(SrsRebuildEnd end) => switch (end) {
  SrsRebuildCancelled() => const <String, Object?>{'state': 'cancelled'},
  SrsRebuildFailed(:final Object error) => <String, Object?>{
    'state': 'failed',
    'error': '$error',
  },
  SrsRebuildEnded(:final SrsRebuildOutcome outcome) => switch (outcome) {
    SrsRebuildSwitched() => <String, Object?>{
      'state': 'switched',
      'collection': outcome.manifest.collection,
      'retained': outcome.retained,
      'missingMedia': <String, Object?>{
        'count': outcome.missingMedia.length,
        'names': outcome.missingMedia
            .take(kSrsRebuildMissingMediaListed)
            .toList(),
      },
    },
    SrsRebuildWaiting(:final List<SrsRebuildBlocked> blocked) =>
      <String, Object?>{
        'state': 'waiting',
        'blocked': <Map<String, Object?>>[
          for (final SrsRebuildBlocked b in blocked)
            <String, Object?>{
              'location': b.location.id,
              'reason': b.reason.name,
              'detail': b.detail,
            },
        ],
      },
    SrsRebuildMissing(:final Map<String, int> counts) => <String, Object?>{
      'state': 'needsConfirmation',
      'missing': counts,
    },
    SrsRebuildFollow(:final SrsRebuildManifest manifest) => <String, Object?>{
      'state': 'alreadyRebuilt',
      'collection': manifest.collection,
    },
    SrsRebuildBusy() => const <String, Object?>{'state': 'busy'},
  },
};

/// 已有任务在跑。
class SrsRebuildInProgress implements Exception {
  const SrsRebuildInProgress();

  @override
  String toString() => 'a review library rebuild is already running';
}

/// 没有可以跟过去的重建库（还没发现，或已经不再适用）。
class SrsRebuildNothingFound implements Exception {
  const SrsRebuildNothingFound();

  @override
  String toString() => 'no rebuilt review library was found';
}

class SrsRebuildService {
  SrsRebuildService({
    required Future<SrsDbStore> Function() openStore,
    required SrsRebuildRunner run,
    required Future<void> Function(Future<void> Function() body) exclusive,
    void Function()? onChanged,
    void Function(Object error, StackTrace stack)? onError,
    DateTime Function()? clock,
    this.lookEvery = kLookEvery,
  }) : _openStore = openStore,
       _run = run,
       _exclusive = exclusive,
       _onChanged = onChanged,
       _onError = onError,
       _clock = clock ?? DateTime.now;

  final Future<SrsDbStore> Function() _openStore;
  final SrsRebuildRunner _run;

  /// 宿主的同步互斥（换绑不能插在一轮同步中间）。
  final Future<void> Function(Future<void> Function() body) _exclusive;

  /// [job] / [found] 变了。
  final void Function()? _onChanged;
  final void Function(Object error, StackTrace stack)? _onError;
  final DateTime Function() _clock;

  /// 同一个位置隔多久才再看一次有没有别的设备重建好的（每轮同步都会问到，看一次要列一次目录）。位置是本机目录的给零。
  static const Duration kLookEvery = Duration(minutes: 10);
  final Duration lookEvery;

  SrsRebuildJob get job => _job;
  SrsRebuildJob _job = const SrsRebuildJob();

  /// 发现的、取代了本机现在这份库的重建库。
  SrsRebuildManifest? get found => _found;
  SrsRebuildManifest? _found;
  String? _foundAt;

  /// 本机独有的内容条数（跟过去之前核对出来的）：等用户确认时有。
  Map<String, int>? get missing => switch (_job.end) {
    SrsRebuildEnded(outcome: SrsRebuildMissing(:final Map<String, int> counts))
        when _job.action == SrsRebuildAction.follow =>
      counts,
    _ => null,
  };

  Future<void>? _task;

  /// 在跑的那一次结束（没有在跑的立刻完成）。
  Future<void> get settled => _task ?? Future<void>.value();

  final Map<String, DateTime> _lookedAt = <String, DateTime>{};

  void _set(SrsRebuildJob next) {
    _job = next;
    _onChanged?.call();
  }

  /// 另建一份、核对、切换（做到一半的接着做）。已有任务在跑抛 [SrsRebuildInProgress]。
  Future<SrsRebuildEnd> start() => _begin(
    SrsRebuildAction.rebuild,
    (SrsLibraryRebuild r) async => r.rebuild(),
  );

  /// 跟到 [found] 那一份。[allowMissing]：用户看过条数、确认本机独有的只留在保留的旧库里。
  Future<SrsRebuildEnd> follow({bool allowMissing = false}) {
    final SrsRebuildManifest? m = _found;
    if (m == null) throw const SrsRebuildNothingFound();
    return _begin(
      SrsRebuildAction.follow,
      (SrsLibraryRebuild r) => r.receive(m, allowMissing: allowMissing),
    );
  }

  Future<SrsRebuildEnd> _begin(
    SrsRebuildAction action,
    Future<SrsRebuildOutcome> Function(SrsLibraryRebuild rebuild) body,
  ) {
    if (_job.running) throw const SrsRebuildInProgress();
    _set(SrsRebuildJob(action: action, running: true));
    final Future<SrsRebuildEnd> f = _drive(action, body);
    _task = f.then<void>((_) {});
    return f;
  }

  Future<SrsRebuildEnd> _drive(
    SrsRebuildAction action,
    Future<SrsRebuildOutcome> Function(SrsLibraryRebuild rebuild) body,
  ) async {
    SrsRebuildEnd end;
    bool switched = false;
    try {
      final SrsRebuildOutcome o = await _run(
        body,
        onProgress: (SrsRebuildProgress p) {
          if (!_job.running) return;
          _set(
            SrsRebuildJob(
              action: action,
              running: true,
              cancelling: _job.cancelling,
              progress: p,
            ),
          );
        },
        shouldStop: () => _job.cancelling,
      );
      end = SrsRebuildEnded(o);
      switched = o is SrsRebuildSwitched;
      if (switched) _forget();
      if (o is SrsRebuildFollow) _found = o.manifest;
    } on Object catch (e, stack) {
      // 取消时暂存的那份已经丢掉，正在跑的一步自然做不下去，不是出错。
      if (!_job.cancelling) _onError?.call(e, stack);
      end = SrsRebuildFailed(e);
    }
    // 取消得太晚、已经换好的照实报换好了。
    if (_job.cancelling && !switched) {
      end = const SrsRebuildCancelled();
      try {
        // 取消的那一刻可能正要新建一份：再丢一次。
        await srsAbortRebuild(await _openStore());
      } on Object catch (e, stack) {
        _onError?.call(e, stack);
      }
    }
    _task = null;
    _set(SrsRebuildJob(action: action, end: end));
    return end;
  }

  /// 取消在跑的任务，或丢掉以前做到一半留下的；原库不受影响。
  Future<void> cancel() async {
    if (_job.running) {
      _set(
        SrsRebuildJob(
          action: _job.action,
          running: true,
          cancelling: true,
          progress: _job.progress,
        ),
      );
    }
    await srsAbortRebuild(await _openStore());
  }

  /// 换回保留着的旧库 [collection]。
  Future<void> revert(String collection) async {
    if (_job.running) throw const SrsRebuildInProgress();
    await _exclusive(
      () async => srsRevertRebuild(await _openStore(), collection),
    );
    _forget();
    _job = const SrsRebuildJob();
    _onChanged?.call();
  }

  /// 用户确认后删掉保留着的旧库（[collection] 为 null = 全部）；返回删了几份。
  Future<int> discard([String? collection]) async {
    if (_job.running) throw const SrsRebuildInProgress();
    late int n;
    await _exclusive(() async {
      n = await srsDiscardRetained(await _openStore(), collection);
    });
    _onChanged?.call();
    return n;
  }

  /// 一轮同步成功之后看一眼这个位置上有没有别的设备重建好的库；返回此刻该处理的那份。看不成不算这一轮失败。
  Future<SrsRebuildManifest?> look(
    String locationId,
    SyncAssetStore location,
    SrsDbStore store,
  ) async {
    if (_job.running) return null;
    final DateTime now = _clock();
    final DateTime? last = _lookedAt[locationId];
    if (last != null && now.difference(last) < lookEvery) return _found;
    try {
      final SrsRebuildManifest? m = await srsFindRebuild(
        location,
        await srsRebuildState(store),
      );
      _lookedAt[locationId] = now;
      if (m != null) {
        if (m.collection != _found?.collection) {
          _found = m;
          _foundAt = locationId;
          _onChanged?.call();
        }
      } else if (_foundAt == locationId && _found != null) {
        _found = null;
        _foundAt = null;
        _onChanged?.call();
      }
    } on Exception catch (e, stack) {
      _onError?.call(e, stack);
    }
    return _found;
  }

  /// 换了 profile：发现的与结果都是上一份库的。
  void reset() {
    if (_job.running) return;
    _forget();
    _set(const SrsRebuildJob());
  }

  void _forget() {
    _found = null;
    _foundAt = null;
    _lookedAt.clear();
  }

  /// 状态的机读形状：任务、发现的重建库、做到一半的、保留着的旧库。
  Future<Map<String, Object?>> statusJson(SrsDbStore store) async {
    final SrsRebuildState s = await srsRebuildState(store);
    final SrsRebuildManifest? f = _found;
    return <String, Object?>{
      'collection': s.own.collection,
      ..._job.toJson(),
      'unfinished': !_job.running && s.stagingUid != null,
      if (f != null)
        'found': <String, Object?>{
          'collection': f.collection,
          'device': f.deviceName,
          'profile': f.profileName,
          'notes': f.notes,
          'reviews': f.reviews,
          'at': f.at,
          'missing': ?missing,
        },
      'retained': <Map<String, Object?>>[
        for (final SrsRetainedLibrary r in s.retained)
          <String, Object?>{
            'collection': r.collection,
            'notes': r.notes,
            'bytes': r.bytes,
            'at': r.at,
            'revertable': r.revertable,
          },
      ],
    };
  }
}

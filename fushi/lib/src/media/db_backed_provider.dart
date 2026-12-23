/// 「值由数据库算出来」的 [FutureProvider] 的唯一写法：装载 + 按表失效。
///
/// 此前这类 provider 整体 `watch(appProvider)`，任何偏好 / 主题 / 同步宿主的通知都把整架
/// 查询重跑一遍；反过来真正改了数据的写口（同步落库、ctl / AI 操作、别的页面）却要各自
/// 记得 `ref.invalidate`，漏了也常被下一次无关通知顺带盖过去。这里改成由数据自己说话：
/// 只订库句柄（`fushiDatabaseProvider`）+ 它读过的表。
library;

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';

/// 一张表的「内容戳」：表被写后重算，与装载时那份相等就不重载。
typedef DbStamp = Future<Object?> Function();

/// 库表之外的失效源：收下「数据变了」回调，返回退订函数。
typedef StaleSignal = void Function() Function(void Function() onStale);

/// 跑 [load] 并把 [ref] 所在的 provider 挂到它依赖的表上。必须在 provider 体内、第一个
/// `await` 之前调用。
///
/// - [tables]：读过的表 → 可选的内容戳。戳为 null 时该表任何写入都重载；给了戳就先比戳
///   （便宜的投影），用于高频写入里只有少数会改变结果的表。
/// - [idleTables]：高频写入（翻页写位置）且挂着的页面自己按节流失效的表——有人订阅时
///   只记账，没人订阅了才失效，下次读到的不会是旧缓存。
/// - [signals]：库表之外的失效源，触发即重载。
///
/// **装载途中绝不失效**：没有订阅者的 provider 在 loading 时被失效，已经拿着
/// `ref.read(p.future)` 的调用方会永远等不到结果。途中的写入只记账，出值后补一次——
/// 一串密集写入因此也最多排一次重载。
Future<T> loadFromDatabase<T>(
  Ref<AsyncValue<T>> ref, {
  required FushiDatabase db,
  required Map<ResultSetImplementation<dynamic, dynamic>, DbStamp?> tables,
  required Future<T> Function() load,
  List<ResultSetImplementation<dynamic, dynamic>> idleTables =
      const <ResultSetImplementation<dynamic, dynamic>>[],
  List<StaleSignal> signals = const <StaleSignal>[],
}) async {
  final _TableInvalidator<T> invalidator = _TableInvalidator<T>(
    ref,
    stamps: <String, DbStamp?>{
      for (final MapEntry<ResultSetImplementation<dynamic, dynamic>, DbStamp?> e
          in tables.entries)
        e.key.entityName: e.value,
    },
    idle: <String>{
      for (final ResultSetImplementation<dynamic, dynamic> t in idleTables)
        t.entityName,
    },
  );
  final StreamSubscription<Set<TableUpdate>> subscription = db
      .tableUpdates(
        TableUpdateQuery.onAllTables(
          <ResultSetImplementation<dynamic, dynamic>>[
            ...tables.keys,
            ...idleTables,
          ],
        ),
      )
      .listen(invalidator.onTableUpdates);
  final List<void Function()> cancelSignals = <void Function()>[
    for (final StaleSignal signal in signals) signal(invalidator.onSignal),
  ];
  ref.onDispose(() {
    invalidator.disposed = true;
    unawaited(subscription.cancel());
    for (final void Function() cancel in cancelSignals) {
      cancel();
    }
  });
  // 先取戳再装载：两者之间落的写入会让戳对不上而多载一次，反过来则会漏。
  await invalidator.takeStamps();
  return load();
}

class _TableInvalidator<T> {
  _TableInvalidator(this._ref, {required this.stamps, required this.idle}) {
    _ref
      ..listenSelf((AsyncValue<T>? _, AsyncValue<T> next) {
        if (next.isLoading) return;
        _published = true;
        _failed = next.hasError;
        // 出值回调里 `.future` 还没完成，推到微任务再看账。
        scheduleMicrotask(_settle);
      })
      ..onCancel(() => scheduleMicrotask(_settle));
  }

  final Ref<AsyncValue<T>> _ref;
  final Map<String, DbStamp?> stamps;
  final Set<String> idle;

  static const DeepCollectionEquality _equality = DeepCollectionEquality();

  final Map<String, Object?> _taken = <String, Object?>{};
  final Set<String> _dirty = <String>{};
  bool disposed = false;
  bool _published = false;
  bool _failed = false;
  bool _signalled = false;
  bool _idleDirty = false;
  bool _comparing = false;

  bool get _hasListeners => (_ref as ProviderElementBase<Object?>).hasListeners;

  Future<void> takeStamps() async {
    for (final MapEntry<String, DbStamp?> e in stamps.entries) {
      final DbStamp? stamp = e.value;
      if (stamp != null) _taken[e.key] = await stamp();
    }
  }

  void onSignal() {
    _signalled = true;
    unawaited(_settle());
  }

  void onTableUpdates(Set<TableUpdate> updates) {
    for (final TableUpdate update in updates) {
      if (stamps.containsKey(update.table)) _dirty.add(update.table);
      if (idle.contains(update.table)) _idleDirty = true;
    }
    unawaited(_settle());
  }

  /// 已出值时按账决定要不要失效；没出值、正在比戳时都只留账，由它们收尾时再来一次。
  Future<void> _settle() async {
    if (disposed || !_published || _comparing) return;
    if (!_hasListeners) {
      // 没人看：失效是惰性的（下次读才装载），不必为省一次装载去比戳。
      if (_signalled || _idleDirty || _dirty.isNotEmpty) _ref.invalidateSelf();
      return;
    }
    if (!_signalled && _dirty.isEmpty) return;
    if (_signalled || _failed || _dirty.any((String t) => stamps[t] == null)) {
      _ref.invalidateSelf();
      return;
    }
    _comparing = true;
    bool changed = false;
    while (!changed && !disposed && _dirty.isNotEmpty) {
      final String table = _dirty.first;
      _dirty.remove(table);
      try {
        changed = !_equality.equals(await stamps[table]!(), _taken[table]);
      } catch (_) {
        // 戳读不出来就当变了：重载会把同一个错误如实交给订阅方。
        changed = true;
      }
    }
    _comparing = false;
    if (disposed) return;
    if (changed) {
      _ref.invalidateSelf();
    } else {
      unawaited(_settle());
    }
  }
}

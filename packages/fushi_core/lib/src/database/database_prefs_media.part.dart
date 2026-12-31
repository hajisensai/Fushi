// 偏好 KV / 最近打开流 / 搜索历史 / 有声书（God 类拆分 2026-08：part+mixin，仓库 reader_fushi
// part 先例；mixin 是真类成员——可被测试子类 override、虚分派正常
// （extension 方案在此翻车过）；私有 mixin 不进公共 API 面。
part of 'database.dart';

/// 两个宿主在回收音频副本前都要核对这组持久化引用。保留旧单库入口。
abstract final class LocalAudioReferenceKeys {
  static const String libraries = 'local_audio_dbs';
  static const String sources = 'audio_source_configs';
  static const String legacyPath = 'local_audio_db_path';
  static const Set<String> all = <String>{libraries, sources, legacyPath};
}

/// 遗留书签偏好键族的前缀：`bookmarks_<旧 bookKey>`（书签进 `bookmarks` 表之前存在偏好
/// 里，值是 JSON 列表）。v183 `f5b/state` 段把它一次并进 `bookmarks` 表并退役整族
/// （`kF5bStateFamilies`），此后不再有读写方。键名冻结，不追改。
const String kLegacyBookmarksPrefKeyPrefix = 'bookmarks_';

/// 存储页按条目删一张**自动生成**的封面时，数据库那一步（同一事务里清掉指着它的
/// 引用）的结果。
enum CoverReleaseOutcome {
  /// 引用已清掉。
  released,

  /// 指针在列出之后变了（用户换了封面 / 重新生成过）：什么都没动。
  pointerChanged,

  /// 指针没变，但记着的来源此刻不是生成物（列出之后用户在同一路径上换了自己挑的图）：
  /// 什么都没动。
  notGenerated,

  /// 还有别的行（合集 / 关联条目等）指着同一个文件：清掉这一条也回收不了，什么都没动。
  referencedElsewhere,
}

/// [FushiDatabase.acquireWriteLock] 用的空写。偏好表从最低支持的 schema 就存在，
/// 在升级途中也能取锁。没有任何行会变化，因此无需更新偏好缓存或发出变更通知。
Future<void> _lockViaPreferences(_$FushiDatabase db) =>
    db.customStatement('UPDATE preferences SET value = value WHERE 0');

final class _PreferenceWriteConflict implements Exception {
  const _PreferenceWriteConflict();
}

/// 只能在事务外做的事被放进了还开着的事务里（[FushiDatabase.runOutsideTransaction]）。
final class DatabaseTransactionOpenException implements Exception {
  const DatabaseTransactionOpenException();

  @override
  String toString() =>
      'DatabaseTransactionOpenException: runOutsideTransaction called inside '
      'an open transaction; use afterCommit instead';
}

mixin _FushiDbPrefsMedia
    on _$FushiDatabase, _FushiDbInfra, _FushiDbLibrary, _FushiDbTagsSync {
  // ── preferences helpers ─────────────────────────────────────────
  PrefsCore? _prefsCore;

  /// 见 [FushiDatabase.prefRegistry]。
  PrefKeyRegistry get prefRegistry;

  /// 写 [keys] 这一组要不要抬跨进程水位 `prefs_version`：组里只要有一个键按类别要抬
  /// （[PrefKeyRegistry.signalsOtherProcesses]；空登记表 = 全按未登记的设置算）就抬
  /// 一次。版本键自己不算：直写版本键（同步 / 备份回放持久化的计数）不能在自己的值上
  /// 再抬。下面**每个**偏好写入口（含删除）都经它决定，调用方不挑「这次抬不抬」。
  bool _signalsOtherProcesses(Iterable<String> keys) {
    final PrefKeyRegistry registry = prefRegistry;
    return keys.any(
      (String key) =>
          key != FushiDatabase.prefsVersionKey &&
          registry.signalsOtherProcesses(key),
    );
  }

  /// 本连接的偏好缓存：进程内读偏好的唯一入口（见 [PrefsCore]）。下面每个偏好写入口都在
  /// 事务体里、语句执行之后登记改过的行（[_recordPrefWrite]），最外层事务提交后整批报告给
  /// 它，所以经哪个入口写都不会留下第二份过期副本。没人取过它的连接（后台 isolate 的只写
  /// 连接）不建缓存，登记只是往事务帧里追加一条记录。
  PrefsCore get prefsCore => _prefsCore ??= PrefsCore(
    _DatabasePrefsBacking(this),
    liveValue: _livePathPref,
  );

  /// 固定快照（非激活 Profile 的设置视图）上的只读 [PrefsCore]：读出换算与 [prefsCore]
  /// 相同（路径类键在快照里同样是逻辑路径文本）。
  PrefsCore fixedPrefsCore(Map<String, String> values) =>
      PrefsCore.fixed(values, liveValue: _livePathPref);

  /// 一条偏好原值的读出换算（库内形态 → 本机形态）：路径类键换成本机路径，其余原样。与
  /// [prefsCore] 同一个换算；给手里拿着库内文本（[getAllPrefs]、`profile_settings` 快照
  /// 行）又要按本机路径改写的代码用（数据根迁移、备份恢复的路径改写）。
  String localPrefValue(String key, String stored) =>
      _livePathPref(key, stored);

  /// [localPrefValue] 的逆（本机形态 → 库内形态）：写进不经偏好写入口的库内文本前用
  /// （`profile_settings` 快照行的裸 SQL 写回）。偏好写入口（[setPref] 系）自己会换算。
  String storedPrefValue(String key, String local) =>
      _storedPathPref(key, local);

  /// 声明了 `PrefKey.pathShape` 的键（第 3 批 D2）：值在库里存逻辑路径文本。
  late final Map<String, PathValueShape> _pathPrefShapes =
      <String, PathValueShape>{
        for (final PrefKey<Object?> key in prefRegistry.pathKeys)
          key.name: key.pathShape!,
      };

  /// 读边界：路径类键的库内值换成本机路径（[resolvePrefPathValue]）。
  String _livePathPref(String key, String raw) {
    final PathValueShape? shape = _pathPrefShapes[key];
    return shape == null ? raw : resolvePrefPathValue(shape, raw);
  }

  /// 写边界：路径类键的值换成逻辑路径文本再落库（[storePrefPathValue]）。所有偏好写入口
  /// 都经它，绝对路径写不进这些键。
  String _storedPathPref(String key, String raw) {
    final PathValueShape? shape = _pathPrefShapes[key];
    return shape == null ? raw : storePrefPathValue(shape, raw);
  }

  Map<String, String> _storedPathPrefs(Map<String, String> entries) {
    if (_pathPrefShapes.isEmpty ||
        !entries.keys.any(_pathPrefShapes.containsKey)) {
      return entries;
    }
    return <String, String>{
      for (final MapEntry<String, String> e in entries.entries)
        e.key: _storedPathPref(e.key, e.value),
    };
  }

  /// 事务帧的 zone key：**每条连接一个**。别的连接的事务 zone 里调本连接的写入口时，本连接
  /// 看不到那一帧，自己开最外层帧、提交后报告给自己的缓存。
  final Object _prefTxZoneKey = Object();

  /// 最外层事务的串行序号：在事务体里（持有连接写锁时）取，所以与库里的提交顺序一致。
  int _prefCommitOrder = 0;

  _PrefTxFrame? _openPrefTxFrame() {
    final Object? frame = Zone.current[_prefTxZoneKey];
    return frame is _PrefTxFrame && !frame.closed ? frame : null;
  }

  /// 当前 zone 所在事务里还没结束的最内一层；不在事务里、或所在事务已整个结束时为 null。
  _PrefTxFrame? _liveTxFrame() {
    Object? frame = Zone.current[_prefTxZoneKey];
    while (frame is _PrefTxFrame && frame.closed) {
      frame = frame.parent;
    }
    return frame is _PrefTxFrame ? frame : null;
  }

  /// 最外层事务提交之后执行 [action]：进程内的「已变更」广播一律经它发（BUG-6429）。
  ///
  /// 事务体里直接广播有两个错：外层可能还没提交（监听者读到旧值，之后也不再有第二次
  /// 广播），而且监听者继承这个事务的 Zone——它异步发起的查询会落进一个很快就结束的
  /// 事务，永远等不到结果。写库方未必知道自己外面还套着一层，所以由这里统一判：
  ///
  /// * 在事务里：记到这一层的帧上，随帧并给外层；最外层提交后在**事务外**的 Zone 里按
  ///   登记顺序执行。所在的任何一层回滚，就不执行。
  /// * 不在事务里（或所在事务已结束）：立刻在事务外执行。
  ///
  /// [action] 抛出不影响已经提交的事务，交给事务外的 Zone 当未处理异常报告。
  @nonVirtual
  void afterCommit(void Function() action) {
    final _PrefTxFrame? frame = _liveTxFrame();
    if (frame != null) {
      frame.afterCommit.add(action);
      return;
    }
    _runInOuterZone(action);
  }

  /// 在事务外的 Zone 里执行 [body]：给「排进队列、稍后才跑」的写用，排队那一刻所在的事务
  /// 到执行时多半已经结束，继承它的 Zone 就会把查询发进已结束的事务。
  ///
  /// 当前事务还开着时抛 [DatabaseTransactionOpenException]：事务外的写要等这个事务放锁，在事务里等它就是死锁；
  /// 要在提交后做的事用 [afterCommit]。
  @nonVirtual
  R runOutsideTransaction<R>(R Function() body) {
    if (_liveTxFrame() != null) {
      throw const DatabaseTransactionOpenException();
    }
    return _runInOuterZone(body);
  }

  /// 切到当前 Zone 所属事务之外执行 [body]（不在任何事务的 Zone 里就原地执行）。调用方已确认
  /// 那个事务结束了。
  R _runInOuterZone<R>(R Function() body) {
    final Object? ended = Zone.current[_prefTxZoneKey];
    return ended is _PrefTxFrame ? ended.outerZone.run(body) : body();
  }

  // 行的 LWW 戳精度只有毫秒。补记当前连接的事务序号，同一毫秒的连续写和
  // 删后重建也能识别。换连接后序号不可比，回到库内行戳和内容判据。
  static const String _receiptConnection = '\u0000connection';
  static const String _receiptOrder = '\u0000order';
  static const String _receiptOverlay = '\u0000overlay';
  final int _connectionEpoch = DateTime.now().microsecondsSinceEpoch;

  Future<T> _withLocalPreferenceWrites<T>(Future<T> Function() body) {
    final _PrefTxFrame frame = _openPrefTxFrame()!;
    return prefsCore.withTransactionWrites(
      () => frame.closed ? const <PrefRowsWrite>[] : frame.writes,
      body,
    );
  }

  /// 只回传本次事务真正写到的偏好键和行版本。子事务合并后、释放写锁前取版本，
  /// 不把凭据等偏好原文带进撤销历史。
  Future<T> capturePreferenceVersions<T>(
    Future<T> Function() body,
    Map<String, int?> versions,
  ) => transaction(() async {
    final Object? overlay = prefsCore.overlay;
    int? overlayWritten;
    final T result = overlay is PrefOverlayRevision
        ? await overlay.observeOverlayWrites(
            () => _withLocalPreferenceWrites(body),
            (int version) {
              overlayWritten = version + 1;
            },
          )
        : await _withLocalPreferenceWrites(body);
    final Set<String> keys = _preferenceWriteSet();
    if (keys.isEmpty && overlayWritten == null) return result;
    final Map<String, int?> revisions = await _preferenceRevisionsFor(keys);
    versions.addAll(<String, int?>{
      _receiptConnection: _connectionEpoch,
      _receiptOrder: _prefCommitOrder,
      if (overlayWritten != null) _receiptOverlay: overlayWritten,
      ...revisions,
    });
    return result;
  });

  Set<String> _preferenceWriteSet() => <String>{
    for (final PrefRowsWrite write in _openPrefTxFrame()!.writes)
      ...write.entries.keys,
  };

  /// 只交出行版本，不把值（包括模块开关、凭据）交给撤销调用方。
  /// 还原时在持锁的这一批行上同时核对缓存，防止拿过期投影合并共享字段。
  Future<Map<String, int?>> _preferenceRevisionsFor(
    Set<String> keys, {
    bool verifyCommitted = false,
    int? lastOrder,
  }) async {
    if (keys.isEmpty) return <String, int?>{};
    final List<PreferenceRow> rows = await (select(
      preferences,
    )..where((t) => t.key.isInKeys(keys))).get();
    final Map<String, PreferenceRow> indexed = <String, PreferenceRow>{
      for (final PreferenceRow row in rows) row.key: row,
    };
    final Map<String, int?> revisions = <String, int?>{};
    for (final String key in keys) {
      final PreferenceRow? row = indexed[key];
      if (verifyCommitted &&
          !prefsCore.matchesCommittedRow(
            key,
            row?.value,
            lastOrder: lastOrder,
          )) {
        throw const _PreferenceWriteConflict();
      }
      revisions[key] = row?.updatedAt;
    }
    return revisions;
  }

  /// 比对和写入处于同一个 SQLite 写事务，冲突返回 null。共享 JSON 行允许
  /// [mergeFields] 时，由 [body] 在核对过的当前行里比对并合并所拥有的字段。
  Future<T?> restorePreferenceVersions<T extends Object>(
    Map<String, int?> versions,
    Future<T> Function() body, {
    bool mergeFields = false,
  }) async {
    final Map<String, int?> expected = Map<String, int?>.of(versions);
    final int? connection = expected.remove(_receiptConnection);
    final int? order = expected.remove(_receiptOrder);
    int? scopeVersion = expected.remove(_receiptOverlay);
    if ((expected.isEmpty && scopeVersion == null) ||
        order == null ||
        connection == null) {
      return null;
    }
    try {
      return await writeLockedTransaction(() async {
        final Map<String, int?> revisions = await _preferenceRevisionsFor(
          expected.keys.toSet(),
          verifyCommitted: true,
          lastOrder: !mergeFields && connection == _connectionEpoch
              ? order
              : null,
        );
        for (final MapEntry<String, int?> entry in expected.entries) {
          final int? current = revisions[entry.key];
          if ((!mergeFields && current != entry.value) ||
              (current == null) != (entry.value == null)) {
            return null;
          }
        }
        final Object? overlay = prefsCore.overlay;
        if (scopeVersion != null &&
            (connection != _connectionEpoch ||
                overlay is! PrefOverlayRevision ||
                overlay.overlayRevision != scopeVersion)) {
          return null;
        }
        final T result = overlay is PrefOverlayRevision
            ? await overlay.observeOverlayWrites(
                () => _withLocalPreferenceWrites(body),
                (int version) {
                  if (scopeVersion != version) {
                    throw const _PreferenceWriteConflict();
                  }
                  scopeVersion = version + 1;
                },
              )
            : await _withLocalPreferenceWrites(body);
        if (!_preferenceWriteSet().every(expected.containsKey)) {
          throw const _PreferenceWriteConflict();
        }
        return result;
      });
    } on _PreferenceWriteConflict {
      return null;
    }
  }

  /// 每层事务一帧，帧里按执行顺序记着这一层改过的偏好行：
  ///
  /// * 这一层成功结束：有外层就并进外层的帧（保存点释放，落不落盘还看外层）；没有外层 =
  ///   已提交，整批交给 [PrefsCore.commitBaseWrites]——先全部写进缓存再发一次信号，监听者
  ///   不会逐键看到应用了一半的配置（应用一份配置 = 一个事务里几百次写）。
  /// * 这一层抛出（保存点 / 整个事务回滚）：这一层的记录全部丢弃，其中乐观写的凭据交给
  ///   [PrefsCore.abandonWrites]，缓存退回库里的真值。
  ///
  /// 表更新跟着同一帧走（[streamQueries] 把 drift 的广播截进帧里）：内层成功只交给外层
  /// 事务（外层里自己监听的流随即重查），最外层提交成功后合成一次广播，这一层抛出则丢弃
  /// ——没落库的写不惊动任何监听者。drift 自己对嵌套事务是「一结束就发给根」，外层包 N 次
  /// 单条写口就惊动监听者 N 次，而且发生在提交之前、回滚也照发。
  ///
  /// 本方法返回时，这次提交的广播已经送到每个 [tableUpdates] 监听者手里：按写入代次判缓存
  /// 还作不作数的读取方（系列归组、视频系列索引、互联清单缓存）写完紧接着读，不会拿到
  /// 作废前的内容。
  ///
  /// [afterCommit] 登记的动作同样跟着帧走：内层成功并给外层，最外层提交、广播送达之后
  /// 执行，抛出则丢弃。
  ///
  /// 序号在事务体里取而不是在调用时取：有事务开着时，后发起的事务内写会先于早发起、还在
  /// 等锁的事务外写执行，缓存必须跟库里的执行顺序走。
  ///
  /// `@nonVirtual`：action 只由这里（转交 drift）跑，库外子类不能覆写本方法截留 action——
  /// 进度仓把私有落库闭包交给它（BUG-5655 复审），进度仓那边另有「action 只能跑一次、
  /// 事务返回后作废」的运行期兜底。
  @override
  @nonVirtual
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) {
    final _PrefTxFrame? parent = _openPrefTxFrame();
    final _PrefTxFrame frame = _PrefTxFrame(
      parent: parent,
      outerZone: parent?.outerZone ?? Zone.current,
    );
    return runZoned<Future<T>>(() async {
      final T result;
      try {
        result = await super.transaction<T>(() {
          if (parent == null) frame.order = ++_prefCommitOrder;
          return action();
        }, requireNew: requireNew);
      } catch (_) {
        frame.closed = true;
        final List<PrefWriteTicket> tickets = frame.tickets;
        if (tickets.isNotEmpty) _prefsCore?.abandonWrites(tickets);
        // 这一层改过来源表 / 下载根偏好又回滚了：注册表在事务里已按未提交的值刷新过，退回
        // 库里（外层事务视角）的真值。
        if (frame.definedRootsChanged) {
          await rootRegistry.refreshDatabaseRootsOf(this as FushiDatabase);
        }
        rethrow;
      }
      // 先广播、最后才等送达：偏好缓存要在监听者醒来之前就换成提交后的值，否则听到「偏好
      // 变了」的一方读缓存拿到的是旧值，而那之后不再有第二次表更新。
      final Future<void> delivered = _dispatchFrameTableUpdates(frame, parent);
      if (frame.definedRootsChanged) {
        if (parent != null && !parent.closed) {
          parent.definedRootsChanged = true;
        } else {
          // 最外层提交了：库里定义的根以提交后的为准。
          await rootRegistry.refreshDatabaseRootsOf(this as FushiDatabase);
        }
      }
      if (frame.writes.isNotEmpty) {
        if (parent != null && !parent.closed) {
          parent.writes.addAll(frame.writes);
        } else {
          // 外层帧已经结束还在跑的内层（没被 await 的写）：按此刻的顺序自己报告。
          if (frame.order == 0) frame.order = ++_prefCommitOrder;
          _prefsCore?.commitBaseWrites(frame.order, frame.writes);
        }
      }
      await delivered;
      _settleAfterCommit(frame);
      return result;
    }, zoneValues: <Object?, Object?>{_prefTxZoneKey: frame});
  }

  /// 成功结束的一层：[afterCommit] 登记的动作并给还开着的外层；没有外层就是已提交，执行。
  void _settleAfterCommit(_PrefTxFrame frame) {
    if (frame.afterCommit.isEmpty) return;
    final _PrefTxFrame? live = _liveTxFrame();
    if (live != null) {
      live.afterCommit.addAll(frame.afterCommit);
      return;
    }
    for (final void Function() action in frame.afterCommit) {
      frame.outerZone.runGuarded(action);
    }
  }

  /// drift 建一层事务时从这里取「事务结束后把表更新交给谁」：交出这一层帧自己的缓冲，提交
  /// 还是丢弃由 [transaction] 定。每帧只交出一次——其余读取（不在事务里、或事务里换回了库的
  /// 常规执行器的）拿到的仍是这条连接真正的流存储。
  @override
  // ignore: invalid_use_of_internal_member
  StreamQueryStore get streamQueries {
    final _PrefTxFrame? frame = _openPrefTxFrame();
    if (frame != null && frame.tableUpdates == null) {
      return frame.tableUpdates = _FrameTableUpdates();
    }
    return connection.streamQueries;
  }

  /// 把成功结束的一层事务攒下的表更新往外交一层。外层还在跑：交给它的事务（drift 的
  /// 事务流存储随即重查事务里的流，并继续往外攒）；没有外层、或外层已经结算完（没被 await
  /// 的内层晚于外层结束）：直接广播。更新规则在写的那一刻已经套过，再套一次结果不变。
  ///
  /// [frame] 在这里同步结束。返回的 future 在广播送达 [tableUpdates] 的监听者之后完成：drift
  /// 把那条流做成异步的，广播完马上返回的话，等这个事务的人会先于监听者往下跑。
  Future<void> _dispatchFrameTableUpdates(
    _PrefTxFrame frame,
    _PrefTxFrame? parent,
  ) {
    frame.closed = true;
    final Set<TableUpdate> updates =
        frame.tableUpdates?.updates ?? const <TableUpdate>{};
    if (updates.isEmpty) return Future<void>.value();
    // 来源表的增删绕过写入口直接写的，在这里记到帧上：写库方自己重读根（见 [transaction]）。
    if (_addsOrRemovesSources(updates)) frame.definedRootsChanged = true;
    if (parent != null) {
      if (parent.tableUpdates?.settled ?? false) {
        connection.streamQueries.handleTableUpdates(updates);
      } else {
        notifyUpdates(updates);
      }
      return Future<void>.value();
    }
    // 与别的监听者走同一条流、排在它们后面：自己收到了，它们都已收到。库正在关时流直接
    // 结束，同样完成。只等送达、不等退订：退订的 future 由创建流的 zone 完成，
    // widget 测试的假时钟里等不到。
    final Completer<void> delivered = Completer<void>();
    final StreamSubscription<Set<TableUpdate>> probe = tableUpdates().listen(
      (Set<TableUpdate> _) {
        if (!delivered.isCompleted) delivered.complete();
      },
      onDone: () {
        if (!delivered.isCompleted) delivered.complete();
      },
    );
    connection.streamQueries.handleTableUpdates(updates);
    return delivered.future.then((_) => unawaited(probe.cancel()));
  }

  /// [updates] 里有没有来源表的增删。kind 为 null（自定义语句没声明种类）按「可能增删」算。
  bool _addsOrRemovesSources(Set<TableUpdate> updates) => updates.any(
    (TableUpdate u) =>
        u.table == mediaSources.actualTableName && u.kind != UpdateKind.update,
  );

  /// 登记一次已经执行的偏好行写入（[entries] 值为 null = 删除这一行）。必须在本连接的
  /// [transaction] 体里、语句执行**之后**调：事务外没有帧可记，直接抛。
  ///
  /// 每个偏好写入口都经这里，所以退役键族（`kV183RetiredPrefKeyFamilies`，值已由 v183
  /// 段搬进专用表）的拦截也只在这里做一次：写（值非 null）退役键抛 [StateError]，所在
  /// 事务整体回滚、乐观写凭据随之摘掉；删除照常放行。
  /// 本事务改了库里定义的根（来源表；下载根偏好经 [_recordPrefWrite] 自动登记）：记在事务
  /// 帧上，最外层事务结束（提交或回滚）后刷新根注册表；此刻再按事务里的视图刷新一次，同一
  /// 事务里接着写的路径按新根判。来源表不是偏好，[bumpVersion] 抬一次跨进程水位，别的进程
  /// 的偏好缓存按水位重载时重读根（`bindDatabaseDefinedRoots`）。必须在本连接的事务体里调。
  Future<void> _noteDefinedRootsChanged({required bool bumpVersion}) async {
    final _PrefTxFrame? frame = _openPrefTxFrame();
    if (frame == null) {
      throw StateError('database-defined roots changed outside a transaction');
    }
    frame.definedRootsChanged = true;
    if (bumpVersion) await _bumpPrefsVersion();
    await rootRegistry.refreshDatabaseRootsOf(this as FushiDatabase);
  }

  void _recordPrefWrite(
    Map<String, String?> entries, [
    PrefWriteTicket? ticket,
  ]) {
    for (final MapEntry<String, String?> entry in entries.entries) {
      if (entry.value == null) continue;
      final PrefKeyFamily<Object?>? retired = v183RetiredPrefFamilyOf(
        entry.key,
      );
      if (retired != null) throw retiredPrefWriteError(entry.key, retired);
    }
    _addPrefWriteToFrame(entries, ticket);
  }

  /// [_recordPrefWrite] 的登记部分（不做退役键检查）：只有 [renamePrefRows] 直接用——
  /// 改名不产生新值，退役族的行在段内改键名是在搬既有数据。
  void _addPrefWriteToFrame(
    Map<String, String?> entries, [
    PrefWriteTicket? ticket,
  ]) {
    final _PrefTxFrame? frame = _openPrefTxFrame();
    if (frame != null && entries.containsKey(kDownloadSaveRootPrefKey)) {
      frame.definedRootsChanged = true;
    }
    if (frame == null) {
      throw StateError(
        'preference rows written outside FushiDatabase.transaction: '
        '${entries.keys.join(', ')}',
      );
    }
    ticket?.holdForCommit();
    frame.writes.add(PrefRowsWrite(Map<String, String?>.of(entries), ticket));
  }

  /// 不经 [setPref] 系入口、直接对 `preferences` 行下语句的库内代码的唯一通道：[write] 在
  /// 事务里执行，执行完把 [rows]（值为 null = 删除）登记进这次事务的提交报告，并按键类别
  /// 抬 `prefs_version`。绕开它的直写不会进 [prefsCore]（守卫
  /// `prefs_single_cache_guard_test` 按文件钉住）。
  Future<void> writePrefRowsDirect(
    Map<String, String?> rows,
    Future<void> Function() write,
  ) => transaction(() async {
    await write();
    if (_signalsOtherProcesses(rows.keys)) await _bumpPrefsVersion();
    _recordPrefWrite(rows);
  });

  /// 偏好行改键名（迁移段用：键族换命名空间，如 v183 `i1/identity` 把配对行 uid 下的
  /// 有声书状态键改到正文 bookKey 下）。[renames] 是 `旧键 → 新键`：旧键那一行连值带 LWW
  /// 戳整行改名，新键已有的行被覆盖；旧键不存在的跳过。返回实际改名的行数。
  ///
  /// 改名不产生新值，所以退役键族（值等后面的段搬进专用表）也放行；但两端必须同属一个
  /// 退役族或都不属于退役族——不能借改名把值写进退役族、或从退役族里搬出来。一个事务，
  /// 按键类别抬一次 `prefs_version`，旧键记为删除、新键记为写入。
  Future<int> renamePrefRows(Map<String, String> renames) async {
    renames.forEach((String from, String to) {
      if (v183RetiredPrefFamilyOf(from) != v183RetiredPrefFamilyOf(to)) {
        throw ArgumentError.value(
          '$from -> $to',
          'renames',
          'a preference row rename must stay within one retired-key family',
        );
      }
    });
    if (renames.isEmpty) return 0;
    return transaction(() async {
      final Map<String, String?> written = <String, String?>{};
      int renamed = 0;
      for (final MapEntry<String, String> rename in renames.entries) {
        if (rename.key == rename.value) continue;
        final PreferenceRow? source = await (select(
          preferences,
        )..where((t) => t.key.equals(rename.key))).getSingleOrNull();
        if (source == null) continue;
        await (delete(
          preferences,
        )..where((t) => t.key.equals(rename.value))).go();
        await (update(preferences)..where((t) => t.key.equals(rename.key)))
            .write(PreferencesCompanion(key: Value<String>(rename.value)));
        written[rename.key] = null;
        written[rename.value] = source.value;
        renamed++;
      }
      if (renamed == 0) return 0;
      if (_signalsOtherProcesses(written.keys)) await _bumpPrefsVersion();
      _addPrefWriteToFrame(written);
      return renamed;
    });
  }

  /// 不动 LWW 戳的写入口（同步游标、远端目录缓存、同步后端配置这类不参与跨设备 LWW 的
  /// 行）：与 [setPref] 的区别只有新插入的行戳为 0、已有行保留原戳。抬不抬 `prefs_version`
  /// 与别的入口一样按键类别。照样进提交报告，本连接的 [prefsCore] 里不会留一份过期的行。
  ///
  /// 路径类键与别的写入口同样经写边界换算（[_storedPathPref]；已是库内形态的值不变）。
  Future<void> putPrefRowUnstamped(String key, String rawValue) async {
    final String value = _storedPathPref(key, rawValue);
    await transaction(() async {
      await into(preferences).insertOnConflictUpdate(
        PreferencesCompanion.insert(key: key, value: value),
      );
      if (_signalsOtherProcesses(<String>[key])) await _bumpPrefsVersion();
      _recordPrefWrite(<String, String?>{key: value});
    });
  }

  /// 一个事务删掉一批键，按键类别抬一次 `prefs_version`；空集合不开事务。
  ///
  /// [keys] 不设上限（迁移段一次删一个来源的全部扫描日志键，可达数万）：`IN (...)` 在
  /// 这里按 [_chunkForSqlVariables] 分块，调用方不必自己切，也不会撞 SQLite 的绑定变量上限
  /// （`too many SQL variables`）。提交报告与 `prefs_version` 仍按整批各记一次。
  Future<void> deletePrefs(Iterable<String> keys) async {
    final List<String> rows = keys.toSet().toList(growable: false);
    if (rows.isEmpty) return;
    await transaction(() async {
      for (final List<String> chunk in _chunkForSqlVariables<String>(
        rows,
        _kVideoDeleteChunkSize,
      )) {
        await (delete(preferences)..where((t) => t.key.isInKeys(chunk))).go();
      }
      if (_signalsOtherProcesses(rows)) await _bumpPrefsVersion();
      _recordPrefWrite(<String, String?>{
        for (final String key in rows) key: null,
      });
    });
  }

  /// 偏好快照被整体换掉（切 Profile）时告诉别的进程「整表重载」：无条件抬一次
  /// `prefs_version`。逐键写入口只按键类别抬，换进来的快照可能一个设置键都没写（空快照、
  /// 只删不写、与当前值全同），这一次替换本身仍然要让别的进程重新对账。
  Future<void> signalPrefsSnapshotReplaced() => transaction(_bumpPrefsVersion);

  /// 回收文件前核对当前配置的真实持久化引用，不能用可能过期的进程内偏好快照。
  /// 与 profile_settings 比对时保留库内逻辑路径，不允许调用方指定任意偏好键。
  @rawPrefAccess
  Future<List<PreferenceRow>> localAudioReferenceRows() => (select(
    preferences,
  )..where((row) => row.key.isInKeys(LocalAudioReferenceKeys.all))).get();

  /// [key] 这一行的**库内原值**。
  ///
  /// 偏好行的低层读口（[getPref]、[getPrefsByPrefix]、[getAllPrefs]、`getPrefRowsByPrefix`、
  /// `getAllPrefRows`、`watchPref*`）一律交库内形态：路径类键（`PrefKey.pathShape`，第 3 批
  /// D2）是逻辑路径文本，不是本机路径。要本机路径只读 [prefsCore]（读出换算在那里做一次）；
  /// 低层读口只给不读路径类键的代码、根定义的读取（`readDatabaseDefinedRoots`）与搬运整表的
  /// 同步 / 备份（逻辑路径正是要搬的形态）。写入口（[setPref] 系）两种形态都收：本机路径
  /// 换成逻辑路径，已是逻辑路径的原样——所以把这里读到的值原样写回是无损的。
  @rawPrefAccess
  Future<String?> getPref(String key) async {
    final q = select(preferences)..where((t) => t.key.equals(key));
    final row = await q.getSingleOrNull();
    return row?.value;
  }

  /// [key] 这一条偏好的**值**变了就发一次（任何写入者：仓库、同步合并、备份恢复、
  /// 控制通道……只要经本库写 `preferences` 表）。
  ///
  /// 同 [watchCollectionTablesChanged] 用手动 [StreamController] + [tableUpdates]，
  /// 不用 drift keyed `.watch()`（BUG-834）。`preferences` 表任何一行写入都会唤醒，
  /// 这里重读 [key] 那一行、与上次读到的值比较，没变就不发（别的偏好写入不惊动订阅方）。
  /// 订阅时先读一次当基线；基线还没读完时到来的写入照发（宁可多刷一次）。读失败
  /// （库已关闭等）作为错误事件交给订阅方。
  @rawPrefAccess
  Stream<void> watchPrefChanged(String key) {
    late final StreamController<void> controller;
    StreamSubscription<String?>? updatesSub;
    String? last;
    bool primed = false;
    controller = StreamController<void>(
      onListen: () {
        getPref(key).then<void>(
          (String? value) {
            if (primed) return;
            last = value;
            primed = true;
          },
          onError: (Object error, StackTrace stack) {
            if (!controller.isClosed) controller.addError(error, stack);
          },
        );
        updatesSub = tableUpdates(TableUpdateQuery.onTable(preferences))
            .asyncMap((_) => getPref(key))
            .listen(
              (String? value) {
                if (primed && value == last) return;
                last = value;
                primed = true;
                if (!controller.isClosed) controller.add(null);
              },
              onError: (Object error, StackTrace stack) {
                if (!controller.isClosed) controller.addError(error, stack);
              },
            );
      },
      onCancel: () async {
        await updatesSub?.cancel();
      },
    );
    return controller.stream;
  }

  /// `preferences` 表任何一行被写的信号（不带数据，不比较值）。
  ///
  /// 表级订阅只在本入口里：消费方不直接对 `preferences` 订 [tableUpdates]（lint
  /// `fushi_preferences_via_prefs_core` 按解析出的表访问器钉住）。要的是「这一个键 / 这一族
  /// 键的值变了」就用 [watchPrefChanged] / [watchPrefsByPrefixChanged]，它们不会被别的偏好
  /// 写入惊动；只有「任何偏好变了都要重算」的消费方（依据是整份生效偏好的缓存）用这里。
  Stream<void> watchPrefRowsChanged() => tableUpdates(
    TableUpdateQuery.onTable(preferences),
  ).map((Set<TableUpdate> _) {});

  /// [watchPrefRowsChanged] 再加上 [others] 这几张表：任何一张被写就发一次，同一次提交
  /// 同时碰到几张表也只发一次（一条 [tableUpdates] 订阅，不是几条流合并）。给「偏好与
  /// 别的表一起决定的东西」用（激活 Profile 名 = `profiles` + `active_profile_id`；
  /// 伴屏面板 = 偏好 + 词典顺序 / 开关）。
  Stream<void> watchPrefRowsOrTablesChanged(
    List<ResultSetImplementation<dynamic, dynamic>> others,
  ) => tableUpdates(
    TableUpdateQuery.onAllTables(<ResultSetImplementation<dynamic, dynamic>>[
      preferences,
      ...others,
    ]),
  ).map((Set<TableUpdate> _) {});

  /// 库里定义的根（来源表、下载根偏好）可能变了、而**写库方没有在自己的写入里刷新根注册表**
  /// 的信号（不带数据；`bindDatabaseDefinedRoots` 的兜底订阅用）。
  ///
  /// 根只由来源行的 `id` / `transport` / `root_path` 与下载根偏好定义，而 `transport` /
  /// `root_path` 只经建行（[insertMediaSource]）与改根（[relocateMediaSourceRoot]，自己在
  /// 事务里刷新注册表）两个写入口写（lint `fushi_source_root_via_registry`，BUG-5857），
  /// 来源表上别的**改行**（UpdateKind.update：名称、扫描结果、轮次……）不会改根，不发。
  /// 剩下的按写库方分：
  ///
  /// - 在本连接的 [transaction] 里：偏好写一律经 [_recordPrefWrite]，下载根变了自动记在
  ///   事务帧上；来源表的增删即便绕过写入口直接写，也在提交时记到帧上
  ///   （[_dispatchFrameTableUpdates]）。最外层事务结束后由写入口自己重读（写库方 await
  ///   得到，见 [transaction]），这里不发——不另起一份与写库方脱钩的重读。
  /// - 不在本连接事务里（别的 isolate 经共享连接写来的、直接对表增删来源 / 写偏好的）：发。
  ///
  /// 判断在派发方的 Zone 里做：事务的更新在它那一帧的 Zone 里广播，投递比广播晚一个
  /// microtask（[tableUpdates]），那时帧多半已经关了，所以认的是「这批更新就是那一帧广播
  /// 的」，不是「帧还开着」。订阅方必须让回调留在派发方的 Zone 里跑，且不能暂停订阅
  /// （暂停后积压的更新改由恢复方的 Zone 投递，看到的就不是写库方的事务帧了）。
  Stream<void> watchDefinedRootsChangedUnhandled() =>
      tableUpdates(
            TableUpdateQuery.onAllTables(
              <ResultSetImplementation<dynamic, dynamic>>[
                preferences,
                mediaSources,
              ],
            ),
          )
          .where((Set<TableUpdate> updates) {
            final Object? writer = Zone.current[_prefTxZoneKey];
            if (writer is _PrefTxFrame &&
                (writer.tableUpdates?.updates.containsAll(updates) ?? false)) {
              return false;
            }
            return _addsOrRemovesSources(updates) ||
                updates.any(
                  (TableUpdate u) => u.table == preferences.actualTableName,
                );
          })
          .map((Set<TableUpdate> _) {});

  /// 以 [prefix] 开头的这一族偏好（键集或值）变了就发一次（不带数据）。
  ///
  /// 订阅表级更新，比较这族键的快照，变了才发；别的偏好写入不发。首次查询只登记基线。
  /// 查询在途时到达的通知合并成一次重查（高频写入不排长队）。同 [watchPrefChanged] 用
  /// 手动 [StreamController] + [tableUpdates]，不用 drift keyed `.watch()`（BUG-834）。
  /// 读失败（库已关闭等）作为错误事件交给订阅方。
  Stream<void> watchPrefsByPrefixChanged(String prefix) {
    late final StreamController<void> controller;
    StreamSubscription<void>? updatesSub;
    Map<String, String>? last;
    bool running = false;
    bool rerun = false;

    bool sameRows(Map<String, String> a, Map<String, String> b) {
      if (a.length != b.length) return false;
      for (final MapEntry<String, String> e in a.entries) {
        if (b[e.key] != e.value) return false;
      }
      return true;
    }

    Future<void> check() async {
      if (running) {
        rerun = true;
        return;
      }
      running = true;
      try {
        do {
          rerun = false;
          final Map<String, String> snapshot = await getPrefsByPrefix(prefix);
          if (controller.isClosed) return;
          final Map<String, String>? previous = last;
          last = snapshot;
          if (previous != null && !sameRows(previous, snapshot)) {
            controller.add(null);
          }
        } while (rerun && !controller.isClosed);
      } catch (error, stack) {
        if (!controller.isClosed) controller.addError(error, stack);
      } finally {
        running = false;
      }
    }

    controller = StreamController<void>(
      onListen: () {
        unawaited(check());
        updatesSub = watchPrefRowsChanged().listen((_) => unawaited(check()));
      },
      onCancel: () async {
        await updatesSub?.cancel();
      },
    );
    return controller.stream;
  }

  /// 一次取回全部以 [prefix] 开头的偏好（key → value）。
  ///
  /// 「每本一个键」的偏好族（有声书健康度覆盖等）在列表页要为每本各查一次
  /// [getPref]，库越大 N+1 越重；这里一条 `LIKE 'prefix%'` 取完。[prefix] 里的
  /// `%` / `_` 按字面转义，不当通配符。空串 = 整表。
  @rawPrefPrefixAccess
  Future<Map<String, String>> getPrefsByPrefix(String prefix) async {
    return <String, String>{
      for (final PreferenceRow row in await getPrefRowsByPrefix(prefix))
        row.key: row.value,
    };
  }

  /// [getPrefsByPrefix] 的整行版（带 LWW 时间戳）。只返回键**区分大小写**地以
  /// [prefix] 开头的行（SQLite 的 `LIKE` 对 ASCII 不分大小写，这里再精确筛一遍）。
  @rawPrefPrefixAccess
  Future<List<PreferenceRow>> getPrefRowsByPrefix(String prefix) async {
    final SimpleSelectStatement<$PreferencesTable, PreferenceRow> q = select(
      preferences,
    )..where((t) => _keyStartsWith(t, prefix));
    return <PreferenceRow>[
      for (final PreferenceRow row in await q.get())
        if (row.key.startsWith(prefix)) row,
    ];
  }

  /// 退役键族上的一片键（[RetiredPrefSlice]）在 `preferences` 里的整行（带 LWW 戳）。
  ///
  /// 只给 v183 段：退役族（`kV183RetiredPrefFamilies`）的值由段搬进专用表，此后不读不写，
  /// 搬表的段在这里读最后一次。键由类型化的键片决定（只能从一条已登记的退役族上切出），
  /// 不收字符串键——手拼的键名偏好键守卫解析不出、也核对不了它落在哪一族。
  @rawPrefPrefixAccess
  Future<List<PreferenceRow>> getRetiredPrefRows(RetiredPrefSlice slice) async {
    final String head = slice.keyOrPrefix;
    final SimpleSelectStatement<$PreferencesTable, PreferenceRow> q = select(
      preferences,
    );
    if (slice.exact) {
      q.where((t) => t.key.equals(head));
    } else {
      q.where((t) => _keyStartsWith(t, head));
    }
    return <PreferenceRow>[
      for (final PreferenceRow row in await q.get())
        if (slice.matches(row.key)) row,
    ];
  }

  /// 键以 [prefix] 开头的粗筛条件（`LIKE 'prefix%'`，[prefix] 里的 `%` / `_` / `\` 按字面
  /// 转义）。SQLite 的 `LIKE` 对 ASCII 不分大小写，调用方再按 `startsWith` 精确筛一遍。
  Expression<bool> _keyStartsWith($PreferencesTable t, String prefix) {
    final String escaped = prefix
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    return t.key.like('$escaped%', escapeChar: r'\');
  }

  /// 删掉退役键片 [slice] 在 `preferences` 里的全部行（经 [deletePrefs]：进提交报告、按键
  /// 类别抬 `prefs_version`），返回删掉的行数。只给 v183 段，见 [getRetiredPrefRows]。
  /// `profile_settings` 里的快照行由各段按自己的口径删。
  Future<int> deleteRetiredPrefRows(RetiredPrefSlice slice) =>
      transaction(() async {
        final List<String> keys = <String>[
          for (final PreferenceRow row in await getRetiredPrefRows(slice))
            row.key,
        ];
        await deletePrefs(keys);
        return keys.length;
      });

  /// `ON CONFLICT DO UPDATE` for every local preference write: the value is
  /// replaced, but `updated_at` only advances when the value **actually
  /// changes**.
  ///
  /// `updated_at` is the cross-device LWW key (BUG-1502, settings sync
  /// AWp-0BtDDv), so it must mean "when this value was last changed", not "when
  /// some code path last rewrote it". Profile switches, settings pages that
  /// persist a whole group via [setPrefs], and migrations all rewrite rows whose
  /// value did not change; stamping those with `now` made a never-touched
  /// default on a freshly set-up device look newer than the setting the user
  /// really tuned on another device, and LWW then overwrote the real one.
  static final DoUpdate<$PreferencesTable, PreferenceRow>
  _keepStampIfUnchanged =
      DoUpdate<$PreferencesTable, PreferenceRow>.withExcluded(
        ($PreferencesTable old, $PreferencesTable excluded) =>
            PreferencesCompanion.custom(
              value: excluded.value,
              updatedAt: CaseWhenExpression<int>(
                cases: <CaseWhen<bool, int>>[
                  CaseWhen<bool, int>(
                    old.value.equalsExp(excluded.value),
                    then: old.updatedAt,
                  ),
                ],
                orElse: excluded.updatedAt,
              ),
            ),
      );

  Future<void> setPref(String key, String value) =>
      _setPrefs(<String, String>{key: value}, null);

  Future<void> _setPrefs(
    Map<String, String> rawEntries,
    PrefWriteTicket? ticket,
  ) async {
    if (rawEntries.isEmpty) return;
    final Map<String, String> entries = _storedPathPrefs(rawEntries);
    // BUG-906 (A): the business write and the version bump MUST land in one
    // transaction. Previously these were two independent awaits, so two
    // concurrent setPref calls could interleave between the insert and the
    // read-modify-write bump inside [_bumpPrefsVersion], losing an increment
    // (both read version=N, both write N+1) → :popup keeps serving a stale
    // pref cache. drift serializes transactions on the single write connection,
    // so wrapping insert+bump makes the whole write atomic w.r.t. any other
    // transactional pref write: no lost increments, and a cross-process reader
    // never observes the new value paired with a stale version.
    await transaction(() async {
      // BUG-1502: one stamp for the whole group — it is ONE logical setting
      // written atomically, so its rows must not disagree on when that was. A
      // write that changes the value stamps `now`; one that rewrites the same
      // value keeps the old stamp ([_keepStampIfUnchanged]).
      final int now = DateTime.now().millisecondsSinceEpoch;
      await batch((Batch b) {
        for (final MapEntry<String, String> entry in entries.entries) {
          b.insert(
            preferences,
            PreferencesCompanion.insert(
              key: entry.key,
              value: entry.value,
              updatedAt: Value<int>(now),
            ),
            onConflict: _keepStampIfUnchanged,
          );
        }
      });
      // Bump the cross-process change signal at most once for the whole group
      // (it is a change *signal*, not a per-key counter), and only when some
      // key's class asks for it (F5 step 1: [_signalsOtherProcesses] — app
      // state such as playback positions does not make other processes reload,
      // and the version key itself never bumps on top of its own value).
      if (_signalsOtherProcesses(entries.keys)) await _bumpPrefsVersion();
      _recordPrefWrite(entries, ticket);
    });
  }

  /// Writes several preferences as ONE transaction with a SINGLE version bump.
  ///
  /// A multi-key preference (a tri-state projected onto two bool keys, a paired
  /// value+discriminator) is one logical setting: writing it through repeated
  /// [setPref] calls costs one transaction — and one fsync — per key, and
  /// leaves an observable window in which a cross-process reader sees half the
  /// setting applied (BUG-906 guarantees each key's own atomicity, not the
  /// group's). Measured on Windows/WAL: two [setPref] calls median 12.3ms vs
  /// 5.1ms for one, and the caller's UI update sits behind that whole wait.
  ///
  /// Same BUG-906 (A) invariant as [setPref]: the business writes and the bump
  /// land together, so no reader ever pairs a new value with a stale version.
  /// The bump happens at most once for the whole group (it is a change
  /// *signal*, not a per-key counter) and only when some key's class asks for
  /// it ([_signalsOtherProcesses]). An empty map is a no-op — no transaction,
  /// no bump.
  Future<void> setPrefs(Map<String, String> entries) =>
      _setPrefs(entries, null);

  /// Atomically replaces one preference only while its raw persisted value is
  /// still [expectedValue]. A successful write advances
  /// [FushiDatabase.prefsVersionKey] in the same transaction when the key's
  /// class asks for it ([_signalsOtherProcesses]); a failed comparison changes
  /// neither row.
  ///
  /// This is the DB-level primitive for migrations that start from a cached
  /// preference snapshot. An unconditional [setPref] would let an old process
  /// overwrite a newer cross-process choice after its snapshot went stale.
  @rawPrefAccess
  Future<bool> compareAndSetPref(
    String key, {
    required String expectedValue,
    required String newValue,
  }) async {
    // 两边都换成库内形态再比：路径类键的调用方手里是本机路径（偏好缓存的读出换算），库里
    // 是逻辑路径文本。
    final String storedExpected = _storedPathPref(key, expectedValue);
    final String storedValue = _storedPathPref(key, newValue);
    return transaction(() async {
      final int updated =
          await (update(preferences)..where(
                (t) => t.key.equals(key) & t.value.equals(storedExpected),
              ))
              .write(
                PreferencesCompanion(
                  value: Value<String>(storedValue),
                  // BUG-1502: same rule as [setPref] — a write that changes the
                  // value advances the LWW stamp; a same-value write keeps it.
                  updatedAt: storedValue == storedExpected
                      ? const Value<int>.absent()
                      : Value<int>(DateTime.now().millisecondsSinceEpoch),
                ),
              );
      if (updated != 1) return false;
      if (_signalsOtherProcesses(<String>[key])) await _bumpPrefsVersion();
      _recordPrefWrite(<String, String?>{key: storedValue});
      return true;
    });
  }

  /// Inserts [key] only when no row exists yet; returns whether it wrote.
  ///
  /// One-shot migrations that seed a preference from an external source (e.g.
  /// the Anki settings moving out of SharedPreferences) run in every entry
  /// point, including the separate Android `:popup` process, so two processes
  /// can race on first launch. A read-then-[setPref] pair would let the loser
  /// overwrite the winner's value (and, in WAL, a deferred read transaction
  /// that later upgrades to a write fails with a stale snapshot). The insert is
  /// therefore a single `INSERT OR IGNORE` — the transaction's FIRST statement
  /// is the write, so it takes the write lock (honouring busy_timeout) before
  /// looking at anything, and the existence check is the primary-key conflict
  /// itself. The prefs-version bump rides the same transaction only when a row
  /// actually landed, so other processes reload exactly when something changed.
  @rawPrefAccess
  Future<bool> insertPrefIfAbsent(String key, String rawValue) async {
    final String value = _storedPathPref(key, rawValue);
    return transaction(() async {
      final int inserted = await customUpdate(
        'INSERT OR IGNORE INTO preferences (key, value, updated_at) '
        'VALUES (?, ?, ?)',
        variables: <Variable<Object>>[
          Variable<String>(key),
          Variable<String>(value),
          // BUG-1502: a local write stamps `now`, same as [setPref].
          Variable<int>(DateTime.now().millisecondsSinceEpoch),
        ],
        updates: <TableInfo<Table, Object?>>{preferences},
        updateKind: UpdateKind.insert,
      );
      if (inserted != 1) return false;
      if (_signalsOtherProcesses(<String>[key])) await _bumpPrefsVersion();
      _recordPrefWrite(<String, String?>{key: value});
      return true;
    });
  }

  /// Atomically increment the persisted prefs-version directly in the DB so the
  /// next cross-process read observes a strictly larger value. Encoded as a
  /// PrefCodec int (`i:N`) so it round-trips identically to every other int
  /// preference. Writes via the raw [into]/[insertOnConflictUpdate] path (NOT
  /// [setPref]) to avoid re-entering the recursion guard above.
  ///
  /// BUG-906 (A): this read-modify-write is NOT atomic on its own. It MUST be
  /// called from within an enclosing transaction — which every caller (the
  /// write entries above and below, gated by [_signalsOtherProcesses], and
  /// [signalPrefsSnapshotReplaced]) provides — so that drift's
  /// single-writer transaction lock serializes the read+write against every
  /// other pref write. Called bare (outside a transaction) it can lose
  /// increments under concurrency; do not add such a caller.
  Future<void> _bumpPrefsVersion() async {
    final String? raw = await getPref(FushiDatabase.prefsVersionKey);
    final int current = raw == null ? 0 : PrefCodec.decode<int>(raw, 0);
    await into(preferences).insertOnConflictUpdate(
      PreferencesCompanion.insert(
        key: FushiDatabase.prefsVersionKey,
        value: PrefCodec.encode(current + 1),
      ),
    );
  }

  /// Adopts a preference value that came from ANOTHER device, last-write-wins
  /// (BUG-1502). Returns whether the row was actually written.
  ///
  /// This is the single cross-device merge primitive for preference rows that
  /// are CONTENT rather than device settings (today: the `override_title://`
  /// rename rows, BUG-1488). Its three properties are the whole point:
  ///
  ///  - **Stamps [updatedAt], not `now`.** Adopting with `now` would make this
  ///    device's copy permanently the newest, so the origin device's NEXT
  ///    rename could never land again — exactly the bug this replaces.
  ///  - **Strictly-newer wins; ties keep the local row.** A tie is either two
  ///    pre-v84 rows (both stamped 0 = "unknown", see [Preferences.updatedAt])
  ///    or an old peer that sends no stamp at all (decoded as 0). Keeping local
  ///    on a tie makes both cases degrade to the previous insert-if-absent
  ///    behaviour — an old peer can never clobber a name this user just typed.
  ///  - **Absent row always adopts** (`NOT EXISTS` beats any comparison), so a
  ///    book this device has never renamed still picks up the peer's name even
  ///    when the peer sends stamp 0.
  ///  - **Poisoned stamps never pin a row** ([syncStampNewer], BUG-3367): a
  ///    stamp beyond `now + kSyncFutureStampToleranceMs` compares as 0 on both
  ///    sides, and the landed stamp is capped ([capFutureSyncStamp]), so a peer
  ///    whose clock ran fast can neither block later real edits nor spread its
  ///    future stamp here. [nowMs] defaults to the wall clock (tests pin it).
  ///
  /// Bumps the cross-process prefs version when it writes a key whose class
  /// asks for it, so a popup / second process re-reads instead of serving a
  /// stale cached name.
  ///
  /// The value is the peer's LOCAL form (settings sync publishes local paths,
  /// `loadLocalPortableSettings`); path-shaped keys go through the same write
  /// boundary as [setPref] ([_storedPathPref]) so a peer's absolute path never
  /// lands in a logical-path key unconverted.
  @rawPrefAccess
  Future<bool> setPrefIfNewer(
    String key,
    String rawValue, {
    required int updatedAt,
    int? nowMs,
  }) async {
    final Set<String> wrote = await setPrefsIfNewer(
      <String, ({String value, int updatedAt})>{
        key: (value: rawValue, updatedAt: updatedAt),
      },
      nowMs: nowMs,
    );
    return wrote.isNotEmpty;
  }

  /// [setPrefIfNewer] for a whole batch (settings sync adopting a peer's
  /// snapshot): the same per-key LWW rules, decided against ONE read of the
  /// current rows and landed by one batch write, one version bump and one
  /// commit. Returns the keys that were written.
  @rawPrefAccess
  Future<Set<String>> setPrefsIfNewer(
    Map<String, ({String value, int updatedAt})> rawEntries, {
    int? nowMs,
  }) async {
    if (rawEntries.isEmpty) return const <String>{};
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return transaction(() async {
      final Map<String, int> storedStamps = <String, int>{
        for (final PreferenceRow row in await (select(
          preferences,
        )..where((t) => t.key.isInKeys(rawEntries.keys))).get())
          row.key: row.updatedAt,
      };
      final Map<String, String> landed = <String, String>{};
      final List<PreferencesCompanion> rows = <PreferencesCompanion>[];
      for (final MapEntry<String, ({String value, int updatedAt})> entry
          in rawEntries.entries) {
        final int? stored = storedStamps[entry.key];
        final int stamp = entry.value.updatedAt;
        if (stored != null && !syncStampNewer(stamp, stored, nowMs: now)) {
          continue;
        }
        final String value = _storedPathPref(entry.key, entry.value.value);
        landed[entry.key] = value;
        rows.add(
          PreferencesCompanion.insert(
            key: entry.key,
            value: value,
            updatedAt: Value<int>(capFutureSyncStamp(stamp, nowMs: now)),
          ),
        );
      }
      if (rows.isEmpty) return const <String>{};
      await batch((Batch b) => b.insertAllOnConflictUpdate(preferences, rows));
      if (_signalsOtherProcesses(landed.keys)) await _bumpPrefsVersion();
      _recordPrefWrite(landed);
      return landed.keys.toSet();
    });
  }

  /// The LWW stamp of one preference row (BUG-1502); null when the row is
  /// absent. 0 means "written before v84 / by a device that had no clock" —
  /// see [Preferences.updatedAt].
  @rawPrefAccess
  Future<int?> getPrefUpdatedAt(String key) async {
    final PreferenceRow? row = await (select(
      preferences,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.updatedAt;
  }

  @rawPrefAccess
  Future<T> getPrefTyped<T>(String key, T defaultValue) async {
    final raw = await getPref(key);
    if (raw == null) return defaultValue;
    return PrefCodec.decode<T>(raw, defaultValue);
  }

  Future<void> setPrefTyped<T>(String key, T value) =>
      setPref(key, PrefCodec.encode(value));

  Future<void> deletePref(String key) => _deletePref(key, null);

  Future<void> _deletePref(String key, PrefWriteTicket? ticket) =>
      transaction(() async {
        await (delete(preferences)..where((t) => t.key.equals(key))).go();
        if (_signalsOtherProcesses(<String>[key])) await _bumpPrefsVersion();
        _recordPrefWrite(<String, String?>{key: null}, ticket);
      });

  /// 全部偏好行的库内原值（形态见 [getPref]）。
  @rawPrefAccess
  Future<Map<String, String>> getAllPrefs() async {
    final rows = await select(preferences).get();
    return Map.fromEntries(rows.map((r) => MapEntry(r.key, r.value)));
  }

  /// Every preference row WITH its LWW stamp (BUG-1502) — the [getAllPrefs]
  /// sibling for callers that must ship the stamp across the wire (interconnect
  /// host book manifest) rather than just display the value.
  @rawPrefAccess
  Future<List<PreferenceRow>> getAllPrefRows() => select(preferences).get();

  // ── media open history（v78：取代 media_items）─────────────────────
  Future<List<MediaOpenHistoryRow>> getAllMediaOpenHistory() => (select(
    mediaOpenHistory,
  )..orderBy([(t) => OrderingTerm.desc(t.openedAt)])).get();

  /// 一条最近打开；没有时 null。
  Future<MediaOpenHistoryRow?> getMediaOpenHistory(
    String mediaSource,
    String mediaId,
  ) =>
      (select(mediaOpenHistory)..where(
            (t) =>
                t.mediaSource.equals(mediaSource) & t.mediaId.equals(mediaId),
          ))
          .getSingleOrNull();

  /// upsert 一条最近打开（PK = (mediaSource, mediaId)，重开同条目刷新行）。
  Future<void> upsertMediaOpenHistory(MediaOpenHistoryCompanion entry) =>
      into(mediaOpenHistory).insertOnConflictUpdate(entry);

  Future<int> deleteMediaOpenHistory(String mediaSource, String mediaId) =>
      (delete(mediaOpenHistory)..where(
            (t) =>
                t.mediaSource.equals(mediaSource) & t.mediaId.equals(mediaId),
          ))
          .go();

  Future<int> deleteMediaOpenHistoryByMediaId(String mediaId) =>
      (delete(mediaOpenHistory)..where((t) => t.mediaId.equals(mediaId))).go();

  /// 该类型只保留最近 [maxItems] 条（按 [MediaOpenHistory.openedAt] 旧者先删；
  /// 旧实现按自增 id 序 trim，v80 起时间就是唯一序）。单条批删——本方法在
  /// 每次打开媒体的热路径上，select 全列会把 snapshot（可能含迁移遗留的
  /// base64 封面）整批拉进 Dart 只为数个数（review5-6）。
  Future<void> trimMediaHistory(String typeId, int maxItems) => customStatement(
    'DELETE FROM media_open_history WHERE media_type = ? AND rowid IN ('
    'SELECT rowid FROM media_open_history WHERE media_type = ? '
    'ORDER BY opened_at DESC LIMIT -1 OFFSET ?)',
    <Object?>[typeId, typeId, maxItems],
  );

  // ── search history ──────────────────────────────────────────────
  Future<List<SearchHistoryItemRow>> getAllSearchHistoryItems() =>
      select(searchHistoryItems).get();

  Future<void> upsertSearchHistoryItem(SearchHistoryItemsCompanion item) async {
    await into(
      searchHistoryItems,
    ).insert(item, mode: InsertMode.insertOrReplace);
  }

  Future<int> deleteSearchHistoryByUniqueKey(String uk) =>
      (delete(searchHistoryItems)..where((t) => t.uniqueKey.equals(uk))).go();

  Future<int> clearSearchHistory(String historyKey) => (delete(
    searchHistoryItems,
  )..where((t) => t.historyKey.equals(historyKey))).go();

  Future<List<SearchHistoryItemRow>> getSearchHistory(String historyKey) =>
      (select(
        searchHistoryItems,
      )..where((t) => t.historyKey.equals(historyKey))).get();

  Future<int> countSearchHistory(String historyKey) async {
    final cnt = countAll();
    final q = selectOnly(searchHistoryItems)
      ..where(searchHistoryItems.historyKey.equals(historyKey))
      ..addColumns([cnt]);
    final row = await q.getSingle();
    return row.read(cnt)!;
  }

  Future<void> trimSearchHistory(String historyKey, int maxItems) async {
    await transaction(() async {
      final count = await countSearchHistory(historyKey);
      if (count <= maxItems) return;
      final surplus = count - maxItems;
      final oldestIds =
          await (select(searchHistoryItems)
                ..where((t) => t.historyKey.equals(historyKey))
                ..orderBy([(t) => OrderingTerm.asc(t.id)])
                ..limit(surplus))
              .map((r) => r.id)
              .get();
      for (final List<int> chunk in _chunkForSqlVariables<int>(
        oldestIds,
        _kVideoDeleteChunkSize,
      )) {
        await (delete(
          searchHistoryItems,
        )..where((t) => t.id.isInKeys(chunk))).go();
      }
    });
  }

  // ── audiobooks ──────────────────────────────────────────────────
  Future<AudiobookRow?> getAudiobookByBookKey(String bookKey) => (select(
    audiobooks,
  )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();

  Future<List<AudiobookRow>> getAllAudiobooks() => select(audiobooks).get();

  /// 整行写入（**会覆盖每一列**）。只给「从同步包物化一整行」这种确实持有全部
  /// 列的场景用。日常「只改其中几列」必须走 [patchAudiobook]——凭空造 companion
  /// 再走这里，本次没设的列会被静默清空（BUG-1678）。
  Future<void> upsertAudiobook(AudiobooksCompanion ab) => into(
    audiobooks,
  ).insert(ab, onConflict: DoUpdate((_) => ab, target: [audiobooks.bookKey]));

  /// 局部更新 audiobooks：**只写 [patch] 里 present 的列**，其余原样不动。
  /// 返回受影响行数（0 = 该 bookKey 尚无行）。
  Future<int> patchAudiobook(String bookKey, AudiobooksCompanion patch) =>
      (update(
        audiobooks,
      )..where((t) => t.bookKey.equals(bookKey))).write(patch);

  /// 保证 [bookKey] 有一行 audiobooks；已存在则**原样不动**（不覆盖任何列）。这是建
  /// `audiobooks` 行的唯一入口（仓库的窄写入口都先经它）。
  ///
  /// 新建的行接过同一身份（`bk:<bookKey>`）现有的登记（v183 I1 复审）：`audiobooks` 行
  /// 被删掉、只剩配对 `srt_books` 行的有声书，登记在配对行上（音频两列 + SRT 路径，
  /// [pickIdentitySrtRow] 选出的那条）。新行照抄它——音频原样、对齐 `srt` + 配对行的 SRT
  /// 路径——之后 [patchAudiobook] 只改本次要改的列，没改的列仍是原登记；不这样做，
  /// 「只换音频」「只换字幕」会造出对齐或音频为空的行，盖掉配对行上的登记（读口
  /// `AudiobookSessionRecord.playbackAudiobook` 有 `audiobooks` 行就只认它）。身份名下
  /// 一行都没有时 NOT NULL 的 alignment 两列填空串，等 [patchAudiobook] 写真值。
  Future<void> ensureAudiobookRow(String bookKey) => transaction(() async {
    final AudiobookRow? existing = await (select(
      audiobooks,
    )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();
    if (existing != null) return;
    final SrtBookRow? registered = pickIdentitySrtRow(
      await (select(
        srtBooks,
      )..where((t) => t.audiobookId.equals(audiobookIdForBook(bookKey)))).get(),
    );
    await into(audiobooks).insert(
      AudiobooksCompanion.insert(
        bookKey: bookKey,
        audioRoot: Value<StoredPath?>(registered?.audioRoot),
        audioPathsJson: Value<List<StoredPathElement>?>(
          registered?.audioPathsJson,
        ),
        alignmentFormat: registered == null ? '' : 'srt',
        alignmentPath: registered?.srtPath,
      ),
    );
  });

  /// 局部更新 srt_books（按 uid）：**只写 [patch] 里 present 的列**。
  /// 返回受影响行数（0 = 该 uid 尚无行）。
  Future<int> patchSrtBook(String uid, SrtBooksCompanion patch) =>
      (update(srtBooks)..where((t) => t.uid.equals(uid))).write(patch);

  /// 有声书身份 [audiobookId]（I1）名下**全部行**的删除——单一身份删除的行部分，一个事务：
  /// 身份名下全部 `srt_books` 行（配对行，含旧版误落的多条；独立字幕书就是它那一行，各自
  /// 级联 uid 命名空间的 cue / 书架 / 合集 / 标签……，见 [deleteSrtBookByUid]），正文书绑定
  /// 再删 `audiobooks` 行与正文 bookKey 命名空间的 cue / 书架登记（[deleteAudiobookByBookKey]；
  /// 只剩配对行、没有 `audiobooks` 行时 cue 也在那里）。最后一行删掉时身份行由触发器删。
  /// 返回删掉的 `srt_books` + `audiobooks` 行数；身份不存在时 0（幂等）。
  ///
  /// 不写墓碑、不碰磁盘：墓碑与「同时删除本地文件」是 app 删除口
  /// （`AudiobookRepository.deleteAudiobookIdentity`）的事；持久目录由删行触发器释放引用、
  /// 唯一回收器删。裸库上的调用方（备份筛选、v187 段 5 存量修复）与 app 删除口共用这一份，
  /// 「删有声书」不再各写各的级联（只删 `audiobooks` 半边会留下配对行顶替书卡，BUG-5955）。
  Future<int> deleteAudiobookIdentityRows(String audiobookId) =>
      transaction(() async {
        int rows = 0;
        final List<SrtBookRow> srtRows = await (select(
          srtBooks,
        )..where((t) => t.audiobookId.equals(audiobookId))).get();
        for (final SrtBookRow srt in srtRows) {
          rows += await deleteSrtBookByUid(srt.uid);
        }
        final String? bookKey = bookKeyOfAudiobookId(audiobookId);
        if (bookKey != null) rows += await deleteAudiobookByBookKey(bookKey);
        return rows;
      });

  Future<int> deleteAudiobookByBookKey(String bookKey) => transaction(() async {
    await (delete(audioCues)..where((t) => t.bookKey.equals(bookKey))).go();
    // TODO-616：纯有声书 shelf_entry 以 mediaType='srt'、entryKey=bookKey 登记
    // （deleteAudiobookByBookKey 拿不到 srtUid——srtUid 级联在上层 host
    // deleteAudiobook；故登记键 = 删除键 = bookKey）。幂等（删 0 行不报错）。
    await deleteShelfEntry(MediaKind.srt, bookKey);
    return (delete(audiobooks)..where((t) => t.bookKey.equals(bookKey))).go();
  });

  // ── video_books ─────────────────────────────────────────────────
  /// v118：`localAddedAt`（本机开始拥有的时刻）插入时未携带 → now；冲突转更新
  /// （同 bookUid 重复登记、互联重下覆盖同一副本）时**永不改写**——那不是重新
  /// 拥有。互联下载登记把 `importedAt` 镜像成 host 值（BUG-2463），本列仍记本机
  /// 落地时刻（语义见 [FushiDatabase.insertEpubBook]）。
  ///
  /// 标题过 [cleanImportedTitle]（末尾 CRC 标签 / 扩展名不是标题）：视频的身份是
  /// `bookUid`、标题只是显示名（用户改名直写本列），所以在写入单点清洗，导入 / 来源
  /// 扫描 / 下载管线 / 互联登记的每条路径都一样；存量行由 v172 迁移清过一次。用户
  /// 改名走 [updateVideoBookTitle]，原样写、不清洗。
  Future<void> upsertVideoBook(VideoBooksCompanion input) =>
      _writeVideoBooks(<VideoBooksCompanion>[input]);

  /// [upsertVideoBook] 的批量版，规则只有这一份（单条就是一个元素的批量）：按给定顺序
  /// 写进同一个事务，删除墓碑一句清完；同一 `bookUid` 出现多次时后一条盖前一条。来源
  /// 首扫按块落库用它，不在循环里逐条调单条版。
  Future<void> upsertVideoBooks(List<VideoBooksCompanion> inputs) =>
      _writeVideoBooks(inputs);

  Future<void> _writeVideoBooks(List<VideoBooksCompanion> inputs) {
    if (inputs.isEmpty) return Future<void>.value();
    final Set<String> uids = <String>{
      for (final VideoBooksCompanion input in inputs)
        if (input.bookUid.present) input.bookUid.value,
    };
    final int now = DateTime.now().millisecondsSinceEpoch;
    final LibraryInsertCapture? capture = LibraryInsertCapture._of(this);
    return transaction(() async {
      final Set<String> existing = capture == null
          ? const <String>{}
          : (await videoBooksByUids(uids)).keys.toSet();
      await batch((Batch b) {
        for (final VideoBooksCompanion input in inputs) {
          final VideoBooksCompanion vb = input.title.present
              ? input.copyWith(
                  title: Value<String>(cleanImportedTitle(input.title.value)),
                )
              : input;
          b.insert(
            videoBooks,
            vb.localAddedAt.present
                ? vb
                : vb.copyWith(localAddedAt: Value<int?>(now)),
            onConflict: DoUpdate(
              (_) => vb.copyWith(localAddedAt: const Value<int?>.absent()),
              target: [videoBooks.bookUid],
            ),
          );
        }
      });
      // 删除传播：重新加入同 bookUid 的视频清除其 sync 删除墓碑（防误判待删）。
      await clearSyncDeletionTombstones('video', uids);
      if (capture == null) return;
      final Map<String, VideoBookRow> created = await videoBooksByUids(
        uids.difference(existing),
      );
      for (final String uid in uids) {
        await capture._record(created[uid]);
      }
    });
  }

  /// 把存量 `video_books.title` 过一遍 [cleanImportedTitle]（v172 迁移步）：只写
  /// 清洗后确有变化的行，返回改写行数；幂等。
  ///
  /// 只读写 `book_uid` / `title` 两列（裸 SQL：迁移阶梯中途表的其它列可能还没齐）。
  /// 不碰统计 / 活动行里的标题快照——它们按 book_uid 归属，与用户改名
  /// （[updateVideoBookTitle]）同一口径。
  Future<int> cleanStoredVideoBookTitles() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT book_uid, title FROM video_books',
    ).get();
    int changed = 0;
    for (final QueryRow row in rows) {
      final String title = row.read<String>('title');
      final String cleaned = cleanImportedTitle(title);
      if (cleaned == title) continue;
      await customStatement(
        'UPDATE video_books SET title = ? WHERE book_uid = ?',
        <Object>[cleaned, row.read<String>('book_uid')],
      );
      changed++;
    }
    return changed;
  }

  /// 一行视频连同它 `(book_uid, 0)` 的进度投影（视图 `video_book_entries`）。
  Future<VideoBookRow?> getVideoBookByBookUid(String bookUid) => (select(
    videoBookEntries,
  )..where((t) => t.bookUid.equals(bookUid))).getSingleOrNull();

  /// [bookUids] 这些视频行（同 [getVideoBookByBookUid]），按 `book_uid` 索引；没有的不在表里。
  Future<Map<String, VideoBookRow>> videoBooksByUids(
    Iterable<String> bookUids,
  ) async => <String, VideoBookRow>{
    for (final VideoBookRow row in await getVideoBooksByBookUids(bookUids))
      row.bookUid: row,
  };

  /// `video_path` 恰是 [paths] 之一的视频行（含进度投影），按 rowid 序（同一路径多行时
  /// 调用方取第一条，与整表读的表序一致）。[paths] 空时不查库。
  ///
  /// 按需查的入口（BUG-5785）：入库判重 / 认搬家不再整表读进内存逐行归一，而是由调用方
  /// 把要找的路径换算成库内形态（`rootRegistry.toStored`，D2 之后来源根 / 受管根下的
  /// 路径是规范的 `fushi-src://` / `fushi-root://`）后等值查。
  Future<List<VideoBookRow>> videoBooksAtStoredPaths(Set<StoredPath> paths) {
    if (paths.isEmpty)
      return Future<List<VideoBookRow>>.value(<VideoBookRow>[]);
    return (select(
      videoBookEntries,
    )..where((t) => t.videoPath.isInValues(paths))).get();
  }

  /// `book_uid` 落在 [base] 这一「同名族」里的全部 uid：[base] 本身与 `<base> (<n>)`
  /// （`coreUniqueVideoBookUid` 防撞名派生的那一族）。走 `video_books` 主键的范围查：
  /// 以 `<base> (` 开头的串恰在 `[<base> (, <base> ))` 区间里（`)` 紧跟 `(`），不整表读。
  Future<Set<String>> videoBookUidsInFamily(String base) async =>
      (await videoBookUidsInFamilies(<String>{base}))[base]!;

  /// [bases] 每一族的 uid（同 [videoBookUidsInFamily]），一条查询取齐；[bases] 里的每个键
  /// 都在结果里（族里没有行时值为空集）。
  Future<Map<String, Set<String>>> videoBookUidsInFamilies(
    Iterable<String> bases,
  ) async {
    final Map<String, Set<String>> out = <String, Set<String>>{
      for (final String base in bases) base: <String>{},
    };
    if (out.isEmpty) return out;
    // CROSS JOIN 钉死「逐族查主键」的次序；两段各走一次主键（等值 / 范围）。
    final List<QueryRow> rows = await customSelect(
      'SELECT f.value AS base, v.book_uid AS book_uid '
      'FROM json_each(?1) f CROSS JOIN video_books v '
      'ON v.book_uid = f.value '
      'UNION ALL '
      'SELECT f.value AS base, v.book_uid AS book_uid '
      'FROM json_each(?1) f CROSS JOIN video_books v '
      "ON v.book_uid >= f.value || ' (' AND v.book_uid < f.value || ' )'",
      variables: <Variable<Object>>[
        Variable<String>(jsonEncode(out.keys.toList(growable: false))),
      ],
      readsFrom: <ResultSetImplementation<HasResultSet, Object?>>{videoBooks},
    ).get();
    for (final QueryRow r in rows) {
      out[r.read<String>('base')]!.add(r.read<String>('book_uid'));
    }
    return out;
  }

  /// `video_path` 在 [directories] 任一目录底下（不含目录自己）的视频行，按入库先后排。走
  /// `video_path` 索引的前缀范围（库内形态规范，见 [videoBooksAtStoredPaths]），不整表读：
  /// 原盘导入逐张盘问「这张盘上有哪些行」用它。
  Future<List<VideoBookRow>> videoBooksUnderStoredPaths(
    Iterable<StoredPath> directories,
  ) async {
    final Set<String> prefixes = <String>{
      for (final StoredPath directory in directories)
        _storedDirectoryPrefix(directory),
    };
    if (prefixes.isEmpty) return const <VideoBookRow>[];
    return (select(videoBookEntries)
          ..where(
            (t) => Expression.or(<Expression<bool>>[
              for (final String prefix in prefixes)
                // 别的前缀已经盖住它：不必再列一段范围。
                if (!prefixes.any((o) => o != prefix && prefix.startsWith(o)))
                  t.videoPath.isBiggerOrEqualValue(prefix) &
                      t.videoPath.isSmallerThanValue(
                        prefix.substring(0, prefix.length - 1) +
                            String.fromCharCode(
                              prefix.codeUnitAt(prefix.length - 1) + 1,
                            ),
                      ),
            ]),
          )
          ..orderBy([
            (t) => OrderingTerm(expression: t.importedAt),
            (t) => OrderingTerm(expression: t.bookUid),
          ]))
        .get();
  }

  /// 目录 [directory] 底下所有库内路径的公共前缀（以分隔符结尾）。根外的 Windows 路径存
  /// 反斜杠，其余形态一律 `/`（POSIX 目录名里可以有反斜杠，那不是分隔符）。
  static String _storedDirectoryPrefix(StoredPath directory) {
    final String stored = directory.encode();
    final String separator = switch (directory) {
      ExternalPath(:final String absolute)
          when !absolute.startsWith('/') && absolute.contains(r'\') =>
        r'\',
      _ => '/',
    };
    return stored.endsWith(separator) ? stored : '$stored$separator';
  }

  /// 还没有内容指纹（`video_content_fingerprints` 无行）的视频行，按 rowid 序。指纹补算
  /// 只看这些行（加上调用方点名复查的），不整表读（BUG-5785）。
  Future<List<VideoBookRow>> videoBooksWithoutContentFingerprint() =>
      (select(videoBookEntries)..where(
            (t) => notExistsQuery(
              select(videoContentFingerprints)
                ..where((f) => f.bookUid.equalsExp(t.bookUid)),
            ),
          ))
          .get();

  /// 全部视频行（含进度投影，见 [getVideoBookByBookUid]）。
  Future<List<VideoBookRow>> allVideoBooks() => select(videoBookEntries).get();

  /// 媒体服务器入库视频行（`video_path` 为 `media-server://...`；SQLite `LIKE` 对
  /// ASCII 大小写不敏感，与 `isMediaServerVideoPath` 同口径），用于重建索引时的同作品
  /// 对账，避免整表读出本机视频行。
  Future<List<VideoBookRow>> mediaServerVideoBooks() => (select(
    videoBookEntries,
  )..where((VideoBookEntries t) => t.videoPath.like('media-server://%'))).get();

  /// 全部视频行的瘦投影：只取 `book_uid` / `title` / `video_path`，顺序同
  /// [allVideoBooks]（rowid）。
  ///
  /// 设置 › 存储页开页时要整库视频清单，但只用这三列。整行读会把 `playlistJson`
  /// 等几十列一起经 drift 后台 isolate 拷回 UI isolate 解码，库大时开页卡顿
  /// （BUG：settings-storage-page-open-jank）。
  Future<List<({String bookUid, String title, String videoPath})>>
  allVideoBookPaths() async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(videoBooks)..addColumns(<Expression<Object>>[
          videoBooks.bookUid,
          videoBooks.title,
          videoBooks.videoPath,
        ]);
    return <({String bookUid, String title, String videoPath})>[
      for (final TypedResult r in await query.get())
        (
          bookUid: r.read(videoBooks.bookUid)!,
          title: r.read(videoBooks.title)!,
          videoPath: rootRegistry.localPathOrEmpty(
            r.readWithConverter<StoredPath?, String>(videoBooks.videoPath),
          ),
        ),
    ];
  }

  /// 全部视频行的 uid 与库内路径。写事务里要按路径找出受影响的视频时用：事务里读得到自己刚写
  /// 的，又不必把整行（含 `playlistJson` 等几十列）搬出来。
  Future<List<({String bookUid, StoredPath? videoPath})>>
  videoBookStoredPaths() async => <({String bookUid, StoredPath? videoPath})>[
    for (final TypedResult row
        in await (selectOnly(videoBooks)..addColumns(<Expression<Object>>[
              videoBooks.bookUid,
              videoBooks.videoPath,
            ]))
            .get())
      (
        bookUid: row.read(videoBooks.bookUid)!,
        videoPath: row.readWithConverter<StoredPath?, String>(
          videoBooks.videoPath,
        ),
      ),
  ];

  /// 有封面指针的视频行的瘦投影（存储页「封面」类目按条目列视频封面）：`book_uid` /
  /// `title` / 封面的本机绝对路径。指针解析不出本机路径的行不在结果里。
  Future<List<({String bookUid, String title, String coverPath})>>
  allVideoBookCoverPaths() async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(videoBooks)
          ..addColumns(<Expression<Object>>[
            videoBooks.bookUid,
            videoBooks.title,
            videoBooks.coverPath,
          ])
          ..where(videoBooks.coverPath.isNotNull());
    return <({String bookUid, String title, String coverPath})>[
      for (final TypedResult r in await query.get())
        if (rootRegistry.localPathOrEmpty(
              r.readWithConverter<StoredPath?, String>(videoBooks.coverPath),
            )
            case final String path when path.isNotEmpty)
          (
            bookUid: r.read(videoBooks.bookUid)!,
            title: r.read(videoBooks.title)!,
            coverPath: path,
          ),
    ];
  }

  /// [coverPath] 是否还被视频行之外的封面列（合集自有封面、关联条目封面、合集背景图）
  /// 指着：是的话清掉视频行的指针也回收不了这个文件。
  Future<bool> isVideoCoverReferencedBeyondVideoBooks(
    StoredPath coverPath,
  ) async {
    Future<bool> any(
      TableInfo<Table, Object?> table,
      GeneratedColumnWithTypeConverter<StoredPath?, String> column,
    ) async {
      final Expression<int> n = countAll();
      final TypedResult row =
          await (selectOnly(table)
                ..addColumns(<Expression<Object>>[n])
                ..where(column.equalsValue(coverPath)))
              .getSingle();
      return row.read(n)! > 0;
    }

    return await any(mediaCollections, mediaCollections.coverPath) ||
        await any(collectionRelations, collectionRelations.coverPath) ||
        await any(collectionScrapeMeta, collectionScrapeMeta.backdropPath);
  }

  /// 释放一条视频行的封面指针（存储页删「自动截帧封面」的数据库一步）：同一个事务里
  /// 先确认 [coverPath] 没有被视频行之外的封面列指着，再只在指针仍等于 [coverPath]
  /// 时清空。文件本身由受管文件账本回收：清指针的那次写由库触发器在同一事务里释放
  /// 账本引用，无人引用后回收器删文件。
  Future<CoverReleaseOutcome> releaseVideoBookCover({
    required String bookUid,
    required StoredPath coverPath,
  }) => transaction(() async {
    if (await isVideoCoverReferencedBeyondVideoBooks(coverPath)) {
      return CoverReleaseOutcome.referencedElsewhere;
    }
    final int n =
        await (update(videoBooks)..where(
              ($VideoBooksTable t) =>
                  t.bookUid.equals(bookUid) &
                  t.coverPath.equalsValue(coverPath),
            ))
            .write(
              const VideoBooksCompanion(coverPath: Value<StoredPath?>(null)),
            );
    return n > 0
        ? CoverReleaseOutcome.released
        : CoverReleaseOutcome.pointerChanged;
  });

  /// 按一批 bookUid 取行（`IN` 分块；不存在的 uid 不在结果里，顺序不保证）。
  /// 批量操作取删前快照用，代替逐条 [getVideoBookByBookUid]（BUG-4748）。
  Future<List<VideoBookRow>> getVideoBooksByBookUids(
    Iterable<String> bookUids,
  ) async {
    final List<VideoBookRow> rows = <VideoBookRow>[];
    for (final List<String> chunk in _chunkForSqlVariables<String>(
      bookUids.toSet().toList(growable: false),
      _kVideoDeleteChunkSize,
    )) {
      rows.addAll(
        await (select(
          videoBookEntries,
        )..where((t) => t.bookUid.isInKeys(chunk))).get(),
      );
    }
    return rows;
  }

  /// [bookUids] 里尚未归属来源的回填 [sourceId]，一条语句写完。
  ///
  /// 来源重扫复用手动导入的同路径视频时使用。只写 `source_id`，避免以整行 upsert
  /// 意外覆盖观看进度、字幕、封面或用户资料；已属于其它来源的行保持原归属。
  Future<int> assignVideoBooksSourceIfNull(
    Iterable<String> bookUids,
    int sourceId,
  ) => _updateVideoBooks(
    bookUids,
    VideoBooksCompanion(sourceId: Value<int?>(sourceId)),
    also: ($VideoBooksTable t) => t.sourceId.isNull(),
  );

  /// 无条件把 [bookUids] 改归属到 [sourceId]（只写 `source_id`，不动其它列），一条语句写完。
  ///
  /// 下载管线把文件放进托管来源根目录后用它收口归属：文件物理上就在这个来源
  /// 里，哪怕扫描器抢先按别的（重叠的）来源建了行，也该归托管来源，否则按
  /// `source_id` 过滤的刮削计划看不到刚导入的文件。
  Future<int> assignVideoBooksSource(Iterable<String> bookUids, int sourceId) =>
      _updateVideoBooks(
        bookUids,
        VideoBooksCompanion(sourceId: Value<int?>(sourceId)),
      );

  /// 把 [bookUids] 的入库分组方式记成 [mode]，一条语句写完。
  Future<int> setVideoBooksGroupingMode(
    Iterable<String> bookUids,
    String mode,
  ) => _updateVideoBooks(
    bookUids,
    VideoBooksCompanion(videoGroupingMode: Value<String>(mode)),
  );

  /// 一条语句把 [change] 写到 [bookUids] 里（还满足 [also] 的）各行；一行都不点名就不碰库。
  Future<int> _updateVideoBooks(
    Iterable<String> bookUids,
    VideoBooksCompanion change, {
    Expression<bool> Function($VideoBooksTable t)? also,
  }) async {
    if (bookUids.isEmpty) return 0;
    return (update(videoBooks)..where(($VideoBooksTable t) {
          final Expression<bool> named = t.bookUid.isInKeys(bookUids);
          return also == null ? named : named & also(t);
        }))
        .write(change);
  }
}

/// [PrefsCore] 在一条连接上的持久层：就是这条连接自己的偏好读写入口。
/// 一层事务里按执行顺序记下的偏好行写入（见 [_FushiDbPrefsMedia.transaction]）。
final class _PrefTxFrame {
  _PrefTxFrame({required this.parent, required this.outerZone});

  /// 外面那一层（没有 = 最外层）。
  final _PrefTxFrame? parent;

  /// 最外层事务被调用时所在的 Zone，即事务之外。
  final Zone outerZone;

  /// 最外层提交后要执行的动作（[_FushiDbPrefsMedia.afterCommit]）。
  final List<void Function()> afterCommit = <void Function()>[];

  /// 最外层帧的提交序号（事务体里取）；内层帧不用。
  int order = 0;

  /// 这一层已经结束（成功并入外层 / 已报告，或已回滚）。
  bool closed = false;

  final List<PrefRowsWrite> writes = <PrefRowsWrite>[];

  /// 这一层（含并进来的内层）改过库里定义的根（来源表 / 下载根偏好）。
  bool definedRootsChanged = false;

  /// 这一层攒下的表更新；drift 还没建起这一层事务时为 null。
  _FrameTableUpdates? tableUpdates;

  List<PrefWriteTicket> get tickets => <PrefWriteTicket>[
    for (final PrefRowsWrite write in writes) ?write.ticket,
  ];
}

/// 一层事务的表更新缓冲（见 [_FushiDbPrefsMedia.streamQueries]）。drift 在这一层结束时
/// （提交与回滚都会）调一次 [handleTableUpdates]，这里只记下，不广播。
// ignore: invalid_use_of_internal_member
final class _FrameTableUpdates extends StreamQueryStore {
  final Set<TableUpdate> updates = <TableUpdate>{};

  /// drift 已经结束这一层：此后再交给它的更新没有人会发出去。
  bool settled = false;

  @override
  void handleTableUpdates(Set<TableUpdate> updates) {
    settled = true;
    this.updates.addAll(updates);
  }
}

final class _DatabasePrefsBacking implements PrefsBacking {
  _DatabasePrefsBacking(this._db);

  final _FushiDbPrefsMedia _db;

  @override
  Future<Map<String, String>> readAllPrefs() => _db.getAllPrefs();

  @override
  Future<String?> readPref(String key) => _db.getPref(key);

  /// 写入口在每个偏好写事务里推进的那一行（[FushiDatabase.prefsVersionKey]）。
  @override
  String get versionKey => FushiDatabase.prefsVersionKey;

  @override
  Future<String?> readVersionRow() =>
      _db.getPref(FushiDatabase.prefsVersionKey);

  @override
  Future<void> writePrefs(
    Map<String, String> entries,
    PrefWriteTicket ticket,
  ) => _db._setPrefs(entries, ticket);

  @override
  Future<void> deletePrefRow(String key, PrefWriteTicket ticket) =>
      _db._deletePref(key, ticket);
}

/// 一个有声书身份名下挂着多条 `srt_books` 行时（旧版书架误落的配对形态行与配对行共用
/// 正文），代表这个身份的那一条：uid 恰为 `srtbook_epub_<book_key>` 的配对行优先，其次
/// 最早导入的（同时刻按 id）。没有行时 null。读口（`resolveAudiobookSession`）与建
/// `audiobooks` 行时接过配对行登记（[FushiDatabase.ensureAudiobookRow]）共用这一个判据。
SrtBookRow? pickIdentitySrtRow(Iterable<SrtBookRow> rows) {
  SrtBookRow? first;
  for (final SrtBookRow row in rows) {
    if (row.uid == '$kEpubBackedSrtUidPrefix${row.bookKey}') return row;
    if (first == null ||
        row.importedAt < first.importedAt ||
        (row.importedAt == first.importedAt && row.id < first.id)) {
      first = row;
    }
  }
  return first;
}

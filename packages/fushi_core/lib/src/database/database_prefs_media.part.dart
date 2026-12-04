// 偏好 KV / 最近打开流 / 搜索历史 / 有声书（God 类拆分 2026-08：part+mixin，仓库 reader_fushi
// part 先例；mixin 是真类成员——可被测试子类 override、虚分派正常
// （extension 方案在此翻车过）；私有 mixin 不进公共 API 面。
part of 'database.dart';

/// 遗留书签偏好键族的前缀：`bookmarks_<旧 bookKey>`（书签进 `bookmarks` 表之前存在偏好
/// 里，值是 JSON 列表；更早是 `bookmarks_<ttu_book_id>`）。旧 bookKey 由书名派生，所以这是
/// 一个**内容键族**：读写它的两处（[_FushiDbPrefsMedia.migrateLegacyBookmarkPreferences]、
/// fushi_audio 的 `BookmarkRepository`）与 app 偏好键登记表里的键族声明共用这个常量
/// （BUG-5618）。键名冻结，不追改。
const String kLegacyBookmarksPrefKeyPrefix = 'bookmarks_';

/// 一行 `audiobooks` 是否拥有同 bookKey 的 `srt_books` 行（它的 srt 半边）。
extension AudiobookRowPairing on AudiobookRow {
  /// 带对齐字幕 = 真有声书：导入对话框、工作室、对齐服务、互联收包写配对 srt 行之前
  /// 都先写对齐（`alignmentPath` / `alignmentFormat` 是 NOT NULL 列，真有声书恒非空）。
  /// 两列都空的是旧版 audioOnly 导入误落的脏行，同 bookKey 的 srt 行才是真书。
  ///
  /// 删除级联（`deleteAudiobookAndPairedSrtBooks`）与脏行愈合
  /// （`SrtBookRepository._healDirtyAudiobookRow`）共用这一处判据。
  bool get ownsPairedSrtBooks =>
      alignmentPath.isNotEmpty || alignmentFormat.isNotEmpty;
}

mixin _FushiDbPrefsMedia
    on _$FushiDatabase, _FushiDbInfra, _FushiDbLibrary, _FushiDbTagsSync {
  // ── preferences helpers ─────────────────────────────────────────
  PrefsCore? _prefsCore;

  /// 本连接的偏好缓存：进程内读偏好的唯一入口（见 [PrefsCore]）。下面每个偏好写入口都在
  /// 事务体里、语句执行之后登记改过的行（[_recordPrefWrite]），最外层事务提交后整批报告给
  /// 它，所以经哪个入口写都不会留下第二份过期副本。没人取过它的连接（后台 isolate 的只写
  /// 连接）不建缓存，登记只是往事务帧里追加一条记录。
  PrefsCore get prefsCore =>
      _prefsCore ??= PrefsCore(_DatabasePrefsBacking(this));

  /// 事务帧的 zone key：**每条连接一个**。别的连接的事务 zone 里调本连接的写入口时，本连接
  /// 看不到那一帧，自己开最外层帧、提交后报告给自己的缓存。
  final Object _prefTxZoneKey = Object();

  /// 最外层事务的串行序号：在事务体里（持有连接写锁时）取，所以与库里的提交顺序一致。
  int _prefCommitOrder = 0;

  _PrefTxFrame? _openPrefTxFrame() {
    final Object? frame = Zone.current[_prefTxZoneKey];
    return frame is _PrefTxFrame && !frame.closed ? frame : null;
  }

  /// 每层事务一帧，帧里按执行顺序记着这一层改过的偏好行：
  ///
  /// * 这一层成功结束：有外层就并进外层的帧（保存点释放，落不落盘还看外层）；没有外层 =
  ///   已提交，整批交给 [PrefsCore.commitBaseWrites]——先全部写进缓存再发一次信号，监听者
  ///   不会逐键看到应用了一半的配置（应用一份配置 = 一个事务里几百次写）。
  /// * 这一层抛出（保存点 / 整个事务回滚）：这一层的记录全部丢弃，其中乐观写的凭据交给
  ///   [PrefsCore.abandonWrites]，缓存退回库里的真值。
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
    final _PrefTxFrame frame = _PrefTxFrame();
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
        rethrow;
      }
      frame.closed = true;
      if (frame.writes.isEmpty) return result;
      if (parent != null && !parent.closed) {
        parent.writes.addAll(frame.writes);
      } else {
        // 外层帧已经结束还在跑的内层（没被 await 的写）：按此刻的顺序自己报告。
        if (frame.order == 0) frame.order = ++_prefCommitOrder;
        _prefsCore?.commitBaseWrites(frame.order, frame.writes);
      }
      return result;
    }, zoneValues: <Object?, Object?>{_prefTxZoneKey: frame});
  }

  /// 登记一次已经执行的偏好行写入（[entries] 值为 null = 删除这一行）。必须在本连接的
  /// [transaction] 体里、语句执行**之后**调：事务外没有帧可记，直接抛。
  void _recordPrefWrite(
    Map<String, String?> entries, [
    PrefWriteTicket? ticket,
  ]) {
    final _PrefTxFrame? frame = _openPrefTxFrame();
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
  /// 事务里执行，执行完把 [rows]（值为 null = 删除）登记进这次事务的提交报告。绕开它的
  /// 直写不会进 [prefsCore]（守卫 `prefs_single_cache_guard_test` 按文件钉住）。
  Future<void> writePrefRowsDirect(
    Map<String, String?> rows,
    Future<void> Function() write,
  ) => transaction(() async {
    await write();
    _recordPrefWrite(rows);
  });

  /// `preferences` 表里的**状态行**（同步游标、远端目录缓存、设备清单这类不是用户设置的
  /// KV）的写入口：与 [setPref] 的区别只有不抬 `prefs_version`（它们变了不该让别的进程整表
  /// 重读）、不动 LWW 戳。照样进提交报告，所以本连接的 [prefsCore] 里不会留一份过期的行。
  Future<void> putPrefStateRow(String key, String value) =>
      transaction(() async {
        await into(preferences).insertOnConflictUpdate(
          PreferencesCompanion.insert(key: key, value: value),
        );
        _recordPrefWrite(<String, String?>{key: value});
      });

  /// 删一批状态行（见 [putPrefStateRow]）；空集合不开事务。
  Future<void> deletePrefStateRows(Iterable<String> keys) async {
    final List<String> rows = keys.toList(growable: false);
    if (rows.isEmpty) return;
    await transaction(() async {
      await (delete(preferences)..where((t) => t.key.isIn(rows))).go();
      _recordPrefWrite(<String, String?>{
        for (final String key in rows) key: null,
      });
    });
  }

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
    final String escaped = prefix
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final SimpleSelectStatement<$PreferencesTable, PreferenceRow> q = select(
      preferences,
    )..where((t) => t.key.like('$escaped%', escapeChar: r'\'));
    return <PreferenceRow>[
      for (final PreferenceRow row in await q.get())
        if (row.key.startsWith(prefix)) row,
    ];
  }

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
    Map<String, String> entries,
    PrefWriteTicket? ticket,
  ) async {
    if (entries.isEmpty) return;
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
      for (final MapEntry<String, String> entry in entries.entries) {
        await into(preferences).insert(
          PreferencesCompanion.insert(
            key: entry.key,
            value: entry.value,
            updatedAt: Value<int>(now),
          ),
          onConflict: _keepStampIfUnchanged,
        );
      }
      // Bump the cross-process change signal once for the whole group (it is a
      // change *signal*, not a per-key counter). Skip when the group only
      // carries the version key itself (a direct write of it — e.g. a
      // sync/backup restore replaying the persisted counter — must NOT
      // recursively bump on top of its own value, which would double-count and
      // break monotonic alignment).
      if (entries.keys.any(
        (String key) => key != FushiDatabase.prefsVersionKey,
      )) {
        await _bumpPrefsVersion();
      }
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
  /// The bump happens once for the whole group (it is a change *signal*, not a
  /// per-key counter) and is skipped when the group only carries the version
  /// key itself. An empty map is a no-op — no transaction, no bump.
  Future<void> setPrefs(Map<String, String> entries) =>
      _setPrefs(entries, null);

  /// Atomically replaces one preference only while its raw persisted value is
  /// still [expectedValue]. A successful non-version write advances
  /// [FushiDatabase.prefsVersionKey] in the same transaction; a failed comparison changes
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
    return transaction(() async {
      final int updated =
          await (update(preferences)..where(
                (t) => t.key.equals(key) & t.value.equals(expectedValue),
              ))
              .write(
                PreferencesCompanion(
                  value: Value<String>(newValue),
                  // BUG-1502: same rule as [setPref] — a write that changes the
                  // value advances the LWW stamp; a same-value write keeps it.
                  updatedAt: newValue == expectedValue
                      ? const Value<int>.absent()
                      : Value<int>(DateTime.now().millisecondsSinceEpoch),
                ),
              );
      if (updated != 1) return false;
      if (key != FushiDatabase.prefsVersionKey) {
        await _bumpPrefsVersion();
      }
      _recordPrefWrite(<String, String?>{key: newValue});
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
  Future<bool> insertPrefIfAbsent(String key, String value) async {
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
      if (key != FushiDatabase.prefsVersionKey) {
        await _bumpPrefsVersion();
      }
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
  /// called from within an enclosing transaction — which every caller
  /// ([setPref] / [setPrefs] / [compareAndSetPref] / [setPrefIfNewer] /
  /// [insertPrefIfAbsent]) provides — so that drift's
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
  /// Bumps the cross-process prefs version exactly when it writes, so a popup /
  /// second process re-reads instead of serving a stale cached name.
  @rawPrefAccess
  Future<bool> setPrefIfNewer(
    String key,
    String value, {
    required int updatedAt,
    int? nowMs,
  }) async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return transaction(() async {
      final PreferenceRow? existing = await (select(
        preferences,
      )..where((t) => t.key.equals(key))).getSingleOrNull();
      if (existing != null &&
          !syncStampNewer(updatedAt, existing.updatedAt, nowMs: now)) {
        return false;
      }
      await into(preferences).insertOnConflictUpdate(
        PreferencesCompanion.insert(
          key: key,
          value: value,
          updatedAt: Value<int>(capFutureSyncStamp(updatedAt, nowMs: now)),
        ),
      );
      if (key != FushiDatabase.prefsVersionKey) {
        await _bumpPrefsVersion();
      }
      _recordPrefWrite(<String, String?>{key: value});
      return true;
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

  /// 「比较后写入」（BUG-3537）：仅当 int 偏好 [stampKey]（缺省按 0 读）仍等于
  /// [expectedStamp] 时执行 [write]，返回是否执行。
  ///
  /// 给「位置 + 时间戳」成对存在偏好里的播放断点（视频 / 有声书）用：出站同步在
  /// 「读本地 → 等网络 → 写本地」之间，本机作为互联 host 的对端 PUT 或本机播放器
  /// 可能已写进更新的断点；时间戳一变，旧决策即作废，放弃这次落地交给下一轮。
  /// 重读与 [write] 同在一个事务里（[write] 内的 drift 写自动落进同一事务），
  /// 中间不会有写者插队。
  @rawPrefAccess
  Future<bool> runIfIntPrefUnchanged({
    required String stampKey,
    required int expectedStamp,
    required Future<void> Function() write,
  }) => transaction(() async {
    final int current = await getPrefTyped<int>(stampKey, 0);
    if (current != expectedStamp) return false;
    await write();
    return true;
  });

  // ── 带戳 int 偏好对（BUG-5610）────────────────────────────────────
  //
  // 有声书断点 `audiobook_pos_` / 调轴 `audiobook_delay_` 等是「值键 + `…at_` 戳键」
  // 成对存在偏好表里的 LWW 状态：值与戳必须同一事务读、判、写，否则并发写者能插进
  // 两次提交之间（落下「对端的值 + 本机的戳」），进程死在中间则是「新值 + 旧戳」，
  // 「先读后写」的 LWW 还会拿过期快照把更新的值覆盖掉。这一对只经下面两个入口写。

  /// 本机发起的带戳写（用户调轴 / 播放器落断点）：值没变（缺省按 0 读）什么都不写、
  /// 返回 false（戳的语义是「值最后一次变动的时刻」，BUG-2328）；变了就把值与戳**一次提交**
  /// 写下，返回 true。
  ///
  /// 戳取 `max(now, 已存戳 + 1)`：已存戳可能来自时钟略快的对端（host 允许 +5 分钟
  /// 偏差），本机这次写入在因果上晚于它，必须严格更新，否则下一轮 LWW 会让旧的
  /// 对端值把用户刚做的改动拉回去。
  @rawPrefAccess
  Future<bool> writeLocalStampedIntPref({
    required String valueKey,
    required String stampKey,
    required int value,
  }) => transaction(() async {
    if (await getPrefTyped<int>(valueKey, 0) == value) return false;
    final int now = DateTime.now().millisecondsSinceEpoch;
    // 已存的毒戳（超出未来余量）按 0 看：不拿它 +1，否则本机写下去的仍是毒戳（BUG-3367）。
    final int stored = trustedStoredSyncStamp(
      await getPrefTyped<int>(stampKey, 0),
      nowMs: now,
    );
    await setPrefs(<String, String>{
      valueKey: PrefCodec.encode(value),
      stampKey: PrefCodec.encode(now > stored ? now : stored + 1),
    });
    return true;
  });

  /// 落地对端带戳值（同步 pull / host 收 PUT）：仅当 [stampMs] **严格大于**库里
  /// [stampKey] 的当前值（缺省 0）时把值与戳一次提交写下，返回是否写入。重读与
  /// 写入同一事务，调用方拿着过期快照也不会盖掉期间本机写下的更新值。平局保留已存
  /// 值（与 `resolveDelayLww` 的 a 侧平局规则一致）。两侧的戳按 [syncStampNewer] 看、
  /// 落地戳截到 [capFutureSyncStamp]（毒戳不压住正常值、也不随落地扩散，BUG-3367）。
  @rawPrefAccess
  Future<bool> applyStampedIntPrefIfNewer({
    required String valueKey,
    required String stampKey,
    required int value,
    required int stampMs,
    int? nowMs,
  }) => transaction(() async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final int stored = await getPrefTyped<int>(stampKey, 0);
    if (!syncStampNewer(stampMs, stored, nowMs: now)) return false;
    await setPrefs(<String, String>{
      valueKey: PrefCodec.encode(value),
      stampKey: PrefCodec.encode(capFutureSyncStamp(stampMs, nowMs: now)),
    });
    return true;
  });

  Future<void> deletePref(String key) => _deletePref(key, null);

  Future<void> _deletePref(String key, PrefWriteTicket? ticket) =>
      transaction(() async {
        await (delete(preferences)..where((t) => t.key.equals(key))).go();
        _recordPrefWrite(<String, String?>{key: null}, ticket);
      });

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

  Future<void> migrateLegacyBookmarkPreferences() async {
    if (!await _tableExists('preferences')) {
      return;
    }
    if (!await _tableExists('bookmarks')) {
      return;
    }
    // Legacy `bookmarks_<int>` prefs predate the v16 book-key migration and key
    // on the int ttu_book_id column. After v16 that column is gone (renamed to
    // book_key) and the v16 prefs migration already drained/re-keyed these, so
    // this drainer is a no-op on the post-v16 schema. Guard on the column so it
    // only runs against the pre-v16 schema it understands.
    if (!await _columnExists('bookmarks', 'ttu_book_id')) {
      return;
    }
    final Map<String, String> allPrefs = await getAllPrefs();
    await transaction(() async {
      for (final MapEntry<String, String> entry in allPrefs.entries) {
        if (!entry.key.startsWith(kLegacyBookmarksPrefKeyPrefix)) continue;
        final int? ttuBookId = int.tryParse(
          entry.key.substring(kLegacyBookmarksPrefKeyPrefix.length),
        );
        if (ttuBookId == null || entry.value.isEmpty) continue;
        final QueryRow countRow = await customSelect(
          'SELECT COUNT(*) AS c FROM bookmarks WHERE ttu_book_id = ?',
          variables: [Variable<int>(ttuBookId)],
        ).getSingle();
        final int existing = countRow.read<int>('c');
        if (existing == 0) {
          List<dynamic> list;
          try {
            list = jsonDecode(entry.value) as List<dynamic>;
          } catch (_) {
            await customStatement('DELETE FROM preferences WHERE key = ?', [
              entry.key,
            ]);
            continue;
          }
          for (final dynamic raw in list) {
            if (raw is! Map<String, dynamic>) continue;
            final int sectionIndex = raw['sectionIndex'] as int? ?? 0;
            final int normCharOffset = raw['normCharOffset'] as int? ?? 0;
            final String label = raw['label'] as String? ?? '';
            final DateTime createdAt =
                DateTime.tryParse(raw['createdAt'] as String? ?? '') ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
            final int rowBookId = raw['ttuBookId'] as int? ?? ttuBookId;
            // bookmarks.ttu_book_id is a FK to epub_books(id). Legacy TTU ids
            // need not map to an imported epub, and INSERT OR IGNORE does NOT
            // suppress FK violations — an unmatched id would abort the whole
            // upgrade transaction (app can't open the DB). Skip orphans.
            final bookExists = await customSelect(
              'SELECT 1 FROM epub_books WHERE id = ? LIMIT 1',
              variables: [Variable<int>(rowBookId)],
            ).getSingleOrNull();
            if (bookExists == null) continue;
            await customStatement(
              'INSERT OR IGNORE INTO bookmarks '
              '(ttu_book_id, section_index, norm_char_offset, label, '
              'created_at, book_title, page_in_chapter, total_pages_in_chapter) '
              'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
              [
                rowBookId,
                sectionIndex,
                normCharOffset,
                label,
                createdAt.millisecondsSinceEpoch,
                raw['bookTitle'] as String?,
                raw['pageInChapter'] as int?,
                raw['totalPagesInChapter'] as int?,
              ],
            );
          }
        }
        await customStatement('DELETE FROM preferences WHERE key = ?', [
          entry.key,
        ]);
      }
    });
  }

  // ── media open history（v78：取代 media_items）─────────────────────
  Future<List<MediaOpenHistoryRow>> getAllMediaOpenHistory() => (select(
    mediaOpenHistory,
  )..orderBy([(t) => OrderingTerm.desc(t.openedAt)])).get();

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
      await (delete(
        searchHistoryItems,
      )..where((t) => t.id.isIn(oldestIds))).go();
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

  /// 保证 [bookKey] 有一行 audiobooks；已存在则**原样不动**（不覆盖任何列）。
  /// NOT NULL 的 alignment 两列新建时填空串，等 [patchAudiobook] 写真值。
  Future<void> ensureAudiobookRow(String bookKey) => transaction(() async {
    final AudiobookRow? existing = await (select(
      audiobooks,
    )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();
    if (existing != null) return;
    await into(audiobooks).insert(
      AudiobooksCompanion.insert(
        bookKey: bookKey,
        alignmentFormat: '',
        alignmentPath: '',
      ),
    );
  });

  /// 局部更新 srt_books（按 uid）：**只写 [patch] 里 present 的列**。
  /// 返回受影响行数（0 = 该 uid 尚无行）。
  Future<int> patchSrtBook(String uid, SrtBooksCompanion patch) =>
      (update(srtBooks)..where((t) => t.uid.equals(uid))).write(patch);

  /// 「用户删掉了这本有声书」的唯一 DB 级联（BUG-5828）：删 `audiobooks` 行、它在
  /// bookKey 命名空间下的 cue 与 srt shelf_entry，**连同它的 srt 半边**——同 bookKey
  /// 的 `srt_books` 行（`writeEpubBackedSrtBook` 写的配对行，含互联下载落地时沿用
  /// 对端 uid 的那种），一个事务。
  ///
  /// 调用方：删除弹窗（`AudiobookRepository.deleteAudiobook`）、消费远端 `audiobook`
  /// 删除墓碑（同一个 repository 方法，`propagateDeletion: false`）、互联 host 删除、
  /// 备份按类目剥离有声书。以前只删 `audiobooks` 半边，配对行留下来继续顶替书架上
  /// 的原书卡（`audiobookShadowedBookKeys`），音频指着已删的持久目录。
  ///
  /// srt 半边的归属判据与 [AudiobookRowPairing.ownsPairedSrtBooks] 同源：只有带对齐
  /// 字幕的真有声书才拥有同 bookKey 的 srt 行。没对齐的脏行（旧版 audioOnly 误落）
  /// 旁边那条 srt 行才是真书（`SrtBookRepository._healDirtyAudiobookRow` 的判据），
  /// 这时只删脏行。bookKey 为空时不碰任何 srt 行（空 bookKey 的 srt 行是独立字幕书）。
  /// 配对行的跨设备身份是 bookKey，由调用方写的 `audiobook` 墓碑覆盖，这里不写也
  /// 不要求 `srtbook` 墓碑。
  ///
  /// 返回删掉的 `audiobooks` 行数，以及删之前的 `audiobooks` 行与被一并删掉的 srt
  /// 行（调用方据此回收它们登记的存储，`reclaimDeletedAudiobookStorage`，BUG-5831；
  /// 行一删就查不到了）。
  Future<
    ({
      int audiobookRows,
      AudiobookRow? audiobook,
      List<SrtBookRow> pairedSrtBooks,
    })
  >
  deleteAudiobookAndPairedSrtBooks(String bookKey) => transaction(() async {
    final AudiobookRow? row = await getAudiobookByBookKey(bookKey);
    final List<SrtBookRow> pairedSrtBooks =
        bookKey.isNotEmpty && row != null && row.ownsPairedSrtBooks
        ? await getSrtBooksByBookKey(bookKey)
        : const <SrtBookRow>[];
    for (final SrtBookRow srt in pairedSrtBooks) {
      await deleteSrtBookByUid(srt.uid);
    }
    final int audiobookRows = await deleteAudiobookRowOnly(bookKey);
    return (
      audiobookRows: audiobookRows,
      audiobook: row,
      pairedSrtBooks: pairedSrtBooks,
    );
  });

  /// 只删 `audiobooks` 这一行（及它 bookKey 命名空间下的 cue 与 srt shelf_entry），
  /// **不碰**同 bookKey 的 `srt_books` 行。
  ///
  /// 不是「删除有声书」：用户删除一律走 [deleteAudiobookAndPairedSrtBooks]。本方法只给
  /// 「这行登记本身要撤掉、旁边的 srt 行是真书」的调用方——愈合没对齐的脏行
  /// （`SrtBookRepository._healDirtyAudiobookRow`）、撤销一次登记回到前态（漫画音频
  /// `restoreAudiobookRegistration`）——以及上面的级联自身。
  Future<int> deleteAudiobookRowOnly(String bookKey) => transaction(() async {
    await (delete(audioCues)..where((t) => t.bookKey.equals(bookKey))).go();
    // TODO-616：纯有声书 shelf_entry 以 mediaType='srt'、entryKey=bookKey 登记
    // （登记键 = 删除键 = bookKey）。幂等（删 0 行不报错）。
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
  Future<void> upsertVideoBook(VideoBooksCompanion input) async {
    final VideoBooksCompanion vb = input.title.present
        ? input.copyWith(
            title: Value<String>(cleanImportedTitle(input.title.value)),
          )
        : input;
    await into(videoBooks).insert(
      vb.localAddedAt.present
          ? vb
          : vb.copyWith(
              localAddedAt: Value<int?>(DateTime.now().millisecondsSinceEpoch),
            ),
      onConflict: DoUpdate(
        (_) => vb.copyWith(localAddedAt: const Value<int?>.absent()),
        target: [videoBooks.bookUid],
      ),
    );
    // 删除传播：重新加入同 bookUid 的视频清除其 sync 删除墓碑（防误判待删）。
    if (vb.bookUid.present) {
      await clearSyncDeletionTombstone('video', vb.bookUid.value);
    }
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

  Future<VideoBookRow?> getVideoBookByBookUid(String bookUid) => (select(
    videoBooks,
  )..where((t) => t.bookUid.equals(bookUid))).getSingleOrNull();

  Future<List<VideoBookRow>> allVideoBooks() => select(videoBooks).get();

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
          videoPath: r.read(videoBooks.videoPath)!,
        ),
    ];
  }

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
        await (select(videoBooks)..where((t) => t.bookUid.isIn(chunk))).get(),
      );
    }
    return rows;
  }

  /// 仅在视频尚未归属来源时回填 [sourceId]。
  ///
  /// 来源重扫复用手动导入的同路径视频时使用。只写 `source_id`，避免以整行 upsert
  /// 意外覆盖观看进度、字幕、封面或用户资料；已属于其它来源的行保持原归属。
  Future<int> assignVideoBookSourceIfNull(String bookUid, int sourceId) =>
      (update(videoBooks)..where(
            ($VideoBooksTable t) =>
                t.bookUid.equals(bookUid) & t.sourceId.isNull(),
          ))
          .write(VideoBooksCompanion(sourceId: Value<int?>(sourceId)));

  /// 无条件把视频改归属到 [sourceId]（只写 `source_id`，不动其它列）。
  ///
  /// 下载管线把文件放进托管来源根目录后用它收口归属：文件物理上就在这个来源
  /// 里，哪怕扫描器抢先按别的（重叠的）来源建了行，也该归托管来源，否则按
  /// `source_id` 过滤的刮削计划看不到刚导入的文件。
  Future<int> assignVideoBookSource(String bookUid, int sourceId) =>
      (update(videoBooks)
            ..where(($VideoBooksTable t) => t.bookUid.equals(bookUid)))
          .write(VideoBooksCompanion(sourceId: Value<int?>(sourceId)));
}

/// [PrefsCore] 在一条连接上的持久层：就是这条连接自己的偏好读写入口。
/// 一层事务里按执行顺序记下的偏好行写入（见 [_FushiDbPrefsMedia.transaction]）。
final class _PrefTxFrame {
  /// 最外层帧的提交序号（事务体里取）；内层帧不用。
  int order = 0;

  /// 这一层已经结束（成功并入外层 / 已报告，或已回滚）。
  bool closed = false;

  final List<PrefRowsWrite> writes = <PrefRowsWrite>[];

  List<PrefWriteTicket> get tickets => <PrefWriteTicket>[
    for (final PrefRowsWrite write in writes) ?write.ticket,
  ];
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

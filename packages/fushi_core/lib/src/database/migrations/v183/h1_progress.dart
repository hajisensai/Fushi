/// `h1/progress`：视频进度搬进 `video_progress`（设计 §3.6，§10.1 第 2、6 条）。
///
/// 输入是 182 的形状，一个事务：
///
/// 1. 本地行：每个 `video_books` 行一条 `(book_uid, 0)` ← `last_position_ms`、
///    `position_at = last_played_at ?? 0`、`completed_at`（drift `DateTimeColumn` 存的
///    Unix 秒，换成毫秒；看完标记的戳取看完时刻）。没有进度的行也建零值行：视图
///    `video_book_entries` 内连接靠它。
/// 2. `video_remote_position_<uid>[#ep<n>]` 与 `_at_` → `(uid, n)` 的断点，按 `position_at`
///    LWW（严格较新者胜，平局保留先到的：第 1 步的本机行 > `preferences` > 各 Profile 快照
///    按 id 升序）。
/// 3. `video_remote_completed_<uid>` / `_at_` → `completed_at`（值 0 = 未看完）/
///    `completed_stamp_at`，与第 1 步行上的看完标记按戳合并（同一平局规则）。
/// 4. `video_duration_ms_<uid>` → `(uid, 0).duration_ms`（`preferences` 优先，其次各
///    Profile 快照；只收正数）。
/// 5. 这几族随 Profile（v182 `PrefPolicy.profile`）：非活动 Profile 的快照里也有值，
///    `profile_settings` 的同名键一并参与上面的合并，然后从 `preferences` 与
///    `profile_settings` 删掉（视频进度从此不随 Profile，§10.1 第 2 条）。
/// 6. 删 `video_books` 三列，建视图与插入触发器。
///
/// 解码不出整数的值计数（`detail_json`）、跳过，不抛：旧版写坏的一个键不该把整个升级
/// 卡住，它本来也读不出东西。
library;

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../pref_codec.dart';
import '../../video_book_entries_view.dart';
import 'segment.dart';

/// 断点键族前缀（含 `_at_` 戳键）。
const String kV182VideoPositionPrefix = 'video_remote_position_';

/// 断点戳键族前缀。
const String kV182VideoPositionAtPrefix = 'video_remote_position_at_';

/// 看完标记键族前缀（含 `_at_` 戳键）。
const String kV182VideoCompletedPrefix = 'video_remote_completed_';

/// 看完标记戳键族前缀。
const String kV182VideoCompletedAtPrefix = 'video_remote_completed_at_';

/// 片长键族前缀。
const String kV182VideoDurationPrefix = 'video_duration_ms_';

/// 本段搬走并删除的全部键族前缀。
const List<String> kH1RetiredPrefixes = <String>[
  kV182VideoPositionPrefix,
  kV182VideoCompletedPrefix,
  kV182VideoDurationPrefix,
];

/// `video_books` 里被删的三列。
const List<String> kH1DroppedVideoBookColumns = <String>[
  'last_position_ms',
  'last_played_at',
  'completed_at',
];

/// 建 `video_books` 的插入触发器（新装库 `onCreate` 与本段共用）。
Future<void> createVideoProgressRowTrigger(Migrator m) => m.createTrigger(
  Trigger(kVideoBookProgressRowTrigger, kVideoBookProgressRowTriggerName),
);

/// 一个来源（本机行 / `preferences` / 某个 Profile 快照）里的一份带戳值。
final class _Stamped {
  const _Stamped(this.value, this.at);

  final int value;
  final int at;
}

/// 合并中的一行。
final class _Row {
  _Stamped? position;
  _Stamped? completed;
  int? durationMs;
}

/// 键里的 `(uid, 集号)`：`<uid>#ep<n>`（n > 0）是 host 播放列表的第 n 集，其余为 0。
(String, int) _splitEpisode(String suffix) {
  final RegExpMatch? m = RegExp(r'^(.*)#ep(\d+)$').firstMatch(suffix);
  if (m != null) {
    final int? ep = int.tryParse(m.group(2)!);
    if (ep != null && ep > 0) return (m.group(1)!, ep);
  }
  return (suffix, 0);
}

/// LWW：[incoming] 严格较新才顶替（平局保留先到的）。
_Stamped _lww(_Stamped? current, _Stamped incoming) =>
    current == null || incoming.at > current.at ? incoming : current;

/// 段体。
Future<void> runH1Progress(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  await _assertDroppedColumnsUnindexed(db);

  final Map<(String, int), _Row> rows = <(String, int), _Row>{};
  _Row rowFor(String uid, int ep) => rows.putIfAbsent((uid, ep), _Row.new);

  // 1. 本地行。
  final List<QueryRow> local = await db
      .customSelect(
        'SELECT book_uid, last_position_ms, last_played_at, completed_at '
        'FROM video_books',
      )
      .get();
  for (final QueryRow r in local) {
    final _Row row = rowFor(r.read<String>('book_uid'), 0);
    row.position = _Stamped(
      r.read<int>('last_position_ms'),
      r.readNullable<int>('last_played_at') ?? 0,
    );
    final int? completedSec = r.readNullable<int>('completed_at');
    if (completedSec != null) {
      final int completedMs = completedSec * 1000;
      row.completed = _Stamped(completedMs, completedMs);
    }
  }

  // 2–4. 偏好键：`preferences` 在前，各 Profile 快照按 id 升序在后（平局保留先到的）。
  final List<Map<String, String>> sources = <Map<String, String>>[
    await _readKeys(db, 'SELECT key, value FROM preferences WHERE '),
  ];
  final List<QueryRow> profileIds = await db
      .customSelect(
        'SELECT DISTINCT profile_id FROM profile_settings ORDER BY profile_id',
      )
      .get();
  for (final QueryRow p in profileIds) {
    sources.add(
      await _readKeys(
        db,
        'SELECT key, value FROM profile_settings WHERE profile_id = '
        '${p.read<int>('profile_id')} AND ',
      ),
    );
  }

  int decodeFailures = 0;
  int? decodeInt(String? raw) {
    if (raw == null) return null;
    final Object? v = PrefCodec.decodeUntyped(raw);
    if (v is int) return v;
    decodeFailures++;
    return null;
  }

  int keysRead = 0;
  for (final Map<String, String> source in sources) {
    keysRead += source.length;
    // 断点：值键与戳键成对（缺一边按 0，与 v182 `getPrefTyped<int>(key, 0)` 同口径）。
    final Set<String> positionSuffixes = <String>{
      for (final String key in source.keys)
        if (key.startsWith(kV182VideoPositionAtPrefix))
          key.substring(kV182VideoPositionAtPrefix.length)
        else if (key.startsWith(kV182VideoPositionPrefix))
          key.substring(kV182VideoPositionPrefix.length),
    };
    for (final String suffix in positionSuffixes) {
      final int? value = decodeInt(source['$kV182VideoPositionPrefix$suffix']);
      final int? at = decodeInt(source['$kV182VideoPositionAtPrefix$suffix']);
      if (value == null && at == null) continue;
      final (String uid, int ep) = _splitEpisode(suffix);
      final _Row row = rowFor(uid, ep);
      row.position = _lww(row.position, _Stamped(value ?? 0, at ?? 0));
    }
    // 看完标记：值是看完时刻毫秒，0 = 未看完；没有集号后缀。
    final Set<String> completedUids = <String>{
      for (final String key in source.keys)
        if (key.startsWith(kV182VideoCompletedAtPrefix))
          key.substring(kV182VideoCompletedAtPrefix.length)
        else if (key.startsWith(kV182VideoCompletedPrefix))
          key.substring(kV182VideoCompletedPrefix.length),
    };
    for (final String uid in completedUids) {
      final int? value = decodeInt(source['$kV182VideoCompletedPrefix$uid']);
      final int? at = decodeInt(source['$kV182VideoCompletedAtPrefix$uid']);
      if (value == null && at == null) continue;
      final _Row row = rowFor(uid, 0);
      row.completed = _lww(row.completed, _Stamped(value ?? 0, at ?? 0));
    }
    // 片长：文件事实，先到的正数为准。
    for (final MapEntry<String, String> e in source.entries) {
      if (!e.key.startsWith(kV182VideoDurationPrefix)) continue;
      final int? ms = decodeInt(e.value);
      if (ms == null || ms <= 0) continue;
      final _Row row = rowFor(
        e.key.substring(kV182VideoDurationPrefix.length),
        0,
      );
      row.durationMs ??= ms;
    }
  }

  // 写表：本地行无条件写（视图内连接的前提），远端键只写带信息的。
  final Set<String> localUids = <String>{
    for (final QueryRow r in local) r.read<String>('book_uid'),
  };
  int written = 0;
  for (final MapEntry<(String, int), _Row> e in rows.entries) {
    final (String uid, int ep) = e.key;
    final _Row row = e.value;
    final _Stamped position = row.position ?? const _Stamped(0, 0);
    final _Stamped? completed = row.completed;
    final bool isLocalRow = ep == 0 && localUids.contains(uid);
    if (!isLocalRow &&
        position.value <= 0 &&
        position.at <= 0 &&
        completed == null &&
        row.durationMs == null) {
      continue;
    }
    await db.customStatement(
      'INSERT OR IGNORE INTO video_progress (video_uid, episode_index, '
      'position_ms, position_at, duration_ms, completed_at, completed_stamp_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        uid,
        ep,
        position.value < 0 ? 0 : position.value,
        position.at < 0 ? 0 : position.at,
        row.durationMs,
        completed == null || completed.value <= 0 ? null : completed.value,
        completed == null || completed.at < 0 ? 0 : completed.at,
      ],
    );
    written++;
  }
  ctx.checkpoint('progress_written');

  // 5. 删旧键（两张表）。
  int keysDeleted = 0;
  for (final String table in <String>['preferences', 'profile_settings']) {
    for (final String prefix in kH1RetiredPrefixes) {
      keysDeleted += await db.customUpdate(
        'DELETE FROM $table WHERE substr(key, 1, ${prefix.length}) = ?',
        // 迁移期没有订阅者（偏好缓存还没装载），不发表级通知。
        variables: <Variable<Object>>[Variable<String>(prefix)],
      );
    }
  }

  // 6. 删三列，建视图与触发器。
  for (final String column in kH1DroppedVideoBookColumns) {
    await db.customStatement('ALTER TABLE video_books DROP COLUMN $column');
  }
  await ctx.migrator.createView(db.videoBookEntries);
  await createVideoProgressRowTrigger(ctx.migrator);

  ctx.detail
    ..['local_rows'] = local.length
    ..['pref_keys_read'] = keysRead
    ..['progress_rows_written'] = written
    ..['pref_keys_deleted'] = keysDeleted
    ..['decode_failures'] = decodeFailures;
}

/// [sqlHead] 后接本段键族的前缀条件，读出 `key → value`。
Future<Map<String, String>> _readKeys(FushiDatabase db, String sqlHead) async {
  final String where = <String>[
    for (final String prefix in kH1RetiredPrefixes)
      "substr(key, 1, ${prefix.length}) = '$prefix'",
  ].join(' OR ');
  final List<QueryRow> rows = await db.customSelect('$sqlHead($where)').get();
  return <String, String>{
    for (final QueryRow r in rows)
      r.read<String>('key'): r.read<String>('value'),
  };
}

/// 被删的三列不得在任何索引里（`DROP COLUMN` 对带索引的列直接失败；这里先给出能读懂
/// 的错误）。
Future<void> _assertDroppedColumnsUnindexed(FushiDatabase db) async {
  final List<QueryRow> indexes = await db
      .customSelect("SELECT name FROM pragma_index_list('video_books')")
      .get();
  for (final QueryRow index in indexes) {
    final String name = index.read<String>('name');
    final List<QueryRow> columns = await db
        .customSelect(
          'SELECT name FROM pragma_index_info(?)',
          variables: <Variable<Object>>[Variable<String>(name)],
        )
        .get();
    for (final QueryRow column in columns) {
      final String? col = column.readNullable<String>('name');
      if (col != null && kH1DroppedVideoBookColumns.contains(col)) {
        throw StateError(
          'h1/progress: video_books.$col is indexed by $name; cannot drop it',
        );
      }
    }
  }
}

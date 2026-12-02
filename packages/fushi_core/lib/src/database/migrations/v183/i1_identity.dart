/// `i1/identity`：有声书单一身份回填（设计 §3.7），一个事务。
///
/// 1. 两张表的 `audiobook_id` 按 `i1_audiobook_identity_sql.dart` 的同一组表达式回填
///    （与运行期触发器逐字同源），再为每个身份建 `audiobook_identities` 行。`created_at`
///    取库里已有的时刻（配对 / 字幕书行的 `imported_at`，否则正文书的 `imported_at`），
///    不读墙钟：同一输入同一结果，段可重入、两台设备升级结果相同。
/// 2. `srt_book_audio_missing_dismissed_<uid>` / `srt_book_detached_audio_paths_<uid>`
///    两个键族写进对应 `srt_books` 行的 `audio_missing_dismissed_paths_json` /
///    `detached_audio_paths_json`，然后从 `preferences` 与 `profile_settings` 删掉整族
///    （`z99/verify` 断言零行）。取值：`preferences`（当前 Profile 的活值）优先，没有时取
///    任一 Profile 快照里的非空值（这两族记的是「这台设备上这本书的文件」，不是 Profile
///    偏好）。值必须是非空的字符串 JSON 数组，否则丢弃并计数；空串 = 没关过 / 没暂存 →
///    NULL。找不到 `srt_books` 行的（书已删）直接丢。
///
/// 路径值原样搬（v182 的绝对路径），由排在后面的 `d2/srt_books` 段一并改写成 `StoredPath`
/// 文本形态（`path_rebase_coverage.dart` 已登记这两列）。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../pref_codec.dart';
import 'i1_audiobook_identity_sql.dart';
import 'retired_pref_families.dart';
import 'segment.dart';

/// 段体。
Future<void> runI1Identity(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  await db.customStatement(
    'UPDATE audiobooks SET audiobook_id = ${audiobooksRowIdSql('audiobooks')}',
  );
  await db.customStatement(
    'UPDATE srt_books SET audiobook_id = ${srtBooksRowIdSql('srt_books')}',
  );
  // 字幕书 / 配对行先建（带 imported_at），audiobooks 独有的身份（漫画有声成品等没有配对
  // 行的）再补；INSERT OR IGNORE 让先到者为准。
  await db.customStatement(
    insertIdentityForSrtBooksRowSql(
      row: 's',
      createdAtSql: 's.imported_at',
      from: ' FROM srt_books s ORDER BY s.imported_at, s.id',
    ),
  );
  await db.customStatement(
    insertIdentityForAudiobooksRowSql(
      row: 'a',
      createdAtSql:
          'COALESCE((SELECT e.imported_at FROM epub_books e '
          'WHERE e.book_key = a.book_key), 0)',
      from: ' FROM audiobooks a ORDER BY a.id',
    ),
  );
  ctx.detail['identities'] = await _count(db, 'audiobook_identities');
  final int unbound =
      await _countWhere(db, 'audiobooks', "audiobook_id = ''") +
      await _countWhere(db, 'srt_books', "audiobook_id = ''");
  if (unbound != 0) {
    // 两条表达式对任何行都给出非空值；走到这里是派生规则本身坏了。
    throw V183VerificationError('i1/identity left $unbound unbound rows');
  }
  final int dangling = await _scalar(
    db,
    'SELECT COUNT(*) FROM (SELECT audiobook_id FROM audiobooks UNION '
    'SELECT audiobook_id FROM srt_books) r WHERE NOT EXISTS (SELECT 1 FROM '
    'audiobook_identities i WHERE i.audiobook_id = r.audiobook_id)',
  );
  if (dangling != 0) {
    // progress_key UNIQUE 撞车（某本独立字幕书的 uid 恰好等于另一本书的 bookKey）时
    // INSERT OR IGNORE 会静默丢行：不能让它悄悄发生。
    throw V183VerificationError(
      'i1/identity: $dangling audiobook ids have no identity row '
      '(progress_key collision)',
    );
  }
  ctx.checkpoint('identities');

  await _moveSrtBookPathFamily(
    ctx,
    prefix: kSrtBookAudioMissingDismissedPrefix,
    column: 'audio_missing_dismissed_paths_json',
    detailKey: 'dismissed',
  );
  await _moveSrtBookPathFamily(
    ctx,
    prefix: kSrtBookDetachedAudioPathsPrefix,
    column: 'detached_audio_paths_json',
    detailKey: 'detached',
  );
}

Future<void> _moveSrtBookPathFamily(
  V183SegmentContext ctx, {
  required String prefix,
  required String column,
  required String detailKey,
}) async {
  final FushiDatabase db = ctx.db;
  final Map<String, String> byUid = <String, String>{};
  int dropped = 0;
  // 先读快照、后读活值：活值覆盖快照。快照里只补空缺（多个 Profile 时按 id 先到者）。
  final List<QueryRow> snapshotRows = await db
      .customSelect(
        'SELECT key, value FROM profile_settings '
        'WHERE substr(key, 1, length(?1)) = ?1 ORDER BY id',
        variables: <Variable<Object>>[Variable<String>(prefix)],
      )
      .get();
  // preferences 只经库的偏好入口读写（不绕过偏好缓存与提交报告）。
  final Map<String, String> liveRows = await db.getPrefsByPrefix(prefix);
  void take(String key, String value, {required bool live}) {
    final String uid = key.substring(prefix.length);
    final List<String>? paths = decodeV182PathListPref(value);
    if (paths == null) {
      dropped++;
      return;
    }
    if (paths.isEmpty) return;
    if (live || !byUid.containsKey(uid)) byUid[uid] = jsonEncode(paths);
  }

  for (final QueryRow row in snapshotRows) {
    take(row.read<String>('key'), row.read<String>('value'), live: false);
  }
  liveRows.forEach((String key, String value) => take(key, value, live: true));
  int moved = 0;
  for (final MapEntry<String, String> entry in byUid.entries) {
    moved += await db.customUpdate(
      'UPDATE srt_books SET $column = ?1 WHERE uid = ?2',
      variables: <Variable<Object>>[
        Variable<String>(entry.value),
        Variable<String>(entry.key),
      ],
      updates: <TableInfo<Table, Object?>>{db.srtBooks},
    );
  }
  await db.deletePrefs(liveRows.keys);
  await db.customUpdate(
    'DELETE FROM profile_settings WHERE substr(key, 1, length(?1)) = ?1',
    variables: <Variable<Object>>[Variable<String>(prefix)],
    updates: <TableInfo<Table, Object?>>{db.profileSettings},
    updateKind: UpdateKind.delete,
  );
  ctx.detail['${detailKey}_moved'] = moved;
  ctx.detail['${detailKey}_orphaned'] = byUid.length - moved;
  ctx.detail['${detailKey}_undecodable'] = dropped;
}

/// v182 两个路径列表键族的值解码：返回路径列表（空列表 = 空串，没关过 / 没暂存）；值不是
/// 字符串 JSON 数组时返回 null（丢弃）。
///
/// v182 写的是 `setPref(key, jsonEncode(paths))`，落库为 `s:<json>`；也接受 `j:` 列表与
/// 无标签的旧值。
List<String>? decodeV182PathListPref(String raw) {
  final Object? decoded = PrefCodec.decodeUntyped(raw);
  final Object? list;
  if (decoded is List) {
    list = decoded;
  } else if (decoded is String) {
    if (decoded.isEmpty) return const <String>[];
    try {
      list = jsonDecode(decoded);
    } on FormatException {
      return null;
    }
  } else {
    return null;
  }
  if (list is! List) return null;
  final List<String> paths = <String>[];
  for (final Object? item in list) {
    if (item is! String || item.isEmpty) return null;
    paths.add(item);
  }
  return paths;
}

Future<int> _count(FushiDatabase db, String table) =>
    _scalar(db, 'SELECT COUNT(*) FROM $table');

Future<int> _countWhere(FushiDatabase db, String table, String where) =>
    _scalar(db, 'SELECT COUNT(*) FROM $table WHERE $where');

Future<int> _scalar(FushiDatabase db, String sql) async {
  final QueryRow row = await db.customSelect(sql).getSingle();
  return row.data.values.single as int;
}

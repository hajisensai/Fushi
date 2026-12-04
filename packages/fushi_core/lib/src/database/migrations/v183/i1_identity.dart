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
/// 3. EPUB / 漫画有声书（身份 `bk:<K>`）的 cue 与播放状态收进**一个**命名空间 `K`（身份
///    的 `progress_key`）。v182 的配对行（`srtbook_epub_*`）可以由书架字幕书卡的写入口
///    （换音频、重新导入字幕）在它自己的 uid 命名空间里落 cue 与 `audiobook_*` 状态键，
///    没有带对齐字幕的 `audiobooks` 行时会话也按 uid 起播；v183 起绑定为正文书的有声书
///    一律在 `K`，所以这里把 uid 命名空间搬过来，只做这一次（[_unifyBookBoundNamespaces]）。
///
/// 路径值原样搬（v182 的绝对路径），由排在后面的 `d2/srt_books` 段一并改写成 `StoredPath`
/// 文本形态（StoredPath 清单 `stored_path_inventory.dart` 已登记这两列）。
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
  // 行的）再补；同一身份先到者为准。progress_key 撞车（某本独立字幕书的 uid 恰好等于另一
  // 本书的 bookKey）时语句报 UNIQUE 约束错误、段失败——与运行期触发器同一口径。
  await db.customStatement(
    insertIdentityForSrtBooksRowSql(
      row: 's',
      createdAtSql: 's.imported_at',
      from: ' FROM srt_books s',
      orderBy: ' ORDER BY s.imported_at, s.id',
    ),
  );
  await db.customStatement(
    insertIdentityForAudiobooksRowSql(
      row: 'a',
      createdAtSql:
          'COALESCE((SELECT e.imported_at FROM epub_books e '
          'WHERE e.book_key = a.book_key), 0)',
      from: ' FROM audiobooks a',
      orderBy: ' ORDER BY a.id',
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
  ctx.checkpoint('identities');

  await _unifyBookBoundNamespaces(ctx);
  ctx.checkpoint('namespaces');

  await _moveSrtBookPathFamily(
    ctx,
    family: kRetiredSrtBookAudioMissingDismissed,
    column: 'audio_missing_dismissed_paths_json',
    detailKey: 'dismissed',
  );
  await _moveSrtBookPathFamily(
    ctx,
    family: kRetiredSrtBookDetachedAudioPaths,
    column: 'detached_audio_paths_json',
    detailKey: 'detached',
  );
}

Future<void> _moveSrtBookPathFamily(
  V183SegmentContext ctx, {
  required RetiredPrefFamily family,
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
        variables: <Variable<Object>>[Variable<String>(family.prefix)],
      )
      .get();
  // preferences 只经库的偏好入口读写（不绕过偏好缓存与提交报告）。
  final RetiredPrefSlice slice = family.all;
  final List<PreferenceRow> liveRows = await db.getRetiredPrefRows(slice);
  void take(String key, String value, {required bool live}) {
    final String uid = slice.restOf(key);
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
  for (final PreferenceRow row in liveRows) {
    take(row.key, row.value, live: true);
  }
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
  await db.deleteRetiredPrefRows(slice);
  await db.customUpdate(
    'DELETE FROM profile_settings WHERE substr(key, 1, length(?1)) = ?1',
    variables: <Variable<Object>>[Variable<String>(family.prefix)],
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

/// v182 有声书播放状态偏好键的各种键形（键名冻结，按身份的 progress key 结尾；戳孪生
/// `audiobook_pos_at_<k>` / `audiobook_delay_at_<k>` 落在同前缀的退役族里）。i1 只做「键从
/// 配对行 uid 换到正文 bookKey」这一件事，随后的 `i2/state` 再把它们搬进表。
final List<RetiredPrefKeyShape> kV182AudiobookStateKeyShapes =
    List<RetiredPrefKeyShape>.unmodifiable(<RetiredPrefKeyShape>[
      RetiredPrefKeyShape(kRetiredAudiobookPosition, 'at_'),
      RetiredPrefKeyShape(kRetiredAudiobookPosition),
      RetiredPrefKeyShape(kRetiredAudiobookDelay, 'at_'),
      RetiredPrefKeyShape(kRetiredAudiobookDelay),
      RetiredPrefKeyShape(kRetiredAudiobookSpeed),
      RetiredPrefKeyShape(kRetiredAudiobookVolume),
      RetiredPrefKeyShape(kRetiredAudiobookFollow),
      RetiredPrefKeyShape(kRetiredAudiobookImagePause),
      RetiredPrefKeyShape(kRetiredAudiobookHealthOverlay),
    ]);

/// 第 3 步（见库文档）：每个 `bk:<K>` 身份的配对行 uid 命名空间收进 `K`。
///
/// v182 谁驱动会话，就以谁的命名空间为准（不问磁盘，同一输入同一结果）：
/// - 有带对齐字幕的 `audiobooks` 行：它一直驱动，cue 与状态在 `K`；配对行 uid 命名空间里
///   的东西从来没被会话读过，删掉。
/// - 没有 `audiobooks` 行，或只有不带对齐字幕的旧版 audioOnly 脏行：配对行驱动（v182
///   书架「导入音频 / 重新导入字幕」都写在 uid 上），它的 cue 整组替换 `K` 的、状态键逐键
///   覆盖 `K` 的；脏行登记的音频换成配对行登记的那组（同一本书只留一份音频登记，与运行期
///   配对行写音频时同步 `audiobooks` 行同一条规则）。
///
/// 同一身份挂多条配对行时取规范的那条（uid 等于 `srtbook_epub_<K>`，其次最早导入），其余
/// 配对行的 uid 命名空间删掉。
Future<void> _unifyBookBoundNamespaces(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  final List<QueryRow> shells = await db
      .customSelect(
        'SELECT uid, book_key, audio_root, audio_paths_json, audiobook_id '
        'FROM srt_books WHERE substr(audiobook_id, 1, '
        '${kAudiobookIdBookPrefix.length}) = ?1 '
        'ORDER BY audiobook_id, imported_at, id',
        variables: <Variable<Object>>[Variable<String>(kAudiobookIdBookPrefix)],
      )
      .get();
  final Map<String, List<QueryRow>> byIdentity = <String, List<QueryRow>>{};
  for (final QueryRow row in shells) {
    (byIdentity[row.read<String>('audiobook_id')] ??= <QueryRow>[]).add(row);
  }
  int adopted = 0;
  int dropped = 0;
  for (final List<QueryRow> rows in byIdentity.values) {
    final String bookKey = rows.first.read<String>('book_key');
    final QueryRow canonical = rows.firstWhere(
      (QueryRow r) =>
          r.read<String>('uid') == '$kEpubBackedSrtUidPrefix$bookKey',
      orElse: () => rows.first,
    );
    final QueryRow? audiobook = await db
        .customSelect(
          'SELECT alignment_path, alignment_format FROM audiobooks '
          'WHERE book_key = ?1',
          variables: <Variable<Object>>[Variable<String>(bookKey)],
        )
        .getSingleOrNull();
    final bool audiobookDrives =
        audiobook != null &&
        (audiobook.read<String>('alignment_path').isNotEmpty ||
            audiobook.read<String>('alignment_format').isNotEmpty);
    for (final QueryRow row in rows) {
      final String uid = row.read<String>('uid');
      if (!audiobookDrives && identical(row, canonical)) {
        await _adoptNamespace(db, from: uid, to: bookKey);
        adopted++;
        final String? audioPathsJson = row.readNullable<String>(
          'audio_paths_json',
        );
        final String? audioRoot = row.readNullable<String>('audio_root');
        if (audiobook != null &&
            (_nonEmptyJsonList(audioPathsJson) ||
                (audioRoot != null && audioRoot.isNotEmpty))) {
          await db.customStatement(
            'UPDATE audiobooks SET audio_paths_json = ?1, audio_root = ?2 '
            'WHERE book_key = ?3',
            <Object?>[audioPathsJson, audioRoot, bookKey],
          );
        }
      } else {
        dropped += await _dropNamespace(db, uid);
      }
    }
  }
  ctx.detail['namespaces_adopted'] = adopted;
  ctx.detail['namespace_rows_dropped'] = dropped;
}

bool _nonEmptyJsonList(String? json) {
  if (json == null || json.isEmpty) return false;
  try {
    final Object? decoded = jsonDecode(json);
    return decoded is List && decoded.isNotEmpty;
  } on FormatException {
    return false;
  }
}

/// [from] 命名空间的 cue 整组替换 [to] 的（[from] 没有 cue 时 [to] 的不动），状态键逐键
/// 覆盖。偏好行经库的偏好入口改名（[FushiDatabase.renamePrefRows]：连值带 LWW 戳搬，
/// 这些键在 v183 由 `i2/state` 退役后也照样放行）。
Future<void> _adoptNamespace(
  FushiDatabase db, {
  required String from,
  required String to,
}) async {
  if (await _scalarWith(
        db,
        'SELECT COUNT(*) FROM audio_cues WHERE book_key = ?1',
        from,
      ) >
      0) {
    await db.customStatement(
      'DELETE FROM audio_cues WHERE book_key = ?1',
      <Object?>[to],
    );
    await db.customStatement(
      'UPDATE audio_cues SET book_key = ?1 WHERE book_key = ?2',
      <Object?>[to, from],
    );
  }
  await db.renamePrefRows(<String, String>{
    for (final RetiredPrefKeyShape shape in kV182AudiobookStateKeyShapes)
      shape.of(from).keyOrPrefix: shape.of(to).keyOrPrefix,
  });
}

/// 删掉 [uid] 命名空间里从未被会话读过的 cue 与状态键，返回删掉的行数。
Future<int> _dropNamespace(FushiDatabase db, String uid) async {
  int removed = await _scalarWith(
    db,
    'SELECT COUNT(*) FROM audio_cues WHERE book_key = ?1',
    uid,
  );
  await db.customStatement(
    'DELETE FROM audio_cues WHERE book_key = ?1',
    <Object?>[uid],
  );
  for (final RetiredPrefKeyShape shape in kV182AudiobookStateKeyShapes) {
    removed += await db.deleteRetiredPrefRows(shape.of(uid));
  }
  return removed;
}

Future<int> _scalarWith(FushiDatabase db, String sql, String arg) async {
  final QueryRow row = await db
      .customSelect(sql, variables: <Variable<Object>>[Variable<String>(arg)])
      .getSingle();
  return row.data.values.single as int;
}

Future<int> _count(FushiDatabase db, String table) =>
    _scalar(db, 'SELECT COUNT(*) FROM $table');

Future<int> _countWhere(FushiDatabase db, String table, String where) =>
    _scalar(db, 'SELECT COUNT(*) FROM $table WHERE $where');

Future<int> _scalar(FushiDatabase db, String sql) async {
  final QueryRow row = await db.customSelect(sql).getSingle();
  return row.data.values.single as int;
}

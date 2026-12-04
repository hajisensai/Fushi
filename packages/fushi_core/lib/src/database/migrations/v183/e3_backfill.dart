/// `e3/backfill`：来源成员表 `source_entries` 的回填（设计 §3.3、§2.5 第 8 序）。
///
/// 每个来源一段 `e3/source/<id>`（一个事务），最后一段 `e3/retire_keys` 删掉已不属于任何
/// 来源的扫描索引键（来源早被删掉、键没清干净的旧库）。回填不碰磁盘：`size_bytes` /
/// `mtime_ms` 只取库里已有的值，`state` 一律按库里的事实（音乐软删 = `missing`），扫描
/// 轮次从 0 起（`media_sources.last_scan_id` 的默认值），第一次扫描时自然对齐。
///
/// | 来源种类 | 旧数据 | 映射 |
/// |---|---|---|
/// | 书 / 漫画 / 有声书 / 游戏 | 偏好 `media_source_scan_index_<id>` 的快照 JSON + 日志键 `<快照键>~<rel>`（v182 `BookSourceIndex.load` 的读法：先快照、再按日志行里出现的 `u` / `r` / `s` 字段覆盖） | 认领 → `primary`（`unit_signature` = 签名表），负向表里没被认领的 → `rejected` + `content_fp`；没被认领的签名丢弃；搬完删这些键（同事务） |
/// | 视频 | `source_id` = 本来源或为空的行：`video_path` 与 `playlist_json` 每集的 `path`（d2 之后是 `fushi-src://<id>/<rel>`） | 文件落在本来源下的每个成员一行 `primary`，`media_uid` = `book_uid`（多集共享） |
/// | 音乐 | `music_tracks`（`source_id` = 本来源） | `primary`；软删行 `state = missing`、`first_missing_at = deleted_at` |
///
/// 有声书来源的 `media_uid` 是正文书的 `epub_books.uid`——与 v183 运行期有声书扫描认领的
/// 身份同一个口径（扫描器与回填必须一致，否则第一次扫描就把全部存量当成新书）。
///
/// 路径判定只认两种形态：`fushi-src://<id>/<rel>`（d2 改写后的形态），或仍是绝对路径、
/// 落在某个本地来源根下（按最长根归属，与 d2 的最长前缀同口径；Windows 形态大小写不敏感）。
/// 其余（网络来源的流地址、外部路径）不回填，下一次扫描时扫描器按自己的列目录认领。
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../../storage/stored_path.dart';
import '../../database.dart';
import '../../music_source_member.dart';
import '../../pref_codec.dart';
import '../../source_entry_rel.dart';
import 'retired_pref_families.dart'
    show RetiredPrefSlice, kRetiredSourceScanIndex;
import 'segment.dart';

/// 来源扫描索引键族的前缀（v182 `book_library_prune.dart` 的
/// `kBookSourceScanIndexPrefKeyPrefix`，冻结）；已退役（[kV183RetiredPrefKeyFamilies]）。
const String kV182SourceScanIndexPrefix = 'media_source_scan_index_';

/// `e3/backfill` 的段组展开：每个来源一段，最后一段清孤儿键。只读。
Future<List<DbSegment>> expandE3Backfill(V183SegmentContext ctx) async {
  final List<_SourceRoot> sources = await _loadSources(ctx.db);
  return <DbSegment>[
    for (final _SourceRoot source in sources)
      DbSegment(
        'e3/source/${source.id}',
        (V183SegmentContext c) => _backfillSource(c, source, sources),
        owner: 'E3',
      ),
    const DbSegment('e3/retire_keys', _retireLeftoverKeys, owner: 'E3'),
  ];
}

final class _SourceRoot {
  const _SourceRoot(this.id, this.kind, this.rootPath, this.transport);

  final int id;
  final String kind;
  final String rootPath;
  final String transport;

  bool get isLocal => transport == 'local';
}

Future<List<_SourceRoot>> _loadSources(FushiDatabase db) async {
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT id, media_kind, root_path, transport FROM media_sources '
        'ORDER BY id',
      )
      .get();
  return <_SourceRoot>[
    for (final QueryRow row in rows)
      _SourceRoot(
        row.read<int>('id'),
        row.read<String>('media_kind'),
        row.read<String>('root_path'),
        row.read<String>('transport'),
      ),
  ];
}

Future<void> _backfillSource(
  V183SegmentContext ctx,
  _SourceRoot source,
  List<_SourceRoot> all,
) async {
  final FushiDatabase db = ctx.db;
  int written = 0;
  switch (source.kind) {
    case 'book' || 'manga' || 'audiobook' || 'game':
      written = await _backfillScanIndex(db, source);
    case 'video':
      written = await _backfillVideo(db, source, all);
    case 'music':
      written = await _backfillMusic(db, source, all);
    default:
      break;
  }
  await _deleteIndexKeys(db, source);
  ctx.detail['entries'] = written;
}

/// 书 / 漫画 / 有声书 / 游戏：扫描索引快照 + 日志覆盖 → 行。
Future<int> _backfillScanIndex(FushiDatabase db, _SourceRoot source) async {
  final Map<String, String> entries = <String, String>{};
  final Map<String, String> rejected = <String, String>{};
  final Map<String, String> signatures = <String, String>{};
  void readMap(Object? map, Map<String, String> into) {
    if (map is! Map<String, dynamic>) return;
    map.forEach((String rel, Object? value) {
      if (value is String && value.isNotEmpty) into[rel] = value;
    });
  }

  final String? snapshot = (await db.getRetiredPrefRows(
    _snapshotOf(source),
  )).firstOrNull?.value;
  if (snapshot != null) {
    final Object? decoded = _decodeJson(snapshot);
    if (decoded is Map<String, dynamic>) {
      readMap(decoded['entries'], entries);
      readMap(decoded['rejected'], rejected);
      readMap(decoded['signatures'], signatures);
    }
  }
  final RetiredPrefSlice journal = _journalOf(source);
  for (final PreferenceRow row in await db.getRetiredPrefRows(journal)) {
    final String rel = journal.restOf(row.key);
    final Object? decoded = _decodeJson(row.value);
    if (decoded is! Map<String, dynamic>) continue;
    void apply(String field, Map<String, String> into) {
      final Object? value = decoded[field];
      if (value is String && value.isNotEmpty) into[rel] = value;
    }

    apply('u', entries);
    apply('r', rejected);
    apply('s', signatures);
  }

  int written = 0;
  for (final MapEntry<String, String> e in entries.entries) {
    written += await _insertEntry(
      db,
      sourceId: source.id,
      rel: e.key,
      role: 'primary',
      mediaType: source.kind,
      mediaUid: e.value,
      unitSignature: signatures[e.key],
    );
  }
  for (final MapEntry<String, String> e in rejected.entries) {
    if (entries.containsKey(e.key)) continue;
    written += await _insertEntry(
      db,
      sourceId: source.id,
      rel: e.key,
      role: 'rejected',
      mediaType: source.kind,
      contentFp: e.value,
    );
  }
  return written;
}

/// v182 的值：[PrefCodec] 标签串（`s:{…}`）里的 JSON；解不出来按没有（v182 读法同样
/// 把损坏的快照 / 日志行当作空）。
Object? _decodeJson(String raw) {
  try {
    return jsonDecode(PrefCodec.decode<String>(raw, ''));
  } on FormatException {
    return null;
  }
}

/// 视频：归本来源的行（`source_id` = 本来源，或还没有归属的旧行）里，文件落在本来源下的
/// 每个成员一行（与运行期 `videoSourceMembers` 同口径）：本来源的行认根下全部成员；
/// 没有归属的行按最长根归属，落在嵌套的内层来源下的成员归内层。
Future<int> _backfillVideo(
  FushiDatabase db,
  _SourceRoot source,
  List<_SourceRoot> all,
) async {
  final List<_SourceRoot> localRoots = <_SourceRoot>[
    for (final _SourceRoot s in all)
      if (s.isLocal) s,
  ];
  int written = 0;
  int lastRowId = 0;
  while (true) {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT rowid AS rid, book_uid, video_path, playlist_json, source_id '
          'FROM video_books WHERE rowid > ? '
          'AND (source_id = ? OR source_id IS NULL) ORDER BY rowid LIMIT 500',
          variables: <Variable<Object>>[
            Variable<int>(lastRowId),
            Variable<int>(source.id),
          ],
        )
        .get();
    if (rows.isEmpty) break;
    for (final QueryRow row in rows) {
      lastRowId = row.read<int>('rid');
      final String uid = row.read<String>('book_uid');
      final Set<String> members = <String>{
        row.read<String>('video_path'),
        ..._playlistPaths(row.readNullable<String>('playlist_json')),
      };
      for (final String member in members) {
        final String? rel = _relUnderSource(
          member,
          source,
          row.readNullable<int>('source_id') == source.id
              ? <_SourceRoot>[if (source.isLocal) source]
              : localRoots,
          all,
        );
        if (rel == null) continue;
        written += await _insertEntry(
          db,
          sourceId: source.id,
          rel: rel,
          role: 'primary',
          mediaType: 'video',
          mediaUid: uid,
        );
      }
    }
  }
  return written;
}

/// `playlist_json` 里每集的 `path`（`[{title, path, …}]`）；解不出来按没有。
Iterable<String> _playlistPaths(String? json) sync* {
  if (json == null || json.trim().isEmpty) return;
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return;
  }
  if (decoded is! List<Object?>) return;
  for (final Object? item in decoded) {
    if (item is Map<String, Object?>) {
      final Object? path = item['path'];
      if (path is String && path.isNotEmpty) yield path;
    }
  }
}

/// 音乐：`source_id` = 本来源的曲目一个文件一行；软删 = `missing`。CUE 整轨的多首共用一个
/// 文件，代表曲目与运行期扫描同一个选法（[musicSourceMemberPrefers]：未软删优先，其次
/// `track_uid` 最小）。
Future<int> _backfillMusic(
  FushiDatabase db,
  _SourceRoot source,
  List<_SourceRoot> all,
) async {
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT track_uid, path, file_size, file_mtime_at, deleted_at '
        'FROM music_tracks WHERE source_id = ?',
        variables: <Variable<Object>>[Variable<int>(source.id)],
      )
      .get();
  final Map<String, QueryRow> byRel = <String, QueryRow>{};
  MusicSourceMemberCandidate candidateOf(QueryRow row) => (
    trackUid: row.read<String>('track_uid'),
    softDeleted: row.readNullable<int>('deleted_at') != null,
  );
  for (final QueryRow row in rows) {
    final String? rel = _relUnderSource(
      row.read<String>('path'),
      source,
      <_SourceRoot>[if (source.isLocal) source],
      all,
    );
    if (rel == null) continue;
    final QueryRow? have = byRel[rel];
    if (have == null ||
        musicSourceMemberPrefers(candidateOf(row), candidateOf(have))) {
      byRel[rel] = row;
    }
  }
  int written = 0;
  for (final MapEntry<String, QueryRow> e in byRel.entries) {
    final String rel = e.key;
    final QueryRow row = e.value;
    final int? deletedAt = row.readNullable<int>('deleted_at');
    written += await _insertEntry(
      db,
      sourceId: source.id,
      rel: rel,
      role: 'primary',
      mediaType: 'music',
      mediaUid: row.read<String>('track_uid'),
      sizeBytes: row.readNullable<int>('file_size'),
      mtimeMs: row.readNullable<int>('file_mtime_at'),
      missingSince: deletedAt,
    );
  }
  return written;
}

/// [stored] 在来源 [source] 下的 `rel_path`；不在它下面（或判不出来）时 null。
///
/// `fushi-src://<本来源>/<rel>` 直接取；绝对路径在 [localRoots] 里按最长根归属（嵌套来源时
/// 归内层，与 d2 同口径），归属到的不是 [source] 就不算。
///
/// `fushi-src://<别的来源>/<rel>`（d2 按最长前缀把嵌在本来源根下的文件判给了内层来源）
/// 先经 [all] 里该来源的根还原成绝对路径，再按同一套根归属判：成员属于谁只看文件落在
/// 哪个根下、以及这一行归哪个来源，不看 d2 写成了哪种形态。
String? _relUnderSource(
  String stored,
  _SourceRoot source,
  List<_SourceRoot> localRoots,
  List<_SourceRoot> all,
) {
  if (stored.isEmpty) return null;
  String path = stored;
  if (stored.startsWith(StoredPath.sourcePrefix)) {
    final String? own = sourceEntryRelOfSourceUri(stored, source.id);
    if (own != null) return own;
    final String? absolute = _absoluteOfLocalSourcePath(stored, all);
    if (absolute == null) return null;
    path = absolute;
  } else if (StoredPath.isFushiForm(stored) ||
      StoredPath.looksLikeUri(stored)) {
    return null;
  }
  _SourceRoot? owner;
  String? ownerRel;
  for (final _SourceRoot root in localRoots) {
    final String? rel = _relativeTo(root.rootPath, path);
    if (rel == null) continue;
    if (owner == null || root.rootPath.length > owner.rootPath.length) {
      owner = root;
      ownerRel = rel;
    }
  }
  if (owner == null || owner.id != source.id) return null;
  return ownerRel;
}

/// `fushi-src://<id>/<rel>` 在本机来源 `<id>` 根下的绝对路径；来源不存在、不是本机来源或
/// 文本解不开时 null。
String? _absoluteOfLocalSourcePath(String stored, List<_SourceRoot> all) {
  final StoredPath parsed;
  try {
    parsed = StoredPath.parse(stored);
  } on FormatException {
    return null;
  }
  if (parsed is! SourcePath) return null;
  final int sourceId = parsed.sourceId;
  final _SourceRoot? owner = all
      .where((_SourceRoot s) => s.id == sourceId && s.isLocal)
      .firstOrNull;
  if (owner == null) return null;
  if (parsed.rel.isEmpty) return owner.rootPath;
  final bool windows =
      RegExp(r'^[A-Za-z]:').hasMatch(owner.rootPath) ||
      owner.rootPath.contains(r'\');
  final p.Context context = windows
      ? p.Context(style: p.Style.windows)
      : p.Context(style: p.Style.posix);
  return context.joinAll(<String>[owner.rootPath, ...parsed.rel.split('/')]);
}

/// [path] 相对 [root] 的 `/` 分隔路径（等于根本身时为 `.`）；不在根下 null。Windows 形态
/// （盘符或反斜杠）按大小写不敏感比较。
String? _relativeTo(String root, String path) {
  final bool windows =
      RegExp(r'^[A-Za-z]:').hasMatch(root) ||
      root.contains(r'\') ||
      RegExp(r'^[A-Za-z]:').hasMatch(path);
  final p.Context context = windows
      ? p.Context(style: p.Style.windows)
      : p.Context(style: p.Style.posix);
  final String normRoot = context.normalize(root);
  final String normPath = context.normalize(path);
  final String cmpRoot = windows ? normRoot.toLowerCase() : normRoot;
  final String cmpPath = windows ? normPath.toLowerCase() : normPath;
  if (cmpRoot == cmpPath) return kSourceEntryRootRel;
  if (!context.isWithin(cmpRoot, cmpPath)) return null;
  return normPath
      .substring(normRoot.length)
      .replaceAll(r'\', '/')
      .replaceFirst(RegExp('^/+'), '');
}

Future<int> _insertEntry(
  FushiDatabase db, {
  required int sourceId,
  required String rel,
  required String role,
  required String mediaType,
  String? mediaUid,
  String? unitSignature,
  String? contentFp,
  int? sizeBytes,
  int? mtimeMs,
  int? missingSince,
}) => db.customUpdate(
  'INSERT OR IGNORE INTO source_entries (source_id, rel_path, entry_role, '
  'media_type, media_uid, unit_signature, size_bytes, mtime_ms, content_fp, '
  'state, first_missing_at, last_seen_scan_id) '
  'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)',
  variables: <Variable<Object>>[
    Variable<int>(sourceId),
    Variable<String>(rel),
    Variable<String>(role),
    Variable<String>(mediaType),
    Variable<String>(mediaUid),
    Variable<String>(unitSignature),
    Variable<int>(sizeBytes),
    Variable<int>(mtimeMs),
    Variable<String>(contentFp),
    Variable<String>(missingSince == null ? 'present' : 'missing'),
    Variable<int>(missingSince),
  ],
  updates: <TableInfo<Table, Object?>>{db.sourceEntries},
  updateKind: UpdateKind.insert,
);

/// 来源 [source] 的扫描索引快照键（`media_source_scan_index_<id>`）。
RetiredPrefSlice _snapshotOf(_SourceRoot source) =>
    kRetiredSourceScanIndex.key('${source.id}');

/// 来源 [source] 的扫描索引逐条日志键（`<快照键>~<rel>`）。
RetiredPrefSlice _journalOf(_SourceRoot source) =>
    kRetiredSourceScanIndex.under('${source.id}~');

/// 删掉 [source] 的扫描索引快照与逐条日志：`preferences` 与 `profile_settings` 两处（这族
/// 是设备本地状态，正常只在前者；后者按 z99 的口径一并清）。
Future<void> _deleteIndexKeys(FushiDatabase db, _SourceRoot source) async {
  final RetiredPrefSlice snapshot = _snapshotOf(source);
  final RetiredPrefSlice journal = _journalOf(source);
  await db.deleteRetiredPrefRows(snapshot);
  await db.deleteRetiredPrefRows(journal);
  await db.customStatement(
    'DELETE FROM profile_settings '
    'WHERE key = ?1 OR substr(key, 1, length(?2)) = ?2',
    <Object>[snapshot.keyOrPrefix, journal.keyOrPrefix],
  );
}

/// `e3/retire_keys`：来源已被删掉、扫描索引键还留着的（旧版移除来源时没清干净），一并删。
Future<void> _retireLeftoverKeys(V183SegmentContext ctx) async {
  await ctx.db.deleteRetiredPrefRows(kRetiredSourceScanIndex.all);
  await ctx.db.customStatement(
    'DELETE FROM profile_settings WHERE substr(key, 1, length(?1)) = ?1',
    <Object>[kRetiredSourceScanIndex.prefix],
  );
}

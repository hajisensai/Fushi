/// 游戏刮削落库（`game.scrape.apply`）的撤销快照（AI 写操作必须可回滚，见
/// `fushi/CLAUDE.md` §13；库管家 spec `docs/specs/2026-11-18-ai-library-curator-design.md`
/// §6 第 4 条「认领必须可撤销」）。
///
/// 一次刮削落库动三处：
/// - `galgame_sources` 里该源的那一行（同 `(gameId, source)` 覆盖写）；
/// - `galgames` 行的 `primary_source` / `release_date`；
/// - 封面：`saveGameCoverBytes` 先删掉该游戏目录里的**全部**旧封面文件（任意扩展名）
///   再落新图，`cover_path` 指向新图。
///
/// 快照在执行前抓这三处的原值，封面文件另拷一份备份（备份的修改时间钉成抓快照的
/// 时刻，BUG-4844：复制会带上原图的修改时间，按修改时间清理的备份目录会把它当成
/// 老文件提前删掉）。撤销精确恢复：先前没有该源行就删掉、有就整行写回；两列写回原值；
/// 封面换过就把备份拷回原路径、删掉这次下载的新图。
///
/// 撤销前先比对「执行后」状态（[GalgameScrapeAfter]）：这次动过的东西之后又被改过
/// （再次刮削、手动换封面、换数据源）→ superseded，什么都不动。
///
/// 纯 Dart（不 import flutter / 插件 / `package:fushi`）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart'
    show ItemImageBackup, ItemScrapeKey, ItemScrapeStore;
import 'package:path/path.dart' as p;

/// 撤销备份保留期（与书封面 / 视频认领撤销备份同一口径）。
const Duration kGalgameScrapeBackupRetention = Duration(days: 30);

/// 封面文件的指纹（`<字节数>:<修改时刻毫秒>`）；文件不在为 null。同步读一次 stat：
/// 撤销载荷在操作执行后同步拼出，封面换没换过只需要一个廉价的身份。
String? galgameCoverStamp(String? path) {
  if (path == null || path.isEmpty) return null;
  final FileStat stat = FileStat.statSync(path);
  if (stat.type != FileSystemEntityType.file) return null;
  return '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
}

/// 执行前快照。
class GalgameScrapeSnapshot {
  const GalgameScrapeSnapshot({
    required this.gameId,
    required this.source,
    required this.primarySource,
    required this.releaseDate,
    required this.cover,
    required this.coverOrigin,
    required this.coverStamp,
    required this.coverBackup,
    required this.sourceRow,
    this.hadBackdrop = false,
    this.backdropBackup,
  });

  factory GalgameScrapeSnapshot.fromJson(Object? raw) {
    if (raw is! Map) throw const FormatException('游戏刮削快照不是对象');
    final Object? gameId = raw['gameId'];
    final Object? source = raw['source'];
    if (gameId is! String || source is! String) {
      throw const FormatException('游戏刮削快照缺 gameId / source');
    }
    final Object? row = raw['sourceRow'];
    final Object? cover = raw['cover'];
    final Object? legacyCoverPath = raw['coverPath'];
    return GalgameScrapeSnapshot(
      gameId: gameId,
      source: source,
      primarySource: raw['primarySource'] as String?,
      releaseDate: raw['releaseDate'] as String?,
      cover: switch (cover) {
        final String text => StoredPath.parse(text),
        // 换成逻辑路径之前写下的载荷（`ai_agent_actions` 里持久化的）记的是本机路径：
        // 抓快照时它在本机解析得了，按本机路径换算回去与当时的列值一致。
        _ when legacyCoverPath is String && legacyCoverPath.isNotEmpty =>
          rootRegistry.toStored(legacyCoverPath),
        _ => null,
      },
      // v187 之前写下的载荷没有这个键：执行前那张封面当时也没有来源记录，读成 null 正好。
      coverOrigin: GalgameCoverOrigin.fromWire(raw['coverOrigin'] as String?),
      coverStamp: raw['coverStamp'] as String?,
      coverBackup: raw['coverBackup'] as String?,
      sourceRow: row is Map ? GalgameScrapeSourceRow.fromJson(row) : null,
      hadBackdrop: raw['hadBackdrop'] == true,
      backdropBackup: raw['backdropBackup'] is Map
          ? ItemImageBackup.fromJson(
              Map<String, Object?>.from(raw['backdropBackup']! as Map),
            )
          : null,
    );
  }

  final String gameId;

  /// 这次刮削的源 key（`bgm` / `vndb` / `dlsite`）。
  final String source;
  final String? primarySource;
  final String? releaseDate;

  /// 执行前 `cover_path` 列的原值（逻辑路径）：撤销原样写回它，不经本机路径绕一圈——本机
  /// 解析不了的逻辑路径绕一圈就成了「没有」（BUG-5812）。
  final StoredPath? cover;

  /// 执行前 `cover_origin` 列的原值（v187）：撤销与 [cover] 成对写回，来源不跟着指针
  /// 回退的话，写回的用户封面会挂着这次刮削的来源。
  final GalgameCoverOrigin? coverOrigin;

  /// [cover] 在本机的路径；没有封面或本机解析不了为 null。
  String? get coverPath {
    final String? local = rootRegistry.tryResolveNullable(cover);
    return (local == null || local.isEmpty) ? null : local;
  }

  /// 执行前封面文件的指纹（[galgameCoverStamp]）。
  final String? coverStamp;

  /// 执行前封面文件的备份路径；执行前没有封面文件为 null。
  final String? coverBackup;

  /// 执行前该源的快照行；null = 先前没有这个源。
  final GalgameScrapeSourceRow? sourceRow;

  /// 执行前游戏已有横版背景（BUG-6266）。
  final bool hadBackdrop;

  /// 执行前游戏横版背景的备份快照（null = 执行前无横幅或本次未写横幅）。
  final ItemImageBackup? backdropBackup;

  Map<String, Object?> toJson() => <String, Object?>{
    'gameId': gameId,
    'source': source,
    'primarySource': primarySource,
    'releaseDate': releaseDate,
    'cover': cover?.encode(),
    'coverOrigin': coverOrigin?.wire,
    'coverStamp': coverStamp,
    'coverBackup': coverBackup,
    'sourceRow': sourceRow?.toJson(),
    if (hadBackdrop) 'hadBackdrop': true,
    if (backdropBackup != null) 'backdropBackup': backdropBackup!.toJson(),
  };
}

/// `galgame_sources` 一行（整行写回用）。
class GalgameScrapeSourceRow {
  const GalgameScrapeSourceRow({
    required this.externalId,
    required this.dataJson,
    required this.score,
    required this.rank,
    required this.fetchedAt,
  });

  factory GalgameScrapeSourceRow.fromRow(GalgameSourceRow row) =>
      GalgameScrapeSourceRow(
        externalId: row.externalId,
        dataJson: row.dataJson,
        score: row.score,
        rank: row.rank,
        fetchedAt: row.fetchedAt,
      );

  factory GalgameScrapeSourceRow.fromJson(Map<Object?, Object?> raw) =>
      GalgameScrapeSourceRow(
        externalId: raw['externalId'] as String?,
        dataJson: '${raw['dataJson'] ?? ''}',
        score: (raw['score'] as num?)?.toDouble(),
        rank: (raw['rank'] as num?)?.toInt(),
        fetchedAt: (raw['fetchedAt'] as num?)?.toInt() ?? 0,
      );

  final String? externalId;
  final String dataJson;
  final double? score;
  final int? rank;
  final int fetchedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'externalId': externalId,
    'dataJson': dataJson,
    'score': score,
    'rank': rank,
    'fetchedAt': fetchedAt,
  };
}

/// 执行后状态（撤销前据此判 superseded）。
class GalgameScrapeAfter {
  const GalgameScrapeAfter({
    required this.primarySource,
    required this.releaseDate,
    required this.coverPath,
    required this.coverStamp,
    required this.externalId,
    this.sourceRow,
    this.coverOrigin,
    this.backdropPath,
    this.backdropModifiedUs,
    this.backdropSourceUrl,
  });

  factory GalgameScrapeAfter.fromJson(Object? raw) {
    final Map<Object?, Object?> m = raw is Map ? raw : const {};
    return GalgameScrapeAfter(
      primarySource: m['primarySource'] as String?,
      releaseDate: m['releaseDate'] as String?,
      coverPath: m['coverPath'] as String?,
      coverStamp: m['coverStamp'] as String?,
      externalId: m['externalId'] as String?,
      sourceRow: m['sourceRow'] is Map
          ? GalgameScrapeSourceRow.fromJson(m['sourceRow']! as Map)
          : null,
      coverOrigin: GalgameCoverOrigin.fromWire(m['coverOrigin'] as String?),
      backdropPath: m['backdropPath'] as String?,
      backdropModifiedUs: (m['backdropModifiedUs'] as num?)?.toInt(),
      backdropSourceUrl: m['backdropSourceUrl'] as String?,
    );
  }

  final String? primarySource;
  final String? releaseDate;
  final String? coverPath;
  final String? coverStamp;

  /// 这次写进该源行的外部 id。
  final String? externalId;

  /// 旧记录只有 externalId，新记录对比完整源行，防同 ID 二次刮削。
  final GalgameScrapeSourceRow? sourceRow;
  final GalgameCoverOrigin? coverOrigin;

  /// 本次写入游戏横版背景的编码逻辑路径（`StoredPath.encode()`）；未写为 null。
  final String? backdropPath;

  /// 本次写入横版背景的文件修改时间微秒戳。
  final int? backdropModifiedUs;

  /// 本次写入横版背景的 `sourceUrl`。
  final String? backdropSourceUrl;

  Map<String, Object?> toJson() => <String, Object?>{
    'primarySource': primarySource,
    'releaseDate': releaseDate,
    'coverPath': coverPath,
    'coverStamp': coverStamp,
    'externalId': externalId,
    if (sourceRow != null) 'sourceRow': sourceRow!.toJson(),
    'coverOrigin': coverOrigin?.wire,
    if (backdropPath != null) 'backdropPath': backdropPath,
    if (backdropModifiedUs != null) 'backdropModifiedUs': backdropModifiedUs,
    if (backdropSourceUrl != null) 'backdropSourceUrl': backdropSourceUrl,
  };
}

/// 抓 [gameId] 在 [source] 上刮削落库前的快照；游戏不在抛 [StateError]。
Future<GalgameScrapeSnapshot> captureGalgameScrapeSnapshot(
  FushiDatabase db, {
  required String gameId,
  required String source,
  required Directory backupDirectory,
  DateTime Function()? clock,
  bool backupCover = true,
}) async {
  final GalgameRow? game = await db.getGalgame(gameId);
  if (game == null) throw StateError('游戏库里没有 game:$gameId');
  GalgameScrapeSourceRow? sourceRow;
  for (final GalgameSourceRow row in await db.getGalgameSources(gameId)) {
    if (row.source == source) sourceRow = GalgameScrapeSourceRow.fromRow(row);
  }
  final String? localCover = rootRegistry.tryResolveNullable(game.coverPath);
  final String? coverPath = (localCover == null || localCover.isEmpty)
      ? null
      : localCover;
  final String? stamp = galgameCoverStamp(coverPath);
  String? backup;
  if (backupCover && stamp != null) {
    await backupDirectory.create(recursive: true);
    await pruneGalgameScrapeBackups(backupDirectory);
    final DateTime now = (clock ?? DateTime.now)();
    backup = p.join(
      backupDirectory.path,
      '${now.microsecondsSinceEpoch}_$gameId${p.extension(coverPath!)}',
    );
    await File(coverPath).copy(backup);
    // BUG-4844：复制带上原图的修改时间；清理按修改时间判年龄，钉成现在。
    await File(backup).setLastModified(now);
  }
  return GalgameScrapeSnapshot(
    gameId: gameId,
    source: source,
    primarySource: game.primarySource,
    releaseDate: game.releaseDate,
    cover: game.coverPath,
    coverOrigin: game.coverOrigin,
    coverStamp: stamp,
    coverBackup: backup,
    sourceRow: sourceRow,
  );
}

/// 一次刮削的写入凭据。源行、主源和发行日在写库事务里抓取；封面只有在实际
/// 换图时才按该次换图的前后值登记，不能把下载期间的其他人修改算成本操作写的。
final class GalgameScrapeJournal {
  GalgameScrapeJournal(this.backupDirectory);
  final Directory backupDirectory;
  late GalgameScrapeSnapshot _before;
  late GalgameScrapeAfter _after;

  Future<void> beforeMetadata(
    FushiDatabase db,
    String id,
    String source,
  ) async {
    _before = await captureGalgameScrapeSnapshot(
      db,
      gameId: id,
      source: source,
      backupDirectory: backupDirectory,
      backupCover: false,
    );
  }

  void metadataWritten(
    GalgameScrapeSourceRow row,
    String primarySource,
    String? releaseDate,
  ) {
    _after = GalgameScrapeAfter(
      primarySource: primarySource,
      releaseDate: releaseDate,
      coverPath: null,
      coverStamp: null,
      externalId: row.externalId,
      sourceRow: row,
    );
  }

  Future<GalgameScrapeSnapshot> beforeCover(FushiDatabase db, String id) =>
      captureGalgameScrapeSnapshot(
        db,
        gameId: id,
        source: _before.source,
        backupDirectory: backupDirectory,
      );

  void coverWritten(
    GalgameScrapeSnapshot previous,
    String path,
    GalgameCoverOrigin origin,
  ) {
    _before = GalgameScrapeSnapshot(
      gameId: _before.gameId,
      source: _before.source,
      sourceRow: _before.sourceRow,
      primarySource: _before.primarySource,
      releaseDate: _before.releaseDate,
      cover: previous.cover,
      coverOrigin: previous.coverOrigin,
      coverStamp: previous.coverStamp,
      coverBackup: previous.coverBackup,
      hadBackdrop: _before.hadBackdrop,
      backdropBackup: _before.backdropBackup,
    );
    _after = GalgameScrapeAfter(
      primarySource: _after.primarySource,
      releaseDate: _after.releaseDate,
      sourceRow: _after.sourceRow,
      externalId: _after.externalId,
      coverPath: path,
      coverStamp: galgameCoverStamp(path),
      coverOrigin: origin,
      backdropPath: _after.backdropPath,
      backdropModifiedUs: _after.backdropModifiedUs,
      backdropSourceUrl: _after.backdropSourceUrl,
    );
  }

  Future<({bool hadBackdrop, ItemImageBackup? backup})> beforeBackdrop(
    ItemScrapeStore store,
    String id,
  ) async {
    final ItemScrapeKey key = ItemScrapeKey(MediaKind.game, id);
    final ItemImageRow? existing = await store.firstImage(
      key,
      MediaImageKind.backdrop,
    );
    if (existing == null) return (hadBackdrop: false, backup: null);
    await pruneGalgameScrapeBackups(backupDirectory);
    final ItemImageBackup? backup = await store.backupImage(
      key,
      MediaImageKind.backdrop,
      backupDirectory,
    );
    if (backup != null) {
      try {
        await File(backup.path).setLastModified(DateTime.now());
      } on FileSystemException {
        // 保留期刷新尽力而为。
      }
    }
    return (hadBackdrop: true, backup: backup);
  }

  void backdropWritten({
    required bool hadBackdrop,
    required ItemImageBackup? backup,
    required String writtenPath,
    required String? sourceUrl,
  }) {
    final FileStat stat = File(writtenPath).statSync();
    final int? modifiedUs = stat.type == FileSystemEntityType.file
        ? stat.modified.microsecondsSinceEpoch
        : null;
    _before = GalgameScrapeSnapshot(
      gameId: _before.gameId,
      source: _before.source,
      sourceRow: _before.sourceRow,
      primarySource: _before.primarySource,
      releaseDate: _before.releaseDate,
      cover: _before.cover,
      coverOrigin: _before.coverOrigin,
      coverStamp: _before.coverStamp,
      coverBackup: _before.coverBackup,
      hadBackdrop: hadBackdrop,
      backdropBackup: backup,
    );
    _after = GalgameScrapeAfter(
      primarySource: _after.primarySource,
      releaseDate: _after.releaseDate,
      sourceRow: _after.sourceRow,
      externalId: _after.externalId,
      coverPath: _after.coverPath,
      coverStamp: _after.coverStamp,
      coverOrigin: _after.coverOrigin,
      backdropPath: rootRegistry.toStoredNullable(writtenPath)?.encode(),
      backdropModifiedUs: modifiedUs,
      backdropSourceUrl: sourceUrl,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'snapshot': <String, Object?>{
      ..._before.toJson(),
      // 未换图时既不认领也不检查封面。
      if (_after.coverPath == null) ...const <String, Object?>{
        'cover': null,
        'coverOrigin': null,
        'coverStamp': null,
        'coverBackup': null,
      },
      if (_after.backdropPath == null) ...const <String, Object?>{
        'hadBackdrop': false,
        'backdropBackup': null,
      },
    },
    'after': _after.toJson(),
  };
}

/// 清掉 [directory] 里超过保留期的备份。
Future<void> pruneGalgameScrapeBackups(Directory directory) async {
  if (!directory.existsSync()) return;
  final DateTime cutoff = DateTime.now().subtract(
    kGalgameScrapeBackupRetention,
  );
  await for (final FileSystemEntity entity in directory.list()) {
    if (entity is! File) continue;
    if ((await entity.lastModified()).isBefore(cutoff)) {
      try {
        await entity.delete();
      } on FileSystemException {
        // 被占用：下次再清。
      }
    }
  }
}

/// 撤销结论。
enum GalgameScrapeRevertStatus { restored, superseded, failed }

class GalgameScrapeRevertResult {
  const GalgameScrapeRevertResult(this.status, [this.message]);

  final GalgameScrapeRevertStatus status;
  final String? message;
}

const Set<String> _legacyGalgameScrapeFields = <String>{
  'sourceRow',
  'primarySource',
  'releaseDate',
  'coverPath',
  'coverOrigin',
};

const Set<String> galgameScrapeFields = <String>{
  ..._legacyGalgameScrapeFields,
  'backdrop',
};

bool _matchesGalgameWrittenBackdrop(
  ItemImageRow? current,
  GalgameScrapeAfter after,
) {
  if (current == null || current.userChosen) return false;
  if (current.path.encode() != after.backdropPath) return false;
  if (after.backdropSourceUrl != null &&
      current.sourceUrl != after.backdropSourceUrl) {
    return false;
  }
  if (after.backdropModifiedUs != null) {
    final String? local = rootRegistry.tryResolve(current.path);
    if (local == null) return false;
    final FileStat stat = File(local).statSync();
    if (stat.type != FileSystemEntityType.file ||
        stat.modified.microsecondsSinceEpoch != after.backdropModifiedUs) {
      return false;
    }
  }
  return true;
}

/// 把 [snapshot] 的游戏恢复到刮削落库前。判据全部在写之前查完：
/// - 游戏已不在 → superseded；
/// - 两列、封面路径 / 封面文件、横版背景或该源行不等于 [after]
///   → superseded（之后又被改过，保留现值）；
/// - 封面或横版背景要恢复但备份丢了 → failed（不动库）。
///
/// 写库在一个事务里；封面先拷回（同路径时先把现图挪进暂存，任一步失败就放回），
/// 库写成功后才删这次下载的新图与备份。
Future<GalgameScrapeRevertResult> revertGalgameScrape(
  FushiDatabase db,
  GalgameScrapeSnapshot snapshot, {
  required GalgameScrapeAfter after,
  Set<String> ownedFields = galgameScrapeFields,
  ItemScrapeStore? itemScrapeStore,
}) async {
  final bool backdropChanged = after.backdropPath != null;
  if (!ownedFields.containsAll(_legacyGalgameScrapeFields) ||
      (backdropChanged && !ownedFields.contains('backdrop'))) {
    return const GalgameScrapeRevertResult(
      GalgameScrapeRevertStatus.superseded,
      '刮削撤销字段不完整',
    );
  }
  final GalgameScrapeSourceRow? expectedSource = after.sourceRow;
  if (expectedSource == null) {
    return const GalgameScrapeRevertResult(
      GalgameScrapeRevertStatus.superseded,
      '旧记录无法确认此来源是否已再次刮削',
    );
  }
  final bool primaryChanged = after.primarySource != snapshot.primarySource;
  final StoredPath? afterCover = rootRegistry.toStoredNullable(after.coverPath);
  final bool sameCover = afterCover == snapshot.cover;
  final bool coverChanged =
      !sameCover ||
      after.coverStamp != snapshot.coverStamp ||
      after.coverOrigin != snapshot.coverOrigin;
  final bool releaseChanged = after.releaseDate != snapshot.releaseDate;
  final String? backup = snapshot.coverBackup;
  final String? beforePath = snapshot.coverPath;
  final String? afterPath = after.coverPath;
  final ItemScrapeStore store = itemScrapeStore ?? ItemScrapeStore(db);
  final ItemScrapeKey backdropKey = ItemScrapeKey(
    MediaKind.game,
    snapshot.gameId,
  );
  String? staged;
  bool restoredCopy = false;
  // 比对、备份拷回和库写入在同一事务内。提交成功后才能清理备份。
  try {
    final failure = await db.transaction<GalgameScrapeRevertResult?>(() async {
      final GalgameRow? game = await db.getGalgame(snapshot.gameId);
      if (game == null) {
        return const GalgameScrapeRevertResult(
          GalgameScrapeRevertStatus.superseded,
          '游戏已不在库里',
        );
      }
      GalgameSourceRow? current;
      for (final GalgameSourceRow row in await db.getGalgameSources(game.id)) {
        if (row.source == snapshot.source) current = row;
      }
      if ((primaryChanged && game.primarySource != after.primarySource) ||
          (releaseChanged && game.releaseDate != after.releaseDate) ||
          (coverChanged &&
              (game.coverPath != afterCover ||
                  game.coverOrigin != after.coverOrigin ||
                  galgameCoverStamp(
                        rootRegistry.tryResolveNullable(game.coverPath),
                      ) !=
                      after.coverStamp)) ||
          current == null ||
          current.externalId != after.externalId ||
          jsonEncode(GalgameScrapeSourceRow.fromRow(current).toJson()) !=
              jsonEncode(expectedSource.toJson())) {
        return const GalgameScrapeRevertResult(
          GalgameScrapeRevertStatus.superseded,
          '这次刮削写入的资料或封面之后又被改过，保留现值',
        );
      }
      if (backdropChanged) {
        final ItemImageRow? currentBackdrop = await store.firstImage(
          backdropKey,
          MediaImageKind.backdrop,
        );
        if (!_matchesGalgameWrittenBackdrop(currentBackdrop, after)) {
          return const GalgameScrapeRevertResult(
            GalgameScrapeRevertStatus.superseded,
            '这次刮削写入的资料、封面或横幅之后又被改过，保留现值',
          );
        }
        if (snapshot.hadBackdrop &&
            (snapshot.backdropBackup == null ||
                !File(snapshot.backdropBackup!.path).existsSync())) {
          return const GalgameScrapeRevertResult(
            GalgameScrapeRevertStatus.failed,
            '横幅撤销备份丢了，未改动',
          );
        }
      }
      if (coverChanged &&
          snapshot.coverStamp != null &&
          (backup == null || !File(backup).existsSync())) {
        return const GalgameScrapeRevertResult(
          GalgameScrapeRevertStatus.failed,
          '封面撤销备份丢了，未改动',
        );
      }

      // ── 封面文件：先拷回，失败回滚 ─────────────────────────────────────────
      if (coverChanged && snapshot.coverStamp != null) {
        try {
          if (sameCover && File(beforePath!).existsSync()) {
            staged =
                '$beforePath.undo_${DateTime.now().microsecondsSinceEpoch}';
            await File(beforePath).rename(staged!);
          }
          await File(beforePath!).parent.create(recursive: true);
          await File(backup!).copy(beforePath);
          restoredCopy = true;
        } on FileSystemException catch (e) {
          if (staged != null && File(staged!).existsSync()) {
            await File(staged!).rename(beforePath!);
          }
          return GalgameScrapeRevertResult(
            GalgameScrapeRevertStatus.failed,
            '封面拷回失败：${e.message}',
          );
        }
      }

      final GalgameScrapeSourceRow? row = snapshot.sourceRow;
      if (row == null) {
        await db.deleteGalgameSource(snapshot.gameId, snapshot.source);
      } else {
        await db.upsertGalgameSource(
          GalgameSourcesCompanion.insert(
            gameId: snapshot.gameId,
            source: snapshot.source,
            externalId: Value<String?>(row.externalId),
            dataJson: row.dataJson,
            score: Value<double?>(row.score),
            rank: Value<int?>(row.rank),
            fetchedAt: row.fetchedAt,
          ),
        );
      }
      await db.setGalgameScrapeResult(
        snapshot.gameId,
        primarySource: primaryChanged
            ? snapshot.primarySource
            : game.primarySource,
        releaseDate: releaseChanged ? snapshot.releaseDate : game.releaseDate,
      );
      if (coverChanged) {
        await db.setGalgameCover(
          snapshot.gameId,
          path: snapshot.cover,
          origin: snapshot.cover == null ? null : snapshot.coverOrigin,
        );
      }
      if (backdropChanged) {
        await store.restoreImageIfCurrent(
          backdropKey,
          MediaImageKind.backdrop,
          snapshot.backdropBackup,
          when: (ItemImageRow? currentRow) =>
              _matchesGalgameWrittenBackdrop(currentRow, after),
        );
      }
      return null;
    });
    if (failure != null) return failure;
  } on Object catch (e) {
    // 库没写成：封面也放回执行后的样子。
    if (restoredCopy && beforePath != null) {
      if (staged != null) {
        await File(staged!).copy(beforePath);
        await File(staged!).delete();
      } else if (!sameCover && File(beforePath).existsSync()) {
        await File(beforePath).delete();
      }
    }
    return GalgameScrapeRevertResult(
      GalgameScrapeRevertStatus.failed,
      '写库失败：$e',
    );
  }

  // ── 收尾：删这次下载的新图、暂存与备份（失败不影响结论） ────────────────
  Future<void> quietDelete(String? path) async {
    if (path == null) return;
    try {
      final File f = File(path);
      if (f.existsSync()) await f.delete();
    } on FileSystemException {
      // 被占用：留给系统 / 下次清理。
    }
  }

  // 新图与原路径不同，或执行前根本没有封面文件（同路径时那张就是新下载的）。
  if (coverChanged &&
      afterPath != null &&
      (!sameCover || snapshot.coverStamp == null)) {
    await quietDelete(afterPath);
  }
  await quietDelete(staged);
  await quietDelete(backup);
  return const GalgameScrapeRevertResult(GalgameScrapeRevertStatus.restored);
}

/// 撤销没用上的备份（操作没改封面或横幅 / 撤销作废）：删掉。
Future<void> discardGalgameScrapeBackup(GalgameScrapeSnapshot snapshot) async {
  final String? backup = snapshot.coverBackup;
  if (backup != null) {
    final File f = File(backup);
    if (f.existsSync()) await f.delete();
  }
  await discardGalgameScrapeBackdropBackup(snapshot.backdropBackup);
}

/// 撤销没用上的游戏横版背景备份：删掉。
Future<void> discardGalgameScrapeBackdropBackup(ItemImageBackup? backup) async {
  if (backup == null) return;
  try {
    final File f = File(backup.path);
    if (f.existsSync()) await f.delete();
  } on FileSystemException {
    // 备份目录有保留期清理兜底。
  }
}

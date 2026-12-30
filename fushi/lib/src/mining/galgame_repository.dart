/// 游戏库的 app 侧仓储：Drift 表 ↔ UI 视图模型 [GalgameEntry] 的唯一桥。
///
/// v55 起真相源是 `galgames` / `galgame_sources` / `galgame_sessions` 三张表
/// （契约 `docs/design/galgame-library-reina-parity.md` §1），不再是偏好表单一 JSON key。
/// 旧 pref key `galgame_library` 的回填**已在 DB 层迁移里做完**，本层只读表、不做迁移。
///
/// 读取一律「一次批量取全量」：`getAllGalgames` + `getAllGalgameSources` +
/// `getGalgamePlayTotals` 三个查询拼出整库，**绝不 per-game 再查**（N+1 是书架页
/// 踩过的坑）。
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/mining/galgame_cover_lock.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_merge.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart';
import 'package:fushi_engine/mining/metadata/galgame_scrape_snapshot.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';

/// 一次换封面落下的结果：落盘路径（本机绝对路径）与来源。
typedef GalgameCoverWrite = ({String path, GalgameCoverOrigin origin});

/// 某游戏的游玩聚合（[FushiDatabase.getGalgamePlayTotals] 的一行）。
typedef GalgamePlayTotals = (
  int totalSeconds,
  int sessionCount,
  int lastPlayedMs,
);

/// 纯函数：把一行 `galgames` + 它的多源快照 + 游玩聚合合成 UI 视图模型。
///
/// - [sources] 里 source 键无法识别（未来源 / 脏数据）的行**跳过**，不崩。
/// - 元数据按契约 §2.4 合并并叠加 `customDataJson` 覆盖层（§1.3）。
/// - [playTotals] 为 null 表示该游戏一条会话都没有 → 时长/次数/最后游玩全 0。
GalgameEntry galgameEntryFromRow(
  GalgameRow row, {
  List<GalgameSourceRow> sources = const <GalgameSourceRow>[],
  GalgamePlayTotals? playTotals,
}) {
  final Map<GalgameMetadataSource, GalgameMetadataDraft> bySource =
      <GalgameMetadataSource, GalgameMetadataDraft>{};
  for (final GalgameSourceRow source in sources) {
    final GalgameMetadataSource? key = GalgameMetadataSource.fromKey(
      source.source,
    );
    if (key == null) {
      continue; // 未知源：留着不动（DB 里仍在），但不参与本次合并。
    }
    bySource[key] = GalgameMetadataDraft.decode(source.dataJson);
  }
  final GalgameCustomData custom = GalgameCustomData.decode(row.customDataJson);
  return GalgameEntry(
    id: row.id,
    name: row.name,
    exePath: _localPathOf(row.exePath),
    workdir: _localPathOf(row.workdir),
    launchArgs: row.launchArgs,
    upscalingMode: row.upscalingMode,
    japaneseLocaleMode: row.japaneseLocaleMode,
    language: row.language,
    coverPath: _localCoverOf(row.coverPath),
    coverOrigin: row.coverOrigin,
    addedAt: DateTime.fromMillisecondsSinceEpoch(row.addedAt),
    playStatus: GalgamePlayStatus.fromValue(row.playStatus),
    primarySource: row.primarySource,
    releaseDate: row.releaseDate,
    customData: custom,
    metadata: mergeDrafts(bySource, custom: custom),
    sortOrder: row.sortOrder,
    totalPlaySeconds: playTotals?.$1 ?? 0,
    sessionCount: playTotals?.$2 ?? 0,
    lastPlayedMs: playTotals?.$3 ?? 0,
  );
}

/// 路径列读成视图模型的本机路径（空串 = 没有 / 本机解析不了）。
String _localPathOf(StoredPath? stored) =>
    rootRegistry.localPathOrEmpty(stored);

/// 封面列读成视图模型的本机路径（null = 没有 / 本机解析不了）。
String? _localCoverOf(StoredPath? stored) {
  final String? local = rootRegistry.tryResolveNullable(stored);
  return (local == null || local.isEmpty) ? null : local;
}

/// 写回一个路径列：视图模型里的值与 [current] 读出来的本机值一样（没改）时原样写回
/// [current]，不经字符串绕一圈——本机解析不了的逻辑路径读出来是「没有」，绕一圈就被抹掉
/// （BUG-5812）；改了才按新值换算。
StoredPath? _keepUnchanged(
  StoredPath? current,
  String? local, {
  required String? Function(StoredPath? stored) read,
}) {
  if (current != null && read(current) == local) return current;
  return rootRegistry.toStoredNullable(local);
}

/// 视图模型里的封面与库里这一行的现值是同一张（本机解析不了的逻辑路径读出来是「没有」，
/// 也按没变算，不抹掉它，BUG-5812 同理）。
bool _coverUnchanged(GalgameRow? current, GalgameEntry entry) =>
    current != null && _localCoverOf(current.coverPath) == entry.coverPath;

/// 纯函数：视图模型 → 整行写入 companion。
///
/// [current] 是库里这一行的现值（新建为 null）：路径列没改时写回它原来的 `StoredPath`
/// （[_keepUnchanged]）。
///
/// **只写 `galgames` 自己的列**：合并后的元数据属于 `galgame_sources`，游玩聚合属于
/// `galgame_sessions`，都不能从这里反写回去（否则一次列表覆写就把源快照抹平了）。
/// `customDataJson` 全空时写 null 而不是 `{}`——空 map 与「没有覆盖」语义相同，
/// 留 null 让 DB 里少一堆噪音。
GalgamesCompanion galgamesCompanionFromEntry(
  GalgameEntry entry, {
  GalgameRow? current,
}) {
  final String? customJson = entry.customData.isEmpty
      ? null
      : entry.customData.encode();
  return GalgamesCompanion.insert(
    id: entry.id,
    name: entry.name,
    // 空串 = 没有（仅元数据的游戏没有 exe）：列是空串哨兵（`OptionalStoredPathConverter`），
    // 写 null；`toStored` 不收空串。
    exePath: _keepUnchanged(
      current?.exePath,
      entry.exePath,
      read: _localPathOf,
    ),
    workdir: _keepUnchanged(
      current?.workdir,
      entry.workdir,
      read: _localPathOf,
    ),
    launchArgs: Value<String>(entry.launchArgs),
    upscalingMode: Value<String>(entry.upscalingMode),
    japaneseLocaleMode: Value<String>(entry.japaneseLocaleMode),
    // 封面指针与来源成对：视图模型里的封面没变（整行改别的列）时两列都不写，库里的值
    // 原样留着；变了（新建行带着封面、测试夹具）才按视图模型成对写，没有封面就没有来源。
    // 换封面的正路是 [GalgameRepository.replaceCover]，不经这里。
    coverPath: _coverUnchanged(current, entry)
        ? const Value<StoredPath?>.absent()
        : Value<StoredPath?>(rootRegistry.toStoredNullable(entry.coverPath)),
    coverOrigin: _coverUnchanged(current, entry)
        ? const Value<GalgameCoverOrigin?>.absent()
        : Value<GalgameCoverOrigin?>(
            entry.coverPath == null ? null : entry.coverOrigin,
          ),
    addedAt: entry.addedAt.millisecondsSinceEpoch,
    playStatus: Value<int>(entry.playStatus.value),
    primarySource: Value<String?>(entry.primarySource),
    releaseDate: Value<String?>(entry.releaseDate),
    customDataJson: Value<String?>(customJson),
    sortOrder: Value<int>(entry.sortOrder),
  );
}

/// 游戏库仓储。缓存整库列表供同步读取（[games]），每次写入后重载并 notify。
///
/// 整库规模是几百条，全量重载三个查询在 SQLite 上是毫秒级；换来「缓存与表恒一致」，
/// 不用维护一套增量更新 + 校验兜底（就是契约 §1.4 拒绝统计投影表的同一个理由）。
class GalgameRepository extends ChangeNotifier {
  GalgameRepository(
    this._db, {
    this.onPlayStatusChanged,
    this.itemImagesDirectory,
    this.itemImageDownload,
  });

  final FushiDatabase _db;

  /// 条目附加图目录（v161 `video_covers/items/`）；测试注入，生产为 null。
  final Directory? itemImagesDirectory;

  /// 附加图下载（测试接缝；生产为 null = 引擎默认下载器）。
  final Future<File> Function(String url)? itemImageDownload;

  ItemScrapeStore get _itemStore => ItemScrapeStore(
    _db,
    imagesDirectory: itemImagesDirectory,
    downloadImage: itemImageDownload,
  );

  /// 把刮削源给的横版图（VNDB 截图）下成该游戏的横版背景（v161 `item_images`，
  /// 游戏库系列色块铺在尾侧）。[replaceExisting] = 显式刮削（换条目就换背景）；
  /// false = 自动补齐，已有可用背景文件就不动。下载 / 解码失败只记日志（背景是
  /// 锦上添花，不打断刮削落库）。用户亲手选的背景一律保留（v187 段 8 来源锁）。
  Future<void> applyScrapedBackdrop(
    String gameId,
    String url, {
    required bool replaceExisting,
    GalgameScrapeJournal? journal,
  }) async {
    if (byId(gameId) == null) return;
    if (!replaceExisting) {
      for (final ItemImageRow row in await _db.getItemImages(
        MediaKind.game,
        gameId,
      )) {
        if (row.kind == MediaImageKind.backdrop.dbValue &&
            await File(rootRegistry.localPathOrEmpty(row.path)).exists()) {
          return;
        }
      }
    }
    ItemImageBackup? backup;
    try {
      backup = await journal?.beforeBackdrop(_itemStore, gameId);
      final String? written = await _itemStore.writeScrapedImageFromUrl(
        ItemScrapeKey(MediaKind.game, gameId),
        MediaImageKind.backdrop,
        url,
      );
      if (written == null) {
        // 用户亲手选的背景让路了，没换。
        await discardGalgameScrapeBackdropBackup(backup);
      } else {
        journal?.backdropWritten(
          backup: backup,
          writtenPath: written,
          sourceUrl: url,
        );
      }
    } catch (e) {
      await discardGalgameScrapeBackdropBackup(backup);
      debugPrint('GalgameRepository.applyScrapedBackdrop($gameId): $e');
    }
  }

  /// 游玩状态落库后的通知钩子（可选，测试与纯本地场景可不接）。
  ///
  /// 用回调而不是直接依赖媒体记录服务：游戏库不该知道有没有外部同步这回事，
  /// 接线由 AppModel 统一负责。
  final void Function(String id, GalgamePlayStatus status)? onPlayStatusChanged;

  List<GalgameEntry> _games = const <GalgameEntry>[];

  /// 是否已从 DB 载入过一次（false 时 [games] 是空表而非「库为空」）。
  bool _loaded = false;

  /// 当前缓存的整库列表（按添加时间升序，与旧 JSON 列表的天然顺序一致）。
  List<GalgameEntry> get games => _games;

  bool get isLoaded => _loaded;

  /// 按 id 取一条（缓存内查找，无 IO）。
  GalgameEntry? byId(String id) {
    for (final GalgameEntry game in _games) {
      if (game.id == id) return game;
    }
    return null;
  }

  /// 按启动 exe 路径找游戏（大小写不敏感 —— Windows 路径语义），缓存内查找，无 IO。
  ///
  /// galgame hook 会话只有启动路径有稳定身份（进程 PID 会变、窗口标题会变、
  /// 启动器与真实游戏还可能是两个进程），它拿到的就是这个 exe 全路径。要把会话
  /// 反查回库条目（读该游戏的启动期配置，如超分档位）只能靠它。
  ///
  /// 归一化复用与去重/[findGalgameByExePath] 同一套（`/` ↔ `\`、大小写无关），
  /// 所以 `D:/Games/a.exe` 与 `D:\games\A.EXE` 认作同一个游戏。空串/找不到返回 null。
  GalgameEntry? byExePath(String exePath) =>
      findGalgameByExePath(_games, exePath);

  /// 从 DB 全量重载（三个批量查询，无 N+1）。
  Future<List<GalgameEntry>> load() async {
    final List<GalgameRow> rows = await _db.getAllGalgames();
    final Map<String, List<GalgameSourceRow>> sources = await _db
        .getAllGalgameSources();
    final Map<String, GalgamePlayTotals> totals = await _db
        .getGalgamePlayTotals();
    _games = <GalgameEntry>[
      for (final GalgameRow row in rows)
        galgameEntryFromRow(
          row,
          sources: sources[row.id] ?? const <GalgameSourceRow>[],
          playTotals: totals[row.id],
        ),
    ];
    _loaded = true;
    notifyListeners();
    return _games;
  }

  /// 整表覆写（旧 `AppModel.setGalgames` 语义：调用方组装好整列表后写入）。
  ///
  /// 列表里没有的 id 视为删除（`galgame_sources` 经 FK cascade 连带清理；游玩会话
  /// v113 起保留、快照显示名，见 [FushiDatabase.deleteGalgame]）；其余整行 upsert。
  /// 一个事务里做完，中途失败不留半套。
  Future<void> setGames(List<GalgameEntry> next) async {
    final Set<String> keep = <String>{
      for (final GalgameEntry game in next) game.id,
    };
    final List<String> removed = <String>[];
    Future<void> write() => _db.transaction(() async {
      final Map<String, GalgameRow> current = <String, GalgameRow>{};
      for (final GalgameRow row in await _db.getAllGalgames()) {
        current[row.id] = row;
        if (!keep.contains(row.id)) {
          await _db.deleteGalgame(
            row.id,
            sessionTitle: byId(row.id)?.displayName,
            dismissFromSources: true,
          );
          removed.add(row.id);
        }
      }
      await _db.upsertGalgames(<GalgamesCompanion>[
        for (final GalgameEntry game in next)
          galgamesCompanionFromEntry(game, current: current[game.id]),
      ]);
    });
    await _db.withSourceDismissalFingerprints(
      mediaTypes: <String>{SourceLibraryKind.game.dbValue},
      uids: <String>[
        for (final GalgameRow row in await _db.getAllGalgames())
          if (!keep.contains(row.id)) row.id,
      ],
      action: write,
    );
    // 同 [remove]：合集引用是逻辑外键无 cascade，批量删除后一次清理
    // （#346 删除传播）。在主事务外做：清理自身已是事务，且本体
    // 删除成功后引用清理失败可由读取期过滤兜底，不应回滚本体。
    await _db.removeEntriesFromAllCollections(MediaKind.game, removed);
    await load();
  }

  /// 追加若干新游戏（不动既有行，比整表覆写省写入）。
  Future<void> addAll(List<GalgameEntry> added) async {
    if (added.isEmpty) return;
    await _db.transaction(() async {
      final Map<String, GalgameRow> current = <String, GalgameRow>{
        for (final GalgameRow row in await _db.getAllGalgames()) row.id: row,
      };
      await _db.upsertGalgames(<GalgamesCompanion>[
        for (final GalgameEntry game in added)
          galgamesCompanionFromEntry(game, current: current[game.id]),
      ]);
    });
    await load();
  }

  /// 整行覆盖一条（详情页改显示名 / exe 路径 / 工作目录 / 覆盖层）。
  Future<void> updateEntry(GalgameEntry entry) async {
    await _db.transaction(() async {
      await _db.upsertGalgame(
        galgamesCompanionFromEntry(
          entry,
          current: await _db.getGalgame(entry.id),
        ),
      );
    });
    await load();
  }

  /// 用户从游戏库移除一条；游戏来源扫描随之跳过它的目录，来源页可恢复（反馈 XuYRmdvJOi）。
  /// 除本体行（源快照经 FK cascade 连带）外，还主动清其全部
  /// 合集引用（`media_collection_items.entryKey` 是逻辑外键无 DB cascade，
  /// 对齐 #346 删除传播惯例）；被清空的合集随之自删，不留孤儿成员。
  ///
  /// 游玩会话**不删**（v113）：那是统计，删不删由调用方的「同时删除统计数据」
  /// 决定（[FushiDatabase.deleteGameStatisticsForId]）。这里把当前显示名（含用户
  /// 改名 / 刮削名）交给 [FushiDatabase.deleteGalgame] 快照进会话行，统计页照常
  /// 显示名字。
  Future<void> remove(String id) async {
    await _db.deleteGalgame(
      id,
      sessionTitle: byId(id)?.displayName,
      dismissFromSources: true,
    );
    await _db.removeEntryFromAllCollections(MediaKind.game, id);
    await load();
  }

  /// 只改游玩状态。
  ///
  /// 落库后通知 [onPlayStatusChanged]（媒体记录据此上报 Bangumi 收藏状态）。回调
  /// 失败不影响本地状态：外部服务不可用时本地照常改，后续同步会重试。
  Future<void> setPlayStatus(String id, GalgamePlayStatus status) async {
    await _db.setGalgamePlayStatus(id, status.value);
    await load();
    onPlayStatusChanged?.call(id, status);
  }

  /// 只改用户覆盖层（全空 → 写 null 清空自定义）。
  Future<void> setCustomData(String id, GalgameCustomData custom) async {
    await _db.setGalgameCustomData(id, custom.isEmpty ? null : custom.encode());
    await load();
  }

  /// 只改「成人向」覆盖（卡菜单 NSFW 开关；与编辑页「成人向」同一字段
  /// `GalgameCustomData.nsfw`）。写显式 true / false：覆盖层压过刮削源分级
  /// （[mergeGalgameMetadata] 的 `overlay.nsfw ??`），关掉就真的关掉。不认识的 id
  /// 什么都不做。
  Future<void> setNsfw(String id, bool nsfw) async {
    final GalgameEntry? game = byId(id);
    if (game == null) return;
    await setCustomData(id, game.customData.copyWith(nsfw: nsfw));
  }

  /// 换封面的唯一入口：在该游戏的封面锁（[GalgameCoverLock]）里先跑 [write] 把新图落到
  /// `game_covers/<id>.<ext>`，再把指针与来源成对写进库（[FushiDatabase.setGalgameCover]）。
  /// [write] 返回 null（没找到 / 下载失败）或期间条目被删时什么都不写，返回 null。
  Future<GalgameCoverWrite?> replaceCover(
    String id,
    Future<GalgameCoverWrite?> Function() write, {
    GalgameScrapeJournal? journal,
  }) async {
    final GalgameCoverWrite? written = await GalgameCoverLock.run(id, () async {
      // 期间用户可能已删掉这条：行不在就是空操作。
      if (byId(id) == null) return null;
      final previous = await journal?.beforeCover(_db, id);
      final GalgameCoverWrite? cover = await write();
      if (cover == null || byId(id) == null) {
        if (previous != null) await discardGalgameScrapeBackup(previous);
        return null;
      }
      await _db.setGalgameCover(
        id,
        path: rootRegistry.toStored(cover.path),
        origin: cover.origin,
      );
      if (previous != null) {
        journal!.coverWritten(previous, cover.path, cover.origin);
      }
      return cover;
    });
    if (written != null) await load();
    return written;
  }

  /// 只改该游戏的窗口超分档位（`auto` / `installed_only` / `off`；空串 = 未设置，
  /// 解析层回落到关闭）。列非空，清空写空串而不是 null。
  Future<void> setUpscalingMode(String id, String modeKey) async {
    await _db.setGalgameUpscalingMode(id, modeKey);
    await load();
  }

  /// 只改该游戏的日语区域（转区）档位（`auto` / `on` / `off`；空串 = 未设置，
  /// 解析层回落 auto）。列非空，清空写空串而不是 null。
  Future<void> setJapaneseLocaleMode(String id, String modeKey) async {
    await _db.setGalgameJapaneseLocaleMode(id, modeKey);
    await load();
  }

  /// 用户指定游戏文本的内容语言（BCP-47）；null = 恢复未指定。
  Future<void> setLanguage(String id, String? language) async {
    await _db.updateGalgameLanguage(id, language);
    await load();
  }

  /// 落一次刮削结果：写该源快照 + 回写主显示源与发行日。
  ///
  /// [primarySource] 由调用方决定（单源刮削 = 该源 key；多源 = `mixed`）；
  /// 发行日取 draft 的完整日期，缺就保持原值不动（不用 null 抹掉已有值）。
  Future<void> saveScrapeResult({
    required String gameId,
    required GalgameMetadataSource source,
    required GalgameMetadataDraft draft,
    required String primarySource,
    DateTime? now,
    GalgameScrapeJournal? journal,
  }) async {
    final int fetchedAt = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final String dataJson = draft.encode();
    await _db.transaction(() async {
      await journal?.beforeMetadata(_db, gameId, source.key);
      await _db.upsertGalgameSource(
        GalgameSourcesCompanion.insert(
          gameId: gameId,
          source: source.key,
          externalId: Value<String?>(draft.externalId),
          dataJson: dataJson,
          score: Value<double?>(draft.score),
          rank: Value<int?>(draft.rank),
          fetchedAt: fetchedAt,
        ),
      );
      final String? releaseDate =
          draft.releaseDate ?? (await _db.getGalgame(gameId))?.releaseDate;
      await _db.setGalgameScrapeResult(
        gameId,
        primarySource: primarySource,
        releaseDate: releaseDate,
      );
      journal?.metadataWritten(
        GalgameScrapeSourceRow(
          externalId: draft.externalId,
          dataJson: dataJson,
          score: draft.score,
          rank: draft.rank,
          fetchedAt: fetchedAt,
        ),
        primarySource,
        releaseDate,
      );
    });
    await load();
  }

  /// 移除某游戏的某个源快照（「换数据源」）。
  Future<void> removeSource(String gameId, GalgameMetadataSource source) async {
    await _db.deleteGalgameSource(gameId, source.key);
    await load();
  }

  /// 某游戏的原始源快照行（详情页展示外链 / 源 ID 用）。
  Future<List<GalgameSourceRow>> sourcesOf(String gameId) =>
      _db.getGalgameSources(gameId);

  /// 某游戏的会话流水（详情页时间线）。
  Future<List<GalgameSessionRow>> sessions(
    String gameId, {
    int limit = 50,
    int offset = 0,
  }) => _db.getGalgameSessions(gameId, limit: limit, offset: offset);

  /// 删除单条会话，并重载（聚合 KPI 现算，删完 KPI 立即跟着变）。
  Future<void> deleteSession(int sessionId) async {
    await _db.deleteGalgameSession(sessionId);
    await load();
  }

  /// 某游戏在 [fromDateKey]..[toDateKey] 闭区间内按天的秒数（详情页柱状图）。
  Future<Map<String, int>> dailySeconds(
    String gameId, {
    required String fromDateKey,
    required String toDateKey,
  }) => _db.getGalgameDailySeconds(
    gameId,
    fromDateKey: fromDateKey,
    toDateKey: toDateKey,
  );
}

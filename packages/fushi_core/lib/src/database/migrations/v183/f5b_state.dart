/// `f5b/state`：其余状态键族搬出偏好表（设计 §3.5 第二步、§10.1 第 3 条拍板）。
///
/// 搬哪些族、搬去哪张表由 [kF5bStateFamilies] 一处登记，退役名单
/// （`retired_pref_families.dart`）从它派生——搬了就退役，退役的一定有段在搬。
///
/// 语义（集成方按用户授权代拍，记在 `batch3_tables.dart` F5b 段注释与拍板台
/// `design-b3-f5b-backup-sync`）：新表都**不随 Profile**。来源有两处：
/// - `preferences`：当前 Profile 的值（活值），优先；
/// - `profile_settings`（`category = 'pref'`）里**其它** Profile 的快照：只补活值没有的
///   空缺。带戳字段（调轴 / 音轨 / 副字幕 / 副字幕调轴）补缺时取戳最新的那份；其余按
///   Profile id 升序取第一份。当前 Profile 自己的快照是切走时的旧副本，不参与。
///
/// 值按 v182 写入方的真实编码解码（带 `PrefCodec` 标签的与裸串都认）；解不出来的值丢弃
/// 并计数（`detail_json`），不抛。最后把这些族的键从 `preferences` 与 `profile_settings`
/// （全部 Profile）里删掉，`z99/verify` 兜底断言零残留。
///
/// `video_books` 上与新表重复的四列（调轴 / 音轨 / 副字幕源 / 副字幕调轴）在同一段里
/// 并进 `video_playback_settings` 后删列（[kF5bDroppedVideoBookColumns]）：从此逐条播放
/// 设置只有这一张表，本机播放、互联 host、系列级盖戳都经引擎 `VideoPlaybackSettingsStore`。
///
/// 副字幕源里的本地字幕路径（`video_playback_settings.secondary_subtitle`，含从
/// `video_books.secondary_subtitle_source` 并过来的）本段原样搬，仍是 v182 的四态编码
/// （外挂 = 裸绝对路径）。它和 `video_books.subtitle_source` 同口径登记在 StoredPath 清单
/// （`stored_path_inventory.dart`，字幕四态形态），由排在后面的 `d2/*` 段按四态规则改写。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../media_kind.dart';
import '../../pref_codec.dart';
import 'segment.dart';

/// F5b 搬走的键族搬表后的跨设备去向。
enum F5bStateSync {
  /// 经设置同步跨设备流动（v182 是 `PrefPolicy.profile` 的可同步键，搬表后不收窄）：
  /// 字段带 LWW 戳，载荷是设置快照里的状态段（`state_sync.dart` 的 [kStateSyncFields]）。
  settingsSync,

  /// 留在本机，理由写在 [kF5bStateFamilies] 的登记处。
  deviceLocal,

  /// 并进一张早已存在、有自己备份 / 同步规则的内容表（遗留 `bookmarks_` → `bookmarks`），
  /// 跟那张表的通道走，不经设置同步的状态段。
  tableChannel,
}

/// F5b 搬走的一个键族。
final class F5bStateFamily {
  const F5bStateFamily(this.prefix, this.table, this.sync);

  /// 键前缀（`airing_calendar_` 族在 v182 只有一个键 `airing_calendar_cache`）。
  final String prefix;

  /// 取代它的表。
  final String table;

  /// 搬表后的跨设备去向（守卫核对：同步族的表恰好就是同步登记表里的表）。
  final F5bStateSync sync;
}

/// F5b 搬走的全部键族（唯一登记；退役名单从这里派生）。
///
/// 每个前缀都覆盖它的 `_at_` 戳孪生键与 `_collection_` 系列变体（同前缀开头）。
///
/// [F5bStateFamily.sync]：v182 里随设置同步跨设备的族搬表后照样经设置同步流动（拍板台
/// `design-b3-f5b-backup-sync`「不收窄跨设备可达性」）。留在本机的各有理由：
/// - `airing_calendar_`：可重算的网络缓存，v182 就不同步（`PrefPolicy.unscoped`）；
/// - `gal_*`：v182 `profileUnsynced`，键是本机 exe 路径；
/// - `updates_last_check_`：判的是本机 `update_feed_entries`（设备本地表）拉没拉过。同步
///   它会让另一台设备以为「刚查过」而跳过拉取、自己的更新流却是空的，两者必须同去向
///   （备份规则同理，`table_rules.part.dart` 把两张表一起留本机）；
/// - `spread_match:`：EPUB 跨页配对的分析缓存，哪台设备打开书都会重算，v182 设置同步也
///   一律剥掉（`alwaysStripped`）。
///
/// `bookmarks_<旧 bookKey>`（v82 之前存在偏好里的遗留书签）不是新表：v182 打开那本书的
/// 书签时才惰性迁进 `bookmarks` 表，那等于每本书各自一次迁移。复审要求「不发版只有一次
/// 迁移」，本段把它一次并进 `bookmarks`（[F5bStateSync.tableChannel]），惰性迁移代码随之
/// 删除（拍板台 `design-b3-f5b-st-bookmarks`）。
const List<F5bStateFamily> kF5bStateFamilies = <F5bStateFamily>[
  F5bStateFamily(
    'video_remote_delay_',
    'video_playback_settings',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'video_remote_audio_track_',
    'video_playback_settings',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'video_remote_secondary_subtitle_',
    'video_playback_settings',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'video_remote_secondary_delay_',
    'video_playback_settings',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'video_volume_',
    'video_playback_settings / video_collection_playback_settings',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'video_speed_',
    'video_playback_settings / video_collection_playback_settings',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'video_orientation::',
    'video_playback_settings',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'video_danmaku_episode/',
    'video_playback_settings',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'video_watch_coverage_',
    'media_play_coverage',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily(
    'music_lyric_coverage_',
    'media_play_coverage',
    F5bStateSync.settingsSync,
  ),
  F5bStateFamily('tts_resume_', 'tts_resume_points', F5bStateSync.settingsSync),
  F5bStateFamily(
    'airing_calendar_',
    'airing_calendar_cache',
    F5bStateSync.deviceLocal,
  ),
  F5bStateFamily(
    'updates_last_check_',
    'update_feed_checks',
    F5bStateSync.deviceLocal,
  ),
  F5bStateFamily(
    'spread_match:',
    'epub_spread_cache',
    F5bStateSync.deviceLocal,
  ),
  F5bStateFamily(
    'gal_capture_memory::',
    'galgame_capture_memories',
    F5bStateSync.deviceLocal,
  ),
  F5bStateFamily(
    'gal_lookup_surface_v1::',
    'galgame_lookup_surfaces',
    F5bStateSync.deviceLocal,
  ),
  F5bStateFamily(
    kLegacyBookmarksPrefKeyPrefix,
    'bookmarks',
    F5bStateSync.tableChannel,
  ),
];

/// 一条偏好来源（活值或某个 Profile 的快照）。
final class _Source {
  _Source(this.profileId);

  /// null = `preferences`（活值）。
  final int? profileId;
  final Map<String, String> values = <String, String>{};

  /// 活值各键的 `preferences.updated_at`（快照没有修改时刻，全按 0）。搬进新表后作那个
  /// 字段的 LWW 戳：设置同步按它逐字段比较，不能拿迁移时刻冒充修改时刻。
  final Map<String, int> stamps = <String, int>{};

  int stampOf(String key) => stamps[key] ?? 0;
}

/// 一个值连同它的 LWW 戳（不带戳的偏好值搬进有戳的列时用）。
typedef _Valued<T> = ({T value, int at});

/// 带戳字段的一份读数：[present] = 值键或戳键至少有一个（「设过 / 清过」）。
final class _Stamped<T> {
  const _Stamped(this.value, this.at);

  final T? value;
  final int at;
}

/// 一个来源里某条视频的读数。
final class _VideoDraft {
  _Stamped<int>? delay;
  _Stamped<String>? audioTrack;
  _Stamped<String>? secondarySubtitle;
  _Stamped<int>? secondaryDelay;
  _Valued<double>? volume;
  _Valued<double>? speed;
  _Valued<String>? orientation;
  _Valued<int>? danmaku;
}

final class _CollectionDraft {
  _Valued<double>? volume;
  _Valued<double>? speed;
}

/// 段内的解码失败计数。
final class _Counters {
  final Map<String, int> dropped = <String, int>{};
  final Map<String, int> moved = <String, int>{};

  void drop(String family) => dropped[family] = (dropped[family] ?? 0) + 1;
  void move(String table) => moved[table] = (moved[table] ?? 0) + 1;
}

/// `f5b/state` 的段体。
Future<void> runF5bState(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  final _Counters counters = _Counters();
  final String keyFilter = <String>[
    for (final F5bStateFamily f in kF5bStateFamilies)
      "substr(key, 1, ${f.prefix.length}) = '${_sqlEscape(f.prefix)}'",
  ].join(' OR ');

  // `preferences` 一律经库的偏好入口读删（`fushi_preferences_via_prefs_core`）：段跑在
  // 开库迁移里、偏好缓存还没装载，入口照样是对表的直读 / 直删，并把删掉的行登记进本段
  // 事务的提交报告，不另开一条绕过入口的 SQL。
  final int? activeProfile = await _activeProfileId(db);
  final _Source live = _Source(null);
  for (final F5bStateFamily f in kF5bStateFamilies) {
    for (final PreferenceRow row in await db.getPrefRowsByPrefix(f.prefix)) {
      live.values[row.key] = row.value;
      live.stamps[row.key] = row.updatedAt < 0 ? 0 : row.updatedAt;
    }
  }
  final Map<int, _Source> snapshots = <int, _Source>{};
  for (final QueryRow row
      in await db
          .customSelect(
            'SELECT profile_id, key, value FROM profile_settings '
            "WHERE category = 'pref' AND ($keyFilter) ORDER BY profile_id, id",
          )
          .get()) {
    final int profileId = row.read<int>('profile_id');
    if (profileId == activeProfile) continue;
    snapshots.putIfAbsent(profileId, () => _Source(profileId)).values[row
        .read<String>('key')] = row.read<String>(
      'value',
    );
  }
  // 活值在前，其余 Profile 按 id 升序（补缺的候选顺序）。
  final List<_Source> sources = <_Source>[
    live,
    for (final int id in snapshots.keys.toList()..sort()) snapshots[id]!,
  ];

  final Set<int> collectionIds = <int>{
    for (final QueryRow row
        in await db.customSelect('SELECT id FROM media_collections').get())
      row.read<int>('id'),
  };

  // 每个来源各自解析，之后按「活值优先、其余补缺」合并。
  final List<Map<String, _VideoDraft>> videoBySource =
      <Map<String, _VideoDraft>>[];
  final List<Map<int, _CollectionDraft>> collectionBySource =
      <Map<int, _CollectionDraft>>[];
  final List<Map<(String, String), _Valued<String>>> coverageBySource =
      <Map<(String, String), _Valued<String>>>[];
  final List<Map<String, _Valued<_TtsPoint>>> ttsBySource =
      <Map<String, _Valued<_TtsPoint>>>[];
  final List<_AiringRow?> airingBySource = <_AiringRow?>[];
  final List<Map<String, int>> updatesBySource = <Map<String, int>>[];
  final List<Map<String, _Valued<String>>> spreadBySource =
      <Map<String, _Valued<String>>>[];
  final List<Map<String, _Valued<String>>> captureBySource =
      <Map<String, _Valued<String>>>[];
  final List<Map<String, _Valued<String>>> surfaceBySource =
      <Map<String, _Valued<String>>>[];
  final List<Map<String, List<_LegacyBookmark>>> bookmarksBySource =
      <Map<String, List<_LegacyBookmark>>>[];

  for (final _Source source in sources) {
    final _Parsed parsed = _parseSource(source, collectionIds, counters);
    videoBySource.add(parsed.videos);
    collectionBySource.add(parsed.collections);
    coverageBySource.add(parsed.coverage);
    ttsBySource.add(parsed.tts);
    airingBySource.add(parsed.airing);
    updatesBySource.add(parsed.updates);
    spreadBySource.add(parsed.spread);
    captureBySource.add(parsed.capture);
    surfaceBySource.add(parsed.surface);
    bookmarksBySource.add(parsed.bookmarks);
  }

  // 新表的行级时刻（`updated_at` / `analyzed_at`）一律取自旧数据：带字段戳的表取各字段戳
  // 的最大值，整行一个值的表取旧键的 `preferences.updated_at`（快照来的记 0）。不拿迁移
  // 时刻冒充修改时刻：v183 的段要逐字节确定（重入、并发升级与一次跑完的整库导出相同，
  // 只有账本的 `completed_at` 是诊断用的易变列）。
  int latest(Iterable<int?> stamps) {
    int out = 0;
    for (final int? at in stamps) {
      if (at != null && at > out) out = at;
    }
    return out;
  }

  // ── video_playback_settings ──
  final Set<String> videoUids = <String>{
    for (final Map<String, _VideoDraft> m in videoBySource) ...m.keys,
  };
  for (final String uid in videoUids) {
    final List<_VideoDraft> drafts = <_VideoDraft>[
      for (final Map<String, _VideoDraft> m in videoBySource)
        if (m[uid] case final _VideoDraft d) d,
    ];
    final _VideoDraft? liveDraft = videoBySource.first[uid];
    _Stamped<T>? stamped<T>(_Stamped<T>? Function(_VideoDraft d) of) {
      final _Stamped<T>? own = liveDraft == null ? null : of(liveDraft);
      if (own != null) return own;
      _Stamped<T>? best;
      for (final _VideoDraft d in drafts) {
        final _Stamped<T>? s = of(d);
        if (s != null && (best == null || s.at > best.at)) best = s;
      }
      return best;
    }

    T? plain<T>(T? Function(_VideoDraft d) of) {
      for (final _VideoDraft d in drafts) {
        final T? v = of(d);
        if (v != null) return v;
      }
      return null;
    }

    final _Stamped<int>? delay = stamped((d) => d.delay);
    final _Stamped<String>? audio = stamped((d) => d.audioTrack);
    final _Stamped<String>? secondary = stamped((d) => d.secondarySubtitle);
    final _Stamped<int>? secondaryDelay = stamped((d) => d.secondaryDelay);
    final _Valued<double>? volume = plain((d) => d.volume);
    final _Valued<double>? speed = plain((d) => d.speed);
    final _Valued<String>? orientation = plain((d) => d.orientation);
    final _Valued<int>? danmaku = plain((d) => d.danmaku);
    final VideoPlaybackSettingsCompanion settings =
        VideoPlaybackSettingsCompanion.insert(
          videoUid: uid,
          delayMs: Value<int?>(delay?.value),
          delayAt: Value<int>(delay?.at ?? 0),
          audioTrackId: Value<String?>(audio?.value),
          audioTrackAt: Value<int>(audio?.at ?? 0),
          secondarySubtitleAt: Value<int>(secondary?.at ?? 0),
          secondaryDelayMs: Value<int?>(secondaryDelay?.value),
          secondaryDelayAt: Value<int>(secondaryDelay?.at ?? 0),
          volume: Value<double?>(volume?.value),
          volumeAt: Value<int>(volume?.at ?? 0),
          speed: Value<double?>(speed?.value),
          speedAt: Value<int>(speed?.at ?? 0),
          orientation: Value<String?>(orientation?.value),
          orientationAt: Value<int>(orientation?.at ?? 0),
          danmakuEpisodeId: Value<int?>(danmaku?.value),
          danmakuEpisodeAt: Value<int>(danmaku?.at ?? 0),
          updatedAt: latest(<int?>[
            delay?.at,
            audio?.at,
            secondary?.at,
            secondaryDelay?.at,
            volume?.at,
            speed?.at,
            orientation?.at,
            danmaku?.at,
          ]),
        );
    // 副字幕是 v182 的本机文本形态（绝对路径 / `embedded:<n>` / `off:`）：按库内文本原样
    // 落列（不经列转换器——转换器只收库内模型），紧随其后的 `d2/video_playback_settings`
    // 段按清单形态把路径换成逻辑路径（本段排在 d2 前就是为此，见 segments.dart）。
    await db
        .into(db.videoPlaybackSettings)
        .insert(
          RawValuesInsertable<VideoPlaybackSettingsRow>(
            <String, Expression<Object>>{
              ...settings.toColumns(false),
              db.videoPlaybackSettings.secondarySubtitle.name: Variable<String>(
                secondary?.value,
              ),
            },
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('video_playback_settings');
  }

  // ── video_collection_playback_settings ──
  final Set<int> collections = <int>{
    for (final Map<int, _CollectionDraft> m in collectionBySource) ...m.keys,
  };
  for (final int id in collections) {
    _Valued<double>? pick(_Valued<double>? Function(_CollectionDraft d) of) {
      for (final Map<int, _CollectionDraft> m in collectionBySource) {
        final _CollectionDraft? d = m[id];
        final _Valued<double>? v = d == null ? null : of(d);
        if (v != null) return v;
      }
      return null;
    }

    final _Valued<double>? volume = pick((d) => d.volume);
    final _Valued<double>? speed = pick((d) => d.speed);

    await db
        .into(db.videoCollectionPlaybackSettings)
        .insert(
          VideoCollectionPlaybackSettingsCompanion.insert(
            collectionId: Value<int>(id),
            volume: Value<double?>(volume?.value),
            volumeAt: Value<int>(volume?.at ?? 0),
            speed: Value<double?>(speed?.value),
            speedAt: Value<int>(speed?.at ?? 0),
            updatedAt: latest(<int?>[volume?.at, speed?.at]),
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('video_collection_playback_settings');
  }

  // ── 键值形态的表：活值优先，其余按来源顺序补缺 ──
  Map<K, V> firstWins<K, V>(List<Map<K, V>> bySource) {
    final Map<K, V> out = <K, V>{};
    for (final Map<K, V> m in bySource) {
      m.forEach((K k, V v) => out.putIfAbsent(k, () => v));
    }
    return out;
  }

  for (final MapEntry<(String, String), _Valued<String>> e in firstWins(
    coverageBySource,
  ).entries) {
    await db
        .into(db.mediaPlayCoverage)
        .insert(
          MediaPlayCoverageCompanion.insert(
            mediaType: e.key.$1,
            mediaUid: e.key.$2,
            coverageJson: e.value.value,
            // 修改时刻沿用旧键的（设置同步的 LWW 戳）；快照来的没有时刻，记 0。
            updatedAt: e.value.at,
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('media_play_coverage');
  }
  for (final MapEntry<String, _Valued<_TtsPoint>> e in firstWins(
    ttsBySource,
  ).entries) {
    final _TtsPoint point = e.value.value;
    await db
        .into(db.ttsResumePoints)
        .insert(
          TtsResumePointsCompanion.insert(
            bookKey: e.key,
            section: point.section,
            matchStart: point.matchStart,
            offsetMs: point.offsetMs,
            audioKey: point.audioKey,
            updatedAt: e.value.at,
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('tts_resume_points');
  }
  // 放送日历缓存只留一份：活值，没有就取最先找到的快照。
  final _AiringRow? airing = airingBySource.firstWhere(
    (_AiringRow? r) => r != null,
    orElse: () => null,
  );
  if (airing != null) {
    await db
        .into(db.airingCalendarCache)
        .insert(
          AiringCalendarCacheCompanion.insert(
            signature: airing.signature,
            fetchedAt: airing.fetchedAt,
            episodesJson: airing.episodesJson,
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('airing_calendar_cache');
  }
  for (final MapEntry<String, int> e in firstWins(updatesBySource).entries) {
    await db
        .into(db.updateFeedChecks)
        .insert(
          UpdateFeedChecksCompanion.insert(
            feedKind: e.key,
            lastCheckedAt: e.value,
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('update_feed_checks');
  }
  for (final MapEntry<String, _Valued<String>> e in firstWins(
    spreadBySource,
  ).entries) {
    await db
        .into(db.epubSpreadCache)
        .insert(
          EpubSpreadCacheCompanion.insert(
            bookId: e.key,
            matchesJson: e.value.value,
            analyzedAt: e.value.at,
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('epub_spread_cache');
  }
  for (final MapEntry<String, _Valued<String>> e in firstWins(
    captureBySource,
  ).entries) {
    await db
        .into(db.galgameCaptureMemories)
        .insert(
          GalgameCaptureMemoriesCompanion.insert(
            exeKey: e.key,
            memoryJson: e.value.value,
            updatedAt: e.value.at,
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('galgame_capture_memories');
  }
  for (final MapEntry<String, _Valued<String>> e in firstWins(
    surfaceBySource,
  ).entries) {
    await db
        .into(db.galgameLookupSurfaces)
        .insert(
          GalgameLookupSurfacesCompanion.insert(
            exeKey: e.key,
            profileJson: e.value.value,
            updatedAt: e.value.at,
          ),
          mode: InsertMode.insertOrReplace,
        );
    counters.move('galgame_lookup_surfaces');
  }
  await _mergeLegacyBookmarks(db, firstWins(bookmarksBySource), counters);

  // ── video_books 的四列并进 video_playback_settings，然后删列（§10.1 第 6 条口径：
  // 不留第二份真相）──
  ctx.detail['video_books_merged'] = await _mergeVideoBookColumns(db);
  ctx.checkpoint('video-books-merged');

  ctx.checkpoint('before-delete-keys');
  final List<String> liveKeys = live.values.keys.toList(growable: false);
  for (int i = 0; i < liveKeys.length; i += _kDeleteChunk) {
    await db.deletePrefs(
      liveKeys.sublist(i, (i + _kDeleteChunk).clamp(0, liveKeys.length)),
    );
  }
  await db.customStatement(
    "DELETE FROM profile_settings WHERE category = 'pref' AND ($keyFilter)",
  );

  ctx.detail['moved'] = counters.moved;
  if (counters.dropped.isNotEmpty) ctx.detail['dropped'] = counters.dropped;
}

/// 遗留 `bookmarks_<旧 bookKey>` 并进 `bookmarks`（v82 起按 `epub_books.uid` 记）。
///
/// - 旧 bookKey 经 `epub_books.book_key` 找 uid（v182 惰性迁移的调用方传的就是这一对：
///   阅读器 / PDF / 书架控制口都拿 `epub_books` 行的 `bookKey` 与 `uid`）；书已不在库里的
///   键，v182 永远不会再打开它的书签，计入 `dropped` 照删。
/// - 已有的书签不覆盖：与表里同一本书「章节 + 位置 + 创建时刻」都相同的一条视为同一条
///   跳过，其余补进去。v182 惰性迁移在表里已有任何书签时整份丢掉遗留书签，这里改成逐条
///   去重合并，不丢用户的书签。
Future<void> _mergeLegacyBookmarks(
  FushiDatabase db,
  Map<String, List<_LegacyBookmark>> byBookKey,
  _Counters counters,
) async {
  for (final MapEntry<String, List<_LegacyBookmark>> e in byBookKey.entries) {
    final QueryRow? book = await db
        .customSelect(
          'SELECT uid FROM epub_books WHERE book_key = ?',
          variables: <Variable<Object>>[Variable<String>(e.key)],
        )
        .getSingleOrNull();
    if (book == null) {
      counters.drop(kLegacyBookmarksPrefKeyPrefix);
      continue;
    }
    final String uid = book.read<String>('uid');
    final Set<(int, int, int)> existing = <(int, int, int)>{
      for (final QueryRow r
          in await db
              .customSelect(
                'SELECT section_index, norm_char_offset, created_at '
                'FROM bookmarks WHERE book_uid = ?',
                variables: <Variable<Object>>[Variable<String>(uid)],
              )
              .get())
        (
          r.read<int>('section_index'),
          r.read<int>('norm_char_offset'),
          r.read<int>('created_at'),
        ),
    };
    for (final _LegacyBookmark b in e.value) {
      if (!existing.add((b.sectionIndex, b.normCharOffset, b.createdAtMs))) {
        continue;
      }
      await db
          .into(db.bookmarks)
          .insert(
            BookmarksCompanion.insert(
              bookUid: uid,
              sectionIndex: b.sectionIndex,
              normCharOffset: b.normCharOffset,
              label: b.label,
              createdAt: b.createdAtMs,
              bookTitle: Value<String?>(b.bookTitle),
              pageInChapter: Value<int?>(b.pageInChapter),
              totalPagesInChapter: Value<int?>(b.totalPagesInChapter),
              charOffset: Value<int>(b.charOffset),
              chapterKey: Value<String?>(b.chapterKey),
            ),
          );
      counters.move('bookmarks');
    }
  }
}

String _sqlEscape(String s) => s.replaceAll("'", "''");

/// v182 `video_books` 上与 `video_playback_settings` 重复的四列（列名 → 表里的值列 / 戳列）。
/// 段把行值并进表后删掉它们；新装库从来没有这四列。
const List<(String, String, String)> kF5bDroppedVideoBookColumns =
    <(String, String, String)>[
      ('delay_ms', 'delay_ms', 'delay_at'),
      ('audio_track_id', 'audio_track_id', 'audio_track_at'),
      (
        'secondary_subtitle_source',
        'secondary_subtitle',
        'secondary_subtitle_at',
      ),
      ('secondary_delay_ms', 'secondary_delay_ms', 'secondary_delay_at'),
    ];

/// 四列里有系列（合集）级同名设置的三列 → `media_collections` 上的系列列。副字幕源没有
/// 系列级。
const Map<String, String> _kF5bSeriesColumnOf = <String, String>{
  'delay_ms': 'subtitle_delay_ms',
  'audio_track_id': 'audio_track_id',
  'secondary_delay_ms': 'secondary_subtitle_delay_ms',
};

/// 把 `video_books` 四列的行值并进 `video_playback_settings`，再删列；返回动到的表行数。
///
/// 口径：逐字段取 v182 **对外生效**的那一份（本机播放、互联 host 的清单 /
/// `GET /playback`、设置同步的 state 段），让 v183 唯一读口
/// `VideoPlaybackSettingsStore.resolve`（「系列 ?? 表值」作无戳基底，再与表里带戳的值
/// 「严格较新者胜」）算出与 v182 同一组值：
///
/// * 这条视频的主合集（`media_collection_items` 里最小的 `collection_id`，与
///   `getPrimaryCollectionIdByEntry` 同口径）在该字段的系列列非空、**且**偏好带戳（表里的
///   `_at` > 0）：取偏好里的值。v182 的系列写入（`updateCollectionSubtitleDelayMs` /
///   `updateCollectionAudioTrackId` / `updateCollectionSecondarySubtitleDelayMs`）只改系列列，
///   并把（系列值, 当时时刻）镜像进每个成员的 `video_remote_*_` 键对，成员行上还是旧的逐集
///   值；v182 本机播放读系列值，host 的 `getVideoPlayback` 让带戳偏好压过「系列 ?? 行」基底，
///   设置同步传的也是偏好——三处都是这份镜像值。取行值会把（旧逐集值, T）当成较新的一份
///   下发，远端丢调轴 / 音轨，且与从偏好迁来（系列值, T）的其它设备同戳不同值、永远收敛
///   不到一起；也打破 v183 系列写入保证的「成员表值 = 系列值」。
/// * 其余情况取行值（行上的 NULL——自动音轨 / 副字幕调轴跟随主字幕 / 没有副字幕——照搬）。
///   这时 v182 本机播放读的就是行值（没有系列值，或偏好无戳、基底即「系列 ?? 行」）；偏好
///   侧有几条路径不跟着改（换数据根的 `_rebaseVideoBooks`、文件搬移 / 整理的
///   `remapVideoBookPaths` 改写副字幕路径；切 Profile 换回别的偏好快照而行不变），偏好里留下
///   的是本机早已不用的旧值，让它胜出就等于把行里的正确值丢进 DROP COLUMN。
///
/// 戳一律沿用表里的（偏好键对的 `_at_` 戳，没有就是 0）：取偏好值时它就是那次写入的戳；
/// 取行值且与偏好不同时，说明行在偏好之后被本机改写过，戳照样保留（不清零，也不拿迁移
/// 时刻冒充修改时刻），设置同步按字段 LWW 与对端比较时不会因为迁移凭空变新或变旧。
/// 主字幕调轴的行列缺省 0，并进表时 0 记为 NULL（读口 `?? 0`，同义）。
Future<int> _mergeVideoBookColumns(FushiDatabase db) async {
  final Set<String> columns = <String>{
    for (final QueryRow row
        in await db
            .customSelect("SELECT name FROM pragma_table_info('video_books')")
            .get())
      row.read<String>('name'),
  };
  final List<(String, String, String)> present = <(String, String, String)>[
    for (final (String, String, String) c in kF5bDroppedVideoBookColumns)
      if (columns.contains(c.$1)) c,
  ];
  if (present.isEmpty) return 0;
  String rowValue(String column) =>
      column == 'delay_ms' ? 'NULLIF(v.delay_ms, 0)' : 'v.$column';

  String fromRow(String column) =>
      '(SELECT ${rowValue(column)} FROM video_books v '
      'WHERE v.book_uid = video_playback_settings.video_uid)';
  // 主合集的系列列（与 getPrimaryCollectionIdByEntry 同口径：最小 collection_id）。
  String seriesOf(String seriesColumn) =>
      '(SELECT c.$seriesColumn FROM media_collections c WHERE c.id = '
      '(SELECT MIN(i.collection_id) FROM media_collection_items i '
      "WHERE i.media_type = '${MediaKind.video.dbValue}' "
      'AND i.entry_key = video_playback_settings.video_uid))';
  String assignment(String column, String value, String at) {
    final String? series = _kF5bSeriesColumnOf[column];
    if (series == null) return '$value = ${fromRow(column)}';
    return '$value = CASE WHEN $at > 0 AND ${seriesOf(series)} IS NOT NULL '
        'THEN $value ELSE ${fromRow(column)} END';
  }

  // 已有表行：逐字段取 v182 对外生效的值（见上），戳列与 `updated_at`（= 各字段戳的最大
  // 值）都不动——戳没变，行级时刻也不变，不拿迁移时刻冒充修改时刻。
  final int updated = await db.customUpdate(
    'UPDATE video_playback_settings SET '
    '${<String>[for (final (String col, String value, String at) in present) assignment(col, value, at)].join(', ')} '
    'WHERE video_uid IN (SELECT book_uid FROM video_books)',
  );
  // 还没有表行、但行上设过值的视频：建行（戳全 0，行级时刻同样记 0）。
  final int inserted = await db.customUpdate(
    'INSERT INTO video_playback_settings (video_uid, '
    '${<String>[for (final (_, String value, _) in present) value].join(', ')}, updated_at) '
    'SELECT v.book_uid, '
    '${<String>[for (final (String col, _, _) in present) rowValue(col)].join(', ')}, 0 '
    'FROM video_books v WHERE v.book_uid NOT IN '
    '(SELECT video_uid FROM video_playback_settings) AND ('
    '${<String>[for (final (String col, _, _) in present) '${rowValue(col)} IS NOT NULL'].join(' OR ')})',
  );
  for (final (String col, _, _) in present) {
    await db.customStatement('ALTER TABLE video_books DROP COLUMN $col');
  }
  return updated + inserted;
}

/// 一次删多少个键：`deletePrefs` 按键 `IN (...)`，分块让绑定参数数与库大小无关。
const int _kDeleteChunk = 500;

Future<int?> _activeProfileId(FushiDatabase db) async {
  final String? raw = await db.getPref('active_profile_id');
  return raw == null ? null : _asInt(raw);
}

/// 解码一条偏好值（带 `PrefCodec` 标签或裸串）。
Object? _decode(String raw) => PrefCodec.decodeUntyped(raw);

int? _asInt(String raw) {
  final Object? v = _decode(raw);
  if (v is int) return v;
  if (v is double && v == v.truncateToDouble()) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

double? _asDouble(String raw) {
  final Object? v = _decode(raw);
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim());
  return null;
}

/// 字符串形态的值：带 `s:` 标签的取载荷；没带标签的整串原样（不按数字猜——音轨 id
/// `2` 这类值以前也是字符串）。
String? _asString(String raw) {
  if (raw.length >= 2 && raw[1] == ':') {
    switch (raw[0]) {
      case 's':
        return raw.substring(2);
      case 'z':
        return null;
      case 'i' || 'd' || 'b':
        return raw.substring(2);
      case 'j':
        return null;
    }
  }
  return raw;
}

/// JSON 文本（带 `s:` 标签或裸串）→ 解析结果；坏 JSON 返回 [_bad]。
Object? _json(String raw) {
  final String? text = _asString(raw);
  if (text == null || text.isEmpty) return _bad;
  try {
    return jsonDecode(text);
  } on FormatException {
    return _bad;
  }
}

const Object _bad = Object();

final class _TtsPoint {
  const _TtsPoint(this.section, this.matchStart, this.offsetMs, this.audioKey);
  final int section;
  final int matchStart;
  final int offsetMs;
  final String audioKey;
}

final class _AiringRow {
  const _AiringRow(this.signature, this.fetchedAt, this.episodesJson);
  final String signature;
  final int fetchedAt;
  final String episodesJson;
}

final class _Parsed {
  final Map<String, _VideoDraft> videos = <String, _VideoDraft>{};
  final Map<int, _CollectionDraft> collections = <int, _CollectionDraft>{};
  final Map<(String, String), _Valued<String>> coverage =
      <(String, String), _Valued<String>>{};
  final Map<String, _Valued<_TtsPoint>> tts = <String, _Valued<_TtsPoint>>{};
  _AiringRow? airing;
  final Map<String, int> updates = <String, int>{};
  final Map<String, _Valued<String>> spread = <String, _Valued<String>>{};
  final Map<String, _Valued<String>> capture = <String, _Valued<String>>{};
  final Map<String, _Valued<String>> surface = <String, _Valued<String>>{};

  /// 旧 bookKey → 那本书的遗留书签。
  final Map<String, List<_LegacyBookmark>> bookmarks =
      <String, List<_LegacyBookmark>>{};
}

/// 一条遗留书签（v182 `Bookmark.fromJson` 的字段口径）。
final class _LegacyBookmark {
  const _LegacyBookmark({
    required this.sectionIndex,
    required this.normCharOffset,
    required this.label,
    required this.createdAtMs,
    required this.bookTitle,
    required this.pageInChapter,
    required this.totalPagesInChapter,
    required this.charOffset,
    required this.chapterKey,
  });

  final int sectionIndex;
  final int normCharOffset;
  final String label;
  final int createdAtMs;
  final String? bookTitle;
  final int? pageInChapter;
  final int? totalPagesInChapter;
  final int charOffset;
  final String? chapterKey;

  /// 按 v182 `Bookmark.fromJson` 解一条；必填字段缺失或类型不对返回 null。
  static _LegacyBookmark? tryParse(Object? e) {
    if (e is! Map) return null;
    final Object? section = e['sectionIndex'];
    final Object? offset = e['normCharOffset'];
    final Object? label = e['label'];
    final Object? created = e['createdAt'];
    final DateTime? createdAt = created is String
        ? DateTime.tryParse(created)
        : null;
    if (section is! int ||
        offset is! int ||
        label is! String ||
        createdAt == null) {
      return null;
    }
    T? opt<T>(String key) => e[key] is T ? e[key] as T : null;
    return _LegacyBookmark(
      sectionIndex: section,
      normCharOffset: offset,
      label: label,
      createdAtMs: createdAt.millisecondsSinceEpoch,
      bookTitle: opt<String>('bookTitle'),
      pageInChapter: opt<int>('pageInChapter'),
      totalPagesInChapter: opt<int>('totalPagesInChapter'),
      charOffset: opt<int>('charOffset') ?? -1,
      chapterKey: opt<String>('chapterKey'),
    );
  }
}

/// 带戳字段的四族：值键前缀、戳键前缀、值解码、写进草稿。
final class _StampedFamily {
  const _StampedFamily(this.valuePrefix, this.decode, this.assign);

  final String valuePrefix;
  String get atPrefix => '${valuePrefix}at_';

  /// 解码值；返回 (ok, value)：ok=false = 坏值（丢弃并计数）；value=null = 显式清除。
  final (bool, Object?) Function(String raw) decode;

  /// 把 (值, 戳) 落进草稿（值的类型由 [decode] 保证）。
  final void Function(_VideoDraft d, Object? value, int at) assign;
}

final List<_StampedFamily> _kStampedFamilies = <_StampedFamily>[
  _StampedFamily(
    'video_remote_delay_',
    (String raw) {
      final int? v = _asInt(raw);
      return (v != null, v);
    },
    (_VideoDraft d, Object? v, int at) =>
        d.delay = _Stamped<int>(v as int?, at),
  ),
  _StampedFamily(
    'video_remote_audio_track_',
    (String raw) {
      final String? v = _asString(raw);
      return (true, (v == null || v.isEmpty) ? null : v);
    },
    (_VideoDraft d, Object? v, int at) =>
        d.audioTrack = _Stamped<String>(v as String?, at),
  ),
  _StampedFamily(
    'video_remote_secondary_subtitle_',
    (String raw) {
      final String? v = _asString(raw);
      return (true, (v == null || v.isEmpty) ? null : v);
    },
    (_VideoDraft d, Object? v, int at) =>
        d.secondarySubtitle = _Stamped<String>(v as String?, at),
  ),
  _StampedFamily(
    'video_remote_secondary_delay_',
    (String raw) {
      final String? v = _asString(raw);
      if (v == null || v.isEmpty) return (true, null);
      final int? parsed = int.tryParse(v.trim());
      return (parsed != null, parsed);
    },
    (_VideoDraft d, Object? v, int at) =>
        d.secondaryDelay = _Stamped<int>(v as int?, at),
  ),
];

_Parsed _parseSource(
  _Source source,
  Set<int> collectionIds,
  _Counters counters,
) {
  final _Parsed out = _Parsed();
  _VideoDraft video(String uid) => out.videos.putIfAbsent(uid, _VideoDraft.new);

  // 带戳四族：先收值键与戳键，再成对落草稿（有其一即「设过 / 清过」）。
  for (final _StampedFamily family in _kStampedFamilies) {
    final Map<String, String> values = <String, String>{};
    final Map<String, int> ats = <String, int>{};
    source.values.forEach((String key, String raw) {
      if (key.startsWith(family.atPrefix)) {
        final int? at = _asInt(raw);
        if (at == null) {
          counters.drop(family.atPrefix);
        } else {
          ats[key.substring(family.atPrefix.length)] = at < 0 ? 0 : at;
        }
      } else if (key.startsWith(family.valuePrefix)) {
        values[key.substring(family.valuePrefix.length)] = raw;
      }
    });
    for (final String uid in <String>{...values.keys, ...ats.keys}) {
      final String? raw = values[uid];
      Object? value;
      if (raw != null) {
        final (bool ok, Object? decoded) = family.decode(raw);
        if (!ok) {
          counters.drop(family.valuePrefix);
          if (!ats.containsKey(uid)) continue;
        } else {
          value = decoded;
        }
      }
      family.assign(video(uid), value, ats[uid] ?? 0);
    }
  }

  source.values.forEach((String key, String raw) {
    if (key.startsWith('video_volume_collection_') ||
        key.startsWith('video_speed_collection_')) {
      final bool isVolume = key.startsWith('video_volume_collection_');
      final int? id = int.tryParse(
        key.substring(
          (isVolume ? 'video_volume_collection_' : 'video_speed_collection_')
              .length,
        ),
      );
      final double? v = _asDouble(raw);
      if (id == null || !collectionIds.contains(id) || v == null) {
        counters.drop(
          isVolume ? 'video_volume_collection_' : 'video_speed_collection_',
        );
        return;
      }
      final _CollectionDraft d = out.collections.putIfAbsent(
        id,
        _CollectionDraft.new,
      );
      final _Valued<double> valued = (value: v, at: source.stampOf(key));
      if (isVolume) {
        d.volume = valued;
      } else {
        d.speed = valued;
      }
    } else if (key.startsWith('video_volume_') ||
        key.startsWith('video_speed_')) {
      final bool isVolume = key.startsWith('video_volume_');
      final String uid = key.substring(
        (isVolume ? 'video_volume_' : 'video_speed_').length,
      );
      final double? v = _asDouble(raw);
      if (uid.isEmpty || v == null) {
        counters.drop(isVolume ? 'video_volume_' : 'video_speed_');
        return;
      }
      final _Valued<double> valued = (value: v, at: source.stampOf(key));
      if (isVolume) {
        video(uid).volume = valued;
      } else {
        video(uid).speed = valued;
      }
    } else if (key.startsWith('video_orientation::')) {
      final String uid = key.substring('video_orientation::'.length);
      final String? v = _asString(raw);
      if (uid.isEmpty || (v != 'landscape' && v != 'portrait')) {
        counters.drop('video_orientation::');
        return;
      }
      video(uid).orientation = (value: v!, at: source.stampOf(key));
    } else if (key.startsWith('video_danmaku_episode/')) {
      final String uid = key.substring('video_danmaku_episode/'.length);
      final int? v = _asInt(raw);
      // v182 读取方 > 0 才算绑定；0 = 解绑。
      if (uid.isEmpty || v == null || v <= 0) {
        if (v == null) counters.drop('video_danmaku_episode/');
        return;
      }
      video(uid).danmaku = (value: v, at: source.stampOf(key));
    } else if (key.startsWith('video_watch_coverage_') ||
        key.startsWith('music_lyric_coverage_')) {
      final bool isVideo = key.startsWith('video_watch_coverage_');
      final String prefix = isVideo
          ? 'video_watch_coverage_'
          : 'music_lyric_coverage_';
      final String uid = key.substring(prefix.length);
      final Object? decoded = _json(raw);
      if (uid.isEmpty || decoded is! List) {
        counters.drop(prefix);
        return;
      }
      out.coverage[(
        isVideo ? kMediaPlayCoverageVideo : kMediaPlayCoverageMusic,
        uid,
      )] = (
        value: jsonEncode(decoded),
        at: source.stampOf(key),
      );
    } else if (key.startsWith('tts_resume_')) {
      final String bookKey = key.substring('tts_resume_'.length);
      final Object? m = _json(raw);
      if (bookKey.isEmpty ||
          m is! Map ||
          m['s'] is! int ||
          m['m'] is! int ||
          m['o'] is! int ||
          m['k'] is! String) {
        counters.drop('tts_resume_');
        return;
      }
      out.tts[bookKey] = (
        value: _TtsPoint(
          m['s']! as int,
          m['m']! as int,
          m['o']! as int,
          m['k']! as String,
        ),
        at: source.stampOf(key),
      );
    } else if (key.startsWith('airing_calendar_')) {
      final Object? m = _json(raw);
      if (key != 'airing_calendar_cache' ||
          m is! Map ||
          m['signature'] is! String ||
          m['fetchedAtMs'] is! int ||
          m['episodes'] is! List) {
        counters.drop('airing_calendar_');
        return;
      }
      out.airing = _AiringRow(
        m['signature']! as String,
        m['fetchedAtMs']! as int,
        jsonEncode(m['episodes']),
      );
    } else if (key.startsWith('updates_last_check_')) {
      final String kind = key.substring('updates_last_check_'.length);
      final int? v = _asInt(raw);
      if (kind.isEmpty || v == null) {
        counters.drop('updates_last_check_');
        return;
      }
      out.updates[kind] = v;
    } else if (key.startsWith('spread_match:')) {
      final String bookId = key.substring('spread_match:'.length);
      final Object? m = _json(raw);
      if (bookId.isEmpty || m is! Map) {
        counters.drop('spread_match:');
        return;
      }
      out.spread[bookId] = (value: jsonEncode(m), at: source.stampOf(key));
    } else if (key.startsWith('gal_capture_memory::') ||
        key.startsWith('gal_lookup_surface_v1::')) {
      final bool isCapture = key.startsWith('gal_capture_memory::');
      final String prefix = isCapture
          ? 'gal_capture_memory::'
          : 'gal_lookup_surface_v1::';
      final String exeKey = key.substring(prefix.length);
      final Object? m = _json(raw);
      if (exeKey.isEmpty || m is! Map) {
        counters.drop(prefix);
        return;
      }
      (isCapture ? out.capture : out.surface)[exeKey] = (
        value: jsonEncode(m),
        at: source.stampOf(key),
      );
    } else if (key.startsWith(kLegacyBookmarksPrefKeyPrefix)) {
      final String bookKey = key.substring(
        kLegacyBookmarksPrefKeyPrefix.length,
      );
      final Object? list = _json(raw);
      if (bookKey.isEmpty || list is! List) {
        counters.drop(kLegacyBookmarksPrefKeyPrefix);
        return;
      }
      final List<_LegacyBookmark> parsed = <_LegacyBookmark>[];
      for (final Object? e in list) {
        final _LegacyBookmark? b = _LegacyBookmark.tryParse(e);
        if (b == null) {
          counters.drop(kLegacyBookmarksPrefKeyPrefix);
        } else {
          parsed.add(b);
        }
      }
      out.bookmarks[bookKey] = parsed;
    }
  });
  return out;
}

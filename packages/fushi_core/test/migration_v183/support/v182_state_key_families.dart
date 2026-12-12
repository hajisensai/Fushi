import 'dart:convert';

import 'package:fushi_core/fushi_core.dart' show PrefCodec;

/// F5b（设计 §10.1 第 3 条）要搬出 `preferences` 的状态键族，以及每族在 v182 的真实磁盘
/// 形态：键怎么拼、值怎么编码、读取方能不能解出来。
///
/// 这份清单是种子 `tool/db_fixture/seeds/v182_release_seed.sql` F5b 段的**判据**：每族
/// 至少一行，且每一行都要能被 v182 的读取方按它自己的口径解出来——只查「有没有行」会让
/// 虚构的键名 / 值编码混进 fixture，下游 F5b 回填用例再照着假形态写。
///
/// 每族的 [V182StateKeyFamily.check] 复刻 v3.4.2 读取方的解码路径（注释里标了出处）；
/// 本包测试不能 import app / engine，所以复刻的是判定，不是调用。值的编码分两种：
/// - 经 `PreferencesRepository.setPref` / `PrefStore.setPref` 写的带 [PrefCodec] 类型标签；
/// - 经 `FushiDatabase.setPref` 直接写的是裸串（覆盖并集、跨页配对缓存），不带标签。
///
/// [V182StateKeyFamily.table] 是 P0 `batch3_tables.dart` F5b 段里取代该族的表。
final class V182StateKeyFamily {
  const V182StateKeyFamily({
    required this.prefix,
    required this.table,
    required this.check,
    this.exactKey = false,
  });

  /// 键前缀；[exactKey] 为 true 时是完整键名。
  final String prefix;

  /// 取代这一族的 v183 表。
  final String table;

  /// 整个键就是 [prefix]（`airing_calendar_cache` 这种单键）。
  final bool exactKey;

  /// 按 v182 读取方的口径判定一行：返回 null = 能解出来，否则是问题描述。
  final String? Function(String suffix, String raw, V182SeedIdentities ids)
  check;

  bool matches(String key) => exactKey ? key == prefix : key.startsWith(prefix);
}

/// 种子里各类实体的身份集合（键后缀要指向真实存在的实体时用）。
final class V182SeedIdentities {
  const V182SeedIdentities({
    required this.bookKeys,
    required this.videoUids,
    required this.collectionIds,
    required this.musicTrackUids,
    required this.galgameExePaths,
  });

  /// `epub_books.book_key`（TTS 断点、跨页配对缓存的键后缀口径）。
  final Set<String> bookKeys;

  /// `video_books.book_uid`。
  final Set<String> videoUids;

  /// `media_collections.id`。
  final Set<int> collectionIds;

  /// `music_tracks.track_uid`。
  final Set<String> musicTrackUids;

  /// `galgames.exe_path`（原样）。
  final Set<String> galgameExePaths;
}

/// 匹配 [key] 的族：取前缀最长的那一族（`video_volume_collection_` 优先于
/// `video_volume_`，`…_at_` 优先于值键）。不属于任何 F5b 族时返回 null。
V182StateKeyFamily? v182StateKeyFamilyOf(String key) {
  V182StateKeyFamily? best;
  for (final V182StateKeyFamily f in kV182StateKeyFamilies) {
    if (!f.matches(key)) continue;
    if (best == null || f.prefix.length > best.prefix.length) best = f;
  }
  return best;
}

final RegExp _tagged = RegExp(r'^[zbidsj]:', dotAll: true);

/// 带类型标签的值按 [PrefCodec] 解码；没带标签时返回 [_untagged]（v182 的仓库层写入
/// 一定带标签，裸串说明种子写错了口径）。
Object? _decodeTagged(String raw) =>
    _tagged.hasMatch(raw) ? PrefCodec.decodeUntyped(raw) : _untagged;

const Object _untagged = Object();

String? _expectTaggedInt(String raw, {bool positive = false}) {
  final Object? v = _decodeTagged(raw);
  if (identical(v, _untagged)) return '值没带 PrefCodec 标签：$raw';
  if (v is! int) return '期望 i: 整数，实际 $raw';
  if (positive && v <= 0) return '期望正整数，实际 $raw';
  return null;
}

String? _expectTaggedString(String raw, bool Function(String) valid) {
  final Object? v = _decodeTagged(raw);
  if (identical(v, _untagged)) return '值没带 PrefCodec 标签：$raw';
  if (v is! String) return '期望 s: 字符串，实际 $raw';
  return valid(v) ? null : '字符串内容不符合读取方口径：$raw';
}

String? _expectTaggedDouble(String raw) {
  final Object? v = _decodeTagged(raw);
  if (identical(v, _untagged)) return '值没带 PrefCodec 标签：$raw';
  // `PrefCodec.decode<double?>` 对 int 也会转 double；v182 的写入方只写 double。
  return v is double ? null : '期望 d: 浮点数，实际 $raw';
}

/// 带 `s:` 标签、内容是 JSON 对象的值（仓库层 setPref 写入 jsonEncode 结果）。
Map<String, Object?>? _taggedJsonObject(String raw) {
  final Object? v = _decodeTagged(raw);
  if (v is! String) return null;
  try {
    final Object? decoded = jsonDecode(v);
    return decoded is Map<String, Object?> ? decoded : null;
  } on FormatException {
    return null;
  }
}

/// `IntervalCoverage.fromJson`（fushi/lib/src/stats/interval_coverage.dart）：裸 JSON
/// 数组，每项 `[start, end]`。读取方对坏数据静默当空覆盖，所以这里要求至少一段合法区间
/// ——否则「解出来是空」与「种子写坏了」分不开。
String? _rawCoverage(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return '不是裸 JSON（FushiDatabase.setPref 不加标签）：$raw';
  }
  if (decoded is! List || decoded.isEmpty) return '期望非空区间数组：$raw';
  for (final Object? item in decoded) {
    if (item is! List ||
        item.length != 2 ||
        item[0] is! int ||
        item[1] is! int ||
        (item[0]! as int) >= (item[1]! as int)) {
      return '区间项不是 [start, end]：$raw';
    }
  }
  return null;
}

/// 远端视频身份不在库里（来自互联对端），按集键带 `#ep<n>`；本机视频要在 `video_books`。
bool _videoUidShape(String suffix, V182SeedIdentities ids) =>
    ids.videoUids.contains(suffix) || suffix.startsWith('r-');

String? _videoSuffix(String suffix, V182SeedIdentities ids) {
  final String uid = suffix.split('#ep').first;
  return _videoUidShape(uid, ids) ? null : '后缀 $suffix 不是视频身份';
}

/// `GalLookupSurfaceProfileV1.normalizeExePath`（fushi/lib/src/lookup/
/// gal_lookup_surface_profile.dart）。
String _normalizeExePath(String value) {
  String normalized = value.trim().replaceAll('/', r'\').toLowerCase();
  final bool isUnc = normalized.startsWith(r'\\');
  if (isUnc) normalized = normalized.substring(2);
  normalized = normalized.replaceAll(RegExp(r'\\+'), r'\');
  return isUnc ? r'\\' + normalized : normalized;
}

const Set<String> _kUpdateFeedKindDbValues = <String>{
  // packages/fushi_engine/lib/updates/update_feed_kind.dart（v3.4.2）
  'videoEpisode',
  'mangaChapter',
  'mangaExtension',
  'appRelease',
  'animeExtension',
};

/// 全部 F5b 状态键族（与 P0 `batch3_tables.dart` F5b 段各表注释列出的前缀一一对应）。
///
/// 复审后 F5b 还把遗留 `bookmarks_`（并进既有 `bookmarks` 表，不是 P0 新表）收进了
/// `kF5bStateFamilies`；它不在本清单里（发版种子没有这族的行，改种子要重新生成 fixture），
/// 由 `f5b_state_backfill_test.dart` 在 fixture 上补行覆盖。
final List<V182StateKeyFamily> kV182StateKeyFamilies = <V182StateKeyFamily>[
  // ── video_playback_settings ──
  // 主字幕调轴：video_fushi_page.dart `setPref(videoRemoteDelayPrefKey(uid), clamped)`（int）。
  V182StateKeyFamily(
    prefix: 'video_remote_delay_',
    table: 'video_playback_settings',
    check: (String s, String raw, V182SeedIdentities ids) =>
        _videoSuffix(s, ids) ?? _expectTaggedInt(raw),
  ),
  // 四族的 `_at_` 戳：`setPref(atKey, nowMs)`（int 毫秒）。
  for (final String family in <String>[
    'video_remote_delay_at_',
    'video_remote_audio_track_at_',
    'video_remote_secondary_subtitle_at_',
    'video_remote_secondary_delay_at_',
  ])
    V182StateKeyFamily(
      prefix: family,
      table: 'video_playback_settings',
      check: (String s, String raw, V182SeedIdentities ids) =>
          _videoSuffix(s, ids) ?? _expectTaggedInt(raw, positive: true),
    ),
  // 音轨：`_stampRemoteStringPref` 写字符串；空串 = 已清除。
  V182StateKeyFamily(
    prefix: 'video_remote_audio_track_',
    table: 'video_playback_settings',
    check: (String s, String raw, V182SeedIdentities ids) =>
        _videoSuffix(s, ids) ?? _expectTaggedString(raw, (String _) => true),
  ),
  // 副字幕源：四态编码（本地字幕路径 / `embedded:<n>` / `off:` / 空串 = 未选）。
  V182StateKeyFamily(
    prefix: 'video_remote_secondary_subtitle_',
    table: 'video_playback_settings',
    check: (String s, String raw, V182SeedIdentities ids) =>
        _videoSuffix(s, ids) ??
        _expectTaggedString(
          raw,
          (String v) =>
              v.isEmpty ||
              v == 'off:' ||
              RegExp(r'^embedded:\d+$').hasMatch(v) ||
              v.contains(r'\') ||
              v.contains('/'),
        ),
  ),
  // 副字幕调轴：`_stampRemoteStringPref(…, clamped?.toString())`——字符串形态的整数，
  // 空串 = 回到跟随主字幕。
  V182StateKeyFamily(
    prefix: 'video_remote_secondary_delay_',
    table: 'video_playback_settings',
    check: (String s, String raw, V182SeedIdentities ids) =>
        _videoSuffix(s, ids) ??
        _expectTaggedString(
          raw,
          (String v) => v.isEmpty || int.tryParse(v) != null,
        ),
  ),
  // 逐条音量 / 倍速：video_volume_pref.dart / video_speed_pref.dart（double）。
  for (final String family in <String>['video_volume_', 'video_speed_'])
    V182StateKeyFamily(
      prefix: family,
      table: 'video_playback_settings',
      check: (String s, String raw, V182SeedIdentities ids) =>
          (ids.videoUids.contains(s) ? null : '后缀 $s 不是本机视频') ??
          _expectTaggedDouble(raw),
    ),
  // 方向：preferences_repository.dart `setVideoOrientationForWork`（landscape / portrait）。
  V182StateKeyFamily(
    prefix: 'video_orientation::',
    table: 'video_playback_settings',
    check: (String s, String raw, V182SeedIdentities ids) =>
        (ids.videoUids.contains(s) ? null : '后缀 $s 不是本机视频') ??
        _expectTaggedString(
          raw,
          (String v) => v == 'landscape' || v == 'portrait',
        ),
  ),
  // 弹幕剧集：preferences_repository.dart `setVideoDanmakuEpisodeId(bookUid, int)`，
  // 读取方 `getPref(…, defaultValue: 0) as int`，> 0 才算绑定。
  V182StateKeyFamily(
    prefix: 'video_danmaku_episode/',
    table: 'video_playback_settings',
    check: (String s, String raw, V182SeedIdentities ids) =>
        (ids.videoUids.contains(s) ? null : '后缀 $s 不是本机视频') ??
        _expectTaggedInt(raw, positive: true),
  ),
  // ── video_collection_playback_settings ──
  for (final String family in <String>[
    'video_volume_collection_',
    'video_speed_collection_',
  ])
    V182StateKeyFamily(
      prefix: family,
      table: 'video_collection_playback_settings',
      check: (String s, String raw, V182SeedIdentities ids) =>
          (ids.collectionIds.contains(int.tryParse(s))
              ? null
              : '后缀 $s 不是 media_collections.id') ??
          _expectTaggedDouble(raw),
    ),
  // ── media_play_coverage ──（FushiDatabase.setPref 写裸 IntervalCoverage JSON）
  V182StateKeyFamily(
    prefix: 'video_watch_coverage_',
    table: 'media_play_coverage',
    check: (String s, String raw, V182SeedIdentities ids) =>
        _videoSuffix(s, ids) ?? _rawCoverage(raw),
  ),
  V182StateKeyFamily(
    prefix: 'music_lyric_coverage_',
    table: 'media_play_coverage',
    check: (String s, String raw, V182SeedIdentities ids) =>
        (ids.musicTrackUids.contains(s) ? null : '后缀 $s 不是曲目 uid') ??
        _rawCoverage(raw),
  ),
  // ── tts_resume_points ──：tts_voice_preset.dart `resumeKeyFor(bookKey)`，值
  // `jsonEncode(TtsResumePoint.toJson())` 经 PrefStore.setPref（s: 标签）；`fromJson` 要
  // s / m / o 为整数、k 为字符串。
  V182StateKeyFamily(
    prefix: 'tts_resume_',
    table: 'tts_resume_points',
    check: (String s, String raw, V182SeedIdentities ids) {
      if (!ids.bookKeys.contains(s)) return '后缀 $s 不是 epub_books.book_key';
      final Map<String, Object?>? m = _taggedJsonObject(raw);
      if (m == null ||
          m['s'] is! int ||
          m['m'] is! int ||
          m['o'] is! int ||
          m['k'] is! String) {
        return 'TtsResumePoint.fromJson 解不出：$raw';
      }
      return null;
    },
  ),
  // ── airing_calendar_cache ──：唯一键，值 `encodeAiringScheduleCache`（s: 标签）；
  // `decodeAiringScheduleCache` 要 fetchedAtMs 整数、signature 字符串、episodes 数组且每项
  // mediaId / episode / airingAt 为整数（不合格的项被静默跳过，这里要求全合格）。
  V182StateKeyFamily(
    prefix: 'airing_calendar_cache',
    exactKey: true,
    table: 'airing_calendar_cache',
    check: (String s, String raw, V182SeedIdentities ids) {
      final Map<String, Object?>? m = _taggedJsonObject(raw);
      if (m == null ||
          m['fetchedAtMs'] is! int ||
          m['signature'] is! String ||
          m['episodes'] is! List ||
          (m['episodes']! as List<Object?>).isEmpty) {
        return 'decodeAiringScheduleCache 解不出：$raw';
      }
      for (final Object? e in m['episodes']! as List<Object?>) {
        if (e is! Map ||
            e['mediaId'] is! int ||
            e['episode'] is! int ||
            e['airingAt'] is! int) {
          return '剧集项不合格：$e';
        }
      }
      return null;
    },
  ),
  // ── update_feed_checks ──：update_check_scheduler.dart
  // `updates_last_check_${kind.dbValue}`，值 int 毫秒。
  V182StateKeyFamily(
    prefix: 'updates_last_check_',
    table: 'update_feed_checks',
    check: (String s, String raw, V182SeedIdentities ids) =>
        (_kUpdateFeedKindDbValues.contains(s)
            ? null
            : '后缀 $s 不是 UpdateFeedKind.dbValue') ??
        _expectTaggedInt(raw, positive: true),
  ),
  // ── epub_spread_cache ──：epub_spread_analyzer.dart `saveCache` 经 FushiDatabase.setPref
  // 写裸 JSON `{"<章>": bool}`；`loadCached` 直接 jsonDecode，带标签就解不出。
  V182StateKeyFamily(
    prefix: 'spread_match:',
    table: 'epub_spread_cache',
    check: (String s, String raw, V182SeedIdentities ids) {
      if (!ids.bookKeys.contains(s)) return '后缀 $s 不是 epub_books.book_key';
      final Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        return '不是裸 JSON：$raw';
      }
      if (decoded is! Map<String, Object?> || decoded.isEmpty) {
        return '期望非空对象：$raw';
      }
      for (final MapEntry<String, Object?> e in decoded.entries) {
        if (int.tryParse(e.key) == null || e.value is! bool) {
          return '项不是 {章序号: bool}：$raw';
        }
      }
      return null;
    },
  ),
  // ── galgame_capture_memories ──：gal_hook_session_controller.dart
  // `_captureMemoryKeyForGame` = exe 路径 trim + toLowerCase；值 `GalCaptureMemory.toJson()`
  // 经仓库层 setPref（s: 标签），`fromJson` 要 excludedTracks 是字符串数组。
  V182StateKeyFamily(
    prefix: 'gal_capture_memory::',
    table: 'galgame_capture_memories',
    check: (String s, String raw, V182SeedIdentities ids) {
      final bool knownExe = ids.galgameExePaths.any(
        (String exe) => exe.trim().toLowerCase() == s,
      );
      if (!knownExe) return '后缀 $s 不是某个游戏 exe 路径的小写形态';
      final Map<String, Object?>? m = _taggedJsonObject(raw);
      final Object? excluded = m?['excludedTracks'];
      if (m == null ||
          excluded is! List ||
          excluded.any((Object? e) => e is! String)) {
        return 'GalCaptureMemory.fromJson 解不出：$raw';
      }
      return null;
    },
  ),
  // ── galgame_lookup_surfaces ──：gal_lookup_surface_profile.dart
  // `preferenceKeyForExePath` = 前缀 + normalizeExePath；值 `toJson()` 经仓库层 setPref；
  // `tryFromJson` 要求键集合恰好六个、schemaVersion = 1、mode 合法、sha256 为 64 位小写十六进制。
  V182StateKeyFamily(
    prefix: 'gal_lookup_surface_v1::',
    table: 'galgame_lookup_surfaces',
    check: (String s, String raw, V182SeedIdentities ids) {
      final bool knownExe = ids.galgameExePaths.any(
        (String exe) => _normalizeExePath(exe) == s,
      );
      if (!knownExe) return '后缀 $s 不是某个游戏 exe 的规范路径';
      final Map<String, Object?>? m = _taggedJsonObject(raw);
      if (m == null) return '不是 s: 标签的 JSON 对象：$raw';
      const Set<String> keys = <String>{
        'schemaVersion',
        'exePath',
        'exeSha256',
        'mode',
        'unsafeLeftClickAccepted',
        'variants',
      };
      if (m.keys.toSet().length != keys.length ||
          !m.keys.every(keys.contains)) {
        return '键集合不是 tryFromJson 要的六个：${m.keys}';
      }
      if (m['schemaVersion'] != 1 ||
          m['exePath'] is! String ||
          _normalizeExePath(m['exePath']! as String) != s ||
          m['exeSha256'] is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(m['exeSha256']! as String) ||
          !const <String>{
            'auto',
            'nativeOnly',
            'attachedOnly',
            'off',
          }.contains(m['mode']) ||
          m['unsafeLeftClickAccepted'] is! bool ||
          m['variants'] is! List) {
        return 'GalLookupSurfaceProfileV1.tryFromJson 解不出：$raw';
      }
      return null;
    },
  ),
];

/// 设计 §3.5「本批不搬」清单里的键族写法（§10.1 第 3 条拍板改成本批全部搬表，即 F5b 的
/// 范围），原样照抄，含通配项 `gal_*`（这里写成前缀 `gal_`）。每一项落到哪些 v182 具体
/// 键族见 [kF5bDesignScopeV182Families]；展开出来的键族要么在 [kV182StateKeyFamilies]（搬），
/// 要么在 [kV182F5bRetainedFamilies] 写明理由，否则 `f5b_scope_test.dart` 红。
const List<String> kF5bDesignScopePrefixes = <String>[
  'video_remote_delay_',
  'video_remote_audio_track_',
  'video_remote_secondary_',
  'video_volume_',
  'video_speed_',
  'tts_resume_',
  'airing_calendar_',
  'updates_last_check_',
  'video_danmaku_episode/',
  'music_lyric_coverage_',
  'spread_match:',
  'gal_',
];

/// [kF5bDesignScopePrefixes] 每一项展开成的 v182 具体键族（冻结的发版事实，出处是 v3.4.2
/// 源码里写这些键的位置）：设计范围的每一项都必须落到这里列出的具体键族上，每个具体键族
/// 又必须在 [kV182StateKeyFamilies]（搬）或 [kV182F5bRetainedFamilies]（不搬）里。
///
/// 只按「判据里有没有以该项开头的族」查不够：`video_volume_collection_` 也以
/// `video_volume_` 开头，删掉逐条的 `video_volume_` 族照样满足。所以这里逐项列全。
///
/// 这份展开不从 [kV182KnownPreferenceKeyPrefixes] 推：v182 把 `video_volume_<bookUid>`、
/// `video_speed_<bookUid>`、`airing_calendar_cache`、`spread_match:<bookId>` 当裸键 / 精确键
/// 写，从没登记成前缀族。`gal_` 只展开 v182 的动态键族；`gal_hook_*` / `gal_mining_*` 等
/// 精确键是 `PrefKey` 登记的固定设置键，不在 §3.5「状态键族」清单的范围里。
const Map<String, List<String>>
kF5bDesignScopeV182Families = <String, List<String>>{
  // video_fushi_page.dart `videoRemoteDelayPrefKey` / 对应 `_at_` 戳。
  'video_remote_delay_': <String>[
    'video_remote_delay_',
    'video_remote_delay_at_',
  ],
  // video_fushi_page.dart `_stampRemoteStringPref`（音轨）与 `_at_` 戳。
  'video_remote_audio_track_': <String>[
    'video_remote_audio_track_',
    'video_remote_audio_track_at_',
  ],
  // 副字幕轨与副字幕调轴，各带 `_at_` 戳。
  'video_remote_secondary_': <String>[
    'video_remote_secondary_subtitle_',
    'video_remote_secondary_subtitle_at_',
    'video_remote_secondary_delay_',
    'video_remote_secondary_delay_at_',
  ],
  // video_volume_pref.dart：`videoVolumePrefKey` / `videoSeriesVolumePrefKey`。
  'video_volume_': <String>['video_volume_', 'video_volume_collection_'],
  // video_speed_pref.dart：`videoSpeedPrefKey` / 系列键。
  'video_speed_': <String>['video_speed_', 'video_speed_collection_'],
  // tts_voice_preset.dart `resumeKeyFor`。
  'tts_resume_': <String>['tts_resume_'],
  // airing_calendar_cache.dart `kAiringCalendarCachePrefKey`（唯一键）。
  'airing_calendar_': <String>['airing_calendar_cache'],
  // update_check_scheduler.dart。
  'updates_last_check_': <String>['updates_last_check_'],
  'video_danmaku_episode/': <String>['video_danmaku_episode/'],
  'music_lyric_coverage_': <String>['music_lyric_coverage_'],
  // epub_spread_analyzer.dart `_cacheKey`。
  'spread_match:': <String>['spread_match:'],
  // gal_hook_text_overlay_controller.dart（捕获记忆）、gal_lookup_surface_profile.dart、
  // 游戏详情页的单游戏制卡覆盖层。
  'gal_': <String>[
    'gal_capture_memory::',
    'gal_lookup_surface_v1::',
    'gal_mining_overrides::',
  ],
};

/// 落在 [kF5bDesignScopePrefixes] 范围里、但 F5b **不搬**的 v182 键族 → 理由（带出处）。
///
/// §3.5 那份清单的标题是「留在偏好表按 `state` 不抬版本号的键族」，范围只含状态键；
/// 通配项 `gal_*` 展开后的设置键族不属于它。
const Map<String, String> kV182F5bRetainedFamilies = <String, String>{
  'gal_mining_overrides::':
      '设置，不是状态：单游戏制卡设置覆盖层（GalGameMiningOverrides JSON，后缀 = '
      'galgames.id），用户在游戏详情页手改、随 Profile 走；登记为 '
      '`PrefKind.setting` / `PrefPolicy.profile`（fushi/lib/src/prefs/app_pref_keys.dart '
      '的 `gal_mining_overrides::` 族声明）。留在偏好表。',
};

/// v3.4.2（schema 182）`fushi/lib/src/models/preference_keys.dart` 的
/// `kKnownPreferenceKeyPrefixes` 全集（常量已展开）。冻结的发版数据：v182 **登记过**的
/// 动态键族前缀；不随当前代码改。
///
/// 它不是 v182 动态键的全集：`video_volume_` / `video_speed_`（含 `_collection_` 变体）、
/// `airing_calendar_cache`、`spread_match:` 等是 v182 直接写的裸键 / 精确键，从没登记。
/// F5b 范围的落点以 [kF5bDesignScopeV182Families] 为准；这份登记全集只用来反查「登记过、
/// 落在设计范围里、却没进展开」的键族。
const List<String> kV182KnownPreferenceKeyPrefixes = <String>[
  'audiobook_delay_',
  'audiobook_delay_at_',
  'audiobook_follow_',
  'audiobook_health_overlay_',
  'audiobook_image_pause_',
  'audiobook_pos_',
  'audiobook_pos_at_',
  'audiobook_speed_',
  'audiobook_volume_',
  'current_source/',
  'gal_capture_memory::',
  'gal_lookup_surface_v1::',
  'gal_mining_overrides::',
  'media_source_secret_',
  'media_source_scan_index_',
  'music_lyric_coverage_',
  'section_tab_order::',
  'library_manual_order::',
  'srs_day_rollover_pending::',
  'srs_day_rollover_seen::',
  'mining_tts_fallback_voice::',
  'page_backdrop_image_landscape::',
  'page_backdrop_image_portrait::',
  'page_backdrop_module_images::',
  'page_backdrop_seed_cache::',
  'music_scan_parser_revision::',
  'src:',
  'sync_online_library_peer:',
  'sync_remote_account__',
  'updates_last_check_',
  'tts_resume_',
  'video_danmaku_episode/',
  'video_orientation::',
  'video_remote_audio_track_',
  'video_remote_audio_track_at_',
  'video_remote_completed_',
  'video_remote_completed_at_',
  'video_remote_delay_',
  'video_remote_delay_at_',
  'video_remote_position_',
  'video_remote_position_at_',
  'video_remote_secondary_delay_',
  'video_remote_secondary_delay_at_',
  'video_remote_secondary_subtitle_',
  'video_remote_secondary_subtitle_at_',
];

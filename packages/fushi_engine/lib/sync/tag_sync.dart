import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/sync/collection_book_identity_index.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';

/// 互联标签同步（小说 / 漫画 / 字幕书 / 视频 / 合集 / 游戏六类宿主一条通道）。
///
/// 此前互联只在「下载远端书 / 视频的那一刻」按书 / 视频清单搬一次标签：下载之后
/// 任何一端再加 / 删 / 改名都不会到达对端，字幕书、合集（只增不删）、游戏标签则
/// 从来不跨端。这里把全部宿主的标签时钟收成一份清单，走与合集清单同形的读-合并-写：
///
/// client：GET host 清单 → [applyTagManifest] 并入本机 → 本机清单未被 host 覆盖
/// （[tagManifestCovers]）才 POST → host 同样 [applyTagManifest] 并入自己 DB。
///
/// 合并语义是既有的 LWW-element-set（`FushiDatabase.mergeRemoteTagClocks`）：逐宿主
/// 逐标签名 max(加入戳) > max(移除戳) ⇒ 在，否则不在（相等移除胜）。按名合并、与
/// 应用顺序无关，重放幂等，无需基线。
///
/// 宿主跨端身份（清单里的 `key`）：
/// - epub：wire bookKey（[CollectionBookIdentityIndex]，与合集清单同一换算）；
/// - srt：`SrtBooks.uid`；video：`VideoBooks.bookUid`（本就跨端稳定）；
/// - collection：`<collectionType>:<name>`（合集自然键，与合集清单对齐）；
/// - game：游戏跨端身份 + 别名（`GameIdentityIndex`）。
///
/// 只发布本机**存在**的宿主，只应用能解析到本机宿主的条目：本机没有的书 / 视频 /
/// 游戏不落孤儿映射，等它到了本机后下一轮自然补上。
///
/// 条目上可选的 `privacy`（`{"set": 毫秒, "cleared": 毫秒}`，v122 起）搭载作品级私密
/// 标记的两只时钟（`media_privacy_flags`），合并逐戳取大。只有一台设备是排行榜上传
/// 设备，别处标的私密必须到得了它。加字段不升 [TagManifest.currentVersion]：旧版对端
/// 只读已知字段、把它当没有；缺这个字段 = 没有私密知识，不是「取消私密」。
///
/// 条目上可选的 `nsfw`（`{"set": 毫秒, "cleared": 毫秒}`，v156 起）同理搭载作品级
/// NSFW 标记的两只时钟（`media_nsfw_flags`）：在一台设备上标的 NSFW，别的设备上
/// 的封面也要跟着模糊。缺字段 = 没有 NSFW 知识。
///
/// 条目上可选的 `locked`（`{"set": 毫秒, "cleared": 毫秒}`，v171 起）同理搭载作品级
/// 上锁标记的两只时钟（`media_locked_flags`）：在一台设备上锁的作品，别的设备上
/// 同样藏起来。缺字段 = 没有上锁知识，不是「解除上锁」。
///
/// 顶层可选的 `lockCredential`（`{"at": 毫秒, "verifier": 摘要 JSON 文本}`，v171 起；
/// 删除口令时没有 `verifier`）搭载上锁作品的解锁口令摘要（`media_lock_credentials`，
/// LWW）：锁同步到哪，口令就跟到哪——不然一台没设口令、也没有系统验证的设备上，
/// 「新设一个口令」就能打开同步来的锁。缺字段 = 没有口令知识。
class TagManifest implements CanonicalJsonManifest {
  const TagManifest({
    this.version = currentVersion,
    this.tags = const <TagManifestTag>[],
    this.entries = const <TagManifestEntry>[],
    this.lockCredential,
  });

  static const int currentVersion = 1;
  static const String _label = 'tag manifest';

  final int version;

  /// 被引用标签的定义（本机新建同名标签时沿用颜色；已有标签不改色）。
  final List<TagManifestTag> tags;

  final List<TagManifestEntry> entries;

  /// 解锁口令摘要记录；null = 本端没有口令知识（从没设过 / 旧版对端）。
  final MediaLockCredential? lockCredential;

  @remoteJsonParser
  factory TagManifest.fromJson(Object? json) {
    final Map<String, dynamic> map = requireManifestObject(json, _label);
    final int version = requireManifestVersion(
      map,
      currentVersion: currentVersion,
      label: _label,
    );
    final Object? rawTags = map['tags'];
    return TagManifest(
      version: version,
      tags: List<TagManifestTag>.unmodifiable(<TagManifestTag>[
        if (rawTags is List)
          for (final Object? t in rawTags) TagManifestTag.fromJson(t),
      ]),
      entries: List<TagManifestEntry>.unmodifiable(<TagManifestEntry>[
        for (final Object? e in requireManifestList(map, 'entries', _label))
          TagManifestEntry.fromJson(e),
      ]),
      lockCredential: _lockCredential(map['lockCredential']),
    );
  }

  /// 坏字段（缺 / 非法时间戳、verifier 不是字符串）一律当没有这条知识。
  static MediaLockCredential? _lockCredential(Object? raw) {
    if (raw is! Map) return null;
    final Object? at = raw['at'];
    final Object? verifier = raw['verifier'];
    if (at is! int || at < 0) return null;
    if (verifier != null && (verifier is! String || verifier.isEmpty)) {
      return null;
    }
    return (verifier: verifier as String?, updatedAt: at);
  }

  @override
  Map<String, dynamic> toJson() => contentJson();

  @override
  Map<String, dynamic> contentJson() {
    final List<TagManifestTag> sortedTags = List<TagManifestTag>.of(tags)
      ..sort((TagManifestTag a, TagManifestTag b) => a.name.compareTo(b.name));
    final List<TagManifestEntry> sortedEntries =
        List<TagManifestEntry>.of(entries)
          ..sort((TagManifestEntry a, TagManifestEntry b) {
            final int byKind = a.kind.compareTo(b.kind);
            return byKind != 0 ? byKind : a.key.compareTo(b.key);
          });
    return <String, dynamic>{
      'version': version,
      'tags': <Map<String, dynamic>>[
        for (final TagManifestTag t in sortedTags) t.toJson(),
      ],
      'entries': <Map<String, dynamic>>[
        for (final TagManifestEntry e in sortedEntries) e.toJson(),
      ],
      if (lockCredential case final MediaLockCredential c)
        'lockCredential': <String, Object>{
          'at': c.updatedAt,
          if (c.verifier case final String v) 'verifier': v,
        },
    };
  }

  @override
  String canonicalJson() => canonicalManifestJson(this);
}

class TagManifestTag {
  const TagManifestTag({required this.name, required this.colorValue});

  factory TagManifestTag.fromJson(Object? json) {
    final Map<String, dynamic> map = requireManifestObject(json, 'tag');
    final Object? name = map['name'];
    final Object? color = map['color'];
    if (name is! String || name.isEmpty) {
      throw const FormatException('tag manifest: bad tag name');
    }
    return TagManifestTag(name: name, colorValue: color is int ? color : 0);
  }

  final String name;
  final int colorValue;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    'color': colorValue,
  };
}

class TagManifestEntry {
  const TagManifestEntry({
    required this.kind,
    required this.key,
    this.aliases = const <String>[],
    this.addedAt = const <String, int>{},
    this.tombstones = const <String, int>{},
    this.privacy,
    this.nsfw,
    this.locked,
  });

  factory TagManifestEntry.fromJson(Object? json) {
    final Map<String, dynamic> map = requireManifestObject(json, 'tag entry');
    final Object? kind = map['kind'];
    final Object? key = map['key'];
    if (kind is! String || kind.isEmpty || key is! String || key.isEmpty) {
      throw const FormatException('tag manifest: bad entry kind/key');
    }
    final Object? aliases = map['aliases'];
    return TagManifestEntry(
      kind: kind,
      key: key,
      aliases: List<String>.unmodifiable(<String>[
        if (aliases is List)
          for (final Object? a in aliases)
            if (a is String && a.isNotEmpty) a,
      ]),
      addedAt: _clockMap(map['added']),
      tombstones: _clockMap(map['removed']),
      privacy: _privacyClock(map['privacy']),
      nsfw: _nsfwClock(map['nsfw']),
      locked: _lockClock(map['locked']),
    );
  }

  /// [TagHostKind.dbValue]；未知值（对端未来新增的宿主种类）原样保留、应用时跳过。
  final String kind;

  /// 宿主跨端身份（见 [TagManifest] 类注释）。
  final String key;

  /// 同一宿主的其它跨端身份（目前只有游戏用：外部 id / 各种标题）。
  final List<String> aliases;

  /// 当前标签「名 → 加入毫秒戳」。
  final Map<String, int> addedAt;

  /// 移除墓碑「名 → 移除毫秒戳」。
  final Map<String, int> tombstones;

  /// 作品级私密标记的时钟；null = 本端对它没有私密知识（从没标过 / 旧版对端）。
  final MediaPrivacyClock? privacy;

  /// 作品级 NSFW 标记的时钟；null = 本端对它没有 NSFW 知识（从没标过 / 旧版对端）。
  final MediaNsfwClock? nsfw;

  /// 作品级上锁标记的时钟；null = 本端对它没有上锁知识（从没上过锁 / 旧版对端）。
  final MediaLockClock? locked;

  Iterable<String> get allKeys => <String>[key, ...aliases];

  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': kind,
    'key': key,
    if (aliases.isNotEmpty) 'aliases': aliases,
    'added': _sortedClock(addedAt),
    'removed': _sortedClock(tombstones),
    if (privacy case final MediaPrivacyClock p)
      'privacy': <String, int>{
        if (p.privateAt != null) 'set': p.privateAt!,
        if (p.clearedAt != null) 'cleared': p.clearedAt!,
      },
    if (nsfw case final MediaNsfwClock n)
      'nsfw': <String, int>{
        if (n.nsfwAt != null) 'set': n.nsfwAt!,
        if (n.clearedAt != null) 'cleared': n.clearedAt!,
      },
    if (locked case final MediaLockClock l)
      'locked': <String, int>{
        if (l.lockedAt != null) 'set': l.lockedAt!,
        if (l.clearedAt != null) 'cleared': l.clearedAt!,
      },
  };

  static int? _stamp(Object? raw) => raw is int && raw >= 0 ? raw : null;

  /// 两只戳都缺 / 都非法时为 null（等同没有这个字段）。
  static MediaPrivacyClock? _privacyClock(Object? raw) {
    if (raw is! Map) return null;
    final int? set = _stamp(raw['set']);
    final int? cleared = _stamp(raw['cleared']);
    if (set == null && cleared == null) return null;
    return (privateAt: set, clearedAt: cleared);
  }

  /// 两只戳都缺 / 都非法时为 null（等同没有这个字段）。
  static MediaNsfwClock? _nsfwClock(Object? raw) {
    if (raw is! Map) return null;
    final int? set = _stamp(raw['set']);
    final int? cleared = _stamp(raw['cleared']);
    if (set == null && cleared == null) return null;
    return (nsfwAt: set, clearedAt: cleared);
  }

  /// 两只戳都缺 / 都非法时为 null（等同没有这个字段）。
  static MediaLockClock? _lockClock(Object? raw) {
    if (raw is! Map) return null;
    final int? set = _stamp(raw['set']);
    final int? cleared = _stamp(raw['cleared']);
    if (set == null && cleared == null) return null;
    return (lockedAt: set, clearedAt: cleared);
  }

  static Map<String, int> _clockMap(Object? raw) {
    if (raw is! Map) return const <String, int>{};
    return Map<String, int>.unmodifiable(<String, int>{
      for (final MapEntry<Object?, Object?> e in raw.entries)
        if (e.key is String &&
            (e.key as String).isNotEmpty &&
            e.value is int &&
            (e.value as int) >= 0)
          e.key as String: e.value as int,
    });
  }

  static Map<String, int> _sortedClock(Map<String, int> m) {
    final List<String> names = m.keys.toList()..sort();
    return <String, int>{for (final String n in names) n: m[n]!};
  }
}

/// 合集在标签清单里的跨端身份（自然键）。
String collectionTagWireKey(String collectionType, String name) =>
    '$collectionType:$name';

/// [collectionTagWireKey] 的逆；格式不对返回 null。collectionType 取值
/// （collection / playlist）不含冒号，按第一个冒号切分无歧义。
({String collectionType, String name})? parseCollectionTagWireKey(String key) {
  final int i = key.indexOf(':');
  if (i <= 0 || i == key.length - 1) return null;
  return (collectionType: key.substring(0, i), name: key.substring(i + 1));
}

/// 从本机 DB 构建标签清单（只含本机存在的宿主）。
Future<TagManifest> loadLocalTagManifest(FushiDatabase db) async {
  final CollectionBookIdentityIndex identities =
      await CollectionBookIdentityIndex.load(db);
  final List<TagManifestEntry> entries = <TagManifestEntry>[];

  Future<void> addEntries(
    TagHostKind kind,
    Map<String, TagClockSet> clocks,
    ({String key, List<String> aliases})? Function(String localKey) identify,
  ) async {
    final Map<String, MediaPrivacyClock> privacy = await db
        .allPrivacyClocksForKind(kind);
    final Map<String, MediaNsfwClock> nsfw = await db.allNsfwClocksForKind(
      kind,
    );
    final Map<String, MediaLockClock> locks = await db.allLockClocksForKind(
      kind,
    );
    for (final String localKey in <String>{
      ...clocks.keys,
      ...privacy.keys,
      ...nsfw.keys,
      ...locks.keys,
    }) {
      final TagClockSet? tagClocks = clocks[localKey];
      final MediaPrivacyClock? privacyClock = privacy[localKey];
      final MediaNsfwClock? nsfwClock = nsfw[localKey];
      final MediaLockClock? lockClock = locks[localKey];
      final bool hasTags =
          tagClocks != null &&
          (tagClocks.addedAt.isNotEmpty || tagClocks.tombstones.isNotEmpty);
      if (!hasTags &&
          privacyClock == null &&
          nsfwClock == null &&
          lockClock == null) {
        continue;
      }
      final ({String key, List<String> aliases})? id = identify(localKey);
      if (id == null) continue;
      entries.add(
        TagManifestEntry(
          kind: kind.dbValue,
          key: id.key,
          aliases: id.aliases,
          addedAt: tagClocks?.addedAt ?? const <String, int>{},
          tombstones: tagClocks?.tombstones ?? const <String, int>{},
          privacy: privacyClock,
          nsfw: nsfwClock,
          locked: lockClock,
        ),
      );
    }
  }

  final Set<String> bookKeys = <String>{
    for (final EpubBookRow b in await db.getAllEpubBooks()) b.bookKey,
  };
  await addEntries(
    TagHostKind.epub,
    await db.allTagClocksForKind(TagHostKind.epub),
    (String bookKey) => bookKeys.contains(bookKey)
        ? (
            key: identities.wireKey(MediaKind.epub.dbValue, bookKey),
            aliases: const <String>[],
          )
        : null,
  );

  final Set<String> srtUids = <String>{
    for (final SrtBookRow b in await db.getAllSrtBooks()) b.uid,
  };
  await addEntries(
    TagHostKind.srt,
    await db.allTagClocksForKind(TagHostKind.srt),
    (String uid) =>
        srtUids.contains(uid) ? (key: uid, aliases: const <String>[]) : null,
  );

  final Set<String> videoUids = <String>{
    for (final VideoBookRow v in await db.allVideoBooks()) v.bookUid,
  };
  await addEntries(
    TagHostKind.video,
    await db.allTagClocksForKind(TagHostKind.video),
    (String uid) =>
        videoUids.contains(uid) ? (key: uid, aliases: const <String>[]) : null,
  );

  // 合集：同自然键历史重名行只发布 min id 那一行（与合集清单 / 应用端对齐）。
  final Map<String, String> collectionWireById = <String, String>{};
  final Set<String> seenCollections = <String>{};
  final List<MediaCollectionRow> collections = List<MediaCollectionRow>.of(
    await db.getAllMediaCollections(),
  )..sort((MediaCollectionRow a, MediaCollectionRow b) => a.id.compareTo(b.id));
  for (final MediaCollectionRow c in collections) {
    if (c.name.isEmpty || c.collectionType.isEmpty) continue;
    final String wire = collectionTagWireKey(c.collectionType, c.name);
    if (!seenCollections.add(wire)) continue;
    collectionWireById[collectionTagEntryKey(c.id)] = wire;
  }
  await addEntries(
    TagHostKind.collection,
    await db.allTagClocksForKind(TagHostKind.collection),
    (String entryKey) => switch (collectionWireById[entryKey]) {
      final String wire => (key: wire, aliases: const <String>[]),
      null => null,
    },
  );

  final Set<String> gameIds = <String>{
    for (final GalgameRow g in await db.getAllGalgames()) g.id,
  };
  await addEntries(
    TagHostKind.game,
    await db.allTagClocksForKind(TagHostKind.game),
    (String gameId) =>
        gameIds.contains(gameId) ? identities.games.wireIdentity(gameId) : null,
  );

  // 音乐专辑只带 NSFW 时钟（不挂标签 / 私密）。专辑 uid 按（专辑艺人, 专辑名）或
  // （专辑名, 所在目录）派生，带专辑艺人标签的专辑两端同 uid；按目录派生的对不上就
  // 在对端跳过（与其它宿主「解析不到本机宿主的条目跳过」同口径）。
  final Set<String> albumUids = <String>{
    for (final MusicAlbumRow a in await db.listMusicAlbums()) a.albumUid,
  };
  await addEntries(
    TagHostKind.musicAlbum,
    const <String, TagClockSet>{},
    (String uid) =>
        albumUids.contains(uid) ? (key: uid, aliases: const <String>[]) : null,
  );

  final Set<String> referenced = <String>{
    for (final TagManifestEntry e in entries) ...e.addedAt.keys,
  };
  return TagManifest(
    tags: <TagManifestTag>[
      for (final BookTagRow t in await db.getAllTags())
        if (referenced.contains(t.name))
          TagManifestTag(name: t.name, colorValue: t.colorValue),
    ],
    entries: entries,
    lockCredential: await db.mediaLockCredential(),
  );
}

/// 把对端清单并入本机 DB，返回实际改动的宿主数。解析不到本机宿主的条目跳过；
/// 每个宿主的合并各自一个事务（按名 LWW，重放幂等）。
///
/// 跨设备时间戳纪律（BUG-3367）由各落地原语持有（[FushiDatabase.mergeRemoteTagClocks]
/// 等）：[nowMs] 是它们共用的「现在」，缺省取当前时刻。
Future<int> applyTagManifest(
  FushiDatabase db,
  TagManifest remote, {
  int? nowMs,
}) async {
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  int changed = 0;
  // 口令摘要先于上锁标记落库：同一轮里锁到了、口令没到的窗口不存在。
  if (remote.lockCredential case final MediaLockCredential c) {
    if (await db.mergeRemoteLockCredential(c, nowMs: now)) changed++;
  }
  if (remote.entries.isEmpty) return changed;
  final CollectionBookIdentityIndex identities =
      await CollectionBookIdentityIndex.load(db);
  final Map<String, int> colors = <String, int>{
    for (final TagManifestTag t in remote.tags) t.name: t.colorValue,
  };
  Set<String>? srtUids;
  Set<String>? videoUids;
  Set<String>? bookKeys;
  Set<String>? albumUids;
  for (final TagManifestEntry e in remote.entries) {
    String? localKey;
    TagHostKind? kind;
    if (e.kind == TagHostKind.epub.dbValue) {
      kind = TagHostKind.epub;
      bookKeys ??= <String>{
        for (final EpubBookRow b in await db.getAllEpubBooks()) b.bookKey,
      };
      for (final String k in e.allKeys) {
        final String? bookKey =
            identities.localBookKey(k) ?? (bookKeys.contains(k) ? k : null);
        if (bookKey != null) {
          localKey = bookKey;
          break;
        }
      }
    } else if (e.kind == TagHostKind.srt.dbValue) {
      kind = TagHostKind.srt;
      srtUids ??= <String>{
        for (final SrtBookRow b in await db.getAllSrtBooks()) b.uid,
      };
      if (srtUids.contains(e.key)) localKey = e.key;
    } else if (e.kind == TagHostKind.video.dbValue) {
      kind = TagHostKind.video;
      videoUids ??= <String>{
        for (final VideoBookRow v in await db.allVideoBooks()) v.bookUid,
      };
      if (videoUids.contains(e.key)) localKey = e.key;
    } else if (e.kind == TagHostKind.collection.dbValue) {
      kind = TagHostKind.collection;
      final ({String collectionType, String name})? nk =
          parseCollectionTagWireKey(e.key);
      if (nk != null) {
        final MediaCollectionRow? row = await db.getMediaCollectionByNaturalKey(
          nk.name,
          nk.collectionType,
        );
        if (row != null) localKey = collectionTagEntryKey(row.id);
      }
    } else if (e.kind == TagHostKind.game.dbValue) {
      kind = TagHostKind.game;
      localKey = identities.games.resolve(e.allKeys);
    } else if (e.kind == TagHostKind.musicAlbum.dbValue) {
      kind = TagHostKind.musicAlbum;
      albumUids ??= <String>{
        for (final MusicAlbumRow a in await db.listMusicAlbums()) a.albumUid,
      };
      if (albumUids.contains(e.key)) localKey = e.key;
    }
    if (kind == null || localKey == null) continue;
    bool didChange = await db.mergeRemoteTagClocks(
      kind,
      localKey,
      remoteAddedAt: e.addedAt,
      remoteTombstones: e.tombstones,
      newTagColors: colors,
      nowMs: now,
    );
    if (e.privacy case final MediaPrivacyClock p) {
      if (await db.mergeRemotePrivacyClock(kind, localKey, p, nowMs: now)) {
        didChange = true;
      }
    }
    if (e.nsfw case final MediaNsfwClock n) {
      if (await db.mergeRemoteNsfwClock(kind, localKey, n, nowMs: now)) {
        didChange = true;
      }
    }
    if (e.locked case final MediaLockClock l) {
      if (await db.mergeRemoteLockClock(kind, localKey, l, nowMs: now)) {
        didChange = true;
      }
    }
    if (didChange) changed++;
  }
  return changed;
}

/// [remote] 是否已包含 [local] 的全部标签知识（逐宿主逐名：远端的加入 / 移除戳
/// 不比本机旧）。true ⇒ client 无需 POST（避免每轮无谓回写）。宿主按 kind + 任一
/// 身份键（主键或别名）对齐，游戏在两端主键不同时也不会被误判成「对端缺它」。
///
/// 「不比本机旧」与落地同一口径（[syncStampCovers] / [compareSyncStamps]：毒戳按 0）：
/// 对端存着毒戳、本机是截过 / 真实的戳时判「没覆盖」，推过去让对端按同一判据自愈，
/// 否则两端会各持一份（对端的毒戳永不被纠正）。[nowMs] 缺省取当前时刻。
bool tagManifestCovers(TagManifest remote, TagManifest local, {int? nowMs}) {
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  bool newer(int a, int b) => compareSyncStamps(a, b, nowMs: now) > 0;
  bool notOlder(int a, int b) => compareSyncStamps(a, b, nowMs: now) >= 0;
  if (!_lockCredentialCovers(
    remote.lockCredential,
    local.lockCredential,
    nowMs: now,
  )) {
    return false;
  }
  final Map<String, TagManifestEntry> byKey = <String, TagManifestEntry>{};
  for (final TagManifestEntry r in remote.entries) {
    for (final String k in r.allKeys) {
      byKey.putIfAbsent('${r.kind}\u0000$k', () => r);
    }
  }
  for (final TagManifestEntry l in local.entries) {
    TagManifestEntry? r;
    for (final String k in l.allKeys) {
      r = byKey['${l.kind}\u0000$k'];
      if (r != null) break;
    }
    if (r == null) return false;
    for (final MapEntry<String, int> a in l.addedAt.entries) {
      final int? ra = r.addedAt[a.key];
      final int? rt = r.tombstones[a.key];
      if (!((ra != null && notOlder(ra, a.value)) ||
          (rt != null && notOlder(rt, a.value)))) {
        return false;
      }
    }
    for (final MapEntry<String, int> t in l.tombstones.entries) {
      final int? ra = r.addedAt[t.key];
      final int? rt = r.tombstones[t.key];
      if (!((rt != null && notOlder(rt, t.value)) ||
          (ra != null && newer(ra, t.value)))) {
        return false;
      }
    }
    if (!_privacyCovers(r.privacy, l.privacy, now)) return false;
    if (!_nsfwCovers(r.nsfw, l.nsfw, now)) return false;
    if (!_lockCovers(r.locked, l.locked, now)) return false;
  }
  return true;
}

/// [remote] 里 [local] 完全没有的那些标签知识（只补缺用：备份合并的「从覆盖前快照恢复」，
/// 架构重构 B7）。宿主按 kind + 任一身份键对齐（同 [tagManifestCovers]）：
/// - 本机没有这个宿主的条目：整条保留；
/// - 本机有：只留本机对其**既没有加入戳、也没有移除戳**的标签名；私密 / NSFW / 上锁
///   时钟只在本机对它毫无知识时保留；
/// - 口令摘要只在本机没有口令记录时保留。
/// 结果再经 [applyTagManifest] 落地：本机已有的任何标签知识都不被改写（不按时钟移除、
/// 不复活本机移除过的标签）。
TagManifest tagManifestMissingFrom(TagManifest remote, TagManifest local) {
  final Map<String, TagManifestEntry> localByKey = <String, TagManifestEntry>{};
  for (final TagManifestEntry l in local.entries) {
    for (final String k in l.allKeys) {
      localByKey.putIfAbsent('${l.kind}\u0000$k', () => l);
    }
  }
  final List<TagManifestEntry> entries = <TagManifestEntry>[];
  for (final TagManifestEntry r in remote.entries) {
    TagManifestEntry? l;
    for (final String k in r.allKeys) {
      l = localByKey['${r.kind}\u0000$k'];
      if (l != null) break;
    }
    if (l == null) {
      entries.add(r);
      continue;
    }
    final TagManifestEntry known = l;
    bool unknown(String name) =>
        !known.addedAt.containsKey(name) && !known.tombstones.containsKey(name);
    final TagManifestEntry missing = TagManifestEntry(
      kind: r.kind,
      key: r.key,
      aliases: r.aliases,
      addedAt: <String, int>{
        for (final MapEntry<String, int> e in r.addedAt.entries)
          if (unknown(e.key)) e.key: e.value,
      },
      tombstones: <String, int>{
        for (final MapEntry<String, int> e in r.tombstones.entries)
          if (unknown(e.key)) e.key: e.value,
      },
      privacy: known.privacy == null ? r.privacy : null,
      nsfw: known.nsfw == null ? r.nsfw : null,
      locked: known.locked == null ? r.locked : null,
    );
    if (missing.addedAt.isEmpty &&
        missing.tombstones.isEmpty &&
        missing.privacy == null &&
        missing.nsfw == null &&
        missing.locked == null) {
      continue;
    }
    entries.add(missing);
  }
  return TagManifest(
    tags: remote.tags,
    entries: entries,
    lockCredential: local.lockCredential == null ? remote.lockCredential : null,
  );
}

/// [remote] 只留「加入」知识（备份合并的标签只并集，架构重构 B7）：剥掉移除墓碑、私密 /
/// NSFW / 上锁时钟与口令记录，没有加入戳的条目整条去掉。结果经 [applyTagManifest] 落地
/// 只会给本机加标签（本机移除得比备份的加入晚的照样不复活），不按备份的时钟移除标签、
/// 改私密 / NSFW / 上锁标记或替换解锁口令。
///
/// 这与旧手写 SQL「标签只并集」同一语义；备份按时钟并入这些标记是用户可见的行为变化，
/// 等拍板（拍板台事项 `design-b7-backup-tag-clocks`）。
TagManifest tagManifestAddsOnly(TagManifest remote) => TagManifest(
  tags: remote.tags,
  entries: <TagManifestEntry>[
    for (final TagManifestEntry e in remote.entries)
      if (e.addedAt.isNotEmpty)
        TagManifestEntry(
          kind: e.kind,
          key: e.key,
          aliases: e.aliases,
          addedAt: e.addedAt,
        ),
  ],
);

/// 远端私密时钟逐戳不比本机旧（本机没有私密知识时恒为 true；口径 [syncStampCovers]）。
bool _privacyCovers(
  MediaPrivacyClock? remote,
  MediaPrivacyClock? local,
  int nowMs,
) =>
    local == null ||
    (syncStampCovers(remote?.privateAt, local.privateAt, nowMs: nowMs) &&
        syncStampCovers(remote?.clearedAt, local.clearedAt, nowMs: nowMs));

/// 远端 NSFW 时钟逐戳不比本机旧（本机没有 NSFW 知识时恒为 true；口径 [syncStampCovers]）。
bool _nsfwCovers(MediaNsfwClock? remote, MediaNsfwClock? local, int nowMs) =>
    local == null ||
    (syncStampCovers(remote?.nsfwAt, local.nsfwAt, nowMs: nowMs) &&
        syncStampCovers(remote?.clearedAt, local.clearedAt, nowMs: nowMs));

/// 远端上锁时钟逐戳不比本机旧（本机没有上锁知识时恒为 true；口径 [syncStampCovers]）。
bool _lockCovers(MediaLockClock? remote, MediaLockClock? local, int nowMs) =>
    local == null ||
    (syncStampCovers(remote?.lockedAt, local.lockedAt, nowMs: nowMs) &&
        syncStampCovers(remote?.clearedAt, local.clearedAt, nowMs: nowMs));

/// 远端口令记录不比本机旧（本机没有口令知识时恒为 true）：本机按
/// [compareLockCredentials] 不严格胜过远端。
bool _lockCredentialCovers(
  MediaLockCredential? remote,
  MediaLockCredential? local, {
  required int nowMs,
}) {
  if (local == null) return true;
  if (remote == null) return false;
  return compareLockCredentials(local, remote, nowMs: nowMs) <= 0;
}

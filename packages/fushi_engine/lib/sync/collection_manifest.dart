import 'package:fushi_core/fushi_core.dart' show MediaRef;

import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';

/// 合集同步清单（多端库联合视图 §2.3 任务3）。
///
/// 云后端在 sync 根 `__collections__/collections.json` 存一份共享清单，各端
/// 读-合并-写（互联 host API 走同一编解码，任务5/6 接线）。清单是**知识的并集**：
/// 活合集（成员 + 手动序 + 序时间戳）、成员移出墓碑、合集级删除墓碑都在其中，
/// 合并语义由 `CollectionSyncEngine` 负责——本文件只做类型化编解码，纯 Dart、
/// 零 IO、零 Flutter 依赖。
///
/// 输出**确定性排序**（合集按自然键、成员按 sortIndex、墓碑按成员键），使
/// 「内容相等 ⇒ 字节相等」成立：编排器靠 canonical JSON 比对决定要不要回写
/// 远端清单，两端反复同步不产生无意义的写放大。
class CollectionManifest implements CanonicalJsonManifest {
  const CollectionManifest({
    this.version = currentVersion,
    this.lastWrittenAt = 0,
    this.collections = const <CollectionManifestEntry>[],
  });

  /// 清单格式版本（向后兼容判据；解码只认 <= [currentVersion]）。
  static const int currentVersion = 1;

  /// 空清单（远端尚无 `collections.json` 时的合并起点）。
  static const CollectionManifest empty = CollectionManifest();

  final int version;

  /// 本 per-device 清单文件**最后写入的毫秒戳**（多端库联合视图 finding 1 因果修复）。
  /// 折叠多份对端清单时用它裁决「陈旧文件的活成员 vs 墓碑」：一个活成员仅当其所在文件的
  /// [lastWrittenAt] **晚于**该成员墓碑的 publishedAt 才算「看过墓碑后的有意重加」，否则
  /// 墓碑默认获胜。这消除了「发布端第二轮同步时自己已发布的墓碑 publishedAt==上轮基线、
  /// 被判旧闻而让陈旧对端文件里的活成员重加胜」的复活循环。旧文件 / 旧单文件缺该字段解码
  /// 为 0（恒陈旧，永远输给任何已发布墓碑）。
  ///
  /// **不进 [canonicalJson]**（内容等价判据只看合集/成员/墓碑），故只在真正内容变化时才
  /// 重写文件——每轮都重盖时戳会破坏「字节相等 ⇒ 跳过回写」的幂等、造成写放大。
  final int lastWrittenAt;

  /// 全部合集条目（活合集 + 已删合集的墓碑壳），无序输入、编码时排序。
  final List<CollectionManifestEntry> collections;

  /// 复制一份并盖上新的 [lastWrittenAt]（写盘前用当前发布时刻盖戳；内容不变）。
  CollectionManifest withLastWrittenAt(int ms) => CollectionManifest(
    version: version,
    lastWrittenAt: ms,
    collections: collections,
  );

  /// 解码。[json] 是 `jsonDecode` 的产物（Map）。结构非法抛 [FormatException]
  /// （编排器捕获后计入 report.errors，不让一份坏清单毁掉整轮同步）。严格门
  /// （object/version/list 校验 + 版本过新拒绝）走共享 sync_manifest_codec。
  @remoteJsonParser
  factory CollectionManifest.fromJson(Object? json) {
    const String label = 'collection manifest';
    final Map<String, dynamic> map = requireManifestObject(json, label);
    final int version = requireManifestVersion(
      map,
      currentVersion: currentVersion,
      label: label,
    );
    final List<Object?> rawCollections = requireManifestList(
      map,
      'collections',
      label,
    );
    // lastWrittenAt 是 additive 文件级字段（finding 1）：旧清单缺它 / 非法 / 负值一律
    // 解码为 0（恒陈旧），绝不因缺字段拒绝解析——向后兼容读老写新。
    final Object? lastWrittenAt = map['lastWrittenAt'];
    return CollectionManifest(
      version: version,
      lastWrittenAt: (lastWrittenAt is int && lastWrittenAt >= 0)
          ? lastWrittenAt
          : 0,
      collections: List<CollectionManifestEntry>.unmodifiable(
        <CollectionManifestEntry>[
          for (final Object? c in rawCollections)
            CollectionManifestEntry.fromJson(c),
        ],
      ),
    );
  }

  /// 编码为确定性排序的 JSON 结构（见类注释）。写盘用：含 [lastWrittenAt] 文件级字段。
  @override
  Map<String, dynamic> toJson() {
    final Map<String, dynamic> map = contentJson();
    // lastWrittenAt 单独附在内容之后：写盘时携带文件级时戳，但不进 canonicalJson（内容
    // 等价判据），故内容不变时回写门槛不触发、时戳不被每轮重盖（幂等，见类注释）。
    map['lastWrittenAt'] = lastWrittenAt;
    return map;
  }

  /// 内容部分的确定性排序 JSON（不含 [lastWrittenAt]）——变更检测的唯一依据
  /// （[CanonicalJsonManifest.canonicalJson] 用它）。
  @override
  Map<String, dynamic> contentJson() {
    // 跳过非法自然键条目（空 name / 空 collectionType）：绝不把本地脏行原样发布
    // 毒害对端（对端 fromJson 对空自然键抛 FormatException，拖垮整份清单解析）。
    final List<CollectionManifestEntry> sorted =
        <CollectionManifestEntry>[
          for (final CollectionManifestEntry c in collections)
            if (c.name.isNotEmpty && c.collectionType.isNotEmpty) c,
        ]..sort((CollectionManifestEntry a, CollectionManifestEntry b) {
          final int byName = a.name.compareTo(b.name);
          if (byName != 0) return byName;
          return a.collectionType.compareTo(b.collectionType);
        });
    return <String, dynamic>{
      'version': version,
      'collections': <Map<String, dynamic>>[
        for (final CollectionManifestEntry c in sorted) c.toJson(),
      ],
    };
  }

  /// 规范化 JSON 字符串（确定性排序 ⇒ 内容相等则字节相等，供变更检测）。**不含
  /// [lastWrittenAt]**（见 [contentJson]）——文件级写盘时戳每轮不同，纳入判据会
  /// 让每轮都误判「内容变了」而无谓回写，破坏幂等。
  @override
  String canonicalJson() => canonicalManifestJson(this);
}

/// 清单里的一个合集：活合集（[deletedAt] == null）或删除墓碑壳（!= null，
/// 此时 [members] 与 [memberTombstones] 语义上为空——引擎归一化会丢弃）。
class CollectionManifestEntry {
  const CollectionManifestEntry({
    required this.name,
    required this.collectionType,
    this.orderUpdatedAt = 0,
    this.deletedAt,
    this.deletedPublishedAt,
    this.members = const <CollectionManifestMember>[],
    this.memberTombstones = const <CollectionMemberTombstone>[],
    this.tagNames = const <String>[],
    this.episodeOrdered = false,
    this.origin,
    this.organizeKey,
    this.organizeAliases = const <String>[],
    this.organizeMerged = false,
    this.autoPruned = false,
    this.createdEmptyAt,
    this.contentLanguage,
    this.contentLanguageUpdatedAt = 0,
  });

  /// 自然键：合集名（跨端身份，同 backup 合并的 (name, collection_type) 对齐）。
  final String name;

  /// 自然键：'collection' | 'playlist'。
  final String collectionType;

  /// 手动序最后人为改动毫秒戳（0 = 从未手动排序）；整合集 LWW 的比较键。
  final int orderUpdatedAt;

  /// 合集级删除墓碑毫秒戳；null = 活合集。
  final int? deletedAt;

  /// 合集级删除墓碑**首次进入共享清单**的毫秒戳（多端库联合视图 §2.3 因果修复）；
  /// null = 本端尚未发布该删除（一律视为新闻）。对端用「基线 vs publishedAt」判新旧
  /// （而非用移出端墙钟 [deletedAt] 对比本端基线，避免因果轴错位复活）。旧清单无该
  /// 字段时引擎回退用 [deletedAt] 裁决（读老写新）。
  final int? deletedPublishedAt;

  /// 成员（按 sortIndex 排序输出；sortIndex 即合集内手动序）。
  final List<CollectionManifestMember> members;

  /// 成员移出墓碑（防对端并集复活；重加清除）。
  final List<CollectionMemberTombstone> memberTombstones;

  /// 合集标签（按名跨端传递；BookTags.id 各端不一致故用名）。只增不删并集，
  /// 无墓碑（合集标签同步不消费墓碑，见 collection-tags 设计 §5）。
  final List<String> tagNames;

  /// 成员序由集号派生（下载管理的合集，BUG-2941）。两端都没手动排过序
  /// （[orderUpdatedAt] 均为 0）时，合并按成员键里的季/集重排视频成员，而不是
  /// 「平手取远端」——远端序只是另一端的下载到达顺序。只要有一端知道就随清单
  /// 传播（合并 / 折叠取或），没有下载任务的设备也据此收敛到同一顺序。
  final bool episodeOrdered;

  /// 合集来源 wire 值（`CollectionOrigin.dbValue`，schema v124 AI 整理库 spec §5.4）；
  /// null = 这份清单没说（旧对端 / 旧文件）。合并按秩取大，缺省是**未知**而不是
  /// 「用户」：所有份清单都没说时才当用户的（`CollectionOrigin.parse(null)`）。
  final String? origin;

  /// 整理分组键（spec §6）。活合集上是它的身份；死条目上是被删合集的键（拒绝 /
  /// 合并去向，见 `getRejectedOrganizeKeys`）。null = 未知（同 [origin]，不是清空）。
  final String? organizeKey;

  /// 吸收过的其它分组键（spec §8.3），只增不删，合并取并集。
  final List<String> organizeAliases;

  /// 死条目：这次删除是整理器把它并进了别的合集（不是用户删的）。两端说法不一时
  /// 以「用户删的」为准（取与）。活条目恒 false。
  final bool organizeMerged;

  /// 死条目：这次删除是存量清理删的「没人动过的媒体服务器剧名合集」（schema v186，
  /// BUG-5601），不是用户删的。wire 可选字段 `autoPruned`，只在 true 时写出；旧清单缺
  /// 字段按 false，不升清单 [CollectionManifest.version]。视频库的剧名临时分组不被它
  /// 挡下；合并时它输给成员带 pinned 的活合集。双死按 [deletedAt] 取新的那条的标记，
  /// 平手取或（旧客户端转发会丢字段，但 deletedAt 原样镜像）。活条目恒 false。
  final bool autoPruned;

  /// 「用户建的空合集」标记（BUG-5715，wire 只增字段）：活条目、没有成员、[origin] 是
  /// `user`，且这个合集在某一端**真有一行**（本机清单里 = 合集行的 `created_at`）。
  /// 整理器 / 目录合集（ai / rule / folder）的空行不是谁的意图，永不带标记。null = 没这层意思——
  /// 无成员的活条目就是「移空的壳」（成员全被移出、合集行已按移空自删解散，只剩移出
  /// 墓碑），引擎照旧剪掉 / 解散。
  ///
  /// 两种「空」靠它区分：标记比条目里最新的成员移出戳严格新（`compareSyncStamps`，毒戳按 0）才算
  /// 「移空之后又建了一个空的」，合并结果保留、对端建出空合集；不新于移出戳就是旧的
  /// 空合集被移空过，标记作废。有成员的条目不带它（再被移空时照常解散）。旧对端不认
  /// 这个字段：照旧把无成员活条目当壳剪掉，不受影响（旧版本来就同步不了空合集）。
  final int? createdEmptyAt;

  /// 整部作品的默认内容语言（schema v188，反馈 b-dEyxLcFh）与它的改动戳。整值 LWW：
  /// 戳新者连值带戳整份胜出（[compareSyncStamps]），「戳 > 0 而值为 null」= 用户清掉了。
  /// 戳 0 = 没设过 / 旧对端没说，永远输给说了的。wire 只增字段，没设过时两个键都不写。
  /// 只管作品这一层：单集自己的语言不进清单，合并也不会改它。
  final String? contentLanguage;
  final int contentLanguageUpdatedAt;

  /// 只改给出的字段、其余原样的副本。引擎里「换成员 / 盖发布戳 / 重排」都经它，新加的
  /// wire 字段不会在某条重建路径上被悄悄丢掉。可空字段用 [_keep] 区分「不改」与「改成
  /// null」。
  CollectionManifestEntry copyWith({
    int? orderUpdatedAt,
    Object? deletedPublishedAt = _keep,
    List<CollectionManifestMember>? members,
    List<CollectionMemberTombstone>? memberTombstones,
    bool? episodeOrdered,
    Object? createdEmptyAt = _keep,
  }) => CollectionManifestEntry(
    name: name,
    collectionType: collectionType,
    orderUpdatedAt: orderUpdatedAt ?? this.orderUpdatedAt,
    deletedAt: deletedAt,
    deletedPublishedAt: identical(deletedPublishedAt, _keep)
        ? this.deletedPublishedAt
        : deletedPublishedAt as int?,
    members: members ?? this.members,
    memberTombstones: memberTombstones ?? this.memberTombstones,
    tagNames: tagNames,
    episodeOrdered: episodeOrdered ?? this.episodeOrdered,
    origin: origin,
    organizeKey: organizeKey,
    organizeAliases: organizeAliases,
    organizeMerged: organizeMerged,
    autoPruned: autoPruned,
    createdEmptyAt: identical(createdEmptyAt, _keep)
        ? this.createdEmptyAt
        : createdEmptyAt as int?,
    contentLanguage: contentLanguage,
    contentLanguageUpdatedAt: contentLanguageUpdatedAt,
  );

  static const Object _keep = Object();

  factory CollectionManifestEntry.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('collection entry: not a JSON object');
    }
    final Object? name = json['name'];
    final Object? type = json['collectionType'];
    if (name is! String || name.isEmpty || type is! String || type.isEmpty) {
      throw const FormatException('collection entry: bad natural key');
    }
    final Object? orderUpdatedAt = json['orderUpdatedAt'];
    final Object? deletedAt = json['deletedAt'];
    // 负删除墓碑戳非法（时间戳恒非负；负值会污染 max 比较与裁决，拒之）。
    if (deletedAt != null && (deletedAt is! int || deletedAt < 0)) {
      throw const FormatException('collection entry: bad deletedAt');
    }
    final Object? deletedPublishedAt = json['deletedPublishedAt'];
    if (deletedPublishedAt != null &&
        (deletedPublishedAt is! int || deletedPublishedAt < 0)) {
      throw const FormatException('collection entry: bad deletedPublishedAt');
    }
    final Object? rawMembers = json['members'];
    final Object? rawTombstones = json['memberTombstones'];
    if (rawMembers is! List || rawTombstones is! List) {
      throw const FormatException('collection entry: bad member lists');
    }
    return CollectionManifestEntry(
      name: name,
      collectionType: type,
      orderUpdatedAt: orderUpdatedAt is int ? orderUpdatedAt : 0,
      deletedAt: deletedAt is int ? deletedAt : null,
      deletedPublishedAt: deletedPublishedAt is int ? deletedPublishedAt : null,
      members: List<CollectionManifestMember>.unmodifiable(
        <CollectionManifestMember>[
          for (final Object? m in rawMembers)
            CollectionManifestMember.fromJson(m),
        ],
      ),
      memberTombstones: List<CollectionMemberTombstone>.unmodifiable(
        <CollectionMemberTombstone>[
          for (final Object? t in rawTombstones)
            CollectionMemberTombstone.fromJson(t),
        ],
      ),
      // tagNames 是 additive 字段（collection-tags §5.2）：旧清单缺它 / 非法 /
      // 元素非字符串一律降级空列表，绝不因缺字段拒绝解析——读老写新向后兼容。
      tagNames: json['tagNames'] is List
          ? List<String>.unmodifiable(<String>[
              for (final Object? t in (json['tagNames'] as List))
                if (t is String && t.isNotEmpty) t,
            ])
          : const <String>[],
      // additive 字段：旧清单缺它即 false。
      episodeOrdered: json['episodeOrdered'] == true,
      // v124 additive 字段（AI 整理库）：缺 / 非法一律 null / 空——未知而非清空。
      origin: _nonEmptyString(json['origin']),
      organizeKey: _nonEmptyString(json['organizeKey']),
      organizeAliases: json['organizeAliases'] is List
          ? List<String>.unmodifiable(<String>[
              for (final Object? a in (json['organizeAliases'] as List))
                if (a is String && a.isNotEmpty) a,
            ])
          : const <String>[],
      organizeMerged: json['organizeMerged'] == true,
      // v186 additive 字段：旧清单缺它即 false。
      autoPruned: json['autoPruned'] == true,
      // BUG-5715 additive 字段：缺 / 非法（非整数、负数）一律 null——当成没有这层意思。
      createdEmptyAt: switch (json['createdEmptyAt']) {
        final int at when at >= 0 => at,
        _ => null,
      },
      // v188 additive 字段：戳缺 / 非法按 0（没设过），此时值也不认——没有戳的值无从比较。
      contentLanguage: _positiveStamp(json['contentLanguageUpdatedAt']) == 0
          ? null
          : _nonEmptyString(json['contentLanguage']),
      contentLanguageUpdatedAt: _positiveStamp(
        json['contentLanguageUpdatedAt'],
      ),
    );
  }

  static int _positiveStamp(Object? raw) => raw is int && raw > 0 ? raw : 0;

  static String? _nonEmptyString(Object? raw) =>
      raw is String && raw.isNotEmpty ? raw : null;

  Map<String, dynamic> toJson() {
    // 跳过非法条目（空 mediaType / 空 entryKey）：本地脏行绝不原样发布毒害对端
    // （对端 fromJson 会对空键抛 FormatException，一条坏成员会拖垮整份清单解析）。
    final List<CollectionManifestMember> sortedMembers =
        <CollectionManifestMember>[
          for (final CollectionManifestMember m in members)
            if (m.mediaType.isNotEmpty && m.entryKey.isNotEmpty) m,
        ]..sort((CollectionManifestMember a, CollectionManifestMember b) {
          final int byIndex = a.sortIndex.compareTo(b.sortIndex);
          if (byIndex != 0) return byIndex;
          final int byType = a.mediaType.compareTo(b.mediaType);
          if (byType != 0) return byType;
          return a.entryKey.compareTo(b.entryKey);
        });
    final List<CollectionMemberTombstone> sortedTombstones =
        <CollectionMemberTombstone>[
          for (final CollectionMemberTombstone t in memberTombstones)
            if (t.mediaType.isNotEmpty &&
                t.entryKey.isNotEmpty &&
                t.removedAt >= 0)
              t,
        ]..sort((CollectionMemberTombstone a, CollectionMemberTombstone b) {
          final int byType = a.mediaType.compareTo(b.mediaType);
          if (byType != 0) return byType;
          return a.entryKey.compareTo(b.entryKey);
        });
    // 标签确定性排序副本（过滤空串）：内容相等 ⇒ 字节相等，供 canonicalJson 幂等。
    final List<String> sortedTags = <String>[
      for (final String tn in tagNames)
        if (tn.isNotEmpty) tn,
    ]..sort();
    return <String, dynamic>{
      'name': name,
      'collectionType': collectionType,
      'orderUpdatedAt': orderUpdatedAt,
      if (deletedAt != null) 'deletedAt': deletedAt,
      if (deletedPublishedAt != null) 'deletedPublishedAt': deletedPublishedAt,
      'members': <Map<String, dynamic>>[
        for (final CollectionManifestMember m in sortedMembers) m.toJson(),
      ],
      'memberTombstones': <Map<String, dynamic>>[
        for (final CollectionMemberTombstone t in sortedTombstones) t.toJson(),
      ],
      // 空时不写 key：无标签合集 JSON 与加特性前逐字节相同，维持 canonicalJson 幂等。
      if (sortedTags.isNotEmpty) 'tagNames': sortedTags,
      // 同上：false 时不写 key，非下载合集的 JSON 与加特性前逐字节相同。
      if (episodeOrdered) 'episodeOrdered': true,
      // v124：同上，缺省不写 key。别名去重排序，内容相等 ⇒ 字节相等。
      if (origin != null) 'origin': origin,
      if (organizeKey != null) 'organizeKey': organizeKey,
      if (organizeAliases.isNotEmpty)
        'organizeAliases': (<String>{
          for (final String a in organizeAliases)
            if (a.isNotEmpty) a,
        }.toList()..sort()),
      if (organizeMerged) 'organizeMerged': true,
      if (autoPruned) 'autoPruned': true,
      // BUG-5715：缺省不写 key，非空合集的 JSON 与加字段前逐字节相同。
      if (createdEmptyAt != null) 'createdEmptyAt': createdEmptyAt,
      // v188：没设过不写 key。
      if (contentLanguageUpdatedAt > 0) ...<String, dynamic>{
        'contentLanguage': ?contentLanguage,
        'contentLanguageUpdatedAt': contentLanguageUpdatedAt,
      },
    };
  }
}

/// 清单里的一个合集成员。
///
/// 命名统一 Phase 3.3：[mediaType] / [entryKey] 与 fushi_core 的 [MediaRef]
/// 同构，但**存储保持裸字符串**——wire 契约要求原样透传对端未来新增的未知
/// 种类（强类型化会在 [fromJson] 丢值）；需要类型化身份时走 [mediaRef] 委托。
class CollectionManifestMember {
  const CollectionManifestMember({
    required this.mediaType,
    required this.entryKey,
    required this.sortIndex,
    this.pinned = false,
  });

  /// 'epub' | 'srt' | 'video' | 'game'（同 MediaCollectionItems.mediaType 值域，
  /// 引擎对值透传不解引用）。
  final String mediaType;

  /// 条目稳定身份：epub=bookKey / srt=uid / video=bookUid / game=galgames.id
  /// （game 是本机局域身份：对端无对应 galgames 行时该成员在对端静默不渲染，
  /// 归属关系仍随清单往返、不丢失。刻意不换成游戏跨端身份——见
  /// `CollectionBookIdentityIndex`：成员无别名，换键会让新旧键并存 / 移出复活）。
  final String entryKey;

  /// 合集内序（整合集 LWW 覆盖的载荷）。
  final int sortIndex;

  /// v159：成员是用户亲手放进来的（`media_collection_items.pinned_by_user`），AI
  /// 整理不再移出。wire 可选字段 `pinned`，只在 true 时写出（false 与旧版缺字段
  /// 字节相同）；跨端合并取或、单调只升不降，缺字段按 false。
  final bool pinned;

  /// 类型化身份视图（委托 [MediaRef.tryParse]）；未知种类（对端未来值）→
  /// null，此时调用方继续用裸 [mediaType] / [entryKey] 透传。
  MediaRef? get mediaRef => MediaRef.tryParse(mediaType, entryKey);

  factory CollectionManifestMember.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('collection member: not a JSON object');
    }
    final Object? mediaType = json['mediaType'];
    final Object? entryKey = json['entryKey'];
    final Object? sortIndex = json['sortIndex'];
    if (mediaType is! String ||
        mediaType.isEmpty ||
        entryKey is! String ||
        entryKey.isEmpty) {
      throw const FormatException('collection member: bad key');
    }
    return CollectionManifestMember(
      mediaType: mediaType,
      entryKey: entryKey,
      sortIndex: sortIndex is int ? sortIndex : 0,
      pinned: json['pinned'] == true,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'mediaType': mediaType,
    'entryKey': entryKey,
    'sortIndex': sortIndex,
    if (pinned) 'pinned': true,
  };
}

/// 清单里的一条成员移出墓碑。
class CollectionMemberTombstone {
  const CollectionMemberTombstone({
    required this.mediaType,
    required this.entryKey,
    required this.removedAt,
    this.publishedAt,
  });

  final String mediaType;
  final String entryKey;

  /// 移出毫秒戳（移出端墙钟；保留做展示与**本端裁决**——本端自己移出的墓碑
  /// removedAt 与本端基线同一时钟轴可靠比较）。
  final int removedAt;

  /// 该墓碑**首次进入共享清单**的毫秒戳（多端库联合视图 §2.3 因果修复）；
  /// null = 本端尚未发布该移出（一律视为新闻）。**对端**用「基线 vs publishedAt」
  /// 判新旧——移出端墙钟 [removedAt] 与本端基线是不同因果轴（对端可能在移出端离线
  /// 期间推进过基线），直接比较会把上线后才发布的墓碑误判为旧闻→成员复活。旧清单
  /// 无该字段时引擎回退用 [removedAt] 裁决（读老写新）。
  final int? publishedAt;

  factory CollectionMemberTombstone.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('member tombstone: not a JSON object');
    }
    final Object? mediaType = json['mediaType'];
    final Object? entryKey = json['entryKey'];
    final Object? removedAt = json['removedAt'];
    // 负 removedAt 非法：时间戳恒非负，负值触发引擎 max 比较的 null 展开崩溃
    // （历史 `(lt ?? -1)` 哨兵与负值撞车），拒之。
    if (mediaType is! String ||
        mediaType.isEmpty ||
        entryKey is! String ||
        entryKey.isEmpty ||
        removedAt is! int ||
        removedAt < 0) {
      throw const FormatException('member tombstone: bad fields');
    }
    final Object? publishedAt = json['publishedAt'];
    if (publishedAt != null && (publishedAt is! int || publishedAt < 0)) {
      throw const FormatException('member tombstone: bad publishedAt');
    }
    return CollectionMemberTombstone(
      mediaType: mediaType,
      entryKey: entryKey,
      removedAt: removedAt,
      publishedAt: publishedAt is int ? publishedAt : null,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'mediaType': mediaType,
    'entryKey': entryKey,
    'removedAt': removedAt,
    if (publishedAt != null) 'publishedAt': publishedAt,
  };
}

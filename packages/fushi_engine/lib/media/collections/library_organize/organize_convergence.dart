import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/ai/ai_library_organize_assistant.dart';
import 'package:fushi_engine/media/collections/collection_merge.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_apply.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_plan.dart';
import 'package:fushi_engine/sync/collection_book_identity_index.dart';

/// 整理收敛（AI 整理库 spec `docs/specs/2026-10-20-ai-library-organize-design.md` §8）。
///
/// ## 为什么不是锁
///
/// 多台设备各自整理自己的库、离线、按任意顺序同步——没有能仲裁的在线方，「同一时刻
/// 只许一台整理」做不到。规则归组从来不冲突，是因为同样的输入在每台设备上算出同一个
/// 合集名；AI 起的名字不确定，所以换一种同样确定的身份：**分组键**
/// （[MediaCollections.organizeKey] + 吸收过的别名）。
///
/// ## 这一步做什么
///
/// 每次同步落盘后、每次本机整理后跑一遍：同一个系列的整理器合集（键相同、键在对方
/// 别名里、或成员大量重叠）在本机合成一个。胜方选择只看**同步清单里看得见的字段**
/// （名字、类型、来源、键、别名、wire 成员键），所以每台设备独立算出同一个胜方；
/// 合并本身走普通的「加成员 + 删合集」，经现有合集同步（成员并集 + 墓碑）传播。
/// 旧对端把败方复活了也没关系：下一轮收敛照样并回来。
///
/// 用户的合集（`origin == user`）只有带着同一个分组键（主键）时才参与，并且胜方序
/// 里排最前（整理器合集并进用户合集，与用户手动「加入合集」同构）。同一组里胜方之外
/// 的用户合集**不直接并掉**，而是产出待确认的合并建议（[ConvergencePlan.proposals]，
/// 记进库管家的待确认列表，用户逐条「同意 / 这次不 / 永远不」）——用户 2026-11-24
/// 拍板取消「用户合集永不当败方」的硬禁令：「用户的合集整理器永远不能往外移成员
/// 取消这个设定吧，我觉得让用户显式同意就行了吧，用户可以永远拒绝」。「永远不」
/// 把败方成员全钉住（`pinned_by_user`，随同步各端一致）；成员全被钉住的用户合集
/// 不再当败方提，所以拒绝在每台设备上都生效、规划仍是各端同一结果的纯函数。

/// 收敛规划的一个输入（只含跨端可见的字段）。
class ConvergenceCollection {
  const ConvergenceCollection({
    required this.id,
    required this.name,
    required this.collectionType,
    required this.origin,
    required this.organizeKey,
    required this.organizeAliases,
    required this.memberWireKeys,
    this.pinnedMemberWireKeys = const <String>{},
  });

  final int id;
  final String name;
  final String collectionType;
  final CollectionOrigin origin;
  final String? organizeKey;
  final Set<String> organizeAliases;

  /// 成员 wire 键（`mediaType NUL wireEntryKey`）。
  final Set<String> memberWireKeys;

  /// 被用户钉住（`pinned_by_user`）的成员 wire 键，[memberWireKeys] 的子集。
  final Set<String> pinnedMemberWireKeys;

  /// 用户合集当败方的前提：还有没被钉住的成员（全钉住 = 用户否决过这次合并）。
  bool get hasUnpinnedMember =>
      memberWireKeys.any((String k) => !pinnedMemberWireKeys.contains(k));

  Set<String> get identityKeys => <String>{
    if (organizeKey != null) organizeKey!,
    ...organizeAliases,
  };

  /// 粗粒度域（只看 wire 成员种类）：书 / 视频 / 游戏。
  Set<String> get wireDomains => <String>{
    for (final String k in memberWireKeys)
      wireDomainOfMediaType(k.substring(0, k.indexOf('\u0000'))),
  };

  bool get participates =>
      origin.isOrganizerManaged ||
      (origin == CollectionOrigin.user &&
          (organizeKey != null || impliedTitleKeys.isNotEmpty));

  /// 没有分组键的用户合集按**名字**推出的标题键（BUG-5889）：名字就是系列名的用户
  /// 合集（「薬屋のひとりごと」）与另一端规则归组器给同一批书建的 playlist 是同一个
  /// 系列，只是用户合集从来没拿到过键。只用于和整理器合集相连（还要成员重叠过半，
  /// 见 [planOrganizeConvergenceWithProposals]），不进 [identityKeys]、不参与
  /// [holdsKey]——不会凭名字把别的用户合集或别名吸收者认成同组。书与漫画在 wire 上
  /// 同为 `epub`，两个域的键都推。只读名字与 wire 成员种类，各端算出同一组键。
  Set<String> get impliedTitleKeys {
    if (origin != CollectionOrigin.user || organizeKey != null) {
      return const <String>{};
    }
    return <String>{
      for (final String d in wireDomains)
        for (final CollectionShelfDomain shelf in _shelfDomainsOfWire(d))
          ?titleOrganizeKey(shelf.name, name),
    };
  }

  /// 本合集算不算持有分组键 [key]：整理器合集认主键与别名，用户合集只认主键。
  bool holdsKey(String key) => origin == CollectionOrigin.user
      ? organizeKey == key
      : identityKeys.contains(key);
}

/// 一次合并：[sourceIds] 并进 [targetId]。
class ConvergenceMerge {
  const ConvergenceMerge({required this.targetId, required this.sourceIds});

  final int targetId;
  final List<int> sourceIds;

  @override
  String toString() => 'ConvergenceMerge($targetId <- $sourceIds)';
}

/// 一条待确认的合并建议：同组的用户合集 [sourceIds] 并进 [targetId]（用户同意才执行）。
class ConvergenceProposal {
  const ConvergenceProposal({required this.targetId, required this.sourceIds});

  final int targetId;
  final List<int> sourceIds;

  @override
  String toString() => 'ConvergenceProposal($targetId <- $sourceIds)';
}

/// 收敛规划的结果：直接执行的合并（败方都是整理器合集）与待确认的合并建议（败方是
/// 用户合集）。
class ConvergencePlan {
  const ConvergencePlan({required this.merges, required this.proposals});

  final List<ConvergenceMerge> merges;
  final List<ConvergenceProposal> proposals;
}

/// 成员种类 → 粗粒度域。书与漫画同为 `epub`，在这一层不分（区分它们要读本机书格式，
/// 各端不一致）；标题键里带着 `<domain>`，重叠又要求共享成员，所以不会错并。
String wireDomainOfMediaType(String mediaType) {
  if (mediaType == MediaKind.video.dbValue) return 'video';
  if (mediaType == MediaKind.game.dbValue) return 'game';
  return 'book';
}

/// 两个整理器合集的成员重叠到这个比例（相对小的一方）就视为同一个系列。
const double kConvergenceOverlapRatio = 0.5;

/// [planOrganizeConvergenceWithProposals] 里直接执行的那部分合并。
List<ConvergenceMerge> planOrganizeConvergence(
  List<ConvergenceCollection> collections,
) => planOrganizeConvergenceWithProposals(collections).merges;

/// 纯函数：从全部合集算出要做的合并与待确认的合并建议。与输入顺序无关、幂等（对
/// 合并执行后再跑一遍合并为空；建议在用户决定前每次都同样产出，由记账去重）。
ConvergencePlan planOrganizeConvergenceWithProposals(
  List<ConvergenceCollection> collections,
) {
  final List<ConvergenceCollection> parts = <ConvergenceCollection>[
    for (final ConvergenceCollection c in collections)
      if (c.participates && c.memberWireKeys.isNotEmpty) c,
  ]..sort(_byStableIdentity);
  final int n = parts.length;
  final List<int> parent = List<int>.generate(n, (int i) => i);
  int find(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  void union(int a, int b) {
    final int ra = find(a);
    final int rb = find(b);
    if (ra != rb) parent[ra < rb ? rb : ra] = ra < rb ? ra : rb;
  }

  // 分组键 → 持有它的参与者（[ConvergenceCollection.holdsKey]：整理器合集认键与
  // 别名；用户合集只认主键——别名只是「吸收过」的去向记录，用户接手的合集被旧
  // 状态并掉又被保下来后，吸收者的别名里留着它的键，不能凭这个把吸收者吞进用户合集）。
  final Map<String, List<int>> byKey = <String, List<int>>{};
  for (int i = 0; i < n; i++) {
    for (final String k in parts[i].identityKeys) {
      if (parts[i].holdsKey(k)) (byKey[k] ??= <int>[]).add(i);
    }
  }
  for (final MapEntry<String, List<int>> e in byKey.entries) {
    final List<int> holders = e.value;
    for (int a = 0; a < holders.length; a++) {
      for (int b = a + 1; b < holders.length; b++) {
        final ConvergenceCollection x = parts[holders[a]];
        final ConvergenceCollection y = parts[holders[b]];
        if (!_sameDomain(x, y)) continue;
        // 用户合集与别的合集相连只认双方主键相同。
        final bool anyUser =
            x.origin == CollectionOrigin.user ||
            y.origin == CollectionOrigin.user;
        if (anyUser && (x.organizeKey != e.key || y.organizeKey != e.key)) {
          continue;
        }
        union(holders[a], holders[b]);
      }
    }
  }
  // 成员重叠：只在两个整理器合集之间（用户合集只认键，不因为碰巧有重叠成员被吞）。
  final Map<String, List<int>> byMember = <String, List<int>>{};
  for (int i = 0; i < n; i++) {
    if (!parts[i].origin.isOrganizerManaged) continue;
    for (final String m in parts[i].memberWireKeys) {
      (byMember[m] ??= <int>[]).add(i);
    }
  }
  final Map<int, Map<int, int>> shared = <int, Map<int, int>>{};
  for (final List<int> holders in byMember.values) {
    for (int a = 0; a < holders.length; a++) {
      for (int b = a + 1; b < holders.length; b++) {
        final Map<int, int> row = shared[holders[a]] ??= <int, int>{};
        row[holders[b]] = (row[holders[b]] ?? 0) + 1;
      }
    }
  }
  shared.forEach((int a, Map<int, int> row) {
    row.forEach((int b, int count) {
      final int smaller =
          parts[a].memberWireKeys.length < parts[b].memberWireKeys.length
          ? parts[a].memberWireKeys.length
          : parts[b].memberWireKeys.length;
      if (count >= smaller * kConvergenceOverlapRatio) union(a, b);
    });
  });

  // 无键用户合集按名字推出的标题键（[ConvergenceCollection.impliedTitleKeys]）：
  // 整理器合集持有这个键、同域、成员重叠过半 → 同一个系列，整理器合集并进用户合集
  // （BUG-5889：一端用户手建「薬屋のひとりごと」合集、另一端规则归组器给同一批书建了
  // 同名 playlist，同步后两张卡并存永不收敛）。只在用户合集与整理器合集之间连；
  // 名字碰巧是系列名但成员不重叠的用户合集不受影响。
  for (int u = 0; u < n; u++) {
    final Set<String> implied = parts[u].impliedTitleKeys;
    if (implied.isEmpty) continue;
    for (int o = 0; o < n; o++) {
      final ConvergenceCollection org = parts[o];
      if (!org.origin.isOrganizerManaged) continue;
      if (org.identityKeys.intersection(implied).isEmpty) continue;
      if (!_sameDomain(parts[u], org) || !_overlapsEnough(parts[u], org)) {
        continue;
      }
      union(u, o);
    }
  }

  final Map<int, List<ConvergenceCollection>> components =
      <int, List<ConvergenceCollection>>{};
  for (int i = 0; i < n; i++) {
    (components[find(i)] ??= <ConvergenceCollection>[]).add(parts[i]);
  }
  final List<ConvergenceMerge> plan = <ConvergenceMerge>[];
  final List<ConvergenceProposal> proposals = <ConvergenceProposal>[];
  for (final List<ConvergenceCollection> group in components.values) {
    if (group.length < 2) continue;
    group.sort(_winnerOrder);
    final ConvergenceCollection winner = group.first;
    final List<int> sources = <int>[
      for (final ConvergenceCollection c in group.skip(1))
        if (c.origin.isOrganizerManaged) c.id,
    ];
    // 用户合集当败方只出建议（等用户同意）；成员全被钉住的（用户否决过）不再提。
    final List<int> userSources = <int>[
      for (final ConvergenceCollection c in group.skip(1))
        if (c.origin == CollectionOrigin.user && c.hasUnpinnedMember) c.id,
    ];
    if (sources.isNotEmpty) {
      plan.add(ConvergenceMerge(targetId: winner.id, sourceIds: sources));
    }
    if (userSources.isNotEmpty) {
      proposals.add(
        ConvergenceProposal(targetId: winner.id, sourceIds: userSources),
      );
    }
  }
  plan.sort(
    (ConvergenceMerge a, ConvergenceMerge b) =>
        a.targetId.compareTo(b.targetId),
  );
  proposals.sort(
    (ConvergenceProposal a, ConvergenceProposal b) =>
        a.targetId.compareTo(b.targetId),
  );
  return ConvergencePlan(merges: plan, proposals: proposals);
}

/// 收敛建议 → 待确认的合并建议（[recordOrganizeProposals] 的输入）。
List<OrganizeProposal> convergenceOrganizeProposals(
  List<ConvergenceProposal> proposals,
) => <OrganizeProposal>[
  for (final ConvergenceProposal p in proposals)
    OrganizeProposal(
      kind: OrganizeProposalKind.merge,
      targetCollectionId: p.targetId,
      sourceCollectionIds: p.sourceIds,
      confidence: AiOrganizeConfidence.high,
      source: 'rule',
    ),
];

/// [OrganizeProposal]s 的记账 trigger：同步后的收敛。
const String kOrganizeConvergenceTrigger = 'convergence';

/// wire 粗粒度域 → 可能的库页域（标题键里的 `<domain>`）。
List<CollectionShelfDomain> _shelfDomainsOfWire(String wireDomain) =>
    switch (wireDomain) {
      'video' => const <CollectionShelfDomain>[CollectionShelfDomain.video],
      'game' => const <CollectionShelfDomain>[CollectionShelfDomain.games],
      _ => const <CollectionShelfDomain>[
        CollectionShelfDomain.books,
        CollectionShelfDomain.manga,
      ],
    };

/// 两个合集共享的 wire 成员数是否达到较小一方的 [kConvergenceOverlapRatio]。
bool _overlapsEnough(ConvergenceCollection a, ConvergenceCollection b) {
  final int shared = a.memberWireKeys.intersection(b.memberWireKeys).length;
  final int smaller = a.memberWireKeys.length < b.memberWireKeys.length
      ? a.memberWireKeys.length
      : b.memberWireKeys.length;
  return shared > 0 && shared >= smaller * kConvergenceOverlapRatio;
}

bool _sameDomain(ConvergenceCollection a, ConvergenceCollection b) =>
    a.wireDomains.intersection(b.wireDomains).isNotEmpty;

/// 输入的稳定序（本地 id 各端不同，不能用）：名字、类型。
int _byStableIdentity(ConvergenceCollection a, ConvergenceCollection b) {
  final int byName = a.name.compareTo(b.name);
  if (byName != 0) return byName;
  return a.collectionType.compareTo(b.collectionType);
}

/// 胜方序：用户合集优先；再按规范分组键（外部 id 键优先、字典序）；没键的排后；
/// 最后按名字 / 类型。全部是跨端可见字段，各端选出同一个胜方。
int _winnerOrder(ConvergenceCollection a, ConvergenceCollection b) {
  final bool aUser = a.origin == CollectionOrigin.user;
  final bool bUser = b.origin == CollectionOrigin.user;
  if (aUser != bUser) return aUser ? -1 : 1;
  final String? ak = a.organizeKey;
  final String? bk = b.organizeKey;
  if (ak != null && bk == null) return -1;
  if (ak == null && bk != null) return 1;
  if (ak != null && bk != null) {
    final int byKey = compareOrganizeKeys(ak, bk);
    if (byKey != 0) return byKey;
  }
  return _byStableIdentity(a, b);
}

/// 同步删掉的一个整理器合集在删除前的快照（[rehomeDissolvedOrganizerCollections]）。
class DissolvedOrganizerCollection {
  const DissolvedOrganizerCollection({
    required this.row,
    required this.members,
    required this.deadKey,
    required this.deadMerged,
  });

  final MediaCollectionRow row;
  final List<MediaCollectionItemRow> members;

  /// 清单里那条删除记录带的分组键（被删的是哪个分组）。
  final String? deadKey;

  /// 那条删除是整理器「并掉」（不是用户删的）。
  final bool deadMerged;
}

/// 同步落盘删掉整理器合集之后调，三种情况：
/// 1. 它的分组键落在某个活合集的键或别名里（被「并掉」了）：本机快照里的成员和吸收过
///    的别名转给那个活合集；
/// 2. 删除记录的分组键与本机这份不同（两个不同系列碰巧同名，合集名是 wire 自然键，
///    一端并掉 / 删掉自己那个会连带删掉另一端那个），或者它是被并掉的、但吸收者还
///    没同步到本机：本机这份按 [disambiguatedOrganizeName] 换个名字、带着原分组键
///    重建——持有它的每台设备算出同一个名字；吸收者到了以后下一轮收敛按键并过去；
/// 3. 同一个分组、是用户删的（不是并掉）：用户拒绝，成员照常回到散条目。
///
/// 为什么需要：各端只看得到部分合集时会选出不同的胜方——A 把 Y 并进 X，同时 B 把
/// Z 并进 Y；A 删 Y 的墓碑到 B 是新闻，B 上 Y 连同刚并进来的 Z 的成员一起消失，
/// 归组就丢了。把成员转给吸收者后，删除只是「换个地方放」，任何顺序都不丢东西。
Future<void> rehomeDissolvedOrganizerCollections(
  FushiDatabase db,
  List<DissolvedOrganizerCollection> dissolved,
) async {
  for (final DissolvedOrganizerCollection d in dissolved) {
    final String? key = d.row.organizeKey;
    if (key == null) continue;
    // 删除记录带的是被删分组的键集合（主键 + 吸收过的别名，见 deleteMediaCollection）。
    final bool sameGroup = decodeOrganizeAliases(d.deadKey).contains(key);
    // 同一个分组、用户删的：拒绝。成员回到散条目，不转给任何持有者——否则等于把
    // 用户删掉的分组部分复活。
    if (sameGroup && !d.deadMerged) continue;
    MediaCollectionRow? target = await collectionHoldingOrganizeKey(db, key);
    if (target == null) {
      final String name = disambiguatedOrganizeName(d.row.name, key);
      // 要新建时先确认至少有一个成员放得进去：全被用户移出过就不建，绝不留一行
      // 空的整理器合集（BUG-5715 复审）。
      final Set<String> nameTombs = await db.collectionMemberTombstoneKeysFor(
        name,
        d.row.collectionType,
      );
      bool placeable = false;
      for (final MediaCollectionItemRow m in d.members) {
        if (!nameTombs.contains(
          await db.collectionMemberTombstoneKeyOf(m.mediaType, m.entryKey),
        )) {
          placeable = true;
          break;
        }
      }
      if (!placeable) continue;
      final int id = await db.createMediaCollection(
        name,
        collectionType: d.row.collectionType,
        origin: CollectionOrigin.parse(d.row.origin),
        organizeKey: key,
      );
      target = await db.getMediaCollectionById(id);
    }
    if (target == null) continue;
    await db.addAllToCollection(
      target.id,
      <CollectionMemberAddition>[
        for (final MediaCollectionItemRow m in d.members)
          CollectionMemberAddition(
            m.mediaType,
            m.entryKey,
            // 成员搬家：「用户亲手放进来」跟着走（v159）。
            pinnedByUser: m.pinnedByUser,
          ),
      ],
      userIntent: false,
      skipTombstoned: true,
    );
    await db.absorbOrganizeIdentity(targetId: target.id, source: d.row);
    await db.carryCollectionContentLanguage(targetId: target.id, source: d.row);
  }
}

/// 键或别名里带 [key] 的活合集（多个时取胜方序最前的，与收敛同口径：整理器合集认
/// 主键与别名，用户合集只认主键）。原盘入库按确定性分组键认回自己的合集也走这里。
Future<MediaCollectionRow?> collectionHoldingOrganizeKey(
  FushiDatabase db,
  String key,
) async {
  // 判据与胜方序都只看合集行自己的字段，不读成员。
  final Map<ConvergenceCollection, MediaCollectionRow> holders =
      <ConvergenceCollection, MediaCollectionRow>{
        for (final MediaCollectionRow row
            in await db.getMediaCollectionsWithOrganizeKey(key))
          _convergenceCollectionOf(row): row,
      }..removeWhere(
        (ConvergenceCollection c, _) => !c.participates || !c.holdsKey(key),
      );
  if (holders.isEmpty) return null;
  return holders[(holders.keys.toList()..sort(_winnerOrder)).first];
}

ConvergenceCollection _convergenceCollectionOf(
  MediaCollectionRow row, {
  Set<String> memberWireKeys = const <String>{},
  Set<String> pinnedMemberWireKeys = const <String>{},
}) => ConvergenceCollection(
  id: row.id,
  name: row.name,
  collectionType: row.collectionType,
  origin: CollectionOrigin.parse(row.origin),
  organizeKey: row.organizeKey,
  organizeAliases: decodeOrganizeAliases(row.organizeAliases),
  memberWireKeys: memberWireKeys,
  pinnedMemberWireKeys: pinnedMemberWireKeys,
);

/// 从库里取收敛输入。
Future<List<ConvergenceCollection>> loadConvergenceCollections(
  FushiDatabase db,
) async {
  final CollectionBookIdentityIndex identities =
      await CollectionBookIdentityIndex.load(db);
  final Map<int, Set<String>> membersById = <int, Set<String>>{};
  final Map<int, Set<String>> pinnedById = <int, Set<String>>{};
  for (final MediaCollectionItemRow item in await db.getAllCollectionItems()) {
    final String wire =
        '${item.mediaType}\u0000'
        '${identities.wireKey(item.mediaType, item.entryKey)}';
    (membersById[item.collectionId] ??= <String>{}).add(wire);
    if (item.pinnedByUser) {
      (pinnedById[item.collectionId] ??= <String>{}).add(wire);
    }
  }
  return <ConvergenceCollection>[
    for (final MediaCollectionRow row in await db.getAllMediaCollections())
      _convergenceCollectionOf(
        row,
        memberWireKeys: membersById[row.id] ?? const <String>{},
        pinnedMemberWireKeys: pinnedById[row.id] ?? const <String>{},
      ),
  ];
}

/// 在本机执行收敛。返回被并掉的合集数。用户合集当败方的那部分不并，记成待确认的
/// 合并建议（自建 trigger 为 [kOrganizeConvergenceTrigger] 的整理运行，同签名已在等确认
/// / 被拒绝的不重复记）。
///
/// 合并走 [mergeMediaCollectionsInto]（`userIntent: false`：不把胜方转成用户的；
/// 跳过胜方里用户移出过的成员）。[notBeforeMs]：败方删除墓碑时刻至少取它（同步后
/// 调用时传「新基线 + 1」，保证删除对下一轮是新闻）。
Future<int> convergeOrganizedCollections(
  FushiDatabase db, {
  int? notBeforeMs,
}) async {
  final ConvergencePlan full = planOrganizeConvergenceWithProposals(
    await loadConvergenceCollections(db),
  );
  if (full.proposals.isNotEmpty) {
    await recordOrganizeProposalsInNewRun(
      db,
      trigger: kOrganizeConvergenceTrigger,
      proposals: convergenceOrganizeProposals(full.proposals),
    );
  }
  final List<ConvergenceMerge> plan = full.merges;
  if (plan.isEmpty) return 0;
  final int now = DateTime.now().millisecondsSinceEpoch;
  final int stamp = notBeforeMs != null && notBeforeMs > now
      ? notBeforeMs
      : now;
  int merged = 0;
  for (final ConvergenceMerge m in plan) {
    merged += await mergeMediaCollectionsInto(
      db,
      targetId: m.targetId,
      sourceIds: m.sourceIds,
      userIntent: false,
      skipTombstonedInTarget: true,
      deletedAt: stamp,
    );
  }
  if (merged > 0) {
    engineLog.logDiagnostic(
      'organizeConvergence',
      'merged $merged collection(s): $plan',
    );
  }
  return merged;
}

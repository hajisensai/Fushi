import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/pages/implementations/collection_name_dialog.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 合集成员行在库页上是否画得出来（[mediaType] 是成员表的 `media_type` 原值）。
typedef CollectionMemberVisibility =
    bool Function(String mediaType, String entryKey);

/// 各合集的成员数：只数 [isMemberVisible] 认可的行（null = 全数），与合集详情页
/// 显示的成员同一口径（BUG-3361）。
Map<int, int> countVisibleCollectionMembers(
  Iterable<MediaCollectionItemRow> items,
  CollectionMemberVisibility? isMemberVisible,
) {
  final Map<int, int> counts = <int, int>{};
  for (final MediaCollectionItemRow item in items) {
    if (isMemberVisible != null &&
        !isMemberVisible(item.mediaType, item.entryKey)) {
      continue;
    }
    counts[item.collectionId] = (counts[item.collectionId] ?? 0) + 1;
  }
  return counts;
}

/// 「加入合集」的共享弹窗：单卡菜单（书架 / 视频库 / 游戏库）与多选栏（书架与漫画库、视频库）
/// 共用，[members] 是要加入的条目，单条 = 长度 1。
///
/// 列出与条目同一库页域的现有合集（名称 + 成员数；所选已全部在里面的合集置灰打勾，只有一部分
/// 在的注明几个），首项「新建合集」走 [showCollectionNameDialog] 命名后创建。建合集与加成员
/// 在一个事务里；已在的跳过，其余按 [members] 给的顺序追加（调用方按标题自然序排好）。落库
/// 统一走 [FushiDatabase.addAllToCollection]（自带成员墓碑清理——重加回被移出的成员不会被同步
/// 复活逻辑吞掉），与多选批量「组合成合集」三档共用同一条 DAO 路径。
///
/// 所选条目跨了库页域（书和视频混在一起）时没有哪个合集装得下它们：提示原因、不弹窗
/// （BUG-2974 的同域规则）。
///
/// 返回是否真的加入了合集（调用方据此刷新分组/网格）。
///
/// [previewCovers]：新建合集时命名弹窗里的封面拼图（批量用）。
/// [isMemberVisible]：成员行在调用方库页上是否真的画得出来（与合集详情页
/// `memberCardBuilder` 同一判据）。成员表没有指向媒体的外键，删掉的书、配对
/// 有声书的伴生行、别的库页的条目都会留下画不出来的行；按原始行数计数，弹窗
/// 写「10 项」、点进合集只有 6 本（BUG-3361）。null = 按原始行数（调用方没有
/// 可见性判据时的旧行为）。
Future<bool> showAddToCollectionDialog({
  required BuildContext context,
  required FushiDatabase database,
  required List<CollectionMemberAddition> members,
  String defaultNewName = '',
  List<Widget> previewCovers = const <Widget>[],
  CollectionMemberVisibility? isMemberVisible,
}) async {
  if (members.isEmpty) return false;
  final CollectionShelfDomain Function(MediaKind, String) domainOf =
      await database.collectionShelfDomainResolver();
  final Set<CollectionShelfDomain> domains = <CollectionShelfDomain>{
    for (final CollectionMemberAddition m in members)
      if (MediaKind.tryParse(m.mediaType) case final MediaKind kind)
        domainOf(kind, m.entryKey),
  };
  if (domains.length != 1) {
    FushiToast.show(
      msg: t.add_to_collection_mixed_libraries,
      severity: ToastSeverity.warning,
    );
    return false;
  }
  if (!context.mounted) return false;
  final Set<(String, String)> wanted = <(String, String)>{
    for (final CollectionMemberAddition m in members) (m.mediaType, m.entryKey),
  };
  final Map<int, int> containedBefore = <int, int>{};
  final _PickedCollection? picked = await _pickCollection(
    context: context,
    database: database,
    domain: domains.single,
    contained: (Iterable<MediaCollectionItemRow> items) {
      for (final MediaCollectionItemRow item in items) {
        if (!wanted.contains((item.mediaType, item.entryKey))) continue;
        containedBefore[item.collectionId] =
            (containedBefore[item.collectionId] ?? 0) + 1;
      }
      return containedBefore;
    },
    selectedCount: wanted.length,
    defaultNewName: defaultNewName,
    previewCovers: previewCovers,
    isMemberVisible: isMemberVisible,
  );
  if (picked == null) return false;
  await database.transaction(() async {
    await database.addAllToCollection(await picked.resolve(database), members);
  });
  FushiToast.show(
    msg: t.batch_add_to_collection_success(
      n: wanted.length - (containedBefore[picked.existingId] ?? 0),
    ),
    severity: ToastSeverity.success,
  );
  return true;
}

/// 合集详情页「移到其他合集」：给一批成员挑目标合集（同库域，BUG-2974 同口径：
/// 按 [domainKind] / [domainEntryKey] 这个代表成员的媒体库取候选），可新建。
/// [currentCollectionId] 显示为已在（不可选）。返回目标合集 id；取消 null。
Future<int?> pickTargetCollectionForMembers({
  required BuildContext context,
  required FushiDatabase database,
  required MediaKind domainKind,
  required String domainEntryKey,
  required int currentCollectionId,
  String defaultNewName = '',
  CollectionMemberVisibility? isMemberVisible,
}) async {
  final CollectionShelfDomain domain = (await database
      .collectionShelfDomainResolver())(domainKind, domainEntryKey);
  if (!context.mounted) return null;
  final _PickedCollection? picked = await _pickCollection(
    context: context,
    database: database,
    domain: domain,
    contained: (Iterable<MediaCollectionItemRow> _) => <int, int>{
      currentCollectionId: 1,
    },
    selectedCount: 1,
    defaultNewName: defaultNewName,
    isMemberVisible: isMemberVisible,
  );
  return picked?.resolve(database);
}

/// 弹窗里挑中的合集：已有的给 id，新建的给名字（落库时才建，取消或失败不留空合集）。
class _PickedCollection {
  const _PickedCollection.existing(int this.existingId) : _newName = null;
  const _PickedCollection.create(String this._newName) : existingId = null;

  final int? existingId;
  final String? _newName;

  Future<int> resolve(FushiDatabase database) async =>
      existingId ?? await database.createMediaCollection(_newName!);
}

/// 列出 [domain] 域的合集让用户挑一个或新建；取消 / 名字被别的库占用返回 null。
///
/// [contained]：各合集里已有所选的几个（合集 id → 个数），达到 [selectedCount] 的置灰。
Future<_PickedCollection?> _pickCollection({
  required BuildContext context,
  required FushiDatabase database,
  required CollectionShelfDomain domain,
  required Map<int, int> Function(Iterable<MediaCollectionItemRow> items)
  contained,
  required int selectedCount,
  required String defaultNewName,
  List<Widget> previewCovers = const <Widget>[],
  CollectionMemberVisibility? isMemberVisible,
}) async {
  // BUG-2974：只列与所选同一库页域的合集（书不见视频合集、漫画不见书合集），
  // 域判据收口在数据层 [FushiDatabase.getMediaCollectionsInDomain]。
  final List<MediaCollectionRow> collections =
      await database.getMediaCollectionsInDomain(domain)
        ..sort(
          (MediaCollectionRow a, MediaCollectionRow b) =>
              a.name.compareTo(b.name),
        );
  final List<MediaCollectionItemRow> allItems = await database
      .getAllCollectionItems();
  if (!context.mounted) return null;

  const int kCreateNewSentinel = -1;
  final int? picked = await showAppDialog<int>(
    context: context,
    builder: (BuildContext dialogContext) => _AddToCollectionDialog(
      collections: collections,
      memberCounts: countVisibleCollectionMembers(allItems, isMemberVisible),
      contained: contained(allItems),
      selectedCount: selectedCount,
      createNewSentinel: kCreateNewSentinel,
    ),
  );
  if (picked == null || !context.mounted) return null;
  if (picked != kCreateNewSentinel) return _PickedCollection.existing(picked);

  final String? name = await showCollectionNameDialog(
    context: context,
    title: t.create_series,
    initialName: defaultNewName,
    previewCovers: previewCovers,
  );
  if (name == null || !context.mounted) return null;
  // BUG-2974：createMediaCollection 按 (名称, 类型) 自然键复用已有行。同名合集若
  // 属于别的库页（如视频合集），复用就等于把书塞进视频合集——两域又混在一起。
  // 本域里已有的同名合集照常复用；别的域占着这个名字就拒绝，让用户换名。
  final MediaCollectionRow? sameName = await database
      .getMediaCollectionByNaturalKey(name, 'collection');
  if (sameName == null) return _PickedCollection.create(name);
  if (collections.any((MediaCollectionRow c) => c.id == sameName.id)) {
    return _PickedCollection.existing(sameName.id);
  }
  FushiToast.show(
    msg: t.collection_name_taken_other_library(name: name),
    severity: ToastSeverity.warning,
  );
  return null;
}

class _AddToCollectionDialog extends StatelessWidget {
  const _AddToCollectionDialog({
    required this.collections,
    required this.memberCounts,
    required this.contained,
    required this.selectedCount,
    required this.createNewSentinel,
  });

  final List<MediaCollectionRow> collections;
  final Map<int, int> memberCounts;

  /// 各合集里已有所选的几个。
  final Map<int, int> contained;
  final int selectedCount;
  final int createNewSentinel;

  String _subtitle(MediaCollectionRow c) {
    final String count = t.series_item_count(n: memberCounts[c.id] ?? 0);
    final int have = contained[c.id] ?? 0;
    return have == 0 || _full(c)
        ? count
        : '$count  ·  ${t.add_to_collection_partly_in(n: have, total: selectedCount)}';
  }

  bool _full(MediaCollectionRow c) => (contained[c.id] ?? 0) >= selectedCount;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiDialogFrame(
      maxWidth: 420,
      maxHeightFactor: 0.74,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.add_to_collection,
        leadingIcon: Icons.collections_bookmark_outlined,
        scrollable: true,
        bodyPadding: EdgeInsets.symmetric(
          horizontal: tokens.spacing.gap,
          vertical: tokens.spacing.gap / 2,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiListItem(
              key: const ValueKey<String>('add_to_collection_create_new'),
              // M3E 行首形状底：新建 = primary 饱和色块，与已有合集区分。
              leading: const FushiListLeadingIcon(
                Icons.add,
                tone: FushiCardTone.primary,
              ),
              title: Text(t.create_series),
              onTap: () => Navigator.pop(context, createNewSentinel),
            ),
            for (final MediaCollectionRow collection in collections)
              FushiListItem(
                key: ValueKey<String>('add_to_collection_${collection.id}'),
                leading: const FushiListLeadingIcon(
                  Icons.collections_bookmark_outlined,
                  shape: FushiLeadingShape.square,
                ),
                title: Text(collection.name),
                subtitle: Text(_subtitle(collection)),
                trailing: _full(collection)
                    ? const FushiIcon(FushiIcons.check)
                    : null,
                // 所选已全部在里面的合集不可重复加入（置灰不可点）。
                onTap: _full(collection)
                    ? null
                    : () => Navigator.pop(context, collection.id),
              ),
          ],
        ),
      ),
    );
  }
}

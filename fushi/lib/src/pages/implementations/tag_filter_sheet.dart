import 'package:drift/drift.dart' show ResultSetImplementation;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/db_backed_provider.dart';
import 'package:fushi/src/media/tags/tag_chips.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/tag_management_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';

final selectedTagIdsProvider = StateProvider<Set<int>>((_) => {});

/// 本文件各标签 provider 的共用装载：标签池或打标表一变就重算，不论是谁写的（标签管理、
/// 批量打标、同步落库、删书级联、ctl / AI 操作）。
Future<T> _loadTagData<T>(
  Ref<AsyncValue<T>> ref,
  Future<T> Function(FushiDatabase db) load,
) {
  final FushiDatabase db = ref.watch(fushiDatabaseProvider);
  return loadFromDatabase<T>(
    ref,
    db: db,
    tables: <ResultSetImplementation<dynamic, dynamic>, DbStamp?>{
      db.bookTags: null,
      db.tagAssignments: null,
    },
    load: () => load(db),
  );
}

final filteredBookIdsProvider = FutureProvider<Set<String>?>((ref) async {
  final tagIds = ref.watch(selectedTagIdsProvider);
  if (tagIds.isEmpty) return null;
  return _loadTagData(
    ref,
    (FushiDatabase db) => db.getBookKeysForAllTags(tagIds),
  );
});

final allTagsProvider = FutureProvider<List<BookTagRow>>((ref) async {
  return _loadTagData(ref, (FushiDatabase db) => db.getAllTags());
});

/// v79 合表后的通用组装：某 kind 的「entryKey → 标签列表」。kind 过滤在 SQL
/// 面（PK 前缀白拿索引；review5-8：书架同屏 watch 三个 kind 的 provider，全表
/// 扫描三遍再 Dart 滤是纯浪费）。
Future<Map<String, List<BookTagRow>>> _tagMapForKind(
  FushiDatabase db,
  TagHostKind kind,
) async {
  final tags = await db.getAllTags();
  final tagById = {for (final t in tags) t.id: t};
  final Map<String, List<BookTagRow>> result = {};
  for (final TagAssignmentRow m in await db.getTagAssignmentsForKind(kind)) {
    final tag = tagById[m.tagId];
    if (tag != null) {
      result.putIfAbsent(m.entryKey, () => []).add(tag);
    }
  }
  return result;
}

final bookTagMapProvider = FutureProvider<Map<String, List<BookTagRow>>>((
  ref,
) async {
  return _loadTagData(
    ref,
    (FushiDatabase db) => _tagMapForKind(db, TagHostKind.epub),
  );
});

/// SRT 书 → 标签列表（v77 起 keyed by SrtBooks.uid，弃本机自增 int id）。
final srtBookTagMapProvider = FutureProvider<Map<String, List<BookTagRow>>>((
  ref,
) async {
  return _loadTagData(
    ref,
    (FushiDatabase db) => _tagMapForKind(db, TagHostKind.srt),
  );
});

/// 合集 → 标签列表（keyed by collectionId）。与 [bookTagMapProvider] 等同形，
/// 共用同一 [BookTags] 标签池。让书架/视频列表里的合集行也能展示已打的标签 chip
/// （详情页早有展示，列表行此前没有——用户实报「打了标签但列表上看不见」）。
final collectionTagMapProvider = FutureProvider<Map<int, List<BookTagRow>>>((
  ref,
) async {
  return _loadTagData(ref, (FushiDatabase db) async {
    final Map<String, List<BookTagRow>> byKey = await _tagMapForKind(
      db,
      TagHostKind.collection,
    );
    return <int, List<BookTagRow>>{
      for (final MapEntry<String, List<BookTagRow>> e in byKey.entries)
        if (collectionIdOfTagEntryKey(e.key) case final int id) id: e.value,
    };
  });
});

/// v77 起返回 srt uid 集合（弃 int id）。
final filteredSrtBookUidsProvider = FutureProvider<Set<String>?>((ref) async {
  final tagIds = ref.watch(selectedTagIdsProvider);
  if (tagIds.isEmpty) return null;
  return _loadTagData(
    ref,
    (FushiDatabase db) => db.getSrtUidsForAllTags(tagIds),
  );
});

/// 视频书 → 标签列表（keyed by bookUid）。与 [bookTagMapProvider] /
/// [srtBookTagMapProvider] 同形，三者共用同一 [BookTags] 标签池。
final videoBookTagMapProvider = FutureProvider<Map<String, List<BookTagRow>>>((
  ref,
) async {
  return _loadTagData(
    ref,
    (FushiDatabase db) => _tagMapForKind(db, TagHostKind.video),
  );
});

/// 当前标签筛选下命中的视频 bookUid 集合（共享 [selectedTagIdsProvider]，与
/// 书架/SRT 联动）；无筛选时返回 null（= 不过滤）。
final filteredVideoBookUidsProvider = FutureProvider<Set<String>?>((ref) async {
  final tagIds = ref.watch(selectedTagIdsProvider);
  if (tagIds.isEmpty) return null;
  return _loadTagData(
    ref,
    (FushiDatabase db) => db.getVideoBookUidsForAllTags(tagIds),
  );
});

/// 游戏 → 用户标签列表（keyed by `galgames.id`）。与 [bookTagMapProvider] /
/// [videoBookTagMapProvider] 同形，共用同一 [BookTags] 标签池（BUG-1113：游戏此前
/// 根本没有映射表，接不进这套共享标签体系）。
///
/// 注意与游戏的**元数据标签**（bgm/vndb 刮削来的字符串，`GalgameEntry.tags`）区分：
/// 那是外部事实、另一条筛选轴，由游戏库筛选面板按名筛，不进这个用户标签池。
final gameTagMapProvider = FutureProvider<Map<String, List<BookTagRow>>>((
  ref,
) async {
  return _loadTagData(
    ref,
    (FushiDatabase db) => _tagMapForKind(db, TagHostKind.game),
  );
});

/// 当前标签筛选下命中的游戏 id 集合（共享 [selectedTagIdsProvider]，与书架 / 视频
/// 联动）；无筛选时返回 null（= 不过滤）。
final filteredGameIdsProvider = FutureProvider<Set<String>?>((ref) async {
  final tagIds = ref.watch(selectedTagIdsProvider);
  if (tagIds.isEmpty) return null;
  return _loadTagData(
    ref,
    (FushiDatabase db) => db.getGameIdsForAllTags(tagIds),
  );
});

/// 含【全部】选中标签的合集 id（无选中标签时 null = 不过滤）。合集卡按此显隐。
final filteredCollectionIdsProvider = FutureProvider<Set<int>?>((ref) async {
  final Set<int> tagIds = ref.watch(selectedTagIdsProvider);
  if (tagIds.isEmpty) return null;
  return _loadTagData(
    ref,
    (FushiDatabase db) => db.getCollectionIdsForAllTags(tagIds),
  );
});

class TagFilterSheet extends ConsumerStatefulWidget {
  const TagFilterSheet({super.key});

  @override
  ConsumerState<TagFilterSheet> createState() => _TagFilterSheetState();
}

class _TagFilterSheetState extends ConsumerState<TagFilterSheet> {
  List<BookTagRow>? _tags;

  @override
  void initState() {
    super.initState();
    _loadTags();
  }

  Future<void> _loadTags() async {
    final db = ref.read(appProvider).database;
    final tags = await db.getAllTags();
    if (mounted) setState(() => _tags = tags);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final selectedIds = ref.watch(selectedTagIdsProvider);
    final bool hasScrollableTags = _tags != null && _tags!.isNotEmpty;

    return FushiModalSheetFrame(
      title: t.tag_filter_title,
      leadingIcon: Icons.sell_outlined,
      scrollable: hasScrollableTags,
      bodyPadding: hasScrollableTags
          ? EdgeInsets.symmetric(horizontal: tokens.spacing.page)
          : EdgeInsets.zero,
      body: _buildBody(context, selectedIds),
      footer: Row(
        children: [
          FushiTextButton(
            onPressed: () {
              Navigator.pop(context);
              Navigator.push(
                context,
                adaptivePageRoute(
                  context: context,
                  builder: (_) => const TagManagementPage(),
                ),
              );
            },
            child: Text(t.tag_manage),
          ),
          const Spacer(),
          if (selectedIds.isNotEmpty)
            FushiTextButton(
              onPressed: () {
                ref.read(selectedTagIdsProvider.notifier).state = {};
              },
              child: Text(t.tag_clear_filter),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, Set<int> selectedIds) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<BookTagRow>? tags = _tags;
    if (tags == null) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacing.page + tokens.spacing.card),
        child: Center(child: adaptiveIndicator(context: context)),
      );
    }
    if (tags.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacing.card + tokens.spacing.gap),
        // 与标签管理页的空状态同一件共享占位（图标 + 文案）。
        child: FushiPlaceholderMessage(
          icon: Icons.label_outline,
          message: t.tag_no_tags_hint,
        ),
      );
    }
    return Wrap(
      spacing: tokens.spacing.gap,
      runSpacing: tokens.spacing.gap / 2,
      children: tags.map((tag) {
        final isSelected = selectedIds.contains(tag.id);
        // 与库页标签栏同一枚 M3E 彩色 filter chip（Apple 下玻璃胶囊 + 色点）。
        return FushiTagToggleChip(
          state: isSelected ? TagCheckState.all : TagCheckState.none,
          color: Color(tag.colorValue),
          label: tag.name,
          onTap: () {
            final bool selected = !isSelected;
            final current = Set<int>.from(ref.read(selectedTagIdsProvider));
            if (selected) {
              current.add(tag.id);
            } else {
              current.remove(tag.id);
            }
            ref.read(selectedTagIdsProvider.notifier).state = current;
          },
        );
      }).toList(),
    );
  }
}

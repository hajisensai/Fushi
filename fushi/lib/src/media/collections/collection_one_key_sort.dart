import 'package:fushi_engine/media/collections/book_series_key.dart'
    show BookVolumeOrder;
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi/src/mining/metadata/galgame_metadata_merge.dart'
    show GalgameCustomData;
import 'package:fushi_core/fushi_core.dart';

/// 排序一个合集成员所需的最小事实：显示标题、导入时刻、身份键。
///
/// 身份键只用于**平局兜底**：标题与导入时刻都相同时，若不再比一个稳定的键，
/// `List.sort`（非稳定排序）会让这些条目每次落盘顺序都可能不同。
typedef CollectionSortMeta = ({String title, int importedAt, String key});

/// 合集「一键整理」的**比较规则**——唯一真相源。
///
/// 三个入口（书架网格详情页 / 视频合集详情页 / 三库页合集右键菜单）共用本函数，
/// 各自只负责把成员翻译成 [CollectionSortMeta]（元数据来源天然不同：网格详情页与
/// 右键菜单要现查四表，视频详情页的成员行已经在内存里）。**规则**收口在这里，
/// 「怎么拿到标题」不强行收口——那是 IO，不是规则。
///
/// - [byTitle]：按卷号（[BookVolumeOrder]：系列 → 卷号 → 话号 → 正篇先于
///   同卷特典册 → natural 书名，卷1 < 卷2 < 卷10），平局比导入时刻，再平局比身份键——
///   与合集详情页「按卷号」视图同一判据，「存为手动顺序」落盘的就是看到的序；
/// - 否则按导入时刻旧→新，平局比名称，再平局比身份键。
///
/// [volumeOrder] 是用整个合集的书名建的卷序（没写卷号的第 1 卷要对照兄弟卷才认得
/// 出）；不传时两个书名各按自己解析。
int compareCollectionMembers(
  CollectionSortMeta a,
  CollectionSortMeta b, {
  required bool byTitle,
  BookVolumeOrder? volumeOrder,
}) {
  if (byTitle) {
    final int byName = (volumeOrder ?? BookVolumeOrder(const <String>[]))
        .compare(a.title, b.title);
    if (byName != 0) return byName;
    final int byTime = a.importedAt.compareTo(b.importedAt);
    return byTime != 0 ? byTime : a.key.compareTo(b.key);
  }
  final int byTime = a.importedAt.compareTo(b.importedAt);
  if (byTime != 0) return byTime;
  final int byName = naturalCompare(a.title, b.title);
  return byName != 0 ? byName : a.key.compareTo(b.key);
}

/// 批量「组合成合集」落盘前，把**本次待加入**的成员排成自然序
/// （`卷1 < 卷2 < 卷10`、`S01E02 < S01E10`），而不是用户的点选顺序。
///
/// 此前三个库页都直接按选择集（`Set<String>`，迭代序 = 点选/框选顺序）逐条
/// `addToCollection`，sortIndex 就此定型：用户框选一整季建出来的合集，「选集」
/// 列表是乱序的（E09、E10、E07、E12…），必须再手动跑一次「一键整理」才正常
/// （BUG-1436）。规则复用「一键整理·按卷号」的 [BookVolumeOrder]，两条路径同序；
/// [books] 为 false（视频库页）时不认「没写卷号的第 1 卷」，那是书名的文法。
///
/// 只排**本次批次**——并入既有合集时不动已有成员的相对序（那可能是用户手动拖拽
/// 排好的，重排即破坏）。标题相同则保持输入序：`List.sort` 非稳定排序，装饰上
/// 原始下标兜底，同名成员的落盘顺序才是确定的。
List<T> sortNewCollectionMembersNaturally<T>(
  List<T> items, {
  required String Function(T) titleOf,
  bool books = true,
}) {
  final List<({T item, String title, int index})> decorated =
      <({T item, String title, int index})>[
        for (int i = 0; i < items.length; i++)
          (item: items[i], title: titleOf(items[i]), index: i),
      ];
  final BookVolumeOrder order = BookVolumeOrder(<String>[
    if (books)
      for (final ({T item, String title, int index}) d in decorated) d.title,
  ]);
  decorated.sort((
    ({T item, String title, int index}) a,
    ({T item, String title, int index}) b,
  ) {
    final int byName = order.compare(a.title, b.title);
    return byName != 0 ? byName : a.index.compareTo(b.index);
  });
  return <T>[
    for (final ({T item, String title, int index}) d in decorated) d.item,
  ];
}

/// 合集「一键整理」在**库页右键菜单 / 书架网格详情页**的实现：成员行只有身份键，
/// 故标题 / 导入时间从 epub / srt / galgames / videoBooks 四表现查；查不到的成员
/// （孤儿 / 对端未知种类）按 `(entryKey, 0)` 兜底排序，不 throw。游戏标题取用户
/// 覆盖名（customDataJson.name）优先；视频改名直接写 `videoBooks.title`，raw 列
/// 即显示名。
///
/// 排序规则本身走共享的 [compareCollectionMembers]。落盘走
/// [FushiDatabase.reorderCollectionItems]，库页合集行 / 播放器换集读同一
/// `getCollectionItems`，落盘即同序。
Future<List<MediaCollectionItemRow>> sortedCollectionRows({
  required FushiDatabase db,
  required List<MediaCollectionItemRow> rows,
  required bool byTitle,
}) async {
  final Map<String, ({String title, int importedAt})> meta =
      await loadCollectionMemberMeta(db);
  ({String title, int importedAt}) metaOf(MediaCollectionItemRow r) =>
      meta['${r.mediaType}|${r.entryKey}'] ??
      (title: r.entryKey, importedAt: 0);
  CollectionSortMeta sortMetaOf(MediaCollectionItemRow r) {
    final ({String title, int importedAt}) m = metaOf(r);
    return (
      title: m.title,
      importedAt: m.importedAt,
      key: '${r.mediaType}|${r.entryKey}',
    );
  }

  final BookVolumeOrder volumeOrder = BookVolumeOrder(<String>[
    for (final MediaCollectionItemRow r in rows)
      if (isBookCollectionMember(r.mediaType)) metaOf(r).title,
  ]);
  return List<MediaCollectionItemRow>.of(rows)..sort(
    (MediaCollectionItemRow a, MediaCollectionItemRow b) =>
        compareCollectionMembers(
          sortMetaOf(a),
          sortMetaOf(b),
          byTitle: byTitle,
          volumeOrder: volumeOrder,
        ),
  );
}

/// 合集成员 [mediaType] 是不是书（EPUB / PDF / 漫画 / 字幕书），即参与「没写卷号的
/// 第 1 卷」判定的那些；视频、游戏的标题不按书名文法认。
bool isBookCollectionMember(String mediaType) =>
    mediaType == MediaKind.epub.dbValue || mediaType == MediaKind.srt.dbValue;

/// 合集详情页「成员排序方式」的每合集偏好键前缀（值 = `CollectionMemberSort.name`）。
///
/// 没有这条偏好时详情页默认按**卷号**（[BookVolumeOrder]）排——成员表的 sortIndex 是
/// 加入顺序（逐本加入 / 目录自动合集按扫描序），不是用户排出来的序；只有用户
/// 明确选过「手动」、拖拽过或「存为手动顺序 / 一键整理」落过盘，才写 `manual`，
/// 此后默认走手动序。键里是本机合集自增 id，属于设备本地状态，不进 Profile 快照
/// （见 偏好键登记表 `kFushiPrefRegistry`）。
const String kCollectionDetailSortPrefPrefix = 'collection_detail_sort_';

/// 合集 [collectionId] 的详情页排序偏好键。
String collectionDetailSortPrefKey(int collectionId) =>
    '$kCollectionDetailSortPrefPrefix$collectionId';

/// 偏好里「用户保存过手动顺序」的取值。
const String kCollectionDetailManualSortValue = 'manual';

/// 从库页合集右键菜单触发的一键整理：取成员 → [sortedCollectionRows] →
/// 一次落盘 sortIndex。成员少于 2 个时无序可整，直接返回（不空写库）。
Future<void> applyCollectionOneKeySort({
  required FushiDatabase db,
  required int collectionId,
  required bool byTitle,
}) async {
  final List<MediaCollectionItemRow> rows = await db.getCollectionItems(
    collectionId,
  );
  if (rows.length < 2) return;
  final List<MediaCollectionItemRow> next = await sortedCollectionRows(
    db: db,
    rows: rows,
    byTitle: byTitle,
  );
  await db.reorderCollectionItems(collectionId, <CollectionMemberKey>[
    for (final MediaCollectionItemRow r in next)
      (mediaType: r.mediaType, entryKey: r.entryKey),
  ]);
  // 一键整理落盘的就是用户要的手动序：详情页此后默认按手动序展示。
  await db.setPref(
    collectionDetailSortPrefKey(collectionId),
    kCollectionDetailManualSortValue,
  );
}

/// 合集成员的标题 / 导入时刻（键 = `'<mediaType>|<entryKey>'`），从 epub / srt /
/// galgames / videoBooks 四表现查。一键整理与合集详情页（搜索 / 卷号 / 添加时间
/// 排序）共用这一份，两处同口径。
Future<Map<String, ({String title, int importedAt})>> loadCollectionMemberMeta(
  FushiDatabase db,
) async {
  final List<EpubBookMeta> epubs = await db.getEpubBookMetas();
  final List<SrtBookRow> srts = await db.getAllSrtBooks();
  final List<GalgameRow> games = await db.getAllGalgames();
  final List<VideoBookRow> videos = await db.allVideoBooks();
  return <String, ({String title, int importedAt})>{
    // v83：成员表 epub entryKey = `epub_books.uid`，meta 直接按行内 uid 建键
    // （uid 为空的异常行回退 bookKey）。透传成员行（远端-only 书，entryKey =
    // 对端 bookKey）本地无行可查，落调用方的 `(entryKey, 0)` 兜底——刻意如此。
    for (final EpubBookMeta r in epubs)
      MediaKind.epub.compositeKey(r.uid.isNotEmpty ? r.uid : r.bookKey): (
        title: r.title,
        importedAt: r.importedAt,
      ),
    for (final SrtBookRow r in srts)
      MediaKind.srt.compositeKey(r.uid): (
        title: r.title,
        importedAt: r.importedAt,
      ),
    for (final GalgameRow r in games)
      MediaKind.game.compositeKey(r.id): (
        title: GalgameCustomData.decode(r.customDataJson).name ?? r.name,
        importedAt: r.addedAt,
      ),
    for (final VideoBookRow r in videos)
      MediaKind.video.compositeKey(r.bookUid): (
        title: r.title,
        // v57 起 importedAt 才有真值；旧数据 null 按 0（最旧）兜底。
        importedAt: r.importedAt ?? 0,
      ),
  };
}

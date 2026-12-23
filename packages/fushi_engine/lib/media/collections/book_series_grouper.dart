import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart'
    show
        BooleanExpressionOperators,
        ResultSetImplementation,
        TableUpdate,
        TableUpdateQuery;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_series.dart';
import 'package:fushi_engine/epub/epub_series_backfill.dart';
import 'package:fushi_engine/foundation/isolating_commit.dart';
import 'package:fushi_engine/media/collections/book_series_key.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi_engine/models/content_language.dart';
import 'package:fushi_engine/sync/override_title_lookup.dart';

/// 在线漫画描述符类型标记（写进 `sourceMetadata`，永不变；同
/// `leaderboard/local_shelf.dart`）。在线漫画一行就是一整部作品，不按卷归组。
const Set<String> _onlineMangaMarkers = <String>{
  'hibiki-online-manga',
  'hibiki-mihon',
};

/// 一次归组的可核对结果。
typedef BookSeriesGroupSummary = ({
  List<int> createdCollectionIds,
  List<int> updatedCollectionIds,
});

/// 书架 / 漫画库分卷 → 系列合集（视频 `VideoFolderGroupCoordinator` 的书籍对应物）。
///
/// 一卷 = 一张书架卡：本地 EPUB / PDF / 漫画一行；EPUB 配对的有声书在书架上显示成
/// SRT 卡，所以它的 SRT 行与 EPUB 行一起进合集；无 EPUB 的纯字幕书自成一卷。
///
/// - 漫画与小说分属两个书架，「够不够建合集」按书架分开算；
/// - 已经在任何合集里的卷不动——用户手动整理过的归属优先；
/// - 目标合集：已有 ≥2 个同系列成员的合集（不论名字 / 类型，用户手建的也算）→
///   同名 playlist → 同系列 ≥2 卷时新建 playlist；
/// - 用户删过的同名合集不复活（合集级墓碑）；用户移出过的卷不再加回（成员墓碑，
///   EPUB 按合集 wire 键、SRT 按 uid 比对）；
/// - 合集内主系列各卷按卷号 → natural 书名排（番外原位，见 [BookSeriesOrder.orderOf]）；
///   用户手动排过（`orderUpdatedAt > 0`）不重排。
///
/// 幂等：重复调用结果不变。生产代码不直接调它，走 [BookSeriesGrouping.settle]：
/// 归组的输入没变过就不重跑。
class BookSeriesGrouper {
  const BookSeriesGrouper(this._database);

  final FushiDatabase _database;

  Future<BookSeriesGroupSummary> groupAll() async {
    final List<int> created = <int>[];
    final List<int> updated = <int>[];
    // 存量书补读 OPF 系列声明（每本只读一次）；之后导入的书由导入器直接写。
    await backfillEpubSeries(_database);
    // 书架折叠与系列归组前，先收口滞留的 EPUB 透传 bookKey / 同书双行成员，避免
    // 误判为散书而拆散合集或重复插行。
    await _database.reconcileEpubCollectionMemberKeys();
    // 存量已脱离的配对有声书补齐继承原书所属合集（一条集合查询，稳态空集），确保
    // 下面加载成员与卷序自愈能一次看到完整成员。
    final List<int> pairedSrtBackfilled = await _database
        .inheritPairedSrtCollections();
    final List<_Volume> volumes = await _loadVolumes();
    final Map<String, _Volume> byMember = <String, _Volume>{
      for (final _Volume v in volumes)
        for (final _Member m in v.members) m.id: v,
    };
    // 只读与本机分卷相关的成员行（互联 host 每次出书单都调本方法）。成员表可以远大于
    // 本机书架——在线源 / 播放列表合集挂着成千上万本机不存在的集数（实测 3180 合集、
    // 8.5 万行）；旧实现整表物化后再逐合集 / 逐系列线性扫，是 O(合集 × 成员) 的秒级
    // 热点。这里先按分卷成员键取命中行，再只取命中合集的全部成员：
    // - [seriesItems]：分卷成员所在的成员行，供「已在合集里」与「已有同系列成员的
    //   合集」判定（两处本来只认能映射到分卷的行）；
    // - [itemsByCollection]：含分卷成员的合集 → 本合集全部成员行，供卷序自愈。没有
    //   分卷成员的合集 [BookSeriesOrder.orderOf] 必判不定序，本来就不会被自愈。
    // 两份都在归组写库前读好，与旧实现「先读快照、归组时改过的合集不再自愈」同序。
    final List<MediaCollectionItemRow> seriesItems = await _itemsForMembers(
      byMember.keys,
    );
    final Set<String> inCollection = <String>{
      for (final MediaCollectionItemRow i in seriesItems)
        '${i.mediaType}|${i.entryKey}',
    };
    final Map<int, List<MediaCollectionItemRow>> itemsByCollection =
        await _database.getItemsOfCollections(<int>{
          for (final MediaCollectionItemRow i in seriesItems) i.collectionId,
        });
    final Map<String, List<_Volume>> loose = <String, List<_Volume>>{};
    for (final _Volume v in volumes) {
      if (v.members.any((m) => inCollection.contains(m.id))) continue;
      loose.putIfAbsent(v.groupKey, () => <_Volume>[]).add(v);
    }
    final List<MediaCollectionRow> collections =
        (await _database.getAllMediaCollections())
          ..sort((a, b) => a.id.compareTo(b.id));
    // 同名 playlist 一趟预取（与 getMediaCollectionByNaturalKey 同判据：名字精确
    // 相等、取 id 最小者）；归组这一轮要新建的由 [_planSeries] 补进来。
    final Map<String, _SeriesTarget> playlistByName = <String, _SeriesTarget>{};
    final Map<int, _SeriesTarget> targetById = <int, _SeriesTarget>{};
    for (final MediaCollectionRow c in collections) {
      final _SeriesTarget target = targetById[c.id] = _SeriesTarget.existing(c);
      if (c.collectionType == 'playlist') {
        playlistByName.putIfAbsent(c.name, () => target);
      }
    }
    if (loose.isNotEmpty) {
      final Map<String, int> holderBySeries = _collectionsHoldingSeries(
        seriesItems,
        byMember,
      );
      final _BookTombstones tombstones = await _loadTombstones();
      // 先在内存里依次定好每个系列进哪个合集（后面的系列看得到前面要新建的），再按块
      // 写：查询与写入不随系列数涨。
      final Set<_SeriesTarget> targets = <_SeriesTarget>{
        for (final MapEntry<String, List<_Volume>> group in loose.entries)
          ?_planSeries(
            group.value,
            targetById[holderBySeries[group.key]],
            playlistByName,
            tombstones,
          ),
      };
      await commitInBlocks(
        targets.toList(growable: false),
        commit: (List<_SeriesTarget> block) =>
            _database.transaction(() => _writeSeries(block, byMember)),
      );
      for (final _SeriesTarget t in targets) {
        (t.draft == null ? updated : created).add(t.id!);
      }
    }
    // 已有的规则合集名里的 slug 也规整（vECncM6f8Y 合入前按旧口径建的合集）。
    final Set<String> playlistNames = playlistByName.keys.toSet();
    for (final MediaCollectionRow c in collections) {
      if (created.contains(c.id)) continue;
      final List<MediaCollectionItemRow>? members = itemsByCollection[c.id];
      if (members == null) continue;
      if (await _healSlugName(c, members, byMember, playlistNames) &&
          !updated.contains(c.id)) {
        updated.add(c.id);
      }
    }
    final BookSeriesOrder order = BookSeriesOrder._(byMember);
    final Map<int, List<CollectionMemberKey>> healed =
        <int, List<CollectionMemberKey>>{};
    for (final MediaCollectionRow c in collections) {
      if (created.contains(c.id) || updated.contains(c.id)) continue;
      final List<MediaCollectionItemRow>? members = itemsByCollection[c.id];
      if (members == null) continue; // 无分卷成员：不可能被定序。
      if (_healedSeriesOrder(c, members, order)
          case final List<CollectionMemberKey> sorted) {
        healed[c.id] = sorted;
      }
    }
    await _database.reorderCollectionsAutomatically(healed);
    updated.addAll(healed.keys);
    for (final int id in pairedSrtBackfilled) {
      if (!created.contains(id) && !updated.contains(id)) {
        updated.add(id);
      }
    }
    return (
      createdCollectionIds: List<int>.unmodifiable(created),
      updatedCollectionIds: List<int>.unmodifiable(updated),
    );
  }

  /// 每批 IN 列表的上限（远低于 SQLite 32766 个绑定变量的默认上限）。
  static const int _inChunk = 500;

  /// `'<mediaType>|<entryKey>'` 成员键对应的全部成员行，与
  /// [FushiDatabase.getAllCollectionItems] 同一全序（collectionId → sortIndex →
  /// entryKey → mediaType）——「已有同系列成员的合集」平票时取先出现者，依赖这个序。
  Future<List<MediaCollectionItemRow>> _itemsForMembers(
    Iterable<String> memberIds,
  ) async {
    final Map<String, List<String>> keysByType = <String, List<String>>{};
    for (final String id in memberIds) {
      final int bar = id.indexOf('|');
      keysByType
          .putIfAbsent(id.substring(0, bar), () => <String>[])
          .add(id.substring(bar + 1));
    }
    final List<MediaCollectionItemRow> out = <MediaCollectionItemRow>[];
    for (final MapEntry<String, List<String>> e in keysByType.entries) {
      for (int i = 0; i < e.value.length; i += _inChunk) {
        final List<String> chunk = e.value.sublist(
          i,
          i + _inChunk > e.value.length ? e.value.length : i + _inChunk,
        );
        out.addAll(
          await (_database.select(_database.mediaCollectionItems)..where(
                (t) => t.mediaType.equals(e.key) & t.entryKey.isIn(chunk),
              ))
              .get(),
        );
      }
    }
    return out..sort(_compareItemRows);
  }

  static int _compareItemRows(
    MediaCollectionItemRow a,
    MediaCollectionItemRow b,
  ) {
    final int c = a.collectionId.compareTo(b.collectionId);
    if (c != 0) return c;
    final int s = a.sortIndex.compareTo(b.sortIndex);
    if (s != 0) return s;
    final int k = a.entryKey.compareTo(b.entryKey);
    return k != 0 ? k : a.mediaType.compareTo(b.mediaType);
  }

  Future<List<_Volume>> _loadVolumes() async {
    final List<_Volume> out = <_Volume>[];
    final Map<String, _Volume> byBookKey = <String, _Volume>{};
    // 书架卡上显示的是「改名覆盖 ?? 原书名」，归组也按它：用户把
    // `… Karakai-Jouzu-Takagi-san-02` 改成 `… 2` 就是为了让它归组（vECncM6f8Y），
    // 以前这里只读 `epub_books.title` 原名，改名对归组毫无作用、重启也不变。
    final Map<String, OverrideTitleEntry> overrides =
        await readOverrideTitlesByBookKey(_database);
    // novel-9：归组只要身份 / 书名 / 格式 / sourceMetadata，走瘦投影，不把每本
    // 几十到几百 KB 的章节与目录 JSON 整表拉出来。
    for (final EpubBookSeriesFacts book
        in await _database.getEpubBookSeriesFacts()) {
      if (isOnlineMangaSourceMetadata(book.sourceMetadata)) continue;
      final String title = overrides[book.bookKey]?.title ?? book.title;
      // 包里声明的系列优先（n4KC1azJvw：每卷副标题不同、书名里没有系列线索的作品
      // 只能靠它），没有声明才按书名启发式。
      final EpubSeries? declared = decodeEpubSeriesMetadata(
        book.sourceMetadata,
      );
      final BookSeriesKey? key = declared != null
          ? declaredBookSeriesKey(
              name: declared.name,
              index: declared.index,
              title: title,
            )
          : parseBookSeriesKey(title);
      if (key == null) continue;
      final _Volume v = _Volume(
        title: title,
        key: key,
        shelf: BookFormat.parseOrEpub(book.format) == BookFormat.manga
            ? 'manga'
            : 'book',
        members: <_Member>[
          _Member(
            MediaKind.epub,
            book.uid,
            collectionBookWireKey(
              bookKey: book.bookKey,
              sourceMetadata: book.sourceMetadata,
            ),
          ),
        ],
        language: contentLanguageKey(book.language),
      );
      out.add(v);
      byBookKey[book.bookKey] = v;
    }
    for (final SrtBookRow srt in await _database.getAllSrtBooks()) {
      final _Member member = _Member(MediaKind.srt, srt.uid, srt.uid);
      final _Volume? paired = srt.bookKey.isEmpty
          ? null
          : byBookKey[srt.bookKey];
      if (paired != null) {
        paired.members.add(member);
        continue;
      }
      final BookSeriesKey? key = parseBookSeriesKey(srt.title);
      if (key == null) continue;
      out.add(
        _Volume(
          title: srt.title,
          key: key,
          shelf: 'book',
          members: <_Member>[member],
          language: contentLanguageKey(srt.language),
        ),
      );
    }
    _markLanguageSplits(out);
    return out;
  }

  /// 定一个系列进哪个合集，把要加的成员记在上面；没有成员放得进去返回 null。[holder] 是
  /// 已有同系列成员的合集（见 [_collectionsHoldingSeries]）。只定不写，写在 [_writeSeries]。
  _SeriesTarget? _planSeries(
    List<_Volume> volumes,
    _SeriesTarget? holder,
    Map<String, _SeriesTarget> playlistByName,
    _BookTombstones tombstones,
  ) {
    _SeriesTarget? target = holder;
    // 合集名用规整过 slug 的可读系列名；同名 playlist / 删除墓碑新旧两种名字都认
    // （规整前建的同名合集、用户删过的旧名合集不因改口径而重复 / 复活）。
    final _Volume first = volumes.first;
    // 按语言分开的系列：语言未知的卷不知道该归哪个版本，留在书架上不猜。
    if (first.splitByLanguage && first.language.isEmpty) return null;
    // 合集名带语言（「化物語 (zh)」），两个版本不会因同名被并进同一个 playlist。
    final String suffix = first.splitByLanguage ? ' (${first.language})' : '';
    final String rawName = '${first.key.seriesTitle}$suffix';
    final String name = '${readableSeriesTitle(first.key.seriesTitle)}$suffix';
    target ??= playlistByName[name] ?? playlistByName[rawName];
    if (target == null && volumes.length < 2) return null;
    final Set<String> removed =
        tombstones.removedMembers[(
          name: target?.name ?? name,
          type: target?.collectionType ?? 'playlist',
        )] ??
        const <String>{};
    // 用户移出过的卷不放回。一卷都放不进去就到此为止——尤其不先建行：用户把系列
    // 合集移空（行已移空自删、只剩移出墓碑）后再归组，先建行再逐卷跳过会留下一行
    // 空的规则合集（BUG-5715 复审）。
    final List<_Member> toAdd = <_Member>[
      for (final _Volume v in volumes)
        for (final _Member m in v.members)
          if (!removed.contains('${m.kind.dbValue}|${m.tombstoneKey}')) m,
    ];
    if (toAdd.isEmpty) return null;
    if (target == null) {
      if (tombstones.deletedPlaylists.contains(name) ||
          tombstones.deletedPlaylists.contains(rawName)) {
        return null;
      }
      target = playlistByName[name] = _SeriesTarget.create(
        MediaCollectionDraft(
          name,
          collectionType: 'playlist',
          // v124（AI 整理库 spec §6）：规则建的合集归整理器管，分组键与 AI 整理同一
          // 口径（系列名折叠），日文书 AI 给出的原名与它一致时天然认成一个。
          origin: CollectionOrigin.rule,
          organizeKey: titleOrganizeKey(
            volumes.first.shelf == 'manga'
                ? CollectionShelfDomain.manga.name
                : CollectionShelfDomain.books.name,
            name,
          ),
        ),
      );
    }
    target.groupKeys.add(first.groupKey);
    target.joining.addAll(<CollectionMemberAddition>[
      for (final _Member m in toAdd) CollectionMemberAddition.of(m.kind, m.uid),
    ]);
    return target;
  }

  /// 把定好的归属一次写完：建合集、加成员、给用户没手动排过的合集定卷序。调用方已开事务。
  ///
  /// 卷序：本系列的卷在它们自己占的位置里按卷号（无卷号当第 0 卷）→ natural 书名排，
  /// 同卷的 EPUB 与 SRT 相邻；其余成员（番外 / 别的系列 / 别的种类 / 解析不出的）原位
  /// 不动——与卷序自愈 [BookSeriesOrder.orderOf] 同一条槽位规则（[_orderSeriesInPlace]）。
  Future<List<void>> _writeSeries(
    List<_SeriesTarget> targets,
    Map<String, _Volume> byMember,
  ) async {
    final List<_SeriesTarget> creating = <_SeriesTarget>[
      for (final _SeriesTarget t in targets)
        if (t.draft != null) t,
    ];
    final List<int> ids = await _database.createMediaCollections(
      <MediaCollectionDraft>[for (final _SeriesTarget t in creating) t.draft!],
    );
    for (int i = 0; i < creating.length; i++) {
      creating[i].id = ids[i];
    }
    await _database.addAllToCollections(<int, List<CollectionMemberAddition>>{
      for (final _SeriesTarget t in targets) t.id!: t.joining,
    }, userIntent: false);
    final Map<int, _SeriesTarget> sorting = <int, _SeriesTarget>{
      for (final _SeriesTarget t in targets)
        if (!t.orderedByUser) t.id!: t,
    };
    final Map<int, List<CollectionMemberKey>> orders =
        <int, List<CollectionMemberKey>>{};
    for (final MapEntry<int, List<MediaCollectionItemRow>> e
        in (await _database.getItemsOfCollections(sorting.keys)).entries) {
      List<CollectionMemberKey> members = <CollectionMemberKey>[
        for (final MediaCollectionItemRow i in e.value)
          (mediaType: i.mediaType, entryKey: i.entryKey),
      ];
      for (final String groupKey in sorting[e.key]!.groupKeys) {
        members = _orderSeriesInPlace(
          members,
          byMember,
          (_Volume v) => v.groupKey == groupKey,
        );
      }
      orders[e.key] = members;
    }
    await _database.reorderCollectionsAutomatically(orders);
    return List<void>.filled(targets.length, null);
  }

  /// 规则归组器建的合集名若是带 slug 的系列名（[readableSeriesTitle] 能规整），
  /// 改成可读名；返回是否改了。
  ///
  /// 只动「仍归规则管」（`origin == rule`，用户改过名 / 加减过成员就转成 `user`，
  /// 永不再动）、名字正是其中 ≥2 卷的系列名（确是本归组器起的名）的 playlist；
  /// 可读名已被别的 playlist 占用或被用户删过（合集级墓碑）时不改。改名走
  /// [FushiDatabase.renameMediaCollection]（`userIntent: false`，不把来源转成
  /// `user`），与手动改名同样维护跨端合集同步墓碑。
  Future<bool> _healSlugName(
    MediaCollectionRow collection,
    List<MediaCollectionItemRow> items,
    Map<String, _Volume> byMember,
    Set<String> playlistNames,
  ) async {
    if (collection.collectionType != 'playlist' ||
        CollectionOrigin.parse(collection.origin) != CollectionOrigin.rule) {
      return false;
    }
    final String pretty = readableSeriesTitle(collection.name);
    if (pretty.isEmpty || pretty == collection.name) return false;
    final Set<_Volume> named = <_Volume>{
      for (final MediaCollectionItemRow i in items)
        if (byMember['${i.mediaType}|${i.entryKey}'] case final _Volume v
            when v.key.seriesTitle == collection.name)
          v,
    };
    if (named.length < 2 || playlistNames.contains(pretty)) return false;
    if (await _database.hasCollectionDeletionTombstone(pretty, 'playlist')) {
      return false;
    }
    await _database.renameMediaCollection(
      collection.id,
      pretty,
      userIntent: false,
    );
    playlistNames
      ..remove(collection.name)
      ..add(pretty);
    return true;
  }

  /// 系列键 → 已有 ≥2 个同系列（同书架）成员的合集，取成员最多者（并列取 [items] 里
  /// 先出现的）。只有一卷碰巧在主题合集（如「百合」）里不算，免得把整套书拉进去。
  ///
  /// 成员行一趟扫完给全部系列用：逐系列各扫一遍是「系列数 × 成员数」。
  static Map<String, int> _collectionsHoldingSeries(
    List<MediaCollectionItemRow> items,
    Map<String, _Volume> byMember,
  ) {
    final Map<String, Map<int, Set<_Volume>>> hits =
        <String, Map<int, Set<_Volume>>>{};
    for (final MediaCollectionItemRow i in items) {
      final _Volume? v = byMember['${i.mediaType}|${i.entryKey}'];
      if (v == null) continue;
      hits
          .putIfAbsent(v.groupKey, () => <int, Set<_Volume>>{})
          .putIfAbsent(i.collectionId, () => <_Volume>{})
          .add(v);
    }
    final Map<String, int> best = <String, int>{};
    hits.forEach((String series, Map<int, Set<_Volume>> byCollection) {
      int most = 1;
      byCollection.forEach((int id, Set<_Volume> volumes) {
        if (volumes.length <= most) return;
        most = volumes.length;
        best[series] = id;
      });
    });
    return best;
  }

  /// 归组要看的移出 / 删除墓碑，各一条查询取全：逐系列各查一次会让满架单卷书每次
  /// 归组打出与系列数相同的查询。
  Future<_BookTombstones> _loadTombstones() async {
    final Map<({String name, String type}), Set<String>> removed =
        <({String name, String type}), Set<String>>{};
    for (final CollectionMemberTombstoneRow r
        in await (_database.select(_database.collectionMemberTombstones)..where(
              (t) => t.mediaType.isIn(<String>[
                MediaKind.epub.dbValue,
                MediaKind.srt.dbValue,
              ]),
            ))
            .get()) {
      removed
          .putIfAbsent((
            name: r.collectionName,
            type: r.collectionType,
          ), () => <String>{})
          .add('${r.mediaType}|${r.entryKey}');
    }
    final List<CollectionMemberTombstoneRow> deleted =
        await (_database.select(_database.collectionMemberTombstones)..where(
              (t) =>
                  t.collectionType.equals('playlist') &
                  t.mediaType.equals(
                    FushiDatabase.collectionTombstoneSentinel,
                  ) &
                  t.entryKey.equals(FushiDatabase.collectionTombstoneSentinel),
            ))
            .get();
    return (
      removedMembers: removed,
      deletedPlaylists: <String>{
        for (final CollectionMemberTombstoneRow r in deleted) r.collectionName,
      },
    );
  }

  /// 自愈已有系列合集的卷序（用户实报：17 卷的合集里第 2 卷排在最后，首页续读
  /// 读完第 2 卷就以为整套读完、不推第 3 卷）。手动「建系列 / 并入合集」按选择
  /// 顺序尾插，不经 [_writeSeries]；这里在之后任一次归组时补排。
  ///
  /// 只动用户没手动排过（`orderUpdatedAt == 0`）、且 [BookSeriesOrder.orderOf]
  /// 能定序的合集（纯系列，或主系列 + 番外——BUG-3923 用户实报「安達としまむら」合集混了
  /// 一本 SS，旧判据要求整张合集同一系列键，整张不排，阅读器卷 chip 行照存储的
  /// 乱序显示）；顺序已对时返回 null、不写库。合集同步合并时走同一判据
  /// （`loadBookSeriesRuleOrder`），本地与共享清单不会各持一序来回翻。
  /// [collectionItems] 是本合集的成员行（[groupAll] 预先分好桶）。
  List<CollectionMemberKey>? _healedSeriesOrder(
    MediaCollectionRow collection,
    List<MediaCollectionItemRow> collectionItems,
    BookSeriesOrder order,
  ) {
    if (collection.orderUpdatedAt != 0) return null;
    final List<MediaCollectionItemRow> rows =
        List<MediaCollectionItemRow>.of(collectionItems)
          ..sort((MediaCollectionItemRow a, MediaCollectionItemRow b) {
            // 与 getCollectionItems 同一全序（sortIndex → entryKey → mediaType）。
            final int s = a.sortIndex.compareTo(b.sortIndex);
            if (s != 0) return s;
            final int k = a.entryKey.compareTo(b.entryKey);
            return k != 0 ? k : a.mediaType.compareTo(b.mediaType);
          });
    final List<CollectionMemberKey> current = <CollectionMemberKey>[
      for (final MediaCollectionItemRow i in rows)
        (mediaType: i.mediaType, entryKey: i.entryKey),
    ];
    final List<CollectionMemberKey>? sorted = order.orderOf(current);
    return sorted == null || _sameMemberOrder(current, sorted) ? null : sorted;
  }
}

/// 一次归组里若干系列要进的那个合集：已有的，或要新建的（[draft] 有值，建好后回填 [id]）。
class _SeriesTarget {
  _SeriesTarget.existing(MediaCollectionRow row)
    : name = row.name,
      collectionType = row.collectionType,
      orderedByUser = row.orderUpdatedAt != 0,
      draft = null,
      id = row.id;

  _SeriesTarget.create(MediaCollectionDraft this.draft)
    : name = draft.name,
      collectionType = draft.collectionType,
      orderedByUser = false;

  final String name;
  final String collectionType;
  final bool orderedByUser;
  final MediaCollectionDraft? draft;
  int? id;
  final Set<String> groupKeys = <String>{};
  final List<CollectionMemberAddition> joining = <CollectionMemberAddition>[];
}

/// 归组要尊重的墓碑：用户移出过的书成员（按合集自然键分组，元素
/// `'<mediaType>|<墓碑键>'`）与删过的同名 playlist。
typedef _BookTombstones = ({
  Map<({String name, String type}), Set<String>> removedMembers,
  Set<String> deletedPlaylists,
});

/// 系列归组的唯一生产入口：归组结果是书架表的派生状态，输入变过才重算。
///
/// 书架页每次重载、互联对端每次要书单都得保证「归组已跟上」，但不该每次都把整套归组
/// （十几条查询 + 逐卷解析书名）跑一遍。[settle] 只在 [BookSeriesGrouper.groupAll]
/// 读过的任一张表变过之后才跑；没变过只付一条 `PRAGMA data_version` 核对（别的进程 /
/// 连接写同一个库文件，本连接收不到表更新通知）。
///
/// 每个 [FushiDatabase] 一份状态（[of]），随库实例回收。
class BookSeriesGrouping {
  BookSeriesGrouping._(this._database) {
    _database
        .tableUpdates(
          TableUpdateQuery.onAllTables(
            <ResultSetImplementation<dynamic, dynamic>>[
              _database.epubBooks,
              _database.srtBooks,
              _database.mediaCollections,
              _database.mediaCollectionItems,
              _database.collectionMemberTombstones,
              _database.collectionBookAliases,
            ],
          ),
        )
        .listen((Set<TableUpdate> _) => _libraryGeneration++);
    _database
        .tableUpdates(TableUpdateQuery.onTable(_database.preferences))
        .listen((Set<TableUpdate> _) => _preferenceGeneration++);
  }

  static final Expando<BookSeriesGrouping> _byDatabase =
      Expando<BookSeriesGrouping>('BookSeriesGrouping');

  static BookSeriesGrouping of(FushiDatabase database) =>
      _byDatabase[database] ??= BookSeriesGrouping._(database);

  static const BookSeriesGroupSummary _unchanged = (
    createdCollectionIds: <int>[],
    updatedCollectionIds: <int>[],
  );

  final FushiDatabase _database;
  int _libraryGeneration = 0;

  /// 偏好写得很勤（任何设置都算），单独记：只有它变时先比改名覆盖，没动就不重跑。
  int _preferenceGeneration = 0;
  _SettledInputs? _settled;
  Future<void>? _running;

  /// 保证系列归组已反映当前书架；返回本次调用新建 / 改动的合集（没变过则为空）。
  ///
  /// 归组跑到一半又有写入（含它自己建合集的写入）时不记成「已跟上」，下次再跑一遍
  /// 收敛；抛错同样不记。并发调用排队，轮到时重新核对。
  Future<BookSeriesGroupSummary> settle() async {
    while (_running != null) {
      await _running;
    }
    final Completer<void> turn = Completer<void>();
    _running = turn.future;
    try {
      return await _settleExclusive();
    } finally {
      _running = null;
      turn.complete();
    }
  }

  Future<BookSeriesGroupSummary> _settleExclusive() async {
    final int library = _libraryGeneration;
    final int preferences = _preferenceGeneration;
    final int dataVersion = await _readDataVersion();
    final _SettledInputs? settled = _settled;
    if (settled != null &&
        settled.library == library &&
        settled.dataVersion == dataVersion &&
        (settled.preferences == preferences ||
            await _titleOverrides() == settled.titleOverrides) &&
        !(settled.seriesBackfillPending &&
            await backfillEpubSeries(_database) > 0)) {
      _settled = (
        library: library,
        preferences: preferences,
        dataVersion: dataVersion,
        titleOverrides: settled.titleOverrides,
        seriesBackfillPending: settled.seriesBackfillPending,
      );
      return _unchanged;
    }
    _settled = null;
    final String titleOverrides = await _titleOverrides();
    final BookSeriesGroupSummary summary = await BookSeriesGrouper(
      _database,
    ).groupAll();
    // 正文目录不在（外置数据根没挂上）的书没读到系列声明：盘挂回来不写库，得逐次再试。
    final bool pending =
        (await _database.getEpubBooksMissingSourceMetadata()).isNotEmpty;
    _settled = (
      library: library,
      preferences: preferences,
      dataVersion: dataVersion,
      titleOverrides: titleOverrides,
      seriesBackfillPending: pending,
    );
    return summary;
  }

  Future<int> _readDataVersion() async =>
      (await _database
              .customSelect(
                'SELECT data_version AS v FROM pragma_data_version()',
              )
              .getSingle())
          .read<int>('v');

  /// 改名覆盖的内容（归组按显示名解析系列）。
  Future<String> _titleOverrides() async => jsonEncode(<String, String>{
    for (final MapEntry<String, OverrideTitleEntry> e
        in (await readOverrideTitlesByBookKey(_database)).entries)
      e.key: e.value.title,
  });
}

/// 上一次归组跑完时的输入。
typedef _SettledInputs = ({
  int library,
  int preferences,
  int dataVersion,
  String titleOverrides,
  bool seriesBackfillPending,
});

/// 书系列合集的规则卷序判据（[BookSeriesGrouper] 归组自愈与合集同步合并共用一份，
/// 不各写一套：两边判据一有出入，本地自愈与同步落盘就会各持一序、每轮来回翻）。
///
/// 成员键是**本地**键域（epub = `epub_books.uid`，srt = uid），与合集成员表一致。
class BookSeriesOrder {
  BookSeriesOrder._(this._byMember);

  /// 读一次本机书架（EPUB / PDF / 漫画 + SRT），建好成员 → 分卷索引。
  static Future<BookSeriesOrder> load(FushiDatabase db) async {
    final List<_Volume> volumes = await BookSeriesGrouper(db)._loadVolumes();
    return BookSeriesOrder._(<String, _Volume>{
      for (final _Volume v in volumes)
        for (final _Member m in v.members) m.id: v,
    });
  }

  final Map<String, _Volume> _byMember;

  /// [members]（当前顺序）是「规则能定序」的系列合集时，返回按卷号排好的顺序
  /// （可能与输入相同）；否则 null（不定序，调用方保持原序）。
  ///
  /// 能定序 = 每个成员都是本机书架上同一书架的分卷、成员键无重复，且能认出唯一的
  /// **主系列**：卷数最多的系列键（并列 = 认不出），至少 2 卷、位置（卷号 + 话号）互不
  /// 重复、至多一卷两者皆无（当第 1 卷）；其余成员都是它的**番外**——系列键以主系列键开头
  /// （「安達としまむらSS」「志乃と恋 外伝」「X 三巻」）。没写卷号、只有副标题的第 1 卷
  /// 算主系列（[impliedFirstVolumeSeries]）。混了别的系列 / 本机没有的书
  /// （透传成员）的合集不碰：本机认不全，交给持有全套书的一端或 AI 排序。
  ///
  /// 排法（[_orderSeriesInPlace]）：主系列各卷在它们**自己占的位置**里按卷号排，
  /// 番外原位不动。番外该插在哪一卷后面规则判不出（外传 / SS 常按出版时间夹在卷
  /// 之间），那是 AI 排序的活：AI 只在锚点（有卷号的卷）之间放置判不出的成员、
  /// 落盘不置手动标记；这里若把番外挪到固定位置（如全部殿后），每次归组都会把 AI
  /// 放好的位置冲掉、再触发一轮 AI，来回翻。槽位排法对 AI 的结果是不动点，对自己
  /// 也幂等。纯系列合集（无番外）所有位置都是主系列的，结果只取决于成员集合，
  /// 不取决于输入顺序；同卷多个成员（EPUB + SRT）按种类 → 成员键排，是全序，
  /// 不受 `List.sort` 不稳定影响。
  List<CollectionMemberKey>? orderOf(List<CollectionMemberKey> members) {
    final Set<String> seen = <String>{};
    final Set<_Volume> volumes = <_Volume>{};
    for (final CollectionMemberKey m in members) {
      final String id = '${m.mediaType}|${m.entryKey}';
      if (!seen.add(id)) return null;
      final _Volume? v = _byMember[id];
      if (v == null) return null;
      volumes.add(v);
    }
    if (volumes.length < 2) return null;
    if (volumes.map((_Volume v) => v.shelf).toSet().length != 1) return null;
    // 同系列看各卷已定的系列键（书名启发式或包里声明的系列），不再从书名重解析：
    // 声明了系列的卷书名里未必有系列线索。第 1 卷没写卷号、只有副标题时它的键带着
    // 副标题，归回主系列（与「按卷号」视图同一判据），不当番外留在原位。
    final List<_Volume> volumeList = volumes.toList(growable: false);
    final Map<int, String> firsts = impliedFirstVolumeSeries(<BookSeriesKey?>[
      for (final _Volume v in volumeList) v.key,
    ]);
    final Map<_Volume, String> seriesOf = <_Volume, String>{
      for (int i = 0; i < volumeList.length; i++)
        volumeList[i]: firsts[i] ?? volumeList[i].key.key,
    };
    final Map<String, List<_Volume>> bySeries = <String, List<_Volume>>{};
    for (final _Volume v in volumeList) {
      bySeries.putIfAbsent(seriesOf[v]!, () => <_Volume>[]).add(v);
    }
    String? main;
    int best = 0;
    bool tied = false;
    for (final MapEntry<String, List<_Volume>> e in bySeries.entries) {
      if (e.value.length > best) {
        main = e.key;
        best = e.value.length;
        tied = false;
      } else if (e.value.length == best) {
        tied = true;
      }
    }
    if (main == null || tied || best < 2) return null;
    final String mainKey = main;
    // 其余系列键都得是主系列的番外（键以主系列键开头）；别的系列一律不碰。
    for (final String key in bySeries.keys) {
      if (key != mainKey && !key.startsWith(mainKey)) return null;
    }
    // 位置 = 卷号 + 话号 + 同话分段（按话发布的漫画只有话号，见
    // [BookSeriesKey.episode]）。
    final List<BookSeriesPosition?> positions = <BookSeriesPosition?>[
      for (final _Volume v in bySeries[mainKey]!) bookSeriesPosition(v.key),
    ];
    if (positions.where((Object? p) => p == null).length > 1) return null;
    if (positions.toSet().length != positions.length) return null;
    // 无卷号的分册（`XYZ (上)`）与带卷号的卷混在一起：分册排在哪一卷前后说不准，不
    // 自愈（只有上 / 中 / 下自己时次序是确定的，BUG-5400）。
    final List<_Volume> mainVolumes = bySeries[mainKey]!;
    if (mainVolumes.any((_Volume v) => v.key.volume != null) &&
        mainVolumes.any(
          (_Volume v) => v.key.volume == null && v.key.split > 0,
        )) {
      return null;
    }
    return _orderSeriesInPlace(
      members,
      _byMember,
      (_Volume v) => seriesOf[v] == mainKey,
    );
  }
}

/// 槽位规则：[members] 里 [isMain] 的分卷成员占的那些位置，按 [_compareMembers]
/// 重新填入这些成员；其余成员（番外 / 本机认不出的）原位不动。
List<CollectionMemberKey> _orderSeriesInPlace(
  List<CollectionMemberKey> members,
  Map<String, _Volume> byMember,
  bool Function(_Volume v) isMain,
) {
  bool inMain(CollectionMemberKey m) {
    final _Volume? v = byMember['${m.mediaType}|${m.entryKey}'];
    return v != null && isMain(v);
  }

  final List<CollectionMemberKey> sorted =
      <CollectionMemberKey>[
        for (final CollectionMemberKey m in members)
          if (inMain(m)) m,
      ]..sort(
        (CollectionMemberKey a, CollectionMemberKey b) =>
            _compareMembers(a, b, byMember),
      );
  int next = 0;
  return <CollectionMemberKey>[
    for (final CollectionMemberKey m in members)
      if (inMain(m)) sorted[next++] else m,
  ];
}

bool _sameMemberOrder(
  List<CollectionMemberKey> a,
  List<CollectionMemberKey> b,
) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 按卷号（无卷号当第 0 卷）→ 话号 → 同话分段（[compareBookSeriesPosition]）→
/// natural 书名 → 种类 → 成员键排；同卷的 EPUB 与 SRT 相邻。末位成员键让同卷同种类（同卷只有一个 EPUB，并列只出在配了多条 SRT 时）
/// 也有确定先后：SRT uid 即 wire 键、跨端稳定，各端排出同一个序；不用行 id（各端不同）。
int _compareMembers(
  CollectionMemberKey a,
  CollectionMemberKey b,
  Map<String, _Volume> byMember,
) {
  final _Volume va = byMember['${a.mediaType}|${a.entryKey}']!;
  final _Volume vb = byMember['${b.mediaType}|${b.entryKey}']!;
  final int c = compareBookSeriesPosition(va.key, vb.key);
  if (c != 0) return c;
  final int t = naturalCompare(va.title, vb.title);
  if (t != 0) return t;
  final int k = a.mediaType.compareTo(b.mediaType);
  return k != 0 ? k : a.entryKey.compareTo(b.entryKey);
}

/// 合集成员：[uid] 是成员行键，[tombstoneKey] 是移出墓碑的键域（EPUB = wire 键）。
class _Member {
  const _Member(this.kind, this.uid, this.tombstoneKey);

  final MediaKind kind;
  final String uid;
  final String tombstoneKey;

  String get id => '${kind.dbValue}|$uid';
}

/// 一卷 = 书架上一张卡（EPUB 有声书是 EPUB + SRT 两个成员）。
class _Volume {
  _Volume({
    required this.title,
    required this.key,
    required this.shelf,
    required this.members,
    this.language = '',
  });

  final String title;
  final BookSeriesKey key;

  /// 'manga' | 'book'：两个书架分开判「同系列」。
  final String shelf;
  final List<_Member> members;

  /// 本卷内容语言的主语言子标签（[contentLanguageKey]），未知为空串。
  final String language;

  /// 同系列（同书架、同系列名）的卷带着两种以上已知语言（BUG-5286：日文版与台版
  /// 《化物語》同名）：按语言分成各自的系列。只有一种已知语言的系列不分（语言为空
  /// 的卷照旧并进去），与修复前逐字节一致。由 [_markLanguageSplits] 设置。
  bool splitByLanguage = false;

  String get seriesKey => '$shelf|${key.key}';

  String get groupKey =>
      splitByLanguage ? '$seriesKey|lang:$language' : seriesKey;
}

/// 给带两种以上已知语言的系列打上 [_Volume.splitByLanguage]。
void _markLanguageSplits(List<_Volume> volumes) {
  final Map<String, Set<String>> languages = <String, Set<String>>{};
  for (final _Volume v in volumes) {
    if (v.language.isEmpty) continue;
    languages.putIfAbsent(v.seriesKey, () => <String>{}).add(v.language);
  }
  for (final _Volume v in volumes) {
    v.splitByLanguage = (languages[v.seriesKey]?.length ?? 0) > 1;
  }
}

/// 在线漫画（Mihon / mokuro 在线源的书架条目）：不归组、不交 AI 整理——它们的
/// 「卷」是在线章节容器，不是本地书。
bool isOnlineMangaSourceMetadata(String? sourceMetadata) {
  if (sourceMetadata == null) return false;
  try {
    final Object? value = jsonDecode(sourceMetadata);
    return value is Map<String, dynamic> &&
        _onlineMangaMarkers.contains(value['type']);
  } on FormatException {
    return false;
  }
}

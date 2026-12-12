// 单本书 / 漫画 / 字幕书 / 游戏的刮削资料与附加图（schema v155；v187 段 8 附加图来源锁）。
// 表语义见 tables.dart 的 [ItemScrapeMeta] / [ItemImages]。
part of 'database.dart';

/// [ItemScrapeMeta] / [ItemImages] 收的宿主种类：视频有自己的刮削宿主
/// （[VideoScrapeMeta] / [MediaImages]），不进这两张表。
const Set<MediaKind> kItemScrapeMediaKinds = <MediaKind>{
  MediaKind.epub,
  MediaKind.srt,
  MediaKind.game,
};

void _checkItemScrapeKind(MediaKind kind) {
  if (!kItemScrapeMediaKinds.contains(kind)) {
    throw ArgumentError.value(
      kind,
      'mediaType',
      'item scrape data only covers epub / srt / game',
    );
  }
}

mixin _FushiDbItemScrape on _$FushiDatabase {
  /// 条目刮削资料 / 附加图变了（任何写入者：刮削写回、控制通道脚本、删书清行）。
  /// 库页的批量预取映射据此重载；同 [watchCollectionTablesChanged] 用手动
  /// [StreamController] + [tableUpdates]，不用 drift keyed `.watch()`（BUG-834）。
  Stream<void> watchItemScrapeChanged() {
    late final StreamController<void> controller;
    StreamSubscription<void>? updatesSub;
    controller = StreamController<void>(
      onListen: () {
        updatesSub =
            tableUpdates(
              TableUpdateQuery.onAllTables(
                <ResultSetImplementation<dynamic, dynamic>>[
                  itemScrapeMeta,
                  itemImages,
                ],
              ),
            ).listen((_) {
              if (!controller.isClosed) controller.add(null);
            });
      },
      onCancel: () async {
        await updatesSub?.cancel();
      },
    );
    return controller.stream;
  }

  // ── item_scrape_meta ───────────────────────────────────────────────

  /// 写入 / 整行覆盖一个条目的刮削资料（重刮即替换；`mediaType` 只收
  /// [kItemScrapeMediaKinds]）。
  Future<void> upsertItemScrapeMeta(ItemScrapeMetaCompanion meta) {
    final MediaKind? kind = MediaKind.tryParse(meta.mediaType.value);
    if (kind == null) {
      throw ArgumentError.value(meta.mediaType.value, 'mediaType');
    }
    _checkItemScrapeKind(kind);
    return into(itemScrapeMeta).insertOnConflictUpdate(meta);
  }

  Future<ItemScrapeMetaRow?> getItemScrapeMeta(
    MediaKind mediaType,
    String entryKey,
  ) =>
      (select(itemScrapeMeta)..where(
            ($ItemScrapeMetaTable t) =>
                t.mediaType.equals(mediaType.dbValue) &
                t.entryKey.equals(entryKey),
          ))
          .getSingleOrNull();

  /// 全表（库页批量预取，调用方按 (mediaType, entryKey) 内存分桶）。
  Future<List<ItemScrapeMetaRow>> getAllItemScrapeMeta() =>
      select(itemScrapeMeta).get();

  /// 删一个条目的刮削资料（不动附加图）。返回删除行数。
  Future<int> deleteItemScrapeMeta(MediaKind mediaType, String entryKey) =>
      (delete(itemScrapeMeta)..where(
            ($ItemScrapeMetaTable t) =>
                t.mediaType.equals(mediaType.dbValue) &
                t.entryKey.equals(entryKey),
          ))
          .go();

  // ── item_images ────────────────────────────────────────────────────

  /// 某条目的附加图（kind 组内按 position 升序）。
  Future<List<ItemImageRow>> getItemImages(
    MediaKind mediaType,
    String entryKey,
  ) =>
      (select(itemImages)
            ..where(
              ($ItemImagesTable t) =>
                  t.mediaType.equals(mediaType.dbValue) &
                  t.entryKey.equals(entryKey),
            )
            ..orderBy([
              ($ItemImagesTable t) => OrderingTerm(expression: t.kind),
              ($ItemImagesTable t) => OrderingTerm(expression: t.position),
            ]))
          .get();

  /// 某一种附加图的全部行（库页只要 backdrop / logo 时不拉整表）。
  Future<List<ItemImageRow>> getItemImagesOfKind(MediaImageKind kind) =>
      (select(itemImages)
            ..where(($ItemImagesTable t) => t.kind.equals(kind.dbValue))
            ..orderBy([
              ($ItemImagesTable t) => OrderingTerm(expression: t.position),
            ]))
          .get();

  /// 全表附加图（文件回收的保留集）。
  Future<List<ItemImageRow>> getAllItemImages() => select(itemImages).get();

  /// 某条目某一种附加图里有没有用户亲手选的（v187 段 8 `user_chosen`）：刮削写入前
  /// 先问一句，省掉注定被跳过的下载。最终裁决仍在
  /// [replaceItemImageSlot] 的事务里。
  Future<bool> hasUserChosenItemImage(
    MediaKind mediaType,
    String entryKey,
    MediaImageKind kind,
  ) async {
    final ItemImageRow? row =
        await (select(itemImages)
              ..where(
                ($ItemImagesTable t) =>
                    t.mediaType.equals(mediaType.dbValue) &
                    t.entryKey.equals(entryKey) &
                    t.kind.equals(kind.dbValue) &
                    t.userChosen.equals(true),
              )
              ..limit(1))
            .getSingleOrNull();
    return row != null;
  }

  /// 某条目某一种附加图（一格）的**唯一**写入口：换成 [images]（按顺序成为 position
  /// 0..n；空 = 清空），新行的来源锁记为 [userChosen]。
  ///
  /// 一个事务里依次：读这一格当前的行 → [yieldToUserChosen]（刮削口径）且已有用户
  /// 亲手选的图（v187 段 8 来源锁）就整格让路 → [when] 拿当前那张（position 最小）判断，
  /// 返回 false 就不写 → 删旧行、插新行 → [materialize] 让新行指着的文件就位。返回是否写了。
  ///
  /// 文件就位放在**改行之后、同一个事务里**：改行先拿到库的写锁，受管文件回收器
  /// （`ManagedFileKeeper`，第 3 批 D3）的删除事务要同一把锁，所以「判断文件已在、复用」
  /// 与「回收器判断没人引用、删掉它」不会交错——批量贴图复用同一张共用文件时，不会出现
  /// 行指着一个刚被回收的文件。[materialize] 抛错（源不是完整图片）整个事务回滚，旧图
  /// 不动。被换下的旧文件不由这里删：库触发器释放引用，引用数归零后由回收器删。
  Future<bool> replaceItemImageSlot({
    required MediaKind mediaType,
    required String entryKey,
    required MediaImageKind kind,
    required List<({StoredPath path, String? sourceUrl})> images,
    required bool userChosen,
    required bool yieldToUserChosen,
    bool Function(ItemImageRow? current)? when,
    Future<void> Function()? materialize,
  }) {
    _checkItemScrapeKind(mediaType);
    if (kind != MediaImageKind.backdrop && images.length > 1) {
      throw ArgumentError.value(
        images.length,
        'images',
        'only backdrop allows more than one image',
      );
    }
    return transaction(() async {
      final List<ItemImageRow> old = await _itemImageSlot(
        mediaType,
        entryKey,
        kind,
      );
      if (yieldToUserChosen && old.any((ItemImageRow r) => r.userChosen)) {
        return false;
      }
      if (when != null && !when(_firstItemImage(old))) return false;
      await (delete(itemImages)..where(
            ($ItemImagesTable t) =>
                t.mediaType.equals(mediaType.dbValue) &
                t.entryKey.equals(entryKey) &
                t.kind.equals(kind.dbValue),
          ))
          .go();
      for (int i = 0; i < images.length; i++) {
        await into(itemImages).insert(
          ItemImagesCompanion.insert(
            mediaType: mediaType.dbValue,
            entryKey: entryKey,
            kind: kind.dbValue,
            position: Value<int>(i),
            path: images[i].path,
            sourceUrl: Value<String?>(images[i].sourceUrl),
            userChosen: Value<bool>(userChosen),
          ),
        );
      }
      if (materialize != null) await materialize();
      return true;
    });
  }

  /// 在库写锁下读某条目某一种附加图的当前那张（position 最小）并交给 [body]：期间这一格
  /// 换不掉、它指着的文件也不会被回收器删（回收器的删除事务要同一把写锁）。撤销快照
  /// 复制当前文件用。
  Future<T> withItemImageSlotLocked<T>({
    required MediaKind mediaType,
    required String entryKey,
    required MediaImageKind kind,
    required Future<T> Function(ItemImageRow? current) body,
  }) {
    _checkItemScrapeKind(mediaType);
    return transaction(() async {
      // 空写先拿写锁（与回收器的 lockForReclaim 同一手法），之后的读与 [body] 都在锁内。
      await customStatement(
        'UPDATE item_images SET position = position WHERE 0',
      );
      return body(
        _firstItemImage(await _itemImageSlot(mediaType, entryKey, kind)),
      );
    });
  }

  Future<List<ItemImageRow>> _itemImageSlot(
    MediaKind mediaType,
    String entryKey,
    MediaImageKind kind,
  ) =>
      (select(itemImages)..where(
            ($ItemImagesTable t) =>
                t.mediaType.equals(mediaType.dbValue) &
                t.entryKey.equals(entryKey) &
                t.kind.equals(kind.dbValue),
          ))
          .get();

  /// 宿主删除时清它的刮削资料与附加图行（逻辑外键无 cascade；删书 / 删字幕书 /
  /// 删游戏路径在自己的事务里调用）。返回被删图行的文件路径，供调用方回收。
  Future<List<StoredPath>> deleteItemScrapeDataFor(
    MediaKind mediaType,
    Iterable<String> entryKeys,
  ) => transaction(() => _purgeItemScrapeRows(this, mediaType, entryKeys));
}

/// [_FushiDbItemScrape.deleteItemScrapeDataFor] 的实体：顶层函数，好让删书 /
/// 删字幕书 / 删游戏所在的其它 mixin 在**自己的事务里**直接调（mixin 之间没有
/// `on` 依赖）。返回被删图行的文件路径。
Future<List<StoredPath>> _purgeItemScrapeRows(
  _$FushiDatabase db,
  MediaKind mediaType,
  Iterable<String> entryKeys,
) async {
  final List<String> keys = entryKeys.toSet().toList(growable: false);
  if (keys.isEmpty) return const <StoredPath>[];
  final List<StoredPath> paths = <StoredPath>[];
  // 与合集成员批删同量级的块，避开 999 绑定变量上限。
  for (int start = 0; start < keys.length; start += 500) {
    final List<String> chunk = keys.sublist(
      start,
      start + 500 > keys.length ? keys.length : start + 500,
    );
    final List<ItemImageRow> rows =
        await (db.select(db.itemImages)..where(
              ($ItemImagesTable t) =>
                  t.mediaType.equals(mediaType.dbValue) &
                  t.entryKey.isIn(chunk),
            ))
            .get();
    paths.addAll(rows.map((ItemImageRow r) => r.path));
    await (db.delete(db.itemImages)..where(
          ($ItemImagesTable t) =>
              t.mediaType.equals(mediaType.dbValue) & t.entryKey.isIn(chunk),
        ))
        .go();
    await (db.delete(db.itemScrapeMeta)..where(
          ($ItemScrapeMetaTable t) =>
              t.mediaType.equals(mediaType.dbValue) & t.entryKey.isIn(chunk),
        ))
        .go();
  }
  return paths;
}

/// [rows] 里 position 最小的那行（一格的「当前那张」）；空为 null。
ItemImageRow? _firstItemImage(List<ItemImageRow> rows) {
  ItemImageRow? first;
  for (final ItemImageRow row in rows) {
    if (first == null || row.position < first.position) first = row;
  }
  return first;
}

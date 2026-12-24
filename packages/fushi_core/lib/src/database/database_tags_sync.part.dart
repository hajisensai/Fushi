// 标签全域 / CSS 与揭开状态同步 / 删除传播 / Profile / 基线 / v16 重键（God 类拆分 2026-08：part+mixin，仓库 reader_fushi
// part 先例；mixin 是真类成员——可被测试子类 override、虚分派正常
// （extension 方案在此翻车过）；私有 mixin 不进公共 API 面。
part of 'database.dart';

/// 对端清单里一个宿主（已换算成本机键）带来的全部标记
/// （[_FushiDbTagsSync.mergeRemoteHostMarks]）。
typedef RemoteHostMarks = ({
  TagHostKind kind,
  String entryKey,
  TagClockSet tags,
  MediaPrivacyClock? privacy,
  MediaNsfwClock? nsfw,
  MediaLockClock? locked,
});

/// 标签的一个宿主（墓碑域由 [tagTombstoneDomainOf] 从 kind 推导）。
typedef _TagHost = ({TagHostKind kind, String entryKey});

mixin _FushiDbTagsSync on _$FushiDatabase, _FushiDbInfra {
  Set<String> lockedMusicPluginIds();

  Future<Set<int>> _lockedMusicSourceIds() async => <int>{
    for (final MediaSourceRow source
        in await (select(mediaSources)..where(
              ($MediaSourcesTable t) =>
                  t.mediaKind.equals(SourceLibraryKind.music.dbValue),
            ))
            .get())
      if (source.isMusicLocked) source.id,
  };

  /// 本机来源（含空目录）及插件使用本机口令，配对设备不得发送或替换该凭据。
  Future<bool> hasLocalMusicLocks() async =>
      (await _lockedMusicSourceIds()).isNotEmpty ||
      lockedMusicPluginIds().isNotEmpty;

  /// 来源继承的上锁不能由单张专辑或配对设备的解除操作削弱。
  Future<Set<String>> lockedMusicSourceAlbumUids() async {
    final Set<int> ids = await _lockedMusicSourceIds();
    if (ids.isEmpty) return <String>{};
    final List<TypedResult> rows =
        await (selectOnly(musicTracks, distinct: true)
              ..addColumns(<Expression<Object>>[
                musicTracks.albumUid,
                musicTracks.scanAlbumUid,
              ])
              ..where(musicTracks.sourceId.isInKeys(ids)))
            .get();
    return <String>{
      for (final TypedResult row in rows) ...<String>{
        ?row.read(musicTracks.albumUid),
        ?row.read(musicTracks.scanAlbumUid),
      },
    };
  }

  Future<bool> _inheritsMusicSourceLock(TagHostKind kind, String key) async =>
      kind == TagHostKind.musicAlbum &&
      (await lockedMusicSourceAlbumUids()).contains(key);

  // ── book tags ───────────────────────────────────────────────────
  Future<List<BookTagRow>> getAllTags() =>
      (select(bookTags)..orderBy([
            (t) => OrderingTerm.asc(t.sortOrder),
            (t) => OrderingTerm.asc(t.createdAt),
          ]))
          .get();

  // ── tag_assignments 通用内核（v77 五表合一）───────────────────────
  // 五种宿主的公开 API 保持类型化签名（addTagToBook / addTagToGame / ...），
  // 内脏统一走这四个泛型内核——语义差异（谁写墓碑、谁进 sync）留在公开方法层，
  // 数据形状只有一份。

  /// 宿主当前标签（按 createdAt 升序，五域一致）。
  Future<List<BookTagRow>> _tagsForHost(TagHostKind kind, String entryKey) {
    final query =
        select(bookTags).join([
            innerJoin(
              tagAssignments,
              tagAssignments.tagId.equalsExp(bookTags.id),
            ),
          ])
          ..where(
            tagAssignments.mediaKind.equals(kind.dbValue) &
                tagAssignments.entryKey.equals(entryKey),
          )
          ..orderBy([OrderingTerm.asc(bookTags.createdAt)]);
    return query.map((row) => row.readTable(bookTags)).get();
  }

  /// upsert 一条映射并写 [addedAt]（无则插入，有则刷新 addedAt——LWW add 时钟）。
  Future<void> _upsertAssignmentWithTime(
    TagHostKind kind,
    String entryKey,
    int tagId,
    int addedAt,
  ) async {
    await into(tagAssignments).insert(
      TagAssignmentsCompanion.insert(
        mediaKind: kind.dbValue,
        entryKey: entryKey,
        tagId: tagId,
        addedAt: Value(addedAt),
      ),
      onConflict: DoUpdate(
        (old) => TagAssignmentsCompanion(addedAt: Value(addedAt)),
        target: [
          tagAssignments.mediaKind,
          tagAssignments.entryKey,
          tagAssignments.tagId,
        ],
      ),
    );
  }

  Future<void> _deleteAssignment(
    TagHostKind kind,
    String entryKey,
    int tagId,
  ) =>
      (delete(tagAssignments)..where(
            (t) =>
                t.mediaKind.equals(kind.dbValue) &
                t.entryKey.equals(entryKey) &
                t.tagId.equals(tagId),
          ))
          .go();

  /// 含【全部】选中标签的宿主键（AND 语义）。空集返回空。
  Future<Set<String>> _entryKeysForAllTags(
    TagHostKind kind,
    Set<int> tagIds,
  ) async {
    if (tagIds.isEmpty) return <String>{};
    final int tagCount = tagIds.length;
    final rows = await customSelect(
      'SELECT entry_key FROM tag_assignments '
      'WHERE media_kind = ? AND tag_id IN ($sqlKeyRows) '
      'GROUP BY entry_key '
      'HAVING COUNT(DISTINCT tag_id) = ?',
      variables: <Variable>[
        Variable<String>(kind.dbValue),
        sqlKeyParameter(tagIds),
        Variable<int>(tagCount),
      ],
    ).get();
    return rows.map((row) => row.read<String>('entry_key')).toSet();
  }

  /// 宿主删除路径的映射清理（v77 起五表 cascade 由显式清理取代——逻辑外键，
  /// 同 ShelfEntries 惯例）。
  Future<void> deleteTagAssignmentsForHost(TagHostKind kind, String entryKey) =>
      (delete(tagAssignments)..where(
            (t) =>
                t.mediaKind.equals(kind.dbValue) & t.entryKey.equals(entryKey),
          ))
          .go();

  /// 某 kind 的全部映射行（SQL 面过滤——PK 前缀白拿的索引，别在调用方全表
  /// 扫再 Dart 滤，review5-8）。
  Future<List<TagAssignmentRow>> getTagAssignmentsForKind(TagHostKind kind) =>
      (select(
        tagAssignments,
      )..where((t) => t.mediaKind.equals(kind.dbValue))).get();

  /// 全部映射行（迁移/合并测试断言全景用；业务查询走
  /// [getTagAssignmentsForKind]）。
  Future<List<TagAssignmentRow>> getAllTagAssignments() =>
      select(tagAssignments).get();

  Future<List<BookTagRow>> getTagsForBook(String bookKey) =>
      _tagsForHost(TagHostKind.epub, bookKey);

  Future<int> createTag(String name, int colorValue) async {
    final maxQuery = selectOnly(bookTags)
      ..addColumns([bookTags.sortOrder.max()]);
    final maxRow = await maxQuery.getSingleOrNull();
    final int nextOrder = (maxRow?.read(bookTags.sortOrder.max()) ?? 0) + 1;
    return into(bookTags).insert(
      BookTagsCompanion.insert(
        name: name,
        colorValue: Value(colorValue),
        sortOrder: Value(nextOrder),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// 按标签名取或建标签，返回其 id（TODO-1165）。
  ///
  /// 标签是每设备本地数据（[BookTags].id autoincrement，各设备不一致），跨设备
  /// 同步/下载重建标签映射只能按 name 传递、落地端按名归一。命中已存在同名标签
  /// 返回其 id（幂等，绝不建重复行——[BookTags].name 有 UNIQUE 约束）；否则以默认
  /// 颜色新建并返回新 id。与 [BackupMergeEngine] 的 name-based UNION 合并同语义。
  Future<int> getOrCreateTagByName(String name) async {
    // 先纯读：命中既有同名标签直接返回，不发任何写语句。drift 的 insert（含
    // INSERT OR IGNORE 撞唯一约束整条无操作时）一律发 book_tags 表变更通知，合集
    // 观察者（sync_auto_trigger 的 installCollectionsSyncWatcher）每收到一次就排
    // 一轮合集同步；互联 client 下载 / 整理每次按名归一标签都会白白触发一轮。
    final BookTagRow? hit = await _tagByName(name);
    if (hit != null) return hit.id;
    // 原子 get-or-create：INSERT OR IGNORE 撞 [BookTags].name UNIQUE 时静默忽略，
    // 随后 select 必命中——消除 select-then-insert 的竞态（两并发下载流带同一尚不
    // 存在的 tag 名时，旧实现会一个插入成功、另一个撞 UNIQUE 抛异常丢标签）。命中
    // 既有行时 insertOrIgnore 整条无操作，既有色值/排序不被覆盖；仅新建才给默认灰
    // + 末位排序（与 [createTag] 语义一致）。
    final maxRow = await (selectOnly(
      bookTags,
    )..addColumns([bookTags.sortOrder.max()])).getSingleOrNull();
    final int nextOrder = (maxRow?.read(bookTags.sortOrder.max()) ?? 0) + 1;
    await into(bookTags).insert(
      BookTagsCompanion.insert(
        name: name,
        colorValue: const Value(0xFF9E9E9E),
        sortOrder: Value(nextOrder),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
      mode: InsertMode.insertOrIgnore,
    );
    return (await _tagByName(name))!.id;
  }

  Future<BookTagRow?> _tagByName(String name) =>
      (select(bookTags)
            ..where((t) => t.name.equals(name))
            ..limit(1))
          .getSingleOrNull();

  /// 改标签名 / 颜色。
  ///
  /// 标签跨设备身份是**名字**，所以改名在同步语义上等于「全部宿主移除旧名 +
  /// 以当下时刻加入新名」：给每条映射写旧名墓碑、把 addedAt 刷成 now。否则对端
  /// 仍挂着旧名的宿主会在下一轮互联标签同步里把旧名原样推回来（改名被撤销）。
  /// 颜色不是跨端身份，只改本行。
  Future<void> updateTag(int id, {String? name, int? colorValue}) =>
      transaction(() async {
        final String? oldName = await _tagNameById(id);
        await (update(bookTags)..where((t) => t.id.equals(id))).write(
          BookTagsCompanion(
            name: name != null ? Value(name) : const Value.absent(),
            colorValue: colorValue != null
                ? Value(colorValue)
                : const Value.absent(),
          ),
        );
        if (name == null || oldName == null || oldName == name) return;
        final int now = DateTime.now().millisecondsSinceEpoch;
        final List<_TagHost> hosts = await _hostsOfTag(id);
        await batch((Batch b) {
          _batchTagRemoved(b, hosts, oldName, now);
          _batchTagAdded(b, hosts, (id: id, name: name), now);
        });
      });

  /// 把标签 [sourceId] 并进 [targetId]：挂了源标签的宿主都改挂目标标签（add 时钟 = now、
  /// 清目标名墓碑，与本机用户逐个加标签同一语义），再删源标签（各宿主写源名移除墓碑）。
  /// 一次读、一次批写、一次提交。音乐专辑只当 NSFW 宿主、不挂标签，不改挂。
  Future<void> mergeTag({required int sourceId, required int targetId}) =>
      transaction(() async {
        if (sourceId == targetId) return;
        final int now = DateTime.now().millisecondsSinceEpoch;
        final List<_TagHost> hosts = <_TagHost>[
          for (final _TagHost h in await _hostsOfTag(sourceId))
            if (h.kind != TagHostKind.musicAlbum &&
                (h.kind != TagHostKind.collection ||
                    collectionIdOfTagEntryKey(h.entryKey) != null))
              h,
        ];
        final String? targetName = await _tagNameById(targetId);
        if (hosts.isNotEmpty) {
          await batch(
            (Batch b) =>
                _batchTagAdded(b, hosts, (id: targetId, name: targetName), now),
          );
        }
        await deleteTag(sourceId);
      });

  /// 挂着标签 [tagId] 的全部宿主（认不出的宿主种类不在内）。
  Future<List<_TagHost>> _hostsOfTag(int tagId) async {
    final List<TagAssignmentRow> rows = await (select(
      tagAssignments,
    )..where((t) => t.tagId.equals(tagId))).get();
    return <_TagHost>[
      for (final TagAssignmentRow r in rows)
        if (_tagHostKindOf(r.mediaKind) case final TagHostKind kind)
          (kind: kind, entryKey: r.entryKey),
    ];
  }

  /// [_upsertTagTombstone] 的批写形：给 [hosts] 各写一条 [name] 的移除墓碑。
  void _batchTagRemoved(
    Batch b,
    List<_TagHost> hosts,
    String name,
    int deletedAt,
  ) => b.insertAllOnConflictUpdate(
    bookTagMembershipTombstones,
    <BookTagMembershipTombstonesCompanion>[
      for (final _TagHost h in hosts)
        BookTagMembershipTombstonesCompanion.insert(
          itemKey: h.entryKey,
          mediaType: tagTombstoneDomainOf(h.kind),
          tagName: name,
          deletedAt: deletedAt,
        ),
    ],
  );

  /// [_addTagClocked] 的批写形：[hosts] 都挂上 [tag]（add 时钟 = [addedAt]）并清同名墓碑
  /// （每个墓碑域一条 DELETE）。
  void _batchTagAdded(
    Batch b,
    List<_TagHost> hosts,
    ({int id, String? name}) tag,
    int addedAt,
  ) {
    b.insertAllOnConflictUpdate(tagAssignments, <TagAssignmentsCompanion>[
      for (final _TagHost h in hosts)
        TagAssignmentsCompanion.insert(
          mediaKind: h.kind.dbValue,
          entryKey: h.entryKey,
          tagId: tag.id,
          addedAt: Value<int>(addedAt),
        ),
    ]);
    final String? name = tag.name;
    if (name == null) return;
    final Map<String, List<String>> keysByDomain = <String, List<String>>{};
    for (final _TagHost h in hosts) {
      (keysByDomain[tagTombstoneDomainOf(h.kind)] ??= <String>[]).add(
        h.entryKey,
      );
    }
    for (final MapEntry<String, List<String>> d in keysByDomain.entries) {
      b.deleteWhere(
        bookTagMembershipTombstones,
        ($BookTagMembershipTombstonesTable t) =>
            t.tagName.equals(name) &
            t.mediaType.equals(d.key) &
            t.itemKey.isInKeys(d.value),
      );
    }
  }

  /// 删标签（映射随 FK cascade 消失）。
  ///
  /// 删之前给每条映射写移除墓碑：删标签在同步语义上就是「从所有宿主移除它」，
  /// 不写墓碑的话对端下一轮互联标签同步会按名把它整组推回来。
  Future<int> deleteTag(int id) => transaction(() async {
    final String? name = await _tagNameById(id);
    if (name != null) {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final List<_TagHost> hosts = await _hostsOfTag(id);
      if (hosts.isNotEmpty) {
        await batch((Batch b) => _batchTagRemoved(b, hosts, name, now));
      }
    }
    return (delete(bookTags)..where((t) => t.id.equals(id))).go();
  });

  TagHostKind? _tagHostKindOf(String dbValue) {
    for (final TagHostKind k in TagHostKind.values) {
      if (k.dbValue == dbValue) return k;
    }
    return null;
  }

  /// 本机用户给宿主加标签：写 add 时钟（now）并清同名墓碑。五种宿主共用，
  /// 让本地操作进入互联标签同步的同一 LWW 时钟。
  Future<void> _addTagClocked(
    TagHostKind kind,
    String entryKey,
    int tagId,
  ) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    await _upsertAssignmentWithTime(kind, entryKey, tagId, now);
    final String? name = await _tagNameById(tagId);
    if (name != null) {
      await _clearTagTombstone(entryKey, tagTombstoneDomainOf(kind), name);
    }
  }

  /// 本机用户从宿主移除标签：删映射并写移除墓碑（now），防对端并集复活。
  Future<void> _removeTagClocked(
    TagHostKind kind,
    String entryKey,
    int tagId,
  ) async {
    final String? name = await _tagNameById(tagId);
    await _deleteAssignment(kind, entryKey, tagId);
    if (name != null) {
      await _upsertTagTombstone(
        entryKey,
        tagTombstoneDomainOf(kind),
        name,
        DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  Future<void> setTagsForBook(String bookKey, Set<int> tagIds) =>
      _setTagsWithTombstones(TagHostKind.epub, bookKey, tagIds);

  /// 带墓碑的整组替换内核（五种宿主共用）。墓碑域由 [tagTombstoneDomainOf] 从
  /// kind 推导——手工传配对双参能配错且编译不拦（review5-9）。
  Future<void> _setTagsWithTombstones(
    TagHostKind kind,
    String entryKey,
    Set<int> tagIds,
  ) => transaction(() async {
    final String tombstoneKind = tagTombstoneDomainOf(kind);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final existing =
        await (select(tagAssignments)..where(
              (t) =>
                  t.mediaKind.equals(kind.dbValue) &
                  t.entryKey.equals(entryKey),
            ))
            .get();
    final existingTagIds = existing
        .map((TagAssignmentRow e) => e.tagId)
        .toSet();

    for (final tagId in existingTagIds.difference(tagIds)) {
      final String? name = await _tagNameById(tagId);
      await _deleteAssignment(kind, entryKey, tagId);
      if (name != null) {
        await _upsertTagTombstone(entryKey, tombstoneKind, name, now);
      }
    }
    for (final tagId in tagIds.difference(existingTagIds)) {
      await _upsertAssignmentWithTime(kind, entryKey, tagId, now);
      final String? name = await _tagNameById(tagId);
      if (name != null) {
        await _clearTagTombstone(entryKey, tombstoneKind, name);
      }
    }
  });

  Future<void> addTagToBook(String bookKey, int tagId) =>
      _addTagClocked(TagHostKind.epub, bookKey, tagId);

  Future<void> removeTagFromBook(String bookKey, int tagId) =>
      _removeTagClocked(TagHostKind.epub, bookKey, tagId);

  Future<Set<String>> getBookKeysForAllTags(Set<int> tagIds) =>
      _entryKeysForAllTags(TagHostKind.epub, tagIds);

  Future<void> reorderTags(List<int> orderedTagIds) => transaction(() async {
    for (int i = 0; i < orderedTagIds.length; i++) {
      await (update(bookTags)..where((t) => t.id.equals(orderedTagIds[i])))
          .write(BookTagsCompanion(sortOrder: Value(i)));
    }
  });

  /// 每个标签下的条目数量（标签 id → 数量，没有条目的标签不在内）= EPUB + 有声书(SRT)
  /// + 视频 + 游戏命中该 tagId 的映射行数（合集刻意不计：合集是容器而非条目）。v77 合表
  /// 后一条 GROUP BY 搞定——旧实现逐表 COUNT 漏表的 bug 形状（BUG-1113）在结构上不可能
  /// 再犯，标签列表也不必逐个标签各查一次。
  Future<Map<int, int>> countBooksPerTag() async {
    final Expression<int> count = countAll();
    final List<TypedResult> rows =
        await (selectOnly(tagAssignments)
              ..where(
                tagAssignments.mediaKind
                    .equals(TagHostKind.collection.dbValue)
                    .not(),
              )
              ..addColumns(<Expression<Object>>[tagAssignments.tagId, count])
              ..groupBy(<Expression<Object>>[tagAssignments.tagId]))
            .get();
    return <int, int>{
      for (final TypedResult row in rows)
        row.read(tagAssignments.tagId)!: row.read(count)!,
    };
  }

  // ── srt book tags ───────────────────────────────────────────────
  // v77 起宿主键换 SrtBooks.uid（跨设备稳定），弃本机自增 int id。

  Future<List<BookTagRow>> getTagsForSrtBook(String srtUid) =>
      _tagsForHost(TagHostKind.srt, srtUid);

  Future<void> addTagToSrtBook(String srtUid, int tagId) =>
      _addTagClocked(TagHostKind.srt, srtUid, tagId);

  Future<void> removeTagFromSrtBook(String srtUid, int tagId) =>
      _removeTagClocked(TagHostKind.srt, srtUid, tagId);

  Future<Set<String>> getSrtUidsForAllTags(Set<int> tagIds) =>
      _entryKeysForAllTags(TagHostKind.srt, tagIds);

  // ── video book tags ─────────────────────────────────────────────

  Future<List<BookTagRow>> getTagsForVideoBook(String videoBookUid) =>
      _tagsForHost(TagHostKind.video, videoBookUid);

  Future<void> addTagToVideoBook(String videoBookUid, int tagId) =>
      _addTagClocked(TagHostKind.video, videoBookUid, tagId);

  Future<void> removeTagFromVideoBook(String videoBookUid, int tagId) =>
      _removeTagClocked(TagHostKind.video, videoBookUid, tagId);

  /// [addTagToVideoBook] 的整批版（一个标签、一批视频）：一次批写、一次提交。
  Future<void> addTagToVideoBooks(Iterable<String> videoBookUids, int tagId) =>
      transaction(() async {
        final List<_TagHost> hosts = _videoTagHosts(videoBookUids);
        if (hosts.isEmpty) return;
        final int now = DateTime.now().millisecondsSinceEpoch;
        final String? name = await _tagNameById(tagId);
        await batch(
          (Batch b) => _batchTagAdded(b, hosts, (id: tagId, name: name), now),
        );
      });

  /// [removeTagFromVideoBook] 的整批版（一个标签、一批视频）：一次批写、一次提交。
  Future<void> removeTagFromVideoBooks(
    Iterable<String> videoBookUids,
    int tagId,
  ) => transaction(() async {
    final List<_TagHost> hosts = _videoTagHosts(videoBookUids);
    if (hosts.isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String? name = await _tagNameById(tagId);
    await batch((Batch b) {
      b.deleteWhere(
        tagAssignments,
        ($TagAssignmentsTable t) =>
            t.mediaKind.equals(TagHostKind.video.dbValue) &
            t.tagId.equals(tagId) &
            t.entryKey.isInKeys(<String>[
              for (final _TagHost h in hosts) h.entryKey,
            ]),
      );
      if (name != null) _batchTagRemoved(b, hosts, name, now);
    });
  });

  static List<_TagHost> _videoTagHosts(Iterable<String> uids) => <_TagHost>[
    for (final String uid in uids.toSet())
      (kind: TagHostKind.video, entryKey: uid),
  ];

  // ── 合集标签（复用 BookTags 池）──────────────────────────────────────
  // 互联标签同步（tag_sync_engine）起合集标签与书/视频同一套 LWW 时钟 + 移除墓碑；
  // 合集清单里无时钟的 tagNames 只经 [mergeRemoteHostMarks] 弱并入。

  /// 合集当前挂的标签（按 createdAt 升序，与 getTagsForBook 一致）。
  Future<List<BookTagRow>> getTagsForCollection(int collectionId) =>
      _tagsForHost(TagHostKind.collection, collectionTagEntryKey(collectionId));

  /// 全部合集当前挂的标签：合集 id → 标签（组内按 createdAt、id 升序，与
  /// [getTagsForCollection] 同口径）。一次连表查询，替代逐合集
  /// [getTagsForCollection] 的 N+1（合集清单 `loadLocalCollectionManifest`）。
  /// entryKey 解不出合集 id 的映射行（脏数据）不出现。
  Future<Map<int, List<BookTagRow>>> getTagsForAllCollections() async {
    final query =
        select(bookTags).join([
            innerJoin(
              tagAssignments,
              tagAssignments.tagId.equalsExp(bookTags.id),
            ),
          ])
          ..where(
            tagAssignments.mediaKind.equals(TagHostKind.collection.dbValue),
          )
          ..orderBy([
            OrderingTerm.asc(bookTags.createdAt),
            OrderingTerm.asc(bookTags.id),
          ]);
    final Map<int, List<BookTagRow>> out = <int, List<BookTagRow>>{};
    for (final TypedResult row in await query.get()) {
      final int? id = collectionIdOfTagEntryKey(
        row.readTable(tagAssignments).entryKey,
      );
      if (id == null) continue;
      (out[id] ??= <BookTagRow>[]).add(row.readTable(bookTags));
    }
    return out;
  }

  /// 给合集加标签（幂等；清同名移除墓碑）。
  Future<void> addTagToCollection(int collectionId, int tagId) =>
      _writableCollectionId(collectionId).then(
        (int collectionId) => _addTagClocked(
          TagHostKind.collection,
          collectionTagEntryKey(collectionId),
          tagId,
        ),
      );

  /// 从合集移除标签（写移除墓碑，经互联标签同步传播到对端）。
  Future<void> removeTagFromCollection(int collectionId, int tagId) =>
      _writableCollectionId(collectionId).then(
        (int collectionId) => _removeTagClocked(
          TagHostKind.collection,
          collectionTagEntryKey(collectionId),
          tagId,
        ),
      );

  /// 含【全部】选中标签的合集 id（AND 语义，仿 getBookKeysForAllTags）。空集返回空。
  Future<Set<int>> getCollectionIdsForAllTags(Set<int> tagIds) async {
    final Set<String> keys = await _entryKeysForAllTags(
      TagHostKind.collection,
      tagIds,
    );
    return <int>{
      for (final String key in keys)
        if (collectionIdOfTagEntryKey(key) case final int id) id,
    };
  }

  // ── 游戏标签（v59 / BUG-1113；复用 BookTags 池）────────────────────────
  // 宿主键是本机 galgames.id；跨设备经 GameIdentityIndex 换算成游戏跨端身份。

  Future<List<BookTagRow>> getTagsForGame(String gameId) =>
      _tagsForHost(TagHostKind.game, gameId);

  Future<void> addTagToGame(String gameId, int tagId) =>
      _addTagClocked(TagHostKind.game, gameId, tagId);

  Future<void> removeTagFromGame(String gameId, int tagId) =>
      _removeTagClocked(TagHostKind.game, gameId, tagId);

  Future<void> setTagsForGame(String gameId, Set<int> tagIds) =>
      _setTagsWithTombstones(TagHostKind.game, gameId, tagIds);

  Future<Set<String>> getGameIdsForAllTags(Set<int> tagIds) =>
      _entryKeysForAllTags(TagHostKind.game, tagIds);

  Future<void> setTagsForVideoBook(String videoBookUid, Set<int> tagIds) =>
      _setTagsWithTombstones(TagHostKind.video, videoBookUid, tagIds);

  // ── tags 跨端同步（LWW-element-set：added_at vs 墓碑 deleted_at）──────────────
  // 标签跨设备身份 = name。sync 合并按名并集两端「当前标签(带 addedAt)」与「移除墓碑
  // (带 deletedAt)」，逐名 max(addedAt) vs max(deletedAt) 裁决 present/removed，防复活/
  // 防误删。UI 加/删标签写 addedAt/墓碑，让本地操作也进入同一 LWW 时钟。

  Future<String?> _tagNameById(int tagId) async {
    final BookTagRow? row =
        await (select(bookTags)
              ..where((t) => t.id.equals(tagId))
              ..limit(1))
            .getSingleOrNull();
    return row?.name;
  }

  /// 宿主标签「名 → 加入毫秒戳」（sync 合并的 add 时钟）。
  Future<Map<String, int>> _tagAddedAtByName(
    TagHostKind kind,
    String entryKey,
  ) async {
    final rows =
        await (select(tagAssignments).join([
              innerJoin(bookTags, bookTags.id.equalsExp(tagAssignments.tagId)),
            ])..where(
              tagAssignments.mediaKind.equals(kind.dbValue) &
                  tagAssignments.entryKey.equals(entryKey),
            ))
            .get();
    return <String, int>{
      for (final row in rows)
        row.readTable(bookTags).name: row.readTable(tagAssignments).addedAt,
    };
  }

  /// 当前书 [bookKey] 的标签「名 → 加入毫秒戳」。
  Future<Map<String, int>> bookTagAddedAtByName(String bookKey) =>
      _tagAddedAtByName(TagHostKind.epub, bookKey);

  /// 当前视频 [videoBookUid] 的标签「名 → 加入毫秒戳」。
  Future<Map<String, int>> videoTagAddedAtByName(String videoBookUid) =>
      _tagAddedAtByName(TagHostKind.video, videoBookUid);

  /// 某宿主 [itemKey]（[mediaType] 为 [MediaKind.epub]/[MediaKind.video]）的
  /// 标签移除墓碑「名 → 移除毫秒戳」。
  Future<Map<String, int>> tagTombstonesByName(
    String itemKey,
    MediaKind mediaType,
  ) => _tagTombstonesByDomain(itemKey, mediaType.dbValue);

  Future<Map<String, int>> _tagTombstonesByDomain(
    String itemKey,
    String domain,
  ) async {
    final rows =
        await (select(bookTagMembershipTombstones)..where(
              (t) => t.itemKey.equals(itemKey) & t.mediaType.equals(domain),
            ))
            .get();
    return <String, int>{for (final r in rows) r.tagName: r.deletedAt};
  }

  /// 某 kind 全库标签「entryKey → (名 → 加入毫秒戳)」一趟批查。
  ///
  /// 互联 host 清单（listBooks/listVideos）逐条调 [bookTagAddedAtByName] 是
  /// O(N) 次查询，大库拖慢清单端点；这里一条 join 拉全量再按 entryKey 分组，
  /// 语义与逐条版一致。
  Future<Map<String, Map<String, int>>> _allTagAddedAtByName(
    TagHostKind kind,
  ) async {
    final rows = await (select(tagAssignments).join([
      innerJoin(bookTags, bookTags.id.equalsExp(tagAssignments.tagId)),
    ])..where(tagAssignments.mediaKind.equals(kind.dbValue))).get();
    final Map<String, Map<String, int>> out = <String, Map<String, int>>{};
    for (final row in rows) {
      final TagAssignmentRow m = row.readTable(tagAssignments);
      (out[m.entryKey] ??= <String, int>{})[row.readTable(bookTags).name] =
          m.addedAt;
    }
    return out;
  }

  Future<Map<String, Map<String, int>>> allBookTagAddedAtByName() =>
      _allTagAddedAtByName(TagHostKind.epub);

  Future<Map<String, Map<String, int>>> allVideoTagAddedAtByName() =>
      _allTagAddedAtByName(TagHostKind.video);

  /// 某 [mediaType] 全部标签移除墓碑「itemKey → (名 → 移除毫秒戳)」一趟批查
  /// （替代清单端点逐条 [tagTombstonesByName]）。
  Future<Map<String, Map<String, int>>> allTagTombstonesByName(
    MediaKind mediaType,
  ) => _allTagTombstonesByDomain(mediaType.dbValue);

  /// 某宿主种类全库标签时钟「entryKey → (加入 名→戳, 墓碑 名→戳)」一趟批查，
  /// 供互联标签同步构建本机清单（tag_sync_engine）。只含有映射或有墓碑的宿主。
  Future<Map<String, TagClockSet>> allTagClocksForKind(TagHostKind kind) async {
    final Map<String, Map<String, int>> added = await _allTagAddedAtByName(
      kind,
    );
    final Map<String, Map<String, int>> tombs = await _allTagTombstonesByDomain(
      tagTombstoneDomainOf(kind),
    );
    return <String, TagClockSet>{
      for (final String key in <String>{...added.keys, ...tombs.keys})
        key: (
          addedAt: added[key] ?? const <String, int>{},
          tombstones: tombs[key] ?? const <String, int>{},
        ),
    };
  }

  Future<Map<String, Map<String, int>>> _allTagTombstonesByDomain(
    String domain,
  ) async {
    final rows = await (select(
      bookTagMembershipTombstones,
    )..where((t) => t.mediaType.equals(domain))).get();
    final Map<String, Map<String, int>> out = <String, Map<String, int>>{};
    for (final r in rows) {
      (out[r.itemKey] ??= <String, int>{})[r.tagName] = r.deletedAt;
    }
    return out;
  }

  Future<void> _upsertTagTombstone(
    String itemKey,
    String domain,
    String tagName,
    int deletedAt,
  ) => into(bookTagMembershipTombstones).insertOnConflictUpdate(
    BookTagMembershipTombstonesCompanion.insert(
      itemKey: itemKey,
      mediaType: domain,
      tagName: tagName,
      deletedAt: deletedAt,
    ),
  );

  Future<void> _clearTagTombstone(
    String itemKey,
    String domain,
    String tagName,
  ) =>
      (delete(bookTagMembershipTombstones)..where(
            (t) =>
                t.itemKey.equals(itemKey) &
                t.mediaType.equals(domain) &
                t.tagName.equals(tagName),
          ))
          .go();

  /// LWW-element-set 合并内核（五种宿主共用）：把远端标签快照合并进宿主本地
  /// 状态。[remoteAddedAt]=远端当前标签名→加入戳；[remoteTombstones]=远端移除
  /// 墓碑名→移除戳。按名并集两端 add 时钟与墓碑时钟，逐名 max(add) > max(removed)
  /// ⇒ present（写映射，addedAt=合并后 add 戳）；否则 removed（删映射 + 写墓碑）。
  ///
  /// **只写有变化的行**，返回是否改了库：互联标签同步由表变更观察者防抖触发，
  /// 合并结果与本地一致时还去 upsert 会让观察者每个防抖窗自激一轮、永不停歇。
  /// [newTagColors] 是远端标签定义的颜色：本机要新建该名标签时沿用它（已有标签
  /// 的颜色不动——颜色没有时钟，不跨端覆盖）。
  ///
  /// 毒戳纪律在内核里（[_mergeTagClocks]）：[nowMs] 缺省取当前时刻。
  Future<bool> mergeRemoteTagClocks(
    TagHostKind kind,
    String entryKey, {
    required Map<String, int> remoteAddedAt,
    Map<String, int> remoteTombstones = const <String, int>{},
    Map<String, int> newTagColors = const <String, int>{},
    int? nowMs,
  }) => transaction(() async {
    return _landTagClocks(
      kind,
      entryKey,
      await _tagClocksOf(kind, entryKey),
      (addedAt: remoteAddedAt, tombstones: remoteTombstones),
      tagIds: await _tagIdsByName(),
      newTagColors: newTagColors,
      nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  });

  Future<TagClockSet> _tagClocksOf(TagHostKind kind, String entryKey) async => (
    addedAt: await _tagAddedAtByName(kind, entryKey),
    tombstones: await _tagTombstonesByDomain(
      entryKey,
      tagTombstoneDomainOf(kind),
    ),
  );

  /// [mergeRemoteTagClocks] 的裁决与写入：[local] 是宿主此刻的标签时钟，[tagIds] 是
  /// 本机全部标签（新建的补进去）。调用方须在事务里。
  Future<bool> _landTagClocks(
    TagHostKind kind,
    String entryKey,
    TagClockSet local,
    TagClockSet remote, {
    required Map<String, int> tagIds,
    required Map<String, int> newTagColors,
    required int nowMs,
  }) async {
    final String tombstoneKind = tagTombstoneDomainOf(kind);
    final _MergedTagState merged = _mergeTagClocks(
      local.addedAt,
      remote.addedAt,
      local.tombstones,
      remote.tombstones,
      nowMs: nowMs,
    );
    bool changed = false;
    for (final MapEntry<String, int> e in merged.present.entries) {
      if (local.addedAt[e.key] != e.value) {
        int? tagId = tagIds[e.key];
        if (tagId == null) {
          final int? color = newTagColors[e.key];
          tagIds[e.key] = tagId = color == null
              ? await getOrCreateTagByName(e.key)
              : await createTag(e.key, color);
        }
        await _upsertAssignmentWithTime(kind, entryKey, tagId, e.value);
        changed = true;
      }
      if (local.tombstones.containsKey(e.key)) {
        await _clearTagTombstone(entryKey, tombstoneKind, e.key);
        changed = true;
      }
    }
    for (final MapEntry<String, int> e in merged.tombstones.entries) {
      if (local.addedAt.containsKey(e.key)) {
        final int? tagId = tagIds[e.key];
        if (tagId != null) await _deleteAssignment(kind, entryKey, tagId);
        changed = true;
      }
      if (local.tombstones[e.key] != e.value) {
        await _upsertTagTombstone(entryKey, tombstoneKind, e.key, e.value);
        changed = true;
      }
    }
    return changed;
  }

  Future<Map<String, int>> _tagIdsByName() async => <String, int>{
    for (final BookTagRow tag in await getAllTags()) tag.name: tag.id,
  };

  /// 一份清单里的宿主标记（标签时钟 + 私密 / NSFW / 上锁）整批并入，一个事务，返回真正
  /// 改了的宿主数。本机的时钟按宿主种类整表各读一次，读的条数与宿主数无关；只对合并
  /// 结果与本机不同的宿主写库。各项语义同 [mergeRemoteTagClocks] /
  /// [mergeRemotePrivacyClock] / [mergeRemoteNsfwClock] / [mergeRemoteLockClock]。
  Future<int> mergeRemoteHostMarks(
    List<RemoteHostMarks> hosts, {
    Map<String, int> newTagColors = const <String, int>{},
    int? nowMs,
  }) => transaction(() async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    int changed = 0;
    final Map<String, int> tagIds = await _tagIdsByName();
    for (final TagHostKind kind in TagHostKind.values) {
      final List<RemoteHostMarks> mine = <RemoteHostMarks>[
        for (final RemoteHostMarks host in hosts)
          if (host.kind == kind) host,
      ];
      if (mine.isEmpty) continue;
      final Map<String, TagClockSet> tags = await allTagClocksForKind(kind);
      final Map<String, MediaPrivacyClock> privacy =
          mine.any((RemoteHostMarks h) => h.privacy != null)
          ? await allPrivacyClocksForKind(kind)
          : const <String, MediaPrivacyClock>{};
      final Map<String, MediaNsfwClock> nsfw =
          mine.any((RemoteHostMarks h) => h.nsfw != null)
          ? await allNsfwClocksForKind(kind)
          : const <String, MediaNsfwClock>{};
      final Map<String, MediaLockClock> locks =
          mine.any((RemoteHostMarks h) => h.locked != null)
          ? await allLockClocksForKind(kind)
          : const <String, MediaLockClock>{};
      final Set<String> inheritedLocks = kind == TagHostKind.musicAlbum
          ? await lockedMusicSourceAlbumUids()
          : const <String>{};
      final Set<String> landed = <String>{};
      for (final RemoteHostMarks host in mine) {
        final String key = host.entryKey;
        // 对端两条落到本机同一个宿主（游戏别名）：上面读的已经不是它此刻的时钟。
        final bool fresh = landed.add(key);
        bool touched = await _landTagClocks(
          kind,
          key,
          fresh
              ? tags[key] ??
                    (
                      addedAt: const <String, int>{},
                      tombstones: const <String, int>{},
                    )
              : await _tagClocksOf(kind, key),
          host.tags,
          tagIds: tagIds,
          newTagColors: newTagColors,
          nowMs: now,
        );
        final bool inherited = inheritedLocks.contains(key);
        if (host.privacy case final MediaPrivacyClock p when !inherited) {
          touched |= await _landPrivacyClock(
            kind,
            key,
            fresh
                ? privacy[key] ?? (privateAt: null, clearedAt: null)
                : await mediaPrivacyClock(kind, key),
            p,
            nowMs: now,
          );
        }
        if (host.nsfw case final MediaNsfwClock n) {
          touched |= await _landNsfwClock(
            kind,
            key,
            fresh
                ? nsfw[key] ?? (nsfwAt: null, clearedAt: null)
                : await mediaNsfwClock(kind, key),
            n,
            nowMs: now,
          );
        }
        if (host.locked case final MediaLockClock l when !inherited) {
          touched |= await _landLockClock(
            kind,
            key,
            fresh
                ? locks[key] ?? (lockedAt: null, clearedAt: null)
                : await mediaLockClock(kind, key),
            l,
            nowMs: now,
          );
        }
        if (touched) changed++;
      }
    }
    return changed;
  });

  /// LWW-element-set：把远端标签快照合并进书 [bookKey] 本地状态。
  Future<void> mergeRemoteBookTags(
    String bookKey, {
    required Map<String, int> remoteAddedAt,
    Map<String, int> remoteTombstones = const <String, int>{},
  }) => mergeRemoteTagClocks(
    TagHostKind.epub,
    bookKey,
    remoteAddedAt: remoteAddedAt,
    remoteTombstones: remoteTombstones,
  );

  /// LWW-element-set：把远端标签快照合并进视频 [videoBookUid] 本地状态。
  Future<void> mergeRemoteVideoTags(
    String videoBookUid, {
    required Map<String, int> remoteAddedAt,
    Map<String, int> remoteTombstones = const <String, int>{},
  }) => mergeRemoteTagClocks(
    TagHostKind.video,
    videoBookUid,
    remoteAddedAt: remoteAddedAt,
    remoteTombstones: remoteTombstones,
  );

  // ── media_privacy_flags（v122 作品级私密标记）─────────────────────

  /// 把宿主设为 / 取消私密：只推进对应那只时钟（[at] 缺省取当前时刻），另一只保留
  /// （已存毒戳按 [trustedStoredSyncStamp] 落成 0），互联合并才能按 LWW 裁决并发的
  /// 设 / 取消。
  Future<void> setMediaPrivate(
    TagHostKind kind,
    String entryKey,
    bool private, {
    int? at,
  }) => _writableHostEntryKey(kind, entryKey).then(
    (String entryKey) => transaction(() async {
      final int wall = DateTime.now().millisecondsSinceEpoch;
      final int now = at ?? wall;
      // 保留的那只戳按可信值落地（毒戳落成 0，BUG-3367）：原样保留的话，本机已存的毒戳会
      // 一直压住这次真实的反向操作（读路径的毒戳判据之外再在源头纠正）。
      int? kept(int? stamp) =>
          stamp == null ? null : trustedStoredSyncStamp(stamp, nowMs: wall);
      if (!private && await _inheritsMusicSourceLock(kind, entryKey)) {
        throw ContractError('Cannot weaken inherited music source privacy');
      }
      final MediaPrivacyClock current = await mediaPrivacyClock(kind, entryKey);
      await into(mediaPrivacyFlags).insertOnConflictUpdate(
        MediaPrivacyFlagsCompanion.insert(
          mediaKind: kind.dbValue,
          entryKey: entryKey,
          privateAt: Value(private ? now : kept(current.privateAt)),
          clearedAt: Value(private ? kept(current.clearedAt) : now),
        ),
      );
    }),
  );

  /// 宿主当前的私密时钟（没有行 = 两只戳都为 null）。
  Future<MediaPrivacyClock> mediaPrivacyClock(
    TagHostKind kind,
    String entryKey,
  ) async {
    final MediaPrivacyFlagRow? row =
        await (select(mediaPrivacyFlags)..where(
              (t) =>
                  t.mediaKind.equals(kind.dbValue) &
                  t.entryKey.equals(entryKey),
            ))
            .getSingleOrNull();
    return (privateAt: row?.privateAt, clearedAt: row?.clearedAt);
  }

  Future<bool> isMediaPrivate(TagHostKind kind, String entryKey) async =>
      isPrivateByClock(
        await mediaPrivacyClock(kind, entryKey),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );

  /// 某宿主种类当前是私密的全部 entryKey（一趟批查）。
  Future<Set<String>> privateEntryKeys(TagHostKind kind) async {
    final Map<String, MediaPrivacyClock> clocks = await allPrivacyClocksForKind(
      kind,
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    return <String>{
      for (final MapEntry<String, MediaPrivacyClock> e in clocks.entries)
        if (isPrivateByClock(e.value, nowMs: now)) e.key,
    };
  }

  /// 某宿主种类全部私密时钟（含已取消的），供互联标签同步构建本机清单。
  Future<Map<String, MediaPrivacyClock>> allPrivacyClocksForKind(
    TagHostKind kind,
  ) async {
    final List<MediaPrivacyFlagRow> rows = await (select(
      mediaPrivacyFlags,
    )..where((t) => t.mediaKind.equals(kind.dbValue))).get();
    return <String, MediaPrivacyClock>{
      for (final MediaPrivacyFlagRow r in rows)
        r.entryKey: (privateAt: r.privateAt, clearedAt: r.clearedAt),
    };
  }

  /// 把对端私密时钟并入宿主（逐戳取大，毒戳纪律见 [mergePrivacyClocks]；[nowMs] 缺省取
  /// 当前时刻）。**只在合并结果与本机不同时写库**，返回
  /// 是否改了：理由同 [mergeRemoteTagClocks]（表变更观察者会被无变化的写自激）。
  Future<bool> mergeRemotePrivacyClock(
    TagHostKind kind,
    String entryKey,
    MediaPrivacyClock remote, {
    int? nowMs,
  }) => transaction(
    () async =>
        !await _inheritsMusicSourceLock(kind, entryKey) &&
        await _landPrivacyClock(
          kind,
          entryKey,
          await mediaPrivacyClock(kind, entryKey),
          remote,
          nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
        ),
  );

  Future<bool> _landPrivacyClock(
    TagHostKind kind,
    String entryKey,
    MediaPrivacyClock local,
    MediaPrivacyClock remote, {
    required int nowMs,
  }) async {
    final MediaPrivacyClock merged = mergePrivacyClocks(
      local,
      remote,
      nowMs: nowMs,
    );
    if (merged == local) return false;
    await into(mediaPrivacyFlags).insertOnConflictUpdate(
      MediaPrivacyFlagsCompanion.insert(
        mediaKind: kind.dbValue,
        entryKey: entryKey,
        privateAt: Value(merged.privateAt),
        clearedAt: Value(merged.clearedAt),
      ),
    );
    return true;
  }

  // ── media_nsfw_flags（v156 作品级 NSFW 标记）─────────────────────────

  /// 把宿主标为 / 取消 NSFW：只推进对应那只时钟（[at] 缺省取当前时刻），另一只
  /// 保留（已存毒戳落成 0，同 [setMediaPrivate]），互联合并才能按 LWW 裁决并发的
  /// 设 / 取消。
  Future<void> setMediaNsfw(
    TagHostKind kind,
    String entryKey,
    bool nsfw, {
    int? at,
  }) => _writableHostEntryKey(kind, entryKey).then(
    (String entryKey) => transaction(() async {
      final int wall = DateTime.now().millisecondsSinceEpoch;
      final int now = at ?? wall;
      // 保留的那只戳按可信值落地（毒戳落成 0，BUG-3367）：原样保留的话，本机已存的毒戳会
      // 一直压住这次真实的反向操作（读路径的毒戳判据之外再在源头纠正）。
      int? kept(int? stamp) =>
          stamp == null ? null : trustedStoredSyncStamp(stamp, nowMs: wall);
      final MediaNsfwClock current = await mediaNsfwClock(kind, entryKey);
      await into(mediaNsfwFlags).insertOnConflictUpdate(
        MediaNsfwFlagsCompanion.insert(
          mediaKind: kind.dbValue,
          entryKey: entryKey,
          nsfwAt: Value(nsfw ? now : kept(current.nsfwAt)),
          clearedAt: Value(nsfw ? kept(current.clearedAt) : now),
        ),
      );
    }),
  );

  /// 自动来源的「默认 NSFW」（如 R-18 作品的分级）：只在宿主的 NSFW 标记**从没被
  /// 决定过**（无行，或两只时钟都空）时标上 [at]；用户 / 对端设过或取消过就一律不动。
  /// 判断与写入是同一条 upsert（`ON CONFLICT … DO UPDATE … WHERE`），中间插不进别的
  /// 写：先读后写会让「读完之后落库的取消」被这次更晚的 nsfwAt 按 LWW 盖回去
  /// （HBK-AUDIT-216）。
  ///
  /// 已决定过（任一只时钟非空）时纯读返回、不发写语句：drift 的 insert 不论
  /// `DO UPDATE … WHERE` 是否命中都发 media_nsfw_flags 表变更通知，每次重取
  /// DLsite 资料都会让合集观察者白跑一轮同步。这道预读只用来跳过注定无操作的
  /// 写——时钟只进不退（没有把戳写回 null 的路径），读到「已决定」之后不会再变回
  /// 「未决定」；读到未决定时仍走上面那条原子 upsert，竞态保护不变。
  Future<void> markMediaNsfwIfUndecided(
    TagHostKind kind,
    String entryKey, {
    required int at,
  }) async {
    final MediaNsfwClock clock = await mediaNsfwClock(kind, entryKey);
    if (clock.nsfwAt != null || clock.clearedAt != null) return;
    await into(mediaNsfwFlags).insert(
      MediaNsfwFlagsCompanion.insert(
        mediaKind: kind.dbValue,
        entryKey: entryKey,
        nsfwAt: Value(at),
      ),
      onConflict: DoUpdate(
        (old) => MediaNsfwFlagsCompanion(nsfwAt: Value(at)),
        where: (old) => old.nsfwAt.isNull() & old.clearedAt.isNull(),
      ),
    );
  }

  /// 宿主当前的 NSFW 时钟（没有行 = 两只戳都为 null）。
  Future<MediaNsfwClock> mediaNsfwClock(
    TagHostKind kind,
    String entryKey,
  ) async {
    final MediaNsfwFlagRow? row =
        await (select(mediaNsfwFlags)..where(
              (t) =>
                  t.mediaKind.equals(kind.dbValue) &
                  t.entryKey.equals(entryKey),
            ))
            .getSingleOrNull();
    return (nsfwAt: row?.nsfwAt, clearedAt: row?.clearedAt);
  }

  Future<bool> isMediaNsfw(TagHostKind kind, String entryKey) async =>
      isNsfwByClock(
        await mediaNsfwClock(kind, entryKey),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );

  /// 某宿主种类当前是 NSFW 的全部 entryKey（一趟批查）。
  Future<Set<String>> nsfwEntryKeys(TagHostKind kind) async {
    final Map<String, MediaNsfwClock> clocks = await allNsfwClocksForKind(kind);
    final int now = DateTime.now().millisecondsSinceEpoch;
    return <String>{
      for (final MapEntry<String, MediaNsfwClock> e in clocks.entries)
        if (isNsfwByClock(e.value, nowMs: now)) e.key,
    };
  }

  /// 某宿主种类全部 NSFW 时钟（含已取消的），供互联标签同步构建本机清单。
  Future<Map<String, MediaNsfwClock>> allNsfwClocksForKind(
    TagHostKind kind,
  ) async {
    final List<MediaNsfwFlagRow> rows = await (select(
      mediaNsfwFlags,
    )..where((t) => t.mediaKind.equals(kind.dbValue))).get();
    return <String, MediaNsfwClock>{
      for (final MediaNsfwFlagRow r in rows)
        r.entryKey: (nsfwAt: r.nsfwAt, clearedAt: r.clearedAt),
    };
  }

  /// 把对端 NSFW 时钟并入宿主（逐戳取大）。只在合并结果与本机不同时写库，返回
  /// 是否改了（理由同 [mergeRemotePrivacyClock]）。
  Future<bool> mergeRemoteNsfwClock(
    TagHostKind kind,
    String entryKey,
    MediaNsfwClock remote, {
    int? nowMs,
  }) => transaction(
    () async => await _landNsfwClock(
      kind,
      entryKey,
      await mediaNsfwClock(kind, entryKey),
      remote,
      nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    ),
  );

  Future<bool> _landNsfwClock(
    TagHostKind kind,
    String entryKey,
    MediaNsfwClock local,
    MediaNsfwClock remote, {
    required int nowMs,
  }) async {
    final MediaNsfwClock merged = mergeNsfwClocks(local, remote, nowMs: nowMs);
    if (merged == local) return false;
    await into(mediaNsfwFlags).insertOnConflictUpdate(
      MediaNsfwFlagsCompanion.insert(
        mediaKind: kind.dbValue,
        entryKey: entryKey,
        nsfwAt: Value(merged.nsfwAt),
        clearedAt: Value(merged.clearedAt),
      ),
    );
    return true;
  }

  // ── media_locked_flags（v171 作品级上锁标记）─────────────────────────

  /// 把宿主上锁 / 解除上锁：只推进对应那只时钟（[at] 缺省取当前时刻），另一只
  /// 保留（已存毒戳落成 0，同 [setMediaPrivate]），互联合并才能按 LWW 裁决并发的
  /// 上锁 / 解除。
  Future<void> setMediaLocked(
    TagHostKind kind,
    String entryKey,
    bool locked, {
    int? at,
  }) => _writableHostEntryKey(kind, entryKey).then(
    (String entryKey) => transaction(() async {
      final int wall = DateTime.now().millisecondsSinceEpoch;
      final int now = at ?? wall;
      // 保留的那只戳按可信值落地（毒戳落成 0，BUG-3367）：原样保留的话，本机已存的毒戳会
      // 一直压住这次真实的反向操作（读路径的毒戳判据之外再在源头纠正）。
      int? kept(int? stamp) =>
          stamp == null ? null : trustedStoredSyncStamp(stamp, nowMs: wall);
      if (!locked && await _inheritsMusicSourceLock(kind, entryKey)) {
        throw ContractError('Cannot weaken inherited music source privacy');
      }
      if (locked) {
        final Map<String, dynamic>? pending = _pendingVerifier(
          (await mediaLockCredential())?.verifier,
        );
        if (pending != null && !await hasLocalMusicLocks()) {
          pending.remove(_pendingCredential);
          await setMediaLockCredential(jsonEncode(pending));
        }
      }
      final MediaLockClock current = await mediaLockClock(kind, entryKey);
      await into(mediaLockedFlags).insertOnConflictUpdate(
        MediaLockedFlagsCompanion.insert(
          mediaKind: kind.dbValue,
          entryKey: entryKey,
          lockedAt: Value(locked ? now : kept(current.lockedAt)),
          clearedAt: Value(locked ? kept(current.clearedAt) : now),
        ),
      );
    }),
  );

  /// 宿主当前的上锁时钟（没有行 = 两只戳都为 null）。
  Future<MediaLockClock> mediaLockClock(
    TagHostKind kind,
    String entryKey,
  ) async {
    final MediaLockedFlagRow? row =
        await (select(mediaLockedFlags)..where(
              (t) =>
                  t.mediaKind.equals(kind.dbValue) &
                  t.entryKey.equals(entryKey),
            ))
            .getSingleOrNull();
    return (lockedAt: row?.lockedAt, clearedAt: row?.clearedAt);
  }

  Future<bool> isMediaLocked(TagHostKind kind, String entryKey) async =>
      isLockedByClock(
        await mediaLockClock(kind, entryKey),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );

  /// 某宿主种类当前上锁的全部 entryKey（一趟批查）。
  Future<Set<String>> lockedEntryKeys(TagHostKind kind) async {
    final Map<String, MediaLockClock> clocks = await allLockClocksForKind(kind);
    final int now = DateTime.now().millisecondsSinceEpoch;
    return <String>{
      for (final MapEntry<String, MediaLockClock> e in clocks.entries)
        if (isLockedByClock(e.value, nowMs: now)) e.key,
    };
  }

  /// 某宿主种类全部上锁时钟（含已解除的），供互联标签同步构建本机清单。
  Future<Map<String, MediaLockClock>> allLockClocksForKind(
    TagHostKind kind,
  ) async {
    final List<MediaLockedFlagRow> rows = await (select(
      mediaLockedFlags,
    )..where((t) => t.mediaKind.equals(kind.dbValue))).get();
    return <String, MediaLockClock>{
      for (final MediaLockedFlagRow r in rows)
        r.entryKey: (lockedAt: r.lockedAt, clearedAt: r.clearedAt),
    };
  }

  /// 把对端上锁时钟并入宿主（逐戳取大）。只在合并结果与本机不同时写库，返回
  /// 是否改了（理由同 [mergeRemotePrivacyClock]）。
  Future<bool> mergeRemoteLockClock(
    TagHostKind kind,
    String entryKey,
    MediaLockClock remote, {
    int? nowMs,
  }) => transaction(
    () async =>
        !await _inheritsMusicSourceLock(kind, entryKey) &&
        await _landLockClock(
          kind,
          entryKey,
          await mediaLockClock(kind, entryKey),
          remote,
          nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
        ),
  );

  Future<bool> _landLockClock(
    TagHostKind kind,
    String entryKey,
    MediaLockClock local,
    MediaLockClock remote, {
    required int nowMs,
  }) async {
    final MediaLockClock merged = mergeLockClocks(local, remote, nowMs: nowMs);
    if (merged == local) return false;
    await into(mediaLockedFlags).insertOnConflictUpdate(
      MediaLockedFlagsCompanion.insert(
        mediaKind: kind.dbValue,
        entryKey: entryKey,
        lockedAt: Value(merged.lockedAt),
        clearedAt: Value(merged.clearedAt),
      ),
    );
    return true;
  }

  // ── media_lock_credentials（v171 解锁口令摘要，随上锁标记同步）──────────

  static const String _lockCredentialKey = 'passcode';

  /// 本机的口令记录；从没设过 = null（删除过的是 verifier 为 null 的记录）。
  Future<MediaLockCredential?> mediaLockCredential() async {
    final MediaLockCredentialRow? row =
        await (select(mediaLockCredentials)
              ..where((t) => t.credentialKey.equals(_lockCredentialKey)))
            .getSingleOrNull();
    if (row == null) return null;
    return (verifier: row.verifier, updatedAt: row.updatedAt);
  }

  // 本机初次设置口令时还没有上锁目标，必须等用户给普通作品上锁后才允许
  // 交换。只由本地 setMediaLocked 激活，远端传来的标记不能触发凭据发布。
  static const String _pendingCredential = 'pendingLocalLock';

  Map<String, dynamic>? _pendingVerifier(String? verifier) {
    if (verifier == null || !verifier.contains(_pendingCredential)) return null;
    try {
      final Object? value = jsonDecode(verifier);
      if (value is Map<String, dynamic> && value[_pendingCredential] == true) {
        return value;
      }
    } on FormatException {
      // 旧版或其它实现的摘要是不可解析的字符串，不用于本机新设口令。
      return null;
    }
    return null;
  }

  Future<void> setDeviceLockVerifier(String? verifier) => transaction(() async {
    if (verifier == null) return setMediaLockCredential(null);
    final bool defer =
        await hasLocalMusicLocks() ||
        !(await select(mediaLockedFlags).get()).any(
          (MediaLockedFlagRow row) => isLockedByClock((
            lockedAt: row.lockedAt,
            clearedAt: row.clearedAt,
          ), nowMs: DateTime.now().millisecondsSinceEpoch),
        );
    if (!defer) return setMediaLockCredential(verifier);
    final Map<String, dynamic> decoded =
        jsonDecode(verifier) as Map<String, dynamic>;
    decoded[_pendingCredential] = true;
    await setMediaLockCredential(jsonEncode(decoded));
  });

  Future<MediaLockCredential?> shareableLockCredential() =>
      transaction(() async {
        final MediaLockCredential? value = await mediaLockCredential();
        if (_pendingVerifier(value?.verifier) != null ||
            await hasLocalMusicLocks())
          return null;
        return value;
      });

  /// 设置 / 修改（[verifier] 非空）或删除（null）口令。[at] 缺省取当前时刻；
  /// 不早于本机已有记录（时钟回拨时也要让本次写入胜出）。
  Future<void> setMediaLockCredential(String? verifier, {int? at}) =>
      transaction(() async {
        final MediaLockCredential? current = await mediaLockCredential();
        final int wall = DateTime.now().millisecondsSinceEpoch;
        int now = at ?? wall;
        // 已存戳按可信值看（毒戳按 0）：否则「已存毒戳 + 1」会把毒戳续写进本机的新口令。
        final int stored = current == null
            ? -1
            : trustedStoredSyncStamp(current.updatedAt, nowMs: wall);
        if (now <= stored) now = stored + 1;
        await into(mediaLockCredentials).insertOnConflictUpdate(
          MediaLockCredentialsCompanion.insert(
            credentialKey: _lockCredentialKey,
            verifier: Value(verifier),
            updatedAt: now,
          ),
        );
      });

  /// 并入对端的口令记录（LWW，见 [mergeLockCredentials]）。只在结果与本机不同时
  /// 写库，返回是否改了。
  ///
  /// 毒戳纪律见 [mergeLockCredentials]：时钟走快的设备设下的口令不会永远替换本机口令，
  /// 本机已存的毒戳口令也会被下一次正常的修改盖掉。[nowMs] 缺省取当前时刻。
  Future<bool> mergeRemoteLockCredential(
    MediaLockCredential remote, {
    int? nowMs,
  }) => transaction(() async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    // 放在写入事务内，避免凭据检查和合并之间被另一条连接插入本机锁。
    final MediaLockCredential? local = await mediaLockCredential();
    if (await hasLocalMusicLocks() ||
        _pendingVerifier(local?.verifier) != null ||
        _pendingVerifier(remote.verifier) != null)
      return false;
    final MediaLockCredential merged = local == null
        ? (
            verifier: remote.verifier,
            updatedAt: capFutureSyncStamp(remote.updatedAt, nowMs: now),
          )
        : mergeLockCredentials(local, remote, nowMs: now);
    if (merged == local) return false;
    await into(mediaLockCredentials).insertOnConflictUpdate(
      MediaLockCredentialsCompanion.insert(
        credentialKey: _lockCredentialKey,
        verifier: Value(merged.verifier),
        updatedAt: merged.updatedAt,
      ),
    );
    return true;
  });

  /// Sparse per-book reader preferences, including reset tombstones for sync.
  Future<MangaReaderOverrideRow?> getMangaReaderOverride(String bookUid) =>
      (select(
        mangaReaderOverrides,
      )..where((t) => t.bookUid.equals(bookUid))).getSingleOrNull();

  Future<List<MangaReaderOverrideRow>> getAllMangaReaderOverrides() =>
      select(mangaReaderOverrides).get();

  Stream<MangaReaderOverrideRow?> watchMangaReaderOverride(String bookUid) =>
      (select(
        mangaReaderOverrides,
      )..where((t) => t.bookUid.equals(bookUid))).watchSingleOrNull();

  /// 只改其中**几个键**，其余覆盖原样保留。
  ///
  /// [setMangaReaderOverride] 是**整行替换**语义（给设置面板用：它每次传的是合并
  /// 后的完整 map）。顶栏那种「只切阅读模式」的局部改动必须走这条，否则用户在面板
  /// 里调好的 scaleType / cropBorders / tapZones / background / zoomStart 等会被一
  /// 次点击整片抹掉——而且这行带着新的 `updatedAt`，会作为权威全量快照经 sidecar 与
  /// 互联清单发出，LWW 把**对端**的完整覆盖也一并擦掉。
  Future<void> patchMangaReaderOverride(
    String bookUid,
    Map<String, Object?> patch,
  ) async {
    final MangaReaderOverrideRow? previous = await getMangaReaderOverride(
      bookUid,
    );
    final Map<String, Object?> merged = <String, Object?>{};
    if (previous != null && !previous.deleted) {
      try {
        final Object? decoded = jsonDecode(previous.overridesJson);
        if (decoded is Map) merged.addAll(decoded.cast<String, Object?>());
      } on FormatException {
        // 坏 JSON 当没有覆盖：补丁照常落地，坏值不再传播。
      }
    }
    merged.addAll(patch);
    await setMangaReaderOverride(bookUid, merged);
  }

  Future<void> setMangaReaderOverride(
    String bookUid,
    Map<String, Object?> overrides,
  ) => transaction(() async {
    if (bookUid.isEmpty ||
        await (select(epubBooks)..where((t) => t.uid.equalsIndexedKey(bookUid)))
                .getSingleOrNull() ==
            null) {
      throw ArgumentError.value(bookUid, 'bookUid', 'Unknown book');
    }
    final Map<String, Object?> sparse = Map<String, Object?>.from(overrides)
      ..removeWhere((String key, Object? value) => value == null);
    final MangaReaderOverrideRow? previous = await getMangaReaderOverride(
      bookUid,
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    await into(mangaReaderOverrides).insertOnConflictUpdate(
      MangaReaderOverrideRow(
        bookUid: bookUid,
        overridesJson: jsonEncode(sparse),
        updatedAt: previous != null && previous.updatedAt >= now
            ? previous.updatedAt + 1
            : now,
        deleted: sparse.isEmpty,
      ),
    );
  });

  /// 按 LWW 落地别的设备的覆写。[overridesJson] 是覆写表的 JSON 对象文本（同步 sidecar /
  /// 互联书目带来的不透明载荷，在各自的形状边界里已规范化）。
  ///
  /// 契约：调用方只交规范化的 JSON 对象文本。坏文本 / 不是对象属于调用方的程序错误，
  /// 在读写任何行之前抛 [FormatException]——不当空表回退：空表在这里会落成带新
  /// `updatedAt` 的删除墓碑，按 LWW 删掉本机覆写并随下一轮同步扩散。
  Future<bool> mergeMangaReaderOverride(
    String bookUid, {
    required String overridesJson,
    required int updatedAt,
    required bool deleted,
    int? nowMs,
  }) => transaction(() async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final Map<String, Object?> sparse = _decodeOverrideObject(overridesJson)
      ..removeWhere((String key, Object? value) => value == null);
    if (bookUid.isEmpty ||
        updatedAt < 0 ||
        await (select(epubBooks)..where((t) => t.uid.equalsIndexedKey(bookUid)))
                .getSingleOrNull() ==
            null) {
      return false;
    }
    final MangaReaderOverrideRow? current = await getMangaReaderOverride(
      bookUid,
    );
    // 毒戳纪律（BUG-3367）：对端严格新于已存才落地，两侧毒戳按 0；落地戳截到未来余量内。
    if (current != null &&
        !syncStampNewer(updatedAt, current.updatedAt, nowMs: now)) {
      return false;
    }
    await into(mangaReaderOverrides).insertOnConflictUpdate(
      MangaReaderOverrideRow(
        bookUid: bookUid,
        overridesJson: jsonEncode(deleted ? <String, Object?>{} : sparse),
        updatedAt: capFutureSyncStamp(updatedAt, nowMs: now),
        deleted: deleted || sparse.isEmpty,
      ),
    );
    return true;
  });

  /// 覆写表 JSON 对象文本 → 键值表。坏文本由 [jsonDecode] 抛 [FormatException]；
  /// 解出来不是 JSON 对象同样抛 [FormatException]（见 [mergeMangaReaderOverride] 的契约）。
  static Map<String, Object?> _decodeOverrideObject(String text) {
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map<String, Object?>) {
      throw FormatException(
        'manga reader overrides are not a JSON object',
        text,
      );
    }
    return Map<String, Object?>.of(decoded);
  }

  // ── per-book 自定义 CSS 跨端同步（LWW by updatedAt）──────────────────────────

  /// 记录/刷新书 [bookUid]（v82 起 = 书稳定 uid）的 CSS 文件 [relativePath] 自定义内容（保存时调，updatedAt=now）。
  Future<void> upsertBookCss(
    String bookUid,
    String relativePath,
    String content,
    int updatedAt,
  ) => into(bookCustomCss).insertOnConflictUpdate(
    BookCustomCssRow(
      bookUid: bookUid,
      relativePath: relativePath,
      content: content,
      deleted: false,
      updatedAt: updatedAt,
    ),
  );

  /// 记录书 [bookUid] 的 CSS 文件 [relativePath] 已重置回原始（重置墓碑，updatedAt=now）。
  /// 使「reset」跨端传播（LWW 较新的重置让他端也 reset）。
  Future<void> markBookCssReset(
    String bookUid,
    String relativePath,
    int updatedAt,
  ) => into(bookCustomCss).insertOnConflictUpdate(
    BookCustomCssRow(
      bookUid: bookUid,
      relativePath: relativePath,
      content: '',
      deleted: true,
      updatedAt: updatedAt,
    ),
  );

  /// 书 [bookUid] 的全部自定义 CSS 行（含重置墓碑）。sync push 快照用。
  Future<List<BookCustomCssRow>> getBookCssRows(String bookUid) =>
      (select(bookCustomCss)..where((t) => t.bookUid.equals(bookUid))).get();

  // ── 图片防剧透遮罩揭开状态（持久 per-book；书内↔图片库双向同步，BUG-898）──────────

  /// 标记书 [bookUid] 的图片 [imageKey]（extractDir 相对、解码、正斜杠归一路径）已揭开
  /// 遮罩。幂等 upsert（重复揭开刷新 [revealedAt]）。阅读器点击/手柄/音频跨图、图片库
  /// 点开都调它，DB 是唯一真相源。
  Future<void> markImageRevealed(
    String bookUid,
    String imageKey,
    int revealedAt,
  ) => into(revealedImages).insertOnConflictUpdate(
    RevealedImageRow(
      bookUid: bookUid,
      imageKey: imageKey,
      revealedAt: revealedAt,
    ),
  );

  /// 一次标记书 [bookUid] 的多张图片已揭开（音频跨多图一次全揭时批量写，省往返）。
  Future<void> markImagesRevealed(
    String bookUid,
    Iterable<String> imageKeys,
    int revealedAt,
  ) {
    final List<String> keys = imageKeys.toList(growable: false);
    if (keys.isEmpty) return Future<void>.value();
    return batch((Batch b) {
      for (final String k in keys) {
        b.insert(
          revealedImages,
          RevealedImageRow(
            bookUid: bookUid,
            imageKey: k,
            revealedAt: revealedAt,
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  /// 撤销书 [bookUid] 图片 [imageKey] 的揭开状态（插图册长按「恢复遮罩」）。删行而不是
  /// 写一条「未揭开」标记：本表的语义就是「在册即已揭开」，补一个否定态会让同一事实有
  /// 两种表示，同步与迁移都得再判一次。行不存在是正常入参（幂等）。
  Future<void> unmarkImageRevealed(String bookUid, String imageKey) =>
      (delete(revealedImages)..where(
            (t) => t.bookUid.equals(bookUid) & t.imageKey.equals(imageKey),
          ))
          .go();

  /// 书 [bookUid] 全部已揭开图片 key 集合。阅读器打开时读它灌入会话集、图片库渲染时读它
  /// 判断哪些图不遮罩。
  Future<Set<String>> getRevealedImageKeys(String bookUid) async {
    final List<RevealedImageRow> rows = await (select(
      revealedImages,
    )..where((t) => t.bookUid.equals(bookUid))).get();
    return rows.map((RevealedImageRow r) => r.imageKey).toSet();
  }

  /// 书 [bookUid] 已揭开图片 key 的实时流（图片库/阅读器 live 双向同步：一端揭开另一端
  /// 自动收到更新）。
  Stream<Set<String>> watchRevealedImageKeys(String bookUid) =>
      (select(
        revealedImages,
      )..where((t) => t.bookUid.equals(bookUid))).watch().map(
        (List<RevealedImageRow> rows) =>
            rows.map((RevealedImageRow r) => r.imageKey).toSet(),
      );

  // ── 删除传播墓碑（显式确认式）─────────────────────────────────────────────────

  /// 记一条删除墓碑（本地删资产时调；重复删同键 upsert 刷新 deletedAt，重置发布状态
  /// 与云盘文件夹处置状态）。
  ///
  /// [cloudFolderName]：书墓碑的云盘书文件夹名（`sanitizeTtuFilename(书名)`，删除时
  /// 按当时的书名取）。墓碑键可能是对端键 / 别名，不等于文件夹名；只有记下了它，云通道
  /// 才会去删云盘上的书文件夹。其它资产 / 拿不到书名时留 null。
  Future<void> writeSyncDeletionTombstone(
    String mediaType,
    String itemKey,
    int deletedAt, {
    String? cloudFolderName,
  }) => into(syncDeletionTombstones).insertOnConflictUpdate(
    SyncDeletionTombstoneRow(
      mediaType: mediaType,
      itemKey: itemKey,
      deletedAt: deletedAt,
      remotePublishedAt: 0,
      cloudFolderName: (cloudFolderName == null || cloudFolderName.isEmpty)
          ? null
          : cloudFolderName,
      cloudFolderState: TombstoneCloudFolderState.pending.dbValue,
    ),
  );

  /// [writeSyncDeletionTombstone] 的批量形态（BUG-4748）：同一 [mediaType]、同一
  /// [deletedAt] 的一批键走一个 batch（一个事务），视频库一次删上万条时不再是上万次
  /// 独立提交。逐键语义与单条版一致（无云盘文件夹名）。
  Future<void> writeSyncDeletionTombstones(
    String mediaType,
    Iterable<String> itemKeys,
    int deletedAt,
  ) {
    return writeSyncDeletionTombstonesAt(mediaType, <String, int>{
      for (final String key in itemKeys) key: deletedAt,
    });
  }

  /// [writeSyncDeletionTombstones] 的逐键戳形态（同步落地对端墓碑）：itemKey → deletedAt。
  Future<void> writeSyncDeletionTombstonesAt(
    String mediaType,
    Map<String, int> deletedAtByKey,
  ) {
    if (deletedAtByKey.isEmpty) return Future<void>.value();
    return batch((Batch b) {
      b.insertAllOnConflictUpdate(
        syncDeletionTombstones,
        <SyncDeletionTombstoneRow>[
          for (final MapEntry<String, int> e in deletedAtByKey.entries)
            SyncDeletionTombstoneRow(
              mediaType: mediaType,
              itemKey: e.key,
              deletedAt: e.value,
              remotePublishedAt: 0,
              cloudFolderName: null,
              cloudFolderState: TombstoneCloudFolderState.pending.dbValue,
            ),
        ],
      );
    });
  }

  /// 清除某资产的删除墓碑（重新导入 / 新增同 (mediaType, itemKey) 时调，防误删复活）。
  Future<void> clearSyncDeletionTombstone(String mediaType, String itemKey) =>
      clearSyncDeletionTombstones(mediaType, <String>[itemKey]);

  /// [clearSyncDeletionTombstone] 的批量版：一条语句。
  Future<void> clearSyncDeletionTombstones(
    String mediaType,
    Iterable<String> itemKeys,
  ) =>
      (delete(syncDeletionTombstones)..where(
            (t) => t.mediaType.equals(mediaType) & t.itemKey.isInKeys(itemKeys),
          ))
          .go();

  /// 全部删除墓碑（sync 发布 / compare 对话框读）。
  Future<List<SyncDeletionTombstoneRow>> getSyncDeletionTombstones() =>
      select(syncDeletionTombstones).get();

  /// 某种资产的删除墓碑。
  Future<List<SyncDeletionTombstoneRow>> getSyncDeletionTombstonesOfType(
    String mediaType,
  ) => (select(
    syncDeletionTombstones,
  )..where((t) => t.mediaType.equals(mediaType))).get();

  /// 某种资产的删除墓碑，按 itemKey → deletedAt（远端清单剔除本端已删条目用）。
  Future<Map<String, int>> getSyncDeletionDeletedAtByKey(
    String mediaType,
  ) async {
    return <String, int>{
      for (final SyncDeletionTombstoneRow row
          in await getSyncDeletionTombstonesOfType(mediaType))
        row.itemKey: row.deletedAt,
    };
  }

  /// 记下某墓碑的云盘书文件夹处置结论（v142，[TombstoneCloudFolderState]）。只在真的
  /// 删掉了（[TombstoneCloudFolderState.deleted]）或核实云盘上本就没有
  /// （[TombstoneCloudFolderState.absent]）时调；删失败保持未处置，下一轮重试。
  Future<void> markSyncDeletionCloudFolderState(
    String mediaType,
    String itemKey,
    TombstoneCloudFolderState state,
  ) =>
      (update(syncDeletionTombstones)..where(
            (t) => t.mediaType.equals(mediaType) & t.itemKey.equals(itemKey),
          ))
          .write(
            SyncDeletionTombstonesCompanion(
              cloudFolderState: Value(state.dbValue),
            ),
          );

  /// 标记某墓碑已发布到远端（避免每轮重发；[publishedAt] = 发布时刻）。
  Future<void> markSyncDeletionPublished(
    String mediaType,
    String itemKey,
    int publishedAt,
  ) =>
      (update(syncDeletionTombstones)..where(
            (t) => t.mediaType.equals(mediaType) & t.itemKey.equals(itemKey),
          ))
          .write(
            SyncDeletionTombstonesCompanion(
              remotePublishedAt: Value(publishedAt),
            ),
          );

  /// LWW 合并远端 CSS 快照进书 [bookKey]。[remote] 是远端每个 relativePath 的
  /// (content, deleted, updatedAt)。逐 relativePath 比 updatedAt 取较新写本地行；返回
  /// **本地实际发生变化**的 (relativePath, content, deleted) 列表，供调用方把较新内容
  /// 写穿磁盘（BookCssRepository.saveCss / resetFile）——DB 只是时间戳载体，磁盘才是
  /// 渲染真相源。幂等（同快照重复合并第二次返回空）。
  Future<List<({String relativePath, String content, bool deleted})>>
  mergeRemoteBookCss(
    String bookUid,
    Map<String, ({String content, bool deleted, int updatedAt})> remote, {
    int? nowMs,
  }) => transaction(() async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final Map<String, BookCustomCssRow> localByPath =
        <String, BookCustomCssRow>{
          for (final BookCustomCssRow r in await getBookCssRows(bookUid))
            r.relativePath: r,
        };
    final List<({String relativePath, String content, bool deleted})> changed =
        <({String relativePath, String content, bool deleted})>[];
    for (final MapEntry<String, ({String content, bool deleted, int updatedAt})>
        e
        in remote.entries) {
      final BookCustomCssRow? local = localByPath[e.key];
      // 远端严格更新才落地（相等 / 更旧不动，防每轮写放大 + 保留本地更新）。两侧毒戳按 0、
      // 落地截戳（BUG-3367）。
      if (local != null &&
          !syncStampNewer(e.value.updatedAt, local.updatedAt, nowMs: now)) {
        continue;
      }
      await into(bookCustomCss).insertOnConflictUpdate(
        BookCustomCssRow(
          bookUid: bookUid,
          relativePath: e.key,
          content: e.value.deleted ? '' : e.value.content,
          deleted: e.value.deleted,
          updatedAt: capFutureSyncStamp(e.value.updatedAt, nowMs: now),
        ),
      );
      changed.add((
        relativePath: e.key,
        content: e.value.content,
        deleted: e.value.deleted,
      ));
    }
    return changed;
  });

  Future<Set<String>> getVideoBookUidsForAllTags(Set<int> tagIds) =>
      _entryKeysForAllTags(TagHostKind.video, tagIds);

  // ── profiles ──────────────────────────────────────────────────────
  Future<List<ProfileRow>> getAllProfiles() =>
      (select(profiles)..orderBy([(t) => OrderingTerm.asc(t.createdAt)])).get();

  Future<ProfileRow?> getProfileById(int id) =>
      (select(profiles)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<int> insertProfile(ProfilesCompanion p) => into(profiles).insert(p);

  Future<void> updateProfileName(int id, String name) =>
      (update(profiles)..where((t) => t.id.equals(id))).write(
        ProfilesCompanion(
          name: Value(name),
          updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
        ),
      );

  Future<int> deleteProfile(int id) =>
      (delete(profiles)..where((t) => t.id.equals(id))).go();

  Future<int> countProfiles() async {
    final cnt = countAll();
    final q = selectOnly(profiles)..addColumns([cnt]);
    final row = await q.getSingle();
    return row.read(cnt)!;
  }

  // ── Profile 分区（v105：统计按 Profile 隔离）────────────────────
  // 住这一层而不是 _FushiDbStatistics：删除原语在 _FushiDbContentMisc、写入 /
  // 读取在 _FushiDbStatistics，mixin 只能向下看，公共解析点必须在两者之下。

  /// 按行现读经偏好入口（[FushiDatabase.getPref]）。
  @rawPrefAccess
  Future<String?> _prefValueOf(String key) =>
      (this as FushiDatabase).getPref(key);

  /// 写入侧的统计历法：**激活配置**的「今日」重置整点与周起始日，与
  /// [resolveActiveProfileId] 一样现读偏好表（偏好表 = 激活配置的 live 值），不经任何
  /// 进程级静态镜像，也不要求本连接的偏好缓存已装载——后台 isolate 连接、无头进程、
  /// 纯 DB 测试里的写入同样按库里那份设置派生 dateKey。
  ///
  /// DB 层派生 dateKey 的写入口（`addActivityEvent` / `insertGalgameSession` /
  /// `recordMiningEvent` / 编辑会话）一律经它：这些行盖的 `profile_id` 也是激活配置，
  /// 日界与归属出自同一张表。
  Future<StatCalendar> resolveActiveStatCalendar() async {
    Object? decoded(String? raw) =>
        raw == null ? null : PrefCodec.decodeUntyped(raw);
    return StatCalendar(
      dayResetHour: StatCalendar.normalizeDayResetHour(
        decoded(await _prefValueOf(kStatDayResetHourPrefKey)),
      ),
      weekStartDay: StatCalendar.normalizeWeekStartDay(
        decoded(await _prefValueOf(kStatWeekStartPrefKey)),
      ),
    );
  }

  /// [at] 按激活配置的统计历法所属的统计日（[resolveActiveStatCalendar] 的 dateKey）。
  /// 只有库句柄的写入方（查词计数、制卡历史、收藏）记「今天」时用它，与 DB 层自己派生
  /// dateKey 的写入口同一个来源。
  Future<String> resolveActiveStatDateKey(DateTime at) async =>
      (await resolveActiveStatCalendar()).dateKeyOf(at);

  /// 当前激活的 Profile id（统计分区键的**唯一**解析点）。
  ///
  /// 读 `active_profile_id` 偏好并验证该 Profile 还在；不在 / 缺失时退到最早建的
  /// Profile（与 fushi 层 `ensureDefaultProfile` 的兜底同序）；库里一个 Profile
  /// 都没有时返回 0——只在纯 DB 测试里出现（app 启动即 `ensureDefaultProfile`），
  /// 此时写入盖 0、读取滤 0，测试里写读自洽。**不在这里建 Profile**：建
  /// Profile 必须连带快照设置（`snapshotCurrentSettings`，在 fushi 层），DB 层
  /// 造一个空快照的 Profile 会让下次 `applyProfile` 把全部偏好剪光。
  Future<int> resolveActiveProfileId() async {
    final String? raw = await _prefValueOf(kActiveProfileIdPrefKey);
    final int fromPref = int.tryParse(raw ?? '') ?? -1;
    if (fromPref > 0 && await getProfileById(fromPref) != null) {
      return fromPref;
    }
    final List<ProfileRow> all = await getAllProfiles();
    return all.isEmpty ? 0 : all.first.id;
  }

  /// legacy 统计家族归属的 Profile id（[kStatLegacyProfileIdPrefKey]）；null =
  /// 无归属 = 对所有 Profile 可见。
  Future<int?> getStatLegacyProfileId() async {
    final String? raw = await _prefValueOf(kStatLegacyProfileIdPrefKey);
    final int? id = int.tryParse(raw ?? '');
    return id != null && id > 0 ? id : null;
  }

  /// legacy 统计行对 [profileId] 是否可见（读取面与「清空全部」的 legacy 删行
  /// 共用同一判据：看不见的历史不能被另一个 Profile 的清空连带删掉）。
  Future<bool> legacyStatsVisibleTo(int profileId) async {
    final int? owner = await getStatLegacyProfileId();
    return owner == null || owner == profileId;
  }

  /// 缺席 `profileId` 的段补上当前激活 Profile（写入方不用知道 Profile）。
  Future<StudySegmentsCompanion> _stampStudySegmentProfile(
    StudySegmentsCompanion row,
  ) async => row.profileId.present
      ? row
      : row.copyWith(profileId: Value(await resolveActiveProfileId()));

  // ── profile settings ─────────────────────────────────────────────
  Future<List<ProfileSettingRow>> getProfileSettings(int profileId) => (select(
    profileSettings,
  )..where((t) => t.profileId.equals(profileId))).get();

  /// 所有 Profile 在 ([category], [key]) 这一行上的值：Profile id → value（没有这一行的
  /// Profile 不在结果里）。组合格式检测（`combo/role`）用它一次查全库，不逐个读整份快照。
  Future<Map<int, String>> profileSettingValuesOf(
    String category,
    String key,
  ) async => <int, String>{
    for (final ProfileSettingRow r in await (select(
      profileSettings,
    )..where((t) => t.category.equals(category) & t.key.equals(key))).get())
      r.profileId: r.value,
  };

  Future<void> upsertProfileSetting(ProfileSettingsCompanion s) =>
      into(profileSettings).insert(
        s,
        onConflict: DoUpdate(
          (old) => ProfileSettingsCompanion(value: s.value),
          target: [
            profileSettings.profileId,
            profileSettings.category,
            profileSettings.key,
          ],
        ),
      );

  /// 删掉 [profileId] 快照里的一行设置（[category] + [key]）。
  Future<int> deleteProfileSetting(
    int profileId,
    String category,
    String key,
  ) =>
      (delete(profileSettings)..where(
            (t) =>
                t.profileId.equals(profileId) &
                t.category.equals(category) &
                t.key.equals(key),
          ))
          .go();

  Future<void> replaceProfileSettings(
    int profileId,
    List<ProfileSettingsCompanion> settings,
  ) => transaction(() async {
    await (delete(
      profileSettings,
    )..where((t) => t.profileId.equals(profileId))).go();
    await batch((b) {
      for (final s in settings) {
        b.insert(profileSettings, s);
      }
    });
  });

  // ── media type profiles ──────────────────────────────────────────
  Future<List<MediaTypeProfileRow>> getAllMediaTypeProfiles() =>
      select(mediaTypeProfiles).get();

  Future<MediaTypeProfileRow?> getMediaTypeProfile(String mediaType) => (select(
    mediaTypeProfiles,
  )..where((t) => t.mediaType.equals(mediaType))).getSingleOrNull();

  Future<void> setMediaTypeProfile(String mediaType, int profileId) =>
      into(mediaTypeProfiles).insertOnConflictUpdate(
        MediaTypeProfilesCompanion.insert(
          mediaType: mediaType,
          profileId: profileId,
        ),
      );

  Future<int> deleteMediaTypeProfile(String mediaType) => (delete(
    mediaTypeProfiles,
  )..where((t) => t.mediaType.equals(mediaType))).go();

  // ── language profiles ────────────────────────────────────────────
  // 键是**归一化后**的语言标签（`normalizeLanguageBinding`），不是内容语言列里
  // 的原始 BCP-47 串。归一在 fushi 侧的 ProfileRepository 做，这层只存取。
  Future<List<LanguageProfileRow>> getAllLanguageProfiles() =>
      select(languageProfiles).get();

  Future<LanguageProfileRow?> getLanguageProfile(String languageTag) => (select(
    languageProfiles,
  )..where((t) => t.languageTag.equals(languageTag))).getSingleOrNull();

  Future<void> setLanguageProfile(String languageTag, int profileId) =>
      into(languageProfiles).insertOnConflictUpdate(
        LanguageProfilesCompanion.insert(
          languageTag: languageTag,
          profileId: profileId,
        ),
      );

  Future<int> deleteLanguageProfile(String languageTag) => (delete(
    languageProfiles,
  )..where((t) => t.languageTag.equals(languageTag))).go();

  // ── book profiles ────────────────────────────────────────────────
  /// 全部作品级配置绑定（组合迁移报告统计「某组合挂在多少部作品上」用）。
  Future<List<BookProfileRow>> getAllBookProfiles() =>
      select(bookProfiles).get();

  Future<BookProfileRow?> getBookProfile(String bookKey) => (select(
    bookProfiles,
  )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();

  Future<void> setBookProfile(String bookKey, int profileId) =>
      into(bookProfiles).insertOnConflictUpdate(
        BookProfilesCompanion.insert(bookKey: bookKey, profileId: profileId),
      );

  Future<int> deleteBookProfile(String bookKey) =>
      (delete(bookProfiles)..where((t) => t.bookKey.equals(bookKey))).go();

  // ── sync baselines ──────────────────────────────────────────────
  /// 读某资产某维度的基线版本；无记录返回 null。
  Future<int?> getSyncBaseline(String assetKey, String dimension) async {
    final SyncBaselineRow? row =
        await (select(syncBaselines)..where(
              (t) =>
                  t.assetKey.equals(assetKey) & t.dimension.equals(dimension),
            ))
            .getSingleOrNull();
    return row?.baseVersion;
  }

  /// 一次取回某维度的全部基线（assetKey → baseVersion）。
  ///
  /// 互联进度 sweep 每轮要看每个条目的基线与「待确认」基线，逐条
  /// [getSyncBaseline] 是 N+1；整轮先用这里一条查询读齐，在内存里判定。
  Future<Map<String, int>> getSyncBaselinesForDimension(
    String dimension,
  ) async {
    final List<SyncBaselineRow> rows = await (select(
      syncBaselines,
    )..where((t) => t.dimension.equals(dimension))).get();
    return <String, int>{
      for (final SyncBaselineRow row in rows) row.assetKey: row.baseVersion,
    };
  }

  /// 写/更新基线版本（主键 assetKey+dimension upsert）。
  Future<void> setSyncBaseline(
    String assetKey,
    String dimension,
    int baseVersion,
  ) => into(syncBaselines).insertOnConflictUpdate(
    SyncBaselinesCompanion(
      assetKey: Value(assetKey),
      dimension: Value(dimension),
      baseVersion: Value(baseVersion),
    ),
  );

  /// 批量写某维度的基线（assetKey → baseVersion，upsert）。
  Future<void> setSyncBaselines(String dimension, Map<String, int> values) =>
      batch((Batch b) {
        b.insertAllOnConflictUpdate(syncBaselines, <SyncBaselinesCompanion>[
          for (final MapEntry<String, int> e in values.entries)
            SyncBaselinesCompanion.insert(
              assetKey: e.key,
              dimension: dimension,
              baseVersion: e.value,
            ),
        ]);
      });

  /// 批量补某维度**还没有**的基线（assetKey → baseVersion）；已有的行原样不动——
  /// 判定之后别处已推进的基线比这份旧，不能被盖回去。
  Future<void> insertMissingSyncBaselines(
    String dimension,
    Map<String, int> values,
  ) => batch((Batch b) {
    b.insertAll(syncBaselines, <SyncBaselinesCompanion>[
      for (final MapEntry<String, int> e in values.entries)
        SyncBaselinesCompanion.insert(
          assetKey: e.key,
          dimension: dimension,
          baseVersion: e.value,
        ),
    ], mode: InsertMode.insertOrIgnore);
  });

  /// 批量删掉某维度的基线行（没有的键跳过）。
  Future<void> deleteSyncBaselines(
    String dimension,
    Iterable<String> assetKeys,
  ) =>
      (delete(syncBaselines)..where(
            (t) =>
                t.dimension.equals(dimension) & t.assetKey.isInKeys(assetKeys),
          ))
          .go();

  /// 删掉某资产某维度的基线行（无记录时无操作）。
  Future<void> deleteSyncBaseline(String assetKey, String dimension) =>
      (delete(syncBaselines)..where(
            (t) => t.assetKey.equals(assetKey) & t.dimension.equals(dimension),
          ))
          .go();
}

/// 合集宿主的条目键是合集 id 的十进制串；负 id 是视频库叠加出的虚拟合集（BUG-5601），
/// 用户给它设隐私 / NSFW / 上锁时先物化，键换成真合集 id（[_writableCollectionId]）。
Future<String> _writableHostEntryKey(TagHostKind kind, String entryKey) async {
  if (kind != TagHostKind.collection) return entryKey;
  final int? id = collectionIdOfTagEntryKey(entryKey);
  if (id == null || id > 0) return entryKey;
  return collectionTagEntryKey(await _writableCollectionId(id));
}

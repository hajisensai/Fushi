part of 'database.dart';

/// `source_entries` 里「用户从库里移除了、文件还留在来源文件夹」的那些成员
/// （[kSourceEntryDismissedRole]，反馈 XuYRmdvJOi），以及「来源里的文件对应库里哪一条」的
/// 两种事实：认领（`primary`）与没有认领权的同一条（[kSourceEntryDuplicateRole]）。
///
/// 一条标记 = 来源根下的一个文件 / 归组单元：扫描见到它就跳过，直到用户在来源页恢复、
/// 自己重新导入，或那里换成了另一份内容。列的用法：
/// - `media_uid` 是被移除条目原来的库身份（一部多集视频的各集、同一本书的几份副本共用一个，
///   来源页据此并成一条）；
/// - `content_fp` 是移除当时的内容指纹（挪了位置 / 改了名时按它认，换成别的文件时按它放行）；
/// - `first_missing_at` 是用户移除它的时刻；
/// - `state` 仍是「最近一轮扫描见没见到这个文件」。
///
/// 写入只有一个口：各类条目的删除事务（[FushiDatabase.deleteEpubBooks] /
/// [FushiDatabase.deleteVideoBooks] / [FushiDatabase.deleteGalgame]）在调用方声明「这是用户
/// 删的」时调 [dismissSourceEntriesOf]。对账回收、换版替换、导入回滚、备份剪枝不声明，
/// 所以不会被记成用户删过；表设备本地，不随同步 / 互联 / 备份走。
///
/// 「这些条目在来源里是哪些文件」只有一份答案（[_unitsOfEntries]）：认领行、没有认领权的
/// 同一条，再加条目自己记着的原件路径（视频文件、游戏 exe）。
extension SourceDismissalsDao on _$FushiDatabase {
  /// 在写事务**之外**先把 [uids]（来源种类 [mediaTypes]）各文件的内容指纹取好，再跑 [action]；
  /// 其中的 [dismissSourceEntriesOf] 直接用取好的，写事务里不碰磁盘。各删除入口自己包着这
  /// 一层；把删除放进更大的事务的调用方要在开事务之前先包一层。
  Future<T> withSourceDismissalFingerprints<T>({
    required Set<String> mediaTypes,
    required Iterable<String> uids,
    required Future<T> Function() action,
  }) async {
    final Set<String> wanted = uids.toSet();
    if (_DismissalFingerprints.of(this)?.uids.containsAll(wanted) ?? false) {
      return action();
    }
    final Map<int, MediaSourceRow> sources = await _sourcesOfKinds(mediaTypes);
    final Map<String, String?> byPath = await localSourceUnitFingerprints(
      <String>[
        for (final _DismissedUnit u in await _unitsOfEntries(
          mediaTypes,
          wanted,
          sources,
        ))
          if (_localPathOf(sources[u.sourceId]!, u.rel) case final String path)
            path,
      ],
    );
    return runZoned(
      action,
      zoneValues: <Object?, Object?>{
        _DismissalFingerprints: _DismissalFingerprints(this, wanted, byPath),
      },
    );
  }

  /// 把条目 [uids]（来源种类 [mediaTypes]）在各来源里的文件改记成「已移除」。必须在删行的
  /// 同一个事务里、删行之前调，外面包一层 [withSourceDismissalFingerprints]（没包、或两者之间
  /// 才认领上的文件没有指纹：照样跳过，下次扫描见到时补记）。
  ///
  /// 同一个文件落在几个互相嵌套 / 重叠的同类来源里时，每个来源各记一条：只有第一个扫到它
  /// 的来源有认领，别的来源下次扫描会把它当成新文件再导一遍。
  Future<void> dismissSourceEntriesOf({
    required Set<String> mediaTypes,
    required Iterable<String> uids,
    int? nowMs,
  }) async {
    final Map<int, MediaSourceRow> sources = await _sourcesOfKinds(mediaTypes);
    final List<_DismissedUnit> units = await _unitsOfEntries(
      mediaTypes,
      uids.toSet(),
      sources,
    );
    if (units.isEmpty) return;
    final Map<String, String?> fingerprints =
        _DismissalFingerprints.of(this)?.byPath ?? const <String, String?>{};
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final Map<(int, String), SourceEntriesCompanion> rows =
        <(int, String), SourceEntriesCompanion>{};
    for (final _DismissedUnit u in units) {
      final MediaSourceRow source = sources[u.sourceId]!;
      final String? local = _localPathOf(source, u.rel);
      final String? fingerprint = local != null
          ? fingerprints[local]
          // 远端漫画卷的签名含逐页清单，与单个文件的指纹不是一回事：留空，下次扫描补记。
          : u.mediaType == SourceLibraryKind.manga.dbValue
          ? null
          : u.signature;
      for (final (int id, String rel) in <(int, String)>[
        (u.sourceId, u.rel),
        ..._overlappingMembers(source, u.rel, sources.values),
      ]) {
        final SourceEntryRow? there = await _sourceEntryAt(id, rel);
        // 那个来源里这个文件对应的是另一个条目：不是用户删的那个，不动。
        if (there != null &&
            _kEntryRoles.contains(there.entryRole) &&
            there.mediaUid != u.uid) {
          continue;
        }
        rows[(id, rel)] = SourceEntriesCompanion.insert(
          sourceId: id,
          relPath: rel,
          entryRole: kSourceEntryDismissedRole,
          mediaType: u.mediaType,
          mediaUid: Value<String?>(u.uid),
          contentFp: Value<String?>(fingerprint),
          firstMissingAt: Value<int?>(now),
          // 覆盖认领行时旧列（签名、大小、上一轮的状态）不能留着。
          unitSignature: const Value<String?>(null),
          sizeBytes: const Value<int?>(null),
          mtimeMs: const Value<int?>(null),
          state: const Value<String>('present'),
        );
      }
    }
    await batch(
      (Batch b) =>
          b.insertAllOnConflictUpdate(sourceEntries, rows.values.toList()),
    );
  }

  Future<Map<int, MediaSourceRow>> _sourcesOfKinds(Set<String> kinds) async =>
      <int, MediaSourceRow>{
        for (final MediaSourceRow s in await (select(
          mediaSources,
        )..where(($MediaSourcesTable t) => t.mediaKind.isIn(kinds))).get())
          s.id: s,
      };

  /// 条目 [uids] 在来源 [sources]（全部是 [mediaTypes] 种类）里的文件 / 归组单元，每个一条。
  Future<List<_DismissedUnit>> _unitsOfEntries(
    Set<String> mediaTypes,
    Set<String> uids,
    Map<int, MediaSourceRow> sources,
  ) async {
    if (uids.isEmpty || sources.isEmpty) return const <_DismissedUnit>[];
    final List<_DismissedUnit> units = <_DismissedUnit>[];
    final Set<(int, String)> known = <(int, String)>{};
    final List<List<String>> chunks = _dismissalChunks(
      uids.toList(growable: false),
    ).toList(growable: false);
    for (final List<String> part in chunks) {
      for (final SourceEntryRow row
          in await (select(sourceEntries)..where(
                ($SourceEntriesTable t) =>
                    t.mediaType.isIn(mediaTypes) &
                    t.mediaUid.isIn(part) &
                    t.entryRole.isIn(_kEntryRoles),
              ))
              .get()) {
        if (!sources.containsKey(row.sourceId)) continue;
        known.add((row.sourceId, row.relPath));
        units.add((
          sourceId: row.sourceId,
          rel: row.relPath,
          mediaType: row.mediaType,
          uid: row.mediaUid!,
          signature: row.unitSignature,
        ));
      }
    }
    void addMember(String uid, int sourceId, String rel) {
      final MediaSourceRow? source = sources[sourceId];
      if (source == null || !known.add((sourceId, rel))) return;
      units.add((
        sourceId: sourceId,
        rel: rel,
        mediaType: source.mediaKind,
        uid: uid,
        signature: null,
      ));
    }

    void addPath(String uid, StoredPath path) {
      if (path is SourcePath) {
        addMember(
          uid,
          path.sourceId,
          path.rel.isEmpty ? kSourceEntryRootRel : path.rel,
        );
      }
      final String local = rootRegistry.localPathOrEmpty(path);
      if (local.isEmpty) return;
      for (final (int id, String rel) in _localMembersAt(
        local,
        sources.values,
      )) {
        addMember(uid, id, rel);
      }
    }

    // 条目自己记着原件在哪的种类：手动添加的（从没被来源认领过）、扫描进行中还没落库的
    // 认领，都靠它认出来。书 / 漫画 / 有声书的行不记原件，靠 [recordImportedSourceFile]
    // 与扫描判重时留下的那一条。
    if (mediaTypes.contains(SourceLibraryKind.video.dbValue)) {
      for (final List<String> part in chunks) {
        for (final VideoBookRow row in await (select(
          videoBookEntries,
        )..where((t) => t.bookUid.isInKeys(part))).get()) {
          videoBookFilePaths(
            row,
          ).forEach((StoredPath path) => addPath(row.bookUid, path));
        }
      }
    }
    if (mediaTypes.contains(SourceLibraryKind.game.dbValue)) {
      for (final List<String> part in chunks) {
        for (final GalgameRow row in await (select(
          galgames,
        )..where((t) => t.id.isInKeys(part))).get()) {
          if (row.exePath case final StoredPath exe) addPath(row.id, exe);
        }
      }
    }
    return units;
  }

  /// 书行 [uid]（`epub_books.uid`）刚从本地文件 / 目录 [path] 导入（[mediaType] 是收这种书的
  /// 来源种类；只有字幕与音频的书传有声书，[path] 是它的音频）：[path] 落在书类来源里时，记下「来源里的这个文件就是这一条」。
  ///
  /// - 带着「已移除」标记的：用户自己又把它加回来了，标记改成这条事实；同一个被移除条目在
  ///   别处的标记（另一份副本、另一个来源里的那份）说的也是它，一起改；
  /// - 来源还没见过它的：补记一条（只对收 [mediaType] 的来源；有声书来源按文件记，扫描时归到
  ///   它所在的书目录）。[importedBy] 是正在扫描的来源自己，它随后记的是认领，不在这里记；
  /// - 已经认领着在库的另一条、或判定不是本类媒体的，不动。
  Future<void> recordImportedSourceFile({
    required String mediaType,
    required String path,
    required String uid,
    int? importedBy,
  }) async {
    if (path.isEmpty || uid.isEmpty) return;
    final Map<int, MediaSourceRow> sources = await _sourcesOfKinds(
      kBookRowSourceMediaTypes,
    );
    final List<(int, String)> members = _localMembersAt(path, sources.values);
    if (members.isEmpty) return;
    await transaction(() async {
      final Set<String> returned = <String>{};
      for (final (int id, String member) in members) {
        final String kind = sources[id]!.mediaKind;
        String rel = member;
        SourceEntryRow? there = await _sourceEntryAt(id, rel);
        // 有声书的标记记在书目录上，导入的是目录里的正文 / 音频。
        if (kind == SourceLibraryKind.audiobook.dbValue) {
          for (final String at in _selfAndAncestors(member)) {
            final SourceEntryRow? row = await _sourceEntryAt(id, at);
            if (row?.entryRole != kSourceEntryDismissedRole) continue;
            rel = at;
            there = row;
            break;
          }
        }
        if (there?.entryRole == kSourceEntryDismissedRole) {
          if (there!.mediaUid case final String old) returned.add(old);
        } else {
          final bool takes =
              kind == mediaType ||
              (kind == SourceLibraryKind.audiobook.dbValue &&
                  mediaType == SourceLibraryKind.book.dbValue);
          if (!takes || id == importedBy) continue;
          if (there != null && there.entryRole != kSourceEntryDuplicateRole) {
            final String? claimed = there.mediaUid;
            if (there.entryRole != 'primary' ||
                claimed == uid ||
                (claimed != null && await _bookUidExists(claimed))) {
              continue;
            }
          }
        }
        await into(sourceEntries).insertOnConflictUpdate(
          SourceEntriesCompanion.insert(
            sourceId: id,
            relPath: rel,
            entryRole: kSourceEntryDuplicateRole,
            mediaType: kind,
            mediaUid: Value<String?>(uid),
            unitSignature: const Value<String?>(null),
            contentFp: const Value<String?>(null),
            state: const Value<String>('present'),
            firstMissingAt: const Value<int?>(null),
          ),
        );
      }
      if (returned.isEmpty) return;
      await (update(sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.entryRole.equals(kSourceEntryDismissedRole) &
                t.mediaType.isIn(kBookRowSourceMediaTypes) &
                t.mediaUid.isIn(returned),
          ))
          .write(
            SourceEntriesCompanion(
              entryRole: const Value<String>(kSourceEntryDuplicateRole),
              mediaUid: Value<String?>(uid),
              contentFp: const Value<String?>(null),
              firstMissingAt: const Value<int?>(null),
            ),
          );
    });
  }

  /// 用户自己把游戏 exe [path] 重新加进了库，条目是 [uid]：它所在的游戏目录（或 exe 自己）的
  /// 「已移除」标记改回认领。游戏来源扫描本来就认领目录里手动添加的游戏，所以这里不是
  /// [kSourceEntryDuplicateRole]；没有标记的不用记，游戏行自己记着 exe 在哪。
  Future<void> reclaimDismissedGameSource({
    required String path,
    required String uid,
  }) async {
    if (path.isEmpty || uid.isEmpty) return;
    final Map<int, MediaSourceRow> sources = await _sourcesOfKinds(<String>{
      SourceLibraryKind.game.dbValue,
    });
    for (final (int id, String rel) in _localMembersAt(path, sources.values)) {
      final List<String> rels = _selfAndAncestors(rel).toList(growable: false);
      await (update(sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(id) &
                t.relPath.isIn(rels) &
                t.entryRole.equals(kSourceEntryDismissedRole),
          ))
          .write(
            SourceEntriesCompanion(
              entryRole: const Value<String>('primary'),
              mediaUid: Value<String?>(uid),
              contentFp: const Value<String?>(null),
              state: const Value<String>('present'),
              firstMissingAt: const Value<int?>(null),
            ),
          );
    }
  }

  /// 来源 [sourceId] 的「已移除」标记（新移除的在前）。
  Future<List<SourceEntryRow>> dismissedSourceEntries(int sourceId) =>
      (select(sourceEntries)
            ..where(
              ($SourceEntriesTable t) =>
                  t.sourceId.equals(sourceId) &
                  t.entryRole.equals(kSourceEntryDismissedRole),
            )
            ..orderBy(<OrderClauseGenerator<$SourceEntriesTable>>[
              ($SourceEntriesTable t) => OrderingTerm.desc(t.firstMissingAt),
              ($SourceEntriesTable t) => OrderingTerm.asc(t.relPath),
            ]))
          .get();

  /// 来源 [sourceId] 里 [relPaths] 的「已移除」标记，连同重叠来源里同一个文件的、以及别的来源
  /// 里同一个被移除条目（各有一份副本）的那几条。
  Future<List<SourceEntryRow>> dismissedSourceEntriesAt(
    int sourceId,
    Iterable<String> relPaths,
  ) async {
    final List<MediaSourceRow> all = await select(mediaSources).get();
    MediaSourceRow? source;
    for (final MediaSourceRow row in all) {
      if (row.id == sourceId) source = row;
    }
    if (source == null) return const <SourceEntryRow>[];
    final List<SourceEntryRow> marks = <SourceEntryRow>[];
    for (final String rel in relPaths.toSet()) {
      for (final (int id, String at) in <(int, String)>[
        (sourceId, rel),
        ..._overlappingMembers(source, rel, all),
      ]) {
        final SourceEntryRow? row = await _sourceEntryAt(id, at);
        if (row?.entryRole == kSourceEntryDismissedRole) marks.add(row!);
      }
    }
    final Set<(int, String)> found = <(int, String)>{
      for (final SourceEntryRow mark in marks) (mark.sourceId, mark.relPath),
    };
    for (final List<String> part in _dismissalChunks(<String>[
      ...<String>{for (final SourceEntryRow mark in marks) ?mark.mediaUid},
    ])) {
      for (final SourceEntryRow row
          in await (select(sourceEntries)..where(
                ($SourceEntriesTable t) =>
                    t.sourceId.equals(sourceId).not() &
                    t.mediaType.equals(source!.mediaKind) &
                    t.mediaUid.isIn(part) &
                    t.entryRole.equals(kSourceEntryDismissedRole),
              ))
              .get()) {
        if (found.add((row.sourceId, row.relPath))) marks.add(row);
      }
    }
    return marks;
  }

  /// 撤掉 [dismissedSourceEntriesAt] 那些标记，下次扫描照常导入。返回撤掉的标记。
  Future<List<SourceEntryRow>> restoreDismissedSourceEntries(
    int sourceId,
    Iterable<String> relPaths,
  ) => transaction(() async {
    final List<SourceEntryRow> marks = await dismissedSourceEntriesAt(
      sourceId,
      relPaths,
    );
    for (final SourceEntryRow mark in marks) {
      await (delete(sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(mark.sourceId) &
                t.relPath.equals(mark.relPath),
          ))
          .go();
    }
    return marks;
  });

  /// 来源 [sourceId] 从头开始：清掉它全部的「已移除」标记。app 里移除来源时整行连带删掉；
  /// 服务端的来源行在库根移出配置后还留着，库根重新加进配置时调它。
  Future<void> forgetDismissedSourceEntries(int sourceId) =>
      (delete(sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(sourceId) &
                t.entryRole.equals(kSourceEntryDismissedRole),
          ))
          .go();

  /// 撤销一次恢复：把 [marks] 原样放回，返回放回了几条。来源已删、或那个文件已经又有了
  /// 自己的成员行（重新导入了）的跳过。
  Future<int> putBackDismissedSourceEntries(Iterable<SourceEntryRow> marks) =>
      transaction(() async {
        final Set<int> sources = <int>{
          for (final MediaSourceRow row in await select(mediaSources).get())
            row.id,
        };
        int put = 0;
        for (final SourceEntryRow mark in marks) {
          if (!sources.contains(mark.sourceId) ||
              await _sourceEntryAt(mark.sourceId, mark.relPath) != null) {
            continue;
          }
          await into(sourceEntries).insert(mark);
          put++;
        }
        return put;
      });

  Future<bool> _bookUidExists(String uid) async =>
      await (selectOnly(epubBooks)
            ..addColumns(<Expression<Object>>[epubBooks.uid])
            ..where(epubBooks.uid.equals(uid))
            ..limit(1))
          .getSingleOrNull() !=
      null;

  Future<SourceEntryRow?> _sourceEntryAt(int sourceId, String rel) =>
      (select(sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(sourceId) & t.relPath.equals(rel),
          ))
          .getSingleOrNull();
}

/// 说明「这个文件就是库里的某一条」的角色。
const Set<String> _kEntryRoles = <String>{'primary', kSourceEntryDuplicateRole};

/// [SourceDismissalsDao.withSourceDismissalFingerprints] 取好的指纹，经 zone 交给它里面的删除
/// 事务（与 drift 把当前事务放在 zone 里同一做法：中间隔着的仓储与互联删除不必逐层转手）。
final class _DismissalFingerprints {
  const _DismissalFingerprints(this._db, this.uids, this.byPath);

  static _DismissalFingerprints? of(_$FushiDatabase db) {
    final Object? value = Zone.current[_DismissalFingerprints];
    return value is _DismissalFingerprints && identical(value._db, db)
        ? value
        : null;
  }

  final _$FushiDatabase _db;

  /// 取过的条目。
  final Set<String> uids;

  /// 本地绝对路径 → 指纹。
  final Map<String, String?> byPath;
}

typedef _DismissedUnit = ({
  int sourceId,
  String rel,
  String mediaType,
  String uid,
  String? signature,
});

/// [rel] 自己与它上面的各级目录（由近到远，含来源根 `.`）。
Iterable<String> _selfAndAncestors(String rel) sync* {
  yield rel;
  if (rel == kSourceEntryRootRel) return;
  for (String dir = p.url.dirname(rel); ; dir = p.url.dirname(dir)) {
    yield dir;
    if (dir == kSourceEntryRootRel) return;
  }
}

/// 来源 [source] 里的成员 [rel] 在本机的绝对路径；远端来源为 null。
String? _localPathOf(MediaSourceRow source, String rel) =>
    isLocalSourceTransport(source.transport)
    ? p.normalize(p.join(source.rootPath, rel))
    : null;

/// 本地路径 [path] 落在 [sources] 里哪些本地来源之内：`(来源, rel)`。
List<(int, String)> _localMembersAt(
  String path,
  Iterable<MediaSourceRow> sources,
) => <(int, String)>[
  for (final MediaSourceRow source in sources)
    if (isLocalSourceTransport(source.transport))
      if (sourceEntryRelPath(
            sourceId: source.id,
            rootPath: source.rootPath,
            path: path,
            isLocal: true,
          )
          case final String rel)
        (source.id, rel),
];

/// 来源 [source] 里的成员 [rel] 在其他**同类本地来源**里的 `(来源, rel)`（根互相嵌套 / 重叠时
/// 才有）。远端来源不比：两条远端来源是不是同一台机器的同一个目录判不准。
List<(int, String)> _overlappingMembers(
  MediaSourceRow source,
  String rel,
  Iterable<MediaSourceRow> all,
) {
  final String? path = _localPathOf(source, rel);
  if (path == null) return const <(int, String)>[];
  return _localMembersAt(path, <MediaSourceRow>[
    for (final MediaSourceRow other in all)
      if (other.id != source.id && other.mediaKind == source.mediaKind) other,
  ]);
}

Iterable<List<String>> _dismissalChunks(List<String> values) sync* {
  for (int i = 0; i < values.length; i += 500) {
    yield values.sublist(i, min(i + 500, values.length));
  }
}

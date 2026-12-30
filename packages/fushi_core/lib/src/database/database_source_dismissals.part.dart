part of 'database.dart';

/// `source_entries` 里「用户从库里移除了、文件还留在来源文件夹」的那些成员
/// （[kSourceEntryDismissedRole]，反馈 XuYRmdvJOi）。
///
/// 一条标记 = 来源根下的一个文件 / 归组单元：扫描见到它就跳过，直到用户在来源页恢复、
/// 自己重新导入，或那里的文件消失过之后又放进来另一份内容。列的用法：
/// - `media_uid` 是被移除条目原来的库身份（一部多集视频的各集共用一个，来源页据此并成一条）；
/// - `content_fp` 是移除当时的内容指纹（挪了位置 / 改了名时按它认）；
/// - `first_missing_at` 是用户移除它的时刻；
/// - `state` 仍是「最近一轮扫描见没见到这个文件」。
///
/// 写入只有一个口：各类条目的删除事务（[FushiDatabase.deleteEpubBooks] /
/// [FushiDatabase.deleteVideoBooks] / [FushiDatabase.deleteGalgame]）在调用方声明「这是用户
/// 删的」时调 [dismissSourceEntriesOf]。对账回收、换版替换、导入回滚、备份剪枝不声明，
/// 所以不会被记成用户删过；表设备本地，不随同步 / 互联 / 备份走。
extension SourceDismissalsDao on _$FushiDatabase {
  /// 把条目 [uids]（来源种类 [mediaTypes]）在各来源里的认领改记成「已移除」。必须在删行的
  /// 同一个事务里、删行之前调。[extraPaths] 是认领行之外还确知属于这些条目的来源成员
  /// （库身份 → `(来源, rel)`）：扫描进行中、认领还没落库时删的条目靠它记上。
  ///
  /// 同一个文件落在几个互相嵌套 / 重叠的同类来源里时，每个来源各记一条：只有第一个扫到它
  /// 的来源有认领，别的来源下次扫描会把它当成新文件再导一遍。
  Future<void> dismissSourceEntriesOf({
    required Set<String> mediaTypes,
    required Iterable<String> uids,
    Map<String, Set<(int, String)>> extraPaths =
        const <String, Set<(int, String)>>{},
    int? nowMs,
  }) async {
    final List<String> wanted = uids.toSet().toList(growable: false);
    if (wanted.isEmpty) return;
    final Map<int, MediaSourceRow> sources = <int, MediaSourceRow>{
      for (final MediaSourceRow s in await select(mediaSources).get()) s.id: s,
    };
    if (sources.isEmpty) return;
    final List<_DismissedUnit> units = <_DismissedUnit>[];
    for (final List<String> part in _dismissalChunks(wanted)) {
      final List<SourceEntryRow> claims =
          await (select(sourceEntries)..where(
                ($SourceEntriesTable t) =>
                    t.mediaType.isIn(mediaTypes) &
                    t.mediaUid.isIn(part) &
                    t.entryRole.equals('primary'),
              ))
              .get();
      for (final SourceEntryRow c in claims) {
        units.add((
          sourceId: c.sourceId,
          rel: c.relPath,
          mediaType: c.mediaType,
          uid: c.mediaUid!,
          signature: c.unitSignature,
        ));
      }
    }
    final Set<(int, String)> known = <(int, String)>{
      for (final _DismissedUnit u in units) (u.sourceId, u.rel),
    };
    extraPaths.forEach((String uid, Set<(int, String)> members) {
      for (final (int sourceId, String rel) in members) {
        final MediaSourceRow? source = sources[sourceId];
        if (source == null ||
            !mediaTypes.contains(source.mediaKind) ||
            !known.add((sourceId, rel))) {
          continue;
        }
        units.add((
          sourceId: sourceId,
          rel: rel,
          mediaType: source.mediaKind,
          uid: uid,
          signature: null,
        ));
      }
    });
    if (units.isEmpty) return;
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final Map<(int, String), SourceEntriesCompanion> rows =
        <(int, String), SourceEntriesCompanion>{};
    for (final _DismissedUnit u in units) {
      final MediaSourceRow? source = sources[u.sourceId];
      if (source == null) continue;
      final bool local = isLocalSourceTransport(source.transport);
      final String? fingerprint = local
          ? localSourceUnitFingerprint(p.join(source.rootPath, u.rel))
          // 远端漫画卷的签名含逐页清单，与单个文件的指纹不是一回事：不拿来认搬家。
          : u.mediaType == SourceLibraryKind.manga.dbValue
          ? null
          : u.signature;
      void mark(int sourceId, String rel) =>
          rows[(sourceId, rel)] = SourceEntriesCompanion.insert(
            sourceId: sourceId,
            relPath: rel,
            entryRole: kSourceEntryDismissedRole,
            mediaType: u.mediaType,
            mediaUid: Value<String?>(u.uid),
            contentFp: Value<String?>(fingerprint),
            firstMissingAt: Value<int?>(now),
          );
      mark(u.sourceId, u.rel);
      for (final (int id, String rel) in _overlappingMembers(
        source,
        u.rel,
        sources.values,
      )) {
        final SourceEntryRow? there = await _sourceEntryAt(id, rel);
        // 那个来源里这个文件认领的是另一个条目：不是用户删的那个，不动。
        if (there != null &&
            there.entryRole == 'primary' &&
            there.mediaUid != u.uid) {
          continue;
        }
        mark(id, rel);
      }
    }
    await batch(
      (Batch b) => b.insertAllOnConflictUpdate(
        sourceEntries,
        // 覆盖认领行时旧列（签名、大小、上一轮的状态）不能留着。
        <SourceEntriesCompanion>[
          for (final SourceEntriesCompanion row in rows.values)
            row.copyWith(
              unitSignature: const Value<String?>(null),
              sizeBytes: const Value<int?>(null),
              mtimeMs: const Value<int?>(null),
              state: const Value<String>('present'),
            ),
        ],
      ),
    );
  }

  /// 用户自己把 [path] 重新加进了库（手动导入 / 添加游戏），条目是 [uid]：覆盖它的
  /// 「已移除」标记改回认领，下次再删时照样记得住。[ancestors] = [path] 在归组单元**之内**
  /// 也算（游戏：exe 在被移除的游戏目录里）。
  Future<void> reclaimDismissedSourceEntries({
    required Set<String> mediaTypes,
    required String path,
    required String uid,
    bool ancestors = false,
  }) async {
    if (path.isEmpty || uid.isEmpty) return;
    final List<MediaSourceRow> sources =
        await (select(mediaSources)..where(
              ($MediaSourcesTable t) =>
                  t.mediaKind.isIn(mediaTypes) &
                  t.transport.equals(kLocalSourceTransport),
            ))
            .get();
    for (final MediaSourceRow source in sources) {
      final String? rel = sourceEntryRelPath(
        sourceId: source.id,
        rootPath: source.rootPath,
        path: path,
        isLocal: true,
      );
      if (rel == null) continue;
      final List<String> rels = <String>[rel];
      if (ancestors && rel != kSourceEntryRootRel) {
        for (String dir = p.url.dirname(rel); ; dir = p.url.dirname(dir)) {
          rels.add(dir);
          if (dir == '.') break;
        }
      }
      await (update(sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(source.id) &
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

  /// 来源 [sourceId] 里 [relPaths] 的「已移除」标记，连同重叠来源里同一个文件的那几条。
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

  Future<SourceEntryRow?> _sourceEntryAt(int sourceId, String rel) =>
      (select(sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(sourceId) & t.relPath.equals(rel),
          ))
          .getSingleOrNull();
}

typedef _DismissedUnit = ({
  int sourceId,
  String rel,
  String mediaType,
  String uid,
  String? signature,
});

/// 来源 [source] 里的成员 [rel] 在其他**同类本地来源**里的 `(来源, rel)`（根互相嵌套 / 重叠时
/// 才有）。远端来源不比：两条远端来源是不是同一台机器的同一个目录判不准。
List<(int, String)> _overlappingMembers(
  MediaSourceRow source,
  String rel,
  Iterable<MediaSourceRow> all,
) {
  if (!isLocalSourceTransport(source.transport)) return const <(int, String)>[];
  final String path = p.normalize(p.join(source.rootPath, rel));
  return <(int, String)>[
    for (final MediaSourceRow other in all)
      if (other.id != source.id &&
          other.mediaKind == source.mediaKind &&
          isLocalSourceTransport(other.transport))
        if (sourceEntryRelPath(
              sourceId: other.id,
              rootPath: other.rootPath,
              path: path,
              isLocal: true,
            )
            case final String at)
          (other.id, at),
  ];
}

Iterable<List<String>> _dismissalChunks(List<String> values) sync* {
  for (int i = 0; i < values.length; i += 500) {
    yield values.sublist(i, min(i + 500, values.length));
  }
}

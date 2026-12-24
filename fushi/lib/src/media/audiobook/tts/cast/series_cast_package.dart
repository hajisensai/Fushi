/// 导出包里「系列」部分的落库与撤销：漫画包与有声书包共用。
///
/// 导入（[importPackageSeries]）：成员书里已在本机某系列里的，用那个系列；否则以系列名建
/// （或复用同名）合集，身份 `collection:<id>`。还不属于任何系列的成员进合集（显式关联的系列写
/// `series-links.json`），档案按 [mergeImportedSeriesProfile] 合并（本机已设的优先），头像
/// 图片落进本机头像目录。每一步都先记进撤销日志，[revertPackageSeries] 据此放回。
library;

import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/tts/cast/cast_avatar_package.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart'
    show mergeImportedSeriesProfile, mergeSeriesMemberOrder;

import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_origins.dart';
import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_package.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';

/// 包里属于这个系列、已经落进本机书库的一本；[created] = 这次导入新建的。
typedef PackageSeriesMember = ({String bookKey, bool created});

/// 把 [incoming]（头像已经换成本机写法的系列档案；null = 包里读不出来）与 [members] 并进
/// 本机的系列。[title] 是本机没有对应系列时新建合集用的名字。[order] 由系列现有的书给出
/// 包里的先后（只含本机的书）；不给就按 [members] 的顺序。[onJournal] 在每一步动手之前调
/// （日志已记好那一步），调用方在里面把日志落盘，进程中途被杀也撤得回来。返回撤销日志条目（已加进 [journal]）。
Future<Map<String, Object?>> importPackageSeries(
  AudioProductionHost host, {
  required String title,
  required SeriesCastProfile? incoming,
  required List<PackageSeriesMember> members,
  required CastAvatarImport avatars,
  required List<Map<String, Object?>> journal,
  Future<List<String>> Function(List<String> seriesBooks)? order,
  Future<void> Function()? onJournal,
}) async {
  final FushiDatabase db = host.database;
  final SeriesCastStore store = seriesCastStoreFor(host);
  String? seriesKey;
  for (final PackageSeriesMember m in members) {
    if (m.created) continue;
    seriesKey = await resolveSeriesKey(host, m.bookKey);
    if (seriesKey != null) break;
  }
  final List<Map<String, Object?>> collectionAdds = <Map<String, Object?>>[];
  final List<String> linksAdded = <String>[];
  // 日志条目先登记、再逐步改：中途抛出时已做的那几步（建合集、进合集、关联）照样能撤。
  final Map<String, Object?> entry = <String, Object?>{
    'members': <String>[for (final PackageSeriesMember m in members) m.bookKey],
    'collectionAdds': collectionAdds,
    'linksAdded': linksAdded,
  };
  journal.add(entry);
  if (seriesKey == null) {
    final String name = title.trim();
    final bool existed =
        await db.getMediaCollectionByNaturalKey(name, 'collection') != null;
    final int id = await db.createMediaCollection(name);
    if (!existed) entry['createdCollection'] = id;
    seriesKey = '$kSeriesKeyCollectionPrefix$id';
  }
  entry['seriesKey'] = seriesKey;
  await onJournal?.call();
  final int? collection = seriesCollectionId(seriesKey);
  final Map<String, String> joining = <String, String>{};
  for (final PackageSeriesMember m in members) {
    final String bookKey = m.bookKey;
    if (await resolveSeriesKey(host, bookKey) != null) continue;
    if (collection != null) {
      final EpubBookRow? row = await db.getEpubBook(bookKey);
      if (row == null) continue;
      joining[bookKey] = row.uid.isNotEmpty ? row.uid : bookKey;
    } else {
      linksAdded.add(bookKey);
      await onJournal?.call();
      await store.link(bookKey, seriesKey);
    }
  }
  if (collection != null) {
    collectionAdds.addAll(<Map<String, Object?>>[
      for (final MapEntry<String, String> e in joining.entries)
        <String, Object?>{
          'collection': collection,
          'entryKey': e.value,
          'bookKey': e.key,
        },
    ]);
    await onJournal?.call();
    await db.addAllToCollection(collection, <CollectionMemberAddition>[
      for (final String entryKey in joining.values)
        CollectionMemberAddition.of(MediaKind.epub, entryKey),
    ]);
  }
  final List<String> seriesBooks = await seriesMemberBooks(host, seriesKey);
  final List<String> ordered =
      await order?.call(seriesBooks) ??
      <String>[for (final PackageSeriesMember m in members) m.bookKey];
  if (collection != null && joining.isNotEmpty) {
    await _placeInCollection(db, collection, joining.keys.toSet(), ordered);
  }
  List<String> installed = const <String>[];
  Set<String> replaced = const <String>{};
  final SeriesCastProfile after;
  try {
    after = await store.update(seriesKey, (SeriesCastProfile profile) async {
      entry['before'] = jsonDecode(jsonEncode(profile.toJson()));
      final Set<String> previous = castAvatarFiles(<CastAvatars>[
        profile.voices.avatars,
      ]);
      if (incoming != null) mergeImportedSeriesProfile(profile, incoming);
      mergeSeriesMemberOrder(profile.members, ordered);
      // 等着的头像（这个包带来的、以前导入留下的）：那一卷已经在系列里的对上。
      resolvePendingCastAvatars(
        profile.voices.avatars,
        await castAvatarOriginCandidates(
          host,
          seriesBooks,
          pendingCastAvatarOrigins(profile.voices.avatars),
        ),
      );
      final List<CastAvatars> merged = <CastAvatars>[profile.voices.avatars];
      replaced = previous.difference(castAvatarFiles(merged));
      installed = avatars.usedBy(merged);
      // 图片先落盘、档案后存：先登记，中途抛出撤销也删得掉。
      entry['avatarFiles'] = installed;
      entry['after'] = jsonDecode(jsonEncode(profile.toJson()));
      await onJournal?.call();
      await avatars.install(installed);
    });
  } catch (_) {
    await avatars.discard(installed);
    rethrow;
  }
  await deleteUnusedCastAvatars(host, replaced, <CastAvatars>[
    after.voices.avatars,
  ]);
  entry['after'] = after.toJson();
  return entry;
}

/// 刚进合集的 [added] 按 [ordered] 排到位；原有成员之间的先后不动。
Future<void> _placeInCollection(
  FushiDatabase db,
  int collection,
  Set<String> added,
  List<String> ordered,
) async {
  final List<MediaCollectionItemRow> items = <MediaCollectionItemRow>[
    for (final MediaCollectionItemRow i in await db.getCollectionItems(
      collection,
    ))
      if (i.mediaType == MediaKind.epub.dbValue) i,
  ];
  final Map<String, String> bookOf = await db.resolveEpubBookKeysForMembers(
    items.map((MediaCollectionItemRow i) => i.entryKey),
  );
  final Map<String, MediaCollectionItemRow> byBook =
      <String, MediaCollectionItemRow>{
        for (final MediaCollectionItemRow i in items)
          bookOf[i.entryKey] ?? i.entryKey: i,
      };
  final List<String> books = <String>[
    for (final String key in byBook.keys)
      if (!added.contains(key)) key,
  ];
  mergeSeriesMemberOrder(books, <String>[
    for (final String key in ordered)
      if (byBook.containsKey(key)) key,
  ]);
  await db
      .reorderCollectionItemsAutomatically(collection, <CollectionMemberKey>[
        for (final String key in books)
          (mediaType: byBook[key]!.mediaType, entryKey: byBook[key]!.entryKey),
      ]);
}

/// 撤销 [importPackageSeries]：[entry] 是它的日志条目。[keptBooks] 是没撤的书（导入之后又被
/// 改过），留在系列里；[deletedBooks] 是已删掉的书。返回因为之后又被改过、没有放回的系列身份。
Future<List<String>> revertPackageSeries(
  AudioProductionHost host,
  Map<String, Object?> entry, {
  required Set<String> keptBooks,
  required Set<String> deletedBooks,
}) async {
  final FushiDatabase db = host.database;
  final SeriesCastStore store = seriesCastStoreFor(host);
  final List<String> kept = <String>[];
  final Object? rawKey = entry['seriesKey'];
  final String? seriesKey = rawKey is String ? rawKey : null;
  final bool keepsMember = <Object?>[
    ...?(entry['members'] as List<Object?>?),
  ].any((Object? k) => keptBooks.contains('$k'));
  final Object? before = entry['before'];
  final Object? after = entry['after'];
  final SeriesCastProfile? previous = SeriesCastProfile.fromJson(before);
  // 档案还没存成、或上一次已经放回过（撤销中途被杀后重来）：内容就是导入之前那份，不用动。
  final bool restored =
      seriesKey != null &&
      previous != null &&
      jsonEncode(_withoutUpdated((await store.load(seriesKey)).toJson())) ==
          jsonEncode(_withoutUpdated(previous.toJson()));
  if (seriesKey != null && after is Map && !restored) {
    await store.update(seriesKey, (SeriesCastProfile profile) {
      final bool untouched =
          jsonEncode(_withoutUpdated(profile.toJson())) ==
          jsonEncode(_withoutUpdated(Map<String, Object?>.from(after)));
      if (untouched && !keepsMember && previous != null) {
        profile.assignFrom(previous);
      } else {
        if (!untouched) kept.add(seriesKey);
        profile.members.removeWhere(deletedBooks.contains);
      }
    });
  }
  if (seriesKey != null && entry['avatarFiles'] is List) {
    await deleteUnusedCastAvatars(
      host,
      (entry['avatarFiles']! as List<Object?>).whereType<String>(),
      <CastAvatars>[(await store.load(seriesKey)).voices.avatars],
    );
  }
  final Map<int, List<CollectionMemberKey>> leaving =
      <int, List<CollectionMemberKey>>{};
  for (final Object? add
      in (entry['collectionAdds'] as List<Object?>?) ?? const <Object?>[]) {
    if (add is! Map || keptBooks.contains('${add['bookKey']}')) {
      continue;
    }
    (leaving[(add['collection']! as num).toInt()] ??= <CollectionMemberKey>[])
        .add((
          mediaType: MediaKind.epub.dbValue,
          entryKey: '${add['entryKey']}',
        ));
  }
  for (final MapEntry<int, List<CollectionMemberKey>> e in leaving.entries) {
    await db.removeAllFromCollection(e.key, e.value);
  }
  for (final Object? k
      in (entry['linksAdded'] as List<Object?>?) ?? const <Object?>[]) {
    if (keptBooks.contains('$k')) continue;
    if (await store.linkOf('$k') == seriesKey) {
      await store.link('$k', null);
    }
  }
  final Object? created = entry['createdCollection'];
  if (created is num &&
      (await db.getCollectionItems(created.toInt())).isEmpty) {
    await db.deleteMediaCollection(created.toInt());
  }
  return kept;
}

/// 比较档案内容时不看修改时间。
Map<String, Object?> _withoutUpdated(Map<String, Object?> json) =>
    Map<String, Object?>.of(json)..remove('updated');

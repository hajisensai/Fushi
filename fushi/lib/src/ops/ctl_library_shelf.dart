/// library 域「书架管理」的执行层：合集、标签、书签、收藏句、读完标记。
///
/// 只依赖数据库（与 [GalgameRepository]，游戏身份校验用），不碰 UI 与 AppModel，
/// 路由层（`ctl_library_manage_routes.dart`）把 HTTP 参数解析成调用后交给这里，
/// 测试直接拿内存库驱动。每个写操作都落到库页按钮背后的同一个方法上：
///
/// - 合集：[FushiDatabase.createMediaCollection] / [FushiDatabase.renameMediaCollection]
///   / [FushiDatabase.deleteMediaCollection]（删行并回收合集自有封面）/ [FushiDatabase.addToCollection] /
///   [FushiDatabase.removeFromCollection]（墓碑语义都在这些方法里）；同库页域判据
///   [FushiDatabase.getMediaCollectionsForEntryDomain]（加入合集弹窗同一份，BUG-2974）；
/// - 标签：[FushiDatabase.createTag] / [FushiDatabase.updateTag] /
///   [FushiDatabase.deleteTag]，打 / 摘标签走标签选择器的 [addTagToHost] /
///   [removeTagFromHost]；
/// - 书签：[BookmarkRepository]（PDF 阅读器加书签同一张表、同一口径）；
/// - 收藏句：[FavoriteSentenceRepository] + 收藏夹导出的 [buildSentenceExport]；
/// - 读完：[setBooksFinished] / [setVideosWatched]（设上的标记经 [LibraryFinishTracking] 报给追番）。
library;

import 'dart:io';

import 'package:drift/native.dart' show SqliteException;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlFailure;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/collection_asset_reclaim.dart'
    show dropMissingCollectionAssetRefs;
import 'package:fushi_engine/media/video/video_book_repository.dart';

import 'package:fushi/src/media/collections/add_to_collection_dialog.dart'
    show CollectionMemberVisibility, countVisibleCollectionMembers;
import 'package:fushi/src/media/collections/collection_episode_slot.dart'
    show videoCollectionMemberVisibility;
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/video/video_watched_marks.dart';
import 'package:fushi/src/media/tags/tag_picker_sheet.dart'
    show addTagToHost, removeTagFromHost, tagsForMediaRef;
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/pages/implementations/games_library_page.dart'
    show isGameCollectionMemberVisible;
import 'package:fushi/src/pages/implementations/tag_management_page.dart'
    show kTagPresetColors;
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_write_outcome.dart';
import 'package:fushi/src/utils/misc/collection_exporter.dart';

/// 新建合集的类型（`MediaCollections.collectionType`）。
const List<String> kLibraryCtlCollectionTypes = <String>[
  'collection',
  'playlist',
];

/// SQLite 唯一约束冲突的扩展错误码（标签重名）。
const int _kSqliteConstraintUnique = 2067;

/// 书签章内进度的满分（与阅读器 `_addBookmarkAtCurrentPosition` 同口径：0–10000）。
const int kLibraryCtlBookmarkFractionScale = 10000;

/// 操作面（控制通道 / CLI / AI）能点名的合集 id：只有已落库的合集（正整数，
/// `library.collection.list` 给的那些）。
///
/// 视频库把媒体服务器目录按剧名叠加出来的临时分组以**负 id** 出现（BUG-5601），那是本
/// 进程的会话句柄：换一代库 / 重启后同一个负数指的是别的剧或什么都不是，没有哪条操作
/// 会把它列出来，也就不能写进撤销凭据（操作记录是持久化数据）。库层的读写入口认负 id
/// （写之前先物化成真合集），操作面若放它进来，得到的是一笔「先物化、再改」的写入——
/// 物化本身撤不回去，移空后的撤销只能报失败。所以在入口就拒：合集域每个按 id 取合集
/// 的入口（[LibraryCtlShelf] 与 `ctl_collection_routes.dart`）都经这里。
int persistedCollectionCtlId(Object? raw) {
  final int? id = raw is int ? raw : int.tryParse('${raw ?? ''}');
  if (id == null || id <= 0) {
    throw CtlFailure.badRequest(
      '合集 id 必须是正整数（library.collection.list 给的 id；媒体服务器的剧名分组'
      '还没存成合集时没有 id）：$raw',
    );
  }
  return id;
}

/// [LibraryCtlShelf.reviveEmptiedCollection] 的结果。
enum CollectionRevival {
  /// 合集按原 id 找回来了，挂在它身上的一切都在。
  restored,

  /// 找回来了，但它自有的封面 / 附加图文件已被回收，那几条引用清掉了。
  restoredWithoutAssets,

  /// 现状已变（同名合集已在、这个名字之后被明确删除过、原 id 被占用）：没动。
  superseded,

  /// 凭据读不懂（缺字段 / 版本不对）：没动。
  unreadable,
}

class LibraryCtlShelf {
  LibraryCtlShelf({
    required FushiDatabase db,
    required GalgameRepository galgameRepo,
    required LibraryFinishTracking finishTracking,
    CtlLibraryLookup? lookup,
  }) : _db = db,
       _lookup = lookup ?? CtlLibraryLookup(db),
       _games = galgameRepo,
       _finishTracking = finishTracking;

  final FushiDatabase _db;

  /// 按键取作品（判锁；撤销还原给不判锁的那个）。
  final CtlLibraryLookup _lookup;
  final GalgameRepository _games;

  /// Finished / watched marks set here reach media tracking through this.
  final LibraryFinishTracking _finishTracking;

  // ── 条目键 → 各域身份 ─────────────────────────────────────────────────

  Future<EpubBookRow> _requireBook(LibraryCtlKey key) =>
      _lookup.requireBook(key.id);

  Future<SrtBook> _requireSrt(LibraryCtlKey key) => _lookup.requireSrt(key.id);

  Future<VideoBookRow> _requireVideo(LibraryCtlKey key) =>
      _lookup.requireVideo(key.id);

  /// 成员的线上键（[memberWireKeys]）是不是上锁（未解锁）的作品；认不出的键不算。
  Future<bool> hidesKey(String wire) => _lookup.hidesWire(wire);

  Future<GalgameEntry> _requireGame(LibraryCtlKey key) async {
    await _lookup.rejectHidden(key);
    if (!_games.isLoaded) await _games.load();
    for (final GalgameEntry game in _games.games) {
      if (game.id == key.id) return game;
    }
    throw CtlFailure.notFound('游戏库里没有 ${key.wire}');
  }

  /// 条目在**合集成员表**里的身份：epub 成员行 entryKey 是书行 uid（v83，书架
  /// 「加入合集」同一换算）；srt / video / game 原样。
  Future<MediaRef> collectionRefFor(LibraryCtlKey key) async {
    switch (key.store) {
      case LibraryCtlStore.book:
        final EpubBookRow row = await _requireBook(key);
        return MediaRef(
          kind: MediaKind.epub,
          entryKey: row.uid.isEmpty ? row.bookKey : row.uid,
        );
      case LibraryCtlStore.srt:
        await _requireSrt(key);
        return MediaRef(kind: MediaKind.srt, entryKey: key.id);
      case LibraryCtlStore.video:
        await _requireVideo(key);
        return MediaRef(kind: MediaKind.video, entryKey: key.id);
      case LibraryCtlStore.game:
        await _requireGame(key);
        return MediaRef(kind: MediaKind.game, entryKey: key.id);
    }
  }

  /// 条目在**标签映射**里的身份：epub 用 bookKey（与 [tagsForMediaRef] 契约一致），
  /// 其余同合集。
  Future<MediaRef> tagRefFor(LibraryCtlKey key) async {
    switch (key.store) {
      case LibraryCtlStore.book:
        await _requireBook(key);
        return MediaRef(kind: MediaKind.epub, entryKey: key.id);
      case LibraryCtlStore.srt:
      case LibraryCtlStore.video:
      case LibraryCtlStore.game:
        return collectionRefFor(key);
    }
  }

  /// 合集成员行 → [keysForMembers] / [memberWireKeys] 收的成员原值。
  static List<CollectionMemberKey> memberKeysOf(
    Iterable<MediaCollectionItemRow> rows,
  ) => <CollectionMemberKey>[
    for (final MediaCollectionItemRow r in rows)
      (mediaType: r.mediaType, entryKey: r.entryKey),
  ];

  /// 成员在控制通道上的键（[LibraryCtlKey.wire]），与 [members] 一一对应；未知种类的透传
  /// 行没有条目键，退回 `<mediaType>|<entryKey>` 原值。
  Future<List<String>> memberWireKeys(List<CollectionMemberKey> members) async {
    final List<LibraryCtlKey?> keys = await keysForMembers(members);
    return <String>[
      for (final (int i, CollectionMemberKey m) in members.indexed)
        keys[i]?.wire ?? '${m.mediaType}|${m.entryKey}',
    ];
  }

  /// 成员（成员表的 `media_type` / `entry_key`）→ 条目键，与 [refs] 一一对应：epub 的 uid
  /// 整批反查回 bookKey，反查不上沿用原值；未知种类（对端新种类透传行）是 null。
  Future<List<LibraryCtlKey?>> keysForMembers(
    List<CollectionMemberKey> refs,
  ) async {
    final Map<String, String> bookKeyOf = await _db
        .resolveEpubBookKeysForMembers(<String>[
          for (final (:String mediaType, :String entryKey) in refs)
            if (mediaType == MediaKind.epub.dbValue) entryKey,
        ]);
    return <LibraryCtlKey?>[
      for (final (:String mediaType, :String entryKey) in refs)
        switch (MediaKind.tryParse(mediaType)) {
          MediaKind.epub => LibraryCtlKey(
            LibraryCtlStore.book,
            bookKeyOf[entryKey] ?? entryKey,
          ),
          MediaKind.srt => LibraryCtlKey(LibraryCtlStore.srt, entryKey),
          MediaKind.video => LibraryCtlKey(LibraryCtlStore.video, entryKey),
          MediaKind.game => LibraryCtlKey(LibraryCtlStore.game, entryKey),
          null => null,
        },
    ];
  }

  /// 合集成员在库页上是否画得出来——与「加入合集」弹窗 / 合集详情页同一口径
  /// （BUG-3361），成员数只数这些行：
  ///
  /// - video：[videoCollectionMemberVisibility]（视频库同一判据）。控制通道不拉远端
  ///   目录，远端清单按空集传，等同详情页离线 / 关掉「显示远端条目」时的结果；
  /// - game：[isGameCollectionMemberVisible]（游戏库同一判据）；
  /// - srt：本机有这本有声书；
  /// - epub：本机有这本书（成员行 entryKey 认 uid 或透传的 bookKey），且它不是某本
  ///   有声书的伴生 EPUB——书架只画有声书卡、不单独画伴生 EPUB（书架页
  ///   `_resolveCollectionMember` 同一规则）。
  ///
  /// 删掉的条目、未知种类的透传行一律不数。库页的搜索 / 标签 / 阅读状态筛选是界面
  /// 瞬时状态，不进这里。
  Future<CollectionMemberVisibility> collectionMemberVisibility() async {
    final List<SrtBook> srtBooks = await SrtBookRepository(_db).listAll();
    final Set<String> srtUids = <String>{
      for (final SrtBook book in srtBooks) book.uid,
    };
    final List<EpubBookRow> bookRows = await _db.getAllEpubBooks();
    final Map<String, BookFormat> formatByBookKey = <String, BookFormat>{
      for (final EpubBookRow row in bookRows)
        row.bookKey: BookFormat.parseOrEpub(row.format),
    };
    // 与书架同一隐藏规则：有声书配对行只顶替能挂有声书的书（反馈 Ndnxy3mNdG）。
    final Set<String> srtBookKeys = ReaderFushiSource.audiobookShadowedBookKeys(
      srtBooks,
      formatOf: (String key) => formatByBookKey[key],
    );
    final Set<String> epubEntryKeys = <String>{
      for (final EpubBookRow row in bookRows)
        if (!srtBookKeys.contains(row.bookKey)) ...<String>[
          row.uid,
          row.bookKey,
        ],
    };
    final CollectionMemberVisibility video = videoCollectionMemberVisibility(
      localBookUids: <String>{
        for (final VideoBookRow row in await VideoBookRepository(_db).listAll())
          row.bookUid,
      },
      remoteOnlyIds: const <String>{},
    );
    if (!_games.isLoaded) await _games.load();
    final List<GalgameEntry> games = _games.games;
    // 上锁（未解锁）的成员与库页一样不可见（[MediaVisibility] 唯一入口）。
    final MediaVisibility lock = await _lookup.visibility();
    // 正文书与配对的字幕书任一上锁，两种成员行都不算可见。
    final Set<String> hiddenBookKeys = <String>{
      if (lock.hidesAnything)
        for (final SrtBook book in srtBooks)
          if (book.bookKey.isNotEmpty &&
              lock.hidesReading(bookKey: book.bookKey, srtUid: book.uid))
            book.bookKey,
    };
    final Set<String> hiddenByPair = <String>{
      for (final SrtBook book in srtBooks)
        if (hiddenBookKeys.contains(book.bookKey)) book.uid,
      for (final EpubBookRow row in bookRows)
        if (hiddenBookKeys.contains(row.bookKey)) ...<String>[
          row.uid,
          row.bookKey,
        ],
    };
    return (String mediaType, String entryKey) =>
        !lock.hidesCollectionMember(mediaType, entryKey) &&
        !hiddenByPair.contains(entryKey) &&
        switch (MediaKind.tryParse(mediaType)) {
          MediaKind.video => video(mediaType, entryKey),
          MediaKind.game => isGameCollectionMemberVisible(
            games: games,
            mediaType: mediaType,
            entryKey: entryKey,
          ),
          MediaKind.srt => srtUids.contains(entryKey),
          MediaKind.epub => epubEntryKeys.contains(entryKey),
          null => false,
        };
  }

  // ── 合集 ─────────────────────────────────────────────────────────────

  Future<MediaCollectionRow> _requireCollection(int id) async {
    persistedCollectionCtlId(id);
    return await _lookup.collection(id) ??
        (throw CtlFailure.notFound('没有 id=$id 的合集'));
  }

  /// [members] 是可见成员数（[collectionMemberVisibility]）；`manualOrder` = 成员
  /// 顺序被手动 / 一键 / AI 排过（`orderUpdatedAt` 非零）。
  Map<String, Object?> _collectionJson(MediaCollectionRow row, int members) =>
      <String, Object?>{
        'id': row.id,
        'name': row.name,
        'type': row.collectionType,
        'members': members,
        'manualOrder': row.orderUpdatedAt > 0,
        if (row.coverPath != null)
          'coverPath': rootRegistry.tryResolveNullable(row.coverPath),
      };

  /// 全部合集（按排序权重）。[containing] 非空时只列含这个条目的合集。
  Future<List<Map<String, Object?>>> listCollections({
    LibraryCtlKey? containing,
  }) async {
    final List<MediaCollectionItemRow> items = await _db
        .getAllCollectionItems();
    final Map<int, int> counts = countVisibleCollectionMembers(
      items,
      await collectionMemberVisibility(),
    );
    Set<int>? only;
    if (containing != null) {
      final MediaRef ref = await collectionRefFor(containing);
      only = <int>{
        for (final MediaCollectionItemRow item in items)
          if (item.mediaType == ref.dbMediaType &&
              item.entryKey == ref.entryKey)
            item.collectionId,
      };
    }
    final MediaVisibility lock = await _lookup.visibility();
    final List<MediaCollectionRow> rows = <MediaCollectionRow>[
      for (final MediaCollectionRow row in await _db.getAllMediaCollections())
        if (!lock.hidesCollection(row.id)) row,
    ];
    rows.sort(
      (MediaCollectionRow a, MediaCollectionRow b) =>
          a.sortOrder.compareTo(b.sortOrder),
    );
    return <Map<String, Object?>>[
      for (final MediaCollectionRow row in rows)
        if (only == null || only.contains(row.id))
          _collectionJson(row, counts[row.id] ?? 0),
    ];
  }

  /// 合集详情：成员按组内顺序，附条目键与标签。`members` 只数可见成员（与库页
  /// 同口径），`items` 仍列出全部成员行并以 `visible` 标出库页画不出来的那些——
  /// 它们照样能被 `remove` / `order` 点名。
  Future<Map<String, Object?>> collectionDetail(int id) async {
    final MediaCollectionRow row = await _requireCollection(id);
    final List<MediaCollectionItemRow> items = await _db.getCollectionItems(id);
    final CollectionMemberVisibility isVisible =
        await collectionMemberVisibility();
    final CtlLibraryLookup lookup = await _lookup.pinned();
    final MediaVisibility lock = await lookup.visibility();
    final List<Map<String, Object?>> members = <Map<String, Object?>>[];
    final List<LibraryCtlKey?> keys = await keysForMembers(memberKeysOf(items));
    for (final (int i, MediaCollectionItemRow item) in items.indexed) {
      // 上锁成员连行都不列（标题 / 键都会泄露它的存在）。
      if (lock.hidesCollectionMember(item.mediaType, item.entryKey)) continue;
      final LibraryCtlKey? key = keys[i];
      if (key != null && await lookup.hides(key)) continue;
      members.add(<String, Object?>{
        'key': key?.wire,
        'mediaType': item.mediaType,
        'entryKey': item.entryKey,
        'title': key == null ? null : await _titleOf(key),
        'visible': isVisible(item.mediaType, item.entryKey),
      });
    }
    return <String, Object?>{
      ..._collectionJson(
        row,
        countVisibleCollectionMembers(items, isVisible)[id] ?? 0,
      ),
      'tags': <String>[
        for (final BookTagRow tag in await _db.getTagsForCollection(id))
          tag.name,
      ],
      'items': members,
    };
  }

  /// 条目的展示标题（成员已被删时 null）。
  Future<String?> _titleOf(LibraryCtlKey key) async {
    switch (key.store) {
      case LibraryCtlStore.book:
        final EpubBookRow? row = await _lookup.book(key.id);
        return row == null
            ? null
            : displayTitleForBook(bookKey: row.bookKey, rawTitle: row.title);
      case LibraryCtlStore.srt:
        final SrtBook? book = await _lookup.srt(key.id);
        return book == null
            ? null
            : displayTitleForBook(
                bookKey: book.bookKey,
                srtUid: book.uid,
                rawTitle: book.title,
              );
      case LibraryCtlStore.video:
        final VideoBookRow? row = await _lookup.video(key.id);
        return row == null ? null : displayTitleForVideo(row);
      case LibraryCtlStore.game:
        if (!_games.isLoaded) await _games.load();
        for (final GalgameEntry game in _games.games) {
          if (game.id == key.id) return game.displayName;
        }
        return null;
    }
  }

  /// 新建合集。同名同类型的合集已存在时 [FushiDatabase.createMediaCollection] 复用
  /// 它（自然键唯一），这里如实报 `existed: true`。
  Future<Map<String, Object?>> createCollection(
    String name, {
    String type = 'collection',
  }) async {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) throw const CtlFailure.badRequest('合集名不能为空');
    if (!kLibraryCtlCollectionTypes.contains(type)) {
      throw CtlFailure.badRequest(
        '合集类型只能是 ${kLibraryCtlCollectionTypes.join(' / ')}',
      );
    }
    final MediaCollectionRow? existing = await _db
        .getMediaCollectionByNaturalKey(trimmed, type);
    if (existing != null) await _rejectHiddenClash(existing);
    final int id = await _db.createMediaCollection(
      trimmed,
      collectionType: type,
    );
    final MediaCollectionRow row = await _requireCollection(id);
    final int members = (await _db.getCollectionItems(id)).length;
    return <String, Object?>{
      ..._collectionJson(row, members),
      'existed': existing != null,
    };
  }

  /// 名字被一个上锁（未解锁）的合集占着：只说用不了，不给它的 id，也不复用它。
  Future<void> _rejectHiddenClash(MediaCollectionRow clash) async {
    if (await _lookup.collection(clash.id) == null) {
      throw const CtlFailure.conflict('这个合集名已被占用，换一个');
    }
  }

  Future<Map<String, Object?>> renameCollection(int id, String name) async {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) throw const CtlFailure.badRequest('合集名不能为空');
    final MediaCollectionRow row = await _requireCollection(id);
    final MediaCollectionRow? clash = await _db.getMediaCollectionByNaturalKey(
      trimmed,
      row.collectionType,
    );
    if (clash != null && clash.id != id) {
      await _rejectHiddenClash(clash);
      throw CtlFailure.conflict('已有同名合集（id=${clash.id}）');
    }
    await _db.renameMediaCollection(id, trimmed);
    final MediaCollectionRow renamed = await _requireCollection(id);
    return _collectionJson(renamed, (await _db.getCollectionItems(id)).length);
  }

  /// 在调用方事务内核对真实成员（包括未展示的成员）、标签和封面。
  Future<bool> removeCreatedCollection(
    int id,
    String? name,
    String? type,
  ) async {
    final MediaCollectionRow current = await _requireCollection(id);
    if (name != current.name ||
        type != current.collectionType ||
        current.coverPath != null ||
        (await _db.getCollectionItems(id)).isNotEmpty ||
        (await _db.getTagsForCollection(id)).isNotEmpty) {
      return false;
    }
    return await _db.deleteMediaCollection(id) == 1;
  }

  /// 删合集：只删合集与成员引用（连同合集自有封面文件），绝不删条目本身（与合集
  /// 详情页「删除合集」默认选项一致）。
  Future<Map<String, Object?>> deleteCollection(int id) async {
    final MediaCollectionRow row = await _requireCollection(id);
    final int deleted = await _db.deleteMediaCollection(id);
    if (deleted == 0) throw CtlFailure.conflict('合集 id=$id 没删掉');
    return <String, Object?>{'deleted': true, 'id': id, 'name': row.name};
  }

  /// 加成员。逐个返回结局：`added` / `already` / 失败原因。合集里已有成员时，新成员
  /// 必须与它们同一库页域（书 / 漫画 / 视频 / 游戏不混装，BUG-2974）。
  Future<Map<String, Object?>> addMembers(
    int id,
    List<LibraryCtlKey> keys,
  ) async {
    await _requireCollection(id);
    final List<Map<String, Object?>> results = <Map<String, Object?>>[];
    final CollectionShelfDomain Function(MediaKind, String) domainOf = await _db
        .collectionShelfDomainResolver();
    final Set<CollectionMemberKey> present = <CollectionMemberKey>{
      for (final MediaCollectionItemRow it in await _db.getCollectionItems(id))
        (mediaType: it.mediaType, entryKey: it.entryKey),
    };
    final Set<CollectionShelfDomain> domains = <CollectionShelfDomain>{
      for (final CollectionMemberKey m in present)
        if (MediaKind.tryParse(m.mediaType) case final MediaKind kind)
          domainOf(kind, m.entryKey),
    };
    final List<CollectionMemberAddition> joining = <CollectionMemberAddition>[];
    try {
      for (final LibraryCtlKey key in keys) {
        final MediaRef ref = await collectionRefFor(key);
        final CollectionMemberAddition member = CollectionMemberAddition.of(
          ref.kind,
          ref.entryKey,
        );
        if (present.contains(member.key)) {
          results.add(<String, Object?>{'key': key.wire, 'status': 'already'});
          continue;
        }
        final CollectionShelfDomain domain = domainOf(ref.kind, ref.entryKey);
        if (present.isNotEmpty && !domains.contains(domain)) {
          results.add(<String, Object?>{
            'key': key.wire,
            'status': 'rejected',
            'message': '与合集里已有条目不在同一个库页（书 / 漫画 / 视频 / 游戏不能混装）',
          });
          continue;
        }
        present.add(member.key);
        domains.add(domain);
        joining.add(member);
        results.add(<String, Object?>{'key': key.wire, 'status': 'added'});
      }
    } finally {
      // 中途有键认不出条目时照样先把它前面的加进去，再把失败交给调用方。
      await _db.addAllToCollection(id, joining);
    }
    final int failed = results
        .where((Map<String, Object?> r) => r['status'] == 'rejected')
        .length;
    return ctlBatchOutcome(
      <String, Object?>{'id': id, 'results': results},
      done: results.length - failed,
      failed: failed,
    );
  }

  /// 合集成员行的身份，**不要求条目还在库里**：移出成员只认成员行本身。
  ///
  /// 条目删掉后成员行可以留着（配对设备副本、备份恢复的单删都不清成员，等同一身份
  /// 重新入库时回到合集）；这种成员已经没有条目可查，[collectionRefFor] 会报「库里
  /// 没有」，于是用户与 AI 管家都移不掉它，只能看着它在合集里占位。书的成员行存
  /// uid，库里还查得到时照常换成 uid，查不到时按键原值（成员行也可能存的就是它）。
  Future<MediaRef> memberRefFor(LibraryCtlKey key) async {
    switch (key.store) {
      case LibraryCtlStore.book:
        final EpubBookRow? row = await _lookup.book(key.id);
        return MediaRef(
          kind: MediaKind.epub,
          entryKey: row == null || row.uid.isEmpty ? key.id : row.uid,
        );
      case LibraryCtlStore.srt:
        return MediaRef(kind: MediaKind.srt, entryKey: key.id);
      case LibraryCtlStore.video:
        return MediaRef(kind: MediaKind.video, entryKey: key.id);
      case LibraryCtlStore.game:
        return MediaRef(kind: MediaKind.game, entryKey: key.id);
    }
  }

  /// 移出成员（移空后合集自动删除——[FushiDatabase.removeFromCollection] 的既有语义）。
  /// 条目已不在库里的成员同样可以移出（[memberRefFor]）。
  Future<Map<String, Object?>> removeMembers(
    int id,
    List<LibraryCtlKey> keys,
  ) async {
    await _requireCollection(id);
    final List<Map<String, Object?>> results = <Map<String, Object?>>[];
    final Set<CollectionMemberKey> present = <CollectionMemberKey>{
      for (final MediaCollectionItemRow it in await _db.getCollectionItems(id))
        (mediaType: it.mediaType, entryKey: it.entryKey),
    };
    final List<CollectionMemberKey> leaving = <CollectionMemberKey>[];
    for (final LibraryCtlKey key in keys) {
      if (await _lookup.hides(key)) {
        results.add(<String, Object?>{'key': key.wire, 'status': 'absent'});
        continue;
      }
      final MediaRef ref = await memberRefFor(key);
      final CollectionMemberKey member = (
        mediaType: ref.dbMediaType,
        entryKey: ref.entryKey,
      );
      final bool removes = present.remove(member);
      if (removes) leaving.add(member);
      results.add(<String, Object?>{
        'key': key.wire,
        'status': removes ? 'removed' : 'absent',
      });
    }
    await _db.removeAllFromCollection(id, leaving);
    return <String, Object?>{
      'id': id,
      'collectionDeleted': await _db.getMediaCollectionById(id) == null,
      'results': results,
    };
  }

  /// 移出成员可能把合集移空，移空的合集随最后一个成员自删（合集行、合集标签、作品图谱
  /// 连接、刮削资料等挂在合集 id 上的一切）。撤销要把它原样找回来，所以在移出**之前**、
  /// 同一个写事务里记下它：身份快照（[FushiDatabase.captureMediaCollectionSnapshot]，
  /// 与整理器撤销同一份实现）加全部成员行（含未展示的；按现有顺序）。合集不存在返回
  /// null。返回值可直接 `jsonEncode`，交 [reviveEmptiedCollection]。
  Future<Map<String, Object?>?> captureCollectionForRevival(int id) async {
    final Map<String, Object?>? identity = await _db
        .captureMediaCollectionSnapshot(id);
    if (identity == null) return null;
    return <String, Object?>{
      'identity': identity,
      'members': <Map<String, Object?>>[
        for (final MediaCollectionItemRow row in await _db.getCollectionItems(
          id,
        ))
          <String, Object?>{
            't': row.mediaType,
            'k': row.entryKey,
            if (row.pinnedByUser) 'pinned': true,
          },
      ],
    };
  }

  /// 按 [captureCollectionForRevival] 的凭据把移空自删的合集找回来（在调用方的写事务
  /// 里）：按原 id 插回合集行与挂在它身上的一切，成员按原顺序、原「用户钉住」标记放
  /// 回去（同时清掉移出时写的成员墓碑），不改合集所有权（`origin` 回到移出之前）。
  /// [withMembers] 为 false 时只找回空合集（撤销「加成员」：加之前它就是空的）。
  ///
  /// 现状已经不是「这个合集不在了」就不动（[CollectionRevival.superseded]）：同名同类
  /// 合集已经在（用户或同步重建了）、这个名字之后被明确删除过（合集级删除墓碑，例如
  /// 对端删了它）、原 id 已被占用。凭据读不懂是 [CollectionRevival.unreadable]。合集
  /// 自有封面 / 附加图的文件在移空后可能已被回收：指向不存在文件的引用清掉，回报
  /// [CollectionRevival.restoredWithoutAssets]。
  Future<CollectionRevival> reviveEmptiedCollection(
    Object? credential, {
    bool withMembers = true,
  }) async {
    if (credential is! Map) return CollectionRevival.unreadable;
    final Object? identity = credential['identity'];
    final Object? members = credential['members'];
    if (identity is! Map || members is! List) {
      return CollectionRevival.unreadable;
    }
    final Object? row = identity['row'];
    if (row is! Map) return CollectionRevival.unreadable;
    final Object? id = row['id'];
    final Object? name = row['name'];
    final Object? type = row['collection_type'];
    if (id is! int || name is! String || type is! String) {
      return CollectionRevival.unreadable;
    }
    if (await _db.getMediaCollectionById(id) != null ||
        await _db.getMediaCollectionByNaturalKey(name, type) != null ||
        await _db.hasCollectionDeletionTombstone(name, type)) {
      return CollectionRevival.superseded;
    }
    final int? revived = await _db.restoreMediaCollectionSnapshot(
      identity.cast<String, Object?>(),
    );
    if (revived == null) return CollectionRevival.unreadable;
    if (revived != id) return CollectionRevival.superseded;
    if (withMembers) {
      final List<CollectionMemberAddition> additions =
          <CollectionMemberAddition>[];
      for (final Object? member in members) {
        if (member is! Map ||
            member['t'] is! String ||
            member['k'] is! String) {
          return CollectionRevival.unreadable;
        }
        additions.add(
          CollectionMemberAddition(
            member['t'] as String,
            member['k'] as String,
            pinnedByUser: member['pinned'] == true,
          ),
        );
      }
      await _db.addAllToCollection(id, additions, userIntent: false);
    }
    final MediaCollectionRow before = (await _db.getMediaCollectionById(id))!;
    final int imagesBefore = (await _db.getMediaImagesForCollection(id)).length;
    await dropMissingCollectionAssetRefs(_db, id);
    final MediaCollectionRow after = (await _db.getMediaCollectionById(id))!;
    final int imagesAfter = (await _db.getMediaImagesForCollection(id)).length;
    return before.coverPath != after.coverPath || imagesBefore != imagesAfter
        ? CollectionRevival.restoredWithoutAssets
        : CollectionRevival.restored;
  }

  // ── 标签 ─────────────────────────────────────────────────────────────

  Map<String, Object?> _tagJson(BookTagRow tag, {int? count}) =>
      <String, Object?>{
        'id': tag.id,
        'name': tag.name,
        'color': formatLibraryCtlColor(tag.colorValue),
        if (count != null) 'count': count,
      };

  Future<List<Map<String, Object?>>> listTags() async {
    final Map<int, int> counts = await _db.countBooksPerTag();
    return <Map<String, Object?>>[
      for (final BookTagRow tag in await _db.getAllTags())
        _tagJson(tag, count: counts[tag.id] ?? 0),
    ];
  }

  Future<BookTagRow> _requireTag(int id) async {
    for (final BookTagRow tag in await _db.getAllTags()) {
      if (tag.id == id) return tag;
    }
    throw CtlFailure.notFound('没有 id=$id 的标签');
  }

  /// 按名字或 id 找标签（`12` 先当 id，找不到再当名字）。
  Future<BookTagRow?> findTag(String nameOrId) async {
    final List<BookTagRow> all = await _db.getAllTags();
    final int? id = int.tryParse(nameOrId.trim());
    if (id != null) {
      for (final BookTagRow tag in all) {
        if (tag.id == id) return tag;
      }
    }
    for (final BookTagRow tag in all) {
      if (tag.name == nameOrId.trim()) return tag;
    }
    return null;
  }

  /// 新建标签；颜色缺省按标签选择器「新建」同一规则轮换预设色。
  Future<Map<String, Object?>> createTag(String name, {int? color}) async {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) throw const CtlFailure.badRequest('标签名不能为空');
    final List<BookTagRow> all = await _db.getAllTags();
    final int colorValue =
        color ?? kTagPresetColors[all.length % kTagPresetColors.length];
    final int id;
    try {
      id = await _db.createTag(trimmed, colorValue);
    } on SqliteException catch (e) {
      if (e.extendedResultCode == _kSqliteConstraintUnique) {
        throw CtlFailure.conflict('已有同名标签「$trimmed」');
      }
      rethrow;
    }
    return _tagJson(await _requireTag(id));
  }

  /// 改名 / 改色（改名的跨端墓碑语义在 [FushiDatabase.updateTag] 里）。
  Future<Map<String, Object?>> updateTag(
    int id, {
    String? name,
    int? color,
  }) async {
    final BookTagRow tag = await _requireTag(id);
    final String? trimmed = name?.trim();
    if (trimmed != null && trimmed.isEmpty) {
      throw const CtlFailure.badRequest('标签名不能为空');
    }
    if (trimmed == null && color == null) {
      throw const CtlFailure.badRequest('至少给出新名字或新颜色');
    }
    if (trimmed != null && trimmed != tag.name) {
      final BookTagRow? clash = await findTag(trimmed);
      if (clash != null && clash.name == trimmed && clash.id != id) {
        throw CtlFailure.conflict('已有同名标签「$trimmed」');
      }
    }
    await _db.updateTag(id, name: trimmed, colorValue: color);
    return _tagJson(await _requireTag(id));
  }

  Future<Map<String, Object?>> deleteTag(int id) async {
    final BookTagRow tag = await _requireTag(id);
    await _db.deleteTag(id);
    return <String, Object?>{'deleted': true, 'id': id, 'name': tag.name};
  }

  /// 条目当前的标签。
  Future<Map<String, Object?>> itemTags(LibraryCtlKey key) async {
    final MediaRef ref = await tagRefFor(key);
    return <String, Object?>{
      'key': key.wire,
      'tags': <Map<String, Object?>>[
        for (final BookTagRow tag in await tagsForMediaRef(_db, ref))
          _tagJson(tag),
      ],
    };
  }

  /// 给条目（[key]）或合集（[collectionId]）打标签。[create] 为真时不存在的标签名
  /// 先新建（标签选择器搜索框「新建“xxx”」同一语义）。
  Future<Map<String, Object?>> addTags(
    List<String> tags, {
    LibraryCtlKey? key,
    int? collectionId,
    bool create = false,
  }) async {
    final MediaRef? ref = key == null ? null : await tagRefFor(key);
    if (collectionId != null) await _requireCollection(collectionId);
    final List<BookTagRow> current = ref != null
        ? await tagsForMediaRef(_db, ref)
        : await _db.getTagsForCollection(collectionId!);
    final List<Map<String, Object?>> results = <Map<String, Object?>>[];
    for (final String name in tags) {
      BookTagRow? tag = await findTag(name);
      final bool created = tag == null;
      if (tag == null) {
        if (!create) {
          results.add(<String, Object?>{
            'tag': name,
            'status': 'missing',
            'message': '没有这个标签（加 --create 自动新建）',
          });
          continue;
        }
        tag = await _requireTag((await createTag(name))['id']! as int);
      }
      if (current.any((BookTagRow t) => t.id == tag!.id)) {
        results.add(<String, Object?>{'tag': tag.name, 'status': 'already'});
        continue;
      }
      await addTagToHost(_db, tag.id, media: ref, collectionId: collectionId);
      results.add(<String, Object?>{
        'tag': tag.name,
        'id': tag.id,
        'created': created,
        'color': formatLibraryCtlColor(tag.colorValue),
        'status': 'added',
      });
    }
    final int failed = results
        .where((Map<String, Object?> r) => r['status'] == 'missing')
        .length;
    return ctlBatchOutcome(
      <String, Object?>{
        'target': key?.wire ?? 'collection:$collectionId',
        'results': results,
      },
      done: results.length - failed,
      failed: failed,
    );
  }

  /// 摘标签（写移除墓碑的语义在各域方法里）。
  Future<Map<String, Object?>> removeTags(
    List<String> tags, {
    LibraryCtlKey? key,
    int? collectionId,
  }) async {
    final MediaRef? ref = key == null ? null : await tagRefFor(key);
    if (collectionId != null) await _requireCollection(collectionId);
    final List<BookTagRow> current = ref != null
        ? await tagsForMediaRef(_db, ref)
        : await _db.getTagsForCollection(collectionId!);
    final List<Map<String, Object?>> results = <Map<String, Object?>>[];
    for (final String name in tags) {
      final BookTagRow? tag = await findTag(name);
      if (tag == null || !current.any((BookTagRow t) => t.id == tag.id)) {
        results.add(<String, Object?>{'tag': name, 'status': 'absent'});
        continue;
      }
      await removeTagFromHost(
        _db,
        tag.id,
        media: ref,
        collectionId: collectionId,
      );
      results.add(<String, Object?>{
        'tag': tag.name,
        'id': tag.id,
        'status': 'removed',
      });
    }
    return <String, Object?>{
      'target': key?.wire ?? 'collection:$collectionId',
      'results': results,
    };
  }

  // ── 书签 ─────────────────────────────────────────────────────────────

  /// 书签宿主：书行（EPUB / PDF / 漫画）或配对了正文的有声书。返回 (bookUid, 书行)。
  Future<EpubBookRow> _bookmarkHost(LibraryCtlKey key) async {
    switch (key.store) {
      case LibraryCtlStore.book:
        final EpubBookRow row = await _requireBook(key);
        if (row.uid.isEmpty) {
          throw CtlFailure.rejected('${key.wire} 缺稳定 uid，不能挂书签');
        }
        return row;
      case LibraryCtlStore.srt:
        final SrtBook srt = await _requireSrt(key);
        if (srt.bookKey.isEmpty) {
          throw const CtlFailure.rejected('纯字幕书没有正文，不能挂书签');
        }
        return _bookmarkHost(LibraryCtlKey(LibraryCtlStore.book, srt.bookKey));
      case LibraryCtlStore.video:
      case LibraryCtlStore.game:
        throw const CtlFailure.rejected('书签只支持书 / PDF / 漫画 / 有声书');
    }
  }

  Map<String, Object?> _bookmarkJson(
    Bookmark b,
    BookFormat format,
  ) => <String, Object?>{
    'id': b.id,
    'label': b.label,
    // v188：阅读器里给书签起的标题 / 写的备注（没有不输出；label 仍是自动标题 / 批注）。
    if (b.customTitle != null) 'title': b.customTitle,
    if (b.note != null) 'note': b.note,
    if (format == BookFormat.epub) ...<String, Object?>{
      'chapter': b.sectionIndex + 1,
      'progress': (b.normCharOffset * 100 / kLibraryCtlBookmarkFractionScale)
          .round(),
      // v125：阅读器加的书签带页首字符的章内精确偏移（改字号后仍能跳回）；
      // 旧书签 / 本命令加的书签没有（-1，不输出）。
      if (b.charOffset >= 0) 'charOffset': b.charOffset,
    } else
      'page': b.sectionIndex + 1,
    // 在线漫画书签所在章的稳定键（同一本在线漫画各章的书签靠它区分）。
    if (b.chapterKey != null) 'chapterKey': b.chapterKey,
    'createdAt': b.createdAt.millisecondsSinceEpoch,
  };

  Future<Map<String, Object?>> listBookmarks(LibraryCtlKey key) async {
    final EpubBookRow row = await _bookmarkHost(key);
    final BookFormat format = BookFormat.parseOrEpub(row.format);
    final List<Bookmark> marks = await BookmarkRepository(
      _db,
    ).getBookmarks(row.uid);
    return <String, Object?>{
      'key': key.wire,
      'format': format.dbValue,
      'bookmarks': <Map<String, Object?>>[
        for (final Bookmark b in marks) _bookmarkJson(b, format),
      ],
    };
  }

  /// 加书签。EPUB 用 [chapter]（1 起计）+ [progressPercent]（章内 0–100）；PDF /
  /// 漫画用 [page]（1 起计，与 PDF 阅读器「加书签」同口径：sectionIndex = 0 起计页）。
  Future<Map<String, Object?>> addBookmark(
    LibraryCtlKey key, {
    int? chapter,
    int? page,
    double? progressPercent,
    String? label,
  }) async {
    final EpubBookRow row = await _bookmarkHost(key);
    final BookFormat format = BookFormat.parseOrEpub(row.format);
    final int sectionIndex;
    int fraction = 0;
    String defaultLabel;
    if (format == BookFormat.epub) {
      if (page != null) {
        throw const CtlFailure.badRequest('EPUB 书签用 --chapter（可带 --progress）');
      }
      if (chapter == null || chapter < 1) {
        throw const CtlFailure.badRequest('EPUB 书签需要 --chapter（1 起计）');
      }
      if (row.chapterCount > 0 && chapter > row.chapterCount) {
        throw CtlFailure.badRequest('这本书只有 ${row.chapterCount} 章');
      }
      final double percent = progressPercent ?? 0;
      if (percent < 0 || percent > 100) {
        throw const CtlFailure.badRequest('--progress 是章内百分比 0–100');
      }
      sectionIndex = chapter - 1;
      fraction = (percent / 100 * kLibraryCtlBookmarkFractionScale).round();
      defaultLabel = 'Ch.$chapter';
    } else {
      if (chapter != null || progressPercent != null) {
        throw const CtlFailure.badRequest('PDF / 漫画书签用 --page（1 起计）');
      }
      if (page == null || page < 1) {
        throw const CtlFailure.badRequest('PDF / 漫画书签需要 --page（1 起计）');
      }
      // 在线漫画的书签按「章 + 页」记（chapterKey），本命令只收页码、点不了章：
      // 写进去会变成「在当前打开的任意一章跳第 N 页」的错书签，所以直接拒绝。
      if (format == BookFormat.manga &&
          OnlineMangaLibraryEntry.tryParse(row.sourceMetadata) != null) {
        throw const CtlFailure.rejected('在线漫画的书签请在阅读器里加（需要所在章）');
      }
      if (format == BookFormat.pdf &&
          row.chapterCount > 0 &&
          page > row.chapterCount) {
        throw CtlFailure.badRequest('这本 PDF 只有 ${row.chapterCount} 页');
      }
      sectionIndex = page - 1;
      defaultLabel = 'P.$page';
    }
    final String finalLabel = (label ?? '').trim().isEmpty
        ? defaultLabel
        : label!.trim();
    final DateTime now = DateTime.now();
    final int id = await BookmarkRepository(_db).addBookmark(
      row.uid,
      Bookmark(
        sectionIndex: sectionIndex,
        normCharOffset: fraction,
        label: finalLabel,
        createdAt: now,
        bookUid: row.uid,
        bookTitle: row.title,
      ),
    );
    return <String, Object?>{
      'key': key.wire,
      ..._bookmarkJson(
        Bookmark(
          id: id,
          sectionIndex: sectionIndex,
          normCharOffset: fraction,
          label: finalLabel,
          createdAt: now,
        ),
        format,
      ),
    };
  }

  Future<bool> removeCreatedBookmark(
    int id,
    Map<String, Object?> expected,
  ) async {
    final BookmarkRow? row = await (_db.select(
      _db.bookmarks,
    )..where(($BookmarksTable t) => t.id.equals(id))).getSingleOrNull();
    // 加完之后用户编辑过标题 / 备注：撤销「加书签」不能连用户写的内容一起删。
    if (row == null ||
        row.textEditedAt != 0 ||
        row.label != expected['label'] ||
        row.createdAt != expected['createdAt'] ||
        row.sectionIndex + 1 != (expected['chapter'] ?? expected['page'])) {
      return false;
    }
    await BookmarkRepository(_db).removeBookmarkById(id);
    return true;
  }

  Future<Map<String, Object?>> removeBookmark(int id) async {
    final BookmarkRow? row = await (_db.select(
      _db.bookmarks,
    )..where(($BookmarksTable t) => t.id.equals(id))).getSingleOrNull();
    if (row == null ||
        (await _lookup.visibility()).hidesWork(key: row.bookUid)) {
      throw CtlFailure.notFound('没有 id=$id 的书签');
    }
    await BookmarkRepository(_db).removeBookmarkById(id);
    return <String, Object?>{'deleted': true, 'id': id, 'label': row.label};
  }

  // ── 收藏句 ───────────────────────────────────────────────────────────

  /// 条目键 → 收藏句的 `bookKey` 身份（书 = bookKey，有声书 = 配对 bookKey 或 uid，
  /// 视频 = bookUid）。
  Future<Set<String>> _favoriteIdentities(LibraryCtlKey key) async {
    switch (key.store) {
      case LibraryCtlStore.book:
        await _requireBook(key);
        return <String>{key.id};
      case LibraryCtlStore.srt:
        final SrtBook srt = await _requireSrt(key);
        return <String>{srt.uid, if (srt.bookKey.isNotEmpty) srt.bookKey};
      case LibraryCtlStore.video:
        await _requireVideo(key);
        return <String>{key.id};
      case LibraryCtlStore.game:
        await _requireGame(key);
        return <String>{key.id};
    }
  }

  Map<String, Object?> _favoriteJson(FavoriteSentence f) => <String, Object?>{
    'id': f.id,
    'text': f.text,
    'source': f.source,
    'bookTitle': _favoriteDisplayTitle(f),
    if (f.bookKey != null) 'bookKey': f.bookKey,
    if (f.chapterLabel != null) 'chapter': f.chapterLabel,
    if (f.expression != null) 'expression': f.expression,
    'createdAt': f.createdAt.millisecondsSinceEpoch,
  };

  /// 书类收藏的分组名过显示名门面（改名覆盖）；其余用收藏时的快照名。
  String _favoriteDisplayTitle(FavoriteSentence f) {
    final String? bookKey = f.bookKey;
    if (bookKey != null &&
        bookKey.isNotEmpty &&
        f.source == kFavoriteSentenceSourceBook) {
      return displayTitleForBook(bookKey: bookKey, rawTitle: f.bookTitle);
    }
    return f.bookTitle;
  }

  static bool _hidesFavorite(MediaVisibility lock, FavoriteSentence f) => lock
      .hidesFavorite(source: f.source, bookKey: f.bookKey, title: f.bookTitle);

  /// 收藏句（上锁作品的不给）；[key] 非空时只给这个条目的。
  Future<List<FavoriteSentence>> _favorites(LibraryCtlKey? key) async {
    final MediaVisibility lock = await _lookup.visibility();
    final List<FavoriteSentence> all = <FavoriteSentence>[
      for (final FavoriteSentence f in await FavoriteSentenceRepository(
        _db,
      ).getAll())
        if (!_hidesFavorite(lock, f)) f,
    ];
    if (key == null) return all;
    final Set<String> ids = await _favoriteIdentities(key);
    return all
        .where((FavoriteSentence f) => ids.contains(f.bookKey))
        .toList(growable: false);
  }

  Future<Map<String, Object?>> listFavorites({
    LibraryCtlKey? key,
    int? limit,
  }) async {
    final List<FavoriteSentence> rows = await _favorites(key);
    final Iterable<FavoriteSentence> shown = limit == null || limit <= 0
        ? rows
        : rows.take(limit);
    return <String, Object?>{
      'total': rows.length,
      'favorites': <Map<String, Object?>>[
        for (final FavoriteSentence f in shown) _favoriteJson(f),
      ],
    };
  }

  Future<Map<String, Object?>> removeFavorite(String id) async {
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(_db);
    final FavoriteSentence? hit = (await repo.getAll())
        .where((FavoriteSentence f) => f.id == id)
        .firstOrNull;
    if (hit == null || _hidesFavorite(await _lookup.visibility(), hit)) {
      throw CtlFailure.notFound('没有 id=$id 的收藏句');
    }
    await repo.removeById(id);
    return <String, Object?>{'deleted': true, 'id': id, 'text': hit.text};
  }

  /// 清空收藏句：删的就是 [listFavorites] 列得出的那些，逐条写删除墓碑。上锁（未解锁）
  /// 作品的收藏句留着，条数也不算它们（拍板 design-ctl-fav-clear-locked）。
  Future<Map<String, Object?>> clearFavorites() async {
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(_db);
    final List<FavoriteSentence> rows = await _favorites(null);
    await _db.transaction(() async {
      for (final FavoriteSentence f in rows) {
        await repo.removeById(f.id);
      }
    });
    return <String, Object?>{'cleared': rows.length};
  }

  /// 导出收藏句到 [outPath]（收藏夹导出同一个 [buildSentenceExport]）。
  Future<Map<String, Object?>> exportFavorites({
    required String outPath,
    required ExportFormat format,
    LibraryCtlKey? key,
    bool dedupe = false,
  }) async {
    final List<FavoriteSentence> rows = await _favorites(key);
    if (rows.isEmpty) throw const CtlFailure.rejected('没有可导出的收藏句');
    final List<ExportSentence> mapped = <ExportSentence>[
      for (final FavoriteSentence f in rows)
        ExportSentence(
          text: f.text,
          bookTitle: _favoriteDisplayTitle(f),
          chapterLabel: f.chapterLabel,
          source: f.source,
          createdAt: f.createdAt,
          bookKey: f.bookKey,
        ),
    ];
    final List<ExportSentence> picked = dedupe
        ? dedupeSentences(mapped)
        : mapped;
    final String content = buildSentenceExport(picked, format: format);
    final File out = File(outPath);
    await out.parent.create(recursive: true);
    await out.writeAsString(content);
    return <String, Object?>{
      'path': out.path,
      'format': format.name,
      'count': picked.length,
    };
  }

  // ── 读完标记 ─────────────────────────────────────────────────────────

  /// 标记 / 取消读完（书架卡「标记已读完」同一列 `EpubBooks.completedAt`；视频走
  /// [setVideosWatched]——自 BUG-3491 起播放不再自动打勾，这是手动标记视频已看
  /// 的入口之一，与界面菜单同一语义：标记 / 取消都收回续播位置，本地入库的媒体
  /// 服务器条目回写服务器）。
  ///
  /// 视频的撤销：[restorePositionMs] 非空 = 原样恢复「看完标记 + 断点」（
  /// [VideoBookRepository.restoreWatchState]，[restoreCompletedAt] 是要恢复的看完
  /// 时刻），而不是再标一次——取消已看清掉的断点必须能还回去。
  Future<Map<String, Object?>> setCompleted(
    LibraryCtlKey key, {
    required bool completed,
    int? restoreCompletedAt,
    int? restorePositionMs,
  }) async {
    switch (key.store) {
      case LibraryCtlStore.book:
        await _requireBook(key);
        await setBooksFinished(
          db: _db,
          tracking: _finishTracking,
          bookKeys: <String>[key.id],
          finished: completed,
        );
      case LibraryCtlStore.srt:
        final SrtBook srt = await _requireSrt(key);
        if (srt.bookKey.isEmpty) {
          throw const CtlFailure.rejected('纯字幕书没有读完标记（没有正文进度）');
        }
        await setBooksFinished(
          db: _db,
          tracking: _finishTracking,
          bookKeys: <String>[srt.bookKey],
          finished: completed,
        );
      case LibraryCtlStore.video:
        await _requireVideo(key);
        if (restorePositionMs != null) {
          if (restorePositionMs < 0) {
            throw const CtlFailure.badRequest('positionMs 不能为负');
          }
          await VideoBookRepository(_db).restoreWatchState(
            key.id,
            completedAt: !completed
                ? null
                : restoreCompletedAt == null || restoreCompletedAt <= 0
                ? DateTime.now()
                : DateTime.fromMillisecondsSinceEpoch(restoreCompletedAt),
            positionMs: restorePositionMs,
          );
          final VideoBookRow? row = await _lookup.video(key.id);
          if (row != null && completed) {
            await _finishTracking.onVideosWatched(<String>[key.id]);
          }
          if (row != null) {
            await writeBackMediaServerPlayed(
              db: _db,
              rows: <VideoBookRow>[row],
              played: completed,
            );
          }
        } else {
          // 统计不动，完整重置仍走 library reset。
          await setVideosWatched(
            db: _db,
            tracking: _finishTracking,
            watched: completed,
            localUids: <String>[key.id],
          );
        }
        final VideoBookRow? after = await _lookup.video(key.id);
        return <String, Object?>{
          'key': key.wire,
          'completed': completed,
          'positionMs': after?.lastPositionMs ?? 0,
          'completedAt': after?.completedAt?.millisecondsSinceEpoch,
        };
      case LibraryCtlStore.game:
        throw const CtlFailure.rejected('游戏的游玩状态请用 game 命令设置');
    }
    final String bookKey = key.store == LibraryCtlStore.book
        ? key.id
        : (await _requireSrt(key)).bookKey;
    final EpubBookRow? after = await _lookup.book(bookKey);
    return <String, Object?>{
      'key': key.wire,
      'completed': completed,
      'bookKey': bookKey,
      'completedAt': after?.completedAt?.millisecondsSinceEpoch,
      'completedStampAt': after?.completedStampAt,
    };
  }
}

/// `#RRGGBB` / `RRGGBB` / `#AARRGGBB` → ARGB int；非法返回 null。
int? parseLibraryCtlColor(String raw) {
  final String hex = raw.trim().replaceFirst('#', '');
  if (hex.length != 6 && hex.length != 8) return null;
  final int? value = int.tryParse(hex, radix: 16);
  if (value == null) return null;
  return hex.length == 6 ? 0xFF000000 | value : value;
}

/// ARGB int → `#RRGGBB`（不透明）或 `#AARRGGBB`。
String formatLibraryCtlColor(int argb) {
  final int alpha = (argb >> 24) & 0xFF;
  final String rgb = (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
  return alpha == 0xFF
      ? '#${rgb.toUpperCase()}'
      : '#${alpha.toRadixString(16).padLeft(2, '0').toUpperCase()}${rgb.toUpperCase()}';
}

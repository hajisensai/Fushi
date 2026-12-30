/// admin API 的「库内容」端点（WebUI「库 → 内容」页签）。
///
/// 「库」页原来只列**库根**（扫描目录）。已配对设备经互联推上来的书 / 漫画 / PDF / 视频
/// 直接进服务端自己的库（书落 `<data>/documents/fushi_books/<bookKey>/`，入 DB），不属于
/// 任何库根，于是在 WebUI 里哪儿都看不到——用户推完书在 WebUI 里找不到，以为同步失败。
/// 这里列出服务端对配对设备提供的**全部**条目，并标出每条从哪来：
///
/// - `GET    /api/admin/library/contents`              清单（每行见 [AdminLibraryContents.itemJson]）；
/// - `DELETE /api/admin/library/contents/books/<id>`、`…/videos/<id>`  删除一条设备推送的、或已移除
///   的库根留下的条目。
///
/// 清单与配对设备看到的是同一份：书走 host 的 `listBooks`、视频走 `listVideos`（同一个
/// [LocalLibraryHostService]），来源另按 DB 行的 `sourceId` 归属——
///
/// - `root`：落在某个仍在配置里的库根下（`libraryId` = 库根 id）；
/// - `downloads`：服务端代下载的落地来源；
/// - `removedRoot`：来源是一个已从配置移除的库根（`libraryId` = 来源标签）；
/// - `device`：没有来源行 = 设备推送或 `import` 命令导入。
///
/// 删除只放行 `device` 与 `removedRoot`（[LibraryContentSource.deletable]）：库根 / 代下载的条目
/// 删了，下次扫描又会按源文件建回来，管理员要删的是源文件（或用「移除并清理」）；库根已经移出
/// 配置的不会再扫，只能在这里删。删除与配对设备在 app 里点「同时从 host 删除」走同一个
/// host 实现（[BookLibraryHost.deleteBook] / [VideoDeletionHost.deleteVideo]）：删行、回收
/// 服务端自己的副本（库根里的原文件不碰）、并写同步删除墓碑——**其它已配对设备下次同步也会
/// 删掉它**，WebUI 的确认框照实说。
library;

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteBookInfo, RemoteVideoInfo;
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:path/path.dart' as p;

/// 一条内容的来源类别（wire 值 = [name]）。
enum LibraryContentSource {
  /// 落在仍在配置里的库根下。
  root,

  /// 服务端代下载的落地来源。
  downloads,

  /// 来源是已从配置移除的库根。
  removedRoot,

  /// 没有来源行：设备推送或 `import` 命令导入。
  device;

  /// 能在这里删：自己的来源不会再把它扫回来（同一本书也在现有库根里的会重新入库，确认框写明）。
  bool get deletable => this == device || this == removedRoot;
}

/// 内容条目的种类（wire 值 = [name]；删除路径是 `contents/books/<id>` / `contents/videos/<id>`）。
enum LibraryContentKind {
  /// 书库条目：EPUB / 漫画 / PDF / 字幕书（含配对的有声书）。
  book,

  /// 视频。
  video,
}

/// 某条内容的来源归属。
typedef LibraryContentOrigin = ({
  LibraryContentSource source,
  String? libraryId,
});

class AdminLibraryContents {
  AdminLibraryContents(this.ctx);

  final AdminContext ctx;

  void register(AdminRouteTable t) {
    t
      ..json(
        ServerOps.libraryContents,
        AdminBody.none,
        (CtlCall c) async => _json(await contents()),
      )
      ..json(
        AdminEndpoints.libraryContentBookDelete,
        AdminBody.none,
        (CtlCall c) => _delete(LibraryContentKind.book, c.params['id']!),
      )
      ..json(
        AdminEndpoints.libraryContentVideoDelete,
        AdminBody.none,
        (CtlCall c) => _delete(LibraryContentKind.video, c.params['id']!),
      );
  }

  /// `GET /api/admin/library/contents` 的回包：`{"items": [...]}`，书在前、视频在后，
  /// 各自按入库时间新到旧。
  Future<Map<String, Object?>> contents() async {
    final _OriginResolver origins = await _OriginResolver.load(ctx);
    final Map<String, LibraryContentOrigin> bookOrigins =
        <String, LibraryContentOrigin>{
          for (final EpubBookRow row in await ctx.db.getAllEpubBooks())
            row.bookKey: origins.of(row.sourceId, row.uid),
        };
    final Map<String, LibraryContentOrigin> videoOrigins =
        <String, LibraryContentOrigin>{
          // 展示类读取走书库行读缓存（video_library_projection_guard_test：不另整表读）。
          for (final VideoBookRow row in await VideoLibraryProjection.of(
            ctx.db,
          ).rows())
            row.bookUid: origins.of(row.sourceId, row.bookUid),
        };
    final List<RemoteBookInfo> books = await ctx.host.libraryService
        .listBooks();
    final List<RemoteVideoInfo> videos = await ctx.host.libraryService
        .listVideos();
    // 上锁的作品（私密标记，含上锁合集的成员）：app 里没解锁就不出现；WebUI 没有解锁会话，
    // 同样不列（标题与封面不外露），只回隐藏条数让页面说明。
    final List<RemoteBookInfo> shownBooks = <RemoteBookInfo>[
      for (final RemoteBookInfo b in books)
        if (!b.locked) b,
    ];
    final List<RemoteVideoInfo> shownVideos = <RemoteVideoInfo>[
      for (final RemoteVideoInfo v in videos)
        if (!v.locked) v,
    ];
    final List<Map<String, Object?>> bookItems = <Map<String, Object?>>[
      for (final RemoteBookInfo b in shownBooks)
        bookJson(b, bookOrigins[b.bookKey ?? b.title] ?? _deviceOrigin),
    ]..sort(_newestFirst);
    final List<Map<String, Object?>> videoItems = <Map<String, Object?>>[
      for (final RemoteVideoInfo v in shownVideos)
        videoJson(v, videoOrigins[v.id] ?? _deviceOrigin),
    ]..sort(_newestFirst);
    return <String, Object?>{
      'items': <Object?>[...bookItems, ...videoItems],
      'lockedHidden':
          books.length - shownBooks.length + videos.length - shownVideos.length,
    };
  }

  static int _newestFirst(Map<String, Object?> a, Map<String, Object?> b) =>
      ((b['addedAt'] as int?) ?? 0).compareTo((a['addedAt'] as int?) ?? 0);

  /// 一本书（含漫画 / PDF / 字幕书）的清单行。
  static Map<String, Object?> bookJson(
    RemoteBookInfo b,
    LibraryContentOrigin origin,
  ) {
    final String id = b.bookKey ?? b.title;
    final String format = b.kind == MediaKind.srt ? 'srt' : b.format;
    return itemJson(
      kind: LibraryContentKind.book,
      id: id,
      title: b.displayTitle ?? b.title,
      format: format,
      origin: origin,
      addedAt: b.importedAt,
      progressPercent: b.progressPercent,
      audiobook: b.hasAudiobook,
      domain: collectionShelfDomainOf(
        b.kind,
        isManga: BookFormat.parseOrEpub(b.format) == BookFormat.manga,
      ),
      collection: b.collection?.collectionName,
      cover: b.hasEmbeddedCover || b.coverPath != null
          ? 'host/library/books/${Uri.encodeComponent(id)}/cover'
          : null,
    );
  }

  /// 一部视频的清单行。
  static Map<String, Object?> videoJson(
    RemoteVideoInfo v,
    LibraryContentOrigin origin,
  ) {
    final int? duration = v.durationMs;
    final int percent = v.completedAt != null
        ? 100
        : (duration != null && duration > 0)
        ? (v.positionMs * 100 ~/ duration).clamp(0, 100)
        : 0;
    return itemJson(
      kind: LibraryContentKind.video,
      id: v.id,
      title: v.title,
      format: 'video',
      origin: origin,
      addedAt: v.importedAt,
      progressPercent: percent,
      sizeBytes: v.sizeBytes,
      domain: CollectionShelfDomain.video,
      collection: v.collection?.collectionName,
      cover: v.hasCover
          ? 'host/library/videos/${v.id.split('/').map(Uri.encodeComponent).join('/')}/cover'
          : null,
    );
  }

  /// 清单行的 wire 形状（WebUI 与 `ctl libraries contents` 共用）：
  ///
  /// - `kind`：`book` | `video`；`id`：删除路径（`contents/books|videos/<id>`）的 `<id>` 段；
  /// - `format`：`epub` | `manga` | `pdf` | `srt` | `video`；`audiobook`：书带配对有声书；
  /// - `domain`：库页域（`books` | `manga` | `video`），与 app 书架 / 漫画库 / 视频库同一判据
  ///   （[collectionShelfDomainOf]），WebUI 的类型分组只认它、不自己按格式再分一套；
  ///   `collection`：所属合集名（与 app 书架的合集分组同源，可缺）；
  /// - `source` / `libraryId`：见库文档；`deletable`：[LibraryContentSource.deletable]；
  /// - `addedAt`（毫秒，可缺）、`progressPercent`（0..100）、`sizeBytes`（只有视频有）、
  ///   `cover`（admin 相对路径，经互联代调取封面；没有封面则缺）。
  static Map<String, Object?> itemJson({
    required LibraryContentKind kind,
    required String id,
    required String title,
    required String format,
    required LibraryContentOrigin origin,
    required int? addedAt,
    required int progressPercent,
    required CollectionShelfDomain domain,
    String? collection,
    bool audiobook = false,
    int? sizeBytes,
    String? cover,
  }) => <String, Object?>{
    'kind': kind.name,
    'id': id,
    'title': title,
    'format': format,
    'domain': domain.name,
    if (collection != null) 'collection': collection,
    if (audiobook) 'audiobook': true,
    'source': origin.source.name,
    if (origin.libraryId != null) 'libraryId': origin.libraryId,
    'deletable': origin.source.deletable,
    if (addedAt != null) 'addedAt': addedAt,
    'progressPercent': progressPercent,
    if (sizeBytes != null) 'sizeBytes': sizeBytes,
    if (cover != null) 'cover': cover,
  };

  Future<bool> _isLocked(LibraryContentKind kind, String id) async {
    switch (kind) {
      case LibraryContentKind.book:
        for (final RemoteBookInfo b
            in await ctx.host.libraryService.listBooks()) {
          if ((b.bookKey ?? b.title) == id) return b.locked;
        }
      case LibraryContentKind.video:
        for (final RemoteVideoInfo v
            in await ctx.host.libraryService.listVideos()) {
          if (v.id == id) return v.locked;
        }
    }
    return false;
  }

  Future<CtlReply> _delete(LibraryContentKind kind, String id) async {
    final int? sourceId;
    final String mediaUid;
    switch (kind) {
      case LibraryContentKind.book:
        final EpubBookRow? row = await ctx.db.getEpubBook(id);
        if (row == null) return _err(404, tr('没有这本书', 'No such book'));
        sourceId = row.sourceId;
        mediaUid = row.uid;
      case LibraryContentKind.video:
        final VideoBookRow? row = await ctx.db.getVideoBookByBookUid(id);
        if (row == null) return _err(404, tr('没有这个视频', 'No such video'));
        sourceId = row.sourceId;
        mediaUid = row.bookUid;
    }
    if (await _isLocked(kind, id)) {
      return _json(<String, Object?>{
        'error': tr(
          '这一条已上锁（私密），WebUI 没有解锁会话，不能在这里删除；请在 app 里解锁后处理',
          'This item is locked (private) and the WebUI has no unlock session, so it cannot be deleted here; unlock it in the app first',
        ),
        'reason': 'locked',
      }, status: 409);
    }
    final LibraryContentOrigin origin = (await _OriginResolver.load(
      ctx,
    )).of(sourceId, mediaUid);
    if (!origin.source.deletable) {
      return _json(<String, Object?>{
        'error': tr(
          '这一条来自库根或代下载，删了下次扫描会按源文件建回来；请删源文件，或在库根上用「移除并清理」',
          'This item comes from a library root or a download, so the next scan would add it back from its source file. Delete the source file instead, or use "Remove and clean up" on the root',
        ),
        'reason': 'not_device_content',
        'source': origin.source.name,
      }, status: 409);
    }
    // 能删的都不属于现有库根：同一本还在现有库根里的照常重新入库（确认框与 `ctl` 帮助写明），
    // 不记「用户移除过」。
    switch (kind) {
      case LibraryContentKind.book:
        await ctx.host.libraryService.books.deleteBook(
          id,
          dismissFromSources: false,
        );
      case LibraryContentKind.video:
        await ctx.host.libraryService.videos.deleteVideo(
          id,
          dismissFromSources: false,
        );
    }
    return const CtlReply(204);
  }
}

const LibraryContentOrigin _deviceOrigin = (
  source: LibraryContentSource.device,
  libraryId: null,
);

/// 库行的来源（`sourceId` + 库身份）→ 归属。一次读齐来源行、库根配置与成员关系，逐行查表
/// 不再碰 DB。
final class _OriginResolver {
  _OriginResolver(this._bySource, this._coveredRoots);

  static Future<_OriginResolver> load(AdminContext ctx) async {
    final String downloads = p.normalize(ctx.paths.downloads.absolute.path);
    final Map<int, LibraryContentOrigin> bySource =
        <int, LibraryContentOrigin>{};
    final Map<(int, String), String> covered = <(int, String), String>{};
    for (final MediaSourceRow row in await ctx.db.getAllMediaSources()) {
      final String rootPath = p.normalize(row.rootPath);
      final bool local = row.transport == 'local';
      // 按路径认代下载来源：下载后端没起来时它一样不是「已移除的库根」。
      if (local &&
          row.mediaKind == SourceLibraryKind.video.dbValue &&
          p.equals(rootPath, downloads)) {
        bySource[row.id] = (
          source: LibraryContentSource.downloads,
          libraryId: null,
        );
        continue;
      }
      final List<LibraryRootConfig> sameKind = <LibraryRootConfig>[
        if (local)
          for (final LibraryRootConfig root in ctx.config.libraries)
            if (root.kind.dbValue == row.mediaKind) root,
      ];
      final LibraryRootConfig? own = sameKind
          .where((LibraryRootConfig r) => p.equals(rootPath, r.path))
          .firstOrNull;
      bySource[row.id] = own != null
          ? (source: LibraryContentSource.root, libraryId: own.id)
          : (source: LibraryContentSource.removedRoot, libraryId: row.label);
      if (own != null) continue;
      // 移除的根与仍在配置里的根有重叠：落在后者之下的文件还会被扫到，那些条目仍算它的。
      final List<LibraryRootConfig> overlapping = <LibraryRootConfig>[
        for (final LibraryRootConfig root in sameKind)
          if (p.isWithin(root.path, rootPath) ||
              p.isWithin(rootPath, root.path))
            root,
      ];
      if (overlapping.isEmpty) continue;
      for (final SourceEntryRow entry in await SourceEntryStore(
        ctx.db,
      ).entriesOf(row.id)) {
        final String? uid = entry.mediaUid;
        if (uid == null || entry.entryRole != SourceEntryRole.primary.dbValue) {
          continue;
        }
        final String path = p.normalize(p.join(rootPath, entry.relPath));
        for (final LibraryRootConfig root in overlapping) {
          if (p.isWithin(root.path, path) || p.equals(root.path, path)) {
            covered[(row.id, uid)] = root.id;
          }
        }
      }
    }
    return _OriginResolver(bySource, covered);
  }

  final Map<int, LibraryContentOrigin> _bySource;

  /// （来源, 库身份）→ 盖住它的那个库根 id。
  final Map<(int, String), String> _coveredRoots;

  LibraryContentOrigin of(int? sourceId, String mediaUid) {
    if (sourceId == null) return _deviceOrigin;
    if (_coveredRoots[(sourceId, mediaUid)] case final String root) {
      return (source: LibraryContentSource.root, libraryId: root);
    }
    // 来源行已删（外键 set null 之外的历史残留）：按「已移除的库根」报，不冒充设备推送。
    return _bySource[sourceId] ??
        (source: LibraryContentSource.removedRoot, libraryId: null);
  }
}

CtlReply _json(Object body, {int status = 200}) => CtlReply(status, body);

CtlReply _err(int status, String message) =>
    _json(<String, Object?>{'error': message}, status: status);

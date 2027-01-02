import 'dart:async';
import 'dart:io';

import 'package:fushi/src/anki/source_review_navigation.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi/src/media/sources/manga_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/video/video_library_delete.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_library_agent_routes.dart';
import 'package:fushi/src/ops/ctl_library_curate_routes.dart';
import 'package:fushi/src/ops/ctl_library_organize_routes.dart';
import 'package:fushi/src/pages/implementations/galgame_detail_page.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/ops/ctl_audiobook_routes.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart' show ctlVideoLocation;
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_import.dart';
import 'package:fushi/src/ops/ctl_library_manage_routes.dart';
import 'package:fushi/src/ops/ctl_library_scrape_routes.dart';
import 'package:fushi/src/ops/ctl_manga_ocr_routes.dart';
import 'package:fushi/src/ops/ctl_reader_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:path/path.dart' as p;

/// library 域控制通道路由（CLI 侧命令见 `packages/fushi_cli/lib/src/commands/library_commands.dart`）。
///
/// 条目键统一是 `<store>:<id>`（见 [LibraryCtlKey]）：`book:<bookKey>`（书 / PDF /
/// 漫画）、`srt:<uid>`（有声书）、`video:<bookUid>`、`game:<id>`。每条路由都落到
/// 库页按钮背后的那个方法上，不另写业务逻辑：
///
/// - 列书：[ReaderFushiSource.getBooksFromDb]（书架同源）+ [SrtBookRepository.listAll]
///   + [VideoBookRepository.listAll] + [GalgameRepository.games]；
/// - 删除：[ReaderFushiSource.deleteBook] / [ReaderFushiSource.deleteSrtShelfBook]（书架单删）、
///   [deleteVideoBooksWithDecision]（视频页单删）、[GalgameRepository.remove]（游戏库「移除」）；
/// - 打开：[AppModel.openMedia]（书架点卡）、[MangaSeriesPage]（漫画先进作品页）、
///   [VideoFushiPage.neutralized]（视频页 / 外部打开同一出口）、[GalgameDetailPage]
///   （与统计页一致：只进详情页，绝不静默拉起游戏）；
/// - 导入：见 `ctl_library_import.dart`；
/// - 扫描：[SourceLibraryScanner.scan]（来源页「重新扫描」）。
List<CtlRoute> buildLibraryCtlRoutes(OpContext context) {
  final _LibraryCtlHandlers handlers = _LibraryCtlHandlers(context);
  final OpGates gates = context.gates;
  // 条目所在的库种类归哪个模块：键只说了哪张表，书 / PDF / 漫画同在一张表里，要看行。
  final CtlCallAvailability kindGate = gates.moduleOfRow(
    (CtlCall call) async => (await handlers.kindOfKey(call))?.module,
    (CtlCall call, ModuleId module) =>
        '「${handlers.kindOfKeyNow(call)}」所属模块已在设置里关闭（${module.name}）',
  );
  return <CtlRoute>[
    CtlRoute.get(kLibraryCtlItemsPath, handlers.listItems),
    CtlRoute.get(
      '$kLibraryCtlItemsPath/:key',
      handlers.getItem,
      availabilityFor: kindGate,
    ),
    CtlRoute.delete(
      '$kLibraryCtlItemsPath/:key',
      handlers.removeItem,
      // 键格式不对、没带 confirm 先回 400，再看门。
      prepare: handlers.checkRemoveArgs,
      availabilityFor: allCallGates(<CtlCallAvailability>[
        gates.writes,
        kindGate,
      ]),
    ),
    CtlRoute.post(
      '$kLibraryCtlItemsPath/:key/open',
      handlers.openItem,
      // 键格式不对回 400、主界面没就绪回 409，都先于门。
      prepare: handlers.checkOpenArgs,
      availabilityFor: allCallGates(<CtlCallAvailability>[
        gates.writesSaying('数据已迁移到新版，旧版处于只读状态，不能打开媒体'),
        kindGate,
      ]),
    ),
    CtlRoute.post(
      kLibraryCtlImportPath,
      handlers.importPaths,
      // 参数错误与「AI 不能登记网络共享上的程序」都先于门、先于碰文件系统。
      prepare: handlers.checkImportArgs,
      availabilityFor: gates.writes,
    ),
    CtlRoute.get(kLibraryCtlHistoryPath, handlers.history),
    CtlRoute.get(kLibraryCtlSourcesPath, handlers.listSources),
    CtlRoute.post(
      kLibraryCtlScanPath,
      handlers.scan,
      availabilityFor: gates.writes,
    ),
    // 书架管理（合集 / 标签 / 书签 / 收藏句 / 改名 / 封面 / 读完 / 重置 / 来源增删改）、
    // 阅读会话遥控、有声书、漫画 OCR：各自一个文件，路径同在 library 前缀下。
    ...buildLibraryManageCtlRoutes(context),
    // v161 条目刮削资料 / 横版背景（CLI `library scrape-meta`）。
    ...buildLibraryScrapeCtlRoutes(context),
    ...buildReaderCtlRoutes(database: () => context.appModel.database),
    ...buildAudiobookCtlRoutes(context),
    ...buildMangaOcrCtlRoutes(context),
    // AI 整理库（CLI `library organize` / `organize-history` / `organize-undo`）。
    ...buildLibraryOrganizeCtlRoutes(context),
    // AI 库管家（CLI `library curate` / `curate-*`，spec 2026-11-18）。
    ...buildLibraryCurateCtlRoutes(context),
    // AI 管库 v3：整库地图与批量变更集（spec 2026-11-22）。
    ...buildLibraryAgentCtlRoutes(context),
  ];
}

const String kLibraryCtlRoot = '/api/admin/library';
const String kLibraryCtlItemsPath = '$kLibraryCtlRoot/items';
const String kLibraryCtlImportPath = '$kLibraryCtlRoot/import';
const String kLibraryCtlHistoryPath = '$kLibraryCtlRoot/history';
const String kLibraryCtlSourcesPath = '$kLibraryCtlRoot/sources';
const String kLibraryCtlScanPath = '$kLibraryCtlRoot/scan';

/// `library history` 缺省条数。
const int kLibraryCtlHistoryDefaultLimit = 20;

class _LibraryCtlHandlers {
  _LibraryCtlHandlers(this._context);

  final OpContext _context;

  AppModel get _app => _context.appModel;
  FushiDatabase get _db => _app.database;
  CtlLibraryLookup get _lookup => CtlLibraryLookup(_db);

  // ── 门控 ─────────────────────────────────────────────────────────────

  OpGates get _gates => _context.gates;

  /// 这种库此刻看不看得见（列条目时过滤用，不是门）。
  bool _kindOn(LibraryCtlKind kind) => _gates.isModuleOn(kind.module);

  final Expando<LibraryCtlKind> _kindByCall = Expando<LibraryCtlKind>();

  /// 这次调用点名的条目属于哪种库（路由上的模块门用）。键格式不对、书架里没有这
  /// 一行时回 null——那是 400 / 404，由处理器报。
  Future<LibraryCtlKind?> kindOfKey(CtlCall call) async {
    final LibraryCtlKey? key = LibraryCtlKey.tryParse(call.params['key'] ?? '');
    if (key == null) return null;
    final LibraryCtlKind? kind = switch (key.store) {
      LibraryCtlStore.srt => LibraryCtlKind.audiobook,
      LibraryCtlStore.video => LibraryCtlKind.video,
      LibraryCtlStore.game => LibraryCtlKind.game,
      LibraryCtlStore.book => await _bookKind(key.id),
    };
    if (kind != null) _kindByCall[call] = kind;
    return kind;
  }

  /// [kindOfKey] 刚为这次调用定出的种类的线上名（拒绝文案用）。
  String kindOfKeyNow(CtlCall call) => _kindByCall[call]?.wireName ?? '';

  Future<LibraryCtlKind?> _bookKind(String bookKey) async {
    final EpubBookRow? row = await _lookup.book(bookKey);
    return row == null
        ? null
        : LibraryCtlKind.forBookFormat(BookFormat.parseOrEpub(row.format));
  }

  CtlCall checkRemoveArgs(CtlCall call) {
    _parseKey(call);
    if (call.optBool('confirm') != true) {
      throw const CtlFailure.badRequest('删除需要 confirm: true（CLI 用 --yes）');
    }
    return call;
  }

  CtlCall checkOpenArgs(CtlCall call) {
    _parseKey(call);
    if (_context.navigator == null) {
      throw const CtlFailure.conflict('主界面还没就绪');
    }
    return call;
  }

  LibraryCtlKey _parseKey(CtlCall call) {
    final String raw = call.params['key'] ?? '';
    final LibraryCtlKey? key = LibraryCtlKey.tryParse(raw);
    if (key == null) {
      throw CtlFailure.badRequest(
        '条目键「$raw」格式不对，应为 book:/srt:/video:/game: 前缀加 id（见 library ls）',
      );
    }
    return key;
  }

  Set<LibraryCtlKind>? _parseKinds(CtlCall call) {
    final String? raw = call.optString('kind');
    if (raw == null) return null;
    final Set<LibraryCtlKind> kinds = <LibraryCtlKind>{};
    for (final String part in raw.split(',')) {
      if (part.trim().isEmpty) continue;
      final LibraryCtlKind? kind = LibraryCtlKind.tryParse(part);
      if (kind == null) {
        throw CtlFailure.badRequest(
          'kind「$part」不认识，可选：'
          '${LibraryCtlKind.values.map((LibraryCtlKind k) => k.wireName).join('/')}',
        );
      }
      kinds.add(kind);
    }
    return kinds.isEmpty ? null : kinds;
  }

  // ── ls / get ─────────────────────────────────────────────────────────

  Future<Object?> listItems(CtlCall call) async {
    final Set<LibraryCtlKind>? requested = _parseKinds(call);
    final Set<LibraryCtlKind> visible = <LibraryCtlKind>{
      for (final LibraryCtlKind kind in requested ?? LibraryCtlKind.values)
        if (_kindOn(kind)) kind,
    };
    final List<LibraryCtlKind> hidden = <LibraryCtlKind>[
      for (final LibraryCtlKind kind in requested ?? LibraryCtlKind.values)
        if (!visible.contains(kind)) kind,
    ];
    final List<LibraryCtlEntry> all = await _collectEntries(visible);
    final List<LibraryCtlEntry> filtered = filterLibraryCtlEntries(
      all,
      kinds: visible,
      search: call.optString('search'),
    );
    final int? limit = call.optInt('limit');
    final List<LibraryCtlEntry> shown = limit == null || limit <= 0
        ? filtered
        : filtered.take(limit).toList(growable: false);
    return <String, Object?>{
      'total': filtered.length,
      'items': <Object?>[
        for (final LibraryCtlEntry entry in shown) entry.toJson(),
      ],
      if (hidden.isNotEmpty)
        'hiddenKinds': <String>[
          for (final LibraryCtlKind kind in hidden) kind.wireName,
        ],
    };
  }

  /// 把书架 / 视频库 / 游戏库的条目换成 [LibraryCtlEntry]。[kinds] 之外的域不读。
  Future<List<LibraryCtlEntry>> _collectEntries(
    Set<LibraryCtlKind> kinds,
  ) async {
    final List<LibraryCtlEntry> out = <LibraryCtlEntry>[];
    final bool wantsBooks = kinds.any(
      (LibraryCtlKind k) =>
          k == LibraryCtlKind.book ||
          k == LibraryCtlKind.pdf ||
          k == LibraryCtlKind.manga ||
          k == LibraryCtlKind.audiobook,
    );
    if (wantsBooks) out.addAll(await _bookEntries());
    if (kinds.contains(LibraryCtlKind.video)) out.addAll(await _videoEntries());
    if (kinds.contains(LibraryCtlKind.game)) out.addAll(await _gameEntries());
    return out;
  }

  /// 书架同源：`getBooksFromDb`（进度 / 封面 / 改名覆盖）+ 瘦投影 meta（format /
  /// 导入时刻 / 读完标记）+ 字幕书。与书架一致，被字幕书配对的 EPUB 只以有声书出现。
  Future<List<LibraryCtlEntry>> _bookEntries() async =>
      _withoutLocked(await _allBookEntries());

  Future<List<LibraryCtlEntry>> _videoEntries() async =>
      _withoutLocked(await _allVideoEntries());

  Future<List<LibraryCtlEntry>> _gameEntries() async =>
      _withoutLocked(await _allGameEntries());

  /// 上锁（未解锁）的作品不给控制通道 / AI 助手看（[MediaVisibility]，与库页同一个
  /// 过滤入口）：AI 列库、搜库、最近打开都见不到它，也就不会在对话里报出标题。
  Future<List<LibraryCtlEntry>> _withoutLocked(
    List<LibraryCtlEntry> entries,
  ) async {
    final MediaVisibility visibility = await _lookup.visibility();
    if (!visibility.hidesAnything) return entries;
    // 与按键取作品同一条：正文书与配对的字幕书任一上锁都不列。
    final Map<String, String> bookKeyOfSrt = <String, String>{
      if (entries.any(
        (LibraryCtlEntry e) => e.key.store == LibraryCtlStore.srt,
      ))
        for (final SrtBook srt in await SrtBookRepository(_db).listAll())
          srt.uid: srt.bookKey,
    };
    return <LibraryCtlEntry>[
      for (final LibraryCtlEntry e in entries)
        if (!switch (e.key.store) {
          LibraryCtlStore.book => visibility.hidesReading(bookKey: e.key.id),
          LibraryCtlStore.srt => visibility.hidesReading(
            bookKey: bookKeyOfSrt[e.key.id],
            srtUid: e.key.id,
          ),
          LibraryCtlStore.video => visibility.hidesVideo(e.key.id),
          LibraryCtlStore.game => visibility.hidesGame(e.key.id),
        })
          e,
    ];
  }

  Future<List<LibraryCtlEntry>> _allBookEntries() async {
    final List<MediaItem> books = await ReaderFushiSource.instance
        .getBooksFromDb(appModel: _app);
    final Map<String, EpubBookMeta> metas = <String, EpubBookMeta>{
      for (final EpubBookMeta meta in await _db.getEpubBookMetas())
        meta.bookKey: meta,
    };
    final List<SrtBook> srtBooks = await SrtBookRepository(_db).listAll();
    // 与书架同一隐藏规则：有声书配对行只顶替能挂有声书的书（反馈 Ndnxy3mNdG）。
    final Set<String> pairedBookKeys =
        ReaderFushiSource.audiobookShadowedBookKeys(
          srtBooks,
          formatOf: (String key) => BookFormat.tryParse(metas[key]?.format),
        );
    final Map<String, int> percentByBookKey = <String, int>{};
    final List<LibraryCtlEntry> out = <LibraryCtlEntry>[];
    for (final MediaItem item in books) {
      final String? bookKey = ReaderFushiSource.parseBookKey(
        item.mediaIdentifier,
      );
      if (bookKey == null || bookKey.isEmpty) continue;
      final EpubBookMeta? meta = metas[bookKey];
      final int percent = libraryCtlPercent(
        position: item.position,
        duration: item.duration,
      );
      percentByBookKey[bookKey] = percent;
      final LibraryCtlKind kind = LibraryCtlKind.forBookFormat(
        BookFormat.parseOrEpub(meta?.format),
      );
      if (pairedBookKeys.contains(bookKey)) {
        continue;
      }
      out.add(
        LibraryCtlEntry(
          key: LibraryCtlKey(LibraryCtlStore.book, bookKey),
          kind: kind,
          title: displayTitleForBook(item: item, rawTitle: item.title),
          rawTitle: item.title,
          author: item.author,
          percent: percent,
          completed: meta?.completedAt != null,
          importedAt: meta?.importedAt,
        ),
      );
    }
    for (final SrtBook srt in srtBooks) {
      final EpubBookMeta? meta = srt.bookKey.isEmpty
          ? null
          : metas[srt.bookKey];
      out.add(
        LibraryCtlEntry(
          key: LibraryCtlKey(LibraryCtlStore.srt, srt.uid),
          kind: LibraryCtlKind.audiobook,
          title: displayTitleForBook(
            bookKey: srt.bookKey,
            srtUid: srt.uid,
            rawTitle: srt.title,
          ),
          rawTitle: srt.title,
          author: srt.author,
          percent: srt.bookKey.isEmpty ? null : percentByBookKey[srt.bookKey],
          completed: meta?.completedAt != null,
          importedAt: srt.importedAt,
        ),
      );
    }
    out.sort(
      (LibraryCtlEntry a, LibraryCtlEntry b) =>
          (b.importedAt ?? 0).compareTo(a.importedAt ?? 0),
    );
    return out;
  }

  Future<List<LibraryCtlEntry>> _allVideoEntries() async {
    final List<VideoBookRow> rows = await VideoBookRepository(_db).listAll();
    final List<LibraryCtlEntry> out = <LibraryCtlEntry>[
      for (final VideoBookRow row in rows) _videoEntry(row),
    ];
    out.sort(
      (LibraryCtlEntry a, LibraryCtlEntry b) =>
          (b.importedAt ?? 0).compareTo(a.importedAt ?? 0),
    );
    return out;
  }

  LibraryCtlEntry _videoEntry(VideoBookRow row) => LibraryCtlEntry(
    key: LibraryCtlKey(LibraryCtlStore.video, row.bookUid),
    kind: LibraryCtlKind.video,
    title: row.title,
    positionMs: row.lastPositionMs,
    completed: row.completedAt != null,
    importedAt: row.importedAt,
    recentAt: row.lastPlayedAt,
    archived: row.archivedAt != null,
  );

  Future<List<GalgameEntry>> _games() async {
    final GalgameRepository repo = _app.galgameRepo;
    if (!repo.isLoaded) await repo.load();
    return repo.games;
  }

  Future<List<LibraryCtlEntry>> _allGameEntries() async => <LibraryCtlEntry>[
    for (final GalgameEntry game in await _games()) _gameEntry(game),
  ];

  LibraryCtlEntry _gameEntry(GalgameEntry game) => LibraryCtlEntry(
    key: LibraryCtlKey(LibraryCtlStore.game, game.id),
    kind: LibraryCtlKind.game,
    title: game.displayName,
    rawTitle: game.name,
    playSeconds: game.totalPlaySeconds,
    recentAt: game.lastPlayedMs > 0 ? game.lastPlayedMs : null,
  );

  /// 没有 / 上锁（未解锁）= null。
  Future<GalgameEntry?> _findGame(String id) async {
    if ((await _lookup.visibility()).hidesGame(id)) return null;
    for (final GalgameEntry game in await _games()) {
      if (game.id == id) return game;
    }
    return null;
  }

  Future<Object?> getItem(CtlCall call) async {
    final LibraryCtlKey key = _parseKey(call);
    switch (key.store) {
      case LibraryCtlStore.book:
        final EpubBookRow row = await _lookup.requireBook(key.id);
        final BookFormat format = BookFormat.parseOrEpub(row.format);
        final LibraryCtlKind kind = LibraryCtlKind.forBookFormat(format);
        final MediaItem? item = await _lookup.bookItem(key.id);
        final SrtBook? srt = (await AudiobookRepository(
          _db,
        ).resolveReaderBook(key.id))?.srtBook;
        return <String, Object?>{
          'key': key.wire,
          'kind': kind.wireName,
          'title': item == null
              ? row.title
              : displayTitleForBook(item: item, rawTitle: row.title),
          'rawTitle': row.title,
          'bookUid': row.uid,
          if (row.author != null) 'author': row.author,
          'format': format.dbValue,
          if (item != null)
            'percent': libraryCtlPercent(
              position: item.position,
              duration: item.duration,
            ),
          'completed': row.completedAt != null,
          'chapterCount': row.chapterCount,
          'importedAt': row.importedAt,
          if (row.language != null) 'language': row.language,
          'extractDir': rootRegistry.tryResolveNullable(row.extractDir),
          if (row.sourceId != null) 'sourceId': row.sourceId,
          if (srt != null)
            'audiobookKey': '${LibraryCtlStore.srt.prefix}:${srt.uid}',
        };
      case LibraryCtlStore.srt:
        final SrtBook srt = await _lookup.requireSrt(key.id);
        return <String, Object?>{
          'key': key.wire,
          'kind': LibraryCtlKind.audiobook.wireName,
          'title': displayTitleForBook(
            bookKey: srt.bookKey,
            srtUid: srt.uid,
            rawTitle: srt.title,
          ),
          'rawTitle': srt.title,
          if (srt.author != null) 'author': srt.author,
          if (srt.bookKey.isNotEmpty)
            'bookKey': '${LibraryCtlStore.book.prefix}:${srt.bookKey}',
          'srtPath': srt.srtPath,
          if (srt.audioRoot != null) 'audioRoot': srt.audioRoot,
          'audioFiles': srt.audioPaths?.length ?? 0,
          'importedAt': srt.importedAt,
          if (srt.language != null) 'language': srt.language,
          'openable': srt.bookKey.isNotEmpty,
        };
      case LibraryCtlStore.video:
        final VideoBookRow row = await _lookup.requireVideo(key.id);
        return <String, Object?>{
          ..._videoEntry(row).toJson(),
          // 看完时刻（撤销「标记已看 / 未看」原样恢复用）。
          'completedAt': row.completedAt?.millisecondsSinceEpoch,
          'videoPath': ctlVideoLocation(
            rootRegistry.tryResolveNullable(row.videoPath),
            bookUid: row.bookUid,
          ),
          // 本机文本形态；本机解析不了的字幕文件不发（与 videoPath 同一规则）。
          if (row.subtitleSource case final StoredSubtitleSource source)
            if (localSubtitleSourceText(source) case final String text)
              'subtitleSource': ctlVideoLocation(text, bookUid: row.bookUid),
          'currentEpisode': row.currentEpisode,
          'hasPlaylist': row.playlistJson != null,
          // 已归档：原件按用户意愿删了、记录留着（不是缺文件的死条目）。
          if (row.archivedAt != null) 'archivedAt': row.archivedAt,
          if (row.sourceId != null) 'sourceId': row.sourceId,
          if (row.language != null) 'language': row.language,
        };
      case LibraryCtlStore.game:
        final GalgameEntry? game = await _findGame(key.id);
        if (game == null) throw CtlFailure.notFound('游戏库里没有 ${key.wire}');
        return <String, Object?>{
          ..._gameEntry(game).toJson(),
          'exePath': game.exePath,
          'workdir': game.workdir,
          'playStatus': game.playStatus.name,
          if (game.language != null) 'language': game.language,
          'exeExists': File(game.exePath).existsSync(),
        };
    }
  }

  // ── rm ───────────────────────────────────────────────────────────────

  /// 与各库页的单条删除同一方法、同一顺序；删除确认框的三个选项对应 body 的
  /// `everywhere` / `deleteFiles` / `deleteStatistics`（默认全不勾，与确认框一致）。
  Future<Object?> removeItem(CtlCall call) async {
    final LibraryCtlKey key = _parseKey(call);
    if (call.optBool('ifUnread') == true && key.store != LibraryCtlStore.book) {
      throw const CtlFailure.rejected('该条目不能仅凭未读标记移除，必须核对原始导入凭据');
    }
    final DeleteDecision decision = DeleteDecision(
      scope: call.optBool('everywhere') == true
          ? DeleteScope.syncEverywhere
          : DeleteScope.keepLocalOnly,
      deleteLocalFiles: call.optBool('deleteFiles') == true,
      deleteStatistics: call.optBool('deleteStatistics') == true,
    );
    switch (key.store) {
      case LibraryCtlStore.book:
        return _removeBook(
          key,
          decision,
          ifUnread: call.optBool('ifUnread') == true,
          ifImportedAt: call.optInt('ifImportedAt'),
          ifBookUid: call.optString('ifBookUid'),
        );
      case LibraryCtlStore.srt:
        return _removeSrtBook(key, decision);
      case LibraryCtlStore.video:
        return _removeVideo(key, decision);
      case LibraryCtlStore.game:
        return _removeGame(key, decision);
    }
  }

  void _refreshShelf() {
    _context.ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _context.ref.invalidate(srtBooksProvider);
  }

  /// 书架 EPUB / PDF / 漫画卡「删除」（`_confirmDeleteEpub`）。
  Future<Object?> _removeBook(
    LibraryCtlKey key,
    DeleteDecision decision, {
    required bool ifUnread,
    required int? ifImportedAt,
    required String? ifBookUid,
  }) async {
    if (ifUnread &&
        (decision.deleteLocalFiles ||
            decision.deleteStatistics ||
            decision.scope != DeleteScope.keepLocalOnly)) {
      throw const CtlFailure.badRequest('条件撤销仅支持本机移出书架');
    }
    final EpubBookRow row = await _lookup.requireBook(key.id);
    if (ifUnread &&
        ReaderFushiSource.instance.hasBookCustomization(
          appModel: _app,
          bookKey: key.id,
        )) {
      throw const CtlFailure.notFound('书籍名称或封面已自定义');
    }
    if (decision.deleteLocalFiles) {
      // 先停止引用再销毁实体：正在播的就是这本时，句柄不放掉删除必然失败。
      await _app.audiobookHost.audiobookSession.stopIfPlayingAny(<String>[
        key.id,
      ]);
    }
    final DeleteBookResult result = await ReaderFushiSource.instance.deleteBook(
      db: _db,
      bookKey: key.id,
      ifUnread: ifUnread,
      ifImportedAt: ifImportedAt,
      ifBookUid: ifBookUid,
      thumbnailsDirectory: _app.thumbnailsDirectory,
      scope: decision.scope,
      deleteLocalFiles: decision.deleteLocalFiles,
      deleteStatistics: decision.deleteStatistics,
    );
    if (result.superseded) throw const CtlFailure.notFound('书籍已变化');
    if (!result.deleted) {
      throw CtlFailure.conflict('删除失败：${result.failureReason ?? '原因未知'}');
    }
    _refreshShelf();
    return _deletedJson(key, row.title, decision, result.localFiles);
  }

  /// 书架字幕书卡「删除」（`_confirmDeleteSrtBook`）。
  Future<Object?> _removeSrtBook(
    LibraryCtlKey key,
    DeleteDecision decision,
  ) async {
    final SrtBook book = await _lookup.requireSrt(key.id);
    // 纯字幕书（bookKey 空）不提供「同时删除统计数据」：它的统计只能按 title 定位，
    // 会连坐同名 EPUB（确认框同样不摆这个勾选框）。
    if (decision.deleteStatistics &&
        !ReaderFushiSource.srtBookOffersStatisticsDeletion(book)) {
      throw const CtlFailure.rejected('纯字幕书不支持连同统计一起删（会连坐同名书的统计）');
    }
    if (decision.deleteLocalFiles) {
      await _app.audiobookHost.audiobookSession.stopIfPlayingAny(<String>[
        book.uid,
        if (book.bookKey.isNotEmpty) book.bookKey,
      ]);
    }
    // 与书架字幕书卡删除同一个原语，按身份只走一条删除路径（BUG-3101）：配对了 EPUB
    // 的整本删（srt 行随 deleteEpubBook 级联删），纯字幕书删 srt 行。以前这里先
    // deleteBook、再按 uid 删一次 srt 行（行早已不在），而且两边的失败都不看，删不掉
    // 也回报成功（#3722 c37 遗留）；现在与 [_removeBook] 一样回 conflict。
    final DeleteBookResult result = await ReaderFushiSource.instance
        .deleteSrtShelfBook(
          db: _db,
          book: book,
          thumbnailsDirectory: _app.thumbnailsDirectory,
          scope: decision.scope,
          deleteLocalFiles: decision.deleteLocalFiles,
          deleteStatistics: decision.deleteStatistics,
        );
    if (!result.deleted) {
      throw CtlFailure.conflict('删除失败：${result.failureReason ?? '原因未知'}');
    }
    final LocalFileDeleteReport localFiles = result.localFiles;
    _refreshShelf();
    return _deletedJson(key, book.title, decision, localFiles);
  }

  /// 视频页单删（`_confirmDelete` → [deleteVideoBooksWithDecision]）。
  Future<Object?> _removeVideo(
    LibraryCtlKey key,
    DeleteDecision decision,
  ) async {
    final VideoBookRepository repo = VideoBookRepository(_db);
    final VideoBookRow row = await _lookup.requireVideo(key.id);
    final VideoLibraryDeleteResult result;
    try {
      result = await deleteVideoBooksWithDecision(
        repo: repo,
        database: _db,
        pipeline: _app.downloadCenter.videoDownloadPipelineService,
        bookUids: <String>[key.id],
        decision: decision,
      );
    } on StateError catch (e) {
      // 刮削资料清理占着操作闸门（视频页同一处会弹「删除失败」toast）：稍后再试。
      throw CtlFailure.conflict('删除失败：${e.message}');
    }
    if (result.deleted == 0) {
      final String reason = result.failed.isEmpty
          ? '没有删掉任何行'
          : '${result.failed.first.error}';
      throw CtlFailure.conflict('删除失败：$reason');
    }
    return _deletedJson(key, row.title, decision, result.localFiles);
  }

  /// 游戏库「移除」（`_removeGame`）：只从库移除，绝不删磁盘上的游戏文件。
  Future<Object?> _removeGame(
    LibraryCtlKey key,
    DeleteDecision decision,
  ) async {
    if (decision.deleteLocalFiles) {
      throw const CtlFailure.rejected('游戏只从库里移除，不提供删除游戏文件');
    }
    final GalgameEntry? game = await _findGame(key.id);
    if (game == null) throw CtlFailure.notFound('游戏库里没有 ${key.wire}');
    if (decision.deleteStatistics) {
      // 与游戏库页同一纪律：统计删除 best-effort，失败只记日志、不拦移除。
      try {
        await _db.deleteGameStatisticsForId(game.id);
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'Ctl.library.deleteGameStatistics',
          e,
          stack,
        );
      }
    }
    await _app.galgameRepo.remove(game.id);
    return _deletedJson(
      key,
      game.displayName,
      decision,
      const LocalFileDeleteReport(),
    );
  }

  Map<String, Object?> _deletedJson(
    LibraryCtlKey key,
    String title,
    DeleteDecision decision,
    LocalFileDeleteReport localFiles,
  ) => <String, Object?>{
    'deleted': true,
    'key': key.wire,
    'title': title,
    'everywhere': decision.scope == DeleteScope.syncEverywhere,
    if (decision.deleteLocalFiles) 'removedFiles': localFiles.removed.length,
    if (localFiles.failures.isNotEmpty)
      'fileFailures': <String>[
        for (final LocalFileDeleteFailure failure in localFiles.failures)
          failure.toString(),
      ],
  };

  // ── open ─────────────────────────────────────────────────────────────

  /// 与库页点卡同一入口；不等页面关闭就返回（CLI 不该挂到用户关掉阅读器）。
  Future<Object?> openItem(CtlCall call) async {
    // 与其他外部入口排同一个队：两次打开都在等同一页退场时，不会各压一页上去。
    late final Object? opened;
    await ExternalMediaNavigation.instance.navigate(
      () async => opened = await _openItem(call),
    );
    return opened;
  }

  Future<Object?> _openItem(CtlCall call) async {
    final LibraryCtlKey key = _parseKey(call);
    final String? at = call.optString('at');
    final NavigatorState? navigator = _context.navigator;
    if (navigator == null) {
      throw const CtlFailure.conflict('主界面还没就绪');
    }
    switch (key.store) {
      case LibraryCtlStore.book:
        return _openBook(key, key.id, call);
      case LibraryCtlStore.srt:
        final SrtBook srt = await _lookup.requireSrt(key.id);
        if (srt.bookKey.isEmpty) {
          // 与书架 `_openSrtBook` 同一判据：纯字幕书的 EPUB 还没生成，打不开。
          throw const CtlFailure.rejected('这本字幕书还没有生成可阅读的正文');
        }
        return _openBook(key, srt.bookKey, call);
      case LibraryCtlStore.video:
        return _openVideo(key, navigator, at);
      case LibraryCtlStore.game:
        if (at != null) throw const CtlFailure.badRequest('游戏不支持 --at');
        final GalgameEntry? game = await _findGame(key.id);
        if (game == null) throw CtlFailure.notFound('游戏库里没有 ${key.wire}');
        await _context.focusMainWindow();
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(
              builder: (BuildContext _) =>
                  GalgameDetailPage(gameId: game.id, initialTab: 0),
            ),
          ),
        );
        return _openedJson(key, game.displayName, 'game_detail');
    }
  }

  /// 书类打开：EPUB 用 `chapter`（1 起计；`at` 是它的旧写法）+ 可选章内 `progress`
  /// （0–100）；PDF 用 `page`（1 起计）；漫画用 `chapter`（在线作品的第几话，1 起计）
  /// + `page`（1 起计）。漫画不带位置时与书架点卡一致先进作品页。
  Future<Object?> _openBook(
    LibraryCtlKey key,
    String bookKey,
    CtlCall call,
  ) async {
    final MediaItem? item = await _lookup.bookItem(bookKey);
    if (item == null) throw CtlFailure.notFound('书架里没有 ${key.wire}');
    final bool isManga =
        item.mediaSourceIdentifier == MangaFushiSource.kUniqueKey;
    final bool isEpub =
        item.mediaSourceIdentifier == ReaderFushiSource.instance.uniqueKey;
    final LibraryCtlOpenPosition position;
    try {
      position = parseLibraryCtlOpenPosition(
        at: call.optString('at'),
        chapter: call.optInt('chapter'),
        page: call.optInt('page'),
        progress: _optPercent(call, 'progress'),
        format: isManga
            ? BookFormat.manga
            : isEpub
            ? BookFormat.epub
            : BookFormat.pdf,
      );
    } on LibraryCtlPositionError catch (e) {
      throw CtlFailure.badRequest(e.message);
    }
    await _context.focusMainWindow();
    final String title = displayTitleForBook(item: item, rawTitle: item.title);
    if (isManga) {
      return _openManga(key, bookKey, item, title, position);
    }
    Bookmark? jump;
    if (position.sectionIndex != null) {
      // 与在线小说详情页「从某章开读」/ 收藏夹跳回同一做法：书签交给阅读器。PDF 的
      // 书签 sectionIndex 就是 0 起计页码。
      jump = Bookmark(
        sectionIndex: position.sectionIndex!,
        normCharOffset: position.normCharOffset,
        label: '',
        createdAt: DateTime.now(),
      );
    }
    final MediaSource source = item.getMediaSource(appModel: _app);
    await _closeActiveMedia();
    unawaited(
      _app.openMedia(
        ref: _context.ref,
        mediaSource: source,
        item: item,
        waitUntilClosed: false,
        initialBookmarkJump: jump,
      ),
    );
    return _openedJson(key, title, 'reader');
  }

  double? _optPercent(CtlCall call, String name) {
    final Object? raw = call.body[name] ?? call.query[name];
    if (raw == null) return null;
    final double? value = raw is num ? raw.toDouble() : double.tryParse('$raw');
    if (value == null) throw CtlFailure.badRequest('$name 必须是数字');
    return value;
  }

  /// 漫画：没给位置 → 作品页（书架点卡）；给了 → 作品页「开某一话」同一条
  /// `openMedia(launchPageBuilder:)` 路径，把话下标 / 起始页交给阅读器。
  Future<Object?> _openManga(
    LibraryCtlKey key,
    String bookKey,
    MediaItem item,
    String title,
    LibraryCtlOpenPosition position,
  ) async {
    if (position.chapterIndex == null && position.pageIndex == null) {
      unawaited(
        _context.navigator!.push(
          MaterialPageRoute<void>(
            builder: (BuildContext _) => MangaSeriesPage(
              target: ShelfMangaSeriesTarget(bookKey, item: item),
            ),
          ),
        ),
      );
      return _openedJson(key, title, 'manga_series');
    }
    final int? chapterIndex = position.chapterIndex;
    if (chapterIndex != null) {
      final EpubBookRow? row = await _lookup.book(bookKey);
      final OnlineMangaLibraryEntry? entry = row == null
          ? null
          : OnlineMangaLibraryEntry.tryParse(row.sourceMetadata);
      if (entry == null) {
        throw const CtlFailure.badRequest('本地漫画卷没有「话」，只用 --page');
      }
      if (chapterIndex >= entry.chapters.length) {
        throw CtlFailure.badRequest(
          '这部漫画只有 ${entry.chapters.length} 话，收到第 ${chapterIndex + 1} 话',
        );
      }
    }
    await _closeActiveMedia();
    unawaited(
      _app.openMedia(
        ref: _context.ref,
        mediaSource: MangaFushiSource.instance,
        item: item,
        waitUntilClosed: false,
        launchPageBuilder: () =>
            MangaFushiSource.instance.buildChapterLaunchPage(
              item: item,
              chapterIndex: chapterIndex,
              initialPage: position.pageIndex,
            ),
      ),
    );
    return _openedJson(key, title, 'manga_reader');
  }

  Future<Object?> _openVideo(
    LibraryCtlKey key,
    NavigatorState navigator,
    String? at,
  ) async {
    final VideoBookRepository repo = VideoBookRepository(_db);
    final VideoBookRow row = await _lookup.requireVideo(key.id);
    int? startMs;
    if (at != null) {
      startMs = parseCtlTimestampMs(at);
      if (startMs == null) {
        throw CtlFailure.badRequest('--at 对视频是时间点（秒 / m:ss / h:mm:ss），收到「$at」');
      }
    }
    // 与统计页打开视频同一口径：属于合集就作为合集一集打开（剧集面板 / 连播）。
    final Map<String, int> primary = await _db.getPrimaryCollectionIdByEntry();
    final int? collectionId =
        primary[MediaKind.video.compositeKey(row.bookUid)];
    await _context.focusMainWindow();
    await _closeActiveMedia();
    if (!navigator.mounted) throw const CtlFailure.conflict('主界面还没就绪');
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => VideoFushiPage.neutralized(
            bookUid: row.bookUid,
            repo: repo,
            playlistCollectionId: collectionId,
            initialCueStartMs: startMs,
            unattended: true,
          ),
        ),
      ),
    );
    return _openedJson(key, row.title, 'video_player');
  }

  /// 开新的媒体页之前先让正开着的那页走完自己的收尾并退场，与手机遥控点播、外部链接、
  /// 桌面小组件同一个口子。直接往上压会留下一摞还活着的播放页：返回要逐层退，退出 app
  /// 时每一页都再写一次进度。
  Future<void> _closeActiveMedia() async {
    if (await ExternalMediaNavigation.instance.closeActive()) return;
    throw const CtlFailure.conflict('正在放的页面关不掉（上面可能开着弹窗），先关掉它再打开');
  }

  Map<String, Object?> _openedJson(
    LibraryCtlKey key,
    String title,
    String page,
  ) => <String, Object?>{
    'opened': true,
    'key': key.wire,
    'title': title,
    'page': page,
  };

  // ── import ───────────────────────────────────────────────────────────

  /// `/import` 的参数核对（不碰文件系统）。
  CtlCall checkImportArgs(CtlCall call) {
    final List<String> paths = call.stringList('paths');
    if (paths.isEmpty) throw const CtlFailure.badRequest('paths 缺失');
    for (final String path in paths) {
      // Windows 上 `\foo` 只有根、没有盘符，不算绝对路径。
      if (!p.isAbsolute(path) || p.isRootRelative(path)) {
        throw CtlFailure.badRequest('路径必须是绝对路径：$path');
      }
    }
    final String? kindRaw = call.optString('kind');
    final LibraryCtlKind? kind = kindRaw == null
        ? null
        : LibraryCtlKind.tryParse(kindRaw);
    if (kindRaw != null && kind == null) {
      throw CtlFailure.badRequest('kind「$kindRaw」不认识');
    }
    if (kind == LibraryCtlKind.pdf) {
      throw const CtlFailure.badRequest(
        'PDF 不用指定 --kind（自动识别）；要导成漫画用 --kind manga',
      );
    }
    if (call.fromModel) {
      // 登记成游戏 = 决定之后「启动」运行哪个程序：与 `game.edit` 的 exePath
      // （OpParamRole.execTarget）同一条取值门，整批一起判。
      for (final String path in paths) {
        if (!libraryImportRegistersGame(path, kind)) continue;
        final CtlFailure? refused = networkShareNotForModel(path);
        if (refused != null) throw refused;
      }
    }
    return call;
  }

  Future<Object?> importPaths(CtlCall call) async {
    final List<String> paths = call.stringList('paths');
    final String? kindRaw = call.optString('kind');
    final LibraryCtlKind? kind = kindRaw == null
        ? null
        : LibraryCtlKind.tryParse(kindRaw);
    final String duplicate = call.optString('duplicate') ?? 'skip';
    if (duplicate != 'skip' && duplicate != 'suffix') {
      throw const CtlFailure.badRequest('duplicate 只能是 skip 或 suffix');
    }
    final List<Map<String, Object?>> createdJobs = <Map<String, Object?>>[];
    final LibraryCtlImporter importer = LibraryCtlImporter(
      db: _db,
      galgameRepo: _app.galgameRepo,
      isKindEnabled: _kindOn,
      keepDuplicates: duplicate == 'suffix',
      ingestVideoFile: _context.ingestExternalVideo,
      folderTranscribeAudiobook: _app.folderImportTranscribePort,
      // 只有音频的有声书：本机能转录就排进「转录后入库」队列（发现页同一个）。
      enqueueTranscription: isAsrSupported
          ? ({
              required List<String> audioPaths,
              String? contentPath,
              required String title,
            }) async => (await _app.audiobookTranscribeImportQueue.enqueue(
              audioPaths: audioPaths,
              contentPath: contentPath,
              title: title,
              onCreated: (job) => createdJobs.add(<String, Object?>{
                'id': job.id,
                'createdAt': job.createdAt,
                'updatedAt': job.updatedAt,
              }),
            )).id
          : null,
    );
    final List<LibraryCtlImportResult> results = await importer.importAll(
      paths,
      kind: kind,
    );
    _refreshShelf();
    final int failed = results
        .where((LibraryCtlImportResult r) => r.status.isFailure)
        .length;
    return ctlBatchOutcome(
      <String, Object?>{
        if (createdJobs.isNotEmpty) 'createdJobs': createdJobs,
        'results': <Object?>[
          for (final LibraryCtlImportResult result in results) result.toJson(),
        ],
      },
      done: results.length - failed,
      failed: failed,
    );
  }

  // ── history ──────────────────────────────────────────────────────────

  /// 最近打开流：书侧读 `media_open_history`（[AppModel.openMedia] 记账的那张表），
  /// 视频侧读 `VideoBooks.lastPlayedAt`，游戏读 `lastPlayedMs`，合并倒序。
  Future<Object?> history(CtlCall call) async {
    final int limit = call.optInt('limit') ?? kLibraryCtlHistoryDefaultLimit;
    final List<LibraryCtlEntry> candidates = <LibraryCtlEntry>[];
    final bool booksVisible =
        _kindOn(LibraryCtlKind.book) || _kindOn(LibraryCtlKind.manga);
    if (booksVisible) {
      final List<LibraryCtlEntry> books = await _bookEntries();
      final Map<String, LibraryCtlEntry> byIdentity = <String, LibraryCtlEntry>{
        for (final LibraryCtlEntry entry in books)
          if (entry.key.store == LibraryCtlStore.book)
            ReaderFushiSource.mediaIdentifierFor(entry.key.id): entry
          else
            ReaderFushiSource.mediaIdentifierForSrtUid(entry.key.id): entry,
      };
      // 配对有声书在书架上只以字幕书出现，但打开时记账的是 EPUB 身份。
      for (final SrtBook srt in await SrtBookRepository(_db).listAll()) {
        if (srt.bookKey.isEmpty) continue;
        final LibraryCtlEntry? entry =
            byIdentity[ReaderFushiSource.mediaIdentifierForSrtUid(srt.uid)];
        if (entry != null) {
          byIdentity[ReaderFushiSource.mediaIdentifierFor(srt.bookKey)] = entry;
        }
      }
      for (final MediaOpenHistoryRow row
          in await _db.getAllMediaOpenHistory()) {
        final LibraryCtlEntry? entry = byIdentity[row.mediaId];
        if (entry == null || !_kindOn(entry.kind)) continue;
        candidates.add(entry.withRecentAt(row.openedAt));
      }
    }
    if (_kindOn(LibraryCtlKind.video)) {
      candidates.addAll(await _videoEntries());
    }
    if (_kindOn(LibraryCtlKind.game)) {
      candidates.addAll(await _gameEntries());
    }
    final List<LibraryCtlEntry> merged = mergeLibraryCtlHistory(
      candidates,
      limit: limit,
    );
    return <String, Object?>{
      'items': <Object?>[
        for (final LibraryCtlEntry entry in merged) entry.toJson(),
      ],
    };
  }

  // ── sources / scan ───────────────────────────────────────────────────

  /// 来源库种类（`MediaSources.mediaKind`）→ 可见性模块。ctl 不收的种类（音乐 / 游戏，
  /// 见 [libraryCtlKindOfSource]）与未知串不列出。
  bool _sourceKindVisible(String mediaKind) {
    final SourceLibraryKind? kind = SourceLibraryKind.tryParse(mediaKind);
    final LibraryCtlKind? ctl = kind == null
        ? null
        : libraryCtlKindOfSource(kind);
    return ctl != null && _kindOn(ctl);
  }

  Future<List<MediaSourceRow>> _sources(CtlCall call) async {
    final String? kind = call.optString('kind');
    if (kind != null && !kCtlSourceKindWireNames.contains(kind)) {
      throw CtlFailure.badRequest(
        '来源种类只能是 ${kCtlSourceKindWireNames.join(' / ')}，收到「$kind」',
      );
    }
    final List<MediaSourceRow> rows = kind == null
        ? await _db.getAllMediaSources()
        : await _db.getMediaSourcesByKind(kind);
    return rows
        .where((MediaSourceRow r) => _sourceKindVisible(r.mediaKind))
        .toList(growable: false);
  }

  /// `mediaCount` 是列的原值 = **上次扫描新增**的条目数（重扫一个早已全部入库的
  /// 来源后是 0），不是这个来源有多少东西；后者是 `totalCount`（与来源页显示的
  /// 累计数同一条查询）。
  Future<Map<String, Object?>> _sourceJson(MediaSourceRow row) async =>
      <String, Object?>{
        'id': row.id,
        'label': row.label,
        'kind': row.mediaKind,
        'transport': row.transport,
        'path': row.rootPath,
        'mediaCount': row.mediaCount,
        // 只列 [_sourceKindVisible] 放行的来源（[kCtlSourceKinds]），种类必然解析得出。
        'totalCount': await _db.countMediaBySourceId(
          row.id,
          SourceLibraryKind.tryParse(row.mediaKind)!,
        ),
        if (row.lastScannedAt != null)
          'lastScannedAt': row.lastScannedAt!.millisecondsSinceEpoch,
        if (row.lastScanError != null) 'lastScanError': row.lastScanError,
      };

  Future<Object?> listSources(CtlCall call) async => <String, Object?>{
    'sources': <Object?>[
      for (final MediaSourceRow row in await _sources(call))
        await _sourceJson(row),
    ],
  };

  /// 来源页「重新扫描」同一方法：逐个来源 [SourceLibraryScanner.scan]（它自己吞
  /// 异常并写回 lastScanError）。视频来源扫完**不会**自动刮削——那条编排挂在首页
  /// 的刮削任务控制器上，控制通道拿不到。
  Future<Object?> scan(CtlCall call) async {
    final int? sourceId = call.optInt('source');
    List<MediaSourceRow> targets = await _sources(call);
    if (sourceId != null) {
      targets = targets
          .where((MediaSourceRow r) => r.id == sourceId)
          .toList(growable: false);
      if (targets.isEmpty) {
        throw CtlFailure.notFound('没有 id=$sourceId 的来源（或其模块已关闭）');
      }
    }
    final List<Map<String, Object?>> results = <Map<String, Object?>>[];
    for (final MediaSourceRow row in targets) {
      final SourceScanSummary summary = await SourceLibraryScanner(
        _db,
        transcribeAudiobook: _app.folderImportTranscribePort,
      ).scan(row);
      results.add(<String, Object?>{
        'id': row.id,
        'label': row.label,
        'kind': row.mediaKind,
        'path': row.rootPath,
        'ok': summary.succeeded,
        'discovered': summary.discoveredPaths.length,
        'imported': summary.importedMediaCount,
        if (summary.createdVideoUids.isNotEmpty)
          'createdVideos': summary.createdVideoUids.length,
        if (summary.error != null) 'error': summary.error,
        // 扫描没开始的类型化原因（`error` 是随界面语言变的文案，程序认这个）。
        if (summary.blocked != null) 'blocked': summary.blocked!.wireValue,
      });
    }
    _refreshShelf();
    final int failed = results
        .where((Map<String, Object?> r) => r['ok'] == false)
        .length;
    return ctlBatchOutcome(
      <String, Object?>{'results': results},
      done: results.length - failed,
      failed: failed,
    );
  }
}

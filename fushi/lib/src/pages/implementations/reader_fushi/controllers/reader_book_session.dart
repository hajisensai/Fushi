import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_audio/fushi_audio.dart' show ReaderProgressSession;
import 'package:fushi_core/fushi_core.dart' show BookFormat, FushiDatabase;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';
import 'package:fushi_engine/epub/opened_epub_book.dart';

import 'package:fushi/src/epub/epub_spread_map.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/media/kavita/kavita_epub_sync.dart';
import 'package:fushi/src/media/kavita/kavita_open_books.dart';
import 'package:fushi/src/media/novel/online_book/online_novel_chapter_loader.dart';
import 'package:fushi/src/media/novel/online_book/reader_missing_images_wiring.dart';
import 'package:fushi/src/media/sources/book_cover_file_resolver.dart';
import 'package:fushi/src/models/content_font_chain.dart'
    show resolveContentLanguage;
import 'package:fushi/src/reader/reader_collection_volumes.dart';

/// 小说阅读器「开书会话」子域（G6 从阅读器 State 拆出）：这一次打开的这本书本身。
///
/// 页面只做编排（定位书行、弹 toast、并行起跑各路后台装载、把结果交给 WebView），
/// 「这本书现在是什么样」的状态全在这里，页面不再持有任何镜像字段：
///
/// - **书与解压根**（[root] / [extractDir] / [opened] / [book] / [uid]）：定位到书目录
///   时 [beginBook] 换根换 uid，解析完 [adoptOpened]。
/// - **在线小说取章 / 缺图补取**（[onlineChapterLoader] / [missingImages]）与**取章后的
///   字数换表账**（[charCountAdoption] / [charCountsCurrent]，BUG-4807）：[beginBook]
///   一并作废上一本的，开书时 [adoptOnline] 装上这一本的。
/// - **进度仓写口**（[progress]）与 **Kavita 同步会话**（[kavitaSync]，含「正开在阅读器
///   里」的登记 [markKavitaOpen] / [releaseKavita] 配对）。
/// - **同合集卷**（[volumeContext] / [volumeBooks]，BUG-2521）。
/// - **配对字幕书封面**（[adoptPairedSrtCover] / [coverFilePath]，BUG-5045）。
/// - **双页拼合表**（[spreadMap] / [edgeMatchResults]）。
/// - **内容语言**（[contentLanguage]，BUG-2471：全局默认改了经 [refreshContentLanguage]
///   重解析）。
/// - **目录缓存**（[flatToc] 的压平目录、[tocAnchorCharOffsetFor] 的锚点偏移），只对
///   当前这本书有效。
///
/// 三种 view mode（paginated / continuous / vn）共用这一套，没有 mode 分支。
class ReaderBookSession {
  ReaderBookSession({required this.bookKey, required FushiDatabase database})
    : volumeBooks = ReaderVolumeBookCache(database);

  /// 本页打开的书键（[KavitaOpenBooks] 登记用）。
  final String bookKey;

  // ── 书与解压根 ───────────────────────────────────────────────────────

  EpubExtractRoot? _root;
  String? _uid;
  BookFormat? _format;
  OpenedEpubBook? _opened;

  /// 解压根：书内 href → 盘上路径的唯一越界解析（[EpubExtractRoot.resolve]）。开书
  /// 定位到书目录就设上（早于解析完成，取章加载器 / 资源服务用），解析完与 [opened]
  /// 的 root 是同一个对象。
  EpubExtractRoot? get root => _root;
  String? get extractDir => _root?.directory;

  /// v82：本书子表键（= EpubBooks.uid，开书定位时一次解析存下，写库不再逐次
  /// resolve）。null = 书行缺失或旧行无 uid——reader_positions / revealed_images
  /// 的读写跳过，**不**拿 bookKey 兜底写入（epub 域 uid 缺失即 no-op，与
  /// resolveEpubBookUid 的契约一致）。
  String? get uid => _uid;

  /// 本书格式（开书定位时从书行读出；书行缺失为 null）。「有声书工作室」入口按它判
  /// （`audiobookStudioAvailable`，工作室只认 EPUB 正文，BUG-5827）。
  BookFormat? get format => _format;

  /// 本书在 `epub_books` 里有行（开书定位时书行存在 ⇔ [format] 非空）。独立字幕书没有
  /// 书行，身份要按字幕书 uid 判（Discord 动态的隐私闸）。
  bool get hasBookRow => _format != null;

  /// 打开的书（[OpenedEpubBook.open]：解析 / 回退 / 路径解析 / 字数口径都在它上面）。
  OpenedEpubBook? get opened => _opened;
  EpubBook? get book => _opened?.book;

  /// 章 → 盘上路径。路径归一化 + 越界判断不便宜，而有声书逐句换算坐标时每句都要
  /// 问一次所在章的路径（BUG-6295），故每章只解析一次；换解压根（[beginBook]）作废。
  final Map<EpubChapter, EpubResolvedPath?> _chapterFilePaths =
      Map<EpubChapter, EpubResolvedPath?>.identity();

  /// 第 [index] 章 XHTML 的盘上路径；书没开好 / 章号越界 / 路径逃出解压根为 null。
  EpubResolvedPath? chapterFilePath(int index) {
    final EpubBook? book = this.book;
    final EpubExtractRoot? root = _root;
    if (book == null || root == null) return null;
    if (index < 0 || index >= book.chapters.length) return null;
    final EpubChapter chapter = book.chapters[index];
    return _chapterFilePaths.putIfAbsent(
      chapter,
      () => root.resolve(normalizeHref(chapter.href)),
    );
  }

  /// 定位到书目录：换解压根与 uid（空 uid 视同缺失），并作废上一本的在线取章 /
  /// 缺图补取 / 字数口径与换表账（换书前的都不再有效）。
  void beginBook({
    required EpubExtractRoot root,
    required String? uid,
    required BookFormat? format,
  }) {
    _root = root;
    _chapterFilePaths.clear();
    _uid = (uid == null || uid.isEmpty) ? null : uid;
    _format = format;
    _onlineChapterLoader?.dispose();
    _onlineChapterLoader = null;
    _missingImages?.dispose();
    _missingImages = null;
    _charCountsCurrent = false;
    charCountAdoption.clear();
  }

  /// 解析完成。
  void adoptOpened(OpenedEpubBook opened) => _opened = opened;

  // ── 在线小说取章 / 缺图 / 字数换表 ──────────────────────────────────────

  OnlineNovelChapterLoader? _onlineChapterLoader;
  ReaderMissingImagesWiring? _missingImages;
  bool _charCountsCurrent = false;

  /// 在线小说书（LNReader 在线阅读）/ 网页小说书（追更）的按需取章；普通书为
  /// null。拦截层读章节文件前经它把占位页换成正文。
  OnlineNovelChapterLoader? get onlineChapterLoader => _onlineChapterLoader;

  /// 网文书的缺图提示与补取（[ReaderMissingImagesWiring]）：在线书 / 网页小说书由
  /// 取章加载器补取，没有加载器的书（LNReader 下载成的 EPUB）按章节里的缺图占位补取。
  ReaderMissingImagesWiring? get missingImages => _missingImages;

  /// 装上这一本的取章加载器；缺图补取要读加载器，故由 [missingImagesFor] 在加载器
  /// 装好之后建（返回 null = 本书没有缺图补取）。须在 [beginBook] 之后调。
  void adoptOnline({
    required OnlineNovelChapterLoader? chapterLoader,
    required ReaderMissingImagesWiring? Function(
      OnlineNovelChapterLoader? chapterLoader,
    )
    missingImagesFor,
  }) {
    _onlineChapterLoader = chapterLoader;
    _missingImages = missingImagesFor(chapterLoader);
  }

  /// 在线书取章后新字数的换表时机（见 [OnlineChapterCharCountAdoption]）。
  final OnlineChapterCharCountAdoption charCountAdoption =
      OnlineChapterCharCountAdoption();

  /// 页面的每章字数整表已是当前口径（[kChapterCharCountCaliber]）、并已注入
  /// [EpubBook.setChapterCharCountHints]。在线书取章后换单章字数时据此决定要不要
  /// 重注入提示（提示只接受当前口径）。
  bool get charCountsCurrent => _charCountsCurrent;

  /// 当前口径的整表已注入提示（开书命中当前口径 / 后台重算落定）。
  void markCharCountsCurrent() => _charCountsCurrent = true;

  // ── 进度仓 / Kavita ─────────────────────────────────────────────────

  ReaderProgressSession? _progress;
  KavitaEpubSyncSession? _kavitaSync;
  bool _kavitaOpenMarked = false;

  /// 本书在进度仓里的写口（开书读到存档后开，基线 = 那一行）。位置只经它落库；别的
  /// 写者（互联 / 云同步 / Kavita）落进来时按同一条裁决决定要不要跟过去。
  ReaderProgressSession? get progress => _progress;

  /// 换进度会话：旧会话关掉（不等），[next] 为 null = uid 缺失，位置读写跳过。
  void replaceProgress(ReaderProgressSession? next) {
    unawaited(_progress?.close());
    _progress = next;
  }

  /// Kavita 绑定书的进度同步会话（打开时拉取 + 阅读中推送）；非 Kavita 书恒 null。
  /// 逻辑全在 `media/kavita/kavita_epub_sync.dart`。
  KavitaEpubSyncSession? get kavitaSync => _kavitaSync;

  /// 登记「这本书正开在阅读器里」：后台进度对账跳过它，系列页关书后等它的最后一次
  /// 推送（[releaseKavita] 配对释放）。重复调用只登记一次。
  void markKavitaOpen() {
    if (_kavitaOpenMarked) return;
    _kavitaOpenMarked = true;
    KavitaOpenBooks.opened(bookKey);
  }

  void adoptKavitaSync(KavitaEpubSyncSession? session) => _kavitaSync = session;

  /// 关书：先把防抖里还没落库的最后一章 [lastSection] 补报（纯内存，零 DB IO），
  /// 再限时 flush 待推进度并释放登记（不阻塞、内部吞错）。flush 的 future 交给
  /// [KavitaOpenBooks]，系列页据此等最后一次推送落地再重取进度。
  void releaseKavita({int? lastSection}) {
    if (lastSection != null) _kavitaSync?.onPositionSaved(lastSection);
    final Future<void>? flush = _kavitaSync?.close();
    _kavitaSync = null;
    if (_kavitaOpenMarked) {
      _kavitaOpenMarked = false;
      KavitaOpenBooks.closed(bookKey, flush: flush);
    } else if (flush != null) {
      unawaited(flush);
    }
  }

  // ── 同合集卷 ─────────────────────────────────────────────────────────

  ReaderVolumeContext? _volumeContext;

  /// 同合集卷上下文（BUG-2521）：开书后一次装载；null = 不在多卷合集里。
  ReaderVolumeContext? get volumeContext => _volumeContext;

  /// 兄弟卷打开结果缓存（[OpenedEpubBook.open]、按卷一次）；当前书 seed 进去。
  final ReaderVolumeBookCache volumeBooks;

  /// 装上卷上下文，并把已解析的当前书 [opened] seed 进缓存（当前卷不重复解析）。
  void adoptVolumeContext(ReaderVolumeContext context, OpenedEpubBook opened) {
    volumeBooks.seed(context.current, opened);
    _volumeContext = context;
  }

  // ── 封面 ─────────────────────────────────────────────────────────────

  String? _pairedSrtCoverPath;

  /// 配对 `srt_books.cover_path`（BUG-5045）：字幕 + 音频导入的书的封面只在这一列。
  /// 返回是否变了（变了页面重建）。
  bool adoptPairedSrtCover(String? cover) {
    if (cover == _pairedSrtCoverPath) return false;
    _pairedSrtCoverPath = cover;
    return true;
  }

  /// 阅读器里这本书的封面文件：制卡、迷你播放条、歌词页、快捷设置、TTS 通知与伴屏
  /// 共用，与书架字幕书 / 有声书卡同序（[resolveReaderBookCoverFilePath]）。
  String? get coverFilePath => resolveReaderBookCoverFilePath(
    pairedSrtCoverPath: _pairedSrtCoverPath,
    extractDir: extractDir,
    coverHref: book?.coverHref,
  );

  // ── 双页拼合 ─────────────────────────────────────────────────────────

  EpubSpreadMap? _spreadMap;
  Map<int, bool>? _edgeMatchResults;

  /// 双页拼合表；书没开好时 null（开好后整本书生命周期非 null）。
  EpubSpreadMap? get spreadMap => _spreadMap;

  /// 自动拼合模式的边缘匹配结果（缓存读到 / 分析算出）；null = 还没有。
  Map<int, bool>? get edgeMatchResults => _edgeMatchResults;

  void adoptEdgeMatchResults(Map<int, bool>? results) =>
      _edgeMatchResults = results;

  /// 按当前排版设置重建拼合表（书没开好时什么都不做）。
  void rebuildSpreadMap({
    required String spreadMode,
    required String spreadDirection,
    required bool mergeImagePages,
  }) {
    final EpubBook? current = book;
    if (current == null) return;
    _spreadMap = EpubSpreadMap.build(
      book: current,
      spreadMode: spreadMode,
      spreadDirection: spreadDirection,
      edgeMatchResults: _edgeMatchResults,
      mergeImagePages: mergeImagePages,
    );
  }

  // ── 内容语言 ─────────────────────────────────────────────────────────

  String? _contentLanguage;
  String? _explicitContentLanguage;

  /// 本书的内容语言（BCP-47）：本书自带 / 手动指定的 > 全局默认内容语言。null =
  /// 未知，正文字体退回浏览器默认（不猜，见 content_font_chain.dart）。
  String? get contentLanguage => _contentLanguage;

  /// 换本书自带的正文语言 [explicit]（EPUB `dc:language` / SRT 书卡上手动指定）并
  /// 重解析。返回解析结果是否变了。
  bool setExplicitContentLanguage(
    String? explicit, {
    required String? globalDefault,
  }) {
    _explicitContentLanguage = explicit;
    return refreshContentLanguage(globalDefault: globalDefault);
  }

  /// 全局默认内容语言可能变了（BUG-2471：改默认语言实时生效）：按本书自带语言重解析。
  /// 返回解析结果是否变了。
  bool refreshContentLanguage({required String? globalDefault}) {
    final String? resolved = resolveContentLanguage(
      explicit: _explicitContentLanguage,
      globalDefault: globalDefault,
    );
    if (resolved == _contentLanguage) return false;
    _contentLanguage = resolved;
    return true;
  }

  // ── 目录缓存 ─────────────────────────────────────────────────────────

  List<TtuTocEntry>? _flatToc;
  EpubBook? _flatTocBook;
  Map<String, int>? _tocAnchorCharOffsets;
  EpubBook? _tocAnchorOffsetsBook;

  /// 压平后的目录，按书缓存：顶栏章名逐帧要查，压平却要走整棵 TOC 树。它只依赖书
  /// 自身的只读数据（与锚点偏移），换书或 [invalidateFlatToc] 才重算；书没开好时空表。
  List<TtuTocEntry> flatToc(List<TtuTocEntry> Function(EpubBook book) flatten) {
    final EpubBook? current = book;
    if (current == null) return const <TtuTocEntry>[];
    final List<TtuTocEntry>? cached = _flatToc;
    if (cached != null && identical(_flatTocBook, current)) return cached;
    final List<TtuTocEntry> built = flatten(current);
    _flatToc = built;
    _flatTocBook = current;
    return built;
  }

  /// 作废压平目录（书长了新章 / 锚点偏移落定）。
  void invalidateFlatToc() => _flatToc = null;

  /// 后台算好的目录锚点章内偏移落定：只在 [forBook] 仍是当前书时采用并作废压平
  /// 目录。返回是否采用了（采用了页面重建）。
  bool adoptTocAnchorOffsets(EpubBook forBook, Map<String, int> offsets) {
    if (!identical(book, forBook)) return false;
    _tocAnchorCharOffsets = offsets;
    _tocAnchorOffsetsBook = forBook;
    _flatToc = null;
    return true;
  }

  /// 目录锚点 `fragment` 在章 [chapter] 内的字符偏移；没算好 / 不是这本书 / 锚点
  /// 找不到时 null。
  int? tocAnchorCharOffsetFor(int chapter, String fragment) {
    if (!identical(_tocAnchorOffsetsBook, book)) return null;
    return _tocAnchorCharOffsets?[tocAnchorKey(chapter, fragment)];
  }

  // ── 生命周期 ─────────────────────────────────────────────────────────

  /// 关页：进度会话关掉（不等）；排队中还没开始的取章 / 后台预取不再发起（在取的
  /// 那一章照常写盘）。Kavita 另经 [releaseKavita] 释放（要先补报最后一章）。
  void dispose() {
    unawaited(_progress?.close());
    _onlineChapterLoader?.dispose();
    _missingImages?.dispose();
  }
}

/// 在线小说书按需取回一章正文之后的每章字数表：把 [counts] 里第 [index] 章换成
/// 正文的 [characters]。不用换（字数未知 / 章号越界 / 数值没变）返回 null，调用方
/// 据此不重置统计坐标系。
///
/// BUG-4807：开书时读到的是占位页的字数，取章后新字数只写了库；内存里不换的
/// 话，章内偏移被夹在占位文案长度以内，整章只入账那几个字，进度也按占位页算。
@visibleForTesting
List<int>? charCountsWithLoadedOnlineChapter(
  List<int> counts,
  int index,
  int? characters,
) {
  if (characters == null || characters < 0) return null;
  if (index < 0 || index >= counts.length) return null;
  if (counts[index] == characters) return null;
  return List<int>.of(counts, growable: false)..[index] = characters;
}

/// 在线小说书取章后「什么时候把新字数换进内存」的账（BUG-4807）。
///
/// 换表会平移这一章之后所有章的全书绝对偏移，必须伴随阅读账本 reset；而 reset
/// 只能发生在当前单元已结算（`leave()` 之后）的时刻，否则会话内的并集被清掉，
/// 往回滚再往前读会重复入账、误滚后滚回的撤回也失效。所以按「取回的是不是这次
/// 导航的目标章」分两路：
///  * 是：导航发起时上一页已结算，立刻换（[chapterLoaded] 返回新表）。
///  * 不是（连续模式章节无缝衔接在阅读中途经 `fetch` 挂前后邻章）：先记着，等
///    下一次整章导航 / 无缝换章结算完当前单元后由 [takeDeferred] 一并换。
///
/// 另记下本会话已经换上的章：后台整本重算读到的可能还是占位页，落定时用
/// [overlay] 把这些章盖回正文字数，不让整表覆盖把症状带回来。
@visibleForTesting
class OnlineChapterCharCountAdoption {
  final Map<int, int> _adopted = <int, int>{};
  final Map<int, int> _deferred = <int, int>{};

  /// 有没有记着还没换的章。
  bool get hasDeferred => _deferred.isNotEmpty;

  /// 一章刚换成正文。返回要立刻换上的新表；不用换（字数未知 / 越界 / 没变）或
  /// 已记下等 [takeDeferred] 时返回 null。
  List<int>? chapterLoaded(
    List<int> counts,
    OnlineNovelChapterLoaded loaded, {
    required bool isNavigationTarget,
  }) {
    final int? characters = loaded.characters;
    if (characters == null || characters < 0) return null;
    if (!isNavigationTarget) {
      _deferred[loaded.index] = characters;
      return null;
    }
    _deferred.remove(loaded.index);
    _adopted[loaded.index] = characters;
    return charCountsWithLoadedOnlineChapter(counts, loaded.index, characters);
  }

  /// 当前单元已结算：把记着的章一次换上。没有要换的返回 null。
  List<int>? takeDeferred(List<int> counts) {
    List<int>? next;
    for (final MapEntry<int, int> entry in _deferred.entries) {
      _adopted[entry.key] = entry.value;
      next =
          charCountsWithLoadedOnlineChapter(
            next ?? counts,
            entry.key,
            entry.value,
          ) ??
          next;
    }
    _deferred.clear();
    return next;
  }

  /// 整本重算的结果 [recomputed] 里，把已知是正文的章盖回正文字数。
  /// [includeDeferred] = false 给内存用（记着没换的章留到 [takeDeferred]，那一刻
  /// 才能 reset）；true 给写回书行用（书行里这些章早已是正文字数，不能被重算读到
  /// 的占位页字数盖回去）。
  List<int> overlay(List<int> recomputed, {required bool includeDeferred}) {
    final List<int> result = List<int>.of(recomputed, growable: false);
    void put(int index, int characters) {
      if (index >= 0 && index < result.length) result[index] = characters;
    }

    _adopted.forEach(put);
    if (includeDeferred) _deferred.forEach(put);
    return result;
  }

  /// 本会话已经知道第 [index] 章的正文字数（已换上或记着待换）。
  bool knows(int index) =>
      _adopted.containsKey(index) || _deferred.containsKey(index);

  /// 换书：前一本的账作废。
  void clear() {
    _adopted.clear();
    _deferred.clear();
  }
}

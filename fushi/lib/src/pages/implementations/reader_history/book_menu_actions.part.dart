// 书架上一本书的长按 / 右键菜单：动作的唯一登记表（BUG-5827）。
//
// 一本书在书架上可能以两种卡出现：书卡（`epub_books` 行），或顶替它的字幕书卡
// （EPUB / PDF 有声书的配对 `srt_books` 行，书卡被它藏掉，
// [ReaderFushiSource.audiobookShadowedBookKeys]）。两张卡是**同一本书**，菜单以前却是
// 两份手抄清单（`_epubExtraActions` / `_srtExtraActions`），书卡后来加的「制作有声书」
// 「追踪」「同一作品」「统计」「打开文件位置」都没抄到有声书卡上——一本书配上音频之后，
// 有声书工作室就从书架上消失了。
//
// 现在每个动作只在 [BookMenuAction] 里登记一次（含它在哪几种卡上出现），两张卡的菜单
// 都由 `_bookMenuActions`（books.part.dart）按本表派生。书卡有、有声书卡没有的动作
// 必须写进 [bookBackedSrtCardExemptions] 并给出理由，否则守卫
// `test/pages/book_menu_actions_parity_guard_test.dart` 变红。
//
// 独立成 part 而非单独的库：表里的动作由书架页的私有方法实现，且书架页在 lib/ 的
// import 大环里（test/build/import_cycle_guard_test.dart），单独成库会让大环多一个文件。
part of '../reader_fushi_history_page.dart';

/// 书架上承载一本书菜单的卡片种类。
enum BookMenuHost {
  /// EPUB / PDF / 漫画书卡（`epub_books` 行）。
  bookCard,

  /// bookKey 指向一行 `epub_books` 的字幕书卡：EPUB / PDF 有声书的配对行，或正文由
  /// 字幕生成的字幕书。书架上它顶替了那本书的书卡，菜单要覆盖书卡的全部书级动作。
  bookBackedSrtCard,

  /// 没有 `epub_books` 行的字幕书卡（bookKey 为空）：只给不依赖书行的动作。
  standaloneSrtCard;

  /// 字幕书卡属于哪一种：判据只看 bookKey 是否指向书行（与书卡被顶替的判据同源）。
  static BookMenuHost forSrtBook(SrtBook book) =>
      book.bookKey.isEmpty ? standaloneSrtCard : bookBackedSrtCard;
}

const Set<BookMenuHost> _everyBookMenuHost = <BookMenuHost>{
  BookMenuHost.bookCard,
  BookMenuHost.bookBackedSrtCard,
  BookMenuHost.standaloneSrtCard,
};

const Set<BookMenuHost> _bookBackedHosts = <BookMenuHost>{
  BookMenuHost.bookCard,
  BookMenuHost.bookBackedSrtCard,
};

const Set<BookMenuHost> _srtHosts = <BookMenuHost>{
  BookMenuHost.bookBackedSrtCard,
  BookMenuHost.standaloneSrtCard,
};

const Set<BookMenuHost> _bookBackedSrtCardOnly = <BookMenuHost>{
  BookMenuHost.bookBackedSrtCard,
};

const Set<BookMenuHost> _bookCardOnly = <BookMenuHost>{BookMenuHost.bookCard};

/// 书卡菜单动作的登记表。**声明顺序就是菜单顺序**（菜单再按落点 / 分组归段）。
///
/// [hosts] 是登记层面的可用面（这张卡上有没有这一项）；运行时条件（模块开关、平台、
/// 格式、对端候选……）在 `_bookMenuAction` 里各自判断。[needsBookRow] = 动作按
/// bookKey 落到 `epub_books` 行上，没有书行的卡不能出现它。
enum BookMenuAction {
  delete(_everyBookMenuHost),

  /// 合集详情页成员卡语境的「移出合集」（BUG-2969）：排在整理段最前。
  removeFromCollection(_everyBookMenuHost),

  /// 有声书独有：音频断链时「音频丢失 · 重新定位」。
  relocateMissingAudio(_srtHosts),

  /// 有声书独有：断链的「不再提示 / 转纯字幕书 / 恢复」（反馈 IHgBrvHizT）。
  missingAudioHandling(_srtHosts),

  /// 来源里的原件在入库之后变过：「从原件刷新」（拍板台 1DaVBFXQEIb，只在标着变更时出现）。
  refreshFromSource(_bookBackedHosts, needsBookRow: true),

  illustrations(_bookBackedHosts, needsBookRow: true),

  /// 有声工作台入口组（拍板 Ew0AxAgycu：导入在上、制作紧随）。组内各项是下面的
  /// [isAudioWorkbenchEntry] 动作，由这一项按 [bookCardAudioWorkbenchActions] 统一排。
  audioWorkbench(_everyBookMenuHost),
  importAudiobook(_bookCardOnly, needsBookRow: true),
  reimportAudiobook(_srtHosts),

  /// 有声书卡独有：只删有声书、保留书（拍板 pr4880b）。与阅读器 / 有声工作台里的
  /// 「删除有声书」同一个按身份删除；书架卡自己的「删除」删的是整本书。
  removeAudiobook(_bookBackedSrtCardOnly),
  importMangaAudio(_bookCardOnly, needsBookRow: true),
  makeAudiobook(_bookBackedHosts, needsBookRow: true),
  mangaAudioWorkbench(_bookCardOnly, needsBookRow: true),

  /// 漫画卡「识别文字」：把这一卷还没识别的部分排进整卷 OCR（拍板 xermqKZnVP，
  /// 与多选底栏 / 合集菜单同一条排队路径）。
  mangaOcr(_bookCardOnly, needsBookRow: true),

  /// 正文不是用户自己的书（生成的 / 没有）的字幕书：「添加书籍文件」。
  attachEpub(_srtHosts),

  remoteAudiobookDownload(_bookCardOnly, needsBookRow: true),
  remoteAudiobookRefetch(_everyBookMenuHost),
  rename(_everyBookMenuHost),
  detail(_everyBookMenuHost),
  fileLocation(_bookBackedHosts, needsBookRow: true),
  stats(_everyBookMenuHost),
  tracking(_bookBackedHosts, needsBookRow: true),
  completed(_bookBackedHosts, needsBookRow: true),
  resetProgress(_bookBackedHosts, needsBookRow: true),
  scrapeCover(_everyBookMenuHost),
  addToCollection(_everyBookMenuHost),
  tags(_everyBookMenuHost),
  workLinks(_bookBackedHosts, needsBookRow: true),
  privacy(_everyBookMenuHost),
  profile(_bookBackedHosts, needsBookRow: true),
  language(_everyBookMenuHost),
  cssEditor(_bookBackedHosts, needsBookRow: true),
  convertFormat(_bookCardOnly, needsBookRow: true),
  mangaSeries(_bookCardOnly, needsBookRow: true),
  floatingLyric(_bookBackedHosts, needsBookRow: true);

  const BookMenuAction(this.hosts, {this.needsBookRow = false});

  /// 这一项登记在哪几种卡上。
  final Set<BookMenuHost> hosts;

  /// 动作按 bookKey 作用在 `epub_books` 行上（标记读完、Profile、CSS……）。
  final bool needsBookRow;

  /// 属于有声工作台入口组：由 [audioWorkbench] 一处排序（独立字幕书卡的
  /// [reimportAudiobook] 也在组内，所有字幕书卡的「重新导入」位置与外观一致，
  /// 拍板 pr4881c）。
  bool get isAudioWorkbenchEntry => switch (this) {
    importAudiobook ||
    reimportAudiobook ||
    removeAudiobook ||
    importMangaAudio ||
    makeAudiobook ||
    mangaAudioWorkbench => true,
    _ => false,
  };
}

/// 书卡上有、顶替书卡的字幕书卡（[BookMenuHost.bookBackedSrtCard]）上刻意没有的动作，
/// 以及为什么没有。新加的书卡动作要么登记到字幕书卡上，要么在这里写明理由。
const Map<BookMenuAction, String>
bookBackedSrtCardExemptions = <BookMenuAction, String>{
  // 有声书卡的「重新导入」占着同一个「导入」位：书有 audiobooks 行时它打开的
  // 就是同一个 AudiobookImportDialog（_openSrtBookReimport），两项并列是重复入口。
  BookMenuAction.importAudiobook:
      'reimportAudiobook opens the same AudiobookImportDialog',
  // 漫画书从不被字幕书卡顶替（audiobookShadowedBookKeys 只顶替
  // BookFormat.supportsAudiobook 的格式），这几项在字幕书卡上不可能成立。
  BookMenuAction.importMangaAudio:
      'manga books are never shadowed by an srt card',
  BookMenuAction.mangaAudioWorkbench:
      'manga books are never shadowed by an srt card',
  BookMenuAction.mangaSeries: 'manga books are never shadowed by an srt card',
  BookMenuAction.mangaOcr: 'manga books are never shadowed by an srt card',
  // 「从对端下载有声书」只在本机有书、没有有声书时有候选；字幕书卡出现就说明
  // 本机已经有有声书了（对端更新走 remoteAudiobookRefetch，两张卡都有）。
  BookMenuAction.remoteAudiobookDownload:
      'only offered while the book has no audiobook yet',
  // 转成漫画会把书变成不能挂有声书的格式（BookFormat.supportsAudiobook 为
  // false），有声书随之打不开；要转先删有声书，回到书卡再转。
  BookMenuAction.convertFormat:
      'manga format cannot carry an audiobook; delete the audiobook first',
};

/// 一次菜单构建的对象：哪种卡、哪本书、由哪个 context 收起菜单。
final class _BookMenuTarget {
  /// 书卡（EPUB / PDF / 漫画）。[menuContext] 是书架页的 context（书卡菜单由页面
  /// context 承载）。
  _BookMenuTarget.bookCard({
    required this.item,
    required this.bookKey,
    required this.menuContext,
    this.removeFromCollection,
    this.fromDetailPage = false,
  }) : host = BookMenuHost.bookCard,
       srtBook = null;

  /// 字幕书 / 有声书卡。[menuContext] 是菜单自己的 dialogContext。
  _BookMenuTarget.srtCard({
    required SrtBook book,
    required this.item,
    required this.menuContext,
    this.removeFromCollection,
    this.fromDetailPage = false,
  }) : host = BookMenuHost.forSrtBook(book),
       srtBook = book,
       bookKey = book.bookKey;

  final BookMenuHost host;

  /// 卡片的 [MediaItem]（字幕书卡是 `_srtBookMediaItem`，bookKey 非空时与书卡同一
  /// 身份 `hoshi://book/<bookKey>`）。
  final MediaItem item;

  /// 书的 bookKey；空串 = 没有书行的纯字幕书。
  final String bookKey;

  /// 字幕书卡的那一行；书卡为 null。
  final SrtBook? srtBook;

  /// 要收起的那个菜单的 context；null = 动作直接摆在详情页上，没有菜单要收。
  final BuildContext? menuContext;

  /// 先收起菜单（有的话）再执行 [run]。动作本体因此不碰导航栈，菜单与详情页能共用
  /// 同一个实现——从前每个动作自己 `Navigator.pop`，摆到详情页上会把详情页弹掉。
  VoidCallback closing(FutureOr<void> Function() run) => () {
    final BuildContext? menu = menuContext;
    if (menu != null) Navigator.pop(menu);
    unawaited(Future<void>.value(run()));
  };

  /// 非 null = 合集详情页成员卡语境（BUG-2969）：补「移出合集」、藏「加入合集」。
  final VoidCallback? removeFromCollection;

  /// 从详情页 / 漫画作品页的「管理…」打开（那一页已在栈上）：藏「详情」「作品页」。
  final bool fromDetailPage;
}

/// 有声入口的实现（菜单与详情页共用，见 `_bookAudioEntries`）；null = 没有该入口。
typedef _BookAudioEntries = ({
  VoidCallback? importAudiobook,
  VoidCallback? reimportAudiobook,
  VoidCallback? removeAudiobook,
  VoidCallback? makeAudiobook,
  VoidCallback? importMangaAudio,
  VoidCallback? openMangaWorkbench,
});

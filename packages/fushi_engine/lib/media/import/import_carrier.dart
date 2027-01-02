import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/media/manga/manga_archive_importer.dart'
    show kMangaArchiveFileExtensions;
import 'package:fushi_engine/media/manga/manga_archive_probe.dart'
    show kAmbiguousMangaArchiveExtensions;
import 'package:fushi_engine/media/manga/mokuro_legacy_html.dart'
    show isLegacyMokuroHtmlVolume;
import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart'
    show kMangaAudioPackageExtension;
import 'package:fushi_engine/tts/package/audiobook_package.dart'
    show kAudiobookPackageExtension;

/// 一个待导入路径的**载体身份**：它到底是哪种东西，因而该交给哪个 importer。
///
/// 此前这个判断只活在 `BookImportDialog._importEpubOnly` 的函数体末尾——用户从
/// 漫画库进来时「这是漫画」本来是已知的，却在入口被丢掉，一路走到导入执行阶段
/// 再靠扩展名 + 真读包嗅回来。载体身份提到入口后，漫画和书籍各自有独立入口与
/// 对话框，`isImageArchive` 那次真实 IO 只在**扩展名确实二义**时才发生。
enum ImportCarrier {
  /// 页图**目录**（一个漫画文件夹）。走 `MangaModule.importImageFolder`。
  mangaFolder,

  /// **装着整卷载体文件的目录**：目录自身没有页图，但直接子层放着一批
  /// `.epub` / `.cbz` / `.zip` / `.mokuro`（每个文件一卷）。走
  /// `MangaModule.importBatchFolder`，逐卷导成独立的一本。
  ///
  /// 为什么必须是独立的载体身份（BUG-1649）：此前「目录」只有 [mangaFolder]
  /// 一种解释，用户在漫画框选一个装着 20 卷 EPUB 的文件夹，会被当成页图目录，
  /// 扫不到任何图片扩展名的文件，报 `Manga image folder has no pages`——那句话
  /// 描述的是判定结果，而不是用户做错了什么。目录里装什么是**数据的形状**，
  /// 不是错误情况，缺的是枚举成员，不是一个更好的错误提示。
  mangaBatchFolder,

  /// mokuro v0.2+ 的 `.mokuro` OCR 结果文件（+ 同级图片），或 mokuro 0.1 旧版产物
  /// 的 `<卷名>.html`（同级 `<卷名>/` 页图 + `_ocr/<卷名>/` 逐页结果）。
  /// 走 `MangaModule.importMokuro`（导入器按扩展名分派两种 manifest）。
  ///
  /// 也可能是一个**目录**：直接子层恰好一个 `.mokuro`（BUG-2785）。消费方须经
  /// `MangaModule.directorySingleMokuroPath` 换成那个文件再导入。
  mangaMokuro,

  /// 图片压缩包：`.cbz` / `.cbr` / `.rar` / `.cb7`，或真读包确认装的是
  /// 页图的 `.zip` / `.epub`。
  /// 走 `MangaModule.importArchive`。
  mangaArchive,

  /// 有声漫画导出包（`.fushi-manga-audio`：页图 + OCR + 演出稿 + 成品音频 + 系列
  /// 选角）。不是「一卷漫画」，而是若干卷连同有声成品：交给有声漫画包的导入页
  /// （`manga_audio_package_page.dart`，按页数 + OCR 认本机同一卷、确认替换）。
  /// 不进 [kMangaCarrierFileExtensions]——目录批量导入不把它当成一卷捡起来。
  mangaAudioPackage,

  /// 有声书包（`.fushi-audiobook`：正文 + 有声书 + 选角）。交给有声书包的导入页
  /// （`audiobook_package_page.dart`，认本机同一本、确认替换），不当普通书导入。
  audiobookPackage,

  /// PDF。走 `PdfImporter`（真渲染，不经 TextToEpub 文本转换）。
  pdf,

  /// EPUB，以及它的另一种容器 Kindle 书（`.mobi` / `.azw` / `.azw3`，见
  /// `kEpubContainerExtensions`）。走 `EpubImporter.importFromPath`。
  epub,

  /// 可转成 EPUB 的纯文本类（txt/md/html/…），以及不认识的扩展名。
  /// 走 `TextToEpub.convert` + `EpubImporter.import`。
  text;

  /// 是否属漫画域（四种漫画载体的统称）。书籍侧入口只关心这一个问题。
  bool get isManga =>
      this == ImportCarrier.mangaFolder ||
      this == ImportCarrier.mangaBatchFolder ||
      this == ImportCarrier.mangaMokuro ||
      this == ImportCarrier.mangaArchive ||
      this == ImportCarrier.mangaAudioPackage;

  /// 能不能在漫画库里成为一本漫画。= [isManga] + [ImportCarrier.pdf]。
  ///
  /// 为什么不是把 pdf 塞进 [isManga]：两个入口问的**不是同一个问题**。
  /// - 书籍框问 [isManga]：「这东西该不该被转交给漫画流程？」PDF 的答案是**否**
  ///   ——它在书籍框里有自己的正经去向（[ImportCarrier.pdf] → `PdfImporter`，
  ///   落成一本 PDF 书进 PDF 阅读器）。把 pdf 并进 isManga，从书架选一份 PDF
  ///   就会弹「这是漫画」并被转走，那是把一个正确行为改坏。
  /// - 漫画框问本判据：「这东西能不能变成一本漫画？」PDF 的答案是**能**——逐页
  ///   栅格化即页图，转化引擎（`book_format_rebuild.dart`）本来就在做这件事。
  ///
  /// 此前漫画框直接问 isManga，于是「PDF 能不能变成漫画」这个问题从来没被问过，
  /// 漫画框选不中 PDF、硬塞进去也被当成「不支持的格式」挡回（用户实报）。
  bool get isMangaCapable => isManga || this == ImportCarrier.pdf;
}

/// 单个文件可以承载「一整卷漫画」的扩展名（带点，小写）。
///
/// 这是**唯一真相源**：漫画框的文件选择器白名单、目录批量导入的候选枚举、
/// 以及 [classifyImportCarrier] 的目录分支都从这里取。三处各自手抄的话，
/// 「选得中但导不了」或「批量漏掉某种卷」这类漂移迟早出现。
///
/// `.zip` / `.epub` 在列是因为它们与词典包 / 普通电子书同形——光看扩展名分不出，
/// 真定性仍由 [classifyImportCarrier] 的 `isImageArchive` 开包完成。
///
/// `.pdf` 在列是因为一卷扫描版漫画常常就是一份 PDF：逐页栅格化即页图。它的载体
/// 身份仍是 [ImportCarrier.pdf]（书籍框据此走 `PdfImporter`），漫画侧的「能不能
/// 变成漫画」由 [ImportCarrier.isMangaCapable] 单独回答，两边不打架。
///
/// 压缩包那一段取自引擎 [kMangaArchiveFileExtensions]（导入器真能吃的格式），与
/// 无头服务端库扫描同源；这里只在它之上加 `.mokuro` 与 `.pdf`（PDF 栅格化在 app 侧）。
const Set<String> kMangaCarrierFileExtensions = <String>{
  '.mokuro',
  ...kMangaArchiveFileExtensions,
  '.pdf',
};

/// 判定 [path] 的载体身份。
///
/// 文件系统判据由调用方注入（与 `classifyDroppedFiles` 同款设计），本函数自身
/// 不碰 IO，故可在纯 Dart 测试里穷举各分支：
///
/// - [isDirectory]：目录判定。**必须最先问**——目录没有扩展名，而目录名带点时
///   `p.extension` 还会误取出一个假扩展名，落到任何按扩展名分派的分支都会失败。
/// - [isImageArchive]：真读包判定，只在扩展名二义（`.zip` / `.epub`）时才被调用。
///   `.zip` 同时是 Yomitan 词典包扩展名，`.epub` 也可能是扫描版漫画——光看扩展名
///   分不出，必须开包看里面装的是不是页图。
/// - [directoryHasPageImages]：目录里有没有**成卷的**页图，判据必须与真正执行导入的
///   枚举同源（`enumerateMangaPages`），否则会出现「判定说是页图目录、导入却扫不到页」；
///   页图全是直接子层整卷文件的附属图（封面）时答 false，让位判据与来源库扫描同一个
///   引擎函数（`mangaImageDirsClaimedByCarriers`），两条导入路径对同一个文件夹给出
///   同一种解释。
/// - [directoryCarrierFileCount]：目录**直接子层**里有几个 [kMangaCarrierFileExtensions]
///   文件。只看扩展名（便宜），真定性推迟到逐卷导入时——那时反正要开包。
/// - [directoryMokuroFileCount]：目录**直接子层**里有几个 mokuro manifest（`.mokuro`
///   与旧版 `<卷名>.html`）。
/// - [isLegacyMokuroHtml]：`.html` 文件是不是 mokuro 0.1 旧版产物（同级有 `<卷名>/`
///   与 `_ocr/<卷名>/`）。只在扩展名是 `.html` 时才被调用；缺省走真实文件系统
///   （两次 stat），测试可注入。不认它，旧版产物会落进下面的文本分支被转成一本
///   全是 HTML 标签的 EPUB。
ImportCarrier classifyImportCarrier(
  String path, {
  required bool Function(String path) isDirectory,
  required bool Function(String path) isImageArchive,
  required bool Function(String path) directoryHasPageImages,
  required int Function(String path) directoryCarrierFileCount,
  required int Function(String path) directoryMokuroFileCount,
  bool Function(String path) isLegacyMokuroHtml = isLegacyMokuroHtmlVolume,
}) {
  if (isDirectory(path)) {
    // `.mokuro` 先于页图（BUG-2785）：mokuro 的标准产物就是「`卷.mokuro` + 同名页图
    // 子目录」，用户选的恰是装着这两样的文件夹。页图判据会递归压平进子目录、先把它
    // 认成页图目录，于是 OCR 结果被静默丢掉、导成一本没字的漫画。`.mokuro` 是这个
    // 目录里**信息量最大**的东西，它在就按它导：一个 = 这一卷（调用方把路径换成那个
    // 文件），多个 = 一批卷（逐卷各带各的 OCR）。
    final int mokuroCount = directoryMokuroFileCount(path);
    if (mokuroCount == 1) return ImportCarrier.mangaMokuro;
    if (mokuroCount > 1) return ImportCarrier.mangaBatchFolder;
    // 有**成卷的**页图就是一卷页图目录。只是整卷文件附属图（封面 / 目录图）的散图
    // 不算——那由 [directoryHasPageImages] 按与来源库扫描同一个让位判据回答
    // （iycDWb7ys6：`卷01.epub` + `cover.jpg` 的文件夹此前被判成一卷只有封面的页图
    // 目录，导入框里一卷都认不出来，「导入文件夹」却能逐卷导入）。
    if (directoryHasPageImages(path)) return ImportCarrier.mangaFolder;
    if (directoryCarrierFileCount(path) > 0) {
      return ImportCarrier.mangaBatchFolder;
    }
    // 空目录 / 既无页图也无整卷文件：仍按页图目录走，让导入器抛那句
    // 「没有页」——这里没有比它更准确的话可说。
    return ImportCarrier.mangaFolder;
  }

  final String ext = p.extension(path).toLowerCase();

  // PDF 必须在下面的文本分支之前早退——否则 PDF 二进制会被当文本转成乱码 EPUB。
  if (ext == '.pdf') return ImportCarrier.pdf;

  // .mokuro 同理：它的 JSON 内容会被文本分支当纯文本吞掉。
  if (ext == '.mokuro') return ImportCarrier.mangaMokuro;
  // 有声漫画包是 zip，但不是页图压缩包：按扩展名认，交给有声漫画包导入。
  if (ext == kMangaAudioPackageExtension) {
    return ImportCarrier.mangaAudioPackage;
  }
  if (ext == kAudiobookPackageExtension) return ImportCarrier.audiobookPackage;
  if (ext == '.html' && isLegacyMokuroHtml(path)) {
    return ImportCarrier.mangaMokuro;
  }

  if (<String>{'.cbz', '.cbr', '.rar', '.cb7'}.contains(ext)) {
    return ImportCarrier.mangaArchive;
  }
  if (_ambiguousArchiveExtensions.contains(ext) && isImageArchive(path)) {
    return ImportCarrier.mangaArchive;
  }

  // 非 EPUB 容器 / zip 的一切（含无扩展名文件）都尝试按文本转 EPUB——保持既有兜底语义。
  if (TextToEpub.isSupported(path) ||
      (!isEpubContainerPath(path) && ext != '.zip')) {
    return ImportCarrier.text;
  }
  return ImportCarrier.epub;
}

/// 被判成漫画的 [path]（载体 [carrier]），用户能不能坚持按书籍导入。
///
/// 漫画判据是启发式的（图片型 EPUB 也可能是插图版小说、绘本、图文书），判错时
/// 书籍框必须给用户一条「仍按书籍导入」的出口，而不是只剩取消 / 转漫画。但出口
/// 只开给**书籍管线真吃得下**的载体：图片型 `.epub`（含 Kindle 书）本身就是合法 EPUB，
/// `EpubImporter` 照常导入；`.cbz` / `.zip` / `.mokuro` / 页图目录在书籍侧没有任何
/// importer，给了出口也只会换来一次导入失败。
bool canImportMangaCarrierAsBook(String path, ImportCarrier carrier) =>
    carrier == ImportCarrier.mangaArchive && isEpubContainerPath(path);

/// 需要真读包才能定性的容器扩展名（带点，小写）。
const Set<String> _ambiguousArchiveExtensions =
    kAmbiguousMangaArchiveExtensions;

/// 按路径记住一次载体身份的小盒子。
///
/// 为什么需要它：`.zip` / `.epub` 的定性要 [classifyImportCarrier] **真开包**
/// （`isImageArchive` → 全量同步解压），那是导入对话框里唯一一处重量级同步 IO。
/// 而一次导入里同一个路径会被问到不止一次：选中时的漫画闸门、`_doImport` 的兜底
/// 闸门、以及真正分派时。每问一次就整包解压一次。有声书对齐路径（EPUB+字幕）尤其
/// 亏——它根本不进按载体分派那一步，前面那几次开包纯属白开，而分家之前它一次都不开。
///
/// 载体身份本来就是路径的函数（这正是 [ImportCarrier] 的立意：身份在**选中那一刻**
/// 定死，而不是一路嗅到导入执行阶段），所以按路径记住即可。换路径自动失效——key 变了
/// 就重算，因此不会把上一个文件的判定张冠李戴到下一个文件上。
///
/// **不是**靠跳过判据来省 IO：判据一字未动，词典包一票否决照常生效（见
/// `MangaArchiveImporter.looksLikeImageArchive`）。省掉的只是**重复**问同一个问题。
class ImportCarrierResolver {
  ImportCarrierResolver({
    required this.isDirectory,
    this.isImageArchive,
    this.probeImageArchive,
    this.directoryHasPageImages,
    this.probeDirectoryHasPageImages,
    required this.directoryCarrierFileCount,
    required this.directoryMokuroFileCount,
  }) : assert(
         isImageArchive != null || probeImageArchive != null,
         'ImportCarrierResolver needs a sync or an async image-archive probe',
       ),
       assert(
         directoryHasPageImages != null || probeDirectoryHasPageImages != null,
         'ImportCarrierResolver needs a sync or an async directory '
         'page-image probe',
       );

  final bool Function(String path) isDirectory;

  /// 同步开包判据，供 [resolve]。只给了 [probeImageArchive] 的 resolver 不能调
  /// [resolve]（那正是要避免的「在 UI isolate 上同步开包」）。
  final bool Function(String path)? isImageArchive;

  /// 异步开包判据（生产上跑在后台 isolate，见 `looksLikeImageArchiveInBackground`），
  /// 供 [resolveAsync]。没给时 [resolveAsync] 退回同步判据。
  final Future<bool> Function(String path)? probeImageArchive;

  /// 同步目录页图判据，供 [resolve]。只给了 [probeDirectoryHasPageImages] 的
  /// resolver 不能调 [resolve]（避免在 UI isolate 上同步递归列目录）。
  final bool Function(String path)? directoryHasPageImages;

  /// 异步目录页图判据（生产上跑在后台 isolate，见 `MangaModule.directoryHasPageImages`），
  /// 供 [resolveAsync]。没给时 [resolveAsync] 退回同步判据。
  final Future<bool> Function(String path)? probeDirectoryHasPageImages;
  final int Function(String path) directoryCarrierFileCount;
  final int Function(String path) directoryMokuroFileCount;

  String? _cachedKey;
  ImportCarrier? _cachedCarrier;

  /// [resolveAsync] 正在进行的那次判定（同一个键的并发提问共用它，不重复开包）。
  String? _pendingKey;
  Future<ImportCarrier>? _pending;

  /// 记忆键：路径 + 内容指纹（mtime + 字节数）。
  ///
  /// 只用路径当键是不够的——判定本身要**真开包读内容**（`isImageArchive` 要开 zip 看
  /// 里面有没有页图，目录分支还要数文件），结论随内容变。可达的翻车路径全程在既有 UI 上：
  /// 用户选了一个还在下载中、中央目录尚未落盘的 `.cbz` → 判成非漫画 → 弹一条
  /// 「不支持的格式」toast 并 return（**对话框不关、resolver 不销毁**）→ 下载完成后
  /// 在同一个对话框里重选同一路径 → 单槽命中，`isImageArchive` 根本不再被调用 →
  /// 返回过期判定 → 继续被拒，只能关掉重开。反向同样成立（已判成漫画包的路径在外部
  /// 被换成词典 zip，会按漫画收下）。
  ///
  /// stat 失败（文件不在了 / 无权限）时键退化成纯路径 + 一个哨兵，宁可多判一次。
  String _memoKey(String path) {
    try {
      final FileStat stat = FileStat.statSync(path);
      if (stat.type == FileSystemEntityType.notFound) return '$path ?';
      return '$path ${stat.modified.microsecondsSinceEpoch} '
          '${stat.size}';
    } catch (_) {
      return '$path ?';
    }
  }

  /// 判定 [path] 的载体身份；同一个 [path] 且内容未变时连续问只算一次真判定。
  ImportCarrier resolve(String path) {
    final String key = _memoKey(path);
    final ImportCarrier? cached = _cachedCarrier;
    if (cached != null && _cachedKey == key) return cached;
    final bool Function(String path)? probe = isImageArchive;
    final bool Function(String path)? dirProbe = directoryHasPageImages;
    if (probe == null || dirProbe == null) {
      throw StateError(
        'ImportCarrierResolver.resolve needs sync isImageArchive and '
        'directoryHasPageImages; use resolveAsync',
      );
    }
    final ImportCarrier carrier = _classify(path, probe, dirProbe);
    _cachedKey = key;
    _cachedCarrier = carrier;
    return carrier;
  }

  /// [resolve] 的异步版：`.zip` / `.epub` 的开包判定交给 [probeImageArchive]
  /// （后台 isolate），目录页图递归扫描交给 [probeDirectoryHasPageImages]
  /// （后台 isolate），UI isolate 只做 stat 与按扩展名的分派（manga-3 / Issue #6307）。
  ///
  /// 与 [resolve] 共用同一份记忆（键 = 路径 + 内容指纹）；同一个键的判定还在跑时
  /// 再问，拿到的是同一个 Future，不另开一次包或重复扫目录。
  Future<ImportCarrier> resolveAsync(String path) async {
    final String key = _memoKey(path);
    final ImportCarrier? cached = _cachedCarrier;
    if (cached != null && _cachedKey == key) return cached;
    final Future<ImportCarrier>? inFlight = _pending;
    if (inFlight != null && _pendingKey == key) return inFlight;
    final Future<ImportCarrier> run = _classifyAsync(path);
    _pendingKey = key;
    _pending = run;
    try {
      final ImportCarrier carrier = await run;
      _cachedKey = key;
      _cachedCarrier = carrier;
      return carrier;
    } finally {
      if (identical(_pending, run)) {
        _pending = null;
        _pendingKey = null;
      }
    }
  }

  Future<ImportCarrier> _classifyAsync(String path) async {
    final bool dir = isDirectory(path);
    if (dir) {
      final int mokuroCount = directoryMokuroFileCount(path);
      final bool hasPageImages;
      if (mokuroCount > 0) {
        hasPageImages = false;
      } else {
        final Future<bool> Function(String path)? asyncDirProbe =
            probeDirectoryHasPageImages;
        final bool Function(String path)? syncDirProbe = directoryHasPageImages;
        hasPageImages = asyncDirProbe != null
            ? await asyncDirProbe(path)
            : syncDirProbe!(path);
      }
      return classifyImportCarrier(
        path,
        isDirectory: (String _) => true,
        isImageArchive: (String _) => false,
        directoryHasPageImages: (String _) => hasPageImages,
        directoryCarrierFileCount: directoryCarrierFileCount,
        directoryMokuroFileCount: (String _) => mokuroCount,
      );
    }
    final bool needsProbe = _ambiguousArchiveExtensions.contains(
      p.extension(path).toLowerCase(),
    );
    final Future<bool> Function(String path)? asyncProbe = probeImageArchive;
    final bool Function(String path)? syncProbe = isImageArchive;
    final bool imageArchive =
        needsProbe &&
        (asyncProbe != null ? await asyncProbe(path) : syncProbe!(path));
    // 判据本身仍是 [classifyImportCarrier]：开包的答案先在后台算好，再当常量谓词
    // 喂回去（它只会对二义扩展名问）。
    return _classify(path, (String _) => imageArchive, (String _) => false);
  }

  ImportCarrier _classify(
    String path,
    bool Function(String path) imageArchive,
    bool Function(String path) hasPageImages,
  ) => classifyImportCarrier(
    path,
    isDirectory: isDirectory,
    isImageArchive: imageArchive,
    directoryHasPageImages: hasPageImages,
    directoryCarrierFileCount: directoryCarrierFileCount,
    directoryMokuroFileCount: directoryMokuroFileCount,
  );

  /// 丢弃记忆。键已经带内容指纹，正常不需要调它；留给「内容没变但判据本身变了」
  /// 这种场景（例如用户在对话框里改了受理规则）。
  void invalidate() {
    _cachedKey = null;
    _cachedCarrier = null;
    _pendingKey = null;
    _pending = null;
  }
}

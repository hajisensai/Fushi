import 'package:fushi_cli/fushi_cli.dart' show isHttpUrl;
import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/media/audiobook/audiobook_subtitle_formats.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show AudiobookStorage, orderAudiobookFiles;
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath, kPlaylistManifestExtensions, kVideoExtensions;
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart'
    show blurayDiscRootForFile;
import 'package:fushi_engine/utils/archive/archive_volumes.dart'
    show isFirstSplitArchiveVolume;
import 'package:fushi_engine/tts/package/audiobook_package.dart'
    show kAudiobookPackageExtension;
import 'package:path/path.dart' as p;

/// 书籍扩展名（不带点，小写）。= EPUB 容器（含 Kindle 书，[kEpubContainerExtensionsNoDot]）+ pdf
/// + TextToEpub.supportedExtensions。
///
/// `pdf` 在列：PDF 是 `EpubBooks.format` 的三种书身份之一（`ImportCarrier.pdf` →
/// `PdfImporter`），导入对话框的文件选择器一直认它。此前只有这份拖放白名单漏了，
/// 于是「按钮能导、拖进去说不支持」——同一件东西两个入口两种答案（用户实报）。
///
/// 有声书包（[kAudiobookPackageExtension]）拖进来同样归书（书籍导入框转给它的导入页），但不在
/// 这份表里：收件箱与来源扫描按这份表收普通书，不会导有声书包。
final Set<String> kDragBookExtensions = <String>{
  ...kEpubContainerExtensionsNoDot,
  'pdf',
  'txt',
  'html',
  'htm',
  'xhtml',
  'md',
  'markdown',
  'rst',
  'org',
  'csv',
  'tsv',
  'log',
  'json',
  'xml',
};

/// 字幕扩展名（不带点，小写）= 有声书字幕唯一真相源 [kAudiobookSubtitleExtensions]。
const Set<String> kDragSubtitleExtensions = kAudiobookSubtitleExtensions;

/// 引擎带点扩展名表的不带点视图（拖放分类按不带点的小写扩展名比）。
Set<String> _withoutDot(Iterable<String> dotted) => Set<String>.unmodifiable(
  <String>{for (final String ext in dotted) ext.replaceFirst('.', '')},
);

/// 视频扩展名（不带点，小写）= 引擎 [kVideoExtensions] 的不带点视图（文件夹扫描 / 刮削
/// 同用那一份，这里不另抄，BUG-5659）——拖入 .mts/.vob/.rmvb 等容器格式的视频不会被分到
/// unknown（TODO-558 / BUG-326）。
final Set<String> kDragVideoExtensions = _withoutDot(kVideoExtensions);

/// 播放列表扩展名（不带点，小写）= 引擎 [kPlaylistManifestExtensions] 的不带点视图
/// （来源扫描认清单用同一份，BUG-5659）。扩展 M3U（m3u8/m3u）= 多集视频清单，语义不同于
/// 单个视频文件：拖入后走 [parseM3u8] 解析成 playlist VideoBook（多集 + 各集进度），
/// 不能当单视频导入。故单列一类，与 [kDragVideoExtensions] 区分。
final Set<String> kDragPlaylistExtensions = _withoutDot(
  kPlaylistManifestExtensions,
);

/// 词典包扩展名（不带点，小写）。= 词典管理页文件选择器实际能导入的格式
/// （Yomitan/Migaku/mdict/dsl 的 zip + 裸 .dsl/.mdx），见 DictionaryImportManager
/// 的 detectFormat。`.ifo`/`.css` 不在此列：前者非独立导入单位、后者是随词典的样式
/// 附件（拖单个 css 不构成一次导入）。词典拖放是词典管理页专属落点，与书架/视频
/// 表面（books/video）互不影响，故 .zip 在此被识别为词典包而非 unknown。
const Set<String> kDragDictionaryExtensions = <String>{'zip', 'dsl', 'mdx'};

/// 只在**词典管理页落点**才认作词典包的压缩包扩展名（不带点，小写）：`.7z` / `.rar`。
///
/// = `DictionaryImportManager.kUnpackFirstDictionaryExtensions`（导入器先经
/// `ArchiveUnpacker` 解开——加密包走口令对话框——再按**内容**判定是哪种词典、是不是
/// 词典），也是词典页「选文件」按钮一直收的格式。不并进 [kDragDictionaryExtensions]：
/// 全局分类里 `.rar` 是漫画包、`.7z` 是书 / 漫画的解包导入（拍板 83Fe7zQbhv），只有
/// 落点本身就是词典页时，「这是词典包」的意图才确定。
const Set<String> kDictionarySurfaceArchiveExtensions = <String>{'7z', 'rar'};

/// 词典管理页能导入的词典包扩展名全集（不带点，小写）：拖放与「选文件」按钮同一份
/// （按钮另外只多收 StarDict 的 `.ifo` 与随词典的 `.css` 附件）。
const Set<String> kDictionarySurfaceDropExtensions = <String>{
  ...kDragDictionaryExtensions,
  ...kDictionarySurfaceArchiveExtensions,
};

/// 漫画扩展名（不带点，小写）：**明确**的漫画载体，落点表面一见即知。
///
/// - `mokuro`：mokuro v0.2+ 的 OCR 结果文件（+ 同级图片），走 `MangaImporter`；
/// - `cbz`：ZIP 图片压缩包，走 `MangaArchiveImporter`；
/// - `cbr` / `rar` / `cb7`：RAR / 7z 图片压缩包，由原生库解（五端都有）。
///
/// 不含 `zip`：它同时是词典包扩展名，光看扩展名分不出「一包页图」还是 Yomitan
/// 词典包，故走 [kDragImageArchiveProbeExtensions] + `isImageArchive` 注入判据。
///
/// 也不含 `epub`：图片型 EPUB（扫描版漫画）确实存在，但它在 books 分支就走
/// `importNewBook` → `BookImportDialog`，而对话框的分派本来就会真读包
/// （`{'.zip','.epub'} && MangaModule.isImageArchive` → `importArchive`），最终
/// 照样导成漫画——行为已经正确。为它在**每次拖 EPUB** 时白开一次包换不来任何
/// 可见改进，不值得。
const Set<String> kDragMangaExtensions = <String>{
  'mokuro',
  'cbz',
  'cbr',
  'rar',
  'cb7',
};

/// 需要**真读包内容**才能定性的容器扩展名（不带点，小写）。
///
/// 只含 `zip`：它既可能是页图漫画包，也可能是 Yomitan/mdict 词典包。没有判据时
/// 分类层只能按扩展名归 dictionaries，于是**图片型 zip 拖到书架/漫画库会回「本
/// 页面不支持」**（books 分支走到 `files.hasAny` 兜底），而导入对话框导得了它——
/// 又一处「按钮能导、拖进去不认」。判据由调用方注入（widget 层传
/// `MangaModule.isImageArchive`，即 `MangaArchiveImporter.looksLikeImageArchive`），
/// 分类层自身仍不碰文件系统；判据缺席时 zip 维持词典包分类，向后兼容。
const Set<String> kDragImageArchiveProbeExtensions = <String>{'zip'};

/// 落点**偏好漫画**（漫画库）时额外开包定性的扩展名（不带点，小写）。
///
/// 书架上拖 `.epub` 不开包：它默认就是一本书，书籍导入框收下路径时会再真读包，
/// 认出扫描版就提示转交漫画。但用户已经站在漫画库里时，先进书籍框再被告知「这看起来
/// 是漫画」是倒过来的——落点本身已经回答了「用户想导什么」。所以漫画库把 `.epub`
/// 也纳入同一个判据（与 [kDragImageArchiveProbeExtensions] 同一个 `isImageArchive`），
/// 图片型 EPUB 直接归漫画；文字 EPUB 判据为假，照旧归书（不收窄漫画库拖文字书
/// 自动导去书架的既有能力）。
final Set<String> kDragMangaSurfaceProbeExtensions = <String>{
  ...kDragImageArchiveProbeExtensions,
  ...kEpubContainerExtensionsNoDot,
};

/// 落点偏好漫画时**直接**归漫画的扩展名（不带点，小写）：`pdf`。
///
/// 一卷扫描版漫画常就是一份 PDF，漫画导入框把它逐页栅格化成漫画
/// （`ImportCarrier.pdf` → `importPdfAsManga`）。PDF 没有便宜的「是不是页图」判据，
/// 在漫画库里就按落点意图走漫画；书架上它仍是一本 PDF 书。
const Set<String> kDragMangaSurfaceDirectExtensions = <String>{'pdf'};

/// 要**看条目名**才能判断「是不是装着一批书」的压缩包扩展名（不带点，小写）。
///
/// `.zip` 同时可能是页图漫画包、Yomitan 词典包、一批 EPUB / TXT；`.rar` 同时可能是漫画包
/// 和一批书。判据由调用方注入（widget 层传 `probeDroppedBookArchives` 的结果，即引擎
/// `looksLikeBookArchive`：zip 读中央目录、rar 由原生库列条目名），分类层不碰文件系统；
/// 判据缺席时维持原分类（zip → 词典包、rar → 漫画包），词典页等不注入判据的落点行为不变。
/// 判定顺序在页图判据之后：一包页图仍归漫画（拍板 83Fe7zQbhv）。
const Set<String> kDragBookArchiveProbeExtensions = <String>{'zip', 'rar'};

/// 不解开就**列不出名字**、要「解开一次再按内容分流」的压缩包扩展名（不带点，小写）：`.7z`。
///
/// 它不是任何落点的载体扩展名（漫画是 `.cb7`），条目表又可能加密，所以这里**不定性**是书
/// 还是漫画，只把它交给解包导入（`BookArchiveImporter`）：解开后有书 → 整批导入书；只有
/// 页图 → 解出的目录交给漫画导入（一卷漫画，不解第二次）；都没有 → 如实报。改动前
/// `.7z` 落 unknown、拖进书架 / 漫画库静默无反应。分卷第一卷（`book.7z.001` /
/// `book.zip.001`）同理，由 [isFirstSplitArchiveVolume] 另认；后续卷随第一卷解开，自己
/// 不单独导入。
const Set<String> kDragBookArchiveExtensions = <String>{'7z'};

/// [classifyDroppedFiles] / `probeDroppedImageArchives` 按落点取开包扩展名。
Set<String> dragImageArchiveProbeExtensionsFor({required bool preferManga}) =>
    preferManga
    ? kDragMangaSurfaceProbeExtensions
    : kDragImageArchiveProbeExtensions;

/// 看得出是漫画包、但当前**导入器不支持**的扩展名（不带点，小写）。
///
/// `archive` 包不解 RAR，故 cbr/cb7/rar 无法导入。单列一类只为一件事：让落点
/// 给出明确的「不支持」提示，而不是归进 unknown 后静默无反应（用户实报「拖进去
/// 一点反应都没有」）。
/// Superseded by the supported set above; RAR/CBR/CB7 no longer enter here.
const Set<String> kDragUnsupportedMangaExtensions = <String>{};

/// 音频扩展名（不带点，小写）= [AudiobookStorage.audioExtensionsNoDot]（有声书素材的唯一
/// 真相源，不另抄，BUG-5659）：这是**有声书素材**的口径（书架挂书卡、`.mp4` 也算）。
/// 「是不是纯音频、要不要交给音乐库」不看本表，看 [DroppedFiles.pureAudios]
/// （[isAudioOnlyMediaPath]，范围更宽：有声书播放器 just_audio 在 Android 上解不了的
/// ape / dsf / tta / wv / mka 也算纯音频）。
final Set<String> kDragAudioExtensions = AudiobookStorage.audioExtensionsNoDot;

/// BT 种子扩展名（不带点，小写）。拖入后走下载中心「添加任务」对话框
/// （`ManualDownloadTaskDialog`）预填种子——与该对话框「选 .torrent 文件」按钮
/// 同一条入库路径，不在拖放层另解 metainfo。磁力链接不经此处：它是字符串不是
/// 文件，桌面拖放通道也不会把它当路径送进来。
const Set<String> kDragTorrentExtensions = <String>{'torrent'};

/// 插件包扩展名（不带点，小写）：`.fushiplug`（音乐 / 歌词 / 追踪插件同一种包格式，
/// 种类写在包内 manifest 的 `kind`）。此前不在任何白名单里，拖进来落 unknown 后
/// 一律静默（BUG-4712）。
const Set<String> kDragPluginExtensions = <String>{'fushiplug'};

/// 插件管理类落点认的插件包扩展名 = 安装按钮文件选择器的 `allowedExtensions`
/// （音乐插件、追踪插件两处选择器都引用本常量）：`.fushiplug` + 未改名的 `.zip`。
/// `.zip` 只在插件管理落点按插件包认——在书架 / 词典页它仍是图片包或词典包，所以
/// 不进 [kDragPluginExtensions]、不进 [DroppedFiles.plugins]。
const Set<String> kPluginPackageExtensions = <String>{
  ...kDragPluginExtensions,
  'zip',
};

/// 从拖入路径里挑出插件管理落点要装的插件包（[kPluginPackageExtensions]），保持拖入
/// 顺序。URL 不是本地文件，不算。纯函数。
List<String> pluginPackagePathsOf(List<String> paths) => <String>[
  for (final String path in paths)
    if (!isImportableDropUrl(path) &&
        kPluginPackageExtensions.contains(_ext(path)))
      path,
];

/// 拖入文件按扩展名分类的结果。一个路径可同时落入多个类（如 .mp4 既是视频又是音频），
/// 由落点上下文（DropSurface）决定最终语义。
class DroppedFiles {
  const DroppedFiles({
    required this.books,
    required this.videos,
    required this.subtitles,
    required this.audios,
    required this.playlists,
    required this.dictionaries,
    required this.urls,
    required this.unknown,
    this.mangas = const <String>[],
    this.unsupportedMangas = const <String>[],
    this.directories = const <String>[],
    this.torrents = const <String>[],
    this.blurayDiscs = const <String>[],
    this.pureAudios = const <String>[],
    this.plugins = const <String>[],
    this.bookArchives = const <String>[],
  });

  final List<String> books;
  final List<String> videos;
  final List<String> subtitles;

  /// 拖入的音频，已按播放顺序排好（[orderAudiobookFiles]）：拖放给出的是系统的
  /// 拖拽顺序（Windows 资源管理器里是选中顺序、以按住的那个文件打头），不是名字
  /// 顺序；有声书导入把这份列表的下标当 `audioFileIndex`（BUG-6018）。
  final List<String> audios;
  final List<String> playlists;
  final List<String> dictionaries;

  /// 漫画载体：`.mokuro` / `.cbz` / `.cbr` / `.rar` / `.cb7`，以及被
  /// [classifyDroppedFiles] 的 `isDirectory` 谓词判定为**目录**的路径
  /// （整目录页图导入，manga_importer 的 `importFromImageFolder` 路径）。
  final List<String> mangas;

  /// 认得出是漫画包但导入器不支持的（cbr/cb7/rar，见
  /// [kDragUnsupportedMangaExtensions]）——落点据此给明确提示而非静默。
  final List<String> unsupportedMangas;

  /// 被 `isDirectory` 谓词判定为**目录**的路径，作为**事实**原样记录。
  ///
  /// 与 [mangas] 是交叠而非互斥的：目录同时也会进 [mangas]，保住书架/漫画库既有的
  /// 「整目录页图导入一本漫画」。分开记的理由是——「这是个目录」是事实，「目录算漫画」
  /// 是判断，判断必须留给知道落点表面的 [decideDropIntent] 去做。此前事实被就地
  /// 编码成判断，于是视频页永远拿不到「用户拖进来的是个文件夹」这个信息。
  final List<String> directories;

  /// 拖入的可导入网络流 URL（http(s)，非文件路径）。浏览器地址栏/链接拖进来时，
  /// 原生（Windows CFSTR_INETURLW / macOS public.url / Linux text/uri-list）把 URL
  /// 当作一个「路径」字符串经同一通道传回，[classifyDroppedFiles] 按 scheme 从文件
  /// 路径中甄别出来落到本类（TODO-1306），由落点决策路由到流媒体导入 [_importStreamUrl]。
  final List<String> urls;

  /// BT 种子文件（`.torrent`），见 [kDragTorrentExtensions]。任何表面拖入都路由到
  /// 下载中心的添加任务对话框，落点表面只决定预填的内容类型（书架→小说、漫画库→
  /// 漫画、视频页→视频）。
  final List<String> torrents;

  final List<String> unknown;

  /// 拖入物所属蓝光盘的**盘根**（含 `BDMV` 的那层目录），去重、按出现顺序。
  ///
  /// 盘根不是拖进来的那个东西本身，而是从它反推出来的：盘根目录、`BDMV` 目录、
  /// `index.bdmv` / `MovieObject.bdmv`、`PLAYLIST/*.mpls`、`STREAM/*.m2ts`、
  /// `CLIPINF/*.clpi` 都指向同一张盘。一张盘只有整张扫才有意义——单拿一段 m2ts
  /// 入库是一条叫 `00001` 的碎片，拿 `index.bdmv` 更是什么也导不了（此前它落
  /// [unknown]，视频页拖进去毫无反应）。与其余分类交叠：盘里的 m2ts 仍记进
  /// [videos]，要不要按盘处理由 [decideDropIntent] 按落点表面决定。
  final List<String> blurayDiscs;

  /// 视频页要登记成来源库的目录：先是各张盘的盘根，再是其余拖入的普通目录。
  ///
  /// 拖进来的若是盘根本身或它的 `BDMV` 目录，已由对应盘根代表，不再重复登记——
  /// 尤其不能把 `BDMV` 目录本身登记成来源：盘根在来源之外，库对账与扫描边界都会错位。
  List<String> get videoSourceFolders => <String>[
    ...blurayDiscs,
    for (final String dir in directories)
      if (!_representedByDisc(dir)) dir,
  ];

  bool _representedByDisc(String directory) {
    final String normalized = p.normalize(directory);
    if (blurayDiscs.contains(normalized)) return true;
    return p.basename(normalized) == 'BDMV' &&
        blurayDiscs.contains(p.dirname(normalized));
  }

  /// 拖入的纯音频（[isAudioOnlyMediaPath]；`.mp4` 首先是视频，不算）。
  ///
  /// 视频页拖入时交给音乐库（`MusicAudioIntake.importAudioFiles`，反馈
  /// QAondMh4M5），不进视频库；书架表面仍把音频当有声书素材（挂到书卡，只看
  /// [audios]），不走这里。与 [audios] 交叠但不是它的子集：`.ape` / `.dsf` 这类有声书
  /// 播放器放不了的格式只在这里。
  final List<String> pureAudios;

  /// 插件包（`.fushiplug`，见 [kDragPluginExtensions]）。只有插件管理类落点会安装它
  /// （`PluginPackageDropTarget`）；其余落点据 [hasAny] 给「本页不支持」提示，不再静默。
  final List<String> plugins;

  /// 交给「解开一次、按内容分流」的压缩包：经 `isBookArchive` 判据确认装着 EPUB / TXT /
  /// PDF（或列不出名字）的 `.zip` / `.rar`，以及列不出名字的 `.7z` 与分卷第一卷（见
  /// [kDragBookArchiveProbeExtensions] / [kDragBookArchiveExtensions]）。书架 / 漫画库
  /// 据此解包：书整批导入、一包多本给一份汇总；只有页图的交漫画导入。
  final List<String> bookArchives;

  /// 是否有任何可被本功能识别（非 unknown）的文件。
  bool get hasAny =>
      books.isNotEmpty ||
      videos.isNotEmpty ||
      subtitles.isNotEmpty ||
      audios.isNotEmpty ||
      pureAudios.isNotEmpty ||
      playlists.isNotEmpty ||
      dictionaries.isNotEmpty ||
      urls.isNotEmpty ||
      mangas.isNotEmpty ||
      unsupportedMangas.isNotEmpty ||
      torrents.isNotEmpty ||
      blurayDiscs.isNotEmpty ||
      plugins.isNotEmpty ||
      bookArchives.isNotEmpty;
}

String _ext(String path) {
  final String e = p.extension(path); // 含前导点，如 ".EPUB"
  if (e.isEmpty) return '';
  return e.substring(1).toLowerCase();
}

/// 纯函数：判断拖入的字符串是否是一条可导入的网络流 URL（http/https + 非空 host）。
///
/// 与流媒体导入接受的地址（`isPlayableStreamUrl`，url_stream_video.dart）是同一个实现
/// （`fushi_cli` 的 [isHttpUrl]），不会漂移。是「拖入的这条字符串到底是文件路径还是可
/// 导入 URL」的判据：Windows 盘符路径 `C:\a.mp4` 的 scheme 会被解析成 `c`、UNC /
/// POSIX 路径 scheme 为空，均非 http(s) → 判为文件路径，不会误吞。纯字符串判定，不碰
/// 文件系统 / 网络（TODO-1306）。
bool isImportableDropUrl(String candidate) => isHttpUrl(candidate);

/// 把拖入文件路径按扩展名分类。纯函数，无副作用。
///
/// [isDirectory] 是唯一的外注入判据：拖入的**目录**（漫画页图文件夹）没有扩展名，
/// 纯扩展名分类无法与「无扩展名的文件」区分，而本函数不碰文件系统。调用方
/// （widget 层）先用 async 文件 API（`FileSystemEntity.isDirectory`，各路径
/// `Future.wait` 并发）判完，再传**查表**谓词（如 `directories.contains`）；测试注入
/// 假谓词。**禁止**在谓词里做同步 stat（`existsSync` 之类）：拖进来的常是网络盘上的
/// 文件，同步 stat 冷目录要数秒、冻结 UI isolate（BUG-3756）。
/// 不传（默认 null）时行为与历史逐字节一致——目录会落进 [DroppedFiles.unknown]。
///
/// [blurayDiscRootForDirectory] 同理：调用方先对判为目录的路径 await
/// `bluray_disc.dart` 的同名 async 函数（看目录下有没有 `BDMV/PLAYLIST`），把
/// 「目录 → 盘根」结果做成表，这里只传查表函数（如 `(d) => discRoots[d]`）；
/// 盘内**文件**只看路径形状，本函数自己认。
///
/// [preferManga]：落点是漫画库。图片型 `.epub` 经 [isImageArchive] 归漫画、`.pdf`
/// 直接归漫画（见 [kDragMangaSurfaceProbeExtensions] / [kDragMangaSurfaceDirectExtensions]）。
/// 默认 false，书架与其它落点的分类与历史逐字节一致。
///
/// [isBookArchive]：`.zip` / `.rar` 是不是装着一批书（按条目名，见
/// [kDragBookArchiveProbeExtensions]），在 [isImageArchive] 之后问。与 [isImageArchive]
/// 一样是查表谓词，调用方先离线程判完。
DroppedFiles classifyDroppedFiles(
  List<String> paths, {
  bool Function(String path)? isDirectory,
  bool Function(String path)? isImageArchive,
  bool Function(String path)? isBookArchive,
  String? Function(String directory)? blurayDiscRootForDirectory,
  bool preferManga = false,
}) {
  final Set<String> probeExtensions = dragImageArchiveProbeExtensionsFor(
    preferManga: preferManga,
  );
  final List<String> books = <String>[];
  final List<String> videos = <String>[];
  final List<String> subtitles = <String>[];
  final List<String> audios = <String>[];
  final List<String> pureAudios = <String>[];
  final List<String> playlists = <String>[];
  final List<String> dictionaries = <String>[];
  final List<String> urls = <String>[];
  final List<String> mangas = <String>[];
  final List<String> unsupportedMangas = <String>[];
  final List<String> directories = <String>[];
  final List<String> torrents = <String>[];
  final List<String> plugins = <String>[];
  final List<String> bookArchives = <String>[];
  final List<String> unknown = <String>[];
  final Set<String> blurayDiscs = <String>{};

  for (final String path in paths) {
    // URL（浏览器地址栏/链接拖入）不是文件路径，先按 scheme 甄别，命中即归 urls 并
    // 跳过扩展名分类——URL 即便末段带 `.mp4` 也交给流媒体导入而非当本地文件（TODO-1306）。
    if (isImportableDropUrl(path)) {
      urls.add(path.trim());
      continue;
    }
    // 目录（漫画页图文件夹）：整目录导入一本漫画。放在扩展名分类之前——目录名
    // 带点时（如 `第01巻.v2`）会被 p.extension 当成扩展名而误分类。
    if (isDirectory != null && isDirectory(path)) {
      directories.add(path);
      mangas.add(path);
      final String? discRoot = blurayDiscRootForDirectory?.call(path);
      if (discRoot != null) blurayDiscs.add(discRoot);
      continue;
    }
    final String ext = _ext(path);
    final String? discRoot = blurayDiscRootForFile(path);
    if (discRoot != null) blurayDiscs.add(discRoot);
    bool matched = discRoot != null;
    // 图片包（`.zip`）：光看扩展名与词典包同形，必须真读包——同 isDirectory，判据
    // 由 widget 层注入。命中即**只**归 mangas（不再落 dictionaries），否则图片型
    // zip 会走到 books 分支的 `files.hasAny` 兜底、回「本页面不支持」，而导入对话框
    // 明明导得了它。与对话框同一判据，两条入口的回答因此必然一致。
    if (isImageArchive != null &&
        probeExtensions.contains(ext) &&
        isImageArchive(path)) {
      mangas.add(path);
      continue;
    }
    // 装着一批书的 `.zip` / `.rar`：命中即**只**归 bookArchives（不再落词典包 / 漫画包），
    // 否则一包 EPUB 会被当词典包回「本页面不支持」、一包 TXT 的 rar 会被交给漫画导入。
    if (isBookArchive != null &&
        kDragBookArchiveProbeExtensions.contains(ext) &&
        isBookArchive(path)) {
      bookArchives.add(path);
      continue;
    }
    if (kDragBookArchiveExtensions.contains(ext) ||
        isFirstSplitArchiveVolume(path)) {
      bookArchives.add(path);
      continue;
    }
    if (preferManga && kDragMangaSurfaceDirectExtensions.contains(ext)) {
      mangas.add(path);
      continue;
    }
    if (kDragMangaExtensions.contains(ext)) {
      mangas.add(path);
      matched = true;
    }
    if (kDragUnsupportedMangaExtensions.contains(ext)) {
      unsupportedMangas.add(path);
      matched = true;
    }
    if (kDragBookExtensions.contains(ext) ||
        ext == kAudiobookPackageExtension.substring(1)) {
      books.add(path);
      matched = true;
    }
    if (kDragVideoExtensions.contains(ext)) {
      videos.add(path);
      matched = true;
    }
    if (kDragPlaylistExtensions.contains(ext)) {
      playlists.add(path);
      matched = true;
    }
    if (kDragSubtitleExtensions.contains(ext)) {
      subtitles.add(path);
      matched = true;
    }
    if (kDragAudioExtensions.contains(ext)) {
      audios.add(path);
      matched = true;
    }
    if (isAudioOnlyMediaPath(path)) {
      pureAudios.add(path);
      matched = true;
    }
    if (kDragDictionaryExtensions.contains(ext)) {
      dictionaries.add(path);
      matched = true;
    }
    if (kDragTorrentExtensions.contains(ext)) {
      torrents.add(path);
      matched = true;
    }
    if (kDragPluginExtensions.contains(ext)) {
      plugins.add(path);
      matched = true;
    }
    if (!matched) unknown.add(path);
  }

  return DroppedFiles(
    books: books,
    videos: videos,
    subtitles: subtitles,
    audios: orderAudiobookFiles(audios),
    playlists: playlists,
    dictionaries: dictionaries,
    urls: urls,
    mangas: mangas,
    unsupportedMangas: unsupportedMangas,
    directories: directories,
    torrents: torrents,
    unknown: unknown,
    blurayDiscs: blurayDiscs.toList(),
    pureAudios: pureAudios,
    plugins: plugins,
    bookArchives: bookArchives,
  );
}

/// 词典管理页拖放专用分类：从拖入路径里挑出词典包（[kDictionarySurfaceDropExtensions]：
/// `.zip`/`.dsl`/`.mdx` 与 `.7z`/`.rar` 压缩包）以及同批拖入的 `.css` 样式附件，按
/// 「先词典包后 css」拼成可直接喂给词典导入器的路径列表。
///
/// 不走全局 [classifyDroppedFiles]：那里 `.rar` 归漫画、`.7z` 归书 / 漫画解包导入，而落在
/// 词典页的压缩包意图就是词典——是不是词典、是哪种词典由导入器解包后按内容判定，与
/// 「选文件」按钮同一条路（改动前拖 `.7z` / `.rar` 进来只回「本页面不支持」）。URL 不是
/// 本地文件，不收。纯函数，无副作用，便于单测。无词典包时返回空列表（即便夹带了 css
/// 也不导入——单独拖个 css 不构成一次导入，与文件选择器 [_importDictionaryFiles] 同语义）。
List<String> classifyDroppedFilesForDictionary(List<String> paths) {
  final List<String> packages = <String>[];
  final List<String> cssAttachments = <String>[];
  for (final String path in paths) {
    if (isImportableDropUrl(path)) continue;
    final String ext = _ext(path);
    if (kDictionarySurfaceDropExtensions.contains(ext)) {
      packages.add(path);
    } else if (ext == 'css') {
      cssAttachments.add(path);
    }
  }
  if (packages.isEmpty) return const <String>[];
  return <String>[...packages, ...cssAttachments];
}

/// 给一个视频挑配对字幕：按**文件名主干**（不含扩展名）大小写不敏感匹配，
/// 找不到返回 null。
///
/// 多个视频一起拖入时用它逐个配对——把同一条字幕挂到每一集比不挂更糟。单个视频
/// 的历史行为（直接取第一条字幕）由调用方保留，不走这里。
String? subtitleForVideoByStem(String videoPath, List<String> subtitles) {
  final String stem = p.basenameWithoutExtension(videoPath).toLowerCase();
  for (final String subtitle in subtitles) {
    if (p.basenameWithoutExtension(subtitle).toLowerCase() == stem) {
      return subtitle;
    }
  }
  return null;
}

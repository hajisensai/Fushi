/// 发现页下载物 → 导入计划的**纯分类**层：不碰 IO，输入是路径/文件清单，
/// 输出 sealed [DiscoveryImportPlan]。执行（真正调用各域导入器）在
/// `discovery_import_executor.dart`；分类规则全部可单测。
///
/// 扩展名集合一律引用各域已有的单一真相（`AudiobookStorage.audioExtensions` /
/// `TextToEpub.supportedExtensions`），不自造副本。
library;

import 'package:fushi_audio/fushi_audio_core.dart';

import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/media/audiobook/audiobook_subtitle_formats.dart';
import 'package:fushi_engine/media/audiobook/audiobook_subtitle_pick.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/utils/archive/archive_volumes.dart';

/// 字幕扩展名（带点，`p.extension` 的形状）：有声书字幕唯一真相源
/// [kAudiobookSubtitleExtensions] 的派生，不另写一份。
final Set<String> kDiscoverySubtitleExtensions = <String>{
  for (final String ext in kAudiobookSubtitleExtensions) '.$ext',
};

/// 需要先解压的压缩包扩展名。zip / 7z / rar 都由原生库 `fushi_compute` 解。分卷包的
/// 第一卷（`book.7z.001`）另由 [isDiscoveryArchivePath] 认，后续卷不算（随第一卷解开）。
const Set<String> kDiscoveryArchiveExtensions = <String>{'.zip', '.7z', '.rar'};

/// 漫画**图包**载体：整包交给 `MangaArchiveImporter`，不走通用解压器。
///
/// 为什么必须是独立一档、且判定要**排在** [isDiscoveryArchivePath] 之前：
/// `.rar`/`.zip` 同时落在通用压缩包集合里，先被通用解压器截胡的话，解出来的
/// 只是一堆散图，重分类只能走 `MangaImporter.importFromImageFolder`——**包内的
/// `.mokuro` OCR 层会被静默丢掉**，用户得到一部没有查词层的漫画，而且没有任何
/// 报错。`MangaArchiveImporter` 自己解包、自己找 sidecar，把整包给它才是完整路径。
///
/// 与 `kMangaCarrierFileExtensions`（手动导入对话框的选择器白名单）的差别：
/// 这里**不含** `.epub`/`.pdf`。发现页的 pdf 默认归小说域（`OpdsFileType` 亦然），
/// 在漫画域再认一次只会让同一个文件按用户当前所在页签进不同的库。用户下载时明说
/// 「当漫画导入」的走 [classifyMangaDocument]，不靠扩展名猜。
///
/// ## 已知限制：一个 `.zip`/`.rar` 里套着多卷 `.cbz`
///
/// 这种包会被整包交给 `MangaArchiveImporter`，而它按「一个包 = 一卷图」处理，
/// 包内全是 cbz 就抽不出页图，最终抛 `Manga image folder has no pages`——
/// 用户看到的是一句不知所云的失败，而不是导入 N 卷。
///
/// **刻意不在这里修**：手动导入对话框的 `mangaArchive` 分支对 `.zip` 走的是
/// 同一条路（`manga_import_dialog.dart`），也就是说这是
/// `MangaArchiveImporter` 既有的边界，不是本层引入的；在发现页单独绕开它，
/// 只会让同一个文件「手动导入失败、发现页导入成功」这样两条路径给出不同结果。
/// 真要修应当修在 `MangaArchiveImporter`（识别包内 cbz → 逐卷导入），
/// 那会同时惠及手动导入。OPDS 本身不产生这种包：它的 acquisition 链接
/// 一条就是一卷。多卷形态经 `classifyDiscoveryDirectory` 的 manga 分支
/// （torrent 下载一个装着若干 cbz 的文件夹）走得通。
const Set<String> kDiscoveryMangaArchiveExtensions = <String>{
  '.cbz',
  '.cbr',
  '.cb7',
  '.rar',
  '.zip',
};

/// 自动导入走不下去的稳定原因（UI 层负责翻译成用户文案）。
enum DiscoveryImportBlocker {
  /// 该媒体域认不出这个文件类型。
  unknownFileType,

  /// 有声书包里没有 EPUB/文本正文。
  ///
  /// 分类层已不再产出它：有字幕 + 音频、没有正文的包现在是
  /// [SubtitleAudiobookPlan]（独立字幕书）。保留枚举值给历史任务行的原因码。
  audiobookMissingText,

  /// 有声书包里没有字幕（对齐的必要输入——本仓有声书模型是字幕对齐驱动）。
  ///
  /// 分类层产出的是 [TranscribeAudiobookPlan]；本原因码由**执行转录的宿主**在
  /// 「不自动转录」（自动转录总开关关 / 没有正文且「没有正文也转录」子开关关 /
  /// 本机没有 ASR / 无头服务端）时抛出，含义不变。
  audiobookMissingSubtitle,

  /// 有声书包里没有音频。
  audiobookMissingAudio,

  /// 有声书包里的正文与库中已有书同名。自动入库不会把音频附着到既有书
  /// （换音频/换字幕是有损操作，交互入口是有声书导入对话框），要用户手动
  /// 关联（BUG-2775）。
  audiobookBookAlreadyInLibrary,

  /// 游戏包里找不到可执行文件。
  gameNoExecutable,

  /// 历史原因码，新代码不再产生：RAR 曾经要靠外部 7-Zip 命令行、本机没有时报它。RAR 现在与
  /// zip / 7z 一样由原生库解（五端都有）。原因码按名字落库 / 上报，旧记录还要认得出，所以不删。
  archiveToolMissing,

  /// 解压失败（损坏 / 不安全的条目路径 / 超限等）。
  archiveExtractionFailed,

  /// 分类出来了，但执行这一步的宿主没有对应的能力（宿主装配里该能力位不适用，如
  /// 没有游戏库；或能力的原生库加载不了，如 PDFium）。换一个有该能力的宿主或本机下载即可。
  unsupportedOnThisHost,

  /// 加密包没拿到口令（用户取消口令对话框，或宿主不能交互，如无头服务端）。
  /// 追加在末尾：原因码按名字落库 / 上报，不改既有值的位置。
  archivePasswordRequired,

  /// 分卷包拼不全（缺卷，或拿到的不是第一卷 `.001`）。追加在末尾，理由同上。
  archiveVolumesMissing,

  /// 历史原因码，新代码不再产生（本机 7-Zip 版本过旧、解不了 RAR），理由同
  /// [archiveToolMissing]。
  archiveToolOutdated,

  /// 文档本身打不开（PDF 损坏 / 加密 / 没有页，EPUB / 漫画图包损坏或没有可用的页）：内容问题，重试也不会好。追加在末尾，理由同上。
  documentUnreadable,

  /// 用户选了「当漫画导入」，内容却不是漫画（EPUB 里是文字正文）：改当书导入即可。追加在
  /// 末尾，理由同上。
  notManga,
}

/// 自动导入被挡下（分类不出/解压工具缺失/解压失败）。队列把它落成任务
/// failed；[blocker] 是稳定原因码，UI 层翻译。
class DiscoveryImportBlockedException implements Exception {
  const DiscoveryImportBlockedException(this.blocker, [this.detail]);

  final DiscoveryImportBlocker blocker;
  final String? detail;

  @override
  String toString() =>
      'DiscoveryImportBlockedException(${blocker.name}'
      '${detail == null ? '' : ': $detail'})';
}

sealed class DiscoveryImportPlan {
  const DiscoveryImportPlan();
}

/// 直接导入一个 EPUB。
final class ImportEpubPlan extends DiscoveryImportPlan {
  const ImportEpubPlan(this.filePath);
  final String filePath;
}

/// 文本先转 EPUB 再导入。
final class ConvertTextPlan extends DiscoveryImportPlan {
  const ConvertTextPlan(this.filePath);
  final String filePath;
}

/// PDF 走独立 PdfImporter。
final class ImportPdfPlan extends DiscoveryImportPlan {
  const ImportPdfPlan(this.filePath);
  final String filePath;
}

/// 压缩包：先解压，再对解出的文件树按同域重新分类。
final class ExtractArchivePlan extends DiscoveryImportPlan {
  const ExtractArchivePlan(this.archivePath);
  final String archivePath;
}

/// 漫画图包整包导入（cbz/cbr/cb7/rar/zip）。
///
/// 刻意**不**复用 [ExtractArchivePlan]：漫画包的解压必须由
/// `MangaArchiveImporter` 做，它会识别包内的 `.mokuro` OCR sidecar 并把页图
/// 铺成 mokuro 卷目录；通用解压器解出来的散图丢掉了这一层。
final class ImportMangaArchivePlan extends DiscoveryImportPlan {
  const ImportMangaArchivePlan(this.archivePath);
  final String archivePath;
}

/// PDF 逐页栅格化成一卷漫画（用户选了「当漫画导入」）。
final class ImportMangaPdfPlan extends DiscoveryImportPlan {
  const ImportMangaPdfPlan(this.filePath);
  final String filePath;
}

/// 有声书对齐导入：正文（EPUB 或可转文本）+ 字幕 + 音频。
final class AlignAudiobookPlan extends DiscoveryImportPlan {
  const AlignAudiobookPlan({
    required this.contentPath,
    required this.subtitlePath,
    required this.audioPaths,
  });

  final String contentPath;
  final String subtitlePath;
  final List<String> audioPaths;
}

/// 独立字幕书：有字幕 + 音频、没有正文。由字幕行生成 EPUB 当正文（与书导入
/// 对话框「只选字幕」同一条路，见 `standalone_subtitle_book.dart`）。
final class SubtitleAudiobookPlan extends DiscoveryImportPlan {
  const SubtitleAudiobookPlan({
    required this.subtitlePath,
    required this.audioPaths,
  });

  final String subtitlePath;
  final List<String> audioPaths;
}

/// 只有音频（可能带正文）、没有字幕：先设备端转录出字幕，再按有没有正文走
/// [AlignAudiobookPlan] 或 [SubtitleAudiobookPlan]。转录要几个小时，执行它的
/// 宿主负责排进后台队列，而不是在导入这一步里同步跑完。
final class TranscribeAudiobookPlan extends DiscoveryImportPlan {
  const TranscribeAudiobookPlan({
    required this.audioPaths,
    this.contentPath,
    this.download,
  });

  final List<String> audioPaths;
  final String? contentPath;

  /// 这些音频是下载的哪个条目；null = 不是从发现页下载来的。入库推迟到转录之后，来源得
  /// 跟着任务走。
  final DiscoveryResourceItem? download;

  TranscribeAudiobookPlan withDownload(DiscoveryResourceItem? item) =>
      TranscribeAudiobookPlan(
        audioPaths: audioPaths,
        contentPath: contentPath,
        download: item,
      );
}

/// 登记游戏 exe 进库。
final class RegisterGameExesPlan extends DiscoveryImportPlan {
  const RegisterGameExesPlan(this.exePaths);
  final List<String> exePaths;
}

/// 多个子计划（小说包里若干本书）。
final class MultiPlan extends DiscoveryImportPlan {
  const MultiPlan(this.children);
  final List<DiscoveryImportPlan> children;
}

/// 自动导入走不下去。
final class UnsupportedPlan extends DiscoveryImportPlan {
  const UnsupportedPlan(this.blocker);
  final DiscoveryImportBlocker blocker;
}

String _ext(String path) {
  final int dot = path.lastIndexOf('.');
  if (dot < 0 || dot < path.lastIndexOf('/') || dot < path.lastIndexOf('\\')) {
    return '';
  }
  return path.substring(dot).toLowerCase();
}

bool _isText(String path) {
  final String ext = _ext(path);
  return ext.isNotEmpty &&
      TextToEpub.supportedExtensions.contains(ext.substring(1));
}

bool _isAudio(String path) =>
    AudiobookStorage.audioExtensions.contains(_ext(path));

bool _isSubtitle(String path) =>
    kDiscoverySubtitleExtensions.contains(_ext(path));

/// 是否需要先解压。
bool isDiscoveryArchivePath(String path) =>
    kDiscoveryArchiveExtensions.contains(_ext(path)) ||
    isFirstSplitArchiveVolume(path);

/// 是否是漫画图包载体。
bool isDiscoveryMangaArchivePath(String path) =>
    kDiscoveryMangaArchiveExtensions.contains(_ext(path));

/// 下载时能不能给出「当漫画导入」：文件是 EPUB（含 Kindle 容器）或 PDF。
///
/// [listedAs]：不分内容、按页签列目录的来源（AList）传当前页签。用户在漫画页里点这份
/// 文件的下载，要的就是漫画——漫画域的分类器又不认这两种扩展名，不算作已选就必然以
/// 「认不出文件类型」失败。
DiscoveryMangaOption discoveryMangaOptionFor(
  String fileName, {
  DiscoveryMediaKind? listedAs,
}) {
  if (!isEpubContainerPath(fileName) && _ext(fileName) != '.pdf') {
    return DiscoveryMangaOption.unavailable;
  }
  return listedAs == DiscoveryMediaKind.manga
      ? DiscoveryMangaOption.chosen
      : DiscoveryMangaOption.offered;
}

/// 用户选了「当漫画导入」的那一份怎么入库。EPUB 交给 `MangaArchiveImporter`（它自己核
/// 是不是纯图，文字书会以明确原因失败），PDF 逐页栅格化。
DiscoveryImportPlan classifyMangaDocument(String filePath) {
  if (isEpubContainerPath(filePath)) return ImportMangaArchivePlan(filePath);
  if (_ext(filePath) == '.pdf') return ImportMangaPdfPlan(filePath);
  return const UnsupportedPlan(DiscoveryImportBlocker.unknownFileType);
}

/// 单个下载文件的分类入口。[subtitleLangCode] 见 [classifyDiscoveryDirectory]。
DiscoveryImportPlan classifyDiscoveryFile(
  DiscoveryMediaKind kind,
  String filePath, {
  required String subtitleLangCode,
}) {
  // 漫画载体必须**先于**通用解压判定：`.rar`/`.zip` 两边都命中，被通用
  // 解压器截胡就会丢掉包内的 `.mokuro` OCR 层（见
  // [kDiscoveryMangaArchiveExtensions] 的注释）。
  if (kind == DiscoveryMediaKind.manga &&
      isDiscoveryMangaArchivePath(filePath)) {
    return ImportMangaArchivePlan(filePath);
  }
  if (isDiscoveryArchivePath(filePath)) return ExtractArchivePlan(filePath);
  switch (kind) {
    case DiscoveryMediaKind.novel:
      final String ext = _ext(filePath);
      if (isEpubContainerPath(filePath)) return ImportEpubPlan(filePath);
      if (ext == '.pdf') return ImportPdfPlan(filePath);
      if (_isText(filePath)) return ConvertTextPlan(filePath);
      return const UnsupportedPlan(DiscoveryImportBlocker.unknownFileType);
    case DiscoveryMediaKind.audiobook:
      // 单文件同样凑不齐「正文 + 字幕 + 音频」，但缺的是哪一样取决于它本身是
      // 什么：孤立的 m4b 缺的是字幕而不是音频。交给同一套判据分流，避免这里
      // 用一个固定 blocker 谎报原因（用户看到的补救提示据此分支）。
      return classifyDiscoveryDirectory(kind, <String>[
        filePath,
      ], subtitleLangCode: subtitleLangCode);
    case DiscoveryMediaKind.game:
      if (_ext(filePath) == '.exe') {
        return RegisterGameExesPlan(<String>[filePath]);
      }
      return const UnsupportedPlan(DiscoveryImportBlocker.unknownFileType);
    case DiscoveryMediaKind.manga:
      // 图包载体已在函数开头拦下；走到这里的是单张图片/未知类型。
      // 在线漫画**追更**仍走 Mihon/mokuro 链路，与这里的整卷图包导入是两回事。
      return const UnsupportedPlan(DiscoveryImportBlocker.unknownFileType);
  }
}

/// 解压后的文件树分类（[filePaths] 为递归文件清单，绝对路径）。
///
/// [fileSizes] 供游戏 exe 启发式挑主程序（字节数，缺省时全按 0）。
///
/// [subtitleLangCode]：有声书有几份字幕时优先带这个学习语言标记的（如 `ja` 认
/// `book.ja.srt` / `book.jpn.srt`），别的语言的不挑；规则见 [pickAudiobookSubtitle]。
/// 必填、没有默认值：每个宿主都要显式传学习语言（`kLearningLanguageCode`），漏传
/// 不能静默退化成「没有语言偏好」（`Book.en.srt` 按字典序赢过 `Book.ja.srt`）。
DiscoveryImportPlan classifyDiscoveryDirectory(
  DiscoveryMediaKind kind,
  List<String> filePaths, {
  Map<String, int> fileSizes = const <String, int>{},
  required String subtitleLangCode,
}) {
  // 文件系统的枚举顺序不是稳定输入：`Directory.list` 明说不保证顺序，
  // NTFS 实际按名字返回、ext4 是目录哈希序。而本函数的输出顺序是**用户可见**的：
  // [MultiPlan] 的子计划顺序决定「逐本导入」的进度显示与落库次序，
  // 有声书的 content/subtitle 又是「清单里第一个匹配」。所以在入口把清单
  // 归一成路径字典序，让同一个包在任何平台、任何文件系统上导出同一个结果。
  final List<String> paths = List<String>.of(filePaths)..sort();
  switch (kind) {
    case DiscoveryMediaKind.novel:
      final List<DiscoveryImportPlan> children = <DiscoveryImportPlan>[
        for (final String path in paths)
          if (isEpubContainerPath(path))
            ImportEpubPlan(path)
          else if (_ext(path) == '.pdf')
            ImportPdfPlan(path)
          else if (_isText(path))
            ConvertTextPlan(path),
      ];
      if (children.isEmpty) {
        return const UnsupportedPlan(DiscoveryImportBlocker.unknownFileType);
      }
      if (children.length == 1) return children.single;
      return MultiPlan(children);
    case DiscoveryMediaKind.audiobook:
      String? content;
      final List<String> subtitles = <String>[];
      final List<String> audio = <String>[];
      for (final String path in paths) {
        if (content == null && isEpubContainerPath(path)) {
          content = path;
        } else if (_isSubtitle(path)) {
          subtitles.add(path);
        } else if (_isAudio(path)) {
          audio.add(path);
        }
      }
      // 几份字幕时按有声书字幕的唯一规则挑（与 Audiobookshelf / 本机导入同一条）：
      // 跟音频同名的、学习语言标记的优先；每个音轨各一份 / 只有别的语言的 → 挑不准，
      // 当作没有字幕（转录），不再拿字典序第一份去当整本书的时间轴。
      // 这里没有用户可问：不够确定的推荐（多音轨 + 一份对不上名字的字幕）也照用，
      // 不用它就只能白跑几个小时转录；分轨字幕在规则里已经排除。
      final AudiobookSubtitlePick? subtitlePick = pickAudiobookSubtitle(
        audioNames: audio,
        subtitleNames: subtitles,
        langCode: subtitleLangCode,
      );
      final String? subtitle = subtitlePick == null
          ? null
          : subtitles[subtitlePick.index];
      // EPUB 优先当正文；没有 EPUB 再退纯文本。
      if (content == null) {
        for (final String path in paths) {
          if (_isText(path)) {
            content = path;
            break;
          }
        }
      }
      if (audio.isEmpty) {
        return const UnsupportedPlan(
          DiscoveryImportBlocker.audiobookMissingAudio,
        );
      }
      // 自然序：`Part 2` 必须排在 `Part 10` 前。多文件在播放与转录里都被拼成
      // 一条时间轴，字符串序会把正文拼乱。顺序只由 orderAudiobookFiles 定；这里是
      // 种子 / 解出的压缩包这棵目录树，分碟目录（`CD1/` `CD2/`）按目录先后，不交错。
      final List<String> ordered = orderAudiobookFiles(
        audio,
        layout: AudioIntakeLayout.folderTree,
      );
      if (subtitle == null) {
        return TranscribeAudiobookPlan(
          audioPaths: ordered,
          contentPath: content,
        );
      }
      if (content == null) {
        return SubtitleAudiobookPlan(
          subtitlePath: subtitle,
          audioPaths: ordered,
        );
      }
      return AlignAudiobookPlan(
        contentPath: content,
        subtitlePath: subtitle,
        audioPaths: ordered,
      );
    case DiscoveryMediaKind.game:
      final String? exe = pickGalgameMainExe(paths, fileSizes: fileSizes);
      if (exe == null) {
        return const UnsupportedPlan(DiscoveryImportBlocker.gameNoExecutable);
      }
      return RegisterGameExesPlan(<String>[exe]);
    case DiscoveryMediaKind.manga:
      // 文件树里的每个图包各自成一卷（种子形态：一个文件夹装若干 cbz）。
      // 这里**不**处理「一堆散图直接躺在目录里」——那需要目录根路径，而本函数
      // 只拿得到文件清单；散图目录的导入走手动导入对话框的 folder 入口。
      final List<DiscoveryImportPlan> volumes = <DiscoveryImportPlan>[
        for (final String path in paths)
          if (isDiscoveryMangaArchivePath(path)) ImportMangaArchivePlan(path),
      ];
      if (volumes.isEmpty) {
        return const UnsupportedPlan(DiscoveryImportBlocker.unknownFileType);
      }
      if (volumes.length == 1) return volumes.single;
      return MultiPlan(volumes);
  }
}

/// 安装器/运行库一眼假的 exe 名（含即排除）。
final RegExp _kAuxExePattern = RegExp(
  r'(unins|setup|install|update|patch|vcredist|dxsetup|directx|dotnet|redist|'
  r'crashreport|unitycrash|config$|settings$)',
  caseSensitive: false,
);

/// 从解压树里挑游戏主程序：剔除辅助 exe → 目录层级浅者优先 → 同层取最大。
/// 全被剔除时退回全量再按同规则挑（配置器命名的游戏本体不至于漏掉）。
String? pickGalgameMainExe(
  List<String> filePaths, {
  Map<String, int> fileSizes = const <String, int>{},
}) {
  final List<String> exes = <String>[
    for (final String path in filePaths)
      if (_ext(path) == '.exe') path,
  ];
  if (exes.isEmpty) return null;

  List<String> candidates = <String>[
    for (final String path in exes)
      if (!_kAuxExePattern.hasMatch(_baseNameNoExt(path))) path,
  ];
  if (candidates.isEmpty) candidates = exes;

  int depthOf(String path) => '/'.allMatches(path.replaceAll('\\', '/')).length;
  final int minDepth = candidates
      .map(depthOf)
      .reduce((int a, int b) => a < b ? a : b);
  candidates = <String>[
    for (final String path in candidates)
      if (depthOf(path) == minDepth) path,
  ];
  // 同层同大小时再按路径定二：只比大小的话平局落回输入清单顺序，
  // 而输入清单可能直接来自文件系统枚举（本函数也被外部直接调用）。
  candidates.sort((String a, String b) {
    final int bySize = (fileSizes[b] ?? 0).compareTo(fileSizes[a] ?? 0);
    return bySize != 0 ? bySize : a.compareTo(b);
  });
  return candidates.first;
}

String _baseNameNoExt(String path) {
  final String normalized = path.replaceAll('\\', '/');
  final String base = normalized.substring(normalized.lastIndexOf('/') + 1);
  final int dot = base.lastIndexOf('.');
  return dot < 0 ? base : base.substring(0, dot);
}

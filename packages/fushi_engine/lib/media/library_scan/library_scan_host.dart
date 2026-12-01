/// 来源库扫描引擎的宿主端口（架构重构 E1）。
///
/// 扫描管线（列目录 → 过滤 → 归类 → 去重 / 搬家 → 入库 → 归组 → 缺失对账 → 收尾）只有
/// 一份实现：`source_library_scanner.dart`。app 与无头服务端各自实现 [LibraryScanHost]
/// 注入平台相关的部分——网络传输、iOS 书签访问、扫描进度 UI、PDF 栅格化、音乐 / 游戏库、
/// 盘面图、入库后增强的调度——扫描判据与落库一律在引擎里，两个宿主不再各写一套。
///
/// 可选能力用可空端口表达：null = 本宿主没有这项能力，扫描器按「没有」走（例如没有
/// [LibraryScanHost.pdf] 的宿主不把 `.pdf` 当书 / 漫画卷，没有
/// [LibraryScanHost.pureAudio] 的宿主不收集视频来源里的纯音频）。
library;

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/epub/book_title_conflict.dart'
    show DuplicatePolicy;
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart'
    show LibraryPruneThreshold;
import 'package:fushi_engine/media/source_library/source_library_row.dart';

/// 扫描为什么没跑（[SourceScanSummary.blocked]）；文案由宿主给（[LibraryScanHost.blockedMessage]）。
enum SourceScanBlock {
  /// 等锁期间来源行被删了。
  sourceRemoved('source_removed'),

  /// 视频来源的扫描 / 刮削门被刮削维护占着。
  videoScrapeMaintenance('video_scrape_maintenance');

  const SourceScanBlock(this.wireValue);

  /// 稳定的机器可读值（ctl / 服务端回包里用）。
  final String wireValue;
}

/// 扫描的每来源互斥锁与进度（app 是来源页的占用表，服务端是不报进度的锁）。
abstract interface class SourceScanActivityPort {
  /// 持有 [sourceId] 的锁执行 [operation]；同一来源正被别的入口扫时先等它。
  Future<T> run<T>(int sourceId, Future<T> Function() operation);

  /// 列目录进度：开始列 [dirPath] 时，此前累计找到 [filesFound] 个文件。
  void reportListing(int sourceId, String dirPath, int filesFound);

  /// 导入阶段开始，共 [total] 条要逐条走。
  void beginImport(int sourceId, int total);

  /// 导入阶段开始处理 [path]。
  void reportImportItem(int sourceId, String path);
}

/// 不报进度的每来源互斥锁（无头宿主用）：同一来源的扫描排队，不同来源互不等。
class SourceScanLocks implements SourceScanActivityPort {
  final Map<int, Future<void>> _tails = <int, Future<void>>{};

  @override
  Future<T> run<T>(int sourceId, Future<T> Function() operation) async {
    final Future<void> previous = _tails[sourceId] ?? Future<void>.value();
    final Future<T> result = previous.then((_) => operation());
    final Future<void> tail = result.then<void>((_) {}, onError: (Object _) {});
    _tails[sourceId] = tail;
    try {
      return await result;
    } finally {
      if (identical(_tails[sourceId], tail)) _tails.remove(sourceId);
    }
  }

  @override
  void reportListing(int sourceId, String dirPath, int filesFound) {}

  @override
  void beginImport(int sourceId, int total) {}

  @override
  void reportImportItem(int sourceId, String path) {}
}

/// 一个来源打开后的文件系统：[files] 是条目所在的命名空间（SFTP 视频 / 音乐来源换成
/// `sftp://` 稳定地址），[scanRoot] 是同一命名空间里的来源根，[close] 收尾时调一次。
typedef OpenedSourceFileSystem = ({
  SourceFileSystem files,
  String scanRoot,
  Future<void> Function() close,
});

/// 来源的传输：按来源行打开文件系统（本地 / 网络、凭据、命名空间都由宿主决定）。
abstract interface class SourceTransportPort {
  /// 打开 [source] 的文件系统。[streamNamespace] 为 true 时条目要换进可原地流播的
  /// 命名空间（视频 / 音乐）。[onUnreadableDirectory] / [onDirectoryListed] 原样交给
  /// 列目录（本地传输用它们跳过读不了的子目录、报列目录进度）。
  Future<OpenedSourceFileSystem> open(
    SourceLibraryRow source, {
    required bool streamNamespace,
    void Function(String dirPath, Object error)? onUnreadableDirectory,
    SourceListingProgressCallback? onDirectoryListed,
  });

  /// 把调用方注入的 [fs]（测试替身 / 「仅此一次」导入的现成文件系统）按同一规则映射进
  /// 命名空间；不由本端口打开，也不由它关闭。
  OpenedSourceFileSystem adopt(
    SourceLibraryRow source,
    SourceFileSystem fs, {
    required bool streamNamespace,
  });
}

/// 只认本地来源的传输（无头宿主用）：网络来源如实拒绝。
class LocalOnlySourceTransport implements SourceTransportPort {
  const LocalOnlySourceTransport();

  @override
  Future<OpenedSourceFileSystem> open(
    SourceLibraryRow source, {
    required bool streamNamespace,
    void Function(String dirPath, Object error)? onUnreadableDirectory,
    SourceListingProgressCallback? onDirectoryListed,
  }) async {
    if (source.transport != 'local') {
      throw UnsupportedError(
        'transport "${source.transport}" is not available on this host',
      );
    }
    return (
      files: LocalSourceFileSystem(
        onUnreadableDirectory: onUnreadableDirectory,
        onDirectoryListed: onDirectoryListed,
      ),
      scanRoot: source.rootPath,
      close: () async {},
    );
  }

  @override
  OpenedSourceFileSystem adopt(
    SourceLibraryRow source,
    SourceFileSystem fs, {
    required bool streamNamespace,
  }) => (files: fs, scanRoot: source.rootPath, close: () async {});
}

/// PDF 导入（逐页栅格化要 pdfium，由宿主实现）。
abstract interface class PdfImportPort {
  /// 把 [filePath] 当一本 PDF 书导入，返回 bookKey；重名按 [policy]。
  Future<String> importBook({
    required FushiDatabase db,
    required String filePath,
    required String fileName,
    required String title,
    required int sourceId,
    required DuplicatePolicy policy,
  });

  /// 受管内容丢了：按原件 [filePath] 原地重建 [extractDir]。
  Future<({int pageCount, String? coverRel})> rebuildBookDirInPlace({
    required String filePath,
    required String extractDir,
  });

  /// 把 [pdfPath] 当一卷漫画导入，返回 bookKey。
  Future<String> importManga({
    required FushiDatabase db,
    required String pdfPath,
    required String fileName,
    required String title,
    required int sourceId,
    required DuplicatePolicy policy,
  });
}

/// 视频来源里的纯音频交给音乐库（app 的音乐模块）。返回登记失败的说明（进部分失败）。
abstract interface class PureAudioHandoffPort {
  /// 本地视频来源：登记 / 对账自动音乐来源。
  Future<List<String>> adoptLocal({
    required SourceLibraryRow owner,
    required bool reconcile,
    required bool oneShot,
    required List<String> audioPaths,
    required List<String> videoMediaDirs,
    required List<String> videoFilePaths,
  });

  /// 网络视频来源：登记同一台服务器上的网络音乐来源（不对账）。
  Future<List<String>> adoptRemote({
    required SourceLibraryRow videoSource,
    required String scanRoot,
    required List<String> audioPaths,
    required List<String> videoMediaDirs,
    required List<String> videoFilePaths,
  });
}

/// 宿主代扫一个来源的结果：本轮新增数、发现的路径与错误；来源行的扫描结果由引擎统一
/// 回写。
class DelegatedScanOutcome {
  const DelegatedScanOutcome({
    required this.imported,
    this.discovered = const <String>[],
    this.error,
    this.afterCommit,
  });

  final int imported;
  final List<String> discovered;
  final String? error;

  /// 引擎把扫描结果写回来源行**之后**调一次（宿主的收尾：游戏库缓存重载等要看到写回后
  /// 的来源行）；null = 没有收尾。
  final void Function()? afterCommit;
}

/// 由宿主自己实现扫描的种类（音乐走 Rust 胖核心、游戏走游戏库仓储，都在 app）。
/// [fs] 是调用方注入的文件系统（测试 / 一次性导入），null = 按来源行自己打开。
typedef DelegatedSourceScan =
    Future<DelegatedScanOutcome> Function(
      SourceLibraryRow source,
      SourceFileSystem? fs,
    );

/// 扫描后对「行还在、源文件已消失」的条目做对账时的护栏设置（缺失策略为
/// [SourceMissingPolicy.prune] 的种类才用到）。
class SourceMissingPrune {
  const SourceMissingPrune({
    this.enabled = true,
    this.threshold = const LibraryPruneThreshold(),
    this.force = false,
  });

  /// 关掉只是不做清理，导入行为不变。
  final bool enabled;
  final LibraryPruneThreshold threshold;

  /// 越过护栏阈值也照删（危险：库根整体不可达时会批量误删）。
  final bool force;
}

/// 扫描引擎的宿主。
abstract interface class LibraryScanHost {
  /// 这是哪个宿主：缺失策略、已接的种类都按它从种类登记里取。
  LibraryHost get host;

  /// 每来源互斥锁与进度。
  SourceScanActivityPort get activity;

  /// 按来源行打开文件系统。
  SourceTransportPort get transport;

  /// 每次扫描拿到锁之后先做一次（清以前进程被杀留下的临时来源 / 目录）。
  Future<void> beforeScan();

  /// 本地来源在沙盒外时先激活访问（iOS 书签，BUG-3697）；读不了返回原因，整次扫描以它收尾。
  Future<String?> ensureSourceAccess(SourceLibraryRow source);

  /// [block] 的说明文案（宿主语言）。
  String blockedMessage(SourceScanBlock block);

  /// 由宿主自己实现扫描的种类；返回 null = 本宿主不扫这个种类。
  DelegatedSourceScan? delegatedScanner(SourceLibraryKind kind);

  /// PDF 导入；null = 本宿主不收 PDF（书 / 漫画来源里的 `.pdf` 不进计划）。
  PdfImportPort? get pdf;

  /// 纯音频交给音乐库；null = 视频来源不收集纯音频。
  PureAudioHandoffPort? get pureAudio;

  /// 把盘里的盘面图登记成合集封面 / 盘面图；null = 不登记。
  Future<void> Function(int collectionId, String discRootPath)?
  get applyDiscArtwork;

  /// 视频归组完成（[collectionIds] = 本轮新建 / 更新的合集）：宿主排入库后的增强
  /// （AI 排序、AI 整理）。
  void onVideoGrouped(List<int> collectionIds);

  /// 首选字幕语言（语言标签 `ja` / `zh-Hant` …；空串 = 未知 / 自动）。扫描给视频挑同名
  /// 外挂字幕（与播放器同一条规则 `pickSidecar`：标记对上的先、无标记的次、别的语言不挂）、
  /// 给有声书挑字幕都按它排序；有声书在它为空时退到学习语言（`kLearningLanguageCode`）。
  /// app 给偏好（字幕工作台默认语言 > 默认内容语言），服务端给配置 `subtitle_language`。
  String get preferredSubtitleLanguage;

  /// 缺失对账的护栏。
  SourceMissingPrune get prune;

  /// 库里无来源（`sourceId` 为空）的同名书 / 漫画行能否被来源扫描认领回本来源。
  ///
  /// 无头服务端为 true：旧版服务端扫描进来的书没记来源，只能靠重扫按「标题 + 源文件名」
  /// 回填。app 为 false：app 的来源扫描从一开始就写 `sourceId`，无来源的行是**手动导入**
  /// 的书，不该被某个来源抢走。
  bool get claimsUnsourcedRows;
}

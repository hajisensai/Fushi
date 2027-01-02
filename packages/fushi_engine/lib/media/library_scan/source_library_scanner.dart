// TODO-817 M1b source-library scanner: scans one source library (local folder
// root, row = SourceLibraryRow) into many books/videos, backfilling sourceId on
// insert, then writes the media-count / scan-time / scan-error back onto the
// MediaSources table.
//
// [planScanFromFileList] is a pure function (no IO): it takes a SourceFileEntry
// list and classifies into epub / video / subtitle, associating each video with
// its same-stem sidecar subtitle via the existing sidecar pure function.
// [SourceLibraryScanner.scan] is the thin IO orchestration: list via
// SourceFileSystem (M1b wires only LocalSourceFileSystem) -> planScanFromFileList
// -> reuse existing importers (EpubImporter.importFromPath /
// VideoLibraryIntake.admitLocalFiles) with sourceId -> updateMediaSourceScanResult.
//
// 架构重构 E1：本扫描器在 fushi_engine，app 与无头服务端共用这一份实现；平台相关的
// 部分（网络传输与凭据、iOS 书签、进度 UI、PDF 栅格化、音乐 / 游戏库、盘面图、入库后
// 增强的调度）由宿主经 [LibraryScanHost] 注入（library_scan_host.dart）。按种类的取舍
// （是否本宿主可扫、缺失策略、可用传输）一律取自 fushi_core 的种类登记 [SourceLibraryKind]。
//
// TODO-1274: network transports are resolved by the host ([SourceTransportPort]);
// remote files are downloaded via copyToLocal before import.
//
// 网络来源三域现状：
// - book：三 transport 全通（远端 EPUB copyToLocal 下载后导入；同名字幕 + 音频
//   sidecar 同样先下到临时盘再升级成有声书，与本地同一个对齐落库 service）。
// - manga：三 transport 全通，`.mokuro` / 压缩包 / 纯页图目录三种卷都收
//   （[_importMangaRemote]：先按标题做去重预检，未命中才整卷镜像到临时目录，
//   交给既有 MangaImporter——落库产物与本地导入逐字节同构）。纯页图目录的归卷
//   规则与本地同一份 [planMangaFolders]，只是按 URL 路径语义计算。
// - video：SFTP / WebDAV / AList（按流媒体书原地入库，播放走既有 stream 通道 +
//   打开时按 sourceId 现解析：WebDAV 的 Basic 认证、AList 的签名直链、SFTP 的
//   回环中继地址，见 source_stream_headers.dart / sftp_stream_source.dart）；
//   FTP 读不了区间、拖不了进度条，仍拒绝。

import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart' show MapEquality;
import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import 'package:crypto/crypto.dart' show sha256;
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show
        kSubtitleScriptSniffRemoteBytes,
        listSidecarSubtitles,
        pickSidecar,
        pickSidecarWithScriptSniff,
        sidecarSubtitlesNeedingScriptSniff;
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/storage/download_save_root.dart'
    show isSourceIncomingPath;
import 'package:fushi_engine/epub/book_content_restore.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart'
    show deleteEpubImageIndexCache;
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/epub/epub_parser.dart' show EpubParser;
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart';
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart'
    show CueFileSplitFailed;
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show kLearningLanguageCode;
import 'package:fushi_engine/media/import/import_carrier.dart';
import 'package:fushi_engine/media/import/sidecar_finder.dart';
import 'package:fushi_engine/media/media_extensions.dart';
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart';
import 'package:fushi_engine/media/video/disc/disc_library_import.dart';
import 'package:fushi_engine/media/video/dvd/dvd_disc.dart';
import 'package:fushi_engine/media/manga/manga_archive_importer.dart';
import 'package:fushi_engine/media/manga/manga_archive_probe.dart';
import 'package:fushi_engine/utils/archive/archive_passwords.dart'
    show StoredOnlyArchivePasswords;
import 'package:fushi_engine/media/manga/manga_folder_plan.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/manga/manga_page_identity.dart'
    show mangaPageId;
import 'package:fushi_engine/media/manga/manga_storage.dart'
    show MangaImportException, MangaStorage;
import 'package:fushi_engine/media/manga/mokuro_legacy_html.dart'
    show
        isMokuroLegacyHtmlPath,
        kMokuroLegacyOcrDirName,
        legacyMokuroImageDir,
        legacyMokuroOcrDir,
        legacyMokuroRoot;
import 'package:fushi_engine/media/manga/mokuro_payload.dart'
    show
        MokuroImage,
        MokuroPayload,
        joinMokuroPageRoot,
        mokuroPageRootCandidates,
        parseMangaJson,
        parseMokuro,
        resolveMokuroPageRoot;
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart'
    show MangaOcrPageFile, enumerateMangaPages, kMangaOcrOutDirName;
import 'package:fushi_engine/media/source_library/book_library_prune.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/system_junk_entries.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath, sourceEntryBasename;
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi_engine/media/video/strm_file.dart' show kStrmExtension;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/collections/book_series_grouper.dart';
import 'package:fushi_engine/media/video/video_folder_group_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_metadata_indexer.dart';
import 'package:meta/meta.dart' show immutable, visibleForTesting;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/library_scan/audiobook_source_scan.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/playlist_scan.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart'
    show LibraryPruneReport;
import 'package:fushi_engine/media/video/stream_video_spec.dart';
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:fushi_engine/media/video/video_library_import.dart';
import 'package:fushi_engine/media/source_library/source_dismissals.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_library_prune.dart'
    show pruneMissingVideoRows, syncVideoSourceMembers;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';

export 'package:fushi_engine/media/library_scan/library_scan_host.dart'
    show SourceScanBlock;

/// 书文件扩展名（小写、不带点）。
///
/// `pdf` 在列：PDF 是 `EpubBooks.format` 的三种书身份之一，单本导入对话框一直认
/// 它（`ImportCarrier.pdf` → `PdfImporter`）。此前这份扫描白名单只有 `epub`，于是
/// 「导入文件夹」把目录里每一份 PDF 静默跳过——不报错、不计数，看起来像扫描漏掉了
/// 文件（用户实报）。导入分流见 [SourceLibraryScanner._importBooks]。
///
/// EPUB 那一段取自 [kEpubContainerExtensions]（含 Kindle 书），不手抄。
final Set<String> kScanBookExtensions = <String>{
  ...kEpubContainerExtensionsNoDot,
  'pdf',
};

/// 漫画 manifest 扩展名白名单（小写、不带点）。页图目录不靠扩展名代表整卷，
/// 由 [planScanFromFileList] 按目录结构另行归组。
const Set<String> kScanMangaExtensions = <String>{'mokuro'};

/// 漫画来源里「单文件即一卷」的载体扩展名（小写、不带点）：`.cbz` / `.zip` /
/// `.rar` / `.cbr` / `.cb7` / `.epub` / `.pdf`。
///
/// 从 [kMangaCarrierFileExtensions]（压缩包段取自引擎 [kMangaArchiveFileExtensions]）
/// 派生，不再手抄：此前这里只抄了 7-Zip 那一路的 `rar` / `cbr` / `cb7`，漫画来源
/// 里最常见的 `.cbz` / `.zip` 卷被静默跳过，显示「0 卷」，而手动导入同一批文件
/// 完全正常。`.mokuro` 不在这里，它有自己的 [kScanMangaExtensions] 分支。
///
/// 只在漫画来源里生效（[planScanFromFileList] 的 `mangaRootPath` 非空）：`.epub` /
/// `.pdf` 在书籍来源里是书，不能被漫画分支抢走。`.zip` / `.epub` 光看扩展名分不清
/// 是不是页图包，导入时再用与手动导入同一份 [classifyImportCarrier] 开包定性。
final Set<String> kScanMangaCarrierExtensions = <String>{
  for (final String extension in kMangaCarrierFileExtensions)
    if (extension != '.mokuro') extension.substring(1),
};

/// 一次来源扫描在开扫前就被拒（落库的媒体类型不认识或本宿主没接、来源的传输协议不在该种类
/// 的白名单里——如网络视频来源走 FTP，读不了区间）。
///
/// 这是来源配置 / 落库数据的运行期状态，不是编程错误：[SourceLibraryScanner] 的整次扫描错误
/// 边界（`on Exception`）把它记进来源的 `lastScanError`；宿主装配缺口（种类登记成已接却没给
/// 扫描器）仍是 [StateError]，照常上抛。app 经 `source_library_scanner.dart` 的 re-export 拿到
/// 同一个类型。
final class SourceScanRejectedException implements Exception {
  const SourceScanRejectedException(this.message);

  final String message;

  @override
  String toString() => 'SourceScanRejectedException: $message';
}

/// 这个宿主装不了这一类条目（例如无头服务端没有 PDF 导入）：宿主能力的运行期状态，按逐本失败
/// 记账，不是编程错误。
final class SourceImportUnavailableException implements Exception {
  const SourceImportUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'SourceImportUnavailableException: $message';
}

/// 受管内容丢了、又不能就地重建（文件 / 书目录落在库外）：落库数据的运行期状态，按逐本失败
/// 记账，不是编程错误。
final class SourceContentMissingException implements Exception {
  const SourceContentMissingException(this.message);

  final String message;

  @override
  String toString() => 'SourceContentMissingException: $message';
}

/// One pending book item: EPUB path + optional same-stem sidecar subtitle/audio.
///
/// TODO-946：当 EPUB 旁有同名字幕**且**有同名音频时，[subtitlePath] / [audioPaths]
/// 非空，扫描器据此把这本书导成有声书（字幕做对齐源 + 音频）；二者缺一则按纯
/// EPUB 导入（音频必配字幕，沿用 sidecar_finder 既有语义）。
@immutable
class ScanBookItem {
  const ScanBookItem({
    required this.bookPath,
    this.subtitlePath,
    this.audioPaths = const <String>[],
  });

  /// 书文件完整路径（来源命名空间）。扩展名决定用哪个导入器——`.pdf` 走
  /// [PdfImporter]，其余走 [EpubImporter]。字段名不再叫 `epubPath`：它装的
  /// 是「一本书的文件」，装进 PDF 后那个名字就是句谎话。
  final String bookPath;

  /// 这份书文件是不是 PDF（决定导入器与能否挂有声书）。
  bool get isPdf => p.extension(bookPath).toLowerCase() == '.pdf';

  /// 同名字幕完整路径；无同名字幕为 null。
  final String? subtitlePath;

  /// 同名（含同前缀多段）音频完整路径列表；无为空。
  final List<String> audioPaths;

  /// 是否应导成有声书：同名字幕与音频齐备（音频必配字幕）。
  ///
  /// PDF 恒 false：对齐拿 EPUB 的章节正文与字幕逐句配，PDF 行的 `chaptersJson`
  /// 是 `'[]'`、根本没有可配的正文，喂进去只会产出一本空对齐的假有声书。
  bool get isAudiobook =>
      !isPdf && subtitlePath != null && audioPaths.isNotEmpty;

  /// 配上了有声书音频却没有字幕（反馈 z398R0ndAw 的布局 G）：开了「导入文件夹时
  /// 转录」就排转录、转完对齐，否则计入「缺字幕」提示用户。PDF 恒 false（同
  /// [isAudiobook]）。
  bool get hasAudioWithoutSubtitle =>
      !isPdf && subtitlePath == null && audioPaths.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is ScanBookItem &&
      other.bookPath == bookPath &&
      other.subtitlePath == subtitlePath &&
      _listEquals(other.audioPaths, audioPaths);

  @override
  int get hashCode =>
      Object.hash(bookPath, subtitlePath, Object.hashAll(audioPaths));
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// One pending video item: video path + associated same-stem subtitle (or null).
@immutable
class ScanVideoItem {
  const ScanVideoItem({
    required this.videoPath,
    this.subtitlePath,
    this.subtitleScriptSniff,
  });

  /// Full video file path (source namespace).
  final String videoPath;

  /// Associated subtitle full path; null when no same-name subtitle. Picked by
  /// the plan from file names alone; when [subtitleScriptSniff] is set the
  /// import phase re-picks after reading the ambiguous candidates.
  final String? subtitlePath;

  /// 规划阶段（纯函数、不读盘）分不出繁简时留给导入阶段的读正文判据；null = 文件名
  /// 已够用。
  final ScanSubtitleScriptSniff? subtitleScriptSniff;

  @override
  bool operator ==(Object other) =>
      other is ScanVideoItem &&
      other.videoPath == videoPath &&
      other.subtitlePath == subtitlePath &&
      other.subtitleScriptSniff == subtitleScriptSniff;

  @override
  int get hashCode => Object.hash(videoPath, subtitlePath, subtitleScriptSniff);
}

/// 视频外挂字幕的「读正文判繁简」待办：首选字幕语言是带书写系统的中文（`zh-Hant` /
/// `zh-Hans`），而候选只标了 `zh` 或没标语言（[sidecarSubtitlesNeedingScriptSniff]
/// 非空）。规划是纯函数，读盘交给导入阶段经来源传输做（与播放器
/// [pickSidecarWithScriptSniff] 同一份判据）。
@immutable
class ScanSubtitleScriptSniff {
  const ScanSubtitleScriptSniff({
    required this.videoStem,
    required this.langCode,
    required this.candidatePaths,
  });

  /// 视频文件名去扩展名（与规划时喂给 [pickSidecar] 的同一个主干）。
  final String videoStem;

  /// 首选字幕语言标签（宿主端口 `preferredSubtitleLanguage`）。
  final String langCode;

  /// 认给这个视频的全部外挂字幕：原名 → 来源路径（[listSidecarSubtitles] 的顺序）。
  final Map<String, String> candidatePaths;

  @override
  bool operator ==(Object other) =>
      other is ScanSubtitleScriptSniff &&
      other.videoStem == videoStem &&
      other.langCode == langCode &&
      const MapEquality<String, String>().equals(
        other.candidatePaths,
        candidatePaths,
      );

  @override
  int get hashCode => Object.hash(
    videoStem,
    langCode,
    const MapEquality<String, String>().hash(candidatePaths),
  );
}

/// One pending playlist item: an m3u8/m3u manifest scanned in a video source.
///
/// TODO-1237: folder scan treats `.m3u8`/`.m3u` as multi-episode playlist
/// manifests, same semantics as the drag-drop path (kPlaylistManifestExtensions /
/// DropIntent.importNewPlaylist): not a single video file but a parseM3u8'd
/// episode list persisted as one playlist VideoBook.
@immutable
class ScanPlaylistItem {
  const ScanPlaylistItem({required this.playlistPath});

  /// Full m3u8/m3u file path (source namespace).
  final String playlistPath;

  @override
  bool operator ==(Object other) =>
      other is ScanPlaylistItem && other.playlistPath == playlistPath;

  @override
  int get hashCode => playlistPath.hashCode;
}

/// One pending manga item: a `.mokuro` volume manifest scanned in a manga
/// source. 页图目录不在此关联——[MangaImporter.importFromMokuroPath] 自己按
/// mokuro 惯例在 `.mokuro` 同级探测图片来源（平铺或子目录）。
@immutable
class ScanMangaItem {
  const ScanMangaItem({required this.mokuroPath});

  /// Full `.mokuro` file path (source namespace).
  final String mokuroPath;

  @override
  bool operator ==(Object other) =>
      other is ScanMangaItem && other.mokuroPath == mokuroPath;

  @override
  int get hashCode => mokuroPath.hashCode;
}

/// One pending single-file manga volume (archive / EPUB / PDF, see
/// [kScanMangaCarrierExtensions]) scanned from a manga source.
@immutable
class ScanMangaArchiveItem {
  const ScanMangaArchiveItem({
    required this.archivePath,
    this.mokuroSidecarPath,
  });

  /// Full carrier file path (source namespace).
  final String archivePath;

  /// 同目录的 `<stem>.mokuro` / `<文件名>.mokuro` OCR sidecar（源命名空间），由
  /// [MangaArchiveImporter.importArchive] 按文件名在包旁边找到并当作文字层。这里
  /// 记下它，一是它不再被当成独立一卷重复导入，二是网络来源要把它和包一起镜像到
  /// 临时目录，否则 OCR 在下载那一步就丢了。
  final String? mokuroSidecarPath;

  @override
  bool operator ==(Object other) =>
      other is ScanMangaArchiveItem &&
      other.archivePath == archivePath &&
      other.mokuroSidecarPath == mokuroSidecarPath;

  @override
  int get hashCode => Object.hash(archivePath, mokuroSidecarPath);
}

/// 一次漫画来源导入的逐卷结局：入库数 + 失败卷与第一个失败原因。
///
/// 一卷失败不中断其余卷（与视频分支 BUG-2570 同语义），由
/// [SourceLibraryScanner.scan] 汇总成一条能照着查的 lastScanError。
class _MangaVolumeTally {
  _MangaVolumeTally({this.checkpoint, this.onAttempt});

  /// 本轮的来源认领（缺失对账用）。
  SourceClaims? claims;

  /// 每卷开始前调一次（来源页导入进度，拍板台 design-nmv-scan-progress）。
  final void Function(String path)? onAttempt;

  /// 每卷结束后调一次：把这一卷改动的来源索引落盘
  /// （[_MangaSourceIdentity.checkpoint]）。
  /// 索引此前只在整轮扫描的 `finally` 里存一次，进程中途被杀（移动端切后台被回收、
  /// 远端首扫下几个小时被打断）就全丢：下一轮同名卷认不出自己，再导一份
  /// `Vol 1 (3)`，判过「不是漫画」的包也全部重新下载。
  final Future<void> Function()? checkpoint;

  int imported = 0;

  /// 被本轮分卷取代、回收掉的旧版合订本数（[retireFlattenedMangaSeries]）。
  int retired = 0;
  final List<String> failedPaths = <String>[];
  Object? firstError;

  /// BUG-5569：书目录丢了、本轮按原条目从**页数变了的**原件就地重建的卷：阅读进度
  /// 留在原条目上不重置，但可能对不上新内容，扫描结果里要提示出来。
  final List<String> repairedFromChangedPaths = <String>[];

  /// 跑一卷：[body] 返回 true 计一卷入库，false 是「已在库 / 不是漫画」的正常
  /// 跳过；[DuplicateImportCancelledException] 同样是正常跳过；有声内容正在标注 / 生成的卷
  /// （[MangaAudioVolumeBusyException]）这一轮不动、也不记新签名，下一轮扫描自然再来；
  /// 其它异常记为该卷失败。
  Future<void> attempt(String path, Future<bool> Function() body) async {
    onAttempt?.call(path);
    try {
      if (await body()) imported++;
    } on DuplicateImportCancelledException catch (e) {
      _log('SourceLibraryScanner skip duplicate manga ${e.title} ($path)');
    } on MangaAudioVolumeBusyException catch (e) {
      _log('SourceLibraryScanner manga update waits for the next scan: $e');
    } catch (e, stack) {
      // BUG-5387：库要关（换库）了，整次扫描停下，不当成单个文件失败接着扫。
      if (e is DatabaseWorkCancelledException) rethrow;
      failedPaths.add(path);
      firstError ??= e;
      _log(
        'SourceLibraryScanner manga import failed for $path: $e\n'
        '$stack',
      );
    }
    await _checkpoint(path);
  }

  /// 逐卷落盘索引。落盘失败不是这一卷的导入失败（卷的结局上面已经记完，书在库里）：
  /// 改动还在内存索引里，下一卷的落盘与整轮收尾的那次保存会再写，收尾那次失败照常
  /// 让整次扫描报错。
  Future<void> _checkpoint(String path) async {
    try {
      await checkpoint?.call();
    } catch (e, stack) {
      _log(
        'SourceLibraryScanner manga index checkpoint failed after $path: $e\n'
        '$stack',
      );
    }
  }
}

/// 一次漫画来源扫描的**卷身份**上下文：来源扫描索引（源相对路径 → 书 uid，外加
/// 「不是漫画」的负向表）+ 本轮在场的源 + 远端条目元数据。
///
/// 与无头服务端同一张来源成员表（`source_entries`，引擎 [SourceEntryIndex]），同一个
/// 重复判据（[isDuplicateSourceBook]）。
class _MangaSourceIdentity {
  _MangaSourceIdentity._({
    required this.db,
    required this.sourceId,
    required this.rootPath,
    required this.isLocal,
    required this.claimUnsourcedRows,
    required this.index,
    required Map<String, SourceFileEntry> entryByPath,
    required List<SourceFileEntry>? scanFiles,
  }) : _entryByPath = entryByPath,
       _scanFiles = scanFiles;

  /// 读索引、丢掉指向已不在库的书的条目，并按本轮计划算出在场的源。
  static Future<_MangaSourceIdentity> load({
    required FushiDatabase db,
    required SourceLibraryRow source,
    required bool isLocal,
    required bool claimUnsourcedRows,
    required ScanPlan plan,
    required List<SourceFileEntry> entries,
  }) async {
    final SourceEntryIndex index = await SourceEntryIndex.load(
      db,
      source.id,
      SourceLibraryKind.manga,
    );
    index.retainUids(<String>{
      for (final BookSourceRow row in await loadBookSourceRows(db))
        if (row.uid.isNotEmpty) row.uid,
    });
    final _MangaSourceIdentity identity = _MangaSourceIdentity._(
      db: db,
      sourceId: source.id,
      rootPath: source.rootPath,
      isLocal: isLocal,
      claimUnsourcedRows: claimUnsourcedRows,
      index: index,
      entryByPath: <String, SourceFileEntry>{
        for (final SourceFileEntry entry in entries)
          if (!entry.isDirectory) entry.path: entry,
      },
      // 递归列出的整份清单才覆盖每卷的页图；只列一层时卷内文件不在手上。
      scanFiles: source.recursive
          ? (<SourceFileEntry>[
              for (final SourceFileEntry entry in entries)
                if (!entry.isDirectory) entry,
            ]..sort(
              (SourceFileEntry a, SourceFileEntry b) =>
                  a.path.compareTo(b.path),
            ))
          : null,
    );
    identity.present.addAll(<String>[
      for (final ScanMangaItem item in plan.mangas)
        identity.relOf(item.mokuroPath),
      for (final ScanMangaArchiveItem item in plan.mangaArchives)
        identity.relOf(item.archivePath),
      for (final ScanMangaFolderItem item in plan.mangaFolders)
        identity.relOf(item.folderPath),
    ]);
    // 文件删了 / 改名了，旧的「不是漫画」结论随之作废。
    index.retainRejected(identity.present);
    return identity;
  }

  final FushiDatabase db;
  final int sourceId;
  final String rootPath;
  final bool isLocal;

  /// 无来源（`sourceId` 为空）的同名行能否被本来源认领（[LibraryScanHost.claimsUnsourcedRows]）。
  final bool claimUnsourcedRows;
  final SourceEntryIndex index;
  final Map<String, SourceFileEntry> _entryByPath;

  /// 扫描开始时递归列出的整份文件清单，按路径排序（gap-scanner-8）；只列了一层时
  /// 为 null。
  final List<SourceFileEntry>? _scanFiles;

  /// 远端目录 [dir] 下（递归）的全部文件：路径以 `dir/` 开头的条目。
  ///
  /// 整份清单扫描开始时已经递归列过一遍，这里按前缀在排好序的清单上二分取一段，
  /// 不再为每一卷把父目录整棵重新列一遍（每卷一次远端递归 PROPFIND / SFTP 遍历）。
  /// 清单不完整（来源没开递归）时才现场列 [dir]。
  Future<List<SourceFileEntry>> filesUnder(
    SourceFileSystem fs,
    String dir,
  ) async {
    final List<SourceFileEntry>? files = _scanFiles;
    if (files == null) return fs.listFiles(dir, recursive: true);
    final String prefix = dir.endsWith('/') ? dir : '$dir/';
    int lo = 0;
    int hi = files.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (files[mid].path.compareTo(prefix) < 0) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final List<SourceFileEntry> out = <SourceFileEntry>[];
    for (int i = lo; i < files.length; i++) {
      if (slashPathUnder(dir, files[i].path) == null) break;
      out.add(files[i]);
    }
    return out;
  }

  /// 本轮计划里的全部卷（索引键形态）。
  final Set<String> present = <String>{};

  /// 卷路径的索引键：本地按宿主路径语义，远端（正斜杠路径 / `https://` href）按
  /// [p.url]——与 [planScanFromFileList] 归卷时用的路径语义一致。
  String relOf(String path) => isLocal
      ? bookSourceRelPath(rootPath, path)
      : p.url.relative(p.url.normalize(path), from: p.url.normalize(rootPath));

  /// 卷 [path] 的内容指纹：本地现场 stat（字节数 + 修改时刻），远端取列目录给的
  /// 元数据（ETag / 大小 / 修改时刻）。拿不到时为 null，负向表就不缓存它。
  String? fingerprintOf(String path) => isLocal
      ? localSourceContentFingerprint(path)
      : _entryByPath[path]?.contentFingerprint;

  /// 本轮算过的来源签名（卷路径 → 签名；null = 来源不给足够的元数据）。都在读卷内容
  /// **之前**算：导入途中又加进来的页留给下一轮发现。
  final Map<String, String?> _signatures = <String, String?>{};

  /// 本地来源：把 [units] 的签名一次算好（每张页图一次 stat，放后台 isolate）。
  Future<void> prepareLocalSignatures(List<_MangaVolumeUnit> units) async {
    if (units.isEmpty) return;
    _signatures.addAll(await _localMangaSignaturesInBackground(units));
  }

  /// 卷 [unit] 此刻在来源里的内容签名；拿不到为 null（那就不判「变了」）。
  Future<String?> _signatureOf(
    _MangaVolumeUnit unit,
    SourceFileSystem fs,
  ) async {
    if (_signatures.containsKey(unit.path)) return _signatures[unit.path];
    return _signatures[unit.path] = isLocal
        ? (await _localMangaSignaturesInBackground(<_MangaVolumeUnit>[
            unit,
          ]))[unit.path]
        : await _remoteSignatureOf(unit, fs);
  }

  Future<String?> _remoteSignatureOf(
    _MangaVolumeUnit unit,
    SourceFileSystem fs,
  ) async {
    final List<String?> files = <String?>[
      for (final String file in unit.files) fingerprintOf(file),
    ];
    final List<(String, String?)> pages = <(String, String?)>[
      for (final ({String dir, Set<String> extensions}) tree in unit.trees(
        p.url,
      ))
        for (final ({String rel, SourceFileEntry entry}) page
            in await remoteFilesOf(fs, tree.dir, extensions: tree.extensions))
          (
            '${p.url.basename(tree.dir)}/${page.rel}',
            page.entry.contentFingerprint,
          ),
    ];
    return _mangaVolumeSignature(files: files, pages: pages);
  }

  /// 远端目录 [dir] 下属于这一卷的文件（相对 [dir] 的正斜杠路径）。
  ///
  /// 只收 [extensions]（缺省页图，与归卷判据、导入器枚举同源），跳过 OCR 产物目录
  /// （[kMangaOcrOutDirName]，本地枚举同样排除）与垃圾文件。`.` / `..` 段直接拒绝：
  /// 镜像在书目录 sanitize 之前落盘，不能靠后面那道防穿越。签名与镜像下载共用这一份
  /// 清单，判「变了没有」看的就是会被下载的那些文件。
  Future<List<({String rel, SourceFileEntry entry})>> remoteFilesOf(
    SourceFileSystem fs,
    String dir, {
    Set<String> extensions = kMangaImageExtensions,
  }) async {
    final List<({String rel, SourceFileEntry entry})> out =
        <({String rel, SourceFileEntry entry})>[];
    for (final SourceFileEntry e in await filesUnder(fs, dir)) {
      final String? rest = slashPathUnder(dir, e.path);
      if (e.isDirectory || rest == null) continue;
      if (!extensions.contains(p.extension(e.name).toLowerCase())) {
        continue;
      }
      // 卷目录里的 `._001.jpg` 资源叉、`@eaDir/001.jpg/SYNOPHOTO_THUMB_M.jpg` 缩略图
      // 扩展名都对得上，不滤就成了这一卷的页（BUG-4831）。计划阶段滤过一遍，这里是
      // 另一次列目录。
      if (isSourceScanJunkPath(e.path, scanRoot: dir, isDirectory: false)) {
        continue;
      }
      final List<String> segs = rest
          .split('/')
          .where((String s) => s.isNotEmpty)
          .toList();
      if (segs.isEmpty) continue;
      if (hasParentSegment(rest) || segs.contains('.')) {
        throw MangaImportException('Invalid manga page path: ${e.path}');
      }
      if (segs.sublist(0, segs.length - 1).contains(kMangaOcrOutDirName)) {
        continue;
      }
      out.add((rel: segs.join('/'), entry: e));
    }
    return out;
  }

  /// 卷 [unit] 要把来源内容重新落进已有书架行吗：内容丢了（[_missingContentOf]），或来源
  /// 里的卷变了（[changedVolumeOf]）。都不是返回 null——没在索引里的照常走导入，在的跳过。
  Future<({MangaRebuildTarget target, int pageCount})?> rebuildFor(
    _MangaVolumeUnit unit,
    SourceFileSystem fs,
  ) async {
    // 新卷也先算签名：[finish] 要在认领上记下导入的是哪一版。
    await _signatureOf(unit, fs);
    return await _missingContentOf(unit.path) ??
        await changedVolumeOf(unit, fs);
  }

  /// 已入库、内容完好的卷 [unit]，来源里的内容与上次记下的签名不同：返回就地更新的目标
  /// （反馈 deFNprtjZ6）。没变 / 判不了 / 没入库 / 内容不在本机返回 null。
  ///
  /// 认领上还没有签名的（签名是后加的，早先入库的行与按书名认领的行都没有）不能拿现状
  /// 当基线了事——入库之后加的页从此再也发现不了。这种行拿书里现有的页比（[_outdated]），
  /// 没变才补记签名。
  Future<({MangaRebuildTarget target, int pageCount})?> changedVolumeOf(
    _MangaVolumeUnit unit,
    SourceFileSystem fs,
  ) async {
    final String rel = relOf(unit.path);
    final String? uid = index.uidOf(rel);
    if (uid == null) return null;
    final String? signature = await _signatureOf(unit, fs);
    final String? recorded = index.signatureOf(rel);
    if (signature == null || signature == recorded) return null;
    final EpubBookRow? row = await _ownedRow(uid);
    if (row == null) return null;
    final String bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
    if (!await bookManagedContentIntact(
      format: row.format,
      extractDir: bookDir,
      epubPath: row.epubPath,
    )) {
      return null;
    }
    if (recorded == null && !await _outdated(unit, fs, row, bookDir)) {
      index.putSignature(rel, signature);
      return null;
    }
    if (p.extension(unit.path).toLowerCase() == '.pdf') {
      // 逐页栅格化的 PDF 卷还不能就地重建（[SourceLibraryScanner._importMangaCarrierFile]）。
      // 记下这一版，同一次变化只提示一回。
      index.putSignature(rel, signature);
      throw StateError(
        '${sourceEntryBasename(unit.path)} changed at the source; PDF manga '
        'volumes cannot be updated in place yet (remove and re-import it)',
      );
    }
    await _throwIfOutsideLibrary(row);
    return (
      target: MangaRebuildTarget(
        bookKey: row.bookKey,
        extractDir: bookDir,
        kind: recorded == null
            ? MangaRebuildKind.sourceChangedUnrecorded
            : MangaRebuildKind.sourceChanged,
      ),
      pageCount: row.chapterCount,
    );
  }

  /// 没记过签名的卷 [unit] 是不是比书里现有的内容新：页图目录（散图卷、mokuro 旧版产物）
  /// 按页清单比；单文件卷（压缩包、`.mokuro` 清单）不开包看不到页，按文件的修改时刻晚于
  /// 入库时刻判。
  Future<bool> _outdated(
    _MangaVolumeUnit unit,
    SourceFileSystem fs,
    EpubBookRow row,
    String bookDir,
  ) async {
    if (unit.files.any(
      (String file) => (_modifiedAtMs(file) ?? 0) > row.importedAt,
    )) {
      return true;
    }
    final String? pagesDir = unit.pagesDir(isLocal ? p.context : p.url);
    if (pagesDir == null) return false;
    final List<String>? remotePages = isLocal
        ? null
        : <String>[
            for (final ({String rel, SourceFileEntry entry}) page
                in await remoteFilesOf(fs, pagesDir))
              page.rel,
          ];
    return _mangaPagesDifferInBackground(
      pagesDir: pagesDir,
      // 旧版 mokuro 的页 url 带卷目录名（[MangaImporter.legacyMokuroJson]）。
      urlPrefix: unit.kind == _MangaVolumeKind.legacyMokuro
          ? '${(isLocal ? p.context : p.url).basename(pagesDir)}/'
          : '',
      pages: remotePages,
      bookDir: bookDir,
    );
  }

  int? _modifiedAtMs(String file) {
    if (!isLocal) return _entryByPath[file]?.modifiedAt;
    final FileStat stat = FileStat.statSync(file);
    return stat.type == FileSystemEntityType.notFound
        ? null
        : stat.modified.millisecondsSinceEpoch;
  }

  /// 库身份 [uid] 那一行，且它是本来源的漫画；否则 null。
  Future<EpubBookRow?> _ownedRow(String uid) async {
    final EpubBookRow? row = await db.getEpubBookByUid(uid);
    return row == null ||
            row.sourceId != sourceId ||
            row.format != BookFormat.manga.dbValue
        ? null
        : row;
  }

  /// 书的内容现在就是来源的这一版：把签名记在认领上。
  void _recordSignature(String path) {
    final String? signature = _signatures[path];
    if (signature == null) return;
    final String rel = relOf(path);
    index.putSignature(rel, signature);
    _unsavedRels.add(rel);
  }

  bool isIndexed(String path) => index.uidOf(relOf(path)) != null;

  bool isRejected(String path) =>
      index.isRejected(relOf(path), fingerprintOf(path));

  void reject(String path) {
    final String rel = relOf(path);
    index.reject(rel, fingerprintOf(path));
    _unsavedRels.add(rel);
  }

  /// 卷 [path] 开包后判定不是漫画：记进负向表（指纹不变就不再下载 / 开包重判）。
  ///
  /// [repair] 非 null = 这一卷已有书架行。还没下载过的占位行（[_indexRemoteManga] 不开包
  /// 就登记的二义扩展名）从来没有过正文、也不会有，与负向结论同一事务删掉，否则它一直
  /// 留在书架上，每次点开都把整包重新下载一遍。读过的卷（原件被换成别的东西）不删，
  /// 抛出交给逐卷失败记账提示；内容还在的记下这一版，同一次替换只提示一回。
  Future<void> rejectVolume(
    String path,
    ({MangaRebuildTarget target, int pageCount})? repair,
  ) async {
    if (repair == null) {
      reject(path);
      return;
    }
    final String bookKey = repair.target.bookKey;
    if (repair.target.kind != MangaRebuildKind.missingContent) {
      _recordSignature(path);
      throw StateError(
        '${sourceEntryBasename(path)} is no longer a manga volume at the '
        'source; the library copy was kept',
      );
    }
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    if (row != null && row.sourceMetadata != kRemoteMangaIndexMetadata) {
      throw StateError(
        'content of ${sourceEntryBasename(path)} is missing and the source is '
        'no longer a manga volume; not rebuilt',
      );
    }
    // 来源不给指纹时记不下负向结论，认领也要撤（行没了）。
    index.remove(relOf(path));
    reject(path);
    await db.transaction(() async {
      await checkpoint();
      await db.deleteEpubBook(bookKey);
    });
    _log('SourceLibraryScanner dropped non-manga placeholder $bookKey ($path)');
  }

  /// 滚回本批尚未提交事务的索引与待落盘集合（事务失败时调用，避免外层 finally
  /// 把已回滚批次的认领写进 `source_entries`）。
  void rollbackRecorded(Iterable<String> rels) {
    for (final String rel in rels) {
      index.remove(rel);
      _unsavedRels.remove(rel);
    }
  }

  /// 内存里的索引里**丢了就找不回来**的未落盘改动涉及的源：新导入的卷（[record]）
  /// 与「不是漫画」的结论（[reject]）。
  ///
  /// 认领（[policyFor] 把已在库的同名卷记回索引）不算：索引丢了，下一轮按同一条
  /// 查询原样再认领一遍；认领的改动随整轮收尾的那次整份保存一起写。
  final Set<String> _unsavedRels = <String>{};

  /// 把丢不起的改动逐条落盘（[SourceEntryIndex.persist]，只写这几行、与来源大小无关）；
  /// 没有是空操作——重扫一个全部已入库的来源一次都不写。
  Future<void> checkpoint() async {
    if (_unsavedRels.isEmpty) return;
    await index.persist(db, _unsavedRels);
    _unsavedRels.clear();
  }

  /// 卷 [path]（拟用标题 [title]）该用的重复处理策略；null = 不导入。
  ///
  /// 标题没被占 → [DuplicatePolicy.skip]（与导入器的判定是同一件事，万一并发撞上
  /// 仍按重复跳过）；被本来源另一个在场的文件占着 → [DuplicatePolicy.suffix]；是本
  /// 来源自己的旧行 → 认领后返回 null；被手动导入 / 别的来源的书占着 → null。
  ///
  /// [indexOnly]：这一轮只建占位行，手上没有内容可拿去恢复。撞上内容已丢的行时不走
  /// 「照常导入、落位时就地恢复」，而是认领它（本来源的，或没有来源的）——首开时按
  /// [rebuildFor] 重建进原行；归别的来源的照旧跳过，由它自己的来源重建。
  Future<DuplicatePolicy?> policyFor(
    String path,
    String title, {
    bool indexOnly = false,
  }) async {
    final String rel = relOf(path);
    final SourceDuplicateVerdict verdict = await isDuplicateSourceBook(
      db: db,
      index: index,
      sourceId: sourceId,
      rel: rel,
      proposedTitle: title,
      format: BookFormat.manga,
      presentRels: present,
      // 无来源的同名行算不算本来源的旧行，由宿主定（[LibraryScanHost.claimsUnsourcedRows]）。
      claimUnsourcedRows: claimUnsourcedRows,
    );
    switch (verdict.kind) {
      case SourceDuplicateKind.none:
        return DuplicatePolicy.skip(restoreMissing: !indexOnly);
      case SourceDuplicateKind.otherSourceFile:
        // 撞名的是本来源另一个在场文件的那一卷：明知是另一本书，就算它的内容丢了
        // 也不能拿这一卷去恢复它（它由自己的文件经 [rebuildFor] 重建）。
        return const DuplicatePolicy.suffix(restoreMissing: false);
      case SourceDuplicateKind.sameSource || SourceDuplicateKind.foreign:
        final EpubBookRow? restorable = await findRestorableDuplicate(
          db: db,
          proposedTitle: title,
          format: BookFormat.manga.dbValue,
        );
        if (restorable != null && !indexOnly) {
          // UXtYShn4Yj：撞上的同名漫画受管内容已丢（不论是不是本来源导入的），照常
          // 导入，落位时导入器把这卷换进它的书目录（`placeUnderResolvedTitle` 的
          // 就地恢复）。[finish] 按落地结果的 uid 判是不是恢复成了这一行。
          _restoringUids[path] = restorable.uid;
          return const DuplicatePolicy.skip();
        }
        return _adoptOrSkip(
          sameSource:
              verdict.kind == SourceDuplicateKind.sameSource ||
              // 走到这里仍可恢复的只有索引轮（见 [indexOnly]）。
              (restorable != null && restorable.sourceId == null),
          uid: verdict.uid!,
          path: path,
          rel: rel,
          title: title,
        );
    }
  }

  /// [policyFor] 里撞上本来源旧行 / 别处的书、且不可恢复时：本来源旧行认领回索引，
  /// 别处的书（[uid]）跳过，只记下这个文件就是那一本（[SourceEntryIndex.link]）。两种都不导入
  /// （返回 null）。
  Future<DuplicatePolicy?> _adoptOrSkip({
    required bool sameSource,
    required String uid,
    required String path,
    required String rel,
    required String title,
  }) async {
    if (!sameSource) {
      _link(rel, uid);
      _log('SourceLibraryScanner skip duplicate manga $title ($path)');
      return null;
    }
    final String? adopted = await adoptExistingBookForSource(
      db: db,
      sourceId: sourceId,
      proposedTitle: title,
      format: BookFormat.manga,
    );
    if (adopted != null) index.put(rel, adopted);
    _log('SourceLibraryScanner manga already imported: $title ($path)');
    return null;
  }

  /// 卷 [rel] 就是库里的 [uid]、但本来源没有认领权：记下来并随逐卷落盘写回（用户在扫描途中
  /// 删掉那一本时也认得出）。每轮重扫都会走到这里，没变就不写。
  void _link(String rel, String uid) {
    index.link(rel, uid);
    _unsavedRels.add(rel);
  }

  /// BUG-5569：卷 [path] 已在索引里（本来源早先导进来的那一行），但它的书目录丢了：
  /// 返回就地重建的目标与重建前的页数；没在索引里 / 行不归本来源 / 内容还在都返回
  /// null（只是一次按 uid 的查询加几次 stat，不读原件、不下载）。书目录不在当前书库
  /// 根下时不重建，抛出交给逐卷失败记账提示出来（理由同书籍的 `_repairBookContent`）。
  Future<({MangaRebuildTarget target, int pageCount})?> _missingContentOf(
    String path,
  ) async {
    final String? uid = index.uidOf(relOf(path));
    if (uid == null) return null;
    final EpubBookRow? row = await _ownedRow(uid);
    if (row == null) return null;
    if (await bookManagedContentIntact(
      format: row.format,
      extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      epubPath: row.epubPath,
    )) {
      return null;
    }
    await _throwIfOutsideLibrary(row);
    return (
      target: MangaRebuildTarget(
        bookKey: row.bookKey,
        extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      ),
      pageCount: row.chapterCount,
    );
  }

  /// 卷 [path] 的导入器跑完了，结果是书 [bookKey]：新导入就登记进索引并返回 true
  /// （计一卷入库）；就地重建（[repair] 非 null）不是新入库，返回 false，页数变了的
  /// 记进 [repairedFromChangedPaths]。
  Future<bool> finish(
    String path,
    String bookKey,
    ({MangaRebuildTarget target, int pageCount})? repair,
  ) async {
    if (repair == null) {
      final String? restoredUid = _restoringUids.remove(path);
      if (restoredUid != null &&
          (await db.getEpubBook(bookKey))?.uid == restoredUid) {
        _link(relOf(path), restoredUid);
        _log(
          'SourceLibraryScanner restored missing manga content of $bookKey '
          'from $path',
        );
        return false;
      }
      await record(path, bookKey);
      return true;
    }
    _recordSignature(path);
    if (repair.target.kind != MangaRebuildKind.missingContent) {
      _log('SourceLibraryScanner updated manga $bookKey from changed $path');
      return false;
    }
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    if (row != null && row.chapterCount != repair.pageCount) {
      repairedFromChangedPaths.add(path);
    }
    _log(
      'SourceLibraryScanner rebuilt missing manga content of $bookKey '
      'from $path',
    );
    return false;
  }

  /// 本轮就地重建、但页数与原条目不同的卷（[finish]）。
  final List<String> repairedFromChangedPaths = <String>[];

  /// [policyFor] 判为「撞上受管内容已丢的同名漫画、交给导入器就地恢复」的卷 → 被
  /// 恢复那一行的 uid。[finish] 据落地的书是不是这一行判恢复 / 新入库（锁内复核时
  /// 原行已被删掉、导入器改走正常落位的，按新入库记账）。
  final Map<String, String> _restoringUids = <String, String>{};

  /// 卷 [path] 导入成了书 [bookKey]：登记进索引。
  Future<void> record(String path, String bookKey) async {
    final String? uid = await bookUidForKey(db, bookKey);
    if (uid == null) return;
    final String rel = relOf(path);
    index.put(rel, uid);
    _unsavedRels.add(rel);
    _recordSignature(path);
  }
}

/// 一卷漫画在来源里的载体形态：决定它的内容签名由哪些文件组成。
enum _MangaVolumeKind {
  /// `.mokuro` 清单：页表整个写在清单里，清单变了才是卷变了。
  mokuro,

  /// mokuro 0.1 旧版产物：页图目录 + `_ocr/` 逐页 JSON。
  legacyMokuro,

  /// 单文件卷，连同包旁的 `.mokuro` sidecar。
  archive,

  /// 纯页图目录。
  folder,
}

/// 扫描计划里的一卷（[ScanMangaItem] / [ScanMangaArchiveItem] / [ScanMangaFolderItem]
/// 的统一视图），供「来源里的内容变了没有」一处判断（反馈 deFNprtjZ6）。
@immutable
class _MangaVolumeUnit {
  const _MangaVolumeUnit._(this.path, this.kind, {this.sidecar});

  factory _MangaVolumeUnit.manifest(ScanMangaItem item) => _MangaVolumeUnit._(
    item.mokuroPath,
    isMokuroLegacyHtmlPath(item.mokuroPath)
        ? _MangaVolumeKind.legacyMokuro
        : _MangaVolumeKind.mokuro,
  );

  factory _MangaVolumeUnit.archive(ScanMangaArchiveItem item) =>
      _MangaVolumeUnit._(
        item.archivePath,
        _MangaVolumeKind.archive,
        sidecar: item.mokuroSidecarPath,
      );

  factory _MangaVolumeUnit.folder(ScanMangaFolderItem item) =>
      _MangaVolumeUnit._(item.folderPath, _MangaVolumeKind.folder);

  /// 卷在来源里的路径（索引键由它换算）。
  final String path;
  final _MangaVolumeKind kind;
  final String? sidecar;

  /// 整个文件算进签名的那些（旧版 `.html` 不算：导入器不读它的内容，只认布局）。
  List<String> get files => switch (kind) {
    _MangaVolumeKind.mokuro => <String>[path],
    _MangaVolumeKind.archive => <String>[path, ?sidecar],
    _MangaVolumeKind.legacyMokuro ||
    _MangaVolumeKind.folder => const <String>[],
  };

  /// 页图所在目录；页表不由目录决定的载体为 null。
  String? pagesDir(p.Context context) => switch (kind) {
    _MangaVolumeKind.folder => path,
    _MangaVolumeKind.legacyMokuro => legacyMokuroImageDir(
      path,
      context: context,
    ),
    _MangaVolumeKind.mokuro || _MangaVolumeKind.archive => null,
  };

  /// 逐文件清单算进签名的目录。
  List<({String dir, Set<String> extensions})> trees(p.Context context) =>
      switch (kind) {
        _MangaVolumeKind.folder => <({String dir, Set<String> extensions})>[
          (dir: path, extensions: kMangaImageExtensions),
        ],
        _MangaVolumeKind.legacyMokuro =>
          <({String dir, Set<String> extensions})>[
            (
              dir: legacyMokuroImageDir(path, context: context),
              extensions: kMangaImageExtensions,
            ),
            (
              dir: legacyMokuroOcrDir(path, context: context),
              extensions: const <String>{'.json'},
            ),
          ],
        _MangaVolumeKind.mokuro || _MangaVolumeKind.archive =>
          const <({String dir, Set<String> extensions})>[],
      };
}

/// 卷内容签名：[files] 的指纹按序 + [pages]（相对路径、指纹）的清单。单个文件拿不到指纹
/// 时整份为 null（无从判断变没变）；页图拿不到指纹只按「有没有这一页」算。
String? _mangaVolumeSignature({
  required List<String?> files,
  required List<(String, String?)> pages,
}) {
  if (files.contains(null)) return null;
  if (files.isEmpty && pages.isEmpty) return null;
  final List<String> lines = <String>[
    for (final (String rel, String? fingerprint) in pages)
      '$rel\t${fingerprint ?? ''}',
  ]..sort();
  return 'v1:${sha256.convert(utf8.encode(<String>[for (final String? f in files) f!, ...lines].join('\n')))}';
}

/// 本地来源各卷的签名（卷路径 → 签名）。每张页图一次 stat，放后台 isolate。
Future<Map<String, String?>> _localMangaSignaturesInBackground(
  List<_MangaVolumeUnit> units,
) => runIsolateWithRoots<Map<String, String?>>(
  () => <String, String?>{
    for (final _MangaVolumeUnit unit in units) unit.path: _localSignature(unit),
  },
  debugName: 'manga-source-signature',
);

String? _localSignature(_MangaVolumeUnit unit) => _mangaVolumeSignature(
  files: <String?>[
    for (final String file in unit.files) localSourceContentFingerprint(file),
  ],
  pages: <(String, String?)>[
    for (final ({String dir, Set<String> extensions}) tree in unit.trees(
      p.context,
    ))
      for (final File file in _localVolumeFiles(tree.dir, tree.extensions))
        (
          p
              .relative(file.path, from: p.dirname(tree.dir))
              .replaceAll(r'\', '/'),
          localSourceContentFingerprint(file.path),
        ),
  ],
);

/// 页图目录按导入器的枚举（[enumerateMangaPages]）；旧版 mokuro 的 `_ocr/<卷>/` 列 JSON。
List<File> _localVolumeFiles(String dir, Set<String> extensions) {
  if (identical(extensions, kMangaImageExtensions)) {
    return <File>[
      for (final MangaOcrPageFile page in enumerateMangaPages(Directory(dir)))
        page.file,
    ];
  }
  final Directory root = Directory(dir);
  if (!root.existsSync()) return const <File>[];
  return <File>[
    for (final FileSystemEntity entity in listTreeSync(
      root.path,
      followLinks: true,
    ))
      if (entity is File &&
          extensions.contains(p.extension(entity.path).toLowerCase()))
        entity,
  ];
}

/// 来源现在的页（[pages]；null = 本地，现场枚举 [pagesDir]）与书目录 [bookDir] 里
/// `manga.json` 的页是不是不同的一组。`manga.json` 读不出时不作判断（false）。
Future<bool> _mangaPagesDifferInBackground({
  required String pagesDir,
  required String urlPrefix,
  required List<String>? pages,
  required String bookDir,
}) => runIsolateWithRoots<bool>(() {
  final List<String> current =
      pages ??
      <String>[
        for (final MangaOcrPageFile page in enumerateMangaPages(
          Directory(pagesDir),
        ))
          page.relativeUrl,
      ];
  if (current.isEmpty) return false;
  final Set<String> library;
  try {
    library = <String>{
      for (final MokuroImage page in parseMangaJson(
        File(
          p.join(bookDir, MangaStorage.kMangaJsonFileName),
        ).readAsStringSync(),
      ).images)
        mangaPageId(page.url).toLowerCase(),
    };
  } on FormatException {
    return false;
  }
  final Set<String> source = <String>{
    for (final String rel in MangaImporter.mangaDestRelsOf(<String>[
      for (final String page in current) '$urlPrefix$page',
    ]))
      rel.toLowerCase(),
  };
  return source.length != library.length || !source.containsAll(library);
}, debugName: 'manga-source-pages');

/// `.mokuro` 顶层对象（不是对象时为空表），供 [MangaImporter.deriveMokuroTitle]。
Map<String, Object?> _decodeMokuroRoot(String json) {
  final Object? raw = jsonDecode(json);
  return raw is Map ? raw.cast<String, Object?>() : <String, Object?>{};
}

/// One pending pure-image manga folder scanned from a local manga source.
@immutable
class ScanMangaFolderItem {
  const ScanMangaFolderItem({required this.folderPath, this.series});

  /// 页图所在的一卷目录；标题稳定，供后台重扫按标题身份静默去重。
  final String folderPath;

  /// 「系列目录/卷目录」下探出的卷的系列归属（引擎 [planMangaFolders]）；普通卷为
  /// null。有它时入库标题取 [MangaSeriesVolume.title]（「系列名 卷目录名」），
  /// 否则取卷目录名。
  final MangaSeriesVolume? series;

  @override
  bool operator ==(Object other) =>
      other is ScanMangaFolderItem &&
      other.folderPath == folderPath &&
      other.series == series;

  @override
  int get hashCode => Object.hash(folderPath, series);
}

/// One pending Blu-ray disc (`BDMV` tree) scanned from a local video source.
@immutable
class ScanBlurayDiscItem {
  const ScanBlurayDiscItem({required this.discRootPath});

  /// 含 `BDMV` 的那一层目录。盘内各条播放列表在导入时才解析——规划层只认路径形状，
  /// 不读盘（一次扫描会走过上万个路径）。
  final String discRootPath;

  @override
  bool operator ==(Object other) =>
      other is ScanBlurayDiscItem && other.discRootPath == discRootPath;

  @override
  int get hashCode => discRootPath.hashCode;
}

/// One pending DVD (`VIDEO_TS` tree) scanned from a local video source.
@immutable
class ScanDvdDiscItem {
  const ScanDvdDiscItem({required this.discRootPath});

  /// 盘根：含 `VIDEO_TS` 的那一层目录，或 `.iso` 镜像文件。IFO 在导入时才解析——
  /// 规划层只认路径形状。
  final String discRootPath;

  @override
  bool operator ==(Object other) =>
      other is ScanDvdDiscItem && other.discRootPath == discRootPath;

  @override
  int get hashCode => discRootPath.hashCode;
}

/// Classification result of one scan (pure data).
@immutable
class ScanPlan {
  const ScanPlan({
    this.books = const <ScanBookItem>[],
    this.videos = const <ScanVideoItem>[],
    this.playlists = const <ScanPlaylistItem>[],
    this.mangas = const <ScanMangaItem>[],
    this.mangaArchives = const <ScanMangaArchiveItem>[],
    this.mangaFolders = const <ScanMangaFolderItem>[],
    this.blurayDiscs = const <ScanBlurayDiscItem>[],
    this.dvdDiscs = const <ScanDvdDiscItem>[],
    this.pureAudioPaths = const <String>[],
    this.unclaimedAudiobookUnits = const <AudiobookUnit>[],
    this.ambiguousAudiobookBookPaths = const <String>[],
  });

  /// Pending book items (EPUB + optional same-stem subtitle/audio sidecar).
  final List<ScanBookItem> books;

  /// Pending video items (with associated subtitles).
  final List<ScanVideoItem> videos;

  /// Pending playlist items (m3u8/m3u multi-episode manifests, TODO-1237).
  final List<ScanPlaylistItem> playlists;

  /// Pending manga items (`.mokuro` volume manifests).
  final List<ScanMangaItem> mangas;

  /// Pending single-file manga volumes (manga sources only).
  final List<ScanMangaArchiveItem> mangaArchives;

  /// Pending local pure-image manga folders.
  final List<ScanMangaFolderItem> mangaFolders;

  /// Pending Blu-ray discs (local video sources only).
  final List<ScanBlurayDiscItem> blurayDiscs;

  /// Pending DVDs (local video sources only).
  final List<ScanDvdDiscItem> dvdDiscs;

  /// 视频来源里的纯音频文件（[isAudioOnlyMediaPath]）：**不进视频库**，扫描收尾时交给
  /// 音乐库（[MusicAudioIntake.adoptVideoSourceAudio]，反馈 QAondMh4M5）。只在
  /// `collectPureAudio` 开时收集（视频来源）；书籍来源里的音频是 EPUB 的有声书 sidecar。
  final List<String> pureAudioPaths;

  /// 书籍来源里没有被任何书认领的有声书音频单元（R1–R4 之后剩下的），留给导入后按
  /// EPUB 元数据标题配对（R5，[pairByBookTitles]）。
  final List<AudiobookUnit> unclaimedAudiobookUnits;

  /// 有声书音频可能属于多本书、因而放弃配对的书（宁可漏配）。
  final List<String> ambiguousAudiobookBookPaths;

  /// 去掉 [skipped] 判真的归组单元（用户从库里移除过的，[settleSourceDismissals]）之后的
  /// 计划。纯音频与没人认领的有声书音频不是库条目，照原样留着。
  ScanPlan without(bool Function(String path) skipped) => ScanPlan(
    books: <ScanBookItem>[
      for (final ScanBookItem i in books)
        if (!skipped(i.bookPath)) i,
    ],
    videos: <ScanVideoItem>[
      for (final ScanVideoItem i in videos)
        if (!skipped(i.videoPath)) i,
    ],
    playlists: <ScanPlaylistItem>[
      for (final ScanPlaylistItem i in playlists)
        if (!skipped(i.playlistPath)) i,
    ],
    mangas: <ScanMangaItem>[
      for (final ScanMangaItem i in mangas)
        if (!skipped(i.mokuroPath)) i,
    ],
    mangaArchives: <ScanMangaArchiveItem>[
      for (final ScanMangaArchiveItem i in mangaArchives)
        if (!skipped(i.archivePath)) i,
    ],
    mangaFolders: <ScanMangaFolderItem>[
      for (final ScanMangaFolderItem i in mangaFolders)
        if (!skipped(i.folderPath)) i,
    ],
    blurayDiscs: <ScanBlurayDiscItem>[
      for (final ScanBlurayDiscItem i in blurayDiscs)
        if (!skipped(i.discRootPath)) i,
    ],
    dvdDiscs: <ScanDvdDiscItem>[
      for (final ScanDvdDiscItem i in dvdDiscs)
        if (!skipped(i.discRootPath)) i,
    ],
    pureAudioPaths: pureAudioPaths,
    unclaimedAudiobookUnits: unclaimedAudiobookUnits,
    ambiguousAudiobookBookPaths: ambiguousAudiobookBookPaths,
  );
}

/// 一次来源扫描的可核对摘要。
///
/// 扫描器仍负责把成功/失败状态写回 `MediaSources`；调用方通过本值决定是否启动
/// 可选的来源刮削，而不必重新枚举磁盘或猜测本轮创建了哪些作品容器。
@immutable
class SourceScanSummary {
  const SourceScanSummary({
    required this.sourceId,
    required this.mediaKind,
    required this.discoveredPaths,
    required this.importedMediaCount,
    this.createdVideoUids = const <String>[],
    this.reusedVideoUids = const <String>[],
    this.createdCollectionIds = const <int>[],
    this.updatedCollectionIds = const <int>[],
    this.attachedAudiobookCount = 0,
    this.audiobookMissingSubtitleCount = 0,
    this.audiobookTranscribeQueuedCount = 0,
    this.audiobookUpdatedCount = 0,
    this.retiredMangaSeriesCount = 0,
    this.sourceChangedBookCount = 0,
    this.audiobookReferencedCount = 0,
    this.ambiguousAudiobookBookPaths = const <String>[],
    this.newVideoUids = const <String>[],
    this.prune,
    this.error,
    this.blocked,
  });

  final int sourceId;
  final String mediaKind;
  final List<String> discoveredPaths;
  final int importedMediaCount;
  final List<String> createdVideoUids;
  final List<String> reusedVideoUids;
  final List<int> createdCollectionIds;
  final List<int> updatedCollectionIds;

  /// 书籍来源：本轮新挂上有声书（字幕 + 音频对齐落库）的书数。
  final int attachedAudiobookCount;

  /// 书籍来源：配上了有声书音频却没有字幕、也没排转录的书数（开关关 / 网络来源 /
  /// iOS 书签来源）。
  final int audiobookMissingSubtitleCount;

  /// 书籍来源：本轮新排进转录队列的书数。
  final int audiobookTranscribeQueuedCount;

  /// 有声书来源：已入库的书目录里音频 / 字幕变了、就地更新的书数。
  final int audiobookUpdatedCount;

  /// 漫画来源：被本轮分卷取代、回收掉的旧版合订本数。
  final int retiredMangaSeriesCount;

  /// 书籍来源：原件在入库之后被换过、库里内容还是旧那份的书数（只标记，等用户手动
  /// 「从原件刷新」，拍板台 1DaVBFXQEIb）。
  final int sourceChangedBookCount;

  /// 书籍来源（「引用原地」开着）：本轮把持久目录里的音频副本换成引用来源原件的有声书数。
  final int audiobookReferencedCount;

  /// 书籍来源：有声书音频可能属于多本书、放弃配对的书路径。
  final List<String> ambiguousAudiobookBookPaths;

  /// 视频来源：本轮新入库的视频行 uid（宿主据此补封面等入库后处理）。
  final List<String> newVideoUids;

  /// 缺失对账的结果（种类在本宿主上的缺失策略为 `prune` 且对账开着时才有；null = 没对账）。
  final LibraryPruneReport? prune;
  final String? error;

  /// 扫描**没有开始**的类型化原因（null = 扫描跑了，成败看 [error]）。[error] 此时是
  /// 给人看的本地化文案；程序（ctl 路由、调用方分支）认这个字段，不去匹配文案。
  final SourceScanBlock? blocked;

  bool get succeeded => error == null;
}

void _log(String message) =>
    engineLog.logDiagnostic('SourceLibraryScanner', message);

/// 一个由引擎扫的种类：整次扫描（入库 + 缺失对账）与只对账（[SourceLibraryScanner.purgeMissing]）
/// 两条入口。
class _EngineKindScanner {
  const _EngineKindScanner({required this.scan, required this.purge});

  final Future<void> Function(
    SourceLibraryScanner scanner,
    _KindScanRun run,
    _KindScanOutcome out,
  )
  scan;

  final Future<LibraryPruneReport> Function(
    SourceLibraryScanner scanner,
    _PurgeRun run,
  )
  purge;
}

/// 「种类 → 引擎扫描器」的唯一分派表：[SourceLibraryScanner.scan] 与
/// [SourceLibraryScanner.purgeMissing] 都只按它分派，[kEngineScannedSourceKinds] 由它派生。
/// 不在表里的种类（音乐 / 游戏）只能由宿主经 [LibraryScanHost.delegatedScanner] 扫；
/// 两边都没有的已接种类在扫描时如实报「no scanner was provided」。
const Map<SourceLibraryKind, _EngineKindScanner> _kEngineKindScanners =
    <SourceLibraryKind, _EngineKindScanner>{
      SourceLibraryKind.book: _EngineKindScanner(
        scan: _scanBookKind,
        purge: _purgeBookKind,
      ),
      SourceLibraryKind.video: _EngineKindScanner(
        scan: _scanVideoKind,
        purge: _purgeVideoKind,
      ),
      SourceLibraryKind.manga: _EngineKindScanner(
        scan: _scanMangaKind,
        purge: _purgeMangaKind,
      ),
      SourceLibraryKind.audiobook: _EngineKindScanner(
        scan: _scanAudiobookKind,
        purge: _purgeAudiobookKind,
      ),
    };

Future<void> _scanBookKind(
  SourceLibraryScanner s,
  _KindScanRun run,
  _KindScanOutcome out,
) => s._scanBookKind(run, out);
Future<void> _scanVideoKind(
  SourceLibraryScanner s,
  _KindScanRun run,
  _KindScanOutcome out,
) => s._scanVideoKind(run, out);
Future<void> _scanMangaKind(
  SourceLibraryScanner s,
  _KindScanRun run,
  _KindScanOutcome out,
) => s._scanMangaKind(run, out);
Future<void> _scanAudiobookKind(
  SourceLibraryScanner s,
  _KindScanRun run,
  _KindScanOutcome out,
) => s._scanAudiobookKind(run, out);
Future<LibraryPruneReport> _purgeBookKind(
  SourceLibraryScanner s,
  _PurgeRun run,
) => s._purgeBookKind(run);
Future<LibraryPruneReport> _purgeVideoKind(
  SourceLibraryScanner s,
  _PurgeRun run,
) => s._purgeVideoKind(run);
Future<LibraryPruneReport> _purgeMangaKind(
  SourceLibraryScanner s,
  _PurgeRun run,
) => s._purgeMangaKind(run);
Future<LibraryPruneReport> _purgeAudiobookKind(
  SourceLibraryScanner s,
  _PurgeRun run,
) => s._purgeAudiobookKind(run);

/// 本引擎自己扫的种类（由分派表 [_kEngineKindScanners] 派生，不手写）；其余种类由宿主经
/// [LibraryScanHost.delegatedScanner] 扫。每个宿主上登记为可扫（[SourceLibraryKind.isHostedOn]）
/// 的种类都必须落在两者之一（对齐守卫：app `source_kind_registry_alignment_test.dart`、
/// 服务端 `library_scan_single_impl_guard_test.dart`）。
final Set<SourceLibraryKind> kEngineScannedSourceKinds =
    Set<SourceLibraryKind>.unmodifiable(_kEngineKindScanners.keys);

/// 视频缺失对账的「磁盘上现存」集合：与导入同一份计划（归一化后的视频路径）。对账函数
/// 不自己列目录（BUG-5658），现存集合一律由扫描计划给出。
Set<String> scanPlanVideoFoundPaths(ScanPlan plan) => <String>{
  for (final ScanVideoItem item in plan.videos)
    normalizeVideoPath(item.videoPath),
};

/// 书来源的「磁盘上现存」集合（相对 [rootPath]），与导入同一份计划。
Set<String> scanPlanBookFoundRelPaths(String rootPath, ScanPlan plan) =>
    <String>{
      for (final ScanBookItem item in plan.books)
        bookSourceRelPath(rootPath, item.bookPath),
    };

/// 漫画来源的「磁盘上现存」集合（相对 [rootPath]）：`.mokuro`、单文件卷、散图卷目录，
/// 与导入同一份卷归组。
Set<String> scanPlanMangaFoundRelPaths(String rootPath, ScanPlan plan) =>
    <String>{
      for (final ScanMangaItem item in plan.mangas)
        bookSourceRelPath(rootPath, item.mokuroPath),
      for (final ScanMangaArchiveItem item in plan.mangaArchives)
        bookSourceRelPath(rootPath, item.archivePath),
      for (final ScanMangaFolderItem item in plan.mangaFolders)
        bookSourceRelPath(rootPath, item.folderPath),
    };

/// 一次按种类分派的扫描的输入（列目录 + 归类之后）。
class _KindScanRun {
  const _KindScanRun({
    required this.source,
    required this.kind,
    required this.files,
    required this.scanRoot,
    required this.entries,
    required this.plan,
    required this.listedPlan,
    required this.dismissedPaths,
    required this.prune,
    required this.restoreDissolvedGroups,
    required this.oneShot,
  });

  final SourceLibraryRow source;
  final SourceLibraryKind kind;
  final SourceFileSystem files;
  final String scanRoot;
  final List<SourceFileEntry> entries;

  /// 要导入的计划：已去掉用户从库里移除过的单元。
  final ScanPlan plan;

  /// 列目录划出的整份计划（含用户移除过的）：只用来判「磁盘上现存什么」。
  final ScanPlan listedPlan;

  /// 用户移除过的视频文件（[normalizeVideoPath] 归一）：清单与原盘展开出来的各集也要跳过它们。
  final Set<String> dismissedPaths;

  /// 本轮做缺失对账（种类在本宿主上是 prune、宿主没关、来源是本地）。
  final bool prune;
  final bool restoreDissolvedGroups;
  final bool oneShot;
}

/// 一次按种类分派的扫描的产出，收尾时汇成 [SourceScanSummary]。
class _KindScanOutcome {
  int mediaCount = 0;

  /// 逐文件失败的汇总（BUG-2570）。扫描本身跑完了，只是其中几个文件没进得去——
  /// 比「整次扫描中断」轻一级，所以只有在整次扫描没抛时才顶上去。
  String? partialError;
  void notePartial(String note) =>
      partialError = partialError == null ? note : '$partialError; $note';
  List<String> discoveredPaths = const <String>[];
  _BookImportTally? bookTally;
  _MangaVolumeTally? mangaTally;
  AudiobookSourceTally? audiobookTally;
  List<String> newVideoUids = const <String>[];
  LibraryPruneReport? pruneReport;
  VideoFolderGroupSummary grouping = (
    createdVideoUids: const <String>[],
    reusedVideoUids: const <String>[],
    createdCollectionIds: const <int>[],
    updatedCollectionIds: const <int>[],
  );
}

/// 只对账（[SourceLibraryScanner.purgeMissing]）的输入：与扫描同一份列目录 + 归类结果。
class _PurgeRun {
  const _PurgeRun({
    required this.kind,
    required this.root,
    required this.sourceId,
    required this.entries,
    required this.plan,
    required this.force,
  });

  final SourceLibraryKind kind;
  final Directory root;

  /// 该根登记的来源行（成员表挂在它上面）。
  final int sourceId;
  final List<SourceFileEntry> entries;
  final ScanPlan plan;
  final bool force;
}

/// Extension of an entry name (lowercase, no leading dot).
String _extOf(String name) =>
    p.extension(name).toLowerCase().replaceFirst('.', '');

/// Drops entries inside the source's video download staging directory
/// (`.fushi-incoming`, BUG-2755). Managed video downloads land there
/// while they are still downloading; importing them would register half-written
/// files that the organize stage then renames away. Only local sources can be
/// download targets, so network listings pass through unchanged.
List<SourceFileEntry> excludeSourceIncomingEntries(
  List<SourceFileEntry> entries, {
  required String sourceRoot,
  required bool isLocal,
}) {
  if (!isLocal) return entries;
  return entries
      .where(
        (SourceFileEntry entry) =>
            !isSourceIncomingPath(sourceRoot, entry.path),
      )
      .toList(growable: false);
}

/// [path]（[scanRoot] 之下的条目或目录）是不是系统 / 垃圾条目：
///
/// - 任一层目录名是系统 / 垃圾目录（[isSystemJunkDirectoryName]：回收站、`@eaDir`、
///   `__MACOSX`、Linux 的 `.Trash-<uid>` …）；
/// - 文件名以 `._` 开头（[isAppleDoubleFileName]）——macOS 往 exFAT / SMB / WebDAV 盘上
///   写的 AppleDouble 资源叉，与正片同名同扩展名（`._01.mkv`），只看扩展名会被当成
///   视频 / 页图入库；
/// - 文件名是命令行没写完的草稿（[isOutputDraftFileName]）。
///
/// 判据与引擎的卷归组 / 页图枚举共用 `system_junk_entries.dart` 一份。
///
/// 只看 [scanRoot] **之下**的路径段：用户把回收站本身加成来源是他自己的选择。不一刀切
/// 丢所有 `.` 开头的名字（`.hidden/` 里放媒体是合法用法）。
bool isSourceScanJunkPath(
  String path, {
  required String scanRoot,
  required bool isDirectory,
}) {
  String norm(String value) => value.replaceAll(r'\', '/');
  final String root = norm(scanRoot);
  final String rel = slashPathUnder(root, norm(path)) ?? norm(path);
  final List<String> segments = rel
      .split('/')
      .where((String s) => s.isNotEmpty)
      .toList(growable: false);
  if (segments.isEmpty) return false;
  final int dirCount = isDirectory ? segments.length : segments.length - 1;
  if (segments.take(dirCount).any(isSystemJunkDirectoryName)) return true;
  return !isDirectory && isSystemJunkFileName(segments.last);
}

/// 丢掉列目录结果里的系统 / 垃圾条目（[isSourceScanJunkPath]）。本地与网络来源一起过：
/// `._` 文件和 `@eaDir` 在 NAS 的 WebDAV / SFTP 来源里同样出现。
List<SourceFileEntry> excludeSourceJunkEntries(
  List<SourceFileEntry> entries, {
  required String scanRoot,
}) => entries
    .where(
      (SourceFileEntry entry) => !isSourceScanJunkPath(
        entry.path,
        scanRoot: scanRoot,
        isDirectory: entry.isDirectory,
      ),
    )
    .toList(growable: false);

/// Pure function: classifies a listed [files] set into a scan plan. No IO.
///
/// - Skips directory entries (recursive listing yields only files anyway).
/// - EPUB (ext in [kScanBookExtensions]) -> [ScanPlan.epubPaths].
/// - Video (ext in [kVideoExtensions]) -> [ScanPlan.videos], associating the
///   same-stem subtitle found by [selectSidecarNames] within the same directory.
/// - Pure audio ([isAudioOnlyMediaPath]) -> [ScanPlan.pureAudioPaths], only when
///   [collectPureAudio] (video sources). Never a video: pure audio belongs to the
///   music library (feedback QAondMh4M5). Book sources keep audio as EPUB
///   sidecars only.
/// - Subtitles are not inserted on their own; they only attach to a video.
///
/// Sidecar association is scoped to the same directory: [files] are bucketed by
/// parent dir, and each video is matched against its own directory file-name set,
/// matching the import dialog's sidecar semantics.
ScanPlan planScanFromFileList(
  List<SourceFileEntry> listed, {
  String? mangaRootPath,
  p.Context? mangaPathContext,
  bool detectBlurayDiscs = false,
  bool detectDvdDiscs = false,
  bool collectPureAudio = false,
  p.Context? bookPathContext,
  bool includePdf = true,
  String subtitleLanguage = '',
}) {
  // 宿主没有 PDF 栅格化能力（[LibraryScanHost.pdf] 为 null）时 `.pdf` 既不是书也不是
  // 漫画卷：从源头摘掉，后面的书 / 漫画分支都看不到它。
  final List<SourceFileEntry> files = includePdf
      ? listed
      : <SourceFileEntry>[
          for (final SourceFileEntry e in listed)
            if (e.isDirectory || _extOf(e.name) != 'pdf') e,
        ];
  // 蓝光盘先认：认出来之后，盘的 `BDMV` 树整个从散装视频里摘掉。不摘的话用户会同时
  // 拿到「正片」和一屏叫 `00001`~`00042` 的 m2ts 碎片（正片常被切成好几段，另有菜
  // 单/预告/警告片）。与 `.mokuro` 让位规则同一取舍：manifest 认领了的文件不再被更
  // 低层的分类器重复消费。
  //
  // 只在本地来源开：盘内播放列表要随机读 `PLAYLIST`/`CLIPINF`，播放要拿到 `STREAM`
  // 下的本地路径，网络来源两样都给不了。
  final List<String> blurayRoots = detectBlurayDiscs
      ? planBlurayDiscRoots(<String>[
          for (final SourceFileEntry entry in files)
            if (!entry.isDirectory) entry.path,
        ])
      : const <String>[];
  final Set<String> blurayRootSet = blurayRoots.toSet();
  // DVD 同理：认出 `VIDEO_TS/VIDEO_TS.IFO` 后整棵 `VIDEO_TS` 归盘管，里面的 VOB
  // （按 1 GB 切开、混着菜单 VOB）不再各自成为散装视频。`VIDEO_TS` 之外的 `.vob`
  // 照旧按普通视频。同样只在本地来源开：IFO 要随机读，播放要本地盘根。
  final List<String> dvdRoots = detectDvdDiscs
      ? planDvdDiscRoots(<String>[
          for (final SourceFileEntry entry in files)
            if (!entry.isDirectory) entry.path,
        ])
      : const <String>[];
  final Set<String> dvdRootSet = dvdRoots.toSet();
  // 镜像形态的 DVD（`.iso`）：规划层只收路径，导入时打开探测——不靠扩展名猜里面是
  // DVD 还是 BD（BD 镜像暂不入库，见 [_importDvdDiscs]）。`.iso` 不在任何媒体白名单
  // 里，不会与散装视频重复。
  final List<String> discImages = <String>[];

  // parent dir -> all file basenames under it (for sidecar matching).
  final Map<String, List<String>> namesByDir = <String, List<String>>{};
  // parent dir -> {basename: original full path} (for sidecar path lookup).
  // TODO-1274: sidecar full paths are looked up here, NOT rebuilt via
  // p.join(dir, name), so a remote source's forward-slash paths survive on a
  // Windows host (p.join would inject backslashes).
  final Map<String, Map<String, String>> pathByDir =
      <String, Map<String, String>>{};
  for (final SourceFileEntry e in files) {
    if (e.isDirectory) continue;
    final String dir = p.dirname(e.path);
    (namesByDir[dir] ??= <String>[]).add(e.name);
    (pathByDir[dir] ??= <String, String>{})[e.name] = e.path;
  }

  final List<ScanBookItem> books = <ScanBookItem>[];
  final List<ScanVideoItem> videos = <ScanVideoItem>[];
  final List<ScanPlaylistItem> playlists = <ScanPlaylistItem>[];
  final List<ScanMangaItem> mangas = <ScanMangaItem>[];
  final List<String> pureAudio = <String>[];

  for (final SourceFileEntry e in files) {
    if (e.isDirectory) continue;
    if (isInsideBlurayDisc(e.path, blurayRootSet)) continue;
    if (isInsideDvdDisc(e.path, dvdRootSet)) continue;
    final String ext = _extOf(e.name);
    if (detectDvdDiscs && ext == 'iso') {
      discImages.add(e.path);
      continue;
    }
    // TODO-1237: m3u8/m3u playlist manifest, reusing the drag-drop path's own
    // [kPlaylistManifestExtensions] whitelist. Checked before the video branch
    // (m3u8 is not in kVideoExtensions, the two are disjoint; ordering is only
    // for clarity).
    if (kPlaylistManifestExtensions.contains('.$ext')) {
      playlists.add(ScanPlaylistItem(playlistPath: e.path));
      continue;
    }
    // `.mokuro` 漫画卷（与其余白名单两两不相交，book/video 分类零影响）。
    if (kScanMangaExtensions.contains(ext)) {
      mangas.add(ScanMangaItem(mokuroPath: e.path));
      continue;
    }
    // 漫画来源（mangaRootPath 非空）里的单文件卷由下面的 [_planMangaVolumes]
    // 统一归组；这里只拦住它们，`.epub` / `.pdf` 不能落进书籍清单。
    if (mangaRootPath != null && kScanMangaCarrierExtensions.contains(ext)) {
      continue;
    }
    if (kScanBookExtensions.contains(ext)) {
      // TODO-946：EPUB 同目录扫同名字幕 + 音频（wantAudio:true，字幕扩展含 lrc）。
      // 命中音频 -> 导成有声书（字幕作对齐源）；否则纯 EPUB。同目录作用域，与
      // 视频 sidecar 关联一致。
      final String dir = p.dirname(e.path);
      final List<String> siblings = namesByDir[dir] ?? const <String>[];
      final ({String? subtitle, List<String> audio}) sel = selectSidecarNames(
        mainFileName: e.name,
        siblingNames: siblings,
        wantAudio: true,
      );
      final Map<String, String> dirPaths =
          pathByDir[dir] ?? const <String, String>{};
      // R1（同名 / 同前缀多段）。没配上音频的书，循环后交给 R2–R4
      // （[_pairBookAudiobooks]）。
      books.add(
        ScanBookItem(
          bookPath: e.path,
          subtitlePath: sel.subtitle == null ? null : dirPaths[sel.subtitle!],
          audioPaths: sel.audio.map((String n) => dirPaths[n] ?? n).toList(),
        ),
      );
      continue;
    }
    // `.strm` 流指针按普通视频入库（videoPath = `.strm` 自身）：标题取文件名、
    // 照常参与分组 / 刮削 / 同名字幕关联；指向的流地址在起播时现读
    // （stream_video_launch.dart 的 resolveStrmStreamTarget）。
    // 纯音频（专辑曲目 / 广播剧 CD 等）不是视频：视频来源里收集起来交给音乐库；
    // 书籍来源里同目录音频是 EPUB 的有声书 sidecar（上面的 book 分支），绝不单独入库。
    if (collectPureAudio && isAudioOnlyMediaPath(e.path)) {
      pureAudio.add(e.path);
      continue;
    }
    if (kVideoExtensions.contains('.$ext') || ext == kStrmExtension) {
      final String dir = p.dirname(e.path);
      final List<String> siblings = namesByDir[dir] ?? const <String>[];
      // 同名外挂字幕与播放器同一条规则（[pickSidecar]：最长主干认领 + 按首选字幕语言
      // [subtitleLanguage] 排语言档），不另立一套。规划是纯函数不读盘：要读正文判
      // 繁简的候选记进 [ScanSubtitleScriptSniff]，导入阶段读完再按同一条规则重挑。
      final String stem = p.basenameWithoutExtension(e.name);
      final String? subtitle = pickSidecar(
        stem,
        siblings,
        langCode: subtitleLanguage,
      );
      final Map<String, String> dirPaths =
          pathByDir[dir] ?? const <String, String>{};
      final List<String> mine = listSidecarSubtitles(stem, siblings);
      final bool needsSniff = sidecarSubtitlesNeedingScriptSniff(
        stem,
        mine,
        langCode: subtitleLanguage,
      ).isNotEmpty;
      videos.add(
        ScanVideoItem(
          videoPath: e.path,
          subtitlePath: subtitle == null ? null : dirPaths[subtitle],
          subtitleScriptSniff: needsSniff
              ? ScanSubtitleScriptSniff(
                  videoStem: stem,
                  langCode: subtitleLanguage,
                  candidatePaths: <String, String>{
                    for (final String name in mine)
                      if (dirPaths[name] case final String path) name: path,
                  },
                )
              : null,
        ),
      );
    }
  }

  // 漫画来源：哪些是卷整个交给引擎归组（与无头服务端同一份口径），包括单文件卷
  // 与包旁 `.mokuro` sidecar 的认领——sidecar 是那个包的文字层，不是另一卷。
  final MangaFolderPlan? mangaPlan = mangaRootPath == null
      ? null
      : _planMangaVolumes(
          files: files,
          rootPath: mangaRootPath,
          context: mangaPathContext,
        );

  // 书籍来源（不是漫画 / 视频来源）：R1 之后的书 ↔ 有声书配对（R2–R4）。视频来源的
  // 音频归音乐库，漫画来源没有书分支，都不配。
  final _BookAudiobookPlan bookAudio =
      mangaRootPath == null && !collectPureAudio
      ? _pairBookAudiobooks(books, files, context: bookPathContext)
      : _BookAudiobookPlan(books: books);

  return ScanPlan(
    books: bookAudio.books,
    unclaimedAudiobookUnits: bookAudio.unclaimedUnits,
    ambiguousAudiobookBookPaths: bookAudio.ambiguousBookPaths,
    videos: videos,
    playlists: playlists,
    mangas: mangaPlan == null
        ? mangas
        : <ScanMangaItem>[
            for (final String path in mangaPlan.mokuroPaths)
              ScanMangaItem(mokuroPath: path),
          ],
    mangaArchives: mangaPlan == null
        ? const <ScanMangaArchiveItem>[]
        : <ScanMangaArchiveItem>[
            for (final String path in mangaPlan.carrierPaths)
              ScanMangaArchiveItem(
                archivePath: path,
                mokuroSidecarPath: mangaPlan.mokuroSidecars[path],
              ),
          ],
    mangaFolders: mangaPlan == null
        ? const <ScanMangaFolderItem>[]
        : <ScanMangaFolderItem>[
            for (final String folder in mangaPlan.imageFolders)
              ScanMangaFolderItem(
                folderPath: folder,
                series: mangaPlan.seriesVolumes[folder],
              ),
          ],
    blurayDiscs: <ScanBlurayDiscItem>[
      for (final String root in blurayRoots)
        ScanBlurayDiscItem(discRootPath: root),
    ],
    dvdDiscs: <ScanDvdDiscItem>[
      for (final String root in dvdRoots) ScanDvdDiscItem(discRootPath: root),
      for (final String image in discImages..sort())
        ScanDvdDiscItem(discRootPath: image),
    ],
    pureAudioPaths: pureAudio,
  );
}

/// 一次扫描的列目录结果过滤 + 归类（[excludeSourceIncomingEntries] →
/// [excludeSourceJunkEntries] → [planScanFromFileList]），整段放到后台 isolate 跑。
///
/// 三步都是纯函数，规模随来源文件数线性以上增长：合成 3.2 万文件 / 3000 卷的漫画
/// 来源上同步跑约 220 ms（JIT），会让 UI isolate 连掉十几帧（#3722 m2
/// gap-scanner-5）。列目录本身仍在调用方 isolate（iOS 安全作用域书签只在授予它的
/// isolate 里有效，未实测前不搬）。
///
/// 写成独立顶层函数：传给 [runIsolateWithRoots] 的闭包只捕获这里的参数，不会把扫描器实例
/// （数据库、通道）带进消息拷贝。返回过滤后的条目（导入阶段还要按扩展名挑字幕等）与
/// 归类结果。
Future<({List<SourceFileEntry> entries, ScanPlan plan})>
classifySourceListingInBackground(
  List<SourceFileEntry> listed, {
  required String sourceRoot,
  required String scanRoot,
  required bool isLocal,
  String? mangaRootPath,
  p.Context? pathContext,
  bool detectBlurayDiscs = false,
  bool detectDvdDiscs = false,
  bool collectPureAudio = false,
  bool includePdf = true,
  String subtitleLanguage = '',
}) => runIsolateWithRoots(() {
  final List<SourceFileEntry> entries = excludeSourceJunkEntries(
    excludeSourceIncomingEntries(
      listed,
      sourceRoot: sourceRoot,
      isLocal: isLocal,
    ),
    scanRoot: scanRoot,
  );
  return (
    entries: entries,
    plan: planScanFromFileList(
      entries,
      mangaRootPath: mangaRootPath,
      mangaPathContext: pathContext,
      bookPathContext: pathContext,
      detectBlurayDiscs: detectBlurayDiscs,
      detectDvdDiscs: detectDvdDiscs,
      collectPureAudio: collectPureAudio,
      includePdf: includePdf,
      subtitleLanguage: subtitleLanguage,
    ),
  );
}, debugName: 'source-scan-classify');

/// 本地目录 [rootPath] 按与来源扫描同一份判据列出的条目（同一个列目录器、同一份垃圾 /
/// 暂存目录过滤），不归类。命令行导入目录的路由与附带文件（`manga.json`）用它。
Future<List<SourceFileEntry>> listLocalSourceEntries(
  String rootPath, {
  bool recursive = true,
}) async {
  if (!await Directory(rootPath).exists()) return const <SourceFileEntry>[];
  return excludeSourceJunkEntries(
    excludeSourceIncomingEntries(
      await LocalSourceFileSystem().listFiles(rootPath, recursive: recursive),
      sourceRoot: rootPath,
      isLocal: true,
    ),
    scanRoot: rootPath,
  );
}

/// 本地目录 [rootPath] 按与来源扫描同一份判据列出并归类：同一个列目录器
/// （[LocalSourceFileSystem]）、同一份垃圾 / 暂存目录过滤、同一份归类
/// （[classifySourceListingInBackground]）。只对账（[SourceLibraryScanner.purgeMissing]）
/// 与命令行导入目录（服务端 `import <dir>`）用它，不另写「什么算一个源」的判据
/// （BUG-5658）。目录不存在时返回空计划。
Future<({List<SourceFileEntry> entries, ScanPlan plan})>
classifyLocalSourceDirectory(
  String rootPath, {
  required SourceLibraryKind kind,
  required bool includePdf,
  bool recursive = true,
}) async => classifySourceListingInBackground(
  await Directory(rootPath).exists()
      ? await LocalSourceFileSystem().listFiles(rootPath, recursive: recursive)
      : const <SourceFileEntry>[],
  sourceRoot: rootPath,
  scanRoot: rootPath,
  isLocal: true,
  mangaRootPath: kind == SourceLibraryKind.manga ? rootPath : null,
  includePdf: includePdf,
);

/// [SourceLibraryScanner.refreshBookFromSource] 的结果。
class BookSourceRefresh {
  const BookSourceRefresh({
    required this.bookKey,
    required this.structureChanged,
    required this.hasAudiobook,
    this.previousTitle,
    this.sourceTitle,
  });

  final String? previousTitle;
  final String? sourceTitle;

  /// 只有显示名仍跟随上一版原件时才随新版本改名。用户自定的显示名优先。
  bool shouldUpdateTitle(String? overrideTitle) =>
      sourceTitle != null &&
      sourceTitle != previousTitle &&
      (overrideTitle == null || overrideTitle == previousTitle);

  /// 刷新的那本书（`epub_books.book_key`，没变）。
  final String bookKey;

  /// 新内容的章节结构（章节数 / 章节 href 序列；PDF 是页数）与原来不同：保存的阅读位置
  /// 可能对不上。
  final bool structureChanged;

  /// 这本书挂着有声书：对齐是按旧正文做的，没有重做。
  final bool hasAudiobook;
}

/// 书籍来源一次扫描的导入结局（[SourceLibraryScanner._importBooks]）。
class _BookImportTally {
  _BookImportTally({required this.ambiguous});

  /// 本轮的来源认领（缺失对账用）；导入前就绪。
  SourceClaims? claims;

  int imported = 0;
  int attached = 0;
  int missingSubtitle = 0;
  int transcribeQueued = 0;
  final List<String> ambiguous;

  /// BUG-5569：已入库、但受管内容（解包书目录 / 有声书持久目录里的音频与字幕）丢了，
  /// 本轮按原条目从来源原件就地重建的书（来源路径）。
  final List<String> repairedPaths = <String>[];

  /// 其中重建所用的原件与当初入库的那份不一样（内容指纹变了 / 章节结构变了）的书：
  /// 阅读进度与对齐保留在原条目上，但可能对不上新内容，扫描结果里要提示出来。
  final List<String> repairedFromChangedPaths = <String>[];

  /// 原件在入库之后被换过、库里的内容还是旧那份的书（来源路径）：只标记，由用户手动
  /// 刷新（拍板台 1DaVBFXQEIb）。
  final List<String> changedPaths = <String>[];

  /// 「引用原地」来源里，持久目录里的音频副本本轮换成了引用来源原件的有声书（来源路径）。
  final List<String> referencedPaths = <String>[];

  /// 挂上 / 补回了有声书、但单时间轴字幕的 cue 没能分到各音频文件（有文件探不出时长，
  /// BUG-5957）的书（来源路径）与第一个原因。健康度已降级，扫描结果里也要报出来。
  final List<String> cuesNotSplitPaths = <String>[];
  String? firstCuesNotSplitReason;

  void noteCuesNotSplit(String path, CueFileSplitFailed? failure) {
    if (failure == null) return;
    cuesNotSplitPaths.add(path);
    firstCuesNotSplitReason ??= failure.reason;
  }

  /// 导入 / 挂有声书时抛了异常的书（来源路径）与第一个失败原因。
  final List<String> failedPaths = <String>[];
  Object? firstError;

  void fail(String path, Object error, StackTrace stack) {
    failedPaths.add(path);
    firstError ??= error;
    _log('SourceLibraryScanner book import failed for $path: $error\n$stack');
  }
}

/// 书籍来源一次扫描的「已入库的书」判据：来源成员表（`source_entries`，引擎
/// [SourceEntryIndex]，与漫画 / 有声书 / 游戏来源同一张表）+ 标题预判。目的是重扫时**已入库的书不再整本下载 / 解压 / 解析 / 计数**，再因同名被丢弃。
///
/// - 索引命中：`源相对路径 → 书 uid`，且那本书仍在库、仍归本来源、当时记下的内容指纹
///   （本地「字节数 + 修改时刻」/ 远端列目录给的 ETag 或大小 + 时间）与现在一致——
///   什么都不读，直接给出 bookKey（供补挂有声书与 R5 配对）。指纹拿不到（传输不给
///   元数据）一律不算命中，宁可多读一次，不凭空跳过一个可能已被换掉的文件。
/// - 标题预判：本地 EPUB 只读 OPF 的 `dc:title`（[EpubParser.readTitleSync]，不解压
///   正文），没有标题时回退文件名——与导入器「无 dc:title 回退文件名」同一口径；PDF
///   的标题本来就是文件名。预判的标题撞上库里的书 = 导入器用 [DuplicatePolicy.skip]
///   也会判重复，结论相同，只是省掉整本解析。远端 EPUB 不下载拿不到标题，照旧下载。
///
/// 新导入的书认领当场落库（用户可能在扫描途中就把它删了，见 `_importOneBook`）；其余改动只在
/// 整轮收尾时写回一次：丢了能找回来（下一轮标题预判 / 导入器判重复时按 [record] 的同一判据
/// 重新认领），不必逐本落盘。
class _BookSourceIdentity {
  _BookSourceIdentity._({
    required this.db,
    required this.sourceId,
    required this.rootPath,
    required this.isLocal,
    required this.claimUnsourcedRows,
    required this.index,
    required Map<String, BookSourceRow> rowByUid,
    required Map<String, BookSourceRow> rowByTitleKey,
    required Map<String, SourceFileEntry> entryByPath,
  }) : _rowByUid = rowByUid,
       _rowByTitleKey = rowByTitleKey,
       _entryByPath = entryByPath;

  static Future<_BookSourceIdentity> load({
    required FushiDatabase db,
    required SourceLibraryRow source,
    required bool isLocal,
    required bool claimUnsourcedRows,
    required List<SourceFileEntry> entries,
  }) async {
    final SourceEntryIndex index = await SourceEntryIndex.load(
      db,
      source.id,
      SourceLibraryKind.book,
    );
    final List<BookSourceRow> rows = await loadBookSourceRows(db);
    index.retainUids(<String>{
      for (final BookSourceRow row in rows)
        if (row.uid.isNotEmpty) row.uid,
    });
    return _BookSourceIdentity._(
      db: db,
      sourceId: source.id,
      rootPath: source.rootPath,
      isLocal: isLocal,
      claimUnsourcedRows: claimUnsourcedRows,
      index: index,
      rowByUid: <String, BookSourceRow>{
        for (final BookSourceRow row in rows)
          if (row.uid.isNotEmpty) row.uid: row,
      },
      rowByTitleKey: <String, BookSourceRow>{
        for (final BookSourceRow row in rows)
          sanitizeTtuFilename(row.title): row,
      },
      entryByPath: <String, SourceFileEntry>{
        for (final SourceFileEntry entry in entries)
          if (!entry.isDirectory) entry.path: entry,
      },
    );
  }

  final FushiDatabase db;
  final int sourceId;
  final String rootPath;
  final bool isLocal;

  /// 无来源（`sourceId` 为空）的同名行能否被本来源认领（[LibraryScanHost.claimsUnsourcedRows]）。
  final bool claimUnsourcedRows;
  final SourceEntryIndex index;
  final Map<String, BookSourceRow> _rowByUid;

  /// `sanitizeTtuFilename(书名)` → 书行：与导入器判重复（[resolveDuplicateTitle]
  /// 比的是全部书名的净化键）同一个键。本轮新导入的书由 [record] 补进来，同一批里
  /// 第二本同名书因此同样被预判为重复。
  final Map<String, BookSourceRow> _rowByTitleKey;
  final Map<String, SourceFileEntry> _entryByPath;

  String relOf(String path) => isLocal
      ? bookSourceRelPath(rootPath, path)
      : p.url.relative(p.url.normalize(path), from: p.url.normalize(rootPath));

  String? fingerprintOf(String path) => isLocal
      ? localSourceContentFingerprint(path)
      : _entryByPath[path]?.contentFingerprint;

  /// 书 [path] 是不是本来源早先导入、且之后没被换过的那本：是就返回它的书行。
  BookSourceRow? knownRow(String path) {
    final String rel = relOf(path);
    final String? uid = index.uidOf(rel);
    if (uid == null) return null;
    final BookSourceRow? row = _rowByUid[uid];
    if (row == null || row.sourceId != sourceId) return null;
    final String? fingerprint = fingerprintOf(path);
    if (fingerprint == null || index.signatureOf(rel) != fingerprint) {
      return null;
    }
    return row;
  }

  /// rev-pr5273-title-changed：已认领的来源路径在指纹变化时仍指向原书。
  /// 书名是可变元数据，留到用户手动刷新时才读，网络来源也无需下载来判重。
  BookSourceRow? changedRow(String path, ScanBookItem item) {
    final String rel = relOf(path);
    if (!index.isChanged(rel) && !fingerprintChanged(path)) return null;
    final String? uid = index.uidOf(rel);
    if (uid == null) return null;
    final BookSourceRow? row = _rowByUid[uid];
    if (row == null || !owns(path, item, row)) return null;
    return row;
  }

  /// [path] 的内容指纹与索引里记下的那份**确实不同**（两边都有值且不等）：文件在
  /// 入库之后被换过。拿不到其中任何一个都不算「变了」（旧版索引没有签名、传输不给
  /// 元数据），只是不知道。
  bool fingerprintChanged(String path) {
    final String? recorded = index.signatureOf(relOf(path));
    final String? now = fingerprintOf(path);
    return recorded != null && now != null && recorded != now;
  }

  /// 不导入就能知道的书名（null = 要整本拿到手才知道，即远端 EPUB）。
  static Future<String?> predictTitle(ScanBookItem item, bool isLocal) async {
    // 与导入调用同口径（[SourceLibraryScanner._importBooks] 传给导入器的就是
    // `p.basename(item.bookPath)`）。
    final String fallback = p.basenameWithoutExtension(item.bookPath);
    if (item.isPdf) return fallback;
    if (!isLocal) return null;
    final String path = item.bookPath;
    final String? title = await runIsolateWithRoots(
      () => EpubParser.readTitleSync(path),
    );
    return title ?? fallback;
  }

  /// 标题 [title] 已被库里的书占着时返回那一行（导入器会按重复跳过）。
  BookSourceRow? rowForTitle(String title) =>
      _rowByTitleKey[sanitizeTtuFilename(title)];

  /// 书 [path] 对应库里的书行 [row]（刚导入的，或判重复撞上的）：只有那一行就是
  /// 本来源这个文件导进来的（`sourceId` 是本来源、PDF / EPUB 格式一致；EPUB 还要源
  /// 文件名一致——PDF 行的 `epubPath` 恒为书目录里的 `document.pdf`，书名就是文件名，
  /// 书名对上即文件名对上）才记进索引并记下内容指纹；别的来源 / 手动导入的同名书不
  /// 认领，只记下这个文件就是那一本（[SourceEntryIndex.link]），下一轮仍按标题预判跳过。
  ///
  /// [contentCurrent]：库里这本书的内容就是由 [path] **现在这份**原件产出的（刚导入、
  /// 或本轮拿它重建过）。为 false 且 [path] 早已认领这一行、指纹又与入库时记下的确实
  /// 不同（[fingerprintChanged]）时，原件是在入库之后被换过的：**不**把记下的指纹换成
  /// 现在的，只标「原件已变更」（拍板台 1DaVBFXQEIb），返回 true。记下的指纹因此始终是
  /// 「库里内容对应的那份原件」，标记在用户手动刷新（或原件换回去）之前每轮都成立。
  bool record(
    String path,
    ScanBookItem item,
    BookSourceRow row, {
    required bool contentCurrent,
  }) {
    _rowByTitleKey[sanitizeTtuFilename(row.title)] = row;
    if (row.uid.isNotEmpty) _rowByUid[row.uid] = row;
    final String rel = relOf(path);
    if (!owns(path, item, row)) {
      index.link(rel, row.uid, signature: isLocal ? null : fingerprintOf(path));
      return false;
    }
    if (!contentCurrent &&
        index.uidOf(rel) == row.uid &&
        fingerprintChanged(path)) {
      index.setChanged(rel, changed: true);
      return true;
    }
    index.put(rel, row.uid);
    final String? fingerprint = fingerprintOf(path);
    if (fingerprint != null) index.putSignature(rel, fingerprint);
    index.setChanged(rel, changed: false);
    return false;
  }

  /// 把 [record] 刚给 [path] 记下的认领 / 关联当场落库（没改动时不写）：扫描还没跑完用户就把
  /// 那本书删了时，删除事务靠它认出是哪个文件。
  Future<void> persistRecorded(String path) =>
      index.persist(db, <String>[relOf(path)]);

  /// 批量持久化一批 [record] 记下的认领 / 关联（与批量写书同一事务提交）。
  Future<void> persistRecordedBatch(Iterable<String> paths) {
    final List<String> rels = <String>[
      for (final String path in paths) relOf(path),
    ];
    if (rels.isEmpty) return Future<void>.value();
    return index.persist(db, rels);
  }

  /// 滚回本批未提交事务在内存中记下的认领与标题/uid 索引。
  void rollbackRecorded(
    Iterable<({String rel, String titleKey, String uid})> entries,
  ) {
    for (final ({String rel, String titleKey, String uid}) e in entries) {
      index.remove(e.rel);
      _rowByTitleKey.remove(e.titleKey);
      if (e.uid.isNotEmpty) _rowByUid.remove(e.uid);
    }
  }

  /// 撞上的同名行 [row] 没有来源、且宿主认这类行是早年扫描进来的旧行
  /// （[claimUnsourcedRows]）：按引擎 [adoptExistingBookForSource] 的保守判据（格式一致、
  /// EPUB 源文件名一致）回填本来源，返回回填后的行；认领不了原样返回。
  Future<BookSourceRow> adoptUnsourced(
    ScanBookItem item,
    BookSourceRow row,
  ) async {
    if (!claimUnsourcedRows || row.sourceId != null) return row;
    final String? uid = await adoptExistingBookForSource(
      db: db,
      sourceId: sourceId,
      proposedTitle: row.title,
      format: item.isPdf ? BookFormat.pdf : BookFormat.epub,
      sourceFileName: p.basename(item.bookPath),
    );
    if (uid == null) return row;
    return await rowOf(row.bookKey) ?? row;
  }

  /// 书行 [row] 是不是本来源这个文件 [path] 导进来的（[record] 的认领判据）：
  /// `sourceId` 是本来源、PDF / EPUB 格式一致，EPUB 还要源文件名一致。只有这样的行，
  /// 扫描才有资格拿 [path] 去重建它丢了的受管内容（BUG-5569）——手动导入 / 别的来源
  /// 的同名书不是这份原件的产物。
  bool owns(String path, ScanBookItem item, BookSourceRow row) {
    final String format = item.isPdf
        ? BookFormat.pdf.dbValue
        : BookFormat.epub.dbValue;
    return row.uid.isNotEmpty &&
        row.sourceId == sourceId &&
        row.format == format &&
        (item.isPdf || row.epubPath == p.basename(path));
  }

  /// 书行 [row]（标题撞上了 [item]）丢了受管内容时能不能拿 [item] 这份原件重建它：
  /// 格式一致（PDF 对 PDF、EPUB 对 EPUB）即可，**不要求**是本来源导入的
  /// （UXtYShn4Yj：手动导入 / 删掉又重新添加的来源导入的书，丢了内容后用户重新
  /// 扫描原件同样要能修回来——与导入器的就地恢复同一判据，见
  /// `book_content_restore.dart`）。内容完好 / 书目录在库外由 `_repairBookContent`
  /// 自己判。认领进索引（[record]）仍只认 [owns]。
  ///
  /// 本来源自己的行只由它自己那份文件重建（[owns]）：同一来源里两份同名文件时，撞上
  /// 的是另一份文件的行，拿这一份去重建就装错了书。
  bool canRebuild(String path, ScanBookItem item, BookSourceRow row) {
    final String format = item.isPdf
        ? BookFormat.pdf.dbValue
        : BookFormat.epub.dbValue;
    if (row.format != format) return false;
    return row.sourceId != sourceId || owns(path, item, row);
  }

  /// 书行 [bookKey] 的瘦投影（刚导入 / 判重复后补进内存表用）。
  Future<BookSourceRow?> rowOf(String bookKey) async {
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    if (row == null) return null;
    return BookSourceRow(
      bookKey: row.bookKey,
      uid: row.uid,
      title: row.title,
      format: row.format,
      epubPath: row.epubPath,
      extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      sourceId: row.sourceId,
    );
  }
}

class _BookAudiobookPlan {
  const _BookAudiobookPlan({
    required this.books,
    this.unclaimedUnits = const <AudiobookUnit>[],
    this.ambiguousBookPaths = const <String>[],
  });

  final List<ScanBookItem> books;
  final List<AudiobookUnit> unclaimedUnits;
  final List<String> ambiguousBookPaths;
}

/// 书 ↔ 有声书的 R2–R4（反馈 z398R0ndAw）：R1（同名 sidecar，[selectSidecarNames]）
/// 的结果原样保留，只把 R1 没配上音频的非 PDF 书，与 R1 没认领的音频、来源里的
/// 全部字幕交给引擎 [pairBooksWithAudiobooks]（同名子目录 / 卷号 / 独卷目录）。
///
/// 音频口径与 R1 同一条 [isSidecarAudioName]（不收 `.mp4`）；字幕口径同
/// [defaultSubtitleExts]。[context]：网络来源传 `p.url`，路径原样保留。
_BookAudiobookPlan _pairBookAudiobooks(
  List<ScanBookItem> r1,
  List<SourceFileEntry> files, {
  p.Context? context,
}) {
  final List<String> unpaired = <String>[
    for (final ScanBookItem item in r1)
      if (!item.isPdf && item.audioPaths.isEmpty) item.bookPath,
  ];
  if (unpaired.isEmpty) return _BookAudiobookPlan(books: r1);
  final Set<String> claimed = <String>{
    for (final ScanBookItem item in r1) ...item.audioPaths,
  };
  final List<String> audio = <String>[
    for (final SourceFileEntry e in files)
      if (!e.isDirectory &&
          isSidecarAudioName(e.name) &&
          !claimed.contains(e.path))
        e.path,
  ];
  if (audio.isEmpty) return _BookAudiobookPlan(books: r1);
  final BookAudiobookPairingPlan plan = pairBooksWithAudiobooks(
    unpairedBookPaths: unpaired,
    pairedBookPaths: <String>[
      for (final ScanBookItem item in r1)
        if (!item.isPdf && item.audioPaths.isNotEmpty) item.bookPath,
    ],
    unclaimedAudioPaths: audio,
    subtitlePaths: <String>[
      for (final SourceFileEntry e in files)
        if (!e.isDirectory && defaultSubtitleExts.contains(_extOf(e.name)))
          e.path,
    ],
    subtitleLangCode: kLearningLanguageCode,
    context: context,
  );
  return _BookAudiobookPlan(
    books: <ScanBookItem>[
      for (final ScanBookItem item in r1)
        if (plan.byBook[item.bookPath] case final BookAudiobookPairing pairing)
          ScanBookItem(
            bookPath: item.bookPath,
            subtitlePath: pairing.subtitlePath,
            audioPaths: pairing.audioPaths,
          )
        else
          item,
    ],
    unclaimedUnits: plan.unclaimedUnits,
    ambiguousBookPaths: plan.ambiguousBookPaths,
  );
}

/// 把扫描根里的纯页图归成可独立导入的卷目录。
///
/// 归组规则（单文件卷各一卷、包旁 sidecar 归包；根有页图 → 根一卷；否则每个含
/// 页图的直接子目录一卷；与 `.mokuro` / 单文件卷有包含关系的候选目录让位）下沉在
/// 引擎 [planMangaFolders]，与无头服务端的库扫描共用同一份实现；这里只做
/// [SourceFileEntry] → 路径列表的适配。
///
/// 本地与网络来源同一套归组规则；网络来源传 [context] = [p.url]（远端路径是正斜杠
/// / `https://` href），归出的卷目录仍是远端路径，由 [SourceLibraryScanner] 的
/// 远端分支先镜像到本地再导入。
MangaFolderPlan _planMangaVolumes({
  required List<SourceFileEntry> files,
  required String rootPath,
  p.Context? context,
}) {
  return planMangaFolders(
    rootPath: rootPath,
    context: context,
    // app 能把 PDF 栅格化成漫画，所以载体表比引擎缺省多一个 `.pdf`。
    carrierExtensions: <String>{
      for (final String ext in kScanMangaCarrierExtensions) '.$ext',
    },
    filePaths: <String>[
      for (final SourceFileEntry entry in files)
        if (!entry.isDirectory) entry.path,
    ],
  );
}

/// 书籍来源首次扫描默认每批原子提交的书本数（#5558 第二步 ④）。
const int kScanBookCommitBatchSize = 20;

/// 漫画来源首次扫描默认每批原子提交的卷数（#5558 第二步 ④）。
const int kScanMangaCommitBatchSize = 10;

/// Source-library scanner: scans one [SourceLibraryRow] root, inserts the media
/// owned by this source, and writes back the scan result.
class SourceLibraryScanner {
  SourceLibraryScanner(
    this._db, {
    required LibraryScanHost host,
    required BookAudiobookTranscribePort? transcribeAudiobook,
    MangaSevenZipExtractor? mangaSevenZipExtractor,
    void Function()? requestVideoContentFullHash,
    int bookCommitBatchSize = kScanBookCommitBatchSize,
    int mangaCommitBatchSize = kScanMangaCommitBatchSize,
    @visibleForTesting
    Future<void> Function(int batchIndex)? onBeforeBookBatchCommit,
    @visibleForTesting
    Future<void> Function(int batchIndex)? onBeforeMangaBatchCommit,
  }) : _host = host,
       _transcribeAudiobook = transcribeAudiobook,
       _videoRepo = VideoBookRepository(_db),
       _requestVideoContentFullHashOverride = requestVideoContentFullHash,
       _mangaSevenZipExtractor = mangaSevenZipExtractor,
       _bookCommitBatchSize = bookCommitBatchSize < 1 ? 1 : bookCommitBatchSize,
       _mangaCommitBatchSize = mangaCommitBatchSize < 1
           ? 1
           : mangaCommitBatchSize,
       _onBeforeBookBatchCommit = onBeforeBookBatchCommit,
       _onBeforeMangaBatchCommit = onBeforeMangaBatchCommit;

  final FushiDatabase _db;
  final int _bookCommitBatchSize;
  final int _mangaCommitBatchSize;
  final Future<void> Function(int batchIndex)? _onBeforeBookBatchCommit;
  final Future<void> Function(int batchIndex)? _onBeforeMangaBatchCommit;

  /// 宿主端口：传输、锁与进度、PDF、音乐 / 游戏、缺失对账的护栏（见 [LibraryScanHost]）。
  final LibraryScanHost _host;

  /// 视频扫描记下采样指纹后请求后台整文件哈希升级（拍板台
  /// hbk-audit-004-video-move-full-hash）；null = 走 [VideoBookRepository]
  /// 的进程级调度。测试注入空函数，改为手动跑 `upgradeVideoContentFingerprintsToFullHash`。
  final void Function()? _requestVideoContentFullHashOverride;

  /// 书籍来源里「配上了有声书音频却没有字幕」的书交给转录队列的端口（反馈
  /// z398R0ndAw）。null = 不转录（本机没有 ASR / 用户没开 / 调用方是音乐、视频这类
  /// 不扫书的入口），这类书计入 [SourceScanSummary.audiobookMissingSubtitleCount]。
  ///
  /// 构造参数是**必填**的可空参数：每个扫描入口都得显式表态，新增入口不会悄悄丢掉
  /// 这项能力。非空时扫描器仍只在本地、非 iOS 书签来源上调用它（转录要跑几个小时，
  /// 网络来源的音频不在本机，书签的访问窗口撑不到那时）。
  final BookAudiobookTranscribePort? _transcribeAudiobook;

  final VideoBookRepository _videoRepo;
  final MangaSevenZipExtractor? _mangaSevenZipExtractor;

  /// 计划里出现 PDF 时宿主必有 PDF 能力（没有的宿主在归类时就摘掉了 `.pdf`，见
  /// [planScanFromFileList] 的 `includePdf`）。
  PdfImportPort get _pdf =>
      _host.pdf ??
      (throw SourceImportUnavailableException(
        'PDF import is not available on ${_host.host.name}',
      ));

  /// Scans one source library.
  ///
  /// [fs] 是调用方注入的文件系统（测试替身 / 现成的网络文件系统），null = 由宿主
  /// 按来源行打开（[SourceTransportPort.open]）。按种类分派（种类登记
  /// [SourceLibraryKind]）：书 / 视频 / 漫画 / 有声书由本引擎扫，音乐 / 游戏由宿主扫
  /// （[LibraryScanHost.delegatedScanner]）；本宿主没接的种类如实报错。
  ///
  /// 入库后按种类在本宿主上的缺失策略（[SourceLibraryKind.missingPolicyOn]）处理消失的
  /// 文件：`prune` 的对账回收（护栏见 [LibraryScanHost.prune]），`keep` 的保留。最后回写
  /// 来源行的媒体数 / 时间 / 失败原因；任何中断扫描的异常记进 lastScanError（mediaCount
  /// 记失败前成功入库的数）。
  ///
  /// [restoreDissolvedGroups]：用户显式「恢复自动分组」时为 true——本轮扫描不再
  /// 尊重解散合集留下的墓碑（BUG-1739 的防复活门），把散开的视频按规则重新归组。
  /// 普通重扫 / 定时扫描一律 false，用户的解散照常保持。
  ///
  /// [oneShot]：[source] 是「导入文件夹（仅此一次）」的临时行（扫完即删）。视频来源里的
  /// 纯音频此时改为「仅此一次」导入音乐库，不登记挂在这个临时行上的常驻音乐来源。
  Future<SourceScanSummary> scan(
    SourceLibraryRow source, {
    SourceFileSystem? fs,
    bool restoreDissolvedGroups = false,
    bool oneShot = false,
  }) {
    // 每来源互斥（[LibraryScanHost.activity]）：所有入口都经这里，同一来源不会被并发
    // 扫；先拿来源锁再拿视频刮削门，不持门等锁。
    // BUG-5387：整次扫描登记成本库的后台工作。关库 / 换库（备份恢复、合并导入等）时被
    // 取消：取消后的 SQL 一条都发不出去（抛 [DatabaseWorkCancelledException]），关库等
    // 扫描退出后才真关，扫到一半的来源不会把旧库里的行身份写进换上来的新库。
    return _host.activity.run(
      source.id,
      () => _db.runBackgroundWork<SourceScanSummary>(
        'source.scan',
        (DatabaseWorkToken _) => _scanUnderLock(
          source,
          fs: fs,
          restoreDissolvedGroups: restoreDissolvedGroups,
          oneShot: oneShot,
        ),
      ),
    );
  }

  /// 网络漫画只建书架行和来源认领；本地来源永远按正常导入处理。
  static bool indexesRemoteManga(SourceLibraryRow source) =>
      source.mediaKind == SourceLibraryKind.manga.dbValue &&
      source.transport != 'local' &&
      sourceIndexesManga(source.configJson);

  Future<void> _indexRemoteManga(
    ScanPlan plan,
    _MangaSourceIdentity id,
    SourceFileSystem fs,
    _MangaVolumeTally tally,
  ) async {
    // [refetch]：已经下载过的卷在来源里变了，按普通导入那条路重取、就地更新；还没下载过
    // 的占位行不动，首开取到的就是最新的。
    Future<void> index(
      _MangaVolumeUnit unit,
      String title, {
      required Future<void> Function() refetch,
    }) => tally.attempt(unit.path, () async {
      final String path = unit.path;
      if (id.isIndexed(path)) {
        if (await id.changedVolumeOf(unit, fs) != null) await refetch();
        return false;
      }
      if (id.isRejected(path)) return false;
      if (p.url.extension(path).toLowerCase() == '.pdf') {
        throw const MangaImportException('PDF requires local import');
      }
      // 仅用目录名/文件名，不读清单。与普通导入同一个重复判据：已在库的书不再建占位，
      // 只有本来源另一个在场文件占着书名时才换名另建。
      final DuplicatePolicy? policy = await id.policyFor(
        path,
        title,
        indexOnly: true,
      );
      if (policy == null) return false;
      final String key = await EpubImporter.placeUnderResolvedTitle<String>(
        db: _db,
        proposedTitle: title,
        policy: policy,
        format: BookFormat.manga.dbValue,
        restore: (EpubBookRow _) =>
            throw StateError('Indexing never replaces existing content'),
        place: (String storedTitle, String bookKey, LiveExtractDirs _) async {
          final String dir = await MangaStorage.bookPath(bookKey);
          if (await FileSystemEntity.type(dir, followLinks: false) !=
              FileSystemEntityType.notFound) {
            throw const MangaImportException(
              'Volume directory is already in use',
            );
          }
          await _db.insertEpubBook(
            MangaImporter.bookRowFor(
              bookKey: bookKey,
              title: storedTitle,
              coverRel: '',
              bookDir: dir,
              pageCount: 0,
              importedAt: DateTime.now().millisecondsSinceEpoch,
              sourceId: id.sourceId,
              sourceMetadata: kRemoteMangaIndexMetadata,
            ),
          );
          return bookKey;
        },
      );
      await id.record(path, key);
      return true;
    });
    for (final ScanMangaItem item in plan.mangas) {
      await index(
        _MangaVolumeUnit.manifest(item),
        p.basenameWithoutExtension(sourceEntryBasename(item.mokuroPath)),
        refetch: () => _importRemoteMokuroVolume(item: item, id: id, fs: fs),
      );
    }
    for (final ScanMangaArchiveItem item in plan.mangaArchives) {
      await index(
        _MangaVolumeUnit.archive(item),
        p.basenameWithoutExtension(sourceEntryBasename(item.archivePath)),
        refetch: () => _importRemoteMangaCarrier(item: item, id: id, fs: fs),
      );
    }
    for (final ScanMangaFolderItem item in plan.mangaFolders) {
      await index(
        _MangaVolumeUnit.folder(item),
        item.series?.title ?? sourceEntryBasename(item.folderPath),
        refetch: () => _importRemoteMangaFolder(item: item, id: id, fs: fs),
      );
    }
  }

  /// 打开一卷内容不在本机的网络漫画时，向它的来源现取这一卷（[mangaContentFetchedOnOpen]：
  /// 还没下载过的占位行，或「仅索引」来源里下载过、内容又丢了的卷）；别的行是空操作。
  /// 缓存命中不访问网络；归档由现有导入器整卷解压，失败时保留同一书架身份供再次打开，
  /// 绝不顺带导入别的卷。
  ///
  /// 正常返回 = 正文已落位，或这一行不归这里取。取回来却不是漫画时占位行已被删掉
  /// （[_MangaSourceIdentity.rejectVolume]），以 [MangaImportException] 说明原因。
  Future<void> cacheMangaVolume(EpubBookRow row, {SourceFileSystem? fs}) async {
    final int? sid = row.sourceId;
    if (sid == null || row.format != BookFormat.manga.dbValue) return;
    final String dir = rootRegistry.localPathOrEmpty(row.extractDir);
    if (dir.isEmpty || await File(p.join(dir, row.epubPath)).exists()) return;
    final SourceLibraryRow? owner = await _db.getMediaSourceById(sid);
    if (owner == null ||
        !mangaContentFetchedOnOpen(
          sourceMetadata: row.sourceMetadata,
          transport: owner.transport,
          sourceConfigJson: owner.configJson,
        )) {
      return;
    }
    await _host.activity.run(
      sid,
      () => _db.runBackgroundWork<void>('source.cacheManga', (
        DatabaseWorkToken _,
      ) async {
        if (await File(p.join(dir, row.epubPath)).exists()) return;
        final SourceLibraryRow? source = await _db.getMediaSourceById(sid);
        if (source == null ||
            source.mediaKind != SourceLibraryKind.manga.dbValue ||
            !SourceLibraryKind.manga.allowsTransport(source.transport) ||
            source.transport == 'local') {
          throw const MangaImportException('Manga source is unavailable');
        }
        final OpenedSourceFileSystem opened = await _open(
          source,
          fs,
          streamNamespace: false,
        );
        try {
          final SourceFileSystem files = opened.files;
          final ({List<SourceFileEntry> entries, ScanPlan plan}) listing =
              await classifySourceListingInBackground(
                await files.listFiles(
                  source.rootPath,
                  recursive: source.recursive,
                ),
                sourceRoot: source.rootPath,
                scanRoot: opened.scanRoot,
                isLocal: false,
                mangaRootPath: source.rootPath,
                pathContext: p.url,
                detectBlurayDiscs: false,
                detectDvdDiscs: false,
                collectPureAudio: false,
                includePdf: _host.pdf != null,
                subtitleLanguage: _host.preferredSubtitleLanguage,
              );
          final ScanPlan plan = listing.plan;
          final _MangaSourceIdentity id = await _MangaSourceIdentity.load(
            db: _db,
            source: source,
            isLocal: false,
            claimUnsourcedRows: false,
            plan: plan,
            entries: listing.entries,
          );
          bool matches(String path) =>
              id.index.uidOf(id.relOf(path)) == row.uid;
          Future<bool> fetch() async {
            for (final ScanMangaItem item in plan.mangas) {
              if (matches(item.mokuroPath)) {
                await _importRemoteMokuroVolume(item: item, id: id, fs: files);
                return true;
              }
            }
            for (final ScanMangaArchiveItem item in plan.mangaArchives) {
              if (matches(item.archivePath)) {
                await _importRemoteMangaCarrier(item: item, id: id, fs: files);
                return true;
              }
            }
            for (final ScanMangaFolderItem item in plan.mangaFolders) {
              if (matches(item.folderPath)) {
                await _importRemoteMangaFolder(item: item, id: id, fs: files);
                return true;
              }
            }
            return false;
          }

          if (!await fetch()) {
            throw const MangaImportException(
              'Volume no longer present at this source',
            );
          }
          // 取到的是哪一版记在认领上，下一轮索引扫描据此判来源变了没有。
          await id.checkpoint();
          if (await _db.getEpubBookByUid(row.uid) == null) {
            throw MangaImportException(
              '${row.title} is not a manga volume; removed from the shelf',
            );
          }
        } finally {
          await opened.close();
        }
      }),
    );
  }

  /// 用户手动「从原件刷新」（拍板台 1DaVBFXQEIb）：书 [bookUid] 在来源 [source] 里的
  /// 原件入库之后被换过（成员行 `state = changed`），拿现在这份原件按**原条目**就地重建
  /// 正文，bookKey / uid / 进度 / 统计 / 合集 / 有声书对齐都留在原行上；成功后把成员行
  /// 记下的指纹换成现在的、撤掉标记。
  ///
  /// 与扫描同一把来源锁、同一套传输（网络来源先下到临时盘）。重建出的章节结构与原来
  /// 不同时 [BookSourceRefresh.structureChanged] 为 true：进度 / 对齐不重置，由调用方
  /// 提示「可能对不上」。没有标着变更的原件（已刷新过 / 原件又换回去了 / 不是本来源的
  /// 书）返回 null，什么都不做。来源读不了、原件不在、书目录在库外都以异常收场。
  Future<BookSourceRefresh?> refreshBookFromSource(
    SourceLibraryRow source,
    String bookUid, {
    SourceFileSystem? fs,
  }) => _host.activity.run(
    source.id,
    () => _db.runBackgroundWork<BookSourceRefresh?>(
      'source.refreshBook',
      (DatabaseWorkToken _) => _refreshBookFromSource(source, bookUid, fs),
    ),
  );

  Future<BookSourceRefresh?> _refreshBookFromSource(
    SourceLibraryRow source,
    String bookUid,
    SourceFileSystem? fs,
  ) async {
    final String? accessError = await _host.ensureSourceAccess(source);
    if (accessError != null) throw SourceContentMissingException(accessError);
    final SourceEntryIndex index = await SourceEntryIndex.load(
      _db,
      source.id,
      SourceLibraryKind.book,
    );
    final List<String> changed = <String>[
      for (final String rel in index.relsOf(bookUid))
        if (index.isChanged(rel)) rel,
    ]..sort();
    if (changed.isEmpty) return null;
    final String rel = changed.first;
    BookSourceRow? row;
    for (final BookSourceRow r in await loadBookSourceRows(_db)) {
      if (r.uid == bookUid && r.sourceId == source.id) row = r;
    }
    if (row == null) return null;
    final OpenedSourceFileSystem opened = await _open(
      source,
      fs,
      streamNamespace: false,
    );
    try {
      final SourceFileSystem files = opened.files;
      final String path = files.isLocal
          ? bookSourceAbsPath(source.rootPath, rel)
          : p.url.join(source.rootPath, rel);
      final String? fingerprint = files.isLocal
          ? localSourceContentFingerprint(path)
          : await _remoteContentFingerprint(files, path);
      if (files.isLocal && fingerprint == null) {
        throw SourceContentMissingException(
          'the source file is no longer there: $path',
        );
      }
      final ScanBookItem item = ScanBookItem(bookPath: path);
      final String extractDir = row.extractDir;
      final String fileName = row.epubPath;
      Future<String?> readTitle() async {
        if (item.isPdf) return null;
        return runIsolateWithRoots(
          () => EpubParser.readExtractedTitle(extractDir, fileName),
        );
      }

      // 旧树损坏不能挡住从原件恢复。读不到旧标题时不替换已有的显示名。
      String? previousTitle;
      try {
        previousTitle = await readTitle();
      } on Exception catch (error) {
        _log('SourceLibraryScanner could not read old EPUB title: $error');
      }
      final bool? structureChanged = await _rebuildBookContent(
        item,
        row,
        files,
      );
      if (structureChanged == null) return null;
      final String? sourceTitle = await readTitle();
      if (fingerprint != null) index.putSignature(rel, fingerprint);
      index.setChanged(rel, changed: false);
      await index.save(_db);
      _log(
        'SourceLibraryScanner refreshed ${row.title} from $path '
        '(structureChanged=$structureChanged)',
      );
      return BookSourceRefresh(
        previousTitle: previousTitle,
        sourceTitle: sourceTitle,
        bookKey: row.bookKey,
        structureChanged: structureChanged,
        hasAudiobook:
            await AudiobookRepository(_db).registrationForBook(row.bookKey) !=
            null,
      );
    } finally {
      await opened.close();
    }
  }

  /// 远端文件 [path] 现在的内容指纹（列一次它所在的目录，不递归）；传输不给元数据时 null。
  static Future<String?> _remoteContentFingerprint(
    SourceFileSystem fs,
    String path,
  ) async {
    final String normalized = p.url.normalize(path);
    for (final SourceFileEntry entry in await fs.listFiles(
      p.url.dirname(path),
      recursive: false,
    )) {
      if (!entry.isDirectory && p.url.normalize(entry.path) == normalized) {
        return entry.contentFingerprint;
      }
    }
    return null;
  }

  Future<SourceScanSummary> _scanUnderLock(
    SourceLibraryRow source, {
    SourceFileSystem? fs,
    required bool restoreDissolvedGroups,
    required bool oneShot,
  }) async {
    // 以前的进程在扫描中途被杀留下的东西（「仅此一次」的临时来源行、临时目录）。
    await _host.beforeScan();
    // 等锁期间这一行可能已被删掉（残留清扫持锁删了这条临时行，或用户删了来源）：
    // 不在已删的行上扫，否则导入的媒体挂到不存在的来源上（拍板台 design-nmv-fyi-tail ③）。
    if (await _db.getMediaSourceById(source.id) == null) {
      return SourceScanSummary(
        sourceId: source.id,
        mediaKind: source.mediaKind,
        discoveredPaths: const <String>[],
        importedMediaCount: 0,
        error: _host.blockedMessage(SourceScanBlock.sourceRemoved),
        blocked: SourceScanBlock.sourceRemoved,
      );
    }
    return _scanGated(
      source,
      fs: fs,
      restoreDissolvedGroups: restoreDissolvedGroups,
      oneShot: oneShot,
    );
  }

  Future<SourceScanSummary> _scanGated(
    SourceLibraryRow source, {
    SourceFileSystem? fs,
    required bool restoreDissolvedGroups,
    required bool oneShot,
  }) {
    if (source.mediaKind != SourceLibraryKind.video.dbValue) {
      return _scanUnlocked(source, fs: fs);
    }
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) {
      return Future<SourceScanSummary>.value(
        SourceScanSummary(
          sourceId: source.id,
          mediaKind: source.mediaKind,
          discoveredPaths: const <String>[],
          importedMediaCount: 0,
          error: _host.blockedMessage(SourceScanBlock.videoScrapeMaintenance),
          blocked: SourceScanBlock.videoScrapeMaintenance,
        ),
      );
    }
    return _scanUnlocked(
      source,
      fs: fs,
      restoreDissolvedGroups: restoreDissolvedGroups,
      oneShot: oneShot,
    ).whenComplete(lease.release);
  }

  /// 由宿主扫描的种类（音乐 / 游戏）：引擎只负责锁、访问、回写来源行。
  Future<SourceScanSummary> _scanDelegated(
    SourceLibraryRow source,
    DelegatedSourceScan delegated,
    SourceFileSystem? fs,
  ) async {
    final DelegatedScanOutcome result = await delegated(source, fs);
    await _db.updateMediaSourceScanResult(
      id: source.id,
      mediaCount: result.imported,
      lastScannedAt: DateTime.now(),
      lastScanError: result.error,
    );
    result.afterCommit?.call();
    return SourceScanSummary(
      sourceId: source.id,
      mediaKind: source.mediaKind,
      discoveredPaths: List<String>.unmodifiable(result.discovered),
      importedMediaCount: result.imported,
      error: result.error,
    );
  }

  /// 打开 [source] 的文件系统：调用方注入了 [fs] 就按同一规则映射命名空间（不关它），
  /// 否则交宿主打开。
  Future<OpenedSourceFileSystem> _open(
    SourceLibraryRow source,
    SourceFileSystem? fs, {
    required bool streamNamespace,
    void Function(String dirPath, Object error)? onUnreadableDirectory,
  }) async {
    if (fs != null) {
      return _host.transport.adopt(
        source,
        fs,
        streamNamespace: streamNamespace,
      );
    }
    // 列目录进度报给宿主（来源页行内显示，拍板台 design-nmv-scan-progress）。
    return _host.transport.open(
      source,
      streamNamespace: streamNamespace,
      onUnreadableDirectory: onUnreadableDirectory,
      onDirectoryListed: (String dirPath, int filesSoFar) =>
          _host.activity.reportListing(source.id, dirPath, filesSoFar),
    );
  }

  Future<SourceScanSummary> _scanUnlocked(
    SourceLibraryRow source, {
    SourceFileSystem? fs,
    bool restoreDissolvedGroups = false,
    bool oneShot = false,
  }) async {
    // iOS：本地来源在沙盒外，不先激活书签 `dart:io` 一个文件都列不出（BUG-3697）。
    // 激活失败（没存书签 / 解析失败 / 文件夹被挪走）是**整次扫描**读不了，写明原因
    // 后直接收尾，不把「读不到」伪装成「0 个媒体」。其它宿主恒返回 null。
    final String? accessError = await _host.ensureSourceAccess(source);
    if (accessError != null) {
      await _db.updateMediaSourceScanResult(
        id: source.id,
        mediaCount: 0,
        lastScannedAt: DateTime.now(),
        lastScanError: accessError,
      );
      return SourceScanSummary(
        sourceId: source.id,
        mediaKind: source.mediaKind,
        discoveredPaths: const <String>[],
        importedMediaCount: 0,
        error: accessError,
      );
    }
    // 值域显式化：落库串经种类登记严格解析；未知串与本宿主没接的种类如实失败。
    final SourceLibraryKind? kind = SourceLibraryKind.tryParse(
      source.mediaKind,
    );
    final DelegatedSourceScan? delegated = kind == null
        ? null
        : _host.delegatedScanner(kind);
    if (delegated != null) return _scanDelegated(source, delegated, fs);
    // 列目录时读不了的子目录（本地来源）：跳过它继续扫，收尾时记进部分失败汇总。
    final List<String> unreadableDirs = <String>[];
    OpenedSourceFileSystem? opened;
    String? scanError;
    final _KindScanOutcome out = _KindScanOutcome();
    try {
      if (kind == null || !kind.isHostedOn(_host.host)) {
        throw SourceScanRejectedException(
          'Unsupported media kind for scan on this host: ${source.mediaKind} '
          '(expected ${SourceLibraryKind.hostedOn(_host.host).map((SourceLibraryKind k) => k.dbValue).join(' | ')})',
        );
      }
      // 传输白名单取自种类登记：视频网络来源支持 SFTP、WebDAV 与 AList/OpenList，按流
      // 媒体书原地入库播放（FTP 读不了区间、拖不了进度条）；有声书只收本地。
      if (!kind.allowsTransport(source.transport)) {
        throw SourceScanRejectedException(
          'Sources of kind ${kind.dbValue} support '
          '${<String>['local', ...kind.networkTransports].join('/')} only',
        );
      }
      opened = await _open(
        source,
        fs,
        streamNamespace: kind == SourceLibraryKind.video,
        onUnreadableDirectory: (String dirPath, Object _) =>
            unreadableDirs.add(dirPath),
      );
      // 扫描根与条目同一命名空间：作品归组按「相对扫描根」算目录。
      final SourceFileSystem files = opened.files;
      final String scanRoot = opened.scanRoot;
      final List<SourceFileEntry> listed = await files.listFiles(
        source.rootPath,
        recursive: source.recursive,
      );
      // 读不了的子目录里，系统目录（`System Volume Information` 等）本来就不扫，不算
      // 失败；其余的如实报出来——里面的媒体这一轮没进得来。
      final List<String> skippedDirs = <String>[
        for (final String dir in unreadableDirs)
          if (!isSourceScanJunkPath(dir, scanRoot: scanRoot, isDirectory: true))
            dir,
      ];
      if (skippedDirs.isNotEmpty) {
        out.notePartial(
          '${skippedDirs.length} folder(s) could not be read and were '
          'skipped. First: ${skippedDirs.first}',
        );
      }
      // 系统 / 垃圾条目（回收站、`._` 资源叉、NAS 索引目录）与下载暂存目录在这里一起
      // 滤掉，后面的归类只看扩展名。过滤 + 归类在后台 isolate 跑（大来源上同步跑会
      // 卡 UI 几百毫秒，#3722 m2 gap-scanner-5）。
      final ({List<SourceFileEntry> entries, ScanPlan plan}) classified =
          await classifySourceListingInBackground(
            listed,
            sourceRoot: source.rootPath,
            scanRoot: scanRoot,
            isLocal: files.isLocal,
            mangaRootPath: kind == SourceLibraryKind.manga
                ? source.rootPath
                : null,
            pathContext: files.isLocal ? null : p.url,
            detectBlurayDiscs: files.isLocal && kind == SourceLibraryKind.video,
            detectDvdDiscs: files.isLocal && kind == SourceLibraryKind.video,
            collectPureAudio:
                kind == SourceLibraryKind.video && _host.pureAudio != null,
            includePdf: _host.pdf != null,
            subtitleLanguage: _host.preferredSubtitleLanguage,
          );
      final List<SourceFileEntry> entries = classified.entries;
      final ({ScanPlan plan, Set<String> dismissedPaths}) settled =
          await _settleDismissals(
            source,
            kind,
            classified.plan,
            scanRoot: scanRoot,
            isLocal: files.isLocal,
            entries: entries,
          );
      final ScanPlan plan = settled.plan;
      out.discoveredPaths = <String>[
        for (final ScanBookItem item in plan.books) item.bookPath,
        for (final ScanVideoItem item in plan.videos) item.videoPath,
        for (final ScanPlaylistItem item in plan.playlists) item.playlistPath,
        for (final ScanMangaItem item in plan.mangas) item.mokuroPath,
        for (final ScanMangaArchiveItem item in plan.mangaArchives)
          item.archivePath,
        for (final ScanMangaFolderItem item in plan.mangaFolders)
          item.folderPath,
        for (final ScanBlurayDiscItem item in plan.blurayDiscs)
          item.discRootPath,
        for (final ScanDvdDiscItem item in plan.dvdDiscs) item.discRootPath,
      ];
      final _EngineKindScanner? engineScan = _kEngineKindScanners[kind];
      if (engineScan == null) {
        // 本宿主登记成已接、却既没有引擎扫描器也没给委托扫描器：宿主装配缺口。
        throw InvariantError(
          '${kind.dbValue} sources are hosted on ${_host.host.name} but no '
          'scanner was provided',
        );
      }
      await engineScan.scan(
        this,
        _KindScanRun(
          source: source,
          kind: kind,
          files: files,
          scanRoot: scanRoot,
          entries: entries,
          plan: plan,
          listedPlan: classified.plan,
          dismissedPaths: settled.dismissedPaths,
          prune:
              kind.missingPolicyOn(_host.host) == SourceMissingPolicy.prune &&
              _host.prune.enabled &&
              files.isLocal,
          restoreDissolvedGroups: restoreDissolvedGroups,
          oneShot: oneShot,
        ),
        out,
      );
    } on Exception catch (e, stack) {
      // 只收运行期失败（含开扫前被拒的 [SourceScanRejectedException]）；编程错误（Error）
      // 照常上抛，不记成 lastScanError 后吞掉。
      // BUG-5387：库要关（换库）了，整次扫描停下，不当成单个文件失败接着扫。
      if (e is DatabaseWorkCancelledException) rethrow;
      scanError = e.toString();
      _log(
        'SourceLibraryScanner.scan failed for '
        'source ${source.id} (${source.rootPath}): $e\n$stack',
      );
    } finally {
      await opened?.close();
    }

    // 整次扫描中断的异常优先；没有它时，逐文件失败的汇总才是本次要报的错。
    scanError ??= out.partialError;
    await _db.updateMediaSourceScanResult(
      id: source.id,
      mediaCount: out.mediaCount,
      lastScannedAt: DateTime.now(),
      lastScanError: scanError,
    );
    final _BookImportTally? bookTally = out.bookTally;
    return SourceScanSummary(
      sourceId: source.id,
      mediaKind: source.mediaKind,
      discoveredPaths: List<String>.unmodifiable(out.discoveredPaths),
      importedMediaCount: out.mediaCount,
      createdVideoUids: out.grouping.createdVideoUids,
      reusedVideoUids: out.grouping.reusedVideoUids,
      createdCollectionIds: out.grouping.createdCollectionIds,
      updatedCollectionIds: out.grouping.updatedCollectionIds,
      newVideoUids: List<String>.unmodifiable(out.newVideoUids),
      attachedAudiobookCount: bookTally?.attached ?? 0,
      audiobookMissingSubtitleCount:
          (bookTally?.missingSubtitle ?? 0) +
          (out.audiobookTally?.needSubtitle ?? 0),
      audiobookTranscribeQueuedCount: bookTally?.transcribeQueued ?? 0,
      audiobookUpdatedCount: out.audiobookTally?.updated ?? 0,
      retiredMangaSeriesCount: out.mangaTally?.retired ?? 0,
      sourceChangedBookCount: bookTally?.changedPaths.length ?? 0,
      audiobookReferencedCount: bookTally?.referencedPaths.length ?? 0,
      ambiguousAudiobookBookPaths: bookTally == null
          ? const <String>[]
          : List<String>.unmodifiable(bookTally.ambiguous),
      prune: out.pruneReport,
      error: scanError,
    );
  }

  /// 从计划里去掉用户移除过的单元（[settleSourceDismissals]，全部种类同一个入口；有声书的
  /// 归组单元在 [importAudiobookSource] 里才划出来，那里调同一个函数）。
  ///
  /// 原盘以整张盘为单位：盘内有标题被移除、又一条都不在库里了，整张盘不再导入；还有别的
  /// 标题在库的盘照常对齐，被移除的那几条由 [_KindScanRun.dismissedPaths] 挡掉。
  Future<({ScanPlan plan, Set<String> dismissedPaths})> _settleDismissals(
    SourceLibraryRow source,
    SourceLibraryKind kind,
    ScanPlan plan, {
    required String scanRoot,
    required bool isLocal,
    required List<SourceFileEntry> entries,
  }) async {
    if (kind == SourceLibraryKind.audiobook) {
      return (plan: plan, dismissedPaths: const <String>{});
    }
    final p.Context context = isLocal ? p.context : p.url;
    String relOf(String path) => isLocal
        ? bookSourceRelPath(scanRoot, path)
        : p.url.relative(
            p.url.normalize(path),
            from: p.url.normalize(scanRoot),
          );
    final List<String> discRoots = <String>[
      for (final ScanBlurayDiscItem i in plan.blurayDiscs) i.discRootPath,
      for (final ScanDvdDiscItem i in plan.dvdDiscs) i.discRootPath,
    ];
    Map<String, String?>? remoteFingerprints;
    final Set<String> skipped = await settleSourceDismissals(
      _db,
      sourceId: source.id,
      units: <String, String>{
        for (final String path in <String>[
          for (final ScanBookItem i in plan.books) i.bookPath,
          for (final ScanVideoItem i in plan.videos) i.videoPath,
          for (final ScanPlaylistItem i in plan.playlists) i.playlistPath,
          for (final ScanMangaItem i in plan.mangas) i.mokuroPath,
          for (final ScanMangaArchiveItem i in plan.mangaArchives)
            i.archivePath,
          for (final ScanMangaFolderItem i in plan.mangaFolders) i.folderPath,
        ])
          relOf(path): path,
      },
      containers: <String>[for (final String root in discRoots) relOf(root)],
      isLocal: isLocal,
      fingerprintOf: (String path) =>
          (remoteFingerprints ??= _remoteFingerprints(entries))[path],
    );
    if (skipped.isEmpty) {
      return (plan: plan, dismissedPaths: const <String>{});
    }
    final Set<String> goneDiscs = <String>{};
    if (discRoots.isNotEmpty) {
      final List<String> inLibrary = <String>[
        for (final SourceEntryRow row in await SourceEntryStore(
          _db,
        ).entriesOf(source.id))
          if (row.entryRole == SourceEntryRole.primary.dbValue) row.relPath,
      ];
      for (final String root in discRoots) {
        final String rel = relOf(root);
        bool onDisc(String member) => sourceUnitContains(rel, member);
        if (skipped.any(onDisc) && !inLibrary.any(onDisc)) goneDiscs.add(root);
      }
    }
    return (
      plan: plan.without(
        (String path) =>
            goneDiscs.contains(path) || skipped.contains(relOf(path)),
      ),
      dismissedPaths: <String>{
        for (final String rel in skipped)
          normalizeVideoPath(context.join(scanRoot, rel)),
      },
    );
  }

  static Map<String, String?> _remoteFingerprints(
    List<SourceFileEntry> entries,
  ) => <String, String?>{
    for (final SourceFileEntry e in entries)
      if (!e.isDirectory) e.path: e.contentFingerprint,
  };

  Future<void> _scanBookKind(_KindScanRun run, _KindScanOutcome out) async {
    _host.activity.beginImport(run.source.id, run.plan.books.length);
    final _BookImportTally books = await _importBooks(
      run.plan,
      run.source,
      run.files,
      entries: run.entries,
      subtitlePaths: <String>[
        for (final SourceFileEntry e in run.entries)
          if (!e.isDirectory && defaultSubtitleExts.contains(_extOf(e.name)))
            e.path,
      ],
    );
    out.mediaCount = books.imported;
    out.bookTally = books;
    // 与视频（BUG-2570）/ 漫画同语义：一本书失败不作废其余的书。
    if (books.failedPaths.isNotEmpty) {
      out.notePartial(
        'Imported ${books.imported} book(s); '
        '${books.failedPaths.length} failed. First failure: '
        '${p.basename(books.failedPaths.first)} — '
        '${books.firstError}',
      );
    }
    // BUG-5569：受管内容丢了、按原条目从一份**变过的**原件重建的书：进度 / 对齐
    // 留在原条目上不重置，但可能对不上新内容，必须让用户看得见。
    if (books.repairedFromChangedPaths.isNotEmpty) {
      out.notePartial(
        'Rebuilt missing content of '
        '${books.repairedFromChangedPaths.length} book(s) from a source '
        'file that changed since import; saved reading positions may '
        'not match. First: '
        '${p.basename(books.repairedFromChangedPaths.first)}',
      );
    }
    if (books.cuesNotSplitPaths.isNotEmpty) {
      out.notePartial(
        '${books.cuesNotSplitPaths.length} audiobook(s) have subtitles that '
        'stay on the first audio file. First: '
        '${p.basename(books.cuesNotSplitPaths.first)} — '
        '${books.firstCuesNotSplitReason}',
      );
    }
    if (run.prune && books.claims != null) {
      out.pruneReport = await _pruneBookClaims(
        run.source,
        run.kind,
        books.claims!,
      );
    }
    // 与视频分支对称：入库后把分卷按系列持久归组（BUG-3441）。不留到书架页
    // 打开才归——本机作为互联 host / 合集云同步源时，对端拿到的归属来自这里。
    await BookSeriesGrouping.of(_db).settle();
  }

  Future<void> _scanVideoKind(_KindScanRun run, _KindScanOutcome out) async {
    // 导入阶段的进度总数 = 逐条走一遍的视频与清单；蓝光 / DVD 光盘整批交给光盘导入器，
    // 数量少，不计。
    _host.activity.beginImport(
      run.source.id,
      run.plan.videos.length + run.plan.playlists.length,
    );
    // 导入前就是本来源成员的条目：对账只在它们上面判失效（本轮新导入的行文件必然在，
    // 算进分母会让整库搬家刚好卡在比例阈值上放行）。
    final Set<String>? baselineVideoUids = run.prune
        ? <String>{
            for (final SourceEntryRow e in await SourceEntryStore(
              _db,
            ).entriesOf(run.source.id))
              if (e.entryRole == SourceEntryRole.primary.dbValue &&
                  e.mediaType == SourceLibraryKind.video.dbValue &&
                  e.mediaUid != null)
                e.mediaUid!,
          }
        : null;
    // Video source imports both single videos and m3u8/m3u playlists
    // (TODO-1237).
    final ({
      List<String> createdPaths,
      List<String> createdUids,
      List<String> failedPaths,
      Object? firstError,
    })
    imported = await _importVideos(
      run.plan,
      run.source.id,
      run.files,
      groupingMode: run.source.videoGroupingMode,
    );
    final List<String> createdVideoPaths = imported.createdPaths;
    out.newVideoUids = imported.createdUids;
    out.mediaCount = createdVideoPaths.length;
    // BUG-2570：部分文件失败不再作废整批。把「几个失败 / 第一个是谁 / 为什么」
    // 汇总成一条能照着查的错误，成功的条目照常计数入库。真正中断扫描的异常
    // 仍走下面的总 catch 覆盖它（那是整次扫描没跑完，比部分失败更严重）。
    if (imported.failedPaths.isNotEmpty) {
      out.notePartial(
        'Imported ${createdVideoPaths.length} video(s); '
        '${imported.failedPaths.length} failed. First failure: '
        '${p.basename(imported.failedPaths.first)} — '
        '${imported.firstError}',
      );
    }
    // 成员对齐 + 收尾本轮：计划见到的文件（光盘按盘根）在场，其余成员标缺失。缺失
    // 策略按宿主：app 只记状态（保留行），服务端接着对账回收。
    final Set<String> foundVideoPaths = scanPlanVideoFoundPaths(run.listedPlan);
    final Map<String, String?> remoteFingerprints = run.files.isLocal
        ? const <String, String?>{}
        : _remoteFingerprints(run.entries);
    await syncVideoSourceMembers(
      _db,
      sourceId: run.source.id,
      rootPath: run.scanRoot,
      isLocal: run.files.isLocal,
      foundPaths: foundVideoPaths,
      discRoots: <String>[
        for (final ScanBlurayDiscItem item in run.listedPlan.blurayDiscs)
          item.discRootPath,
        for (final ScanDvdDiscItem item in run.listedPlan.dvdDiscs)
          item.discRootPath,
      ],
      fingerprintOf: (String path) => remoteFingerprints[path],
    );
    if (baselineVideoUids != null) {
      out.pruneReport = await pruneMissingVideoRows(
        db: _db,
        repository: _videoRepo,
        sourceId: run.source.id,
        root: Directory(run.source.rootPath),
        foundAny: foundVideoPaths.isNotEmpty,
        baselineBookUids: baselineVideoUids,
        threshold: _host.prune.threshold,
        force: _host.prune.force,
      );
    }
    // 来源扫描与旧「导入视频文件夹」共用同一套作品/季/集解析规则：散片
    // 保持独立，多集整理为 playlist 合集。先完成逐文件入库，字幕 cue / 封面
    // 的既有增强不变；再只做归组，重扫复用已有成员且不删除缺失文件。
    // 网络（WebDAV）来源同样归组：文件名解析统一走解码 basename
    // （sourceEntryBasename）。来源库条目路径进到这里已是解码态（见该函数
    // 文档），所以取末段即可，不能再解一次。
    out.grouping =
        await VideoFolderGroupCoordinator(
          database: _db,
          repository: _videoRepo,
        ).groupPaths(
          videoPaths: <String>[
            for (final ScanVideoItem item in run.plan.videos)
              if (_joinsVideoGrouping(
                item.videoPath,
                run.source.videoGroupingMode,
              ))
                item.videoPath,
          ],
          createdVideoPaths: createdVideoPaths,
          sourceId: run.source.id,
          groupingMode: run.source.videoGroupingMode,
          sourceRoot: run.scanRoot,
          restoreDissolvedGroups: run.restoreDissolvedGroups,
        );
    // 归组之后的入库后增强（AI 排序、AI 整理）由宿主排，不阻塞扫描。
    _host.onVideoGrouped(<int>[
      ...out.grouping.createdCollectionIds,
      ...out.grouping.updatedCollectionIds,
    ]);
    final Set<String> audioOnlyPlaylists = <String>{};
    final ({int imported, List<String> failedPaths, Object? firstError})
    playlists = await _importPlaylists(
      run.plan,
      run.source.id,
      run.files,
      audioOnlyPlaylists: audioOnlyPlaylists,
      restoreDissolvedGroups: run.restoreDissolvedGroups,
      dismissedPaths: run.dismissedPaths,
    );
    out.mediaCount += playlists.imported;
    if (playlists.failedPaths.isNotEmpty) {
      out.notePartial(
        'Imported ${playlists.imported} playlist(s); '
        '${playlists.failedPaths.length} failed. First failure: '
        '${p.basename(playlists.failedPaths.first)} — '
        '${playlists.firstError}',
      );
    }
    out.mediaCount += await _importBlurayDiscs(
      run.plan,
      run.source.id,
      restoreDissolvedGroups: run.restoreDissolvedGroups,
      dismissedPaths: run.dismissedPaths,
    );
    final ({int imported, List<String> failed}) dvd = await _importDvdDiscs(
      run.plan,
      run.source.id,
      restoreDissolvedGroups: run.restoreDissolvedGroups,
      dismissedPaths: run.dismissedPaths,
    );
    out.mediaCount += dvd.imported;
    // IFO 损坏的盘明确报出来（与 BUG-2570 部分失败同语义：其余盘照常入库）。
    if (dvd.failed.isNotEmpty) {
      out.notePartial(
        '${dvd.failed.length} DVD(s) unreadable. '
        'First: ${dvd.failed.first}',
      );
    }
    // 归组 / 播放列表 / 光盘改了成员归属（单集并进合集、新建光盘行）：再对齐一次成员，
    // 状态沿用本轮已收尾的结果。
    await syncVideoSourceMembers(
      _db,
      sourceId: run.source.id,
      rootPath: run.scanRoot,
      isLocal: run.files.isLocal,
      fingerprintOf: (String path) => remoteFingerprints[path],
    );
    if (run.source.videoGroupingMode != 'folder') {
      await VideoSourceMetadataIndexer(_db).index(run.source);
    }
    // 纯音频交给音乐库（反馈 QAondMh4M5）：本地登记本地音乐来源，网络来源登记同一台
    // 服务器上的网络音乐来源（条目与视频行同一命名空间，路径按 `p.url` 语义）。登记
    // 失败（根不可读等）记进本来源的部分失败，视频照常。
    // 本地来源每次扫完都要交接——哪怕这次一个纯音频都没有：最后一个音频目录被删、
    // 或里面放进了视频时，正是要撤掉以前自动登记的音乐来源的时候。只有扫描完整
    // 成功（没有部分失败）才对账撤销；部分失败时只登记、不撤。网络来源不对账，
    // 没有纯音频就不用交接。
    final PureAudioHandoffPort? pureAudio = _host.pureAudio;
    if (pureAudio != null &&
        (run.files.isLocal || run.plan.pureAudioPaths.isNotEmpty)) {
      final p.Context ctx = run.files.isLocal ? p.context : p.url;
      final List<String> videoMediaDirs = <String>[
        for (final ScanVideoItem item in run.listedPlan.videos)
          ctx.dirname(item.videoPath),
        // CD 抓轨清单不应把同目录的音轨变成视频的外挂音轨。
        for (final ScanPlaylistItem item in run.listedPlan.playlists)
          if (!audioOnlyPlaylists.contains(item.playlistPath))
            ctx.dirname(item.playlistPath),
        for (final ScanBlurayDiscItem item in run.listedPlan.blurayDiscs)
          item.discRootPath,
        // DVD 盘根是目录；`.iso` 镜像是文件，算它所在目录。
        for (final ScanDvdDiscItem item in run.listedPlan.dvdDiscs)
          ctx.extension(item.discRootPath).toLowerCase() == '.iso'
              ? ctx.dirname(item.discRootPath)
              : item.discRootPath,
      ];
      final List<String> videoFilePaths = <String>[
        for (final ScanVideoItem item in run.listedPlan.videos) item.videoPath,
      ];
      final List<String> musicErrors = run.files.isLocal
          ? await pureAudio.adoptLocal(
              owner: run.source,
              reconcile: out.partialError == null,
              oneShot: run.oneShot,
              audioPaths: run.plan.pureAudioPaths,
              videoMediaDirs: videoMediaDirs,
              videoFilePaths: videoFilePaths,
            )
          : await pureAudio.adoptRemote(
              videoSource: run.source,
              scanRoot: run.scanRoot,
              audioPaths: run.plan.pureAudioPaths,
              videoMediaDirs: videoMediaDirs,
              videoFilePaths: videoFilePaths,
            );
      if (musicErrors.isNotEmpty) {
        out.notePartial(
          'Music library could not scan ${musicErrors.length} '
          'audio folder(s). First: ${musicErrors.first}',
        );
      }
    }
  }

  Future<void> _scanMangaKind(_KindScanRun run, _KindScanOutcome out) async {
    _host.activity.beginImport(
      run.source.id,
      run.plan.mangas.length +
          run.plan.mangaArchives.length +
          run.plan.mangaFolders.length,
    );
    final _MangaVolumeTally manga = await _importManga(
      run.plan,
      run.source,
      run.files,
      run.entries,
    );
    out.mediaCount = manga.imported;
    out.mangaTally = manga;
    // 与视频分支同语义（BUG-2570）：部分卷失败不作废整批。
    if (manga.failedPaths.isNotEmpty) {
      out.notePartial(
        'Imported ${manga.imported} manga volume(s); '
        '${manga.failedPaths.length} failed. First failure: '
        '${p.basename(manga.failedPaths.first)} — '
        '${manga.firstError}',
      );
    }
    // BUG-5569：同书籍分支，页数变了的就地重建要让用户看得见。
    if (manga.repairedFromChangedPaths.isNotEmpty) {
      out.notePartial(
        'Rebuilt missing content of '
        '${manga.repairedFromChangedPaths.length} manga volume(s) from '
        'a source whose page count changed since import; saved reading '
        'positions may not match. First: '
        '${p.basename(manga.repairedFromChangedPaths.first)}',
      );
    }
    if (run.prune && manga.claims != null) {
      out.pruneReport = await _pruneBookClaims(
        run.source,
        run.kind,
        manga.claims!,
      );
    }
    await BookSeriesGrouping.of(_db).settle();
  }

  Future<void> _scanAudiobookKind(
    _KindScanRun run,
    _KindScanOutcome out,
  ) async {
    final AudiobookSourceTally audiobooks = await _importAudiobooks(
      run.source,
      run.entries,
    );
    out.audiobookTally = audiobooks;
    out.mediaCount = audiobooks.added;
    out.discoveredPaths = audiobooks.discovered;
    if (audiobooks.failedPaths.isNotEmpty) {
      out.notePartial(
        'Imported ${audiobooks.added} audiobook(s); '
        '${audiobooks.failedPaths.length} failed. First failure: '
        '${p.basename(audiobooks.failedPaths.first)} — '
        '${audiobooks.firstError}',
      );
    }
    // BUG-5957：书进了库，但 cue 没能分到各音频文件（有文件探不出时长），第 2 个文件
    // 起的句子对不上。不算导入失败，也不能当作成功不提。
    if (audiobooks.cuesNotSplitPaths.isNotEmpty) {
      out.notePartial(
        '${audiobooks.cuesNotSplitPaths.length} audiobook(s) have subtitles '
        'that stay on the first audio file. First: '
        '${p.basename(audiobooks.cuesNotSplitPaths.first)} — '
        '${audiobooks.firstCuesNotSplitReason}',
      );
    }
    if (run.prune) {
      out.pruneReport = await pruneAudiobookSourceRows(
        db: _db,
        sourceId: run.source.id,
        root: Directory(run.source.rootPath),
        index: audiobooks.claims.index,
        baselineBookUids: audiobooks.claims.baseline,
        threshold: _host.prune.threshold,
        force: _host.prune.force,
      );
    }
  }

  /// 有声书挑字幕的语言：宿主的首选字幕语言；未知时退到学习语言（有声书行在扫描时还
  /// 没有自己的语言可跟，与本机导入 `kLearningLanguageCode` 同一个默认）。
  String get _audiobookSubtitleLanguage {
    final String preferred = _host.preferredSubtitleLanguage.trim();
    return preferred.isEmpty ? kLearningLanguageCode : preferred;
  }

  /// 有声书来源：按本轮列目录划书、入库 / 就地更新（[importAudiobookSource]）。
  Future<AudiobookSourceTally> _importAudiobooks(
    SourceLibraryRow source,
    List<SourceFileEntry> entries,
  ) => importAudiobookSource(
    db: _db,
    source: source,
    files: <String>[
      for (final SourceFileEntry e in entries)
        if (!e.isDirectory) e.path,
    ],
    subtitleLanguage: _audiobookSubtitleLanguage,
    // 有声书的进度总数是划出的书数，不是计划里的条目数。
    onBegin: (int total) => _host.activity.beginImport(source.id, total),
    onItem: (String path) => _host.activity.reportImportItem(source.id, path),
  );

  /// 书 / 漫画来源的缺失对账（引擎 [pruneMissingBookRows]）：只在本轮导入前就被索引
  /// 认领的书上判失效，磁盘上现存的源取自本轮计划（与导入同一份判据，不另列目录）。
  Future<LibraryPruneReport> _pruneBookClaims(
    SourceLibraryRow source,
    SourceLibraryKind kind,
    SourceClaims claims,
  ) => pruneMissingBookRows(
    db: _db,
    sourceId: source.id,
    root: Directory(source.rootPath),
    kind: kind,
    index: claims.index,
    baselineBookUids: claims.baseline,
    threshold: _host.prune.threshold,
    force: _host.prune.force,
  );

  /// 只对账、不导入：按与扫描同一份列目录 + 归类判据（[classifySourceListingInBackground]、
  /// [planAudiobookFolders]）枚举本地来源根 [rootPath] 下现存的源，回收「行还在、源已
  /// 消失」的条目。只对种类登记里缺失策略为 [SourceMissingPolicy.prune] 的种类可用
  /// （服务端「移除并清理」库根用；[force] = 越过推测性护栏，只留「文件确实不存在」）。
  ///
  /// [sourceId] 是该根登记的来源行：只认来源成员表（`source_entries`）里的条目。还没有来源行
  /// 的根由宿主先按扫描同一口径登记再调用（服务端 `LibraryScanner.purgeRoot`）——视频的成员
  /// 同步会把根下还没有归属的旧行认进来，清理范围与升级前「按根路径认行」一致。
  Future<LibraryPruneReport> purgeMissing({
    required SourceLibraryKind kind,
    required String rootPath,
    required int sourceId,
    bool recursive = true,
    required bool force,
  }) {
    if (kind.missingPolicyOn(_host.host) != SourceMissingPolicy.prune) {
      throw ArgumentError.value(
        kind,
        'kind',
        'sources of this kind are not reconciled on ${_host.host.name}',
      );
    }
    Future<LibraryPruneReport> purge() =>
        _purgeMissing(kind, rootPath, sourceId, recursive, force);
    // 与扫描同一把每来源锁：不和同一来源正在跑的扫描交错。
    return _host.activity.run(sourceId, purge);
  }

  Future<LibraryPruneReport> _purgeMissing(
    SourceLibraryKind kind,
    String rootPath,
    int sourceId,
    bool recursive,
    bool force,
  ) async {
    final _EngineKindScanner? engine = _kEngineKindScanners[kind];
    if (engine == null) {
      throw StateError('${kind.dbValue} sources are not reconciled here');
    }
    // 与扫描同一条后台归类入口（过滤 + 归类在后台 isolate，不在调用方直接规划）。
    final ({List<SourceFileEntry> entries, ScanPlan plan}) classified =
        await classifyLocalSourceDirectory(
          rootPath,
          kind: kind,
          includePdf: _host.pdf != null,
          recursive: recursive,
        );
    return engine.purge(
      this,
      _PurgeRun(
        kind: kind,
        root: Directory(rootPath),
        sourceId: sourceId,
        entries: classified.entries,
        plan: classified.plan,
        force: force,
      ),
    );
  }

  Future<LibraryPruneReport> _purgeVideoKind(_PurgeRun run) async {
    final Set<String> found = scanPlanVideoFoundPaths(run.plan);
    await syncVideoSourceMembers(
      _db,
      sourceId: run.sourceId,
      rootPath: run.root.path,
      isLocal: true,
      foundPaths: found,
      discRoots: <String>[
        for (final ScanBlurayDiscItem item in run.plan.blurayDiscs)
          item.discRootPath,
        for (final ScanDvdDiscItem item in run.plan.dvdDiscs) item.discRootPath,
      ],
    );
    return pruneMissingVideoRows(
      db: _db,
      repository: _videoRepo,
      sourceId: run.sourceId,
      root: run.root,
      foundAny: found.isNotEmpty,
      force: run.force,
    );
  }

  /// 只对账、不导入时也按本轮列目录收尾一轮（成员行标出缺失），再交给对账。
  Future<SourceEntryIndex> _purgeRound(_PurgeRun run, Set<String> found) async {
    final SourceEntryIndex index = await SourceEntryIndex.load(
      _db,
      run.sourceId,
      run.kind,
    );
    await index.save(_db, seen: found);
    return index;
  }

  Future<LibraryPruneReport> _purgeBookKind(_PurgeRun run) async =>
      pruneMissingBookRows(
        db: _db,
        sourceId: run.sourceId,
        root: run.root,
        kind: run.kind,
        index: await _purgeRound(
          run,
          scanPlanBookFoundRelPaths(run.root.path, run.plan),
        ),
        force: run.force,
      );

  Future<LibraryPruneReport> _purgeMangaKind(_PurgeRun run) async =>
      pruneMissingBookRows(
        db: _db,
        sourceId: run.sourceId,
        root: run.root,
        kind: run.kind,
        index: await _purgeRound(
          run,
          scanPlanMangaFoundRelPaths(run.root.path, run.plan),
        ),
        force: run.force,
      );

  Future<LibraryPruneReport> _purgeAudiobookKind(_PurgeRun run) async =>
      pruneAudiobookSourceRows(
        db: _db,
        sourceId: run.sourceId,
        root: run.root,
        index: await _purgeRound(run, <String>{
          for (final AudiobookFolder folder in planAudiobookFolders(
            rootPath: run.root.path,
            files: <String>[
              for (final SourceFileEntry e in run.entries)
                if (!e.isDirectory) e.path,
            ],
          ))
            bookSourceRelPath(run.root.path, folder.path),
        }),
        force: run.force,
      );

  /// Imports every EPUB in the plan; returns the count successfully inserted.
  ///
  /// BUG-443: silent same-title dedup, mirroring [_importVideos]. Manual single-
  /// file import asks the user (or auto-suffixes to `X (2)`), but a batch folder
  /// scan must NOT re-import already-imported books as `X (2)`. We pass
  /// `DuplicatePolicy.skip()` so [EpubImporter.importFromPath] reuses the existing
  /// `sanitizeTtuFilename` identity key: on a collision it throws
  /// [DuplicateImportCancelledException], which we catch per book and skip
  /// (not counted, not an error). The within-isolate parse + DB read picks up
  /// books inserted earlier in the same scan, so a same-batch duplicate is also
  /// skipped.
  ///
  /// 已入库的书在开包之前就认出来（[_BookSourceIdentity]：来源扫描索引 + 标题预判），
  /// 不再为了「因重名丢弃」整本下载 / 解压 / 解析 / 计数；认出来的书照样给出 bookKey，
  /// 补挂有声书与 R5 配对不受影响。
  Future<_BookImportTally> _importBooks(
    ScanPlan plan,
    SourceLibraryRow source,
    SourceFileSystem fs, {
    required List<SourceFileEntry> entries,
    required List<String> subtitlePaths,
  }) async {
    final _BookImportTally tally = _BookImportTally(
      ambiguous: plan.ambiguousAudiobookBookPaths,
    );
    final _BookSourceIdentity identity = await _BookSourceIdentity.load(
      db: _db,
      source: source,
      isLocal: fs.isLocal,
      claimUnsourcedRows: _host.claimsUnsourcedRows,
      entries: entries,
    );
    tally.claims = (
      index: identity.index,
      found: <String>{
        for (final ScanBookItem item in plan.books)
          identity.relOf(item.bookPath),
      },
      baseline: identity.index.uids,
    );
    try {
      await _importBookItems(plan, source, fs, identity, tally, subtitlePaths);
    } finally {
      await identity.index.save(_db, seen: tally.claims!.found);
    }
    return tally;
  }

  Future<void> _importBookItems(
    ScanPlan plan,
    SourceLibraryRow source,
    SourceFileSystem fs,
    _BookSourceIdentity identity,
    _BookImportTally tally,
    List<String> subtitlePaths,
  ) async {
    final bool hasBookmark =
        sourceBookmarkFromConfig(source.configJson) != null;
    final Set<String> ambiguous = plan.ambiguousAudiobookBookPaths.toSet();
    // 「引用原地」（拍板台 1DaVBFXQEIa）：有声书音频留在来源文件夹，不复制进数据目录。
    final bool referenceAudio =
        fs.isLocal &&
        sourceReferencesAudioInPlace(
          transport: source.transport,
          configJson: source.configJson,
        );
    // R5 候选：导入（或重复跳过）后仍没配上音频的非 PDF 书 → 它在库里的 bookKey。
    final Map<String, String> r5BookKeys = <String, String>{};
    // 分批写库队列（#5558 第二步 ④）：新 EPUB 先在锁外解压暂存，满批后在单事务内
    // 原子落位并写 `epub_books` + `activity_events` + `source_entries`。
    final List<({ScanBookItem item, StagedEpubImport staged})> pendingBatch =
        <({ScanBookItem item, StagedEpubImport staged})>[];
    int bookBatchIndex = 0;

    Future<void> postCommitBook(ScanBookItem item, String bookKey) async {
      if (item.audioPaths.isEmpty) {
        if (!item.isPdf && !ambiguous.contains(item.bookPath)) {
          r5BookKeys[item.bookPath] = bookKey;
        }
        return;
      }
      await _attachAudiobook(
        item,
        bookKey: bookKey,
        fs: fs,
        hasBookmark: hasBookmark,
        referenceAudio: referenceAudio,
        tally: tally,
      );
    }

    Future<void> flushBookBatch() async {
      if (pendingBatch.isEmpty) return;
      final List<({ScanBookItem item, StagedEpubImport staged})> batch =
          List<({ScanBookItem item, StagedEpubImport staged})>.of(pendingBatch);
      pendingBatch.clear();
      final Map<StagedEpubImport, ScanBookItem> itemByStaged =
          <StagedEpubImport, ScanBookItem>{
            for (final ({ScanBookItem item, StagedEpubImport staged}) entry
                in batch)
              entry.staged: entry.item,
          };
      final List<({String rel, String titleKey, String uid})> recordedForUndo =
          <({String rel, String titleKey, String uid})>[];
      final List<({ScanBookItem item, String bookKey})> committedBooks =
          <({ScanBookItem item, String bookKey})>[];
      final List<String> changedInBatch = <String>[];
      int importedInBatch = 0;
      final int currentBatchIdx = bookBatchIndex++;

      try {
        await EpubImporter.commitStagedBatch(
          db: _db,
          batch: <StagedEpubImport>[
            for (final ({ScanBookItem item, StagedEpubImport staged}) entry
                in batch)
              entry.staged,
          ],
          onBeforeTransactionCommit:
              (List<StagedEpubCommitOutcome> outcomes) async {
                final List<String> pathsToPersist = <String>[];
                for (final StagedEpubCommitOutcome outcome in outcomes) {
                  final ScanBookItem item = itemByStaged[outcome.item]!;
                  switch (outcome) {
                    case StagedEpubImported(:final String bookKey):
                      importedInBatch++;
                      final BookSourceRow? row = await identity.rowOf(bookKey);
                      if (row != null) {
                        identity.record(
                          item.bookPath,
                          item,
                          row,
                          contentCurrent: true,
                        );
                        recordedForUndo.add((
                          rel: identity.relOf(item.bookPath),
                          titleKey: sanitizeTtuFilename(row.title),
                          uid: row.uid,
                        ));
                        pathsToPersist.add(item.bookPath);
                      }
                      committedBooks.add((item: item, bookKey: bookKey));
                    case StagedEpubSkippedDuplicate(
                      :final String existingTitle,
                    ):
                      final String existingKey = sanitizeTtuFilename(
                        existingTitle,
                      );
                      final BookSourceRow? existing = await identity.rowOf(
                        existingKey,
                      );
                      if (existing != null) {
                        final bool changed = identity.record(
                          item.bookPath,
                          item,
                          existing,
                          contentCurrent: false,
                        );
                        if (changed) changedInBatch.add(item.bookPath);
                        recordedForUndo.add((
                          rel: identity.relOf(item.bookPath),
                          titleKey: sanitizeTtuFilename(existing.title),
                          uid: existing.uid,
                        ));
                        pathsToPersist.add(item.bookPath);
                        committedBooks.add((item: item, bookKey: existingKey));
                      }
                      _log(
                        'SourceLibraryScanner skip duplicate book '
                        '$existingTitle (${item.bookPath})',
                      );
                  }
                }
                await identity.persistRecordedBatch(pathsToPersist);
                await _onBeforeBookBatchCommit?.call(currentBatchIdx);
              },
        );
      } catch (_) {
        identity.rollbackRecorded(recordedForUndo);
        rethrow;
      }

      tally.imported += importedInBatch;
      tally.changedPaths.addAll(changedInBatch);
      for (final ({ScanBookItem item, String bookKey}) done in committedBooks) {
        try {
          await postCommitBook(done.item, done.bookKey);
        } on NativeLibraryUnavailableError {
          rethrow;
        } catch (e, stack) {
          if (e is DatabaseWorkCancelledException) rethrow;
          tally.fail(done.item.bookPath, e, stack);
          if (!await _sourceStillReachable(fs, source.rootPath)) rethrow;
        }
      }
    }

    try {
      for (final ScanBookItem item in plan.books) {
        _host.activity.reportImportItem(source.id, item.bookPath);
        // 一本书的失败只作废这本书（与视频 BUG-2570、漫画逐卷记账同语义）。此前循环
        // 只接重复信号，任何别的异常（坏 EPUB、下载中断）直接跳出：后面的书全不导，
        // 远端来源的临时目录也不删。
        try {
          String? bookKey;
          final BookSourceRow? known = identity.knownRow(item.bookPath);
          if (known != null) {
            bookKey = known.bookKey;
            // BUG-5569：认出是已入库的书不等于它的受管内容还在。
            await _repairBookContent(
              item,
              known,
              fs,
              tally,
              sourceChanged: false,
            );
            // 指纹与入库时一致：上一轮标过「原件已变更」的（原件又换回去了）撤掉。
            identity.index.setChanged(
              identity.relOf(item.bookPath),
              changed: false,
            );
          } else if (identity.changedRow(item.bookPath, item)
              case final BookSourceRow changed) {
            // 原件已变更（拍板台 1DaVBFXQEIb）：仍是这本书，保留原指纹，等用户
            // 手动刷新。受管内容丢了的照 BUG-5569 拿（变更后的）原件重建，重建了标记随之撤掉。
            bookKey = changed.bookKey;
            final bool rebuilt = await _repairBookContent(
              item,
              changed,
              fs,
              tally,
              sourceChanged: identity.fingerprintChanged(item.bookPath),
            );
            if (identity.record(
              item.bookPath,
              item,
              changed,
              contentCurrent: rebuilt,
            )) {
              tally.changedPaths.add(item.bookPath);
            }
          } else {
            final String? title = await _BookSourceIdentity.predictTitle(
              item,
              fs.isLocal,
            );
            BookSourceRow? taken = title == null
                ? null
                : identity.rowForTitle(title);
            if (taken != null) {
              taken = await identity.adoptUnsourced(item, taken);
            }
            if (taken != null) {
              // 导入器用 DuplicatePolicy.skip() 也会判它重复：结论一样，不开包。
              // 重建排在 [record] 之前：它要看的是「这份原件与入库时那份是否同一份」，
              // record 会把索引里的指纹换成现在的；重建失败时也不记，下一轮重试。
              final bool rebuilt =
                  identity.canRebuild(item.bookPath, item, taken) &&
                  await _repairBookContent(
                    item,
                    taken,
                    fs,
                    tally,
                    sourceChanged: identity.fingerprintChanged(item.bookPath),
                  );
              if (identity.record(
                item.bookPath,
                item,
                taken,
                contentCurrent: rebuilt,
              )) {
                tally.changedPaths.add(item.bookPath);
              }
              await identity.persistRecorded(item.bookPath);
              bookKey = taken.bookKey;
              _log(
                'SourceLibraryScanner skip duplicate book '
                '${taken.title} (${item.bookPath})',
              );
            }
          }
          if (bookKey != null) {
            await postCommitBook(item, bookKey);
            continue;
          }
          if (item.isPdf) {
            // PDF 走宿主栅格化端口，先提交前面攒好的 EPUB 批以保持顺序。
            await flushBookBatch();
            bookKey = await _importOneBook(item, source, fs, identity, tally);
            if (bookKey != null) {
              await postCommitBook(item, bookKey);
            }
            continue;
          }
          // 新 EPUB：锁外下载（若远端）并解压暂存，下载临时目录用完即删；满批后在
          // 单书 try/catch 之外单事务原子写库。
          final StagedEpubImport staged = await _stageOneEpub(item, source, fs);
          pendingBatch.add((item: item, staged: staged));
        } on NativeLibraryUnavailableError {
          rethrow;
        } catch (e, stack) {
          // BUG-5387：库要关（换库）了，整次扫描停下，不当成单个文件失败接着扫。
          if (e is DatabaseWorkCancelledException) rethrow;
          tally.fail(item.bookPath, e, stack);
          // 「这一本坏」才逐本隔离；连接断了就整轮结束——否则剩下的每本书都要各自
          // 等一次下载失败，期间来源锁一直占着。
          if (!await _sourceStillReachable(fs, source.rootPath)) rethrow;
        }
        // 整批事务写库在单书 try/catch 之外：事务失败直接中止本轮并由 finally 清理
        // 未提交暂存，已提交的更早批次完好保留供下次断点续扫。
        if (pendingBatch.length >= _bookCommitBatchSize) {
          await flushBookBatch();
        }
      }
      await flushBookBatch();
    } finally {
      for (final ({ScanBookItem item, StagedEpubImport staged}) leftover
          in pendingBatch) {
        leftover.staged.disposeStaging();
      }
      pendingBatch.clear();
    }

    // R5：全部书导入完后统一按 EPUB 元数据标题配一次（结果与处理顺序无关；冲突的
    // 书全部放弃）。新导入与重复跳过的书同等参与。
    if (r5BookKeys.isNotEmpty && plan.unclaimedAudiobookUnits.isNotEmpty) {
      final Map<String, String> titleByBookPath = <String, String>{};
      for (final MapEntry<String, String> entry in r5BookKeys.entries) {
        final EpubBookRow? row = await _db.getEpubBook(entry.value);
        if (row != null) titleByBookPath[entry.key] = row.title;
      }
      final Map<String, BookAudiobookPairing> byTitle = pairByBookTitles(
        titleByBookPath: titleByBookPath,
        unclaimed: plan.unclaimedAudiobookUnits,
        subtitlePaths: subtitlePaths,
        subtitleLangCode: kLearningLanguageCode,
        context: fs.isLocal ? null : p.url,
      );
      final List<String> paired = byTitle.keys.toList()..sort();
      for (final String bookPath in paired) {
        final BookAudiobookPairing pairing = byTitle[bookPath]!;
        try {
          await _attachAudiobook(
            ScanBookItem(
              bookPath: bookPath,
              subtitlePath: pairing.subtitlePath,
              audioPaths: pairing.audioPaths,
            ),
            bookKey: r5BookKeys[bookPath]!,
            fs: fs,
            hasBookmark: hasBookmark,
            referenceAudio: referenceAudio,
            tally: tally,
          );
        } on NativeLibraryUnavailableError {
          rethrow;
        } catch (e, stack) {
          // BUG-5387：库要关（换库）了，整次扫描停下，不当成单个文件失败接着扫。
          if (e is DatabaseWorkCancelledException) rethrow;
          tally.fail(bookPath, e, stack);
          if (!await _sourceStillReachable(fs, source.rootPath)) rethrow;
        }
      }
    }
  }

  /// 锁外下载（若远端）并解压暂存一本 EPUB；下载临时目录用完即删。
  Future<StagedEpubImport> _stageOneEpub(
    ScanBookItem item,
    SourceLibraryRow source,
    SourceFileSystem fs,
  ) async {
    Directory? bookTmp;
    String localBook = item.bookPath;
    try {
      if (!fs.isLocal) {
        bookTmp = createScratchTempSync('m1c_scan_books_');
        localBook = await fs.copyToLocal(item.bookPath, bookTmp.path);
      }
      return await EpubImporter.stageFromPath(
        db: _db,
        filePath: localBook,
        fileName: p.basename(item.bookPath),
        sourceFilePath: item.bookPath,
        sourceId: source.id,
        policy: _scanBookDuplicatePolicy,
      );
    } finally {
      _deleteScanTempDir(bookTmp);
    }
  }

  /// 导入一本书（还没认出是已入库的书时才走到这里）；返回它在库里的 bookKey，判重复
  /// 但撞上的行已不在时返回 null。
  Future<String?> _importOneBook(
    ScanBookItem item,
    SourceLibraryRow source,
    SourceFileSystem fs,
    _BookSourceIdentity identity,
    _BookImportTally tally,
  ) async {
    String? bookKey;
    // 网络来源：先把远端书文件下载到临时盘（导入器只吃本地路径）；本地原样。
    // 每本书各用一个临时目录、导完即删——整轮共用一个的话，整库的书要在临时盘上
    // 留到扫描结束。
    Directory? bookTmp;
    String localBook = item.bookPath;
    try {
      if (!fs.isLocal) {
        bookTmp = createScratchTempSync('m1c_scan_books_');
        localBook = await fs.copyToLocal(item.bookPath, bookTmp.path);
      }
      // DuplicatePolicy.skip() reuses the sanitizeTtuFilename identity key so
      // a re-scan / same-batch duplicate throws
      // DuplicateImportCancelledException (caught below) instead of a silent
      // "X (2)" (BUG-443). The returned bookKey is the audiobook anchor when a
      // sidecar audio attaches.
      //
      // PDF 分流到宿主的 [PdfImportPort]：同一套 bookKey 身份、同一条 skip 语义、同一张
      // `EpubBooks` 表，差别只在产物（拷 document.pdf + 栅格化首页当封面）。标题
      // 取文件名去扩展名——PDF 元数据里的标题不可靠，与单本导入对话框同口径。
      bookKey = item.isPdf
          ? await _pdf.importBook(
              db: _db,
              filePath: localBook,
              fileName: p.basename(item.bookPath),
              title: p.basenameWithoutExtension(item.bookPath),
              sourceId: source.id,
              policy: _scanBookDuplicatePolicy,
            )
          : await EpubImporter.importFromPath(
              db: _db,
              filePath: localBook,
              fileName: p.basename(item.bookPath),
              sourceId: source.id,
              policy: _scanBookDuplicatePolicy,
            );
      tally.imported++;
      final BookSourceRow? row = await identity.rowOf(bookKey);
      if (row != null) {
        identity.record(item.bookPath, item, row, contentCurrent: true);
        await identity.persistRecorded(item.bookPath);
      }
    } on DuplicateImportCancelledException catch (e) {
      // TODO-1284：书已导入过。纯重扫时静默跳过是对的（对齐 _importVideos），但若
      // 首次导入后才把字幕+音频放到书旁边（书当初是按纯 EPUB 导入的），重扫必须
      // 把它补挂成有声书——否则新增的 .srt/.mp3 被静默忽略。[_attachAudiobook]
      // 只在该书尚未挂任何有声书时才动手，保证重复重扫幂等、不重跑 matcher、不
      // 覆盖用户手动重匹配。
      final String existingKey = sanitizeTtuFilename(e.title);
      final BookSourceRow? existing = await identity.rowOf(existingKey);
      if (existing != null) {
        // BUG-5569：远端 EPUB 要下载下来才知道标题，走到这里时原件已在本地临时盘上，
        // 受管内容丢了就直接拿它重建（不再下第二遍）。
        final bool rebuilt =
            identity.canRebuild(item.bookPath, item, existing) &&
            await _repairBookContent(
              item,
              existing,
              fs,
              tally,
              sourceChanged: identity.fingerprintChanged(item.bookPath),
              localBookPath: localBook,
            );
        bookKey = existingKey;
        if (identity.record(
          item.bookPath,
          item,
          existing,
          contentCurrent: rebuilt,
        )) {
          tally.changedPaths.add(item.bookPath);
        }
        await identity.persistRecorded(item.bookPath);
      }
      _log(
        'SourceLibraryScanner skip duplicate book '
        '${e.title} (${item.bookPath})',
      );
    } finally {
      _deleteScanTempDir(bookTmp);
    }
    return bookKey;
  }

  /// BUG-5569：已入库的书 [row]（本来源这个文件 [item] 导进来的）受管内容丢了时，拿
  /// 来源原件按**原条目**就地重建，不删行、不重导：bookKey / uid / 进度 / 统计 / 合集 /
  /// 有声书对齐全挂在原行上，原样保留。内容还在就什么都不做（只是几次 stat，不读原件、
  /// 不下载）。
  ///
  /// 「丢了」只认阅读器开书必需的产物（[bookManagedContentIntact]）。书目录不在当前书库
  /// 根下（旧数据根、没 rebase 的路径）不重建：往那里写只会把书散落到库外，抛出交给逐本
  /// 失败记账，让扫描结果提示出来。
  ///
  /// [sourceChanged]：原件的内容指纹与入库时记下的不同。重建出来的章节结构与原行不同
  /// 也算变了。两者都只提示（[_BookImportTally.repairedFromChangedPaths]），不重置
  /// 进度——内容已经没了，拿现有原件重建是这本书还能打开的唯一办法。
  ///
  /// [localBookPath]：原件已在本地的副本（远端 EPUB 判重复时刚下载的）；null 时远端
  /// 来源按需下载到本书自己的临时目录、用完即删。
  ///
  /// 返回是否重建了（true = 库里的内容现在就是 [item] 这份原件产出的）。
  Future<bool> _repairBookContent(
    ScanBookItem item,
    BookSourceRow row,
    SourceFileSystem fs,
    _BookImportTally tally, {
    required bool sourceChanged,
    String? localBookPath,
  }) async {
    if (await bookManagedContentIntact(
      format: row.format,
      extractDir: row.extractDir,
      epubPath: row.epubPath,
    )) {
      return false;
    }
    final bool? structureChanged = await _rebuildBookContent(
      item,
      row,
      fs,
      localBookPath: localBookPath,
    );
    if (structureChanged == null) return false;
    tally.repairedPaths.add(item.bookPath);
    if (sourceChanged || structureChanged) {
      tally.repairedFromChangedPaths.add(item.bookPath);
    }
    _log(
      'SourceLibraryScanner rebuilt missing content of ${row.title} '
      'from ${item.bookPath} (sourceChanged=$sourceChanged, '
      'structureChanged=$structureChanged)',
    );
    return true;
  }

  /// 拿来源原件 [item] 按**原条目**就地重建书 [row] 的受管内容（不看内容还在不在：
  /// 受管内容丢了的修复 [_repairBookContent] 与用户手动「从原件刷新」
  /// [refreshBookFromSource] 共用这一份）。只回写章节元数据，bookKey / uid / 进度 /
  /// 统计 / 合集 / 有声书对齐都留在原行上。
  ///
  /// 返回重建出的章节结构是否与原行不同（章节数 / 章节 href 序列；PDF 比页数）；书行
  /// 已不在时返回 null（什么都没做）。书目录不在当前书库根下时抛
  /// [SourceContentMissingException]。
  Future<bool?> _rebuildBookContent(
    ScanBookItem item,
    BookSourceRow row,
    SourceFileSystem fs, {
    String? localBookPath,
  }) async {
    final EpubBookRow? full = await _db.getEpubBook(row.bookKey);
    if (full == null) return null;
    await _throwIfOutsideLibrary(full);
    Directory? tmp;
    try {
      String local = localBookPath ?? item.bookPath;
      if (localBookPath == null && !fs.isLocal) {
        tmp = createScratchTempSync('m1c_scan_book_repair_');
        local = await fs.copyToLocal(item.bookPath, tmp.path);
      }
      final bool structureChanged;
      if (item.isPdf) {
        final ({int pageCount, String? coverRel}) rebuilt = await _pdf
            .rebuildBookDirInPlace(filePath: local, extractDir: row.extractDir);
        structureChanged = rebuilt.pageCount != full.chapterCount;
        await writeRestoredBookMetadata(
          db: _db,
          existing: full,
          chapterCount: rebuilt.pageCount,
          chaptersJson: full.chaptersJson,
          coverPath: rebuilt.coverRel,
        );
      } else {
        // 插图索引缓存按解压目录路径记，跟着旧树一起作废（重建后路径不变）。
        await deleteEpubImageIndexCache(row.extractDir);
        final RebuiltEpubTree rebuilt =
            await EpubImporter.rebuildExtractedInPlace(
              epubFilePath: local,
              extractDir: row.extractDir,
            );
        structureChanged =
            rebuilt.chapterCount != full.chapterCount ||
            !sameChapterHrefs(full.chaptersJson, rebuilt.chaptersJson);
        // 原件没变时章节元数据逐字相同，只有字数口径可能升到当前版本。
        await writeRestoredBookMetadata(
          db: _db,
          existing: full,
          chapterCount: rebuilt.chapterCount,
          chaptersJson: rebuilt.chaptersJson,
          coverPath: rebuilt.coverPath,
          tocJson: Value(rebuilt.tocJson),
          textChapterRule: Value(rebuilt.textChapterRule),
        );
      }
      return structureChanged;
    } finally {
      _deleteScanTempDir(tmp);
    }
  }

  /// BUG-5569：书 [bookKey] 已挂着有声书 [existing]，但它持久目录里的音频 / 字幕副本
  /// 丢了：拿 [item] 配上的来源原件按原条目补回，不重挂、不清对齐。都还在就什么都
  /// 不做（判据在下载之前，网络来源重扫零音频流量）。
  ///
  /// 只补**这本书当初挂上的那一组**：库里每个音频副本都要与原件按位对得上名字
  /// （[audiobookPersistedNameMatches]），字幕副本丢了时还要原件字幕同名。对不上（用户
  /// 手动重匹配过 / 原件换了一套）就不猜，抛出交给逐本失败记账提示出来。丢的文件不在
  /// 这本书的持久目录里（引用导入的用户原件）同样不碰。
  ///
  /// - 只丢音频：[replaceAudiobookAudio]，还在的副本原地零拷贝保留，只补丢的那几个；
  ///   补回的副本落回原名，音频清单不变，cue 与播放进度都不动；
  /// - 字幕副本也丢了：[alignAndPersistAudiobook] 用原件字幕重新对齐（与首次挂载同一
  ///   函数，同一份字幕得到同一组 cue），匹配率照旧写进有声书健康度；cue 条数与原来
  ///   不同说明字幕变了，记进 [_BookImportTally.repairedFromChangedPaths] 提示。
  Future<void> _repairAudiobookFiles(
    ScanBookItem item, {
    required String bookKey,
    required Audiobook existing,
    required AudiobookRepository audiobookRepo,
    required SourceFileSystem fs,
    required bool copyAudio,
    required _BookImportTally tally,
  }) async {
    final List<String>? stored = existing.audioPaths;
    if (existing.audioRoot != null || stored == null || stored.isEmpty) return;
    final String alignment = existing.alignmentPath;
    final bool alignmentMissing =
        alignment.isNotEmpty && !await File(alignment).exists();
    final List<bool> audioMissing = <bool>[
      for (final String path in stored) !await File(path).exists(),
    ];
    if (!alignmentMissing && !audioMissing.contains(true)) return;

    final String label = p.basename(item.bookPath);
    // 只取路径判「在不在持久目录里」，不建：真正重建时写入原语自己建（BUG-5825 复审）。
    final Directory persistDir = await AudiobookStorage.persistDirOf(bookKey);
    final PathContainment persistRoot = PathContainment.local(persistDir.path);
    bool managed(String path) => persistRoot.contains(path);
    if ((alignmentMissing && !managed(alignment)) ||
        <String>[
          for (int i = 0; i < stored.length; i++)
            if (audioMissing[i]) stored[i],
        ].any((String path) => !managed(path))) {
      throw SourceContentMissingException(
        'audiobook files of $label are missing outside the app-managed '
        'folder; not rebuilt',
      );
    }
    bool sameAudio = stored.length == item.audioPaths.length;
    for (int i = 0; sameAudio && i < stored.length; i++) {
      sameAudio = audiobookPersistedNameMatches(stored[i], item.audioPaths[i]);
    }
    final String? subtitle = item.subtitlePath;
    if (!sameAudio ||
        (alignmentMissing &&
            (subtitle == null ||
                !audiobookPersistedNameMatches(alignment, subtitle)))) {
      throw StateError(
        'audiobook files of $label are missing and the source files no '
        'longer match the attached ones; not rebuilt (re-attach manually)',
      );
    }

    final List<String> fetch = <String>[
      if (alignmentMissing) subtitle!,
      for (int i = 0; i < stored.length; i++)
        if (audioMissing[i]) item.audioPaths[i],
    ];
    final int cuesBefore = (await audiobookRepo.cuesForBook(bookKey)).length;
    bool changed = false;
    await _withLocalCopies(fs, fetch, (List<String> local) async {
      int next = 0;
      final String? localSubtitle = alignmentMissing ? local[next++] : null;
      // 还在的副本原样传回去：持久目录里的源在同步原语里是零拷贝、原地不动。
      final List<String> audio = <String>[
        for (int i = 0; i < stored.length; i++)
          audioMissing[i] ? local[next++] : stored[i],
      ];
      if (localSubtitle != null) {
        final AudiobookAlignmentResult result = await alignAndPersistAudiobook(
          db: _db,
          audiobookRepo: audiobookRepo,
          bookKey: bookKey,
          title: p.basenameWithoutExtension(item.bookPath),
          subtitlePath: localSubtitle,
          audioPaths: audio,
          copyAudio: copyAudio,
        );
        changed = result.cueCount != cuesBefore;
        tally.noteCuesNotSplit(item.bookPath, result.cuesNotSplit);
      } else {
        final AudiobookAudioReplacement replaced = await replaceAudiobookAudio(
          db: _db,
          bookKey: bookKey,
          audioPaths: audio,
          copyAudio: copyAudio,
        );
        tally.noteCuesNotSplit(item.bookPath, replaced.cuesNotSplit);
      }
    });
    tally.repairedPaths.add(item.bookPath);
    if (changed) tally.repairedFromChangedPaths.add(item.bookPath);
    _log(
      'SourceLibraryScanner restored missing audiobook files of $label '
      '(subtitle=${alignmentMissing ? 'realigned' : 'kept'}, '
      'audio=${audioMissing.where((bool m) => m).length} file(s))',
    );
  }

  /// 「引用原地」来源里已挂的有声书 [existing] 还是当初复制进持久目录的那组副本时，
  /// 把登记换成来源原件 [item]、删掉副本（拍板台 1DaVBFXQEIa：打开开关后重扫就把已有
  /// 的双份收回来，不用删了重挂）。返回是否换了。
  ///
  /// 只换「确实是同一组录音」的：库里每个音频都在这本书的持久目录里、与原件按位同名
  /// 同扩展名（[audiobookPersistedNameMatches]；扩展名不同 = 落盘时转过码，不是同一份
  /// 字节），副本还在的还要与原件等长。副本已经丢了的（BUG-5569 的情形）按名字认，直接
  /// 引用原件，不再复制一遍。对不上的（用户手动重匹配过 / 原件换了一套 / 个数不同）
  /// 不动——它不是这组原件的副本。
  ///
  /// 换的是存放位置、不是录音：走 [AudiobookRepository.relocateAudio]（cue 与播放进度
  /// 原样保留）；磁盘上由 [AudiobookStorage.syncAudioFiles] 的 `copy: false` 在写库之后
  /// 才删副本，写库失败原样撤回。
  Future<bool> _referenceAudiobookOriginals(
    ScanBookItem item, {
    required String bookKey,
    required Audiobook existing,
    required AudiobookRepository audiobookRepo,
    required _BookImportTally tally,
  }) async {
    final List<String>? stored = existing.audioPaths;
    final List<String> originals = item.audioPaths;
    if (existing.audioRoot != null ||
        stored == null ||
        stored.isEmpty ||
        stored.length != originals.length) {
      return false;
    }
    final Directory persistDir = await AudiobookStorage.persistDirOf(bookKey);
    final PathContainment persistRoot = PathContainment.local(persistDir.path);
    for (int i = 0; i < stored.length; i++) {
      if (!persistRoot.contains(stored[i]) ||
          !audiobookPersistedNameMatches(stored[i], originals[i]) ||
          p.extension(stored[i]).toLowerCase() !=
              p.extension(originals[i]).toLowerCase()) {
        return false;
      }
      final File copy = File(stored[i]);
      if (await copy.exists() &&
          await copy.length() != await File(originals[i]).length()) {
        return false;
      }
    }
    await AudiobookStorage.syncAudioFiles(
      contentSink: ManagedLedgerContentSink(_db),
      persistDir,
      originals,
      copy: false,
      commit: (List<String> persisted) =>
          audiobookRepo.relocateAudio(bookKey: bookKey, audioPaths: persisted),
    );
    tally.referencedPaths.add(item.bookPath);
    _log(
      'SourceLibraryScanner now references ${originals.length} source audio '
      'file(s) of ${p.basename(item.bookPath)} in place (copies removed)',
    );
    return true;
  }

  /// 一本书失败之后：来源本身还连得上吗？本地来源恒为 true；远端重新列一次来源根
  /// （不递归，一次请求）——列得出来说明坏的是那本书，列不出来说明连接断了。
  static Future<bool> _sourceStillReachable(
    SourceFileSystem fs,
    String rootPath,
  ) async {
    if (fs.isLocal) return true;
    try {
      await fs.listFiles(rootPath);
      return true;
    } catch (e) {
      _log('SourceLibraryScanner source unreachable ($rootPath): $e');
      return false;
    }
  }

  /// 删一个扫描临时目录（null / 已不在都算完成）。删不掉（文件被占着）不是这次导入
  /// 的失败：留在本进程的会话目录里，进程结束后随会话一起被回收。
  static void _deleteScanTempDir(Directory? dir) {
    if (dir == null) return;
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      _log('SourceLibraryScanner temp dir not deleted (${dir.path}): $e');
    }
  }

  /// 把 [item] 配上的有声书挂到库里的 [bookKey] 上。
  ///
  /// - 该书已挂过任何有声书 → 跳过（重扫幂等、不覆盖用户手动重匹配；判据在下载
  ///   sidecar 之前，网络来源重扫已挂好的书零音频流量）；
  /// - 字幕 + 音频齐备 → 复用对话框抽出的非 UI 落库 service 对齐落库。网络来源先把
  ///   sidecar 下到临时盘（[_withLocalSidecars]），service 会把字幕与音频复制进书
  ///   自己的持久目录，落库产物与本地导入同构；
  /// - 有音频没字幕 → 端口非空、本地来源、非 iOS 书签来源时交给转录端口（转完对齐到
  ///   这本书），否则计入「缺字幕」。
  ///
  /// [referenceAudio]：来源开着「引用原地」（拍板台 1DaVBFXQEIa）。这组音频能原样播放
  /// （[AudiobookStorage.canReferenceInPlace]）时不复制：库里记来源原件的绝对路径；
  /// 已挂的有声书若还是当初复制进来的那组副本，先换成引用原件
  /// （[_referenceAudiobookOriginals]）。字幕照旧复制进持久目录（它是对齐的输入，很小）。
  Future<void> _attachAudiobook(
    ScanBookItem item, {
    required String bookKey,
    required SourceFileSystem fs,
    required bool hasBookmark,
    required bool referenceAudio,
    required _BookImportTally tally,
  }) async {
    if (!item.isAudiobook && !item.hasAudioWithoutSubtitle) return;
    final bool reference =
        referenceAudio && AudiobookStorage.canReferenceInPlace(item.audioPaths);
    final AudiobookRepository audiobookRepo = AudiobookRepository(_db);
    Audiobook? existing = await audiobookRepo.registrationForBook(bookKey);
    if (existing != null) {
      if (reference &&
          await _referenceAudiobookOriginals(
            item,
            bookKey: bookKey,
            existing: existing,
            audiobookRepo: audiobookRepo,
            tally: tally,
          )) {
        existing = await audiobookRepo.registrationForBook(bookKey);
        if (existing == null) return;
      }
      // 已挂过：不重挂、不覆盖用户手动重匹配；只把丢了的持久副本补回（BUG-5569）。
      await _repairAudiobookFiles(
        item,
        bookKey: bookKey,
        existing: existing,
        audiobookRepo: audiobookRepo,
        fs: fs,
        copyAudio: !reference,
        tally: tally,
      );
      return;
    }
    if (item.isAudiobook) {
      final AudiobookAlignmentResult aligned = await _withLocalSidecars(
        item,
        fs,
        (String subtitlePath, List<String> audioPaths) =>
            alignAndPersistAudiobook(
              db: _db,
              audiobookRepo: audiobookRepo,
              bookKey: bookKey,
              title: p.basenameWithoutExtension(item.bookPath),
              subtitlePath: subtitlePath,
              audioPaths: audioPaths,
              copyAudio: !reference,
            ),
      );
      tally.attached++;
      tally.noteCuesNotSplit(item.bookPath, aligned.cuesNotSplit);
      return;
    }
    final BookAudiobookTranscribePort? transcribe = _transcribeAudiobook;
    if (transcribe == null ||
        !folderImportSourceCanTranscribe(
          isLocalSource: fs.isLocal,
          hasBookmark: hasBookmark,
        )) {
      tally.missingSubtitle++;
      return;
    }
    final BookAudiobookTranscribeResult result = await transcribe(
      bookKey: bookKey,
      audioPaths: item.audioPaths,
      title: p.basenameWithoutExtension(item.bookPath),
    );
    if (result == BookAudiobookTranscribeResult.queued) {
      tally.transcribeQueued++;
    }
  }

  /// 让 [body] 拿到 [item] 的字幕 / 音频 sidecar 的**本地**路径。
  ///
  /// 本地来源原样透传；网络来源先 [SourceFileSystem.copyToLocal] 到一个临时目录，
  /// [body] 结束后（无论成败）删掉。
  ///
  /// 每个远端文件各下到自己的子目录 `<tmp>/<序号>/`：分碟布局里 `X/CD1/01.mp3` 与
  /// `X/CD2/01.mp3` 同名，`copyToLocal` 按 basename 落盘，平铺进同一目录时后下的会
  /// 覆盖先下的，两条音频路径指向同一个文件（落库的 `_freeDestIn` 防重名来得太晚）。
  static Future<T> _withLocalSidecars<T>(
    ScanBookItem item,
    SourceFileSystem fs,
    Future<T> Function(String subtitlePath, List<String> audioPaths) body,
  ) => _withLocalCopies(fs, <String>[
    item.subtitlePath!,
    ...item.audioPaths,
  ], (List<String> local) => body(local.first, local.sublist(1)));

  /// 让 [body] 拿到来源文件 [paths] 的本地路径（顺序一一对应）：本地来源原样透传；
  /// 网络来源逐个下到同一个临时目录下各自的子目录（理由见 [_withLocalSidecars]），
  /// [body] 结束后（无论成败）删掉。
  static Future<T> _withLocalCopies<T>(
    SourceFileSystem fs,
    List<String> paths,
    Future<T> Function(List<String> local) body,
  ) async {
    if (fs.isLocal) return body(paths);
    final Directory tmp = createScratchTempSync('m1c_scan_book_sidecars_');
    int slot = 0;
    Future<String> download(String remote) {
      final Directory dir = Directory(p.join(tmp.path, '${slot++}'))
        ..createSync();
      return fs.copyToLocal(remote, dir.path);
    }

    try {
      final List<String> local = <String>[
        for (final String remote in paths) await download(remote),
      ];
      return await body(local);
    } finally {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// 漫画来源扫描：逐卷导入 `.mokuro` 卷、单文件卷与纯页图卷，返回逐卷结局。
  ///
  /// **重复判据 = 标题 + 来源路径**（引擎 [isDuplicateSourceBook]，与无头服务端同一
  /// 份）。每个源在来源成员表（[SourceEntryIndex]）里记下「源相对路径 → 书 uid」：
  /// - 索引里已有 → 已导入，跳过（不开包、不下载）；
  /// - 标题被本来源另一个仍在场的文件占着 → 是另一卷，按 [DuplicatePolicy.suffix]
  ///   换名另导。此前只看标题，`系列A/Vol 1.cbz` 之后的 `系列B/Vol 1.cbz`、同目录的
  ///   `Vol 1.pdf` 都被静默跳过；
  /// - 标题被本来源一本没人认领的旧行占着（升级前扫进来的）→ 认领它，不再导入；
  /// - 被手动导入 / 别的来源的书占着 → 按重复跳过（BUG-443 的「重扫不生成 `X (2)`」
  ///   语义不变）。
  ///
  /// 单文件卷里扩展名二义的 `.zip` / `.epub` 在后台 isolate 开包定性
  /// （[looksLikeImageArchiveInBackground]）；判「不是漫画」的连同内容指纹记进索引的
  /// 负向表，指纹不变就不再开包 / 下载重判。
  ///
  /// 其它导入异常（坏 JSON / 缺图 / 坏包）**逐卷**收进 [_MangaVolumeTally]，其余卷
  /// 照常入库，由 [scan] 汇总成一条 lastScanError（与视频分支 BUG-2570 同语义）。
  ///
  /// 网络 transport 走 [_importMangaRemote]（整卷镜像下载后仍复用本地导入器）。
  Future<_MangaVolumeTally> _importManga(
    ScanPlan plan,
    SourceLibraryRow source,
    SourceFileSystem fs,
    List<SourceFileEntry> entries,
  ) async {
    if (plan.mangas.isEmpty &&
        plan.mangaArchives.isEmpty &&
        plan.mangaFolders.isEmpty) {
      // 一卷都没有也给出认领：对账要据此判「以前导入的卷全都不在了」（护栏会拦下
      // 「一个源都枚举不到」的整根脱挂）。
      final SourceEntryIndex index = await SourceEntryIndex.load(
        _db,
        source.id,
        SourceLibraryKind.manga,
      );
      index.retainUids(<String>{
        for (final BookSourceRow row in await loadBookSourceRows(_db))
          if (row.uid.isNotEmpty) row.uid,
      });
      final Set<String> baseline = index.uids;
      await index.save(_db, seen: <String>{});
      return _MangaVolumeTally()
        ..claims = (index: index, found: <String>{}, baseline: baseline);
    }
    final _MangaSourceIdentity identity = await _MangaSourceIdentity.load(
      db: _db,
      source: source,
      isLocal: fs.isLocal,
      claimUnsourcedRows: _host.claimsUnsourcedRows,
      plan: plan,
      entries: entries,
    );
    // 每卷结束即落盘索引；末尾的 finally 仍整份存一次（[load] 里的裁剪、认领、
    // 合订本回收对索引的改动不经逐卷落盘）。
    final _MangaVolumeTally tally =
        _MangaVolumeTally(
            checkpoint: identity.checkpoint,
            onAttempt: (String path) =>
                _host.activity.reportImportItem(source.id, path),
          )
          ..claims = (
            index: identity.index,
            found: Set<String>.of(identity.present),
            baseline: identity.index.uids,
          );
    try {
      if (fs.isLocal) {
        await _importMangaLocal(plan, identity, fs, tally);
      } else if (indexesRemoteManga(source)) {
        await _indexRemoteManga(plan, identity, fs, tally);
        // 尚未下载的占位卷不能替代已在库的合订本（[_retireFlattenedSeries] 也这样判）。
        return tally;
      } else {
        await _importMangaRemote(plan, identity, fs, tally);
      }
      await _retireFlattenedSeries(plan, identity, tally);
    } finally {
      tally.repairedFromChangedPaths.addAll(identity.repairedFromChangedPaths);
      await identity.index.save(_db, seen: tally.claims!.found);
    }
    return tally;
  }

  /// 旧版把 `系列/卷N/页图` 的整个系列目录导成一本；本轮按新规则拆出的分卷全部在库
  /// 后，回收那本合订本（引擎 [retireFlattenedMangaSeries]，与无头服务端同一份）。
  /// 回收失败只记进本轮的部分失败汇总，不中断扫描。
  Future<void> _retireFlattenedSeries(
    ScanPlan plan,
    _MangaSourceIdentity id,
    _MangaVolumeTally tally,
  ) async {
    // 占位卷有认领但没有正文（来源从「仅索引」切回整卷导入、这一轮又没下成）：合订本先
    // 留着。
    final Set<String> placeholders = await _db.mangaIndexPlaceholderUids();
    final Set<String> incomplete = <String>{
      for (final ScanMangaFolderItem item in plan.mangaFolders)
        if (item.series case final MangaSeriesVolume series
            when placeholders.contains(
              id.index.uidOf(id.relOf(item.folderPath)),
            ))
          series.seriesDir,
    };
    final Map<String, MangaSeriesVolume> seriesByDir =
        <String, MangaSeriesVolume>{};
    final Map<String, List<String>> volumeRels = <String, List<String>>{};
    for (final ScanMangaFolderItem item in plan.mangaFolders) {
      final MangaSeriesVolume? series = item.series;
      if (series == null || incomplete.contains(series.seriesDir)) continue;
      seriesByDir[series.seriesDir] = series;
      (volumeRels[series.seriesDir] ??= <String>[]).add(
        id.relOf(item.folderPath),
      );
    }
    if (seriesByDir.isEmpty) return;
    final ({List<String> retiredUids, List<String> errors}) result =
        await retireFlattenedMangaSeries(
          db: _db,
          index: id.index,
          sourceId: id.sourceId,
          series: <FlattenedMangaSeries>[
            for (final MapEntry<String, MangaSeriesVolume> e
                in seriesByDir.entries)
              (
                seriesRel: id.relOf(e.key),
                seriesTitle: e.value.seriesTitle,
                volumeRels: volumeRels[e.key]!,
              ),
          ],
        );
    tally.retired += result.retiredUids.length;
    if (result.retiredUids.isNotEmpty) {
      _log(
        'SourceLibraryScanner retired ${result.retiredUids.length} '
        'flattened manga series book(s) superseded by split volumes',
      );
    }
    for (final String error in result.errors) {
      tally.failedPaths.add(error);
      tally.firstError ??= error;
    }
  }

  /// 把一批已暂存的漫画卷在单事务内原子落位并写 `epub_books` + `activity_events`
  /// + `source_entries`（#5558 第二步 ④）。本地与远端漫画首扫共用同一提交路径。
  Future<void> _flushMangaBatch({
    required List<({String path, StagedMangaImport staged})> pending,
    required _MangaSourceIdentity id,
    required _MangaVolumeTally tally,
    required int batchIndex,
  }) async {
    if (pending.isEmpty) return;
    final List<({String path, StagedMangaImport staged})> batch =
        List<({String path, StagedMangaImport staged})>.of(pending);
    pending.clear();
    final Map<StagedMangaImport, String> pathByStaged =
        <StagedMangaImport, String>{
          for (final ({String path, StagedMangaImport staged}) entry in batch)
            entry.staged: entry.path,
        };
    final List<String> recordedRels = <String>[];
    int importedInBatch = 0;

    try {
      await MangaImporter.commitStagedBatch(
        db: _db,
        batch: <StagedMangaImport>[
          for (final ({String path, StagedMangaImport staged}) entry in batch)
            entry.staged,
        ],
        onBeforeTransactionCommit:
            (List<StagedMangaCommitOutcome> outcomes) async {
              for (final StagedMangaCommitOutcome outcome in outcomes) {
                final String path = pathByStaged[outcome.item]!;
                switch (outcome) {
                  case StagedMangaImported(:final String bookKey):
                    final bool counted = await id.finish(path, bookKey, null);
                    recordedRels.add(id.relOf(path));
                    if (counted) importedInBatch++;
                  case StagedMangaSkippedDuplicate(:final String existingTitle):
                    _log(
                      'SourceLibraryScanner skip duplicate manga '
                      '$existingTitle ($path)',
                    );
                }
              }
              await id.checkpoint();
              await _onBeforeMangaBatchCommit?.call(batchIndex);
            },
      );
    } catch (_) {
      id.rollbackRecorded(recordedRels);
      rethrow;
    }

    tally.imported += importedInBatch;
  }

  /// 本地漫画来源分批导入（判据见 [_importManga]）：新卷先在锁外拷图暂存，
  /// 满批后单事务原子写库；就地重建与压缩包卷先提交已攒批次再走原路。
  Future<void> _importMangaLocal(
    ScanPlan plan,
    _MangaSourceIdentity id,
    SourceFileSystem fs,
    _MangaVolumeTally tally,
  ) async {
    await id.prepareLocalSignatures(<_MangaVolumeUnit>[
      for (final ScanMangaItem item in plan.mangas)
        _MangaVolumeUnit.manifest(item),
      for (final ScanMangaArchiveItem item in plan.mangaArchives)
        _MangaVolumeUnit.archive(item),
      for (final ScanMangaFolderItem item in plan.mangaFolders)
        _MangaVolumeUnit.folder(item),
    ]);
    final List<({String path, StagedMangaImport staged})> pendingBatch =
        <({String path, StagedMangaImport staged})>[];
    int mangaBatchIndex = 0;

    Future<void> flush() async {
      if (pendingBatch.isEmpty) return;
      final int idx = mangaBatchIndex++;
      await _flushMangaBatch(
        pending: pendingBatch,
        id: id,
        tally: tally,
        batchIndex: idx,
      );
    }

    try {
      for (final ScanMangaItem item in plan.mangas) {
        final String path = item.mokuroPath;
        await tally.attempt(path, () async {
          final ({MangaRebuildTarget target, int pageCount})? repair = await id
              .rebuildFor(_MangaVolumeUnit.manifest(item), fs);
          if (repair == null && id.isIndexed(path)) return false;
          // 标题与导入器同一派生（mokuro 顶层 title/volume，再退化文件名），显式传给
          // 导入器，判据与落库用的是同一个标题。
          // mokuro 旧版 `.html` manifest 没有 JSON 顶层，元数据按路径派生（与导入器
          // 拼回的 `.mokuro` 顶层同一个函数）。
          final String title = MangaImporter.deriveMokuroTitle(
            isMokuroLegacyHtmlPath(path)
                ? legacyMokuroRoot(path)
                : _decodeMokuroRoot(await File(path).readAsString()),
            p.basename(path),
          );
          final DuplicatePolicy? policy = repair != null
              ? const DuplicatePolicy.skip()
              : await id.policyFor(path, title);
          if (policy == null) return false;
          if (repair != null) {
            await flush();
            final String bookKey = await MangaImporter.importFromMokuroPath(
              db: _db,
              mokuroPath: path,
              title: title,
              sourceId: id.sourceId,
              policy: policy,
              rebuildInto: repair.target,
            );
            return await id.finish(path, bookKey, repair);
          }
          final StagedMangaImport staged =
              await MangaImporter.stageFromMokuroPath(
                db: _db,
                mokuroPath: path,
                sourceFilePath: path,
                title: title,
                sourceId: id.sourceId,
                policy: policy,
              );
          pendingBatch.add((path: path, staged: staged));
          return false;
        });
        if (pendingBatch.length >= _mangaCommitBatchSize) {
          await flush();
        }
      }
      if (plan.mangaArchives.isNotEmpty) {
        await flush();
      }
      for (final ScanMangaArchiveItem item in plan.mangaArchives) {
        final String path = item.archivePath;
        await tally.attempt(path, () async {
          // 先查索引 / 负向表 / 重复判据（都只读库），全部放行才开包：已在库的卷每次
          // 重扫都整包解压一遍、文字 EPUB 每次整本解析一遍，正是这几步要挡掉的。
          final ({MangaRebuildTarget target, int pageCount})? repair = await id
              .rebuildFor(_MangaVolumeUnit.archive(item), fs);
          if (repair == null && (id.isIndexed(path) || id.isRejected(path))) {
            return false;
          }
          final String title = p.basenameWithoutExtension(path);
          final DuplicatePolicy? policy = repair != null
              ? const DuplicatePolicy.skip()
              : await id.policyFor(path, title);
          if (policy == null) return false;
          final String? bookKey = await _importMangaCarrierFile(
            localPath: path,
            title: title,
            sourceId: id.sourceId,
            policy: policy,
            rebuildInto: repair?.target,
          );
          if (bookKey == null) {
            await id.rejectVolume(path, repair);
            return false;
          }
          return await id.finish(path, bookKey, repair);
        });
      }
      for (final ScanMangaFolderItem item in plan.mangaFolders) {
        final String path = item.folderPath;
        await tally.attempt(path, () async {
          final ({MangaRebuildTarget target, int pageCount})? repair = await id
              .rebuildFor(_MangaVolumeUnit.folder(item), fs);
          if (repair == null && id.isIndexed(path)) return false;
          final String title = item.series?.title ?? p.basename(path);
          final DuplicatePolicy? policy = repair != null
              ? const DuplicatePolicy.skip()
              : await id.policyFor(path, title);
          if (policy == null) return false;
          if (repair != null) {
            await flush();
            final String bookKey = await MangaImporter.importFromImageFolder(
              db: _db,
              imageDirPath: path,
              title: title,
              sourceId: id.sourceId,
              policy: policy,
              rebuildInto: repair.target,
            );
            return await id.finish(path, bookKey, repair);
          }
          final StagedMangaImport staged =
              await MangaImporter.stageFromImageFolder(
                db: _db,
                imageDirPath: path,
                sourceFilePath: path,
                title: title,
                sourceId: id.sourceId,
                policy: policy,
              );
          pendingBatch.add((path: path, staged: staged));
          return false;
        });
        if (pendingBatch.length >= _mangaCommitBatchSize) {
          await flush();
        }
      }
      await flush();
    } finally {
      for (final ({String path, StagedMangaImport staged}) leftover
          in pendingBatch) {
        leftover.staged.disposeStaging();
      }
      pendingBatch.clear();
    }
  }

  /// 把一个本地单文件漫画卷（[kScanMangaCarrierExtensions]）导入漫画库，返回书 key。
  ///
  /// 载体身份交给与手动导入同一份 [classifyImportCarrier] 判定，不在扫描器里另立
  /// 规则：`.cbz` / `.rar` / `.cbr` / `.cb7` 直接是压缩包卷；`.zip` / `.epub` 开包
  /// 确认装的是页图（[MangaArchiveImporter.looksLikeImageArchive]，词典包一票否决、
  /// 文字 EPUB 不算）——这一步在后台 isolate 里跑（[looksLikeImageArchiveInBackground]），
  /// 文字 EPUB 的定性要整本解析一次，不能压在 UI isolate 上；`.pdf` 逐页栅格化成漫画
  /// （宿主的 [PdfImportPort.importManga]）。
  ///
  /// 返回 null 表示「扩展名对得上但内容不是漫画」（词典 `.zip`、文字 `.epub`）：
  /// 漫画来源里混进这种文件不算导入失败，跳过即可，与其它非漫画文件同样处理；已有书架行
  /// 的由调用方经 [_MangaSourceIdentity.rejectVolume] 结算。
  ///
  /// [rebuildInto]（BUG-5569）：把这一卷就地重建进已入库的那一行。逐页栅格化的 PDF
  /// 卷还不支持（它先落成一本 PDF 书再转成漫画，两步都按新行写），抛出交给逐卷失败
  /// 记账提示。
  Future<String?> _importMangaCarrierFile({
    required String localPath,
    required String title,
    required int sourceId,
    required DuplicatePolicy policy,
    MangaRebuildTarget? rebuildInto,
  }) async {
    final bool isImageArchive =
        mangaArchiveNeedsContentProbe(localPath) &&
        await looksLikeImageArchiveInBackground(localPath, db: _db);
    final ImportCarrier carrier = classifyImportCarrier(
      localPath,
      // 扫描规划阶段已经只收文件，目录分支不可达。
      isDirectory: (String _) => false,
      // 只对二义扩展名问它，答案已在后台 isolate 里算好。
      isImageArchive: (String _) => isImageArchive,
      directoryHasPageImages: (String _) => false,
      directoryCarrierFileCount: (String _) => 0,
      directoryMokuroFileCount: (String _) => 0,
    );
    switch (carrier) {
      case ImportCarrier.mangaArchive:
        return MangaArchiveImporter.importArchive(
          db: _db,
          archivePath: localPath,
          title: title,
          sourceId: sourceId,
          policy: policy,
          // 后台扫描不弹口令框：加密包只用记住的口令（见 StoredOnlyArchivePasswords）。
          sevenZipExtractor:
              _mangaSevenZipExtractor ??
              MangaSevenZipExtractor(
                passwords: const StoredOnlyArchivePasswords(),
              ),
          rebuildInto: rebuildInto,
        );
      case ImportCarrier.pdf:
        if (rebuildInto != null) {
          throw StateError(
            'content of ${p.basename(localPath)} is missing; PDF manga volumes '
            'cannot be rebuilt in place yet (remove and re-import it)',
          );
        }
        return _pdf.importManga(
          db: _db,
          pdfPath: localPath,
          fileName: p.basename(localPath),
          title: title,
          sourceId: sourceId,
          policy: policy,
        );
      case ImportCarrier.mangaFolder:
      case ImportCarrier.mangaBatchFolder:
      case ImportCarrier.mangaMokuro:
      case ImportCarrier.mangaAudioPackage:
      case ImportCarrier.audiobookPackage:
      case ImportCarrier.epub:
      case ImportCarrier.text:
        // 有加密的 Kindle 书在定性探测里也只是「不是漫画」：按失败记账，来源里看得到原因。
        final KindleBookRejectedException? locked =
            carrier == ImportCarrier.epub
            ? await kindleBookRejection(localPath)
            : null;
        if (locked != null) throw locked;
        _log(
          'SourceLibraryScanner skip non-manga file in manga source '
          '($carrier): $localPath',
        );
        return null;
    }
  }

  /// 网络漫画来源整卷下载导入。
  ///
  /// 一卷漫画体量远超一次「顺手下载」，所以下载前先过与本地同一套判据
  /// （[_MangaSourceIdentity]：来源索引、负向表、标题 + 来源路径的重复判据）——重扫
  /// 已入库的卷、判过不是漫画且没变过的包都零下载。`.mokuro` 卷先读远端小文本派生
  /// 标题（[MangaImporter.deriveMokuroTitle]）再判。放行才把该卷镜像到本地临时目录，
  /// 交给本地导入器：导入器只吃本地路径，落库时仍是恒复制进书目录，产物与本地导入
  /// 逐字节同构。
  ///
  /// 缺页 / 坏 JSON 与本地语义一致：抛 [MangaImportException] 记为该卷失败。WebDAV
  /// 的 href 分段是百分号编码的，查表键与镜像文件名统一用解码后的相对路径（来源库
  /// 条目路径本就是解码态，取末段用 [sourceEntryBasename]）。
  Future<void> _importMangaRemote(
    ScanPlan plan,
    _MangaSourceIdentity id,
    SourceFileSystem fs,
    _MangaVolumeTally tally,
  ) async {
    final List<({String path, StagedMangaImport staged})> pendingBatch =
        <({String path, StagedMangaImport staged})>[];
    int mangaBatchIndex = 0;

    Future<void> flush() async {
      if (pendingBatch.isEmpty) return;
      final int idx = mangaBatchIndex++;
      await _flushMangaBatch(
        pending: pendingBatch,
        id: id,
        tally: tally,
        batchIndex: idx,
      );
    }

    try {
      for (final ScanMangaItem item in plan.mangas) {
        await tally.attempt(
          item.mokuroPath,
          () => _importRemoteMokuroVolume(
            item: item,
            id: id,
            fs: fs,
            pendingBatch: pendingBatch,
            flushBeforeRepair: flush,
          ),
        );
        if (pendingBatch.length >= _mangaCommitBatchSize) {
          await flush();
        }
      }
      if (plan.mangaArchives.isNotEmpty) {
        await flush();
      }
      for (final ScanMangaArchiveItem item in plan.mangaArchives) {
        await tally.attempt(
          item.archivePath,
          () => _importRemoteMangaCarrier(item: item, id: id, fs: fs),
        );
      }
      for (final ScanMangaFolderItem item in plan.mangaFolders) {
        await tally.attempt(
          item.folderPath,
          () => _importRemoteMangaFolder(
            item: item,
            id: id,
            fs: fs,
            pendingBatch: pendingBatch,
            flushBeforeRepair: flush,
          ),
        );
        if (pendingBatch.length >= _mangaCommitBatchSize) {
          await flush();
        }
      }
      await flush();
    } finally {
      for (final ({String path, StagedMangaImport staged}) leftover
          in pendingBatch) {
        leftover.staged.disposeStaging();
      }
      pendingBatch.clear();
    }
  }

  /// 远端一卷 `.mokuro`：先过判据，放行才镜像页图并交本地导入器。
  /// 返回 false = 已在库 / 按重复跳过 / 已入批暂存，未立刻计数。
  Future<bool> _importRemoteMokuroVolume({
    required ScanMangaItem item,
    required _MangaSourceIdentity id,
    required SourceFileSystem fs,
    List<({String path, StagedMangaImport staged})>? pendingBatch,
    Future<void> Function()? flushBeforeRepair,
  }) async {
    final ({MangaRebuildTarget target, int pageCount})? repair = await id
        .rebuildFor(_MangaVolumeUnit.manifest(item), fs);
    if (repair == null && id.isIndexed(item.mokuroPath)) return false;
    if (isMokuroLegacyHtmlPath(item.mokuroPath, context: p.url)) {
      return _importRemoteLegacyMokuroVolume(
        item: item,
        id: id,
        fs: fs,
        repair: repair,
        pendingBatch: pendingBatch,
        flushBeforeRepair: flushBeforeRepair,
      );
    }
    final String mokuroName = sourceEntryBasename(item.mokuroPath);
    final String jsonStr = await fs.readText(item.mokuroPath);
    final String title = MangaImporter.deriveMokuroTitle(
      _decodeMokuroRoot(jsonStr),
      mokuroName,
    );
    final DuplicatePolicy? policy = repair != null
        ? const DuplicatePolicy.skip()
        : await id.policyFor(item.mokuroPath, title);
    if (policy == null) return false;
    final MokuroPayload payload = parseMokuro(jsonStr);
    if (payload.images.isEmpty) {
      throw const MangaImportException('Mokuro file has no pages');
    }

    // 远端相对路径（解码、正斜杠）→ 远端全路径查找表，作用域 = `.mokuro` 父目录。
    final String parentDir = _remoteParentDir(item.mokuroPath);
    final List<SourceFileEntry> remoteFiles = await id.filesUnder(
      fs,
      parentDir,
    );
    final String prefix = parentDir.endsWith('/') ? parentDir : '$parentDir/';
    final Map<String, String> remoteByRel = <String, String>{};
    for (final SourceFileEntry e in remoteFiles) {
      final String? rest = slashPathUnder(parentDir, e.path);
      if (e.isDirectory || rest == null) continue;
      // 段不再解码：[SourceFileEntry.path] 进到这里时**已经是解码态**——WebDAV
      // 的 PROPFIND href 在 webdav_ops.dart 里就 `Uri.decodeFull` 过了，SFTP/FTP
      // 路径本就不是百分号编码。再解一次会踩两个坑：真名含 `%`（`50% off.jpg`）
      // 时 `Uri.decodeComponent` 抛 ArgumentError（当时这里还没有逐卷兜底，整个
      // 来源的扫描当场中止）；真名是 `A%20B.jpg` 时被解成 `A B.jpg`，与下面按
      // payload.url 查表的键对不上，抛 `Missing manga page image`。
      final List<String> segs = rest
          .split('/')
          .where((String s) => s.isNotEmpty)
          .toList();
      if (segs.isEmpty) continue;
      remoteByRel[segs.join('/')] = e.path;
    }

    // 页图根与本地导入同一口径（[resolveMokuroPageRoot]）：远端同样有「img_path
    // 自带卷名前缀」和「卷子目录布局裸文件名」两种惯例，这里若仍硬编码同级，
    // 卷子目录布局的远端卷在查表阶段就报缺图（BUG-1830 的远端同源分身）。
    final String remoteVolumeName = p.basenameWithoutExtension(mokuroName);
    final List<String>? pageRoot = resolveMokuroPageRoot(
      payload: payload,
      volumeName: remoteVolumeName,
      pageExists: remoteByRel.containsKey,
    );
    if (pageRoot == null) {
      final String searched =
          mokuroPageRootCandidates(volumeName: remoteVolumeName)
              .map(
                (List<String> candidate) => candidate.isEmpty
                    ? parentDir
                    : '$prefix${candidate.join('/')}',
              )
              .join(', ');
      throw MangaImportException(
        'Missing manga page image: ${payload.images.first.url} '
        '(searched: $searched)',
      );
    }

    final Directory tmp = createScratchTempSync('m1c_scan_manga_');
    try {
      // 逐页镜像，**连页图根一起原样保留**（`<根>/<url>`）：本地导入器对着镜像
      // 目录再解析一次根，两边同一口径，于是镜像布局与远端逐段同构。`..` 段直接
      // 拒绝：临时镜像在书目录 sanitize 之前落盘，不能靠后面那道防穿越。
      for (final MokuroImage page in payload.images) {
        final List<String> segs = page.url
            .split(RegExp(r'[\\/]+'))
            .where((String s) => s.isNotEmpty)
            .toList();
        if (segs.isEmpty || hasParentSegment(page.url)) {
          throw MangaImportException('Invalid manga page path: ${page.url}');
        }
        final String rel = joinMokuroPageRoot(pageRoot, segs.join('/'));
        final String? remotePath = remoteByRel[rel];
        if (remotePath == null) {
          throw MangaImportException('Missing manga page image: $rel');
        }
        final List<String> destSegs = <String>[
          ...pageRoot,
          ...segs.sublist(0, segs.length - 1),
        ];
        final Directory destDir = Directory(
          p.joinAll(<String>[tmp.path, ...destSegs]),
        );
        destDir.createSync(recursive: true);
        await fs.copyToLocal(remotePath, destDir.path);
      }
      final String localMokuro = p.join(tmp.path, mokuroName);
      await File(localMokuro).writeAsString(jsonStr, flush: true);
      if (repair != null || pendingBatch == null) {
        if (repair != null) await flushBeforeRepair?.call();
        final String bookKey = await MangaImporter.importFromMokuroPath(
          db: _db,
          mokuroPath: localMokuro,
          title: title,
          sourceId: id.sourceId,
          policy: policy,
          // 远端镜像临时目录，finally 里整个删掉：页图直接移进书目录。
          pageSource: MangaPageSource.disposable,
          rebuildInto: repair?.target,
        );
        return await id.finish(item.mokuroPath, bookKey, repair);
      }
      final StagedMangaImport staged = await MangaImporter.stageFromMokuroPath(
        db: _db,
        mokuroPath: localMokuro,
        sourceFilePath: item.mokuroPath,
        title: title,
        sourceId: id.sourceId,
        policy: policy,
        pageSource: MangaPageSource.disposable,
      );
      pendingBatch.add((path: item.mokuroPath, staged: staged));
      return false;
    } finally {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// 远端一卷 mokuro 0.1 旧版产物（`<父>/<卷名>.html` + `<父>/<卷名>/` 页图 +
  /// `<父>/_ocr/<卷名>/` 逐页 JSON）：标题只由路径派生（与本地同一个
  /// [legacyMokuroRoot]），先过判据，放行才把页图与逐页 JSON 按原布局镜像进临时
  /// 目录，再交本地导入器——`.html` 本身不下载（导入器不读它的内容，只认布局）。
  Future<bool> _importRemoteLegacyMokuroVolume({
    required ScanMangaItem item,
    required _MangaSourceIdentity id,
    required SourceFileSystem fs,
    ({MangaRebuildTarget target, int pageCount})? repair,
    List<({String path, StagedMangaImport staged})>? pendingBatch,
    Future<void> Function()? flushBeforeRepair,
  }) async {
    final String htmlName = sourceEntryBasename(item.mokuroPath);
    final String parentDir = _remoteParentDir(item.mokuroPath);
    final String volumeName = p.basenameWithoutExtension(htmlName);
    final String title = MangaImporter.deriveMokuroTitle(
      legacyMokuroRoot(item.mokuroPath, context: p.url),
      htmlName,
    );
    final DuplicatePolicy? policy = repair != null
        ? const DuplicatePolicy.skip()
        : await id.policyFor(item.mokuroPath, title);
    if (policy == null) return false;
    final String prefix = parentDir.isEmpty ? '' : '$parentDir/';
    final Directory tmp = createScratchTempSync('m1c_scan_manga_legacy_');
    try {
      // 标题已按远端路径定好并显式传给导入器，镜像根叫什么不影响身份。
      final Directory root = Directory(p.join(tmp.path, 'volume'))
        ..createSync();
      await _mirrorRemoteMangaPages(
        fs,
        id,
        '$prefix$volumeName',
        Directory(p.join(root.path, volumeName)),
      );
      await _mirrorRemoteMangaPages(
        fs,
        id,
        '$prefix$kMokuroLegacyOcrDirName/$volumeName',
        Directory(p.join(root.path, kMokuroLegacyOcrDirName, volumeName)),
        extensions: const <String>{'.json'},
      );
      final String localHtml = p.join(root.path, htmlName);
      File(localHtml).writeAsStringSync('');
      if (repair != null || pendingBatch == null) {
        if (repair != null) await flushBeforeRepair?.call();
        final String bookKey = await MangaImporter.importFromMokuroPath(
          db: _db,
          mokuroPath: localHtml,
          title: title,
          sourceId: id.sourceId,
          policy: policy,
          // 远端镜像临时目录，finally 里整个删掉：页图直接移进书目录。
          pageSource: MangaPageSource.disposable,
          rebuildInto: repair?.target,
        );
        return await id.finish(item.mokuroPath, bookKey, repair);
      }
      final StagedMangaImport staged = await MangaImporter.stageFromMokuroPath(
        db: _db,
        mokuroPath: localHtml,
        sourceFilePath: item.mokuroPath,
        title: title,
        sourceId: id.sourceId,
        policy: policy,
        pageSource: MangaPageSource.disposable,
      );
      pendingBatch.add((path: item.mokuroPath, staged: staged));
      return false;
    } finally {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// 远端一个单文件漫画卷：先过判据（含负向表：判过不是漫画、远端指纹没变的包不再
  /// 下载），放行才把包（连同包旁的 `.mokuro` sidecar）下载到临时目录，再走与本地
  /// 同一个 [_importMangaCarrierFile]。
  ///
  /// sidecar 必须一起下：压缩包导入器按「包旁同名文件」找 OCR 文字层，只下包的话
  /// 远端来源导进来的卷永远没有文字。下载保留原文件名，所以包与 sidecar 在临时
  /// 目录里的相对关系与远端一致。返回 false = 已在库 / 按重复跳过 / 内容不是漫画。
  Future<bool> _importRemoteMangaCarrier({
    required ScanMangaArchiveItem item,
    required _MangaSourceIdentity id,
    required SourceFileSystem fs,
  }) async {
    final String path = item.archivePath;
    final ({MangaRebuildTarget target, int pageCount})? repair = await id
        .rebuildFor(_MangaVolumeUnit.archive(item), fs);
    if (repair == null && (id.isIndexed(path) || id.isRejected(path))) {
      return false;
    }
    final String title = p.basenameWithoutExtension(sourceEntryBasename(path));
    final DuplicatePolicy? policy = repair != null
        ? const DuplicatePolicy.skip()
        : await id.policyFor(path, title);
    if (policy == null) return false;
    final Directory tmp = createScratchTempSync('m1c_scan_manga_archive_');
    try {
      final String localArchive = await fs.copyToLocal(path, tmp.path);
      final String? sidecar = item.mokuroSidecarPath;
      if (sidecar != null) {
        await fs.copyToLocal(sidecar, tmp.path);
      }
      final String? bookKey = await _importMangaCarrierFile(
        localPath: localArchive,
        title: title,
        sourceId: id.sourceId,
        policy: policy,
        rebuildInto: repair?.target,
      );
      if (bookKey == null) {
        // 指纹取远端列目录给的元数据：下次列出来没变就不再下载这个包。
        await id.rejectVolume(path, repair);
        return false;
      }
      return await id.finish(path, bookKey, repair);
    } finally {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// 远端一卷纯页图目录：标题与本地同口径（卷目录名，解码态末段），先过判据再
  /// 下载，重扫零页图流量。返回 false = 已在库 / 按重复跳过，未下载。
  Future<bool> _importRemoteMangaFolder({
    required ScanMangaFolderItem item,
    required _MangaSourceIdentity id,
    required SourceFileSystem fs,
    List<({String path, StagedMangaImport staged})>? pendingBatch,
    Future<void> Function()? flushBeforeRepair,
  }) async {
    final ({MangaRebuildTarget target, int pageCount})? repair = await id
        .rebuildFor(_MangaVolumeUnit.folder(item), fs);
    if (repair == null && id.isIndexed(item.folderPath)) return false;
    final String title =
        item.series?.title ?? sourceEntryBasename(item.folderPath);
    final DuplicatePolicy? policy = repair != null
        ? const DuplicatePolicy.skip()
        : await id.policyFor(item.folderPath, title);
    if (policy == null) return false;
    final Directory tmp = createScratchTempSync('m1c_scan_manga_folder_');
    try {
      final Directory volumeDir = Directory(p.join(tmp.path, 'volume'))
        ..createSync();
      await _mirrorRemoteMangaPages(fs, id, item.folderPath, volumeDir);
      // 页序 / 宽高 / 缺页判据全部交给本地导入器对镜像目录再枚举一次
      // （enumerateMangaPages），与本地散图卷同一口径，不另写一套。
      if (repair != null || pendingBatch == null) {
        if (repair != null) await flushBeforeRepair?.call();
        final String bookKey = await MangaImporter.importFromImageFolder(
          db: _db,
          imageDirPath: volumeDir.path,
          title: title,
          sourceId: id.sourceId,
          policy: policy,
          // 远端镜像临时目录，finally 里整个删掉：页图直接移进书目录。
          pageSource: MangaPageSource.disposable,
          rebuildInto: repair?.target,
        );
        return await id.finish(item.folderPath, bookKey, repair);
      }
      final StagedMangaImport staged = await MangaImporter.stageFromImageFolder(
        db: _db,
        imageDirPath: volumeDir.path,
        sourceFilePath: item.folderPath,
        title: title,
        sourceId: id.sourceId,
        policy: policy,
        pageSource: MangaPageSource.disposable,
      );
      pendingBatch.add((path: item.folderPath, staged: staged));
      return false;
    } finally {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// 把远端纯页图卷目录 [remoteDir] 下的页图按相对路径镜像进 [destRoot]（下哪些文件见
  /// [_MangaSourceIdentity.remoteFilesOf]）。
  ///
  /// [extensions] 缺省是页图；mokuro 旧版产物的逐页 OCR 目录传 `{'.json'}`。
  static Future<void> _mirrorRemoteMangaPages(
    SourceFileSystem fs,
    _MangaSourceIdentity id,
    String remoteDir,
    Directory destRoot, {
    Set<String> extensions = kMangaImageExtensions,
  }) async {
    for (final ({String rel, SourceFileEntry entry}) page
        in await id.remoteFilesOf(fs, remoteDir, extensions: extensions)) {
      final List<String> segs = page.rel.split('/');
      final Directory destDir = Directory(
        p.joinAll(<String>[destRoot.path, ...segs.sublist(0, segs.length - 1)]),
      );
      destDir.createSync(recursive: true);
      await fs.copyToLocal(page.entry.path, destDir.path);
    }
  }

  /// 远端路径的父目录（正斜杠语义；SFTP/FTP 路径与 WebDAV href URL 通用）。
  static String _remoteParentDir(String path) {
    final int slash = path.lastIndexOf('/');
    return slash <= 0 ? '' : path.substring(0, slash);
  }

  /// Imports every video in the plan (with sidecar subtitle cues); returns the
  /// physical paths newly inserted plus the per-file failures.
  ///
  /// [fs] is the source file system the scan listed from. Subtitles are read via
  /// [SourceFileSystem.copyToLocal] (local = original path unchanged; network =
  /// downloaded to a temp dir) then decoded with [readTextWithEncoding] so the
  /// SJIS/CP932/EUC-JP charset detection used by the manual import path is
  /// preserved (TODO-817 M1b TODO②).
  ///
  /// **封面不在这里抽（BUG-2569）。** 导入的契约是「把条目放进库」；封面是书架的
  /// best-effort 增强，归入库后增强队列（`library_enrichment/video_cover_enrichment.dart`，
  /// app 与服务端各起一个 worker）：它在 `video_books` **新行落库时**对账入列「缺封面的
  /// 本地可抽帧行」逐个补，失败连同文件签名持久记账、`diagnosticOnly` 降级，所以本方法
  /// 留空封面不会让任何条目漏掉。
  ///
  /// 此前这里内联调 `extractVideoCover`，每个文件最坏两段 30s ffmpeg（内嵌封面 +
  /// 抽帧）、全部串行、全部裹在进程级 [VideoCoverMutationGate] 里、全部在 UI
  /// isolate：50 个文件的文件夹理论上限 50 分钟，用户只看得到一个 spinner。移动端
  /// 更糟——那里的后端是**进程内** ffmpeg-kit，抽帧直接和 UI 抢 CPU，还会把
  /// `VideoSpecsService` 的 ffprobe（并发 2、20s 超时）全部挤到超时，于是整库文件被
  /// 当成「探不出规格」永久记进负缓存，技术规格角标再也不出现。
  Future<
    ({
      List<String> createdPaths,
      List<String> createdUids,
      List<String> failedPaths,
      Object? firstError,
    })
  >
  _importVideos(
    ScanPlan plan,
    int sourceId,
    SourceFileSystem fs, {
    String? groupingMode,
  }) async {
    if (plan.videos.isEmpty) {
      return (
        createdPaths: const <String>[],
        createdUids: const <String>[],
        failedPaths: const <String>[],
        firstError: null,
      );
    }
    // 网络（SFTP/WebDAV/AList 能走到这里，[scan] 入口已拒 FTP）：条目路径就是
    // 可流播地址（http(s) URL，或 SFTP 的 `sftp://` 稳定地址），按流媒体书**原地**
    // 入库——videoPath=地址、sidecar 字幕地址进 streamSpecJson，播放走既有 stream 通道
    // （isStreamVideoBook 判据 = videoPath 是 http）。不下载视频、不抽封面、不解析 cue
    // （字幕由播放页按 spec.subtitleUrl 现下载，认证头打开时按 sourceId 现解析）。
    final bool streamInPlace = !fs.isLocal;

    // Temp dir only used by non-local transports (copyToLocal downloads here);
    // for local transport copyToLocal returns the original path unchanged.
    Directory? subtitleTmp;
    Directory scratch() =>
        subtitleTmp ??= createScratchTempSync('m1c_scan_subs_');

    // 视频的外挂字幕：规划按文件名挑好了；规划分不出繁简的
    // （`ScanVideoItem.subtitleScriptSniff`）读候选正文、与播放器同一份判据重挑
    // （`pickSidecarWithScriptSniff`）。本地读整份；远端（流播来源，零下载）只按区间读
    // 开头一段（`readSourceFileHead`），不落地。读不出的候选由那份契约按书写系统未知排，
    // 不连累视频入库。新建行的内容与搬家时的字幕改绑都只认这里的结果，同一条目只挑一次；
    // 已在库复用的条目不挑（不为它读盘）。
    final Map<ScanVideoItem, Future<String?>> pickedSubtitles =
        <ScanVideoItem, Future<String?>>{};
    Future<String?> pickSubtitle(ScanVideoItem item) async {
      final ScanSubtitleScriptSniff? sniff = item.subtitleScriptSniff;
      if (sniff == null) return item.subtitlePath;
      final String? picked = await pickSidecarWithScriptSniff(
        sniff.videoStem,
        sniff.candidatePaths.keys.toList(),
        langCode: sniff.langCode,
        readCandidate: (String name) {
          final String path = sniff.candidatePaths[name]!;
          return fs.isLocal
              ? File(path).readAsBytes()
              : readSourceFileHead(fs, path, kSubtitleScriptSniffRemoteBytes);
        },
      );
      return picked == null ? null : sniff.candidatePaths[picked];
    }

    Future<String?> subtitleOf(ScanVideoItem item) =>
        pickedSubtitles[item] ??= pickSubtitle(item);

    // 要参加归组的新行当场记下来源的分组选择（一次性导入随后删掉临时来源，选择不能跟着
    // 丢）；归组器就不必在每一行刚写完之后再逐行改一遍。
    Value<String?> groupingModeOf(ScanVideoItem item) =>
        groupingMode != null &&
            _joinsVideoGrouping(item.videoPath, groupingMode)
        ? Value<String?>(groupingMode)
        : const Value<String?>.absent();

    // 身份（同路径复用 / 同一批去重 / 搬家改指与并重复行 / 归属错位改正 / 新建 uid）全由
    // 入库单一入口定（BUG-443、BUG-2979、BUG-4820、BUG-5530）；本方法只给出「这一行长
    // 什么样」：标题、sidecar 字幕与它的 cue。
    Future<VideoRowDraft> draftFor(ScanVideoItem item, String bookUid) async {
      // 标题用解码后的文件名：WebDAV 条目路径是百分号编码的 href，直接取 basename
      // 会把 %20 之类渗进书架标题。
      final String title = streamInPlace
          ? p.basenameWithoutExtension(sourceEntryBasename(item.videoPath))
          : p.basenameWithoutExtension(item.videoPath);
      final String? subtitlePath = await subtitleOf(item);
      if (streamInPlace) {
        return VideoRowDraft(
          title: title,
          fields: VideoBooksCompanion(
            videoGroupingMode: groupingModeOf(item),
            coverPath: const Value<StoredPath?>(null),
            streamSpecJson: Value<String?>(
              StreamVideoSpec(
                subtitleUrl: subtitlePath,
                subtitleFileName: subtitlePath == null
                    ? null
                    : sourceEntryBasename(subtitlePath),
              ).toStorageJson(),
            ),
            embeddedSubtitleTrack: const Value<int?>(0),
          ),
        );
      }
      if (subtitlePath == null) {
        // 封面一律留空入库，抽帧交给书架的补齐产线（见本方法文档 BUG-2569）。
        return VideoRowDraft(
          title: title,
          fields: VideoBooksCompanion(
            videoGroupingMode: groupingModeOf(item),
            coverPath: const Value<StoredPath?>(null),
            embeddedSubtitleTrack: const Value<int?>(0),
          ),
        );
      }
      final String fmt = _extOf(p.basename(subtitlePath));
      final String localSub = await fs.copyToLocal(
        subtitlePath,
        scratch().path,
      );
      // readTextWithEncoding(File) keeps the non-UTF-8 charset detection; local
      // copyToLocal returns the original path so behaviour is unchanged.
      final String content = await readTextWithEncoding(File(localSub));
      return VideoRowDraft(
        title: title,
        fields: VideoBooksCompanion(
          videoGroupingMode: groupingModeOf(item),
          coverPath: const Value<StoredPath?>(null),
          subtitleSource: Value<StoredSubtitleSource?>(
            StoredSubtitleSource.file(rootRegistry.toStored(subtitlePath)),
          ),
          subtitleFormat: Value<String?>(fmt),
          embeddedSubtitleTrack: const Value<int?>(null),
        ),
        cues: await parseSubtitleCues(
          content: content,
          format: fmt,
          bookUid: bookUid,
        ),
      );
    }

    final VideoLibraryIntake intake = VideoLibraryIntake(_db);
    try {
      void report(String path) =>
          _host.activity.reportImportItem(sourceId, path);
      // BUG-2570：一个文件的失败只作废这个文件（好的按块落库），失败逐条记账，扫描结束后
      // 汇总成一条指名道姓的错误，成功的照常入库。已在库的无归属行不被本源认领（手动
      // 导入的行移除来源时不连带删掉）。
      final List<VideoAdmissionOutcome> outcomes = streamInPlace
          ? await intake.admitRemoteReferences(
              <RemoteVideoReferenceAdmission>[
                for (final ScanVideoItem item in plan.videos)
                  RemoteVideoReferenceAdmission(
                    path: item.videoPath,
                    prepare: (String uid, VideoBookRow? existing) =>
                        draftFor(item, uid),
                  ),
              ],
              sourceId: sourceId,
              claim: VideoSourceClaim.newRowsOnly,
              onItem: report,
            )
          : await intake.admitLocalFiles(
              <LocalVideoFileAdmission>[
                for (final ScanVideoItem item in plan.videos)
                  LocalVideoFileAdmission(
                    path: item.videoPath,
                    movedSubtitle: () => subtitleOf(item),
                    prepare: (String uid, VideoBookRow? existing) =>
                        draftFor(item, uid),
                  ),
              ],
              sourceId: sourceId,
              claim: VideoSourceClaim.newRowsOnly,
              onItem: report,
            );
      final List<String> createdPaths = <String>[];
      final List<String> createdUids = <String>[];
      final List<String> failedPaths = <String>[];
      // 本轮扫到、库里已有的行：扫描结束后复查它们的指纹（原地换了文件就重算）。
      final Set<String> seenUids = <String>{};
      Object? firstError;
      for (final VideoAdmissionOutcome outcome in outcomes) {
        switch (outcome) {
          case VideoAdmissionFailed(
            :final Object error,
            :final StackTrace stackTrace,
          ):
            failedPaths.add(outcome.requestedPath);
            firstError ??= error;
            _log(
              'SourceLibraryScanner video import failed for '
              '${outcome.requestedPath}: $error\n$stackTrace',
            );
          case VideoAdmitted(
            kind: VideoAdmissionKind.created,
            :final String bookUid,
          ):
            createdPaths.add(outcome.requestedPath);
            createdUids.add(bookUid);
          case VideoAdmitted(
            kind: VideoAdmissionKind.reused,
            :final String bookUid,
          ):
            seenUids.add(bookUid);
          case VideoAdmitted():
            break;
        }
      }
      if (!streamInPlace) {
        // 补算：本轮扫到的已有行复查（原地换了文件就重算），库里其余还没有指纹的
        // 本地行（升级前入库的、手动导入的）趁这次补上——指纹要在文件搬走之前算好。
        // 只是增强证据，失败不影响本轮入库结果。
        try {
          await backfillVideoContentFingerprints(
            _db,
            recheckUids: seenUids,
            fingerprintOf: intake.contentProbe.sampled,
          );
        } catch (e, stack) {
          // BUG-5387：库要关（换库）了，整次扫描停下，不当成单个文件失败接着扫。
          if (e is DatabaseWorkCancelledException) rethrow;
          _log(
            'SourceLibraryScanner video fingerprint backfill failed: '
            '$e\n$stack',
          );
        }
        // 采样指纹只能排除、不能认定搬家：趁文件还在原处，后台逐个升级成整文件哈希。
        (_requestVideoContentFullHashOverride ??
            _videoRepo.requestContentFullHashUpgrade)();
      }
      return (
        createdPaths: createdPaths,
        createdUids: createdUids,
        failedPaths: failedPaths,
        firstError: firstError,
      );
    } finally {
      final Directory? tmp = subtitleTmp;
      if (tmp != null) {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// 扫描计划里的视频 [path] 参不参加归组：作品模式下预告 / 花絮这类特典不参加。
  static bool _joinsVideoGrouping(String path, String groupingMode) =>
      groupingMode == 'folder' || classifyLocalVideoExtra(path) == null;

  /// 每份清单独立准入。与散装视频一样，单份清单的读取或导入失败只计入部分失败，
  /// 不能让后续清单、已收集的 HLS 或光盘停止导入。空清单保留原合集，不计失败。
  Future<({int imported, List<String> failedPaths, Object? firstError})>
  _importPlaylists(
    ScanPlan plan,
    int sourceId,
    SourceFileSystem fs, {
    required Set<String> audioOnlyPlaylists,
    required bool restoreDissolvedGroups,
    required Set<String> dismissedPaths,
  }) async {
    final List<String> failedPaths = <String>[];
    Object? firstError;
    if (plan.playlists.isEmpty) {
      return (imported: 0, failedPaths: failedPaths, firstError: null);
    }

    // 统一合集：拆集后无单条 playlist 行 → 用「同名 playlist 合集是否已存在」区分
    // 首次导入 vs 重扫。合集名 = m3u8 basename（**不随 manifest 内集路径编辑而变** →
    // 编辑集路径重扫仍幂等，不产生 X (2) 重复，TODO-1237 ②）。首导（不存在）走
    // admitSplitPlaylist；已存在走 reconcileSplitPlaylist 把成员对齐到当前清单
    // （BUG-830：磁盘上编辑 m3u8 增删某集后合集成员永不更新）。故必须逐个解析清单
    // （不再「同名即整体跳过」），per-playlist 多读一个小文本清单的开销可接受。
    final Map<String, int> existingPlaylistIds = <String, int>{
      for (final MediaCollectionRow c in await _db.getAllMediaCollections())
        if (c.collectionType == 'playlist') c.name: c.id,
    };

    // Temp dir only used by non-local transports (copyToLocal downloads here);
    // for local transport copyToLocal returns the original path unchanged.
    Directory? playlistTmp;
    final List<ScanVideoItem> hlsStreams = <ScanVideoItem>[];
    try {
      int count = 0;
      for (final ScanPlaylistItem item in plan.playlists) {
        _host.activity.reportImportItem(sourceId, item.playlistPath);
        try {
          // 合集名走解码 basename：网络清单的 href 是百分号编码的。
          final String collectionName = p.basenameWithoutExtension(
            sourceEntryBasename(item.playlistPath),
          );

          playlistTmp ??= createScratchTempSync('m1c_scan_pls_');
          final String localM3u8 = await fs.copyToLocal(
            item.playlistPath,
            playlistTmp.path,
          );
          final String content = await readTextWithEncoding(File(localM3u8));
          // baseDir is the ORIGINAL m3u8 path's directory (source namespace):
          // locally the real on-disk dir, matching manual / drag-drop import when
          // resolving relative episode paths; remotely the manifest's URL dir
          // (resolveM3uEntryPath 对 URL 基底按 URL 语义 join，条目解析成可播的
          // 远端流 URL，逐集入库后与直扫视频同一条 stream 播放链)。
          final String baseDir = fs.isLocal
              ? p.dirname(item.playlistPath)
              : _remoteParentDir(item.playlistPath);
          // HLS 媒体 / master 播放列表是**一条流**，不是分集清单：按行拆会把 `.ts`
          // 分片（或码率档）当成一集一集入库。整份清单按单个视频入库，交给播放内核。
          if (isHlsStreamPlaylist(content)) {
            hlsStreams.add(ScanVideoItem(videoPath: item.playlistPath));
            continue;
          }
          final ScannedPlaylist playlist = await scanPlaylistEntries(
            // 清单列的集也落在来源文件夹里时，用户移除过的那几集不借着清单回来。
            <PlaylistEntry>[
              for (final PlaylistEntry entry in parseM3u8(
                content: content,
                baseDir: baseDir,
              ))
                if (!dismissedPaths.contains(normalizeVideoPath(entry.path)))
                  entry,
            ],
            local: fs.isLocal,
          );
          if (playlist.audioOnly) audioOnlyPlaylists.add(item.playlistPath);
          final List<PlaylistEntry> entries = playlist.entries;
          // 空 / 不可解析清单：跳过（不当成「清单变空 → 清光成员」，避免读盘瞬时失败
          // 误删已存在合集，保守降级）。
          if (entries.isEmpty) continue;

          final int? existingId = existingPlaylistIds[collectionName];
          if (existingId != null) {
            // 已存在同名 playlist 合集：以当前清单为准对齐成员（增删差异），不重导、
            // 不计入「新增合集数」；封面首导时已抽，无需重抽。
            await VideoLibraryIntake(_db).reconcileSplitPlaylist(
              collectionId: existingId,
              entries: entries,
              offlinePaths: playlist.offlinePaths,
              sourceId: sourceId,
            );
            continue;
          }

          // BUG-1739：用户删过同名 playlist 合集 → 重扫不复活（admitSplitPlaylist
          // 的 createMediaCollection 会清墓碑，把删除静默撤销）。清单文件还在扫描
          // 根里不代表用户想要回这个合集；显式重导（导入对话框）不走本路径。
          if (!restoreDissolvedGroups &&
              await _db.hasCollectionDeletionTombstone(
                collectionName,
                'playlist',
              )) {
            continue;
          }

          final SplitPlaylistImportResult result = await VideoLibraryIntake(_db)
              .admitSplitPlaylist(
                collectionName: collectionName,
                entries: entries,
                sourceId: sourceId,
                reuseExistingPaths: true,
              );
          // 记入 map：同一次扫描里遇到第二个同名清单时走 reconcile，不再重导致重复。
          existingPlaylistIds[collectionName] = result.collectionId;

          // BUG-1351：扫描首导的新 playlist 合集也是用户入库（用户把新清单放进扫描根
          // 再扫描——对常用 m3u8 清单库的用户这就是主导入路径），整本记 1 条 added
          // 活动事件（title=合集名、mediaKey=首集 uid，与对话框 / 拖拽导入同粒度）。
          // 重扫走上面的 reconcile 分支天然不 emit；散装单视频扫描仍保持静默（首扫可
          // 达数百文件，逐条 emit 才是刷屏）。best-effort：方法内自捕获异常，只 log
          // 不影响导入。
          await _videoRepo.recordVideoImportActivity(
            bookUid: result.episodeUids.first,
            title: collectionName,
          );

          // BUG-2569：清单封面同样不在扫描里抽。`extractPlaylistCover` 会**逐集重试**
          // 直到抽出一帧，每集最坏 30s，一个坏清单就能把整次扫描拖到分钟级；拆出来的
          // 各集都是带真实路径的本地行，入库后增强队列的封面作业会逐个补上（那条产线
          // 本来就是为「拆集导入只有首集有封面」写的，见 `VideoCoverEnrichment`）。
          count++;
        } on DatabaseWorkCancelledException {
          rethrow;
        } on Exception catch (error, stack) {
          failedPaths.add(item.playlistPath);
          firstError ??= error;
          _log(
            'SourceLibraryScanner playlist import failed for '
            '${item.playlistPath}: $error\n$stack',
          );
        }
      }
      if (hlsStreams.isNotEmpty) {
        // 与散装视频同一条入库路径（重扫按路径去重、网络来源原地流播）。
        final ({
          List<String> createdPaths,
          List<String> createdUids,
          List<String> failedPaths,
          Object? firstError,
        })
        imported = await _importVideos(
          ScanPlan(videos: hlsStreams),
          sourceId,
          fs,
        );
        count += imported.createdPaths.length;
        failedPaths.addAll(imported.failedPaths);
        firstError ??= imported.firstError;
      }
      return (
        imported: count,
        failedPaths: failedPaths,
        firstError: firstError,
      );
    } finally {
      if (playlistTmp != null) {
        try {
          playlistTmp.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// 把扫描根里认出的蓝光盘导入成合集（实现见引擎 [DiscLibraryImporter]，下载
  /// 流水线入库原盘走同一份，BUG-4245）。形状与 m3u8 清单同构：一张盘 = 一个
  /// `playlist` 合集，一条标题 = 一行 `VideoBooks`（`videoPath` 是它自己的 `.mpls`）。
  /// 合集就绪后补盘面图（宿主的 [LibraryScanHost.applyDiscArtwork]）。
  Future<int> _importBlurayDiscs(
    ScanPlan plan,
    int sourceId, {
    required bool restoreDissolvedGroups,
    required Set<String> dismissedPaths,
  }) async {
    if (plan.blurayDiscs.isEmpty) return 0;
    final DiscLibraryImportReport report = await DiscLibraryImporter(_db)
        .importBlurayDiscs(
          <String>[
            for (final ScanBlurayDiscItem item in plan.blurayDiscs)
              item.discRootPath,
          ],
          sourceId: sourceId,
          restoreDissolvedGroups: restoreDissolvedGroups,
          dismissedPaths: dismissedPaths,
          onCollectionReady: _host.applyDiscArtwork,
        );
    return report.imported;
  }

  /// 把扫描根里认出的 DVD（文件夹或 `.iso` 镜像）导入成合集，与 [_importBlurayDiscs]
  /// 同构（实现见引擎 [DiscLibraryImporter.importDvdDiscs]）。多张盘按
  /// [compareDvdDiscOrder] 排序后入库；IFO 损坏的盘记进返回的 `failed`，不中断其它盘；
  /// BD 镜像暂不入库（原因见引擎侧注释）。
  Future<({int imported, List<String> failed})> _importDvdDiscs(
    ScanPlan plan,
    int sourceId, {
    required bool restoreDissolvedGroups,
    required Set<String> dismissedPaths,
  }) async {
    if (plan.dvdDiscs.isEmpty) {
      return (imported: 0, failed: const <String>[]);
    }
    final DiscLibraryImportReport report = await DiscLibraryImporter(_db)
        .importDvdDiscs(
          <String>[
            for (final ScanDvdDiscItem item in plan.dvdDiscs) item.discRootPath,
          ],
          sourceId: sourceId,
          restoreDissolvedGroups: restoreDissolvedGroups,
          dismissedPaths: dismissedPaths,
        );
    return (imported: report.imported, failed: report.failed);
  }
}

/// [a] 与 [b] 两份 `chaptersJson` 的章节 href 序列是否逐个相同（字数等别的字段不比）。
/// 解析不了的一律算不同。
@visibleForTesting
bool sameChapterHrefs(String a, String b) {
  List<String>? hrefs(String json) {
    try {
      final Object? decoded = jsonDecode(json);
      if (decoded is! List) return null;
      return <String>[
        for (final Object? e in decoded)
          if (e is Map) '${e['href']}',
      ];
    } catch (_) {
      return null;
    }
  }

  final List<String>? x = hrefs(a);
  final List<String>? y = hrefs(b);
  if (x == null || y == null) return false;
  return _listEquals(x, y);
}

/// 有声书持久目录里的副本 [persisted] 是不是来源文件 [source] 当初复制进来的那份：
/// 按文件名主干比（大小写不敏感）。持久化可能改名——撞名时追加 ` _<n>`
/// （`AudiobookStorage._freeDestIn`，分碟布局 `CD1/01.mp3` 与 `CD2/01.mp3`），转码改扩展名
/// ——所以去掉这个后缀、不比扩展名。
@visibleForTesting
bool audiobookPersistedNameMatches(String persisted, String source) {
  final String stored = p.basenameWithoutExtension(persisted).toLowerCase();
  final String original = p.basenameWithoutExtension(source).toLowerCase();
  return stored == original ||
      stored.replaceFirst(RegExp(r' _\d+$'), '') == original;
}

/// 来源扫描导入书（EPUB / PDF）用的重复策略：撞名就跳过，且**不让导入器就地恢复**
/// ——撞上的行能不能拿这份原件重建由扫描自己按归属判（`_BookSourceIdentity.canRebuild`，
/// 在判重复的 catch 里走 `_repairBookContent`），同一来源两份同名文件不会互相覆写。
const DuplicatePolicy _scanBookDuplicatePolicy = DuplicatePolicy.skip(
  restoreMissing: false,
);

/// 受管内容丢了的书 [row] 的书目录不在当前书库根下（旧数据根、没 rebase 的路径）时
/// 不重建：往那里写只会把书散落到库外，抛出交给逐本 / 逐卷失败记账提示出来。
Future<void> _throwIfOutsideLibrary(EpubBookRow row) async {
  if (await bookDirWithinLibrary(
    rootRegistry.localPathOrEmpty(row.extractDir),
  )) {
    return;
  }
  final String base = await EpubStorage.baseDirectory();
  throw SourceContentMissingException(
    'content of "${row.title}" is missing and its book folder '
    '(${rootRegistry.tryResolveNullable(row.extractDir)}) is outside the '
    'library folder ($base); '
    'not rebuilt',
  );
}

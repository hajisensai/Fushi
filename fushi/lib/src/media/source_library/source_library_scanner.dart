/// app 端的来源库扫描装配（架构重构 E1）：引擎扫描器（`fushi_engine/media/library_scan/
/// source_library_scanner.dart`，app 与无头服务端共用的唯一实现）绑上 app 宿主
/// [AppLibraryScanHost]——网络传输与凭据、iOS 书签访问、来源页进度、PDF 栅格化（pdfrx）、
/// 音乐库（Rust 胖核心）与游戏库、盘面图、入库后的 AI 增强调度、界面语言的提示文案。
/// 这里只做装配，不写扫描判据；纯判据（[ScanPlan]、[planScanFromFileList] 等）原样从引擎
/// 导出。
///
/// 宿主与扫描器放在同一个文件：宿主要把视频来源里的纯音频交给 [MusicAudioIntake]，而它
/// 又要经扫描器重扫音乐来源，拆成两个文件只会让 lib/ 最大 import 环多一个文件
/// （`test/build/import_cycle_guard_test.dart`）。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show BookAudiobookTranscribePort;
import 'package:fushi_engine/epub/book_title_conflict.dart'
    show DuplicatePolicy;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart'
    as engine;
import 'package:fushi_engine/media/manga/manga_archive_importer.dart'
    show MangaSevenZipExtractor;
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_music/fushi_music.dart'
    show MusicScanRootError, NativeLibraryUnavailableError;

import 'package:fushi/i18n/strings.g.dart' show t;
import 'package:fushi/src/media/collections/collection_ai_order.dart'
    show scheduleAutomaticCollectionAiOrder;
import 'package:fushi/src/media/collections/library_organize_runner.dart'
    show scheduleAutomaticLibraryOrganize;
import 'package:fushi/src/media/manga/import/manga_pdf_importer.dart';
import 'package:fushi/src/media/music/music_audio_intake.dart';
import 'package:fushi/src/media/music/music_library_scanner.dart';
import 'package:fushi/src/media/source_library/game_source_scanner.dart';
import 'package:fushi/src/media/source_library/sftp_stream_source.dart';
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi/src/media/source_library/source_folder_access.dart';
import 'package:fushi/src/media/source_library/source_library_credential_store.dart';
import 'package:fushi/src/media/source_library/source_library_transports.dart';
import 'package:fushi/src/media/source_library/source_scan_activity.dart'
    show sourceScanActivity;
import 'package:fushi/src/media/source_library/source_scan_temp.dart';
import 'package:fushi/src/media/video/bluray_disc_collection_artwork.dart';
import 'package:fushi/src/pdf/pdf_importer.dart';

export 'package:fushi_engine/media/library_scan/source_library_scanner.dart'
    hide SourceLibraryScanner;
export 'package:fushi/src/media/source_library/source_library_transports.dart'
    show kStreamableVideoSourceTransports;

/// app 的首选字幕语言（语言标签；空串 = 未知）：来源扫描给视频 / 有声书挑外挂字幕按它
/// 排序（[LibraryScanHost.preferredSubtitleLanguage]）。AppModel 启动时接上偏好（字幕工作台
/// 默认语言 > 默认内容语言），与 `onMusicSourceScanned` 同一形态。
String Function()? appScanSubtitleLanguagePreference;

/// 绑了 app 宿主的扫描器。[folderAccess] / [musicAudioIntake] 供测试注入替身。
class SourceLibraryScanner extends engine.SourceLibraryScanner {
  SourceLibraryScanner(
    FushiDatabase db, {
    required BookAudiobookTranscribePort? transcribeAudiobook,
    MangaSevenZipExtractor? mangaSevenZipExtractor,
    SourceFolderAccess? folderAccess,
    MusicAudioIntake? musicAudioIntake,
    void Function()? requestVideoContentFullHash,
  }) : super(
         db,
         host: AppLibraryScanHost(
           db,
           folderAccess: folderAccess,
           musicAudioIntake: musicAudioIntake,
         ),
         transcribeAudiobook: transcribeAudiobook,
         mangaSevenZipExtractor: mangaSevenZipExtractor,
         requestVideoContentFullHash: requestVideoContentFullHash,
       );

  /// 纯构造：把 transport + 连接参数 + 凭据组装成 [SourceFileSystem]（无 I/O）。
  /// 扫描（[AppSourceTransport]）与 SFTP 视频的播放期解析器共用 [buildSourceFileSystem]
  /// 这一处，测试借它断言路由正确。
  static SourceFileSystem buildNetworkFileSystem({
    required String transport,
    required Map<String, Object?> config,
    String? password,
    String? privateKey,
  }) => buildSourceFileSystem(
    transport: transport,
    config: config,
    password: password,
    privateKey: privateKey,
  );
}

/// app 宿主。[folderAccess] / [musicAudioIntake] 供测试注入替身。
class AppLibraryScanHost implements LibraryScanHost {
  AppLibraryScanHost(
    this._db, {
    SourceFolderAccess? folderAccess,
    MusicAudioIntake? musicAudioIntake,
  }) : _folderAccess = folderAccess ?? SourceFolderAccess.instance,
       _musicIntakeOverride = musicAudioIntake;

  final FushiDatabase _db;

  /// iOS 本地来源的安全作用域访问（BUG-3697）。
  final SourceFolderAccess _folderAccess;
  final MusicAudioIntake? _musicIntakeOverride;

  @override
  LibraryHost get host => LibraryHost.app;

  @override
  SourceScanActivityPort get activity => sourceScanActivity;

  @override
  late final SourceTransportPort transport = AppSourceTransport(_db);

  @override
  @writesSyncKernelTable
  Future<void> beforeScan() =>
      sweepSourceScanLeftoversOnce(_db, releaseAccess: _folderAccess.release);

  @override
  Future<String?> ensureSourceAccess(SourceLibraryRow source) =>
      _folderAccess.ensureSourceAccess(_db, source);

  @override
  String blockedMessage(SourceScanBlock block) => switch (block) {
    SourceScanBlock.sourceRemoved => t.media_source_scan_blocked_source_removed,
    SourceScanBlock.videoScrapeMaintenance =>
      t.media_source_scan_blocked_scrape_cleanup,
  };

  @override
  DelegatedSourceScan? delegatedScanner(SourceLibraryKind kind) =>
      switch (kind) {
        SourceLibraryKind.music => _scanMusicSource,
        SourceLibraryKind.game => _scanGameSource,
        SourceLibraryKind.book ||
        SourceLibraryKind.video ||
        SourceLibraryKind.manga ||
        SourceLibraryKind.audiobook => null,
      };

  @override
  PdfImportPort get pdf => const _AppPdfImport();

  @override
  late final PureAudioHandoffPort pureAudio = _AppPureAudioHandoff(
    _musicIntakeOverride ?? MusicAudioIntake(_db),
  );

  @override
  @writesSyncKernelTable
  Future<void> Function(int collectionId, String discRootPath)
  get applyDiscArtwork =>
      (int collectionId, String discRootPath) =>
          applyBlurayDiscCollectionArtwork(_db, collectionId, discRootPath);

  @override
  @writesSyncKernelTable
  void onVideoGrouped(List<int> collectionIds) {
    // 归组按季 → 集排完后，没有集号的 SP / OVA / 特别篇交 AI 定位（只在指派了提供商、
    // 用户没手动排过时才发请求）；后台跑，不阻塞扫描。
    scheduleAutomaticCollectionAiOrder(db: _db, collectionIds: collectionIds);
    // 规则归不了组的新视频：开了「导入后自动 AI 整理」时去抖后交 AI（spec
    // 2026-10-20 §10.2，门在 runner 里），不阻塞扫描。
    scheduleAutomaticLibraryOrganize(CollectionShelfDomain.video);
  }

  /// app 偏好的首选字幕语言（[appScanSubtitleLanguagePreference]，AppModel 启动时接上）；
  /// 没接上（测试 / 启动早期）= 未知。
  @override
  String get preferredSubtitleLanguage =>
      appScanSubtitleLanguagePreference?.call() ?? '';

  /// app 的来源扫描从一开始就写 `sourceId`：无来源的同名行是手动导入的书。
  @override
  bool get claimsUnsourcedRows => false;

  /// 对不对账只由种类登记的缺失策略（[SourceLibraryKind.missingPolicyOn]）决定；app 没有
  /// `--no-prune` 这类运行时开关，护栏取默认。
  @override
  SourceMissingPrune get prune => const SourceMissingPrune();

  /// 音乐来源（Rust 胖核心 `fushi_music`）：本地走 `scanSource`，网络来源走与视频同一个
  /// 可流播命名空间（SFTP 换进 `sftp://` 稳定地址，播放期经回环中继起播）。FTP 读不了
  /// 区间，如实报错。原生库缺失是部署缺陷，照常抛出不吞。
  Future<DelegatedScanOutcome> _scanMusicSource(
    SourceLibraryRow source,
    SourceFileSystem? fs,
  ) async {
    if (source.transport == 'local') {
      try {
        final MusicScanSummary summary = await MusicLibraryScanner(_db)
            .scanSource(
              sourceId: source.id,
              rootPath: source.rootPath,
              recursive: source.recursive,
            );
        // 缺 ReplayGain 标签的新曲目交给后台响度扫描（不阻塞来源扫描收尾）。
        onMusicSourceScanned?.call();
        return DelegatedScanOutcome(
          imported: summary.trackCount,
          error: summary.errorSummary,
        );
      } on MusicScanRootError catch (e) {
        return DelegatedScanOutcome(imported: 0, error: e.toString());
      }
    }
    if (!SourceLibraryKind.music.allowsTransport(source.transport)) {
      return DelegatedScanOutcome(
        imported: 0,
        error: 'Network music sources support SFTP/WebDAV/AList only',
      );
    }
    final OpenedSourceFileSystem opened = fs != null
        ? transport.adopt(source, fs, streamNamespace: true)
        : await transport.open(
            source,
            streamNamespace: true,
            onDirectoryListed: (String dirPath, int filesSoFar) =>
                activity.reportListing(source.id, dirPath, filesSoFar),
          );
    try {
      final SourceFileSystem files = opened.files;
      if (files is! SourceByteReader) {
        throw StateError(
          '${files.runtimeType} cannot read byte ranges for music tags',
        );
      }
      final MusicScanSummary summary = await MusicLibraryScanner(_db)
          .scanRemoteSource(
            sourceId: source.id,
            rootPath: opened.scanRoot,
            entries: await files.listFiles(
              source.rootPath,
              recursive: source.recursive,
            ),
            bytes: files as SourceByteReader,
          );
      return DelegatedScanOutcome(
        imported: summary.trackCount,
        error: summary.errorSummary,
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      // BUG-5387：库要关（换库）了，整次扫描停下，不当成单个文件失败接着扫。
      if (e is DatabaseWorkCancelledException) rethrow;
      // 列目录 / 取字节失败（断网、认证）：整次扫描没跑完，记进来源行，不软删曲目。
      engineLog.logDiagnostic(
        'SourceLibraryScanner',
        'remote music scan failed for source ${source.id} '
            '(${source.rootPath}): $e\n$stack',
      );
      return DelegatedScanOutcome(imported: 0, error: e.toString());
    } finally {
      await opened.close();
    }
  }

  /// 游戏来源（反馈 9Rm_8JEkGM）：不走通用文件清单 + ScanPlan——游戏按「目录」认
  /// （第一层直接含 exe 的目录一条），遍历在找到游戏目录处就停；识别与增量规则见
  /// `game_source_scanner.dart`。只收本地来源（exe 要在本机拉起），网络来源如实报错。
  /// 返回的新增数与其它来源同义：本轮**新增**的条目数（累计数由来源页另查）。
  ///
  /// 游戏库仓储重载缓存 + 新游戏后台补封面（[onGameSourceScanned]）在引擎把扫描结果写回
  /// 来源行**之后**触发（[DelegatedScanOutcome.afterCommit]），网络来源 / 列目录失败也触发
  /// （没有新增也要重载：认领只改索引，但扫描期间别处可能改过库）。
  Future<DelegatedScanOutcome> _scanGameSource(
    SourceLibraryRow source,
    SourceFileSystem? _,
  ) async {
    List<String> created = const <String>[];
    void adopt() => onGameSourceScanned?.call(created);
    if (!SourceLibraryKind.game.allowsTransport(source.transport)) {
      return DelegatedScanOutcome(
        imported: 0,
        error: 'Game sources support local folders only',
        afterCommit: adopt,
      );
    }
    try {
      final GameSourceScanResult result = await scanGameSource(
        db: _db,
        sourceId: source.id,
        rootPath: source.rootPath,
        recursive: source.recursive,
      );
      created = result.createdGameIds;
      return DelegatedScanOutcome(
        imported: created.length,
        discovered: result.discoveredDirectories,
        afterCommit: adopt,
      );
    } on FileSystemException catch (e, stack) {
      // 根不存在 / 列不出：整次扫描没跑，记进来源行（与其它来源同口径）。
      engineLog.logDiagnostic(
        'SourceLibraryScanner',
        'game scan failed for source ${source.id} (${source.rootPath}): '
            '$e\n$stack',
      );
      return DelegatedScanOutcome(
        imported: 0,
        error: e.toString(),
        afterCommit: adopt,
      );
    }
  }
}

/// app 的来源传输：本地 / SFTP / FTP / WebDAV / AList（凭据取自
/// [SourceLibraryCredentialStore]）；可流播命名空间里 SFTP 条目换成 `sftp://` 稳定地址
/// （[SftpUrlNamespaceFileSystem]），WebDAV / AList 条目本身就是 http(s) 地址。
class AppSourceTransport implements SourceTransportPort {
  AppSourceTransport(this._db);

  final FushiDatabase _db;

  @override
  Future<OpenedSourceFileSystem> open(
    SourceLibraryRow source, {
    required bool streamNamespace,
    void Function(String dirPath, Object error)? onUnreadableDirectory,
    SourceListingProgressCallback? onDirectoryListed,
  }) async {
    if (source.transport == 'local') {
      return (
        files: LocalSourceFileSystem(
          onUnreadableDirectory: onUnreadableDirectory,
          onDirectoryListed: onDirectoryListed,
        ),
        scanRoot: source.rootPath,
        close: _noClose,
      );
    }
    final SourceLibrarySecret secret = await SourceLibraryCredentialStore(
      _db,
    ).readSecret(source.id);
    final SourceFileSystem transportFs = buildSourceFileSystem(
      transport: source.transport,
      config: decodeSourceConfig(source.configJson),
      password: secret.password,
      privateKey: secret.privateKey,
      onDirectoryListed: onDirectoryListed,
    );
    final OpenedSourceFileSystem ns = adopt(
      source,
      transportFs,
      streamNamespace: streamNamespace,
    );
    return (
      files: ns.files,
      scanRoot: ns.scanRoot,
      close: () async {
        if (transportFs is NetworkSourceFileSystem) await transportFs.close();
      },
    );
  }

  @override
  OpenedSourceFileSystem adopt(
    SourceLibraryRow source,
    SourceFileSystem fs, {
    required bool streamNamespace,
  }) {
    if (!streamNamespace || fs.isLocal || source.transport != 'sftp') {
      return (files: fs, scanRoot: source.rootPath, close: _noClose);
    }
    final String urlRoot = sftpSourceUrlRootForConfig(
      decodeSourceConfig(source.configJson),
    );
    final SourceFileSystem files = SftpUrlNamespaceFileSystem(
      fs,
      urlRoot: urlRoot,
    );
    return (
      files: files,
      scanRoot: sftpSourceUrlOf(source.rootPath, urlRoot),
      close: _noClose,
    );
  }

  static Future<void> _noClose() async {}
}

/// PDF 书 / 漫画卷：pdfrx 栅格化（[PdfImporter] / [importMangaFromPdf]）。
class _AppPdfImport implements PdfImportPort {
  const _AppPdfImport();

  @override
  @writesSyncKernelTable
  Future<String> importBook({
    required FushiDatabase db,
    required String filePath,
    required String fileName,
    required String title,
    required int sourceId,
    required DuplicatePolicy policy,
  }) => PdfImporter.importFromPath(
    db: db,
    filePath: filePath,
    fileName: fileName,
    title: title,
    sourceId: sourceId,
    policy: policy,
  );

  @override
  Future<({int pageCount, String? coverRel})> rebuildBookDirInPlace({
    required String filePath,
    required String extractDir,
  }) => PdfImporter.rebuildBookDirInPlace(
    filePath: filePath,
    extractDir: extractDir,
  );

  @override
  @writesSyncKernelTable
  Future<String> importManga({
    required FushiDatabase db,
    required String pdfPath,
    required String fileName,
    required String title,
    required int sourceId,
    required DuplicatePolicy policy,
  }) => importMangaFromPdf(
    db: db,
    pdfPath: pdfPath,
    fileName: fileName,
    title: title,
    sourceId: sourceId,
    policy: policy,
  );
}

/// 视频来源里的纯音频交给音乐库（反馈 QAondMh4M5，[MusicAudioIntake]）。
class _AppPureAudioHandoff implements PureAudioHandoffPort {
  const _AppPureAudioHandoff(this._intake);

  final MusicAudioIntake _intake;

  @override
  @writesSyncKernelTable
  Future<List<String>> adoptLocal({
    required SourceLibraryRow owner,
    required bool reconcile,
    required bool oneShot,
    required List<String> audioPaths,
    required List<String> videoMediaDirs,
    required List<String> videoFilePaths,
  }) async => (await _intake.adoptVideoSourceAudio(
    owner: owner,
    reconcile: reconcile,
    oneShot: oneShot,
    audioPaths: audioPaths,
    videoMediaDirs: videoMediaDirs,
    videoFilePaths: videoFilePaths,
  )).errors;

  @override
  @writesSyncKernelTable
  Future<List<String>> adoptRemote({
    required SourceLibraryRow videoSource,
    required String scanRoot,
    required List<String> audioPaths,
    required List<String> videoMediaDirs,
    required List<String> videoFilePaths,
  }) async => (await _intake.adoptRemoteVideoSourceAudio(
    videoSource: videoSource,
    scanRoot: scanRoot,
    audioPaths: audioPaths,
    videoMediaDirs: videoMediaDirs,
    videoFilePaths: videoFilePaths,
  )).errors;
}

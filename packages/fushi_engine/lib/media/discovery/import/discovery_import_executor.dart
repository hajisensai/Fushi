/// 发现页导入计划的执行层：把 [DiscoveryImportPlan] 落到各域导入器。
///
/// 域导入器以函数端口（[DiscoveryDomainImporters]）注入——执行层不 import
/// 任何域代码，测试用假导入器即可覆盖全部编排；生产装配见
/// `discovery_import_production.dart`。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show InvariantError;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/utils/archive/archive_volumes.dart';
import 'package:fushi_engine/media/discovery/import/discovery_archive_extractor.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';

/// 各域导入器端口。返回值约定：入库成功返回身份键（bookKey/exe 路径），
/// 因重复被跳过返回 null；失败抛异常。
class DiscoveryDomainImporters {
  const DiscoveryDomainImporters({
    required this.importEpub,
    required this.importText,
    required this.importPdf,
    required this.importAudiobook,
    required this.importSubtitleAudiobook,
    required this.transcribeAudiobook,
    required this.importMangaArchive,
    required this.importMangaPdf,
    required this.registerGameExes,
  });

  final Future<String?> Function(String filePath) importEpub;
  final Future<String?> Function(String filePath) importText;
  final Future<String?> Function(String filePath) importPdf;
  final Future<String?> Function(AlignAudiobookPlan plan) importAudiobook;

  /// 独立字幕书（字幕 + 音频、无正文）。
  final Future<String?> Function(SubtitleAudiobookPlan plan)
  importSubtitleAudiobook;

  /// 只有音频：交给宿主的转录后入库队列。排上队返回
  /// `DiscoveryImportOutcome(deferred: true)`；本宿主不自动转录时抛
  /// `DiscoveryImportBlockedException(audiobookMissingSubtitle)`。
  final Future<DiscoveryImportOutcome> Function(TranscribeAudiobookPlan plan)
  transcribeAudiobook;

  /// 漫画图包整包导入（cbz/cbr/cb7/rar/zip）。解包与 `.mokuro` sidecar 识别
  /// 都在域导入器内部完成，执行层只递一个路径进去。
  final Future<String?> Function(String archivePath) importMangaArchive;

  /// 一份 PDF 当漫画导入（用户下载时选的）。
  final Future<String?> Function(String filePath) importMangaPdf;

  /// 返回真正新登记的条目数（查重后可能为 0）。
  final Future<int> Function(List<String> exePaths) registerGameExes;
}

/// 一包多本里一本的结果：[outcome] 与 [error] 恰有一个非空。
typedef DiscoveryPackItemListener =
    void Function(
      String path,
      DiscoveryImportOutcome? outcome,
      Object? error,
      StackTrace? stack,
    );

/// 计划执行器：分类 → （需要时）解压 → 重分类 → 调域导入器。
class DiscoveryImportExecutor {
  DiscoveryImportExecutor({
    required DiscoveryDomainImporters importers,
    DiscoveryArchiveExtractor? extractor,
    required this.subtitleLangCode,
  }) : _importers = importers,
       _extractor = extractor ?? DiscoveryArchiveExtractor();

  final DiscoveryDomainImporters _importers;
  final DiscoveryArchiveExtractor _extractor;

  /// 有声书包里有几份字幕时优先的学习语言（宿主必须显式注入，通常是
  /// `kLearningLanguageCode`），见 [classifyDiscoveryDirectory]。
  final String subtitleLangCode;

  /// [DiscoveryDownloadQueue] 的 importer 端口（`DiscoveryDownloadImporter`）。
  Future<DiscoveryImportOutcome> importDownload(
    DiscoveryDownloadTask task,
    File file,
  ) => task.item.mangaOption == DiscoveryMangaOption.chosen
      ? _execute(classifyMangaDocument(file.path))
      : task.companionPaths.isEmpty
      ? importFile(task.item.kind, file, download: task.item)
      : importPaths(task.item.kind, <String>[
          file.path,
          ...task.companionPaths,
        ], download: task.item);

  /// torrent 整包入口：对一组已就位的绝对路径分类入库（下载管线的发现类任务
  /// 完成后调这里）。
  ///
  /// 目录树直接分类不出、但包里有压缩包时（gal 种子常见形态：文件夹里一个
  /// rar），取最大的压缩包解开并把解出的文件并入清单重新分类。
  ///
  /// 一包多本时逐本导入：有几本失败，其余照样入库，最后才抛出第一个失败（任务仍算
  /// 失败，重试时已入库的按重复跳过）。[onPackItem] 逐本收到结果；不是一包多本时不调。
  Future<DiscoveryImportOutcome> importPaths(
    DiscoveryMediaKind kind,
    List<String> filePaths, {
    DiscoveryPackItemListener? onPackItem,
    DiscoveryResourceItem? download,
  }) async {
    if (filePaths.length == 1) {
      return importFile(
        kind,
        File(filePaths.single),
        onPackItem: onPackItem,
        download: download,
      );
    }
    final Map<String, int> sizes = <String, int>{
      for (final String path in filePaths)
        if (File(path).existsSync()) path: File(path).lengthSync(),
    };
    DiscoveryImportPlan plan = classifyDiscoveryDirectory(
      kind,
      filePaths,
      fileSizes: sizes,
      subtitleLangCode: subtitleLangCode,
    );
    // 只有音频也算「还没凑齐」：包里的压缩包可能装着字幕/正文，先解开再判，
    // 免得白跑几个小时转录（这一档以前就是 UnsupportedPlan，走同一条解压路）。
    if (plan is UnsupportedPlan || plan is TranscribeAudiobookPlan) {
      final List<String> archives =
          <String>[
            for (final String path in filePaths)
              if (isDiscoveryArchivePath(path)) path,
          ]..sort((String a, String b) {
            // 同大小时按路径定二，不把「解哪个包」交给调用方清单的偶然顺序。
            final int bySize = (sizes[b] ?? 0).compareTo(sizes[a] ?? 0);
            return bySize != 0 ? bySize : a.compareTo(b);
          });
      if (archives.isNotEmpty) {
        final File archive = File(archives.first);
        final Directory extracted = await _extractor.extract(
          archive.path,
          intoDir:
              '${archive.parent.path}${Platform.pathSeparator}${_stemOf(archive.path)}',
        );
        final List<String> merged = List<String>.of(filePaths);
        for (final FileSystemEntity entity in listTreeSync(extracted.path)) {
          if (entity is File) {
            merged.add(entity.path);
            sizes[entity.path] = entity.lengthSync();
          }
        }
        plan = classifyDiscoveryDirectory(
          kind,
          merged,
          fileSizes: sizes,
          subtitleLangCode: subtitleLangCode,
        );
      }
    }
    return _execute(plan, onPackItem: onPackItem, download: download);
  }

  /// 单个文件 / 压缩包入库；包里有多本时与 [importPaths] 同一套逐本语义。
  Future<DiscoveryImportOutcome> importFile(
    DiscoveryMediaKind kind,
    File file, {
    DiscoveryPackItemListener? onPackItem,
    DiscoveryResourceItem? download,
  }) async {
    DiscoveryImportPlan plan = classifyDiscoveryFile(
      kind,
      file.path,
      subtitleLangCode: subtitleLangCode,
    );
    if (plan is ExtractArchivePlan) {
      final String stem = _stemOf(file.path);
      final Directory extracted = await _extractor.extract(
        plan.archivePath,
        intoDir: '${file.parent.path}${Platform.pathSeparator}$stem',
      );
      final List<String> paths = <String>[];
      final Map<String, int> sizes = <String, int>{};
      for (final FileSystemEntity entity in listTreeSync(extracted.path)) {
        if (entity is File) {
          paths.add(entity.path);
          sizes[entity.path] = entity.lengthSync();
        }
      }
      plan = classifyDiscoveryDirectory(
        kind,
        paths,
        fileSizes: sizes,
        subtitleLangCode: subtitleLangCode,
      );
    }
    return _execute(plan, onPackItem: onPackItem, download: download);
  }

  Future<DiscoveryImportOutcome> _execute(
    DiscoveryImportPlan plan, {
    DiscoveryPackItemListener? onPackItem,
    DiscoveryResourceItem? download,
  }) async {
    switch (plan) {
      case ImportEpubPlan():
        return _single(await _importers.importEpub(plan.filePath));
      case ConvertTextPlan():
        return _single(await _importers.importText(plan.filePath));
      case ImportPdfPlan():
        return _single(await _importers.importPdf(plan.filePath));
      case AlignAudiobookPlan():
        return _single(await _importers.importAudiobook(plan));
      case SubtitleAudiobookPlan():
        return _single(await _importers.importSubtitleAudiobook(plan));
      case TranscribeAudiobookPlan():
        return _importers.transcribeAudiobook(plan.withDownload(download));
      case ImportMangaArchivePlan():
        return _single(await _importers.importMangaArchive(plan.archivePath));
      case ImportMangaPdfPlan():
        return _single(await _importers.importMangaPdf(plan.filePath));
      case RegisterGameExesPlan():
        final int registered = await _importers.registerGameExes(plan.exePaths);
        return DiscoveryImportOutcome(
          importedCount: registered,
          summary: registered > 0 ? _fileName(plan.exePaths.first) : null,
        );
      case MultiPlan():
        int imported = 0;
        bool deferred = false;
        final List<String> keys = <String>[];
        final List<String> importedKeys = <String>[];
        (Object, StackTrace)? firstFailure;
        for (final DiscoveryImportPlan child in plan.children) {
          final DiscoveryImportOutcome outcome;
          try {
            outcome = await _execute(child);
          } on Exception catch (e, stack) {
            // 一本坏书不挡住同包其余的（重试也一样停在它这里）。程序错误 / 原生库缺失（Error）对每本
            // 都一样，仍当场上抛。
            onPackItem?.call(_packItemPath(child), null, e, stack);
            firstFailure ??= (e, stack);
            continue;
          }
          onPackItem?.call(_packItemPath(child), outcome, null, null);
          imported += outcome.importedCount;
          deferred = deferred || outcome.deferred;
          final String? summary = outcome.summary;
          if (summary != null) keys.add(summary);
          importedKeys.addAll(outcome.importedKeys);
        }
        if (firstFailure case (final Object e, final StackTrace stack)) {
          Error.throwWithStackTrace(e, stack);
        }
        return DiscoveryImportOutcome(
          importedCount: imported,
          summary: keys.isEmpty ? null : keys.join(' / '),
          deferred: deferred,
          importedKeys: List<String>.unmodifiable(importedKeys),
        );
      case UnsupportedPlan():
        throw DiscoveryImportBlockedException(plan.blocker);
      case ExtractArchivePlan():
        // 分类目录树不会再产出压缩包计划（嵌套压缩包 v1 不递归解）。
        throw InvariantError('nested archive plans are not executable');
    }
  }

  /// [MultiPlan] 里一本的文件路径（分类层只往里放书与漫画图包）。
  static String _packItemPath(DiscoveryImportPlan plan) => switch (plan) {
    ImportEpubPlan(:final String filePath) ||
    ConvertTextPlan(:final String filePath) ||
    ImportPdfPlan(:final String filePath) => filePath,
    ImportMangaArchivePlan(:final String archivePath) => archivePath,
    _ => throw InvariantError('unexpected plan in a pack: $plan'),
  };

  static DiscoveryImportOutcome _single(String? key) => DiscoveryImportOutcome(
    importedCount: key == null ? 0 : 1,
    summary: key,
    importedKeys: key == null ? const <String>[] : <String>[key],
  );

  static String _stemOf(String path) {
    // 分卷第一卷 `book.7z.001` 的解压目录叫 `book`，不叫 `book.7z`。
    final String base = _fileName(
      splitArchiveVolume(path)?.archivePath ?? path,
    );
    final int dot = base.lastIndexOf('.');
    return dot <= 0 ? base : base.substring(0, dot);
  }

  static String _fileName(String path) {
    final String normalized = path.replaceAll('\\', '/');
    return normalized.substring(normalized.lastIndexOf('/') + 1);
  }
}

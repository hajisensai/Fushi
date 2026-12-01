/// 离线漫画 OCR / 分镜命令：`ocr manga`、`ocr models`、`manga panels`、`manga panel-model`。
///
/// ```
/// fushi_server ocr manga <bookKey> [--pages 1-20,25] [--model manga_ocr] [--redo]
///                                  [--ai-refine [--ai-mode low_confidence|all]] [--json]
/// fushi_server ocr models [ls|pull|rm] [--model manga_ocr]          [--json]
/// fushi_server manga panels <image…> [--ltr]                         [--json]
/// fushi_server manga panel-model [status|pull]                       [--json]
/// ```
///
/// OCR 服务与运行中的 `serve` 同一套装配（`headless_host.dart`：每个本平台可用的本地
/// 模型一个 `MangaOcrServiceImpl`，ONNX 会话由 `installServerHostBindings` 装好的
/// FFI 工厂建）。结果落回书目录的 `manga.json`，形态与 app「对已入库漫画跑 OCR」一致：
/// - 整卷：`ocrFolder(<书目录>)` 的产物整份覆写 `manga.json`（同 app 向导
///   `_applyOcrToManagedBook`）；
/// - `--pages`：页级会话逐页识别进逐页缓存，再只把这些页的文字层并进现有
///   `manga.json`，其余页原样保留。
///
/// 进程内写 `manga.json` 是 tmp + rename 原子覆盖；**不与运行中的 serve 互斥**——
/// serve 开着时对同一本书跑离线 OCR，两边的写会互相覆盖（缺口盘点第 7 节的离线写锁
/// 还没有实现）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show DownloadableModelFile, ModelDownloadEvent, ModelFileDownloader;
import 'package:fushi_asr_onnx_ffi/asr_onnx_ffi.dart' show findUsableOrtRuntime;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/media/manga/manga_pdf_text_layer.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/media/manga/panel_detection.dart';
import 'package:fushi_engine/media/manga/panel_model_manifest.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_cache_store.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/manga_ocr_service_impl.dart';
import 'package:fushi_engine/ocr/manga_ocr_volume_runner.dart';
import 'package:fushi_engine/ocr/ocr_host_bindings.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_server/src/commands/cli_module.dart';
import 'package:fushi_server/src/commands/command_io.dart';
import 'package:fushi_server/src/native_libs.dart' show onnxRuntimeLibraryName;
import 'package:fushi_server/src/ocr_session_factory.dart'
    show serverOrtLibraryPath;
import 'package:fushi_server/src/server_language.dart';
import 'package:fushi_server/src/server_runtime.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/storage_area.dart';

String get kOcrUsage => tr(
  '''
ocr manga <bookKey> [--pages 1-20,25] [--model k] [--redo] [--ai-refine [--ai-mode low_confidence|all]]
                                                     对已入库漫画跑本地 OCR，结果写回书的 manga.json
ocr models [ls|pull|rm] [--model k]                   本地 OCR 模型（manga_ctc）
ocr screen <image…> [--mode text|page|both] [--repeat n] [--model k]
                                                     截屏识字测速：整帧当文字图 / 走漫画整页管线，打印耗时与识别行
manga panels <image…> [--ltr]                         分镜检测（默认日漫右→左阅读序）
manga panel-model [status|pull]                       分镜模型
（以上都支持 --json；--ai-refine 用配置文件 ai: 段的那一家提供商）''',
  '''
ocr manga <bookKey> [--pages 1-20,25] [--model k] [--redo] [--ai-refine [--ai-mode low_confidence|all]]
                                                     run local OCR on an imported manga, write results back to the book's manga.json
ocr models [ls|pull|rm] [--model k]                   local OCR models (manga_ctc)
ocr screen <image…> [--mode text|page|both] [--repeat n] [--model k]
                                                     screenshot OCR timing: whole frame as a text image / manga full-page pipeline; prints timings and recognized lines
manga panels <image…> [--ltr]                         panel detection (default: manga right-to-left reading order)
manga panel-model [status|pull]                       panel model
(All of the above support --json; --ai-refine uses the provider from the ai: section of the config file)''',
);

/// 页号选择（1 起、闭区间、逗号分隔：`1-20,25`）→ 0 起的升序去重页下标。
///
/// 语法错 / 越界抛 [FormatException]（调用方报 64）。
List<int> parsePageSelection(String spec, int pageCount) {
  final Set<int> picked = <int>{};
  for (final String raw in spec.split(',')) {
    final String part = raw.trim();
    if (part.isEmpty) continue;
    final List<String> bounds = part.split('-');
    if (bounds.length > 2) {
      throw FormatException(
        tr('页号范围写错了: "$part"', 'Invalid page range: "$part"'),
      );
    }
    final int? from = int.tryParse(bounds.first.trim());
    final int? to = bounds.length == 2
        ? int.tryParse(bounds.last.trim())
        : from;
    if (from == null || to == null) {
      throw FormatException(
        tr('页号范围写错了: "$part"', 'Invalid page range: "$part"'),
      );
    }
    if (from < 1 || to < from || to > pageCount) {
      throw FormatException(
        tr(
          '页号 "$part" 越界（本书 1-$pageCount 页）',
          'Page "$part" is out of range (this book has pages 1-$pageCount)',
        ),
      );
    }
    for (int page = from; page <= to; page++) {
      picked.add(page - 1);
    }
  }
  if (picked.isEmpty) {
    throw FormatException(tr('没有选中任何页: "$spec"', 'No pages selected: "$spec"'));
  }
  return picked.toList()..sort();
}

/// 本平台能跑的本地 OCR 模型（key → 服务），与 `HeadlessHost` 的 `ocrModelServices` 同口径。
/// 用户导入的自定义槽只在 app 里有导入入口，服务端不列。
Map<String, MangaOcrServiceImpl> serverOcrModelServices() =>
    <String, MangaOcrServiceImpl>{
      for (final MangaOcrLocalModel model in MangaOcrLocalModel.builtInValues)
        if (MangaOcrLocalModel.forPlatform(model.key) == model)
          model.key: MangaOcrServiceImpl(localModel: model),
    };

/// 本机有没有能用的 onnxruntime（判据与 FFI 会话工厂加载时逐字一致）；没有返回原因。
String? serverOrtProblem() {
  final String? override = serverOrtLibraryPath;
  final String? found = findUsableOrtRuntime(
    candidates: override == null ? null : <String>[override],
  );
  if (found != null) return null;
  return tr(
    'onnxruntime 动态库不可用：在配置里设 onnxruntime_library，或把 ${override ?? onnxRuntimeLibraryName()} '
        '放到可执行文件旁 / 系统库路径（ASR_ONNXRUNTIME_LIB 也认）',
    'The onnxruntime library is unavailable: set onnxruntime_library in the config, or put ${override ?? onnxRuntimeLibraryName()} '
        'next to the executable / on the system library path (ASR_ONNXRUNTIME_LIB is also honored)',
  );
}

String _modelName(String key) => switch (key) {
  'manga_ctc' => tr('漫画 CTC（快速）', 'Manga CTC (fast)'),
  _ => key,
};

/// 原子覆写 manga.json（tmp + rename 直接覆盖，不先删目标）。
///
/// 与 app 侧 `writeMangaJsonAtomically` 同口径：覆写前把旧文件里的 PDF 文字层块并进来，
/// 服务端整卷 OCR 不会冲掉由 PDF 转来的卷的文字层。
Future<void> _writeMangaJson(String path, MokuroPayload payload) async {
  MokuroPayload? existing;
  final File current = File(path);
  if (await current.exists()) {
    final String source = await current.readAsString();
    if (source.contains('"pdf_text_layer')) existing = parseMangaJson(source);
  }
  final MokuroPayload merged = preservePdfTextLayer(
    incoming: payload,
    existing: existing,
  );
  final File temporary = File(
    '$path.${pid}_${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  await temporary.writeAsString(
    jsonEncode(mangaPayloadToJson(merged)),
    flush: true,
  );
  await temporary.rename(path);
}

/// 把 [fresh] 里各页的文字层并进 [existing]（按归一 url 对页，其余页原样）。返回合并结果与
/// 实际并进的页数。
({MokuroPayload payload, int merged}) mergeMangaOcrPages(
  MokuroPayload existing,
  MokuroPayload fresh,
) {
  final Map<String, MokuroImage> byUrl = <String, MokuroImage>{
    for (final MokuroImage image in fresh.images)
      normalizeMangaUrl(image.url): image,
  };
  int merged = 0;
  final List<MokuroImage> images = <MokuroImage>[];
  for (final MokuroImage image in existing.images) {
    final MokuroImage? update = byUrl[normalizeMangaUrl(image.url)];
    if (update == null) {
      images.add(image);
      continue;
    }
    merged++;
    images.add(
      MokuroImage(url: image.url, size: update.size, blocks: update.blocks),
    );
  }
  return (
    payload: MokuroPayload(images: images, ocr: existing.ocr),
    merged: merged,
  );
}

class OcrCommands extends CliModule {
  const OcrCommands({CommandIo io = const CommandIo()}) : _io = io;

  final CommandIo _io;

  @override
  List<String> get commands => const <String>['ocr', 'manga'];

  @override
  void register(ArgParser parser) {
    final ArgParser ocr = parser.addCommand('ocr');
    addJsonFlag(ocr.addCommand('manga'))
      ..addOption(
        'pages',
        help: tr(
          '只识别这些页（1 起：1-20,25）；缺省整卷',
          'Only recognize these pages (1-based, e.g. 1-20,25); default is the whole volume',
        ),
      )
      ..addOption(
        'model',
        help: tr('本地模型 key（manga_ctc）', 'Local model key (manga_ctc)'),
        defaultsTo: kDefaultMangaOcrLocalModel.key,
      )
      ..addFlag(
        'redo',
        negatable: false,
        help: tr(
          '丢掉已有逐页缓存重新识别',
          'Discard the existing per-page cache and recognize again',
        ),
      )
      ..addFlag(
        'ai-refine',
        negatable: false,
        help: tr(
          '用配置文件 ai: 段的大模型重读块内文字',
          'Re-read text inside blocks with the LLM from the ai: section of the config file',
        ),
      )
      ..addOption(
        'ai-mode',
        allowed: <String>['low_confidence', 'all'],
        defaultsTo: 'low_confidence',
      );
    addJsonFlag(ocr.addCommand('models')).addOption(
      'model',
      help: tr(
        '模型 key（pull 缺省 manga_ctc；rm 必填）',
        'Model key (pull defaults to manga_ctc; required for rm)',
      ),
    );
    addJsonFlag(ocr.addCommand('screen'))
      ..addOption(
        'mode',
        allowed: <String>['text', 'page', 'both'],
        defaultsTo: 'both',
        help: tr(
          'text = 整帧当一块文字图（PP 行检测 + 逐行识别）；page = 漫画整页管线',
          'text = treat the whole frame as one text image (PP line detection + per-line recognition); page = manga full-page pipeline',
        ),
      )
      ..addOption(
        'repeat',
        defaultsTo: '3',
        help: tr(
          '每张图每种模式识别几次（首次含预热）',
          'How many times to recognize each image per mode (the first run includes warm-up)',
        ),
      )
      ..addOption(
        'model',
        help: tr('本地模型 key（manga_ctc）', 'Local model key (manga_ctc)'),
        defaultsTo: kDefaultMangaOcrLocalModel.key,
      );
    final ArgParser manga = parser.addCommand('manga');
    addJsonFlag(manga.addCommand('panels')).addFlag(
      'ltr',
      negatable: false,
      help: tr(
        '左→右阅读序（美漫 / 条漫）',
        'Left-to-right reading order (Western comics / webtoons)',
      ),
    );
    addJsonFlag(manga.addCommand('panel-model'));
  }

  @override
  String get usage => kOcrUsage;

  @override
  Future<int> run(String name, ArgResults command, CliContext ctx) async {
    final ArgResults? leaf = command.command;
    if (leaf == null) {
      return _io.usage(
        tr('缺少子命令', 'Missing subcommand'),
        name == 'ocr'
            ? 'ocr manga <bookKey> … | ocr models [ls|pull|rm]'
            : 'manga panels <image…> | manga panel-model',
      );
    }
    switch ('$name ${leaf.name}') {
      case 'ocr manga':
        return _ocrManga(leaf, ctx);
      case 'ocr models':
        return _models(leaf, ctx);
      case 'ocr screen':
        return _screen(leaf, ctx);
      case 'manga panels':
        return _panels(leaf, ctx);
      default:
        return _panelModel(leaf, ctx);
    }
  }

  // ── ocr models ──────────────────────────────────────────────────────

  Future<int> _models(ArgResults leaf, CliContext ctx) async {
    const String usageLine = 'ocr models [ls|pull|rm] [--model k] [--json]';
    final String action = leaf.rest.isEmpty ? 'ls' : leaf.rest.first;
    if (!const <String>{'ls', 'pull', 'rm'}.contains(action) ||
        leaf.rest.length > 1) {
      return _io.usage(
        tr(
          '未知动作 "${leaf.rest.join(' ')}"',
          'Unknown action "${leaf.rest.join(' ')}"',
        ),
        usageLine,
      );
    }
    final String? key = leaf['model'] as String?;
    if (action == 'rm' && key == null) {
      return _io.usage(
        tr(
          'rm 要用 --model 点名删哪个模型',
          'rm needs --model to name the model to delete',
        ),
        usageLine,
      );
    }
    final bool json = wantsJson(leaf);
    return ctx.withRuntime((ServerRuntime rt) async {
      final Map<String, MangaOcrServiceImpl> services =
          serverOcrModelServices();
      if (action == 'ls') return _modelsLs(services, json: json);
      final String target = key ?? kDefaultMangaOcrLocalModel.key;
      final MangaOcrServiceImpl? service = services[target];
      if (service == null) return _unknownModel(target, services);
      if (action == 'rm') {
        final int freed = await service.deleteModels();
        if (json) {
          _io.json(<String, Object?>{'model': target, 'freedBytes': freed});
        } else {
          _io.out.writeln(
            tr(
              '已删除 $target 模型，释放 $freed 字节',
              'Deleted the $target model, freed $freed bytes',
            ),
          );
        }
        return kExitOk;
      }
      String last = '';
      try {
        await for (final MangaOcrDownloadEvent e in service.downloadModels()) {
          final String line =
              '${e.fileName} ${e.receivedBytes}/${e.totalBytes}${e.done ? ' done' : ''}';
          if (line != last) _io.err.writeln(line);
          last = line;
        }
      } on Exception catch (e, stack) {
        rt.log.log('cli.ocr.models.pull($target)', e, stack);
        _io.err.writeln(
          tr('下载 $target 模型失败: $e', 'Failed to download the $target model: $e'),
        );
        return kExitUnavailable;
      }
      final MangaOcrModelStatus status = await service.modelStatus();
      if (json) {
        _io.json(<String, Object?>{
          'model': target,
          'ready': status.allReady,
          'diskBytes': status.diskBytes,
        });
      } else {
        _io.out.writeln(
          '$target: ${status.allReady ? tr('模型已就绪', 'model ready') : tr('下载结束但模型仍不齐', 'download finished but the model is still incomplete')}',
        );
      }
      return status.allReady ? kExitOk : kExitFailure;
    });
  }

  int _unknownModel(String key, Map<String, MangaOcrServiceImpl> services) {
    final bool known = MangaOcrLocalModel.builtInValues.any(
      (MangaOcrLocalModel m) => m.key == key,
    );
    if (!known) {
      return _io.usage(
        tr(
          '未知模型 "$key"（可用: ${services.keys.join(' / ')}）',
          'Unknown model "$key" (available: ${services.keys.join(' / ')})',
        ),
        'ocr … --model <key>',
      );
    }
    _io.err.writeln(
      tr(
        '模型 $key 不支持本平台（${Platform.operatingSystem}）；可用: ${services.keys.join(' / ')}',
        'Model $key is not supported on this platform (${Platform.operatingSystem}); available: ${services.keys.join(' / ')}',
      ),
    );
    return kExitUnavailable;
  }

  Future<int> _modelsLs(
    Map<String, MangaOcrServiceImpl> services, {
    required bool json,
  }) async {
    final String? ortProblem = serverOrtProblem();
    final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
    for (final MapEntry<String, MangaOcrServiceImpl> entry
        in services.entries) {
      final MangaOcrModelStatus status = await entry.value.modelStatus();
      rows.add(<String, Object?>{
        'key': entry.key,
        'name': _modelName(entry.key),
        'ready': status.allReady,
        'obtainedBytes': status.obtainedBytes,
        'diskBytes': status.diskBytes,
        'totalBytes': status.totalBytes,
      });
    }
    if (json) {
      _io.json(<String, Object?>{
        'runtimeAvailable': ortProblem == null,
        'runtimeProblem': ortProblem,
        'models': rows,
      });
      return kExitOk;
    }
    if (ortProblem != null) _io.out.writeln('! $ortProblem');
    for (final Map<String, Object?> row in rows) {
      final String prefix =
          '${'${row['key']}'.padRight(10)} ${row['ready'] == true ? 'ready  ' : 'missing'}';
      _io.out.writeln(
        tr(
          '$prefix ${row['obtainedBytes']}/${row['totalBytes']} bytes（磁盘 ${row['diskBytes']}）  ${row['name']}',
          '$prefix ${row['obtainedBytes']}/${row['totalBytes']} bytes (disk ${row['diskBytes']})  ${row['name']}',
        ),
      );
    }
    return kExitOk;
  }

  // ── ocr screen ──────────────────────────────────────────────────────

  /// 截屏识字测速（Steam Deck 游戏内识字的可行性测量）：每张截图按 [mode] 跑
  /// 「整帧文字图」和 / 或「漫画整页」两条现成管线各 `--repeat` 次，报会话建立耗时、
  /// 逐次耗时与识别出的行。整页模式每次前删掉该页的逐页缓存，保证每次都真跑推理。
  Future<int> _screen(ArgResults leaf, CliContext ctx) async {
    const String usageLine =
        'ocr screen <image…> [--mode text|page|both] [--repeat n] [--model k] [--json]';
    if (leaf.rest.isEmpty) {
      return _io.usage(
        tr('至少给一张截图', 'Give at least one screenshot'),
        usageLine,
      );
    }
    final int? repeat = int.tryParse(leaf['repeat'] as String);
    if (repeat == null || repeat < 1) {
      return _io.usage(
        tr('--repeat 要正整数', '--repeat must be a positive integer'),
        usageLine,
      );
    }
    final List<File> images = <File>[
      for (final String path in leaf.rest) File(path),
    ];
    for (final File image in images) {
      if (!image.existsSync()) {
        _io.err.writeln(
          tr('找不到截图: ${image.path}', 'Screenshot not found: ${image.path}'),
        );
        return kExitNoInput;
      }
    }
    final String mode = leaf['mode'] as String;
    final bool json = wantsJson(leaf);
    return ctx.withRuntime((ServerRuntime rt) async {
      final String key = leaf['model'] as String;
      final Map<String, MangaOcrServiceImpl> services =
          serverOcrModelServices();
      final MangaOcrServiceImpl? service = services[key];
      if (service == null) return _unknownModel(key, services);
      final String? ortProblem = serverOrtProblem();
      if (ortProblem != null) {
        _io.err.writeln(ortProblem);
        return kExitUnavailable;
      }
      if (!(await service.modelStatus()).canRun) {
        _io.err.writeln(
          tr(
            '$key 模型未下载：先跑 fushi_server ocr models pull --model $key',
            'The $key model is not downloaded: run fushi_server ocr models pull --model $key first',
          ),
        );
        return kExitUnavailable;
      }
      final List<Map<String, Object?>> reports = <Map<String, Object?>>[];
      try {
        if (mode != 'page') {
          reports.addAll(await _screenTextMode(service, images, repeat));
        }
        if (mode != 'text') {
          reports.addAll(await _screenPageMode(service, images, repeat));
        }
      } on Object catch (e, stack) {
        // 任务边界：OCR 管线 / ORT 的任何失败都如实报出并记日志，退出码 1。
        rt.log.log('cli.ocr.screen', e, stack);
        _io.err.writeln(tr('OCR 失败: $e', 'OCR failed: $e'));
        return kExitFailure;
      }
      if (json) {
        _io.json(<String, Object?>{'model': key, 'results': reports});
        return kExitOk;
      }
      for (final Map<String, Object?> report in reports) {
        _io.out.writeln(
          '[${report['mode']}] ${p.basename('${report['image']}')} '
          '${report['width']}x${report['height']}  '
          'session ${report['sessionMs']} ms  runs ${report['runsMs']} ms',
        );
        for (final Object? line in report['lines']! as List<Object?>) {
          _io.out.writeln('    $line');
        }
      }
      return kExitOk;
    });
  }

  /// 整帧当一块文字图：`textImagesOnly` 会话（不建漫画检测器）+ `recognizeTextImage`。
  Future<List<Map<String, Object?>>> _screenTextMode(
    MangaOcrServiceImpl service,
    List<File> images,
    int repeat,
  ) async {
    final Stopwatch open = Stopwatch()..start();
    final MangaOcrPageSession session = await service.openPageSession(
      imageDirPath: images.first.parent.path,
      textImagesOnly: true,
    );
    final int sessionMs = open.elapsedMilliseconds;
    final List<Map<String, Object?>> reports = <Map<String, Object?>>[];
    try {
      final MangaOcrTextImageSession textSession =
          session as MangaOcrTextImageSession;
      for (final File image in images) {
        final img.Image? decoded = img.decodeImage(await image.readAsBytes());
        if (decoded == null) {
          throw FormatException(
            tr(
              '解不开截图: ${image.path}',
              'Cannot decode screenshot: ${image.path}',
            ),
          );
        }
        final img.Image rgbaImage = decoded.convert(numChannels: 4);
        final Uint8List rgba = rgbaImage.getBytes(order: img.ChannelOrder.rgba);
        final List<int> runsMs = <int>[];
        OcrRecognition? last;
        for (int i = 0; i < repeat; i++) {
          final Stopwatch run = Stopwatch()..start();
          last = await textSession.recognizeTextImage(
            rgba,
            width: rgbaImage.width,
            height: rgbaImage.height,
          );
          runsMs.add(run.elapsedMilliseconds);
        }
        final OcrRecognition result = last!;
        final List<String> lines = result.lines ?? <String>[result.text];
        final List<OcrRect>? boxes = result.lineBoxes;
        reports.add(<String, Object?>{
          'mode': 'text',
          'image': image.path,
          'width': rgbaImage.width,
          'height': rgbaImage.height,
          'sessionMs': sessionMs,
          'runsMs': runsMs,
          'vertical': result.vertical,
          'confidence': result.confidence,
          'glyphBoxes': result.glyphBoxes?.length,
          'lines': <String>[
            for (int i = 0; i < lines.length; i++)
              boxes == null ? lines[i] : '${_rectLabel(boxes[i])} ${lines[i]}',
          ],
        });
      }
    } finally {
      await session.close();
    }
    return reports;
  }

  /// 漫画整页管线：普通页会话 + `ocrPage`（检测器 + 补检 + 逐块识别），结果从逐页缓存读回。
  Future<List<Map<String, Object?>>> _screenPageMode(
    MangaOcrServiceImpl service,
    List<File> images,
    int repeat,
  ) async {
    final List<Map<String, Object?>> reports = <Map<String, Object?>>[];
    for (final File image in images) {
      final String dir = image.parent.path;
      final String name = p.basename(image.path);
      final String cacheDir = await service.resolvePageCacheDirPath(
        imageDirPath: dir,
      );
      final List<MangaOcrPageFile> page = <MangaOcrPageFile>[
        MangaOcrPageFile(file: image, relativeUrl: name),
      ];
      final MangaOcrFilePageCache pageCache = MangaOcrFilePageCache(
        cacheDir: Directory(cacheDir),
        pages: page,
      );
      final Stopwatch open = Stopwatch()..start();
      final MangaOcrPageSession session = await service.openPageSession(
        imageDirPath: dir,
      );
      final int sessionMs = open.elapsedMilliseconds;
      final List<int> runsMs = <int>[];
      try {
        for (int i = 0; i < repeat; i++) {
          // 每轮计时前作废这一页的缓存，走与 `--redo` 同一入口（含同源旧签名）。
          await discardMangaOcrRedoCaches(
            imageDirPath: dir,
            cacheDirPath: cacheDir,
            pages: page,
            wholeVolume: false,
          );
          final Stopwatch run = Stopwatch()..start();
          await session.ocrPage(name);
          runsMs.add(run.elapsedMilliseconds);
        }
      } finally {
        await session.close();
      }
      final OcrPageResult? result = await pageCache.read(0);
      if (result == null) {
        throw StateError(
          tr(
            '$name 识别后没有逐页缓存',
            '$name has no per-page cache after recognition',
          ),
        );
      }
      reports.add(<String, Object?>{
        'mode': 'page',
        'image': image.path,
        'width': result.imageWidth,
        'height': result.imageHeight,
        'sessionMs': sessionMs,
        'runsMs': runsMs,
        'blocks': result.blocks.length,
        'lines': <String>[
          for (final OcrBlock block in result.blocks)
            '${_rectLabel(block.box)}${block.vertical ? ' (v)' : ''} '
                '${block.lines.join(' / ')}',
        ],
      });
    }
    return reports;
  }

  static String _rectLabel(OcrRect r) =>
      '[${r.left.round()},${r.top.round()} ${r.width.round()}x${r.height.round()}]';

  // ── ocr manga ───────────────────────────────────────────────────────

  Future<int> _ocrManga(ArgResults leaf, CliContext ctx) async {
    const String usageLine =
        'ocr manga <bookKey> [--pages 1-20] [--model k] [--redo] [--ai-refine] [--json]';
    if (leaf.rest.length != 1) {
      return _io.usage(
        tr('要且只要一个 bookKey', 'Exactly one bookKey is required'),
        usageLine,
      );
    }
    final String bookKey = leaf.rest.single;
    final bool json = wantsJson(leaf);
    return ctx.withRuntime((ServerRuntime rt) async {
      final EpubBookRow? row = await rt.db.getEpubBook(bookKey);
      if (row == null) {
        _io.err.writeln(
          tr('库里没有这本书: $bookKey', 'No such book in the library: $bookKey'),
        );
        return kExitNoInput;
      }
      if (BookFormat.parseOrEpub(row.format) != BookFormat.manga) {
        _io.err.writeln(
          tr(
            '$bookKey 不是漫画（format=${row.format}）',
            '$bookKey is not a manga (format=${row.format})',
          ),
        );
        return kExitFailure;
      }
      final String dir = row.extractDir;
      final List<MangaOcrPageFile> pages = enumerateMangaPages(Directory(dir));
      if (pages.isEmpty) {
        _io.err.writeln(
          tr('书目录里没有页图: $dir', 'No page images in the book directory: $dir'),
        );
        return kExitFailure;
      }
      List<int>? selection;
      final String? pagesSpec = leaf['pages'] as String?;
      if (pagesSpec != null) {
        try {
          selection = parsePageSelection(pagesSpec, pages.length);
        } on FormatException catch (e) {
          return _io.usage(e.message, usageLine);
        }
      }
      final String key = leaf['model'] as String;
      final Map<String, MangaOcrServiceImpl> services =
          serverOcrModelServices();
      final MangaOcrServiceImpl? service = services[key];
      if (service == null) return _unknownModel(key, services);
      final String? ortProblem = serverOrtProblem();
      if (ortProblem != null) {
        _io.err.writeln(ortProblem);
        return kExitUnavailable;
      }
      if (!(await service.modelStatus()).canRun) {
        _io.err.writeln(
          tr(
            '$key 模型未下载：先跑 fushi_server ocr models pull --model $key',
            'The $key model is not downloaded: run fushi_server ocr models pull --model $key first',
          ),
        );
        return kExitUnavailable;
      }
      MangaAiOcrRefiner? refiner;
      AiProviderConfig? provider;
      if (leaf['ai-refine'] as bool) {
        provider = rt.config.ai?.provider();
        if (provider == null) {
          _io.err.writeln(
            tr(
              '--ai-refine 需要可用的 AI 提供商：在配置文件里填 ai: 段'
                  '${rt.config.ai?.problem() == null ? '' : '（当前: ${rt.config.ai!.problem()}）'}，或经 WebUI 设置',
              '--ai-refine needs a usable AI provider: fill in the ai: section of the config file'
                  '${rt.config.ai?.problem() == null ? '' : ' (current: ${rt.config.ai!.problem()})'}, or set it up in the WebUI',
            ),
          );
          return kExitUnavailable;
        }
        refiner = MangaAiOcrRefiner(
          provider: provider,
          mode: MangaAiOcrMode.fromStorageKey(leaf['ai-mode'] as String),
        );
      }
      final MangaAiOcrCache? aiCache = provider == null
          ? null
          : MangaAiOcrCache.forVolume(dir, provider);

      final String cacheDir = await service.resolvePageCacheDirPath(
        imageDirPath: dir,
      );
      final bool redo = leaf['redo'] as bool;
      final List<MangaOcrPageFile> targets = selection == null
          ? pages
          : <MangaOcrPageFile>[for (final int i in selection) pages[i]];
      if (redo) {
        await discardMangaOcrRedoCaches(
          imageDirPath: dir,
          cacheDirPath: cacheDir,
          pages: targets,
          wholeVolume: selection == null,
        );
        await aiCache?.clear();
      }

      final String mangaJsonPath = p.join(dir, row.epubPath);
      MokuroPayload payload;
      try {
        if (selection == null) {
          payload = await _runWholeVolume(service, dir, row.title);
        } else {
          final MokuroPayload fresh = await _runPages(
            service,
            dir,
            cacheDir,
            targets,
          );
          final File existing = File(mangaJsonPath);
          if (!await existing.exists()) {
            _io.err.writeln(
              tr(
                '书目录里没有 ${row.epubPath}，--pages 无处合并；去掉 --pages 跑整卷',
                '${row.epubPath} is missing in the book directory, so --pages has nothing to merge into; drop --pages to run the whole volume',
              ),
            );
            return kExitFailure;
          }
          final ({MokuroPayload payload, int merged}) merged =
              mergeMangaOcrPages(
                parseMangaJson(await existing.readAsString()),
                fresh,
              );
          if (merged.merged < fresh.images.length) {
            _io.err.writeln(
              tr(
                '有 ${fresh.images.length - merged.merged} 页在 ${row.epubPath} 里对不上，未写入',
                '${fresh.images.length - merged.merged} pages do not match ${row.epubPath} and were not written',
              ),
            );
          }
          payload = merged.payload;
        }
      } on Object catch (e, stack) {
        // 任务边界：OCR 管线 / ORT 的任何失败都如实报出并记日志，退出码 1。
        rt.log.log('cli.ocr.manga($bookKey)', e, stack);
        _io.err.writeln(tr('OCR 失败: $e', 'OCR failed: $e'));
        return kExitFailure;
      }

      Map<String, Object?>? aiReport;
      if (refiner != null) {
        final Set<String> processed = <String>{
          for (final MangaOcrPageFile page in targets) page.relativeUrl,
        };
        final ({MokuroPayload payload, Map<String, Object?> report}) refined =
            await _refine(
              refiner,
              aiCache!,
              dir,
              payload,
              processed,
              leaf['ai-mode'] as String,
            );
        payload = refined.payload;
        aiReport = refined.report;
      }
      await _writeMangaJson(mangaJsonPath, payload);
      if (json) {
        _io.json(<String, Object?>{
          'bookKey': bookKey,
          'model': key,
          'pagesTotal': pages.length,
          'pagesProcessed': targets.length,
          'mode': selection == null ? 'volume' : 'pages',
          'mangaJson': mangaJsonPath,
          if (aiReport != null) 'ai': aiReport,
        });
      } else {
        _io.out.writeln(
          tr(
            'OCR 完成: $bookKey（${targets.length}/${pages.length} 页，模型 $key）→ $mangaJsonPath',
            'OCR done: $bookKey (${targets.length}/${pages.length} pages, model $key) -> $mangaJsonPath',
          ),
        );
        if (aiReport != null) {
          _io.out.writeln(tr('大模型重读: $aiReport', 'LLM re-read: $aiReport'));
        }
      }
      return kExitOk;
    });
  }

  /// 整卷：`ocrFolder` 跑完给出产物 manga.json，读出来交给调用方整份覆写。
  Future<MokuroPayload> _runWholeVolume(
    MangaOcrServiceImpl service,
    String dir,
    String title,
  ) async {
    String? resultPath;
    await for (final MangaOcrVolumeEvent e in service.ocrFolder(
      imageDirPath: dir,
      volumeTitle: title,
    )) {
      if (e.finished) {
        resultPath = e.mangaJsonPath;
      } else {
        _io.err.writeln('page ${e.pagesDone}/${e.pagesTotal}');
      }
    }
    final String? path = resultPath;
    if (path == null) {
      throw StateError(
        tr(
          'OCR 任务结束但没有产出 manga.json',
          'The OCR job finished but produced no manga.json',
        ),
      );
    }
    return parseMangaJson(await File(path).readAsString());
  }

  /// 指定页：页级会话逐页识别进逐页缓存（与阅读器「边看边 OCR」同一缓存），再按页名
  /// 读回组装成只含这些页的 payload。
  Future<MokuroPayload> _runPages(
    MangaOcrServiceImpl service,
    String dir,
    String cacheDir,
    List<MangaOcrPageFile> targets,
  ) async {
    final MangaOcrPageSession session = await service.openPageSession(
      imageDirPath: dir,
    );
    try {
      for (int i = 0; i < targets.length; i++) {
        await session.ocrPage(targets[i].relativeUrl);
        _io.err.writeln(
          'page ${i + 1}/${targets.length} ${targets[i].relativeUrl}',
        );
      }
    } finally {
      await session.close();
    }
    final MangaOcrFilePageCache cache = MangaOcrFilePageCache(
      cacheDir: Directory(cacheDir),
      pages: targets,
    );
    final List<OcrPageResult> results = <OcrPageResult>[];
    for (int i = 0; i < targets.length; i++) {
      final OcrPageResult? result = await cache.read(i);
      if (result == null) {
        throw StateError(
          tr(
            '页 ${targets[i].relativeUrl} 识别后没有逐页缓存',
            'Page ${targets[i].relativeUrl} has no per-page cache after recognition',
          ),
        );
      }
      results.add(result);
    }
    return buildMangaPayloadFromResults(targets, results);
  }

  /// 大模型重读本次处理过的页（[processed] = 页的归一 url）。任何失败保留本地文字。
  Future<({MokuroPayload payload, Map<String, Object?> report})> _refine(
    MangaAiOcrRefiner refiner,
    MangaAiOcrCache cache,
    String dir,
    MokuroPayload payload,
    Set<String> processed,
    String mode,
  ) async {
    int candidates = 0;
    int replaced = 0;
    int cached = 0;
    final Set<String> failures = <String>{};
    final List<MokuroImage> images = <MokuroImage>[];
    for (final MokuroImage image in payload.images) {
      final String url = normalizeMangaUrl(image.url);
      if (!processed.contains(url)) {
        images.add(image);
        continue;
      }
      final Uint8List bytes = await File(
        p.joinAll(<String>[dir, ...url.split('/')]),
      ).readAsBytes();
      final ({MokuroImage page, MangaAiOcrPageStats stats}) result =
          await refiner.refinePage(image, bytes, cache: cache);
      images.add(result.page);
      candidates += result.stats.candidates;
      replaced += result.stats.replaced;
      cached += result.stats.cached;
      final String? failure = result.stats.failure;
      if (failure != null) failures.add(failure);
      _io.err.writeln(
        tr(
          'ai ${images.length}/${payload.images.length} 替换 ${result.stats.replaced}/${result.stats.candidates}',
          'ai ${images.length}/${payload.images.length} replaced ${result.stats.replaced}/${result.stats.candidates}',
        ),
      );
    }
    return (
      payload: MokuroPayload(images: images, ocr: payload.ocr),
      report: <String, Object?>{
        'mode': mode,
        'candidates': candidates,
        'replaced': replaced,
        'cached': cached,
        if (failures.isNotEmpty) 'failures': failures.toList(),
      },
    );
  }

  // ── manga panels ────────────────────────────────────────────────────

  Future<int> _panels(ArgResults leaf, CliContext ctx) async {
    if (leaf.rest.isEmpty) {
      return _io.usage(
        tr('缺少图片路径', 'Missing image path'),
        'manga panels <image…> [--ltr] [--json]',
      );
    }
    final List<String> images = <String>[
      for (final String raw in leaf.rest) p.normalize(p.absolute(raw)),
    ];
    final List<String> missing = <String>[
      for (final String path in images)
        if (!File(path).existsSync()) path,
    ];
    if (missing.isNotEmpty) {
      for (final String path in missing) {
        _io.err.writeln(tr('找不到: $path', 'Not found: $path'));
      }
      return kExitNoInput;
    }
    final PanelReadingDirection direction = leaf['ltr'] as bool
        ? PanelReadingDirection.ltr
        : PanelReadingDirection.rtl;
    final bool json = wantsJson(leaf);
    return ctx.withRuntime((ServerRuntime rt) async {
      final File model = await _panelModelFile(rt);
      if (!await verifyMangaPanelModelFile(model)) {
        _io.err.writeln(
          tr(
            '分镜模型未就绪：先跑 fushi_server manga panel-model pull',
            'The panel model is not ready: run fushi_server manga panel-model pull first',
          ),
        );
        return kExitUnavailable;
      }
      final String? ortProblem = serverOrtProblem();
      if (ortProblem != null) {
        _io.err.writeln(ortProblem);
        return kExitUnavailable;
      }
      final OcrSessionFactory Function()? builder = ocrSessionFactoryBuilder;
      if (builder == null) {
        throw StateError(
          tr(
            'ocrSessionFactoryBuilder 未装配（installServerHostBindings 没跑）',
            'ocrSessionFactoryBuilder is not wired (installServerHostBindings did not run)',
          ),
        );
      }
      final OcrSession session = await builder().createSession(
        model.path,
        providers: <OcrExecutionProvider>[OcrExecutionProvider.cpu],
      );
      final PanelDetector detector = OnnxPanelDetector(
        session,
        modelRevision: kMangaPanelModelManifest.revision,
      );
      final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
      try {
        for (final String path in images) {
          final Uint8List bytes = await File(path).readAsBytes();
          final PanelDetectionResult result = await detector.detectPrepared(
            pageKey: path,
            direction: direction,
            prepare: () => Isolate.run(() => preprocessPanelPageBytes(bytes)),
          );
          rows.add(<String, Object?>{
            'path': path,
            'status': result.status.name,
            if (result.error != null) 'error': result.error,
            'panels': <Map<String, Object?>>[
              for (final PanelRect r in result.panels)
                <String, Object?>{
                  'left': r.left,
                  'top': r.top,
                  'right': r.right,
                  'bottom': r.bottom,
                  'score': r.score,
                },
            ],
            'textBoxes': result.textBoxes.length,
          });
        }
      } finally {
        await detector.close();
      }
      final bool anyFailed = rows.any(
        (Map<String, Object?> r) =>
            r['status'] == PanelDetectionStatus.failed.name ||
            r['status'] == PanelDetectionStatus.unavailable.name,
      );
      if (json) {
        _io.json(<String, Object?>{
          'direction': direction.name,
          'images': rows,
        });
      } else {
        for (final Map<String, Object?> row in rows) {
          final List<Map<String, Object?>> panels =
              (row['panels']! as List<Object?>).cast<Map<String, Object?>>();
          _io.out.writeln(
            tr(
              '${row['path']}: ${row['status']}，${panels.length} 格'
                  '${row['error'] == null ? '' : '（${row['error']}）'}',
              '${row['path']}: ${row['status']}, ${panels.length} panels'
                  '${row['error'] == null ? '' : ' (${row['error']})'}',
            ),
          );
          for (int i = 0; i < panels.length; i++) {
            final Map<String, Object?> r = panels[i];
            String f(String k) => (r[k]! as double).toStringAsFixed(3);
            _io.out.writeln(
              '  #${i + 1} [${f('left')}, ${f('top')}, ${f('right')}, ${f('bottom')}] score ${f('score')}',
            );
          }
        }
      }
      return anyFailed ? kExitFailure : kExitOk;
    });
  }

  /// 与 app `manga_panel_model_service.dart` 同一落点：`<support>/manga_panel_detector/<文件名>`
  /// （同一份数据目录理论上可被桌面 Fushi 直接打开）。
  Future<File> _panelModelFile(ServerRuntime rt) async => File(
    p.join(
      rt.paths.area(EngineStorageArea.mangaPanelDetector).path,
      kMangaPanelModelManifest.fileName,
    ),
  );

  Future<int> _panelModel(ArgResults leaf, CliContext ctx) async {
    const String usageLine = 'manga panel-model [status|pull] [--json]';
    final String action = leaf.rest.isEmpty ? 'status' : leaf.rest.first;
    if (!const <String>{'status', 'pull'}.contains(action) ||
        leaf.rest.length > 1) {
      return _io.usage(
        tr(
          '未知动作 "${leaf.rest.join(' ')}"',
          'Unknown action "${leaf.rest.join(' ')}"',
        ),
        usageLine,
      );
    }
    final bool json = wantsJson(leaf);
    return ctx.withRuntime((ServerRuntime rt) async {
      final File model = await _panelModelFile(rt);
      if (action == 'pull' && !await verifyMangaPanelModelFile(model)) {
        try {
          await _downloadPanelModel(model);
        } on Exception catch (e, stack) {
          rt.log.log('cli.manga.panelModel.pull', e, stack);
          _io.err.writeln(
            tr('下载分镜模型失败: $e', 'Failed to download the panel model: $e'),
          );
          return kExitUnavailable;
        }
        if (!await verifyMangaPanelModelFile(model)) {
          // 校验不过的文件留着只会让下次 status 继续报坏：删掉，下次重下。
          if (await model.exists()) await model.delete();
          _io.err.writeln(
            tr(
              '下载的分镜模型校验失败（大小 / SHA-256 与清单不符），已删除',
              'The downloaded panel model failed verification (size / SHA-256 do not match the manifest) and was deleted',
            ),
          );
          return kExitFailure;
        }
      }
      final bool ready = await verifyMangaPanelModelFile(model);
      final int bytes = await model.exists() ? await model.length() : 0;
      if (json) {
        _io.json(<String, Object?>{
          'ready': ready,
          'path': model.path,
          'bytes': bytes,
          'expectedBytes': kMangaPanelModelManifest.bytes,
          'revision': kMangaPanelModelManifest.revision,
        });
      } else {
        _io.out.writeln(
          tr(
            '分镜模型: ${ready ? '就绪' : (bytes > 0 ? '文件损坏 / 不符' : '未下载')}  ${model.path}',
            'Panel model: ${ready ? 'ready' : (bytes > 0 ? 'corrupt / mismatched' : 'not downloaded')}  ${model.path}',
          ),
        );
      }
      return ready || action == 'status' ? kExitOk : kExitFailure;
    });
  }

  /// 走与 OCR / ASR 模型同一个共享下载器（`.part` + 续传 + 原子 rename、经全应用代理），
  /// 落盘后由调用方按清单 SHA-256 校验。
  Future<void> _downloadPanelModel(File model) async {
    final ModelFileDownloader downloader = ModelFileDownloader(
      createClient: () => createAppHttpClient(),
      urlCandidates: (DownloadableModelFile file) => <String>[file.url],
    );
    final int expected = kMangaPanelModelManifest.bytes ?? 0;
    await for (final ModelDownloadEvent e in downloader.downloadAll(
      files: const <DownloadableModelFile>[_PanelModelFile()],
      targetDir: model.parent,
      isReady: (File file) =>
          file.existsSync() && file.lengthSync() == expected,
    )) {
      _io.err.writeln(
        '${e.fileName} ${e.receivedBytes}/${e.totalBytes}${e.done ? ' done' : ''}',
      );
    }
  }
}

class _PanelModelFile implements DownloadableModelFile {
  const _PanelModelFile();

  @override
  String get fileName => kMangaPanelModelManifest.fileName;

  @override
  String get url => kMangaPanelModelManifest.assetUrl;

  @override
  int get expectedBytes => kMangaPanelModelManifest.bytes ?? 0;
}

/// `ocr manga --redo`（及 `ocr screen` 的逐轮计时）重新识别前作废本地 ONNX 的逐页
/// 缓存：与 app 的重新识别同一入口（[MangaOcrVolume.discardPageCaches] /
/// [MangaOcrVolume.discardCachedPages]），本签名加「只缺行几何」的同源旧签名一起作废
/// ——只删本签名的话，整卷任务会拿旧目录只补几何、文字一个不重认（BUG-2813 同类）。
///
/// [cacheDirPath] 是 `resolvePageCacheDirPath` 的结果（末段即引擎签名）；
/// [wholeVolume] 为真时删整个签名目录，否则只删 [pages] 各页的缓存文件。
Future<void> discardMangaOcrRedoCaches({
  required String imageDirPath,
  required String cacheDirPath,
  required List<MangaOcrPageFile> pages,
  required bool wholeVolume,
}) async {
  final MangaOcrVolume volume = MangaOcrVolume.open(
    engine: MangaOcrEngineId.localOnnx,
    imageDirPath: imageDirPath,
    engineSignature: p.basename(cacheDirPath),
    pages: pages,
  );
  if (wholeVolume) {
    await volume.discardPageCaches();
  } else {
    await volume.discardCachedPages(
      List<int>.generate(pages.length, (int i) => i),
    );
  }
}

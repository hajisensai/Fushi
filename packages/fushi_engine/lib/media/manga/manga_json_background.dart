/// `manga.json` 整份读写的后台 isolate 入口。
///
/// 一卷几百页的 `manga.json` 有几 MB：解析与编码都是几十到上百毫秒，在 UI isolate 上
/// 就是一次可见的停顿。两条规矩：
///
/// - **整卷对象图不从 UI isolate 发往后台**：发送是在发送方 isolate 上同步深拷贝，796 页
///   要 45～140 ms，比编码本身还久。要写的内容尽量由后台自己从盘上读；非得从 UI 交出
///   一卷时用 [encodeMangaJsonInSlices] 编成字节再交（拷字节不到 1 ms）。
/// - **后台也不造整卷对象图**：同一 isolate 组共用一个堆，造几十万个对象逼出的回收会
///   停住整组。见 `manga_json_document.dart`。
///
/// 当前 isolate 真要整卷对象时（装载、任务完成后刷新显示），后台只读盘 + 扫描，对象由
/// [decodeMangaJsonInSlices] 就地分片造。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/manga_pdf_text_layer.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// 读并解析 [path] 的 `manga.json`：读盘与扫描在后台，对象在当前 isolate 上分片造
/// （[decodeMangaJsonInSlices]）。文件不在 / 坏了抛 [FileSystemException] /
/// [FormatException]。
Future<MokuroPayload> readMangaJsonInBackground(String path) async =>
    decodeMangaJsonInSlices(
      await runIsolateWithRoots<MangaJsonDocument>(
        () => MangaJsonDocument.scan(File(path).readAsBytesSync()),
        debugName: 'manga-json-read',
      ),
    );

/// [path] 的 `manga.json` 是不是每一页都有文字块；读不出时同上抛出。
Future<bool> isMangaJsonFullyRecognized(String path) =>
    runIsolateWithRoots<bool>(
      () => MangaJsonDocument.scan(
        File(path).readAsBytesSync(),
      ).everyPageHasBlocks,
      debugName: 'manga-json-recognized',
    );

/// [document] 的整卷对象，在当前 isolate 上分片造。搬去后台反而更卡也更慢：一口气造完
/// 几十万个对象会逼出整组回收，停的还是调用方（796 页 12 ms 对 8 ms，总耗时 92 对 56）。
Future<MokuroPayload> decodeMangaJsonInSlices(
  MangaJsonDocument document,
) async => MokuroPayload(
  images: await runMangaPagesInSlices<MokuroImage>(
    document.pageCount,
    document.page,
  ),
  ocr: document.ocr,
  pdfTextLayerVersion: document.pdfTextLayerVersion,
);

/// 在当前 isolate 上占用多久就让出一次事件循环。
const Duration kMangaJsonSliceBudget = Duration(milliseconds: 2);

/// 逐个算 `step(0..count-1)`，每占满 [kMangaJsonSliceBudget] 让出一次事件循环：给只能
/// 在当前 isolate 上做的整卷活用，不出现一次几十毫秒的停顿。
Future<List<T>> runMangaPagesInSlices<T>(
  int count,
  T Function(int index) step,
) async {
  final List<T> out = <T>[];
  final Stopwatch busy = Stopwatch()..start();
  for (int i = 0; i < count; i++) {
    if (busy.elapsed >= kMangaJsonSliceBudget) {
      await Future<void>.delayed(Duration.zero);
      busy.reset();
    }
    out.add(step(i));
  }
  return out;
}

/// 把当前 isolate 手里的 [payload] 编成 `manga.json`，分片做（见文件头第一条）。
Future<MangaJsonDocument> encodeMangaJsonInSlices(
  MokuroPayload payload,
) async => MangaJsonDocument.build(
  ocr: payload.ocr,
  pdfTextLayerVersion: payload.pdfTextLayerVersion,
  pages: await runMangaPagesInSlices<MangaJsonPage>(
    payload.images.length,
    (int index) => MangaJsonPage.encode(payload.images[index]),
  ),
);

/// 盘上的旧 `manga.json`，只为覆写前并文字层而读。读不出 / 坏了按「没有」处理：覆写
/// 本来就会替换它。同步读盘，在后台 isolate 里调。
MangaJsonDocument? readMangaJsonForOverwrite(String path) {
  try {
    return MangaJsonDocument.scan(File(path).readAsBytesSync());
  } on Object {
    return null;
  }
}

/// 把整卷换到 [path] 上的唯一实现（app 与服务端）：并进 [existing] 的 PDF 文字层、写
/// [temporary]（默认 `<path>.tmp`）、rename 直接覆盖。返回实际落盘的那份。
///
/// 绝不先删 [path] 再 rename：那会开出一个目标不存在的窗口，崩在里面整本 OCR 全丢。
/// 写失败时旧文件原样，临时文件清掉。同步 IO，在后台 isolate 里调；调用方持写锁。
MangaJsonDocument replaceMangaJson(
  String path,
  MangaJsonDocument incoming, {
  required MangaJsonDocument? existing,
  File? temporary,
}) {
  final MangaJsonDocument merged = preservePdfTextLayer(
    incoming: incoming,
    existing: existing,
  );
  replaceMangaJsonBytes(path, merged.bytes, temporary: temporary);
  return merged;
}

/// [replaceMangaJson] 落盘的那一步（内容已经并好）。
void replaceMangaJsonBytes(String path, Uint8List bytes, {File? temporary}) {
  final File prepared = temporary ?? File('$path.tmp');
  try {
    prepared
      ..writeAsBytesSync(bytes, flush: true)
      ..renameSync(path);
  } on FileSystemException {
    try {
      if (prepared.existsSync()) prepared.deleteSync();
    } on FileSystemException {
      // 清理失败不顶掉写入失败的原因；残留以 .tmp 结尾，不会被当成目标读到。
    }
    rethrow;
  }
}

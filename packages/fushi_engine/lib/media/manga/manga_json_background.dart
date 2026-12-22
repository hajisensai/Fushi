/// `manga.json` 整份读写的后台 isolate 入口。
///
/// 一卷几百页的 `manga.json` 有几 MB：解析与编码都是几十到上百毫秒，在 UI isolate 上
/// 就是一次可见的停顿。读文件也放进去——结果经 isolate 退出直接移交，不拷贝；读在外面
/// 的话整份源文本要先在 UI isolate 上解码一遍。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// 读并解析 [path] 的 `manga.json`。文件不在 / 坏了照 `File.readAsString` 与
/// [parseMangaJson] 原样抛出。
Future<MokuroPayload> readMangaJsonInBackground(String path) =>
    runIsolateWithRoots<MokuroPayload>(
      () async => parseMangaJson(await File(path).readAsString()),
      debugName: 'manga-json-read',
    );

/// 把 [payload] 编成 `manga.json` 文本。
Future<String> encodeMangaJsonInBackground(MokuroPayload payload) =>
    runIsolateWithRoots<String>(
      () => jsonEncode(mangaPayloadToJson(payload)),
      debugName: 'manga-json-encode',
    );

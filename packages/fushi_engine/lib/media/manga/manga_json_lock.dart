/// 书根 `manga.json` 的进程内写锁。
///
/// 写者分布在两层：app 的整卷 OCR / 向导 / 章下载落盘，与引擎的「来源里的卷变了、就地
/// 更新」（`manga_volume_update.dart`）。锁放在引擎，两边排的是同一条队。
library;

import 'dart:async';

import 'package:path/path.dart' as p;

/// 进程内 per-path 写锁（规范化路径 → 链尾 Future）。
final Map<String, Future<void>> _mangaJsonWriteChains =
    <String, Future<void>>{};

/// 同一 manga.json 的写操作串行化执行 [action]。
///
/// 链尾登记在第一个 `await` 之前**同步**完成，故并发调用严格排队；用
/// `whenComplete` 而非 `then` ⇒ 失败**不毒化链**（异常原样传给各自调用方，后继者
/// 照常放行）；清理链尾时用 `identical` 判定，避免误删后来者登记的链尾。
Future<T> runExclusiveOnMangaJson<T>(
  String mangaJsonPath,
  Future<T> Function() action,
) {
  final String key = p.canonicalize(mangaJsonPath);
  final Future<void> previous =
      _mangaJsonWriteChains[key] ?? Future<void>.value();
  final Completer<void> gate = Completer<void>();
  _mangaJsonWriteChains[key] = gate.future;
  return previous.then((_) => action()).whenComplete(() {
    gate.complete();
    if (identical(_mangaJsonWriteChains[key], gate.future)) {
      _mangaJsonWriteChains.remove(key);
    }
  });
}

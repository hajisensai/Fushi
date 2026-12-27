/// WebUI 上传：分块可续（`Content-Range`）、落到库根、配额账本。
///
/// 协议：`PUT /api/admin/upload?library=<id>&path=<相对路径>`，body 为一段字节，
/// `Content-Range: bytes <start>-<end>/<total>`（不带就当整文件一次传）。服务端把
/// 分段追加到 `<file>.part`，收齐 `total` 字节就原子 rename 成目标文件，不等正文流结束。同一个目标同一时刻
/// 只有一段在写，后到的排队、轮到时再核对偏移（BUG-6853）。
/// `GET /api/admin/upload?library=<id>&path=<相对路径>` 返回 `{received, partial?}` 供断点续传（见 [UploadStore.status]）。
/// `GET /api/admin/upload/folders?library=<id>` 返回库根下已有的子目录（WebUI 子目录框的建议）。
///
/// 配额：`<support>/upload_ledger.json` 记累计上传字节；超过 `upload_quota_bytes`
/// 拒收 413。不是磁盘配额（那由 OS 管），只是防 WebUI 被当网盘用。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fushi_core/entity_write_gate.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:path/path.dart' as p;

class UploadRejected implements Exception {
  const UploadRejected(this.status, this.message);
  final int status;
  final String message;

  @override
  String toString() => 'UploadRejected($status: $message)';
}

class UploadStore {
  UploadStore({required this.ledgerFile, required int Function() quotaBytes})
    : _quotaBytes = quotaBytes;

  /// 正文这么久没来一个字节就放弃这一段：断了却没关的连接不能一直占着目标，让重传干等。
  static const Duration bodyIdleTimeout = Duration(seconds: 60);

  final File ledgerFile;

  /// 现读，不存副本：配额在设置里改完即生效。
  final int Function() _quotaBytes;
  int get quotaBytes => _quotaBytes();
  int? _used;

  final EntityWriteGate<String> _targets = EntityWriteGate<String>();
  final EntityWriteGate<String> _ledger = EntityWriteGate<String>();

  Future<int> used() async {
    if (_used != null) return _used!;
    int stored = 0;
    try {
      final Object? decoded = jsonDecode(await ledgerFile.readAsString());
      stored = decoded is Map ? (decoded['bytes'] as num?)?.toInt() ?? 0 : 0;
    } catch (_) {
      // 没有账本 / 读不了：从 0 记起。
    }
    // 读盘期间别的上传可能已经记过账，不拿盘上的旧数盖掉它。
    return _used ??= stored;
  }

  /// 排队记账：几个文件同时传完时，读—加—写交错会少记，同时写账本会写坏。
  Future<void> _record(int delta) => _ledger.run('ledger', () async {
    _used = (await used()) + delta;
    await ledgerFile.parent.create(recursive: true);
    await ledgerFile.writeAsString(
      jsonEncode(<String, Object?>{'bytes': _used}),
      flush: true,
    );
  });

  /// 把一次性上传（不分块、不续传）的 [body] 落到 [target]（暂存文件，调用方负责
  /// 清理），按配额剩余量边收边判：[declaredLength] 只用于尽早拒绝，真正的判据是
  /// 实际写入的字节数（与 [putChunk] 同口径）。超额抛 413，已写的半截文件删掉。
  ///
  /// **不记账**：收下的字节最终落不落地由调用方决定（例如词典导入成功才落进资源
  /// 目录），落地了再 [recordUsage]。返回写入的字节数。
  Future<int> receiveToFile({
    required File target,
    required Stream<List<int>> body,
    required int declaredLength,
  }) async {
    final int baseline = await used();
    if (declaredLength > 0 && baseline + declaredLength > quotaBytes) {
      throw UploadRejected(413, tr('上传配额已用完', 'upload quota exceeded'));
    }
    await target.parent.create(recursive: true);
    final IOSink sink = target.openWrite();
    int written = 0;
    bool overQuota = false;
    try {
      await for (final List<int> chunk in body) {
        if (baseline + written + chunk.length > quotaBytes) {
          overQuota = true;
          break;
        }
        sink.add(chunk);
        written += chunk.length;
      }
    } finally {
      await sink.close();
    }
    if (overQuota) {
      if (await target.exists()) await target.delete();
      throw UploadRejected(413, tr('上传配额已用完', 'upload quota exceeded'));
    }
    return written;
  }

  /// 把 [bytes] 计入配额账本（[receiveToFile] 收下、且调用方确认落地之后）。
  Future<void> recordUsage(int bytes) => _record(bytes);

  /// 目标文件的绝对路径；[relative] 不得逃出库根。
  static String resolveTarget(LibraryRootConfig library, String relative) {
    final String root = p.normalize(p.absolute(library.path));
    final String cleaned = relative.replaceAll('\\', '/');
    // `..` 一次就够：原先写成 `s == '..' || s == '.' && false`，而 `&&` 优先级
    // 高于 `||`，那个 `.` 分支恒 false —— 是死代码，却长得像一道检查。真正兜住
    // 逃逸的是这里的 `..` 拒绝 + 下面的 normalize + isWithin；`.` 段由 normalize
    // 折叠掉，没有单独拒绝的必要（拒绝反而会打断发 `./foo` 的客户端）。
    final List<String> segments = cleaned.split('/');
    if (cleaned.isEmpty || cleaned.startsWith('/') || segments.contains('..')) {
      throw const UploadRejected(400, 'bad path');
    }
    final String target = p.normalize(p.join(root, cleaned));
    if (!p.isWithin(root, target)) {
      throw const UploadRejected(400, 'path escapes library root');
    }
    return target;
  }

  /// [library] 根下已有的子目录（相对路径、`/` 分隔、排序），最多 [maxDepth] 层、[limit] 条。
  ///
  /// 只给 WebUI 子目录框做建议：不跟符号链接（免得列到库外），跳过 `.` 开头的隐藏目录；
  /// 库根不存在 / 读不了的目录静默略过（建议缺几条不影响上传本身）。
  static Future<List<String>> subfolders(
    LibraryRootConfig library, {
    int maxDepth = 2,
    int limit = 500,
  }) async {
    final String root = p.normalize(p.absolute(library.path));
    final List<String> out = <String>[];
    List<Directory> level = <Directory>[Directory(root)];
    for (int depth = 0; depth < maxDepth && level.isNotEmpty; depth++) {
      final List<Directory> next = <Directory>[];
      for (final Directory dir in level) {
        List<FileSystemEntity> children;
        try {
          children = await dir.list(followLinks: false).toList();
        } on FileSystemException {
          continue;
        }
        for (final FileSystemEntity e in children) {
          if (e is! Directory || p.basename(e.path).startsWith('.')) continue;
          out.add(p.relative(e.path, from: root).replaceAll(r'\', '/'));
          if (out.length >= limit) return out..sort();
          next.add(e);
        }
      }
      level = next;
    }
    return out..sort();
  }

  Future<int> received(String target) async {
    final File part = File('$target.part');
    if (await part.exists()) {
      try {
        return await part.length();
      } on PathNotFoundException {
        // 刚好收尾改了名：按目标文件算。
      }
    }
    if (await File(target).exists()) return File(target).length();
    return 0;
  }

  /// 状态接口的回包。只有 `.part` 时带 `partial`，并少报最后一个字节：收满却没改名的
  /// `.part`（进程恰好在那一刻被杀）如实报的话，只比长度的客户端会当成已经传完；少报一个，
  /// 它补传这个字节就落地。
  Future<Map<String, Object?>> status(String target) async {
    final int have = await received(target);
    if (!await File('$target.part').exists()) {
      return <String, Object?>{'received': have};
    }
    return <String, Object?>{'received': max(0, have - 1), 'partial': true};
  }

  /// [target] 的锁键：同一个 `.part` 只对应一个键。目录取真实位置（链接目录、大小写不敏感的
  /// 卷上换一种写法都归到一处）；大小写一律折叠——大小写敏感的卷上只是让 `a` 与 `A` 多排一次队。
  /// 目标本身不解析：它可能是个链接，收尾改名后就不是了，键会跟着变。
  // lazy: macOS 上只差 Unicode 组合形式（NFC / NFD）的两个文件名算两个键；要一并归一得引入 Unicode 规范化表。
  static Future<String> _lockKey(String target) async {
    String dir = p.dirname(target);
    try {
      dir = await Directory(dir).resolveSymbolicLinks();
    } on FileSystemException {
      // 有的网络盘 / 虚拟盘解析不了真实路径：按原路径排队，不因此拒收。
    }
    return p.join(dir, p.basename(target)).toLowerCase();
  }

  static Future<void> _drain(StreamIterator<List<int>> chunks) async {
    try {
      while (await chunks.moveNext()) {}
    } on Object {
      // 文件已经收全，正文后面怎么断的都无所谓。
    }
  }

  static Future<void> _truncate(File part, int length) async {
    final RandomAccessFile raf = await part.open(mode: FileMode.append);
    try {
      await raf.truncate(length);
    } finally {
      await raf.close();
    }
  }

  /// 写一段；返回 (received, complete)。同一目标的两路上传在这里排队，偏移在轮到自己之后
  /// 才核对：前一路已经写过的段对不上偏移，按 409 退回，不会接在后面。
  Future<({int received, bool complete})> putChunk({
    required String target,
    required Stream<List<int>> body,
    required int? rangeStart,
    required int? total,
    required int declaredLength,
  }) async {
    await File(target).parent.create(recursive: true);
    return _targets.run(
      await _lockKey(target),
      () => _putChunkLocked(
        target: target,
        body: body,
        rangeStart: rangeStart,
        total: total,
        declaredLength: declaredLength,
      ),
    );
  }

  Future<({int received, bool complete})> _putChunkLocked({
    required String target,
    required Stream<List<int>> body,
    required int? rangeStart,
    required int? total,
    required int declaredLength,
  }) async {
    // 声明长度只用来**尽早**拒绝，不能当成配额的唯一判据：
    //   · declaredLength <= 0（没有 Content-Length 的分块上传）会整个跳过检查；
    //   · 声明值本来就是客户端说了算的，写多少字节与它无关。
    // 所以下面在写入循环里按真实字节数再判一次。
    final int baseline = await used();
    if (declaredLength > 0 && baseline + declaredLength > quotaBytes) {
      throw UploadRejected(413, tr('上传配额已用完', 'upload quota exceeded'));
    }
    final File part = File('$target.part');
    int have = await part.exists() ? await part.length() : 0;
    final int start = rangeStart ?? 0;
    // 退回去重写：[status] 少报的那个字节；或者从头重传，而 `.part` 已经不短于这个文件（锁在
    // 手里，没有谁还在写它，是没落地的残留）。
    final bool rewind =
        start == have - 1 || (start == 0 && total != null && have >= total);
    if ((start != have && !rewind) || (total != null && start > total)) {
      throw UploadRejected(409, 'expected offset $have, got $start');
    }
    if (start < have) {
      await _truncate(part, start);
      have = start;
    }
    final IOSink sink = part.openWrite(mode: FileMode.append);
    final StreamIterator<List<int>> chunks = StreamIterator<List<int>>(
      body.timeout(bodyIdleTimeout),
    );
    int written = 0;
    bool overQuota = false;
    try {
      while ((total == null || have + written < total) &&
          await chunks.moveNext()) {
        List<int> chunk = chunks.current;
        if (total != null && chunk.length > total - have - written) {
          chunk = chunk.sublist(0, total - have - written);
        }
        if (baseline + written + chunk.length > quotaBytes) {
          overQuota = true;
          await chunks.cancel();
          break;
        }
        sink.add(chunk);
        written += chunk.length;
      }
    } on TimeoutException {
      throw UploadRejected(
        408,
        tr('上传中断：太久没有收到数据', 'upload stalled: no data received'),
      );
    } finally {
      await sink.close();
    }
    if (overQuota) {
      // 把这次已追加的字节退回去，别让一次被拒的上传把 .part 撑到超额。
      if (written > 0) await _truncate(part, have);
      throw UploadRejected(413, tr('上传配额已用完', 'upload quota exceeded'));
    }
    final int now = have + written;
    final bool complete = total == null || now >= total;
    if (complete) {
      // 收满就收尾：最后一块之后断线、迟迟不结束的流都不该让文件落不了地。余下的读掉不要，
      // 直接取消会让连接在客户端读到应答之前就断。
      unawaited(_drain(chunks));
      try {
        // 直接覆盖，不先删目标：换不上时旧文件还在。
        await replaceFileAtomically(part, File(target));
      } on FileSystemException {
        // 目标正被占用（Windows）等：退回这一段。留着收满的 `.part`，客户端会当成已经传完。
        if (written > 0 && await part.exists()) await _truncate(part, have);
        rethrow;
      }
    }
    await _record(written);
    return (received: now, complete: complete);
  }
}

/// `Content-Range: bytes <start>-<end>/<total>` → (start, total)。解析失败返回 null。
({int start, int? total})? parseContentRange(String? header) {
  if (header == null) return null;
  final RegExpMatch? m = RegExp(
    r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
  ).firstMatch(header.trim());
  if (m == null) return null;
  final int start = int.parse(m.group(1)!);
  final int? total = m.group(3) == '*' ? null : int.parse(m.group(3)!);
  return (start: start, total: total);
}

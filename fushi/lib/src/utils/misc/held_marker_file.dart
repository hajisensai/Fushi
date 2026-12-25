import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// 主线程上反复覆写的崩溃标记文件（查词 / 活动面包屑、会话标记）：打开一次、一直拿着
/// 句柄，之后每次只在原地 `pwrite`。
///
/// 这些标记必须**同步**写（进程下一刻可能就没了，见 `SessionMarker` 文档），所以每个
/// 系统调用的耗时都直接算在主线程头上。原来每次写都「打开 + 截断 / 新建 → 写 → 关闭」、
/// 清除就删文件：打开、新建、截断、删除都要改文件系统元数据，磁盘忙时会排在别的进程的
/// 日志事务后面。Mac 实测（磁盘 300–590 MB/s 负载）打开 / 新建平时不到 1 ms，偶发
/// 970–1345 ms；同一时段往已打开的文件里原地写，最慢 0.1 ms。
///
/// 因此热路径上只有「定位 + 写」：
/// - 内容不足 [_kBlockBytes] 的整数倍时用空格补齐，短内容盖长内容不用截断；
/// - [clear] 写成全空格而不是删除——**空白即没有标记**，读取端用 [consume] / `trim()`。
///
/// 代价：运行中文件被外部删掉的话，本次运行余下的标记写进已脱链的旧文件，下次启动读不到。
class HeldMarkerFile {
  HeldMarkerFile(this.file);

  static const int _kBlockBytes = 4096;
  static const int _kSpace = 0x20;

  static final Set<HeldMarkerFile> _open = <HeldMarkerFile>{};

  final File file;

  RandomAccessFile? _handle;
  Future<void>? _preparing;

  /// 后台打开期间到达的最后一次写入（null = 没有）。
  Uint8List? _pending;

  /// 文件里可能有内容的长度：每次写都盖满它，旧内容不会露出尾巴。
  int _extent = 0;
  bool _blank = true;

  /// 在 IO 线程上把文件打开（幂等）。知道马上会写时先调，第一次 [write] 就不必在主线程
  /// 打开文件。失败不抛：之后的 [write] 会自己再打开并如实报错。
  Future<void> prepare() {
    if (_handle != null) return Future<void>.value();
    _open.add(this);
    return _preparing ??= _prepare();
  }

  Future<void> _prepare() async {
    try {
      final RandomAccessFile opened = await file.open(mode: FileMode.append);
      _adopt(opened, await opened.length());
      final Uint8List? pending = _pending;
      if (pending != null) _put(pending);
    } on FileSystemException {
      // 见 [prepare] 文档。
    } finally {
      _pending = null;
      _preparing = null;
    }
  }

  /// 同步覆写整份内容；返回时数据已在内核页缓存里（不 fsync，BUG-4943）。
  ///
  /// 唯一的例外是 [prepare] 还没打开完：内容先留着，打开后立刻写。
  void write(String content) {
    final Uint8List bytes = utf8.encode(content);
    _blank = false;
    _submit(bytes);
  }

  /// 抹成空白。没写过就什么都不做。
  void clear() {
    if (_blank) return;
    _blank = true;
    _submit(Uint8List(0));
  }

  void _submit(Uint8List bytes) {
    if (_handle == null) {
      if (_preparing != null) {
        _pending = bytes;
        return;
      }
      final RandomAccessFile opened = file.openSync(mode: FileMode.append);
      _adopt(opened, opened.lengthSync());
    }
    _put(bytes);
  }

  void _adopt(RandomAccessFile opened, int length) {
    _handle = opened;
    _extent = length;
    _open.add(this);
  }

  void _put(Uint8List bytes) {
    final int needed = bytes.length > _extent ? bytes.length : _extent;
    final int blocks = (needed + _kBlockBytes - 1) ~/ _kBlockBytes;
    final Uint8List record = Uint8List((blocks < 1 ? 1 : blocks) * _kBlockBytes)
      ..fillRange(
        bytes.length,
        (blocks < 1 ? 1 : blocks) * _kBlockBytes,
        _kSpace,
      )
      ..setAll(0, bytes);
    _handle!
      ..setPositionSync(0)
      ..writeFromSync(record);
    _extent = record.length;
  }

  void _close() {
    _handle?.closeSync();
    _handle = null;
    _open.remove(this);
  }

  /// 读出 [file] 里残留的标记并原地清空；没有文件 / 空白返回 null。只清空、不删除：别的
  /// 引擎可能正拿着它的句柄，删掉会让对方之后的标记全写进脱链的文件（Windows 上则删不掉）。
  static String? consume(File file) {
    if (!file.existsSync()) return null;
    // 可能死在写到一半：半个 UTF-8 字符也要读得出来。
    final String content = utf8
        .decode(file.readAsBytesSync(), allowMalformed: true)
        .trim();
    if (content.isEmpty) return null;
    file.writeAsBytesSync(const <int>[]);
    return content;
  }

  /// 关掉所有还开着的句柄（测试删临时目录前调：Windows 删不掉开着的文件）。
  @visibleForTesting
  static Future<void> closeAllForTesting() async {
    for (final HeldMarkerFile marker in _open.toList()) {
      await marker._preparing;
      marker._close();
    }
  }
}

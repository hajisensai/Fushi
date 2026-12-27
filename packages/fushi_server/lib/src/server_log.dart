/// 服务端日志：stderr + `<data>/logs/fushi_server.log` 滚动文件。
///
/// 同时是引擎的 [EngineLogSink] 实现（`engineLog = ServerLog(...)`）和
/// `fushiDebugPrint` 的落点。滚动策略很朴素：超过 [maxBytes] 就把当前文件改名为
/// `.1` 覆盖上一份——服务端日志是排障用，不是审计用。
///
/// 文件写不进去（盘满、目录只读）不影响服务：那段时间只写 stderr 与 [ServerLog.recent]，
/// 每隔 [ServerLog.retryInterval] 再试一次文件。stderr 自己写失败过一次，直到重启都不再输出。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_log.dart';

class ServerLog implements EngineLogSink {
  ServerLog({
    required this.file,
    this.maxBytes = 8 * 1024 * 1024,
    this.verbose = false,
    this.retryInterval = const Duration(seconds: 30),
  });

  final File file;
  final int maxBytes;
  final bool verbose;

  /// 写文件失败后隔多久再试。
  final Duration retryInterval;

  /// 同步句柄：写失败当场抛在 [_emit] 里接住（异步 sink 的失败落在没人听的 `done` 上，
  /// 会让整个进程退出），滚动时也能先关掉再改名（Windows 改不动开着的文件）。
  RandomAccessFile? _out;
  int _written = 0;

  /// [open] 过且没 [close]：只有这期间才写文件、才重试。
  bool _opened = false;

  /// 上次写文件失败后的退避；null = 没在失败状态。
  Stopwatch? _failedFor;

  /// 最近 N 行环形缓冲，供 WebUI `/api/admin/logs` 直接读。
  final List<String> recent = <String>[];
  static const int _recentCap = 500;

  /// 打开日志文件；打不开不抛，按写失败处理（服务照常起）。
  Future<void> open() async {
    _opened = true;
    try {
      _openFile();
    } on FileSystemException catch (e) {
      _onFileError(e);
    }
  }

  Future<void> close() async {
    _opened = false;
    _closeFile();
  }

  void _openFile() {
    file.parent.createSync(recursive: true);
    final RandomAccessFile out = file.openSync(mode: FileMode.writeOnlyAppend);
    _out = out;
    _written = out.lengthSync();
  }

  void _closeFile() {
    final RandomAccessFile? out = _out;
    _out = null;
    try {
      out?.closeSync();
    } on FileSystemException {
      // 有的文件系统（NFS）把写失败留到 close 才报；句柄已经没用了，没有别的可做。
    }
  }

  void _emit(String level, String line) {
    final String stamped = '${DateTime.now().toIso8601String()} [$level] $line';
    _echo(stamped);
    if (!_opened) return;
    final Stopwatch? failedFor = _failedFor;
    if (failedFor != null && failedFor.elapsed < retryInterval) {
      return;
    }
    try {
      if (_out == null) _openFile();
      if (failedFor != null) {
        // 开头补换行：上次可能只写进去半行。
        _write(
          '\n${_stampDiag('log file writable again; lines in between are not in this file')}',
        );
        _failedFor = null;
      }
      _write(stamped);
      if (_written > maxBytes) _rotate();
    } on FileSystemException catch (e) {
      _onFileError(e);
    }
  }

  void _echo(String stamped) {
    stderr.writeln(stamped);
    recent.add(stamped);
    if (recent.length > _recentCap) recent.removeAt(0);
  }

  static String _stampDiag(String message) =>
      '${DateTime.now().toIso8601String()} [diag] ServerLog: $message';

  void _write(String stamped) {
    final List<int> bytes = utf8.encode('$stamped\n');
    _out!.writeFromSync(bytes);
    _written += bytes.length;
  }

  void _onFileError(FileSystemException error) {
    _closeFile();
    // 一段连续失败只报一次，不跟着每行刷屏。
    if (_failedFor == null) {
      _echo(
        _stampDiag(
          'cannot write ${file.path} ($error); logging to stderr only '
          '(if stderr failed too: silent until restart), '
          'retrying the file every ${retryInterval.inSeconds}s',
        ),
      );
    }
    _failedFor = Stopwatch()..start();
  }

  void _rotate() {
    _closeFile();
    try {
      file.renameSync('${file.path}.1');
    } on FileSystemException {
      // 改名失败（别的进程开着它）不致命：继续往原文件写，再写满一轮时重试。
    }
    _openFile();
    _written = 0;
  }

  void info(String line) => _emit('info', line);

  void debug(String? line) {
    if (verbose) _emit('debug', line ?? 'null');
  }

  @override
  void log(String source, Object error, [StackTrace? stack]) {
    _emit('error', '$source: $error');
    if (stack != null && verbose) _emit('error', '$stack');
  }

  @override
  void logDiagnostic(String source, Object info) =>
      _emit('diag', '$source: $info');

  @override
  void logFatal(String source, Object error, [StackTrace? stack]) {
    _emit('fatal', '$source: $error');
    if (stack != null) _emit('fatal', '$stack');
  }
}

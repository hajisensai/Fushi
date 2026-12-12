/// 源码守卫共用的 analyzer 分析上下文：每个包一份、整个进程共用，链接结果落盘复用。
///
/// 为什么：要带类型解析的守卫（`dart_resolved_tree.dart` 的正则捕获判据、
/// `link_creation_scan.dart` 的建链接识别）一解析 `test/` 或 `lib/` 里的文件，analyzer
/// 就要把它 import 闭包里的全部库（整个 app、Flutter、各插件）建文件图、解析、链接成元素
/// 模型——单个守卫里这一步占一大半时间，而且每个测试进程、每个守卫各自从零来一遍。
///
/// - 同一个包只建一个 [AnalysisContextCollection]（[analysisCollectionFor]）：同进程里的
///   守卫（CI 的 `--experimental-faster-testing` 把一批测试文件编进一个进程）共用已建好的
///   元素模型。
/// - 字节缓存落盘（[analyzerByteStoreDir]）：未链接单元与链接结果存进机器级缓存目录，别的
///   进程、别的 worktree 解析同样内容的库直接读，不再重建。键是 analyzer 自己按内容签名
///   与数据格式版本加盐算的（与 analysis server 的 `~/.dartServer` 同一机制）：源码一改、
///   analyzer 一升级键就变，读不到旧结果；容量超限由 analyzer 按最久未用淘汰。
///
/// 纯 Dart，不 import flutter_test。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
// analyzer 的公开构造器不收字节缓存；带缓存的构造器与缓存实现只在实现库里。
// ignore: implementation_imports
import 'package:analyzer/src/dart/analysis/analysis_context_collection.dart';
// ignore: implementation_imports
import 'package:analyzer/src/dart/analysis/byte_store.dart';
// ignore: implementation_imports
import 'package:analyzer/src/dart/analysis/file_byte_store.dart';
import 'package:path/path.dart' as p;

import 'sdk_dart_executable.dart';

/// [dir]（绝对路径）所在的包根：往上第一个有 `pubspec.yaml` 的目录；都没有时取 [dir]。
String packageRootOf(String dir) {
  final String start = p.normalize(p.absolute(dir));
  for (String d = start; ; d = p.dirname(d)) {
    if (File(p.join(d, 'pubspec.yaml')).existsSync()) return d;
    if (p.dirname(d) == d) return start;
  }
}

/// 进程内共用的文件系统：真实磁盘外加不落盘的合成文件（[OverlayResourceProvider.setOverlay]，
/// 守卫自检的合成语料，路径各不相同，不会遮住真实文件）。
final OverlayResourceProvider analysisResourceProvider =
    OverlayResourceProvider(PhysicalResourceProvider.INSTANCE);

/// [packageRoot]（[packageRootOf] 的结果）这个包的分析上下文，整个进程共用一份。
AnalysisContextCollection analysisCollectionFor(String packageRoot) =>
    _collections[packageRoot] ??= AnalysisContextCollectionImpl(
      includedPaths: <String>[packageRoot],
      resourceProvider: analysisResourceProvider,
      byteStore: _byteStore,
      // 在 flutter_tester 里分析器会按正在跑的可执行文件（引擎产物）推 SDK，那不是
      // Dart SDK。
      sdkPath: File(sdkDartExecutable()).parent.parent.path,
    );

final Map<String, AnalysisContextCollection> _collections =
    <String, AnalysisContextCollection>{};

final ByteStore _byteStore = () {
  final String dir = analyzerByteStoreDir(Platform.environment);
  try {
    Directory(dir).createSync(recursive: true);
  } on FileSystemException {
    // 建不了缓存目录（只读家目录的容器）就只放内存：结果相同，只是不跨进程复用。
    return MemoryByteStore();
  }
  return EvictingFileByteStore(dir, _byteStoreMaxBytes);
}();

/// 缓存上限：整个 app + Flutter + 各插件链接一遍约几百 MB，留几个版本的余量。
const int _byteStoreMaxBytes = 2 * 1024 * 1024 * 1024;

/// 字节缓存目录：`FUSHI_ANALYZER_BYTE_STORE` 优先；否则与 patched-pub / flutter-sdk 同级的
/// 机器级目录（有 `LOCALAPPDATA` 时 `%LOCALAPPDATA%\fushi\`，别处 `~/.cache/fushi/`），
/// 各 worktree 共用。
String analyzerByteStoreDir(Map<String, String> env) {
  const String leaf = 'analyzer-byte-store';
  final String? explicit = env['FUSHI_ANALYZER_BYTE_STORE'];
  if (explicit != null && explicit.isNotEmpty) return explicit;
  final String? local = env['LOCALAPPDATA'];
  if (local != null && local.isNotEmpty) return p.join(local, 'fushi', leaf);
  final String home = env['HOME'] ?? Directory.systemTemp.path;
  return p.join(home, '.cache', 'fushi', leaf);
}

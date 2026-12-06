import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:fushi_engine/pdf/pdfium_runtime.dart'
    show PdfiumUnavailableException;
import 'package:pdfrx/pdfrx.dart';

/// app 这一侧的 PDFium 初始化：引擎装配的 `pdfium` 钩子（`engine_bindings.dart`）。
///
/// PDF 的打开 / 栅格化 / 文本层 / 导入都在引擎（`package:fushi_engine/pdf/`），引擎里碰
/// PDF 之前一律 `ensurePdfium()`，经钩子走到这里；[PdfViewer] 组件同样要先初始化，阅读器页
/// 也调 `ensurePdfium()`。本类只管「在 Flutter 里怎么把 PDFium 加载起来」。
///
/// Windows 特有坑（Phase 0 spike 发现）：`pdfium_dart` 用
/// `DynamicLibrary.open('pdfium.dll')` **裸名**加载 PDFium。正常发布的 Windows app
/// 里 native-assets 会把 `pdfium.dll` 拷到 exe 同目录，裸名加载能命中；但保险起见，
/// 若能在 exe 同目录或构建产物目录定位到真实 DLL，就显式钉 [Pdfrx.pdfiumModulePath]，
/// 这样即便 native-assets 布置缺失（如离屏测试运行时）也不会在 worker isolate 里
/// open 失败导致首个 render 永久挂死。macOS/iOS/Android/Linux 走各自的链接方式，无需
/// 钉路径。
class PdfEngine {
  PdfEngine._();

  static bool _initialized = false;

  /// 幂等初始化 pdfrx。首次调用会（Windows 上）尝试定位并钉 `pdfium.dll`，再调
  /// [pdfrxFlutterInitialize]；后续调用直接返回。
  static Future<void> ensureInitialized() async {
    if (_initialized) return;
    _pinPdfiumModulePathIfFound();
    _assertPdfiumLoadable();
    await pdfrxFlutterInitialize();
    _initialized = true;
  }

  /// 仅 Windows：在**主 isolate** 里先把 PDFium 加载一遍，加载不了就当场抛
  /// [PdfiumUnavailableException]（引擎那一份；消息会原样进错误 toast，所以写清
  /// **搜过哪里**，让人一眼看出这是分发缺件，而不是这份 PDF 有问题）。
  ///
  /// 这不是防御性编程，是把一个不可诊断的形态换成可诊断的形态。pdfrx 的 worker
  /// isolate 用 `execute() => sendPort.send(callback(message))` 执行任务，**没有
  /// try/catch**：`callback` 同步抛出时 `sendPort.send` 整句不执行，主 isolate 那边
  /// `await receivePort.first` 于是永不完成——不是报错，是**永久挂起**。导入对话框的
  /// catch/finally 一条都不会触发，进度条永远停在最后一次 reportProgress，用户只能
  /// 杀进程（BUG-2419）。而且 worker 死后 `_sendPort` 仍非 null，之后每一次 PDF 操作
  /// 都照样挂死，直到重启 app。
  ///
  /// 修不了 pdfrx（上游包缺陷），所以在自己这一侧做前置判定：主 isolate 的
  /// `DynamicLibrary.open` 抛出的异常能正常冒泡，变成一条带原因的错误 toast。
  /// Windows 已加载的模块会被复用，重复 open 的代价可忽略。
  ///
  /// 做 Windows 与 Linux：iOS/macOS 走 `DynamicLibrary.process()`（PDFium 由
  /// XCFramework 静态链接），Android 由 linker 从 APK 的 native lib 目录解析，都没有
  /// 这条按文件加载的路径。Linux 上 pdfium_dart 加载的是
  /// `<exe 目录>/lib/libpdfium.so`（bundle 由 native-assets 布置），缺了照样掉进同一个
  /// worker 永久挂起。
  static void _assertPdfiumLoadable() {
    if (!Platform.isWindows && !Platform.isLinux) return;
    final String? pinned = Pdfrx.pdfiumModulePath;
    try {
      ffi.DynamicLibrary.open(pinned ?? _defaultPdfiumModulePath());
    } catch (e) {
      // pinned 为 null 表示候选都没命中、走的是裸名加载（正常安装下就在 exe 同目录）。
      final String where =
          pinned ??
          '${_defaultPdfiumModulePath()} near '
              '${File(Platform.resolvedExecutable).parent.path}';
      throw PdfiumUnavailableException(
        'failed to load $where. The PDF engine is missing from this build, so '
        'PDF import and the PDF reader cannot run. Cause: $e',
      );
    }
  }

  /// pdfium_dart 未钉路径时实际加载的文件：Windows 裸名（exe 同目录），Linux 是
  /// bundle 的 `lib/libpdfium.so`（与 pdfium_dart `_getModuleFileName` 同口径）。
  static String _defaultPdfiumModulePath() {
    if (Platform.isLinux) {
      return '${File(Platform.resolvedExecutable).parent.path}/lib/libpdfium.so';
    }
    return 'pdfium.dll';
  }

  /// 仅 Windows：在 exe 同目录 / 构建产物 native_assets 目录找 `pdfium.dll`，找到就
  /// 钉到 [Pdfrx.pdfiumModulePath]（会传播到 pdfrx 的 worker isolate）。找不到则不设，
  /// 交回 pdfrx 默认的裸名加载（发布 app 由 native-assets 布置在 exe 同目录）。
  static void _pinPdfiumModulePathIfFound() {
    if (!Platform.isWindows) return;
    final String sep = Platform.pathSeparator;
    final String exeDir = File(Platform.resolvedExecutable).parent.path;
    final List<String> candidates = <String>[
      '$exeDir${sep}pdfium.dll',
      '${Directory.current.path}${sep}build${sep}native_assets${sep}windows'
          '${sep}pdfium.dll',
    ];
    for (final String candidate in candidates) {
      if (File(candidate).existsSync()) {
        Pdfrx.pdfiumModulePath = candidate;
        return;
      }
    }
  }
}

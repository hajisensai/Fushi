// tests-for-changes: fushi/lib/**
// 守卫：app 桌面三端（Windows / Linux / macOS）的 ONNX 只走 dart:ffi 后端
// `fushi_asr_onnx_ffi`，移动端（Android / iOS）才走 vendored flutter_onnxruntime
// 插件；「用哪个后端」只在 lib/src/onnx/onnx_backend.dart 决定一次。
//
// 来由（BUG-5667 / 拍板台 design-arch-L3）：以前 app 走插件、无头服务端走 FFI，同一个
// OnnxSession 抽象两份实现——输入名对齐、provider 回退、DirectML 错误码、显存预算、
// CUDA 插件 EP 注册与空闲回收各补一遍，插件在 Windows 上攒了 delta 6–11/13/16 一摞
// 补丁。切到 FFI 后这些能力都在上游 asr_onnx_ffi 里只有一份。本守卫钉住会让两套
// 并存重新长出来的每个入口：
//
// - 桌面上 [buildAppOnnxSessionFactory] 必须给 FfiOnnxSessionFactory；
// - lib/ 里只有两个移动端后端文件能 import 插件，别处不得直接构造任一后端工厂；
// - 插件不得重新声明桌面平台、桌面插件注册表里不得出现它；
// - 运行时由 app 随包：Windows / Linux 的 CMake 引入 onnxruntime.cmake 并把库装进
//   bundle（FFI 的候选路径正是 exe 同级 / `lib/libonnxruntime.so.1`），macOS 由
//   Podfile 直接拉 onnxruntime-c pod，Runner 链接参数强制保住 OrtGetApiBase；
// - 服务端 OCR 与 app 用同一个 resolveInputs 挂点，不再另包会话装饰器。
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/onnx/onnx_backend.dart';
import 'package:fushi_asr_onnx_ffi/asr_onnx_ffi.dart'
    show FfiOnnxSessionFactory;
import 'package:path/path.dart' as p;

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart' show maskComments;

/// 仓库根（测试 cwd 是 fushi/）。
Directory _repoRoot() {
  Directory dir = Directory.current;
  for (int i = 0; i < 6; i++) {
    if (File(p.join(dir.path, 'fushi', 'pubspec.yaml')).existsSync() &&
        Directory(p.join(dir.path, 'third_party')).existsSync()) {
      return dir;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  fail('找不到仓库根（从 ${Directory.current.path} 向上）');
}

String _read(Directory root, String relative) => File(
  p.joinAll(<String>[root.path, ...relative.split('/')]),
).readAsStringSync();

/// `fushi/lib` 下全部 .dart（相对仓库根、正斜杠）。
Map<String, String> _libSources(Directory root) {
  final Directory lib = Directory(p.join(root.path, 'fushi', 'lib'));
  return <String, String>{
    for (final FileSystemEntity e in lib.listSync(recursive: true))
      if (e is File && e.path.endsWith('.dart') && !e.path.endsWith('.g.dart'))
        p.relative(e.path, from: root.path).replaceAll(r'\', '/'): e
            .readAsStringSync(),
  };
}

/// 后端工厂类名。
const Set<String> _factoryNames = <String>{
  'OrtOnnxSessionFactory',
  'FfiOnnxSessionFactory',
  'OrtOcrSessionFactory',
};

/// [source] 里构造 [_factoryNames] 之一的类名（按语法树：注释与字符串里的同名文本不算；
/// 未解析的语法树里不带 `new` / `const` 的构造是裸 [MethodInvocation]）。
List<String> _factoryConstructions(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  return <String>[
    for (final Expression e in nodesOf<Expression>(unit))
      if (e case InstanceCreationExpression(
        :final ConstructorName constructorName,
      ) when _factoryNames.contains(constructorName.type.name.lexeme))
        constructorName.type.name.lexeme
      else if (e case MethodInvocation(
        :final SimpleIdentifier methodName,
      ) when isBareCall(e) && _factoryNames.contains(methodName.name))
        methodName.name,
  ];
}

/// 移动端插件后端的两个文件：只有它们可以 import 插件。
const Set<String> _pluginBackendFiles = <String>{
  'fushi/lib/src/onnx/onnx_inference_ort.dart',
  'fushi/lib/src/ocr/ocr_inference_ort.dart',
};

const String _backendSelector = 'fushi/lib/src/onnx/onnx_backend.dart';

void main() {
  final Directory root = _repoRoot();

  test('桌面宿主上 buildAppOnnxSessionFactory 给 FFI 后端', () {
    final bool desktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    expect(usesFfiOnnxBackend, desktop);
    if (desktop) {
      expect(buildAppOnnxSessionFactory(), isA<FfiOnnxSessionFactory>());
    }
  });

  test('lib/ 只有两个移动端后端文件 import flutter_onnxruntime', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in _libSources(root).entries)
        if (!_pluginBackendFiles.contains(e.key) &&
            maskComments(e.value).contains('package:flutter_onnxruntime/'))
          e.key,
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '这些文件绕过 onnx_backend.dart 直接用插件；桌面上插件已无 native 实现，'
          '会是 MissingPluginException。改为 buildAppOnnxSessionFactory()',
    );
  });

  test('后端工厂只在 onnx_backend.dart 构造（OCR 的移动端工厂只在其定义文件）', () {
    final List<String> offenders = <String>[];
    for (final MapEntry<String, String> e in _libSources(root).entries) {
      if (e.key == _backendSelector) continue;
      for (final String name in _factoryConstructions(e.value)) {
        // 定义处的构造器声明 / super 调用不算。
        if (e.key == 'fushi/lib/src/ocr/ocr_inference_ort.dart' &&
            name == 'OrtOcrSessionFactory') {
          continue;
        }
        if (e.key == 'fushi/lib/src/onnx/onnx_inference_ort.dart' &&
            name == 'OrtOnnxSessionFactory') {
          continue;
        }
        offenders.add('${e.key}: $name(');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '直接构造后端会让某个平台拿错后端；一律经 buildAppOnnxSessionFactory()',
    );
  });

  test('插件不声明桌面平台，桌面插件注册表里没有它', () {
    final String pubspec = _read(
      root,
      'third_party/flutter_onnxruntime/pubspec.yaml',
    );
    final String platforms = pubspec.substring(pubspec.indexOf('platforms:'));
    for (final String name in const <String>['windows', 'linux', 'macos']) {
      expect(
        RegExp('^\\s+$name:\\s*\$', multiLine: true).hasMatch(platforms),
        isFalse,
        reason: 'flutter_onnxruntime 不得重新声明 $name',
      );
      expect(
        Directory(
          p.join(root.path, 'third_party', 'flutter_onnxruntime', name),
        ).existsSync(),
        isFalse,
        reason: 'third_party/flutter_onnxruntime/$name 原生树必须删除',
      );
    }
    for (final String registrant in const <String>[
      'fushi/windows/flutter/generated_plugins.cmake',
      'fushi/windows/flutter/generated_plugin_registrant.cc',
      'fushi/linux/flutter/generated_plugins.cmake',
      'fushi/linux/flutter/generated_plugin_registrant.cc',
      'fushi/macos/Flutter/GeneratedPluginRegistrant.swift',
    ]) {
      expect(
        _read(root, registrant),
        isNot(contains('flutter_onnxruntime')),
        reason: '$registrant 里不该再有 flutter_onnxruntime',
      );
    }
  });

  test('Windows / Linux 由 app CMake 随包 ORT，落在 FFI 的候选路径上', () {
    for (final String os in const <String>['windows', 'linux']) {
      expect(
        _read(root, 'fushi/$os/CMakeLists.txt'),
        contains(r'include("${CMAKE_CURRENT_SOURCE_DIR}/onnxruntime.cmake")'),
        reason: 'fushi/$os/CMakeLists.txt 必须引入 onnxruntime.cmake',
      );
      final String cmake = _read(root, 'fushi/$os/onnxruntime.cmake');
      expect(cmake, contains(r'DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"'));
      expect(cmake, contains('EXPECTED_HASH "SHA256='));
    }
    final String win = _read(root, 'fushi/windows/onnxruntime.cmake');
    // CUDA 插件 EP 注册按名字加载 onnxruntime_providers_shared.dll。
    expect(win, contains('onnxruntime.dll'));
    expect(win, contains('onnxruntime_providers_shared.dll'));
    // FFI 在 Linux 找 `<exe>/lib/libonnxruntime.so.1`。
    expect(
      _read(root, 'fushi/linux/onnxruntime.cmake'),
      contains('RENAME "libonnxruntime.so.1"'),
    );
  });

  test('Linux 随包 ORT 与服务端打包同一版本', () {
    final RegExpMatch? app = RegExp(
      r'set\(FUSHI_ORT_VERSION "([0-9.]+)"\)',
    ).firstMatch(_read(root, 'fushi/linux/onnxruntime.cmake'));
    expect(app, isNotNull);
    final String workflow = _read(
      root,
      '.github/workflows/build-multiplatform.yml',
    );
    expect(
      RegExp(
        'ORT_VERSION[=:]\\s*[\'"]?${RegExp.escape(app!.group(1)!)}\\b',
      ).hasMatch(workflow),
      isTrue,
      reason: 'app 与服务端 Linux 包的 ORT 版本漂移（build-multiplatform.yml ORT_VERSION）',
    );
  });

  test('macOS 的 ORT 来自 Podfile 直接拉的 onnxruntime-c pod', () {
    expect(
      _read(root, 'fushi/macos/Podfile'),
      contains("pod 'onnxruntime-c'"),
      reason: 'FFI 后端在 macOS 经本进程符号绑定这份静态链进来的 ORT',
    );
    // 没有原生代码引用 ORT：不强制拉入 OrtGetApiBase 就会被链接器丢掉 / 被 Release
    // 剥掉，DynamicLibrary.process() 找不到入口，macOS 整个 ONNX 不可用。
    final String appInfo = _read(
      root,
      'fushi/macos/Runner/Configs/AppInfo.xcconfig',
    );
    expect(
      appInfo,
      matches(
        RegExp(
          r'^OTHER_LDFLAGS = \$\(inherited\).*-Wl,-u,_OrtGetApiBase',
          multiLine: true,
        ),
      ),
    );
    expect(
      appInfo,
      matches(RegExp(r'^STRIP_STYLE = non-global\s*$', multiLine: true)),
    );
  });

  test('服务端 OCR 用共享工厂的 resolveInputs 挂点，不另包会话装饰器', () {
    final String server = maskComments(
      _read(root, 'packages/fushi_server/lib/src/ocr_session_factory.dart'),
    );
    expect(server, contains('resolveInputs:'));
    expect(server, isNot(contains('implements OnnxSession')));
    expect(server, isNot(contains('implements OcrSessionFactory')));
  });
}

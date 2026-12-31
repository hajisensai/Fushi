import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';

import 'source_guard.dart';

/// 引擎源码文件 `assets/reader_engine/<name>.js` 的内容（套件在
/// `flutter_test_config.dart` 里已从磁盘装好 [ReaderEngineAssets]）。
String readerEngineFile(String name) => ReaderEngineAssets.file(name);

/// 连续模式「真试滚」唯一原语 `tryScrollAlongAxis` 的方法体（`mode_continuous.js`）。
///
/// 滚轮监听与 paginate 都调这一个原语（`r.tryScrollAlongAxis(` /
/// `this.tryScrollAlongAxis(step)`），「真的 window.scrollBy 一步再读位移」只写在这里；
/// 守卫断言调用点走原语，再用本函数断言原语本身真的 scrollBy，不在调用点找 scrollBy。
String continuousTryScrollPrimitiveSource() => methodBody(
  readerEngineFile('mode_continuous'),
  'tryScrollAlongAxis: function(step) {',
  lexicon: SourceLexicon.js,
);

/// 源码守卫要断言的那几份源码：[dart] 是相对 `fushi/` 的 Dart 文件（必须存在），
/// [engine] 是 `assets/reader_engine/<name>.js`。按给出的顺序拼接、统一 LF。
///
/// 守卫点名它真正断言的文件（BUG-5661）：不再按「引擎 JS 搬家前住在哪个 Dart 文件」
/// 的别名把多份文件拼成一个旧语料——那会让负向断言的作用范围悄悄变宽或变窄。
String readReaderSources({
  List<String> dart = const <String>[],
  List<String> engine = const <String>[],
}) {
  final StringBuffer out = StringBuffer();
  for (final String path in dart) {
    final File file = File(path);
    if (!file.existsSync()) throw StateError('$path does not exist');
    out.writeln(file.readAsStringSync());
  }
  for (final String name in engine) {
    out.writeln(readerEngineFile(name));
  }
  return out.toString().replaceAll('\r\n', '\n');
}

/// 组成 [mode] 下 `window.fushiReader` 的全部 JS：core（共用方法与契约表）、各 mode 共用的
/// 片段，再加该 mode 自己的模块（清单顺序）。即改动前「这个 mode 的 shell」的内容。
///
/// 生产里这些文件都跑在 `function(C, K){...}` 里；开头的 `var K = ...` 给直接求值
/// 这段源码的跑手提供同一份常量（mode 方法体里引用 `K.<名>`）。
String readerEngineModeJs(ReaderViewMode mode) {
  final ReaderEngineManifest manifest = ReaderEngineAssets.manifest;
  return <String>[
    'var K = ${jsonEncode(ReaderEngineConstants.values)};',
    ReaderEngineAssets.file(manifest.head),
    ReaderEngineAssets.file('core'),
    ReaderEngineAssets.file('part_ruby_gap'),
    for (final String name in manifest.modes[mode]!)
      ReaderEngineAssets.file(name),
  ].join('\n');
}

/// install.js 在装 mode **之前**按序调用的共用模块（`M.<name>(C, K);`，止于
/// `window.__fushiEngineModeModules.forEach`），从 install.js 源码直接派生：测试装 shell
/// 阶段的唯一清单，不在测试侧另写一份模块表（手写表漏了 `selection`，core 委托
/// `fushiSelection` 的正文判据后整批真 Chrome 夹具红，BUG-5750 之后）。
List<String> readerEngineShellStageModules() {
  final ReaderEngineManifest manifest = ReaderEngineAssets.manifest;
  final String install = ReaderEngineAssets.file(manifest.entry);
  const String modeMarker = 'window.__fushiEngineModeModules.forEach';
  if (!install.contains(modeMarker)) {
    throw StateError('install.js no longer runs __fushiEngineModeModules');
  }
  final String beforeModes = install.split(modeMarker).first;
  final List<String> names = <String>[
    for (final RegExpMatch m in RegExp(
      r'^\s*M\.(\w+)\(C, K\);',
      multiLine: true,
    ).allMatches(beforeModes))
      m.group(1)!,
  ];
  for (final String name in names) {
    if (!manifest.modules.contains(name)) {
      throw StateError('install.js calls M.$name, not in manifest modules');
    }
  }
  if (!names.contains('core')) {
    throw StateError('install.js shell stage has no M.core: $names');
  }
  return names;
}

/// shell 阶段的 JS 语句：[readerEngineShellStageModules] 与 [mode] 的模块，按生产顺序各包成
/// `(function(C, K) {<name>.js})(C, K);`。嵌入处须让 `C`、`K` 在作用域里（见
/// [readerEngineShellScript]）；跑完后 `window.__fushiInstallShell(C)` 可用。
String readerEngineShellStageJs(ReaderViewMode mode) {
  final StringBuffer out = StringBuffer()
    ..writeln(ReaderEngineAssets.file(ReaderEngineAssets.manifest.head));
  for (final String name in <String>[
    ...readerEngineShellStageModules(),
    ...ReaderEngineAssets.manifest.modes[mode]!,
  ]) {
    out
      ..writeln('  (function(C, K) {')
      ..writeln(ReaderEngineAssets.file(name))
      ..writeln('  })(C, K);');
  }
  return out.toString();
}

/// 测试夹具用：一段 `<script>`，定义 `window.__fushiInstallShell(C)`——跑与生产相同的
/// shell 阶段模块（[readerEngineShellStageJs]：selection、学习单位、有声书 cue 归属 /
/// 重定位、core、共用片段、[mode] 的模块），然后按 `C.viewMode` 装 mode。不含 install.js 的
/// 手势层与 Dart 提供的跨宿主片段。开头先装生产注入批的第一段——事件发送口
/// `window.fushiBridge`（install.js 的前置条件；不带信封的形态，页面已装过就不重装）。
String readerEngineShellScript(ReaderViewMode mode) {
  final StringBuffer out = StringBuffer()
    ..writeln('<script>')
    ..writeln(webViewEventBridgeScript())
    ..writeln(
      'window.__fushiEngineK = ${jsonEncode(ReaderEngineConstants.values)};',
    )
    ..writeln('window.__fushiInstallShell = function(C) {')
    ..writeln('  var K = window.__fushiEngineK;')
    ..write(readerEngineShellStageJs(mode))
    ..writeln('  return window.__fushiInstallShell(C);')
    ..writeln('};')
    ..writeln('</script>');
  return out.toString();
}

/// 单个共用模块（`function(C, K){<name>.js}` 那一类）包成可独立执行的脚本：K 取
/// [ReaderEngineConstants.values]，[constants] 里的键覆盖之（测试用旧参数复现回归）。
String readerEngineModuleScript(
  String name, {
  Map<String, Object> constants = const <String, Object>{},
}) {
  final Map<String, Object> k = <String, Object>{
    ...ReaderEngineConstants.values,
    ...constants,
  };
  return '(function(C, K) {\n${ReaderEngineAssets.file(name)}\n})'
      '({}, ${jsonEncode(k)});';
}

/// 引擎文件 [name] 里 `// BEGIN <marker>` 到 `// END <marker>` 之间（含两行标记）的
/// 一段：内联在 install 函数体里、但要单独拿出来真跑的辅助片段（如连续模式滚轮缓动）。
String readerEngineMarkedSection(String name, String marker) {
  final String source = ReaderEngineAssets.file(name);
  final String begin = '// BEGIN $marker';
  final String end = '// END $marker';
  final List<String> parts = source.split(begin);
  if (parts.length < 2) throw StateError('$name.js has no "$begin"');
  final String afterBegin = parts.sublist(1).join(begin);
  final List<String> tail = afterBegin.split(end);
  if (tail.length < 2) {
    throw StateError('$name.js has no "$end" after "$begin"');
  }
  return '$begin${tail.first}$end';
}

/// 只装 core 与无缝换章模块的跑手用：无缝换章挂章 / 晋升时要用书籍样式协调层，两个模块按
/// 生产顺序一起装。
String seamlessModuleScript() => <String>[
  readerEngineModuleScript('author_styles'),
  readerEngineModuleScript('part_seamless_chapters'),
].join('\n');

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart' show rootBundle;
import 'package:fushi/src/focus/webview_key_bridge.dart';
import 'package:fushi/src/reader/continuous_chapter_turn_resistance.dart';
import 'package:fushi/src/reader/page_turn_animation.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_engine_config.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';
import 'package:fushi/src/reader/reader_seamless_chapters_script.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/startup/startup_preparation.dart';
import 'package:fushi_core/fushi_core.dart' show InvariantError, parseContract;

/// 阅读器 JS 引擎的源码文件：`assets/reader_engine/*.js`，装配顺序见同目录的
/// `manifest.json`（Dart 装配与 test/js 的 jsdom 测试读同一份清单）。
///
/// JS 是真源码文件，不再是 Dart 字符串：改引擎只改 .js。进程启动时 [preload] 一次
/// （`main()` 的并发启动步骤里；测试套件在 `flutter_test_config.dart` 里从磁盘装），
/// 之后 [file] 同步可读——阅读器、查词弹窗、漫画、卡面、浏览器这些宿主拼 HTML / 注入
/// 脚本的地方都是同步的。没装就读直接抛 [InvariantError]（引擎资源随包发布：没装 / 缺文件 / 清单
/// 不符都是编程错误），不静默给空串。
abstract final class ReaderEngineAssets {
  static const String directory = 'assets/reader_engine';
  static const String manifestPath = '$directory/manifest.json';

  static ReaderEngineManifest? _manifest;
  static Map<String, String>? _files;
  static final Map<String, String> _scripts = <String, String>{};
  static final StartupTask<void> _loading = StartupTask<void>(_loadFromBundle);

  /// 从 asset bundle 读清单与全部文件（幂等，并发调用共用同一次读取）。
  static Future<void> preload() => _loading.run();

  static Future<void> _loadFromBundle() async {
    final String manifestJson = await rootBundle.loadString(manifestPath);
    final ReaderEngineManifest manifest = ReaderEngineManifest.parse(
      manifestJson,
    );
    final List<String> names = manifest.allFiles;
    final List<String> bodies = await Future.wait<String>(<Future<String>>[
      for (final String name in names)
        rootBundle.loadString('$directory/$name.js'),
    ]);
    install(manifestJson, <String, String>{
      for (int i = 0; i < names.length; i++) names[i]: bodies[i],
    });
  }

  /// 装入清单与文件内容（[files] 的键是不带 `.js` 的文件名）。清单点到的文件缺一个就抛。
  static void install(String manifestJson, Map<String, String> files) {
    final ReaderEngineManifest manifest = ReaderEngineManifest.parse(
      manifestJson,
    );
    for (final String name in manifest.allFiles) {
      if (!files.containsKey(name)) {
        throw InvariantError('reader engine file "$name.js" is missing');
      }
    }
    _manifest = manifest;
    _files = Map<String, String>.unmodifiable(files);
    _scripts.clear();
    ReaderEngineBundle._scripts.clear();
  }

  static bool get isLoaded => _files != null;

  static ReaderEngineManifest get manifest {
    final ReaderEngineManifest? manifest = _manifest;
    if (manifest == null) {
      throw InvariantError(
        'ReaderEngineAssets.preload() has not completed; '
        'the reader engine sources are not loaded',
      );
    }
    return manifest;
  }

  /// 文件 `<name>.js` 的内容。
  static String file(String name) {
    final Map<String, String>? files = _files;
    if (files == null) {
      throw InvariantError(
        'ReaderEngineAssets.preload() has not completed; '
        'cannot read "$name.js"',
      );
    }
    final String? body = files[name];
    if (body == null) {
      throw InvariantError(
        'reader engine file "$name.js" is not in the manifest',
      );
    }
    return body;
  }

  /// 下发给 WebView 的 `<name>.js`：[file] 去掉整行 `//` 注释、空行与行首缩进（每个文件
  /// 只算一次）。源码近四成是中文注释，每换一章都要整份跨通道送进新文档再求值；注释与
  /// 缩进只给读源码的人看，不必跟着走。发进页面的脚本一律取这里，测试 / 守卫读源码用 [file]。
  static String script(String name) =>
      _scripts.putIfAbsent(name, () => _withoutCommentLines(file(name)));

  static final RegExp _commentOrBlankLine = RegExp(
    r'^[ \t]*(?://[^\n]*|\r?)\n',
    multiLine: true,
  );
  static final RegExp _indent = RegExp(r'^[ \t]+', multiLine: true);

  /// 按行处理、不做词法分析。成立的前提是引擎文件里没有跨行的字面量（模板字面量、
  /// 反斜杠续行）、整行 `//` 注释里没有 `*/`：这时每个行首要么在代码里、要么在块注释里，
  /// 删掉的只会是注释与空白，其余换行原样保留（自动分号插入不受影响）。前提与
  /// 「去掉注释后逐行相同」由 `test/reader/reader_engine_bundle_test.dart` 对每个文件核对。
  static String _withoutCommentLines(String source) =>
      source.replaceAll(_commentOrBlankLine, '').replaceAll(_indent, '');
}

/// `assets/reader_engine/manifest.json` 的解析结果。
class ReaderEngineManifest {
  const ReaderEngineManifest({
    required this.head,
    required this.modules,
    required this.modes,
    required this.entry,
    required this.hostSnippets,
  });

  /// 解析并校验：每种 [ReaderViewMode] 都必须有自己的模块表（穷举由枚举保证）。
  /// 清单随包发布（契约数据）：形状不符经 [parseContract] 定型成 [InvariantError]。
  factory ReaderEngineManifest.parse(String json) => parseContract(
    'reader engine manifest.json',
    jsonDecode(json),
    (Object? decoded) =>
        ReaderEngineManifest._decode(decoded! as Map<String, Object?>),
  );

  factory ReaderEngineManifest._decode(Map<String, Object?> raw) {
    List<String> names(Object? value) =>
        (value as List<Object?>).cast<String>().toList(growable: false);
    final Map<String, Object?> rawModes = raw['modes'] as Map<String, Object?>;
    final Map<ReaderViewMode, List<String>>
    modes = <ReaderViewMode, List<String>>{
      for (final ReaderViewMode mode in ReaderViewMode.values)
        mode: names(
          rawModes[mode.storedName] ??
              (throw InvariantError(
                'manifest.json has no module list for mode "${mode.storedName}"',
              )),
        ),
    };
    if (rawModes.length != ReaderViewMode.values.length) {
      throw InvariantError(
        'manifest.json lists an unknown view mode: $rawModes',
      );
    }
    return ReaderEngineManifest(
      head: raw['head'] as String,
      modules: names(raw['modules']),
      modes: modes,
      entry: raw['entry'] as String,
      hostSnippets: names(raw['host']),
    );
  }

  /// 视口几何的写入口。章节 HTML 的 `<head>` 内联它（`ReaderChapterHead`），引擎产物也以它
  /// 开头：不经我们的 `<head>` 的文档（错误页、测试夹具）照样装得上；重复执行是空操作。
  final String head;

  /// 各 mode 共用的模块，按 install 调用顺序以外的任意顺序定义（install.js 按名调用）。
  final List<String> modules;

  /// 每种 mode 额外的模块，按清单顺序在 core 之后执行（最后一个登记 mode 工厂）。
  final Map<ReaderViewMode, List<String>> modes;

  /// 入口文件（定义 `window.__fushiEngine`），不包成模块函数。
  final String entry;

  /// 由 Dart 提供、跨 WebView 宿主共用的脚本片段名（见 [ReaderEngineBundle.hostSnippets]）。
  final List<String> hostSnippets;

  /// 清单点到的全部文件名。
  List<String> get allFiles => <String>{
    head,
    ...modules,
    for (final List<String> list in modes.values) ...list,
    entry,
  }.toList(growable: false);
}

/// 引擎 JS 里的 `K.<名>` 常量表：Dart 侧常量是唯一出处，装配时整张表写进
/// `window.__fushiEngineK`。JS 里引用的每个 `K.x` 都必须在这里（守卫
/// `test/reader/reader_engine_bundle_test.dart`）。
abstract final class ReaderEngineConstants {
  /// 长按拖选的起选延时（毫秒）。
  static const int longPressSelectDelayMs = 400;

  static Map<String, Object> get values => <String, Object>{
    'viewportContent': ReaderPaginationScripts.readerViewportContent,
    'imageWidthRatio': ReaderLayoutDefaults.imageWidthViewportRatio,
    'bottomOverlapPx': ReaderLayoutDefaults.bottomOverlapPx,
    'trailingSpacerHeightCss': ReaderLayoutDefaults.trailingSpacerHeightCss,
    'trailingSpacerWidthCss': ReaderLayoutDefaults.trailingSpacerWidthCss,
    // 四位小数足够（角度误差 < 0.01°），与纯函数影子用同一个四舍五入值。
    'continuousOffAxisTan': double.parse(
      ReaderPaginationScripts.continuousGestureMaxOffAxisTan.toStringAsFixed(4),
    ),
    'continuousPanAssistMinMainPx':
        ReaderPaginationScripts.continuousPanAssistMinMainPx,
    'continuousPanAssistSettleMs':
        ReaderPaginationScripts.continuousPanAssistSettleMs,
    'continuousPanAssistFlingDecayPerMs':
        ReaderPaginationScripts.continuousPanAssistFlingDecayPerMs,
    'continuousPanAssistFlingMinVelocity':
        ReaderPaginationScripts.continuousPanAssistFlingMinVelocity,
    'continuousPanAssistFlingMaxVelocity':
        ReaderPaginationScripts.continuousPanAssistFlingMaxVelocity,
    'continuousTurnPullPx': ContinuousChapterTurnResistance.standard.pullPx,
    'tapSlopPx': ReaderSettings.tapSlopPx,
    'longPressDelayMs': longPressSelectDelayMs,
    'seamlessPromoteHysteresisPx': kSeamlessPromoteHysteresisPx,
    'seamlessTapSlopPx': kSeamlessTapSlopPx,
    'seamlessChapterHostTag': kSeamlessChapterHostTag,
    'pageTurnMaxAnimatedDistance': kPageTurnAnimationMaxAnimatedDistance,
    'pageTurnFollowCommitFraction': kPageTurnFollowCommitFraction,
    'pageTurnFollowFlingVelocity': kPageTurnFollowFlingVelocity,
  };
}

/// 引擎脚本作为拦截域下的静态资源：URL 路径带内容哈希，内容变了路径就变，所以可以无限期
/// 缓存；同一份内容在一个 WebView 里只取一次，之后每章由它的内存缓存直接给。
class ReaderEngineScript {
  /// [assembled] 是 [ReaderEngineBundle.assemble] 的产物。末尾补一句 `window.[idGlobal] = …`：
  /// 脚本被截断、有语法错误、或根本没执行，文档里都不会有它。
  factory ReaderEngineScript._(ReaderViewMode mode, String assembled) {
    final String id = '${mode.storedName}.${_hash(utf8.encode(assembled))}';
    return ReaderEngineScript._stamped(
      mode,
      id,
      '$assembled\nwindow.$idGlobal = ${jsonEncode(id)};\n',
    );
  }

  ReaderEngineScript._stamped(this.mode, this.id, this.source);

  static String _hash(List<int> bytes) =>
      sha256.convert(bytes).toString().substring(0, 16);

  /// 文档里已就位的是哪份引擎：全文执行完才写，值是 [id]。
  static const String idGlobal = '__fushiEngineId';

  static const String urlPrefix = '/reader-engine/';

  /// `<head>` 里引用引擎的那个 `<script>` 带的标记属性。
  static const String tagAttribute = 'data-fushi-engine';

  final ReaderViewMode mode;

  /// view mode + 内容哈希，写进 `window.[idGlobal]`。
  final String id;
  final String source;
  late final Uint8List bytes = utf8.encode(source);
  late final String urlPath = '$urlPrefix${mode.storedName}.${_hash(bytes)}.js';
}

/// 把 [ReaderEngineAssets] 装配成引擎源码。
///
/// 产物结构（每种 mode 一份，进程内 memoize）：
/// ```
/// <geometry.js>                                // window.__fushiReaderGeometry
/// window.__fushiEngineK = {…};                 // ReaderEngineConstants
/// window.__fushiEngineHost = {name: function(){…}, …};   // Dart 提供的跨宿主片段
/// window.__fushiEngineModules = {name: function(C, K){<name>.js}, …};
/// window.__fushiEngineModeModules = [function(C, K){<mode 文件>}, …];
/// <install.js>                                 // window.__fushiEngine.install(C)
/// window.__fushiEngineId = "…";                // 只在下发的脚本里（ReaderEngineScript）
/// ```
/// 模块函数体与改动前「内联在 install 函数体里」的执行时刻、执行序一致：install.js
/// 在原位置按名调用它们，`C` / `K` 是参数。
abstract final class ReaderEngineBundle {
  static final Map<ReaderViewMode, ReaderEngineScript> _scripts =
      <ReaderViewMode, ReaderEngineScript>{};

  /// Dart 提供的跨宿主脚本片段（键名必须与清单的 `host` 一一对应）。
  static Map<String, String> get hostSnippets => <String, String>{
    'mouseHoldRepeat': webViewMouseHoldRepeatScript,
    'spaceKeyBridge': webViewKeyBridgeScript(
      handlerName: 'onSpaceKey',
      keys: const <String>[' '],
      viaEventBridge: true,
    ),
  };

  /// 下发给 WebView 的引擎脚本（按 mode memoized）。
  ///
  /// 引擎文件取 [ReaderEngineAssets.script]（不带整行注释与缩进）。V8 编译耗时在去注释
  /// 前后没有可测的差别，所以只按行去掉、不为更小的产物引入 JS 词法扫描器或压缩器。
  static ReaderEngineScript script(ReaderViewMode mode) => _scripts.putIfAbsent(
    mode,
    () => ReaderEngineScript._(
      mode,
      assemble(mode, file: ReaderEngineAssets.script),
    ),
  );

  /// [script] 的源码文本：给没有经 `<script src>` 装上引擎的文档随注入批补发
  /// （`injectReaderChapterEngine`）。
  static String source(ReaderViewMode mode) => script(mode).source;

  /// 拦截域名下的路径 → 引擎脚本。哈希对不上（不是当前这份内容）返回 null：那个 URL 会被
  /// 长期缓存，绝不能给它别的内容。
  static ReaderEngineScript? scriptForUrlPath(String path) {
    if (!path.startsWith(ReaderEngineScript.urlPrefix)) return null;
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      final ReaderEngineScript candidate = script(mode);
      if (candidate.urlPath == path) return candidate;
    }
    return null;
  }

  /// 装配产物。[file] 给出 `<name>.js` 的内容（默认取源码原文 [ReaderEngineAssets.file]，
  /// test/js 的对拍夹具传占位符，见 `test/reader/reader_engine_js_fixture_test.dart`）。
  static String assemble(
    ReaderViewMode mode, {
    String Function(String name) file = ReaderEngineAssets.file,
  }) {
    final ReaderEngineManifest manifest = ReaderEngineAssets.manifest;
    final Map<String, String> host = hostSnippets;
    final Set<String> declared = manifest.hostSnippets.toSet();
    if (declared.length != host.length || !declared.containsAll(host.keys)) {
      throw InvariantError(
        'manifest.json host snippets ${manifest.hostSnippets} do not match '
        'the Dart-provided ${host.keys.toList()}',
      );
    }
    final StringBuffer out = StringBuffer()
      ..writeln(file(manifest.head))
      ..writeln(
        'window.__fushiEngineK = ${jsonEncode(ReaderEngineConstants.values)};',
      )
      ..writeln('window.__fushiEngineHost = {');
    for (final String name in manifest.hostSnippets) {
      out
        ..writeln('${jsonEncode(name)}: function() {')
        ..writeln(host[name])
        ..writeln('},');
    }
    out
      ..writeln('};')
      ..writeln('window.__fushiEngineModules = {');
    for (final String name in manifest.modules) {
      out
        ..writeln('${jsonEncode(name)}: function(C, K) {')
        ..writeln(file(name))
        ..writeln('},');
    }
    out
      ..writeln('};')
      ..writeln('window.__fushiEngineModeModules = [');
    for (final String name in manifest.modes[mode]!) {
      out
        ..writeln('function(C, K) {')
        ..writeln(file(name))
        ..writeln('},');
    }
    out
      ..writeln('];')
      ..write(file(manifest.entry));
    return out.toString();
  }

  /// 每次导航下发的那一小份：config + 一次 install 调用。
  static String boot(ReaderEngineConfig config) =>
      'window.__fushiReaderConfig = ${config.toJsLiteral()};'
      'window.__fushiEngine.install(window.__fushiReaderConfig);';
}

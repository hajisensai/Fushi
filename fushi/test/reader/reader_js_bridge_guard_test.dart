// tests-for-changes: fushi/assets/reader_engine/**
// tests-for-changes: fushi/lib/src/pages/implementations/reader_fushi/**
// tests-for-changes: fushi/lib/src/reader/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_injection_batch.dart';
import 'package:fushi/src/reader/reader_js_event.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_mask.dart';

/// 阅读器 WebView ↔ Dart 桥协议只有一处声明、一个发送口、一个落地点（G3）：
///
/// * JS → Dart 一律经 `window.fushiBridge.emit`（`webViewEventBridgeScript`），参数末尾带
///   信封；阅读器的引擎 JS 与阅读器 Dart 里不再出现裸 `callHandler`。
/// * Dart 侧只有 [ReaderJsRouter] 调 `addJavaScriptHandler`，事件只在
///   [ReaderJsEvent.specs] 登记一次。
/// * 发送方发的每个事件名都在登记表里，登记表里每个事件都有发送方——两边谁漂了都红。
///
/// 边界（不在本守卫里、各有归属）：查词弹窗的 `popup_swipe_close_script.dart`、跨宿主共用的
/// `WebViewMenuDismissBridge` / `webview_key_bridge.dart` 默认形态服务于其它 WebView，
/// 不属于阅读器的两个表面；阅读器用键桥时必须走 `viaEventBridge: true`（下面钉住）。
void main() {
  final Directory engineDir = Directory('assets/reader_engine');
  final List<File> engineJs =
      engineDir
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.js'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  /// 阅读器两个表面（正文 / 歌词）上会进 WebView 的 Dart 源。
  final List<File> readerDart = <File>[
    File('lib/src/pages/implementations/reader_fushi_page.dart'),
    ...Directory(
      'lib/src/pages/implementations/reader_fushi',
    ).listSync().whereType<File>().where((File f) => f.path.endsWith('.dart')),
    ...Directory('lib/src/reader')
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'))
        .where(
          (File f) => !f.path
              .replaceAll(r'\', '/')
              .endsWith('/popup_swipe_close_script.dart'),
        ),
    File('lib/src/media/audiobook/lyrics_mode_html.dart'),
    File('lib/src/media/audiobook/audiobook_bridge.dart'),
    File('lib/src/media/audiobook/highlight_bridge.dart'),
  ];
  String norm(File f) => f.path.replaceAll(r'\', '/');
  const String routerPath = 'lib/src/reader/reader_js_router.dart';

  test('引擎 JS 只经 fushiBridge.emit 发事件', () {
    expect(engineJs, isNotEmpty);
    for (final File file in engineJs) {
      final String code = maskJsComments(file.readAsStringSync());
      expect(
        code.contains('flutter_inappwebview'),
        isFalse,
        reason: '${norm(file)} talks to the host channel directly',
      );
      expect(code.contains('callHandler'), isFalse, reason: norm(file));
    }
  });

  test('阅读器 Dart 里没有裸 callHandler；只有 router 注册 handler', () {
    for (final File file in readerDart) {
      expect(file.existsSync(), isTrue, reason: norm(file));
      final String code = maskComments(file.readAsStringSync());
      expect(
        code.contains('callHandler'),
        isFalse,
        reason: '${norm(file)} emits around window.fushiBridge.emit',
      );
      final bool isRouter = norm(file) == routerPath;
      expect(
        code.contains('addJavaScriptHandler'),
        isRouter,
        reason: isRouter
            ? 'the router is the only registration point'
            : '${norm(file)} registers a handler outside ReaderJsRouter',
      );
      // 悬停背压的宿主侧释放只有 router 那一份。
      expect(
        code.contains('__fushiHoverLookupSettled'),
        isRouter,
        reason: norm(file),
      );
      // 阅读器用键桥一律经事件发送口（带信封）。
      final int keyBridges = RegExp(
        r'webViewKeyBridgeScript\(',
      ).allMatches(code).length;
      expect(
        RegExp(r'viaEventBridge:\s*true').allMatches(code).length,
        keyBridges,
        reason:
            '${norm(file)}: every reader key bridge must emit via fushiBridge',
      );
    }
  });

  test('发送方与登记表一一对应', () {
    final StringBuffer emitters = StringBuffer();
    for (final File file in engineJs) {
      emitters.writeln(maskJsComments(file.readAsStringSync()));
    }
    for (final File file in readerDart) {
      emitters.writeln(maskComments(file.readAsStringSync()));
    }
    final String source = emitters.toString();
    final Set<String> emitted = <String>{
      for (final RegExpMatch m in RegExp(
        r"fushiBridge\.emit\(\s*'(\w+)'",
      ).allMatches(source))
        m.group(1)!,
      // 阅读器的键桥（webViewKeyBridgeScript(handlerName: …, viaEventBridge: true)）：按语法
      // 树取调用的命名实参（注释掉的调用不是 AST 节点；插值里的调用照样是节点）。
      for (final File file in readerDart)
        for (final Expression call in callsNamed(
          DartSource.file(file.path).unit,
          'webViewKeyBridgeScript',
        ))
          if (namedArgumentOf(call, 'viaEventBridge') case BooleanLiteral(
            value: true,
          ))
            stringValue(namedArgumentOf(call, 'handlerName')!),
      // 装章注入批的失败回报（reader_injection_batch.dart 经常量拼进脚本）。
      if (RegExp(
        r"""fushiBridge\.emit\('\s*"'\$kReaderInjectionSegmentFailedHandler'""",
      ).hasMatch(source))
        kReaderInjectionSegmentFailedHandler,
    };
    final Set<String> declared = ReaderJsEvent.specs
        .map((ReaderJsEventSpec s) => s.name)
        .toSet();
    expect(
      emitted.difference(declared),
      isEmpty,
      reason: 'emitted but not declared in ReaderJsEvent.specs',
    );
    expect(
      declared.difference(emitted),
      isEmpty,
      reason: 'declared in ReaderJsEvent.specs but nothing emits it',
    );
  });
}

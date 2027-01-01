import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// BUG-5946 守卫：「这段单词音频是给哪个词条的」是**一个值**，只有一个构造点与一个
/// 解析点，中间原样转交。
///
/// 起因：词条上下文以前逐字段手传。反馈 WJFhjUGaTn 为了 `matched` 一个字段改了十来处
/// 签名与桥 / HTTP payload；词典名则几乎每条路都漏了（♪、自动朗读、「选择音频源」、
/// app 外查词窗、浏览器扩展、跨设备查词），系统语音 TTS 兜底只能按文字猜语言，中日
/// 词典都装着时汉字词交给系统默认（日语）声音念。漏传是静默退化，编译器看不见。
///
/// 钉住的机制：
/// - popup.js：单词音频桥的 payload 只由 `wordAudioRequestOf(entry)` 构造，桥调用点
///   只转交这个值，不手拼对象；扩展的 auto-read.js 也经它构造；
/// - 扩展中转（bridge-shim.js / side-panel.js / background.js）整个转交，不挑字段；
/// - Dart 桥 / HTTP / 跨进程处理器只经 `WordAudioRequest.fromJson` 解析，不手读键。
///
/// flutter test cwd 是 fushi 包根。
void main() {
  String read(String path) => File(path).readAsStringSync();
  String js(String path) => maskJsComments(read(path));

  const String popupPath = 'assets/popup/popup.js';
  const String extDir = '../tools/browser-extension';

  /// 单词音频桥：宿主会按 [WordAudioRequest] 解析它们的首个参数。
  const List<String> wordAudioBridges = <String>[
    'resolveWordAudio',
    'listWordAudioSources',
    'queryLocalAudio',
  ];

  group('popup.js：单词音频请求只由 wordAudioRequestOf 构造', () {
    final String popup = js(popupPath);

    test('构造点存在并挂到 window 供扩展 auto-read.js 复用', () {
      expect(popup, contains('function wordAudioRequestOf(entry) {'));
      expect(
        popup,
        contains('window.fushiWordAudioRequestOf = wordAudioRequestOf;'),
      );
      final String helper = methodBody(
        popup,
        'function wordAudioRequestOf(entry) {',
        lexicon: SourceLexicon.js,
      );
      // 词典取首条释义的词典；关掉的词典的释义宿主组 JSON 时已摘掉（词典可见性只在 Dart
      // 一处，dictionary_visibility_single_filter_test），这里不再按隐藏名单过滤。
      expect(helper, isNot(contains('hiddenDictionaryNames')));
      expect(helper, contains('.dictionary'));
      for (final String key in <String>[
        'expression',
        'reading:',
        'matched:',
        'dictionary,',
      ]) {
        expect(helper, contains(key), reason: '请求缺字段 $key');
      }
    });

    test('每个单词音频桥调用都只转交请求值，不手拼 payload', () {
      for (final String bridge in wordAudioBridges) {
        final RegExp any = RegExp(
          "callHandler\\(\\s*'${RegExp.escape(bridge)}'\\s*,([^)]*)\\)",
        );
        for (final RegExpMatch m in any.allMatches(popup)) {
          expect(
            m.group(1)!.trim(),
            'request',
            reason:
                '$bridge 的 payload 必须是 wordAudioRequestOf 构造的请求值，'
                '实际是「${m.group(1)!.trim()}」——手拼对象漏字段会静默退化（BUG-5946）',
          );
        }
      }
      // 两根桥只各有一个出口函数（fetchAudioUrl / fetchAudioSourceChoices）。
      expect(
        RegExp("callHandler\\(\\s*'resolveWordAudio'").allMatches(popup).length,
        1,
      );
      expect(
        RegExp(
          "callHandler\\(\\s*'listWordAudioSources'",
        ).allMatches(popup).length,
        1,
      );
    });

    test('出口函数与播放缓存只收请求值（单参数），调用点不手拼', () {
      for (final String fn in <String>[
        'fetchAudioUrl',
        'fetchAudioSourceChoices',
      ]) {
        expect(popup, contains('function $fn(request) {'));
        for (final RegExpMatch m in RegExp(
          '(?<![\\w.])${RegExp.escape(fn)}\\(([^)]*)\\)',
        ).allMatches(popup)) {
          expect(
            m.group(1)!.trim(),
            anyOf('request', 'audioRequest'),
            reason: '$fn(${m.group(1)}) 必须转交 wordAudioRequestOf 构造的请求值',
          );
        }
      }
      expect(
        popup,
        contains('function resolveCachedAudioUrl(request, entryIndex) {'),
      );
      expect(popup, contains('function audioCacheKey(request) {'));
      final String key = methodBody(
        popup,
        'function audioCacheKey(request) {',
        lexicon: SourceLexicon.js,
      );
      for (final String field in <String>[
        'request.expression',
        'request.reading',
        'request.matched',
        'request.dictionary',
      ]) {
        expect(key, contains(field), reason: '播放缓存键漏了 $field：换了它解析结果可能不同');
      }
    });

    test('♪ / 制卡取音频 / 「高级制卡」的请求都来自 wordAudioRequestOf', () {
      final String button = methodBody(
        popup,
        'function createAudioButton(entry, entryIndex) {',
        lexicon: SourceLexicon.js,
      );
      expect(button, contains('const request = wordAudioRequestOf(entry);'));
      final String mine = methodBody(
        popup,
        'async function buildMinePayload(',
        lexicon: SourceLexicon.js,
      );
      // 制卡的请求在点下那一刻与其它输入一起冻结。
      expect(mine, contains('audioRequest, audioKey, selectedAudio'));
      expect(mine, contains('} = frozen;'));
      expect(
        methodBody(
          popup,
          'function freezeMineInputs(',
          lexicon: SourceLexicon.js,
        ),
        contains('const audioRequest = wordAudioRequestOf('),
      );
      expect(mine, contains('await fetchAudioUrl(audioRequest)'));
      expect(popup, contains('const wordAudio = wordAudioRequestOf(entry);'));
      expect(
        popup,
        contains('wordAudio: wordAudioRequestWithChoice(wordAudio, '),
      );
    });

    test('三份 popup.js 字节一致（扩展镜像跟着同一构造点走）', () {
      final List<int> app = File(popupPath).readAsBytesSync();
      expect(
        File('assets/browser_extension/vendor/popup.js').readAsBytesSync(),
        app,
      );
      expect(File('$extDir/vendor/popup.js').readAsBytesSync(), app);
    });
  });

  group('浏览器扩展：请求整个转交，不挑字段', () {
    for (final String root in <String>[extDir, 'assets/browser_extension']) {
      test('$root/auto-read.js 经 popup.js 的构造点构造自动朗读请求', () {
        final String autoRead = js('$root/auto-read.js');
        expect(autoRead, contains('window.fushiWordAudioRequestOf'));
        expect(
          RegExp(
            r"callHandler\('resolveWordAudio',\s*request\)",
          ).hasMatch(autoRead),
          isTrue,
        );
        expect(autoRead.contains('expression: expression'), isFalse);
      });

      test('$root bridge-shim.js / side-panel.js 把请求原样交给 background', () {
        for (final String file in <String>['bridge-shim.js', 'side-panel.js']) {
          final String src = js('$root/$file');
          for (final String type in <String>[
            'lookupAudio',
            'lookupAudioList',
          ]) {
            // 消息字面量里 type 后面紧跟的那个字段（同一行或下一行）。
            final RegExp message = RegExp("type: '$type',\\s*([^\\n]+)");
            final List<RegExpMatch> found = message.allMatches(src).toList();
            expect(found, isNotEmpty, reason: '$file 没有 $type 消息');
            for (final RegExpMatch m in found) {
              expect(
                m.group(1)!.trim(),
                'request: args[0] || {},',
                reason: '$file 的 $type 消息必须整个转交请求（挑字段会丢词典名）',
              );
            }
          }
        }
      });

      test('$root/background.js 以请求本身作为 /api/lookup/audio[/list] 的请求体', () {
        final String bg = js('$root/background.js');
        for (final String path in <String>[
          "'/api/lookup/audio'",
          "'/api/lookup/audio/list'",
        ]) {
          final int at = bg.indexOf('fetch(base + $path');
          expect(at, greaterThanOrEqualTo(0), reason: '找不到 $path 请求');
          // 请求选项对象（fetch 的第二个实参）按花括号配对取。
          final String call = balancedBlockFrom(
            bg,
            at,
            lexicon: SourceLexicon.js,
            what: '$path 请求选项',
          );
          expect(call, contains('body: JSON.stringify(msg.request || {})'));
          expect(call.contains('msg.expression'), isFalse);
        }
      });
    }
  });

  group('Dart：单词音频请求只经 WordAudioRequest.fromJson 解析', () {
    /// 只检查穷尽分派里的回调，跳过同样以桥名为模式的能力判断。
    List<String> handlerBlocks(DartSource src, String handler) {
      final List<String> blocks = <String>[
        for (final CompilationUnit unit in src.units)
          for (final SwitchExpressionCase c in nodesOf<SwitchExpressionCase>(
            unit,
          ))
            if (c.guardedPattern.pattern.toSource() == 'PopupBridge.$handler' &&
                c.expression is FunctionExpression)
              src.code(c.expression),
      ];
      expect(blocks, hasLength(1), reason: '找不到唯一的 $handler 处理器');
      return blocks;
    }

    void expectParsedByOneParser(String block, String what) {
      expect(
        block,
        contains('WordAudioRequest.fromJson('),
        reason: '$what 必须经 WordAudioRequest.fromJson 解析',
      );
      for (final String key in <String>[
        "['expression']",
        "['reading']",
        "['matched']",
        "['dictionary']",
      ]) {
        expect(
          block.contains(key),
          isFalse,
          reason: '$what 手读了 $key：手拼解析正是字段静默丢失的来源（BUG-5946）',
        );
      }
    }

    test('应用内弹窗桥', () {
      final DartSource src = DartSource.library(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      );
      for (final String handler in wordAudioBridges) {
        for (final String block in handlerBlocks(src, handler)) {
          expectParsedByOneParser(block, handler);
        }
      }
      for (final String block in handlerBlocks(src, 'openAdvancedMining')) {
        expect(
          block,
          contains("WordAudioRequest.fromJson(data?['wordAudio'])"),
        );
      }
    });

    test('app 外查词窗桥', () {
      final String src = maskComments(
        read('lib/src/lookup/overlay_bridge_handlers.dart'),
      );
      expectParsedByOneParser(
        methodBody(src, 'Future<void> _handleAudioBridge('),
        '_handleAudioBridge',
      );
      expectParsedByOneParser(
        methodBody(src, 'Future<void> _handleAudioListBridge('),
        '_handleAudioListBridge',
      );
    });

    test('浏览器扩展 / 跨设备 HTTP 路由与副屏消息', () {
      final String routes = maskComments(
        read('../packages/fushi_engine/lib/sync/remote_lookup_routes.dart'),
      );
      expectParsedByOneParser(
        methodBody(routes, 'Future<shelf.Response> audioLookup('),
        'audioLookup',
      );
      expectParsedByOneParser(
        methodBody(routes, 'Future<shelf.Response> audioList('),
        'audioList',
      );
      // 副屏消息解码的 `GameStreamCompanionAudioRequest.type => ...` 分支。
      final DartSource companion = DartSource.library(
        'lib/src/sync/game_stream_companion_bridge.dart',
      );
      final List<SwitchExpressionCase> audioCases = <SwitchExpressionCase>[
        for (final CompilationUnit unit in companion.units)
          for (final SwitchExpressionCase c in nodesOf<SwitchExpressionCase>(
            unit,
          ))
            if (c.guardedPattern.pattern.toSource() ==
                'GameStreamCompanionAudioRequest.type')
              c,
      ];
      expect(audioCases, hasLength(1), reason: '找不到副屏 wordAudio 消息的解码分支');
      expectParsedByOneParser(
        companion.code(audioCases.single.expression),
        '副屏 wordAudio 消息',
      );
    });
  });
}

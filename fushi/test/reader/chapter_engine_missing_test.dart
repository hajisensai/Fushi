@Tags(<String>['chrome'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_chapter_head.dart';
import 'package:fushi/src/reader/reader_chapter_install.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_engine_config.dart';
import 'package:fushi/src/reader/reader_injection_batch.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_js_fixture.dart';

/// 真 Chrome 里打开生产下发的章节文档：
///
///  * 引擎脚本取不到（404）、是空的、有语法错、被截断时，正文不停在透明遮罩后面：文档自己回报
///    引擎没就位，补发源码后照常恢复；连补发也装不上时，宿主的揭遮罩脚本让正文可见；
///  * 不论章节怎么写 `<html>` / `<head>`，书在根元素上的内联样式都保留，几何变量也都写上。
void main() {
  const ReaderViewMode mode = ReaderViewMode.paginated;
  final ReaderEngineConfig config = readerEngineFixtureConfig(mode);
  final ReaderEngineScript engine = ReaderEngineBundle.script(mode);

  String served(String chapter, {String? engineUrl}) => utf8.decode(
    ReaderChapterHead.splice(
      ReaderResourceSanitizer.buildChapterHtml(
        utf8.encode(chapter),
        mergedImagesHtml: '',
        headStart: ReaderChapterHead.cachedStart,
        headEnd: '<style id="fushi-reader-style"></style>',
        contentLanguage: 'ja',
      ).bytes,
      ReaderChapterHead.liveScripts(
        mode: mode,
        verticalWriting: false,
        geometry: config.layout,
        spread: ReaderSpreadLayout.single,
        columnGapPx: 22,
        engineUrl:
            engineUrl ??
            'data:text/javascript;base64,${base64.encode(engine.bytes)}',
      ),
    ),
  );

  Future<Map<String, List<Object?>>?> open(
    List<({String name, String html, List<String> steps})> pages,
  ) async {
    final String? nodeExe = resolveNodeExecutable();
    if (nodeExe == null) {
      markTestSkipped('node not found on PATH; skipping JS execution');
      return null;
    }
    final NodeHarnessResult run = await runNodeHarness(
      nodeExe,
      'test/reader/chapter_engine_missing_harness.mjs',
      <String, Object>{
        'pages': <Object>[
          for (final (:String name, :String html, :List<String> steps) in pages)
            <String, Object>{'name': name, 'html': html, 'steps': steps},
        ],
      },
      timeout: const Duration(seconds: 100),
    );
    if (run.exitCode == 77) {
      markTestSkipped('Chrome unavailable: ${run.stdout}');
      return null;
    }
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    final String line = run.stdout
        .split('\n')
        .firstWhere((String l) => l.startsWith('RESULT '));
    return (jsonDecode(line.substring('RESULT '.length))
            as Map<String, Object?>)
        .map(
          (String name, Object? steps) =>
              MapEntry<String, List<Object?>>(name, steps! as List<Object?>),
        );
  }

  test('引擎脚本取不到 / 空 / 语法错 / 被截断：补发后照常恢复，补发也不行就揭开正文', () async {
    // 装章时真正发出去的两份脚本。
    final List<String> sent = <String>[];
    bool? loggedReferenced;
    final (
      :ReaderEngineInstallOutcome outcome,
      :ReaderInjectionResult injected,
    ) = await injectReaderChapterEngine(
      bridge: webViewEventBridgeScript(),
      engine: engine,
      segments: <ReaderInjectionSegment, String>{
        ReaderInjectionSegment.boot: ReaderEngineBundle.boot(config),
      },
      evaluate: (String script) async {
        sent.add(script);
        return sent.length == 1
            ? '{"engineMissing":true,"engineReferenced":true}'
            : '{"bridge":true,"engine":true,"boot":true}';
      },
      isCurrent: () => true,
      onEngineMissing: ({required bool referenced}) =>
          loggedReferenced = referenced,
    );
    expect(sent, hasLength(2));
    expect(outcome, ReaderEngineInstallOutcome.installed);
    expect(injected.succeeded(ReaderInjectionSegment.engine), isTrue);
    expect(loggedReferenced, isTrue);

    const String host =
        '(() => { window.__calls = [];'
        'window.__restored = new Promise((r) => { window.__restore = r; });'
        'window.flutter_inappwebview = { callHandler: (name) => {'
        "window.__calls.push(name); if (name === 'onRestoreComplete') "
        'window.__restore(true); return Promise.resolve(null); } }; })()';
    // 正文看得见、点得到。
    const String visible =
        "(() => { const p = document.querySelector('p');"
        'const b = p.getBoundingClientRect();'
        'const hit = document.elementFromPoint(b.left + 5, b.top + 5);'
        "return getComputedStyle(document.body).opacity === '1' && "
        "!document.getElementById('fushi-cloak') && !!hit && "
        "!!hit.closest('p'); })()";
    const String restored =
        'Promise.race([window.__restored, '
        'new Promise((r) => setTimeout(() => r(false), 20000))])';
    final String truncated = engine.source.substring(
      0,
      engine.source.length ~/ 2,
    );
    final Map<String, String?> scripts = <String, String?>{
      'ok': null,
      '404': '/no-such-engine.js',
      'empty': 'data:text/javascript,',
      'syntax error': 'data:text/javascript,var%20(',
      'truncated':
          'data:text/javascript;base64,${base64.encode(utf8.encode(truncated))}',
    };
    final String chapter =
        '<html><head></head><body>${'<p>吾輩は猫である。</p>' * 40}</body></html>';
    final Map<String, List<Object?>>?
    results = await open(<({String name, String html, List<String> steps})>[
      for (final MapEntry<String, String?> script in scripts.entries) ...[
        (
          name: script.key,
          html: served(chapter, engineUrl: script.value),
          steps: <String>[
            host,
            visible,
            'JSON.parse(${sent[0]})',
            if (script.key != 'ok') ...<String>[
              'window.__calls.length',
              'JSON.parse(${sent[1]})',
            ],
            restored,
            visible,
          ],
        ),
        if (script.key != 'ok')
          (
            name: '${script.key}, no engine at all',
            html: served(chapter, engineUrl: script.value),
            steps: <String>[
              host,
              // 直接 boot（没有「引擎在不在」这一问时的样子）：抛错，正文留在遮罩后面。
              'JSON.parse(${ReaderInjectionBatch(<ReaderInjectionSegment, String>{ReaderInjectionSegment.bridge: webViewEventBridgeScript(), ReaderInjectionSegment.boot: ReaderEngineBundle.boot(config)}).script})',
              visible,
              // 尾部分号去掉，好放进求值表达式。
              ReaderChapterHead.revealScript.replaceFirst(RegExp(r';$'), ''),
              visible,
            ],
          ),
      ],
    ]);
    if (results == null) return;
    expect(results['ok'], <Object?>[
      null,
      false,
      <String, Object?>{'bridge': true, 'boot': true},
      true,
      true,
    ], reason: '引擎在位：一次往返就装好');
    for (final String name in scripts.keys.where((String k) => k != 'ok')) {
      expect(results[name], <Object?>[
        null,
        false,
        <String, Object?>{'engineMissing': true, 'engineReferenced': true},
        0,
        <String, Object?>{'bridge': true, 'engine': true, 'boot': true},
        true,
        true,
      ], reason: name);
      expect(results['$name, no engine at all'], <Object?>[
        null,
        <String, Object?>{'bridge': true, 'boot': false},
        false,
        null,
        true,
      ], reason: name);
    }
  }, timeout: const Timeout(Duration(seconds: 150)));

  test('书写在根元素上的内联样式都保留，几何变量也都写上', () async {
    const String css = 'color: rgb(1, 2, 3)';
    const Map<String, String> shapes = <String, String>{
      'head': '<html style="$css"><head><title>t</title></head><body>B</body>',
      'no head': '<html style="$css"><title>t</title><body>B</body></html>',
      'no head, no body': '<html style="$css">B</html>',
      'xml + doctype + comments':
          '<?xml version="1.0" encoding="utf-8"?>\n'
          '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "x.dtd">\n'
          '<!-- <html><head> --><html style="$css"><!-- <head> -->\n'
          '<body>B</body></html>',
      'mixed case': '<HtMl STYLE=\'$css\'><BoDy>B</BoDy></HtMl>',
      '> in double quotes': '<html title="a>b" style="$css"><body>B</body>',
      "> in single quotes": "<html title='<head>' style='$css'><body>B</body>",
      'header element':
          '<html style="$css"><body><header>h</header>B</body></html>',
      'text before html': '\u{feff}\u{feff}<html style="$css"><body>B</body>',
      'element before html': '<title>t</title><html style="$css"><body>B',
      'late head':
          '<html style="$css"><title>t</title><head><meta name="x"></head>'
          '<body>B</body>',
    };
    const Map<String, String> unstyled = <String, String>{
      'body only': '<body class="b">B</body>',
      'fragment': 'B',
      'doctype + body': '<!DOCTYPE html><body class="b">B</body>',
    };
    const String probe =
        '(() => { const s = document.documentElement.style;'
        "return [s.color, s.getPropertyValue('--page-width'), "
        "document.compatMode, document.body.textContent.includes('B'), "
        'typeof window.__fushiEngine]; })()';
    final Map<String, List<Object?>>? results = await open(
      <({String name, String html, List<String> steps})>[
        for (final MapEntry<String, String> shape in <String, String>{
          ...shapes,
          ...unstyled,
        }.entries)
          (name: shape.key, html: served(shape.value), steps: <String>[probe]),
      ],
    );
    if (results == null) return;
    for (final String name in <String>[...shapes.keys, ...unstyled.keys]) {
      expect(results[name], <Object?>[
        <Object?>[
          if (shapes.containsKey(name)) 'rgb(1, 2, 3)' else '',
          '400px',
          'CSS1Compat',
          true,
          'object',
        ],
      ], reason: name);
    }
  }, timeout: const Timeout(Duration(seconds: 150)));
}

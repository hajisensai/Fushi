@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// BUG-3762 / BUG-3765：恶意词典不能在查词弹窗主文档里执行脚本、调原生桥或外联。
///
/// ① 行为级 —— 真 Chrome 里跑生产 `dict-media.js` + `selection.js` + `popup.js`
///    （`popup_dict_sandbox_harness.mjs`）：结构化内容标签白名单、HTML 释义净化、带脚本的
///    释义只进 `sandbox="allow-scripts"` iframe 且只在宿主回专用锁定值后挂载、沙箱发来的
///    无用户激活动作被丢、沙箱伪造的外链即便父页面有激活也不放行、词典 CSS 外部引用被剥、
///    沙箱里点字从被点的那个字起查（BUG-4753，点在字的右半边不落到下一个字）；深色主题下
///    沙箱画布透明（像素级，宿主热切换主题后也是）、沙箱报出第一个高度前静态副本留着；
///    沙箱 srcdoc 里的图片 / 样式表 / 样式表相对 url() 由父侧经 getDictAsset 内联成 data: /
///    `<style>`，不再留 image:// / dictmedia:// 引用（BUG-6132）。
/// ② 源码级 —— 三份 dict-media.js 镜像都不再有主文档执行词典脚本的通路。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  test(
    'dictionary content cannot run script in the popup document',
    () async {
      final String node = runtime.requireNode();
      final Directory temp = Directory.systemTemp.createTempSync(
        'popup-dict-sandbox-',
      );
      try {
        final File payload = File('${temp.path}/scripts.json')
          ..writeAsStringSync(
            jsonEncode(<String, String>{
              'dictMedia': File(
                'assets/popup/dict-media.js',
              ).readAsStringSync(),
              'selection': File('assets/popup/selection.js').readAsStringSync(),
              'popup': File('assets/popup/popup.js').readAsStringSync(),
            }),
          );
        // harness 自带 70 秒总时限（超时报出卡在哪个场景、关 Chrome 再退出）；这里的 80 秒
        // 只兜 node 本身卡死：到点杀进程树，并把已有输出（逐场景进度行）带进失败信息——
        // 以前 `Process.run(...).timeout` 超时只抛 TimeoutException，输出全丢、node 和
        // Chrome 留作孤儿。
        final Process process = await Process.start(node, <String>[
          'test/pages/popup_dict_sandbox_harness.mjs',
          payload.path,
        ]);
        final StringBuffer out = StringBuffer();
        final StringBuffer err = StringBuffer();
        final Future<void> outDone = process.stdout
            .transform(utf8.decoder)
            .forEach(out.write);
        final Future<void> errDone = process.stderr
            .transform(utf8.decoder)
            .forEach(err.write);
        final int? exitCode = await process.exitCode
            .then<int?>((int code) => code)
            .timeout(
              const Duration(seconds: 80),
              onTimeout: () {
                killProcessTree(process);
                return null;
              },
            );
        await Future.wait(<Future<void>>[
          outDone,
          errDone,
        ]).timeout(const Duration(seconds: 5), onTimeout: () => <void>[]);
        expect(
          exitCode,
          0,
          reason:
              '${exitCode == null ? 'node killed after 80 s\n' : ''}$out\n$err',
        );
        expect(
          out.toString(),
          contains('PASS 34 dictionary sandbox scenarios'),
        );
      } finally {
        temp.deleteSync(recursive: true);
      }
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test('BUG-6023：只有导出 Anki 保留随目标系统求值的词典 CSS', () {
    for (final String dir in <String>[
      'assets/popup',
      'assets/browser_extension/vendor',
      '../tools/browser-extension/vendor',
    ]) {
      final String popup = File('$dir/popup.js').readAsStringSync();
      final String media = File('$dir/dict-media.js').readAsStringSync();
      expect(RegExp(r'\bconstructDictCss\(').allMatches(popup), hasLength(1));
      expect(
        popup,
        contains(r'constructDictCss(stripDictCssRemoteRefs(css), dictName, '),
      );
      expect(
        popup,
        contains('__fushiHostedDictCss(stripDictCssRemoteRefs(dictStyle)'),
      );
      expect(
        popup,
        contains('__fushiHostedDictCss(node.raw, desired[i].dictName, theme)'),
      );
      expect(popup, contains('__fushiHostedDictCss(d.raw, d.dictName, theme)'));
      expect(popup, contains('rewriteDictScheme.toString()'));
      expect(
        media,
        contains('constructDictCssUncached(rewriteDictScheme(css, theme)'),
      );
    }
    final String definition = File(
      'assets/popup/definition.js',
    ).readAsStringSync();
    expect(definition, isNot(contains('constructDictCss(')));
    expect(
      definition,
      contains("hostedDictCss(dictCss, dictName, isDark ? 'dark' : 'light')"),
    );
  });

  test(
    'no dict-media.js mirror executes dictionary scripts in the document',
    () {
      const List<String> mirrors = <String>[
        'assets/popup/dict-media.js',
        'assets/browser_extension/vendor/dict-media.js',
        '../tools/browser-extension/vendor/dict-media.js',
      ];
      for (final String path in mirrors) {
        final String source = File(path).readAsStringSync();
        for (final String forbidden in <String>[
          'new Function',
          'function runDictScripts',
          'function createScopedWindow',
        ]) {
          expect(
            source.contains(forbidden),
            isFalse,
            reason:
                '$path must not run dictionary scripts in the popup '
                'document ($forbidden); they belong in the sandbox iframe',
          );
        }
      }
      final String popup = File('assets/popup/popup.js').readAsStringSync();
      expect(popup.contains('runDictScripts('), isFalse);
      expect(
        popup.contains("frame.setAttribute('sandbox', 'allow-scripts');"),
        isTrue,
      );
      expect(
        RegExp(
          r"setAttribute\('sandbox',[^)]*allow-same-origin",
        ).hasMatch(popup),
        isFalse,
        reason:
            'allow-same-origin + allow-scripts lets the frame un-sandbox '
            'itself',
      );
    },
  );
}

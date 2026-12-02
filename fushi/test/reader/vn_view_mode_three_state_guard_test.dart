// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';

/// TODO-909 源码守卫。
///
/// VN 是书籍「第三种 view-mode」（与 `paginated` / `continuous` 并列）。最大结构风险是
/// 「二元假设污染三元」：VN 若被哪里当成 paginated，会静默走错分支。现在 view-mode
/// 是 [ReaderViewMode] 枚举（存储值冻结为 `'paginated'` / `'continuous'` / `'vn'`），
/// 穷举由编译器保证；引擎按 `C.viewMode` 选 mode 工厂，各 mode 的契约由
/// `test/js/reader_engine_modes.test.mjs` 在 jsdom 里逐 mode 核对。本守卫锁住：存储
/// 值只在枚举里出现、没人绕过枚举做裸字符串比较、VN 专属接线在位。
void main() {
  late String settings;
  late String styles;
  late String schema;
  late String webview;
  late String vnScripts;

  setUpAll(() {
    settings = File('lib/src/reader/reader_settings.dart').readAsStringSync();
    styles = File(
      'lib/src/reader/reader_content_styles.dart',
    ).readAsStringSync();
    schema = File(
      'lib/src/settings/settings_schema_reading.dart',
    ).readAsStringSync();
    webview = readReaderSources(
      dart: const <String>[
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
      ],
      engine: const <String>['install', 'wheel_paged'],
    );
    vnScripts = readerEngineFile('mode_vn');
  });

  group('TODO-909 VN view-mode three-state guard', () {
    test('reader_settings exposes the strict three-state discriminator', () {
      expect(
        settings.contains(
          'bool get isContinuousMode => viewMode == ReaderViewMode.continuous;',
        ),
        isTrue,
      );
      expect(
        settings.contains(
          'bool get isVnMode => viewMode == ReaderViewMode.vn;',
        ),
        isTrue,
      );
    });

    test('stored view-mode strings live only in the ReaderViewMode enum', () {
      expect(
        ReaderViewMode.values.map((ReaderViewMode m) => m.storedName).toList(),
        <String>['paginated', 'continuous', 'vn'],
      );
      expect(ReaderViewMode.fromStored('bogus'), ReaderViewMode.paginated);
      expect(ReaderViewMode.fromStored(null), ReaderViewMode.paginated);
      final RegExp bare = RegExp(
        r"""(viewMode|readerViewMode)\s*[!=]=\s*'(continuous|vn|paginated)'""",
      );
      final List<String> offenders = <String>[];
      for (final FileSystemEntity e in Directory(
        'lib',
      ).listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final String code = _stripLineComments(e.readAsStringSync());
        if (bare.hasMatch(code)) offenders.add(e.path);
      }
      expect(offenders, isEmpty, reason: 'compare ReaderViewMode values');
    });

    test('the engine installs the mode chosen by C.viewMode', () {
      final String shell = readerEngineShellScript(ReaderViewMode.vn);
      expect(shell.contains('window.__fushiShells.vn = function(C)'), isTrue);
      final String core = readerEngineFile('core');
      expect(core.contains('window.__fushiShells[name]'), isTrue);
      expect(core.contains('return C.viewMode;'), isTrue);
      // 每种 mode 的 bundle 只装自己的 mode 文件。
      for (final ReaderViewMode mode in ReaderViewMode.values) {
        final String bundle = ReaderEngineBundle.assemble(mode);
        for (final ReaderViewMode other in ReaderViewMode.values) {
          expect(
            bundle.contains('window.__fushiShells.${other.storedName} ='),
            other == mode,
            reason: '${mode.storedName} bundle vs ${other.storedName} shell',
          );
        }
      }
      expect(
        _stripLineComments(webview).contains(
          RegExp(
            r'ReaderEngineBundle\.source\(\s*engineConfig\.viewMode,?\s*\)',
          ),
        ),
        isTrue,
        reason: 'webview must build the engine for the configured mode',
      );
    });

    test(
      'content_styles selects a dedicated VN stage layout (not the paginated '
      'column geometry)',
      () {
        final String code = _stripLineComments(styles);
        expect(
          code.contains('settings.isVnMode'),
          isTrue,
          reason: 'layout selection must branch on isVnMode',
        );
        expect(
          code.contains('_vnLayoutCss('),
          isTrue,
          reason: 'VN must use _vnLayoutCss, not _paginatedLayoutCss',
        );
        final int vnIdx = code.indexOf('settings.isVnMode');
        final int contIdx = code.indexOf('settings.isContinuousMode');
        expect(
          vnIdx >= 0 && contIdx >= 0 && vnIdx < contIdx,
          isTrue,
          reason: 'isVnMode must be checked before isContinuousMode',
        );
        for (final String cls in <String>[
          '.fushi-vn-stage',
          '.fushi-vn-screen',
          '.fushi-vn-content',
          '[data-fushi-visual-novel-unrevealed]',
        ]) {
          expect(
            styles.contains(cls),
            isTrue,
            reason: 'VN stage CSS must define $cls',
          );
        }
      },
    );

    test(
      'TODO-958: _vnLayoutCss centres VN content (no hardcoded width:100%) and '
      'branches on isVertical',
      () {
        final String body = _extractVnLayoutCssBody(styles);
        // The function must actually consume its isVertical parameter so the
        // axis (main vs cross) is taken into account, not ignored as before.
        expect(
          body.contains('isVertical'),
          isTrue,
          reason:
              '_vnLayoutCss must reference isVertical for axis-aware '
              'centering, not ignore it',
        );
        // The .fushi-vn-content block must no longer force a physical full
        // width — that filled the main axis and defeated justify-content:center
        // (台词贴最右). It must constrain with max-width instead. (Note:
        // .fushi-vn-screen legitimately keeps width: 100%, so scope the check
        // to the vn-content block only.)
        final String contentBlock = _extractCssBlock(body, '.fushi-vn-content');
        // Match a *declaration line* of plain `width: 100%` (not `max-width`,
        // and not the explanatory comment text), so the guard is robust against
        // the substring overlap with `max-width: 100% !important;`.
        final RegExp plainWidthDecl = RegExp(
          r'(^|[;{\s])width:\s*100%\s*!important;',
          multiLine: true,
        );
        expect(
          plainWidthDecl.hasMatch(contentBlock),
          isFalse,
          reason:
              '_vnLayoutCss must not hardcode width: 100% on vn-content; '
              'that breaks vertical-rl centering',
        );
        expect(
          contentBlock.contains('max-width: 100% !important;'),
          isTrue,
          reason: 'vn-content must use max-width so flex centring works',
        );
      },
    );

    test('webview passes all live VN preferences into the shell', () {
      expect(
        webview.contains('final bool vnMode = viewMode == ReaderViewMode.vn;'),
        isTrue,
        reason: 'webview must derive VN mode from view-mode',
      );
      expect(
        webview.contains('viewMode: viewMode,'),
        isTrue,
        reason: 'VN mode must reach the engine through ReaderEngineConfig',
      );
      expect(
        _stripLineComments(
          webview,
        ).contains('const int vnRevealSpeedM0ForceZero = 0;'),
        isFalse,
        reason: 'M1 must not force-disable the configured reveal speed',
      );
      expect(
        webview.contains(
          'vnRevealSpeed: vnMode ? s.visualNovelRevealSpeed : 0,',
        ),
        isTrue,
        reason: 'the configured reveal speed must reach the VN shell',
      );
      expect(
        webview.contains(
          'vnClickAdvance: vnMode && s.visualNovelClickAdvance,',
        ),
        isTrue,
        reason: 'blank-tap advance must honor its persisted preference',
      );
      // BUG-1195: blank-tap 不再由 JS 自己 paginate（那会吃掉唯一能唤出控制栏的
      // 手势）。JS 只回传事实，翻页/唤栏由 Dart 判——详见
      // vn_blank_tap_chrome_reveal_bug1195_test.dart。
      expect(
        readerEngineFile(
          'install',
        ).contains("fushiBridge.emit('onVnBlankTap')"),
        isTrue,
        reason: 'VN blank-tap must be routed to Dart, not paginated in JS',
      );
      expect(
        readerEngineFile('install').contains('.blankTapAdvances()'),
        isTrue,
        reason: 'VN blank-tap routing must ask the mode strategy',
      );
      expect(
        readerEngineFile('mode_vn').contains('!!C.vnClickAdvance'),
        isTrue,
        reason: 'VN click-advance flag must be read from the injected config',
      );
    });

    test('settings schema exposes the VN third option', () {
      expect(
        schema.contains('value: ReaderViewMode.vn'),
        isTrue,
        reason: 'view-mode segmented control must offer the VN option',
      );
      expect(
        schema.contains('t.reader_vn'),
        isTrue,
        reason: 'VN option must use the ttu_vn i18n label',
      );
    });

    test('VN scripts install the injected dependencies and the Fushi '
        'restore bridge', () {
      // 文本语义（可匹配白名单 / 归一化）是 core 的同一份，VN 不再内联副本。
      expect(vnScripts, isNot(contains('fushiReaderTextSemantics')));
      expect(vnScripts, contains('return R.textSemantics;'));
      for (final String dep in <String>[
        'global.fushiReaderVnContentStream',
        'global.fushiReaderVnRangeMap',
        'global.fushiReaderMediaSemantics',
      ]) {
        expect(
          vnScripts.contains(dep),
          isTrue,
          reason: 'VN shell must inline $dep',
        );
      }
      // 初次恢复回执与另两个 mode 共用 core 的 R.restoreProtocol（同一份实现）。
      expect(vnScripts, contains('R.restoreProtocol(C)'));
      expect(
        _hasGenerationAwareRestoreCall(readerEngineFile('core')),
        isTrue,
        reason:
            'restore must forward handler + perf snapshot + the '
            'document navigation generation',
      );
      // The live native bridge CALL must be gone (the bridge name may still
      // appear in explanatory comments, so scan comment-stripped code).
      expect(
        _stripLineComments(
          vnScripts,
        ).contains('window.FushiReaderRestore.postMessage('),
        isFalse,
        reason: 'VN must not keep hoshi native restore bridge call',
      );
      expect(
        vnScripts.contains('restoreToCharOffset'),
        isTrue,
        reason: 'VN must support char-offset restore',
      );
      expect(
        vnScripts.contains('screenContainsCharOffset'),
        isTrue,
        reason: 'char-offset restore must use screenContainsCharOffset',
      );
    });
  });
}

/// 提取 `_vnLayoutCss(...) { ... }` 整个函数体（从签名到匹配的右花括号），
/// 用花括号配平避免误截其它函数。
String _extractVnLayoutCssBody(String source) {
  final int sigIdx = source.indexOf('static String _vnLayoutCss(');
  expect(sigIdx >= 0, isTrue, reason: '_vnLayoutCss must exist');
  // 清理 wave2 后签名收敛为单个 record 参数 `(_LayoutCssArgs a) {`（原为
  // `{required ...}` 命名参数表结尾 `}) {`）。两种形状统一按「签名后第一个
  // `) {` 的花括号」定位方法体开括号，不变量（函数体消费 isVertical、
  // vn-content 用 max-width）不受签名形状影响。
  final int paramsEndIdx = source.indexOf(') {', sigIdx);
  expect(paramsEndIdx >= 0, isTrue, reason: '_vnLayoutCss must have a body');
  final int braceIdx = source.indexOf('{', paramsEndIdx + 1);
  expect(braceIdx >= 0, isTrue, reason: '_vnLayoutCss must have a body brace');
  int depth = 0;
  for (int i = braceIdx; i < source.length; i++) {
    final String ch = source[i];
    if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) {
        return source.substring(braceIdx, i + 1);
      }
    }
  }
  fail('_vnLayoutCss body braces are unbalanced');
}

/// 从一段 CSS 文本里提取以 `selector {` 开头的规则块（含选择器到 `}`）。
String _extractCssBlock(String css, String selector) {
  final int selIdx = css.indexOf(selector);
  expect(selIdx >= 0, isTrue, reason: 'CSS must contain $selector block');
  final int braceIdx = css.indexOf('{', selIdx);
  final int endIdx = css.indexOf('}', braceIdx);
  expect(
    braceIdx >= 0 && endIdx >= 0,
    isTrue,
    reason: '$selector block must be well-formed',
  );
  return css.substring(selIdx, endIdx + 1);
}

String _stripLineComments(String source) => maskCommentsAndScriptLines(source);

bool _hasGenerationAwareRestoreCall(String source) {
  return RegExp(
    r"'onRestoreComplete',\s*this\.perfSnapshot\(\),\s*"
    r'C\.navigationGeneration\s*\)',
  ).hasMatch(_stripLineComments(source));
}

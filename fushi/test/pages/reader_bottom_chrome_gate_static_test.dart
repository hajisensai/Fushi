import 'dart:io';

import 'package:test/test.dart';

import 'reader_fushi_page_source_corpus.dart';

/// 阅读器切章/spread 冷开时底栏(bottom chrome)闪烁/延迟出现的回归守卫（源码扫描，
/// 沿用 reader_paginate_lyrics_guard_static_test.dart 的 `_functionSource` 范式）。
///
/// reader 页含真实 `InAppWebView` 平台视图，widget 测试无法挂载整页、无法观测切章
/// 瞬间底栏卸载再挂回的真实帧 —— 故以结构守卫钉死「门控不变式」：
/// - 底栏可见性必须门控在 set-once 的 `_hasEverLoaded`（只置 true、从不复位），不得
///   退回每切章都翻转的 `_readerContentReady`（84f1a22af 主修复，切章不闪）。
///   `_hasEverLoaded` 是阅读位置机 `everReady` 的只读视图，set-once 是位置机的行为
///   （fushi_engine `test/epub/reading_position_machine_test.dart`）。
/// - spread（漫画双页）路径只发 'spreadReady'、不发 'onRestoreComplete'，spreadReady
///   回调必须把它作为这次导航的落地回执（`RestoreSurface.spread`）交给位置机，否则
///   spread 书冷开底栏(有声书条/设置条)要等 8s 恢复看门狗兜底才出现。
///
/// 任一门控退回，对应断言红。
void main() {
  final String src = readReaderPageSource();

  test('bottom chrome visibility is gated on set-once _hasEverLoaded', () {
    // TODO-975：底栏可见门控收敛进 _bottomBarShouldPaint（挤压恒随
    // _hasEverLoaded && _showChrome；悬浮再加 _chromeTransientVisible），_buildBottomChrome
    // 改调它。不变式（钉死在 set-once _hasEverLoaded、不退回每切章翻转的
    // _readerContentReady）必须在 _bottomBarShouldPaint 里成立。
    // BUG-1195：可见性判据本体搬进纯函数 bottomBarVisible（与 VN 空白点分派
    // readerVnBlankTapAction 共用同一套规则，防两边漂开），页里只剩绑定实例字段的
    // 委托。不变式拆成两半各自钉死：① 页把 set-once _hasEverLoaded 喂进去；
    // ② 纯函数里 !hasEverLoaded 仍是硬门。
    final String shouldPaint = _functionSource(
      src,
      '  bool get _bottomBarShouldPaint => bottomBarVisible(',
      '  bool get _anyChromeFloating',
    );
    expect(
      shouldPaint,
      contains('hasEverLoaded: _hasEverLoaded'),
      reason:
          '底栏门控必须用 set-once _hasEverLoaded（切章不翻转），不得退回每切章'
          '翻转的 _readerContentReady → 否则切章瞬间底栏卸载再挂回即闪烁。',
    );
    expect(
      shouldPaint,
      contains('chromeExpanded: _chromeBarsExpanded'),
      reason: '底栏可见性仍须随 _showChrome（经栏关掉闸门 _chromeBarsExpanded）。',
    );
    expect(
      src,
      contains(
        'bool get _chromeBarsExpanded => _showChrome && !_toolbarsHidden;',
      ),
      reason:
          '布局判据 = 用户意图 _showChrome 且栏没被关掉；关栏不得去翻 '
          '_showChrome（它还是 JS 点词门控的镜像）。',
    );
    final String pureGate = _functionSource(
      File(
        'lib/src/reader/reader_chrome_floating.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n'),
      'bool bottomBarVisible(',
      'BUG-1195',
    );
    expect(
      pureGate,
      contains('if (!hasEverLoaded) return false'),
      reason:
          '纯函数里「未冷加载完成 ⇒ 不画」必须是硬门，'
          '否则页侧喂对了参数也拦不住切章闪烁。',
    );
    expect(
      pureGate,
      contains('if (floating) return transientVisible'),
      reason:
          '悬浮态只随 transientVisible，不读挤压态的 chromeExpanded '
          '（残留 false 会把悬浮底栏钉死在永远唤不出，2026-09-13）。',
    );
    final String buildChrome = _functionSource(
      src,
      '  Widget _buildBottomChrome()',
      '  Widget _buildAudiobookBar()',
    );
    // 歌词覆盖层在场时底栏额外停画（`_lyrics.mode || ...`），但收敛门控本身必须
    // 仍是不画分支的判据之一。
    expect(
      RegExp(
        r'if \((?:_lyrics\.mode \|\| )?!_bottomBarShouldPaint\) \{\s*'
        r'return const SizedBox\.shrink\(\);',
      ).hasMatch(buildChrome),
      isTrue,
      reason: '_buildBottomChrome 必须经收敛后的 _bottomBarShouldPaint 门控可见性。',
    );
    // popupBottomReserve 经 _bottomChromeReserve（含 _hasEverLoaded && _showChrome
    // 占位判据 + 悬浮归零），不得退回 _readerContentReady。
    expect(
      src,
      contains('barOccupiesLayout: _hasEverLoaded && _chromeBarsExpanded'),
      reason:
          'popupBottomReserve / _bottomChromeReserve 必须与底栏同门控在 '
          '_hasEverLoaded，不得用 _readerContentReady。',
    );
  });

  test(
    'spread (manga) cold-open marks _hasEverLoaded so bottom bar is not delayed',
    () {
      final String spread = _functionSource(
        src,
        'void _acceptSpreadReady({required int reportedGeneration}) {',
        '\n  }\n',
      );
      expect(
        spread.replaceAll(RegExp(r'\s+'), ''),
        contains(
          'RestoreCompleted(reportedGeneration:reportedGeneration,'
          'surface:RestoreSurface.spread,',
        ),
        reason:
            "spread 路径只发 'spreadReady' 不发 'onRestoreComplete'，必须在此把落地"
            '回执交给位置机，否则 spread 书冷开底栏要等 8s 看门狗才出现。',
      );
    },
  );

  test(
    '_hasEverLoaded is set-once (no reset to false except its declaration)',
    () {
      // 页面里它只是位置机 everReady 的只读视图，没有任何赋值语句（编译器保证别处
      // 写不了）；set-once 本身是位置机的行为测。
      expect(
        src,
        contains('bool get _hasEverLoaded => _position.state.everReady;'),
      );
      expect(
        RegExp(r'_hasEverLoaded\s*=[^=>]').allMatches(src).length,
        0,
        reason: '_hasEverLoaded 不得有任何赋值语句（复位会让切章底栏重新闪烁）。',
      );
    },
  );
}

/// 截取 [source] 中从 [start] 标记到下一个 [end] 标记之间的片段（含函数体）。
String _functionSource(String source, String start, String end) {
  final int startIndex = source.indexOf(start);
  expect(startIndex, isNonNegative, reason: 'Missing start marker: $start');
  final int endIndex = source.indexOf(end, startIndex + start.length);
  expect(endIndex, isNonNegative, reason: 'Missing end marker: $end');
  return source.substring(startIndex, endIndex);
}

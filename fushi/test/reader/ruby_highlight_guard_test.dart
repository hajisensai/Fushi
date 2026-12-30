import 'dart:io';

import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';

/// BUG-110 回归守卫（源码扫描；`::highlight` 在真 WebView 内的 ruby 渲染 headless
/// 不可跑，故守结构契约）。
///
/// 现象：竖排书里有声书跟随高亮 / 查词高亮在带振假名（`<ruby>`）的字上出现一条
/// 深色横带遮住文字一部分。真机 `getClientRects` 证实：竖排下 `::highlight()` 把
/// `<ruby>` 基字矩形**重复绘制**（同一矩形出现两次），两层半透明背景叠加 → 变深。
///
/// 修复（移植 Hoshi-Reader-Android）：cue / 选区里位于 `<ruby>` 内的节点**不放进
/// `::highlight` range**，改把 `<ruby>` 元素本身收集起来、高亮时加 class
/// （`fushi-sasayaki-ruby-active` / `fushi-selection-ruby-active`），背景画在元素上
/// 只画一遍；sasayaki 普通文字包 `.fushi-sasayaki-cue` span 画同宽窄条。清除时
/// 移除 class / active，reset 时 unwrap。
///
/// 谁把 ruby 节点放回 `::highlight` range（删掉 rubyForNode 分流 / ruby class），
/// 本测试红。
void main() {
  final String pagination = readReaderSources(
    dart: const <String>['lib/src/reader/reader_pagination_scripts.dart'],
    engine: const <String>['core', 'mode_paginated', 'mode_continuous'],
  );
  final String selection = readReaderSources(
    dart: const <String>['lib/src/reader/reader_selection_scripts.dart'],
    engine: const <String>['selection', 'long_press_drag'],
  );
  final String styles = File(
    'lib/src/reader/reader_content_styles.dart',
  ).readAsStringSync();

  group('BUG-110 ruby 高亮改元素 class（消竖排深色带）', () {
    test('sentenceAudioHighlight：ruby 节点分流出 ::highlight，改加 ruby class', () {
      expect(
        pagination,
        contains('cueRubyElements'),
        reason:
            'sentenceAudioHighlight 须用 cueRubyElements 单独存 <ruby> 元素，不混进 ::highlight range',
      );
      expect(
        pagination,
        contains('rubyForNode'),
        reason: '须用 rubyForNode 判定节点是否在 <ruby> 内以分流',
      );
      expect(
        pagination,
        contains('fushi-sentence-audio-ruby-active'),
        reason:
            'sentenceAudioHighlight 的 ruby 元素须用 class fushi-sentence-audio-ruby-active 高亮（单次绘背景）',
      );
    });

    test('selection：ruby 节点分流出 ::highlight，改加 ruby class', () {
      expect(
        selection,
        contains('rubyForNode'),
        reason: '查词高亮须用 rubyForNode 分流 <ruby> 内节点',
      );
      expect(
        selection,
        contains('fushi-selection-ruby-active'),
        reason: '查词的 ruby 元素须用 class fushi-selection-ruby-active 高亮',
      );
      expect(
        selection,
        contains('clearSelectionRubyHighlights'),
        reason: '清除选区时须移除 ruby class，避免残留',
      );
    });

    test('CSS：两个 ruby-active class 都有背景规则', () {
      expect(
        styles,
        contains('ruby.fushi-sentence-audio-ruby-active'),
        reason: 'reader CSS 须给 ruby.fushi-sentence-audio-ruby-active 设背景',
      );
      expect(
        styles,
        contains('ruby.fushi-selection-ruby-active'),
        reason: 'reader CSS 须给 ruby.fushi-selection-ruby-active 设背景',
      );
    });

    test('sentenceAudioHighlight：普通正文也不用 ::highlight，改由 cue span 画窄条', () {
      expect(
        pagination.contains("CSS.highlights.set('fushi-sentence-audio'"),
        isFalse,
        reason: 'sentenceAudioHighlight 普通正文不能再走 CSS Highlight；竖排下它会按行盒刷宽背景',
      );
      final String applyBody = methodBody(
        pagination,
        'applySentenceAudioCues: function(cues)',
        lexicon: SourceLexicon.js,
      );
      expect(
        applyBody,
        contains("wrapper.className = 'fushi-sentence-audio-cue'"),
        reason: 'CSS Highlight 支持时普通正文也要包 cue span，才能用 CSS 画 1em 窄条',
      );
      // BUG-3432：逐句包裹整段放进 withLiveRangeBatch 的回调里（整批只读一次原生选区），
      // 回调内经 `var self = this` 访问阅读器，所以写入点可以是 this. 或 self.；两种写法
      // 都必须是同一个 reader 的 cueWrappers 按 cue id 存 wrappers。
      final bool usesThis = applyBody.contains(
        'this.cueWrappers.set(id, wrappers)',
      );
      final bool usesSelf = applyBody.contains(
        'self.cueWrappers.set(id, wrappers)',
      );
      expect(
        usesThis || usesSelf,
        isTrue,
        reason: 'cue span 必须按 cue id 保存，播放切句时才能只激活当前句',
      );
      if (usesSelf) {
        expect(
          applyBody,
          contains('var self = this;'),
          reason: 'self.cueWrappers 必须就是阅读器自己的 cueWrappers（self 绑定到 this）',
        );
      }
    });
  });

  // BUG-125（取代 BUG-123 的 rt 遮罩）：旧方案用不透明背景色遮住选区 active ruby 的
  // <rt>，但竖排 jukugo ruby 的振假名盒压在基字右缘上（实测 base 21→91px、rt 76→107px），
  // 不透明遮罩盖在已绘好的基字之上 → 连基字右缘一起抹掉。改用「查词高亮预合成成不透明色
  // + priority 叠在音频之上」：无重叠区与半透明像素一致，重叠区覆盖音频灰层 → 单层、
  // 查词优先、无双重高亮，且不再抹任何字。无头 Chromium 复现+验证；这里守 CSS/JS 结构契约。
  group('BUG-125 查词高亮不抹字 + 与音频重叠不双重高亮', () {
    test('CSS：删掉旧的 <rt>/<rp> 不透明遮罩（会抹基字右缘）', () {
      // 拍板台 -8azTfJh_v 起允许一条只管字色的 rt 规则（查词高亮文字色换了 ruby 的字色时，
      // 让不在窄条底色上的振假名留原色）；任何给 rt 铺底色的规则仍禁止。
      const String rtSelector = 'ruby.fushi-selection-ruby-active > rt';
      final DartSource dart = DartSource(styles);
      final String rule = dart.code(dart.initializer('selectionRubyTextCss'));
      expect(rule, contains(rtSelector));
      expect(
        rtSelector.allMatches(styles).length,
        rtSelector.allMatches(rule).length,
        reason: '所有 rt/rtc 样式都必须纳入背景检查',
      );
      expect(rule, isNot(contains('background')));
      expect(
        styles.contains('ruby.fushi-selection-ruby-active > rp'),
        isFalse,
        reason: 'rp 遮罩同样删除',
      );
    });

    test('CSS：查词高亮用预合成的不透明色（composeOpaqueColor）', () {
      expect(
        styles,
        contains('composeOpaqueColor'),
        reason: '查词高亮须用合成到背景色的不透明色，重叠区才能覆盖音频层',
      );
      expect(
        styles,
        contains('selectionOpaque'),
        reason: 'css() 须算出 selectionOpaque 并用于查词高亮各处',
      );
      // 窄条层画底色。::highlight 只保留字色，避免文字盒上重复绘制。
      void checkBackground(String selector, String value) {
        final String header = '\n$selector {';
        expect(header.allMatches(styles), hasLength(1));
        final int start = styles.indexOf(header);
        final int end = styles.indexOf('}', start);
        final int background = styles.indexOf('background-color:', start);
        expect(background, inInclusiveRange(start, end - 1));
        expect(
          styles.startsWith('background-color: $value;', background),
          isTrue,
          reason: selector,
        );
        expect(
          styles.indexOf('background-color:', background + 1),
          isNot(inInclusiveRange(start, end - 1)),
        );
      }

      checkBackground('::highlight(fushi-selection)', 'transparent');
      checkBackground(
        'fushi-hl-lane[data-hl="fushi-selection"]',
        r'$selectionOpaque',
      );
    });

    test('CSS：查词+音频同 ruby 重叠时用双类特异性让查词胜出', () {
      expect(
        styles,
        contains(
          'ruby.fushi-selection-ruby-active.fushi-sentence-audio-ruby-active',
        ),
        reason: '同一 ruby 带两 class 时须有双类规则让查词不透明色胜出（查词优先）',
      );
    });

    test('JS：查词 Highlight 设 priority=1 叠在音频(默认0)之上', () {
      expect(
        selection.replaceAll(' ', '').contains('priority=1'),
        isTrue,
        reason: '查词 ::highlight 须 priority=1，否则音频可能压在其上致重叠区混色',
      );
    });
  });
}

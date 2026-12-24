// 覆盖边界（勿误读）：本文件只验 reader 侧 JS 载荷的**语义**——生成函数返回的那个字符串
// 里有什么、行为契约对不对。它证明不了这个载荷真的被拼进最终注入 WebView 的 setup 脚本。
// 「装配完整性」（每个引擎文件都按 manifest.json 装进该 view mode 的注入脚本）由
// test/reader/reader_engine_bundle_test.dart 集中守——清单与磁盘不一致、某个 mode
// 少装 / 多装一个模块都会立刻转红，本文件不会。
// 改这里前先分清你要锁的是语义还是注入，别在本文件里重造装配断言。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';

import '../helpers/source_guard.dart';
import 'reader_fushi_page_source_corpus.dart';

/// BUG-300 source guard：有声书文字跟随高亮在阅读器里不显示，根因是 reader 的
/// `_prepareSentenceAudioCuesJson` 手写内联循环构造给 JS 的 sasayaki cue payload 时
/// 漏了 cue 原文 `text` 字段 —— JS `collectSasayakiCueRanges`（BUG-060 改造）必须
/// 用 `cue.text` 在实时 DOM 里就近重定位高亮，缺 text 时只能按错位的提示偏移回落，
/// 高亮落空。修复改为直接复用 `AudiobookBridge.buildSasayakiPayload`（必含 text），
/// 与有声书桥接路径共用同一份 payload 契约。
///
/// 行为驱动需要真 InAppWebView + 平台视图（headless 不可用），故此处锁定调用点
/// 不变量：① reader 路径复用 buildSasayakiPayload；② buildSasayakiPayload 必含
/// `'text': cue.text`。撤修复（退回手写漏 text 的内联 payload）会让本守卫转红。
void main() {
  final String readerSrc = readReaderPageSource();
  final String bridgeSrc = File(
    'lib/src/media/audiobook/audiobook_bridge.dart',
  ).readAsStringSync();

  /// 截取 _prepareSentenceAudioCuesJson 方法体：从其签名到下一个方法
  /// _prepareAudiobookBridge 之前（reader 文件里这两个方法相邻）。
  final int prepStart = readerSrc.indexOf(
    'Future<String?> _prepareSentenceAudioCuesJson() async {',
  );
  final int injectStart = readerSrc.indexOf(
    '_prepareAudiobookBridge() async {',
  );

  test('方法边界可定位（防止守卫因重命名而失效）', () {
    expect(prepStart, greaterThanOrEqualTo(0));
    expect(injectStart, greaterThan(prepStart));
  });

  test('_prepareSentenceAudioCuesJson 走桥接层的 payload 构造（含 text 的契约）', () {
    // reader 取本章 payload 走挂在整书 cue 列表上的派生索引
    // （AudiobookBridge.sentenceAudioCueIndexFor(...).payloadFor(章)）；它与
    // buildSentenceAudioPayload 共用同一个单条构造函数，见下一条。
    final String body = methodBody(
      readerSrc,
      'Future<String?> _prepareSentenceAudioCuesJson() async {',
    );
    expect(
      body.contains('AudiobookBridge.sentenceAudioCueIndexFor('),
      isTrue,
      reason: 'reader 必须走桥接层的 payload 构造，确保 payload 带 cue 原文 text',
    );
    expect(body.contains(').payloadFor(_currentChapter)'), isTrue);
  });

  test('索引与 buildSentenceAudioPayload 共用同一个单条构造函数', () {
    expect(
      RegExp(
        r'_sentenceAudioPayloadEntry\(cue, frag\)',
      ).allMatches(bridgeSrc).length,
      2,
      reason: 'payload 单条只许有一处构造（字段契约不分叉）：两条路径各调一次',
    );
    final int entryStart = bridgeSrc.indexOf(
      'static Map<String, dynamic> _sentenceAudioPayloadEntry(',
    );
    expect(entryStart, greaterThanOrEqualTo(0));
    expect(
      bridgeSrc.indexOf("'text': cue.text", entryStart),
      greaterThan(entryStart),
    );
    expect(
      RegExp(r"'text': cue\.text").allMatches(bridgeSrc).length,
      1,
      reason: '别处不得再手写一份 payload map',
    );
  });

  test('_prepareSentenceAudioCuesJson 不再手写内联 payload map（会漏 text）', () {
    final String body = methodBody(
      readerSrc,
      'Future<String?> _prepareSentenceAudioCuesJson() async {',
    );
    expect(
      body.contains('payload.add(<String, dynamic>{'),
      isFalse,
      reason: '手写内联 payload 历史上漏了 text 字段（BUG-300），必须复用纯函数',
    );
  });

  test('buildSentenceAudioPayload 的 payload 契约必含 cue 原文 text', () {
    final int start = bridgeSrc.indexOf(
      'static List<Map<String, dynamic>> buildSentenceAudioPayload(',
    );
    expect(start, greaterThanOrEqualTo(0));
    final String body = bridgeSrc.substring(start);
    expect(
      body.contains("'text': cue.text"),
      isTrue,
      reason:
          'JS collectSentenceAudioCueRanges 靠 cue.text 在实时 DOM 重定位高亮（BUG-060/300）',
    );
  });
  group('BUG-300 机制验证：缺 text(needle 空) 无法定位高亮', () {
    // ReaderPaginationScripts.resolveCueNormStartsForTesting 是 JS
    // collectSasayakiCueRanges 定位算法的纯 Dart 影子（同算法）。这里端到端验证
    // BUG-300 根因：reader payload 缺 cue 原文 text 时，JS needle 为空 → 无法在
    // 实时 DOM 就近重定位，只能落到「匹配坐标系」的错位提示偏移；带 text 时能
    // 自愈到真实渲染位置。两坐标系前部相差 2 字（ＸＹ），提示仍说旧偏移。
    const String domFull = 'ＸＹあいうえおかきくけこさしすせそ'; // 真实「かきくけこ」在 7

    test('带 text(needle 非空)：自愈到真实 DOM 位置 7（高亮落对）', () {
      final List<int> out =
          ReaderPaginationScripts.resolveCueNormStartsForTesting(
            fullNorm: domFull,
            cues: const <SentenceAudioCueHint>[
              SentenceAudioCueHint(needle: 'かきくけこ', hint: 5, length: 5),
            ],
          );
      expect(out.single, 7, reason: '带 cue 原文 needle 时按实时 DOM 重定位到真实位置 7');
    });

    test('缺 text(needle 空)：只能落到错位提示偏移 5（高亮落错/落空）', () {
      final List<int> out =
          ReaderPaginationScripts.resolveCueNormStartsForTesting(
            fullNorm: domFull,
            cues: const <SentenceAudioCueHint>[
              // 模拟 reader 旧 payload：无 text → needle 空，仅有 start 提示 5。
              SentenceAudioCueHint(needle: '', hint: 5, length: 5),
            ],
          );
      expect(out.single, 5, reason: 'needle 空时无法重定位，落到错位提示 5 ≠ 真实 7，即高亮错位/落空');
      expect(out.single == 7, isFalse, reason: 'BUG-300：缺 text 永远到不了真实渲染位置');
    });
  });
}

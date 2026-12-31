import 'package:analyzer/dart/ast/ast.dart' show SwitchMember;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-455 守卫：阅读器查词弹窗顶栏「收藏句子」读 `currentMediaSource.currentSentence`，
/// 为空就误报「未选择句子」(no_sentence_selected)。tap 查词走 `_handleTextSelected` 已
/// 写穿 currentSentence（TODO-956 + resolveCurrentSentenceText 非空契约），但 **右键 /
/// 原生菜单「查词」** 两条路径直接调 `searchDictionaryResult`，绕过 `_handleTextSelected`，
/// 从不写 currentSentence —— 弹窗顶栏照样有收藏星，于是读到默认空串误报。
///
/// 这俩路径与右键「导出片段」(`_exportAudiobookClipFromSelection`) 同样从原生选区出发，
/// 必须共享同一套「原生选区 → 查词状态」解析（[_fillLookupStateFromNativeSelection]），
/// 把 currentSentence / cue / 选区缓存填成与 tap 路径等价，再弹查词。这份源码守卫锁死接线，
/// 防回归（整页 WebView 不便 mount，行为契约的纯函数部分由
/// reader_selection_scripts_test.dart 的 resolveCurrentSentenceText 覆盖）。
void main() {
  final DartSource chrome = DartSource.file(
    'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
  );

  test('存在共享 helper：原生选区写穿 currentSentence（非空契约）', () {
    expect(
      chrome.bodyCode('_fillLookupStateFromNativeSelection'),
      contains('_fillLookupStateFromSelectionData('),
    );
    expect(
      chrome.bodyCode('_fillLookupStateFromSelectionData'),
      contains('_applyLookupStateFromSelectionData(data)'),
    );
    final String body = chrome.bodyCode('_applyLookupStateFromSelectionData');
    expect(
      body.contains('setCurrentSentence'),
      isTrue,
      reason: 'helper 必须写 currentSentence',
    );
    expect(
      body.contains('resolveCurrentSentenceText'),
      isTrue,
      reason: 'helper 必须用非空契约（句子优先、退回选中词）',
    );
  });

  test('Windows 右键「查词」先把原生选区写穿 currentSentence 再弹查词', () {
    final String block = chrome.code(
      nodesOf<SwitchMember>(
        chrome.body('_showReaderTextContextMenu'),
      ).singleWhere((m) => m.toSource().startsWith("case 'search':")),
    );
    expect(
      block.contains('_fillLookupStateFromNativeSelection'),
      isTrue,
      reason: '右键查词必须先把原生选区解析进查词状态',
    );
    expect(block.contains('searchDictionaryResult'), isTrue);
    // 句级解析失败（helper 返回 null）也要满足契约：退回 selectedText。
    expect(
      block.contains('setCurrentSentence'),
      isTrue,
      reason: '解析失败时退回 selectedText，仍保证 currentSentence 非空',
    );
  });

  test('移动端原生菜单「查词」也经共享 helper 写穿 currentSentence', () {
    // ContextMenuItem(id:1, title: t.search) 的 action —— 切到下一个 ContextMenuItem。
    final DartSource web = DartSource.file(
      'lib/src/pages/implementations/reader_fushi/webview.part.dart',
    );
    final String block = web.code(
      callsNamed(web.units.single, 'ContextMenuItem').singleWhere(
        (c) => namedArgumentOf(c, 'title')?.toSource() == 't.search',
      ),
    );
    expect(
      block.contains('_fillLookupStateFromNativeSelection'),
      isTrue,
      reason: '移动端原生「查词」也必须把原生选区写进查词状态',
    );
    expect(block.contains('searchDictionaryResult'), isTrue);
    expect(
      block.contains('setCurrentSentence'),
      isTrue,
      reason: '解析失败时退回选中文本，保证 currentSentence 非空',
    );
  });

  test('导出片段路径复用同一 helper（无重复的原生选区解析）', () {
    // _exportAudiobookClipFromSelection 不再自己解析 native selection JSON，
    // 而是复用共享 helper —— 避免两套解析漂移。
    final String body = chrome.bodyCode('_exportAudiobookClipFromSelection');
    expect(
      body.contains('_fillLookupStateFromNativeSelection'),
      isTrue,
      reason: '导出路径必须复用共享 helper',
    );
  });
}

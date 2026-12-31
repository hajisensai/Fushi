import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show IfStatement, Statement;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// BUG-4824：点词查词的选区状态（选区 / 句子范围、音频坐标选区、所属章号）原先写在
/// `await _runLookupAndHighlight` 之后，而 currentSentence / 句偏移 / cue 写在之前。
///
/// - 查词在飞时这组字段是「新句子 + 新 cue + 旧选区范围」的混合态；
/// - `_runLookupAndHighlight` 没有代际守卫，连点两个词时先点那次的尾段会在后点那次
///   之后落下，留下与弹窗不符的范围（收藏 / 制卡 / 片段导出都读它）。
///
/// 修法是结构性的：整组字段只有一个**同步**写点 `_applyLookupStateFromSelectionData`
/// （拖选菜单 / 原生选区经 `_fillLookupStateFromSelectionData` 也走它），点词在 await
/// 之前调它，await 之后不再写。G6 起选区快照本身归 `ReaderSelectionController`，字段
/// 只能经它的同步写方法改（`adoptSelectionData` / `adoptLyricsTap` /
/// `adoptLyricsFragment` / `clear`），每个写方法一次写齐整组并换插图令牌。时序本身只有
/// 真 WebView 上才跑得出来，这里钉住让时序成立的几件事：写点同步、点词在 await 前调、
/// await 后没有尾段、写方法清图。
void main() {
  final String lookup = File(
    'lib/src/pages/implementations/reader_fushi/lookup.part.dart',
  ).readAsStringSync();
  final String chrome = File(
    'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
  ).readAsStringSync();
  final String controller = maskComments(
    File(
      'lib/src/pages/implementations/reader_fushi/controllers/reader_selection_controller.dart',
    ).readAsStringSync(),
  );

  const String applySignature =
      'void _applyLookupStateFromSelectionData(ReaderSelectionData data) {';

  /// 页面里改写选区快照的全部入口（快照字段是 controller 私有的，页面只能经这些调用写）。
  const List<String> snapshotWrites = <String>[
    '_selection.adoptSelectionData(',
    '_selection.adoptLyricsTap(',
    '_selection.adoptLyricsFragment(',
    '_selection.clear(',
    '_selection.adoptImages(',
  ];

  bool writesSnapshot(String code) =>
      snapshotWrites.any((String w) => code.contains(w));

  bool assigns(String code, String field) => RegExp(
    r'(?<![A-Za-z0-9_$])' + RegExp.escape(field) + r'\s*(\?\?)?=(?!=)',
  ).hasMatch(code);

  group('ReaderSelectionController：快照写方法', () {
    test('写方法全部同步，一次写齐整组字段', () {
      for (final String sig in <String>[
        'void clear() {',
        'void adoptSelectionData(',
        'void adoptLyricsTap(ReaderSelectionData data) {',
        'void adoptLyricsFragment({',
      ]) {
        final String body = methodBody(controller, sig);
        expect(containsIdentifier(body, 'await'), isFalse, reason: sig);
      }
      final String adopt = methodBody(controller, 'void adoptSelectionData(');
      for (final String field in <String>[
        '_sentenceOffset',
        '_selectionRange',
        '_sentenceRange',
        '_sectionIndex',
      ]) {
        expect(assigns(adopt, field), isTrue, reason: '$field 必须在写点里赋值');
      }
      expect(adopt, contains('_adoptMatchable(data);'));
      expect(adopt, contains('_sectionIndex = sectionIndex;'));
    });

    test('每个重写 / 清空快照的写方法都清图并换令牌', () {
      for (final String sig in <String>[
        'void clear() {',
        'void adoptSelectionData(',
        'void adoptLyricsTap(ReaderSelectionData data) {',
      ]) {
        expect(
          methodBody(controller, sig),
          contains('_resetImages();'),
          reason: '$sig 要作废上一次选区的插图',
        );
      }
      final String reset = methodBody(controller, 'void _resetImages() {');
      expect(reset, contains('_imagesOwner = Object();'));
      expect(
        compactCode(reset),
        contains('_images=const<({intnormOffset,Uint8Listbytes})>[];'),
      );
    });

    test('抽图结果只在令牌仍是发起时那个才写回', () {
      final String adopt = methodBody(
        controller,
        'bool adoptImages(Object owner, ReaderSelectionImages images) {',
      );
      final int guard = adopt.indexOf(
        'if (!identical(owner, _imagesOwner)) return false;',
      );
      expect(guard, isNonNegative);
      expect(adopt.indexOf('_images = images;'), greaterThan(guard));
    });
  });

  group('_applyLookupStateFromSelectionData：唯一写点', () {
    final String code = maskComments(methodBody(chrome, applySignature));

    test('是同步函数：没有 await，返回 void', () {
      expect(
        containsIdentifier(code, 'await'),
        isFalse,
        reason: '往写点里加 await 就把「await 之前一次写齐」的保证拆了',
      );
      expect(
        maskComments(chrome),
        isNot(contains('Future<void> $applySignature')),
      );
    });

    test('一次写齐整组选区状态', () {
      expect(code, contains('setCurrentSentence('));
      expect(
        code,
        contains('ReaderSelectionScripts.resolveCurrentSentenceText('),
      );
      expect(
        code,
        contains('_audiobook.lookupCue = _cueForSelectionData(data);'),
      );
      // 章号快照取自 cue 定下之后的 _lookupSectionIndex。
      final String compact = code.replaceAll(RegExp(r'\s+'), '');
      final int adopt = compact.indexOf(
        '_selection.adoptSelectionData(data,sectionIndex:_lookupSectionIndex,'
        'lyricsSelection:_lyricsSelectionFor(data),);',
      );
      expect(adopt, isNonNegative);
      expect(
        adopt,
        greaterThan(
          compact.indexOf('_audiobook.lookupCue=_cueForSelectionData(data);'),
        ),
      );
    });

    test('歌词点词、关弹窗同样清图并作废在途抽图', () {
      final String handler = maskComments(
        methodBody(lookup, 'Future<void> _handleTextSelected('),
      );
      final int lyricsStart = handler.indexOf('if (_lyrics.mode) {');
      expect(lyricsStart, isNonNegative);
      final int reset = handler.indexOf(
        '_selection.adoptLyricsTap(data);',
        lyricsStart,
      );
      expect(reset, isNonNegative, reason: '歌词分支不经正文写点，要自己写快照');
      expect(
        reset,
        lessThan(handler.indexOf('await ', lyricsStart)),
        reason: '在歌词分支第一个 await 之前清',
      );
      final String page = File(
        'lib/src/pages/implementations/reader_fushi_page.dart',
      ).readAsStringSync();
      expect(
        maskComments(methodBody(page, 'void clearDictionaryResult() {')),
        contains('_selection.clear();'),
      );
    });
  });

  group('_fillLookupStateFromSelectionData：拖选 / 原生选区走同一个写点', () {
    final String code = maskComments(
      methodBody(chrome, 'Future<void> _fillLookupStateFromSelectionData('),
    );

    test('先同步写状态，再按需抽图', () {
      final int apply = code.indexOf(
        '_applyLookupStateFromSelectionData(data);',
      );
      expect(apply, isNonNegative);
      final int firstAwait = code.indexOf('await ');
      expect(firstAwait, greaterThan(apply));
      expect(code, contains('if (!extractNativeImages) return;'));
    });

    test('抽图前取令牌，抽完经令牌写回', () {
      // 抽图期间点了另一个词 / 关了弹窗：那边刚清掉的图不得被旧选区的结果盖回。
      final int owner = code.indexOf(
        'final Object owner = _selection.imagesOwner;',
      );
      final int extract = code.indexOf('await _extractSelectionClipImages();');
      final int write = code.indexOf('_selection.adoptImages(owner, images);');
      expect(owner, isNonNegative);
      expect(
        owner,
        greaterThan(code.indexOf('_applyLookupStateFromSelectionData(data);')),
      );
      expect(extract, greaterThan(owner));
      expect(write, greaterThan(extract));
    });

    test('自己不再各写一份选区快照', () {
      final String withoutImages = code.replaceAll(
        '_selection.adoptImages(',
        '',
      );
      expect(writesSnapshot(withoutImages), isFalse);
    });
  });

  group('点词查词（_handleTextSelected 正文分支）', () {
    final DartSource dart = DartSource(lookup);
    final scope = dart.body('_handleTextSelected');
    final lyrics = nodesOf<IfStatement>(
      scope,
    ).singleWhere((s) => s.expression.toSource() == '_lyrics.mode');
    final String lyricsBlock = dart.code(lyrics);
    final statements = nodesOf<Statement>(scope).where(
      (s) => s.offset >= lyrics.end && (s.parent?.offset ?? 0) < lyrics.end,
    );
    final String body = statements.map(dart.code).join('\n');

    test('切得到正文分支', () {
      expect(lyrics.offset, isNonNegative);
      expect(lyricsBlock.trimRight(), endsWith('}'));
      expect(body, contains('await _runLookupAndHighlight('));
    });

    test('await 查词之前经唯一写点写齐状态', () {
      final int apply = body.indexOf(
        '_applyLookupStateFromSelectionData(data);',
      );
      final int run = body.indexOf('await _runLookupAndHighlight(');
      expect(apply, isNonNegative);
      expect(run, greaterThan(apply));
      expect(
        body.indexOf('await ') < apply,
        isFalse,
        reason: '写点之前正文分支不得有 await',
      );
      // 顺序：写点 → 续播 cue → cue 文本覆盖 currentSentence → 查词。
      final int restart = body.indexOf(
        '_audiobook.rememberLookupRestartCue();',
      );
      final int sync = body.indexOf('_syncCueSentence();');
      expect(restart, greaterThan(apply));
      expect(sync, greaterThan(restart));
      expect(run, greaterThan(sync));
    });

    test('await 之后没有选区状态的尾段', () {
      final call = callsNamed(
        scope,
        '_runLookupAndHighlight',
      ).singleWhere((c) => c.offset >= lyrics.end);
      final String tail = statements
          .where((s) => s.end > call.offset)
          .map(dart.code)
          .join('\n');
      expect(
        writesSnapshot(tail),
        isFalse,
        reason: '快照在 await 之后写 = 先点的那次能盖掉后点的那次',
      );
      expect(assigns(tail, '_audiobook.lookupCue'), isFalse);
      expect(containsIdentifierCall(tail, 'setCurrentSentence'), isFalse);
      expect(
        tail,
        contains('_checkFavoriteStatus();'),
        reason: '收藏态查询读这些缓存，留在写入之后',
      );
    });

    test('正文分支不再各抄一份快照写入', () {
      expect(writesSnapshot(body), isFalse, reason: '快照只在写点里写');
    });

    test('歌词分支不并入：仍自己写（坐标来自 cue fragment）', () {
      expect(
        containsIdentifierCall(
          lyricsBlock,
          '_applyLookupStateFromSelectionData',
        ),
        isFalse,
      );
      expect(lyricsBlock, contains('_selection.adoptLyricsFragment('));
      expect(lyricsBlock, contains('sectionIndex: frag.sectionIndex,'));
      expect(lyricsBlock, contains('setCurrentSentence('));
      expect(lyricsBlock, contains('_selection.adoptLyricsTap(data);'));
    });
  });
}

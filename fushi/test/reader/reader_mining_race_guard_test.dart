import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// TODO-644 / BUG-357 回归守卫：制卡并发 race（句子/cue 句 + 加粗偏移错配）。
///
/// 两条不变量必须保持，否则 race 复发：
/// 1. `_prepareMiningContext` 在第一个 await（`extractAudioSegment`，让出事件循环数百
///    ms）**之前**把所有要进 [AnkiMiningContext] 的共享可变成员快照成局部 final；await
///    之后不得再读 `currentCueSentence` / 选区快照句偏移 `_selection.sentenceOffset`（否则并发查词改写后，
///    第一张卡读到第二个词的值）。
/// 2. `onMineFromPopup` / `onUpdateFromPopup` 经制卡串行队列执行，杜绝快速连制两张卡时
///    两次 prepare→mine 在 await 处交错。
/// 去掉每行 `//` 之后的内容（足以避免说明性注释里出现的标识符被源码守卫误命中；
/// 字符串字面量里的 `//` 在本文件扫描的目标区域不出现，无需更复杂的词法分析）。
String _stripLineComments(String code) => maskCommentsAndScriptLines(code);

void main() {
  late String source;
  late String prepareBody;
  late String preAwait;
  late String postAwait;

  setUpAll(() {
    source = readReaderPageSource();

    // 签名带可选的「高级制卡」覆盖项参数（#2150），按声明前缀定位，不钉参数表。
    prepareBody = methodBody(source, '_prepareMiningContext({');
    const String extractAnchor =
        'await TtsChannel.instance.extractAudioSegment';
    final List<String> parts = prepareBody.split(extractAnchor);
    expect(
      parts.length,
      greaterThanOrEqualTo(2),
      reason: 'extractAudioSegment await 必须在 _prepareMiningContext 函数体内。',
    );
    preAwait = parts.first;
    postAwait = parts.sublist(1).join(extractAnchor);
  });

  group('TODO-644 制卡并发 race 守卫', () {
    test('await 前快照 cue 句 + 加粗偏移成局部 final', () {
      expect(
        preAwait,
        contains('final String snapshotCueSentence ='),
        reason: 'cue 句必须在 extractAudioSegment await 之前快照。',
      );
      expect(
        preAwait,
        contains(
          'final int? snapshotSentenceOffset = _selection.sentenceOffset',
        ),
        reason: '加粗偏移必须在 extractAudioSegment await 之前快照。',
      );
    });

    test('await 之后不再读会被并发查词改写的共享可变成员', () {
      // 只扫真实代码（剥掉 // 注释），避免「不再读 currentCueSentence」这类说明性
      // 注释误命中。
      final String postAwaitCode = _stripLineComments(postAwait);
      expect(
        postAwaitCode,
        isNot(contains('currentCueSentence')),
        reason:
            'extractAudioSegment await 之后读 currentCueSentence 会拿到并发查词改写后的'
            '第二个词的值；必须用 await 前的 snapshotCueSentence。',
      );
      expect(
        postAwaitCode,
        isNot(contains('_selection.sentenceOffset')),
        reason:
            'extractAudioSegment await 之后读 _selection.sentenceOffset 会拿到并发查词改写后'
            '的值；必须用 await 前的 snapshotSentenceOffset。',
      );
    });

    test('AnkiMiningContext 用快照值构造，不读共享可变成员', () {
      const String ctxAnchor =
          'final AnkiMiningContext miningContext = AnkiMiningContext(';
      final int ctxIndex = anchorIndex(postAwait, ctxAnchor);
      final String ctxBlock = enclosingCall(
        postAwait,
        ctxIndex + ctxAnchor.length,
      ).text;
      expect(
        ctxBlock,
        contains('cueSentence: snapshotCueSentence.isNotEmpty'),
        reason: 'cueSentence 必须用快照值。',
      );
      expect(
        ctxBlock,
        contains('sentenceOffset: snapshotSentenceOffset'),
        reason: 'sentenceOffset 必须用快照值。',
      );
    });

    test('制卡 / 覆盖经串行队列执行（连制不交错，不丢弃请求）', () {
      expect(
        source,
        contains('final SerialTaskQueue _miningQueue = SerialTaskQueue();'),
        reason:
            '必须有制卡串行队列（ReaderMiningController 持有，委托给纯 helper '
            'SerialTaskQueue）。',
      );
      // 从两个入口的语法树取参数，改名不影响守卫，漏传或换序仍会失败。
      final DartSource page = DartSource.files(readerFushiPageFiles());
      for (final String operation in <String>['Mine', 'Update']) {
        final String entry = 'on${operation}FromPopup';
        final MethodDeclaration method =
            page.declaration(entry) as MethodDeclaration;
        final List<FormalParameter> parameters = method.parameters!.parameters;
        expect(parameters, hasLength(operation == 'Mine' ? 1 : 2));
        final String arguments = parameters
            .map((FormalParameter p) => p.name!.lexeme)
            .join(', ');
        expect(
          hasStatement(
            method.body,
            'return _mining.enqueueMining(() => _${entry}Inner($arguments));',
          ),
          isTrue,
          reason: '$entry 必须经串行队列 enqueue 并原样传参。',
        );
      }
    });
  });
}

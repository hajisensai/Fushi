import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show kSentenceContextPickerEnabled;

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import 'reader_fushi_page_source_corpus.dart';

/// TODO-393「查词窗口句子上下文制卡」(取代 TODO-382 单按钮逐句追加)：宿主接线守卫。
///
/// 弹窗「上 N 句 / 下 N 句」上下文选择器经 base_source_page → DictionaryPopupLayer →
/// DictionaryPopupWebView 的 `setSentenceContext` 处理器回到宿主。这里钉死三段接线 +
/// reader 上下文消费 + 换词/制卡清空时机，防止任一环被悄悄断开（无头测试照不到真实
/// WebView，故用源码扫描守卫）。
/// 在 [compactCode] 语料上匹配
/// `_mining.draft.composeAudioRange(_currentSentenceAudioRange())`，容忍
/// `dart format` 把实参拆行时补上的尾逗号。
final RegExp _composeAudioRangeOfCurrentSentence = RegExp(
  r'_mining.draft\.composeAudioRange\(_currentSentenceAudioRange\(\),?\)',
);

void main() {
  String readSource(String relativePath) {
    final File file = File(relativePath);
    expect(file.existsSync(), isTrue, reason: 'missing $relativePath');
    return file.readAsStringSync();
  }

  test('webview registers the generic setSentenceContext JS handler', () {
    final String src = readSource(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    );
    expect(src, contains('PopupBridge.setSentenceContext => ('));
    expect(src, contains('onSetSentenceContext'));
    // TODO-895：sentenceDraftEnabled 的 window.* 注入搬进单一真相源
    // popup_settings_injection.dart；webview 按「TODO-426 总开关 && 宿主接了回调」把它喂进去。
    // 前后文加减句画在「⋯」菜单里原句的下面，总开关打开后显隐归用户的按钮排布（槽位 context）。
    expect(
      compactCode(src),
      contains(
        'sentenceDraftEnabled:kSentenceContextPickerEnabled&&'
        'widget.host.sentences?.onSetSentenceContext!=null',
      ),
      reason: '总开关打开且接得出上下文的宿主才给加减句',
    );
    final String injection = readSource(
      'lib/src/pages/implementations/popup_settings_injection.dart',
    );
    expect(
      injection,
      contains(
        r'window.sentenceDraftEnabled = ${options.sentenceDraftEnabled};',
      ),
      reason:
          'the single source of truth must inject window.sentenceDraftEnabled '
          'from the option the webview passes.',
    );
    // 上下文方向标签从宿主 i18n 注入（恢复用，保留）。
    expect(src, contains('window.i18nContextPrevLabel ='));
    expect(src, contains('window.i18nContextNextLabel ='));
  });

  test('sentence-context picker is temporarily disabled (TODO-426)', () {
    // 用户要求暂时移除加减句 UI；重新打开要用户拍板，不随重构顺手改回来。
    expect(kSentenceContextPickerEnabled, isFalse);
  });

  test('popup layer forwards onSetSentenceContext to the webview', () {
    final String src = readSource(
      'lib/src/pages/implementations/dictionary_popup_layer.dart',
    );
    expect(src, contains('onSetSentenceContext: onSetSentenceContext'));
  });

  test(
    'base page wires onSetSentenceContext only when the surface supports drafts',
    () {
      final String src = readSource('lib/src/pages/base_source_page.dart');
      expect(src, contains('supportsSentenceDraft'));
      expect(src, contains('onSetSentenceContextToDraft'));
      // 本条守卫的立意是「只在支持草稿的表面接线」。门控变量改名成
      // sentenceDraftEnabled 后，立意靠两条一起钉：接线读它，且它必须 AND 上
      // supportsSentenceDraft —— 只钉接线的话，表面判据被丢了也照样绿。
      expect(
        RegExp(
          r'sentenceDraftEnabled\s*\?\s*onSetSentenceContextToDraft\s*:\s*null',
        ).hasMatch(src),
        isTrue,
      );
      expect(
        RegExp(
          r'sentenceDraftEnabled\s*=[\s\S]{0,80}?supportsSentenceDraft',
        ).hasMatch(src),
        isTrue,
        reason: '草稿门控必须仍然 AND 上「该表面支持草稿」，不能退化成只看模块闸',
      );
      // Default: no draft support (pure dictionary / home lookup).
      expect(src, contains('bool get supportsSentenceDraft => false;'));
      expect(
        src,
        contains(
          'Future<int> onSetSentenceContextToDraft(int prevCount, int nextCount) async =>',
        ),
      );
    },
  );

  test(
    'reader opts into drafts, sets directional context, and merges at mine time',
    () {
      final String src = readReaderPageSource();
      // Opts in.
      expect(src, contains('bool get supportsSentenceDraft => true;'));
      // Set-context fetches the surrounding sentences and sets the draft as a whole.
      expect(
        src,
        contains(
          'Future<int> onSetSentenceContextToDraft(int prevCount, int nextCount) async',
        ),
      );
      expect(src, contains('surroundingSentencesInvocation('));
      expect(src, contains('_mining.draft.setContext('));
      // Mine composes draft + current for both text and audio range（音频区间经
      // `_miningSentenceAudioClip` 合并草稿并叠加「高级制卡」的起止偏移）。
      expect(src, contains('_mining.draft.composeText(currentSentence)'));
      expect(compactCode(src), matches(_composeAudioRangeOfCurrentSentence));
      expect(src, contains('sourceAudioRange = _miningSentenceAudioClip('));
    },
  );

  test('reader snapshots merged cue text before awaiting media export', () {
    // 按「类型 + 成员名」取（BUG-5876）：签名随参数增减（repo / into）改写不影响守卫。
    // bodyCode 已把注释掩成空白。
    final DartSource reader = DartSource.library(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    );
    final String snapshotBody = reader.bodyCode(
      '_captureMiningInputs',
      owner: '_ReaderMining',
    );
    expect(
      maskCommentsAndStrings(snapshotBody),
      isNot(matches(RegExp(r'\bawait\b'))),
    );
    final String body = reader.bodyCode(
      '_prepareMiningContext',
      owner: '_ReaderMining',
    );
    expect(body, contains(':snapshotCueSentence'));
    final RegExpMatch? firstAwait = RegExp(
      r'\bawait\b',
    ).firstMatch(maskCommentsAndStrings(body));
    expect(firstAwait, isNotNull);
    final int firstAwaitAt = firstAwait!.start;
    expect(
      snapshotBody,
      contains(
        'final String sentence = _mining.draft.composeText(currentSentence);',
      ),
    );
    expect(
      RegExp(
        r'final\s+String\s+snapshotCueSentence\s*=\s*'
        r'_mining.draft\.isEmpty\s*\?\s*'
        r"appModel\.currentMediaSource\?\.currentCueSentence\.text\s*\?\?\s*''"
        r'\s*:\s*sentence\s*;',
      ).hasMatch(snapshotBody),
      isTrue,
      reason:
          '选取上下文后 cue-sentence 必须与合并文本一致；单句仍保留原 cue 文本，'
          '并在音频导出的首次 await 前快照，避免换词或清草稿改变本次制卡内容。',
    );
    expect(
      body.substring(firstAwaitAt),
      contains(
        'cueSentence: snapshotCueSentence.isNotEmpty ? snapshotCueSentence : null',
      ),
      reason: '最终 Anki 上下文必须消费先前快照，不能重新读取当前 cue 或草稿。',
    );
  });

  test('reader clears the draft on a new lookup, after mine, and on dismiss', () {
    final String src = readReaderPageSource();
    // >=3: new lookup (_handleTextSelected), mine success, onAllPopupsDismissed.
    expect(
      '_mining.draft.clear()'.allMatches(src).length,
      greaterThanOrEqualTo(3),
    );
  });

  // ---- 可撤销：清空草稿（undo）链路守卫 ----

  test('webview still registers the clearSentenceDraft JS handler', () {
    final String src = readSource(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    );
    expect(src, contains('PopupBridge.clearSentenceDraft => ('));
    expect(src, contains('onClearSentenceDraft'));
    expect(src, contains('window.i18nClearSentenceDraftTooltip ='));
  });

  test('popup layer forwards onClearSentenceDraft to the webview', () {
    final String src = readSource(
      'lib/src/pages/implementations/dictionary_popup_layer.dart',
    );
    expect(src, contains('onClearSentenceDraft: onClearSentenceDraft'));
  });

  test('reader and video override clear to empty their draft', () {
    final String reader = readReaderPageSource();
    expect(reader, contains('Future<int> onClearSentenceDraftToDraft() async'));
    final String video = readSource(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    expect(
      video,
      contains('Future<int> Function()? get onClearSentenceDraftToDraft'),
    );
    final String mixin = readSource(
      'lib/src/pages/implementations/dictionary_page_mixin.dart',
    );
    expect(
      mixin,
      contains('onClearSentenceDraft: onClearSentenceDraftToDraft'),
    );
  });

  test('popup.js renders the context picker and the clear button', () {
    final String js = readSource('assets/popup/popup.js');
    // Directional context picker (上 N / 下 N) wired to setSentenceContext.
    expect(js, contains('sentence-context-picker'));
    expect(js, contains('buildSentenceContextPicker'));
    expect(js, contains("callHandler(\n            'setSentenceContext'"));
    expect(js, contains('refreshAllSentenceContextPickers'));
    // Both directions are mirrored as scalars (not free accumulation).
    expect(js, contains('let sentenceCtxPrev = 0;'));
    expect(js, contains('let sentenceCtxNext = 0;'));
    // A dedicated, visible undo/clear control wired to clearSentenceDraft.
    expect(js, contains('clear-draft-button'));
    expect(js, contains("callHandler('clearSentenceDraft')"));
    // Clear button is hidden when no context is selected.
    expect(js, contains('(sentenceCtxPrev + sentenceCtxNext) <= 0'));
  });

  // ---- BUG-297：弹窗显示的上下文句数只来自宿主草稿 ----

  test('popup.js only takes the sentence-context counts from the host', () {
    final String js = readSource('assets/popup/popup.js');
    // 窗口=该函数体（花括号配对，JS 词法：认模板串与正则字面量），不再是
    // 定长窗口。
    final String body = methodBody(
      js,
      'window.setSentenceContextMirror = function(prev, next) {',
      lexicon: SourceLexicon.js,
    );
    expect(body, contains('refreshAllSentenceContextPickers();'));
    // 除声明外，两个显示值只在这一处写：页面自己加减 / 归零（制卡失败也归零过）都会
    // 与宿主草稿、也就是真正写进卡片的句子对不上。
    for (final String scalar in <String>[
      'sentenceCtxPrev',
      'sentenceCtxNext',
    ]) {
      final RegExp write = RegExp('(?<!let )\\b$scalar = ');
      expect(write.allMatches(js), hasLength(1), reason: scalar);
      expect(write.allMatches(body), hasLength(1), reason: scalar);
    }
  });

  test('webview pushes the draft counts with every full render', () {
    final String src = readSource(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    );
    // 全量注入路径（非 loadMore）必须在 renderPopup() 之前推上宿主草稿的句数，否则热槽残留
    // 标量会把上一个词的「上 N / 下 N」按钮着色成已选、与已清的宿主草稿不一致（BUG-297 C-1）。
    // 推送的值与时机由 dictionary_popup_host_state_sync_test.dart 覆盖。
    final int resetCall = src.indexOf(r'${_sentenceContextJs()}');
    final int renderCall = src.indexOf('window.renderPopup();');
    expect(resetCall, greaterThanOrEqualTo(0));
    expect(renderCall, greaterThanOrEqualTo(0));
    // 排在 renderPopup() 之前，保证重建的选择器读到的是推过来的值。
    expect(resetCall, lessThan(renderCall));
  });

  // BUG-2196 ②：制卡上下文对话框的「试听」。这三个覆写没有任何编译期依赖——基类
  // `base_source_page.dart` 给了安全默认值（`supportsSentenceAudioPreview => false`
  // 时 previewAudio 直接传 null），所以整块丢掉时 analyze / CI 全绿、按钮悄悄消失。
  // 它确实丢过一次（#1272 的陈旧副本覆盖），故用源码守卫钉住。
  test(
    'reader overrides sentence-audio preview with the very range fed to ffmpeg',
    () {
      final String reader = readReaderPageSource();
      expect(
        reader,
        contains('bool get supportsSentenceAudioPreview => true;'),
        reason: '基类默认 false = 对话框拿不到 previewAudio 回调，试听按钮直接没了',
      );
      expect(
        RegExp(
          r'Future<bool> onPreviewSentenceAudio\(\) async =>\s*'
          r'await _previewMiningSentenceAudio\(\) != null;',
        ).hasMatch(reader),
        isTrue,
      );
      expect(
        reader,
        contains('Future<void> onStopSentenceAudioPreview() async {'),
      );
      // 真不变式：试听的区间与 `_prepareMiningContext` 喂给 ffmpeg 的是**同一个函数**
      // （`_miningSentenceAudioClip`：草稿合并 + 「高级制卡」起止偏移）求出来的——
      // 听到什么就会压出什么。播「当前句的 cue」只能证明这句有音频，证明不了裁出来
      // 的那段念全了，而用户报的正是后者。
      expect(
        compactCode(reader),
        matches(_composeAudioRangeOfCurrentSentence),
        reason: '试听区间必须现求，且与制卡实际裁片同源',
      );
      expect(
        RegExp(
          r'Future<RangePlayback\?> _previewMiningSentenceAudio\(\{[\s\S]{0,400}?'
          r'_miningSentenceAudioClip\(',
        ).hasMatch(reader),
        isTrue,
        reason: '试听必须经 _miningSentenceAudioClip 求区间',
      );
      final String mining = readSource(
        'lib/src/pages/implementations/reader_fushi/mining.part.dart',
      );
      expect(
        mining,
        contains('final AudioPlaybackRange? clip = sourceAudioRange;'),
        reason: 'ffmpeg 侧用的是 _miningSentenceAudioClip 求出的同一个区间，两侧同源才成立',
      );
      // 停止试听不得顺手续播正文：用户是在制卡对话框里点的。
      expect(reader, contains('stopClip(resumeMain: false)'));
    },
  );
}

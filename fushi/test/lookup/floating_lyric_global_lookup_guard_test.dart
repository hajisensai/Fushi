import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show FunctionBody, Statement;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';

import '../helpers/dart_decl_ast.dart';

/// TODO-872 — 桌面悬浮歌词点词必须优先走 867 app 外全局查词覆盖窗。
///
/// 用户复诉「电脑上还是 app 内弹窗」：主窗最小化/被遮挡着听书时，点悬浮字幕上
/// 的词弹进主窗（in-app 弹窗 / 切词典 tab）等于看不见。本卷钉三件事：
///
///  1. [GlobalLookupController.lookupText]（程序化入口）的回落契约：覆盖窗接不
///     了（未 start / 空词）必须返回 false 且不抛，调用方据此回落 in-app 路由，
///     点词永不静默丢失。
///  2. 两条桌面路由（reader 在场 lyrics.part.dart / app 级 AppModel 默认
///     handler）都先经 [tryFloatingLyricGlobalLookup]，且各自的原回落路由
///     （切词典 tab / FloatingLyricLookupNotifier in-app 宿主）保留——移动端与
///     覆盖窗不可用时行为不变（Never break userspace）。
///  3. 分词单一真相源：适配器必须用 [floatingLyricSearchTerm]（与旧路由同一
///     把），防两处分词漂移。
///
/// 覆盖窗真实弹出（NOACTIVATE、光标锚定、Esc/点外关闭）依赖 native WebView2
/// 窗口，headless 测不了——真机验收见 TODO-872 看板项。
void main() {
  String read(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

  group('GlobalLookupController.lookupText fallback contract', () {
    test('controller 未 start 时返回 false 且不抛（调用方回落 in-app 路由）', () async {
      // 测试进程从不调 start()（需要真 native channel），_started=false 是
      // 本测试的稳定前提；无论测试跑在哪个平台都必须干净返回 false。
      expect(
        await GlobalLookupController.instance.lookupText('言葉'),
        isFalse,
        reason: '未 start 的控制器必须拒接并让调用方回落，而不是半开覆盖窗',
      );
    });

    test('空白词返回 false（no-op，不发起查词）', () async {
      expect(await GlobalLookupController.instance.lookupText('   '), isFalse);
    });
  });

  group('controller wiring (source scan)', () {
    late String controller;
    setUpAll(
      () => controller = read('lib/src/lookup/global_lookup_controller.dart'),
    );

    test('公开 lookupText 程序化入口存在且带 _started 门', () {
      // 真机第 5 轮（剪贴板面板）起签名多了可选 anchorScreenRect（文字锚点）；
      // 悬浮字幕调用方不传即旧 atCursor 语义，契约不变。
      expect(
        controller.contains('Future<bool> lookupText('),
        isTrue,
        reason: '867 覆盖窗必须暴露程序化文本查词入口（TODO-872）',
      );
      expect(
        controller.contains("String sentence = ''"),
        isTrue,
        reason: 'sentence 可选参数（悬浮字幕带整句）不得丢',
      );
      // 公开入口只定路由、转调 _lookupTextRouted；门控在后者「弹出成功」之前。按语法树取
      // （BUG-5876），不再从 lookupText 往后找第一个 `return true;`。
      final DartSource ctl = DartSource.library(
        'lib/src/lookup/global_lookup_controller.dart',
      );
      expect(
        ctl.bodyCode('lookupText', owner: 'GlobalLookupController'),
        contains('_lookupTextRouted('),
      );
      final FunctionBody routed = ctl.body(
        '_lookupTextRouted',
        owner: 'GlobalLookupController',
      );
      final List<Statement> shownReturns = statementsMatching(
        routed,
        'return true;',
      );
      final String routedCode = ctl.code(routed);
      final String fn = shownReturns.isEmpty
          ? routedCode
          : routedCode.substring(0, shownReturns.first.offset - routed.offset);
      expect(
        fn.contains('_started'),
        isTrue,
        reason: 'lookupText 必须在控制器未 start 时拒接（返回 false）',
      );
      expect(
        fn.contains('isSupported'),
        isTrue,
        reason: 'lookupText 必须门控平台支持（Windows-only）',
      );
    });

    test('热键与 lookupText 共用同一条查词链（_lookupExternal，无复制粘贴）', () {
      expect(
        controller.contains('_lookupExternal('),
        isTrue,
        reason: '查词链必须抽成共享方法',
      );
      // 本机用户查词（DictionaryLookupService.lookup）在控制器里只允许出现在共享链 + 嵌套查词两处。
      final int calls = RegExp(
        r'\blookup\(\s*LookupQuery\(',
      ).allMatches(controller).length;
      expect(
        calls,
        2,
        reason:
            '根查词只能活在 _lookupExternal（另一处是 _lookupNested）；'
            '出现第三处说明热键/programmatic 链又分叉了',
      );
    });
  });

  group('desktop floating-lyric routes are overlay-first (source scan)', () {
    test('reader 路由（lyrics.part.dart）：覆盖窗优先，切 tab 回落保留', () {
      // 按「类型 + 成员名」取（BUG-5876）：_lookupFromFloatingLyric 在 lyrics.part.dart 的
      // extension _ReaderLyrics 上。
      final String fn = DartSource.library(
        'lib/src/pages/implementations/reader_fushi_page.dart',
      ).bodyCode('_lookupFromFloatingLyric', owner: '_ReaderLyrics');
      final int overlayAt = fn.indexOf('tryFloatingLyricGlobalLookup(');
      final int tabAt = fn.indexOf('requestHomeDictionaryTab()');
      expect(
        overlayAt,
        greaterThan(-1),
        reason: 'reader 在场的悬浮歌词点词必须先试 app 外覆盖窗',
      );
      expect(
        tabAt,
        greaterThan(overlayAt),
        reason: '原「切主窗词典 tab」路由必须保留为回落（覆盖窗不可用时）',
      );
      // BUG-6170：回落路由与覆盖窗同一把取词（拉丁词从词首起查），不得直调日语分词器。
      expect(
        fn.indexOf('lookupWordAtIndex(text, index)'),
        inExclusiveRange(overlayAt, tabAt),
        reason: '回落路由必须走 lookupWordAtIndex（点 understand 的 s 查 understand）',
      );
      expect(
        fn.contains('JapaneseLanguage.instance.wordFromIndex('),
        isFalse,
        reason: '回落路由直调日语分词器会从被点字母起查英文（BUG-6170）',
      );
    });

    test('app 级路由（AudiobookSessionHost → AppModel）：覆盖窗优先，in-app 宿主回落保留', () {
      // 有声书会话域随 F7 拆进 AudiobookSessionHost：会话的 app 级点词处理器只转给宿主口
      // routeFloatingLyricLookup，路由本体由 AppModel 实现（有声书 / 音乐桌面歌词共用）。
      // 两跳都按语法树取（BUG-5876）。
      final DartSource sessionHost = DartSource.library(
        'lib/src/models/audiobook_session_host.dart',
      );
      final String sessionRoute = sessionHost.code(
        sessionHost.namedArgument('onFloatingLyricLookup'),
      );
      expect(
        sessionRoute,
        matches(
          RegExp(
            r'_context\.routeFloatingLyricLookup\(\s*text,\s*index,\s*wordRect,',
          ),
        ),
        reason: '无 reader attach 时的点词必须走宿主口的统一路由',
      );
      // 真弹出查词卡时才按住听书（悬浮字幕「查词时暂停」）：onShown 交给会话记账。
      expect(
        sessionRoute,
        matches(
          RegExp(
            r'onShown:\s*\(\)\s*=>\s*audiobookSession\.noteFloatingLyricLookupShown\(\)',
          ),
        ),
        reason: '覆盖窗弹卡后由会话按住播放、接关卡信号',
      );
      final String handler = DartSource.library(
        'lib/src/models/app_model.dart',
      ).bodyCode('routeFloatingLyricLookup', owner: 'AppModel');
      final int overlayAt = handler.indexOf('tryFloatingLyricGlobalLookup(');
      final int hostAt = handler.indexOf(
        'FloatingLyricLookupNotifier.instance.requestLookup(',
      );
      expect(
        overlayAt,
        greaterThan(-1),
        reason: '无 reader 的悬浮歌词点词必须先试 app 外覆盖窗',
      );
      expect(
        hostAt,
        greaterThan(overlayAt),
        reason: '原 in-app 查词宿主必须保留为回落（覆盖窗不可用/移动端）',
      );
    });

    test('适配器：分词单一真相源 + 平台门控 + 整行作句子上下文', () {
      final String src = read(
        'lib/src/media/audiobook/floating_lyric_lookup_routing.dart',
      );
      expect(
        src.contains('GlobalLookupController.isSupported'),
        isTrue,
        reason: '适配器必须先门控平台（非 Windows 直接回落，零开销）',
      );
      expect(
        src.contains('floatingLyricSearchTerm('),
        isTrue,
        reason: '分词必须走与旧路由同一把 floatingLyricSearchTerm，防漂移',
      );
      expect(
        src.contains('sentence: text.trim()'),
        isTrue,
        reason: '整行字幕必须作为制卡 sentence 字段传给覆盖窗',
      );
      // 被点字的屏幕矩形必须一路透传成覆盖窗的锚点。断了这条，卡片会退回「跟着
      // 鼠标飘」——功能看起来还在，只是每次都弹偏，最难在回归里发现的那种。
      expect(
        src.contains('anchorScreenRect: wordRect'),
        isTrue,
        reason: 'native 回传的词矩形必须作为覆盖窗锚点，否则卡片退回光标锚定',
      );
    });
  });
}

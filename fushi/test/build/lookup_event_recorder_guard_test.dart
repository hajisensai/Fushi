// tests-for-changes: fushi/lib/**

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 查词事件（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「实现契约 B」）只有一个记录入口：
/// `LookupEventRecorder`（`lib/src/srs/lookup_event_recorder.dart`）。哪个表面把词典结果画给用户看，哪个表面就得把
/// 「此刻在屏的查词」交给它（`LookupEventSessionSet.sync`），并把弹窗里收下的卡交给它（`noteMined`）。
///
/// 漏接一个表面的后果是那一类查词**静默**不进训练数据（没有报错、测试全绿），所以按类钉：
/// - 画词典结果的组件（`DictionaryPopupLayer` / `DictionaryPopupWebView`）每个构造点所在文件都必须在 [_surfaces]
///   里表态：由弹窗栈 controller 管（每个构造点接 `onLookupMined`、文件里交给 `noteLookupMined`）、自己管
///   （文件里有 `LookupEventSessionSet` 并交 `noteMined`），或写明为什么不是一次查词。新文件不表态就红。
/// - 每个 `DictionaryPopupController(` 构造点给 `lookupSource:`（不给 = 那个栈的查词不记）。
/// - 应用外覆盖窗只经 `GlobalLookupController` 渲染，它在建根 / 压子卡 / 裁卡 / 关窗 / 作废路由处对齐查词。
/// - 互联对端的「记查词历史」实现同时记一条查词。
/// - 每个会画查词结果的引擎入口把记录器接到写入端（`attachLookupEventRecorder`）；别的 `ProviderContainer` 入口
///   写明为什么不需要。
void main() {
  const String layerLib =
      'lib/src/pages/implementations/dictionary_popup_layer.dart';

  test('画词典结果的每个构造点都在查词事件上表态', () {
    final Map<String, List<String>> found = <String, List<String>>{};
    for (final SourceFile f in dartSourcesUnder('lib')) {
      if (f.isGenerated) continue;
      for (final String widget in <String>[
        'DictionaryPopupLayer',
        'DictionaryPopupWebView',
      ]) {
        for (final String call in _constructorCalls(f, widget)) {
          (found[f.path] ??= <String>[]).add(call);
        }
      }
    }
    expect(
      found.keys.toSet().difference(_surfaces.keys.toSet()),
      isEmpty,
      reason:
          '新的查词表面没有在查词事件上表态：接到 LookupEventRecorder（controller 管的层接 '
          'onLookupMined，自管的表面用 LookupEventSessionSet），再登记进 _surfaces',
    );
    for (final MapEntry<String, _Surface> e in _surfaces.entries) {
      final List<String>? calls = found[e.key];
      expect(calls, isNotNull, reason: '${e.key} 已不再画词典结果：从 _surfaces 删掉这一行');
      final String src = listedSourceFile(e.key)!.masked;
      switch (e.value) {
        case _Surface.controller:
          for (final String call in calls!) {
            expect(
              call,
              contains('onLookupMined:'),
              reason: '${e.key}：controller 管的层必须把收下的卡交给查词事件',
            );
          }
          expect(
            containsIdentifierCall(src, 'noteLookupMined'),
            isTrue,
            reason: '${e.key}：onLookupMined 要交给 controller.noteLookupMined',
          );
        case _Surface.selfTracked:
          expect(
            containsIdentifier(src, 'LookupEventSessionSet'),
            isTrue,
            reason: '${e.key}：自己管查词的表面要有 LookupEventSessionSet',
          );
          expect(
            src.contains('.noteMined('),
            isTrue,
            reason: '${e.key}：收下的卡要交给 LookupEventSessionSet.noteMined',
          );
          expect(
            src.contains('.sync('),
            isTrue,
            reason: '${e.key}：在屏结果要交给 LookupEventSessionSet.sync',
          );
        case _Surface.notALookup:
          break;
      }
    }
  });

  test('DictionaryPopupController 每个构造点都给查词来源', () {
    int seen = 0;
    for (final SourceFile f in dartSourcesUnder('lib')) {
      if (f.isGenerated) continue;
      for (final String call in _constructorCalls(
        f,
        'DictionaryPopupController',
      )) {
        seen++;
        expect(
          call,
          contains('lookupSource:'),
          reason:
              '${f.path}：DictionaryPopupController 没给 lookupSource，这个栈的查词不会记',
        );
      }
    }
    expect(seen, greaterThanOrEqualTo(8), reason: '构造点扫描失效');
  });

  test('建弹窗栈的每个文件都给原句来源（不给 = 那里的查词没有语境）', () {
    for (final SourceFile f in dartSourcesUnder('lib')) {
      if (f.isGenerated ||
          _constructorCalls(f, 'DictionaryPopupController').isEmpty) {
        continue;
      }
      expect(
        containsIdentifierCall(f.masked, 'attachLookupCounter') ||
            f.masked.contains('.lookupSentence = ') ||
            // 共用栈：成为渲染方的宿主页经 onSharedLookupPopupClaimed 接。
            f.masked.contains('onSharedLookupPopupClaimed('),
        isTrue,
        reason: '${f.path}：调 attachLookupCounter 或设 controller.lookupSentence',
      );
    }
  });

  test('弹窗栈 controller 是 app 内弹窗查词的唯一收口', () {
    final String src = listedSourceFile(
      'lib/src/pages/implementations/dictionary_popup_controller.dart',
    )!.masked;
    expect(src, contains('addListener(_syncLookupEvents)'));
    expect(src, contains('removeListener(_syncLookupEvents)'));
    expect(
      methodBody(src, 'void dispose()'),
      contains('_lookupEvents.endAll()'),
      reason: '宿主页关掉时还开着的查词要结束、写事件',
    );
    final String layer = listedSourceFile(layerLib)!.masked;
    expect(
      layer,
      contains('onLookupMined: onLookupMined,'),
      reason: '弹窗层要把 onLookupMined 交给制卡桥（PopupMiningBridge），收下的卡才记得到那次查词',
    );
  });

  test('应用外覆盖窗只经 GlobalLookupController 渲染，且各栈变化点都对齐查词', () {
    const String controller = 'lib/src/lookup/global_lookup_controller.dart';
    for (final SourceFile f in dartSourcesUnder('lib')) {
      if (f.isGenerated || f.path == controller) continue;
      expect(
        f.masked.contains('GlobalLookupChannel.render('),
        isFalse,
        reason: '${f.path} 绕过 GlobalLookupController 直接往覆盖窗画查词卡，查词事件接不到',
      );
    }
    final String src = listedSourceFile(controller)!.masked;
    for (final String method in <String>[
      'void _resetStackRoot(',
      'bool _pushChildFrame(',
      'void _pruneFrameResults(',
      'void _onOverlayHidden(',
      'void _endAbortedRoute(',
    ]) {
      expect(
        methodBody(src, method),
        contains('_syncLookupEvents()'),
        reason: '$method 改了在屏的卡 / 路由，要对齐查词事件',
      );
    }
    expect(
      src,
      contains('onLookupMined: _lookupMinedFor('),
      reason: '覆盖窗上收下的卡要交给发起它的那次查词',
    );
  });

  test('互联对端记查词历史时同时记一条查词', () {
    int impls = 0;
    for (final SourceFile f in dartSourcesUnder('lib')) {
      if (f.isGenerated) continue;
      final String src = f.masked;
      final int at = src.indexOf('void recordHistory(DictionarySearchResult');
      if (at < 0) continue;
      impls++;
      final String body = balancedBlockFrom(
        src,
        at,
        what: '${f.path} recordHistory',
      );
      expect(
        body,
        contains('LookupEventRecorder.instance.recordInstant('),
        reason: '${f.path}：对端请求记查词历史 = 那边查了这个词，要记查词事件',
      );
    }
    expect(impls, greaterThanOrEqualTo(1), reason: '实现扫描失效');
  });

  test('每个会画查词结果的引擎入口都把记录器接到写入端', () {
    final Set<String> containers = <String>{
      for (final SourceFile f in dartSourcesUnder('lib'))
        if (!f.isGenerated &&
            containsIdentifierCall(f.masked, 'ProviderContainer'))
          f.path,
    };
    expect(
      containers.difference(<String>{
        ..._attachedEntries,
        ..._entriesWithoutLookups.keys,
      }),
      isEmpty,
      reason:
          '新的引擎入口：会画查词结果就调 attachLookupEventRecorder(container)，'
          '否则写进 _entriesWithoutLookups 说明为什么',
    );
    for (final String path in _attachedEntries) {
      expect(
        containsIdentifierCall(
          listedSourceFile(path)!.masked,
          'attachLookupEventRecorder',
        ),
        isTrue,
        reason: '$path 画查词结果，却没把记录器接到写入端：查词全部丢掉',
      );
    }
  });
}

enum _Surface {
  /// 弹窗栈 [DictionaryPopupController] 管的层：栈变化即对齐查词，构造点接 `onLookupMined`。
  controller,

  /// 自己画结果、自己用 `LookupEventSessionSet` 记查词的表面。
  selfTracked,

  /// 不是一次查词（值里写明原因，见 [_surfaces] 的注释）。
  notALookup,
}

/// 画词典结果的文件 → 它在查词事件上的态度。
const Map<String, _Surface> _surfaces = <String, _Surface>{
  'lib/src/pages/base_source_page.dart': _Surface.controller,
  'lib/src/pages/implementations/dictionary_page_mixin.dart':
      _Surface.controller,
  'lib/src/pages/implementations/popup_dictionary_page.dart':
      _Surface.controller,
  // 首页查词页的结果区（不是弹窗，定下的查词才算）。
  'lib/src/pages/implementations/home_dictionary_page.dart':
      _Surface.selfTracked,
  // 串流查词面板（结果来自主机；伴屏是同一份结果的另一块屏）。
  'lib/src/pages/implementations/game_stream_page.dart': _Surface.selfTracked,
  // 组件内部：DictionaryPopupLayer 自己挂 DictionaryPopupWebView；停驻 realm 层只挂占位、收不到输入。
  'lib/src/pages/implementations/dictionary_popup_layer.dart':
      _Surface.notALookup,
  // 收藏批量制卡：逐条预览已收藏的词条，不是查词。
  'lib/src/media/favorites/favorite_batch_mining.dart': _Surface.notALookup,
  // 全屏字幕浏览器制卡卡片里的词条预览：给卡片取字段的只读件（IgnorePointer，host 没有制卡 / 收藏桥），
  // 跟着长按选的制卡范围走，不是查词。
  'lib/src/pages/implementations/video_subtitle_mine_preview.dart':
      _Surface.notALookup,
  // 串流副屏面板：显示串流页那次查词的结果，制卡也转回串流页（game_stream_page 记这次查词）。
  'lib/src/pages/implementations/game_stream_companion_page.dart':
      _Surface.notALookup,
};

/// 画查词结果、必须接写入端的引擎入口。
const Set<String> _attachedEntries = <String>{
  'lib/app_main.dart',
  'lib/popup_main.dart',
  'lib/src/second_screen/panel/companion_panel_app.dart',
};

/// 不画查词结果的引擎入口 → 原因。
const Map<String, String> _entriesWithoutLookups = <String, String>{
  'lib/srs_write_host_main.dart': '无界面的复习写入执行引擎',
  'lib/src/second_screen/panel/game_stream_panel_app.dart':
      '串流副屏只镜像串流页的查词结果，查词由串流页（主引擎）记',
};

/// [f] 里 [name] 的每个构造调用的实参原文（`name(` 到配对的 `)`）。跳过构造器声明本身：声明 [name] 的文件里，
/// 前面紧挨着类成员开头（`const` / `{` / `;` / `}`）的那一处。
List<String> _constructorCalls(SourceFile f, String name) {
  final String code = f.maskedCode;
  final String text = f.masked;
  final bool declaresClass = RegExp(
    r'class\s+' + RegExp.escape(name) + r'\b',
  ).hasMatch(code);
  final List<String> out = <String>[];
  for (final RegExpMatch m in identifierCall(
    name,
    allowNamedConstructor: false,
  ).allMatches(code)) {
    final String before = code.substring(0, m.start).trimRight();
    final bool declaration =
        declaresClass &&
        (before.endsWith('const') ||
            before.endsWith('{') ||
            before.endsWith(';') ||
            before.endsWith('}'));
    if (declaration) continue;
    final int open = code.indexOf('(', m.start);
    int depth = 0;
    int end = -1;
    for (int i = open; i < code.length; i++) {
      if (code[i] == '(') depth++;
      if (code[i] == ')' && --depth == 0) {
        end = i;
        break;
      }
    }
    expect(end, greaterThan(open), reason: '${f.path}: $name( 括号不配对');
    out.add(text.substring(m.start, end + 1));
  }
  return out;
}

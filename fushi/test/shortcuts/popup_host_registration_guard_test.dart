// tests-for-changes: fushi/lib/**

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';

import '../helpers/ast_receiver.dart' show isBareCall;
import '../helpers/dart_decl_ast.dart'
    show DartSource, namedArgumentOf, nodesOf;
import '../helpers/source_corpus.dart';

/// 一个弹窗构造点：所在文件、行号、有没有接回传桥（`onHostInputToken:`）、路由。
typedef _Site = ({String path, int line, bool bridged, String routing});

/// 被守的两个弹窗类型。
const Set<String> _popupTypes = <String>{
  'DictionaryPopupLayer',
  'DictionaryPopupWebView',
};

/// [e] 是不是一处弹窗构造（`DictionaryPopupLayer(...)` / `const DictionaryPopupWebView(...)`；
/// 未解析 AST 里不带 `new` / `const` 的构造是无 target 的方法调用）。构造函数声明本身
/// 不是表达式，不算。
bool _isPopupConstruction(Expression e) => switch (e) {
  InstanceCreationExpression(:final ConstructorName constructorName) =>
    constructorName.name == null &&
        _popupTypes.contains(constructorName.type.name.lexeme),
  final MethodInvocation call =>
    isBareCall(call) && _popupTypes.contains(call.methodName.name),
  _ => false,
};

/// 一份 lib 源文件：路径、原文、掩码注释与字符串后的代码。
typedef _Source = ({String path, String src, String code});

/// BUG-5968 续：查词弹窗的四个动作（上 / 下一个词条、制卡、发音）只认登记处
/// [DictionaryPopupGamepadRegistry]——不登记的弹窗在屏上时键盘 / 手柄都够不到它。此前只有
/// `DictionaryPopupController` 登记，不经 controller 直接挂弹窗的宿主（游戏串流查词面板）
/// 整块漏掉，安卓独立查词窗还没接弹窗持焦时的回传桥。现在每个 `DictionaryPopupWebView`
/// 默认自己登记（`DictionaryPopupShortcutRouting.webView`），本文件守的是这条机制：
///   * 登记处的可见性可监听、翻转只随登记 / 钩子通知（不轮询），后弹出的弹窗接动作；
///   * 每个弹窗构造点要么自己登记、要么归 controller 栈、要么带理由地不接。
void main() {
  tearDown(DictionaryPopupGamepadRegistry.debugClear);

  DictionaryPopupGamepadHooks hooksWith(
    bool Function() visible, {
    Listenable? changes,
    List<String>? calls,
    String tag = '',
  }) => DictionaryPopupGamepadHooks(
    hasVisiblePopup: visible,
    entryMove: (bool forward) async => calls?.add('$tag:entry'),
    mineFirstEntry: () async => calls?.add('$tag:mine'),
    playFirstAudio: () async => calls?.add('$tag:audio'),
    scrollBy: (double dy) async => calls?.add('$tag:scroll'),
    visibilityChanges: changes,
  );

  group('登记处可见性（DictionaryPopupGamepadRegistry.visible）', () {
    test('push / 钩子通知 / pop 驱动翻转，只在真正翻转时通知', () {
      final ValueNotifier<bool> shown = ValueNotifier<bool>(false);
      final DictionaryPopupGamepadHooks hooks = hooksWith(
        () => shown.value,
        changes: shown,
      );
      final List<bool> flips = <bool>[];
      void record() => flips.add(DictionaryPopupGamepadRegistry.visible.value);
      DictionaryPopupGamepadRegistry.visible.addListener(record);
      addTearDown(
        () => DictionaryPopupGamepadRegistry.visible.removeListener(record),
      );

      DictionaryPopupGamepadRegistry.push(hooks);
      expect(DictionaryPopupGamepadRegistry.visible.value, isFalse);
      shown.value = true;
      expect(DictionaryPopupGamepadRegistry.visible.value, isTrue);
      expect(DictionaryPopupGamepadRegistry.current, same(hooks));
      // 栈内容变了但可见性没翻转（controller 的每次 notifyListeners）：不通知。
      shown.notifyListeners();
      shown.value = false;
      expect(DictionaryPopupGamepadRegistry.visible.value, isFalse);
      shown.value = true;
      DictionaryPopupGamepadRegistry.pop(hooks);
      expect(DictionaryPopupGamepadRegistry.visible.value, isFalse);
      expect(flips, <bool>[true, false, true, false]);

      // pop 之后钩子再通知也不影响登记处。
      shown.value = false;
      shown.value = true;
      expect(DictionaryPopupGamepadRegistry.visible.value, isFalse);
    });

    test('push 一组已可见的钩子：立即可见', () {
      DictionaryPopupGamepadRegistry.push(hooksWith(() => true));
      expect(DictionaryPopupGamepadRegistry.visible.value, isTrue);
    });

    test('后弹出的弹窗接动作：可见性上升沿把钩子移到栈顶', () {
      final List<String> calls = <String>[];
      final ValueNotifier<bool> early = ValueNotifier<bool>(false);
      final ValueNotifier<bool> later = ValueNotifier<bool>(false);
      // early 先登记（如根 Overlay 的共享查词浮层，app 启动就建），later 后登记。
      final DictionaryPopupGamepadHooks earlyHooks = hooksWith(
        () => early.value,
        changes: early,
        calls: calls,
        tag: 'early',
      );
      final DictionaryPopupGamepadHooks lateHooks = hooksWith(
        () => later.value,
        changes: later,
        calls: calls,
        tag: 'late',
      );
      DictionaryPopupGamepadRegistry.push(earlyHooks);
      DictionaryPopupGamepadRegistry.push(lateHooks);

      later.value = true;
      expect(DictionaryPopupGamepadRegistry.current, same(lateHooks));
      // 盖在上面的浮层后弹出：它接动作，即便它的登记更早。
      early.value = true;
      expect(DictionaryPopupGamepadRegistry.current, same(earlyHooks));
      early.value = false;
      expect(DictionaryPopupGamepadRegistry.current, same(lateHooks));
    });
  });

  group('弹窗构造点：要么登记、要么归 controller 栈、要么写明理由', () {
    // 显式不接弹窗动作（DictionaryPopupShortcutRouting.none）的构造点与理由。新增一处
    // `none` 必须在这里写理由；理由失效（构造点删了 / 改了路由）这里也要删。
    const Map<String, String> noneAllowlist = <String, String>{
      'lib/src/pages/implementations/home_dictionary_page.dart':
          '查词页结果区是页面正文、不是弹窗；弹窗动作作用于盖在上面的浮层栈',
      'lib/src/media/favorites/favorite_batch_mining.dart':
          '批量制卡的只读预览：键盘 / 手柄制卡会与批量流程抢同一张卡',
      'lib/src/pages/implementations/video_subtitle_mine_preview.dart':
          '制卡卡片里的只读词条预览：从弹窗动作制卡会绕过卡片上改好的例句范围',
      'lib/src/pages/implementations/game_stream_companion_page.dart':
          '副屏面板在独立引擎里，没有快捷键派发；输入归串流页，经命令转发驱动',
    };
    // controller 栈的层里不接回传桥（onHostInputToken）的构造点与理由。
    const Map<String, String> stackWithoutBridgeAllowlist = <String, String>{
      'lib/src/pages/implementations/dictionary_popup_layer.dart':
          '停驻 realm 层（parkedRealmPopupLayer）停在屏外，收不到任何输入',
    };
    // 弹窗层内部把自己的参数原样转给 WebView 的那一处。
    const String layerFile =
        'lib/src/pages/implementations/dictionary_popup_layer.dart';

    _Source read(SourceFile f) =>
        (path: f.path, src: f.text, code: f.maskedCode);

    final List<_Source> files = <_Source>[
      for (final SourceFile f in dartSourcesUnder(
        'lib',
        generated: GeneratedSources.include,
      ))
        read(f),
    ];

    // 构造点与实参按语法树取（注释 / 字符串里的同名文本不是 AST 节点），不用正则从
    // 原文捕获（regex_declaration_body_guard_test）。
    final List<_Site> sites = <_Site>[];
    for (final _Source f in files) {
      if (!_popupTypes.any((String t) => f.code.contains('$t('))) continue;
      final CompilationUnit unit = DartSource.file(f.path).unit;
      for (final Expression call in nodesOf<Expression>(unit)) {
        if (!_isPopupConstruction(call)) continue;
        // WebView 在 host 上声明输入路由。层的上游仍然直接声明。
        final Expression owner = namedArgumentOf(call, 'host') ?? call;
        sites.add((
          path: f.path,
          line: unit.lineInfo.getLocation(call.offset).lineNumber,
          bridged:
              namedArgumentOf(owner, 'onHostInputToken') != null ||
              (owner != call &&
                  namedArgumentOf(owner, 'input') != null &&
                  namedArgumentOf(owner, 'input')?.toSource() != 'null'),
          routing:
              namedArgumentOf(owner, 'shortcutRouting')?.toSource() ??
              'DictionaryPopupShortcutRouting.webView',
        ));
      }
    }

    bool ownsStack(String code) =>
        code.contains('DictionaryPopupController') ||
        code.contains('with DictionaryPageMixin') ||
        code.contains(', DictionaryPageMixin');

    test('扫描命中了已知的构造点（守卫没有失效）', () {
      expect(sites.length, greaterThanOrEqualTo(8));
      expect(
        sites.map((_Site s) => s.path),
        containsAll(<String>[
          'lib/src/pages/base_source_page.dart',
          'lib/src/pages/implementations/dictionary_page_mixin.dart',
          'lib/src/pages/implementations/popup_dictionary_page.dart',
          'lib/src/pages/implementations/game_stream_page.dart',
          ...noneAllowlist.keys,
        ]),
      );
    });

    test('每个构造点的路由都有着落', () {
      final List<String> offenders = <String>[];
      final Map<String, String> codeOf = <String, String>{
        for (final _Source f in files) f.path: f.code,
      };
      for (final _Site s in sites) {
        final String at = '${s.path}:${s.line}';
        final String code = codeOf[s.path]!;
        switch (s.routing) {
          case 'shortcutRouting':
            // 弹窗层把自己的路由原样交给 WebView。
            if (s.path != layerFile) offenders.add('$at 透传路由只给弹窗层自己用');
          case 'DictionaryPopupShortcutRouting.none':
            if (!noneAllowlist.containsKey(s.path)) {
              offenders.add('$at 不接弹窗动作却没在 noneAllowlist 写理由');
            }
          case 'DictionaryPopupShortcutRouting.stack':
            if (!ownsStack(code) && s.path != layerFile) {
              offenders.add('$at 标成 stack，但所在文件不持有弹窗栈 controller');
            }
            if (!s.bridged &&
                !stackWithoutBridgeAllowlist.containsKey(s.path)) {
              offenders.add(
                '$at 是 controller 栈的层却没接 onHostInputToken：弹窗持焦时它自己'
                '四个动作的键回不到 Dart',
              );
            }
          case 'DictionaryPopupShortcutRouting.webView':
            // 自己登记的层没接回传桥时由 WebView 自己把弹窗键交给登记处；但持有弹窗栈
            // 的宿主必须走 stack：两份登记会让栈顶判定错乱。
            if (ownsStack(code)) {
              offenders.add(
                '$at 所在文件持有弹窗栈 controller，层要标 '
                'DictionaryPopupShortcutRouting.stack（栈顶由 controller 判定）',
              );
            }
          default:
            offenders.add('$at 未知路由 ${s.routing}');
        }
      }
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });

    test('allowlist 里的理由都还对应着真实的构造点', () {
      for (final String path in noneAllowlist.keys) {
        expect(
          sites.any(
            (_Site s) =>
                s.path == path &&
                s.routing == 'DictionaryPopupShortcutRouting.none',
          ),
          isTrue,
          reason: '$path 已没有 none 构造点，删掉这条理由',
        );
      }
      for (final String path in stackWithoutBridgeAllowlist.keys) {
        expect(
          sites.any(
            (_Site s) =>
                s.path == path &&
                s.routing == 'DictionaryPopupShortcutRouting.stack' &&
                !s.bridged,
          ),
          isTrue,
          reason: '$path 已没有不接回传桥的 stack 构造点，删掉这条理由',
        );
      }
    });
  });
}

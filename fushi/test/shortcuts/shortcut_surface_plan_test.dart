// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' as ast;

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

import '../helpers/dart_decl_ast.dart' show DartSource, nodesOf;
import '../helpers/source_mask.dart';

/// O4 分派计划单表（`ShortcutSurface`）的行为钉子：运行时解析与冲突检测从同一张表
/// 推导，默认表在这张表下零冲突。
void main() {
  const List<TargetPlatform> platforms = <TargetPlatform>[
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.android,
    TargetPlatform.iOS,
  ];

  test('每个 scope 都登记进了至少一个界面的分派计划', () {
    for (final ShortcutScope scope in ShortcutScope.values) {
      expect(
        ShortcutSurface.values.any(
          (ShortcutSurface s) =>
              s.layers.any((ScopeLayer l) => l.scope == scope),
        ),
        isTrue,
        reason: '$scope 不在任何 ShortcutSurface 里：它的绑定既无人解析，也无从做冲突检测',
      );
    }
  });

  test('每个动作的每条通道都有某个界面的某层解析（抢占 / 覆盖层也算）', () {
    // 按 scope 登记只保证「scope 在某个界面里」；层还能按动作 / 通道收窄，收窄漏掉的
    // 动作在所有界面上既解析不到、也做不了冲突检测 = 设置里能配、按了没反应的死键。
    final List<String> dead = <String>[
      for (final ShortcutAction action in ShortcutAction.values)
        for (final ShortcutChannel channel in action.channels)
          if (!ShortcutSurface.values.any(
            (ShortcutSurface s) =>
                s.layers.any((ScopeLayer l) => l.covers(action, channel)),
          ))
            '${action.key} @ ${channel.name}',
    ];
    expect(dead, isEmpty, reason: dead.join('\n'));
  });

  test('global 的整页滚动层与命令层按构造互补（不靠手列名单）', () {
    for (final ShortcutAction action in ShortcutAction.actionsForScope(
      ShortcutScope.global,
    )) {
      final List<ScopeLayer> globalLayers = ShortcutSurface.appRoot.layers
          .where((ScopeLayer l) => l.scope == ShortcutScope.global)
          .toList();
      final int hits = globalLayers
          .where(
            (ScopeLayer l) =>
                action.channels.any((ShortcutChannel c) => l.covers(action, c)),
          )
          .length;
      expect(hits, 1, reason: '${action.key} 应恰好落进 app 根 global 的一层');
    }
  });

  test('默认表在分派计划下零冲突（有意遮蔽须登记在层上）', () {
    final List<String> violations = <String>[];
    for (final TargetPlatform platform in platforms) {
      final Map<ShortcutAction, ShortcutBindingSet> table =
          ShortcutDefaults.forPlatform(platform);
      final List<MapEntry<ShortcutAction, ShortcutBindingSet>> entries = table
          .entries
          .toList();
      for (int i = 0; i < entries.length; i++) {
        for (int j = i + 1; j < entries.length; j++) {
          final ShortcutAction a = entries[i].key;
          final ShortcutAction b = entries[j].key;
          for (final ShortcutChannel channel in ShortcutChannel.values) {
            final List<Object> mine = shortcutBindingsInChannel(
              entries[i].value,
              channel,
            );
            final List<Object> theirs = shortcutBindingsInChannel(
              entries[j].value,
              channel,
            );
            for (final Object binding in mine) {
              if (!theirs.contains(binding)) continue;
              if (shortcutBindingsConflict(a, b, binding)) {
                violations.add(
                  '${platform.name} ${a.key} × ${b.key} @ $binding',
                );
              }
            }
          }
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  group('解析走分派计划', () {
    late FushiShortcutRegistry registry;
    setUp(() {
      registry = FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);
    });

    // 弹窗可见时界面手柄处理器的解析口径（与 resolveSurfaceGamepadButton 同一条：
    // resolveInLayers + resolutionLayers(dictionaryPopupVisible: true)）。
    ShortcutAction? withPopup(ShortcutSurface surface, ShortcutInput input) =>
        registry.resolveInLayers(
          surface.resolutionLayers(dictionaryPopupVisible: true),
          input,
        );

    test('漫画页：global 层排在 manga / universal 之后，且冲突检测看得见它（BUG-5662）', () {
      // 用户把 F11（全屏）也绑给漫画「下一页」：漫画页里 F11 翻页、全屏静默失效。
      // 旧冲突检测以为 manga 自成一组，不报；分派计划把 global 排进漫画页，必须报。
      const InputBinding f11 = InputBinding(key: LogicalKeyboardKey.f11);
      expect(
        registry.findConflict(ShortcutAction.mangaPageForward, f11),
        ShortcutAction.globalToggleFullscreen,
      );
      expect(
        registry.resolve(
          ShortcutSurface.manga,
          const KeyboardShortcutInput(
            LogicalKeyboardKey.f11,
            modifiers: <ModifierKey>{},
          ),
        ),
        ShortcutAction.globalToggleFullscreen,
      );
    });

    test('页面键占用「返回上一级」的键会被报出（原「已知限制」）', () {
      const InputBinding esc = InputBinding(key: LogicalKeyboardKey.escape);
      expect(
        registry.findConflict(ShortcutAction.readerPageForward, esc),
        ShortcutAction.globalBack,
      );
    });

    test('TODO-700 有意遮蔽：书内手柄 B 归有声书上一句，不报冲突', () {
      expect(
        shortcutBindingsConflict(
          ShortcutAction.audiobookPrevSentence,
          ShortcutAction.globalBack,
          const GamepadBinding(GamepadButton.b),
        ),
        isFalse,
      );
      expect(
        registry.resolve(
          ShortcutSurface.reader,
          const GamepadShortcutInput(GamepadButton.b),
        ),
        ShortcutAction.audiobookPrevSentence,
      );
    });

    test('视频页 global 层只认全屏键（键盘）', () {
      final ShortcutAction? f11 = registry.resolve(
        ShortcutSurface.video,
        const KeyboardShortcutInput(
          LogicalKeyboardKey.f11,
          modifiers: <ModifierKey>{},
        ),
      );
      expect(f11, ShortcutAction.globalToggleFullscreen);
      final ShortcutAction? pageDown = registry.resolve(
        ShortcutSurface.video,
        const KeyboardShortcutInput(
          LogicalKeyboardKey.pageDown,
          modifiers: <ModifierKey>{},
        ),
      );
      expect(pageDown, isNot(ShortcutAction.globalScrollPageDown));
    });

    test('app 外查词是抢占层：页面键与它撞键时报冲突', () {
      final ShortcutBindingSet ext = registry.bindingsFor(
        ShortcutAction.globalExternalLookup,
      );
      expect(ext.keyboardBindings, isNotEmpty);
      expect(
        registry.findConflict(
          ShortcutAction.readerPageForward,
          ext.keyboardBindings.first,
        ),
        ShortcutAction.globalExternalLookup,
      );
    });

    test('通用兜底层被页面键遮蔽不算冲突（整页滚动 / 焦点导航）', () {
      const InputBinding down = InputBinding(key: LogicalKeyboardKey.arrowDown);
      expect(
        shortcutBindingsConflict(
          ShortcutAction.mangaPageForward,
          ShortcutAction.globalScrollLineDown,
          down,
        ),
        isFalse,
      );
    });

    test('查词弹窗覆盖层的位置按界面声明，与运行时派发一一对应', () {
      // 阅读器 / 视频页：页面处理器经共享入口（surface_shortcut_dispatch.dart）先问
      // 覆盖层（页面手柄键占满了 dpad 上下 / X / Y，不先给弹窗就不可达）；其余界面：
      // 页面层没命中才轮到覆盖层，没有页面处理器的地方由 GamepadService /
      // wrapWithGlobalNavigation 问覆盖层。键盘与手柄同一层（BUG-5968）。
      const Set<ShortcutSurface> popupAbovePage = <ShortcutSurface>{
        ShortcutSurface.reader,
        ShortcutSurface.video,
      };
      const Set<ShortcutSurface> noPopup = <ShortcutSurface>{
        ShortcutSurface.controllerLookup,
        ShortcutSurface.dictionaryPopup,
        ShortcutSurface.globalExternal,
      };
      for (final ShortcutSurface surface in ShortcutSurface.values) {
        final List<ScopeLayer> layers = surface.layers;
        final List<int> overlays = <int>[
          for (int i = 0; i < layers.length; i++)
            if (layers[i].dispatch == ShortcutLayerDispatch.overlay) i,
        ];
        if (noPopup.contains(surface)) {
          expect(overlays, isEmpty, reason: '$surface 不该有弹窗覆盖层');
          continue;
        }
        expect(overlays, hasLength(1), reason: '$surface 须恰好声明一处弹窗覆盖层');
        final int overlay = overlays.single;
        expect(layers[overlay].scope, ShortcutScope.dictionaryPopup);
        // 键盘 + 手柄：滚轮由弹窗 WebView 的 JS 消费，不在 Dart 侧解析；键盘曾经不在
        // 这里，弹窗的键盘绑定除视频页手接的制卡外全部按了没反应（BUG-5968）。
        expect(layers[overlay].channels, <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
        }, reason: '$surface 的弹窗覆盖层须同时覆盖键盘与手柄');
        final List<ShortcutLayerDispatch> before = <ShortcutLayerDispatch>[
          for (int i = 0; i < overlay; i++) layers[i].dispatch,
        ];
        final List<ShortcutLayerDispatch> after = <ShortcutLayerDispatch>[
          for (int i = overlay + 1; i < layers.length; i++) layers[i].dispatch,
        ];
        if (popupAbovePage.contains(surface)) {
          // 抢占层之后、页面层之前。
          expect(before, <ShortcutLayerDispatch>[
            ShortcutLayerDispatch.preempt,
          ], reason: '$surface 的弹窗覆盖层应紧跟抢占层');
          expect(
            after.first,
            ShortcutLayerDispatch.surface,
            reason: '$surface 的弹窗覆盖层应排在页面层之前',
          );
        } else {
          // 页面层（app 根上即它自己的层）之后、app 根兜底之前。
          expect(
            before.skip(1),
            everyElement(ShortcutLayerDispatch.surface),
            reason: '$surface 的弹窗覆盖层应排在页面层之后',
          );
          expect(
            after,
            everyElement(
              surface == ShortcutSurface.appRoot
                  ? ShortcutLayerDispatch.surface
                  : ShortcutLayerDispatch.appRoot,
            ),
            reason: '$surface 的弹窗覆盖层应排在 app 根兜底之前',
          );
        }
      }
    });

    test('弹窗可见时按界面声明的位置解析：阅读器 / 视频页弹窗优先，首页 / 漫画页面优先', () {
      const GamepadShortcutInput y = GamepadShortcutInput(GamepadButton.y);
      const GamepadShortcutInput x = GamepadShortcutInput(GamepadButton.x);
      const GamepadShortcutInput up = GamepadShortcutInput(
        GamepadButton.dpadUp,
      );
      // 弹窗关着：覆盖层不生效，键归页面。
      expect(
        registry.resolve(ShortcutSurface.reader, y),
        ShortcutAction.readerToggleChrome,
      );
      expect(
        registry.resolve(ShortcutSurface.video, x),
        ShortcutAction.videoPreviousSubtitle,
      );
      // 弹窗开着：阅读器 / 视频页弹窗绑定优先。
      expect(
        withPopup(ShortcutSurface.reader, y),
        ShortcutAction.popupPlayAudio,
      );
      expect(
        withPopup(ShortcutSurface.reader, x),
        ShortcutAction.popupMineEntry,
      );
      expect(
        withPopup(ShortcutSurface.video, x),
        ShortcutAction.popupMineEntry,
      );
      expect(
        withPopup(ShortcutSurface.video, up),
        ShortcutAction.popupPrevEntry,
      );
      // 首页 / 漫画：覆盖层排在页面层之后，页面专属键仍优先。
      expect(
        withPopup(ShortcutSurface.home, y),
        ShortcutAction.homeFocusSearch,
      );
      expect(
        withPopup(ShortcutSurface.manga, y),
        ShortcutAction.mangaToggleChrome,
      );
    });

    test('页面里不手写「先问弹窗再问页面」：弹窗优先级只由分派计划决定', () {
      // 行为钉子在 popup_gamepad_mapping_test 的 resolveSurfaceGamepadButton 组；这里
      // 守的是「页面绕过计划自己取弹窗再派发」这一类写法，不只是某一个函数名：
      //   · app 根侧的两个弹窗派发入口（排在页面层之后的覆盖层、P5 卡片路由）与弹窗
      //     钩子登记表都不许出现在页面里——页面要让弹窗排在前面只能在层表里声明，经
      //     resolveSurfaceGamepadButton 解析（视频页弹窗面上的模态选词光标也是：按
      //     ShortcutSurface.dictionaryPopup 解析）；
      //   · 手柄解析的写法由计划推导、不按页面名单：见下一个用例。
      const List<String> forbidden = <String>[
        'tryDictionaryPopupGamepadButton',
        'dispatchDictionaryPopupGamepadButton',
        'DictionaryPopupGamepadRegistry.current',
      ];
      // 弹窗控制器是钩子的登记方（push / pop），不读 current、不派发。
      final List<String> offenders = <String>[
        for (final String root in <String>['lib/src/pages', 'lib/src/media'])
          for (final FileSystemEntity f in Directory(
            root,
          ).listSync(recursive: true))
            if (f is File && f.path.endsWith('.dart'))
              for (final String token in forbidden)
                if (maskComments(f.readAsStringSync()).contains(token))
                  '${f.path}: $token',
      ];
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });

    test('手柄解析须带上计划里的弹窗覆盖层：带覆盖层的界面只经共享入口', () {
      // 「哪些地方必须走共享入口」从分派计划推导，不写页面名单：层表里声明了查词弹窗
      // 覆盖层的界面（resolutionLayers 随 dictionaryPopupVisible 变化），手柄输入在它
      // 上面的解析必须把弹窗可见性带进去，否则覆盖层的位置（排在页面层前还是后）在
      // 运行时不生效——以后把哪个界面的覆盖层挪到页面层之前，那个页面也不会悄悄走
      // 「页面先吃键」。lib 下每一处构造 GamepadShortcutInput 的语句必须属于下列之一：
      //   · 构造出的输入**直接**作为实参交给共享入口（surface_shortcut_dispatch.dart 的
      //     resolveSurfaceShortcut / resolveSurfaceShortcutAction /
      //     tryDictionaryPopupShortcut，键盘与手柄共用，BUG-5968）——按「直接外层调用是
      //     谁」认，且这三个名字只许在那一个文件里声明：注册表的 resolve 不接受弹窗
      //     可见性参数，页面拿不到这个自由参数；手抄一份入口（自己拼
      //     resolveInLayers(resolutionLayers(...))）或同名另写一份都算绕过；
      //   · 解析的界面在计划里没有覆盖层（手柄查词模式 / 查词弹窗 / app 外查词）；
      //   · app 根兜底（resolveAll(ShortcutSurface.appRoot)）：它的覆盖层由同一文件里
      //     先调用的 tryDictionaryPopupGamepadButton 派发；
      //   · triggers(动作, 输入) —— 只问「这个键是不是某个动作」，不做界面解析。
      // 其余（页面直接 resolve(某界面, GamepadShortcutInput(...))、或先构造输入再交给
      // 辅助函数解析）一律算绕过计划。
      bool hasOverlay(ShortcutSurface s) =>
          s.resolutionLayers(dictionaryPopupVisible: true).length !=
          s.resolutionLayers(dictionaryPopupVisible: false).length;
      const Set<String> sharedEntries = <String>{
        'resolveSurfaceShortcut',
        'resolveSurfaceShortcutAction',
        'tryDictionaryPopupShortcut',
      };
      const String entryFile =
          'lib/src/shortcuts/surface_shortcut_dispatch.dart';
      // 构造点、外层调用、所在语句与界面字面量都按语法树取（注释里的同名文本不是
      // AST 节点），不用正则从原文捕获（regex_declaration_body_guard_test）。

      /// [e] 是不是一处 `GamepadShortcutInput(...)` 构造（未解析 AST 里不带 `const` 的
      /// 构造是无 target 的方法调用）。构造函数声明本身不是表达式，不算。
      bool isConstruction(ast.Expression e) => switch (e) {
        ast.InstanceCreationExpression(
          :final ast.ConstructorName constructorName,
        ) =>
          constructorName.name == null &&
              constructorName.type.name.lexeme == 'GamepadShortcutInput',
        ast.MethodInvocation(
          :final ast.Expression? target,
          :final ast.SimpleIdentifier methodName,
        ) =>
          target == null && methodName.name == 'GamepadShortcutInput',
        _ => false,
      };

      /// [e] 作为实参**直接**交给的那个调用的名字；不是实参返回 null。
      String? enclosingCall(ast.Expression e) {
        ast.AstNode? node = e.parent;
        if (node is ast.NamedExpression) node = node.parent;
        if (node is! ast.ArgumentList) return null;
        return switch (node.parent) {
          ast.MethodInvocation(:final ast.SimpleIdentifier methodName) =>
            methodName.name,
          ast.InstanceCreationExpression(
            :final ast.ConstructorName constructorName,
          ) =>
            constructorName.type.name.lexeme,
          _ => null,
        };
      }

      /// [e] 所在的语句（表达式体函数取整个函数体）。
      ast.AstNode statementOf(ast.Expression e) {
        for (ast.AstNode? n = e.parent; n != null; n = n.parent) {
          if ((n is ast.Statement && n is! ast.Block) ||
              n is ast.ExpressionFunctionBody ||
              n is ast.VariableDeclaration) {
            return n;
          }
        }
        return e;
      }

      final List<String> offenders = <String>[];
      final List<String> entryDeclarations = <String>[];
      int checked = 0;
      int viaSharedEntry = 0;
      for (final FileSystemEntity f in Directory(
        'lib',
      ).listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final String src = maskComments(f.readAsStringSync());
        final String path = f.path.replaceAll(r'\', '/');
        final bool declaresEntry = sharedEntries.any(src.contains);
        if (!src.contains('GamepadShortcutInput(') && !declaresEntry) continue;
        final ast.CompilationUnit unit = DartSource.file(path).unit;
        for (final ast.CompilationUnitMember d in unit.declarations) {
          if (d is ast.FunctionDeclaration &&
              sharedEntries.contains(d.name.lexeme)) {
            entryDeclarations.add('$path: ${d.name.lexeme}');
          }
        }
        for (final ast.Expression m in nodesOf<ast.Expression>(unit)) {
          if (!isConstruction(m)) continue;
          checked++;
          if (sharedEntries.contains(enclosingCall(m))) {
            viaSharedEntry++;
            continue;
          }
          final ast.AstNode stmt = statementOf(m);
          if (nodesOf<ast.MethodInvocation>(
            stmt,
          ).any((ast.MethodInvocation i) => i.methodName.name == 'triggers')) {
            continue;
          }
          final List<ShortcutSurface> surfaces = <ShortcutSurface>[
            for (final ast.PrefixedIdentifier s
                in nodesOf<ast.PrefixedIdentifier>(stmt))
              if (s.prefix.name == 'ShortcutSurface')
                ShortcutSurface.values.byName(s.identifier.name),
          ];
          final bool ok =
              surfaces.isNotEmpty &&
              surfaces.every(
                (ShortcutSurface s) =>
                    !hasOverlay(s) ||
                    (s == ShortcutSurface.appRoot &&
                        src.contains('tryDictionaryPopupGamepadButton(')),
              );
          if (!ok) {
            final int line = unit.lineInfo.getLocation(m.offset).lineNumber;
            offenders.add('$path:$line');
          }
        }
      }
      expect(checked, greaterThan(0), reason: '扫描没命中任何构造点，守卫失效');
      expect(
        viaSharedEntry,
        greaterThan(0),
        reason: '没有任何手柄输入经共享入口解析（resolveSurfaceGamepadButton 应委托给它），放行失效',
      );
      expect(entryDeclarations..sort(), <String>[
        for (final String name in sharedEntries.toList()..sort())
          '$entryFile: $name',
      ], reason: '共享入口只许在 $entryFile 声明一次；别处同名另写一份等于手抄入口、绕过计划');
      expect(
        offenders,
        isEmpty,
        reason:
            '这些手柄解析没带上计划里的查词弹窗覆盖层，改走 '
            'resolveSurfaceGamepadButton / 共享入口：\n${offenders.join('\n')}',
      );
    });

    test('首页 / 漫画的手柄 global 归 app 根段：页内不解析（漫画全屏除外），排在弹窗覆盖层之后', () {
      // 首页 / 漫画的手柄处理器不执行 global 动作（解析到也返回未消费冒泡），运行时
      // 顺序是 页面 → tryDictionaryPopupGamepadButton → app 根；计划必须如实反映。
      const GamepadShortcutInput r3 = GamepadShortcutInput(
        GamepadButton.thumbRight,
      );
      registry.updateBinding(
        ShortcutAction.globalOpenAiAssistant,
        const ShortcutBindingSet(
          gamepadBindings: <GamepadBinding>[
            GamepadBinding(GamepadButton.thumbRight),
          ],
        ),
      );
      for (final ShortcutSurface surface in <ShortcutSurface>[
        ShortcutSurface.home,
        ShortcutSurface.manga,
      ]) {
        expect(
          withPopup(surface, r3),
          isNull,
          reason: '$surface 的页面处理器不执行手柄 global 命令，不该在页内解析到它',
        );
      }
      expect(
        registry.resolveAll(ShortcutSurface.appRoot, r3),
        contains(ShortcutAction.globalOpenAiAssistant),
      );
      // 键盘 / 鼠标通道照旧在页内解析（首页滚动仲裁、右键菜单）。
      expect(
        ShortcutSurface.home.resolvedLayers.any(
          (ScopeLayer l) =>
              l.covers(ShortcutAction.globalContextMenu, ShortcutChannel.mouse),
        ),
        isTrue,
      );
      // 漫画手柄全屏在页内执行（inputActionForShortcut），计划里在页面层。
      registry.updateBinding(
        ShortcutAction.globalToggleFullscreen,
        const ShortcutBindingSet(
          gamepadBindings: <GamepadBinding>[
            GamepadBinding(GamepadButton.thumbRight),
          ],
        ),
      );
      expect(
        registry.resolve(ShortcutSurface.manga, r3),
        ShortcutAction.globalToggleFullscreen,
      );
      expect(registry.resolve(ShortcutSurface.home, r3), isNull);
      // 两页的层表里，覆盖层之前的层都不在手柄通道上解析 global 命令（漫画全屏除外）。
      for (final ShortcutSurface surface in <ShortcutSurface>[
        ShortcutSurface.home,
        ShortcutSurface.manga,
      ]) {
        final List<ScopeLayer> layers = surface.layers;
        final int overlay = layers.indexWhere(
          (ScopeLayer l) => l.dispatch == ShortcutLayerDispatch.overlay,
        );
        for (final ScopeLayer l in layers.take(overlay)) {
          if (l.scope != ShortcutScope.global) continue;
          expect(
            l.actionsOn(ShortcutChannel.gamepad),
            surface == ShortcutSurface.manga
                ? everyElement(ShortcutAction.globalToggleFullscreen)
                : isEmpty,
            reason: '$surface 覆盖层之前不该有手柄 global 层',
          );
        }
      }
    });

    test('页面手柄键与弹窗手柄动作撞键报冲突，登记过的页面专属键不报', () {
      const GamepadBinding x = GamepadBinding(GamepadButton.x);
      // 用户把阅读器「打开菜单」绑到 X：阅读器的弹窗覆盖层排在页面层之前，弹窗开着
      // 时 X 被制卡拿走、打开菜单触发不到，必须报。
      expect(
        shortcutBindingsConflict(
          ShortcutAction.readerOpenMenu,
          ShortcutAction.popupMineEntry,
          x,
        ),
        isTrue,
      );
      // 默认的阅读器 X（有声书下一句）/ 视频 X（上一句）在弹窗开着时让给制卡，是
      // 登记在覆盖层上的有意遮蔽；漫画 Y（开关界面）压过发音，登记在漫画层上。
      expect(
        shortcutBindingsConflict(
          ShortcutAction.audiobookNextSentence,
          ShortcutAction.popupMineEntry,
          x,
        ),
        isFalse,
      );
      expect(
        shortcutBindingsConflict(
          ShortcutAction.videoPreviousSubtitle,
          ShortcutAction.popupMineEntry,
          x,
        ),
        isFalse,
      );
      expect(
        shortcutBindingsConflict(
          ShortcutAction.mangaToggleChrome,
          ShortcutAction.popupPlayAudio,
          const GamepadBinding(GamepadButton.y),
        ),
        isFalse,
      );
      // 弹窗动作绑到 B 会压过 app 根的「返回上一级」，必须报。
      expect(
        shortcutBindingsConflict(
          ShortcutAction.popupMineEntry,
          ShortcutAction.globalBack,
          const GamepadBinding(GamepadButton.b),
        ),
        isTrue,
      );
      // 弹窗覆盖层同样登记键盘（BUG-5968：键盘在 app 内经计划解析，不再由弹窗 JS 独占）：
      // 用户把阅读器「打开菜单」与弹窗发音绑到同一个键，阅读器的覆盖层排在页面层之前，
      // 弹窗开着时这个键归发音、打开菜单触发不到，必须报。
      expect(
        shortcutBindingsConflict(
          ShortcutAction.readerOpenMenu,
          ShortcutAction.popupPlayAudio,
          const InputBinding(key: LogicalKeyboardKey.keyT),
        ),
        isTrue,
      );
      // 默认的阅读器 Ctrl+Enter（readerCreateCardFromPopup）与弹窗制卡是同一件事的两条
      // 入口，登记在阅读器覆盖层上的有意遮蔽，不报。
      expect(
        shortcutBindingsConflict(
          ShortcutAction.readerCreateCardFromPopup,
          ShortcutAction.popupMineEntry,
          const InputBinding(
            key: LogicalKeyboardKey.enter,
            modifiers: <ModifierKey>{ModifierKey.ctrl},
          ),
        ),
        isFalse,
      );
    });

    test('resolveAll 按层给出每层的首个命中（app 根焦点导航 → 滚动让位）', () {
      final List<ShortcutAction> hits = registry.resolveAll(
        ShortcutSurface.appRoot,
        const KeyboardShortcutInput(
          LogicalKeyboardKey.arrowDown,
          modifiers: <ModifierKey>{},
        ),
      );
      expect(hits, contains(ShortcutAction.globalScrollLineDown));
    });
  });
}

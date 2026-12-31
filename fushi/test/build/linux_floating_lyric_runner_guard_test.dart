// 源码守卫：Linux 悬浮字幕 / 桌面歌词原生后端（linux/runner/floating_lyric_*）与
// 共用通道契约（lib/src/media/audiobook/floating_lyric_channel.dart）不漂开。
//
// C++ 在 Dart 测试里跑不起来，真机行为由 integration_test/
// linux_floating_lyric_itest.dart（Xvfb）取证；这里锁住结构性前提：
//   ① 平台判据已放开 Linux（floatingLyricBackendAvailableOn 与字体用途同拍），
//      而 runner 确实注册了这条通道——放开判据却没注册 = 入口全亮、点了 Missing
//      PluginException 静默失败；
//   ② Dart 发出的每个方法 Linux 都处理，Linux 回传的每个事件 Dart 都认；
//   ③ 工具条槽表与 Windows kAudiobookSlotActions 同序（Dart 提示表靠下标对齐）；
//   ④ 测试钩子通道只在 FUSHI_TEST_FLOATING_LYRIC 下注册（生产零暴露）；
//   ⑤ Wayland 降级是显式的：layer-shell 运行时 dlopen（不成为构建 / 运行硬依赖），
//      没有 layer-shell 时拒绝穿透并回报 Dart。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AdjacentStrings,
        Argument,
        BinaryExpression,
        Comment,
        CompilationUnit,
        ConstantPattern,
        DartPattern,
        Expression,
        IndexExpression,
        LogicalOrPattern,
        MethodInvocation,
        NamedArgument,
        ParenthesizedPattern,
        SimpleIdentifier,
        SimpleStringLiteral,
        SwitchCase,
        SwitchExpressionCase,
        SwitchPatternCase;
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

String? _literalString(Expression expr) {
  if (expr is SimpleStringLiteral) return expr.value;
  if (expr is AdjacentStrings) return expr.stringValue;
  return null;
}

Set<String> _firstStringArgsOfCalls(CompilationUnit unit, String methodName) {
  final Set<String> out = <String>{};
  for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
    if (call.methodName.name != methodName) continue;
    final List<Argument> args = call.argumentList.arguments;
    if (args.isEmpty || args.first is NamedArgument) continue;
    final String? value = _literalString(args.first.argumentExpression);
    if (value != null) out.add(value);
  }
  return out;
}

void _collectPatternStrings(DartPattern pattern, Set<String> out) {
  switch (pattern) {
    case ConstantPattern(:final Expression expression):
      final String? value = _literalString(expression);
      if (value != null) out.add(value);
    case LogicalOrPattern(
      :final DartPattern leftOperand,
      :final DartPattern rightOperand,
    ):
      _collectPatternStrings(leftOperand, out);
      _collectPatternStrings(rightOperand, out);
    case ParenthesizedPattern(:final DartPattern pattern):
      _collectPatternStrings(pattern, out);
    default:
      break;
  }
}

Set<String> _switchCaseStringLiterals(CompilationUnit unit) {
  final Set<String> out = <String>{};
  for (final SwitchPatternCase branch in nodesOf<SwitchPatternCase>(unit)) {
    _collectPatternStrings(branch.guardedPattern.pattern, out);
  }
  for (final SwitchCase branch in nodesOf<SwitchCase>(unit)) {
    final String? value = _literalString(branch.expression);
    if (value != null) out.add(value);
  }
  return out;
}

void main() {
  final DartSource dartSource = DartSource.file(
    'lib/src/media/audiobook/floating_lyric_channel.dart',
  );
  final DartSource overlayBaseSource = DartSource.file(
    'lib/src/platform/floating_overlay_channel.dart',
  );
  final String channelCc = File(
    'linux/runner/floating_lyric_channel.cc',
  ).readAsStringSync();
  final String windowCc = File(
    'linux/runner/floating_lyric_window.cc',
  ).readAsStringSync();
  final String app = File('linux/runner/my_application.cc').readAsStringSync();
  final String cmake = File('linux/runner/CMakeLists.txt').readAsStringSync();
  final String winToolbar = File(
    'windows/runner/hook_toolbar_window.h',
  ).readAsStringSync();

  test('① 判据放开 Linux，且 runner 注册了通道', () {
    final Expression availableExpr = dartSource.arrowExpression(
      'floatingLyricBackendAvailableOn',
    );
    final bool acceptsLinux = nodesOf<BinaryExpression>(availableExpr).any((
      BinaryExpression b,
    ) {
      if (b.operator.lexeme != '==') return false;
      bool matches(Expression id, Expression lit) =>
          id is SimpleIdentifier &&
          id.name == 'operatingSystem' &&
          _literalString(lit) == 'linux';
      return matches(b.leftOperand, b.rightOperand) ||
          matches(b.rightOperand, b.leftOperand);
    });
    expect(acceptsLinux, isTrue, reason: 'Linux 有原生后端，判据必须认它');

    // 只匹配 `isLinux`，不写完整的 Platform 判据字面量：dist_test 按源码里的
    // 平台判据把整个套件钉到对应平台跑。
    final DartSource readerSettings = DartSource.file(
      'lib/src/reader/reader_settings.dart',
    );
    final Expression fontTargetExpr = readerSettings.arrowExpression(
      'isFontTargetAvailableOnPlatform',
    );
    final bool fontAllowsLinux = nodesOf<SwitchExpressionCase>(fontTargetExpr)
        .any((SwitchExpressionCase branch) {
          if (!sameCode(
            branch.guardedPattern.pattern.toSource(),
            'FontTarget.floatingLyric',
          )) {
            return false;
          }
          return nodesOf<SimpleIdentifier>(branch.expression).any(
            (SimpleIdentifier id) =>
                id.thisOrAncestorOfType<Comment>() == null &&
                id.name == 'isLinux',
          );
        });
    expect(fontAllowsLinux, isTrue, reason: '悬浮字幕字体用途必须随后端同拍在 Linux 显示');
    expect(channelCc, contains('fushi_channels::kFloatingLyric'));
    expect(app, contains('fushi_floating_lyric_new(messenger, window)'));
    expect(app, contains('fushi_floating_lyric_free'));
    expect(cmake, contains('"floating_lyric_channel.cc"'));
    expect(cmake, contains('"floating_lyric_window.cc"'));
  });

  test('② Dart → native 方法 Linux 全接，native → Dart 事件 Dart 全认', () {
    final Set<String> outgoing = <String>{
      ..._firstStringArgsOfCalls(dartSource.unit, 'invokeMethod'),
      // FloatingOverlayChannel 的四个公共操作。
      ..._firstStringArgsOfCalls(overlayBaseSource.unit, '_safeInvoke'),
    };
    expect(outgoing, containsAll(<String>['show', 'updateText', 'setLocked']));
    for (final String method in outgoing) {
      expect(
        channelCc,
        contains('method == "$method"'),
        reason: 'Linux runner 没处理 $method：Dart 调过去落成 notImplemented',
      );
    }

    final Set<String> handled = _switchCaseStringLiterals(dartSource.unit);
    final Set<String> emitted = <String>{
      ...RegExp(
        r'Invoke\(self, "(\w+)"',
      ).allMatches(channelCc).map((RegExpMatch m) => m.group(1)!),
    };
    expect(
      emitted,
      containsAll(<String>[
        'lookupText',
        'lockChanged',
        'passThroughChanged',
        'windowRectChanged',
      ]),
    );
    for (final String event in emitted) {
      expect(handled, contains(event), reason: 'Dart 不认 Linux 回传的 $event');
    }
    // 点词回传的字矩形四个字段名与 Dart _wordRect 读的一致。
    final Set<String> argsKeys = <String>{
      for (final IndexExpression idx in nodesOf<IndexExpression>(
        dartSource.unit,
      ))
        if (receiverOf(idx) is SimpleIdentifier &&
            (receiverOf(idx)! as SimpleIdentifier).name == 'args')
          if (_literalString(idx.index) case final String k) k,
    };
    for (final String key in <String>[
      'wordLeft',
      'wordTop',
      'wordWidth',
      'wordHeight',
    ]) {
      expect(channelCc, contains('"$key"'));
      expect(argsKeys, contains(key));
    }
  });

  test('③ 工具条槽表与 Windows kAudiobookSlotActions 同序', () {
    final Match? win = RegExp(
      r'kAudiobookSlotActions\[kAudiobookSlotCount\] = \{([\s\S]*?)\};',
    ).firstMatch(winToolbar);
    expect(win, isNotNull);
    final List<String> windowsSlots = RegExp(
      r'"(\w+)"',
    ).allMatches(win!.group(1)!).map((RegExpMatch m) => m.group(1)!).toList();
    final Match? linux = RegExp(
      r'static const std::vector<std::string> actions = \{([\s\S]*?)\};',
    ).firstMatch(windowCc);
    expect(linux, isNotNull, reason: 'Linux SlotActions 表必须存在');
    final List<String> linuxSlots = RegExp(
      r'"(\w+)"',
    ).allMatches(linux!.group(1)!).map((RegExpMatch m) => m.group(1)!).toList();
    expect(
      linuxSlots,
      windowsSlots,
      reason: 'Dart 提示表按下标对齐 native 槽表：Linux 与 Windows 必须同序同长',
    );
  });

  test('④ 测试钩子通道只在 FUSHI_TEST_FLOATING_LYRIC 下注册', () {
    expect(channelCc, contains('"FUSHI_TEST_FLOATING_LYRIC"'));
    expect(
      RegExp(
        r'if \(g_getenv\(kTestEnv\) != nullptr\) \{\s*self->test_channel =',
      ).hasMatch(channelCc),
      isTrue,
    );
  });

  test('⑤ Wayland 降级显式：layer-shell 运行时加载，无 layer-shell 拒绝穿透', () {
    expect(windowCc, contains('dlopen("libgtk-layer-shell.so.0"'));
    expect(
      RegExp(r'pkg_check_modules\([^)]*gtk-layer-shell').hasMatch(cmake),
      isFalse,
      reason: 'layer-shell 只能运行时可选，不能成为构建依赖',
    );
    expect(
      RegExp(
        r'enabled && backend_ == Backend::kWaylandToplevel\)[\s\S]{0,400}'
        r'on_pass_through_\(false\)',
      ).hasMatch(windowCc),
      isTrue,
      reason: '没有 layer-shell 的 Wayland 窗放不回原位也置不了顶，必须拒绝穿透并回报',
    );
  });
}

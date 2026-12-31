// tests-for-changes: fushi/lib/src/**
// Apple（Cupertino，iOS 27 / macOS 27）设计系统的令牌守卫：与 M3E 令牌守卫
// （m3e_design_system_static_test.dart）对称。M3E 守卫跳过 Apple 专属文件，本
// 守卫只扫它们（判据共用 test/helpers/apple_design_sources.dart），审四件事：
//
// 1. 不用 M3E 专属令牌（FushiBorderRadius / FushiRadii / FushiM3eShape /
//    kFushiMd3* / tokens.radii）——Apple 圆角走 FushiAppleRadii。双系统分派的
//    共享令牌（context.fushiType、fushiCardBorderRadius、FushiDesignTokens 的
//    间距）不在此列。
// 2. 不画裸 Material 控件（IconButton / ListTile / AlertDialog / showMenu …）
//    ——走 Fushi* 共享组件的 Apple 分支（用户 2026-11-24：Material 与 Cupertino
//    不混搭）。
// 3. 不读 Material 色调角色（colorScheme.* / ColorScheme）——颜色走
//    appleColorsOf；只允许读 colorScheme.brightness。
// 4. 固定圆角不写数字字面量（`Radius.circular(8)` / `circular(6 * k)`）——走
//    FushiAppleRadii 刻度。胶囊（`extent / 2`）与随边长成比例的连续曲率
//    （`side * 0.22`）是派生几何，不受限。
//
// 豁免按「文件 → 规则」逐条登记并写明理由；登记了却不再命中的过期项判红。

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart'
    show
        Argument,
        ArgumentList,
        AstNode,
        BinaryExpression,
        Comment,
        CompilationUnit,
        DoubleLiteral,
        Expression,
        InstanceCreationExpression,
        IntegerLiteral,
        MethodInvocation,
        NamedArgument,
        NamedType,
        PrefixedIdentifier,
        PropertyAccess,
        SimpleIdentifier;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/apple_design_sources.dart';
import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

const List<String> _ruleNames = <String>[
  'm3e-token',
  'material-control',
  'material-tone',
  'literal-radius',
];

const Set<String> _materialControls = <String>{
  'IconButton',
  'AlertDialog',
  'SimpleDialog',
  'ListTile',
  'SwitchListTile',
  'CheckboxListTile',
  'RadioListTile',
  'PopupMenuButton',
  'Card',
  'InkWell',
  'InkResponse',
  'FilledButton',
  'ElevatedButton',
  'OutlinedButton',
  'TextButton',
  'SegmentedButton',
  'Chip',
  'ActionChip',
  'FilterChip',
  'ChoiceChip',
  'InputChip',
  'Switch',
  'Checkbox',
  'Radio',
  'Slider',
  'AppBar',
  'SliverAppBar',
  'NavigationBar',
  'NavigationRail',
  'BottomNavigationBar',
  'FloatingActionButton',
  'Divider',
  'VerticalDivider',
  'SnackBar',
  'Tooltip',
  'DropdownButton',
  'TabBar',
  'ExpansionTile',
  'Material',
};

const Set<String> _materialDialogs = <String>{
  'showDialog',
  'showModalBottomSheet',
  'showMenu',
};

typedef _RuleHit = ({int line, String detail});

bool _isColorSchemeBrightness(SimpleIdentifier id) {
  final AstNode? parent = id.parent;
  if (parent is PrefixedIdentifier) {
    if (identical(parent.prefix, id)) {
      return parent.identifier.name == 'brightness';
    }
    if (identical(parent.identifier, id)) {
      final AstNode? grand = parent.parent;
      return grand is PropertyAccess && grand.propertyName.name == 'brightness';
    }
  }
  if (parent is PropertyAccess) {
    if (identical(receiverOf(parent), id)) {
      return parent.propertyName.name == 'brightness';
    }
    if (identical(parent.propertyName, id)) {
      final AstNode? grand = parent.parent;
      return grand is PropertyAccess && grand.propertyName.name == 'brightness';
    }
  }
  return false;
}

bool _isNumericLiteral(Expression e) =>
    e is IntegerLiteral || e is DoubleLiteral;

bool _isLiteralRadiusArg(Expression expr) {
  final Expression u = expr.unParenthesized;
  if (_isNumericLiteral(u)) return true;
  return u is BinaryExpression &&
      u.operator.lexeme == '*' &&
      _isNumericLiteral(u.leftOperand.unParenthesized);
}

List<Expression> _positionalArgs(ArgumentList list) => <Expression>[
  for (final Argument a in list.arguments)
    if (a is! NamedArgument) a.argumentExpression,
];

List<_RuleHit> _ruleHits(String rule, CompilationUnit unit) {
  int lineOf(AstNode n) => unit.lineInfo.getLocation(n.offset).lineNumber;
  final List<_RuleHit> out = <_RuleHit>[];
  switch (rule) {
    case 'm3e-token':
      for (final PrefixedIdentifier p in nodesOf<PrefixedIdentifier>(unit)) {
        if (p.thisOrAncestorOfType<Comment>() != null) continue;
        if (p.prefix.name == 'FushiBorderRadius' ||
            p.identifier.name == 'radii') {
          out.add((line: lineOf(p), detail: p.toSource()));
        }
      }
      for (final PropertyAccess p in nodesOf<PropertyAccess>(unit)) {
        if (p.thisOrAncestorOfType<Comment>() != null) continue;
        if (p.propertyName.name == 'radii') {
          out.add((line: lineOf(p), detail: '.radii'));
        }
      }
      for (final MethodInvocation m in nodesOf<MethodInvocation>(unit)) {
        if (m.thisOrAncestorOfType<Comment>() != null) continue;
        final Expression? recv = chainReceiverOf(m);
        if (recv is SimpleIdentifier && recv.name == 'FushiBorderRadius') {
          out.add((
            line: lineOf(m),
            detail: 'FushiBorderRadius.${m.methodName.name}',
          ));
        } else if (!isBareCall(m) && m.methodName.name == 'radii') {
          out.add((line: lineOf(m), detail: '.radii'));
        }
      }
      for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(unit)) {
        if (id.thisOrAncestorOfType<Comment>() != null) continue;
        final String name = id.name;
        if (name == 'FushiRadii' ||
            name == 'FushiM3eShape' ||
            name.startsWith('kFushiMd3')) {
          out.add((line: lineOf(id), detail: name));
        }
      }
      for (final NamedType t in nodesOf<NamedType>(unit)) {
        if (t.thisOrAncestorOfType<Comment>() != null) continue;
        // `const FushiRadii.x()` 未解析时类名落在 importPrefix 上。
        final AstNode? owner = t.parent?.parent;
        final String name =
            owner is InstanceCreationExpression &&
                identical(owner.constructorName.type, t)
            ? constructedNameOf(owner).type
            : t.name.lexeme;
        if (name == 'FushiRadii' ||
            name == 'FushiM3eShape' ||
            name == 'FushiBorderRadius') {
          out.add((line: lineOf(t), detail: name));
        }
      }
    case 'material-control':
      for (final InstanceCreationExpression e
          in nodesOf<InstanceCreationExpression>(unit)) {
        final String typeName = constructedNameOf(e).type;
        if (_materialControls.contains(typeName)) {
          out.add((line: lineOf(e), detail: e.constructorName.toSource()));
        }
      }
      for (final MethodInvocation m in nodesOf<MethodInvocation>(unit)) {
        if (isBareCall(m)) {
          final String name = m.methodName.name;
          if (_materialControls.contains(name) ||
              _materialDialogs.contains(name)) {
            out.add((line: lineOf(m), detail: '$name('));
          }
        } else if (chainReceiverOf(m) case final SimpleIdentifier cls
            when _materialControls.contains(cls.name)) {
          out.add((
            line: lineOf(m),
            detail: '${cls.name}.${m.methodName.name}(',
          ));
        }
      }
    case 'material-tone':
      for (final NamedType t in nodesOf<NamedType>(unit)) {
        if (t.thisOrAncestorOfType<Comment>() != null) continue;
        if (t.name.lexeme == 'ColorScheme') {
          out.add((line: lineOf(t), detail: 'ColorScheme'));
        }
      }
      for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(unit)) {
        if (id.thisOrAncestorOfType<Comment>() != null) continue;
        if (id.name == 'ColorScheme') {
          out.add((line: lineOf(id), detail: 'ColorScheme'));
        } else if (id.name == 'colorScheme' && !_isColorSchemeBrightness(id)) {
          out.add((line: lineOf(id), detail: 'colorScheme'));
        }
      }
    case 'literal-radius':
      for (final MethodInvocation m in nodesOf<MethodInvocation>(unit)) {
        final String method = m.methodName.name;
        if (method != 'circular' && method != 'elliptical') continue;
        final Expression? recv = chainReceiverOf(m);
        if (recv is! SimpleIdentifier || !recv.name.endsWith('Radius')) {
          continue;
        }
        final List<Expression> positional = _positionalArgs(m.argumentList);
        if (positional.isNotEmpty && _isLiteralRadiusArg(positional.first)) {
          out.add((line: lineOf(m), detail: m.toSource()));
        }
      }
      for (final InstanceCreationExpression e
          in nodesOf<InstanceCreationExpression>(unit)) {
        final (type: String typeName, constructor: String? ctor) =
            constructedNameOf(e);
        if (!typeName.endsWith('Radius') ||
            (ctor != 'circular' && ctor != 'elliptical')) {
          continue;
        }
        final List<Expression> positional = _positionalArgs(e.argumentList);
        if (positional.isNotEmpty && _isLiteralRadiusArg(positional.first)) {
          out.add((line: lineOf(e), detail: e.toSource()));
        }
      }
  }
  return out;
}

/// 审过的豁免：文件 → 规则 → 理由。
const Map<String, Map<String, String>> _allowed = <String, Map<String, String>>{
  'lib/src/utils/components/glass/fushi_apple_palette.dart': <String, String>{
    'material-tone':
        'Apple 色板本身：appleColorsOf 在非玻璃主题下从 colorScheme 现算 Apple '
        '系统色，appleColorScheme 把 Apple 系统色写回 ColorScheme 槽位供少数 '
        'Material 表面使用——它就是两套颜色之间的唯一映射源。',
  },
};

void main() {
  late final List<SourceFile> files;

  setUpAll(() {
    files = dartSourcesUnder('lib/src')
        .where((SourceFile file) => isAppleDesignOnlySource(file.path))
        .toList(growable: false);
  });

  test('Apple-only source classification excludes Apple service names', () {
    for (final String path in <String>[
      'lib/src/pages/implementations/srs/apple/apple_srs_charts.dart',
      'lib/src/media/audiobook/lyrics_player/lyrics_player_apple.dart',
      'lib/src/pages/implementations/music/music_lyrics_page_apple.part.dart',
      'lib/src/utils/components/glass/fushi_apple_palette.dart',
      'lib/src/utils/adaptive/nav_rail/apple_sidebar_tabs.part.dart',
    ]) {
      expect(isAppleDesignOnlySource(path), isTrue, reason: path);
    }
    for (final String path in <String>[
      'lib/src/media/music/apple_music/apple_music_web_login_page.dart',
      'lib/src/pages/implementations/music/music_apple_music_pages.dart',
      'lib/src/asr_host/apple_speech_channel.dart',
      'lib/src/platform/home_widgets/apple_widgets_host.dart',
      'lib/src/pages/implementations/home_dashboard_page.dart',
      'lib/src/utils/components/pineapple_widget.dart',
    ]) {
      expect(isAppleDesignOnlySource(path), isFalse, reason: path);
    }
  });

  test('Apple-only files use Apple tokens and Apple components only', () {
    expectScanScale(
      files.length,
      what: 'lib/src 下的 Apple 设计系统专属 .dart',
      atLeast: 50,
      measured: 65,
    );
    final List<String> violations = <String>[];
    final Map<String, Set<String>> liveAllowed = <String, Set<String>>{};
    for (final SourceFile file in files) {
      final String path = file.path;
      final CompilationUnit unit = file.unit;
      final Map<String, String> allowedRules =
          _allowed[path] ?? const <String, String>{};
      for (final String rule in _ruleNames) {
        final List<_RuleHit> hits = _ruleHits(rule, unit);
        if (hits.isEmpty) continue;
        if (allowedRules.containsKey(rule)) {
          liveAllowed.putIfAbsent(path, () => <String>{}).add(rule);
          continue;
        }
        for (final _RuleHit hit in hits) {
          violations.add('$path:${hit.line} [$rule] ${hit.detail}');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          'Apple 专属文件里出现了 M3E 令牌 / 裸 Material 控件 / Material 色调 / '
          '数字圆角。圆角走 FushiAppleRadii，颜色走 appleColorsOf，控件走 Fushi* '
          '共享组件的 Apple 分支；确属例外的在 _allowed 里按规则登记理由。',
    );
    final List<String> stale = <String>[
      for (final MapEntry<String, Map<String, String>> entry
          in _allowed.entries)
        for (final String rule in entry.value.keys)
          if (!(liveAllowed[entry.key]?.contains(rule) ?? false))
            '${entry.key} [$rule]',
    ];
    expect(stale, isEmpty, reason: '豁免已不再命中，删掉过期登记。');
  });

  test('rules catch the forms they are meant to ban', () {
    bool hits(String rule, String code) {
      final CompilationUnit unit = parseString(
        content: 'Future<void> _f() async { _use($code); }',
        throwIfDiagnostics: false,
      ).unit;
      return _ruleHits(rule, unit).isNotEmpty;
    }

    expect(hits('m3e-token', 'borderRadius: FushiBorderRadius.chip,'), isTrue);
    expect(hits('m3e-token', 'FushiM3eShape.cardRadius'), isTrue);
    expect(hits('m3e-token', 'context.fushiType.bodyMedium'), isFalse);
    expect(
      hits('material-control', 'child: IconButton(onPressed: null, icon: x),'),
      isTrue,
    );
    expect(hits('material-control', 'const Card(child: x)'), isTrue);
    expect(hits('material-control', 'const Card.filled(child: x)'), isTrue);
    expect(
      hits(
        'material-control',
        'await showMenu<int>(context: c, position: p, items: const [])',
      ),
      isTrue,
    );
    expect(hits('material-control', 'FushiCardControl(child: x)'), isFalse);
    expect(hits('material-control', 'actions.showMenu(game)'), isFalse);
    expect(
      hits('material-tone', 'Theme.of(context).colorScheme.primary'),
      isTrue,
    );
    expect(hits('material-tone', 'theme.colorScheme.brightness'), isFalse);
    expect(hits('material-tone', 'colorScheme: chromeScheme,'), isFalse);
    expect(hits('literal-radius', 'BorderRadius.circular(8)'), isTrue);
    expect(hits('literal-radius', 'BorderRadius.circular(6 * k)'), isTrue);
    expect(hits('literal-radius', 'const Radius.circular(12),'), isTrue);
    expect(
      hits('literal-radius', 'BorderRadius.circular(height / 2)'),
      isFalse,
    );
    expect(
      hits('literal-radius', 'BorderRadius.circular(side * 0.22)'),
      isFalse,
    );
  });
}

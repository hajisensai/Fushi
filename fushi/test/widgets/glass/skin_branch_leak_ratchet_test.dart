import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/design_predicate_scan.dart';
import '../../helpers/source_guard.dart';

// 「皮肤分支外泄」棘轮（架构重构 O2「皮肤分支收进组件」的地基）：设计系统判据
// 该只在公共组件层（`lib/src/utils/components/**`、`lib/src/utils/adaptive/**`）
// 里被读，功能页经公共组件拿到两套外观，不自己判。存量还没迁（O2 的活），
// 这里把「组件层之外每个文件读了多少次皮肤判据」冻成基线，按**出现处**计数、
// 数量必须与基线相等：
//
// - 多了（基线外的文件新读判据，或基线里的文件多读一处）→ 红：把分支收进公共
//   组件，不往基线里加；
// - 少了 → 也红：把基线那一行改小 / 删掉。所以基线每一行只会变小。
//
// 「读皮肤判据」认全，不只是三个函数调用：
// - 判据函数：`isGlassDesign` / `isGlassDesignTheme` / `glassMaterialOf`；
// - 绕开函数直接读源头：主题扩展 `FushiGlassTheme`（`extension<FushiGlassTheme>()
//   ?.glassDesign`、`.material`）、字段 / 具名参数 `glassDesign`、
//   `ThemeNotifier.designSystem`（`designSystem == 'glass'`）与 `.glassMaterial`、
//   偏好键字面量 `'design_system'`；
// - 转手：任何顶层 / extension 的 `bool` / `FushiGlassMaterial` 声明只要体里读了
//   上面任一项，它的名字就是皮肤判据（`videoAppleChrome`、
//   `videoM3eChrome`、`adaptiveSegmentedUsesPill`……以及以后任何人新包的
//   一层）。这份名单是从源码求出的传递闭包，不是手写的——组件层里包的一层被
//   功能页拿去分支，同样数到。
//
// 数的是「读判据的地方」（含 `import … show isGlassDesign` 那一处），不是分支
// 数：`final bool apple = isGlassDesign(context);` 之后拿 `apple` 分十次支只算
// 一处读。认不到的：判据换了名字经构造参数 / 对象字段带出去（`Foo(apple: …)`、
// `geometry.apple`）再被别处读。这两种靠 O2 迁移时把读判据的那一处收走来消掉。
//
// 基线是 skin_branch_leak_baseline.txt，一行 `路径: 次数`、按路径字典序。
// 改小基线：照失败信息里给的行改；或
// `SKIN_BRANCH_LEAK_WRITE=1 dart tool/heavy.dart --here -- flutter test
// test/widgets/glass/skin_branch_leak_ratchet_test.dart --no-pub` 重写（重写后
// 看 diff：任何一行变大、任何新增行都是回退，不提交）。

const String _baselinePath = 'test/widgets/glass/skin_branch_leak_baseline.txt';

/// 公共组件层：皮肤分支本来就该住在这里。
const List<String> _componentLayers = <String>[
  'lib/src/utils/components/',
  'lib/src/utils/adaptive/',
];

/// 皮肤判据的源头（种子）。
const String skinSeed =
    r'\b(?:isGlassDesign|isGlassDesignTheme|glassMaterialOf|FushiGlassTheme'
    r'|glassDesign|glassMaterial|designSystem)\b';

/// 设计系统偏好键的字面量（字符串内容在遮蔽后的代码里看不到，单独数）。
final RegExp _skinPrefLiteral = RegExp(r'''(['"])design_system\1''');

/// 全库皮肤判据：种子 + 顶层声明的传递闭包。
RegExp skinPredicateOf(MaskedSources sources) {
  final Set<String> derived = derivedPredicateNames(
    sources,
    seed: skinSeed,
    returnTypes: const <String>['bool', 'FushiGlassMaterial'],
  );
  return RegExp(
    derived.isEmpty ? skinSeed : '$skinSeed|\\b(?:${derived.join('|')})\\b',
  );
}

/// 组件层之外每个文件读皮肤判据的次数（0 次的不列）。
Map<String, int> skinPredicateReads(MaskedSources sources) {
  final RegExp predicate = skinPredicateOf(sources);
  final Map<String, int> reads = <String, int>{};
  for (final MapEntry<String, String> entry in sources.raw.entries) {
    final String path = entry.key;
    if (_componentLayers.any(path.startsWith)) continue;
    final String source = entry.value;
    final bool literal = source.contains('design_system');
    // 快路径：不提判据名字的文件免掉整文件词法扫描。
    if (!literal && !predicate.hasMatch(source)) continue;
    int count = predicate.allMatches(sources.code(path)).length;
    if (literal) {
      count += _skinPrefLiteral.allMatches(maskComments(source)).length;
    }
    if (count > 0) reads[path] = count;
  }
  return reads;
}

/// 契约成员里的皮肤布尔：用到 `FushiSkinContract` 的文件里，声明成 `bool` 且名字
/// 就是皮肤本身（apple / glass / material / m3e / cupertino，可带 is 前缀）的字段
/// 或 getter（类成员层级 = 两格缩进；方法体里的局部变量不归这条管）。返回
/// `路径:行号`。
final RegExp _skinBoolMember = RegExp(
  r'^  (?:(?:static|final|late|const|abstract)\s+)*bool\s+(?:get\s+)?(?:is)?'
  r'(?:[Aa]pple|[Gg]lass|[Mm]aterial|[Mm]3e|[Cc]upertino)\b',
  multiLine: true,
);

List<String> skinContractBoolLeaks(Map<String, String> files) => <String>[
  for (final MapEntry<String, String> entry in files.entries)
    if (entry.value.contains('FushiSkinContract'))
      for (final int offset
          in _skinBoolMember
              .allMatches(maskComments(entry.value))
              .map((RegExpMatch match) => match.start))
        '${entry.key}:${'\n'.allMatches(entry.value.substring(0, offset)).length + 1}',
];

Map<String, int> _readsIn(Map<String, String> files) =>
    skinPredicateReads(MaskedSources(files));

void main() {
  test('组件层之外读皮肤判据的地方只减不增', () {
    final Map<String, int> actual = skinPredicateReads(
      MaskedSources(readLibSources()),
    );
    final List<String> actualLines = <String>[
      for (final String path in actual.keys.toList()..sort())
        '$path: ${actual[path]}',
    ];
    if (Platform.environment['SKIN_BRANCH_LEAK_WRITE'] == '1') {
      File(_baselinePath).writeAsStringSync('${actualLines.join('\n')}\n');
    }

    final List<String> baselineLines = File(_baselinePath)
        .readAsLinesSync()
        .map((String line) => line.trim())
        .where((String line) => line.isNotEmpty)
        .toList();
    final Map<String, int> baseline = <String, int>{};
    for (final String line in baselineLines) {
      final int colon = line.lastIndexOf(': ');
      expect(colon, greaterThan(0), reason: '基线行不是「路径: 次数」：$line');
      final String path = line.substring(0, colon);
      expect(baseline, isNot(contains(path)), reason: '基线里有重复行：$path');
      baseline[path] = int.parse(line.substring(colon + 2));
    }
    expect(
      baseline.keys.toList(),
      baseline.keys.toList()..sort(),
      reason: '基线要按路径字典序排好',
    );

    final List<String> grown = <String>[];
    final List<String> shrunk = <String>[];
    for (final String path in <String>{...actual.keys, ...baseline.keys}) {
      final int now = actual[path] ?? 0;
      final int was = baseline[path] ?? 0;
      if (now > was) grown.add('$path: $now（基线 $was）');
      if (now < was) {
        shrunk.add(now == 0 ? '$path（删掉这一行）' : '$path: $now（基线 $was）');
      }
    }
    expect(
      grown..sort(),
      isEmpty,
      reason:
          '这些文件在公共组件层之外新读了皮肤判据（isGlassDesign / '
          'glassMaterialOf / FushiGlassTheme / designSystem，或转手它们的顶层'
          '函数）。把分支收进 utils/components 或 utils/adaptive 的公共组件，'
          '不要往基线里加：\n${grown.join('\n')}',
    );
    expect(
      shrunk..sort(),
      isEmpty,
      reason: '这些文件读皮肤判据的地方变少了，把 $_baselinePath 里对应的行改小：\n${shrunk.join('\n')}',
    );
  });

  test('转手皮肤判据的顶层函数是从源码推出来的，不是手写名单', () {
    final MaskedSources sources = MaskedSources(readLibSources());
    final RegExp predicate = skinPredicateOf(sources);
    for (final String wrapper in <String>[
      // 功能层自己包的。
      'videoAppleChrome(context)',
      'videoM3eChrome(context)',
      // 组件层包的、被功能页拿去分支的。
      'adaptiveSegmentedUsesPill(context)',
    ]) {
      expect(predicate.hasMatch(wrapper), isTrue, reason: wrapper);
    }
  });

  test('页面级皮肤契约不转手皮肤布尔', () {
    expect(
      skinContractBoolLeaks(readLibSources()),
      isEmpty,
      reason:
          '实现 FushiSkinContract 的契约成员要按设计决策命名'
          '（titleOverlaysChrome、resumeFabEnabled……），不能是 apple / glass / '
          'isMaterial 这类皮肤布尔——那等于把 isGlassDesign 换个名字带出去。',
    );
  });

  group('守卫自检', () {
    const String page = 'lib/src/pages/some_page.dart';

    test('契约里的皮肤布尔成员被认出，按决策命名的不算', () {
      expect(
        skinContractBoolLeaks(<String, String>{
          page: '''
final class _S implements FushiSkinContract {
  final bool apple;
  bool get isGlass => true;
  final bool resumeFabEnabled;
  Widget build(BuildContext context) {
    final bool apple = true;
    return const SizedBox();
  }
}
''',
        }),
        <String>['$page:2', '$page:3'],
        reason: '方法体里的局部变量不是契约成员',
      );
      expect(
        skinContractBoolLeaks(<String, String>{
          page: 'final class _S { final bool apple; }',
        }),
        isEmpty,
        reason: '没用到契约的文件不归这条管',
      );
    });

    test('功能页里调判据函数，按出现处计数', () {
      expect(
        _readsIn(<String, String>{
          page: '''
Widget build(BuildContext context) {
  final FushiGlassMaterial m = glassMaterialOf(context);
  final bool themed = isGlassDesignTheme(Theme.of(context));
  return isGlassDesign(context) ? const A() : const B();
}
''',
        }),
        <String, int>{page: 3},
      );
    });

    test('绕开判据函数直接读主题扩展 / 主题模型 / 偏好键，同样算', () {
      for (final String source in <String>[
        'final bool apple = base.extension<FushiGlassTheme>()?.glassDesign == true;',
        "final bool apple = appModel.themeNotifier.designSystem == 'glass';",
        'final bool flat = notifier.glassMaterial == FushiGlassMaterial.off;',
        "final bool apple = prefs['design_system'] == 'glass';",
        'final Widget w = Preview(glassDesign: true);',
      ]) {
        expect(
          _readsIn(<String, String>{page: source}),
          isNotEmpty,
          reason: source,
        );
      }
    });

    test('转手判据的顶层函数被拿去分支，同样算（闭包是传递的）', () {
      final Map<String, int> reads = _readsIn(<String, String>{
        'lib/src/utils/components/fushi_x.dart': '''
bool fushiUsesAppleRows(BuildContext context) => isGlassDesign(context);

bool fushiUsesAppleRowInsets(BuildContext context) =>
    fushiUsesAppleRows(context) && !compact(context);

extension FushiSkinContext on BuildContext {
  bool get usesAppleRows => fushiUsesAppleRows(this);
}
''',
        page: '''
Widget build(BuildContext context) {
  final Widget row = context.usesAppleRows ? const C() : const D();
  return fushiUsesAppleRowInsets(context) ? const A() : const B();
}
''',
      });
      expect(reads, <String, int>{page: 2});
    });

    test('公共组件层里读判据不算', () {
      const String source = 'void f() => use(isGlassDesign(context));';
      expect(
        _readsIn(<String, String>{
          'lib/src/utils/components/fushi_x.dart': source,
          'lib/src/utils/adaptive/adaptive_x.dart': source,
        }),
        isEmpty,
      );
    });

    test('只在注释、文档引用或无关字符串里提到不算', () {
      const String source = '''
/// 见 [isGlassDesign]。
// isGlassDesign(context) 的结果由公共组件消费；偏好键是 'design_system'。
const String note = 'isGlassDesign(context)';
''';
      expect(_readsIn(<String, String>{page: source}), isEmpty);
    });

    test('同一个文件多读一处，次数就变', () {
      const String once = 'void f() => use(isGlassDesign(context));';
      expect(_readsIn(<String, String>{page: once}), <String, int>{page: 1});
      expect(
        _readsIn(<String, String>{
          page: '$once\nvoid g() => use(isGlassDesign(other));',
        }),
        <String, int>{page: 2},
      );
    });
  });
}

import 'package:fushi_lints/src/rules/no_raw_design_controls.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<NoRawDesignControlsTest>(NoRawDesignControlsTest.new, <
    String,
    RuleCase<NoRawDesignControlsTest>
  >{
    'rawSegmentedButton_reported': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

Widget build() => SegmentedButton<int>();
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'SegmentedButton<int>', occurrence: 0),
      ]);
    },
    'prefixedImport_stillReported': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart' as m;

m.Widget build() => const m.Card.filled();
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'm.Card.filled'),
      ]);
    },
    'cupertinoSegments_and_tabBar_reported': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

Object a() => CupertinoSlidingSegmentedControl<int>();
Widget b() => const TabBar.secondary();
Widget c() => const ListTile();
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'CupertinoSlidingSegmentedControl<int>'),
        t.lintAt(src, 'TabBar.secondary'),
        t.lintAt(src, 'ListTile', occurrence: 0),
      ]);
    },
    'staticMember_comment_string_ownWrapper_clean':
        (NoRawDesignControlsTest t) async {
          await t.assertNoDiagnostics('''
import 'package:material_ui/material_ui.dart';

// SegmentedButton<int>() in a comment
class FushiSegmentedButton extends Widget {
  const FushiSegmentedButton();
}

Object style() => SegmentedButton.styleFrom();
String label() => 'Card()';
Widget other() => const FushiSegmentedButton();
''');
        },
    // 旧文本守卫的正则连 `extends SegmentedButton<T>` 一起拦；按构造表达式判定
    // 会漏掉它（super(...) 不是构造表达式），页面里继承一下就把原控件带进来了。
    'subclassOnPage_reportedAtExtends': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

class _MySeg<T> extends SegmentedButton<T> {
  const _MySeg() : super();
}

Widget build() => const _MySeg<int>();
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'SegmentedButton<T>'),
      ]);
    },
    'indirectSubclass_and_classTypeAlias_reported':
        (NoRawDesignControlsTest t) async {
          const String src = '''
import 'package:fancy/fancy.dart';
import 'package:material_ui/material_ui.dart';

mixin _M {}
class _A extends FancySwitch {}
class _B = Card with _M;
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lintAt(src, 'FancySwitch', occurrence: 0),
            t.lintAt(src, 'Card'),
          ]);
        },
    'subclassInInteractiveImplementationLayer_clean':
        (NoRawDesignControlsTest t) async {
          final String path = t.writePackageFile(
            'lib/src/utils/components/glass/fushi_glass_controls.dart',
            '''
import 'package:material_ui/material_ui.dart';

class FushiSwitchBase extends Switch {
  const FushiSwitchBase() : super();
}
''',
          );
          await t.assertNoDiagnosticsInFile(path);
        },
    'pillSegmented_subclassAllowance_exact': (NoRawDesignControlsTest t) async {
      final String path = t.writePackageFile(
        'lib/src/utils/components/fushi_pill_segmented_button.dart',
        '''
import 'package:material_ui/material_ui.dart';

class FushiPillSegmentedButton<T> extends SegmentedButton<T> {
  const FushiPillSegmentedButton() : super();
}
''',
      );
      await t.assertNoDiagnosticsInFile(path);
    },
    // 登记的是「继承一处」，不是「这个文件随便用 SegmentedButton」。
    'pillSegmented_allowanceDoesNotCoverConstruction':
        (NoRawDesignControlsTest t) async {
          const String src = '''
import 'package:material_ui/material_ui.dart';

class FushiPillSegmentedButton<T> extends SegmentedButton<T> {
  const FushiPillSegmentedButton() : super();
}

Widget raw() => const SegmentedButton<int>();
''';
          final String path = t.writePackageFile(
            'lib/src/utils/components/fushi_pill_segmented_button.dart',
            src,
          );
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'SegmentedButton<int>'),
          ]);
        },
    'ownPackageSubclass_constructionClean': (NoRawDesignControlsTest t) async {
      t.writePackageFile(
        'lib/src/utils/components/fushi_pill_segmented_button.dart',
        '''
import 'package:material_ui/material_ui.dart';

class FushiPillSegmentedButton<T> extends SegmentedButton<T> {
  const FushiPillSegmentedButton() : super();
}
''',
      );
      final String path = t.writePackageFile('lib/src/pages/a_page.dart', '''
import 'package:material_ui/material_ui.dart';
import 'package:test/src/utils/components/fushi_pill_segmented_button.dart';

Widget build() => const FushiPillSegmentedButton<int>();
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'thirdPartySubclass_constructionReported':
        (NoRawDesignControlsTest t) async {
          const String src = '''
import 'package:fancy/fancy.dart';

Object build() => const FancySwitch();
''';
          await t.assertDiagnostics(src, <ExpectedDiagnostic>[
            t.lint(
              src.indexOf('FancySwitch'),
              'FancySwitch'.length,
              messageContainsAll: <Pattern>['FancySwitch extends Switch'],
            ),
          ]);
        },
    'tearOff_typedef_reported': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

typedef Seg<T> = SegmentedButton<T>;

Object tearOff() => Switch.new;
Object named() => Card.filled;
Widget alias() => const Seg<int>();
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'Switch.new'),
        t.lintAt(src, 'Card.filled'),
        t.lintAt(src, 'Seg<int>'),
      ]);
    },
    'dotShorthandConstructor_reported': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

Switch build() => const .adaptive();
''';
      await t.assertDiagnostics(src, <ExpectedDiagnostic>[
        t.lintAt(src, 'adaptive'),
      ]);
    },
    // 原文本守卫 m3e_raw_component_ratchet_guard_test 管的那一批：类按构造判，
    // showXxxPicker 按解析出的顶层函数判（调用与 tear-off 都算）。
    'feedbackControls_and_pickerFunctions_reported':
        (NoRawDesignControlsTest t) async {
          const String src = '''
import 'package:material_ui/material_ui.dart' show Badge, Tooltip, Widget, showDatePicker, showTimePicker;

/// [showDatePicker] in a doc comment is a reference, not a use.
Widget a() => const Tooltip();
Widget b() => const Badge.count();
Future<void> c() => showDatePicker();
Object d() => showTimePicker;
''';
          final String path = t.writePackageFile(
            'lib/src/pages/b_page.dart',
            src,
          );
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'Tooltip', occurrence: 1),
            t.lintAt(src, 'Badge.count'),
            t.lintAt(src, 'showDatePicker', occurrence: 2),
            t.lintAt(src, 'showTimePicker', occurrence: 1),
          ]);
        },
    'pickerFunction_sameNameOutsideFramework_clean':
        (NoRawDesignControlsTest t) async {
          await t.assertNoDiagnostics('''
Future<void> showDatePicker() async {}

Future<void> open() => showDatePicker();
''');
        },
    'pickerWrapper_allowanceIsPerFunction': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

Future<void> date() => showDatePicker();
Future<void> range() => showDateRangePicker();
Future<void> time() => showTimePicker();
Future<void> again() => showTimePicker();
''';
      final String path = t.writePackageFile(
        'lib/src/utils/components/fushi_date_time_picker.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'showTimePicker', occurrence: 0),
        t.lintAt(src, 'showTimePicker', occurrence: 1),
      ]);
    },
    'sameNameOutsideFramework_clean': (NoRawDesignControlsTest t) async {
      await t.assertNoDiagnostics('''
class Card { const Card(); }

Object build() => const Card();
''');
    },
    'allowance_exactCount': (NoRawDesignControlsTest t) async {
      const String one = '''
import 'package:material_ui/material_ui.dart';

Widget a() => const ListTile();
Widget b() => const Card();
Widget b2() => const Card.filled();
Widget b3() => const Card();
Widget g1() => const Badge();
Widget g2() => const Badge.count();
''';
      final String path = t.writePackageFile(
        'lib/src/utils/components/glass/fushi_glass_lists.dart',
        one,
      );
      await t.assertNoDiagnosticsInFile(path);
    },
    'allowance_exceeded_reportsEverySite': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

Widget a() => const ListTile();
Widget b() => const ListTile();
Widget c() => const Card();
Widget c2() => const Card.filled();
Widget c3() => const Card();
Widget g1() => const Badge();
Widget g2() => const Badge.count();
''';
      final String path = t.writePackageFile(
        'lib/src/utils/components/glass/fushi_glass_lists.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'ListTile', occurrence: 0),
        t.lintAt(src, 'ListTile', occurrence: 1),
      ]);
    },
    'allowance_underused_isStale': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

Widget a() => const ListTile();
Widget g1() => const Badge();
Widget g2() => const Badge.count();
''';
      final String path = t.writePackageFile(
        'lib/src/utils/components/glass/fushi_glass_lists.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.staleAllowance(),
      ]);
    },
    'interactiveControl_reportedOnPage': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

Widget a() => const Switch.adaptive();
''';
      final String path = t.writePackageFile('lib/src/pages/a_page.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'Switch.adaptive'),
      ]);
    },
    'interactiveControl_implementationLayer_clean':
        (NoRawDesignControlsTest t) async {
          final String path = t.writePackageFile(
            'lib/src/utils/components/glass/fushi_glass_controls.dart',
            '''
import 'package:material_ui/material_ui.dart';

Widget a() => const Switch();
Widget b() => const Switch();
''',
          );
          await t.assertNoDiagnosticsInFile(path);
        },
    'segmented_hasNoImplementationLayer': (NoRawDesignControlsTest t) async {
      const String src = '''
import 'package:material_ui/material_ui.dart';

Widget a() => const SegmentedButton<int>();
''';
      final String path = t.writePackageFile(
        'lib/src/utils/components/glass/fushi_glass_controls.dart',
        src,
      );
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'SegmentedButton<int>'),
      ]);
    },
  });
}

class NoRawDesignControlsTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = NoRawDesignControls();
    newPackage('material_ui').addFile('lib/material_ui.dart', '''
class Widget { const Widget(); }
class SegmentedButton<T> extends Widget {
  const SegmentedButton();
  static Object styleFrom() => Object();
}
class TabBar extends Widget {
  const TabBar();
  const TabBar.secondary();
}
class ListTile extends Widget { const ListTile(); }
class Switch extends Widget {
  const Switch();
  const Switch.adaptive();
}
class Card extends Widget {
  const Card();
  const Card.filled();
}
class Badge extends Widget {
  const Badge();
  const Badge.count();
}
class Tooltip extends Widget { const Tooltip(); }
Future<void> showDatePicker() async {}
Future<void> showDateRangePicker() async {}
Future<void> showTimePicker() async {}
''');
    newPackage('fancy').addFile('lib/fancy.dart', '''
import 'package:material_ui/material_ui.dart';
class FancySwitch extends Switch { const FancySwitch(); }
''');
    newPackage('cupertino_ui').addFile('lib/cupertino_ui.dart', '''
class CupertinoSlidingSegmentedControl<T> { CupertinoSlidingSegmentedControl(); }
''');
    super.setUp();
  }
}

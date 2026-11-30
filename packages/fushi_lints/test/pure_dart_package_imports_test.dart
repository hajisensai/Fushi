import 'package:fushi_lints/src/rules/pure_dart_package_imports.dart';
import 'package:test/test.dart' show expect, isFalse, isTrue;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<PureDartPackageImportsTest>(
    PureDartPackageImportsTest.new,
    <String, RuleCase<PureDartPackageImportsTest>>{
      'directForbidden_reported': (PureDartPackageImportsTest t) async {
        const String src = '''
import 'package:flutter/foundation.dart';
import 'package:riverpod/riverpod.dart';

Key? k;
Ref? r;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'package:flutter/foundation.dart';"),
          t.lintAt(src, "import 'package:riverpod/riverpod.dart';"),
        ]);
      },
      'fullBarrel_reportedDirectly': (PureDartPackageImportsTest t) async {
        const String src = '''
import 'package:fushi_anki/fushi_anki.dart';

AnkiNote? n;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'package:fushi_anki/fushi_anki.dart';"),
        ]);
      },
      'transitiveFlutter_reportedWithChain':
          (PureDartPackageImportsTest t) async {
            const String src = '''
import 'package:fushi_anki/fushi_anki_core.dart';

AnkiNote? n;
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lint(
                0,
                "import 'package:fushi_anki/fushi_anki_core.dart';".length,
                messageContainsAll: <Pattern>[
                  'package:fushi_anki/src/widgets.dart',
                  'package:flutter/foundation.dart',
                ],
              ),
            ]);
          },
      // 旧守卫对子 barrel 闭包查的是全部禁用前缀：纯 Dart 的 riverpod / win32
      // 不依赖 Flutter，但同样不许进服务端闭包。
      'transitiveNonFlutterForbidden_reportedWithChain':
          (PureDartPackageImportsTest t) async {
            const String src = '''
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

DictEntry? e;
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lint(
                0,
                "import 'package:fushi_dictionary/fushi_dictionary_core.dart';"
                    .length,
                messageContainsAll: <Pattern>[
                  'package:riverpod/',
                  'package:fushi_dictionary/src/state.dart -> '
                      'package:riverpod/riverpod.dart',
                ],
              ),
            ]);
          },
      // 环 a <-> b，禁用库只从 a 的第二条边可达。先查 a（途中经回边碰到 b），
      // 再直接查 b：b 不能因为「搜索到它时 a 还在栈上」就被记成干净。
      'cycle_backEdgeNodeNotCachedClean': (PureDartPackageImportsTest t) async {
        const String src = '''
import 'package:cyc/a.dart';
import 'package:cyc/b.dart';

A? a;
B? b;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'package:cyc/a.dart';"),
          t.lint(
            src.indexOf("import 'package:cyc/b.dart';"),
            "import 'package:cyc/b.dart';".length,
            messageContainsAll: <Pattern>[
              'package:cyc/b.dart -> package:cyc/a.dart -> '
                  'package:cyc/d.dart -> package:flutter/foundation.dart',
            ],
          ),
        ]);
      },
      'cleanCycle_noDiagnostics': (PureDartPackageImportsTest t) async {
        await t.assertNoDiagnostics('''
import 'package:ring/x.dart';
import 'package:ring/y.dart';

X? x;
Y? y;
''');
      },
      'pureDependency_clean': (PureDartPackageImportsTest t) async {
        await t.assertNoDiagnostics('''
import 'dart:io';
import 'package:fushi_core/fushi_core.dart';

CoreModel? m;
File? f;
''');
      },
    },
  );
  defineRuleTests<PureDartRuleScopeTest>(
    PureDartRuleScopeTest.new,
    <String, RuleCase<PureDartRuleScopeTest>>{
      'otherPackage_notInScope': (PureDartRuleScopeTest t) async {
        await t.assertNoDiagnostics('''
import 'package:riverpod/riverpod.dart';

Ref? r;
''');
      },
      'scopePredicate': (PureDartRuleScopeTest t) async {
        final PureDartPackageImports r = PureDartPackageImports();
        for (final String inScope in <String>[
          'packages/fushi_engine/lib/a.dart',
          'packages/fushi_server/bin/fushi_server.dart',
          'packages/fushi_core/lib/src/db.dart',
          'packages/fushi_audio/lib/fushi_audio_core.dart',
        ]) {
          expect(r.ledger.appliesTo(inScope), isTrue, reason: inScope);
        }
        for (final String outOfScope in <String>[
          'packages/fushi_engine/test/a_test.dart',
          'packages/fushi_anki/lib/fushi_anki_core.dart',
          'fushi/lib/main.dart',
        ]) {
          expect(r.ledger.appliesTo(outOfScope), isFalse, reason: outOfScope);
        }
      },
    },
  );
}

class PureDartPackageImportsTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_engine';

  @override
  void setUp() {
    rule = PureDartPackageImports();
    // 测试用的 mock SDK 里没有 dart:ui，Flutter 由 package:flutter/ 前缀代表。
    newPackage('flutter').addFile('lib/foundation.dart', 'class Key {}');
    newPackage('riverpod').addFile('lib/riverpod.dart', 'class Ref {}');
    // 一个纯 Dart 子 barrel，经 package: 进入另一个文件，再落到 Flutter。
    newPackage('fushi_anki')
      ..addFile('lib/fushi_anki_core.dart', "export 'src/core.dart';")
      ..addFile('lib/src/core.dart', '''
import 'package:fushi_anki/src/widgets.dart';
class AnkiNote {}
''')
      ..addFile('lib/src/widgets.dart', '''
import 'package:flutter/foundation.dart';
class AnkiWidget {}
''')
      ..addFile('lib/fushi_anki.dart', "export 'fushi_anki_core.dart';");
    newPackage('fushi_dictionary')
      ..addFile('lib/fushi_dictionary_core.dart', "export 'src/state.dart';")
      ..addFile('lib/src/state.dart', '''
import 'package:riverpod/riverpod.dart';
class DictEntry {}
''');
    newPackage('cyc')
      ..addFile('lib/a.dart', '''
import 'package:cyc/b.dart';
import 'package:cyc/d.dart';
class A {}
''')
      ..addFile('lib/b.dart', '''
import 'package:cyc/a.dart';
class B {}
''')
      ..addFile('lib/d.dart', '''
import 'package:flutter/foundation.dart';
class D {}
''');
    newPackage('ring')
      ..addFile('lib/x.dart', '''
import 'package:ring/y.dart';
class X {}
''')
      ..addFile('lib/y.dart', '''
import 'package:ring/x.dart';
class Y {}
''');
    newPackage('fushi_core').addFile('lib/fushi_core.dart', '''
import 'dart:io';
class CoreModel {}
''');
    super.setUp();
  }
}

/// 作用域：只管四个无头服务端闭包包的 lib/ 与 bin/。
class PureDartRuleScopeTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_dictionary';

  @override
  void setUp() {
    rule = PureDartPackageImports();
    newPackage('riverpod').addFile('lib/riverpod.dart', 'class Ref {}');
    super.setUp();
  }
}

import 'package:fushi_lints/src/rules/import_section_order.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<ImportSectionOrderTest>(
    ImportSectionOrderTest.new,
    <String, RuleCase<ImportSectionOrderTest>>{
      'sectionsInOrder_clean': (ImportSectionOrderTest t) async {
        t.writePackageFile('lib/b.dart', 'int b = 0;');
        await t.assertNoDiagnostics('''
import 'dart:async';
import 'dart:math';

import 'package:foo/foo.dart';

import 'b.dart';

Future<int>? f = Future<int>.value(max(b, foo));
''');
      },
      // #4723 的形状：脚本把 package import 插在文件第一行、dart: 之前。
      'packageBeforeDart_reported': (ImportSectionOrderTest t) async {
        const String src = '''
import 'package:foo/foo.dart';
import 'dart:async';
import 'dart:math';

Future<int>? f = Future<int>.value(max(1, foo));
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'dart:async';"),
          t.lintAt(src, "import 'dart:math';"),
        ]);
      },
      'dartBetweenPackages_reported': (ImportSectionOrderTest t) async {
        const String src = '''
import 'dart:math';
import 'package:foo/foo.dart';
import 'dart:async';
import 'package:bar/bar.dart';

Future<int>? f = Future<int>.value(max(bar, foo));
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'dart:async';"),
        ]);
      },
      'packageAfterRelative_reported': (ImportSectionOrderTest t) async {
        t.writePackageFile('lib/b.dart', 'int b = 0;');
        const String src = '''
import 'b.dart';
import 'package:foo/foo.dart';

int c = b + foo;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'package:foo/foo.dart';"),
        ]);
      },
      'conditionalImport_bySectionOfDefaultUri':
          (ImportSectionOrderTest t) async {
            t.writePackageFile('lib/b.dart', 'int b = 0;');
            t.writePackageFile('lib/b_io.dart', 'int b = 1;');
            const String src = '''
import 'b.dart' if (dart.library.io) 'b_io.dart';
import 'dart:math';

int c = max(b, 0);
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, "import 'dart:math';"),
            ]);
          },
      'exportsNotChecked_clean': (ImportSectionOrderTest t) async {
        t.writePackageFile('lib/b.dart', 'int b = 0;');
        await t.assertNoDiagnostics('''
import 'dart:math';

import 'package:foo/foo.dart';

export 'b.dart';
export 'dart:async';

int c = max(foo, 0);
''');
      },
      'testDirectory_inScope': (ImportSectionOrderTest t) async {
        const String src = '''
import 'package:foo/foo.dart';
import 'dart:math';

int c = max(foo, 0);
''';
        final String path = t.writePackageFile('test/a_test.dart', src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'dart:math';"),
        ]);
      },
    },
  );
  defineRuleTests<ImportSectionOrderEngineTest>(
    ImportSectionOrderEngineTest.new,
    <String, RuleCase<ImportSectionOrderEngineTest>>{
      'enginePackage_inScope': (ImportSectionOrderEngineTest t) async {
        const String src = '''
import 'package:foo/foo.dart';
import 'dart:math';

int c = max(foo, 0);
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, "import 'dart:math';"),
        ]);
      },
    },
  );
}

class ImportSectionOrderTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = ImportSectionOrderRule();
    newPackage('foo').addFile('lib/foo.dart', 'int foo = 0;');
    newPackage('bar').addFile('lib/bar.dart', 'int bar = 0;');
    super.setUp();
  }
}

class ImportSectionOrderEngineTest extends ImportSectionOrderTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}

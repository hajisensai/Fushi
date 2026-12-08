import 'package:fushi_lints/src/rules/popup_projection_via_selection.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<PopupProjectionTest>(
    PopupProjectionTest.new,
    <String, RuleCase<PopupProjectionTest>>{
      'call_reported': (PopupProjectionTest t) async {
        const String src = '''
import 'package:fushi_dictionary/fushi_dictionary.dart';

String f(LookupDocument d) => d.toPopupJson();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'toPopupJson'),
        ]);
      },
      'tearOff_and_prefix_reported': (PopupProjectionTest t) async {
        const String src = '''
import 'package:fushi_dictionary/fushi_dictionary.dart' as fd;

String Function() f(fd.LookupDocument d) => d.toPopupJson;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'toPopupJson'),
        ]);
      },
      'viaTypedefAlias_reported': (PopupProjectionTest t) async {
        const String src = '''
import 'package:fushi_dictionary/fushi_dictionary.dart';

typedef Doc = LookupDocument;

String f(Doc d) => d.toPopupJson();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'toPopupJson'),
        ]);
      },
      'selectionProjection_and_sameName_clean': (PopupProjectionTest t) async {
        await t.assertNoDiagnostics('''
import 'package:fushi_dictionary/fushi_dictionary.dart';

class Other {
  String toPopupJson() => '';
}

/// Not [LookupDocument.toPopupJson]: the filtered one.
String f(DictionarySearchResult r, DictionarySelection s, Other o) =>
    r.popupJsonFor(s) + o.toPopupJson();
''');
      },
      'testDirectory_notInScope': (PopupProjectionTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_dictionary/fushi_dictionary.dart';

String f(LookupDocument d) => d.toPopupJson();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exactCount_clean': (PopupProjectionTest t) async {
        final String path = t.writePackageFile(_serviceExit, '''
import 'package:fushi_dictionary/fushi_dictionary.dart';

String f(LookupDocument d) => d.toPopupJson();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exceeded_reportsAll': (PopupProjectionTest t) async {
        const String src = '''
import 'package:fushi_dictionary/fushi_dictionary.dart';

String f(LookupDocument d) => d.toPopupJson();
String g(LookupDocument d) => d.toPopupJson();
''';
        final String path = t.writePackageFile(_serviceExit, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'toPopupJson'),
          t.lintAt(src, 'toPopupJson', occurrence: 1),
        ]);
      },
      'allowance_unused_isStale': (PopupProjectionTest t) async {
        final String path = t.writePackageFile(_serviceExit, '''
void f() {}
''');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );
}

// 与账本 [PopupProjection.exemptions] 里唯一一条豁免的路径一致（去掉 `fushi/`）。
const String _serviceExit =
    'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart';

const String _fushiDictionary = '''
class LookupDocument {
  String toPopupJson() => '';
}
class DictionarySelection {}
class DictionarySearchResult {
  String popupJsonFor(DictionarySelection selection) => '';
}
''';

class PopupProjectionTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = PopupProjectionViaSelection();
    newPackage('fushi_dictionary')
        .addFile('lib/fushi_dictionary.dart', _fushiDictionary);
    super.setUp();
  }
}

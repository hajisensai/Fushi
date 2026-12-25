// lib/src/host/plugin_host.dart：不开分析服务器跑插件规则。「没有诊断」只在每个该跑的
// 文件都跑过规则时才算数；挂没挂插件、exclude、`// ignore` 与在分析服务器里一样判。
import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';
import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';
import 'package:analyzer/file_system/file_system.dart' show ResourceProvider;
import 'package:analyzer/file_system/memory_file_system.dart';
// ignore: implementation_imports
import 'package:analyzer/src/test_utilities/mock_sdk.dart';
import 'package:analyzer_testing/utilities/extensions/resource_provider.dart';
import 'package:fushi_lints/src/gate/sentinel_probe.dart';
import 'package:fushi_lints/src/host/host_report.dart';
import 'package:fushi_lints/src/host/plugin_host.dart';
import 'package:test/test.dart';

/// 顶层变量叫 `bad` 就报；叫 `boom` 就崩。
class _BadNameRule extends AnalysisRule {
  _BadNameRule() : super(name: 'bad_name', description: 'test rule');

  static const LintCode code = LintCode(
    'bad_name',
    'Bad name.',
    correctionMessage: 'Rename it.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  DiagnosticCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) => registry.addVariableDeclaration(this, _Visitor(this));
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final _BadNameRule rule;

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (node.name.lexeme == 'boom') throw StateError('rule crashed');
    if (node.name.lexeme == 'bad') rule.reportAtNode(node);
  }
}

class _Plugin extends Plugin {
  @override
  String get name => 'test_plugin';

  @override
  void register(PluginRegistry registry) =>
      registry.registerWarningRule(_BadNameRule());
}

void main() {
  late ResourceProvider files;
  late String sdk;

  String path(String name) => files.convertPath('/home/$name');
  void write(String name, String content) =>
      files.getFile(path(name)).writeAsStringSync(content);

  setUp(() {
    final MemoryResourceProvider memory = MemoryResourceProvider();
    files = memory;
    sdk = files.convertPath('/sdk');
    createMockSdk(resourceProvider: memory, root: files.getFolder(sdk));
    write(
      'app/analysis_options.yaml',
      "analyzer:\n  exclude: ['**.g.dart']\nplugins:\n  test_plugin: any\n",
    );
    write('plain/analysis_options.yaml', 'analyzer:\n');
    write('plain/lib/a.dart', 'int bad = 1;\n');
  });

  Future<PluginHostResult> run(List<String> included) => runPluginRules(
    resourceProvider: files,
    sdkPath: sdk,
    plugins: <String, Plugin>{'test_plugin': _Plugin()},
    included: included.map(path).toList(),
  );

  test('每个被分析的文件都跑过；诊断带位置、严重度与更正；ignore 与 exclude 照旧', () async {
    write('app/lib/a.dart', "part 'b.dart';\n\nint bad = 1;\n");
    write('app/lib/b.dart', "part of 'a.dart';\nint fine = 2;\n");
    write('app/lib/c.dart', '// ignore: test_plugin/bad_name\nint bad = 1;\n');
    write('app/lib/d.g.dart', 'int bad = 1;\n');

    final PluginHostResult result = await run(<String>['app']);
    expect(result.analyzed, <String>{
      path('app/lib/a.dart'),
      path('app/lib/b.dart'),
      path('app/lib/c.dart'),
    });
    expect(
      encodeHostResult(result),
      '{"analyzed":3,"issues":[{"severity":"warning","code":"bad_name",'
      '"message":"Bad name.","correction":"Rename it.",'
      '"file":${_json(path('app/lib/a.dart'))},"line":3,"column":5}]}',
    );
  });

  test('只跑点名的文件；几条路径里没挂插件的那条不起分析', () async {
    write('app/lib/a.dart', 'int bad = 1;\n');
    write('app/lib/b.dart', 'int bad = 1;\n');
    final PluginHostResult result = await run(<String>[
      'app/lib/a.dart',
      'plain',
    ]);
    expect(result.analyzed, <String>{path('app/lib/a.dart')});
    expect(result.issues, hasLength(1));
    expect((await run(<String>['plain'])).analyzed, isEmpty);
  });

  test('点名的目录自己没挂、里面的包挂了：照样跑到', () async {
    write('app/lib/a.dart', 'int bad = 1;\n');
    final PluginHostResult result = await runPluginRules(
      resourceProvider: files,
      sdkPath: sdk,
      plugins: <String, Plugin>{'test_plugin': _Plugin()},
      included: <String>[files.convertPath('/home')],
    );
    expect(result.analyzed, <String>{path('app/lib/a.dart')});
  });

  test('几个包各自一份分析，同一个包的几条路径归在一起', () async {
    write('other/analysis_options.yaml', 'plugins:\n  test_plugin: any\n');
    write('other/lib/o.dart', 'int bad = 1;\n');
    write('app/lib/a.dart', 'int bad = 1;\n');
    write('app/test/t.dart', "import '../lib/a.dart';\nint x = bad;\n");
    final PluginHostResult result = await run(<String>[
      'app/lib',
      'other',
      'app/test',
    ]);
    expect(result.analyzed, <String>{
      path('app/lib/a.dart'),
      path('app/test/t.dart'),
      path('other/lib/o.dart'),
    });
    expect(result.issues, hasLength(2));
    String? group(String name) =>
        governingOptions(files, path(name), <String>{'test_plugin'});
    expect(group('app/lib'), path('app/analysis_options.yaml'));
    expect(group('app/test'), group('app/lib'));
    expect(group('plain'), isNull);
  });

  test('规则崩了没有结论，不当成干净', () async {
    write('app/lib/a.dart', 'int boom = 1;\n');
    write('app/lib/b.dart', 'int fine = 1;\n');
    await expectLater(
      run(<String>['app']),
      throwsA(
        isA<PluginHostFailure>().having(
          (PluginHostFailure e) => '$e',
          'reasons',
          contains('rule crashed'),
        ),
      ),
    );
  });

  test('门从这份 JSON 里读出的哨兵与从 machine 输出里读出的一样', () {
    const String message = 'fushi_lints loaded; file=fushi/lib/a.dart; rules=r';
    final Map<String, ProbeReport> host = parseHostSentinels(
      '{"analyzed":1,"issues":['
      '{"severity":"info","code":"fushi_lints_loaded","message":"$message",'
      '"file":"/r/a.dart","line":1,"column":1},'
      '{"severity":"info","code":"r_active","message":"x",'
      '"file":"/r/a.dart","line":1,"column":1}]}',
    );
    final Map<String, ProbeReport> machine = parseSentinels(
      'INFO|LINT|FUSHI_LINTS_LOADED|/r/a.dart|1|1|0|$message\n'
      'INFO|LINT|R_ACTIVE|/r/a.dart|1|1|0|x',
    );
    for (final Map<String, ProbeReport> reports in <Map<String, ProbeReport>>[
      host,
      machine,
    ]) {
      final ProbeReport report = reports.values.single;
      expect(report.loaded!.file, 'fushi/lib/a.dart');
      expect(report.active, <String>{'r'});
    }
    expect(host.keys, machine.keys);
  });
}

String _json(String path) => '"${path.replaceAll(r'\', r'\\')}"';

// 仓库里的 analysis_server_plugin 补丁副本的行为守卫（BUG-6470）：一次性分析里
// 每个库只解析一遍、不记细粒度依赖，同时每个编译单元（含 part）都照样过规则。
// 升级上游时补丁被冲掉，这里会红；怎么重打见 third_party/analysis_server_plugin/
// PATCHES.md。
import 'dart:async';

import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';
// pubspec.yaml 的 dependency_overrides 把它指到仓库里的副本，就是分析服务器真正加载的
// 那一份（test/plugin_server_override_test.dart 守着）。
// ignore: implementation_imports
import 'package:analysis_server_plugin/src/plugin_server.dart';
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
// ignore: implementation_imports
import 'package:analyzer/src/util/performance/operation_performance.dart';
import 'package:analyzer_plugin/channel/channel.dart';
import 'package:analyzer_plugin/protocol/protocol.dart';
import 'package:analyzer_plugin/protocol/protocol_common.dart' as protocol;
import 'package:analyzer_plugin/protocol/protocol_generated.dart' as protocol;
import 'package:analyzer_testing/utilities/extensions/resource_provider.dart';
import 'package:test/test.dart';

/// 在每个编译单元上报一条，用来看「哪些单元真的过了规则」。
class _EveryUnitRule extends AnalysisRule {
  _EveryUnitRule() : super(name: 'every_unit', description: 'test rule');

  static const LintCode code = LintCode('every_unit', 'seen');

  @override
  DiagnosticCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) => registry.addCompilationUnit(this, _Visitor(this));
}

class _Visitor extends SimpleAstVisitor<void> {
  _Visitor(this.rule);

  final _EveryUnitRule rule;

  @override
  void visitCompilationUnit(CompilationUnit node) =>
      rule.reportAtOffset(node.offset, node.length);
}

class _Plugin extends Plugin {
  @override
  String get name => 'every_unit_plugin';

  @override
  void register(PluginRegistry registry) =>
      registry.registerWarningRule(_EveryUnitRule());
}

class _Channel implements PluginCommunicationChannel {
  late void Function(Request) _onRequest;
  final Map<String, Completer<Response>> _pending =
      <String, Completer<Response>>{};

  /// 每个文件收到过的诊断通知，按到达顺序。
  final Map<String, List<int>> diagnosticCounts = <String, List<int>>{};

  Future<void> ask(Request request) async {
    final Completer<Response> done = _pending[request.id] =
        Completer<Response>();
    _onRequest(request);
    expect((await done.future).error, isNull, reason: request.method);
  }

  @override
  void close() {}

  @override
  void listen(
    void Function(Request request) onRequest, {
    Function? onError,
    void Function()? onDone,
  }) => _onRequest = onRequest;

  @override
  void sendNotification(Notification notification) {
    expect(notification.event, isNot('plugin.error'), reason: '$notification');
    if (notification.event != 'analysis.errors') return;
    final protocol.AnalysisErrorsParams params =
        protocol.AnalysisErrorsParams.fromNotification(notification);
    (diagnosticCounts[params.file] ??= <int>[]).add(params.errors.length);
  }

  @override
  void sendResponse(Response response) =>
      _pending.remove(response.id)!.complete(response);
}

/// 分析驱动的计时树里名为 [name] 的步骤一共跑了几次。
int _runs(OperationPerformance node, String name) => node.children.fold(
  node.name == name ? node.count : 0,
  (int sum, OperationPerformance child) => sum + _runs(child, name),
);

void main() {
  late ResourceProvider files;
  late PluginServer server;
  late _Channel channel;

  String path(String name) => files.convertPath('/home/app/lib/$name');

  Future<void> settle() async {
    await server.waitForIdle();
    await pumpEventQueue();
    await server.waitForIdle();
  }

  setUp(() async {
    final MemoryResourceProvider memory = MemoryResourceProvider();
    files = memory;
    final String sdk = files.convertPath('/sdk');
    createMockSdk(resourceProvider: memory, root: files.getFolder(sdk));
    void write(String name, String content) =>
        files.getFile(path(name)).writeAsStringSync(content);
    final String options = files.convertPath('/home/app/analysis_options.yaml');
    files
        .getFile(options)
        .writeAsStringSync('plugins:\n  every_unit_plugin: any\n');
    write('single.dart', "import 'parts.dart';\nint a = b;\n");
    write(
      'parts.dart',
      "part 'one.dart';\npart 'two.dart';\npart 'missing.dart';\nint b = c;\n",
    );
    write('one.dart', "part of 'parts.dart';\nint c = d;\n");
    write('two.dart', "part of 'parts.dart';\nint d = 1;\n");
    write('twice.dart', "part 'again.dart';\npart 'again.dart';\n");
    write('again.dart', "part of 'twice.dart';\nint e = 1;\n");

    server = PluginServer.new2(
      resourceProvider: files,
      plugins: <String, Plugin>{'every_unit_plugin': _Plugin()},
    );
    await server.initialize();
    channel = _Channel();
    server.start(channel);
    await channel.ask(
      protocol.PluginVersionCheckParams('', sdk, '1.0.0').toRequest('0'),
    );
    await channel.ask(
      protocol.AnalysisSetContextRootsParams(<protocol.ContextRoot>[
        protocol.ContextRoot(
          files.convertPath('/home/app'),
          <String>[],
          optionsFile: options,
        ),
      ]).toRequest('1'),
    );
    await settle();
  });

  test('每个库只解析一遍', () {
    // 三个库：single.dart、parts.dart（带三个 part）、twice.dart。
    expect(
      _runs(
        server.contextCollection!.scheduler.accumulatedPerformance,
        'LibraryAnalyzer',
      ),
      3,
    );
  });

  test('每个编译单元都过规则，part 与缺失 / 重复的 part 也不漏', () {
    for (final String name in <String>[
      'single.dart',
      'parts.dart',
      'one.dart',
      'two.dart',
      'twice.dart',
      'again.dart',
    ]) {
      expect(channel.diagnosticCounts[path(name)], <int>[1], reason: name);
    }
  });

  test('改了 part 之后所在的库重新过规则', () async {
    channel.diagnosticCounts.clear();
    await channel.ask(
      protocol.AnalysisUpdateContentParams(<String, Object>{
        path('one.dart'): protocol.AddContentOverlay(
          "part of 'parts.dart';\nint c = d + 1;\n",
        ),
      }).toRequest('2'),
    );
    await settle();
    expect(channel.diagnosticCounts[path('one.dart')], <int>[1]);
    expect(channel.diagnosticCounts[path('parts.dart')], <int>[1]);
  });

  test('不记细粒度依赖', () {
    for (final driver in server.contextCollection!.contexts.map(
      (context) => context.driver,
    )) {
      expect(driver.withFineDependencies, isFalse);
    }
  });
}

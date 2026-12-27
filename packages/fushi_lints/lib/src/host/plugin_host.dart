// 插件服务端是仓库里的补丁副本，waitForIdle / contextCollection 只标了「给测试用」，
// 这里就是进程内驱动它的那一方。
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:async';

import 'package:analysis_server_plugin/plugin.dart';
// ignore: implementation_imports
import 'package:analysis_server_plugin/src/plugin_server.dart';
import 'package:analyzer/file_system/file_system.dart';
// ignore: implementation_imports
import 'package:analyzer/src/analysis_options/analysis_options.dart';
// ignore: implementation_imports
import 'package:analyzer/src/dart/analysis/driver_based_analysis_context.dart';
// ignore: implementation_imports
import 'package:analyzer/src/util/file_paths.dart' as file_paths;
import 'package:analyzer_plugin/channel/channel.dart';
import 'package:analyzer_plugin/protocol/protocol.dart';
import 'package:analyzer_plugin/protocol/protocol_common.dart' as protocol;
import 'package:analyzer_plugin/protocol/protocol_generated.dart' as protocol;
import 'package:yaml/yaml.dart';

/// 不开分析服务器，直接驱动插件服务端（`third_party/analysis_server_plugin`，与分析
/// 服务器装的是同一份）把插件规则跑一遍，跑完返回全部诊断。
///
/// 为什么：分析服务器里插件自己另开一份完整的分析，和主分析同时占着内存，峰值是两份
/// 之和。把插件放到自己的进程里、排在主分析之后跑，峰值就只剩较大的那一份
/// （`fushi/tool/analyze.dart`）。作用域（exclude）、`// ignore`、严重度、挂没挂插件都由
/// 插件服务端按同一套代码判，这里不另写判据。
///
/// 「没有诊断」只在规则真的跑过时才算数：[included] 里每个挂了插件的被分析文件都要收到
/// 插件服务端的回报，少一个就抛 [PluginHostFailure]；插件报错同样抛。
Future<PluginHostResult> runPluginRules({
  required ResourceProvider resourceProvider,
  required String sdkPath,
  required Map<String, Plugin> plugins,
  required List<String> included,
}) async {
  // 每组一份分析，做完扔掉再做下一组：同时开着的上下文各有一份元素模型，十几个包
  // 一起开要 12 GB，而它们之间本来就不共享。
  final Map<String, List<String>> groups = <String, List<String>>{};
  for (final String path in included) {
    final String? options = governingOptions(
      resourceProvider,
      path,
      plugins.keys.toSet(),
    );
    if (options != null) (groups[options] ??= <String>[]).add(path);
  }
  final Set<String> analyzed = <String>{};
  final Map<String, List<protocol.AnalysisError>> issues =
      <String, List<protocol.AnalysisError>>{};
  for (final List<String> group in groups.values) {
    final Map<String, List<protocol.AnalysisError>> found = await _runGroup(
      resourceProvider: resourceProvider,
      sdkPath: sdkPath,
      plugins: plugins,
      included: group,
    );
    analyzed.addAll(found.keys);
    issues.addAll(found);
  }
  return PluginHostResult(analyzed, <protocol.AnalysisError>[
    for (final List<protocol.AnalysisError> perFile in issues.values)
      ...perFile,
  ]);
}

/// 一组路径的一份分析；返回每个该跑的文件的诊断。
Future<Map<String, List<protocol.AnalysisError>>> _runGroup({
  required ResourceProvider resourceProvider,
  required String sdkPath,
  required Map<String, Plugin> plugins,
  required List<String> included,
}) async {
  final PluginServer server = PluginServer.new2(
    resourceProvider: resourceProvider,
    plugins: plugins,
  );
  await server.initialize();
  final _HostChannel channel = _HostChannel();
  server.start(channel);
  await channel.ask(
    protocol.PluginVersionCheckParams('', sdkPath, '1.0.0').toRequest('0'),
  );
  await channel.ask(
    protocol.AnalysisSetAnalysisRootsParams(
      included,
      <String>[],
    ).toRequest('1'),
  );
  await server.waitForIdle();
  await channel.settled();

  final Set<String> expected = <String>{
    for (final DriverBasedAnalysisContext context
        in server.contextCollection!.contexts)
      for (final String path in context.contextRoot.analyzedFiles())
        if (file_paths.isDart(resourceProvider.pathContext, path) &&
            _enabledFor(context, resourceProvider.getFile(path), plugins))
          path,
  };
  await server.contextCollection!.dispose();
  final List<String> missing = <String>[
    for (final String path in expected)
      if (!channel.issues.containsKey(path)) path,
  ]..sort();
  if (missing.isNotEmpty) channel.failures.add('没有跑到规则的文件：$missing');
  if (channel.failures.isNotEmpty) throw PluginHostFailure(channel.failures);
  return <String, List<protocol.AnalysisError>>{
    for (final String path in expected) path: channel.issues[path]!,
  };
}

/// 管着 [path]（文件或目录）的 `analysis_options.yaml`：往上最近的那份。它和目录里更深
/// 的任意一份都没有挂 [names] 之一时返回 null，不用为它起一次分析；往上没有、只有更深
/// 的挂了时返回 [path] 自己。
String? governingOptions(
  ResourceProvider resourceProvider,
  String path,
  Set<String> names,
) {
  bool declares(File options) {
    final Object? yaml = loadYaml(options.readAsStringSync());
    final Object? section = yaml is YamlMap ? yaml['plugins'] : null;
    return section is YamlMap && section.keys.any(names.contains);
  }

  final Resource target = resourceProvider.getResource(path);
  File? nearest;
  for (
    Folder? up = target is Folder ? target : target.parent;
    up != null && nearest == null;
    up = up.isRoot ? null : up.parent
  ) {
    final File options = up.getFile(file_paths.analysisOptionsYaml);
    if (options.exists) nearest = options;
  }
  if (nearest != null && declares(nearest)) return nearest.path;
  bool below(Folder folder) => folder.getChildren().any((Resource child) {
    if (child is Folder) {
      return !child.shortName.startsWith('.') && below(child);
    }
    return child is File &&
        child.shortName == file_paths.analysisOptionsYaml &&
        declares(child);
  });
  return target is Folder && below(target) ? path : null;
}

bool _enabledFor(
  DriverBasedAnalysisContext context,
  File file,
  Map<String, Plugin> plugins,
) => (context.getAnalysisOptionsForFile(file) as AnalysisOptionsImpl)
    .pluginConfigurations
    .any((c) => c.isEnabled && plugins.containsKey(c.name));

/// [analyzed]：规则跑过的文件（绝对路径）；[issues]：全部诊断。
final class PluginHostResult {
  const PluginHostResult(this.analyzed, this.issues);

  final Set<String> analyzed;
  final List<protocol.AnalysisError> issues;
}

/// 插件没有把该跑的都跑完，这一次没有结论。
final class PluginHostFailure implements Exception {
  const PluginHostFailure(this.reasons);

  final List<String> reasons;

  @override
  String toString() => reasons.join('\n');
}

class _HostChannel implements PluginCommunicationChannel {
  late void Function(Request) _onRequest;
  final Map<String, Completer<Response>> _pending =
      <String, Completer<Response>>{};

  /// 每个文件最后一次回报的诊断。
  final Map<String, List<protocol.AnalysisError>> issues =
      <String, List<protocol.AnalysisError>>{};
  final List<String> failures = <String>[];

  bool _working = false;
  Completer<void>? _idle;

  Future<void> ask(Request request) async {
    final Completer<Response> done = _pending[request.id] =
        Completer<Response>();
    _onRequest(request);
    final protocol.RequestError? error = (await done.future).error;
    if (error != null) {
      throw PluginHostFailure(<String>['${request.method}: $error']);
    }
  }

  /// 驱动空闲之后，等最后一批事件也送达（最后一个库由「空闲」状态事件收尾）。
  Future<void> settled() async {
    await Future<void>.delayed(Duration.zero);
    while (_working) {
      await (_idle ??= Completer<void>()).future;
    }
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
    switch (notification.event) {
      case 'analysis.errors':
        final protocol.AnalysisErrorsParams params =
            protocol.AnalysisErrorsParams.fromNotification(notification);
        issues[params.file] = params.errors;
      case 'plugin.error':
        final protocol.PluginErrorParams params =
            protocol.PluginErrorParams.fromNotification(notification);
        failures.add('${params.message}\n${params.stackTrace}');
      case 'plugin.status':
        _working =
            protocol.PluginStatusParams.fromNotification(notification)
                .analysis
                ?.isAnalyzing ??
            _working;
        if (!_working) {
          _idle?.complete();
          _idle = null;
        }
    }
  }

  @override
  void sendResponse(Response response) =>
      _pending.remove(response.id)!.complete(response);
}

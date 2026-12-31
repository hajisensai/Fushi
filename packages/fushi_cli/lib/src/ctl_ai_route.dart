/// 命令行这一侧的「AI 那部分由谁做」：`--ai-route` / `--ai-route-scope`，以及终端里
/// 当场问用户。
///
/// 只有一处接线：[runCtlCommand] 把会用到 AI 的命令的连接包成 [AiRouteTransport]，普通请求、多请求动作与
/// 交互后续都经过它；命令自己不处理。选择的解析与保存在 app 侧，这里只负责带参数和问。
library;

import 'package:args/args.dart';

import 'package:fushi_cli/src/cli_output.dart';
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ctl_transport.dart';
import 'package:fushi_cli/src/ops/op_ai_route.dart';
import 'package:fushi_cli/src/ops/op_routes.dart' show kCtlOpsCallPath;

const String kAiRouteOption = 'ai-route';
const String kAiRouteScopeOption = 'ai-route-scope';

/// 用到 AI 的命令挂的两个选项（按命令声明自动挂，见 [CtlCommandSpec.usesAi]）。
void addAiRouteOptions(ArgParser parser) => parser
  ..addOption(
    kAiRouteOption,
    allowed: <String>[for (final AiRoute r in AiRoute.values) r.name],
    help: tr(
      '要用 AI 的部分由谁做：api=用 Fushi 里配置的 API，agent=外部 AI 自己做。'
          '外部 AI 要先问用户，不替用户选',
      'Who does the AI part: api = the AI provider configured in Fushi, '
          'agent = the external AI itself. Ask the user, never choose for them',
    ),
  )
  ..addOption(
    kAiRouteScopeOption,
    allowed: <String>[for (final AiRouteScope s in AiRouteScope.values) s.name],
    help: tr(
      '这个选择管多大范围：once=只这一次（缺省），feature=这个功能都这样，all=全部功能都这样'
          '（这一次也管以前单独定过的，单独定过的设置本身不改）。长期记住 api 要在 Fushi 里点一次确认',
      'How far the choice goes: once = only this call (default), feature = '
          'this feature, all = every feature (this call included, even '
          'features decided separately; those saved choices stay). The app '
          'asks for confirmation before it remembers api',
    ),
  );

/// 用户的一次选择；[scope] 为 null = 没给（按只管这一次）。
typedef AiRouteAnswer = ({AiRoute route, AiRouteScope? scope});

/// 读 `--ai-route` / `--ai-route-scope`；都没给是 null，只给范围是用法错误。
AiRouteAnswer? parseAiRouteOptions(ArgResults args) {
  // [ArgResults.options] 只列给过值的：两个都没给，或命令没挂这两个选项。
  if (!args.options.contains(kAiRouteOption) &&
      !args.options.contains(kAiRouteScopeOption)) {
    return null;
  }
  final AiRoute? route = AiRoute.fromWire(args[kAiRouteOption]);
  final AiRouteScope? scope = AiRouteScope.fromWire(args[kAiRouteScopeOption]);
  if (route == null) {
    if (scope != null) {
      throw const CtlUsageError(
        '--$kAiRouteScopeOption 要和 --$kAiRouteOption 一起给',
      );
    }
    return null;
  }
  return (route: route, scope: scope);
}

/// 给会用到 AI 的请求带上选择；app 说还没决定时，在交互式终端里问用户再重发。
class AiRouteTransport implements CtlTransport {
  AiRouteTransport(
    this._inner, {
    required CtlCommandSpec spec,
    required this.context,
    required this.io,
    required this.interactive,
    required this.readLine,
  }) : _spec = spec,
       _given = parseAiRouteOptions(context.args);

  /// 宿主自己的连接：多请求命令里不涉及 AI 的专有请求（上传）直接用它。
  CtlTransport get inner => _inner;
  final CtlTransport _inner;
  final CtlCommandSpec _spec;
  final CtlCommandContext context;
  final CommandIo io;

  /// 标准输入输出都接着终端，且没要 `--json`：可以当场问。
  final bool interactive;
  final Future<String?> Function() readLine;
  final AiRouteAnswer? _given;

  @override
  Future<Object?> call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    final AiRouteAnswer? given = _given;
    final CtlRequestSpec original = CtlRequestSpec(
      method,
      path,
      query: query,
      body: body,
    );
    final bool apply = given != null && _spec.usesAiOn(original);
    if (apply) _sayMayWait(given);
    final CtlRequestSpec first = apply ? _with(original, given) : original;
    try {
      return await _send(first);
    } on CtlException catch (error) {
      // 拒绝发生在处理器之前，什么都没做过：问完带上选择重发同一条是安全的。
      if (error.code != kAiRouteRequiredCode || !interactive) rethrow;
      final AiRouteAnswer? asked = await askAiRoute(
        error,
        err: io.err,
        readLine: readLine,
      );
      if (asked == null) rethrow;
      _sayMayWait(asked);
      return _send(_with(original, asked));
    }
  }

  Future<Object?> _send(CtlRequestSpec request) => _inner.call(
    request.method,
    request.path,
    query: request.query,
    body: request.body,
  );

  /// 长期记住用 API 时 app 可能要弹确认，请求在用户点之前不返回：先说一声，免得像卡住了。
  /// 服务端没有这一步。
  void _sayMayWait(AiRouteAnswer choice) {
    if (context.server ||
        choice.route != AiRoute.api ||
        (choice.scope ?? AiRouteScope.once) == AiRouteScope.once) {
      return;
    }
    io.err.writeln(
      tr(
        '以后都用 API 要在 Fushi 里确认一次；弹出确认时请在窗口里点（2 分钟内）。',
        'Always using the API needs one confirmation in Fushi; if it asks, '
            'answer in its window within 2 minutes.',
      ),
    );
  }

  static CtlRequestSpec _with(CtlRequestSpec request, AiRouteAnswer choice) {
    final Map<String, String> values = <String, String>{
      kAiRouteParam.name: choice.route.name,
      if (choice.scope != null) kAiRouteScopeParam.name: choice.scope!.name,
    };
    if (request.method == 'GET' || request.method == 'DELETE') {
      return CtlRequestSpec(
        request.method,
        request.path,
        query: <String, String>{...?request.query, ...values},
      );
    }
    final Map<String, Object?> body = <String, Object?>{...?request.body};
    if (request.path == kCtlOpsCallPath) {
      // 经操作目录调用（留撤销记录的命令）：参数在 args 里。
      body['args'] = <String, Object?>{
        if (body['args'] case final Map<Object?, Object?> args)
          for (final MapEntry<Object?, Object?> e in args.entries)
            '${e.key}': e.value,
        ...values,
      };
    } else {
      body.addAll(values);
    }
    return CtlRequestSpec(request.method, request.path, body: body);
  }

  @override
  void close() => _inner.close();
}

Map<String, Object?>? _detailsOf(CtlException error) => switch (error.body) {
  {'details': final Map<Object?, Object?> details} =>
    details.cast<String, Object?>(),
  _ => null,
};

/// 失败体里的 `details`（没有 = null），`--json` 时原样带出。
Map<String, Object?>? ctlFailureDetails(CtlException error) =>
    _detailsOf(error);

List<Map<String, Object?>> aiRouteFeaturesOf(CtlException error) =>
    <Map<String, Object?>>[
      if (_detailsOf(error)?['features'] case final List<Object?> features)
        for (final Object? feature in features)
          if (feature is Map) feature.cast<String, Object?>(),
    ];

/// 一项功能的说明：发什么、给谁、大概几次；外部 AI 自己做时用哪些操作。
String describeAiRouteFeature(Map<String, Object?> feature) {
  final Object? provider = feature['provider'];
  final Object? requests = feature['estimatedRequests'];
  final List<Object?> path =
      feature['agentPath'] as List<Object?>? ?? const <Object?>[];
  final Object? unavailable = feature['agentUnavailable'];
  final Object? note = feature['agentNote'];
  return <String>[
    '${feature['feature']}',
    if (feature['sends'] != null)
      tr('发送 ${feature['sends']}', 'sends ${feature['sends']}'),
    provider == null
        ? tr('还没指派提供商', 'no provider assigned')
        : tr('提供商 $provider', 'provider $provider'),
    if (requests is int && requests > 0)
      tr('约 $requests 次请求', 'about $requests requests'),
    if (unavailable != null)
      tr('外部 AI 做不了：$unavailable', 'external AI cannot: $unavailable')
    else if (path.isNotEmpty)
      tr('外部 AI 用 ${path.join('、')}', 'external AI uses ${path.join(', ')}'),
    if (note != null) '$note',
  ].join('；');
}

/// [spec] 的命令是否会打到声明了 AI 用途的端点（见 [CtlCommandSpec.aiEndpoints]）。
bool ctlRequestHitsEndpoint(CtlRequestSpec request, String endpoint) {
  final int space = endpoint.indexOf(' ');
  final CtlRoute route = CtlRoute(
    endpoint.substring(0, space),
    endpoint.substring(space + 1),
    _unused,
  );
  if (route.method != request.method) return false;
  try {
    return route.match(request.path) != null;
  } on ArgumentError {
    return false;
  } on FormatException {
    return false;
  }
}

Future<Object?> _unused(CtlCall call) async => null;

/// 在终端里问用户：谁来做、管多大范围。输入关了返回 null（按没决定处理）。
Future<AiRouteAnswer?> askAiRoute(
  CtlException error, {
  required StringSink err,
  required Future<String?> Function() readLine,
}) async {
  Future<int?> number(int max) async {
    while (true) {
      err.write('[1-$max] ');
      final String? line = await readLine();
      if (line == null) return null;
      final int? value = int.tryParse(line.trim());
      if (value != null && value >= 1 && value <= max) return value;
    }
  }

  err.writeln(tr('这个操作会用到 AI：', 'This operation uses AI:'));
  for (final Map<String, Object?> feature in aiRouteFeaturesOf(error)) {
    err.writeln('  ${describeAiRouteFeature(feature)}');
  }
  err
    ..writeln(tr('由谁来做？', 'Who does it?'))
    ..writeln(tr('  1  用 API', '  1  Use the API'))
    ..writeln(tr('  2  外部 AI 自己做', '  2  The external AI does it'));
  final int? route = await number(AiRoute.values.length);
  if (route == null) return null;
  err
    ..writeln(tr('管多大范围？', 'How far does this go?'))
    ..writeln(tr('  1  全部功能都这样', '  1  Every feature'))
    ..writeln(tr('  2  只这个功能这样', '  2  Only this feature'))
    ..writeln(tr('  3  只这一次', '  3  Only this time'));
  final int? scope = await number(AiRouteScope.values.length);
  if (scope == null) return null;
  return (
    route: const <AiRoute>[AiRoute.api, AiRoute.agent][route - 1],
    scope: const <AiRouteScope>[
      AiRouteScope.all,
      AiRouteScope.feature,
      AiRouteScope.once,
    ][scope - 1],
  );
}

/// 选择没通过时给人看的说明：各功能发什么、外部 AI 用什么，以及怎样带上选择重发。不是
/// 这类失败返回 null。
String? describeAiRouteRefusal(CtlException error) =>
    error.code != kAiRouteRequiredCode && error.code != kAiRouteAgentCode
    ? null
    : <String>[
        error.message ?? error.code,
        for (final Map<String, Object?> feature in aiRouteFeaturesOf(error))
          '  ${describeAiRouteFeature(feature)}',
        if (error.code == kAiRouteRequiredCode)
          tr(
            '用户选好后带上重发：--$kAiRouteOption api|agent '
                '--$kAiRouteScopeOption once|feature|all',
            'After the user chooses, run it again with --$kAiRouteOption '
                'api|agent --$kAiRouteScopeOption once|feature|all',
          ),
      ].join('\n');

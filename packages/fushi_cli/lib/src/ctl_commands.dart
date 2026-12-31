/// CLI 侧的通用命令表：每个域在 `commands/<域>_commands.dart` 里声明
/// [CtlCommandGroup]，`fushi_cli <group> <command> …` 按表解析参数、拼请求、
/// 渲染结果。新增命令只动对应域文件，不碰 CLI 主循环。
library;

import 'dart:io' show stderr;

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_cli/src/cli_output.dart'
    show CommandIo, ExitCode, formatJson, irreversibleDeleteRefusal, tr;
import 'package:fushi_cli/src/ctl_ai_route.dart';
import 'package:fushi_cli/src/ctl_transport.dart';
import 'package:fushi_cli/src/ops/fushi_op.dart' show OpParam;
import 'package:fushi_cli/src/ops/op_routes.dart' show kCtlOpsCallPath;
import 'package:fushi_cli/src/ops/op_spec.dart';

/// 用法错误：CLI 打印 [message] 与该命令用法，退出码 64。
class CtlUsageError implements Exception {
  const CtlUsageError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 一条命令发出的删除能不能恢复。引用 [OpSpec] 的命令一律由声明的风险级判
/// （[OpSpec.irreversibleDelete]），不写这个；只给还在自己拼请求的命令
/// （`CtlCommandSpec(build:)`）用。
enum CtlDeletion {
  /// 缺省：HTTP `DELETE` 当不可恢复的删除，要 `--yes`。
  derived,

  /// `POST` 写法的不可恢复删除（清空、丢弃），要 `--yes`。
  irreversible,

  /// 发的是 `DELETE`，但能撤销 / 能原样加回来，或不删用户数据（关会话）：不要 `--yes`。
  /// 声明错了由 `fushi/test/ops/ctl_delete_confirmation_guard_test.dart` 对着路由的风险级判红。
  recoverable,
}

/// 一条要发给 app 的请求。
class CtlRequestSpec {
  const CtlRequestSpec(this.method, this.path, {this.query, this.body});

  const CtlRequestSpec.get(String path, {Map<String, String>? query})
    : this('GET', path, query: query);

  const CtlRequestSpec.post(String path, {Map<String, Object?>? body})
    : this('POST', path, body: body);

  const CtlRequestSpec.put(String path, {Map<String, Object?>? body})
    : this('PUT', path, body: body);

  const CtlRequestSpec.delete(String path, {Map<String, String>? query})
    : this('DELETE', path, query: query);

  /// 调一个 [OpSpec]：method 与路径取自声明（[pathArgs] 代入 `:段`），[args] 里
  /// 非 null 的值 GET / DELETE 进 query（字符串化），其余进 body。CLI 不写路径字面量。
  /// [nulls] 是要显式发 `null` 的参数（「清掉这一项」，只有带 body 的 method 能表达；
  /// GET / DELETE 给了抛 [ArgumentError]，是调用方的编程错误）。
  factory CtlRequestSpec.op(
    OpSpec op, {
    Map<String, String> pathArgs = const <String, String>{},
    Map<String, Object?> args = const <String, Object?>{},
    Set<String> nulls = const <String>{},
  }) {
    final Map<String, Object?> present = <String, Object?>{
      for (final MapEntry<String, Object?> e in args.entries)
        if (e.value case final Object value) e.key: value,
      for (final String key in nulls) key: null,
    };
    if (nulls.isNotEmpty && (op.method == 'GET' || op.method == 'DELETE')) {
      throw ArgumentError('${op.id}：${op.method} 不能显式发 null（$nulls）');
    }
    final String path = op.fillPath(pathArgs);
    // 没有参数时与手写的 `CtlRequestSpec.get(path)` / `.post(path)` 一样不带 query / body。
    return switch (op.method) {
      'GET' || 'DELETE' => CtlRequestSpec(
        op.method,
        path,
        query: present.isEmpty
            ? null
            : <String, String>{
                for (final MapEntry<String, Object?> e in present.entries)
                  e.key: '${e.value}',
              },
      ),
      _ => CtlRequestSpec(
        op.method,
        path,
        body: present.isEmpty ? null : present,
      ),
    };
  }

  final String method;
  final String path;
  final Map<String, String>? query;
  final Map<String, Object?>? body;
}

/// 一条 CLI 命令对它的 [OpSpec] 的调用：路径参数 + 参数值（wire 键）。
class CtlOpCall {
  const CtlOpCall({
    this.pathArgs = const <String, String>{},
    this.args = const <String, Object?>{},
    this.nulls = const <String>{},
    this.op,
    this.recordUndo = false,
  });

  /// 可撤销的写操作通过操作目录执行，记录撤销凭据，和 AI/MCP 用同一声明。端上没有操作目录
  /// 入口（[CtlSurface.opsCallPath] 为 null）时直接打路由，不留记录。
  final bool recordUndo;

  /// 这次改调的声明（缺省是命令自己的 [CtlCommandSpec.op]）。一条命令按位置参数在
  /// 两个声明之间选时用（`sub check` 不给 id = `sub check-all`）；改调的声明也必须
  /// 被某条命令直接引用（操作目录覆盖守卫按 [CtlCommandSpec.op] 数）。
  final OpSpec? op;

  final Map<String, String> pathArgs;
  final Map<String, Object?> args;

  /// 显式发 `null` 的参数（见 [CtlRequestSpec.op]）。
  final Set<String> nulls;
}

/// 同一份命令表挂在两种 CLI 上时，两端必须不同的地方。
///
/// 这里只放显式数据：命令实现读这些字段，不按「是不是服务端」在命令里写三元。两端的
/// 校验与规范化（整数选项、必填参数）只有一套；这里的每一项都是协议或参数表本身的差异。
class CtlSurface {
  const CtlSurface({
    required this.localized,
    required this.srsQueryOption,
    this.srsProfileOption,
    this.opsCallPath,
  });

  /// 桌面端 `fushi_cli`。
  static const CtlSurface desktop = CtlSurface(
    localized: false,
    srsQueryOption: 'q',
    opsCallPath: kCtlOpsCallPath,
  );

  /// `fushi_server ctl`（admin 与互联两种通道）。
  static const CtlSurface server = CtlSurface(
    localized: true,
    srsQueryOption: 'query',
    srsProfileOption: 'srs-profile',
  );

  /// 帮助、用法错误与渲染跟随输出语言，失败信息带请求行（服务端）；否则一律中文。
  final bool localized;

  /// 批量改笔记时「按搜索选笔记」的选项名（wire 名都是 `q`）。服务端的平铺参数表里
  /// `-q` 已归 `scrape search --query`。
  final String srsQueryOption;

  /// 选复习库 profile 的选项名：只有同进程持有多份复习库的端才有，值作 `profile` 发出。
  final String? srsProfileOption;

  /// 操作目录的调用入口。有它时写操作经它执行、留撤销记录；没有时直接打路由（不留）。
  final String? opsCallPath;
}

/// 解析后的命令参数，带取值助手。
class CtlCommandContext {
  CtlCommandContext(
    this.args, {
    List<String>? rest,
    this.surface = CtlSurface.desktop,
    StringSink? err,
    this.readSecret,
  }) : _rest = rest ?? args.rest,
       err = err ?? stderr;

  final ArgResults args;

  final List<String> _rest;

  /// 命令读到第几个位置参数为止；没读到的就是多给的（[rejectUnread]）。
  int _read = 0;

  /// 只含本命令的位置参数，已经去掉域、动词和别名。取它 = 命令自己处理全部（变长参数）；
  /// 固定个数的用 [positional] / [optionalPositional]，只问个数用 [positionalCount]。
  List<String> get rest {
    _read = _rest.length;
    return _rest;
  }

  int get positionalCount => _rest.length;

  /// 多给的位置参数是用法错误：悄悄忽略的话 `downloads rm 12 13` 只删 12 却报成功（BUG-6840）。
  /// 由分发处在发请求 / 连接之前统一调，命令不用自己数。
  void rejectUnread() {
    if (_read >= _rest.length) return;
    final String extra = _rest.skip(_read).join(' ');
    throw CtlUsageError(text('多余的参数：$extra', 'Unexpected arguments: $extra'));
  }

  final StringSink err;
  final String? Function(String envName)? readSecret;

  /// 这次调用挂在哪一端（见 [CtlSurface]）。
  final CtlSurface surface;

  /// 输出跟随语言、失败带请求行的那一端（`fushi_server ctl`）。
  bool get server => surface.localized;

  /// 桌面端一直使用中文，服务端跟随当前输出语言。
  String text(String zh, String en) => surface.localized ? tr(zh, en) : zh;

  /// 第 [index] 个位置参数；缺失（[allowBlank] 之外空白也算）抛 [CtlUsageError]。
  String positional(int index, String name, {bool allowBlank = false}) {
    final String? value = _at(index);
    if (value == null || !allowBlank && value.trim().isEmpty) {
      throw CtlUsageError(text('缺少参数 <$name>', 'Missing argument <$name>'));
    }
    return value;
  }

  String? optionalPositional(int index) {
    final String? value = _at(index);
    return value == null || value.trim().isEmpty ? null : value;
  }

  String? _at(int index) {
    if (index >= _rest.length) return null;
    if (index >= _read) _read = index + 1;
    return _rest[index];
  }

  /// 从第 [from] 个起的全部位置参数用空格拼起来（查词、搜索词这类）。
  String joinedRest(int from, String name) {
    final String joined = rest.skip(from).join(' ').trim();
    if (joined.isEmpty) {
      throw CtlUsageError(text('缺少参数 <$name>', 'Missing argument <$name>'));
    }
    return joined;
  }

  String? option(String name) {
    final Object? value = args[name];
    if (value is! String) return null;
    final String trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  List<String> multiOption(String name) =>
      (args[name] as List<String>?) ?? const <String>[];

  bool flag(String name) => args[name] as bool? ?? false;

  /// 用户给了 `--yes`。这条命令没登记 `--yes` 时恒为 false。
  bool get confirmed => args.options.contains('yes') && flag('yes');

  /// 显式给出的三态 flag：没给返回 null（交给 app 用自己的默认）。
  bool? explicitFlag(String name) =>
      args.wasParsed(name) ? args[name] as bool : null;

  int? intOption(String name) {
    final String? raw = option(name);
    if (raw == null) return null;
    final int? parsed = int.tryParse(raw);
    if (parsed == null) {
      throw CtlUsageError(text('--$name 必须是整数', '--$name must be an integer'));
    }
    return parsed;
  }

  /// 整数选项 [name]，值交给操作参数 [param]：小于它声明的下限（[OpParam.min]）是
  /// 用法错误（退出码 64，不发请求）。下限只写在声明里，命令这边不另写一遍数字。
  int? intOptionFor(String name, OpParam param) {
    final int? value = intOption(name);
    final int? min = param.min;
    if (value == null || min == null || value >= min) return value;
    throw CtlUsageError(switch (min) {
      1 => text('--$name 必须是正整数', '--$name must be a positive integer'),
      0 => text('--$name 不能为负', '--$name cannot be negative'),
      _ => text('--$name 不能小于 $min', '--$name must be at least $min'),
    });
  }
}

/// 交互式命令的后续阶段拿到的上下文（`fushi_cli ai ask` 轮询进度、终端 y/N）。
class CtlFollowContext {
  const CtlFollowContext({
    required this.command,
    required this.call,
    required this.io,
    required this.readLine,
    required this.delay,
  });

  /// 本命令解析后的参数（follow 阶段也能读 flag，如 `--yes`）。
  final CtlCommandContext command;

  /// 再发一条请求（同一个已就绪的客户端）。
  final Future<Object?> Function(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  })
  call;

  /// 这次调用的输出端（分发处建的那一个）：结果写 [CommandIo.out]，失败 `return io.fail(…)`。
  final CommandIo io;

  /// 读终端一行（stdin 关了返回 null）。
  final Future<String?> Function() readLine;

  /// 轮询间隔的等待（测试注入成立即返回）。
  final Future<void> Function() delay;
}

/// 建立连接。桌面端会拉起 app，所以只在参数校验通过之后调用。
typedef CtlConnect = Future<CtlTransport> Function();

/// 多请求命令。[connect] 是惰性的：动作先校验参数，通过后再连接，参数错不拉起 app、
/// 不连服务端。
typedef CtlAction =
    Future<ExitCode> Function(
      CtlCommandContext context,
      CtlConnect connect,
      CommandIo io,
    );

typedef CtlRenderer = String Function(Object? data);
typedef CtlWriter = void Function(Object? data, StringSink sink);
typedef CtlTranslate = String Function(String zh, String en);
typedef CtlLocalizedRenderer =
    String Function(Object? data, CtlTranslate translate);

String _chinese(String zh, String en) => zh;

/// 一条子命令。普通请求与交互动作共享同一份命令登记和帮助。
class CtlCommandSpec {
  const CtlCommandSpec({
    required this.name,
    required this.summary,
    this.aliases = const <String>[],
    this.summaryEn,
    this.usageEn,
    this.serverUsage,
    this.fixed,
    CtlRequestSpec Function(CtlCommandContext context)? build,
    this.op,
    this.call,
    this.run,
    this.runWhen,
    this.usage = '',
    this.configure,
    CtlRenderer? render,
    this.localizedRender,
    this.write,
    this.follow,
    this.deletion = CtlDeletion.derived,
    this.aiEndpoints = const <String>[],
  }) : _build = build,
       _render = render,
       assert((op == null) == (call == null)),
       assert(
         op == null || deletion == CtlDeletion.derived,
         'CtlCommandSpec：引用 OpSpec 的命令由声明的风险级判是不是不可恢复的删除',
       ),
       assert(runWhen == null || run != null),
       assert(
         (build != null ? 1 : 0) +
                 (fixed != null ? 1 : 0) +
                 (op != null ? 1 : 0) +
                 (run != null && runWhen == null ? 1 : 0) ==
             1,
         'CtlCommandSpec：选一个 fixed、build、op + call 或 run',
       ),
       assert(render == null || localizedRender == null),
       assert(write == null || render == null && localizedRender == null);

  final String name;
  final List<String> aliases;
  final String summary;
  final String? summaryEn;
  String get localizedSummary => tr(summary, summaryEn ?? summary);

  /// 位置参数说明，如 `<bookKey>`。
  final String usage;
  final String? usageEn;

  /// 同一参数两端拼写不同时，保留各自的命令行约定。
  final String? serverUsage;
  String get localizedUsage =>
      tr(serverUsage ?? usage, usageEn ?? serverUsage ?? usage);

  /// 不带参数的固定请求。
  final CtlRequestSpec? fixed;

  /// 上传、跟随日志等多次调用。给了 [runWhen] 时，仅在满足条件时接管普通请求。
  final CtlAction? run;
  final bool Function(CtlCommandContext context)? runWhen;

  /// 注册该命令自己的 option / flag。
  final void Function(ArgParser parser)? configure;

  /// 旧写法：自己拼请求。
  final CtlRequestSpec Function(CtlCommandContext context)? _build;

  /// 这条命令调的操作（与 app 路由、操作目录同一个声明对象）。
  final OpSpec? op;

  /// 见 [CtlDeletion]。
  final CtlDeletion deletion;

  /// 没引用 [OpSpec] 的命令会打到的、声明了 AI 用途的端点（`METHOD 路径模式`）；引用了的
  /// 由声明推出，不写。漏写由 `fushi/test/ops/ai_route_guard_test.dart` 判红。
  final List<String> aiEndpoints;

  /// 这条命令会不会用到 AI：会就自动带 `--ai-route` / `--ai-route-scope`。
  bool get usesAi => aiEndpoints.isNotEmpty || (op?.aiUses.isNotEmpty ?? false);

  /// [request] 是不是打在会用到 AI 的那个操作上（多请求命令里别的请求不带选择）。
  bool usesAiOn(CtlRequestSpec request) =>
      op != null && op!.aiUses.isNotEmpty ||
      aiEndpoints.any(
        (String endpoint) => ctlRequestHitsEndpoint(request, endpoint),
      );

  /// 按这条命令的声明登记它的全部选项。
  void configureParser(ArgParser parser) {
    configure?.call(parser);
    if (usesAi) addAiRouteOptions(parser);
  }

  /// argv → [op] 的路径参数与参数值（只做形状转换；语义校验在服务端）。
  final CtlOpCall Function(CtlCommandContext context)? call;

  /// 按命令行拼出请求（[request] 的别名，测试沿用）。
  CtlRequestSpec Function(CtlCommandContext context) get build => request;

  /// 按命令行拼出请求。不可恢复的删除在这里统一要求 `--yes`（[CtlUsageError]，不发请求），
  /// 命令自己不判；参数错先于它报。
  CtlRequestSpec request(CtlCommandContext context) {
    final OpSpec? spec = op;
    if (spec == null) {
      final CtlRequestSpec built = fixed ?? _build!(context);
      context.rejectUnread();
      if (switch (deletion) {
        CtlDeletion.derived => built.method == 'DELETE',
        CtlDeletion.irreversible => true,
        CtlDeletion.recoverable => false,
      }) {
        _requireDeleteConfirmation(context);
      }
      return built;
    }
    final CtlOpCall opCall = call!(context);
    context.rejectUnread();
    final OpSpec target = opCall.op ?? spec;
    Map<String, Object?> args = opCall.args;
    if (target.irreversibleDelete) {
      _requireDeleteConfirmation(context);
      // `--yes` 就是用户对这次删除的表态：声明里的表态参数由它给。
      args = <String, Object?>{
        ...args,
        for (final OpParam p in target.params)
          if (p.userGate) p.name: true,
      };
    }
    // 留撤销记录要经本端的操作目录入口；没有入口的端（服务端 ctl）直接打路由、不留记录，
    // 见 [CtlSurface.opsCallPath]。
    final String? opsCallPath = context.surface.opsCallPath;
    if (opCall.recordUndo && opsCallPath != null) {
      return CtlRequestSpec.post(
        opsCallPath,
        body: <String, Object?>{
          'id': target.id,
          'args': <String, Object?>{
            ...opCall.pathArgs,
            ...args,
            for (final String key in opCall.nulls) key: null,
          },
        },
      );
    }
    return CtlRequestSpec.op(
      target,
      pathArgs: opCall.pathArgs,
      args: args,
      nulls: opCall.nulls,
    );
  }

  static void _requireDeleteConfirmation(CtlCommandContext context) {
    // 给了但是空白 = 脚本里的变量没取到值。可选参数照「没给」算的话范围会变大（没给备份 id =
    // 删整台设备的），所以不可恢复的删除一律拒绝。
    if (context._rest.any((String value) => value.trim().isEmpty)) {
      throw CtlUsageError(
        context.text(
          '有参数是空的，没有删除',
          'An argument is empty; nothing was deleted',
        ),
      );
    }
    if (!context.confirmed) {
      throw CtlUsageError(irreversibleDeleteRefusal(context.text));
    }
  }

  /// 人类可读输出；缺省输出缩进 JSON。`--json` 时一律输出原始 JSON。
  final CtlRenderer? _render;
  final CtlLocalizedRenderer? localizedRender;
  final CtlWriter? write;

  CtlRenderer? get render => _renderer(_chinese);
  CtlRenderer? get serverRender => _renderer(tr);

  CtlRenderer? _renderer(CtlTranslate translate) {
    final CtlLocalizedRenderer? localized = localizedRender;
    return localized == null
        ? _render
        : (Object? data) => localized(data, translate);
  }

  /// 交互式后续：[build] 的请求回来后接管终端（轮询、提问），返回退出码。
  /// 有它时不走 [render]。
  final Future<ExitCode> Function(CtlFollowContext context, Object? first)?
  follow;
}

/// 一个域的命令组：`fushi_cli <name> <command>`。
class CtlCommandGroup {
  const CtlCommandGroup({
    required this.name,
    String? summary,
    required this.commands,
    this.aliases = const <String>[],
    this.defaultCommand,
    String? summaryEn,
    this.errorHints = const <String, String>{},
  }) : _summary = summary,
       _summaryEn = summaryEn;

  final String name;

  /// 只有一条动作的组默认复用该动作的说明，避免在组与动作处写两遍。
  final String? _summary;
  String get summary => _summary ?? commands.single.summary;
  final List<CtlCommandSpec> commands;
  final List<String> aliases;
  final String? defaultCommand;
  final String? _summaryEn;
  String? get summaryEn =>
      _summaryEn ?? (_summary == null ? commands.single.summaryEn : null);
  String get localizedSummary => tr(summary, summaryEn ?? summary);

  /// 错误短码 → 给终端用户的处理提示（「本机下载后端没有配好（浏览 › 下载 里配置）」）。
  /// 提示是 CLI 这一层的渲染：宿主回的是各面共用的短码与原始消息（同一份实现挂在
  /// app、服务端、互联三个面上，界面文案不进实现），命中的短码在终端先显示这句话，
  /// 下一行仍带宿主的原始消息（同一短码可能不止一种原因，不能藏掉）。
  final Map<String, String> errorHints;

  CtlCommandSpec? find(String command) {
    for (final CtlCommandSpec spec in commands) {
      if (spec.name == command || spec.aliases.contains(command)) return spec;
    }
    return null;
  }

  /// 平铺参数表允许选项与动词交错。逐词匹配最长动词，
  /// 以免 `contents` 抢走 `contents rm`；空名表示该组本身接收位置参数。
  ({CtlCommandSpec spec, List<String> rest})? resolve(List<String> words) {
    if (words.isEmpty && defaultCommand != null) {
      final CtlCommandSpec? spec = find(defaultCommand!);
      return spec == null ? null : (spec: spec, rest: words);
    }
    CtlCommandSpec? best;
    int matched = -1;
    for (final CtlCommandSpec spec in commands) {
      for (final String name in <String>[spec.name, ...spec.aliases]) {
        final List<String> parts = name.isEmpty
            ? const <String>[]
            : name.split(' ');
        if (parts.length <= matched || parts.length > words.length) continue;
        if (parts.indexed.every(
          ((int, String) part) => words[part.$1] == part.$2,
        )) {
          best = spec;
          matched = parts.length;
        }
      }
    }
    return best == null ? null : (spec: best, rest: words.sublist(matched));
  }
}

CtlCommandGroup? findCtlGroup(Iterable<CtlCommandGroup> groups, String name) {
  for (final CtlCommandGroup group in groups) {
    if (group.name == name || group.aliases.contains(name)) return group;
  }
  return null;
}

/// 本机文件参数在 CLI 这一侧转成绝对路径：app 进程的工作目录与 shell 不同。
/// 带 scheme 的 URL 原样返回（Windows 盘符 `C:\` 不算 scheme）。
String ctlAbsolutePath(String raw) {
  final bool windowsDrive = RegExp(r'^[A-Za-z]:[\\/]').hasMatch(raw);
  if (!windowsDrive && Uri.tryParse(raw)?.hasScheme == true) return raw;
  return p.normalize(p.absolute(raw));
}

/// 缺省渲染：缩进 JSON。
String renderCtlJson(Object? data) => formatJson(data);

/// 把 `List<Map>` 渲染成对齐的文本表；[columns] 是 `(表头, 字段名)`。
String renderCtlTable(
  Object? data,
  List<(String, String)> columns, {
  String? listKey,
  String empty = '（空）',
}) {
  Object? rows = data;
  if (listKey != null && data is Map) rows = data[listKey];
  if (rows is! List || rows.isEmpty) return empty;
  final List<List<String>> cells = <List<String>>[
    <String>[for (final (String header, String _) in columns) header],
    for (final Object? row in rows)
      <String>[
        for (final (String _, String key) in columns)
          row is Map ? _cell(row[key]) : '',
      ],
  ];
  final List<int> widths = <int>[
    for (int c = 0; c < columns.length; c++)
      cells
          .map((List<String> r) => _displayWidth(r[c]))
          .reduce((int a, int b) => a > b ? a : b),
  ];
  return cells
      .map(
        (List<String> r) => <String>[
          for (int c = 0; c < r.length; c++)
            c == r.length - 1
                ? r[c]
                : r[c] + ' ' * (widths[c] - _displayWidth(r[c])),
        ].join('  '),
      )
      .join('\n');
}

String _cell(Object? value) {
  if (value == null) return '';
  if (value is List) return value.join(',');
  return '$value'.replaceAll('\n', ' ');
}

/// 帮助与表格共用字宽，中文参数也能对齐。
String ctlHelpLine(String head, String summary, int width) {
  final int spaces = width - _displayWidth(head);
  return '  $head${' ' * (spaces > 0 ? spaces : 0)} $summary';
}

/// 终端里 CJK 占两列。
int _displayWidth(String text) {
  int width = 0;
  for (final int rune in text.runes) {
    width +=
        (rune >= 0x1100 &&
            (rune <= 0x115F ||
                (rune >= 0x2E80 && rune <= 0xA4CF) ||
                (rune >= 0xAC00 && rune <= 0xD7A3) ||
                (rune >= 0xF900 && rune <= 0xFAFF) ||
                (rune >= 0xFE30 && rune <= 0xFE4F) ||
                (rune >= 0xFF00 && rune <= 0xFF60) ||
                (rune >= 0xFFE0 && rune <= 0xFFE6) ||
                (rune >= 0x20000 && rune <= 0x3FFFD)))
        ? 2
        : 1;
  }
  return width;
}

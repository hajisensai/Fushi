/// 控制通道的可注册路由：app 侧按域注册 [CtlRoute]，服务端只做匹配、鉴权、
/// 「未就绪回 409」与错误映射，不懂任何 app 语义。
library;

import 'dart:async';

import 'package:shelf/shelf.dart' as shelf;

import 'ops/fushi_op.dart';

/// 路由处理器主动拒绝请求。服务端把它映射成对应状态码 + `{error, message}`。
class CtlFailure implements Exception {
  const CtlFailure(this.status, this.code, [this.message]);

  /// 400：参数缺失或格式不对。
  const CtlFailure.badRequest(String message)
    : this(400, 'bad_request', message);

  /// 404：要操作的对象不存在（书 / 词典 / 下载任务……）。
  const CtlFailure.notFound(String message) : this(404, 'not_found', message);

  /// 409：状态冲突（已在运行、正在导入……），稍后再试。
  const CtlFailure.conflict(String message) : this(409, 'conflict', message);

  /// 422：app 拒绝（模块关闭、平台不支持、合规限制……）。
  const CtlFailure.rejected(String message) : this(422, 'rejected', message);

  /// 501：本平台 / 本构建没有这项能力。
  const CtlFailure.unsupported(String message)
    : this(501, 'unsupported', message);

  final int status;
  final String code;
  final String? message;

  @override
  String toString() =>
      'CtlFailure($status $code${message == null ? '' : ': $message'})';
}

/// 路由要求宿主已就绪（[CtlRoute.requiresReady]）而宿主还没初始化完。HTTP 分发层按
/// 各宿主的线上形状回（[CtlShelfPresenter.notReady]）；进程内调用方拿到的就是一条
/// 409 `conflict` / `not_ready`。
class CtlNotReady extends CtlFailure {
  const CtlNotReady() : super.conflict('not_ready');
}

/// 把宿主自己的类型化异常（存储层的只读拒绝等）翻译成 [CtlFailure]；不认得的回 null
/// （原样往上抛）。接在路由上（[CtlRoute.bindFailureTranslator]），所有调用面同一份。
typedef CtlFailureTranslator = CtlFailure? Function(Object error);

/// 按一次具体调用判可用性（如「按库种类决定归哪个模块」「不是试运行就要能写库」）。
typedef CtlCallAvailability = OpAvailability Function(CtlCall call);

/// 谁在调这条路由。两个调用面对「此刻不可用」的线上形状不同，都从同一份
/// [OpAvailability] 派生（[OpAvailability.toDirectFailure] /
/// [OpAvailability.toInvokerFailure]），先后顺序也各按既有契约：
///
/// - [direct]：HTTP 直连（`fushi_cli`、互联客户端）与进程内的撤销 / 组合调用。顺序
///   「未就绪 → 读 body → 参数校验 → 可用性 → 处理器」，拒绝按短码回既有的状态码
///   与文案（模块关 422、平台 / 合规 501……）。
/// - [invoker]：进程内调用器（AI 助手，[OpInvoker]）。不看参数的可用性最先判（模型
///   连参数都不必填对），一律 422 `rejected`「短码: 说明」；之后与 [direct] 相同。
enum CtlFace { direct, invoker }

/// 一次路由调用的输入：路径参数、query、JSON body，带几个取值助手。
class CtlCall {
  const CtlCall({
    required this.method,
    required this.path,
    this.params = const <String, String>{},
    this.query = const <String, String>{},
    this.body = const <String, Object?>{},
    this.fromModel = false,
  });

  final String method;
  final String path;

  /// 这次调用是模型发起的（AI 助手经 [OpInvoker] 以 `OpCaller.model` 调用）。HTTP /
  /// CLI / 设置页 / 撤销都是 false。由调用器设置，**不是参数**——模型填不出来，路由
  /// 拿它拦「只许用户亲手做」的写入（带凭据服务的地址、授权开关、凭据本身）。
  final bool fromModel;

  /// 路由模式里 `:name` 段匹配到的值（已 URI 解码）。
  final Map<String, String> params;
  final Map<String, String> query;
  final Map<String, Object?> body;

  /// body 优先、其次 query 的字符串字段；缺失或空白抛 400。
  String requireString(String name) {
    final String? value = optString(name);
    if (value == null) throw CtlFailure.badRequest('$name 缺失');
    return value;
  }

  String? optString(String name) {
    final Object? raw = body[name] ?? query[name];
    if (raw == null) return null;
    final String text = '$raw'.trim();
    return text.isEmpty ? null : text;
  }

  int? optInt(String name) {
    final Object? raw = body[name] ?? query[name];
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    final int? parsed = int.tryParse('$raw'.trim());
    if (parsed == null) throw CtlFailure.badRequest('$name 必须是整数');
    return parsed;
  }

  bool? optBool(String name) {
    final Object? raw = body[name] ?? query[name];
    if (raw == null) return null;
    if (raw is bool) return raw;
    switch ('$raw'.trim().toLowerCase()) {
      case 'true' || '1' || 'yes' || 'on':
        return true;
      case 'false' || '0' || 'no' || 'off':
        return false;
    }
    throw CtlFailure.badRequest('$name 必须是布尔值');
  }

  /// body 里的字符串数组（也接受单个字符串）。
  List<String> stringList(String name) {
    final Object? raw = body[name] ?? query[name];
    if (raw == null) return const <String>[];
    if (raw is String)
      return raw.trim().isEmpty ? const <String>[] : <String>[raw.trim()];
    if (raw is List) {
      return <String>[
        for (final Object? item in raw)
          if (item != null && '$item'.trim().isNotEmpty) '$item'.trim(),
      ];
    }
    throw CtlFailure.badRequest('$name 必须是字符串数组');
  }
}

/// 路由处理器的返回值想自己定状态码时用它包一层（202 已受理、204 无内容、带
/// `reason` 的 409……）。分发层（[CtlShelfDispatcher]）按 [status] 回，[body] 为 null
/// 时不带回包体；进程内调用方（[OpInvoker] 等）拿到的是它本身，自己拆。
class CtlReply {
  const CtlReply(this.status, [this.body]);

  final int status;

  /// 可 JSON 编码；null = 没有回包体。
  final Object? body;
}

/// 路由处理器。返回值必须可 JSON 编码（或一个 [CtlReply]）；null 视为 `{"ok": true}`。
typedef CtlRouteHandler = Future<Object?> Function(CtlCall call);

/// 原始路由的处理器：直接拿 shelf 请求（body 是没读过的字节流）、回 shelf 响应。
/// [params] 是路由模式匹配到的路径参数。
typedef CtlRawRouteHandler =
    Future<shelf.Response> Function(
      shelf.Request request,
      Map<String, String> params,
    );

/// 一条路由：`method` + 路径模式（`/api/admin/library/books/:key`，`:name` 匹配一段）。
///
/// 两种：
/// - JSON 路由（默认）：调用方给一个 [CtlCall]，处理器的返回值编码成 JSON；
/// - 原始路由（[CtlRoute.raw]，由 [OpSpec.bindRaw] 派生）：上传原始字节、流式代理、
///   文件下载——分发层不读 body，把 shelf 请求原样交给处理器。它不可能有 [op]（进不了
///   操作目录：模型没法给字节流，也收不了文件），也没有可用性门。原始路由的模式可以
///   用 `*name` 收尾，匹配剩下的整段路径（不解码）；[method] 为 `*` 时任何方法都收。
///
/// **处理器不对外暴露**：调一条路由只有 [invoke] / [invokeWith]（JSON）与 [invokeRaw]
/// （原始）这一个入口，「未就绪」门、可用性门（模块开关 / 合规 / 平台）、宿主异常的
/// 翻译都在入口里执行。HTTP 分发（[CtlShelfDispatcher]）、进程内调用器（[OpInvoker]）、
/// 撤销与组合操作、服务端 admin 表的进程内调用全走它——绕过门直接调处理器写不出来。
class CtlRoute {
  CtlRoute(
    this.method,
    this.pattern,
    CtlRouteHandler handler, {
    this.requiresReady = true,
    this.op,
    OpAvailability Function()? availability,
    CtlCallAvailability? availabilityFor,
    CtlCall Function(CtlCall call)? prepare,
  }) : _handler = handler,
       _rawHandler = null,
       _prepare = prepare,
       _availability = availability,
       _availabilityFor = availabilityFor,
       _tailPrefix = null,
       _tailName = null,
       _segments = _split(pattern);

  CtlRoute.get(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
    OpAvailability Function()? availability,
    CtlCallAvailability? availabilityFor,
  }) : this(
         'GET',
         pattern,
         handler,
         requiresReady: requiresReady,
         availability: availability,
         availabilityFor: availabilityFor,
       );

  CtlRoute.post(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
    OpAvailability Function()? availability,
    CtlCallAvailability? availabilityFor,
  }) : this(
         'POST',
         pattern,
         handler,
         requiresReady: requiresReady,
         availability: availability,
         availabilityFor: availabilityFor,
       );

  CtlRoute.put(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
    OpAvailability Function()? availability,
    CtlCallAvailability? availabilityFor,
  }) : this(
         'PUT',
         pattern,
         handler,
         requiresReady: requiresReady,
         availability: availability,
         availabilityFor: availabilityFor,
       );

  CtlRoute.delete(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
    OpAvailability Function()? availability,
    CtlCallAvailability? availabilityFor,
  }) : this(
         'DELETE',
         pattern,
         handler,
         requiresReady: requiresReady,
         availability: availability,
         availabilityFor: availabilityFor,
       );

  /// 原始路由，见类文档。
  CtlRoute.raw(
    this.method,
    this.pattern,
    CtlRawRouteHandler handler, {
    this.requiresReady = true,
  }) : _handler = null,
       _rawHandler = handler,
       _prepare = null,
       op = null,
       _tailPrefix = _tailPrefixOf(pattern),
       _tailName = _tailNameOf(pattern),
       _segments = _split(pattern);

  /// 任何方法都收（只给原始路由用）。
  static const String anyMethod = '*';

  final String method;
  final String pattern;

  final CtlRouteHandler? _handler;
  final CtlRawRouteHandler? _rawHandler;

  /// 调处理器之前把调用整理成处理器要的形态（[OpSpec] 来路：按声明解析成 `OpArgs`，
  /// 参数错误在这里就 400）。在按调用判的可用性之前跑，后者拿到的是解析好的参数。
  final CtlCall Function(CtlCall call)? _prepare;

  /// app 未初始化完成时是否直接回 409（绝大多数路由都要 AppModel）。
  final bool requiresReady;

  /// 由 [OpSpec.bind] 派生的路由指回它的操作（组目录时直接取，不按字符串配对）；
  /// 旧路径手写的路由为 null。
  final FushiOp? op;

  /// 这条路由此刻能不能用（模块开关 / 合规 / 平台 / 前置条件），不看调用参数——列
  /// 「当前可用的操作」时也用它。null = 恒可用。只声明一次：要么建路由时给，要么由
  /// 挂在它上面的 [FushiOp] 在构造时接上（[bindAvailability]）；[invoke] 在调处理器之前
  /// 求值，处理器里不再各写各的。
  OpAvailability Function()? get availability => _availability;
  OpAvailability Function()? _availability;

  /// 要看这次调用的参数才能判的可用性（按库种类决定归哪个模块）。同样只声明一次，
  /// 在 [availability] 之后、处理器之前求值。
  CtlCallAvailability? get availabilityFor => _availabilityFor;
  CtlCallAvailability? _availabilityFor;

  CtlFailureTranslator? _translate;

  /// 把操作的可用性接到路由上。一条路由的可用性只有一份声明：重复接（一条路由挂了
  /// 两个操作，或建路由时已经给过）是编程错误。
  void bindAvailability(
    OpAvailability Function()? availability, {
    CtlCallAvailability? forCall,
  }) {
    if (isRaw) throw StateError('$method $pattern 是原始路由，没有可用性门');
    if (_availability != null || _availabilityFor != null) {
      throw StateError('$method $pattern 已经声明过可用性（重复声明，或一条路由挂了两个操作？）');
    }
    _availability = availability;
    _availabilityFor = forCall;
  }

  /// 接上宿主的异常翻译（建路由表时由宿主统一接一次；同一个翻译重复接不算错）。
  void bindFailureTranslator(CtlFailureTranslator translate) {
    if (identical(_translate, translate)) return;
    if (_translate != null) {
      throw StateError('$method $pattern 已经接过异常翻译');
    }
    _translate = translate;
  }

  bool get isRaw => _rawHandler != null;

  /// 调这条 JSON 路由——唯一入口，见类文档。[ready]：宿主是否已初始化完。
  ///
  /// 门过了之后处理器在**同一个同步段**里开始跑（与直接调处理器同一种时序）；被拒绝、
  /// 参数错误一律以 Future 的错误交出去。
  Future<Object?> invoke(
    CtlCall call, {
    bool ready = true,
    CtlFace face = CtlFace.direct,
  }) {
    try {
      _enter(ready, face);
      return _translating(_run(call, face));
    } on Object catch (error, stack) {
      return Future<Object?>.error(_translated(error), stack);
    }
  }

  /// 同 [invoke]，调用现取：「未就绪」门（与 [CtlFace.invoker] 面上不看参数的可用性门）
  /// 先于 [call] 执行（HTTP 分发层在这之后才读 body；进程内调用器在这之后才校验参数、
  /// 抓撤销快照）。
  Future<Object?> invokeWith(
    FutureOr<CtlCall> Function() call, {
    required bool ready,
    CtlFace face = CtlFace.direct,
  }) async {
    try {
      _enter(ready, face);
      // `return await`：async 函数里 `return future` 的错误不归这个 try 管。
      return await _run(await call(), face);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(_translated(error), stack);
    }
  }

  /// 整理调用、判可用性、调处理器。同步段里可能抛（参数错误、被拒绝）。
  ///
  /// 按调用判的可用性两个面同一种拒绝（[OpAvailability.toDirectFailure]）：它顶替的
  /// 是处理器体内的判断，那些判断对谁都回同一条。
  Future<Object?> _run(CtlCall raw, CtlFace face) {
    final CtlRouteHandler? handler = _handler;
    if (handler == null) {
      throw StateError('$method $pattern 是原始路由，没有 JSON 处理器');
    }
    final CtlCall prepared = _prepare?.call(raw) ?? raw;
    if (face == CtlFace.direct) {
      final OpAvailability? now = _availability?.call();
      if (now != null && !now.isAvailable) throw now.toDirectFailure();
    }
    final OpAvailability? forCall = _availabilityFor?.call(prepared);
    if (forCall != null && !forCall.isAvailable) {
      throw forCall.toDirectFailure();
    }
    return handler(prepared);
  }

  Future<Object?> _translating(Future<Object?> result) => _translate == null
      ? result
      : result.then<Object?>(
          (Object? value) => value,
          onError: (Object error, StackTrace stack) =>
              Error.throwWithStackTrace(_translated(error), stack),
        );

  /// 调这条原始路由（唯一入口）。
  Future<shelf.Response> invokeRaw(
    shelf.Request request,
    Map<String, String> params, {
    required bool ready,
  }) async {
    final CtlRawRouteHandler? handler = _rawHandler;
    if (handler == null) throw StateError('$method $pattern 不是原始路由');
    _enter(ready, CtlFace.direct);
    try {
      return await handler(request, params);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(_translated(error), stack);
    }
  }

  void _enter(bool ready, CtlFace face) {
    if (face == CtlFace.invoker) {
      final OpAvailability? now = _availability?.call();
      if (now != null && !now.isAvailable) throw now.toInvokerFailure();
    }
    if (requiresReady && !ready) throw const CtlNotReady();
  }

  Object _translated(Object error) =>
      error is CtlFailure ? error : (_translate?.call(error) ?? error);

  bool acceptsMethod(String requestMethod) =>
      method == anyMethod || method == requestMethod;

  final List<String> _segments;

  /// `*name` 收尾的原始路由：`*` 之前的字面前缀与参数名。
  final String? _tailPrefix;
  final String? _tailName;

  /// 路径匹配则返回路径参数，否则 null。
  ///
  /// [exact]：空段不丢——`/a/` 与 `//a` 都不等于 `/a`（服务端 admin API 的既有契约：
  /// 尾斜杠、连续斜杠一律 404）。默认按段比较、忽略空段（app 控制通道的既有行为）。
  Map<String, String>? match(String path, {bool exact = false}) {
    final String? tailPrefix = _tailPrefix;
    if (tailPrefix != null) {
      if (!path.startsWith(tailPrefix)) return null;
      return <String, String>{_tailName!: path.substring(tailPrefix.length)};
    }
    final List<String> parts = _split(path);
    if (parts.length != _segments.length) return null;
    if (exact && path != '/${parts.join('/')}') return null;
    final Map<String, String> params = <String, String>{};
    for (int i = 0; i < parts.length; i++) {
      final String seg = _segments[i];
      if (seg.startsWith(':')) {
        try {
          params[seg.substring(1)] = Uri.decodeComponent(parts[i]);
        } on ArgumentError {
          // 坏的百分号转义（`%zz`）：这一段不是任何 id，当没匹配上。
          return null;
        } on FormatException {
          // 转义出来的字节不是 UTF-8（`%E0`）：同上。
          return null;
        }
      } else if (seg != parts[i]) {
        return null;
      }
    }
    return params;
  }

  static List<String> _split(String path) =>
      path.split('/').where((String s) => s.isNotEmpty).toList(growable: false);

  static int _tailStart(String pattern) => pattern.indexOf('/*');

  static String? _tailPrefixOf(String pattern) {
    final int at = _tailStart(pattern);
    if (at < 0) return null;
    final String prefix = pattern.substring(0, at + 1);
    if (prefix.contains(':') || pattern.indexOf('/', at + 1) >= 0) {
      throw ArgumentError('$pattern：`*name` 只能收尾，且前面不能有 `:段`');
    }
    return prefix;
  }

  static String? _tailNameOf(String pattern) {
    final int at = _tailStart(pattern);
    return at < 0 ? null : pattern.substring(at + 2);
  }
}

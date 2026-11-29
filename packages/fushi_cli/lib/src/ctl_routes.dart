/// 控制通道的可注册路由：app 侧按域注册 [CtlRoute]，服务端只做匹配、鉴权、
/// 「未就绪回 409」与错误映射，不懂任何 app 语义。
library;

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
/// - JSON 路由（默认）：分发层把 body 解析成 JSON 对象拼成 [CtlCall] 交给 [handler]，
///   返回值编码成 JSON；
/// - 原始路由（[CtlRoute.raw]，由 [OpSpec.bindRaw] 派生）：上传原始字节、流式代理、
///   文件下载——分发层不读 body，把 shelf 请求原样交给 [rawHandler]。它不可能有
///   [op]（进不了操作目录：模型没法给字节流，也收不了文件）。原始路由的模式可以用
///   `*name` 收尾，匹配剩下的整段路径（不解码）；[method] 为 `*` 时任何方法都收。
class CtlRoute {
  CtlRoute(
    this.method,
    this.pattern,
    CtlRouteHandler this._handler, {
    this.requiresReady = true,
    this.op,
  }) : rawHandler = null,
       _tailPrefix = null,
       _tailName = null,
       _segments = _split(pattern);

  CtlRoute.get(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
  }) : this('GET', pattern, handler, requiresReady: requiresReady);

  CtlRoute.post(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
  }) : this('POST', pattern, handler, requiresReady: requiresReady);

  CtlRoute.put(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
  }) : this('PUT', pattern, handler, requiresReady: requiresReady);

  CtlRoute.delete(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
  }) : this('DELETE', pattern, handler, requiresReady: requiresReady);

  /// 原始路由，见类文档。
  CtlRoute.raw(
    this.method,
    this.pattern,
    CtlRawRouteHandler this.rawHandler, {
    this.requiresReady = true,
  }) : _handler = null,
       op = null,
       _tailPrefix = _tailPrefixOf(pattern),
       _tailName = _tailNameOf(pattern),
       _segments = _split(pattern);

  /// 任何方法都收（只给原始路由用）。
  static const String anyMethod = '*';

  final String method;
  final String pattern;

  final CtlRouteHandler? _handler;

  /// JSON 路由的处理器。原始路由没有（它不收 [CtlCall]）：读它是编程错误。
  CtlRouteHandler get handler =>
      _handler ?? (throw StateError('$method $pattern 是原始路由，没有 JSON 处理器'));

  /// 原始路由的处理器；JSON 路由为 null。
  final CtlRawRouteHandler? rawHandler;

  /// app 未初始化完成时是否直接回 409（绝大多数路由都要 AppModel）。
  final bool requiresReady;

  /// 由 [OpSpec.bind] 派生的路由指回它的操作（组目录时直接取，不按字符串配对）；
  /// 旧路径手写的路由为 null。
  final FushiOp? op;

  /// 这条路由此刻能不能用（模块开关 / 合规 / 平台 / 前置条件）。由挂在它上面的
  /// [FushiOp] 在构造时接上（[bindAvailability]），分发层在调处理器之前求值——门只
  /// 声明一次（操作的 `availability`），HTTP 直连、进程内调用都由调用层执行，处理器
  /// 里不再各写各的。null = 恒可用。
  OpAvailability Function()? get availability => _availability;
  OpAvailability Function()? _availability;

  /// 把操作的可用性接到路由上。一条路由只属于一个操作：重复接是编程错误。
  void bindAvailability(OpAvailability Function() availability) {
    if (_availability != null) {
      throw StateError('$method $pattern 已经接过可用性（一条路由挂了两个操作？）');
    }
    _availability = availability;
  }

  bool get isRaw => rawHandler != null;

  bool acceptsMethod(String requestMethod) =>
      method == anyMethod || method == requestMethod;

  final List<String> _segments;

  /// `*name` 收尾的原始路由：`*` 之前的字面前缀与参数名。
  final String? _tailPrefix;
  final String? _tailName;

  /// 路径匹配则返回路径参数，否则 null。
  Map<String, String>? match(String path) {
    final String? tailPrefix = _tailPrefix;
    if (tailPrefix != null) {
      if (!path.startsWith(tailPrefix)) return null;
      return <String, String>{_tailName!: path.substring(tailPrefix.length)};
    }
    final List<String> parts = _split(path);
    if (parts.length != _segments.length) return null;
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

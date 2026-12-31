/// 控制通道的可注册路由：app 侧按域注册 [CtlRoute]，服务端只做匹配、鉴权、
/// 「未就绪回 409」与错误映射，不懂任何 app 语义。
library;

import 'dart:async';
import 'dart:collection';
import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_ai_route.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 路由处理器主动拒绝请求。服务端把它映射成对应状态码 + `{error, message}`。
class CtlFailure implements Exception {
  const CtlFailure(this.status, this.code, [this.message, this.details]);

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

  /// 给程序读的补充（可 JSON 编码），各调用面原样带出；多数失败没有。
  final Map<String, Object?>? details;

  /// 线上的错误体：`{error, message?, details?}`。各 HTTP 面共用。
  Map<String, Object?> toJson() => <String, Object?>{
    'error': code,
    if (message != null) 'message': message,
    if (details != null) 'details': details,
  };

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

/// 把宿主 / 子系统自己的类型化异常（存储层的只读拒绝、复习库执行途中被关等）翻译成
/// [CtlFailure]；不认得的回 null（交给下一个翻译，都不认得就原样往上抛）。接在路由上
/// （[CtlRoute.bindFailureTranslator]），所有调用面同一份。
typedef CtlFailureTranslator = CtlFailure? Function(Object error);

/// 按一次具体调用判可用性（如「按库种类决定归哪个模块」「不是试运行就要能写库」）。
typedef CtlCallAvailability = FutureOr<OpAvailability> Function(CtlCall call);

/// 谁在调这条路由。两个调用面对「此刻不可用」的线上形状不同，都从同一份
/// [OpAvailability] 派生（[OpAvailability.toDirectFailure] /
/// [OpAvailability.toInvokerFailure]），先后顺序也各按既有契约：
///
/// - [direct]：HTTP 直连（`fushi_cli`、互联客户端）与进程内的撤销 / 组合调用。顺序
///   「未就绪 → 读 body → 参数校验 → 可用性 → 处理器」，拒绝按短码回既有的状态码
///   与文案（模块关 422、平台 / 合规 501……）。可用性只求值 [CtlRoute.availability] 与
///   按调用的 [CtlRoute.availabilityFor]；只列清单的 [CtlRoute.listingAvailability] 在这
///   一面上不调。
/// - [invoker]：进程内调用器（AI 助手，[OpInvoker]）。不看参数的可用性（含只列清单的
///   那类）最先判（模型连参数都不必填对），一律 422 `rejected`「短码: 说明」；之后与
///   [direct] 相同。
enum CtlFace { direct, invoker }

/// 路由模式怎么对路径（每条路由自己的线上契约，声明在端点上：[OpSpec.paths]）。
enum CtlPathStyle {
  /// 按段：`:name` 恰好匹配一段，匹配时就 URI 解码（坏的百分号转义当场抛，由宿主
  /// 映射）；空段不算数——`/a/` 与 `//a` 都等于 `/a`。app 控制通道与 engine 共用路由。
  segments,

  /// 按字面：没有参数的模式要与路径一字不差；带参数的模式（至多一个 `:name`）取它
  /// 前后两段字面之间的**整段原文**——可以为空、可以带 `/`——读取时才 URI 解码
  /// （[CtlCall.params] 取这个键的那一刻；坏转义在那一刻抛）。服务端 admin API 的既有
  /// 契约：尾斜杠、连续斜杠不等于原路径，id 里的 `/` 不必转义。
  span,

  /// 同 [span]，但参数原样给处理器、不解码（admin 的 jobs / downloads 删除）。
  spanRaw,
}

/// 一次要记撤销凭据的调用随身带的回执（[CtlCall.undoReceipt]）。
///
/// 处理器在实际写入的那一刻才拿得到的凭据（导入前的旧内容、写出文件的摘要、写锁内抓到
/// 的写版本……）写进 [data]；记账（[OpUndo.record]）从同一次调用的 [CtlCall.undoReceipt]
/// 读。凭据不进回包——HTTP 调用方与模型都看不到。回执是调用的显式字段：由进程内调用器
/// 在要撤销时创建（[OpInvoker.invoke] 的 `captureUndo`），整理调用（`prepare` /
/// [OpArgs.parse]）必须原样带过去，丢了由路由入口当场报编程错误，不靠对象身份暗中关联。
final class OpUndoReceipt {
  /// 本次调用的撤销凭据。记账时由 [OpUndo.record] 整理成可持久化（可 JSON 编码）的
  /// 载荷；记账前可以暂放写入方要用的进程内对象（如刮削的备份日志）。
  final Map<String, Object?> data = <String, Object?>{};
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
    this.origin = CtlCallOrigin.app,
    this.ignoredParams,
    this.undoReceipt,
  });

  /// 调用方要这次写入的撤销凭据时给的回执（见 [OpUndoReceipt]）；null = 不记撤销
  /// （HTTP 直连、撤销 / 组合的内部调用）。处理器据此决定要不要在写入时顺手抓凭据。
  final OpUndoReceipt? undoReceipt;

  /// 当前代码是不是在替一次路由调用干活（[CtlRoute.invoke] / [CtlRoute.invokeWith] 把处理器
  /// 放进带这次调用的 zone 里跑，异步续体同样看得到）。null = 不在任何路由调用里。
  ///
  /// 用途：操作目录 / CLI / AI 调用器 / 互联对端发起的调用没有用户在看着，宿主据此不弹对话框
  /// （例如制卡去向还没选时返回可读错误，而不是在设备上弹窗等人点，拍板台 pr5045a）。
  static CtlCall? get current => Zone.current[_zoneKey] as CtlCall?;

  static final Object _zoneKey = Object();

  final String method;
  final String path;

  /// HTTP 入口（[CtlShelfDispatcher]）给的收集表：调用方多给的、操作没声明的顶层键
  /// 记在这里、**不拒绝**（总方案 C1「HTTP 未知参数先告警不拒绝」）——分发器把它们
  /// 写进回包头 `kCtlIgnoredParamsHeader` 告诉调用方，不同版本的 CLI / 脚本 / 互联对端
  /// 多带一个字段不会整条被拒。null = 进程内调用（AI 调用器、撤销 / 组合、admin 的
  /// 进程内 invoke）：调用方是本仓代码或已按目录校验过的参数，未声明的键当场 400
  /// `未知参数：x`（[OpArgs.parse]）。宽松是「经 HTTP 进来」这件事本身的属性，由唯一
  /// 的 HTTP 分发器设置，不是参数、不按挂载面或操作声明逐个开。
  final List<String>? ignoredParams;

  /// 这次调用是模型发起的（AI 助手经 [OpInvoker] 以 `OpCaller.model` 调用）。HTTP /
  /// CLI / 设置页 / 撤销都是 false。由调用器设置，**不是参数**——模型填不出来，路由
  /// 拿它拦「只许用户亲手做」的写入（带凭据服务的地址、授权开关、凭据本身）。
  final bool fromModel;

  /// 这次调用从哪来（[CtlCallOrigin]），由各入口设置，**不是参数**。只有外部 AI 的调用
  /// 受「用 API 还是外部 AI 自己做」约束。[CtlCallOrigin.app] 的调用嵌在外部 AI 的调用
  /// 里时（组合操作），按外层的来源与选择算（见 [CtlRoute.invoke]）。
  final CtlCallOrigin origin;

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
    if (raw is String) {
      return raw.trim().isEmpty ? const <String>[] : <String>[raw.trim()];
    }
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

/// 只在入口与可用性检查全部通过后进入的执行作用域。捕获前态和执行写操作
/// 可以共享同一个存储事务；具体事务/写锁由领域后端提供。
typedef CtlHandlerScope =
    Future<Object?> Function(Future<Object?> Function() run);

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
    OpAvailability Function()? listingAvailability,
    CtlCallAvailability? availabilityFor,
    CtlCall Function(CtlCall call)? prepare,
    this.paths = CtlPathStyle.segments,
  }) : _handler = handler,
       _rawHandler = null,
       _prepare = prepare,
       _availability = availability,
       _listingAvailability = listingAvailability,
       _availabilityFor = availabilityFor,
       _tailPrefix = null,
       _tailName = null,
       _span = _spanOf(pattern, paths),
       _segments = _split(pattern);

  CtlRoute.get(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
    OpAvailability Function()? availability,
    OpAvailability Function()? listingAvailability,
    CtlCallAvailability? availabilityFor,
    CtlCall Function(CtlCall call)? prepare,
  }) : this(
         'GET',
         pattern,
         handler,
         requiresReady: requiresReady,
         availability: availability,
         listingAvailability: listingAvailability,
         availabilityFor: availabilityFor,
         prepare: prepare,
       );

  CtlRoute.post(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
    OpAvailability Function()? availability,
    OpAvailability Function()? listingAvailability,
    CtlCallAvailability? availabilityFor,
    CtlCall Function(CtlCall call)? prepare,
  }) : this(
         'POST',
         pattern,
         handler,
         requiresReady: requiresReady,
         availability: availability,
         listingAvailability: listingAvailability,
         availabilityFor: availabilityFor,
         prepare: prepare,
       );

  CtlRoute.put(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
    OpAvailability Function()? availability,
    OpAvailability Function()? listingAvailability,
    CtlCallAvailability? availabilityFor,
    CtlCall Function(CtlCall call)? prepare,
  }) : this(
         'PUT',
         pattern,
         handler,
         requiresReady: requiresReady,
         availability: availability,
         listingAvailability: listingAvailability,
         availabilityFor: availabilityFor,
         prepare: prepare,
       );

  CtlRoute.delete(
    String pattern,
    CtlRouteHandler handler, {
    bool requiresReady = true,
    OpAvailability Function()? availability,
    OpAvailability Function()? listingAvailability,
    CtlCallAvailability? availabilityFor,
    CtlCall Function(CtlCall call)? prepare,
  }) : this(
         'DELETE',
         pattern,
         handler,
         requiresReady: requiresReady,
         availability: availability,
         listingAvailability: listingAvailability,
         availabilityFor: availabilityFor,
         prepare: prepare,
       );

  /// 原始路由，见类文档。
  CtlRoute.raw(
    this.method,
    this.pattern,
    CtlRawRouteHandler handler, {
    this.requiresReady = true,
    this.paths = CtlPathStyle.segments,
  }) : _handler = null,
       _rawHandler = handler,
       _prepare = null,
       op = null,
       _tailPrefix = _tailPrefixOf(pattern),
       _tailName = _tailNameOf(pattern),
       _span = _tailStart(pattern) >= 0 ? null : _spanOf(pattern, paths),
       _segments = _split(pattern);

  /// 任何方法都收（只给原始路由用）。
  static const String anyMethod = '*';

  final String method;
  final String pattern;

  /// 模式怎么对路径，见 [CtlPathStyle]。
  final CtlPathStyle paths;

  final CtlRouteHandler? _handler;
  final CtlRawRouteHandler? _rawHandler;

  /// 调处理器之前把调用整理成处理器要的形态（[OpSpec] 来路：按声明解析成 `OpArgs`，
  /// 参数错误在这里就 400；手写路由：要先于门报的参数检查，如「没带 confirm」）。在
  /// 可用性门之前跑（[CtlFace.invoker] 面上不看参数的那道除外），按调用判的门拿到的是
  /// 整理好的调用。
  final CtlCall Function(CtlCall call)? _prepare;

  /// app 未初始化完成时是否直接回 409（绝大多数路由都要 AppModel）。
  final bool requiresReady;

  /// 由 [OpSpec.bind] 派生的路由指回它的操作（组目录时直接取，不按字符串配对）；
  /// 旧路径手写的路由为 null。
  final FushiOp? op;

  /// 这条路由的操作声明；没进操作目录的为 null。旧路径的由描述在组目录时接上。
  OpSpec? get decl => op?.decl ?? _decl;
  OpSpec? _decl;

  /// 旧路径的描述挂上来（与可用性、AI 声明同一次、同一种接法）。
  void bindDecl(OpSpec decl) {
    if (this.decl != null) {
      throw StateError('$method $pattern 已经是操作 ${this.decl!.id}');
    }
    _decl = decl;
  }

  /// 这条路由此刻能不能用（模块开关 / 合规 / 平台 / 前置条件），不看调用参数——列
  /// 「当前可用的操作」时也用它。null = 恒可用。只声明一次：要么建路由时给，要么由
  /// 挂在它上面的 [FushiOp] 在构造时接上（[bindAvailability]）；[invoke] 在调处理器之前
  /// 求值，处理器里不再各写各的。
  OpAvailability Function()? get availability => _availability;
  OpAvailability Function()? _availability;

  /// **只列清单**的门：「当前可用的操作」清单与进程内调用器（[CtlFace.invoker]）按它判，
  /// HTTP 直连面（[CtlFace.direct]）**不求值**——那一面由这条路由按调用的门
  /// （[availabilityFor]）或宿主自己的会话协议给按参数区分的既有回包。
  ///
  /// 与 [availability] 是两类门而不是同一类门的两种结果：直连面上连调都不调它（它可能
  /// 要碰运行时、装原生库），所以按调用的门的先后（「先只读、再看运行时」）不会被它打乱。
  OpAvailability Function()? get listingAvailability => _listingAvailability;
  OpAvailability Function()? _listingAvailability;

  /// 不看参数的门合起来此刻的结论：先 [availability] 再 [listingAvailability]，回第一道
  /// 没过的。清单与进程内调用器用它；HTTP 直连面只求值 [availability]。
  OpAvailability listedAvailability() {
    final OpAvailability? now = _availability?.call();
    if (now != null && !now.isAvailable) return now;
    return _listingAvailability?.call() ?? const OpAvailability.available();
  }

  /// 要看这次调用的参数才能判的可用性（按库种类决定归哪个模块）。同样只声明一次，
  /// 在 [availability] 之后、处理器之前求值。
  CtlCallAvailability? get availabilityFor => _availabilityFor;
  CtlCallAvailability? _availabilityFor;

  /// 这条路由的 AI 声明；null = 声明里不用 AI。
  OpAiGate? get aiGate => _aiGate;
  OpAiGate? _aiGate;
  OpAiRouteHost? _aiHost;

  /// 把操作的 AI 声明接到路由上（与可用性同一种接法：一条路由一份）。
  void bindAiUses(OpAiGate gate) {
    if (isRaw) throw StateError('$method $pattern 是原始路由，不能声明 AI 用途');
    if (_aiGate != null) throw StateError('$method $pattern 已经声明过 AI 用途');
    _aiGate = gate;
  }

  /// 接上选择的解析与保存。没接时外部 AI 的调用一律按「没决定」处理，不会漏放。
  void bindAiRouteHost(OpAiRouteHost host) => _aiHost = host;

  /// 只核对 [call] 的 AI 选择、不保存也不执行：没决定 / 主要工作交给外部 AI 时抛与
  /// 执行时同一条 [CtlFailure]。MCP 在弹确认之前用它，不为一个注定不执行的调用打扰用户。
  Future<void> checkAiRoute(CtlCall call) async {
    final OpAiGate? gate = _aiGate;
    if (gate == null || !call.origin.isExternalAi) return;
    await gate.resolve(
      call,
      origin: call.origin,
      host: _aiHost,
      remember: false,
    );
  }

  /// 接上的异常翻译，按接上的顺序问。
  final List<CtlFailureTranslator> _translators = <CtlFailureTranslator>[];

  /// 把操作的可用性接到路由上。一条路由的可用性只有一份声明：重复接（一条路由挂了
  /// 两个操作，或建路由时已经给过）是编程错误。
  void bindAvailability(
    OpAvailability Function()? availability, {
    OpAvailability Function()? listing,
    CtlCallAvailability? forCall,
  }) {
    if (isRaw) throw StateError('$method $pattern 是原始路由，没有可用性门');
    if (_availability != null ||
        _listingAvailability != null ||
        _availabilityFor != null) {
      throw StateError('$method $pattern 已经声明过可用性（重复声明，或一条路由挂了两个操作？）');
    }
    _availability = availability;
    _listingAvailability = listing;
    _availabilityFor = forCall;
  }

  /// 接上一层异常翻译。各层各接各的：子系统建路由表时接自己的（复习库的关库映射），
  /// 宿主装配时再接自己的（存储层的只读拒绝）；同一个翻译重复接不算错、只算一次。
  /// 翻译时按接上的顺序问，第一个给出 [CtlFailure] 的为准。
  void bindFailureTranslator(CtlFailureTranslator translate) {
    if (_translators.any((CtlFailureTranslator t) => identical(t, translate))) {
      return;
    }
    _translators.add(translate);
  }

  /// 这条路由是否接了 [translate]（装配守卫按它查某一层翻译有没有漏接）。
  bool translatesWith(CtlFailureTranslator translate) =>
      _translators.any((CtlFailureTranslator t) => identical(t, translate));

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
    CtlHandlerScope? aroundHandler,
  }) async {
    try {
      _enter(ready, face);
      // `return await`：async 函数里 `return future` 的错误不归这个 try 管。
      return await _run(await call(), face, aroundHandler: aroundHandler);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(_translated(error), stack);
    }
  }

  /// 整理调用、判可用性、调处理器。同步段里可能抛（参数错误、被拒绝）。
  ///
  /// 按调用判的可用性两个面同一种拒绝（[OpAvailability.toDirectFailure]）：它顶替的
  /// 是处理器体内的判断，那些判断对谁都回同一条。
  Future<Object?> _run(
    CtlCall raw,
    CtlFace face, {
    CtlHandlerScope? aroundHandler,
  }) {
    final CtlRouteHandler? handler = _handler;
    if (handler == null) {
      throw StateError('$method $pattern 是原始路由，没有 JSON 处理器');
    }
    final CtlCall prepared = _prepare?.call(raw) ?? raw;
    if (!identical(prepared.undoReceipt, raw.undoReceipt)) {
      throw StateError('$method $pattern 的 prepare 丢了这次调用的撤销回执');
    }
    // 直连面只求值 [availability]；[listingAvailability] 在这一面上不调（见它的文档）。
    if (face == CtlFace.direct) {
      final OpAvailability? now = _availability?.call();
      if (now != null && !now.isAvailable) throw now.toDirectFailure();
    }
    Future<Object?> body() => aroundHandler == null
        ? _handle(handler, prepared)
        : aroundHandler(() => _handle(handler, prepared));

    Future<Object?> invokeHandler() {
      final AiCallContext? outer = AiCallContext.current;
      final bool nested =
          prepared.origin == CtlCallOrigin.app &&
          (outer?.origin.isExternalAi ?? false);
      final CtlCallOrigin origin = nested ? outer!.origin : prepared.origin;
      if (!origin.isExternalAi) {
        return AiCallContext(origin: origin).run(body);
      }
      return () async {
        final OpAiGate? gate = _aiGate;
        final Map<String, AiRoute> inherited = nested
            ? outer!.routes
            : const <String, AiRoute>{};
        final String? id = decl?.id ?? gate?.op;
        // 没声明 AI 的调用也带上来源：处理器漏了声明却去发请求时，发送处拦得住。
        final Map<String, AiRoute> routes = gate == null
            ? inherited
            : await gate.resolve(
                prepared,
                origin: origin,
                host: _aiHost,
                inherited: inherited,
              );
        final AiCallContext context = nested
            ? AiCallContext.nested(
                outer!,
                op: id,
                routes: routes,
                host: _aiHost,
              )
            : AiCallContext(
                origin: origin,
                op: id,
                routes: routes,
                host: _aiHost,
              );
        final bool writes = decl?.risk != OpRisk.read;
        final Object? result = await context.runGuarded(
          body,
          writes: writes,
          sensitiveResult: decl?.sensitiveResult ?? false,
        );
        if (id != null &&
            writes &&
            !(result is CtlReply && result.status >= 400)) {
          final Object? data = result is CtlReply ? result.body : result;
          await aiPendingAnswered(
            AiWriteBack(
              op: id,
              args: <String, Object?>{
                ...prepared.query,
                ...prepared.body,
                ...prepared.params,
              },
              result: data is Map
                  ? data.cast<String, Object?>()
                  : const <String, Object?>{},
            ),
            onSettleError: _aiHost?.settleFailed,
          );
        }
        // 组合操作的内层并在最外层的结果里给，一次调用只给一份。
        return nested ? result : withAiPending(result, context.pending);
      }();
    }

    final FutureOr<OpAvailability>? forCall = _availabilityFor?.call(prepared);
    // 要查库才能判的门（按条目所在的库种类定模块）是异步的；其余的同步判完，处理器
    // 仍在同一个同步段里开始跑。
    if (forCall is Future<OpAvailability>) {
      return forCall.then<Object?>((OpAvailability result) {
        if (!result.isAvailable) throw result.toDirectFailure();
        return invokeHandler();
      });
    }
    if (forCall != null && !forCall.isAvailable) {
      throw forCall.toDirectFailure();
    }
    return invokeHandler();
  }

  /// 在带 [call] 的 zone 里调处理器（[CtlCall.current]）。`runZoned` 同步进入，处理器仍在
  /// 同一个同步段里开始跑。
  static Future<Object?> _handle(CtlRouteHandler handler, CtlCall call) =>
      runZoned<Future<Object?>>(
        () => handler(call),
        zoneValues: <Object, Object?>{CtlCall._zoneKey: call},
      );

  Future<Object?> _translating(Future<Object?> result) => _translators.isEmpty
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
      final OpAvailability now = listedAvailability();
      if (!now.isAvailable) throw now.toInvokerFailure();
    }
    if (requiresReady && !ready) throw const CtlNotReady();
  }

  Object _translated(Object error) {
    if (error is CtlFailure) return error;
    for (final CtlFailureTranslator translate in _translators) {
      final CtlFailure? failure = translate(error);
      if (failure != null) return failure;
    }
    return error;
  }

  bool acceptsMethod(String requestMethod) =>
      method == anyMethod || method == requestMethod;

  final List<String> _segments;

  /// `*name` 收尾的原始路由：`*` 之前的字面前缀与参数名。
  final String? _tailPrefix;
  final String? _tailName;

  /// [CtlPathStyle.span] / [CtlPathStyle.spanRaw] 的模式拆成的三段。
  final ({String prefix, String? name, String suffix})? _span;

  /// 路径匹配则返回路径参数，否则 null。怎么对由 [paths] 定（[CtlPathStyle]）。
  ///
  /// [CtlPathStyle.segments] 下 `:name` 段的坏百分号转义会抛（[ArgumentError] /
  /// [FormatException]）：那是一条对上了字面前缀的请求，不是「没有这条路由」。
  Map<String, String>? match(String path) {
    final String? tailPrefix = _tailPrefix;
    if (tailPrefix != null) {
      if (!path.startsWith(tailPrefix)) return null;
      return <String, String>{_tailName!: path.substring(tailPrefix.length)};
    }
    final ({String prefix, String? name, String suffix})? span = _span;
    if (span != null) {
      final String? name = span.name;
      if (name == null) {
        return path == pattern ? const <String, String>{} : null;
      }
      if (!path.startsWith(span.prefix) || !path.endsWith(span.suffix)) {
        return null;
      }
      return _SpanParams(
        name,
        path,
        span.prefix.length,
        span.suffix.length,
        decode: paths == CtlPathStyle.span,
      );
    }
    final List<String> parts = _split(path);
    if (parts.length != _segments.length) return null;
    final Map<String, String> params = <String, String>{};
    for (int i = 0; i < parts.length; i++) {
      final String seg = _segments[i];
      if (seg.startsWith(':')) {
        params[seg.substring(1)] = Uri.decodeComponent(parts[i]);
      } else if (seg != parts[i]) {
        return null;
      }
    }
    return params;
  }

  static List<String> _split(String path) =>
      path.split('/').where((String s) => s.isNotEmpty).toList(growable: false);

  static ({String prefix, String? name, String suffix})? _spanOf(
    String pattern,
    CtlPathStyle paths,
  ) {
    if (paths == CtlPathStyle.segments) return null;
    final int at = pattern.indexOf('/:');
    if (at < 0) return (prefix: pattern, name: null, suffix: '');
    final int end = pattern.indexOf('/', at + 1);
    final String suffix = end < 0 ? '' : pattern.substring(end);
    if (suffix.contains('/:')) {
      throw ArgumentError('$pattern：按字面匹配的模式至多一个 `:段`');
    }
    return (
      prefix: pattern.substring(0, at + 1),
      name: pattern.substring(at + 2, end < 0 ? pattern.length : end),
      suffix: suffix,
    );
  }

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

/// [CtlPathStyle.span] 的路径参数：只有一个键，值在**读取时**才从路径里切出来、解码。
///
/// 切与解码放到读的那一刻，是因为它们会抛（前后字面重叠时切不出来、坏的百分号
/// 转义），而「先报哪个错」是线上契约：处理器先查服务在不在、再取 id，就得是服务
/// 不在的那条先回。
final class _SpanParams extends MapBase<String, String> {
  _SpanParams(
    this._name,
    this._path,
    this._prefixLength,
    this._suffixLength, {
    required bool decode,
  }) : _decode = decode;

  final String _name;
  final String _path;
  final int _prefixLength;
  final int _suffixLength;
  final bool _decode;
  String? _value;

  @override
  String? operator [](Object? key) {
    if (key != _name) return null;
    final String? cached = _value;
    if (cached != null) return cached;
    final String raw = _path.substring(
      _prefixLength,
      _path.length - _suffixLength,
    );
    return _value = _decode ? Uri.decodeComponent(raw) : raw;
  }

  @override
  Iterable<String> get keys => <String>[_name];

  @override
  void operator []=(String key, String value) =>
      throw UnsupportedError('路径参数只读');

  @override
  void clear() => throw UnsupportedError('路径参数只读');

  @override
  String? remove(Object? key) => throw UnsupportedError('路径参数只读');
}

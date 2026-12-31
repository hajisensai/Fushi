/// 互联 host 的声明式端点表（设计 docs/specs/2026-11-23-interconnect-music-library-design.md §3.5，拍板
/// design-imusic-q0 选 a；架构重构 A1，docs/specs/2026-11-28-architecture-redesign.md）。
///
/// 以前给互联加一类功能要同时改三张手写表：服务器 `_handleRequest` 里的路径分支、`/api/capabilities` 里
/// 手拼的一行、免 Basic 的 `_kPublicRoutes`——漏一处就是 404 / 能力位撒谎 / 401。现在**一个功能 = 一个
/// [InterconnectHostModule]**：它声明自己的端点（[InterconnectRoute]：方法集、路径模式、准入条件
/// [InterconnectGate]、handler）与能力位（[InterconnectCapability]）。[FushiSyncServer] 只把请求交给
/// [InterconnectModuleTable.serve]：表找到路由、**由表执行这条路由声明的门**（架构重构 A2）、把校验后的
/// 调用方凭证交给 handler；能力文档按表拼。「这台 host 装没装这个功能、要不要 TLS」只写一遍
/// （[InterconnectFeature]）：路由的门与能力位都引用它，handler 从表手里收到已取好的功能对象。
/// 表里没有的路径才落进 WebDAV 文件树（最后的兜底，不在表里、不参与冲突检测）。
library;

import 'dart:async';

import 'package:fushi_engine/sync/interconnect_credential_scope.dart';
import 'package:fushi_engine/sync/interconnect_denial.dart';
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:shelf/shelf.dart' as shelf;

export 'package:fushi_engine/sync/interconnect_credential_scope.dart';
export 'package:fushi_engine/sync/interconnect_denial.dart';

/// 一个互联 host 功能。
///
/// 「此刻不提供」由能力值回 null 表达（能力位里不出现这个键），路由照样归本模块：功能没装时由表回
/// 404 `not_available`（路由声明的 [InterconnectFeature] 取不到功能对象）——它的路径仍被占住，不会掉进
/// WebDAV 文件树。handler 不判「装没装」：它收到的功能对象恒非空。
///
/// [routes] 与 [capabilities] 在 [InterconnectModuleTable] 构造时各读一次并校验；之后不再重读。
abstract class InterconnectHostModule {
  /// 模块名（只用于冲突报错与诊断，不上线）。
  String get name;

  /// 本模块的端点，按声明顺序匹配：同一模块里可以先写窄的（如免 Basic 的取流子路径）再写宽的子树。
  /// 不同模块的路径模式不得相交；同一模块里，一条路由声明的每个方法都必须到得了——被前面的路由整条盖住
  /// （宽的写在了窄的前面）即报错。两样都在 [InterconnectModuleTable] 构造时查。
  List<InterconnectRoute<Object?>> get routes;

  /// 本模块写进 `/api/capabilities` 的能力位，按声明顺序。
  List<InterconnectCapability> get capabilities =>
      const <InterconnectCapability>[];

  /// 本模块经 [LibraryMediaStreams] 签发的流种类，以及「请求 → 字节来源」的解析器。服务器启动时逐个注册；
  /// 没有流的模块为空。
  Map<LibraryMediaStreamKind, LibraryMediaResolver> get streamResolvers =>
      const <LibraryMediaStreamKind, LibraryMediaResolver>{};

  /// host 停机时调用（中止在跑的任务等）。默认什么也不做。
  Future<void> dispose() async {}
}

/// 端点 handler：请求已过路由的 [InterconnectGate]，[caller] 是门产出的调用方凭证（类型由门决定）。
/// handler 不自己判「谁能进」：交给它的请求已摘掉 `Authorization` 头（[InterconnectRequest.raw]），
/// 「是谁」只有 [caller] 一条取法，拒绝回包只有表造得出来。要更严的门就换一种门。
typedef InterconnectHandler<C> =
    Future<shelf.Response> Function(InterconnectRequest request, C caller);

/// 声明了 [InterconnectFeature] 的端点的 handler：多收一个表取好的功能对象 [host]（恒非空）。
typedef InterconnectFeatureHandler<C, H extends Object> =
    Future<shelf.Response> Function(
      InterconnectRequest request,
      C caller,
      H host,
    );

/// 一个可能没装的功能：**「这台 host 接没接它、要不要 TLS」只在这里写一遍**。路由的门
/// （[InterconnectGate.on]）、能力位（[InterconnectCapability.feature]）、同一功能的几条路由（含免 Basic
/// 的取流票路由）都引用同一个对象——改一处，全部跟着变。
///
/// [resolve] 回功能对象（服务 / provider / host 实现）；null = 没装，由表回 404 `not_available`。判门时
/// 只取一次，取到的对象直接交给 handler：handler 里没有「再判一次装没装」的位置。
final class InterconnectFeature<H extends Object> {
  const InterconnectFeature(
    this.name,
    this.resolve, {
    this.tlsRequired = false,
  });

  /// 功能名（只用于诊断与门的声明快照，不上线）。
  final String name;

  final H? Function() resolve;

  /// 只在 HTTPS 会话上提供。
  final bool tlsRequired;

  /// 已装配（不看 TLS）。
  bool get isAvailable => resolve() != null;

  /// 此刻真能用：已装配，且要 TLS 的话 host 正开着 TLS。
  bool offered({required bool tlsEnabled}) =>
      isAvailable && (!tlsRequired || tlsEnabled);

  /// 「这个功能没装」的回包（与表判门回的 404 `not_available` 是同一个）。**只给子资源级的可选能力用**：
  /// 它挂在 handler 自己做二级分发的子路径上（`/api/library/videos/<id>/…`），路由层声明不了。handler
  /// [resolve] 取不到时回它——「装没装」仍只有这一个声明、回包仍只有表这一种。整条路由就属于某个功能的，
  /// 一律用 [InterconnectGate.on] 声明在路由上，不走这里。
  shelf.Response get notInstalled {
    assert(!tlsRequired, '要 TLS 的功能必须声明在路由上（判门顺序在表里）：$name');
    return _denialResponse(InterconnectDenial.notAvailable);
  }

  @override
  String toString() => tlsRequired ? '$name+tls' : name;
}

/// handler 里才知道的条件（请求体里的字段）要求调用方是已配对设备、而门的凭证不够时抛它
/// （[InterconnectCaller.requirePairedPeer]）：表接住，回与路由判门同一种 403 `paired_peer_required`。
/// 路径 / 方法就能定的要求不走这里——那是路由的门（[InterconnectGate.pairedPeer]）。
final class InterconnectPairedPeerRequired implements Exception {
  const InterconnectPairedPeerRequired();

  @override
  String toString() => 'InterconnectPairedPeerRequired';
}

/// 一条端点：方法集 × 路径模式 × 门 × handler。[C] 是门产出的调用方凭证类型。
final class InterconnectRoute<C> {
  InterconnectRoute(
    this.path, {
    Set<String>? methods,
    required this.gate,
    required this.handler,
  }) : methods = methods == null ? null : Set<String>.unmodifiable(methods) {
    final Set<String>? m = this.methods;
    if (m != null) {
      if (m.isEmpty) {
        throw ArgumentError('互联路由的方法集不能为空（不限方法用 null）：$path');
      }
      for (final String verb in m) {
        if (verb != verb.toUpperCase()) {
          throw ArgumentError('互联路由的方法须大写：$verb（$path）');
        }
      }
    }
  }

  final InterconnectPath path;

  /// 受理的方法（大写）；null = 不限（`OPTIONS` 除外），handler 自己分方法。路径命中、方法不在集里时：
  /// 不带凭据照常要 Basic，带了凭据回 405。`OPTIONS` 只有显式写进方法集才受理：预检不带凭据，不该进
  /// 任何没有为它写过分支的 handler。
  final Set<String>? methods;

  final InterconnectGate<C> gate;
  final InterconnectHandler<C> handler;

  /// 声明了功能的端点：门按固定顺序多判「功能在不在 / 要不要 TLS」，handler 多收表取好的功能对象。
  static InterconnectRoute<InterconnectAccess<C, H>> on<C, H extends Object>(
    InterconnectPath path, {
    Set<String>? methods,
    required InterconnectFeature<H> feature,
    required InterconnectGate<C> gate,
    required InterconnectFeatureHandler<C, H> handler,
  }) => InterconnectRoute<InterconnectAccess<C, H>>(
    path,
    methods: methods,
    gate: gate.on(feature),
    handler: (InterconnectRequest r, InterconnectAccess<C, H> access) =>
        handler(r, access.caller, access.host),
  );

  /// [path] 上「前面的路由没受理的方法」：带了凭据回 405。写在同一路径的具名方法路由之后、更宽的子树
  /// 路由之前，免得别的方法落进子树 handler。
  static InterconnectRoute<InterconnectCaller> otherMethods(
    InterconnectPath path,
  ) => InterconnectRoute<InterconnectCaller>(
    path,
    gate: InterconnectGate.credential(),
    handler: (InterconnectRequest r, InterconnectCaller _) async =>
        _denialResponse(InterconnectDenial.methodNotAllowed),
  );

  bool accepts(String upperMethod) =>
      methods?.contains(upperMethod) ?? upperMethod != 'OPTIONS';

  /// 过门，过了才进 handler；没过回统一格式的拒绝。在这里（而不是表里）调 handler：只有本类知道 [C]。
  Future<shelf.Response> serve(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  ) async {
    switch (await gate.admit(request, authority)) {
      case InterconnectAdmitted<C>(:final C caller):
        try {
          return await handler(request._withoutCredentials(), caller);
        } on InterconnectPairedPeerRequired {
          return _denialResponse(InterconnectDenial.pairedPeerRequired);
        }
      case final InterconnectRefused<C> refused:
        return refused.response;
    }
  }
}

/// 路由的路径模式。路径一律是规范化路径（带前导 `/`、已解码）。
sealed class InterconnectPath {
  const InterconnectPath();

  /// 只匹配 [path] 本身。
  const factory InterconnectPath.exact(String path) = InterconnectExactPath;

  /// [prefix] 本身及其下（`prefix/…`）。[prefix] 不以 `/` 结尾。
  const factory InterconnectPath.subtree(String prefix) =
      InterconnectSubtreePath;

  /// 以 [prefix] 开头的路径（[prefix] 以 `/` 结尾，所以 `prefix` 去掉尾 `/` 的那条路径**不**归它——
  /// 它照旧落进 WebDAV 树）。
  const factory InterconnectPath.under(String prefix) = InterconnectUnderPath;

  /// [within] 子树里满足 [test] 的路径（如「视频 id 后跟 `/stream`」）。冲突检测按整棵 [within] 子树算。
  const factory InterconnectPath.where(
    String within,
    bool Function(String path) test,
  ) = InterconnectWherePath;

  bool matches(String path);

  /// 本模式可能匹配的路径都落在这棵子树里（冲突检测用）；只匹配单条路径的模式为 null。
  String? get region;

  /// [other] 能匹配的路径本模式是否**全部**匹配（模块内遮蔽检测用）。只在能证明时回 true：
  /// [InterconnectPath.where] 的谓词不透明，除「同一棵子树、同一个谓词」外一律当作盖不住别人。
  bool covers(InterconnectPath other);

  void _validate();
}

final class InterconnectExactPath extends InterconnectPath {
  const InterconnectExactPath(this.path);

  final String path;

  @override
  bool matches(String candidate) => candidate == path;

  @override
  String? get region => null;

  @override
  bool covers(InterconnectPath other) =>
      other is InterconnectExactPath && other.path == path;

  @override
  void _validate() {
    if (!path.startsWith('/') || (path.length > 1 && path.endsWith('/'))) {
      throw ArgumentError('互联路由路径须以 / 开头、不以 / 结尾：$path');
    }
  }

  @override
  String toString() => path;
}

final class InterconnectSubtreePath extends InterconnectPath {
  const InterconnectSubtreePath(this.prefix);

  final String prefix;

  @override
  bool matches(String candidate) => interconnectPathUnder(candidate, prefix);

  @override
  String get region => prefix;

  @override
  bool covers(InterconnectPath other) => switch (other) {
    InterconnectExactPath(:final String path) => matches(path),
    InterconnectSubtreePath(prefix: final String theirs) => matches(theirs),
    // under 匹配「以 `theirs`（带尾 `/`）开头」的一切，含 `theirs` 本身。
    InterconnectUnderPath(prefix: final String theirs) => theirs.startsWith(
      '$prefix/',
    ),
    InterconnectWherePath(:final String within) => matches(within),
  };

  @override
  void _validate() {
    if (!prefix.startsWith('/') || prefix.endsWith('/')) {
      throw ArgumentError('互联路由前缀须以 / 开头、不以 / 结尾：$prefix');
    }
  }

  @override
  String toString() => '$prefix/**';
}

final class InterconnectUnderPath extends InterconnectPath {
  const InterconnectUnderPath(this.prefix);

  final String prefix;

  @override
  bool matches(String candidate) => candidate.startsWith(prefix);

  @override
  String get region => prefix.substring(0, prefix.length - 1);

  @override
  bool covers(InterconnectPath other) => switch (other) {
    InterconnectExactPath(:final String path) => matches(path),
    // 子树 / where 的根自己也是它们能匹配的路径，所以根就得在本前缀之下。
    InterconnectSubtreePath(prefix: final String theirs) => matches(theirs),
    InterconnectUnderPath(prefix: final String theirs) => matches(theirs),
    InterconnectWherePath(:final String within) => matches(within),
  };

  @override
  void _validate() {
    if (!prefix.startsWith('/') || !prefix.endsWith('/') || prefix == '/') {
      throw ArgumentError('互联路由的 under 前缀须以 / 开头并以 / 结尾：$prefix');
    }
  }

  @override
  String toString() => '$prefix*';
}

final class InterconnectWherePath extends InterconnectPath {
  const InterconnectWherePath(this.within, this.test);

  final String within;
  final bool Function(String path) test;

  @override
  bool matches(String candidate) =>
      interconnectPathUnder(candidate, within) && test(candidate);

  @override
  String get region => within;

  @override
  bool covers(InterconnectPath other) => switch (other) {
    InterconnectExactPath(:final String path) => matches(path),
    InterconnectWherePath(within: final String theirs, test: final theirTest) =>
      identical(theirTest, test) && interconnectPathUnder(theirs, within),
    InterconnectSubtreePath() || InterconnectUnderPath() => false,
  };

  @override
  void _validate() {
    if (!within.startsWith('/') || within.endsWith('/')) {
      throw ArgumentError('互联路由的 where 子树须以 / 开头、不以 / 结尾：$within');
    }
  }

  @override
  String toString() => '$within/**?';
}

/// 两个模式会不会匹配到同一条路径（跨模块冲突检测；保守：子树相交即算）。
bool _pathsOverlap(InterconnectPath a, InterconnectPath b) {
  if (a is InterconnectExactPath) return b.matches(a.path);
  if (b is InterconnectExactPath) return a.matches(b.path);
  final String ra = a.region!;
  final String rb = b.region!;
  return interconnectPathUnder(ra, rb) || interconnectPathUnder(rb, ra);
}

/// 路由的准入条件（门）。**判门只在这里做，顺序固定**，不随功能而变：
///
/// 1. **认人**——Basic 凭据（无效 → 401 `unauthorized`），或免 Basic 的面上 URL 里的票据（无效 → 403
///    `invalid_ticket`），或显式声明的匿名面（配对引导 / 可达性探测）。没认出人的请求问不出任何功能状态。
///    带作用域的凭据（签给浏览器扩展的）在这一步同时核对路径在不在作用域里（不在 → 403
///    `credential_scope`）：由 [_authenticate] 一处判，默认拒绝，路由不声明也绕不开。
/// 2. **功能在不在**（[InterconnectFeature.resolve]）→ 404 `not_available`。
/// 3. **要不要 TLS**（[InterconnectFeature.tlsRequired]）→ 403 `https_required`。
/// 4. **是不是已配对设备**（[InterconnectGate.pairedPeer] / [InterconnectGate.ownerDevice]）→ 403
///    `paired_peer_required`。
/// 5. **是不是「我的设备」**（[InterconnectGate.ownerDevice]）→ 403 `not_owner_device`。
///
/// 第 2、3 步只对声明了功能的路由生效（[on]）；门自己不带「装没装 / 要不要 TLS」的参数，写不出第二份。
/// 过门产出类型化的调用方凭证 [C]，handler 只收它（[InterconnectHandler]）。拒绝一律是
/// [InterconnectDenial.body] 那一种 JSON，只有本文件造得出来。用户开关（「允许已配对设备……」）是功能
/// 自己的业务状态，在门之后由 handler 判、回功能自己的 `{"error": code}`。
///
/// 免 Basic 的面只能经 [InterconnectGate.ticket] / [InterconnectGate.queryTicketOrCredential]（必须给
/// 校验器，由表在 handler 之前执行）或两个具名的匿名门开出来：写不出「免 Basic 而没有校验器」的路由。
abstract final class InterconnectGate<C> {
  const InterconnectGate._();

  /// 任一有效 Basic 凭据（host 共享 token / 已配对设备 / legacy 行；浏览器扩展的凭据只在它的作用域内）。
  static InterconnectGate<InterconnectCaller> credential() =>
      const _CredentialGate();

  /// 只收已配对设备自己的专属凭据（共享 token / legacy 行不行）。
  static InterconnectGate<InterconnectPairedCaller> pairedPeer() =>
      const _PairedPeerGate();

  /// 只收 host 主人标记过「我的设备」的已配对设备。[isOwner] 只在功能已装配、TLS 条件满足后才被调用。
  static InterconnectGate<InterconnectOwnerCaller> ownerDevice({
    required Future<bool> Function(String peerToken) isOwner,
  }) => _OwnerDeviceGate(isOwner);

  /// 播放器 / libmpv / 网页拿裸 URL 取的面：门是 URL 里的短时票据。[validate] 校验票据（含「签发它的
  /// 凭据仍有效」），回票上绑定的授权内容；回 null 即拒绝。[name] 写明是哪种票（诊断用）。
  static InterconnectGate<InterconnectTicket<T>> ticket<T extends Object>(
    String name,
    FutureOr<T?> Function(InterconnectRequest request) validate,
  ) => _TicketGate<T>(name, validate);

  /// query 里带有效凭据（[validate] 为真）就免 Basic，否则照常要 Basic。凭证为 null = 经 query 凭据进来。
  static InterconnectGate<InterconnectCaller?> queryTicketOrCredential(
    Future<bool> Function(shelf.Request request) validate,
  ) => _QueryTicketGate(validate);

  /// 配对引导：client 还没有凭据，这正是它在取的东西。门是 handler 里的配对窗口 / PIN proof + host 人工
  /// 确认——那是配对协议本身，不是路由层的门。
  static const InterconnectGate<InterconnectAnonymous> pairingBootstrap =
      _AnonymousGate('pairingBootstrap');

  /// 无凭据的只读可达性探测（配对前确认地址、取指纹做 TOFU）。handler 只许回公开信息。
  static const InterconnectGate<InterconnectAnonymous> reachabilityProbe =
      _AnonymousGate('reachabilityProbe');

  /// 本门所属的功能；null = 路由没有「没装」这一态。
  InterconnectFeature<Object>? get feature => null;

  /// 同一道门，外加「[feature] 在不在 / 要不要 TLS」两步（固定顺序的第 2、3 步）；过门的凭证多带表取好
  /// 的功能对象。
  InterconnectGate<InterconnectAccess<C, H>> on<H extends Object>(
    InterconnectFeature<H> feature,
  );

  /// 按固定顺序判门。
  Future<InterconnectAdmission<C>> admit(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  );

  /// 门的种类（诊断与守卫用，不上线）。
  String get kind;

  @override
  String toString() => kind;
}

/// 声明了功能的路由过门后的凭证：[caller] 是门认出的调用方，[host] 是表取好的功能对象。
final class InterconnectAccess<C, H extends Object> {
  const InterconnectAccess._(this.caller, this.host);

  final C caller;
  final H host;
}

/// **固定判门顺序的唯一实现**：认人 → 功能在不在 → TLS → 提升（已配对 / 我的设备）。[feature] 为 null 时
/// 没有第 2、3 步。
Future<InterconnectAdmission<R>>
_admitInOrder<I extends Object, C, H extends Object, R>(
  _OrderedGate<I, C> gate,
  InterconnectFeature<H>? feature,
  InterconnectRequest request,
  InterconnectGateAuthority authority,
  R Function(C caller, H? host) grant,
) async {
  final I identity;
  switch (await gate.identify(request, authority)) {
    case InterconnectAdmitted<I>(:final I caller):
      identity = caller;
    case InterconnectRefused<I>(:final InterconnectDenial denial):
      return InterconnectRefused<R>._(denial);
  }
  H? host;
  if (feature != null) {
    host = feature.resolve();
    if (host == null) {
      return InterconnectRefused<R>._(InterconnectDenial.notAvailable);
    }
    if (feature.tlsRequired && !authority.tlsEnabled) {
      return InterconnectRefused<R>._(InterconnectDenial.httpsRequired);
    }
  }
  return switch (await gate.elevate(identity)) {
    InterconnectAdmitted<C>(:final C caller) => InterconnectAdmitted<R>(
      grant(caller, host),
    ),
    InterconnectRefused<C>(:final InterconnectDenial denial) =>
      InterconnectRefused<R>._(denial),
  };
}

/// 一种认人方式：[I] 是第 1 步认出来的身份，第 4、5 步把它提升成 [C]。
abstract final class _OrderedGate<I extends Object, C>
    extends InterconnectGate<C> {
  const _OrderedGate() : super._();

  /// 第 1 步：认人，认不出（或凭据的作用域不含这条路径）即拒绝。Basic 凭据一律经 [_authenticate] 认。
  Future<InterconnectAdmission<I>> identify(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  );

  Future<InterconnectAdmission<C>> elevate(I identity);

  @override
  InterconnectGate<InterconnectAccess<C, H>> on<H extends Object>(
    InterconnectFeature<H> feature,
  ) => _FeatureGate<I, C, H>(this, feature);

  @override
  Future<InterconnectAdmission<C>> admit(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  ) => _admitInOrder<I, C, Object, C>(
    this,
    null,
    request,
    authority,
    (C caller, Object? _) => caller,
  );
}

/// [inner] 这道门 + [feature]。
final class _FeatureGate<I extends Object, C, H extends Object>
    extends InterconnectGate<InterconnectAccess<C, H>> {
  const _FeatureGate(this.inner, this.feature) : super._();

  final _OrderedGate<I, C> inner;

  @override
  final InterconnectFeature<H> feature;

  @override
  String get kind => inner.kind;

  @override
  InterconnectGate<InterconnectAccess<InterconnectAccess<C, H>, H2>>
  on<H2 extends Object>(InterconnectFeature<H2> feature) =>
      throw StateError('一条路由只属于一个功能：$this 已声明 ${this.feature.name}');

  @override
  Future<InterconnectAdmission<InterconnectAccess<C, H>>> admit(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  ) => _admitInOrder<I, C, H, InterconnectAccess<C, H>>(
    inner,
    feature,
    request,
    authority,
    (C caller, H? host) => InterconnectAccess<C, H>._(caller, host!),
  );

  @override
  String toString() => '$kind @$feature';
}

abstract final class _BasicGate<C> extends _OrderedGate<InterconnectCaller, C> {
  const _BasicGate();

  @override
  Future<InterconnectAdmission<InterconnectCaller>> identify(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  ) => _authenticate(request.raw, request.path, authority);
}

final class _CredentialGate extends _BasicGate<InterconnectCaller> {
  const _CredentialGate();

  @override
  String get kind => 'credential';

  @override
  Future<InterconnectAdmission<InterconnectCaller>> elevate(
    InterconnectCaller identity,
  ) async => InterconnectAdmitted<InterconnectCaller>(identity);
}

final class _PairedPeerGate extends _BasicGate<InterconnectPairedCaller> {
  const _PairedPeerGate();

  @override
  String get kind => 'pairedPeer';

  @override
  Future<InterconnectAdmission<InterconnectPairedCaller>> elevate(
    InterconnectCaller identity,
  ) async {
    final InterconnectPairedCaller? peer = await identity.asPairedPeer();
    return peer == null
        ? const InterconnectRefused<InterconnectPairedCaller>._(
            InterconnectDenial.pairedPeerRequired,
          )
        : InterconnectAdmitted<InterconnectPairedCaller>(peer);
  }
}

final class _OwnerDeviceGate extends _BasicGate<InterconnectOwnerCaller> {
  const _OwnerDeviceGate(this.isOwner);

  final Future<bool> Function(String peerToken) isOwner;

  @override
  String get kind => 'ownerDevice';

  @override
  Future<InterconnectAdmission<InterconnectOwnerCaller>> elevate(
    InterconnectCaller identity,
  ) async {
    final InterconnectPairedCaller? peer = await identity.asPairedPeer();
    if (peer == null) {
      return const InterconnectRefused<InterconnectOwnerCaller>._(
        InterconnectDenial.pairedPeerRequired,
      );
    }
    if (!await isOwner(peer.peerToken)) {
      return const InterconnectRefused<InterconnectOwnerCaller>._(
        InterconnectDenial.notOwnerDevice,
      );
    }
    return InterconnectAdmitted<InterconnectOwnerCaller>(
      InterconnectOwnerCaller._(peer),
    );
  }
}

final class _TicketGate<T extends Object>
    extends _OrderedGate<InterconnectTicket<T>, InterconnectTicket<T>> {
  const _TicketGate(this.name, this.validate);

  final String name;
  final FutureOr<T?> Function(InterconnectRequest request) validate;

  @override
  String get kind => 'ticket($name)';

  @override
  Future<InterconnectAdmission<InterconnectTicket<T>>> identify(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  ) async {
    final T? grant = await validate(request);
    return grant == null
        ? InterconnectRefused<InterconnectTicket<T>>._(
            InterconnectDenial.invalidTicket,
          )
        : InterconnectAdmitted<InterconnectTicket<T>>(
            InterconnectTicket<T>._(grant),
          );
  }

  @override
  Future<InterconnectAdmission<InterconnectTicket<T>>> elevate(
    InterconnectTicket<T> identity,
  ) async => InterconnectAdmitted<InterconnectTicket<T>>(identity);
}

/// [_QueryTicketGate] 第 1 步的结果：经 query 凭据进来时 [caller] 为 null。
final class _QueryIdentity {
  const _QueryIdentity(this.caller);

  final InterconnectCaller? caller;
}

final class _QueryTicketGate
    extends _OrderedGate<_QueryIdentity, InterconnectCaller?> {
  const _QueryTicketGate(this.validate);

  final Future<bool> Function(shelf.Request request) validate;

  @override
  String get kind => 'queryTicketOrCredential';

  @override
  Future<InterconnectAdmission<_QueryIdentity>> identify(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  ) async {
    if (await validate(request.raw)) {
      return const InterconnectAdmitted<_QueryIdentity>(_QueryIdentity(null));
    }
    // 无效 / 缺省的 query 凭据落到 Basic。
    return switch (await _authenticate(request.raw, request.path, authority)) {
      InterconnectAdmitted<InterconnectCaller>(
        :final InterconnectCaller caller,
      ) =>
        InterconnectAdmitted<_QueryIdentity>(_QueryIdentity(caller)),
      InterconnectRefused<InterconnectCaller>(
        :final InterconnectDenial denial,
      ) =>
        InterconnectRefused<_QueryIdentity>._(denial),
    };
  }

  @override
  Future<InterconnectAdmission<InterconnectCaller?>> elevate(
    _QueryIdentity identity,
  ) async => InterconnectAdmitted<InterconnectCaller?>(identity.caller);
}

final class _AnonymousGate
    extends _OrderedGate<InterconnectAnonymous, InterconnectAnonymous> {
  const _AnonymousGate(this.kind);

  @override
  final String kind;

  @override
  Future<InterconnectAdmission<InterconnectAnonymous>> identify(
    InterconnectRequest request,
    InterconnectGateAuthority authority,
  ) async => const InterconnectAdmitted<InterconnectAnonymous>(
    InterconnectAnonymous._(),
  );

  @override
  Future<InterconnectAdmission<InterconnectAnonymous>> elevate(
    InterconnectAnonymous identity,
  ) async => InterconnectAdmitted<InterconnectAnonymous>(identity);
}

/// 判门的结果。
sealed class InterconnectAdmission<C> {
  const InterconnectAdmission();
}

/// 过门：[caller] 是这道门产出的凭证。
final class InterconnectAdmitted<C> extends InterconnectAdmission<C> {
  const InterconnectAdmitted(this.caller);

  final C caller;
}

/// 没过：[denial] 是按判门顺序最先不满足的那一条。只有门造得出来（构造函数私有）——handler 没有办法
/// 自己拼一条判门拒绝。
final class InterconnectRefused<C> extends InterconnectAdmission<C> {
  const InterconnectRefused._(this.denial);

  final InterconnectDenial denial;

  /// 这条拒绝的回包（全表唯一的一种格式）。
  shelf.Response get response => _denialResponse(denial);
}

/// **全表唯一问 host「这条请求的 Basic 凭据是谁」的地方**：有效且作用域含 [path] 才放行，否则 401
/// `unauthorized` / 403 `credential_scope`。每一条带凭据的路（各种门、405 分支、表外兜底）都经它，所以新增
/// 路由默认就不对带作用域的凭据开放。
Future<InterconnectAdmission<InterconnectCaller>> _authenticate(
  shelf.Request raw,
  String path,
  InterconnectGateAuthority authority,
) async {
  final InterconnectCaller? caller = await authority.authenticate(raw);
  if (caller == null) {
    return const InterconnectRefused<InterconnectCaller>._(
      InterconnectDenial.unauthorized,
    );
  }
  return caller.scope.covers(path)
      ? InterconnectAdmitted<InterconnectCaller>(caller)
      : const InterconnectRefused<InterconnectCaller>._(
          InterconnectDenial.credentialScope,
        );
}

/// 判门要问 host 的三件事。[FushiSyncServer] 实现；测试可给假的。
abstract interface class InterconnectGateAuthority {
  /// host 此刻是不是 HTTPS。
  bool get tlsEnabled;

  /// 校验请求的 Basic 凭据；有效回调用方，没有 / 无效回 null。只由 [_authenticate] 调：作用域在那里核对。
  Future<InterconnectCaller?> authenticate(shelf.Request request);

  /// 把原始请求包成交给门与 handler 的 [InterconnectRequest]。
  InterconnectRequest request(shelf.Request raw, String path);
}

/// 匿名面（配对引导 / 可达性探测）的凭证：什么也证明不了。
final class InterconnectAnonymous {
  const InterconnectAnonymous._();
}

/// 带着有效 Basic 凭据的调用方。凭证分两层，两层不是一回事：
///
/// 1. **这枚凭据认不认得出是哪一台设备**（[deviceToken]）：共享口令之外的每一枚 token 都认得出——已配对
///    设备的专属口令，以及没有稳定 deviceId 的配对拿到的 `legacy-` 行 token（每台设备各一枚、可单独
///    吊销）。记归属用（「这次写是不是提问的这台设备自己写的」「这次上传是哪台设备的」）。
/// 2. **够不够「已配对设备」信任级**（[asPairedPeer]）：只有带稳定 deviceId 配上的设备的专属口令够，
///    `legacy-` 行 token 与共享口令都不够。过敏感服务门用。
///
/// 第 2 层成立必有第 1 层；反过来不成立（`legacy-` 行：认得出是谁，但信任级只到共享口令）。
/// `/api/capabilities` 顶层键：发这次请求的凭据够「已配对设备」信任级（[InterconnectCaller.asPairedPeer]）
/// 时为 `true`，否则缺键。client 据此判「我用的是不是 host 派给我的专属口令」——这是 host 一侧的事实；
/// 本机只看自己存着的凭据分不出（手贴的共享口令、v1 老配对拿到的共享口令与专属口令同样存在地址行上）。
const String kCapabilitiesCallerPairedPeerKey = 'callerPairedPeer';

class InterconnectCaller {
  /// [sharedCredential]：凭据是 host 的共享口令（多台设备共用）。[scope]：它能到哪些端点。
  InterconnectCaller({
    required this.credentialFingerprint,
    required String password,
    required bool sharedCredential,
    required Future<String?> Function() pairedPeerIdentity,
    this.scope = InterconnectCredentialScope.full,
  }) : _password = password,
       _sharedCredential = sharedCredential,
       _pairedPeerIdentity = pairedPeerIdentity;

  InterconnectCaller._from(InterconnectCaller other)
    : credentialFingerprint = other.credentialFingerprint,
      scope = other.scope,
      _password = other._password,
      _sharedCredential = other._sharedCredential,
      _pairedPeerIdentity = other._pairedPeerIdentity,
      _pairedPeer = other._pairedPeer;

  /// 凭据的指纹（sha256 hex）。派生凭据（流票等）据此记签发者，凭据被吊销即连带作废（BUG-4393）。
  final String credentialFingerprint;

  /// 这枚凭据能到哪些端点。门已经按它放行过（[_authenticate]），handler 不必再看。
  final InterconnectCredentialScope scope;

  final String _password;
  final bool _sharedCredential;

  /// 凭据是某台已配对设备自己的专属口令时回那台设备的稳定身份（配对记录的 peerId），否则 null。
  final Future<String?> Function() _pairedPeerIdentity;
  Future<InterconnectPairedCaller?>? _pairedPeer;

  /// 第 1 层：这枚凭据所属设备的 token（配对表里的那一枚，据此比对是不是同一台 / 查设备名）。共享口令
  /// 多台设备共用、分不出是谁，为 null；其余每一枚 token（已配对设备的专属口令、`legacy-` 行 token）
  /// 都有。**不代表信任级**：要拒绝非配对设备用路由的门 [InterconnectGate.pairedPeer]，不拿它判。只在
  /// 内存里比对，不落盘、不进日志。
  String? get deviceToken => _sharedCredential ? null : _password;

  /// 第 2 层：凭据是某台已配对设备自己的专属口令（不是共享 token / legacy 行）时回它，否则 null。结果在
  /// 本请求内缓存。**不是门**：只给「够已配对设备信任级就多给一点」的可选能力用；要拒绝非配对设备就声明
  /// [InterconnectGate.pairedPeer]。只要「是哪台设备」（记归属）的用 [deviceToken]。
  Future<InterconnectPairedCaller?> asPairedPeer() =>
      _pairedPeer ??= _sharedCredential
      ? Future<InterconnectPairedCaller?>.value()
      : _pairedPeerIdentity().then(
          (String? peerId) =>
              peerId == null ? null : InterconnectPairedCaller._(this, peerId),
        );

  /// 请求体里的字段才决定要不要「已配对设备」的操作用：是就回它，不是就抛
  /// [InterconnectPairedPeerRequired]（表回 403 `paired_peer_required`）。路径 / 方法就能定的要求一律声明成
  /// 路由的门，不用它。
  Future<InterconnectPairedCaller> requirePairedPeer() async =>
      await asPairedPeer() ?? (throw const InterconnectPairedPeerRequired());
}

/// 已配对设备（凭据是它自己的专属口令）。
class InterconnectPairedCaller extends InterconnectCaller {
  InterconnectPairedCaller._(super.other, this.peerIdentity) : super._from();

  /// 这台设备的专属口令。
  String get peerToken => _password;

  /// 这台设备的稳定身份键：配对记录的 peerId（那台设备的同步设备 id）。重新配对同一台设备只轮换口令、
  /// 不换它，所以记归属（种子租约、遥控权、推流会话、调试收件箱）一律用它——**不要**用
  /// [credentialFingerprint]：那是口令的哈希，口令一轮换，按它记的归属就全部认不回来
  /// （BUG-5589：重新配对后旧种子租约对本机全 404）。
  final String peerIdentity;
}

/// host 主人标记过「我的设备」的已配对设备。
final class InterconnectOwnerCaller extends InterconnectPairedCaller {
  InterconnectOwnerCaller._(InterconnectPairedCaller peer)
    : super._(peer, peer.peerIdentity);
}

/// 票据凭证：[grant] 是校验器从票上取出的授权内容（只认它，不认 URL 里的别的东西）。
final class InterconnectTicket<T extends Object> {
  const InterconnectTicket._(this.grant);

  final T grant;
}

/// 401 的质询头。
const String kInterconnectBasicChallenge = 'Basic realm="Fushi Sync"';

/// 判门拒绝的回包：**全表唯一的一种格式**（[InterconnectDenial.body]）。本文件私有：handler 造不出来。
shelf.Response _denialResponse(InterconnectDenial denial) => shelf.Response(
  denial.httpStatus,
  body: denial.body,
  headers: <String, String>{
    ...kInterconnectDenialHeaders,
    if (denial == InterconnectDenial.unauthorized)
      'WWW-Authenticate': kInterconnectBasicChallenge,
  },
);

/// `/api/capabilities` 里的一项能力声明：**一次求值**，写进一个或多个键。值每次请求现算；null = 此刻不
/// 提供（键不出现）——与回 `false` 是两种不同的线上形态，按键原样保留。
///
/// 线上要求「同有同无」的几个键（新旧两代能力名、同一实现的几种形态）必须写成一项（[InterconnectCapability.keys]
/// / [InterconnectCapability.members]），不要各写一项各求一次值：那样两次求值之间状态一变，回包里就只剩其中
/// 一个。[InterconnectModuleTable.capabilities] 另外保证整份文档的求值在同一个同步段里发起。
final class InterconnectCapability {
  /// 顶层键。
  InterconnectCapability(String key, FutureOr<Object?> Function() value)
    : group = null,
      keys = List<String>.unmodifiable(<String>[key]),
      _evaluate = _ignoringTls(value);

  /// 同一次求值写进多个顶层键（按 [keys] 的顺序相邻出现）。
  InterconnectCapability.keys(
    Iterable<String> keys,
    FutureOr<Object?> Function() value,
  ) : group = null,
      keys = _nonEmptyKeys(keys),
      _evaluate = _ignoringTls(value);

  /// [group] 分组（如 `liveLibrary`）里的一个键。
  InterconnectCapability.member(
    InterconnectCapabilityGroup this.group,
    String key,
    FutureOr<Object?> Function() value,
  ) : keys = List<String>.unmodifiable(<String>[key]),
      _evaluate = _ignoringTls(value);

  /// 同一次求值写进 [group] 分组里的多个键（线上位置由分组的成员序决定）。
  InterconnectCapability.members(
    InterconnectCapabilityGroup this.group,
    Iterable<String> keys,
    FutureOr<Object?> Function() value,
  ) : keys = _nonEmptyKeys(keys),
      _evaluate = _ignoringTls(value);

  /// 从功能声明派生的能力位：值是 [InterconnectFeature.offered]（已装配，且功能要 TLS 的话 host 正开着
  /// TLS）——「明文下端点一律拒，就别声明」与端点真正判的门读的是同一个 [InterconnectFeature]，不各写
  /// 一遍。[keys] 同有同无（一次求值写进每一个）。
  ///
  /// [advertiseWithoutTls]：明文下也照常声明（只看装配）。只给「client 要据此告诉用户去开 HTTPS」的
  /// 功能用。[encode] 把布尔值换成线上形态（如「只回 true 或缺键」）。
  InterconnectCapability.feature(
    Iterable<String> keys,
    InterconnectFeature<Object> feature, {
    this.group,
    bool advertiseWithoutTls = false,
    Object? Function(bool offered)? encode,
  }) : keys = _nonEmptyKeys(keys),
       _evaluate = ((bool tlsEnabled) {
         final bool on = advertiseWithoutTls
             ? feature.isAvailable
             : feature.offered(tlsEnabled: tlsEnabled);
         return encode == null ? on : encode(on);
       });

  final InterconnectCapabilityGroup? group;

  /// 本项写进的键；同一次求值的结果原样写进每一个。
  final List<String> keys;
  final FutureOr<Object?> Function(bool tlsEnabled) _evaluate;

  static FutureOr<Object?> Function(bool tlsEnabled) _ignoringTls(
    FutureOr<Object?> Function() value,
  ) =>
      (bool _) => value();

  static List<String> _nonEmptyKeys(Iterable<String> keys) {
    final List<String> out = List<String>.unmodifiable(keys);
    if (out.isEmpty) throw ArgumentError('互联能力声明至少要有一个键');
    return out;
  }
}

/// 由多个模块共同填写的能力分组（顶层一个对象）。[members] 就是线上键序；分组里的每个键必须恰好由一个
/// 模块提供（[InterconnectModuleTable] 构造时校验），分组整体出现在第一个提供者的位置上。
final class InterconnectCapabilityGroup {
  const InterconnectCapabilityGroup(this.key, this.members);

  final String key;
  final List<String> members;
}

/// 表查找的结果。
sealed class InterconnectRouteLookup {
  const InterconnectRouteLookup();
}

/// 命中一条路由。
final class InterconnectRouteHit extends InterconnectRouteLookup {
  const InterconnectRouteHit(this.module, this.route);

  final InterconnectHostModule module;
  final InterconnectRoute<Object?> route;
}

/// 路径归某个模块，但没有一条路由受理这个方法：带了凭据回 405。
final class InterconnectRouteMethodNotAllowed extends InterconnectRouteLookup {
  const InterconnectRouteMethodNotAllowed(this.module);

  final InterconnectHostModule module;
}

/// 表里没有这条路径：落进 WebDAV 文件树。
final class InterconnectRouteMiss extends InterconnectRouteLookup {
  const InterconnectRouteMiss._();
}

const InterconnectRouteMiss _miss = InterconnectRouteMiss._();

/// 模块表：鉴权豁免、分发、能力位都是对它的循环。
class InterconnectModuleTable {
  InterconnectModuleTable(Iterable<InterconnectHostModule> modules)
    : modules = List<InterconnectHostModule>.unmodifiable(modules) {
    final List<(InterconnectPath, InterconnectHostModule)> seen =
        <(InterconnectPath, InterconnectHostModule)>[];
    final Set<String> topKeys = <String>{};
    final Map<InterconnectCapabilityGroup, Map<String, String>> groupOwners =
        <InterconnectCapabilityGroup, Map<String, String>>{};
    final Set<String> names = <String>{};
    for (final InterconnectHostModule m in this.modules) {
      if (!names.add(m.name)) throw ArgumentError('互联模块名重复：${m.name}');
      final List<InterconnectRoute<Object?>> routes =
          List<InterconnectRoute<Object?>>.unmodifiable(m.routes);
      for (final (int index, InterconnectRoute<Object?> r) in routes.indexed) {
        r.path._validate();
        for (final (InterconnectPath other, InterconnectHostModule owner)
            in seen) {
          if (!identical(owner, m) && _pathsOverlap(r.path, other)) {
            throw ArgumentError(
              '互联模块路由冲突：${r.path}（${m.name}）与 $other（${owner.name}）',
            );
          }
        }
        seen.add((r.path, m));
        _checkReachable(m, routes, index);
      }
      _routes.add((m, routes));
      final List<InterconnectCapability> caps =
          List<InterconnectCapability>.unmodifiable(m.capabilities);
      for (final InterconnectCapability c in caps) {
        final InterconnectCapabilityGroup? g = c.group;
        for (final String key in c.keys) {
          if (g == null) {
            if (!topKeys.add(key)) {
              throw ArgumentError('互联能力键重复：$key（${m.name}）');
            }
            continue;
          }
          if (!g.members.contains(key)) {
            throw ArgumentError('能力分组 ${g.key} 没有声明成员 $key（${m.name}）');
          }
          final Map<String, String> owners = groupOwners.putIfAbsent(
            g,
            () => <String, String>{},
          );
          final String? previous = owners[key];
          if (previous != null) {
            throw ArgumentError(
              '能力分组 ${g.key}.$key 重复提供：$previous 与 ${m.name}',
            );
          }
          owners[key] = m.name;
        }
      }
      _capabilities.addAll(caps);
    }
    for (final MapEntry<InterconnectCapabilityGroup, Map<String, String>> e
        in groupOwners.entries) {
      if (!topKeys.add(e.key.key)) {
        throw ArgumentError('互联能力键重复：分组 ${e.key.key} 与顶层键同名');
      }
      for (final String member in e.key.members) {
        if (!e.value.containsKey(member)) {
          throw ArgumentError('能力分组 ${e.key.key}.$member 没有模块提供');
        }
      }
    }
  }

  final List<InterconnectHostModule> modules;
  final List<(InterconnectHostModule, List<InterconnectRoute<Object?>>)>
  _routes = <(InterconnectHostModule, List<InterconnectRoute<Object?>>)>[];
  final List<InterconnectCapability> _capabilities = <InterconnectCapability>[];

  /// 表里的全部路由，按模块注册顺序、模块内按声明顺序（诊断与从表派生的守卫用）。
  Iterable<(InterconnectHostModule, InterconnectRoute<Object?>)>
  get routes sync* {
    for (final (
          InterconnectHostModule m,
          List<InterconnectRoute<Object?>> routes,
        )
        in _routes) {
      for (final InterconnectRoute<Object?> r in routes) {
        yield (m, r);
      }
    }
  }

  /// 模块内遮蔽：[routes] 的第 [index] 条声明的每个方法都必须到得了。同一模块按声明顺序匹配，前面一条
  /// 路径模式盖住它（[InterconnectPath.covers]）又受理同一方法的路由会先命中——那个方法在本条上就是死的，
  /// 它声明的信任级、方法集、handler 都不生效（把免 Basic 的取流子路径写到宽子树后面，取流就悄悄变成
  /// 要 Basic）。「先窄后宽」「同路径、前一条只收部分方法、后一条不限方法兜底」都合法。
  static void _checkReachable(
    InterconnectHostModule m,
    List<InterconnectRoute<Object?>> routes,
    int index,
  ) {
    final InterconnectRoute<Object?> later = routes[index];
    for (final InterconnectRoute<Object?> earlier in routes.take(index)) {
      if (!earlier.path.covers(later.path)) continue;
      final Set<String>? earlierMethods = earlier.methods;
      final Set<String>? laterMethods = later.methods;
      final String dead;
      if (earlierMethods == null) {
        dead = laterMethods == null ? '全部方法' : laterMethods.join(' / ');
      } else if (laterMethods == null) {
        // 后一条不限方法：它收的是前一条没受理的那些方法。
        continue;
      } else {
        final Set<String> shadowed = laterMethods.intersection(earlierMethods);
        if (shadowed.isEmpty) continue;
        dead = shadowed.join(' / ');
      }
      throw ArgumentError(
        '互联模块 ${m.name} 的路由 ${later.path} 被前面的 ${earlier.path} 遮住（$dead 永远到不了）：'
        '窄的路由要写在宽的前面',
      );
    }
  }

  /// [path]（规范化路径）上的 [upperMethod] 请求归哪条路由。跨模块的模式互不相交，所以至多一个模块命中。
  InterconnectRouteLookup lookup(String path, String upperMethod) {
    for (final (
          InterconnectHostModule m,
          List<InterconnectRoute<Object?>> routes,
        )
        in _routes) {
      bool pathOwned = false;
      for (final InterconnectRoute<Object?> r in routes) {
        if (!r.path.matches(path)) continue;
        pathOwned = true;
        if (r.accepts(upperMethod)) return InterconnectRouteHit(m, r);
      }
      if (pathOwned) return InterconnectRouteMethodNotAllowed(m);
    }
    return _miss;
  }

  /// 受理一条请求：找路由、**执行它声明的门**、过了才进 handler。表里没有这条路径回 null（调用方落进
  /// WebDAV 文件树）。路径归某个功能但没有路由受理这个方法：先要 Basic（`OPTIONS` 预检不带凭据，直接
  /// 回），再回 405。
  Future<shelf.Response?> serve(
    shelf.Request raw,
    String path,
    InterconnectGateAuthority authority,
  ) async {
    final String method = raw.method.toUpperCase();
    switch (lookup(path, method)) {
      case InterconnectRouteHit(:final InterconnectRoute<Object?> route):
        return route.serve(authority.request(raw, path), authority);
      case InterconnectRouteMethodNotAllowed():
        if (method != 'OPTIONS') {
          if (await _authenticate(raw, path, authority)
              case final InterconnectRefused<InterconnectCaller> refused) {
            return refused.response;
          }
        }
        return _denialResponse(InterconnectDenial.methodNotAllowed);
      case InterconnectRouteMiss():
        return null;
    }
  }

  /// 表外兜底（WebDAV 文件树）的门：有效且不限作用域的 Basic。表外没有路由可声明门，所以由表在这里判——拒绝
  /// 回包与表内同一种。
  ///
  /// 带作用域的凭据永远进不了文件树：作用域里的路径落到这里 = 这台 host 没有这个端点（app 专有的功能），回
  /// 404 `not_available`，不拿它当文件名去读写同步目录。
  static Future<InterconnectAdmission<InterconnectCaller>> admitOffTable(
    shelf.Request raw,
    String path,
    InterconnectGateAuthority authority,
  ) async {
    final InterconnectAdmission<InterconnectCaller> admission =
        await _authenticate(raw, path, authority);
    if (admission case InterconnectAdmitted<InterconnectCaller>(
      :final InterconnectCaller caller,
    ) when caller.scope != InterconnectCredentialScope.full) {
      return const InterconnectRefused<InterconnectCaller>._(
        InterconnectDenial.notAvailable,
      );
    }
    return admission;
  }

  /// 解不出规范化路径的请求无从路由、也无从判门：统一回 400 `malformed_path`。
  static shelf.Response malformedPath() =>
      _denialResponse(InterconnectDenial.malformedPath);

  /// 按注册顺序现算能力文档。顶层键按模块注册顺序、模块内按声明顺序；分组出现在第一个提供者的位置，
  /// 组内按 [InterconnectCapabilityGroup.members] 排。值为 null 的键不出现。全部值在同一个同步段里发起
  /// 求值（见函数体），一项声明只求值一次。[tlsEnabled]：host 此刻是不是 HTTPS（从门派生的能力位要看）。
  Future<Map<String, Object?>> capabilities({required bool tlsEnabled}) async {
    final Map<String, Object?> out = <String, Object?>{};
    final Map<InterconnectCapabilityGroup, Map<String, Object?>> groups =
        <InterconnectCapabilityGroup, Map<String, Object?>>{};
    // 所有能力值在同一个同步段里发起求值，中间不让出事件循环：同步的值函数看到的是同一时刻的 host
    // 状态。逐项 `await` 会在每两项之间让出一次，两项读同一个开关时可能读到一前一后两个值。
    final List<FutureOr<Object?>> evaluating = <FutureOr<Object?>>[
      for (final InterconnectCapability c in _capabilities)
        c._evaluate(tlsEnabled),
    ];
    final List<Object?> values = await Future.wait(<Future<Object?>>[
      for (final FutureOr<Object?> v in evaluating) Future<Object?>.value(v),
    ]);
    for (final (int i, InterconnectCapability c) in _capabilities.indexed) {
      final Object? value = values[i];
      final InterconnectCapabilityGroup? g = c.group;
      if (g == null) {
        if (value != null) {
          for (final String key in c.keys) {
            out[key] = value;
          }
        }
        continue;
      }
      final Map<String, Object?> members = groups.putIfAbsent(g, () {
        final Map<String, Object?> fresh = <String, Object?>{};
        out[g.key] = fresh;
        return fresh;
      });
      if (value != null) {
        for (final String key in c.keys) {
          members[key] = value;
        }
      }
    }
    for (final MapEntry<InterconnectCapabilityGroup, Map<String, Object?>> e
        in groups.entries) {
      final Map<String, Object?> filled = e.value;
      out[e.key.key] = <String, Object?>{
        for (final String member in e.key.members)
          if (filled.containsKey(member)) member: filled[member],
      };
    }
    return out;
  }

  Future<void> disposeAll() async {
    for (final InterconnectHostModule m in modules) {
      await m.dispose();
    }
  }
}

/// 交给门与 handler 的请求。「谁在调」不在这里：那是门产出的凭证（[InterconnectHandler] 的第二个参数）。
class InterconnectRequest {
  InterconnectRequest({
    required this.raw,
    required this.path,
    required this.hostId,
    required this.streams,
  });

  /// 原始 shelf 请求（读 body / query / header）。交给 handler 的这份已摘掉 `Authorization` 头：
  /// 「调用方是谁」只有门产出的凭证一条取法。
  final shelf.Request raw;

  /// 规范化路径（带前导 `/`、已解码）。
  final String path;

  /// 本 host 的稳定身份；未设时 null。
  final String? hostId;

  /// 统一流票。
  final LibraryMediaStreams streams;

  String get method => raw.method;

  /// 大写的方法名（路由的方法集也是大写）。
  String get upperMethod => raw.method.toUpperCase();

  /// 过门之后交给 handler 的请求：凭据头已摘掉（门已经把它换成了类型化的凭证）。
  InterconnectRequest _withoutCredentials() {
    final Map<String, Object?> drop = <String, Object?>{
      for (final String name in raw.headersAll.keys)
        if (name.toLowerCase() == 'authorization') name: null,
    };
    return drop.isEmpty
        ? this
        : InterconnectRequest(
            raw: raw.change(headers: drop),
            path: path,
            hostId: hostId,
            streams: streams,
          );
  }
}

/// [path] 等于 [prefix] 或在它下面（`prefix/…`）。
bool interconnectPathUnder(String path, String prefix) =>
    path == prefix || path.startsWith('$prefix/');

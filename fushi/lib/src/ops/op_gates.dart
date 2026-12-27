/// 控制通道路由的门的**声明写法**（架构重构 C5）。
///
/// 模块开关、上架合规、平台、存储只读这几类横切判断不写在处理器里：每条路由在构造
/// 时声明它要过哪些门（[CtlRoute] 的 `availability` / `availabilityFor`），由路由的
/// 唯一入口（[CtlRoute.invoke]）在调处理器之前执行。HTTP 直连、AI 助手、撤销 / 组合
/// 走的是同一个入口，所以是同一道门；拒绝在两个调用面上的线上形状从同一份
/// [OpAvailability] 派生（[OpAvailability.toDirectFailure] /
/// [OpAvailability.toInvokerFailure]）。
///
/// 判据各只有一个出处，都在本文件：
/// - 模块：[ModuleVisibility.isEnabled]（用户开关 ∧ 本平台有这个模块）；
/// - 上架合规：[StoreRestrictedCapability.isAvailable]；
/// - 只读：主库的 `StorageWriteGate`（存储写入层的那一道——库的写语句与受管文件的
///   写入口由它执行，路由上的声明只是让「要写库的操作」在动手之前就被拒绝，不先起
///   外部进程、不先发联网 / 付费请求再在落库时失败）。
///
/// `lib/src/ops/` 里除本文件外读模块开关 / 只读状态 / 上架合规 / 平台判据的每一处都
/// 按文件登记（fushi_lints 规则 `fushi_ops_gate_reads`，按解析出的元素认，经局部变量、
/// 经 `gates` 别名都算）。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;

import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/store_compliance.dart';

/// 不看调用参数的门（列「当前可用的操作」时也求值）。
typedef OpGate = OpAvailability Function();

/// 存储只读时 HTTP 直连面回的既有文案。
const String kReadonlyDirectMessage = '数据已迁移到新版，旧版处于只读状态';

/// Galgame Hook 这类只在 Windows 上有的能力的平台判据（路由的门、游戏库的菜单与启动
/// 共用）。测试替换它，两种平台的行为在任何一台机器上都验得到。
bool Function() gameOpsPlatformSupported = () => Platform.isWindows;

/// [OpGates] 取判据的宿主（`AppModel` 实现）。本文件只经这个窄接口读模块开关与主库，
/// 不 import `AppModel`：路由的门声明是控制通道的底层，反向连到 AppModel 会把它拖进
/// AppModel 的大 import 环（`import_cycle_guard_test.dart`）。
abstract interface class OpGatesHost {
  /// 用户开关 ∧ 本平台有这个模块（[ModuleVisibility.isEnabled]）。
  ModuleVisibility get moduleVisibility;

  /// 主库（只读判据取它的 `writeGate`）。
  FushiDatabase get database;
}

/// 一组路由声明门时用的判据来源。生产用 `OpContext.gates`；路由表本体收一个 [OpGates]，
/// 测试用 [OpGates.fake] 注入状态，不必起 `AppModel`。
class OpGates {
  /// 判据取自 [app]（现取：路由表在启动早期构建，那时 `AppModel` 还没初始化完）。
  OpGates(OpGatesHost Function() app)
    : _moduleOn = ((ModuleId module) =>
          app().moduleVisibility.isEnabled(module)),
      _readonly = (() => app().database.writeGate.isReadonly),
      _windows = (() => gameOpsPlatformSupported());

  /// 测试：直接给状态。
  @visibleForTesting
  OpGates.fake({
    bool Function(ModuleId module)? moduleOn,
    bool Function()? readonly,
    bool Function()? windows,
  }) : _moduleOn = moduleOn ?? ((ModuleId _) => true),
       _readonly = readonly ?? (() => false),
       _windows = windows ?? (() => true);

  final bool Function(ModuleId module) _moduleOn;
  final bool Function() _readonly;
  final bool Function() _windows;

  static const OpAvailability _open = OpAvailability.available();

  /// 模块此刻开没开。给**不是门**的读取用：处理器按它调整行为（AI 模块关着时
  /// 整理只跑不用 AI 的那几步、设置回显里带上模块状态），不据此拒绝调用。
  bool isModuleOn(ModuleId module) => _moduleOn(module);

  /// 存储此刻是不是只读。同样只给不是门的读取用（状态回显）。
  bool get isReadonly => _readonly();

  /// 模块开着。[directMessage]：HTTP 直连面被拒时回的文案（这条路由既有的那句）。
  OpGate module(ModuleId module, [String? directMessage]) =>
      () => _moduleNow(module, directMessage);

  /// [module] 的求值。
  OpAvailability _moduleNow(ModuleId module, [String? directMessage]) =>
      _moduleOn(module)
      ? _open
      : OpAvailability.unavailable(
          'module_disabled',
          module.name,
          directMessage,
        );

  /// [modules] 里至少一个开着（跨模块的功能：媒体关联等）。
  OpGate anyModule(List<ModuleId> modules, String directMessage) =>
      () => modules.any(_moduleOn)
      ? _open
      : OpAvailability.unavailable(
          'module_disabled',
          modules.map((ModuleId m) => m.name).join('|'),
          directMessage,
        );

  /// [anyModule] 的按调用版：哪几个模块由这次调用的参数定。[modulesOf] 自己可以抛
  /// 参数错误（键 / 种类写错先回 400，再谈模块）。
  CtlCallAvailability anyModuleOf(
    List<ModuleId> Function(CtlCall call) modulesOf,
    String Function(CtlCall call) directMessage,
  ) => (CtlCall call) {
    final List<ModuleId> modules = modulesOf(call);
    return modules.any(_moduleOn)
        ? _open
        : OpAvailability.unavailable(
            'module_disabled',
            modules.map((ModuleId m) => m.name).join('|'),
            directMessage(call),
          );
  };

  /// 归哪个模块要看这次调用的参数（按库种类）。[moduleOf] 回 null = 这次调用不涉及
  /// 任何模块（没给种类、种类不认得——由处理器自己报参数错误）。
  CtlCallAvailability moduleOf(
    ModuleId? Function(CtlCall call) moduleOf,
    String Function(CtlCall call, ModuleId module) directMessage,
  ) => (CtlCall call) {
    final ModuleId? module = moduleOf(call);
    return module == null
        ? _open
        : _moduleNow(module, directMessage(call, module));
  };

  /// 同 [moduleOf]，但模块要查库才知道（条目键只说了哪张表，书 / 漫画要看行的格式）。
  CtlCallAvailability moduleOfRow(
    FutureOr<ModuleId?> Function(CtlCall call) moduleOf,
    String Function(CtlCall call, ModuleId module) directMessage,
  ) => (CtlCall call) {
    OpAvailability judge(ModuleId? module) => module == null
        ? _open
        : _moduleNow(module, directMessage(call, module));
    final FutureOr<ModuleId?> module = moduleOf(call);
    return module is Future<ModuleId?> ? module.then(judge) : judge(module);
  };

  /// 过 iOS 上架合规门（判据只认 [StoreRestrictedCapability]，spec D6）。
  ///
  /// [asRejected]：这条路由在 HTTP 直连面上历来回 422 `rejected`（视频域的发现 / 资源
  /// 搜索），不是表里的 501。
  OpGate storeAllows(
    StoreRestrictedCapability capability, [
    String? directMessage,
    bool asRejected = false,
  ]) =>
      () => capability.isAvailable
      ? _open
      : OpAvailability.unavailable(
          'store_restricted',
          capability.name,
          directMessage,
          asRejected ? (status: 422, error: 'rejected') : null,
        );

  /// [capabilities] 里**任一**过合规门即可（一条路由按 `kind` 服务多个受限生态）。
  /// 声明成只列清单的门（`listingAvailability:`）：HTTP 直连面上由按调用的门按 `kind`
  /// 给既有回包。
  OpGate anyStoreAllows(List<StoreRestrictedCapability> capabilities) =>
      () => capabilities.any((StoreRestrictedCapability c) => c.isAvailable)
      ? _open
      : OpAvailability.unavailable(
          'store_restricted',
          capabilities.map((StoreRestrictedCapability c) => c.name).join('|'),
        );

  /// 本机 / 本构建有没有这项能力（宿主运行时、插件运行时）。HTTP 直连面回 501。
  OpGate supported(bool Function() supported, String message) =>
      () => supported()
      ? _open
      : OpAvailability.unavailable('platform_unsupported', message, message);

  /// 把 [gate] 的拒绝在两个调用面上都回成这条路由既有的那一句 422 `rejected`
  /// （几道门合起来、历来只回一句的：发现页「AI 下载」的门）。
  OpGate rejectedAs(OpGate gate, String directMessage) => () {
    final OpAvailability result = gate();
    return result.isAvailable
        ? result
        : OpAvailability.unavailable(
            result.code!,
            result.message,
            directMessage,
            (status: 422, error: 'rejected'),
          );
  };

  /// 其它「此刻用不了」的状态，短码由声明处给。
  OpGate when(bool Function() ok, String code, String message) =>
      () => ok() ? _open : OpAvailability.unavailable(code, message);

  /// 下载中心（含订阅）的门：合规门（iOS 无下载中心）+「浏览」模块开关（下载页签挂在
  /// 它下面）。
  late final OpGate downloadCenter = allGates(<OpGate>[
    storeAllows(StoreRestrictedCapability.downloads, '本平台不提供下载中心'),
    module(ModuleId.browse, kBrowseModuleOffMessage),
  ]);

  /// 「视频」模块开着（视频域各路由文件共用）。
  late final OpGate video = module(ModuleId.video, kVideoModuleOffMessage);

  /// 只在 Windows 上有的能力（Galgame Hook）。
  OpGate windowsOnly(String message) =>
      () => _windows()
      ? _open
      : OpAvailability.unavailable('platform_unsupported', message, message);

  /// Galgame 路由共用的门：只在 Windows 上有，且「游戏」模块开着（先平台后模块）。
  late final OpGate galgameHook = allGates(<OpGate>[
    windowsOnly('Galgame Hook 只支持 Windows'),
    module(ModuleId.games, kGamesModuleOffMessage),
  ]);

  /// 此刻存储可写（[writes] 的求值）。
  OpAvailability _writableNow([
    String directMessage = kReadonlyDirectMessage,
  ]) => _readonly()
      ? OpAvailability.unavailable('readonly', null, directMessage)
      : _open;

  /// 这条路由要写库（或写与库同属一份数据的文件、为写库起外部进程 / 发联网请求）：
  /// 存储只读时不执行。按调用判——它不影响「当前可用的操作」清单。声明处传 tear-off
  /// （`availabilityFor: gates.writes`）。
  OpAvailability writes(CtlCall _) => _writableNow();

  /// 同 [writes]，文案另给（「打开媒体」那一句）。
  CtlCallAvailability writesSaying(String directMessage) =>
      (CtlCall _) => _writableNow(directMessage);

  /// 同 [writes]，但 [exempt] 说这次调用不写（试运行、只读子命令）时放行。
  CtlCallAvailability writesUnless(bool Function(CtlCall call) exempt) =>
      (CtlCall call) => exempt(call) ? _open : _writableNow();
}

/// 「要带 `confirm: true`」的参数检查，放在路由的 `prepare` 上：先于门执行——没带
/// confirm 先回 400，不先报模块关闭 / 只读。
CtlCall Function(CtlCall call) requireConfirm(String message) =>
    (CtlCall call) {
      if (call.optBool('confirm') != true) throw CtlFailure.badRequest(message);
      return call;
    };

/// 这次调用是不是试运行（`dryRun: true`）：试运行不写库，只读时照常放行。
bool isDryRunCall(CtlCall call) => call.optBool('dryRun') ?? false;

/// 「视频」「游戏」模块关着时 HTTP 直连面的既有文案（各自域的路由文件共用）。
const String kVideoModuleOffMessage = '「视频」模块已关闭（设置 › 功能模块）';
const String kGamesModuleOffMessage = '「游戏」模块已关闭（设置 › 功能模块）';
const String kBrowseModuleOffMessage = '「浏览」模块已关闭（设置 › 功能模块）';

/// 音乐模块关着时 HTTP 直连面的既有文案（音乐域两个路由文件共用）。
const String kMusicModuleOffMessage = '音乐模块已在设置里关闭（music）';

/// 几道不看参数的门都要过（按顺序，回第一道没过的）。
OpGate allGates(List<OpGate> gates) => () {
  for (final OpGate gate in gates) {
    final OpAvailability result = gate();
    if (!result.isAvailable) return result;
  }
  return const OpAvailability.available();
};

/// 几道按调用判的门都要过（按顺序，回第一道没过的）。
CtlCallAvailability allCallGates(List<CtlCallAvailability> gates) =>
    (CtlCall call) {
      FutureOr<OpAvailability> from(int start) {
        for (int i = start; i < gates.length; i++) {
          final FutureOr<OpAvailability> result = gates[i](call);
          if (result is Future<OpAvailability>) {
            final int next = i + 1;
            return result.then(
              (OpAvailability r) => r.isAvailable ? from(next) : r,
            );
          }
          if (!result.isAvailable) return result;
        }
        return const OpAvailability.available();
      }

      return from(0);
    };

/// 把一道不看参数的门放到按调用判的位置上（要排在某道按调用判的门之后时用）。
CtlCallAvailability gateForCall(OpGate gate) =>
    (CtlCall _) => gate();

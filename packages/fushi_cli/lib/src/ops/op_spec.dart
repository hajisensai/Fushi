/// 操作声明 [OpSpec] 与统一参数解析 [OpArgs]（架构重构 C1，
/// `docs/specs/2026-11-28-architecture-redesign.md`）。
///
/// 一个操作只声明一次：[OpSpec]（const，纯数据：id、method、pattern、带类型的
/// 参数表、风险级与几个标记）。CLI 命令按对象引用它（`CtlCommandSpec.op`），不写
/// 路径字面量；app / 服务端用 [OpSpec.bind] 把 handler、可用性、撤销挂上去，得到
/// 一条 [FushiOp]，控制通道路由（[FushiOp.route]）与操作目录条目都从它派生——不再
/// 有「路由一份、描述一份、靠 `METHOD pattern` 字符串配对」。
///
/// 参数解析只有一处：[OpArgs.parse]。HTTP 直连（[CtlServer]）与进程内调用
/// （[OpInvoker]：AI 助手、`/api/admin/ops/call`、MCP）都经它得到 [OpArgs]，handler
/// 只用 [OpArgs] 的带类型取值，不再自己 `optString` / 判空 / 判枚举；转换与校验只有
/// [coerceOpParam] 一份。所有调用面同一个口径：**进实现之前全部校验完**（必填、类型、
/// 枚举、下限、http(s) 地址），参数错误的 400 先于实现里的模块门 / 只读门。未声明的
/// 参数：进程内调用 400；经 HTTP 进来的告警不拒绝（[CtlCall.ignoredParams]，总方案 C1）。
///
/// 表态参数（用户同意门）不由实现读：[OpSpec.bind] 时给每个表态参数一条 [OpGateRule]
/// （何时需要、没表态回什么、表态后做什么），[FushiOp.run] 在调实现之前执行。
library;

import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_ai_route.dart';

/// handler：拿按参数表解析的 [OpArgs]（带类型取值）。返回值必须可 JSON 编码；
/// null 视为 `{"ok": true}`。
typedef OpHandler = Future<Object?> Function(OpArgs args);

/// 一个操作的声明。const、纯数据，CLI 与 app 共用同一个对象。
///
/// 构造期约束（[validateOpSpec]，在每个登记入口——[OpSpec.bind] / [bindRoute] /
/// [bindRaw] / 组目录——执行，违反即抛 [ArgumentError]；全部已声明的 OpSpec 由
/// `test/ops/op_spec_declarations_guard_test.dart` 逐条过一遍）：
/// - `inPath` 参数与 [pattern] 的 `:段` 一一对应；参数正式名 + 旧名
///   （[OpParam.legacyNames]）在同一条声明里全局唯一（[opParamsByWireName]）；
/// - 名字是地址类（[kAddressParamName]）的参数必须显式选语义角色（[OpParamRole]），
///   不许是 `plain`——默认拒绝；
/// - 本机路径类参数（名字命中 [kLocalPathParamName]，或说明里写了 absolute path——
///   [kLocalPathParamDescription]）同样必须显式选角色：`writePath`（往那里写，操作先
///   确认）/ `readPath`（只读取、只登记）/ `execTarget`（app 之后会执行它，操作先
///   确认）/ `scopedPath`（限定在 app 管理的根内）/
///   `entityRef`（根本不是路径）——默认拒绝；
/// - 程序 / 命令 / 脚本 / 启动参数类参数（名字命中 [kExecTargetParamName]）同样必须显式选
///   角色（`execTarget`，操作先确认）——默认拒绝；
/// - id 是「装第三方代码」形状（[kCodeInstallOpId]）的操作必须声明 [installsCode]；
/// - id 是「删东西」形状（[kDeletionOpId]）的操作不能声明成 [OpRisk.read]：
///   [irreversibleDelete] 由风险级派生，漏标等于命令行不要求 `--yes`；
/// - 声明了 [OpParamRole.remoteUrl] 参数（向调用方给的地址发请求，撤销收不回，
///   spec §5.2）、[OpParamRole.writePath] 参数（往调用方给的本机路径写文件）、
///   [OpParamRole.execTarget] 参数（换掉 app 之后要启动的程序）或
///   [installsCode]（装扩展 / 加仓库 = 执行不可信代码，D9）的操作，必须
///   [needsConfirmation]。
///
/// 绑定期约束（[OpSpec.bind] / [FushiOp]）：每个表态参数（[OpParam.userGate]）都要
/// 有一条 [OpGateRule]；[longRunning] 的操作必须给 `taskStatus`。
class OpSpec {
  const OpSpec({
    required this.id,
    required this.method,
    required this.pattern,
    required this.summary,
    List<OpParam> params = const <OpParam>[],
    this.aiUses = const <OpAiUse>[],
    this.risk = OpRisk.read,
    this.longRunning = false,
    this.needsUi = false,
    this.confirm = false,
    this.sensitiveResult = false,
    this.installsCode = false,
    this.deletes = false,
    this.requiresReady = true,
    this.inProcessOnly = false,
    this.exposeToAgent = true,
    this.paths = CtlPathStyle.segments,
  }) : raw = false,
       ownParams = params;

  /// 原始端点（上传原始字节、流式代理、文件下载）：处理器直接拿 shelf 请求、回 shelf
  /// 响应（[bindRaw]）。它不进操作目录——模型给不了字节流、也收不了文件——所以没有
  /// 风险级 / 撤销 / 表态参数。[pattern] 可以用 `*name` 收尾匹配剩下的整段路径；
  /// [method] 可以是 [CtlRoute.anyMethod]。[params] 只作文档（query 里收什么）。
  const OpSpec.raw({
    required this.id,
    required this.method,
    required this.pattern,
    required this.summary,
    List<OpParam> params = const <OpParam>[],
    this.requiresReady = true,
    this.paths = CtlPathStyle.segments,
  }) : raw = true,
       ownParams = params,
       aiUses = const <OpAiUse>[],
       exposeToAgent = false,
       risk = OpRisk.read,
       longRunning = false,
       needsUi = false,
       confirm = false,
       sensitiveResult = false,
       installsCode = false,
       deletes = false,
       inProcessOnly = false;

  /// 点分域名（`url.import`），稳定，持久化进操作记录。
  final String id;

  /// `GET` / `POST` / `PUT` / `DELETE`。
  final String method;

  /// 路由模式（`/api/admin/library/items/:key`，`:name` 匹配一段）。
  final String pattern;

  /// 给模型和 `op ls` 用的英文一句话。
  final String summary;

  /// 声明里手写的参数。
  final List<OpParam> ownParams;

  /// 这个操作会用到哪些 AI 功能（[OpAiUse]）。声明了就自动带上「由谁做」两个参数。
  final List<OpAiUse> aiUses;

  /// 全部参数：手写的，加上由 [aiUses] 派生的 [kAiRouteParams]。
  List<OpParam> get params =>
      aiUses.isEmpty ? ownParams : <OpParam>[...ownParams, ...kAiRouteParams];

  final OpRisk risk;

  /// 见 [FushiOpSpec.longRunning]。
  final bool longRunning;

  /// 见 [FushiOpSpec.needsUi]。
  final bool needsUi;

  /// 即使可撤销也必须先出确认卡片。
  final bool confirm;

  /// 见 [FushiOpSpec.sensitiveResult]。
  final bool sensitiveResult;

  /// 执行不可信代码（装扩展、加扩展仓库，spec D9）：声明了就必须先确认。
  final bool installsCode;

  /// 删东西、但 method 不是 `DELETE`、id 里也看不出来（`library.video.archive` 删视频
  /// 文件）。看得出来的（[kDeletionOpId]）不用写。
  final bool deletes;

  /// app 未初始化完成时直接回 409（绝大多数操作都要 AppModel）。
  final bool requiresReady;

  /// 只在进程内有意义（导航类）：不进 HTTP / CLI。
  final bool inProcessOnly;

  /// 进不进给模型 / `op ls` 的操作目录。false = 这是一条只给宿主自己的界面与 CLI 用
  /// 的端点（配对、凭据设置、监听地址……远端 AI 不该碰的）：只能 [bindRoute] 成路由，
  /// [bind] 直接拒绝——「不进目录」写在声明上，不靠「没写描述」表达。
  final bool exposeToAgent;

  /// 原始端点，见 [OpSpec.raw]。
  final bool raw;

  /// [pattern] 怎么对路径、路径参数解不解码（[CtlPathStyle]）——端点自己的线上契约。
  final CtlPathStyle paths;

  /// AI 执行前要不要用户点确认：不可逆，或声明了强制确认。
  bool get needsConfirmation => risk == OpRisk.irreversible || confirm;

  /// 不可恢复的删除：命令行一律要 `--yes` 才发出（`CtlCommandSpec.request`、`op call`）。
  /// 只由声明派生——命令里不各自判断哪条要确认。删了能撤销的（[OpRisk.write]）不算。
  bool get irreversibleDelete =>
      !raw &&
      risk == OpRisk.irreversible &&
      (method == 'DELETE' || deletes || kDeletionOpId.hasMatch(id));

  /// 路由模式里的 `:name` 段名。
  List<String> get pathSegmentNames => <String>[
    for (final String seg in pattern.split('/'))
      if (seg.startsWith(':')) seg.substring(1),
  ];

  /// 用 [pathArgs] 代入 `:段` 得到请求路径（逐段 URI 编码）。缺段抛 [ArgumentError]
  /// （调用方的编程错误，不是用户输入错误）。
  ///
  /// [CtlPathStyle.spanRaw] 的端点把这一段原文交给处理器、不解码（处理器自己逐段解码，
  /// 例如设备备份的 `<设备键>/<还原点 id>`）：值就是线上原文，原样代入，由调用方负责
  /// 编码其中的各段；再编码一遍会把段间的 `/` 变成 `%2F`、把已编码的段编码两次。
  String fillPath([Map<String, String> pathArgs = const <String, String>{}]) =>
      pattern
          .split('/')
          .map((String seg) {
            if (!seg.startsWith(':')) return seg;
            final String name = seg.substring(1);
            final String? value = pathArgs[name];
            if (value == null) {
              throw ArgumentError('$id：缺路径参数 $name（$pattern）');
            }
            return paths == CtlPathStyle.spanRaw
                ? value
                : Uri.encodeComponent(value);
          })
          .join('/');

  /// 挂上实现，得到可执行、可进目录的 [FushiOp]。
  FushiOp bind({
    required OpHandler handler,
    OpAvailability Function()? availability,
    OpAvailability Function()? listingAvailability,
    CtlCallAvailability? availabilityFor,
    OpUndo? undo,
    Future<OpTaskStatus> Function(String taskId)? taskStatus,
    String? Function(Object? result)? taskIdOf,
    bool Function()? consentGranted,
    Map<OpParam, OpGateRule> gates = const <OpParam, OpGateRule>{},
    OpAiRuntime? ai,
  }) => FushiOp.fromSpec(
    this,
    handler: handler,
    availability: availability,
    listingAvailability: listingAvailability,
    availabilityFor: availabilityFor,
    undo: undo,
    taskStatus: taskStatus,
    taskIdOf: taskIdOf,
    consentGranted: consentGranted,
    gates: gates,
    ai: ai,
  );

  /// 只挂成一条 HTTP 路由（不产生 [FushiOp]、不进操作目录）。
  ///
  /// 处理器拿原始 [CtlCall]：参数怎么校验、错了回什么是这条端点**自己的线上契约**
  /// （服务端 admin API 先于声明存在：多余的键忽略、400 的文案是各自的），分发层不
  /// 替它用 [OpArgs.parse] 校验。要给模型用的操作另用 [bind]（参数经 [OpArgs.parse]
  /// 全部校验）指向同一个实现；[exposeToAgent] 为 false 的声明只能走这里。
  ///
  /// app 的控制通道不用它：那边 HTTP 直连与进程内调用同一个口径（C1），由
  /// `packages/fushi_cli/test/bind_route_scope_guard_test.dart` 卡住调用点范围。
  CtlRoute bindRoute(CtlRouteHandler handler) {
    if (raw) throw ArgumentError('$id：原始端点用 bindRaw');
    validateOpSpec(this);
    return CtlRoute(
      method,
      pattern,
      handler,
      requiresReady: requiresReady,
      paths: paths,
    );
  }

  /// 原始端点（[OpSpec.raw]）挂成原始路由。
  CtlRoute bindRaw(CtlRawRouteHandler handler) {
    if (!raw) {
      throw ArgumentError(
        '$id：只有 OpSpec.raw 声明的端点能 bindRaw（JSON 端点不许绕过分发层自己读写 shelf）',
      );
    }
    validateOpSpec(this);
    return CtlRoute.raw(
      method,
      pattern,
      handler,
      requiresReady: requiresReady,
      paths: paths,
    );
  }
}

/// 一个表态参数（[OpParam.userGate]）的规则，[OpSpec.bind] 时声明，[FushiOp.run] 在
/// 调实现之前执行（[OpArgs.enforceGates]）——实现拿不到表态参数的值，漏查这道门写不
/// 出来。
class OpGateRule {
  const OpGateRule({
    required this.refusal,
    this.needed,
    this.onGranted,
    this.modelOnly = false,
    this.neededFor,
  });

  /// 同 [needed]，但按这次调用的参数判（「链接里真带了地址才需要表态」）。两个都
  /// 给了就都得说需要。
  final bool Function(OpArgs args)? neededFor;

  /// 只约束模型发起的调用（[CtlCall.fromModel]）：用户亲手调用时这道表态不查——
  /// 表态防的是模型自作主张，用户自己给的参数就是用户的意图。
  final bool modelOnly;

  /// 这次调用要不要用户表态；null = 每次都要。不需要时（比如已有长期同意）表态参数
  /// 给没给都不看。
  final bool Function()? needed;

  /// 需要表态而调用方没给时回什么（现算：文案可以带当前配置）。
  final CtlFailure Function() refusal;

  /// 用户表了态之后、调实现之前做什么（比如把这次同意记成长期同意）。
  final Future<void> Function()? onGranted;
}

/// 「地址类」参数名：值可能是一个会被请求的位置。命中它的参数**必须**显式选语义
/// 角色（[OpParamRole.remoteUrl] / `fixedHostUrl` / `storedAddress` / `entityRef`），
/// 不许留在 [OpParamRole.plain]——默认拒绝，不靠作者记得标注。
final RegExp kAddressParamName = RegExp(
  r'(^|[a-z])(url|uri|link|endpoint|magnet|href|host|address)s?$',
  caseSensitive: false,
);

/// 「本机路径类」参数名：值可能是调用方给的一个文件系统位置（`path` / `dir` / `output` /
/// `to` / `exePath` / `moveTo`…；按整词或驼峰末词判，`profile` 这类不算）。命中它的参数
/// **必须**显式选语义角色（[OpParamRole.writePath] / `readPath` / `scopedPath`；值不是路径
/// 的选 `entityRef`），不许留在 [OpParamRole.plain]——默认拒绝：新写一个「导出到 output」
/// 的操作，不标角色过不了登记，标了 `writePath` 就必须先确认，漏不掉。
final RegExp kLocalPathParamName = RegExp(
  r'^(to|out|output|dest|destination|workdir|path|dir|directory|folder|file)s?$'
  r'|[a-z0-9](To|Out|Output|Dest|Destination|Path|Dir|Directory|Folder|File)s?$',
);

/// 说明里自称「absolute path / absolute folder…」的参数：名字不像路径（`audio`、
/// `manifest`、`mapping`）也照 [kLocalPathParamName] 同样处理。
final RegExp kLocalPathParamDescription = RegExp(
  r'\babsolute\b',
  caseSensitive: false,
);

/// 「app 之后会执行它」的参数名：程序、命令、脚本、启动参数、原始播放器配置
/// （`command` / `launchArgs` / `mpvConf`…；按整词或驼峰末词判）。命中它的参数必须显式选角色
/// （[OpParamRole.execTarget]，操作先确认；值不会被执行的选 `entityRef`），不许留在
/// [OpParamRole.plain]——默认拒绝，与 [kLocalPathParamName] 同一条规则。
final RegExp kExecTargetParamName = RegExp(
  r'^(exe|executable|command|cmd|argv|program|binary|script|conf)s?$'
  r'|[a-z0-9](Exe|Executable|Command|Cmd|Args|Argv|Program|Binary|Script|Conf)s?$',
);

/// 本机路径类角色。
const Set<OpParamRole> _localPathRoles = <OpParamRole>{
  OpParamRole.writePath,
  OpParamRole.readPath,
  OpParamRole.execTarget,
  OpParamRole.scopedPath,
};

/// 「把第三方代码装进来」的操作 id 形状：名词段是扩展 / 插件 / 扩展仓库，动作是
/// 装 / 升级 / 加 / 导入（`online.extension.install`、`online.repo.add`、
/// `music.plugin.install`，以及以后的 `…extension.install-from-url` 这类变体）。命中它
/// 的操作**必须**声明 [OpSpec.installsCode]（于是必须先确认，spec D9）。
final RegExp kCodeInstallOpId = RegExp(
  r'(^|\.)(extension|plugin|addon|repo)\.'
  r'(install|update|upgrade|add|import|sideload)[a-z0-9-]*$',
);

/// 「删东西」的操作 id 形状：动作段里有 delete / remove / clear / discard / revoke…
/// （`anki.pending.discard-failed`、`web.history.clear`）。[OpSpec.irreversibleDelete]
/// 按它认 `POST` 写法的删除；命中它却声明成只读的操作过不了 [validateOpSpec]。
final RegExp kDeletionOpId = RegExp(
  r'\.([a-z0-9]+-)*(delete|remove|clear|purge|discard|forget|revoke|uninstall'
  r'|erase|wipe)(-[a-z0-9]+)*$',
);

/// 能装下一个地址 / 路径的参数类型（布尔 / 数字装不下，不管名字）。
const Set<OpParamType> _addressCapableTypes = <OpParamType>{
  OpParamType.string,
  OpParamType.stringList,
  OpParamType.object,
  OpParamType.objectList,
};

/// [spec] 的参数按「线上收的名字」索引：每个参数的正式名与旧名（[OpParam.legacyNames]）
/// 都指向它自己。这是参数名唯一的**唯一**判据：同一条声明里正式名 + 旧名必须全局唯一
/// （含 `inPath` 参数），撞名抛 [ArgumentError]——[validateOpSpec]（登记期）与
/// [OpArgs.parse]（每次调用）都经这里建表，旧名盖掉别的参数的静默覆盖写不出来。
Map<String, OpParam> opParamsByWireName(OpSpec spec) {
  final Map<String, OpParam> byName = <String, OpParam>{};
  for (final OpParam p in spec.params) {
    for (final String name in <String>[p.name, ...p.legacyNames]) {
      final OpParam? clash = byName[name];
      if (clash == null) {
        byName[name] = p;
        continue;
      }
      if (name == p.name && clash.name == p.name) {
        throw ArgumentError('${spec.id}：参数 ${p.name} 重复声明');
      }
      throw ArgumentError(
        '${spec.id}：参数名 $name 撞名（${clash.name} 与 ${p.name} 的正式名 / 旧名）',
      );
    }
  }
  return byName;
}

/// [OpSpec] 的构造期约束（见 [OpSpec] 文档）。违反抛 [ArgumentError]。
void validateOpSpec(OpSpec spec) {
  opParamsByWireName(spec);
  final Set<String> aiFeatures = <String>{
    for (final OpAiUse use in spec.aiUses) use.feature,
  };
  if (aiFeatures.length != spec.aiUses.length) {
    throw ArgumentError('${spec.id}：aiUses 里同一个功能只写一次');
  }
  for (final OpParam p in spec.params) {
    if (p.userGate && p.type != OpParamType.boolean) {
      throw ArgumentError('${spec.id}：表态参数 ${p.name} 必须是布尔');
    }
    if (p.httpOnly && p.type != OpParamType.string) {
      throw ArgumentError('${spec.id}：httpOnly 参数 ${p.name} 必须是字符串');
    }
    if (p.min != null &&
        p.type != OpParamType.integer &&
        p.type != OpParamType.number) {
      throw ArgumentError('${spec.id}：只有数字参数能声明下限（${p.name}）');
    }
    if (p.role == OpParamRole.plain &&
        !p.userGate &&
        _addressCapableTypes.contains(p.type) &&
        kAddressParamName.hasMatch(p.name)) {
      throw ArgumentError(
        '${spec.id}：参数 ${p.name} 的名字是地址类，必须显式选语义角色：会去请求它用 '
        'OpParam.remoteUrl（操作先确认）；只发往固定主机用 fixedHostUrl；只存不请求用 '
        'storedAddress；本地条目 / 扩展作品引用用 entityRef',
      );
    }
    // 取值限定在枚举里的参数装不下一个路径，不管名字。
    if (p.role == OpParamRole.plain &&
        !p.userGate &&
        p.enumValues == null &&
        _addressCapableTypes.contains(p.type) &&
        (kLocalPathParamName.hasMatch(p.name) ||
            kLocalPathParamDescription.hasMatch(p.description))) {
      throw ArgumentError(
        '${spec.id}：参数 ${p.name} 的名字 / 说明是本机路径类，必须显式选语义角色：操作往那里'
        '写出或搬入文件用 OpParam.writePath（操作先确认）；只读取 / 只登记用 '
        'OpParam.readPath；app 之后会执行它用 OpParam.execTarget（操作先确认）；'
        '限定在 app 管理的根内的相对路径用 OpParam.scopedPath；'
        '值不是文件系统路径用 entityRef',
      );
    }
    if (p.role == OpParamRole.plain &&
        !p.userGate &&
        p.enumValues == null &&
        _addressCapableTypes.contains(p.type) &&
        kExecTargetParamName.hasMatch(p.name)) {
      throw ArgumentError(
        '${spec.id}：参数 ${p.name} 的名字是程序 / 命令 / 脚本类，必须显式选语义角色：app 之后'
        '会执行它用 OpParam.execTarget（操作先确认）；值不会被执行用 entityRef',
      );
    }
    if (_localPathRoles.contains(p.role) &&
        !_addressCapableTypes.contains(p.type)) {
      throw ArgumentError('${spec.id}：路径角色的参数 ${p.name} 必须是字符串 / 列表 / 对象');
    }
  }
  final Set<String> inPath = <String>{
    for (final OpParam p in spec.params)
      if (p.inPath) p.name,
  };
  final Set<String> segments = spec.pathSegmentNames.toSet();
  if (inPath.length != segments.length || !inPath.containsAll(segments)) {
    throw ArgumentError(
      '${spec.id}：inPath 参数 $inPath 要与 ${spec.pattern} 的 :段 $segments 一致',
    );
  }
  if (!spec.raw &&
      spec.risk == OpRisk.read &&
      kDeletionOpId.hasMatch(spec.id)) {
    throw ArgumentError(
      '${spec.id}：删东西的操作不能是 read：能撤销标 write，不能撤销标 irreversible'
      '（命令行据此要求 --yes）',
    );
  }
  if (spec.deletes && spec.risk != OpRisk.irreversible) {
    throw ArgumentError('${spec.id}：deletes 只标不可恢复的删除（risk: irreversible）');
  }
  if (kCodeInstallOpId.hasMatch(spec.id) && !spec.installsCode) {
    throw ArgumentError(
      '${spec.id}：装扩展 / 插件 / 加扩展仓库是执行不可信代码，必须声明 installsCode: true'
      '（于是必须先确认，D9）',
    );
  }
  if (!spec.needsConfirmation) {
    for (final OpParam p in spec.params) {
      if (p.role == OpParamRole.remoteUrl) {
        throw ArgumentError(
          '${spec.id}：参数 ${p.name} 是会被请求的外部地址（remoteUrl），操作必须先确认'
          '（risk: irreversible，或可撤销写操作 confirm: true）',
        );
      }
    }
    for (final OpParam p in spec.params) {
      if (p.role == OpParamRole.writePath) {
        throw ArgumentError(
          '${spec.id}：参数 ${p.name} 是调用方指定的本机写出位置（writePath），操作必须先确认'
          '（risk: irreversible，或可撤销写操作 confirm: true）',
        );
      }
    }
    for (final OpParam p in spec.params) {
      if (p.role == OpParamRole.execTarget) {
        throw ArgumentError(
          '${spec.id}：参数 ${p.name} 决定 app 之后启动什么程序（execTarget），操作必须先确认'
          '（risk: irreversible，或可撤销写操作 confirm: true）',
        );
      }
    }
    if (spec.installsCode) {
      throw ArgumentError('${spec.id}：装扩展 / 执行不可信代码必须先确认（D9）');
    }
  }
}

/// 一次调用按 [OpSpec] 参数表解析后的参数。
///
/// 是一个 [CtlCall]（原始 body / query / 路径参数原样保留，撤销闭包与旧 handler
/// 照旧能读）。[parse] 当场把全部参数校验、转换完，之后 handler 只用带类型的取值
/// （[text] / [integer] / [boolean] …）——取值不再抛 400。参数对象必须是本操作声明里
/// 的那一个（按对象身份比；两个操作里字面量完全相同的 const 参数是同一个对象，
/// 等价），类型对不上、拿 [requiredText] 读非必填参数、读表态参数都是编程错误，抛
/// [StateError]。
///
/// 表态参数（[OpParam.userGate]）实现读不到：它只由 [enforceGates] 按绑定时声明的
/// [OpGateRule] 在调实现之前判（HTTP、进程内、撤销 / 组合都经同一个 [FushiOp.run]）。
class OpArgs extends CtlCall {
  OpArgs._({
    required this.spec,
    required Map<String, Object?> spread,
    required super.method,
    required super.path,
    super.params,
    super.query,
    super.body,
    super.fromModel,
    super.origin,
    super.ignoredParams,
    super.undoReceipt,
  }) : _spread = spread;

  /// 这次调用的操作声明。
  final OpSpec spec;

  /// `spread` 参数收到的键值（顶层的未声明键）。
  final Map<String, Object?> _spread;

  /// 转换后的参数值（[parse] 时全部算好，按名字记；没给的不在里面）。
  final Map<String, Object> _coerced = <String, Object>{};

  /// 唯一的参数解析入口：按 [spec] 的参数表读 [call] 的路径参数、body（优先）、query，
  /// **当场**校验全部参数——未声明的参数（进程内调用 400 `未知参数：x`；经 HTTP 进来的
  /// 调用记进 [CtlCall.ignoredParams]、告警不拒绝）、必填、类型、枚举、下限、
  /// http(s) 地址。HTTP 直连与进程内调用同一个口径。错误一律 [CtlFailure.badRequest]。
  ///
  /// [typedHandler]：实现用 [OpArgs] 的带类型取值读参数（[OpSpec.bind] 来路）。这时
  /// 字符串参数「空白 = 没给」在这里就定了：必填的字符串给了空白回 400 `x 缺失`。
  /// 旧路径（[OpDescription]）的实现自己读 body、自己定空白算不算数，传 false。调用方
  /// 一般不直接调这里，走 [FushiOp.parse]（它知道自己是哪种来路）。
  ///
  /// 带 `spread` 参数的操作按动态键名读 body，顶层的未声明键归进那个参数，不算未知。
  static OpArgs parse(OpSpec spec, CtlCall call, {required bool typedHandler}) {
    final Map<String, OpParam> declared = <String, OpParam>{
      for (final MapEntry<String, OpParam> e in opParamsByWireName(
        spec,
      ).entries)
        if (!e.value.inPath) e.key: e.value,
    };
    for (final OpParam p in spec.params) {
      for (final String legacy in p.legacyNames) {
        if (_given(call, p.name) && _given(call, legacy)) {
          throw CtlFailure.badRequest(
            'give either ${p.name} or $legacy (legacy alias), not both',
          );
        }
      }
    }
    final OpParam? spread = spec.params
        .where((OpParam p) => p.spread)
        .firstOrNull;
    final Map<String, Object?> spreadValues = <String, Object?>{};
    for (final String key in <String>{...call.body.keys, ...call.query.keys}) {
      if (declared.containsKey(key)) continue;
      if (spread == null) {
        final List<String>? ignored = call.ignoredParams;
        if (ignored == null) throw CtlFailure.badRequest('未知参数：$key');
        ignored.add(key);
        continue;
      }
      spreadValues[key] = call.body[key] ?? call.query[key];
    }
    final OpArgs args = OpArgs._(
      spec: spec,
      spread: spreadValues,
      method: call.method,
      path: call.path,
      params: call.params,
      query: call.query,
      body: call.body,
      fromModel: call.fromModel,
      origin: call.origin,
      ignoredParams: call.ignoredParams,
      undoReceipt: call.undoReceipt,
    );
    for (final OpParam param in spec.params) {
      final Object? raw = args._raw(param);
      final bool given =
          raw != null &&
          !(typedHandler &&
              param.type == OpParamType.string &&
              !param.blankIsValue &&
              '$raw'.trim().isEmpty);
      if (!given) {
        if (param.required) throw CtlFailure.badRequest('${param.name} 缺失');
        continue;
      }
      args._coerced[param.name] = coerceOpParam(param, raw);
    }
    // 取值门排在全部参数的形状校验之后：参数写错的 400 先于「这个值模型不许给」。
    if (call.fromModel) {
      for (final OpParam param in spec.params) {
        final Object? value = args._coerced[param.name];
        final CtlFailure? refused = value is String
            ? param.modelGuard?.call(value)
            : null;
        if (refused != null) throw refused;
      }
    }
    return args;
  }

  /// 给了的非表态、非路径参数转换后的值，按名字。实现要把参数整份交给另一层
  /// （服务端操作把调用交给 admin 端点的实现）时用它，而不是 [body]：[body] 里是调用方
  /// 写的原始值（模型常把布尔 / 整数写成字符串），这里是按声明转换过的。
  Map<String, Object?> get declaredValues => <String, Object?>{
    for (final OpParam p in spec.params)
      if (!p.userGate &&
          !p.inPath &&
          !kAiRouteParams.contains(p) &&
          _coerced.containsKey(p.name))
        p.name: _coerced[p.name],
  };

  /// 进程内直接调另一个已迁到 [OpSpec] 的操作（撤销、组合操作）时拼原始调用：路径
  /// 参数代入 [OpSpec.pattern]，其余进 body，再走 [parse]（调用方是本仓代码，写错参数
  /// 名立刻炸）。
  static OpArgs direct(
    OpSpec spec, {
    Map<String, String> pathArgs = const <String, String>{},
    Map<String, Object?> body = const <String, Object?>{},
  }) => parse(
    spec,
    CtlCall(
      method: spec.method,
      path: spec.fillPath(pathArgs),
      params: pathArgs,
      body: body,
    ),
    typedHandler: true,
  );

  /// [param] 的原始值：路径段、`spread` 收到的键值、body（优先）或 query；没给
  /// [OpParam.name] 时按旧名（[OpParam.legacyNames]）找。
  Object? _raw(OpParam param) {
    if (param.inPath) return params[param.name];
    if (param.spread) return _spread.isEmpty ? null : _spread;
    for (final String name in <String>[param.name, ...param.legacyNames]) {
      final Object? value = body[name] ?? query[name];
      if (value != null) return value;
    }
    return null;
  }

  /// [call] 的 body 或 query 里给了 [name]（值不为 null）。
  static bool _given(CtlCall call, String name) =>
      call.body[name] != null || call.query[name] != null;

  Object? _value(OpParam param, Set<OpParamType> types) {
    if (!spec.params.any((OpParam p) => identical(p, param))) {
      throw StateError('${spec.id} 没有声明参数 ${param.name}（传的是别的操作的参数对象？）');
    }
    if (!types.contains(param.type)) {
      throw StateError('${spec.id}：参数 ${param.name} 是 ${param.type.name}');
    }
    if (param.userGate) {
      throw StateError(
        '${spec.id}：${param.name} 是表态参数，实现不读它——绑定时用 OpGateRule 声明规则',
      );
    }
    return _coerced[param.name];
  }

  String? _trimmed(OpParam param) {
    final Object? raw = _value(param, const <OpParamType>{OpParamType.string});
    if (raw == null) return null;
    final String trimmed = (raw as String).trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// 字符串参数（去首尾空白，空白视为没给）。
  String? text(OpParam param) => _trimmed(param);

  /// 必填的字符串参数（去首尾空白）。缺失 / 空白已在 [parse] 回过 400，这里一定有值；
  /// [param] 没声明必填是编程错误。
  String requiredText(OpParam param) {
    if (!param.required) {
      throw StateError('${spec.id}：${param.name} 没声明必填，用 text() 读');
    }
    return _trimmed(param)!;
  }

  /// 字符串参数原值（不去空白；正文类参数用）。
  String? rawText(OpParam param) =>
      _value(param, const <OpParamType>{OpParamType.string}) as String?;

  int? integer(OpParam param) =>
      _value(param, const <OpParamType>{OpParamType.integer}) as int?;

  num? number(OpParam param) =>
      _value(param, const <OpParamType>{OpParamType.number}) as num?;

  bool? boolean(OpParam param) =>
      _value(param, const <OpParamType>{OpParamType.boolean}) as bool?;

  /// 按绑定时声明的规则判表态参数（[FushiOp.run] 在调实现之前调）：需要表态而没给 →
  /// 抛那条规则的拒绝；给了 → 先做完「表态后做什么」。实现拿不到表态参数的值。
  Future<void> enforceGates(Map<OpParam, OpGateRule> rules) async {
    for (final MapEntry<OpParam, OpGateRule> entry in rules.entries) {
      final OpParam param = entry.key;
      if (!param.userGate ||
          !spec.params.any((OpParam p) => identical(p, param))) {
        throw StateError('${spec.id} 没有表态参数 ${param.name}');
      }
      final OpGateRule rule = entry.value;
      if (rule.modelOnly && !fromModel) continue;
      if (!(rule.needed?.call() ?? true)) continue;
      if (!(rule.neededFor?.call(this) ?? true)) continue;
      if (_coerced[param.name] != true) throw rule.refusal();
      await rule.onGranted?.call();
    }
  }

  /// 字符串数组（去空白、丢空项；缺省为空表）。
  List<String> strings(OpParam param) {
    final Object? raw = _value(param, const <OpParamType>{
      OpParamType.stringList,
    });
    if (raw == null) return const <String>[];
    return <String>[
      for (final String item in raw as List<String>)
        if (item.trim().isNotEmpty) item.trim(),
    ];
  }

  Map<String, Object?>? object(OpParam param) =>
      _value(param, const <OpParamType>{OpParamType.object})
          as Map<String, Object?>?;

  List<Map<String, Object?>>? objects(OpParam param) =>
      _value(param, const <OpParamType>{OpParamType.objectList})
          as List<Map<String, Object?>>?;
}

/// 把一个原始值按 [param] 的声明转换并校验——唯一的一份实现，所有调用面同一个口径：
/// 类型（`1.5` 不是整数）、枚举、数字下限（[OpParam.min]）、http(s) 地址
/// （[OpParam.httpOnly]，空白不查——空白是「没给」）。错误回 [CtlFailure.badRequest]，
/// 文案都带参数名。
Object coerceOpParam(OpParam param, Object value) {
  switch (param.type) {
    case OpParamType.string:
      final String text = value is String ? value : '$value';
      final List<String>? allowed = param.enumValues;
      if (allowed != null && !allowed.contains(text)) {
        throw CtlFailure.badRequest('${param.name} 只能是 ${allowed.join(' / ')}');
      }
      final String trimmed = text.trim();
      if (param.httpOnly && trimmed.isNotEmpty && !isHttpUrl(trimmed)) {
        throw CtlFailure.badRequest('${param.name} 只认 http(s) 地址：$trimmed');
      }
      return text;
    case OpParamType.integer:
      final int? parsed = value is int
          ? value
          : value is num
          // 非有限数（JSON 里的 1e999 解出来是 Infinity）不是整数：`toInt()` 会抛。
          ? (value.isFinite && value == value.roundToDouble()
                ? value.toInt()
                : null)
          : int.tryParse('$value'.trim());
      if (parsed == null) {
        throw CtlFailure.badRequest('${param.name} 必须是整数');
      }
      _requireMin(param, parsed);
      return parsed;
    case OpParamType.number:
      final num? parsed = value is num ? value : num.tryParse('$value'.trim());
      // NaN / Infinity 不是能用的数字（也过不了任何下限比较）。
      if (parsed == null || !parsed.isFinite) {
        throw CtlFailure.badRequest('${param.name} 必须是数字');
      }
      _requireMin(param, parsed);
      return parsed;
    case OpParamType.boolean:
      if (value is bool) return value;
      switch ('$value'.trim().toLowerCase()) {
        case 'true' || '1' || 'yes' || 'on':
          return true;
        case 'false' || '0' || 'no' || 'off':
          return false;
      }
      throw CtlFailure.badRequest('${param.name} 必须是布尔值');
    case OpParamType.stringList:
      if (value is List) {
        return <String>[for (final Object? item in value) '$item'];
      }
      if (value is String) return <String>[value];
      throw CtlFailure.badRequest('${param.name} 必须是字符串数组');
    case OpParamType.object:
      if (value is Map) return Map<String, Object?>.from(value);
      throw CtlFailure.badRequest('${param.name} 必须是对象');
    case OpParamType.objectList:
      if (value is List && value.every((Object? e) => e is Map)) {
        return <Map<String, Object?>>[
          for (final Object? e in value) Map<String, Object?>.from(e! as Map),
        ];
      }
      throw CtlFailure.badRequest('${param.name} 必须是对象数组');
  }
}

/// [OpParam.min]：小于下限回 400。
void _requireMin(OpParam param, num value) {
  final int? min = param.min;
  if (min == null || value >= min) return;
  throw CtlFailure.badRequest(switch (min) {
    1 => '${param.name} 必须为正',
    0 => '${param.name} 不能为负',
    _ => '${param.name} 不能小于 $min',
  });
}

/// http(s) 且有主机的地址——全仓唯一的一份判据（[OpParam.httpOnly]、CLI 本地拦截、
/// app 的 `isPlayableStreamUrl` 都是它）。纯字符串判定，不碰文件系统 / 网络。
bool isHttpUrl(String raw) {
  final Uri? uri = Uri.tryParse(raw.trim());
  if (uri == null) return false;
  final String scheme = uri.scheme.toLowerCase();
  return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
}

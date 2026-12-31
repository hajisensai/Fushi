/// 操作目录（spec `docs/specs/2026-10-26-ai-operations-agent-design.md` §4）：给
/// 控制通道路由加上「给模型 / `fushi_cli op` 看的描述」。
///
/// 一条 [FushiOp] = 稳定 id + 英文说明 + 参数 schema + 风险级 + 撤销 + 现有
/// [CtlRoute]。handler 原样复用路由的（即 UI 按钮背后的同一个方法），这里不写任何
/// 业务逻辑。纯 Dart：app、CLI、服务端都能依赖。
library;

import 'dart:async';
import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ops/op_ai_route.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// 操作的风险级，决定 AI 前端怎么执行（spec §5.2）。
enum OpRisk {
  /// 只读：列表、查询、状态。直接执行。
  read,

  /// 写，且声明了 [FushiOp.undo]：直接执行，执行后带「撤销」。
  write,

  /// 写，但撤销不了（删用户磁盘文件、清扩展数据、执行不可信代码、把数据发给
  /// 已指派 LLM 以外的第三方）：执行前出确认卡片，用户点了才跑。
  irreversible;

  static OpRisk? fromWire(String? value) {
    for (final OpRisk risk in values) {
      if (risk.name == value) return risk;
    }
    return null;
  }
}

/// 参数类型：生成 JSON Schema 的一个子集。
enum OpParamType {
  string('string'),
  integer('integer'),
  number('number'),
  boolean('boolean'),
  stringList('array'),
  object('object'),

  /// 对象数组（如文本处理流水线的步骤列表）。
  objectList('array');

  const OpParamType(this.schemaType);

  final String schemaType;

  static OpParamType? fromWire(String? value) {
    for (final OpParamType type in values) {
      if (type.name == value) return type;
    }
    return null;
  }
}

/// 参数的语义角色：安全属性写在声明里，不靠参数名猜。只是附加元数据——给模型 /
/// MCP 的 JSON schema（[OpParam.toJsonSchema]）与 describe（[OpParam.toJson]）
/// 不变。
enum OpParamRole {
  /// 普通值。
  plain,

  /// 会被请求的外部地址，主机由调用方定（把数据发给已指派 LLM 以外的第三方，
  /// 撤销收不回，spec §5.2）：声明了它的操作必须先确认（[validateOpSpec]）。
  remoteUrl,

  /// 地址，但只发往固定主机（如 `url.probe` 只从 YouTube 地址里取 videoId 拼
  /// `www.youtube.com`）：调用方选不了目的主机。
  fixedHostUrl,

  /// 只存起来 / 只从已存列表里删的地址（书签、仓库表、白名单文本），操作本身不请求它。
  storedAddress,

  /// 本地条目引用（`book:<key>`、关联端点、种子内文件序号、上传清单）或交给已装扩展自己
  /// 解释的作品引用（扩展安装时用户已确认，D9）：不是由调用方定主机的网络地址，也不是本机
  /// 文件系统路径。名字像地址 / 路径（[kAddressParamName] / [kLocalPathParamName]）而值
  /// 两者都不是的参数选它。
  entityRef,

  /// 调用方给的本机路径，操作会往那里**写出 / 搬入**文件（导出 / 备份 / 另存为 / 安装目录 /
  /// 迁移目标）：写到哪由调用方定，数据可能落进同步盘 / 共享目录，用户要先看一眼路径——声明了
  /// 它的操作必须先确认（[validateOpSpec]；可撤销写操作用 `confirm: true`）。
  writePath,

  /// 调用方给的本机路径，操作只**读取**它或把它登记下来（导入文件、封面图、库根文件夹、
  /// 备份包）：不往那个位置写新文件。app 之后会执行它的选 [execTarget]。
  readPath,

  /// 决定 app 之后**启动哪个程序、怎么启动**的值（可执行文件、引擎目录、工作目录、启动
  /// 参数），以及**装着这类值的文件**（Profile 导入）：存下来的那一刻不执行，但之后点一下
  /// 「启动」甚至朗读一句就会跑起来，改掉它等于换掉那个程序。用户要先看到完整的值——声明了它的操作必须先确认（[validateOpSpec]）；
  /// 模型给不了网络共享上的程序（[networkShareNotForModel]）。
  execTarget,

  /// 限定在 app 自己管理的根之内的相对路径（库根内的目标文件夹）：实现保证落不到根外，
  /// 调用方选不了任意位置（对应地址类的 [fixedHostUrl]）。
  scopedPath,
}

/// 指到别的机器上的 Windows 路径：`\\server\share`、`//server/share`，以及绕写法
/// `\\?\UNC\…` / `\??\UNC\…`。两个斜杠开头的一律算（设备命名空间也没有模型用得上的）。
final RegExp _networkSharePath = RegExp(r'^\s*(?:[\\/]{2}|\\\?\?\\)');

/// 要被执行的程序放在网络共享上时，内容由那台机器说了算，确认卡片上看过的路径保证不了
/// 之后跑的还是同一个程序；而且光是检查它存不存在就会带着本机账号去连对方。所以模型给的
/// 直接拒（在出确认卡片、碰文件系统之前）；用户自己在 app / `fushi_cli` 里给的照常。
CtlFailure? networkShareNotForModel(String path) =>
    _networkSharePath.hasMatch(path)
    ? const CtlFailure.rejected(
        'network_share_not_for_model: programs on a network share cannot be '
        'set here; the user can choose it in the app',
      )
    : null;

/// 一个参数。
class OpParam {
  const OpParam(
    this.name,
    this.type, {
    required this.description,
    this.required = false,
    this.enumValues,
    this.userGate = false,
    this.inPath = false,
    this.spread = false,
    this.role = OpParamRole.plain,
    this.httpOnly = false,
    this.min,
    this.blankIsValue = false,
    this.modelGuard,
    this.legacyNames = const <String>[],
  });

  const OpParam.string(
    String name, {
    required String description,
    bool required = false,
    List<String>? enumValues,
    bool inPath = false,
    List<String> legacyNames = const <String>[],
  }) : this(
         name,
         OpParamType.string,
         description: description,
         required: required,
         enumValues: enumValues,
         inPath: inPath,
         legacyNames: legacyNames,
       );

  /// 会被请求的外部地址（[OpParamRole.remoteUrl]）：声明即要求操作先确认。
  /// [httpOnly]：只收 http(s) 且有主机的地址（[OpArgs.parse] 时校验）。
  const OpParam.remoteUrl(
    String name, {
    required String description,
    bool required = false,
    bool httpOnly = false,
  }) : this(
         name,
         OpParamType.string,
         description: description,
         required: required,
         role: OpParamRole.remoteUrl,
         httpOnly: httpOnly,
       );

  /// 只发往固定主机的地址（[OpParamRole.fixedHostUrl]）。
  const OpParam.fixedHostUrl(
    String name, {
    required String description,
    bool required = false,
    bool httpOnly = false,
  }) : this(
         name,
         OpParamType.string,
         description: description,
         required: required,
         role: OpParamRole.fixedHostUrl,
         httpOnly: httpOnly,
       );

  /// 只存不请求的地址（[OpParamRole.storedAddress]）。
  const OpParam.storedAddress(
    String name, {
    required String description,
    bool required = false,
    bool inPath = false,
  }) : this(
         name,
         OpParamType.string,
         description: description,
         required: required,
         inPath: inPath,
         role: OpParamRole.storedAddress,
       );

  /// 本地条目引用 / 扩展作品引用（[OpParamRole.entityRef]）。
  const OpParam.entityRef(
    String name, {
    required String description,
    bool required = false,
    bool inPath = false,
  }) : this(
         name,
         OpParamType.string,
         description: description,
         required: required,
         inPath: inPath,
         role: OpParamRole.entityRef,
       );

  /// 调用方给定的本机写出位置（[OpParamRole.writePath]）：声明即要求操作先确认。
  const OpParam.writePath(
    String name, {
    required String description,
    bool required = false,
  }) : this(
         name,
         OpParamType.string,
         description: description,
         required: required,
         role: OpParamRole.writePath,
       );

  /// 调用方给定、只读取 / 只登记的本机路径（[OpParamRole.readPath]）。[type]：单个路径是
  /// 字符串；一组路径用 [OpParamType.stringList]，「键 → 路径」用 [OpParamType.object]。
  const OpParam.readPath(
    String name, {
    required String description,
    bool required = false,
    OpParamType type = OpParamType.string,
  }) : this(
         name,
         type,
         description: description,
         required: required,
         role: OpParamRole.readPath,
       );

  /// app 之后会执行的程序位置 / 启动方式（[OpParamRole.execTarget]）：声明即要求操作先
  /// 确认，模型给的网络共享路径直接拒。
  const OpParam.execTarget(
    String name, {
    required String description,
    bool required = false,
  }) : this(
         name,
         OpParamType.string,
         description: description,
         required: required,
         role: OpParamRole.execTarget,
         modelGuard: networkShareNotForModel,
       );

  /// 限定在 app 管理的根之内的相对路径（[OpParamRole.scopedPath]）。
  const OpParam.scopedPath(
    String name, {
    required String description,
    bool required = false,
  }) : this(
         name,
         OpParamType.string,
         description: description,
         required: required,
         role: OpParamRole.scopedPath,
       );

  /// [min]：下限（含），小于它回 400。
  const OpParam.integer(
    String name, {
    required String description,
    bool required = false,
    int? min,
  }) : this(
         name,
         OpParamType.integer,
         description: description,
         required: required,
         min: min,
       );

  const OpParam.number(
    String name, {
    required String description,
    bool required = false,
  }) : this(
         name,
         OpParamType.number,
         description: description,
         required: required,
       );

  const OpParam.boolean(
    String name, {
    required String description,
    bool required = false,
  }) : this(
         name,
         OpParamType.boolean,
         description: description,
         required: required,
       );

  const OpParam.stringList(
    String name, {
    required String description,
    bool required = false,
    List<String> legacyNames = const <String>[],
  }) : this(
         name,
         OpParamType.stringList,
         description: description,
         required: required,
         legacyNames: legacyNames,
       );

  /// [spread]：对象里的键值铺进 body 顶层（路由按动态键名读参数时用，如
  /// 设置动作行声明的参数）。
  const OpParam.objectList(
    String name, {
    required String description,
    bool required = false,
  }) : this(
         name,
         OpParamType.objectList,
         description: description,
         required: required,
       );

  const OpParam.object(
    String name, {
    required String description,
    bool required = false,
    bool spread = false,
  }) : this(
         name,
         OpParamType.object,
         description: description,
         required: required,
         spread: spread,
       );

  /// 用户表态参数（`confirm` / `yes` / `trustSigner` / `allowInsecure` /
  /// `consentUpload`…）：**从给模型看的 schema 里删掉**，只由 AI 运行时按 §5.2
  /// 填——可逆操作直接注入，不可逆 / 强制确认的只在用户点了确认卡片后注入。
  /// CLI 照旧是用户自己敲的 flag。值恒为布尔 true。
  const OpParam.userGate(String name, {required String description})
    : this(name, OpParamType.boolean, description: description, userGate: true);

  final String name;
  final OpParamType type;
  final String description;
  final bool required;
  final List<String>? enumValues;
  final bool userGate;

  /// 路由模式里的 `:name` 段：调用时代入路径，不进 body。
  final bool inPath;

  /// 对象参数的键值铺进 body 顶层，见 [OpParam.object]。
  final bool spread;

  /// 语义角色（[OpParamRole]）。不进线上 schema。
  final OpParamRole role;

  /// 只收 http(s) 且有主机的地址（[OpArgs.parse] 时校验，错误 400
  /// `name 只认 http(s) 地址：…`）。不进线上 schema。
  final bool httpOnly;

  /// 数字参数的下限（含）：小于它在 [OpArgs.parse] 回 400。不进线上 schema。
  final int? min;

  /// 字符串参数：空串是一个有意义的值（「空 = 跟随默认」这类），不当「没给」。
  /// 用 [OpArgs.rawText] 读。不进线上 schema。
  final bool blankIsValue;

  /// 只约束**模型**发起的调用的取值门（[OpArgs.parse] 在 `fromModel` 时对给了的值
  /// 求值，返回非 null 就以它拒绝）：模型自己拼出来会造成撤销不了的后果、而用户
  /// 亲手给就是用户意图的那类值（如带 tracker 地址的磁力链接）。判据写在参数声明
  /// 上，实现与转发层都不再各判一遍。不进线上 schema。
  final CtlFailure? Function(String value)? modelGuard;

  /// 这个参数上线过的旧名（线上调用方可能还在发）：经 HTTP 或进程内直连调用时，给了
  /// 旧名等于给了 [name]（[OpArgs.parse] 归到 [name] 下，两个都给 400）。只是 wire
  /// 兼容：不进线上 schema、不进操作目录，模型的调用（`OpInvoker.buildCall` 只认
  /// [name]）不收。
  final List<String> legacyNames;

  Map<String, Object?> toJsonSchema() => <String, Object?>{
    'type': type.schemaType,
    'description': description,
    if (type == OpParamType.stringList)
      'items': const <String, Object?>{'type': 'string'},
    if (type == OpParamType.objectList)
      'items': const <String, Object?>{'type': 'object'},
    if (enumValues != null) 'enum': enumValues,
  };

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'type': type.name,
    'description': description,
    if (required) 'required': true,
    if (enumValues != null) 'enum': enumValues,
    if (userGate) 'userGate': true,
    if (inPath) 'inPath': true,
    if (spread) 'spread': true,
  };

  static OpParam fromJson(Map<String, Object?> json) => OpParam(
    json['name'] as String? ?? '',
    OpParamType.fromWire(json['type'] as String?) ?? OpParamType.string,
    description: json['description'] as String? ?? '',
    required: json['required'] == true,
    enumValues: (json['enum'] as List<Object?>?)
        ?.map((Object? e) => '$e')
        .toList(growable: false),
    userGate: json['userGate'] == true,
    inPath: json['inPath'] == true,
    spread: json['spread'] == true,
  );
}

/// 当前能不能用。不可用时带一个短码（`module_disabled` / `store_restricted` /
/// `platform_unsupported` / `not_configured`…）与可选说明。
class OpAvailability {
  const OpAvailability.available()
    : code = null,
      message = null,
      directMessage = null,
      directReply = null;

  /// [code]：稳定短码（[kOpUnavailableDirectReplies] 的键）；[message]：给模型看的
  /// 说明（模块名、能力名）；[directMessage]：HTTP 直连面上回给人看的既有文案。
  const OpAvailability.unavailable(
    String this.code, [
    this.message,
    this.directMessage,
    this.directReply,
  ]);

  final String? code;
  final String? message;
  final String? directMessage;

  /// 这一处声明在 HTTP 直连面上的状态码 / 错误短码，顶替 [kOpUnavailableDirectReplies]
  /// 里按短码查到的那一行（既有路由里同一个短码回过不同状态码的，照原样留着）。
  final ({int status, String? error})? directReply;

  bool get isAvailable => code == null;

  /// 进程内调用器（AI 助手）面的拒绝：一律 422 `rejected`，消息 `code` 或
  /// `code: 说明`——模型按短码判断该不该换别的操作。
  CtlFailure toInvokerFailure() =>
      CtlFailure.rejected('$code${message == null ? '' : ': $message'}');

  /// HTTP 直连面的拒绝：状态码与错误短码按 [kOpUnavailableDirectReplies] 查
  /// （表里没有的短码回 422 `rejected`），文案是声明处给的 [directMessage]。
  CtlFailure toDirectFailure() {
    final ({int status, String? error})? reply =
        directReply ?? kOpUnavailableDirectReplies[code];
    return CtlFailure(
      reply?.status ?? 422,
      reply == null ? 'rejected' : reply.error ?? code!,
      directMessage ?? '$code${message == null ? '' : ': $message'}',
    );
  }
}

/// 不可用短码 → HTTP 直连面的状态码与错误短码（`error` 字段；null = 就用不可用短码
/// 本身）。这张表是 HTTP 面的既有线上契约：模块关闭、存储只读是 422 `rejected`，
/// 本平台 / 本构建没有这项能力（含上架合规裁掉的）是 501 `unsupported`，联网搜索的
/// 两种把短码放在 `error` 字段里。进程内调用器面的形状在
/// [OpAvailability.toInvokerFailure]，两张表各自独立。新短码不登记就是 422 `rejected`。
const Map<String, ({int status, String? error})> kOpUnavailableDirectReplies =
    <String, ({int status, String? error})>{
      'module_disabled': (status: 422, error: 'rejected'),
      'readonly': (status: 422, error: 'rejected'),
      'platform_unsupported': (status: 501, error: 'unsupported'),
      'store_restricted': (status: 501, error: 'unsupported'),
      'no_search_backend': (status: 422, error: null),
      'web_search_off': (status: 422, error: null),
    };

/// 撤销的结果。
enum OpUndoStatus {
  /// 已撤销，状态回到执行前。
  done,

  /// 执行之后又被手动改过：不覆盖用户的修改，跳过（spec §5.3）。
  superseded,

  /// 部分撤销：没被动过的部分回到执行前，之后又被改过的部分保留现值（[OpUndoOutcome.message] 列出是哪些）。
  partial,

  /// 撤销失败（对象已不存在等）。
  failed,
}

class OpUndoOutcome {
  const OpUndoOutcome.done([this.message]) : status = OpUndoStatus.done;
  const OpUndoOutcome.superseded([this.message])
    : status = OpUndoStatus.superseded;
  const OpUndoOutcome.failed([this.message]) : status = OpUndoStatus.failed;
  const OpUndoOutcome.partial([this.message]) : status = OpUndoStatus.partial;

  final OpUndoStatus status;
  final String? message;
}

/// 一次执行留下的撤销载荷：可 JSON 编码，持久化进本机 `ai_agent_actions`，
/// 过了会话、重启 app 也能按 [FushiOp.undo] 的 [OpUndo.revert] 撤销。
class OpUndoRecord {
  const OpUndoRecord({
    required this.payload,
    this.before,
    this.after,
    this.userConfirmed = false,
  }) : _fields = null;

  OpUndoRecord._scoped(OpUndoRecord source, Set<String> fields)
    : payload = source.payload,
      before = source.before,
      after = source.after,
      userConfirmed = source.userConfirmed,
      _fields = fields;

  static const String _fieldKey = '_fushiUndoFields';
  final Set<String>? _fields;

  /// CLI、应用与无头服务器使用同一存储格式。保留域载荷原有形状；
  /// 额外记录本次写入的权限上限，升级后的操作不能借旧记录改新增字段。
  Map<String, Object?> get storagePayload {
    final Set<String>? fields = _fields;
    if (fields == null) throw StateError('须通过 OpUndo.record 生成持久化凭据');
    return <String, Object?>{...payload, _fieldKey: fields.toList()..sort()};
  }

  final Map<String, Object?> payload;

  /// 给人看的「改前 → 改后」（对话里与操作记录页显示）。可空。
  final String? before;
  final String? after;

  /// 执行途中 app 弹过确认、用户点了同意：操作记录据此记「经你确认」。
  final bool userConfirmed;
}

/// 由持有数据的后端实现的条件还原。必须在同一事务、领域写锁内或通过版本化命令
/// 比较并写入，只恢复 [ownedFields] 与本次实际修改字段的交集。载荷来自历史记录，
/// 不能决定本操作拥有的字段。比较失败时返回 [OpUndoOutcome.superseded]。
abstract interface class ConditionalRestore {
  const factory ConditionalRestore(
    Future<OpUndoOutcome> Function(
      Map<String, Object?> payload,
      Set<String> ownedFields,
    )
    restoreIfCurrent,
  ) = _CallbackRestore;

  Future<OpUndoOutcome> restoreIfCurrent(
    Map<String, Object?> payload,
    Set<String> ownedFields,
  );
}

final class _CallbackRestore implements ConditionalRestore {
  const _CallbackRestore(this._restore);

  final Future<OpUndoOutcome> Function(
    Map<String, Object?> payload,
    Set<String> ownedFields,
  )
  _restore;

  @override
  Future<OpUndoOutcome> restoreIfCurrent(
    Map<String, Object?> payload,
    Set<String> ownedFields,
  ) => _restore(payload, ownedFields);
}

/// 将正向写入与本次撤销凭据绑定，如在事务内捕获该次写入的版本。
typedef OpUndoAroundRun =
    Future<Object?> Function(
      Future<Object?> Function() run,
      Map<String, Object?> before,
    );

/// 可撤销写操作的撤销声明。捕获和记账仅负责生成可持久化的凭据；
/// [revert] 只能将凭据交给后端 [restore]，不得额外发起查询或调用写路由。
final class OpUndo {
  OpUndo({
    this.capture,
    this.aroundRun,
    required OpUndoRecord Function(OpArgs, Map<String, Object?>, Object?)
    record,
    this.affectedFields,
    required Set<String> ownedFields,
    required this.restore,
  }) : _record = record,
       ownedFields = Set<String>.unmodifiable(ownedFields) {
    if (this.ownedFields.isEmpty ||
        this.ownedFields.any(
          (String field) => field.trim().isEmpty || field == '*',
        )) {
      throw ArgumentError.value(ownedFields, 'ownedFields', '必须明确声明本操作拥有的字段');
    }
  }

  final Set<String> ownedFields;
  final ConditionalRestore restore;
  final OpUndoAroundRun? aroundRun;
  final Future<Map<String, Object?>> Function(OpArgs call)? capture;
  final OpUndoRecord Function(
    OpArgs call,
    Map<String, Object?> before,
    Object? result,
  )
  _record;

  /// 同一个操作按结果走不同分支时，从执行回执提取真正改过的字段。
  final Set<String> Function(Map<String, Object?> payload)? affectedFields;

  OpUndoRecord record(
    OpArgs call,
    Map<String, Object?> before,
    Object? result,
  ) {
    final OpUndoRecord receipt = _record(call, before, result);
    final Set<String> fields =
        affectedFields?.call(receipt.payload) ?? ownedFields;
    if (!ownedFields.containsAll(fields) ||
        receipt.payload.containsKey(OpUndoRecord._fieldKey)) {
      throw StateError('撤销凭据包含未声明字段或保留键');
    }
    return OpUndoRecord._scoped(receipt, Set<String>.unmodifiable(fields));
  }

  /// 撤销是用户对既有改动的反悔，不是新的一次外部 AI 操作：不受 AI 选择约束。
  Future<OpUndoOutcome> revert(Map<String, Object?> payload) =>
      AiCallContext.reverting(() => _revert(payload));

  Future<OpUndoOutcome> _revert(Map<String, Object?> payload) async {
    try {
      final Map<String, Object?> data = Map<String, Object?>.of(payload);
      final bool scoped = data.containsKey(OpUndoRecord._fieldKey);
      final Object? raw = data.remove(OpUndoRecord._fieldKey);
      // 范围只能收窄。先只凭记账时冻结的范围键拒绝越权记录：[affectedFields] 要解析
      // 域载荷（旧载荷换算、实体种类等），越权记录不得走到那一步。
      // 旧记录无此键，仍由各存储的既有凭据和 CAS 作最终核验。
      if (scoped &&
          (raw is! List ||
              raw.any(
                (Object? value) =>
                    value is! String || !ownedFields.contains(value),
              ))) {
        return const OpUndoOutcome.superseded('历史凭据超出本操作声明的字段范围');
      }
      final Set<String> requiredFields =
          affectedFields?.call(data) ?? ownedFields;
      if (!ownedFields.containsAll(requiredFields)) {
        return const OpUndoOutcome.superseded();
      }
      if (scoped && !(raw! as List).toSet().containsAll(requiredFields)) {
        return const OpUndoOutcome.superseded('历史凭据未覆盖本次还原所需字段');
      }
      if (requiredFields.isEmpty) {
        // 「这次什么都没改」只有记账时冻结的字段范围能证明。升级前的记录没有范围键，
        // 载荷里读不出改动可能只是那一代的形状不同：不能据此报「已撤销」。
        return scoped
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded(kOpUndoLegacyCredentialMessage);
      }
      return await restore.restoreIfCurrent(
        data,
        Set<String>.unmodifiable(requiredFields),
      );
    } on CtlFailure catch (failure) {
      return failure.status == 404
          ? OpUndoOutcome.superseded(failure.message)
          : OpUndoOutcome.failed(failure.message ?? failure.code);
    }
  }
}

/// 升级前的操作记录（条件撤销之前写下的载荷，没有字段范围键和写入凭据）读不出这次
/// 改了什么时的说明，见 [OpUndo.revert]。
const String kOpUndoLegacyCredentialMessage =
    '这条记录是升级前的版本记下的，没有条件撤销所需的凭据，不能撤销（当前状态保持不变）';

/// 长任务的一次状态读数（[FushiOp.taskStatus]）。
class OpTaskStatus {
  const OpTaskStatus({
    required this.terminal,
    this.succeeded = false,
    this.summary,
    this.data,
  });

  /// 任务已结束（成功、失败或被取消）。
  final bool terminal;

  /// 结束且成功。
  final bool succeeded;

  /// 给人看的一句话（可空）。
  final String? summary;

  /// 可 JSON 编码的原始状态（交给模型前包进不可信数据块）。
  final Object? data;

  Map<String, Object?> toJson() => <String, Object?>{
    'terminal': terminal,
    'succeeded': succeeded,
    if (summary != null) 'summary': summary,
    if (data != null) 'data': data,
  };
}

/// 可序列化的操作描述：`fushi_cli op ls/describe` 与 AI 工具 schema 都由它生成。
class FushiOpSpec {
  const FushiOpSpec({
    required this.id,
    required this.summary,
    required this.method,
    required this.pattern,
    this.params = const <OpParam>[],
    this.risk = OpRisk.read,
    this.longRunning = false,
    this.needsUi = false,
    this.confirm = false,
    this.undoable = false,
    this.inProcessOnly = false,
    this.sensitiveResult = false,
    this.aiFeatures = const <String, OpAiRole>{},
  });

  /// 点分域名（`video.subtitle.search`），稳定，可做持久化 key。
  final String id;

  /// 给模型和 `op ls` 用的英文一句话。
  final String summary;

  final String method;
  final String pattern;
  final List<OpParam> params;
  final OpRisk risk;

  /// 返回 taskId，进度经 `task.get` / `task.wait`。
  final bool longRunning;

  /// 要弹 app 内对话框或候选（AI 页能满足，CLI 需显式参数）。
  final bool needsUi;

  /// 即使可撤销也必须先出确认卡片（装扩展，spec D9）。
  final bool confirm;

  final bool undoable;

  /// 只在进程内有意义（`ui.ask_choice`、`nav.open`）：不进 HTTP / CLI。
  final bool inProcessOnly;

  /// 结果含一次性凭据（配对票据等）：AI 前端只给用户看，不交给模型。
  final bool sensitiveResult;

  /// 用到的 AI 功能（键 → 角色，见 [OpAiUse]）。
  final Map<String, OpAiRole> aiFeatures;

  /// AI 执行前要不要用户点确认：不可逆，或声明了强制确认。
  bool get needsConfirmation => risk == OpRisk.irreversible || confirm;

  Iterable<OpParam> get modelParams => params.where((OpParam p) => !p.userGate);

  Iterable<OpParam> get gateParams => params.where((OpParam p) => p.userGate);

  /// 给模型看的 JSON Schema：**不含** [OpParam.userGate] 参数。
  ///
  /// [aiRoute] 为 false 时去掉「AI 由谁做」两个参数：内置助手不受选择约束，填了也没用。
  Map<String, Object?> modelSchema({bool aiRoute = true}) {
    final List<OpParam> shown = <OpParam>[
      for (final OpParam p in modelParams)
        if (aiRoute || aiFeatures.isEmpty || !_isAiRouteParam(p)) p,
    ];
    return <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        for (final OpParam p in shown) p.name: p.toJsonSchema(),
      },
      'required': <String>[
        for (final OpParam p in shown)
          if (p.required) p.name,
      ],
    };
  }

  static bool _isAiRouteParam(OpParam param) =>
      kAiRouteParams.any((OpParam p) => p.name == param.name);

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'summary': summary,
    'method': method,
    'path': pattern,
    'risk': risk.name,
    if (longRunning) 'longRunning': true,
    if (needsUi) 'needsUi': true,
    if (confirm) 'confirm': true,
    if (undoable) 'undoable': true,
    if (inProcessOnly) 'inProcessOnly': true,
    if (sensitiveResult) 'sensitiveResult': true,
    if (aiFeatures.isNotEmpty)
      'ai': <Map<String, Object?>>[
        for (final MapEntry<String, OpAiRole> e in aiFeatures.entries)
          <String, Object?>{'feature': e.key, 'role': e.value.name},
      ],
    'params': <Map<String, Object?>>[
      for (final OpParam p in params) p.toJson(),
    ],
  };

  static FushiOpSpec fromJson(Map<String, Object?> json) => FushiOpSpec(
    id: json['id'] as String? ?? '',
    summary: json['summary'] as String? ?? '',
    method: json['method'] as String? ?? 'GET',
    pattern: json['path'] as String? ?? '',
    risk: OpRisk.fromWire(json['risk'] as String?) ?? OpRisk.read,
    longRunning: json['longRunning'] == true,
    needsUi: json['needsUi'] == true,
    confirm: json['confirm'] == true,
    undoable: json['undoable'] == true,
    inProcessOnly: json['inProcessOnly'] == true,
    sensitiveResult: json['sensitiveResult'] == true,
    aiFeatures: <String, OpAiRole>{
      for (final Object? use in (json['ai'] as List<Object?>? ?? const []))
        if (use is Map && use['feature'] is String)
          use['feature']! as String:
              OpAiRole.values.asNameMap()[use['role']] ?? OpAiRole.assist,
    },
    params: <OpParam>[
      for (final Object? p in (json['params'] as List<Object?>? ?? const []))
        if (p is Map<String, Object?>) OpParam.fromJson(p),
    ],
  );
}

/// 一条可执行、进操作目录的操作：声明（[decl]）+ 实现 + 可用性 + 撤销。
///
/// 两种来路：
/// - [OpSpec.bind]（[FushiOp.fromSpec]）：声明与实现一处写完，控制通道路由
///   [route] 由它派生，HTTP 直连也经 [OpArgs.parse] 按声明取参数；
/// - 旧路径 [FushiOp.new]：还没迁到 [OpSpec] 的域（经 [OpDescription.bind]）与
///   进程内操作，拿一条现成的 [CtlRoute]，声明由路由的 method / pattern 现拼。
///
/// 两种来路都在构造时跑同一组约束（id 形状、[validateOpSpec]、风险与撤销的对应、
/// [longRunning] 必须带 [taskStatus]），违反抛 [ArgumentError]——描述写错在组目录时就
/// 炸，不靠事后守卫；app 目录与服务端目录（`server.*`）是同一条规则。
///
/// 参数在进实现之前校验完（[parse]）。[OpSpec] 来路的操作，表态参数由 [run] 按
/// [gates] 在调实现之前判，实现读不到它；旧路径的实现直接读 body，这条管不到，由
/// `op_catalog_ratchet_guard_test.dart` 的读源码检查顶着，随旧路径一起只减不增。
class FushiOp {
  /// 旧路径（还没迁到 [OpSpec] 的域、进程内操作）：描述 + 现成路由。
  FushiOp({
    required String id,
    required String summary,
    required CtlRoute route,
    List<OpParam> params = const <OpParam>[],
    OpRisk risk = OpRisk.read,
    bool longRunning = false,
    bool needsUi = false,
    bool confirm = false,
    OpAvailability Function()? availability,
    CtlCallAvailability? availabilityFor,
    OpUndo? undo,
    bool inProcessOnly = false,
    bool sensitiveResult = false,
    bool installsCode = false,
    Future<OpTaskStatus> Function(String taskId)? taskStatus,
    String? Function(Object? result)? taskIdOf,
    bool Function()? consentGranted,
    List<OpAiUse> aiUses = const <OpAiUse>[],
    OpAiRuntime? ai,
  }) : this._(
         OpSpec(
           id: id,
           method: route.method,
           pattern: route.pattern,
           summary: summary,
           params: params,
           aiUses: aiUses,
           risk: risk,
           longRunning: longRunning,
           needsUi: needsUi,
           confirm: confirm,
           sensitiveResult: sensitiveResult,
           installsCode: installsCode,
           requiresReady: route.requiresReady,
           inProcessOnly: inProcessOnly,
         ),
         legacyRoute: route,
         availability: availability,
         availabilityFor: availabilityFor,
         undo: undo,
         taskStatus: taskStatus,
         taskIdOf: taskIdOf,
         consentGranted: consentGranted,
         ai: ai,
       );

  /// 声明 + 实现（[OpSpec.bind]）。
  FushiOp.fromSpec(
    OpSpec decl, {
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
  }) : this._(
         decl,
         run: handler,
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

  FushiOp._(
    this.decl, {
    OpHandler? run,
    CtlRoute? legacyRoute,
    OpAvailability Function()? availability,
    OpAvailability Function()? listingAvailability,
    CtlCallAvailability? availabilityFor,
    this.undo,
    this.taskStatus,
    this.taskIdOf,
    this.consentGranted,
    this.gates = const <OpParam, OpGateRule>{},
    OpAiRuntime? ai,
  }) : _run = run,
       declared = legacyRoute == null {
    _validate();
    route =
        legacyRoute ??
        CtlRoute(
          decl.method,
          decl.pattern,
          (CtlCall call) => _execute(call as OpArgs),
          requiresReady: decl.requiresReady,
          paths: decl.paths,
          op: this,
          // HTTP 直连给的是原始调用：按声明解析（参数错误在这里 400）；进程内调用方
          // 给的已经是按本声明解析好的。
          prepare: (CtlCall call) =>
              call is OpArgs && identical(call.spec, decl) ? call : parse(call),
        );
    if (legacyRoute != null) legacyRoute.bindDecl(decl);
    // 可用性门只声明这一次：接到路由上，由路由的唯一入口（[CtlRoute.invokeWith]）在
    // 调处理器之前执行——HTTP 直连、进程内调用器、撤销 / 组合全走那一个入口。
    if (availability != null ||
        listingAvailability != null ||
        availabilityFor != null) {
      route.bindAvailability(
        availability,
        listing: listingAvailability,
        forCall: availabilityFor,
      );
    }
    if (decl.aiUses.isNotEmpty) {
      route.bindAiUses(OpAiGate(op: id, uses: decl.aiUses, runtime: ai));
    } else if (ai != null) {
      throw ArgumentError('$id：没有声明 aiUses，却给了 OpAiRuntime');
    }
  }

  /// 声明（[OpSpec.bind] 来路的是 const 声明本身；旧路径的由路由现拼）。
  final OpSpec decl;

  /// [OpSpec] 来路的实现；旧路径为 null（实现就是那条手写路由的处理器）。
  final OpHandler? _run;

  /// [OpSpec.bind] 来路（声明与实现同处，实现用 [OpArgs] 的带类型取值）；false =
  /// 旧路径（实现是手写路由的 handler，自己读 body）。
  final bool declared;

  /// 表态参数的规则（[OpSpec.bind] 来路：每个表态参数恰好一条）。
  final Map<OpParam, OpGateRule> gates;

  /// 控制通道路由：[OpSpec] 来路的由声明派生（HTTP 直连经同一个 [parse] 校验参数后
  /// 调同一个 [run]）；旧路径的是传进来的那条。
  late final CtlRoute route;

  /// 按本操作的声明解析并校验一次调用的参数（[OpArgs.parse]）：所有调用面——HTTP
  /// 直连、进程内调用器——都从这里拿 [OpArgs]，进实现之前参数已全部校验完。
  OpArgs parse(CtlCall call) =>
      OpArgs.parse(decl, call, typedHandler: declared);

  String get id => decl.id;
  String get summary => decl.summary;
  List<OpParam> get params => decl.params;
  OpRisk get risk => decl.risk;
  bool get longRunning => decl.longRunning;
  bool get needsUi => decl.needsUi;
  bool get confirm => decl.confirm;
  bool get inProcessOnly => decl.inProcessOnly;
  bool get sensitiveResult => decl.sensitiveResult;

  final OpUndo? undo;

  /// [longRunning] 操作的状态读数：按执行结果里的 taskId 读一次（用现有的状态路由）。
  /// AI 运行时据此轮询，结束后在对话里报告并自动续一轮（spec §6.1）。
  final Future<OpTaskStatus> Function(String taskId)? taskStatus;

  /// 从执行结果里取任务 id；null = 默认取顶层的 `taskId` / `jobId`
  /// （[defaultOpTaskIdOf]）。
  final String? Function(Object? result)? taskIdOf;

  /// 首次确认（长期同意）：返回 true 表示用户已对这条需确认的操作给过一次同意并
  /// 记在本机，AI 助手不再逐次出确认卡（spec §5.2 补「首次确认」）。返回 false /
  /// null 时照 [risk] / [confirm] 确认；用户点了确认后由路由经表态参数记下同意。
  /// 只放宽 AI 助手进程内的确认卡：[FushiOpSpec.needsConfirmation] 仍按静态描述算，
  /// MCP / 远端宿主照旧逐次确认。
  final bool Function()? consentGranted;

  /// 用已解析的参数执行：进程内调用器、撤销、组合操作调它。[args] 必须是按本操作的
  /// 声明解析的。经路由的唯一入口（[CtlRoute.invoke]）：「未就绪」门、可用性门与 HTTP
  /// 直连同一份。
  Future<Object?> run(OpArgs args, {bool ready = true}) {
    if (!identical(args.spec, decl)) {
      // 与入口同一条约定：错误一律以 Future 的错误交出去，不同步抛。
      return Future<Object?>.error(
        StateError('$id：参数是按 ${args.spec.id} 的声明解析的'),
        StackTrace.current,
      );
    }
    return route.invoke(args, ready: ready);
  }

  /// 同 [run]，参数现取，以进程内调用器的身份（[CtlFace.invoker]：不看参数的可用性门
  /// 先于 [args] 执行，见 [CtlRoute.invokeWith]）。
  Future<Object?> runWith(
    FutureOr<OpArgs> Function() args, {
    required bool ready,
    CtlHandlerScope? aroundHandler,
  }) => route.invokeWith(
    () async {
      final OpArgs call = await args();
      if (!identical(call.spec, decl)) {
        throw StateError('$id：参数是按 ${call.spec.id} 的声明解析的');
      }
      return call;
    },
    ready: ready,
    face: CtlFace.invoker,
    aroundHandler: aroundHandler,
  );

  /// [OpSpec] 来路的路由处理器：调实现之前先按 [gates] 判表态参数
  /// （[OpArgs.enforceGates]）——需要用户表态而没给的在这里就拒绝，实现不会被执行。
  Future<Object?> _execute(OpArgs args) async {
    // 没有表态参数的操作不多绕一轮事件循环：实现与调用方在同一个同步段里开始跑。
    if (gates.isNotEmpty) await args.enforceGates(gates);
    return _run!(args);
  }

  /// 此刻是否已有长期同意（见 [consentGranted]）。
  bool get consentAlreadyGranted => consentGranted?.call() ?? false;

  /// 这次执行结果对应的任务 id（没有返回 null）。
  String? taskIdFrom(Object? result) => (taskIdOf ?? defaultOpTaskIdOf)(result);

  /// 此刻的可用性（平台 / 合规 / 模块开关 / 前置条件）。门只有路由上那一份声明
  /// （路由构造处声明的，或本操作构造时绑上去的）：清单与调用器读不看参数的两类门
  /// （[CtlRoute.listedAvailability]）；HTTP 直连面只求值其中的 [CtlRoute.availability]。
  OpAvailability currentAvailability() => route.listedAvailability();

  FushiOpSpec get spec => FushiOpSpec(
    id: id,
    summary: summary,
    method: decl.method,
    pattern: decl.pattern,
    params: params,
    risk: risk,
    longRunning: longRunning,
    needsUi: needsUi,
    confirm: confirm,
    undoable: undo != null,
    inProcessOnly: inProcessOnly,
    sensitiveResult: sensitiveResult,
    aiFeatures: <String, OpAiRole>{
      for (final OpAiUse use in decl.aiUses) use.feature: use.role,
    },
  );

  /// id 进 AI 线上名时把点换成 `__`：形状只许点分小写段（不含下划线）。
  static final RegExp _idShape = RegExp(
    r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9-]*)+$',
  );

  void _validate() {
    if (!_idShape.hasMatch(id)) {
      throw ArgumentError('操作 id 要点分小写：$id');
    }
    if (summary.trim().isEmpty) throw ArgumentError('$id：summary 为空');
    if (decl.raw || !decl.exposeToAgent) {
      throw ArgumentError(
        '$id：${decl.raw ? '原始端点' : '声明了 exposeToAgent: false 的端点'}'
        '不进操作目录（用 OpSpec.${decl.raw ? 'bindRaw' : 'bindRoute'}）',
      );
    }
    validateOpSpec(decl);
    if (longRunning && taskStatus == null) {
      throw ArgumentError(
        '$id：longRunning 操作必须给 taskStatus（按结果里的任务 id 读一次现有的状态'
        '路由，AI 据此轮询、结束后报告并续一轮）；结果里没有任务 id、读不出状态的'
        '后台动作不是 longRunning',
      );
    }
    if (declared) {
      final List<OpParam> gateParams = <OpParam>[
        for (final OpParam p in params)
          if (p.userGate) p,
      ];
      final bool matched =
          gates.length == gateParams.length &&
          gateParams.every(
            (OpParam p) => gates.keys.any((OpParam k) => identical(k, p)),
          );
      if (!matched) {
        throw ArgumentError(
          '$id：每个表态参数都要在 bind 时给一条 OpGateRule（声明了 '
          '${gateParams.map((OpParam p) => p.name).join(' / ')}，规则给了 '
          '${gates.keys.map((OpParam p) => p.name).join(' / ')}）',
        );
      }
    }
    if (risk == OpRisk.read && undo != null) {
      throw ArgumentError('$id：read 操作不该声明撤销');
    }
    if (risk == OpRisk.write && undo == null) {
      throw ArgumentError('$id：写操作必须可撤销（AI 写操作必须可回滚），撤销不了就标 irreversible');
    }
    if (risk == OpRisk.irreversible && undo != null) {
      throw ArgumentError('$id：能撤销就该是 write，不是 irreversible');
    }
  }
}

/// **旧路径**：一条路由的描述，按 `METHOD pattern` 挂到 [CtlRoute] 上（见
/// [OpCatalog.build]）。还没迁到 [OpSpec] 的域才用它；新操作一律写 [OpSpec] 并
/// [OpSpec.bind]（声明与实现同一处，不靠字符串配对）。剩余的旧路径数由
/// `fushi/test/ops/op_catalog_ratchet_guard_test.dart` 只减不增地卡住。
class OpDescription {
  const OpDescription({
    required this.id,
    required this.method,
    required this.pattern,
    required this.summary,
    this.params = const <OpParam>[],
    this.risk = OpRisk.read,
    this.longRunning = false,
    this.needsUi = false,
    this.confirm = false,
    this.availability,
    this.availabilityFor,
    this.undo,
    this.sensitiveResult = false,
    this.installsCode = false,
    this.taskStatus,
    this.taskIdOf,
    this.consentGranted,
    this.aiUses = const <OpAiUse>[],
    this.ai,
  });

  final String id;
  final String method;
  final String pattern;
  final String summary;
  final List<OpParam> params;
  final OpRisk risk;
  final bool longRunning;
  final bool needsUi;
  final bool confirm;
  final OpAvailability Function()? availability;

  /// 要看调用参数才能判的可用性（见 [CtlRoute.availabilityFor]）。
  final CtlCallAvailability? availabilityFor;
  final OpUndo? undo;

  /// 见 [FushiOpSpec.sensitiveResult]。
  final bool sensitiveResult;

  /// 见 [OpSpec.installsCode]。
  final bool installsCode;

  /// 见 [FushiOp.taskStatus]。
  final Future<OpTaskStatus> Function(String taskId)? taskStatus;

  /// 见 [FushiOp.taskIdOf]。
  final String? Function(Object? result)? taskIdOf;

  /// 见 [FushiOp.consentGranted]。
  final bool Function()? consentGranted;

  /// 见 [OpSpec.aiUses]。
  final List<OpAiUse> aiUses;

  /// 见 [OpAiRuntime]。
  final OpAiRuntime? ai;

  String get routeKey => '$method $pattern';

  FushiOp bind(CtlRoute route) => FushiOp(
    id: id,
    summary: summary,
    route: route,
    params: params,
    risk: risk,
    longRunning: longRunning,
    needsUi: needsUi,
    confirm: confirm,
    availability: availability,
    availabilityFor: availabilityFor,
    undo: undo,
    sensitiveResult: sensitiveResult,
    installsCode: installsCode,
    taskStatus: taskStatus,
    taskIdOf: taskIdOf,
    consentGranted: consentGranted,
    aiUses: aiUses,
    ai: ai,
  );
}

/// 默认的任务 id 提取：结果顶层的 `taskId`，其次 `jobId`。
String? defaultOpTaskIdOf(Object? result) {
  if (result is! Map) return null;
  final Object? id = result['taskId'] ?? result['jobId'];
  return id == null ? null : '$id';
}

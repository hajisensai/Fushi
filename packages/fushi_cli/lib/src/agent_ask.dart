/// 一次提问（用户交给 AI 助手的一句话）的下场，以及它过线的形状。
///
/// 三个入口——app 本机界面、命令行 `fushi_cli ai ask`、互联远端界面——对「这句话
/// 有没有送到」必须给同一个答案，所以**判定只写在这里**：[AgentAskState.entered]。
/// host 上的会话（`AgentSession`）是唯一的记账方；命令行与远端界面只读回包里的
/// [kAgentAsksKey]，按同一个枚举解释，不各自从「请求成没成功」「还在不在跑」去猜。
///
/// 过线只增不改：
///
/// ```
/// 请求  ctl `POST /api/admin/ai/agent/ask` 的 body、互联 `{type: text}` 动作
///       各多一个可选的 askId（提问方自己取的随机串，见 [newAgentAskId]）
/// 回包  ctl `GET …/sessions/:id` 与互联快照各多一个
///       asks: [{id, state}]（先问的在前，最多留最近若干条）
/// ```
///
/// 旧对端不认这两个键：不带 askId 的提问照旧处理、不记账；回包里没有 `asks` 的
/// 对端（[AgentAskReport.fromWire] 回 null）按升级前的口径处理。
///
/// 放在本包：命令行是纯 Dart 包、引擎依赖它，两边才用得上同一个定义。
library;

import 'dart:math';

import 'cli_output.dart';

/// 请求里提问 id 的键。
const String kAgentAskIdKey = 'askId';

/// 回包里提问下场表的键。
const String kAgentAsksKey = 'asks';

/// `fushi_cli ai ask` 的退出码：这句话没进对话（EX_TEMPFAIL，可以再说一遍）。与
/// 「进了对话、那一轮里有步骤失败」的 1 分开，脚本能区分「没问成」和「问了没办成」。
const int kAiAskExitNotDelivered = kExitTempFail;

/// 提问 id 的长度上限（进线时超了按参数错误拒绝）。
const int kAgentAskIdMaxLength = 64;

/// 一次提问此刻的下场。过线的短码就是枚举名（[wire]）。
enum AgentAskState {
  /// 接下了，还没进对话：在准备（连接外部工具），或排在长任务结束后的续轮后面。
  queued,

  /// 进了对话，它那一轮正在跑。
  running,

  /// 进了对话，它那一轮已经结束（那一轮怎么停的看条目）。
  delivered,

  /// 没进对话：还没轮到它就被按了停止。
  cancelled,

  /// 没进对话：会话已经关掉。
  disposed,

  /// 没进对话：上一句还没有下场，这一句没接。
  busy,

  /// 没进对话：开始前的准备出了错。
  failed;

  /// 这句话进没进对话——三个入口共用的唯一判定。null = 还没定（[queued]）。
  bool? get entered => switch (this) {
    AgentAskState.queued => null,
    AgentAskState.running || AgentAskState.delivered => true,
    AgentAskState.cancelled ||
    AgentAskState.disposed ||
    AgentAskState.busy ||
    AgentAskState.failed => false,
  };

  /// 还会再变（[queued] → 进对话或作废，[running] → [delivered]）。
  bool get pending =>
      this == AgentAskState.queued || this == AgentAskState.running;

  /// 过线的短码。
  String get wire => name;

  /// [wire] 的逆；不认识的短码（更新的对端）回 null。
  static AgentAskState? fromWire(Object? code) {
    for (final AgentAskState state in values) {
      if (state.name == code) return state;
    }
    return null;
  }
}

/// 提问方给一次提问取的 id：随机串，重发同一次提问时原样再带上，host 按它去重。
String newAgentAskId([Random? random]) {
  final Random source = random ?? Random.secure();
  return 'ask${List<String>.generate(16, (_) => source.nextInt(36).toRadixString(36)).join()}';
}

/// 读进线请求里的提问 id。没带回 null；带了但不是 1～[kAgentAskIdMaxLength] 个
/// 字符的字符串抛 [FormatException]（路由回 400）。
String? parseAgentAskId(Object? raw) {
  if (raw == null) return null;
  if (raw is! String || raw.isEmpty || raw.length > kAgentAskIdMaxLength) {
    throw const FormatException(
      '$kAgentAskIdKey must be a string of 1..$kAgentAskIdMaxLength chars',
    );
  }
  return raw;
}

/// 下场表过线的一行。
Map<String, Object?> agentAskToWire(String id, AgentAskState state) =>
    <String, Object?>{'id': id, 'state': state.wire};

/// 回包里的提问下场表（读的一侧）。
final class AgentAskReport {
  const AgentAskReport._(this._codes);

  /// 读回包里 [kAgentAsksKey] 的值。不是列表（对端是不回报下场的老版本）回 null。
  static AgentAskReport? fromWire(Object? asks) {
    if (asks is! List) return null;
    return AgentAskReport._(<String, Object?>{
      for (final Object? row in asks)
        if (row is Map && row['id'] is String)
          row['id'] as String: row['state'],
    });
  }

  final Map<String, Object?> _codes;

  /// 对端记没记过这次提问。
  bool knows(String id) => _codes.containsKey(id);

  /// 这次提问的下场；对端没记过、或给的是本端不认识的短码时为 null（用 [knows]
  /// 区分两者）。
  AgentAskState? stateOf(String id) => AgentAskState.fromWire(_codes[id]);
}

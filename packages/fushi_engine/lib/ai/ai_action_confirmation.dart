/// 操作记录（`ai_agent_actions.confirmation`）里「这一步有没有经用户确认」的取值。
/// 写记录的各处与操作记录页都用它，不各写字面量。
enum AiActionConfirmation {
  /// 用户在 app 的确认卡片上点了同意。只有这种才写它：操作记录页据此显示「经你确认」。
  user,

  /// app 没弹过确认：可撤销的直接执行，或外部 AI 经命令行 / MCP 声明「用户选了」——
  /// 程序核实不了的声明不能记成用户确认过。
  auto;

  /// 库里存的字符串。
  String get dbValue => name;
}

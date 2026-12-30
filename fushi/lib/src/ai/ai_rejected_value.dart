/// AI 产物过本地校验时没被采用的一处值，和没采用的原因。
///
/// 各 AI 助手的解析器按需收集（传进来的列表为 null 就不收）：应用内 AI 照旧静默丢弃，外部 AI
/// 经操作写回时要看得到哪一处、为什么没被采用。与设计系统无关。
library;

/// 没采用的原因。[wire] 是线上取值。
enum AiRejectReason {
  /// 类型不对（该给数组 / 对象的地方给了别的）。
  wrongType('wrong_type'),

  /// 引用了不存在的字段。
  unknownField('unknown_field'),

  /// 不在允许的取值里（枚举、颜色写法），改用默认值；整块因此不能用时丢掉整块。
  unknownValue('unknown_value'),

  /// 这个位置不允许这样写（如「正面内容」块放在正面）。
  notAllowedHere('not_allowed_here'),

  /// 清理后没有内容了。
  empty('empty'),

  /// 整面不能用：没有任何字段块。
  noFieldBlock('no_field_block'),

  /// 关键词不在原文里。
  notInSource('not_in_source'),

  /// 与前面的重复。
  duplicate('duplicate'),

  /// 超出数量上限。
  tooMany('too_many'),

  /// 与背景的对比度（或背景与明暗模式）不合格，换成能看清的颜色。
  lowContrast('low_contrast');

  const AiRejectReason(this.wire);

  final String wire;
}

/// 一处没被采用的值。
class AiRejectedValue {
  const AiRejectedValue(this.path, this.reason, [this.value]);

  /// 在产物里的位置，如 `front[2].size`、`dark.wordColors[0]`。
  final String path;
  final AiRejectReason reason;

  /// 原值。
  final Object? value;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'reason': reason.wire,
    'value': ?value,
  };
}

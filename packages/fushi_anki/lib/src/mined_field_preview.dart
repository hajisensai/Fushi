/// 落卡前列给用户改的一个卡片字段（浏览器扩展「调整制卡」的「卡片字段」页）。
class MinedFieldPreview {
  const MinedFieldPreview({
    required this.name,
    required this.value,
    required this.generatedAtMining,
    required this.suggested,
  });

  /// 字段名，也是 `MiningRequestOverrides.fieldValues` 的键（Anki 与复习同一口径）。
  final String name;

  /// 照字段映射渲染出的值，与落卡同一条管线；[generatedAtMining] 时是空串。
  final String value;

  /// 制卡时才生成（媒体、出处等，见 `AnkiNoteComposer.isLateBoundTemplate`）：不给手改。
  final bool generatedAtMining;

  /// 用户从没挑过要显示哪些字段时默认显示：释义类字段（与应用内「高级制卡」同一默认）。
  final bool suggested;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'value': value,
    if (generatedAtMining) 'generatedAtMining': true,
    if (suggested) 'suggested': true,
  };
}

/// 一张已有卡片字段以外的信息（拍板台 W_Qgzh5FzV：AI 助手按词查到已有的卡）。
class MinedNoteMeta {
  const MinedNoteMeta({
    this.noteTypeName,
    this.deckNames = const <String>[],
    this.tags = const <String>[],
  });

  final String? noteTypeName;

  /// 这条笔记的卡片所在的牌组全名（同一条笔记的卡可以分在几个牌组）。
  final List<String> deckNames;

  final List<String> tags;
}

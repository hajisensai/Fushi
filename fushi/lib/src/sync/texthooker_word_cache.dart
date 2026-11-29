/// 台词行分词结果缓存（工作台实时台词列表用）。
///
/// 分词是词典引擎 isolate 里的一条命令，build 里拿不到同步结果。过渡表现：**先显示
/// 未分词文本，分词到了再补上**——[wordsFor] 对还没分过的 (id, 文本) 先返回整行
/// 作为一段（各段拼回即原文的不变式照样成立），同时发起分词；结果回来后写进缓存并
/// 调 [onTokenized]（页面 setState 重建一次）。同一 (id, 文本) 只发起一次、只补一次，
/// 之后每次 rebuild 都是同一份分好的词，不会再闪。
///
/// 判据是「id + 文本」而不是只认 id：渐进折叠
/// （[TexthookerService.foldProgressiveLines]）会**复用最早那条的 id 并把文本换成
/// 合并后的整句**，只认 id 的话列表永远停在第一次入缓存的前缀（真机：本句音轨面板
/// 已是「エル・プサイ・コングルゥ」，列表那条还停在「エル・プ」）。
class TexthookerWordCache {
  TexthookerWordCache({
    required Future<List<String>> Function(String text) tokenize,
    required void Function() onTokenized,
    List<String>? Function(String text)? peek,
    int maxEntries = 800,
  }) : _tokenize = tokenize,
       _onTokenized = onTokenized,
       _peek = peek,
       _maxEntries = maxEntries;

  final Future<List<String>> Function(String text) _tokenize;
  final void Function() _onTokenized;

  /// 同步看一眼分词服务的按句缓存：这句刚在别处分过（回看、折叠回同一句）就直接用，
  /// 连「未分词」那一帧都不出现。
  final List<String>? Function(String text)? _peek;
  final int _maxEntries;
  final Map<String, _CachedWords> _cache = <String, _CachedWords>{};

  int get length => _cache.length;

  /// [id] 行、当前文本为 [text] 的分词结果；还没分好时是 `[text]`（未分词的一整段）。
  List<String> wordsFor(String id, String text) {
    final _CachedWords? cached = _cache[id];
    if (cached != null && cached.text == text) return cached.words;
    final List<String>? ready = _peek?.call(text);
    _put(id, _CachedWords(text, ready ?? <String>[text]));
    if (ready == null) _request(id, text);
    return _cache[id]!.words;
  }

  void _put(String id, _CachedWords entry) {
    // 覆盖同 id 旧项时先删再插，保持「最近写入在末尾」的淘汰序。
    _cache.remove(id);
    _cache[id] = entry;
    if (_cache.length > _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  Future<void> _request(String id, String text) async {
    final List<String> words;
    try {
      words = await _tokenize(text);
    } on Object {
      // 分不了词（引擎装不了词典）：这一行保持未分词，错误由引擎那边的调用方报。
      return;
    }
    // 回来时这一行已经换了文本（渐进折叠）或被淘汰：那一份自有它自己的请求。
    if (_cache[id]?.text != text) return;
    _cache[id] = _CachedWords(text, words);
    _onTokenized();
  }
}

class _CachedWords {
  const _CachedWords(this.text, this.words);

  final String text;
  final List<String> words;
}

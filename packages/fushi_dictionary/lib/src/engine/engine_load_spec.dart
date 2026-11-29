// 「引擎应该装哪些词典」的派生值。
//
// 此前它不是一个值，而是挂在每一次词典元数据写入上的副作用：写入不区分「影响装载」
// 与「只影响显示」，也不拿目标集合与已装集合比较——开关、折叠、改显示名都会让下一次
// 查词把 N 本词典整套卸了重装。现在宿主从元数据 + 磁盘算出一份 [EngineLoadSpec]，
// 交给 `FushiDicts.schedule`：与引擎当前（已装 / 在装 / 待装）的那份相等就什么都不做。
library;

/// 一次引擎装载的完整输入（不可变，可比较）。
///
/// 分四桶而不是一张扁平表：装载时每桶走不同的 native 入口（term / freq / pitch /
/// kanji 各有自己的索引）。桶内顺序有意义（term 桶的顺序是引擎的词典优先级）。
class EngineLoadSpec {
  const EngineLoadSpec({
    this.termPaths = const <String>[],
    this.freqPaths = const <String>[],
    this.pitchPaths = const <String>[],
    this.kanjiPaths = const <String>[],
    this.termLanguages = const <String, String>{},
    this.contentStamps = const <String, String>{},
  });

  final List<String> termPaths;
  final List<String> freqPaths;
  final List<String> pitchPaths;
  final List<String> kanjiPaths;

  /// term 词典路径 → 词头语言（引擎据此选变形表）。
  final Map<String, String> termLanguages;

  /// 词典路径 → 内容版本。同名词典重导入后路径不变、字节变了，必须照样重装
  /// （BUG-171）——版本从磁盘派生（记录文件的修改时间 + 大小，见宿主的
  /// `engineContentStampOf`），不进数据库。没给版本的路径只按路径比较。
  final Map<String, String> contentStamps;

  /// 四桶合计的词典数（不去重）。
  int get dictionaryCount =>
      termPaths.length +
      freqPaths.length +
      pitchPaths.length +
      kanjiPaths.length;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EngineLoadSpec &&
          _listEquals(termPaths, other.termPaths) &&
          _listEquals(freqPaths, other.freqPaths) &&
          _listEquals(pitchPaths, other.pitchPaths) &&
          _listEquals(kanjiPaths, other.kanjiPaths) &&
          _mapEquals(termLanguages, other.termLanguages) &&
          _mapEquals(contentStamps, other.contentStamps);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(termPaths),
    Object.hashAll(freqPaths),
    Object.hashAll(pitchPaths),
    Object.hashAll(kanjiPaths),
    _mapHash(termLanguages),
    _mapHash(contentStamps),
  );

  static bool _listEquals(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _mapEquals(Map<String, String> a, Map<String, String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final MapEntry<String, String> e in a.entries) {
      if (b[e.key] != e.value || !b.containsKey(e.key)) return false;
    }
    return true;
  }

  /// 与迭代顺序无关的 map 哈希（[_mapEquals] 不看顺序）。
  static int _mapHash(Map<String, String> m) {
    int h = m.length;
    for (final MapEntry<String, String> e in m.entries) {
      h ^= Object.hash(e.key, e.value);
    }
    return h;
  }
}

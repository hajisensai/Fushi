/// 第一人称叙述的自称（我 / 僕 / I …）与「这一章由谁叙述」。
///
/// 自称是**叙述视角**的属性，不是某个角色的名字：多视角的书里各章叙述者不同、却都
/// 自称「我」。所以自称不进角色的别名（别名是全书范围的身份键，进了就会把后几章的
/// 叙述者并进第一个人），而是随「章 → 叙述者」的指针 [TtsCastPov] 记在选角表上
/// （`TtsCast.pov`），按章解析。
library;

/// 常见的第一人称自称（已归一：去首尾空白、转小写）。只用来把关——模型把自称当成
/// 名字 / 别名交回来时不收；一章里实际用的自称由模型在 `self` 里报，记在
/// [TtsCastPov.words] 上，不靠这张表穷举。
const Set<String> kCastFirstPersonWords = <String>{
  // 日文（「俺 / 余 / 小生」中文也用）
  '私', 'わたし', 'わたくし', 'あたし', 'あたくし', 'ワタシ', 'アタシ',
  '僕', 'ぼく', 'ボク', '俺', 'おれ', 'オレ', '儂', 'わし', 'ワシ',
  '我輩', '吾輩', '拙者', '小生', '妾', 'わらわ', '余', '俺様',
  // 中文
  '我', '咱', '吾', '在下', '本人', '本小姐', '本少爷', '本少爺',
  '本大爷', '本大爺', '老子', '老娘', '鄙人', '我自己',
  // 英文
  'i', 'me', 'myself',
  // 韩文
  '나', '저',
};

String _norm(String word) => word.trim().toLowerCase();

/// [word] 是不是第一人称自称（[kCastFirstPersonWords]）。
bool isCastFirstPersonWord(String word) =>
    kCastFirstPersonWords.contains(_norm(word));

/// 一章的一位第一人称叙述者：[name] = 角色表里的规范名，[words] = 这一章的叙述里
/// 他用来指自己的自称。
class TtsCastPov {
  const TtsCastPov({required this.name, this.words = const <String>[]});

  final String name;
  final List<String> words;

  /// [word] 是不是这位叙述者的自称（本章报上来的，或常见自称）。
  bool says(String word) {
    final String n = _norm(word);
    return kCastFirstPersonWords.contains(n) ||
        words.any((String w) => _norm(w) == n);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'n': name,
    if (words.isNotEmpty) 'w': words,
  };

  static TtsCastPov? fromJson(Object? raw) {
    if (raw is! Map || raw['n'] is! String || (raw['n'] as String).isEmpty) {
      return null;
    }
    final Object? w = raw['w'];
    return TtsCastPov(
      name: raw['n'] as String,
      words: <String>[
        if (w is List)
          for (final Object? v in w)
            if (v is String && v.trim().isNotEmpty) v,
      ],
    );
  }
}

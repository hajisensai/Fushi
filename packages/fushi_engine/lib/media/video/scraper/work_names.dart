import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';

/// 一部作品的名字：回答「名字末尾的裸数字是季号，还是作品名的一部分」（BUG-6452）。
///
/// 刮削核对季号与下载侧读发布名问的是同一件事，只在这里答。答案只看名字，不看文件绑在第几季
/// ——资料可能把两季并成一季，绑定的季号说明不了名字的写法。
class WorkNames {
  /// [main] 是正名，一层一组：前面一层说得出就不看后面的（库里刮到的正名在前，订阅、任务上
  /// 记的在后）。[aliases] 是别名，[normalizedAliases] 是已经归一化过的别名。
  factory WorkNames({
    Iterable<Iterable<String>> main = const <Iterable<String>>[],
    Iterable<String> aliases = const <String>[],
    Iterable<String> normalizedAliases = const <String>[],
  }) => WorkNames._(<Set<String>>[
    for (final Iterable<String> layer in main) _normalized(layer),
  ], _normalized(aliases)..addAll(normalizedAliases));

  const WorkNames._(this._main, this._aliases);

  static const WorkNames none = WorkNames._(<Set<String>>[], <String>{});

  final List<Set<String>> _main;
  final Set<String> _aliases;

  static Set<String> _normalized(Iterable<String> titles) =>
      <String>{...TitleNormalizer.normalizeAll(titles.toList())}..remove('');

  /// [title] 末尾的 [number] 是不是季号：
  ///
  /// - 正名里有带着数字的整串（`Babylon 5`）→ false；
  /// - 正名里有去掉数字的（`Show`）→ true；
  /// - 正名都对不上时看别名，别名里只有其中一种写法就按它；两种都有（续作的叫法常列在整部剧
  ///   的别名里）或都没有 → null，名字说明不了，交给别的证据。
  bool? isSeasonNumber(String title, int number) {
    final [String plain, String numbered] = TitleNormalizer.normalizeAll(
      <String>[title, '$title $number'],
    );
    for (final Set<String> layer in _main) {
      if (layer.contains(numbered)) return false;
      if (layer.contains(plain)) return true;
    }
    final bool aliasIsPlain = _aliases.contains(plain);
    return aliasIsPlain == _aliases.contains(numbered) ? null : aliasIsPlain;
  }

  /// 作品自己的名字是不是以 [number] 结尾。只有编号、没有作品名可对时用。
  bool endsWithNumber(int number) =>
      <String>{for (final Set<String> layer in _main) ...layer, ..._aliases}
          .map((String name) => name.split(' '))
          .where(
            (List<String> words) => words.length > 1 && words.last == '$number',
          )
          .any(
            (List<String> words) =>
                isSeasonNumber(
                  words.sublist(0, words.length - 1).join(' '),
                  number,
                ) ==
                false,
          );
}

import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';

/// 一部作品的名字：回答「名字末尾的裸数字是季号，还是作品名的一部分」（BUG-6452）。
///
/// 刮削核对季号与下载侧读发布名问的是同一件事，只在这里答。答案只看名字，不看文件绑在第几季
/// ——资料可能把两季并成一季，绑定的季号说明不了名字的写法。
class WorkNames {
  /// [main] 是正名，一层一组：前面一层说得出就不看后面的（库里刮到的正名在前，订阅、任务上
  /// 记的在后）。[aliases] 是别名，只用来列出 [headsBefore]，不下结论。
  factory WorkNames({
    Iterable<Iterable<String>> main = const <Iterable<String>>[],
    Iterable<String> aliases = const <String>[],
  }) {
    final List<List<String>> layers = <List<String>>[
      for (final Iterable<String> layer in main) layer.toList(),
    ];
    return WorkNames._(
      <Set<String>>[
        for (final List<String> layer in layers) _normalized(layer),
      ],
      _normalized(aliases),
      <String>[for (final List<String> layer in layers) ...layer],
    );
  }

  const WorkNames._(this._main, this._aliases, this._written);

  static const WorkNames none = WorkNames._(
    <Set<String>>[],
    <String>{},
    <String>[],
  );

  final List<Set<String>> _main;
  final Set<String> _aliases;

  /// 正名原样，见 [mentions]。
  final List<String> _written;

  static Set<String> _normalized(Iterable<String> titles) =>
      <String>{...TitleNormalizer.normalizeAll(titles.toList())}..remove('');

  /// [title] 末尾的 [number] 是不是季号：
  ///
  /// - 正名里有带着数字的整串（`Babylon 5`）→ false；
  /// - 正名里有去掉数字的（`Show`）→ true；
  /// - 正名都对不上 → null。别名说明不了：续作的叫法常列在整部剧的别名里，作品自己的简称也
  ///   常省掉数字，列着哪一种都可能是另一回事。
  bool? isSeasonNumber(String title, int number) {
    final [String plain, String numbered] = TitleNormalizer.normalizeAll(
      <String>[title, '$title $number'],
    );
    for (final Set<String> layer in _main) {
      if (layer.contains(numbered)) return false;
      if (layer.contains(plain)) return true;
    }
    return null;
  }

  /// 正名、别名里以 [number] 结尾的那些，去掉这个数字（已归一化）。
  Iterable<String> headsBefore(int number) sync* {
    for (final Set<String> names in <Set<String>>[..._main, _aliases]) {
      for (final String name in names) {
        final int space = name.lastIndexOf(' ');
        if (space > 0 && name.substring(space + 1) == '$number') {
          yield name.substring(0, space);
        }
      }
    }
  }

  /// 正名里写着 [number] 这个数，不管在哪（`怪獣8号`）。小数的一截不算。
  bool mentions(int number) {
    final RegExp pattern = RegExp('(?<![0-9.])$number(?![0-9]|\\.[0-9])');
    return _written.any(pattern.hasMatch);
  }
}

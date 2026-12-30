import 'package:fushi_compute/fushi_compute.dart'
    show fullwidthAsciiToHalfwidth;
import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/season_marker_parser.dart';

/// 一部作品的正名：回答「文件名里作品名末尾的裸数字是季号，还是作品名的一部分」（BUG-6822）。
///
/// 刮削核对季号与下载侧读发布名问的是同一件事，只在这里答。答案只看正名，不看文件绑在第几季
/// ——资料可能把两季并成一季，绑定的季号说明不了名字的写法；也不看别名——续作的叫法常列在
/// 整部剧的别名里，作品自己的简称又常省掉数字，列着哪一种都可能是另一回事。
class WorkNames {
  /// [main] 是正名，一层一组：前面一层说得出就不看后面的（库里刮到的正名在前，订阅、任务上
  /// 记的在后）。
  WorkNames({Iterable<Iterable<String>> main = const <Iterable<String>>[]})
    : this._(<_Layer>[
        for (final List<String> titles in main.map(
          (Iterable<String> layer) => layer.toList(),
        ))
          (
            titles: <String>{...TitleNormalizer.normalizeAll(titles)}
              ..remove(''),
            numbers: <int>{
              for (final String title in titles) ..._numbersIn(title),
            },
            marks: <int>{
              for (final String title in titles)
                ...detectVideoSeasonsInText(title),
            },
          ),
      ]);

  const WorkNames._(this._layers);

  static const WorkNames none = WorkNames._(<_Layer>[]);

  final List<_Layer> _layers;

  /// [title] 末尾的 [number] 是不是季号：
  ///
  /// - 正名里有带着数字的整串（`Babylon 5`）→ false；
  /// - 正名里有去掉数字的（`Show`）→ true；
  /// - 正名都是别的写法 / 别的语言 → null。只剩 [mentions] 可看，那只是有理由相信，不是核对过。
  bool? isSeasonNumber(String title, int number) {
    final [String plain, String numbered] = TitleNormalizer.normalizeAll(
      <String>[title, '$title $number'],
    );
    for (final _Layer layer in _layers) {
      if (layer.titles.contains(numbered)) return false;
      if (layer.titles.contains(plain)) return true;
    }
    return null;
  }

  /// [title] 就是一个正名。
  bool isTitle(String title) {
    final String normalized = TitleNormalizer.normalize(title);
    return _layers.any((_Layer layer) => layer.titles.contains(normalized));
  }

  /// 正名里写着 [number] 这个数，不管在哪。季标记里的不算。
  ///
  /// 作品名自带的数字译名里一般也在（`巴比伦5号`），续作的编号不会写进整部剧的正名；但也可能只是
  /// 碰巧同一个数（`第2の人生`）。所以能核对的地方（刮削）只当线索，核对不了的（下载）才照它办。
  bool mentions(int number) =>
      _layers.any((_Layer layer) => layer.numbers.contains(number));

  /// 正名说自己是第 [season] 季的：写着这个数，或写着它的季标记（`Show 2nd Season`）。
  bool carries(int season) =>
      mentions(season) ||
      _layers.any((_Layer layer) => layer.marks.contains(season));
}

/// [titles] 已归一化；[numbers] 见 [_numbersIn]；[marks] 是季标记里的数。
typedef _Layer = ({Set<String> titles, Set<int> numbers, Set<int> marks});

/// [title] 里独立的数：半角、全角、汉字（`八号`）、罗马数字。季标记（`第2季` / `2nd Season`）里的
/// 不算；小数、分数的一截（`2.5次元` / `らんま1/2`）、粘着字母的（`3D彼女`）、第几代的（`キン肉マンII世`）、词里的
/// 汉字（`三体`）不是独立的数，也不算。
Set<int> _numbersIn(String title) {
  String text = String.fromCharCodes(
    title.codeUnits.map(fullwidthAsciiToHalfwidth),
  );
  for (final RegExp marker in <RegExp>[...videoSeasonMarkers, _seasonMark]) {
    text = text.replaceAll(marker, ' ');
  }
  return <int>{
    for (final RegExpMatch m in _digits.allMatches(text))
      ?int.tryParse(m.group(0)!),
    for (final RegExpMatch m in _hanNumber.allMatches(text))
      _hanValue(m.group(0)!),
    for (final RegExpMatch m in _romanNumber.allMatches(text))
      _romanValues[m.group(0)!]!,
    for (final RegExpMatch m in _romanSign.allMatches(text))
      (m.group(0)!.codeUnitAt(0) - 0x2160) % 16 + 1,
  };
}

/// [videoSeasonMarkers] 之外的写法：`2期`、`シーズン2`、`第2シーズン`、`2nd シーズン`。
final RegExp _seasonMark = RegExp(
  r'[0-9]+\s*(?:st|nd|rd|th)?\s*(?:[季期]|シーズン)|シーズン\s*[0-9]+',
  caseSensitive: false,
);

final RegExp _digits = RegExp(
  r'(?<![0-9A-Za-z]|[0-9][./,])[0-9]+(?![0-9A-Za-z]|世|[./,][0-9])',
);

const String _han = r'\u4e00-\u9fff';
const String _hanDigits = '一二三四五六七八九十百';

/// 后面跟着「号」，或前后都不是汉字（序数的「第」除外）的才独立成数。
final RegExp _hanNumber = RegExp(
  '(?<![$_hanDigits])[$_hanDigits]+(?=[号號])|'
  '(?<=^|第|[^$_han])[$_hanDigits]+(?![$_han])',
);

int _hanValue(String text) {
  int total = 0;
  int digit = 0;
  for (final String char in text.split('')) {
    final int value = _hanDigits.indexOf(char) + 1;
    if (value < 10) {
      digit = value;
      continue;
    }
    total += (digit == 0 ? 1 : digit) * (char == '百' ? 100 : 10);
    digit = 0;
  }
  return total + digit;
}

/// Ⅰ～Ⅻ、ⅰ～ⅻ。
final RegExp _romanSign = RegExp('[\u2160-\u216b\u2170-\u217b](?!世)');

/// 单独的 I / V / X 多半是字母，不当数。
const Map<String, int> _romanValues = <String, int>{
  'II': 2,
  'III': 3,
  'IV': 4,
  'VI': 6,
  'VII': 7,
  'VIII': 8,
  'IX': 9,
  'XI': 11,
  'XII': 12,
  'XIII': 13,
};

final RegExp _romanNumber = RegExp(
  '(?<![0-9A-Za-z])(?:${_romanValues.keys.join('|')})(?![0-9A-Za-z]|世)',
);

/// 汉字笔顺（拍板台 MrB2IVwbj_）：KanjiVG 数据的版本钉、取字规则与 SVG 解析。
///
/// 数据来源是 KanjiVG（© Ulrich Apel，CC BY-SA 3.0，<https://kanjivg.tagaini.net>）。
/// 卡面上笔顺格的三个渲染端共用这里定的规则：
///
/// - 原生卡面（`srs_kanji_stroke_tiles.dart`）按 [kanjiStrokeChars] 取字、按
///   [parseKanjiVgSvg] 取笔画与序号；
/// - 模板卡面（packages/fushi_anki/templates/fushi_card/back.html 的笔顺脚本）用同一条取字
///   正则（[kKanjiStrokeCharPattern]，守卫 `kanji_strokes_test.dart` 核对模板里是同一串）、
///   同一份 KanjiVG SVG（app 内经卡面虚拟域 [kKanjiVgUrlPath] 由本机数据供给，导出到 Anki
///   后从 [kKanjiVgCdnBase] 按字取）。
///
/// 数据只认 [kKanjiVgRelease] 这一版：本机下载包（`kanji_stroke_library.dart`）与 Anki 端
/// 的 CDN 地址都钉在它上，两边画出来的笔画一致。
library;

import 'package:meta/meta.dart';

/// 钉住的 KanjiVG 发布版本（GitHub release tag）。
const String kKanjiVgRelease = 'r20260714';

/// Anki 端（没有宿主供给数据时）按字取 SVG 的 CDN 前缀（后接 [kanjiVgFileName]）。
const String kKanjiVgCdnBase =
    'https://cdn.jsdelivr.net/gh/KanjiVG/kanjivg@$kKanjiVgRelease/kanji/';

/// 卡面虚拟域上笔顺数据的路径前缀（`https://srs.local/kanjivg/<文件名>`）。
const String kKanjiVgUrlPath = '/kanjivg/';

/// KanjiVG 的画布边长（viewBox `0 0 109 109`）。
const double kKanjiVgCanvas = 109;

/// 取字规则：词条显示文字里属于汉字书写系统（`Script=Han`，含 々 〆）的字，按出现顺序，
/// 重复的字照样各占一格；假名、数字、拉丁字母跳过。模板脚本用同一串（`u` 标志）。
const String kKanjiStrokeCharPattern = r'\p{Script=Han}';

final RegExp _han = RegExp(kKanjiStrokeCharPattern, unicode: true);

/// [text]（词条显示文字，不含注音）里要画笔顺格的字。
List<String> kanjiStrokeChars(String text) => <String>[
  for (final RegExpMatch m in _han.allMatches(text)) m.group(0)!,
];

/// [char] 在 KanjiVG 里的文件名（码位小写十六进制补足 5 位：`平` → `05e73.svg`）。
String kanjiVgFileName(String char) =>
    '${char.runes.first.toRadixString(16).padLeft(5, '0')}.svg';

final RegExp _fileName = RegExp(r'^[0-9a-f]{5}\.svg$');

/// [kanjiVgFileName] 的逆：合法文件名返回对应的字，否则 null（拦截器据此只放行单字文件，
/// 不拼任意路径）。
String? kanjiVgCharOfFileName(String name) {
  if (!_fileName.hasMatch(name)) return null;
  final int code = int.parse(name.substring(0, 5), radix: 16);
  if (code > 0x10FFFF) return null;
  return String.fromCharCode(code);
}

/// 一个笔画序号在画布上的位置（KanjiVG `StrokeNumbers` 组里 `<text>` 的基线起点）。
@immutable
class KanjiStrokeNumber {
  const KanjiStrokeNumber({
    required this.number,
    required this.x,
    required this.y,
  });

  final int number;
  final double x;
  final double y;
}

/// 一个字的笔顺：按书写顺序的笔画路径（SVG path data，画布 [kKanjiVgCanvas]）与序号位置。
@immutable
class KanjiStrokes {
  const KanjiStrokes({
    required this.char,
    required this.paths,
    required this.numbers,
  });

  final String char;

  /// 第 i 项是第 i+1 笔。
  final List<String> paths;

  /// 序号位置，按序号升序；与 [paths] 等长（KanjiVG 缺序号的笔画不画序号）。
  final List<KanjiStrokeNumber> numbers;
}

final RegExp _pathTag = RegExp(r'<path\b[^>]*>');
final RegExp _strokeId = RegExp(r'\bid="kvg:[0-9a-f]+(?:-[A-Za-z]+)?-s(\d+)"');
final RegExp _pathData = RegExp(r'\sd="([^"]+)"');
final RegExp _numberText = RegExp(
  r'<text\b[^>]*transform="matrix\(1 0 0 1 ([-\d.]+) ([-\d.]+)\)"[^>]*>(\d+)</text>',
);

/// 解析一份 KanjiVG SVG。笔画按 id 里的 `-s<序号>` 排序（不依赖元素顺序）；没有笔画时 null。
KanjiStrokes? parseKanjiVgSvg(String char, String svg) {
  final List<(int, String)> strokes = <(int, String)>[];
  for (final Match tag in _pathTag.allMatches(svg)) {
    final String t = tag.group(0)!;
    final Match? id = _strokeId.firstMatch(t);
    final Match? d = _pathData.firstMatch(t);
    if (id == null || d == null) continue;
    strokes.add((int.parse(id.group(1)!), d.group(1)!));
  }
  if (strokes.isEmpty) return null;
  strokes.sort(((int, String) a, (int, String) b) => a.$1.compareTo(b.$1));
  final List<KanjiStrokeNumber> numbers = <KanjiStrokeNumber>[
    for (final Match m in _numberText.allMatches(svg))
      if (double.tryParse(m.group(1)!) case final double x)
        if (double.tryParse(m.group(2)!) case final double y)
          KanjiStrokeNumber(number: int.parse(m.group(3)!), x: x, y: y),
  ]..sort((KanjiStrokeNumber a, KanjiStrokeNumber b) => a.number - b.number);
  return KanjiStrokes(
    char: char,
    paths: <String>[for (final (int, String) s in strokes) s.$2],
    numbers: numbers,
  );
}

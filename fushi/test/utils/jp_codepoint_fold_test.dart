import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart'
    show
        foldWidthCodePoint,
        fullwidthAsciiToHalfwidth,
        halfwidthKatakanaToFullwidth,
        kHalfwidthKatakanaToFullwidth,
        katakanaToHiragana;
import 'package:fushi/src/reader/reader_sentence_audio_relocation_script.dart';
import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// G7：日文归一化码点原语（`hibiki_core` `jp_codepoint_fold.dart`）。
///
/// 三套 normalizer（媒体库搜索 / 视频刮削 TitleNormalizer / 有声书-阅读器
/// AudioTextNormalizer 及其 ReaderPaginationScripts Dart 影子）共用这批原语；
/// 各自策略层行为由各自既有测试锁定。本文件锁两件事：
/// ① 原语本身的码点变换逐字节冻结（参与搜索归一化与 sasayaki 匹配坐标系，
///    输出一变即改变既有匹配/高亮行为）；
/// ② 运行期 reader JS 持有的半角片假名查表副本（`kSentenceAudioRelocationJs` 的
///    `HW_KATA_TO_FW`，跨语言无法引用 Dart 常量）与共享 Dart 表逐项一致（跨语言
///    parity 锁）。
void main() {
  group('fullwidthAsciiToHalfwidth', () {
    test('U+FF01..U+FF5E 整段平移 -0xFEE0', () {
      expect(fullwidthAsciiToHalfwidth('！'.runes.single), '!'.codeUnitAt(0));
      expect(fullwidthAsciiToHalfwidth('Ａ'.runes.single), 'A'.codeUnitAt(0));
      expect(fullwidthAsciiToHalfwidth('ｚ'.runes.single), 'z'.codeUnitAt(0));
      expect(fullwidthAsciiToHalfwidth('０'.runes.single), '0'.codeUnitAt(0));
      expect(fullwidthAsciiToHalfwidth(0xFF5E), 0x7E); // ～ → ~（区间上界）
      expect(fullwidthAsciiToHalfwidth(0xFF01), 0x21); // ！ → !（区间下界）
    });

    test('范围外原样：全角空格 U+3000 / 半角片假名 / ASCII / 假名', () {
      expect(fullwidthAsciiToHalfwidth(0x3000), 0x3000);
      expect(fullwidthAsciiToHalfwidth(0xFF66), 0xFF66); // ｦ 不在本原语范围
      expect(fullwidthAsciiToHalfwidth(0x41), 0x41);
      expect(fullwidthAsciiToHalfwidth(0x30A2), 0x30A2);
    });
  });

  group('katakanaToHiragana', () {
    test('基本区 U+30A1..U+30F6 平移 -0x60', () {
      expect(katakanaToHiragana('ア'.runes.single), 'あ'.runes.single);
      expect(katakanaToHiragana('ァ'.runes.single), 'ぁ'.runes.single); // 下界
      expect(katakanaToHiragana('ヶ'.runes.single), 'ゖ'.runes.single); // 上界
    });

    test('范围外原样：长音符 ー / 平假名 / ヺ(30FA)', () {
      expect(katakanaToHiragana(0x30FC), 0x30FC); // ー 无平假名对应
      expect(katakanaToHiragana('あ'.runes.single), 'あ'.runes.single);
      expect(katakanaToHiragana(0x30FA), 0x30FA); // ヺ 超出基本区上界
    });
  });

  group('halfwidthKatakanaToFullwidth', () {
    test('U+FF66..U+FF9D 查表折叠', () {
      expect(halfwidthKatakanaToFullwidth('ｦ'.runes.single), 'ヲ'.runes.single);
      expect(halfwidthKatakanaToFullwidth('ｶ'.runes.single), 'カ'.runes.single);
      expect(halfwidthKatakanaToFullwidth('ｰ'.runes.single), 'ー'.runes.single);
      expect(halfwidthKatakanaToFullwidth('ﾝ'.runes.single), 'ン'.runes.single);
    });

    test('范围外原样：半角浊点 ﾞ(FF9E)/半浊点 ﾟ(FF9F) 刻意不折叠', () {
      expect(halfwidthKatakanaToFullwidth(0xFF9E), 0xFF9E);
      expect(halfwidthKatakanaToFullwidth(0xFF9F), 0xFF9F);
      expect(halfwidthKatakanaToFullwidth(0x30A2), 0x30A2);
    });

    test('查表恒 56 项（U+FF66..U+FF9D 全覆盖）', () {
      expect(kHalfwidthKatakanaToFullwidth.length, 0xFF9D - 0xFF66 + 1);
    });
  });

  // 运行期 JS 副本住在 `kSentenceAudioRelocationJs`（三种 view mode 共用的句子音频
  // 重定位脚本，`foldCodePoint` 的唯一出处；以前是 reader_pagination_scripts.dart 里
  // 的 `hwKataToFw` 对象属性）。直接读生产常量，而不是按文件路径抠源码：脚本换文件
  // 不会让这把锁失效，副本被删也会当场红。
  group('reader JS 半角片假名查表副本 parity（跨语言锁）', () {
    test('JS 查表与共享 Dart 表逐项一致、基址 0xFF66、foldCodePoint 经它折叠', () {
      const String src = kSentenceAudioRelocationJs;
      expect(
        RegExp(r'var HW_KATA_BASE = 0xFF66;').hasMatch(src),
        isTrue,
        reason: 'JS 查表基址必须是 0xFF66（与 Dart 表索引约定一致）',
      );
      expect(
        src.contains('out = HW_KATA_TO_FW[cp - HW_KATA_BASE]'),
        isTrue,
        reason: 'JS foldCodePoint 的半角片假名腿必须按基址查这张表',
      );
      final RegExpMatch? m = RegExp(
        r'var HW_KATA_TO_FW = \[([0-9xA-Fa-f,\s]+)\];',
      ).firstMatch(src);
      expect(m, isNotNull, reason: '运行期 JS 必须持有半角片假名查表副本');
      final List<int> jsTable = m!
          .group(1)!
          .split(',')
          .map((String e) => e.trim())
          .where((String e) => e.isNotEmpty)
          .map((String e) => int.parse(e))
          .toList();
      expect(
        jsTable,
        kHalfwidthKatakanaToFullwidth,
        reason: 'JS 半角片假名查表必须与 kHalfwidthKatakanaToFullwidth 逐项一致',
      );
    });
  });

  group('foldWidthCodePoint', () {
    test('全角 ASCII → 半角，全角空格 → 半角空格，其余原样', () {
      expect(foldWidthCodePoint('Ａ'.runes.single), 0x41);
      expect(foldWidthCodePoint(0x3000), 0x20);
      expect(foldWidthCodePoint(0xFF76), 0xFF76); // 半角片假名不在宽度折叠里
      expect(foldWidthCodePoint('①'.runes.single), '①'.runes.single); // 不是 NFKC
      expect(foldWidthCodePoint(0x41), 0x41);
    });
  });

  // 按类收口：「全角 ASCII 平移」以前在 17 处各手写一份（有的连全角空格一起折、有的不折，
  // 有的只折数字：`unit - 0xFF10 + 0x30`），完整 NFKC 也曾整张表写进 Dart 源码。现在宽度折叠只在
  // fushi_compute 的 jp_codepoint_fold.dart，完整 NFKC 只在同包的 UnicodeNormalizer（Rust）。
  // 判据按语义（见 [fullwidthShiftOperand]）：平移量 0xFEE0 出现在任何位置、全角 ASCII 区间
  // （U+FF01..U+FF5E）的码点或全角字符字面量的码点当加减操作数、0xFF00 基址配 ±0x20 / 0x21，
  // 都是在手写这个平移；复合赋值、具名常量、换基址都逃不掉。
  test('Dart 源码里不再手写全角 ASCII 平移（对 U+FF01..U+FF5E / 0xFEE0 做加减）', () {
    // WebView 里跑的 JS 调不到 Dart 原语，只能自带一份。
    const Set<String> jsCopies = <String>{
      'fushi/lib/src/reader/reader_sentence_audio_relocation_script.dart',
    };
    const String owner =
        'packages/fushi_compute/lib/src/text/jp_codepoint_fold.dart';
    final List<Directory> scanRoots = <Directory>[
      Directory('../fushi/lib'),
      for (final FileSystemEntity pkg in Directory('../packages').listSync())
        if (pkg is Directory && Directory('${pkg.path}/lib').existsSync())
          Directory('${pkg.path}/lib'),
    ];
    final List<String> offenders = <String>[];
    for (final Directory dir in scanRoots) {
      for (final FileSystemEntity f in dir.listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final String rel = f.path.replaceAll(r'\', '/').substring(3);
        if (rel == owner || jsCopies.contains(rel)) continue;
        if (rel.endsWith('.g.dart')) continue;
        final List<String> lines = maskComments(
          f.readAsStringSync(),
        ).split('\n');
        for (int i = 0; i < lines.length; i++) {
          if (fullwidthShiftOperand(lines[i]) != null) {
            offenders.add('$rel:${i + 1}');
          }
        }
      }
    }
    expect(scanRoots.length, greaterThan(5));
    expect(
      offenders,
      isEmpty,
      reason:
          '全角 ASCII 折半角调 fushi_compute 的 fullwidthAsciiToHalfwidth / '
          'foldWidthCodePoint；要完整 NFKC 调 fushi_compute 的 UnicodeNormalizer。',
    );
  });

  test('平移判据认得各种写法、不误报区间比较', () {
    // 平移量 0xFEE0（65248）：不管是不是加减操作数、是不是复合赋值 / 具名常量。
    expect(fullwidthShiftOperand('c - 0xFEE0'), isNotNull);
    expect(fullwidthShiftOperand('c + 0xfee0'), isNotNull);
    expect(fullwidthShiftOperand('c -= 0xFEE0;'), isNotNull);
    expect(fullwidthShiftOperand('c += 65248;'), isNotNull);
    expect(fullwidthShiftOperand('const int _k = 0xFEE0;'), isNotNull);
    expect(fullwidthShiftOperand('code - 65248'), isNotNull);
    // 全角 ASCII 区间的码点当加减操作数。
    expect(fullwidthShiftOperand('unit - 0xFF10 + 0x30'), isNotNull);
    expect(fullwidthShiftOperand('0xFF21 + (c - 0x41)'), isNotNull);
    expect(fullwidthShiftOperand('c -= 0xFF01;'), isNotNull);
    // 基址写法：0xFF00 配 ±0x20 / 0x21。
    expect(fullwidthShiftOperand('c - 0xFF00 + 0x20'), isNotNull);
    expect(fullwidthShiftOperand('c + 0x21 - 0xff00'), isNotNull);
    expect(fullwidthShiftOperand('c - 65280 + 32'), isNotNull);
    // 拿全角字符字面量的码点当基址。
    expect(fullwidthShiftOperand("c - '！'.codeUnitAt(0) + 0x21"), isNotNull);
    expect(fullwidthShiftOperand('c - "Ａ".runes.first + 0x41'), isNotNull);
    expect(fullwidthShiftOperand("'０'.codeUnitAt(0) + d"), isNotNull);

    expect(fullwidthShiftOperand('if (c >= 0xFF01 && c <= 0xFF5E) {'), isNull);
    expect(fullwidthShiftOperand("if (c == '！'.codeUnitAt(0)) {"), isNull);
    // 半角片假名区（U+FF61..）不是本类。
    expect(fullwidthShiftOperand('c - 0xFF61 + 0x30A1'), isNull);
    expect(fullwidthShiftOperand('x - 0x10'), isNull);
    expect(fullwidthShiftOperand('mask & 0xFF00'), isNull);
    expect(fullwidthShiftOperand('hi = c - 0xFF00;'), isNull);
  });
}

final RegExp _numericLiteral = RegExp(r'\b(0[xX][0-9a-fA-F]+|\d+)\b');

/// 加减操作数位置上的数值字面量：`- 0x..` / `-= 0x..` / `0x.. +`（排除 `++` / `--` / `+=` 的
/// 左操作数）。
final RegExp _additiveOperand = RegExp(
  r'(?:[-+]=?\s*(0[xX][0-9a-fA-F]+|\d+)\b)|'
  r'(?:\b(0[xX][0-9a-fA-F]+|\d+)\s*[-+](?![-+=]))',
);

/// 全角 ASCII 字符字面量取码点（`'！'.codeUnitAt(0)` / `"Ａ".runes.first` / `.codeUnits`）并与
/// 加减相邻。
final RegExp _fullwidthCharCodeOperand = RegExp(
  r'''(?:[-+]=?\s*['"][！-～]['"]\s*\.\s*(?:codeUnitAt|codeUnits|runes))|'''
  r'''(?:['"][！-～]['"]\s*\.\s*(?:codeUnitAt\s*\([^)]*\)|codeUnits\S*|runes\.\w+)\s*[-+](?![-+=]))''',
);

int? _literalValue(String literal) => literal.startsWith(RegExp('0[xX]'))
    ? int.tryParse(literal.substring(2), radix: 16)
    : int.tryParse(literal);

/// [line] 里手写「全角 ASCII ↔ 半角」平移时返回命中的片段，否则 null。认四种写法：
/// - 平移量 0xFEE0（65248）出现在任何位置（这个常量没有别的正当用途：具名常量、复合赋值都算）；
/// - 全角 ASCII 区间（U+FF01..U+FF5E）的码点当加减操作数（含 `-=` / `+=`）；
/// - 基址写法：0xFF00（65280）当加减操作数，同一行再有 ±0x20 / ±0x21；
/// - 全角字符字面量取码点（`'！'.codeUnitAt(0)` 等）当加减操作数。
String? fullwidthShiftOperand(String line) {
  for (final RegExpMatch m in _numericLiteral.allMatches(line)) {
    if (_literalValue(m.group(1)!) == 0xFEE0) return m.group(1);
  }
  bool hasBase = false;
  bool hasSmallShift = false;
  for (final RegExpMatch m in _additiveOperand.allMatches(line)) {
    final String literal = (m.group(1) ?? m.group(2))!;
    final int? value = _literalValue(literal);
    if (value == null) continue;
    if (value >= 0xFF01 && value <= 0xFF5E) return literal;
    if (value == 0xFF00) hasBase = true;
    if (value == 0x20 || value == 0x21) hasSmallShift = true;
  }
  if (hasBase && hasSmallShift) return '0xFF00';
  final RegExpMatch? charCode = _fullwidthCharCodeOperand.firstMatch(line);
  if (charCode != null) return charCode.group(0);
  return null;
}

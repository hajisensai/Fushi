// 扫描面：Dart 侧列 fushi/lib 与各包 lib（先列 packages/ 找包），Rust 侧列各 crate 的 src
// （先列 native/ 找 crate）。
// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**
// tests-for-changes: native/*
// tests-for-changes: native/*/*
// tests-for-changes: native/*/src/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show
        foldWidthCodePoint,
        fullwidthAsciiToHalfwidth,
        halfwidthKatakanaToFullwidth,
        kHalfwidthKatakanaToFullwidth,
        katakanaToHiragana;
import 'package:test/test.dart';

import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';

/// G7：日文归一化码点原语（`fushi_compute` `jp_codepoint_fold.dart`）。
///
/// 三套 normalizer（媒体库搜索 / 视频刮削 TitleNormalizer / 有声书-阅读器
/// AudioTextNormalizer 及其 ReaderPaginationScripts Dart 影子）共用这批原语；
/// 各自策略层行为由各自既有测试锁定。本文件锁两件事：
/// ① 原语本身的码点变换逐字节冻结（参与搜索归一化与 sasayaki 匹配坐标系，
///    输出一变即改变既有匹配/高亮行为）；
/// ② 运行期 reader JS 持有的半角片假名查表副本（`readerEngineFile('sentence_audio_relocation')` 的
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

  // 运行期 JS 副本住在 `readerEngineFile('sentence_audio_relocation')`（三种 view mode 共用的句子音频
  // 重定位脚本，`foldCodePoint` 的唯一出处；以前是 reader_pagination_scripts.dart 里
  // 的 `hwKataToFw` 对象属性）。直接读生产常量，而不是按文件路径抠源码：脚本换文件
  // 不会让这把锁失效，副本被删也会当场红。
  group('reader JS 半角片假名查表副本 parity（跨语言锁）', () {
    test('JS 查表与共享 Dart 表逐项一致、基址 0xFF66、foldCodePoint 经它折叠', () {
      final String src = readerEngineFile('sentence_audio_relocation');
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
  // 判据按语义（Dart 按语法树 [fullwidthShiftLinesInDart]，Rust 按行 [fullwidthShiftOperand]，
  // 同一套四种写法）：平移量 0xFEE0 出现在任何位置、全角 ASCII 区间
  // （U+FF01..U+FF5E）的码点或全角字符字面量的码点当加减操作数、0xFF00 基址配 ±0x20 / 0x21，
  // 都是在手写这个平移；复合赋值、具名常量、换基址都逃不掉。
  test('Dart 源码里不再手写全角 ASCII 平移（对 U+FF01..U+FF5E / 0xFEE0 做加减）', () {
    // WebView 里跑的 JS 调不到 Dart 原语，只能自带一份：它住在 `assets/reader_engine/*.js`
    // （不在本扫描范围），与 Dart 表的逐项一致由上面的 parity 锁钉住。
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
        if (rel == owner) continue;
        if (rel.endsWith('.g.dart')) continue;
        for (final int line in fullwidthShiftLinesInDart(
          f.readAsStringSync(),
        )) {
          offenders.add('$rel:$line');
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

  // 同一类问题的 Rust 侧：fushi_compute 内只在 parse/fold.rs 的
  // `fullwidth_ascii_to_halfwidth` 写一次。别的 crate 是独立出库的 cdylib、互不依赖，
  // 眼下各自的副本登记在 BUG-5712（建共用的 Rust 原语包后删掉），清单只减不增。
  test('Rust 源码里不再手写全角 ASCII 平移（crate 内调 fullwidth_ascii_to_halfwidth）', () {
    const String owner = 'native/fushi_compute/src/parse/fold.rs';
    const Map<String, int> knownRustCopies = <String, int>{
      'native/fushi_fsrs/src/card_cache.rs': 1, // BUG-5712
      'native/fushi_fsrs/src/store/browse.rs': 1, // BUG-5712（全角数字取值）
      'native/fushi_music/src/uid.rs': 1, // BUG-5712
    };
    final Map<String, int> hits = <String, int>{};
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final FileSystemEntity crate in Directory('../native').listSync()) {
      final Directory src = Directory('${crate.path}/src');
      if (crate is! Directory || !src.existsSync()) continue;
      for (final FileSystemEntity f in src.listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.rs')) continue;
        scanned++;
        final String rel = f.path.replaceAll(r'\', '/').substring(3);
        final List<String> lines = maskComments(
          f.readAsStringSync(),
        ).split('\n');
        for (int i = 0; i < lines.length; i++) {
          if (fullwidthShiftOperand(lines[i]) == null) continue;
          hits[rel] = (hits[rel] ?? 0) + 1;
          if (rel != owner && !knownRustCopies.containsKey(rel)) {
            offenders.add('$rel:${i + 1}');
          }
        }
      }
    }
    expect(scanned, greaterThan(50));
    expect(
      hits[owner],
      1,
      reason: '$owner 的 fullwidth_ascii_to_halfwidth 是 fushi_compute 内唯一一份',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'fushi_compute 内调 parse::fold::fullwidth_ascii_to_halfwidth；'
          '别的 crate 先看 BUG-5712，别再加副本。',
    );
    for (final MapEntry<String, int> e in knownRustCopies.entries) {
      expect(
        hits[e.key] ?? 0,
        e.value,
        reason: '${e.key} 的副本数变了：收掉了就从 knownRustCopies 删（BUG-5712）',
      );
    }
  });

  test('Dart 平移判据按语法树认各种写法、不误报区间比较 / 注释 / 字符串', () {
    bool shifts(String statements) => fullwidthShiftLinesInDart(
      'void f(int c, int d, int code, int unit, int x, int mask, int hi) {\n'
      '$statements\n}\n',
    ).isNotEmpty;
    // 平移量 0xFEE0（65248）：不管是不是加减操作数、是不是复合赋值 / 具名常量。
    expect(shifts('c - 0xFEE0;'), isTrue);
    expect(shifts('c + 0xfee0;'), isTrue);
    expect(shifts('c -= 0xFEE0;'), isTrue);
    expect(shifts('c += 65248;'), isTrue);
    expect(shifts('const int k = 0xFEE0;'), isTrue);
    expect(shifts('code - 65248;'), isTrue);
    // 全角 ASCII 区间的码点当加减操作数（含复合赋值、一元负号）。
    expect(shifts('unit - 0xFF10 + 0x30;'), isTrue);
    expect(shifts('0xFF21 + (c - 0x41);'), isTrue);
    expect(shifts('c -= 0xFF01;'), isTrue);
    expect(shifts('x = -0xFF01;'), isTrue);
    // 基址写法：0xFF00 配 ±0x20 / 0x21，同一条语句（换行拆开也算）。
    expect(shifts('c - 0xFF00 + 0x20;'), isTrue);
    expect(shifts('c + 0x21 - 0xff00;'), isTrue);
    expect(shifts('c - 65280 + 32;'), isTrue);
    expect(shifts('x = c -\n    0xFF00 +\n    0x20;'), isTrue);
    // 拿全角字符字面量的码点当基址。
    expect(shifts("c - '！'.codeUnitAt(0) + 0x21;"), isTrue);
    expect(shifts('c - "Ａ".runes.first + 0x41;'), isTrue);
    expect(shifts("'０'.codeUnitAt(0) + d;"), isTrue);
    expect(shifts("c - 'Ａ'.codeUnits[0];"), isTrue);
    // 数字分隔符（Dart 3.6+）。
    expect(shifts('c - 0xFE_E0;'), isTrue);
    expect(shifts('c += 65_248;'), isTrue);
    expect(shifts('c - 0xFF_01 + 0x21;'), isTrue);
    expect(shifts('c - 0xFF_00 + 0x2_0;'), isTrue);

    expect(shifts('if (c >= 0xFF01 && c <= 0xFF5E) {}'), isFalse);
    expect(shifts("if (c == '！'.codeUnitAt(0)) {}"), isFalse);
    // 半角片假名区（U+FF61..）不是本类。
    expect(shifts('c - 0xFF61 + 0x30A1;'), isFalse);
    expect(shifts('x - 0x10;'), isFalse);
    expect(shifts('mask & 0xFF00;'), isFalse);
    expect(shifts('hi = c - 0xFF00;'), isFalse);
    expect(shifts('mask & 0xFF_00;'), isFalse);
    expect(shifts('x_65248 - 1;'), isFalse);
    // 基址与 ±0x20 分属两条语句：不是同一次平移。
    expect(shifts('hi = c - 0xFF00;\nx = d + 0x20;'), isFalse);
    // 注释、字符串里的写法不是代码。
    expect(shifts('// c - 0xFEE0;'), isFalse);
    expect(shifts("final String s = 'c - 0xFEE0';"), isFalse);
    // 行号指向命中的字面量。
    expect(
      fullwidthShiftLinesInDart('void f(int c) {\n  c++;\n  c -= 0xFEE0;\n}\n'),
      <int>[3],
    );
  });

  test('Rust 平移判据（按行）认得各种写法、不误报区间比较', () {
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
    // 数字分隔符（Dart 3.6+）。
    expect(fullwidthShiftOperand('c - 0xFE_E0'), isNotNull);
    expect(fullwidthShiftOperand('c += 65_248;'), isNotNull);
    expect(fullwidthShiftOperand('c - 0xFF_01 + 0x21'), isNotNull);
    expect(fullwidthShiftOperand('c - 0xFF_00 + 0x2_0'), isNotNull);
    // Rust 写法：类型后缀、char 区间分支。
    expect(fullwidthShiftOperand('c as u32 - 0xFEE0u32'), isNotNull);
    expect(fullwidthShiftOperand('cp - 0xFF01_u32 + 0x21'), isNotNull);
    expect(
      fullwidthShiftOperand(
        "'\\u{FF01}'..='\\u{FF5E}' => char::from_u32(ch as u32 - 0xFEE0)",
      ),
      isNotNull,
    );

    expect(fullwidthShiftOperand('if (c >= 0xFF01 && c <= 0xFF5E) {'), isNull);
    expect(fullwidthShiftOperand("if (c == '！'.codeUnitAt(0)) {"), isNull);
    // 半角片假名区（U+FF61..）不是本类。
    expect(fullwidthShiftOperand('c - 0xFF61 + 0x30A1'), isNull);
    expect(fullwidthShiftOperand('x - 0x10'), isNull);
    expect(fullwidthShiftOperand('mask & 0xFF00'), isNull);
    expect(fullwidthShiftOperand('hi = c - 0xFF00;'), isNull);
    expect(fullwidthShiftOperand('mask & 0xFF_00'), isNull);
    expect(fullwidthShiftOperand('0xFF01..=0xFF5E => out,'), isNull);
    expect(fullwidthShiftOperand('x_65248 - 1'), isNull);
  });
}

/// 整数字面量（十进制 / 十六进制，含数字分隔符 `_`：Dart 3.6+ 的 `0xFE_E0`、`65_248`，
/// Rust 同样写法；以及 Rust 的整数类型后缀 `0xFEE0u32` / `0xFF01_u32`）。两条数值判据与
/// Dart / Rust 两边的扫描共用这一份，写法变体只在这里认一次。
const String _literal =
    r'(?:0[xX][0-9a-fA-F](?:[0-9a-fA-F_]*[0-9a-fA-F])?|\d(?:[\d_]*\d)?)'
    r'(?:_?[ui](?:8|16|32|64|128|size))?';

final RegExp _rustIntSuffix = RegExp(r'_?[ui](?:8|16|32|64|128|size)$');

final RegExp _numericLiteral = RegExp('\\b($_literal)\\b');

/// 加减操作数位置上的数值字面量：`- 0x..` / `-= 0x..` / `0x.. +`（排除 `++` / `--` / `+=` 的
/// 左操作数）。
final RegExp _additiveOperand = RegExp(
  '(?:[-+]=?\\s*($_literal)\\b)|'
  '(?:\\b($_literal)\\s*[-+](?![-+=]))',
);

/// 全角 ASCII 字符字面量取码点（`'！'.codeUnitAt(0)` / `"Ａ".runes.first` / `.codeUnits`）并与
/// 加减相邻。
final RegExp _fullwidthCharCodeOperand = RegExp(
  r'''(?:[-+]=?\s*['"][！-～]['"]\s*\.\s*(?:codeUnitAt|codeUnits|runes))|'''
  r'''(?:['"][！-～]['"]\s*\.\s*(?:codeUnitAt\s*\([^)]*\)|codeUnits\S*|runes\.\w+)\s*[-+](?![-+=]))''',
);

int? _literalValue(String literal) {
  final String bare = literal
      .replaceFirst(_rustIntSuffix, '')
      .replaceAll('_', '');
  return bare.startsWith(RegExp('0[xX]'))
      ? int.tryParse(bare.substring(2), radix: 16)
      : int.tryParse(bare);
}

/// [line]（一行 Rust 源码，注释已掩掉）里手写「全角 ASCII ↔ 半角」平移时返回命中的片段，
/// 否则 null。Dart 源码走语法树（[fullwidthShiftLinesInDart]），这里只服务 Rust。认四种写法：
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

/// [source]（一份 Dart 文件）里手写「全角 ASCII ↔ 半角」平移的位置（命中字面量所在行，
/// 1 起），按语法树认与 [fullwidthShiftOperand] 同样的四种写法：
/// - 整数字面量 0xFEE0（65248）出现在任何位置；
/// - 全角 ASCII 区间（U+FF01..U+FF5E）的整数字面量当加减操作数（二元 `+` / `-`、复合赋值
///   `+=` / `-=` 的右侧、一元负号）；
/// - 基址写法：0xFF00（65280）当加减操作数，同一条语句 / 声明里再有 0x20 / 0x21 当加减
///   操作数；
/// - 全角字符字面量取码点（`'！'.codeUnitAt(0)`、`'Ａ'.runes.first`、`'Ａ'.codeUnits[0]`）
///   当加减操作数。
///
/// 注释与字符串里的同样写法不是代码，不算；一次平移拆成几行写照样算。
List<int> fullwidthShiftLinesInDart(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _FullwidthShiftVisitor v = _FullwidthShiftVisitor();
  unit.accept(v);
  final List<int> hits = <int>[
    ...v.hits,
    for (final MapEntry<AstNode, IntegerLiteral> e in v.bases.entries)
      if (v.smallShifts.contains(e.key)) e.value.offset,
  ]..sort();
  return <int>[
    for (final int offset in hits) unit.lineInfo.getLocation(offset).lineNumber,
  ];
}

class _FullwidthShiftVisitor extends RecursiveAstVisitor<void> {
  /// 直接命中的偏移。
  final List<int> hits = <int>[];

  /// 0xFF00 当加减操作数的语句 / 声明 → 那个字面量。
  final Map<AstNode, IntegerLiteral> bases = <AstNode, IntegerLiteral>{};

  /// 0x20 / 0x21 当加减操作数的语句 / 声明。
  final Set<AstNode> smallShifts = <AstNode>{};

  @override
  void visitIntegerLiteral(IntegerLiteral node) {
    final int? value = _literalValue(node.literal.lexeme);
    if (value == 0xFEE0) {
      hits.add(node.offset);
    } else if (value != null && _isAdditiveOperand(node)) {
      if (value >= 0xFF01 && value <= 0xFF5E) hits.add(node.offset);
      final AstNode? scope = _statementOf(node);
      if (scope != null && value == 0xFF00) {
        bases.putIfAbsent(scope, () => node);
      }
      if (scope != null && (value == 0x20 || value == 0x21)) {
        smallShifts.add(scope);
      }
    }
    super.visitIntegerLiteral(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    final List<int> runes = node.value.runes.toList();
    if (runes.length == 1 && runes.single >= 0xFF01 && runes.single <= 0xFF5E) {
      final Expression? codePoint = _codePointOf(node);
      if (codePoint != null && _isAdditiveOperand(codePoint)) {
        hits.add(node.offset);
      }
    }
    super.visitSimpleStringLiteral(node);
  }

  /// 以 [literal] 为接收者、经 `codeUnitAt(…)` / `codeUnits…` / `runes…` 取出码点的整个
  /// 选择子链；不是这种取法返回 null。
  static Expression? _codePointOf(SimpleStringLiteral literal) {
    Expression current = literal;
    bool takesCode = false;
    while (true) {
      final AstNode? parent = current.parent;
      final String? member = switch (parent) {
        MethodInvocation(
          :final Expression? target,
          :final SimpleIdentifier methodName,
        )
            when identical(target, current) =>
          methodName.name,
        PropertyAccess(
          :final Expression? target,
          :final SimpleIdentifier propertyName,
        )
            when identical(target, current) =>
          propertyName.name,
        IndexExpression(:final Expression? target)
            when identical(target, current) =>
          '[]',
        _ => null,
      };
      if (member == null) break;
      if (const <String>{'codeUnitAt', 'codeUnits', 'runes'}.contains(member)) {
        takesCode = true;
      }
      current = parent! as Expression;
    }
    return takesCode ? current : null;
  }

  /// [e] 直接是加减的操作数：二元 `+` / `-` 的任一侧、`+=` / `-=` 的右侧、一元负号。
  static bool _isAdditiveOperand(Expression e) {
    final AstNode? parent = e.parent;
    return switch (parent) {
      BinaryExpression(:final Token operator) =>
        operator.lexeme == '+' || operator.lexeme == '-',
      AssignmentExpression(
        :final Token operator,
        :final Expression rightHandSide,
      ) =>
        identical(rightHandSide, e) &&
            (operator.lexeme == '+=' || operator.lexeme == '-='),
      PrefixExpression(:final Token operator) => operator.lexeme == '-',
      _ => false,
    };
  }

  /// [n] 所在的语句或声明（基址与 ±0x20 要在同一处才算一次平移）。
  static AstNode? _statementOf(AstNode n) {
    for (AstNode? p = n.parent; p != null; p = p.parent) {
      if (p is Statement || p is Declaration) return p;
    }
    return null;
  }
}

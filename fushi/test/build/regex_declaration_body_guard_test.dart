// 选测：扫描面是 fushi/test、fushi/integration_test、fushi/tool 下的 Dart 源码（判据的数据流
// 只解析这三棵树），只有那里的 .dart 改动能改变结论。源码里 `lib/…`、`assets/…`、
// `.github/workflows` 与裸 `test` 只是判据自检的合成语料 / 豁免说明里的字面量，不触发。
// tests-for-changes: fushi/test/**.dart fushi/integration_test/**.dart fushi/tool/**.dart
// tests-for-changes-ignore: fushi/test fushi/integration_test fushi/tool fushi/lib fushi/assets .github/workflows
// 整仓源码解析进语法树，单个 tester 就占数 GB：按重型套件切批（dist_plan.dart
// kDistMemHeavyTag，BUG-5993）。
@Tags(<String>['mem-heavy'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/test_flow/regex_ledger_monotonic.dart';
import '../helpers/dart_source_regex_scan.dart';
import 'regex_dart_source_capture_ledger.dart';

/// 源码守卫不许再拿正则从 **Dart 源码原文**里抠东西（复审 #4778、#4785）：
///
/// ```dart
/// RegExp(r'void dispose\(\) \{(.*?)\n  \}', dotAll: true).firstMatch(src)!.group(1)
/// RegExp(r'final Color captionFill =([^;]*);').firstMatch(src)!.group(1)
/// RegExp('\\b$param:\\s*([\\w.]+)').allMatches(src)   // 命名实参
/// ```
///
/// 正则扫的是带注释的原文：前置一段注释掉的同名声明就先匹配到诱饵；把要求的那一行注释掉
/// （`// stillFormat: mining.stillFormat,`）照样命中，漏传不红（复审 #4785 变异实测）；
/// `\n  \}` 靠缩进猜收口；`=([^;]*);` 遇到初值里的分号就截早。Dart 源码一律改用
/// `test/helpers/dart_decl_ast.dart`（按语法树取声明 / 初值 / 命名实参 / 调用 / 语句）。
///
/// 判据认**用途**，不认 pattern 写法（`test/helpers/dart_source_regex_scan.dart`）：
/// `<re>.firstMatch / allMatches / matchAsPrefix(<text>)` 与
/// `<text>.replaceAllMapped / replaceFirstMapped / splitMapJoin(<re>, …)`，`<re>` 的 pattern
/// 有捕获组、`<text>` 是 Dart 源码——两头都按数据流追到定义：pattern 写成字面量、`+` 拼接、
/// 变量、集合里逐个取、经形参传进来都一样；文本追到读文件的路径（`.dart` 才算，`.css` /
/// `.cpp` / `.yml` … 自动不算，不用逐条豁免），形参逐个调用点绑定实参分别判，经构造器
/// `this.x` / 初始化列表存进字段的文本追到构造调用点，模式解构（record for-in、
/// `if (x case …)`）出来的变量追到被解构的值。数据流跨文件：相对 import 进来的 helper
/// （`readVideoFushiSource()` 这类零参语料 helper、顶层变量、类的 static 成员）一并解析，
/// 读 `.dart` 的就判 Dart（复审 #4785 第六轮：经语料 helper 抠值曾漏判）；tear-off
/// `xs.map(re.firstMatch)` 与级联 `re..firstMatch(s)` 同一用途表。反方向同样跨文件：被扫文件
/// 自己的公开顶层函数 / static 方法的形参，到 test/ 下 import 了它（含经 export 转出）的文件里
/// 找调用点逐个判——`test/helpers/**` 里扫 workflow YAML / shell / C++ 的 helper，调用方喂的
/// 是 `.yml` / `.sh` / `.cpp` 就不算，不必逐条豁免；全树都找不到调用点的才按来源未知算。
/// 调用方在 test/、integration_test/、tool/ 里找（导入方的 `part` 文件一并算）。口径
/// fail-closed：函数被 tear-off 传给 `recv.m(…)` 按闭包算（形参来自 `recv`），传给构造器存进
/// 字段的追到类体里对该字段的调用，别的值引用（存变量 / Map）判不了；外部调用点落在另一个
/// 有导入方的公开入口体内（包装层 helper，链沿调用点 / tear-off 外传；包装层类的字段经构造器
/// 形参取值同理）；公开类的实例方法在外部调用点接收者追不到类——这些都按 Dart 算。覆写
/// `package:` 接口的方法（替身类实现产品接口）由产品代码分派喂数据，不当入口追。
///
/// **不在本守卫范围内**（复审 #4785 nit，口径维持「捕获组」）：不带捕获组、只拿
/// `group(0)` / `stringMatch` 的整段匹配，以及 `hasMatch` / `contains(RegExp)` 一类存在性
/// 断言。它们同样扫带注释的原文、同样会被注释诱饵骗，但不从源码里「取出」东西；test/ 下
/// `hasMatch` / `stringMatch` / `group(0)` / `[0]` 的出现约 4000 处（未按来源细分），由 BUG-5766 跟踪：按目录分批改走 `dart_decl_ast.dart`
/// 时一并换掉，届时再定是否扩判据。
///
/// 两档：
/// - **抠值**（锚点 `=` / `=>` / `{` / `label:` 后紧跟捕获组，[capturesValue]）：清零，
///   不设账本。追不到调用方、实际扫的是非 Dart 语料的，逐条写进 [_notDartSource]；
/// - **其余捕获**（拿正则结果断言名字 / 列表等）：同一类问题，存量按文件冻结在
///   `regex_dart_source_capture_ledger.dart`，只减不增、登记数与现状相等，按批改走
///   语法树（BUG-5766）。
///
/// [_notDartSource]：判据**判不了来源**（[RegexCapture.proven] 为假：经过来源未知的形参、
/// 或读的路径看不出扩展名）而实际语料是 Dart 以外的值捕获，按「文件 → 正则原文 →（实际
/// 语料, 命中处数）」逐条写明。只豁免判不了来源的；已证明是 Dart（追到 `.dart` 路径）的照红。
/// 处数与现状相等、只减不增（与账本同一机制）：多出来的不许往这里加，少了就改小 / 删掉。
/// 调用方在别的测试文件的 helper 不用登记，判据会追到调用点（见上）。
const Map<String, Map<String, (String, int)>> _notDartSource =
    <String, Map<String, (String, int)>>{
      'test/lookup/sentence_extraction_test.dart': <String, (String, int)>{
        // `\$field: '([^']*)'` 的 `$field` 追到两处调用点的实参。
        r"sentenceDelimiters: '([^']*)'": (
          'JS（readReaderSources 读的阅读器引擎脚本 selection.js 的对象字段）',
          1,
        ),
        r"trailingSentenceChars: '([^']*)'": (
          'JS（readReaderSources 读的阅读器引擎脚本 selection.js 的对象字段）',
          1,
        ),
      },
      // 下面几条是判据收紧（#4830：覆写树外接口的替身、流进树外形参的回调来源未知）后证明不了
      // 不是 Dart 的值捕获，语料按实际写明。
      'test/srs/srs_card_tokens_test.dart': <String, (String, int)>{
        r'--fushi-srs-radius:([0-9.]+)': (
          'CSS（srsCardAppearanceCss 生成的卡片样式表；fontUrl 回调流进 lib，来源判不了）',
          1,
        ),
        r'--fushi-srs-surface-container:(#[0-9a-f]{6}|rgba\([^)]*\))': (
          'CSS（srsCardAppearanceCss 生成的卡片样式表；fontUrl 回调流进 lib，来源判不了）',
          1,
        ),
      },
      'test/utils/system_tts_voices_test.dart': <String, (String, int)>{
        r"\$fushiToken = '([0-9a-f]+)'": (
          'PowerShell（startProcess 回调收到的 -EncodedCommand 解码出的 worker 启动脚本）',
          1,
        ),
      },
      'test/utils/desktop_audio_clipper_test.dart': <String, (String, int)>{
        r'^0:s:(\d+)$': ('ffmpeg 命令行参数（FfmpegBackend.run 替身收到的 -map 实参）', 3),
      },
      'test/sync/interconnect_torrent_engine_backend_test.dart':
          <String, (String, int)>{
            r'btih:([0-9a-f]{40})': (
              'magnet URI（TorrentEngineBackend.addTorrent 替身收到的磁力链接）',
              1,
            ),
          },
    };

void main() {
  test('判据自检：认用途不认写法', () async {
    const String src = r"""
import 'dart:io';
String _read(String rel) => File(rel).readAsStringSync();
String _label(String src, String label) =>
    RegExp('\\b$label:\\s*([\\w.]+)').firstMatch(src)!.group(1)!;
String? _grab(String pattern, String src) => RegExp(pattern).firstMatch(src)?.group(1);
void main() {
  final String dart = File('lib/a.dart').readAsStringSync();
  final String css = File('assets/a.css').readAsStringSync();
  RegExp(r'label:\s*([^,]+)').firstMatch(dart);
  RegExp(r'^\s*' + 'x' + r'\s*=\s*(\S+)').firstMatch(dart);
  const String rule = r'type X = ([^;]+);';
  RegExp(rule).firstMatch(dart);
  RegExp(r'color:\s*([^;]+)').firstMatch(css);
  RegExp(r'label:\s*([^,]+)').firstMatch(buildHtml());
  RegExp(r'class (\w+)').allMatches(dart);
  RegExp(r'class \w+').allMatches(dart);
  _label(_read('lib/b.dart'), 'icon');
  _label(css, 'color');
  _grab(r'final x = ([^;]+);', dart);
  for (final File f in Directory('lib').listSync().whereType<File>()) {
    if (!f.path.endsWith('.dart')) continue;
    RegExp(r'x = (\d+)').firstMatch(f.readAsStringSync());
  }
  final RegExp re = RegExp(r'(\w+)\(');
  re.allMatches(_read('lib/c.dart'));
  RegExp(r'bytes=(\d+)').firstMatch(dart);
  RegExp(r'on="(\w+)"').firstMatch(dart);
  _cssOnly(css);
}
String _cssOnly(String s) => RegExp(r'color:\s*([^;]+)').firstMatch(s)!.group(1)!;
class Scanner {
  Scanner(this._src);
  final String _src;
  String? v() => RegExp(r'final x = ([^;]+);').firstMatch(_src)?.group(1);
}
void more() {
  Scanner(File('lib/d.dart').readAsStringSync()).v();
  for (final (String p, String s) in <(String, String)>[('lib/e.dart', File('lib/e.dart').readAsStringSync())]) {
    RegExp(r'class (\w+)').allMatches(s);
  }
  _read('lib/f.dart').replaceAllMapped(RegExp(r'(\w+)\('), (Match m) => m[1]!);
  RegExp(r'final w = ([^;]+);').firstMatch(SourceReader.read('lib/g.dart'));
  'x'.allMatches(_read('lib/h.dart'));
  _read('lib/i.dart').splitMapJoin(',', onMatch: (Match m) => m[0]!);
}
class CssScanner {
  CssScanner(this._css);
  final String _css;
  String? c() => RegExp(r'color:\s*([^;]+)').firstMatch(_css)?.group(1);
}
void css() => CssScanner(File('assets/a.css').readAsStringSync()).c();
class CssOnly {
  CssOnly.of(this._css);
  final String _css;
  String? c() => RegExp(r'color:\s*([^;]+)').firstMatch(_css)?.group(1);
}
void css2() {
  CssOnly.of(File('assets/a.css').readAsStringSync());
  CssOnly..of(File('lib/z.dart').readAsStringSync());
}
""";
    final List<RegexCapture> hits = await dartSourceRegexCapturesIn(
      <String, String>{'test/scanned_test.dart': src},
      'test/scanned_test.dart',
    );
    expect(
      <String>[
        for (final RegexCapture c in hits)
          '${c.line}${c.valueCapture ? ' value' : ''}',
      ],
      <String>[
        // 形参拼进 pattern 的命名实参（第 17 行传 Dart、第 18 行传 CSS，逐调用点判）。
        '4 value',
        // 经形参传进来的 pattern。
        '5 value',
        // 命名实参、`+` 拼接、存进变量的 pattern。
        '9 value',
        '10 value',
        '12 value',
        // 第 13 行 CSS、第 14 行生成的文本、第 16 行没有捕获组：都不算。
        '15',
        // for-in 里按 `.dart` 过滤的文件。
        '22 value',
        '25',
        // `key=value` 协议文本 / HTML 属性不是声明，但仍是对 Dart 原文的捕获。
        '26',
        '27',
        // 第 30 行只被传过 CSS：不算。
        // 经构造器 `this._src` 存进字段的源码（第 37 行的调用点传 Dart）。
        '34 value',
        // for-in 解构 record 出来的循环变量，来源是迭代对象。
        '39',
        // `<text>.replaceAllMapped(<re>, …)`：正则在实参、文本在 target。
        '41',
        // 外部类型的读取调用（`SourceReader.read('lib/g.dart')`）：实参里的路径照记。
        '42 value',
        // 第 43、44 行拿字符串当 Pattern（没有组）；第 49 行字段只被传过 CSS：都不算。
        // 第 55 行字段的具名构造只在第 58 行传 CSS；第 59 行级联段 `CssOnly..of(…)` 不是
        // 具名构造调用点（选择子链上一环为 null），传的 Dart 不算：不算。
      ],
    );
  });

  test('判据自检：跨文件追 import 进来的语料 helper / static 成员 / tear-off / 级联', () async {
    // 被扫文件相对 import 的 helper 一并解析：零参语料 helper 读的是 `.dart`（经
    // StringBuffer 拼接、export 转出、顶层变量）就判 Dart；读 CSS 的、只拼字面量的生成
    // 函数追进去看不到 `.dart` 路径就不算。
    const Map<String, String> files = <String, String>{
      'test/helpers/corpus.dart': r"""
import 'dart:io';
export 'engine.dart';
const List<String> _files = <String>['lib/a.dart', 'lib/b.dart'];
final String kSource = File('lib/k.dart').readAsStringSync();
String readCorpus() => _join(_files);
String _join(List<String> files) {
  final StringBuffer buffer = StringBuffer();
  for (final String f in files) {
    buffer.writeln(File(f).readAsStringSync());
  }
  return buffer.toString();
}
String readCss() => File('assets/a.css').readAsStringSync();
""",
      'test/helpers/engine.dart': r"""
import 'dart:io';
String readEngine() => File('lib/engine.dart').readAsStringSync();
""",
      'test/helpers/gen.dart': r"""
String buildHtml() {
  final StringBuffer b = StringBuffer();
  b.write('<div label: x>');
  return b.toString();
}
""",
    };
    const String src = r"""
import 'dart:io';
import '../helpers/corpus.dart';
import '../helpers/gen.dart' as gen;
class _P { static const String decl = r'final x = ([^;]+);'; }
void main() {
  RegExp(r'stillFormat:\s*([\w.]+)').firstMatch(readCorpus());
  final String eng = readEngine();
  RegExp(r'final y = ([^;]+);').firstMatch(eng);
  RegExp(r'color:\s*([^;]+)').firstMatch(readCss());
  RegExp(r'label:\s*([^,]+)').firstMatch(gen.buildHtml());
  final String dart = File('lib/a.dart').readAsStringSync();
  RegExp(_P.decl).firstMatch(dart);
  final RegExp re = RegExp(r'final u = ([^;]+);');
  dart.split('\n').map(re.firstMatch).toList();
  re..firstMatch(dart);
  RegExp(r'class (\w+)').allMatches(kSource);
  RegExp('(?<!x)${RegExp.escape(dart)}\\s*\\(').allMatches(dart);
  RegExp(r'flag: !\(([^)]*)\)').firstMatch(dart);
}
String _shell(String path, String Function() read) {
  if (path.endsWith('.pbxproj')) return _scan(read());
  return '';
}
String _scan(String pbx) => RegExp(r'shellScript = "([^"]*)";').firstMatch(pbx)![1]!;
void more() {
  for (final File f in Directory('ios').listSync().whereType<File>()) {
    _shell(f.path, () => f.readAsStringSync());
  }
}
""";
    final List<RegexCapture> hits = await dartSourceRegexCapturesIn(
      <String, String>{...files, 'test/x/main_test.dart': src},
      'test/x/main_test.dart',
    );
    expect(
      <String>[
        for (final RegexCapture c in hits)
          '${c.line}${c.valueCapture ? ' value' : ''}',
      ],
      <String>[
        // 零参语料 helper（StringBuffer 拼 `.dart` 文件）与 export 转出的 helper。
        '6 value',
        '8 value',
        // 第 9 行 helper 读 CSS、第 10 行带前缀导入的生成函数只拼字面量：都不算。
        // 类的 static 常量当 pattern。
        '12 value',
        // tear-off（文本是 `xs` 的元素）与级联。
        '14 value',
        '15 value',
        // import 进来的顶层变量。
        '16',
        // 第 17 行 `${RegExp.escape(x)}` 里的括号不是组：不算。
        // 命名实参取值里的 `!(...)`。
        '18 value',
        // 第 24 行只在 `endsWith('.pbxproj')` 分支里被传 pbxproj：不算。
      ],
    );
  });

  test(
    '判据自检：pattern 追不到按可能有组、集合按元素取；程序里的实例方法 / extension getter 当函数追',
    () async {
      // pattern 一侧：只有字面量 / `RegExp.escape` / 整数字面量算「不含组」，别的追不到的
      // 片段与整个正则对象追不到同一口径（算有组）；集合按元素取（for-in、`m['k']`、
      // `.entries` 的 `.value`、`forEach` 的键、`join`），正则对象的 `.pattern` 取它的 pattern。
      // 文本一侧：import 进来的类的实例方法按接收者的类解析、字段绑到那一处构造的实参；
      // extension getter 的 `this` 绑到接收者。
      const Map<String, String> files = <String, String>{
        'test/helpers/h.dart': r"""
import 'dart:io';
class DartDir {
  DartDir(this.root);
  final String root;
  String read() => File('$root/a.dart').readAsStringSync();
}
class CssDir {
  CssDir(this.root);
  final String root;
  String read() => File('$root/a.css').readAsStringSync();
}
class Reader {
  Reader(this.path);
  final String path;
  String read() => File(path).readAsStringSync();
}
final DartDir libDir = DartDir('lib');
extension SourceText on String {
  String get fileText => File(this).readAsStringSync();
}
""",
      };
      const String src = r"""
import 'dart:io';
import '../helpers/h.dart';
void main() {
  final String dart = File('lib/a.dart').readAsStringSync();
  final pats = <String>[r'final a = ([^;]+);'];
  for (final p in pats) {
    RegExp(p).firstMatch(dart);
  }
  for (final String p in <String>[r'class (\w+)']) {
    RegExp(p).firstMatch(dart);
  }
  for (final String p in <String>[r'class \w+']) {
    RegExp(p).firstMatch(dart);
  }
  const Map<String, String> byKey = <String, String>{'k': r'final b = ([^;]+);'};
  RegExp(byKey['k']!).firstMatch(dart);
  for (final MapEntry<String, String> e in byKey.entries) {
    RegExp(e.value, multiLine: true).firstMatch(dart);
  }
  RegExp(r'final c = ([^;]+);'.replaceAll('c', 'd')).firstMatch(dart);
  final RegExp r7 = RegExp(r'final e = ([^;]+);');
  RegExp(r7.pattern).firstMatch(dart);
  const Map<String, String> words = <String, String>{r'\bfoo\b': 'x (y)'};
  words.forEach((String pattern, String why) {
    RegExp(pattern).firstMatch(dart);
  });
  RegExp(r'\b(?:' + <String>['a', 'b'].join('|') + r')\b').firstMatch(dart);
  RegExp('${RegExp.escape(dart)}\\(').firstMatch(dart);
  RegExp(patternFromPackage()).firstMatch(dart);
  RegExp(r'final f = ([^;]+);').firstMatch(DartDir('lib').read());
  RegExp(r'final g = ([^;]+);').firstMatch(CssDir('assets').read());
  RegExp(r'final h = ([^;]+);').firstMatch(libDir.read());
  RegExp(r'final i = ([^;]+);').firstMatch(Reader('lib/a.dart').read());
  RegExp(r'final j = ([^;]+);').firstMatch(Reader('assets/a.css').read());
  RegExp(r'final k = ([^;]+);').firstMatch('lib/a.dart'.fileText);
  RegExp(r'final l = ([^;]+);').firstMatch('assets/a.css'.fileText);
}
""";
      final List<RegexCapture> hits = await dartSourceRegexCapturesIn(
        <String, String>{...files, 'test/x/m_test.dart': src},
        'test/x/m_test.dart',
      );
      expect(
        <String>[
          for (final RegexCapture c in hits)
            '${c.line}${c.valueCapture ? ' value' : ''}',
        ],
        <String>[
          // for-in：循环变量取集合变量 / 内联集合字面量的元素（第 13 行元素没有组：不算）。
          '7 value',
          '10',
          // `m['k']!` 与 `.entries` 的 `.value`。
          '16 value',
          '18 value',
          // 已知字符串上的 `replaceAll` 照算一遍。
          '20 value',
          // 正则对象的 `.pattern`。
          '22 value',
          // 第 25 行 `forEach` 的 pattern 是键（值里的括号不算）、第 27 行 `join` 的元素、
          // 第 28 行 `RegExp.escape`：都没有组，不算。外部函数返回的 pattern 追不到：算。
          '29',
          // 程序里的实例方法：按接收者的类解析（第 31 行 `CssDir` 读 CSS：不算）。
          '30 value',
          '32 value',
          // 字段绑到那一处构造（第 34 行那一处传的是 CSS：不算）。
          '33 value',
          // extension getter 的 `this` 绑到接收者（第 36 行接收者是 CSS：不算）。
          '35 value',
        ],
      );
    },
  );

  test('判据自检：被扫文件的公开入口到 import 它的文件里找调用点', () async {
    // 被扫的是 helper 本身：入口形参逐个绑定到 corpus 里各调用点的实参。只认 import 了它
    // （含经 export 转出）的文件里、按那个文件的作用域确实解析到它的调用；同名的本地函数、
    // 带前缀导入的另一个文件的同名函数、没 import 它只在注释里提到它的文件，都不算。
    const String helper = r"""
import 'dart:io';
List<String> jobs(String t) => <String>[for (final RegExpMatch m in RegExp(r'^  (\w+):$').allMatches(t)) m[1]!];
List<String> keys(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\w+):').allMatches(t)) m[1]!];
List<String> vals(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\w+)=').allMatches(t)) m[1]!];
class Scan {
  static List<String> names(String t) => <String>[for (final RegExpMatch m in RegExp(r'class (\w+)').allMatches(t)) m[1]!];
}
List<String> unused(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\w+);').allMatches(t)) m[1]!];
""";
    const Map<String, String> files = <String, String>{
      'test/a/a_test.dart': r"""
import 'dart:io';
import '../helpers/yaml_scan.dart';
void main() {
  jobs(File('.github/workflows/x.yml').readAsStringSync());
  keys(File('lib/a.dart').readAsStringSync());
  vals(File('pubspec.yaml').readAsStringSync());
  Scan.names(File('ci.yml').readAsStringSync());
}
""",
      'test/helpers/other.dart': 'List<String> jobs(String t) => <String>[];',
      'test/b/b_test.dart': r"""
import 'dart:io';
import '../helpers/yaml_scan.dart';
import '../helpers/other.dart' as o;
List<String> vals(String t) => <String>[];
void main() {
  vals(File('lib/b.dart').readAsStringSync());
  o.jobs(File('lib/c.dart').readAsStringSync());
}
""",
      'test/helpers/barrel.dart': r"""
export 'yaml_scan.dart';
""",
      'test/c/c_test.dart': r"""
import 'dart:io';
import '../helpers/barrel.dart';
void main() {
  Scan.names(File('lib/e.dart').readAsStringSync());
}
""",
      'test/d/d_test.dart': r"""
// 只在注释里提到 yaml_scan.dart，没 import 它。
import 'dart:io';
void main() {
  vals(File('lib/f.dart').readAsStringSync());
}
""",
    };
    final List<RegexCapture> hits = await dartSourceRegexCapturesIn(
      <String, String>{...files, 'test/helpers/yaml_scan.dart': helper},
      'test/helpers/yaml_scan.dart',
    );
    expect(
      <String>[
        for (final RegexCapture c in hits)
          '${c.line}${c.valueCapture ? ' value' : ''}',
      ],
      <String>[
        // 第 2 行 `jobs` 只被喂过 YAML（b_test 的 `o.jobs` 是 other.dart 的）：不算。
        // `keys` 在 a_test 被喂了 `.dart`。
        '3',
        // 第 4 行 `vals`：a_test 喂 YAML；b_test 的同名本地函数、d_test 没 import：都不算。
        // static 方法经 barrel.dart 的 export 被 c_test 喂了 `.dart`。
        '6',
        // 全树没有调用点：来源未知，保守算。
        '8',
      ],
    );
  });

  test('跨文件查名跳过较长的名字后仍能找到整词，指令内的分号不截断导入', () async {
    const String helper = r"""
List<String> scan$token(String t) => <String>[
  for (final m in RegExp(r'(\w+):').allMatches(t)) m[1]!,
];
""";
    for (final String file in <String>['h.dart', 'h;extra.dart']) {
      final String path = 'test/helpers/$file';
      Future<List<RegexCapture>> scan(
        String input,
      ) => dartSourceRegexCapturesIn(<String, String>{
        path: helper,
        'test/a_test.dart':
            "import 'dart:io';\nimport 'helpers/$file' as h;\n"
            r'// xscan$token scan$token_ scan$token$more'
            '\n'
            'void main() { h.scan\$token(File("$input").readAsStringSync()); }\n',
      }, path);
      expect(await scan('pubspec.yaml'), isEmpty, reason: file);
      expect(await scan('lib/example.dart'), hasLength(1), reason: file);
    }
  });

  test('判据自检：外部调用点判不了来源的一律算 Dart（fail-closed）', () async {
    // 被扫 helper 的入口 `f` 在 a_test 只被喂了 YAML；每个场景再加一个文件，判不了来源
    // 或确实喂 Dart 的都要让它算上。
    const String helper =
        "List<String> f(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\\w+):').allMatches(t)) m[1]!];\n";
    const String yml = r"""
import 'dart:io';
import '../helpers/h.dart';
void main() { f(File('.github/workflows/x.yml').readAsStringSync()); }
""";
    Future<int> hits(
      Map<String, String> more, {
      String source = helper,
    }) async => (await dartSourceRegexCapturesIn(<String, String>{
      'test/helpers/h.dart': source,
      'test/a/a_test.dart': yml,
      ...more,
    }, 'test/helpers/h.dart')).length;

    expect(await hits(const <String, String>{}), 0, reason: '只喂 YAML');
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import 'dart:io';
import '../helpers/h.dart';
void main() { [File('lib/a.dart').readAsStringSync()].map(f).toList(); }
""",
      }),
      1,
      reason: 'tear-off：实参追不到',
    );
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import 'dart:io';
import '../helpers/h.dart';
void main() { final List<String> Function(String) g = f; g(File('lib/a.dart').readAsStringSync()); }
""",
      }),
      1,
      reason: '函数值：实参追不到',
    );
    expect(
      await hits(const <String, String>{
        'test/helpers/h2.dart': r"""
import 'dart:io';
import 'h.dart';
List<String> g(String p) => f(File(p).readAsStringSync());
List<String> ci() => g('.github/workflows/y.yml');
""",
        'test/b/b_test.dart': r"""
import '../helpers/h2.dart';
void main() { g('lib/a.dart'); }
""",
      }),
      1,
      reason: '包装层 helper 自己的调用点喂 YAML，外部调用方另有',
    );
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import 'dart:io';
import '../helpers/h.dart';
class X { void f(int a) {} }
void main() { f(File('lib/a.dart').readAsStringSync()); }
""",
      }),
      1,
      reason: '类体外的裸调用不会被同名实例方法遮蔽',
    );
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import '../helpers/h.dart';
part 'b_part.dart';
void main() {}
""",
        'test/b/b_part.dart': r"""
part of 'b_test.dart';
void x() { f(File('lib/a.dart').readAsStringSync()); }
""",
      }),
      1,
      reason: '导入方的 part 文件里的调用点',
    );
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import '../helpers/h.dart';
void main() { final List<String> Function(String) h = (String s) => <String>[]; h('x'); }
class Y {
  void f(String a) {}
  void run() => f('lib/a.dart');
}
""",
      }),
      0,
      reason: '同名局部变量与类体内的同名方法不是对它的引用',
    );
    // tear-off 按闭包算，不分公开 / 私有 / static / 局部：形参来自 `recv`。
    for (final String wrapper in <String>[
      'List<String> _scan(String p) => f(File(p).readAsStringSync());\n'
          "void main() { _scan('.github/workflows/x.yml'); "
          "['lib/a.dart'].map(_scan).toList(); }",
      'class _T { static List<String> scan(String p) => '
          'f(File(p).readAsStringSync()); }\n'
          "void main() { _T.scan('.github/workflows/x.yml'); "
          "['lib/a.dart'].map(_T.scan).toList(); }",
      'void main() {\n'
          '  List<String> scan(String p) => f(File(p).readAsStringSync());\n'
          "  scan('.github/workflows/x.yml');\n"
          "  ['lib/a.dart'].map(scan).toList();\n"
          '}',
    ]) {
      expect(
        await hits(<String, String>{
          'test/b/b_test.dart':
              "import 'dart:io';\nimport '../helpers/h.dart';\n$wrapper\n",
        }),
        1,
        reason: wrapper,
      );
    }
    expect(
      await hits(const <String, String>{
        'test/helpers/h2.dart': r"""
import 'dart:io';
import 'h.dart';
List<String> _one(String p) => f(File(p).readAsStringSync());
List<String> g(List<String> ps) => ps.expand(_one).toList();
List<String> ci() => _one('.github/workflows/y.yml');
""",
        'test/b/b_test.dart': r"""
import '../helpers/h2.dart';
void main() { g(<String>['lib/a.dart']); }
""",
      }),
      1,
      reason: '私有包装经公开入口 tear-off 出去：链沿 tear-off 外传到包装层入口',
    );
    expect(
      await hits(const <String, String>{
        'test/helpers/h2.dart': r"""
import 'dart:io';
import 'h.dart';
class W {
  W(this.p);
  final String p;
  List<String> run() => f(File(p).readAsStringSync());
}
List<String> ci() => W('.github/workflows/y.yml').run();
""",
        'test/b/b_test.dart': r"""
import '../helpers/h2.dart';
void main() { W('lib/a.dart').run(); }
""",
      }),
      1,
      reason: '包装层类：字段经构造器形参取值，外部构造调用方追不到',
    );
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import 'dart:io';
import '../helpers/h.dart';
class Fake {
  Fake(this.answer);
  final List<String> Function(String) answer;
  List<String> ask() => answer(File('ci.yml').readAsStringSync());
}
void main() { Fake(f).ask(); }
""",
      }),
      0,
      reason: '存进字段的函数值追到类体里对字段的调用（喂 YAML）',
    );
    const String instanceHelper = r"""
class S {
  List<String> k(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\w+):').allMatches(t)) m[1]!];
}
""";
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import 'dart:io';
import '../helpers/h.dart';
void main() { S().k(File('ci.yml').readAsStringSync()); }
""",
      }, source: instanceHelper),
      0,
      reason: '公开类的实例方法：接收者追到构造的外部调用点逐个绑定（喂 YAML）',
    );
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import 'dart:io';
import '../helpers/h.dart';
void main() { S().k(File('lib/a.dart').readAsStringSync()); }
""",
      }, source: instanceHelper),
      1,
      reason: '公开类的实例方法：外部调用点喂 Dart',
    );
    expect(
      await hits(const <String, String>{
        'test/b/b_test.dart': r"""
import 'dart:io';
import '../helpers/h.dart';
void run(dynamic s) { s.k(File('ci.yml').readAsStringSync()); }
""",
      }, source: instanceHelper),
      1,
      reason: '公开类的实例方法：外部调用点的接收者追不到类，按来源未知',
    );
  });

  test('判据自检：入口的全部引用按元素逐个归类（不变量）', () async {
    // 被扫 helper 的入口 `f` / `S.k` 在 a_test 只被喂了 YAML；b_test 换着花样引用它。全部引用
    // 都归得了类时按各调用点的实参判，有一处归不了类就按来源未知（算 Dart）。
    const String helper =
        "List<String> f(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\\w+):').allMatches(t)) m[1]!];\n";
    const String instance =
        "class S {\n  List<String> k(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\\w+):').allMatches(t)) m[1]!];\n}\n";
    Future<int> hits(
      String b, {
      String h2 = '',
      String source = helper,
      String call = 'f',
    }) async => (await dartSourceRegexCapturesIn(<String, String>{
      'test/helpers/h.dart': source,
      'test/helpers/h2.dart': "import 'h.dart';\n$h2",
      'test/a/a_test.dart':
          "import 'dart:io';\nimport '../helpers/h.dart';\n"
          "void main() { $call(File('.github/workflows/x.yml').readAsStringSync()); }\n",
      'test/b/b_test.dart':
          "import 'dart:io';\nimport '../helpers/h.dart';\n"
          "import '../helpers/h2.dart';\n$b\n",
    }, 'test/helpers/h.dart')).length;

    const String runner = '''
class Runner {
  Runner(this.cb);
  final List<String> Function(String) cb;
  List<String> ci() => cb('.github/workflows/y.yml');
  List<String> Function(String) get fn => cb;
}
''';
    const String maker = '''
List<String> Function(String) make() => (String t) => f(t);
''';
    const String forward = '''
class B {
  B(this.t);
  final String t;
  List<String> g() => f(t);
}
class C extends B {
  C(super.t);
}
''';
    expect(await hits('void x() {}', h2: runner), 0, reason: '只喂 YAML');
    expect(
      await hits(
        "void x() { Runner(f).fn(File('lib/a.dart').readAsStringSync()); }",
        h2: runner,
      ),
      1,
      reason: '存函数值的字段经 getter 交出去：按 getter 的读取去向归类，这里当场喂了 Dart',
    );
    expect(
      await hits(
        "void x() { make()(File('lib/a.dart').readAsStringSync()); }",
        h2: maker,
      ),
      1,
      reason: 'return 出去的闭包：追函数的调用结果，被当场喂了 Dart',
    );
    expect(
      await hits("void x() { make()('.github/workflows/z.yml'); }", h2: maker),
      0,
      reason: 'return 出去的闭包只被喂了 YAML',
    );
    expect(
      await hits(
        "void x() { C(File('lib/a.dart').readAsStringSync()).g(); }",
        h2: forward,
      ),
      1,
      reason: '子类构造器经隐式 super(…) 转发 super.t：来源取子类构造调用点的实参',
    );
    expect(
      await hits("void x() { C('.github/workflows/z.yml').g(); }", h2: forward),
      0,
      reason: '转发的实参只有 YAML',
    );
    expect(
      await hits(
        "class T extends S {}\nvoid x() { T().k(File('lib/a.dart').readAsStringSync()); }",
        source: instance,
        call: 'S().k',
      ),
      1,
      reason: '子类接收者解析到父类的方法',
    );
    expect(
      await hits(
        "void x() { <String>[File('lib/a.dart').readAsStringSync()].map(S().k).toList(); }",
        source: instance,
        call: 'S().k',
      ),
      1,
      reason: '实例方法 tear-off 按闭包算，形参来自接收者',
    );
    expect(
      await hits(
        "void x(dynamic s) { s.k('a'); }",
        source: instance,
        call: 'S().k',
      ),
      1,
      reason: 'dynamic 接收者按名字可能调到：归不了类',
    );
    expect(
      await hits(
        'void x(dynamic s) { s.k(); }',
        source: instance,
        call: 'S().k',
      ),
      0,
      reason: 'dynamic 调用的实参个数对不上，运行时进不了 k',
    );

    // 接口分派：`I.k` 的调用会落到 `S.k`；覆写树外接口的，实例可能被树外代码按接口调。
    const String viaInterface =
        'abstract class I { List<String> k(String t); }\n'
        "class S implements I {\n  @override\n  List<String> k(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\\w+):').allMatches(t)) m[1]!];\n}\n";
    expect(
      await hits(
        "void x() { final I i = S(); i.k(File('lib/a.dart').readAsStringSync()); }",
        source: viaInterface,
        call: 'S().k',
      ),
      1,
      reason: '经接口 I.k 调进 S.k 的实参也算',
    );
    expect(
      await hits(
        "void x() { final I i = S(); i.k(File('.github/workflows/y.yml').readAsStringSync()); }",
        source: viaInterface,
        call: 'S().k',
      ),
      0,
      reason: '经接口调进来的也只是 YAML',
    );
    const String viaExternal =
        "import 'dart:convert';\n"
        "class S extends Converter<String, List<String>> {\n  @override\n  List<String> convert(String t) => <String>[for (final RegExpMatch m in RegExp(r'(\\w+):').allMatches(t)) m[1]!];\n}\n";
    expect(
      await hits('', source: viaExternal, call: 'S().convert'),
      1,
      reason: '覆写树外接口的成员，树外代码可能按接口调：来源未知',
    );

    // 树外形参按类型判：吃接收者元素的回调（Iterable<E>.map）来源取接收者，别的归不了类。
    expect(
      await hits(
        "void x() { <String>[File('.github/workflows/y.yml').readAsStringSync()].map(f).toList(); }",
      ),
      0,
      reason: 'map 的回调吃的是接收者的元素（YAML）',
    );
    expect(
      await hits(
        'void x() { final List<List<String> Function(String)> fs = <List<String> Function(String)>[]; fs.add(f); }',
      ),
      1,
      reason: 'List<Fn>.add 把函数存起来，谁拿出来怎么调看不到',
    );
    expect(
      await hits("void x() { Function.apply(f, <Object>['a']); }"),
      1,
      reason: 'Function.apply 的实参由树外代码决定',
    );

    // 条件 import：分析器解析到 stub 的 f，VM 上加载的是 h.dart 的 f。
    expect(
      (await dartSourceRegexCapturesIn(<String, String>{
        'test/helpers/h.dart': helper,
        'test/helpers/stub.dart': 'List<String> f(String t) => <String>[];\n',
        'test/a/a_test.dart':
            "import 'dart:io';\nimport '../helpers/h.dart';\n"
            "void main() { f(File('.github/workflows/x.yml').readAsStringSync()); }\n",
        'test/b/b_test.dart':
            "import 'dart:io';\n"
            "import '../helpers/stub.dart' if (dart.library.io) '../helpers/h.dart';\n"
            "void main() { f(File('lib/a.dart').readAsStringSync()); }\n",
      }, 'test/helpers/h.dart')).length,
      1,
      reason: '条件 import 的分支，分析器与 VM 选的可能不同：来源未知',
    );

    // 闭包的形参按调用点区分（上下文敏感）：`runIn` 返回的闭包在 `snapshot` 里被调两次，
    // 只有喂给正则的那次的实参算数，另一处调用点的 `.dart` 路径不并进来
    // 程序名不是 git：起 git 的调用点归 git_entry_env 守卫管，这里只测数据流。
    const String fileRunner = r'''
import 'dart:io';
typedef Runner = Future<ProcessResult> Function(List<String> args);
Runner runIn(String root) =>
    (List<String> args) => Process.run('cat', args, workingDirectory: root);
Future<String> snapshot(Runner run) async {
  await run(<String>['lib/x.dart']);
  return '${(await run(<String>['--version'])).stdout}';
}
''';
    Future<int> closureHits(
      String main,
    ) async => (await dartSourceRegexCapturesIn(<String, String>{
      'tool/r.dart': fileRunner,
      'test/a/a_test.dart':
          "import '../../tool/r.dart';\nFuture<void> main() async {\n$main\n}\n",
    }, 'test/a/a_test.dart')).length;
    expect(
      await closureHits(
        r"  RegExp(r'(\w+)').firstMatch(await snapshot(runIn('/tmp/r')));",
      ),
      0,
      reason: '闭包形参只绑这一次调用的实参，别处调用点的 .dart 不并进来',
    );
    expect(
      await closureHits(
        "  final Runner run = runIn('/tmp/r');\n"
        r"  RegExp(r'(\w+)').firstMatch('${(await run(<String>['lib/y.dart'])).stdout}');",
      ),
      1,
      reason: '这一次调用的实参就是 .dart 路径',
    );
  });

  test('判据自检：已证明是 Dart 与来源判不了分开报；写进同一对象的实参算来源', () async {
    // [RegexCapture.proven]：追到 `.dart` 路径为真；只经过来源未知的形参为假（只有后者能进
    // _notDartSource）。
    Future<List<RegexCapture>> scan(
      String body,
    ) => dartSourceRegexCapturesIn(<String, String>{
      'test/a/a_test.dart':
          "import 'dart:async';\nimport 'dart:io';\n"
          "String? cap(String t) => RegExp(r'x: (\\w+)').firstMatch(t)?.group(1);\n"
          'void main() {\n$body\n}\n',
    }, 'test/a/a_test.dart');
    final List<RegexCapture> proven = await scan(
      "  cap(File('lib/a.dart').readAsStringSync());",
    );
    expect(proven.single.proven, isTrue, reason: '追到了 .dart 路径');
    final List<RegexCapture> undetermined = await scan(
      '  final List<void Function(String)> hs = <void Function(String)>[];\n'
      '  hs.add((String t) { cap(t); });',
    );
    expect(
      undetermined.single.proven,
      isFalse,
      reason: '回调存进 List 由谁调看不到：来源判不了，不是已证明',
    );
    // Completer / StreamController：接收者追到对象，同对象上写入方法的实参都是来源。
    expect(
      (await scan(
        '  final Completer<String> c = Completer<String>();\n'
        '  c.future.then((String t) => cap(t));\n'
        "  c.complete(File('lib/a.dart').readAsStringSync());",
      )).length,
      1,
      reason: 'complete 的实参是 future 的来源',
    );
    expect(
      (await scan(
        '  final StreamController<String> c = StreamController<String>();\n'
        '  c.stream.listen((String t) => cap(t));\n'
        "  c.sink.add(File('.github/workflows/x.yml').readAsStringSync());",
      )).length,
      0,
      reason: 'sink.add 写进去的只是 YAML',
    );
  });

  test('判据自检：惰性字段初值与生成器 yield 出来的读盘文本照样追到', () async {
    // 共享语料（test/helpers/source_corpus.dart）的 `SourceFile.text` 是 `late final` 字段
    // 初值里读盘；守卫常把文件包成 record 从 `sync*` 里 yield 出来。两条路都追不进去时，
    // 读出来的 Dart 源码会被判成「纯内存字符串」，拿正则抠值就漏判。
    Future<List<RegexCapture>> scan(String helper, String use) =>
        dartSourceRegexCapturesIn(<String, String>{
          'test/helpers/h.dart': "import 'dart:io';\n$helper\n",
          'test/a/a_test.dart':
              "import '../helpers/h.dart';\n"
              'void main() {\n$use\n}\n',
        }, 'test/a/a_test.dart');
    expect(
      (await scan(
        'final class Src {\n'
            '  Src(this.path);\n'
            '  final String path;\n'
            '  late final String text = File(path).readAsStringSync();\n'
            '}\n'
            "List<Src> sources() => <Src>[Src('lib/a.dart')];",
        "  for (final Src s in sources()) RegExp(r'x: (\\w+)').firstMatch(s.text);",
      )).length,
      1,
      reason: '实例字段的初值读了 .dart 文件',
    );
    expect(
      (await scan(
        'Iterable<({String rel, String text})> files() sync* {\n'
            "  yield (rel: 'a', text: File('lib/a.dart').readAsStringSync());\n"
            '}',
        '  for (final ({String rel, String text}) f in files()) {\n'
            "    RegExp(r'x: (\\w+)').firstMatch(f.text);\n"
            '  }',
      )).length,
      1,
      reason: 'sync* 生成器 yield 出来的元素读了 .dart 文件',
    );
    expect(
      (await scan(
        'Iterable<String> files() sync* {\n'
            "  yield File('assets/a.css').readAsStringSync();\n"
            '}',
        "  for (final String t in files()) RegExp(r'x: (\\w+)').firstMatch(t);",
      )).length,
      0,
      reason: 'yield 出来的是 CSS：不是 Dart',
    );
  });

  test('判据自检：列目录再按扩展名过滤，元素的扩展名取过滤条件里的字面量', () async {
    Future<List<RegexCapture>> scan(
      String filter, [
      List<RegexClearance>? cleared,
    ]) => dartSourceRegexCapturesIn(
      <String, String>{
        'test/a/a_test.dart':
            "import 'dart:io';\n"
            'void main() {\n'
            '  final List<File> fs = Directory(\'x\')\n'
            '      .listSync(recursive: true)\n'
            '      .whereType<File>()\n'
            '      .where((File f) => $filter)\n'
            '      .toList()\n'
            '    ..sort((File a, File b) => a.path.compareTo(b.path));\n'
            '  for (final File p in fs) {\n'
            "    for (final RegExpMatch m in RegExp(r'^\\+\\+\\+ b/(\\S+)')\n"
            '        .allMatches(p.readAsStringSync())) {\n'
            '      print(m.group(1));\n'
            '    }\n'
            '  }\n'
            '}\n',
      },
      'test/a/a_test.dart',
      cleared: cleared,
    );
    // 名单外的扩展名（`.patch`）也定成非 Dart：扩展名来自过滤条件，不看名单。不算的那一处
    // 连同证据输出，行号与算捕获时同一口径（regex_ledger_monotonic 逐处对证据）。
    final List<RegexClearance> cleared = <RegexClearance>[];
    expect(await scan("f.path.endsWith('.patch')", cleared), isEmpty);
    // 判据按需解析时查询会重跑（settle），证据只取最后完整的那一遍，不重复。
    expect(cleared, hasLength(1));
    expect(cleared.single.line, 10);
    expect(cleared.single.proofs.single.kind, 'nonDartLiteral');
    final RegexProofItem item = cleared.single.proofs.single.items.single;
    expect(
      (item.text, item.file, item.line),
      ('.patch', 'test/a/a_test.dart', 6),
    );
    // 源节点链：捕获那一行读的 `p` 在第 9 行（for-in）声明，取自 `fs`（第 3 行声明）。
    expect(item.chain, <RegexLink?>[
      (
        name: 'p',
        file: 'test/a/a_test.dart',
        line: 9,
        callFile: '',
        callLine: 0,
      ),
      (
        name: 'fs',
        file: 'test/a/a_test.dart',
        line: 3,
        callFile: '',
        callLine: 0,
      ),
    ]);
    expect(cleared.single.evidence, contains('列目录按扩展名过滤 .patch'));
    expect(
      await scan("f.path.endsWith('.diff') || f.path.endsWith('.PATCH')"),
      isEmpty,
    );
    expect(
      await scan("f.path.endsWith('.patch') && !f.path.contains('tmp')"),
      isEmpty,
    );
    // `.dart` 即已证明是 Dart。
    final List<RegexCapture> dart = await scan("f.path.endsWith('_test.dart')");
    expect(dart.single.proven, isTrue);
    expect(dart.single.line, 10);
    expect(dart.single.evidence, contains('已证明 Dart'));
    expect(
      (await scan(
        "f.path.endsWith('.patch') || f.path.endsWith('.dart')",
      )).single.proven,
      isTrue,
    );
    // 保证不了扩展名的谓词（否定、`||` 一边没有过滤）照旧：读了文件、看不出扩展名，算 Dart。
    expect(await scan("!f.path.endsWith('.patch')"), hasLength(1));
    expect(
      await scan("f.path.endsWith('.patch') || f.path.contains('x')"),
      hasLength(1),
    );
  });

  test('test/ 下不拿正则从 Dart 源码原文抠值；其余正则捕获只减不增', () async {
    final Map<String, List<RegexCapture>> found = await regexCapturesUnderTest(
      Directory.current.path,
    );
    final Map<String, int> exemptable = regexExemptableCounts(found);
    final List<String> problems = <String>[
      ...regexValueCaptureProblems(found, <String, Set<String>>{
        for (final MapEntry<String, Map<String, (String, int)>> f
            in _notDartSource.entries)
          f.key: f.value.keys.toSet(),
      }),
      for (final MapEntry<String, Map<String, (String, int)>> f
          in _notDartSource.entries)
        for (final MapEntry<String, (String, int)> e in f.value.entries)
          if (exemptable['${f.key} ⟂ ${e.key}'] ?? 0 case final int now
              when now != e.value.$2)
            now > e.value.$2
                ? '${f.key} 的 ${e.key} 判不了来源的值捕获 ${e.value.$2} → $now：'
                      '新增的改走语法树或改进判据，不许往 _notDartSource 里加'
                : '${f.key} 的 ${e.key} 判不了来源的值捕获已从 ${e.value.$2} 减到 '
                      '$now：把 _notDartSource 里的处数改成 $now'
                      '${now == 0 ? '（删掉这一条）' : ''}',
    ];
    final Map<String, int> counts = regexLedgerCounts(found);
    for (final String path in <String>{
      ...counts.keys,
      ...regexDartSourceCaptureLedger.keys,
    }) {
      final int now = counts[path] ?? 0;
      final int was = regexDartSourceCaptureLedger[path] ?? 0;
      if (now > was) {
        problems.add(
          '$path 对 Dart 源码原文的正则捕获 $was → $now：新增的改走 '
          'dart_decl_ast.dart 的语法树查询，不许往账本里加',
        );
      } else if (now < was) {
        problems.add(
          '$path 的正则捕获已从 $was 减到 $now：把 '
          'regex_dart_source_capture_ledger.dart 里的登记数改成 $now'
          '${now == 0 ? '（删掉这一行）' : ''}',
        );
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
    // 首次解析要把 package:fushi 的 lib/ 建成元素模型，冷启动约 40 秒。
  }, timeout: const Timeout(Duration(minutes: 10)));

  // 「表相对基线只随判据收紧而升」要全历史，不在本测试里比（dist worker 拿的是工作树快照、
  // PR CI 多数 job 是浅克隆）：由 tool/test_flow/regex_ledger_monotonic.dart 在
  // history-guard.yml 的全历史 job 里跑。这里对它的判据做自检，基线文本 / 两版判据的计数
  // 直接注入，不碰 git。
  group('只随判据收紧而升（tool/test_flow/regex_ledger_monotonic.dart）', () {
    test('严格读法读得懂两张表现状，读出来的与现状一致', () {
      final TableRead ledger = readLedger(
        File(
          'test/build/regex_dart_source_capture_ledger.dart',
        ).readAsStringSync(),
        strict: true,
      );
      expect(ledger.problems, isEmpty);
      expect(ledger.table, regexDartSourceCaptureLedger);
      final TableRead exemptions = readExemptions(
        File(
          'test/build/regex_declaration_body_guard_test.dart',
        ).readAsStringSync(),
        strict: true,
      );
      expect(exemptions.problems, isEmpty);
      expect(exemptions.table, <String, int>{
        for (final MapEntry<String, Map<String, (String, int)>> f
            in _notDartSource.entries)
          for (final MapEntry<String, (String, int)> p in f.value.entries)
            '${f.key} ⟂ ${p.key}': p.value.$2,
      });
    });

    const String ledger =
        'const Map<String, int> regexDartSourceCaptureLedger = <String, int>{\n'
        "  'test/a.dart': 1,\n"
        '};\n';
    const String guard =
        'const Map<String, Map<String, (String, int)>> _notDartSource =\n'
        '    <String, Map<String, (String, int)>>{\n'
        "  'test/x.dart': <String, (String, int)>{r'p': ('css', 1)},\n"
        '};\n';

    test('HEAD 侧严格：处数只能是字面量，换写法躲比较的一律红；基线侧宽松', () {
      expect(readLedger(ledger, strict: true).problems, isEmpty);
      expect(readExemptions(guard, strict: true).problems, isEmpty);
      final Map<String, String> ledgerVariants = <String, String>{
        '改变量名': ledger.replaceFirst(
          'regexDartSourceCaptureLedger',
          'regexLedger2',
        ),
        '展开':
            "const Map<String, int> _extra = <String, int>{'test/b.dart': 5};\n"
            '${ledger.replaceFirst('};', '  ..._extra,\n};')}',
        '相邻字符串拼的键': ledger.replaceFirst('};', "  'test/' 'b.dart': 4,\n};"),
        '值不是字面量': 'const int n = 7;\n${ledger.replaceFirst('1,', 'n,')}',
        '集合 if':
            'const bool t = true;\n'
            "${ledger.replaceFirst('};', "  if (t) 'test/b.dart': 4,\n};")}",
        '集合 for': ledger.replaceFirst(
          '};',
          "  for (final String f in <String>['test/b.dart']) f: 4,\n};",
        ),
        '插值的键': ledger.replaceFirst("'test/a.dart'", "'test/\${'a'}.dart'"),
        '重复的键': ledger.replaceFirst('};', "  'test/a.dart': 1,\n};"),
        '文件不存在': '',
      };
      for (final MapEntry<String, String> v in ledgerVariants.entries) {
        expect(
          readLedger(v.value.isEmpty ? null : v.value, strict: true).problems,
          isNotEmpty,
          reason: '账本：${v.key}',
        );
      }
      final Map<String, String> guardVariants = <String, String>{
        '改变量名': guard.replaceFirst('_notDartSource', '_notDartSource2'),
        '处数不是字面量':
            "const int k = 9;\n${guard.replaceFirst("('css', 1)", "('css', k)")}",
        '旧格式（值只是字符串）': guard.replaceFirst("('css', 1)", "'css'"),
        '内层展开': guard.replaceFirst(
          "r'p': ('css', 1)",
          "r'p': ('css', 1), ..._more",
        ),
        '外层集合 if': guard.replaceFirst(
          '};',
          "  if (true) 'test/y.dart': <String, (String, int)>{},\n};",
        ),
        '记录带命名字段': guard.replaceFirst("('css', 1)", "('css', n: 1)"),
      };
      for (final MapEntry<String, String> v in guardVariants.entries) {
        expect(
          readExemptions(v.value, strict: true).problems,
          isNotEmpty,
          reason: '豁免表：${v.key}',
        );
      }
      // 基线侧宽松：旧格式按 1 处算，读不懂的跳过、不报。
      expect(
        readExemptions(
          guard.replaceFirst("('css', 1)", "'css'"),
          strict: false,
        ).table,
        <String, int>{'test/x.dart ⟂ p': 1},
      );
      expect(readLedger(ledgerVariants['展开'], strict: false).problems, isEmpty);
    });

    test('上调：新键与处数变大算，下调与删键不算', () {
      final Map<String, int> was = readLedger(ledger, strict: false).table;
      expect(raisesOf(was, was), isEmpty);
      expect(
        raisesOf(
          was,
          readLedger(ledger.replaceFirst('1,', '2,'), strict: true).table,
        ),
        <String, (int, int)>{'test/a.dart': (1, 2)},
      );
      expect(
        raisesOf(
          was,
          readLedger(
            ledger.replaceFirst('};', "  'test/b.dart': 3,\n};"),
            strict: true,
          ).table,
        ),
        <String, (int, int)>{'test/b.dart': (0, 3)},
      );
      expect(raisesOf(was, <String, int>{}), isEmpty);
    });

    test('归因：表的上调只放行有升级依据的部分', () {
      List<String> attribute((int, int) raise, int allowance) =>
          attributionProblems(
            table: '账本',
            raises: <String, (int, int)>{'test/a.dart': raise},
            allowance: <String, int>{'test/a.dart': allowance},
          );
      // 变异：判据只改了空格 / 注释（没有升级），表却上调了 → 红。
      expect(attribute((1, 2), 0), hasLength(1));
      // 真收紧判据：一处升级 → 放行一处。
      expect(attribute((1, 2), 1), isEmpty);
      // 代码引入一处 + 收紧一处：只放行收紧的那一处。
      expect(attribute((1, 3), 1), hasLength(1));
    });

    test('判据只许收紧：判据有改动就两版各扫，逐处按类别比、降级要有核验得过的证据', () {
      const Map<String, String> judge = <String, String>{
        'fushi/test/helpers/dart_source_regex_scan.dart': 'a',
        'fushi/test/helpers/ast_receiver.dart': 'b',
      };
      // 判据闭包任何文件的增、删、改都触发两版各扫（不只在表有上调时）。
      expect(judgeDiff(judge, judge), isEmpty);
      expect(
        judgeDiff(judge, <String, String>{...judge, judge.keys.last: 'b2'}),
        <String>['fushi/test/helpers/ast_receiver.dart'],
      );
      expect(
        judgeDiff(judge, <String, String>{
          ...judge,
          'fushi/test/helpers/new.dart': 'c',
        }),
        <String>['fushi/test/helpers/new.dart'],
      );
      expect(
        judgeDiff(judge, <String, String>{judge.keys.first: 'a'}),
        <String>['fushi/test/helpers/ast_receiver.dart'],
      );

      // 被扫的树（本脚本核验证据时读的原文）。第 5 行的捕获读 for-in 变量 `p`，`p` 来自
      // `fs`，`fs` 是列目录按 `.patch` 过滤的结果；第 4 行的 `theme.css` 与第 5 行的捕获无关。
      const Map<String, String> tree = <String, String>{
        'test/a.dart':
            'void main() {\n'
            "  final fs = Directory('x').listSync().where((f) => f.path.endsWith('.patch'));\n"
            "  RegExp(r'^ab+c').firstMatch(t);\n"
            "  final css = 'theme.css';\n"
            "  for (final p in fs) { RegExp(r'(a)').firstMatch(p.readAsStringSync()); }\n"
            "  RegExp(r'(b)').firstMatch(css);\n"
            "  final re = RegExp(r'x+y');\n"
            '  re.firstMatch(css);\n'
            '}\n',
      };
      String? source(String file) => tree[file];
      CaptureClass c(int rank, [List<String> ps = const <String>[]]) =>
          (rank: rank, patterns: ps);
      Proof proof(String kind, List<ProofItem> items) =>
          (kind: kind, items: items);
      ChainLink hop(String name, int line) => (
        name: name,
        file: 'test/a.dart',
        line: line,
        callFile: '',
        callLine: 0,
      );
      ProofItem lit(String text, int line, List<ChainLink?>? chain) =>
          (text: text, file: 'test/a.dart', line: line, chain: chain);
      final Proof patch = proof('nonDartLiteral', <ProofItem>[
        lit('.patch', 2, <ChainLink?>[hop('p', 5), hop('fs', 2)]),
      ]);
      CaptureComparison cmp(
        Map<String, List<CaptureClass>> base,
        Map<String, List<CaptureClass>> head, [
        Map<String, List<List<Proof>>> cleared =
            const <String, List<List<Proof>>>{},
      ]) => compareCaptures(
        base: base,
        head: head,
        headCleared: cleared,
        source: source,
      );
      List<String> dropAt(int line, Proof p) => cmp(
        <String, List<CaptureClass>>{
          'test/a.dart:$line': <CaptureClass>[c(1)],
        },
        <String, List<CaptureClass>>{},
        <String, List<List<Proof>>>{
          'test/a.dart:$line': <List<Proof>>[
            <Proof>[p],
          ],
        },
      ).problems;

      // 判据变准：一处非值捕获不再算，证据是从捕获点逐跳追到的 `.patch` 字面量 → 放行。
      final CaptureComparison precise = cmp(
        <String, List<CaptureClass>>{
          'test/a.dart:5': <CaptureClass>[c(1)],
        },
        <String, List<CaptureClass>>{},
        <String, List<List<Proof>>>{
          'test/a.dart:5': <List<Proof>>[
            <Proof>[patch],
          ],
        },
      );
      expect(precise.problems, isEmpty);
      expect(precise.released.single, contains("'.patch' @ test/a.dart:2"));
      // 「正则不含捕获组」：正则直接是捕获那一行 `RegExp(...)` 的实参，或经链追到。
      expect(
        dropAt(
          3,
          proof('noGroup', <ProofItem>[lit('^ab+c', 0, const <ChainLink?>[])]),
        ),
        isEmpty,
      );
      expect(
        dropAt(
          8,
          proof('noGroup', <ProofItem>[
            lit('x+y', 0, <ChainLink?>[hop('re', 7)]),
          ]),
        ),
        isEmpty,
      );
      // 复审变异：指向同文件不相干的字面量——无链、链的名字在捕获那一行没被引用、链指向
      // 不相干的声明、正则其实是同文件另一行的——一律红。
      for (final Proof unrelated in <Proof>[
        proof('nonDartLiteral', <ProofItem>[
          lit('theme.css', 4, const <ChainLink?>[]),
        ]),
        proof('nonDartLiteral', <ProofItem>[
          lit('theme.css', 4, <ChainLink?>[hop('css', 4)]),
        ]),
        proof('nonDartLiteral', <ProofItem>[
          lit('theme.css', 4, <ChainLink?>[hop('p', 4)]),
        ]),
        proof('noGroup', <ProofItem>[lit('^ab+c', 0, const <ChainLink?>[])]),
        proof('noGroup', <ProofItem>[
          lit('x+y', 0, <ChainLink?>[hop('re', 7)]),
        ]),
      ]) {
        expect(dropAt(5, unrelated), hasLength(1), reason: '$unrelated');
      }
      // 第 6 行确实读 `css`：链 css@4 追到 `theme.css`，放行（对照上面同一字面量在第 5 行红）。
      expect(
        dropAt(
          6,
          proof('nonDartLiteral', <ProofItem>[
            lit('theme.css', 4, <ChainLink?>[hop('css', 4)]),
          ]),
        ),
        isEmpty,
      );
      // 变异：判据跳过某个文件（没有证据）→ 红。
      expect(
        cmp(<String, List<CaptureClass>>{
          'test/b.dart:5': <CaptureClass>[c(1)],
        }, <String, List<CaptureClass>>{}).problems,
        <Matcher>[allOf(contains('test/b.dart:5'), contains('判据放宽'))],
      );
      // 复审变异 1：一律报「纯内存字符串」/「没有调用点绑定」——判据之外核验不了 → 红。
      for (final String kind in <String>['memory', 'noBinding']) {
        expect(
          cmp(
            <String, List<CaptureClass>>{
              'test/a.dart:5': <CaptureClass>[c(3)],
            },
            <String, List<CaptureClass>>{},
            <String, List<List<Proof>>>{
              'test/a.dart:5': <List<Proof>>[
                <Proof>[proof(kind, const <ProofItem>[])],
              ],
            },
          ).problems,
          hasLength(1),
          reason: kind,
        );
      }
      // 核验不过的证据：行号对不上、字面量不存在、文件不对、正则其实有组、正则不在那里、
      // 没带链、链里有判据说不出的一步、空证据。
      final List<ChainLink?> good = <ChainLink?>[hop('p', 5), hop('fs', 2)];
      for (final Proof bad in <Proof>[
        proof('nonDartLiteral', <ProofItem>[lit('.patch', 3, good)]),
        proof('nonDartLiteral', <ProofItem>[lit('x.yml', 2, good)]),
        proof('nonDartLiteral', <ProofItem>[
          (text: '.patch', file: 'test/zz.dart', line: 2, chain: good),
        ]),
        proof('nonDartLiteral', <ProofItem>[
          lit('.patch', 2, <ChainLink?>[hop('p', 5), hop('fs', 3)]),
        ]),
        proof('noGroup', <ProofItem>[lit('(a)', 0, const <ChainLink?>[])]),
        proof('noGroup', <ProofItem>[lit('abc', 0, const <ChainLink?>[])]),
        proof('nonDartLiteral', <ProofItem>[lit('.patch', 2, null)]),
        proof('nonDartLiteral', <ProofItem>[
          lit('.patch', 2, <ChainLink?>[hop('p', 5), null]),
        ]),
        proof('nonDartLiteral', const <ProofItem>[]),
      ]) {
        expect(dropAt(5, bad), hasLength(1), reason: '$bad');
      }
      // 一处用途里有一个调用点绑定的证据核验不过，整处不算。
      expect(
        cmp(
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[c(1)],
          },
          <String, List<CaptureClass>>{},
          <String, List<List<Proof>>>{
            'test/a.dart:5': <List<Proof>>[
              <Proof>[patch, proof('memory', const <ProofItem>[])],
            ],
          },
        ).problems,
        hasLength(1),
      );
      // 复审变异 2：值捕获（已证明 Dart，3）改判成非值捕获（1）并登账：处数不变也红，且
      // 不给账本升级额度。
      final CaptureComparison demoted = cmp(
        <String, List<CaptureClass>>{
          'test/a.dart:5': <CaptureClass>[c(3)],
        },
        <String, List<CaptureClass>>{
          'test/a.dart:5': <CaptureClass>[c(1)],
        },
      );
      expect(demoted.problems, <Matcher>[contains('降级')]);
      // 已证明 → 判不了（3 → 2）同样是降级。
      expect(
        cmp(
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[
              c(3, <String>['x']),
            ],
          },
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[
              c(2, <String>['x']),
            ],
          },
        ).problems,
        hasLength(1),
      );
      // 降级连证据也不放：降到 0 以外没有可核验的证据类型（同一行挂一条核验得过的证据也不行）。
      expect(
        cmp(
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[c(3)],
          },
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[c(1)],
          },
          <String, List<List<Proof>>>{
            'test/a.dart:5': <List<Proof>>[
              <Proof>[patch],
            ],
          },
        ).problems,
        <Matcher>[contains('降级')],
      );
      // 同一行一处不再算（有证据）、另一处不变：放行。
      expect(
        cmp(
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[c(3), c(1)],
          },
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[c(1)],
          },
          <String, List<List<Proof>>>{
            'test/a.dart:5': <List<Proof>>[
              <Proof>[patch],
            ],
          },
        ).problems,
        isEmpty,
      );
      // 升级：新认出的非值捕获给账本额度，判不了的值捕获给豁免额度，不变不给。
      final CaptureComparison up = cmp(
        <String, List<CaptureClass>>{
          'test/a.dart:5': <CaptureClass>[c(1)],
          'test/a.dart:6': <CaptureClass>[
            c(1, <String>['p']),
          ],
        },
        <String, List<CaptureClass>>{
          'test/a.dart:5': <CaptureClass>[c(1), c(1)],
          'test/a.dart:6': <CaptureClass>[
            c(2, <String>['p']),
          ],
          'test/a.dart:7': <CaptureClass>[c(3)],
        },
      );
      expect(up.problems, isEmpty);
      expect(up.ledgerAllowance, <String, int>{'test/a.dart': 1});
      expect(up.exemptAllowance, <String, int>{'test/a.dart ⟂ p': 1});
      expect(
        cmp(
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[c(1)],
          },
          <String, List<CaptureClass>>{
            'test/a.dart:5': <CaptureClass>[c(1)],
          },
        ).ledgerAllowance,
        isEmpty,
      );

      // 本脚本自己的正则解析。
      expect(regexHasGroup(r'a(b)c'), isTrue);
      expect(regexHasGroup(r'a(?<n>b)c'), isTrue);
      expect(regexHasGroup(r'a(?:b)(?=c)(?!d)(?<=e)(?<!f)'), isFalse);
      expect(regexHasGroup(r'a\(b\)'), isFalse);
      expect(regexHasGroup(r'[(]x[^)(]'), isFalse);
      expect(nonDartText('.patch'), isTrue);
      expect(nonDartText('ci/a.dart.yml'), isFalse);
      expect(nonDartText('noext'), isFalse);
    });

    test('判据闭包按语法树取：入口及它相对 import 的文件；缺入口的基线判红', () {
      final Map<String, String> closure = judgeClosure((String path) {
        final File f = File('../$path');
        return f.existsSync() ? f.readAsStringSync() : null;
      });
      expect(
        closure.keys,
        containsAll(<String>[
          'fushi/test/helpers/dart_source_regex_scan.dart',
          'fushi/test/helpers/dart_resolved_tree.dart',
          'fushi/test/helpers/ast_receiver.dart',
          'fushi/test/helpers/sdk_dart_executable.dart',
        ]),
      );
      // 有上调时两版判据都要带入口：现在的判据带着；早于 #4830 的基线（逐文件的旧扫描器）
      // 判红、让分支先合 develop，不做旧版兼容。
      expect(
        staleJudgeProblem(
          closure['fushi/test/helpers/dart_source_regex_scan.dart']!,
          label: 'HEAD',
          evidence: true,
        ),
        isNull,
      );
      expect(
        staleJudgeProblem(
          'List<RegexCapture> dartSourceRegexCaptures(String source) => [];',
          label: '基线',
        ),
        allOf(isNotNull, contains('git merge origin/develop')),
      );
    });
  });
}

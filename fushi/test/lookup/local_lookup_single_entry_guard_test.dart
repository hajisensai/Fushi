// 本机查词只有一条管线、查词 service 只有一个入口——再写第二条就红。
//
// 架构重构 J2 之前：app 与无头服务端各有一套「清洗 → 对齐 → 引擎请求 → 结果」，
// 查词 service 每多一个请求维度就多一个探测式可选接口（popup / 语言 / ruby /
// 请求方词典选择 / 计时），分派函数按 `service is X` 逐层判。收成一处之后由本守卫
// 盯住三件事：
//
// 1. 引擎请求（`FushiLookupRequest(` / `.lookupInBackground(`）只在管线文件
//    `packages/fushi_dictionary/lib/src/lookup/local_lookup.dart` 里拼、里发；
// 2. 查询串清洗 / 对齐 / 单汉字判定没有第二份（旧名字不得复活）；
// 3. 查词 service 不再有探测式可选接口与按类型分派。
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  final String root = _repoRoot();

  /// 各包 `lib/`（加服务端 / CLI 的 `bin/`）下的全部 Dart 源码，相对仓库根的 posix 路径。
  Map<String, String> sources() {
    final Map<String, String> out = <String, String>{};
    final List<Directory> roots = <Directory>[
      Directory(p.join(root, 'fushi', 'lib')),
      for (final FileSystemEntity e in Directory(
        p.join(root, 'packages'),
      ).listSync())
        if (e is Directory) ...<Directory>[
          Directory(p.join(e.path, 'lib')),
          Directory(p.join(e.path, 'bin')),
        ],
    ];
    for (final Directory dir in roots) {
      if (!dir.existsSync()) continue;
      for (final FileSystemEntity f in dir.listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        if (f.path.endsWith('.g.dart')) continue;
        out[p.posix.joinAll(p.split(p.relative(f.path, from: root)))] = f
            .readAsStringSync();
      }
    }
    return out;
  }

  /// 去掉行注释后的代码行（守卫只看代码，不看说明文字）。
  String codeOf(String source) => source
      .split('\n')
      .where((String line) => !line.trimLeft().startsWith('//'))
      .join('\n');

  test('扫描面非空（路径没写错）', () {
    final Map<String, String> all = sources();
    expect(all.length, greaterThan(500));
    expect(
      all.keys,
      contains('packages/fushi_dictionary/lib/src/lookup/local_lookup.dart'),
    );
  });

  test('引擎请求只在本机查词管线里拼、里发', () {
    const Set<String> allowed = <String>{
      // 管线本身。
      'packages/fushi_dictionary/lib/src/lookup/local_lookup.dart',
      // 请求类型与后台执行的定义处。
      'packages/fushi_dictionary/lib/src/engine/background_lookup.dart',
      'packages/fushi_dictionary/lib/src/engine/fushidicts.dart',
    };
    final List<String> offenders = <String>[];
    sources().forEach((String path, String source) {
      if (allowed.contains(path)) return;
      final String code = codeOf(source);
      if (code.contains('FushiLookupRequest(') ||
          code.contains('.lookupInBackground(')) {
        offenders.add(path);
      }
    });
    expect(
      offenders,
      isEmpty,
      reason:
          '本机查词一律走 prepareLookupText → runLocalLookup（local_lookup.dart）；'
          '自己拼 FushiLookupRequest 就是第二条管线：清洗、单汉字判定、词典选择的'
          '执行点都会跟着分叉',
    );
  });

  test('查询串清洗 / 对齐 / 单汉字判定没有第二份', () {
    final RegExp revived = RegExp(
      r'\b(normalizeSearchTerm|normalizeServerSearchTerm|'
      r'alignRubySpansToSearchTerm|alignServerRubySpans|isSingleKanjiTerm|'
      r'resolveServerDictionarySelection|DictionaryLookupFilters|'
      r'kServerMaxLookupInputChars)\b',
    );
    final List<String> offenders = <String>[];
    sources().forEach((String path, String source) {
      if (revived.hasMatch(codeOf(source))) offenders.add(path);
    });
    expect(
      offenders,
      isEmpty,
      reason:
          '清洗与对齐用 fushi_dictionary 的 normalizeLookupTerm / '
          'alignLookupRubySpans / isSingleKanji（lookup_text.dart），词典选择用 '
          'DictionarySelection（dictionary_selection.dart）',
    );
    // 各自只有一个定义处。
    final Map<String, String> defs = <String, String>{
      'String normalizeLookupTerm(':
          'packages/fushi_dictionary/lib/src/lookup/lookup_text.dart',
      'bool isSingleKanji(':
          'packages/fushi_dictionary/lib/src/lookup/lookup_text.dart',
      'class DictionarySelection {':
          'packages/fushi_dictionary/lib/src/lookup/dictionary_selection.dart',
      'const int kMaxLookupInputChars =':
          'packages/fushi_dictionary/lib/src/lookup/lookup_text.dart',
    };
    final Map<String, String> all = sources();
    defs.forEach((String needle, String home) {
      expect(
        <String>[
          for (final MapEntry<String, String> e in all.entries)
            if (codeOf(e.value).contains(needle)) e.key,
        ],
        <String>[home],
        reason: '`$needle` 只能定义在 $home',
      );
    });
  });

  test('查词 service 没有探测式可选接口，也没有按类型分派', () {
    final RegExp probe = RegExp(
      r'\bFushiRemote(Popup|TimedPopup|Language|Ruby|Filtered)LookupService\b|'
      r'\b(searchRemoteDictionaryForRequest|'
      r'searchRemoteDictionaryPopupForRequest|hasPopupFastPath|'
      r'usesRemoteFilteredLookup)\b',
    );
    final List<String> offenders = <String>[];
    sources().forEach((String path, String source) {
      if (probe.hasMatch(codeOf(source))) offenders.add(path);
    });
    expect(
      offenders,
      isEmpty,
      reason:
          '查词请求的新维度加成 LookupQuery 的字段（lookup_query.dart），实现方在 '
          'LookupOutcome 里报告做没做；不再加「service is X」式的可选接口',
    );
    final String service = File(
      p.join(
        root,
        'packages',
        'fushi_engine',
        'lib',
        'sync',
        'fushi_remote_lookup_service.dart',
      ),
    ).readAsStringSync();
    expect(
      service,
      contains('Future<LookupOutcome> lookup(LookupQuery query);'),
      reason: '查词 service 的唯一入口',
    );
  });

  // 架构重构 J3：引擎装载只有「派生 spec → schedule → 后台 isolate 装」一条路。
  test('宿主代码不在自己的 isolate 上同步装载词典引擎', () {
    const String engine =
        'packages/fushi_dictionary/lib/src/engine/fushidicts.dart';
    // 同步立刻装载的入口只留给引擎自己与测试；宿主唯一的例外是无头服务端启动时
    // 探原生库的空调用 `FushiDicts.initializeTyped()`（不装任何词典）。
    final RegExp syncLoad = RegExp(
      r'FushiDicts\s*\.\s*(initialize|rebuild|scheduleTyped|loadPendingNow)\s*\('
      r'|FushiDicts\s*\.\s*initializeTyped\s*\(\s*[^)\s]',
    );
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources().entries)
        if (e.key != engine && syncLoad.hasMatch(codeOf(e.value))) e.key,
    ];
    expect(
      offenders,
      isEmpty,
      reason: '装载走 FushiDicts.schedule + loadPendingAsync',
    );

    final String src = File(p.join(root, engine)).readAsStringSync();
    // 读实例 / 读样式不结算待装的集合：那是此前把整套重装落到 UI isolate 上的口子。
    expect(src, isNot(contains('_applyPendingIfAny')));
    expect(src, isNot(contains('loadPendingNow')));
    final int load = src.indexOf(
      'static Future<void> _loadPendingOnce() async {',
    );
    expect(load, greaterThan(0));
    final String body = src.substring(load, src.indexOf('\n  }\n', load));
    expect(body, contains('await Isolate.run('), reason: '整套装载在后台 isolate 里做');
    expect(
      RegExp(r'\.add(Term|Freq|Pitch|Kanji)Dict\(').hasMatch(body),
      isFalse,
      reason: '宿主 isolate 上不逐本装词典',
    );
  });

  test('app 的元数据写入不同步盘点磁盘，装载 spec 只在一处派生', () {
    final String app = File(
      p.join(root, 'fushi', 'lib', 'src', 'models', 'app_model.dart'),
    ).readAsStringSync();
    final String code = codeOf(app);
    expect('FushiDicts.schedule('.allMatches(code).length, 1);
    expect(code, isNot(contains('engineContentStampOfSync')));
    expect(code, isNot(contains('_recheckDictionaryFileHealthSync')));
    expect(
      code,
      contains('FushiDicts.noteSpecDerivation('),
      reason: '盘点在飞期间的查词要等它落定',
    );
  });
}

String _repoRoot() {
  Directory dir = Directory.current;
  while (!File(
    p.join(dir.path, 'native', 'fushidicts', 'CMakeLists.txt'),
  ).existsSync()) {
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      fail('could not locate repo root from ${Directory.current.path}');
    }
    dir = parent;
  }
  return dir.path;
}

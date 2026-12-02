// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';

import '../helpers/pref_key_source_scan.dart';
import '../helpers/source_guard.dart';

/// `preferences` 表的**新增键必须有登记**（数据层重构 2026-08 P2 → 架构重构 F1）。
///
/// 登记有两处，按「只减不增」收敛到一处：
///  - 偏好键登记表 [kFushiPrefRegistry]（`lib/src/prefs/`）：键名 + 值类型 + 默认值 + 各通道
///    策略。凡是不按默认（随 Profile、可同步、进备份设置类）处理的键、全部动态键族都在这里，
///    新键一律加在这里；
///  - [kKnownPreferenceKeys]：只登记了名字、还没迁进登记表的存量键（默认策略）。它只许变少：
///    迁一个删一个，与登记表不相交，条数有上限（下面的棘轮）。
///
/// 扫描面（窄而准）：偏好读写入口（`getPref*` / `setPref*` / 类型化读取 `prefOf` / `prefOrNull`，
/// 唯一清单在 `test/helpers/pref_entry_points.dart`）的第一参——
///  - **字面量**：直接取键名；含 `$`（插值动态键）跳过，动态键族在登记表里声明；
///  - **命名常量**：解析回它的字符串值再查登记（同文件的 `const`，或全仓唯一取值的
///    `kXxx` 常量 / `Type.member` 静态常量）。只扫字面量时，`getPref(_keyFoo)` 这种写法
///    的新键完全不受管——存量里就这样漏了 60 个键和 1 个键族；
///  - **转一手**：常量别名、局部 `final` / `const` 绑定顺着初值解析（`final k = 'new_pref';
///    setPref(k, …)` 等于直接写字面量）。
/// 键名解析只有一套（[resolvePrefKeyArgument]，经 [prefKeyCalls]），登记守卫与默认值对账
/// 共用：两边对「这个调用点的键是谁」的判断不会分叉；「键解出来没有」也只判一次
/// （[prefKeyVerdict]），两条守卫口径一致。
/// 按语法树扫（`test/helpers/pref_key_source_scan.dart`），注释不是 AST 节点，注释里的示例键
/// 不算调用。
///
/// **动态键**（插值字面量、键构造函数、由它们赋值的局部变量）另有一条守卫：把键名里写死的
/// 那段前后缀解析出来，必须落在登记表的某个键族里（[DynamicPrefKeyScanner]）。运行时段是
/// 内容标识的键族不登记，就是「没有声明的键」，名字形状兜底会拿书名 / 视频名去猜它是不是
/// 凭据（BUG-5618）。拆不出写死部分的第一参（纯参数转发的包装函数、字段）键族守卫管不了，
/// 登记守卫 / 默认值对账按「解析不出」计次收进存量名单（只减不增），要等读写改成
/// `prefs.get(PrefKey)`（F2）才能从类型上管住（BUG-5740）。
void main() {
  /// 连名字登记表 [_kNameRegistryPath] 一起给：它也是一批前缀常量的声明处，解析常量要它；
  /// 查「键有没有登记」时调用点不扫它自己（[_scanKeyRegistration] 按完整相对路径跳过）。
  List<File> libDartFiles() {
    final List<Directory> roots = <Directory>[
      Directory('lib'),
      ...Directory('../packages').listSync().whereType<Directory>().map(
        (Directory d) => Directory('${d.path}${Platform.pathSeparator}lib'),
      ),
    ].where((Directory d) => d.existsSync()).toList();
    expect(roots, isNotEmpty);
    return <File>[
      for (final Directory root in roots)
        for (final FileSystemEntity e in root.listSync(recursive: true))
          if (e is File &&
              e.path.endsWith('.dart') &&
              !e.path.endsWith('.g.dart'))
            e,
    ];
  }

  String describe(Map<String, List<String>> violations) => violations.entries
      .map(
        (MapEntry<String, List<String>> e) =>
            '  ${e.key} ← ${e.value.toSet().join(', ')}',
      )
      .join('\n');

  test('扫描器自检：注释掩码 + 动态键跳过 + 双引号形态', () {
    const String sample = '''
void f(Prefs p) {
  p.getPref('real_key_a');
  p.setPref("real_key_b", 1);
  p.getPref<int>('real_key_c');
  // p.getPref('commented_out_key');
  /* p.setPref('block_commented_key', 0); */
  p.getPref('dyn_\$suffix');
  p.prefOf<bool>('typed_key_d', false);
  p.prefOrNull<String>("typed_key_e");
  _prefOf<int>('typed_key_f', 0);
}
''';
    final List<String> keys = <String>[
      for (final PrefKeyCall c in prefKeyCalls(
        maskComments(sample),
        fileConsts: const <String, Set<String>>{},
        globalConsts: const <String, Set<String>>{},
      ))
        if (c.origin == PrefKeyOrigin.constant) ...c.keys,
    ];
    expect(
      keys,
      containsAll(<String>[
        'real_key_a',
        'real_key_b',
        'real_key_c',
        'typed_key_d',
        'typed_key_e',
        'typed_key_f',
      ]),
    );
    expect(keys, isNot(contains('commented_out_key')), reason: '行注释里的键不算调用');
    expect(keys, isNot(contains('block_commented_key')), reason: '块注释里的键不算调用');
    expect(
      keys.where((String k) => k.startsWith('dyn_')),
      isEmpty,
      reason: '插值动态键跳过',
    );
  });

  test('扫描器自检：命名常量解析（同文件、全仓唯一的 k 常量、静态成员；局部同名不误认）', () {
    const String sample = '''
const String _keyLocal = 'local_const_key';
class Repo {
  static const String memberKey = 'member_const_key';
  static const _untyped = 'untyped_const_key';
  void f(Prefs p, String key, String prefix) {
    p.getPref(_keyLocal);
    p.setPref(_untyped, 1);
    p.getPref<bool>(kElsewhereKey, defaultValue: false);
    p.setPref(Other.sharedKey, 2);
    p.getPref(key);
    p.getPref(prefix);
    p.getPref(kAmbiguous);
    // p.getPref(_keyCommented);
  }
}
''';
    final String masked = maskComments(sample);
    final List<String> keys = <String>[
      for (final PrefKeyCall c in prefKeyCalls(
        masked,
        fileConsts: extractStringConsts(masked),
        globalConsts: <String, Set<String>>{
          'kElsewhereKey': <String>{'elsewhere_key'},
          'sharedKey': <String>{'shared_member_key'},
          // 别的文件里恰好有叫 key / prefix 的常量：调用点的是参数，不能认成它们。
          'key': <String>{'unrelated_const'},
          'prefix': <String>{'unrelated_prefix'},
          'kAmbiguous': <String>{'one', 'two'},
          '_keyCommented': <String>{'commented_key'},
        },
      ))
        if (c.origin == PrefKeyOrigin.constant) ...c.keys,
    ];
    expect(keys, <String>[
      'local_const_key',
      'untyped_const_key',
      'elsewhere_key',
      'shared_member_key',
    ]);
  });

  test('扫描器自检：登记守卫与默认值对账共用一个解析器（局部 final 别名指向未登记字面量都红）', () {
    const String sample = r'''
const String kGoodKey = 'w1p_good_key';
class Repo {
  void write() {
    final String k = 'w1p_unregistered_zz_b';
    setPref(k, 1);
  }
  bool read() {
    final String k = 'w1p_unregistered_zz_a';
    return getPref(k, defaultValue: false);
  }
  bool registered() {
    final String k = 'jimaku_enabled';
    return getPref(k, defaultValue: true);
  }
  void forwarded(String key) => setPref(key, 1);
}
''';
    final Map<String, String> sources = <String, String>{
      'lib/sample.dart': maskComments(sample),
    };
    final _KeyRegistrationScan reg = _scanKeyRegistration(sources);
    expect(
      reg.violations.keys,
      unorderedEquals(<String>[
        'w1p_unregistered_zz_a',
        'w1p_unregistered_zz_b',
      ]),
      reason: '局部 final 别名指向未登记字面量，写入口和带默认值的读入口都要红',
    );
    expect(reg.namedKeys, 3, reason: '三处局部别名都解析成常量键名');
    expect(reg.unresolved, <String, int>{
      'lib/sample.dart|Repo.forwarded|key': 1,
    }, reason: '参数转发解析不出键名，按调用点计数交给存量名单卡住');
    // 默认值对账：解析成常量键名、登记表里却查不到的键不静默跳过。
    expect(_scanDefaultBindings(sources).unregistered, <String>[
      '  w1p_unregistered_zz_a ← lib/sample.dart',
    ]);
  });

  test('lib 全树：偏好读写入口解析出的常量键（字面量、命名常量、转一手）必须有登记', () {
    final List<File> files = libDartFiles();
    final _KeyRegistrationScan scan = _scanKeyRegistration(<String, String>{
      for (final File f in files)
        f.path.replaceAll(r'\', '/'): maskComments(f.readAsStringSync()),
    });
    expect(files.length, greaterThan(100), reason: '扫描面塌了守卫就是假绿');
    expect(scan.literalKeys, greaterThan(300), reason: '字面量键解析塌了守卫就是假绿');
    expect(scan.namedKeys, greaterThan(300), reason: '命名常量解析塌了守卫就是假绿');
    expect(
      scan.violations,
      isEmpty,
      reason:
          '发现未登记的偏好键（字面量、命名常量，或经常量别名 / 局部 final 转一手）。新键必须'
          '登记进偏好键登记表（lib/src/prefs/ 或所属域的 PrefKeyDef 清单，声明类型、默认值与'
          '各通道策略）。违规：\n'
          '${describe(scan.violations)}',
    );
    final ({List<String> added, List<String> stale}) diff = _ratchetDiff(
      scan.unresolved,
      _kUnresolvedKeySites,
    );
    expect(
      diff.added,
      isEmpty,
      reason:
          '偏好读写入口的键实参解析不出键名（var / 可重新赋值的局部变量、条件表达式、下标、实例成员、'
          '带键形参的转发……），登记守卫查不了它有没有登记。键直接写字面量 / 命名常量 / final 局部，'
          '或做成已登记的 PrefKey 常量（BUG-5740，F2 落地时清零）：\n${diff.added.join('\n')}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason:
          '_kUnresolvedKeySites 只减不增：已经能解析 / 已经删掉的调用点从名单里删掉'
          '（次数调成现值，减到 0 的整条删）：\n${diff.stale.join('\n')}',
    );
  });

  test('扫描器自检：登记守卫不放过解不出键名的调用点（var 别名、三元键、const 列表下标、var 别名无默认值读）', () {
    const String sample = r'''
class Repo {
  void a(Prefs p) {
    var k = 'w1q_probe_var_unreg';
    p.setPref(k, 1);
  }
  void b(Prefs p, bool flag) => p.setPref(flag ? 'w1q_x' : 'w1q_y', 1);
  void c(Prefs p) {
    const List<String> ks = <String>['w1q_probe_list_unreg'];
    p.setPref(ks[0], 1);
  }
  Object? d(Prefs p) {
    var k = 'w1q_probe_var_read_unreg';
    return p.getPref(k);
  }
  void e(Prefs p) {
    final String k = 'w1q_probe_final_unreg';
    p.setPref(k, 1);
  }
}
''';
    final _KeyRegistrationScan scan = _scanKeyRegistration(<String, String>{
      'lib/src/zz_probe.dart': maskComments(sample),
    });
    expect(scan.violations.keys, <String>['w1q_probe_final_unreg']);
    expect(_ratchetDiff(scan.unresolved, const <String, int>{}).added, <String>[
      "'lib/src/zz_probe.dart|Repo.a|k': 1, // 名单 0",
      "'lib/src/zz_probe.dart|Repo.b|flag ? 'w1q_x' : 'w1q_y'': 1, // 名单 0",
      "'lib/src/zz_probe.dart|Repo.c|ks[0]': 1, // 名单 0",
      "'lib/src/zz_probe.dart|Repo.d|k': 1, // 名单 0",
    ], reason: '四种解析不出键名的写法都要作为名单新增报红');
  });

  test('扫描器自检：拆不出写死前后缀的动态键不放过（static final、裸实例字段、无字面量的键构造函数、字段作键的读）', () {
    const String sample = r'''
class Repo {
  static final String _kW1qrStaticFinal = 'w1qr_static_final_unreg';
  final String _field = 'w1qr_field_unreg';
  String _keyOf(Object o) => o.toString();
  void a(Prefs p) => p.setPref(_kW1qrStaticFinal, 1);
  void b(Prefs p) => p.setPref(_field, 1);
  void c(Prefs p, Object o) => p.setPref(_keyOf(o), 1);
  Object? d(Prefs p) => p.getPref(_field);
  void e(Prefs p, String id) => p.setPref('w1qr_family_$id', 1);
}
''';
    final Map<String, String> sources = <String, String>{
      'lib/src/zz_probe.dart': maskComments(sample),
    };
    final _KeyRegistrationScan scan = _scanKeyRegistration(sources);
    expect(scan.violations, isEmpty);
    expect(_ratchetDiff(scan.unresolved, const <String, int>{}).added, <String>[
      "'lib/src/zz_probe.dart|Repo.a|_kW1qrStaticFinal': 1, // 名单 0",
      "'lib/src/zz_probe.dart|Repo.b|_field': 1, // 名单 0",
      "'lib/src/zz_probe.dart|Repo.c|_keyOf(o)': 1, // 名单 0",
      "'lib/src/zz_probe.dart|Repo.d|_field': 1, // 名单 0",
    ], reason: '键族守卫拆不出模式的动态键与 opaque / parameter 同一口径，都作为名单新增报红；拆得出的交给键族守卫');
    expect(DynamicPrefKeyScanner(sources).patterns().keys, <String>[
      'w1qr_family_*',
    ], reason: '拆得出前后缀的那处确实交给了键族守卫');
  });

  test('扫描器自检：只拆出一部分取值的动态键不放过、命名实参写在键前面照样取键', () {
    const String sample = r'''
class Repo {
  String _mixed(Object o) => o is int ? 'w1r_mixed_pos_$o' : o.toString();
  String _both(Object o) => switch (o) {
    int() => 'w1r_both_a_$o',
    _ => 'w1r_both_b_$o',
  };
  void a(Prefs p, Object o) => p.setPref(_mixed(o), 1);
  void b(Prefs p, Object o) => p.setPref(_both(o), 1);
  Object? c(Prefs p) => p.getPref(defaultValue: false, 'w1r_named_first_unreg');
  void d(Prefs p, String id) => p.setPref('w1r_trim_$id'.trim(), 1);
  Object? e(Prefs p, String id, String x) =>
      p.getPref(defaultValue: 'w1r_val_$x', 'w1r_key_$id');
}
''';
    final Map<String, String> sources = <String, String>{
      'lib/src/zz_probe.dart': maskComments(sample),
    };
    final _KeyRegistrationScan scan = _scanKeyRegistration(sources);
    expect(scan.violations.keys, <String>[
      'w1r_named_first_unreg',
    ], reason: '命名实参写在前面时键是第一个位置实参，未登记要红');
    expect(_ratchetDiff(scan.unresolved, const <String, int>{}).added, <String>[
      "'lib/src/zz_probe.dart|Repo.a|_mixed(o)': 1, // 名单 0",
      "'lib/src/zz_probe.dart|Repo.d|'w1r_trim_\$id'.trim()': 1, // 名单 0",
    ], reason: '键构造函数有一路拆不出（o.toString()）、插值字面量嵌在别的表达式里：不能算全由键族守卫管');
    expect(_scanDefaultBindings(sources).unregistered, <String>[
      '  w1r_named_first_unreg ← lib/src/zz_probe.dart',
    ], reason: '默认值对账与登记守卫取的是同一个键实参');
    expect(DynamicPrefKeyScanner(sources).patterns().keys.toSet(), <String>{
      'w1r_mixed_pos_*',
      'w1r_both_a_*',
      'w1r_both_b_*',
      'w1r_trim_*',
      'w1r_key_*',
    }, reason: '拆得出的那几路照样交给键族守卫；键族守卫取的键实参与登记守卫同一个（不是 defaultValue）');
  });

  test('扫描器自检：按名字取初值只认作用域内值不会变的那条声明，不借作用域外 / 可重新赋值的同名初值', () {
    // 前缀都用已登记的键族（audiobook_pos_）：借到同名初值就会被判成「全由键族守卫管」漏掉。
    const String sample = r'''
class Repo {
  String w1rrField = '';
  String w1rrVar = 'audiobook_pos_${DateTime.now()}';
  final String w1rrFixed = 'audiobook_pos_${DateTime.now()}';
  void shadow(String x) {
    final String w1rrField = 'audiobook_pos_$x';
    print(w1rrField);
  }
  void a(Prefs p) => p.setPref(w1rrField, 1);
  void b(Prefs p) {
    w1rrVar = 'arbitrary_unregistered';
    p.setPref(w1rrVar, 1);
  }
  void c(Prefs p, String id) {
    var k = 'audiobook_pos_$id';
    k = 'arbitrary_unregistered';
    p.setPref(k, 1);
  }
  void d(Prefs p) => p.setPref(w1rrFixed, 1);
  void e(Prefs p, String id) {
    final String k = 'audiobook_pos_$id';
    p.setPref(k, 1);
  }
}
''';
    final Map<String, String> sources = <String, String>{
      'lib/src/zz_probe.dart': maskComments(sample),
    };
    expect(
      _ratchetDiff(
        _scanKeyRegistration(sources).unresolved,
        const <String, int>{},
      ).added,
      <String>[
        "'lib/src/zz_probe.dart|Repo.a|w1rrField': 1, // 名单 0",
        "'lib/src/zz_probe.dart|Repo.b|w1rrVar': 1, // 名单 0",
        "'lib/src/zz_probe.dart|Repo.c|k': 1, // 名单 0",
      ],
      reason: '作用域外的同名局部变量、可重新赋值的字段 / 局部变量：键随时可改，不能借同名初值交给键族守卫',
    );
    final Map<int, PrefKeyCallPatterns> found = DynamicPrefKeyScanner(
      sources,
    ).callPatterns('lib/src/zz_probe.dart');
    expect(
      <String>{for (final PrefKeyCallPatterns p in found.values) ...p.patterns},
      <String>{'audiobook_pos_*'},
    );
    expect(found.length, 2, reason: '只有 final 字段与作用域内的 final 局部变量拆得出');
    expect(found.values.every((PrefKeyCallPatterns p) => p.complete), isTrue);
  });

  test('扫描器自检：名字登记表按完整相对路径跳过，同名后缀的新文件照扫', () {
    const String sample = r'''
void f(Prefs p) => p.setPref('w1q_suffix_unreg', 1);
''';
    final _KeyRegistrationScan scan = _scanKeyRegistration(<String, String>{
      _kNameRegistryPath: maskComments(sample),
      'lib/src/foo/foo_preference_keys.dart': maskComments(sample),
    });
    expect(scan.violations, <String, List<String>>{
      'w1q_suffix_unreg': <String>['lib/src/foo/foo_preference_keys.dart'],
    });
  });

  test('扫描器自检：动态键的写死前后缀（插值字面量、键构造函数、局部变量、前缀常量）', () {
    const String sample = r'''
const String kFooPrefix = 'foo_pos_';
String fooKey(String id) => '$kFooPrefix$id';
String fooEpisodeKey(String id, int ep) =>
    ep <= 0 ? fooKey(id) : 'foo_pos_$id#ep$ep';
String journalPrefix(String id) => '${fooKey(id)}~';
String semiKey(String id) => 'semi_${id.replaceAll(';', '')}_tail';
class Repo {
  String _key(String legacy) => 'legacy_marks_$legacy';
  String get scoped => '${base}__$id';
  Future<void> f(Db db, String id, String passthrough) async {
    await db.getPref('inline_$id');
    await db.setPref(fooKey(id), '1');
    await db.getPrefTyped<int>(fooEpisodeKey(id, 2), 0);
    db.prefOf<bool>('typed_dyn_$id', false);
    await db.getPrefsByPrefix(journalPrefix(id));
    await db.deletePref(_key(id));
    final String posKey = '$kFooPrefix$id';
    await db.getPrefTyped<int>(posKey, 0);
    await db.setPref('${id}_tail_suffix', '1');
    await db.getPref(passthrough);
    await db.getPref(scoped);
    await db.getPref('fixed_key');
    // 初值 / 箭头体里含分号、插值里嵌套花括号：按语法树取，不截早。
    await db.getPref(semiKey(id));
    final String semiLocal = 'loc_${id.split(';').first}_x';
    await db.getPref(semiLocal);
    await db.setPref('brace_${ids.map((String x) { return x; }).join()}_suffix', 1);
    // await db.getPref('commented_$id');
    source.getPreference<String>(key: 'short_$id');
  }
}
''';
    final DynamicPrefKeyScanner scanner = DynamicPrefKeyScanner(
      <String, String>{'sample.dart': maskComments(sample)},
    );
    expect(scanner.patterns().keys.toSet(), <String>{
      'inline_*',
      'foo_pos_*',
      'foo_pos_*~',
      'legacy_marks_*',
      '*_tail_suffix',
      'typed_dyn_*',
      'semi_*_tail',
      'loc_*_x',
      'brace_*_suffix',
    });
  });

  test('lib 全树：动态键（插值 / 键构造函数拼出来的）必须落在登记的键族里', () {
    final DynamicPrefKeyScanner scanner = DynamicPrefKeyScanner(
      <String, String>{
        for (final File f in libDartFiles())
          f.path: maskComments(f.readAsStringSync()),
      },
    );
    final Map<String, Set<String>> patterns = scanner.patterns();
    expect(
      patterns.length,
      greaterThan(_kDynamicPrefKeyPatternsFloor),
      reason: '解析塌了守卫就是假绿',
    );
    // 抽查：四种写法各有一个已知的键族必须被解析出来（插值字面量、前缀常量 + 局部变量、
    // 私有键构造函数、跨文件的顶层键构造函数）。
    expect(
      patterns.keys,
      containsAll(<String>[
        'video_danmaku_episode/*',
        'audiobook_pos_*',
        'bookmarks_*',
        'video_duration_ms_*',
      ]),
    );

    final Map<String, Set<String>> undeclared = <String, Set<String>>{
      for (final MapEntry<String, Set<String>> e in patterns.entries)
        // 开放命名空间（`src:`）也算有登记：它的成员另由「开放命名空间只减不增」的棘轮管。
        if (kFushiPrefRegistry.lookup(e.key.replaceFirst('*', 'x7')) == null)
          e.key: e.value,
    };
    final Map<String, Set<String>> violations = <String, Set<String>>{
      for (final MapEntry<String, Set<String>> e in undeclared.entries)
        if (!_kEnumeratedDynamicPrefKeys.containsKey(e.key)) e.key: e.value,
    };
    expect(
      violations,
      isEmpty,
      reason:
          '发现拼出来的偏好键不在任何登记的键族里。把这个键族登记进偏好键登记表'
          '（PrefKeyFamily，声明各通道策略）：没登记的键按名字形状兜底判定，运行时段是书名 / '
          '视频名这类内容标识时，撞上 secret / token / password 的那一条会被当成凭据剔出'
          '备份（BUG-5618）。违规（模式 ← 文件）：\n'
          '${violations.entries.map((MapEntry<String, Set<String>> e) => '  ${e.key} ← ${e.value.join(', ')}').join('\n')}',
    );
    expect(
      _kEnumeratedDynamicPrefKeys.keys.where(
        (String pattern) => !undeclared.containsKey(pattern),
      ),
      isEmpty,
      reason: '_kEnumeratedDynamicPrefKeys 里有已经登记成键族或已不存在的模式，删掉',
    );
    expect(
      _kEnumeratedDynamicPrefKeys.length,
      lessThanOrEqualTo(_kEnumeratedDynamicPrefKeysCeiling),
      reason:
          '_kEnumeratedDynamicPrefKeys 只减不增：新的动态键族登记成 PrefKeyFamily，'
          '不往这份名单里加',
    );
  });

  test('扫描器自检：默认值对账按键的来源判（局部变量转一手、成员 / 下标 / this 作键都看得见）', () {
    const String sample = r'''
const String kGoodKey = 'w1p_good_key';
class Repo {
  static const _aliasKey = kGoodKey;
  bool constName() => prefOf<bool>(kGoodKey, false);
  bool constAlias() => prefOf<bool>(_aliasKey, false);
  bool localConst() {
    final String k = kGoodKey;
    return prefOf<bool>(k, false);
  }
  bool memberKey(Kind kind) => getPref(kind.prefKey, defaultValue: false);
  bool localMember(Kind kind) {
    final String k = kind.prefKey;
    return getPref(k, defaultValue: false);
  }
  bool reassigned() {
    String k = kGoodKey;
    k = other;
    return prefOf<bool>(k, false);
  }
  bool thisKey() => prefOf<bool>(this.kind.prefKey, false);
  bool indexKey(List<String> keys) => prefOf<bool>(keys[0], false);
  int forwarded(String key) => prefOf<int>(key, 0);
  int family(String id) => prefOf<int>('video_duration_ms_$id', 0);
}
''';
    final Map<String, String> sources = <String, String>{
      'lib/sample.dart': maskComments(sample),
    };
    final _DefaultBindingScan scan = _scanDefaultBindings(sources);
    final Map<String, PrefKeyOrigin> origins = <String, PrefKeyOrigin>{
      for (final _DefaultBindingSite s in scan.sites) s.keyExpression: s.origin,
    };
    expect(origins, <String, PrefKeyOrigin>{
      'kGoodKey': PrefKeyOrigin.constant,
      '_aliasKey': PrefKeyOrigin.constant,
      'k': PrefKeyOrigin.opaque, // 后写的同名局部（kind.prefKey / 可重新赋值）覆盖
      'kind.prefKey': PrefKeyOrigin.dynamicKey,
      'this.kind.prefKey': PrefKeyOrigin.opaque,
      'keys[0]': PrefKeyOrigin.opaque,
      'key': PrefKeyOrigin.parameter,
      r"'video_duration_ms_$id'": PrefKeyOrigin.dynamicKey,
    });
    // 局部变量逐个看：`final k = kGoodKey` 解析成键名，`final k = kind.prefKey` 与
    // 可重新赋值的 `k` 解析不出。
    expect(
      <String>[
        for (final _DefaultBindingSite s in scan.sites)
          if (s.keyExpression == 'k') '${s.origin.name}:${s.keys.join(',')}',
      ],
      <String>['constant:w1p_good_key', 'dynamicKey:', 'opaque:'],
    );
    // 判红：成员作键、局部变量转一手成员、可重新赋值、this、下标、参数转发都红；常量、
    // 常量别名、局部 final 常量、对到登记键族的动态键不红。
    expect(scan.unverifiable, <String, int>{
      'lib/sample.dart|Repo.memberKey|kind.prefKey': 1,
      'lib/sample.dart|Repo.localMember|k': 1,
      'lib/sample.dart|Repo.reassigned|k': 1,
      'lib/sample.dart|Repo.thisKey|this.kind.prefKey': 1,
      'lib/sample.dart|Repo.indexKey|keys[0]': 1,
      'lib/sample.dart|Repo.forwarded|key': 1,
    });
    // 对到登记键族的动态键按族的默认值对账（`video_duration_ms_*` 登记 int 0）。
    expect(scan.checkedFamilies, contains('video_duration_ms_*'));
  });

  test('扫描器自检：键实参按作用域由内向外找最近的绑定（闭包形参、for-in、模式变量、catch 遮蔽外层）', () {
    const String sample = r'''
const String kGoodKey = 'w1p_good_key';
bool closureParam(List<String> xs) {
  final String k = kGoodKey;
  return xs.map((k) => getPref(k, defaultValue: false)).first;
}
bool forIn(List<String> xs) {
  for (final kGoodKey in xs) {
    return prefOf<bool>(kGoodKey, false);
  }
  return false;
}
bool forInIterable() {
  for (final kGoodKey in <String>[prefOf<String>(kGoodKey, 'a')]) {}
  return true;
}
bool pattern(Object o) {
  if (o case final String kGoodKey) return prefOf<bool>(kGoodKey, false);
  return prefOf<bool>(kGoodKey, false);
}
bool switchPattern(Object o) => switch (o) {
  final String kGoodKey => prefOf<bool>(kGoodKey, false),
  _ => false,
};
bool caught() {
  try {
    return true;
  } catch (kGoodKey) {
    return prefOf<bool>(kGoodKey, false);
  }
}
bool innerShadowsOuter() {
  final String k = other;
  return () {
    final String k = kGoodKey;
    return prefOf<bool>(k, false);
  }();
}
''';
    final _DefaultBindingScan scan = _scanDefaultBindings(<String, String>{
      'lib/sample.dart': maskComments(sample),
    });
    expect(
      <String>[
        for (final _DefaultBindingSite s in scan.sites)
          '${s.declaration}:${s.origin.name}:${s.keys.join(',')}',
      ],
      <String>[
        'closureParam:parameter:',
        'forIn:opaque:',
        'forInIterable:constant:w1p_good_key',
        'pattern:opaque:',
        'pattern:constant:w1p_good_key',
        'switchPattern:opaque:',
        'caught:opaque:',
        'innerShadowsOuter:constant:w1p_good_key',
      ],
    );
  });

  test('扫描器自检：存量名单按调用点计数，同文件同名形参的新转发包装、同一声明多一处都红', () {
    const String base = r'''
class Repo {
  int forwarded(String key) => prefOf<int>(key, 0);
}
''';
    Map<String, int> scanOf(String sample) => _scanDefaultBindings(
      <String, String>{'lib/sample.dart': maskComments(sample)},
    ).unverifiable;
    final Map<String, int> allowed = scanOf(base);
    expect(allowed, <String, int>{'lib/sample.dart|Repo.forwarded|key': 1});
    final ({List<String> added, List<String> stale}) same = _ratchetDiff(
      scanOf(base),
      allowed,
    );
    expect(same.added, isEmpty);
    expect(same.stale, isEmpty);
    // 同一文件、同名形参的第二个转发包装：按「路径|键实参」去重时它被第一个盖住。
    expect(
      _ratchetDiff(
        scanOf(
          base.replaceFirst(
            '}\n',
            '  bool bypass(String key) => prefOf<bool>(key, true);\n}\n',
          ),
        ),
        allowed,
      ).added,
      <String>["'lib/sample.dart|Repo.bypass|key': 1, // 名单 0"],
    );
    // 同一声明里多一处同形调用。
    expect(
      _ratchetDiff(
        scanOf(
          base.replaceFirst(
            'prefOf<int>(key, 0);',
            'prefOf<int>(key, 0) + prefOf<int>(key, 1);',
          ),
        ),
        allowed,
      ).added,
      <String>["'lib/sample.dart|Repo.forwarded|key': 2, // 名单 1"],
    );
    // 反方向：删掉一处，名单里那条就过期。
    expect(_ratchetDiff(scanOf('class Repo {}\n'), allowed).stale, <String>[
      "'lib/sample.dart|Repo.forwarded|key': 0, // 名单 1",
    ]);
  });

  test('默认值只有一个：调用点写的字面量默认值必须等于登记表里的 defaultValue', () {
    // 读写还没改成 `prefs.get(PrefKey)`（F2）之前，默认值同时写在登记表和调用点两处。
    // 这条把两处绑死：调用点的字面量默认值与登记的不一致就红，漂不开。键按**来源**判
    // （[resolvePrefKeyArgument]），不按表达式形状：解析不出键名、调用点却写了字面量默认值的
    // 一律红，存量只许出 [_kUnverifiableDefaultSites]。
    final _DefaultBindingScan scan = _scanDefaultBindings(<String, String>{
      for (final File f in libDartFiles())
        f.path.replaceAll(r'\', '/'): maskComments(f.readAsStringSync()),
    });
    expect(
      scan.checked,
      greaterThan(_kDefaultBindingMinChecked),
      reason: '对账面塌了守卫就是假绿',
    );
    expect(
      scan.mismatches,
      isEmpty,
      reason: '登记表的 defaultValue 与调用点的默认值不一致：\n${scan.mismatches.join('\n')}',
    );
    expect(
      scan.unregistered,
      isEmpty,
      reason:
          '键解析成了常量键名、调用点写了字面量默认值，登记表里却没有这个键：先登记'
          '（PrefKey，带类型与默认值）：\n${scan.unregistered.join('\n')}',
    );
    final ({List<String> added, List<String> stale}) diff = _ratchetDiff(
      scan.unverifiable,
      _kUnverifiableDefaultSites,
    );
    expect(
      diff.added,
      isEmpty,
      reason:
          '键解析不出常量键名（实例成员、局部变量转一手成员、下标、参数转发、对不到登记键族的'
          '动态键……）、调用点却写了字面量默认值：对账核不了这种键，两处默认值会漂开。把键做成 '
          'PrefKey 挂在成员上走 prefs.get（默认值只在键上一处），或默认值也从同一成员取；'
          '动态键登记成带类型与默认值的 PrefKeyFamily（BUG-5740）：\n${diff.added.join('\n')}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason:
          '_kUnverifiableDefaultSites 只减不增：已经能对账 / 已经删掉的调用点从名单里删掉'
          '（次数调成现值，减到 0 的整条删）：\n${diff.stale.join('\n')}',
    );
  });

  test('名字登记表纪律：按字母序、无空键、与偏好键登记表不相交', () {
    final List<String> keys = kKnownPreferenceKeys.toList();
    final List<String> sorted = List<String>.of(keys)..sort();
    expect(keys, sorted, reason: '注册表按字母序维护，插错位置合并冲突翻倍');
    expect(keys.any((String k) => k.isEmpty), isFalse);
    expect(
      keys.where((String k) => kFushiPrefRegistry.keyNamed(k) != null),
      isEmpty,
      reason: '迁进偏好键登记表的键必须从 kKnownPreferenceKeys 删掉，同一个键不登记两处',
    );
  });

  test('棘轮：只登记名字的存量键与未声明类型的登记只减不增', () {
    expect(
      kKnownPreferenceKeys.length,
      lessThanOrEqualTo(_kKnownPreferenceKeysCeiling),
      reason:
          'kKnownPreferenceKeys 只减不增：新键登记进偏好键登记表（PrefKey，带类型与策略）。'
          '迁走存量键后把上限同步调低到 ${kKnownPreferenceKeys.length}',
    );
    final int untyped = <PrefKeyDef>[
      ...kFushiPrefRegistry.keys,
      ...kFushiPrefRegistry.families,
    ].where((PrefKeyDef d) => d.isUntyped).length;
    expect(
      untyped,
      lessThanOrEqualTo(_kUntypedPrefKeyDefsCeiling),
      reason:
          '未声明类型的登记（PrefKey.untyped / PrefKeyFamily.untyped）只减不增：新登记写成 '
          'PrefKey<T>(..., defaultValue: ...)。类型化后把上限同步调低到 $untyped',
    );
  });

  // 下面三组是还没迁进登记表的手写键名单。迁之前它们只减不增，而且名单里的每个固定键都
  // 必须有登记——名单里的键名和登记表对不上（改名、删键只改了一处）会在这里红。
  test('棘轮：作品级名单（WorkProfileScope / 主题键）只减不增，键都有登记', () {
    const String hint =
        '作品级归属还没迁进偏好键登记表（要先给 PrefPolicy 加作品级字段）。这份手写名单'
        '只减不增：新的作品级键等迁移时在登记表里声明，不往这里加；删了键就把上限调低。';
    final Map<String, (Set<String>, int)> lists = <String, (Set<String>, int)>{
      'WorkProfileScope.appLevelReaderPrefKeys': (
        WorkProfileScope.appLevelReaderPrefKeys,
        _kAppLevelReaderPrefKeysCeiling,
      ),
      'WorkProfileScope.videoSubtitleStylePrefKeys': (
        WorkProfileScope.videoSubtitleStylePrefKeys,
        _kVideoSubtitleStylePrefKeysCeiling,
      ),
      'WorkProfileScope.srsMiningPrefKeys': (
        WorkProfileScope.srsMiningPrefKeys,
        _kSrsMiningPrefKeysCeiling,
      ),
      'ThemeNotifier.profileThemePrefKeys': (
        ThemeNotifier.profileThemePrefKeys,
        _kProfileThemePrefKeysCeiling,
      ),
    };
    lists.forEach((String name, (Set<String>, int) entry) {
      final (Set<String> keys, int ceiling) = entry;
      expect(keys.length, lessThanOrEqualTo(ceiling), reason: '$name：$hint');
      for (final String key in keys) {
        expect(
          kFushiPrefRegistry.lookup(key) != null ||
              kKnownPreferenceKeys.contains(key),
          isTrue,
          reason: '$name 里的 $key 没有登记',
        );
        // 作品级键随配置走：登记成不随 Profile 的键放在这里是自相矛盾。
        expect(
          kFushiPrefRegistry.has(key, PrefTrait.outsideProfile),
          isFalse,
          reason: '$name 里的 $key 在登记表里不随 Profile，不可能是作品级键',
        );
      }
    });
  });

  test('棘轮：互联下发的外部服务身份键（engine）只减不增，键都有登记', () {
    const Set<String> shared =
        InterconnectServiceConfigSnapshot.sharedPreferenceKeys;
    expect(
      shared.length,
      lessThanOrEqualTo(_kInterconnectSharedPrefKeysCeiling),
      reason:
          'InterconnectServiceConfigSnapshot.sharedPreferenceKeys 是 engine 里手写的键名单'
          '（键声明还在 app，engine 看不到登记表）。声明下沉到 core / engine 之前只减不增。',
    );
    expect(
      shared.where((String key) => !isKnownPreferenceKey(key)),
      isEmpty,
      reason: 'engine 名单里的键名必须与 app 的登记一致',
    );
  });

  test('棘轮：服务端字幕来源的同名键常量（fushi_server）只减不增，键都有登记', () {
    final File file = File(
      '../packages/fushi_server/lib/src/server_subtitle_providers.dart',
    );
    final Map<String, Set<String>> consts = extractStringConsts(
      maskComments(file.readAsStringSync()),
    );
    final List<String> prefKeys = <String>[
      for (final MapEntry<String, Set<String>> e in consts.entries)
        if (e.key.endsWith('Pref')) ...e.value,
    ];
    expect(prefKeys, isNotEmpty, reason: '解析塌了守卫就是假绿');
    expect(
      prefKeys.length,
      lessThanOrEqualTo(_kServerSubtitlePrefConstsCeiling),
      reason:
          'server_subtitle_providers.dart 的 k*Pref 是照抄 app 键名的常量（服务端看不到 app '
          '的登记表）。声明下沉到 core / engine 之前只减不增。',
    );
    expect(
      prefKeys.where((String key) => !isKnownPreferenceKey(key)),
      isEmpty,
      reason: '服务端照抄的键名必须与 app 的登记一致',
    );
  });
}

/// [kKnownPreferenceKeys] 的条数上限。2026-11-28 迁出有特殊策略的键后是 453；同日守卫
/// 补上命名常量扫描与手写名单对账，查出 76 个一直在用、从没登记过的存量键（60 个经命名
/// 常量读写，16 个主题键经 ThemeNotifier 自己的读写入口），按现状（默认策略）补登名字后
/// 是 529。此后只减不增：11-29 迁出 `desktop_close_to_tray` 后 528；12-02 更新提醒的 7 个
/// 开关（`updates_notify_*` 按 `UpdateFeedKind` 穷举派生 + 系统通知总开关）迁成类型化
/// 登记后 522（PR #4716 曾往名单里手加 `updates_notify_novel_extension` 顶破上限）。
const int _kKnownPreferenceKeysCeiling = 522;

/// 未声明类型的登记条数上限（2026-11-28 现值）。
const int _kUntypedPrefKeyDefsCeiling = 246;

/// 作品级手写名单的条数上限（2026-11-28 现值）。
const int _kAppLevelReaderPrefKeysCeiling = 3;
const int _kVideoSubtitleStylePrefKeysCeiling = 2;
const int _kSrsMiningPrefKeysCeiling = 4;
const int _kProfileThemePrefKeysCeiling = 26;

/// engine 互联下发名单的条数上限（2026-11-28 现值）。
const int _kInterconnectSharedPrefKeysCeiling = 15;

/// 服务端字幕来源照抄的键常量条数上限（2026-11-28 现值）。
const int _kServerSubtitlePrefConstsCeiling = 8;

/// 默认值对账至少要核到的「登记 × 调用点」对数（2026-11-28 实测 96，防扫描面塌掉；调用点
/// 迁到 `prefs.get(PrefKey)` 后自然变少，届时跟着调低）。
const int _kDefaultBindingMinChecked = 90;

/// 默认值对账核不了、却在调用点写了字面量默认值的存量调用点：`<路径>|<声明路径>|<键实参原文>`
/// → 该声明里这种调用点的处数（路径相对 `fushi/`，声明路径见 `enclosingDeclarationPath`）。
/// 带键形参的转发包装（参数作键），与守卫对不到登记键族的动态键（键构造函数经
/// `PositionPrefKeys` 这类对象拼键、getter 作键；键构造函数只有一部分取值拆得出前后缀的，
/// 拆不出的那一路同样算对不到）。按调用点计数、双向逐项比次数
/// （[_ratchetDiff]）：同一文件里同名形参的新包装、同一声明里多写一处都是新增，删掉一处
/// 不改名单就是过期。只减不增——根本解是 F2（读写只收类型化的 `PrefKey` / 带默认值的
/// `PrefKeyFamily`，包装的形参也只能是 `PrefKey`），见 BUG-5740。
const Map<String, int> _kUnverifiableDefaultSites = <String, int>{
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.applyStampedIntPrefIfNewer|stampKey':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.runIfIntPrefUnchanged|stampKey':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.writeLocalStampedIntPref|stampKey':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.writeLocalStampedIntPref|valueKey':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._intPref|key':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._stringPref|key':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._watermark|key':
      1,
  '../packages/fushi_engine/lib/media/video/acquisition/video_acquisition_prefs.dart|_string|key':
      1,
  '../packages/fushi_engine/lib/sync/aggregate_sync_service.dart|AggregateSyncService._syncWithOwner|_lastPushedHashKey':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.getAudiobookDelay|audiobookDelayAtPrefKey(identity)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.getAudiobookDelay|audiobookDelayPrefKey(identity)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.getAudiobookPosition|audiobookPositionAtPrefKey(bookKey)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.getAudiobookPosition|audiobookPositionPrefKey(bookKey)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost._readNullableStringPref|key':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteAudioTrackAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteCompletedAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteCompletedPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteDelayAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteDelayPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteSecondaryDelayAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteSecondaryDelayPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteSecondarySubtitleAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPosition|videoRemotePositionEpisodeAtPrefKey(id, episodeIndex)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPosition|videoRemotePositionEpisodePrefKey(id, episodeIndex)':
      1,
  '../packages/fushi_server/lib/src/server_subtitle_providers.dart|prefString|key':
      1,
  'lib/src/media/video/online/anime_source_detail_page.dart|_AnimeSourceDetailPageState._reloadResumeIndex|videoRemotePositionEpisodeAtPrefKey(members[index].id, 0)':
      1,
  'lib/src/media/video/online/anime_source_library.dart|readAnimeOnlinePosition.readInt|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._goal|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.floatingBallButtons|_floatingBallButtonsKey(scope)':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.popupBottomDockedIn|key':
      2,
  'lib/src/models/theme_notifier.dart|ThemeNotifier._colorPref|key': 1,
  'lib/src/pages/implementations/home_video_page.dart|_HomeVideoPageState._adoptCloudStreamPosition|videoRemotePositionEpisodeAtPrefKey(bookUid, 0)':
      1,
  'lib/src/pages/implementations/home_video_page.dart|_HomeVideoPageState._adoptCloudStreamPosition|videoRemotePositionEpisodePrefKey(bookUid, 0)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readPersistedRemoteDelayAtMs|videoRemoteDelayAtPrefKey(uid)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readPersistedRemoteDelayMs|videoRemoteDelayPrefKey(uid)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readRemoteAtPref|key':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readRemoteStringPref|key':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal.read|audiobookPositionAtPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal.read|audiobookPositionPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|readLocalRemoteVideoPosition|videoRemotePositionEpisodeAtPrefKey(uid, episodeIndex)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|readLocalRemoteVideoPosition|videoRemotePositionEpisodePrefKey(uid, episodeIndex)':
      1,
  'lib/src/sync/sync_manager.dart|SyncManager._syncBookProgress|audiobookPositionAtPrefKey(book.bookKey)':
      1,
  'lib/src/sync/sync_orchestrator/audiobooks.part.dart|_SyncOrchestratorAudiobooks._syncAudiobookProgressLive|audiobookDelayAtPrefKey(identity)':
      1,
  'lib/src/sync/sync_orchestrator/audiobooks.part.dart|_SyncOrchestratorAudiobooks._syncAudiobookProgressLive|audiobookDelayPrefKey(identity)':
      1,
  'lib/src/sync/sync_repository.dart|SyncRepository._interconnectAggregateFlag|key':
      1,
};

/// 名字登记表（只登记名字的存量键清单）相对 `fushi/` 的路径。
const String _kNameRegistryPath = 'lib/src/models/preference_keys.dart';

/// 偏好读写入口上键实参解析不出键名、登记守卫查不了登记的存量调用点：
/// `<路径>|<声明路径>|<键实参原文>` → 该声明里这种调用点的处数（口径同
/// [_kUnverifiableDefaultSites]，同一个判定 [prefKeyVerdict]）。来源是 [PrefKeyOrigin.opaque]
/// （`this.x`、`var` / 可重新赋值的局部变量、下标、条件表达式、批量写的 Map 字面量……）、
/// [PrefKeyOrigin.parameter]（带键形参的转发包装、存储层实现本身），或拆不出写死前后缀的
/// [PrefKeyOrigin.dynamicKey]（`static final` / 不带 `this.` 的实例字段作键、体里没有字面量的键
/// 构造函数、只有一部分取值拆得出前后缀的键构造函数——`videoRemotePositionEpisodePrefKey` 的
/// `#ep` 那一路是插值字面量，`<= 0` 那一路经 `PositionPrefKeys` 对象拼键，拆不出……）。按调用点计数、双向逐项比次数（[_ratchetDiff]）：新写一处
/// `var k = 'x'; setPref(k, …)` / `setPref(b ? 'a' : 'b', …)` / `setPref(ks[0], …)` /
/// `setPref(_field, …)` 都是新增。
/// 只减不增——根本解是 F2（读写只收类型化的 `PrefKey`），落地时清零，见 BUG-5740。
const Map<String, int> _kUnresolvedKeySites = <String, int>{
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_DatabasePrefsBacking.readPref|key':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_DatabasePrefsBacking.writePrefs|entries':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.applyStampedIntPrefIfNewer|<String, String>{valueKey : PrefCodec.encode(value), stampKey : PrefCodec.encode(capFutureSyncStamp(stampMs, nowMs: now))}':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.applyStampedIntPrefIfNewer|stampKey':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.getPrefTyped|key':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.getPrefsByPrefix|prefix':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.runIfIntPrefUnchanged|stampKey':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.setPrefTyped|key':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.setPrefs|entries':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.setPref|<String, String>{key : value}':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.watchPrefChanged|key':
      2,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.watchPrefsByPrefixChanged.check|prefix':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.writeLocalStampedIntPref|<String, String>{valueKey : PrefCodec.encode(value), stampKey : PrefCodec.encode(now > stored ? now : stored + 1)}':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.writeLocalStampedIntPref|stampKey':
      1,
  '../packages/fushi_core/lib/src/database/database_prefs_media.part.dart|_FushiDbPrefsMedia.writeLocalStampedIntPref|valueKey':
      1,
  '../packages/fushi_core/lib/src/database/database_tags_sync.part.dart|_FushiDbTagsSync._prefValueOf|key':
      1,
  '../packages/fushi_engine/lib/foundation/pref_store.dart|TypedPrefRead.prefOf|key':
      1,
  '../packages/fushi_engine/lib/foundation/pref_store.dart|TypedPrefRead.prefOrNull|key':
      1,
  '../packages/fushi_engine/lib/media/identity/pending_identity.dart|loadPendingIdentityIgnored|domain.prefKey':
      1,
  '../packages/fushi_engine/lib/media/identity/pending_identity.dart|setPendingIdentityIgnored|domain.prefKey':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._boolPref|key':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._catchUp|watermarkKey':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._intPref|key':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._persistSyncOutcome|keys.lastSyncAt':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._persistSyncOutcome|keys.lastSyncFailed':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._persistSyncOutcome|keys.lastSyncSucceeded':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._persistSyncOutcome|keys.lastSyncUnauthorized':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._stringPref|key':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService._watermark|key':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService.declineSeriesMerge|TrackingProviderPrefKeys.forProvider(candidate.providerId).seriesMergeDeclined':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService.resumeAfterSignIn|TrackingProviderPrefKeys.forProvider(providerId).lastSyncUnauthorized':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService.setAccessToken|key':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService.setKindEnabled|watermarkKey':
      1,
  '../packages/fushi_engine/lib/media/tracking/media_tracking_service.dart|MediaTrackingService.setProviderEnabled|TrackingProviderPrefKeys.forProvider(providerId).enabled':
      1,
  '../packages/fushi_engine/lib/media/video/acquisition/video_acquisition_prefs.dart|_string|key':
      1,
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_config.dart|VideoSourceScrapeGlobalConfig.fromPreferences.readLimit|key':
      1,
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_config.dart|VideoSourceScrapeGlobalConfig.fromPreferences.read|key':
      1,
  '../packages/fushi_engine/lib/media/video/video_book_repository.dart|VideoBookRepository._stampCollectionMemberPrefs|atKeyOf(item.entryKey)':
      1,
  '../packages/fushi_engine/lib/media/video/video_book_repository.dart|VideoBookRepository._stampCollectionMemberPrefs|valueKeyOf(item.entryKey)':
      1,
  '../packages/fushi_engine/lib/media/video/video_book_repository.dart|VideoBookRepository._stampWatchState|videoRemoteCompletedAtPrefKey(bookUid)':
      1,
  '../packages/fushi_engine/lib/media/video/video_book_repository.dart|VideoBookRepository._stampWatchState|videoRemoteCompletedPrefKey(bookUid)':
      1,
  '../packages/fushi_engine/lib/media/video/video_book_repository.dart|VideoBookRepository._stampWatchState|videoRemotePositionAtPrefKey(bookUid)':
      1,
  '../packages/fushi_engine/lib/media/video/video_book_repository.dart|VideoBookRepository._stampWatchState|videoRemotePositionPrefKey(bookUid)':
      1,
  '../packages/fushi_engine/lib/media/video/video_book_repository.dart|VideoBookRepository.updateCollectionSubtitleDelayMs|videoRemoteDelayAtPrefKey(item.entryKey)':
      1,
  '../packages/fushi_engine/lib/media/video/video_book_repository.dart|VideoBookRepository.updateCollectionSubtitleDelayMs|videoRemoteDelayPrefKey(item.entryKey)':
      1,
  '../packages/fushi_engine/lib/sync/aggregate_sync_service.dart|AggregateSyncService._syncWithOwner|_lastPushedHashKey':
      2,
  '../packages/fushi_engine/lib/sync/collection_sync_baseline.dart|readCollectionsSyncBaselineMs|scope.key(kCollectionsSyncBaselineMsKey)':
      1,
  '../packages/fushi_engine/lib/sync/interconnect_service_config.dart|InterconnectServiceConfigSnapshot.applyTo|entry.key':
      2,
  '../packages/fushi_engine/lib/sync/interconnect_service_config.dart|InterconnectServiceConfigSnapshot.applyTo|key':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.getAudiobookDelay|audiobookDelayAtPrefKey(identity)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.getAudiobookDelay|audiobookDelayPrefKey(identity)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.getAudiobookPosition|audiobookPositionAtPrefKey(bookKey)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.getAudiobookPosition|audiobookPositionPrefKey(bookKey)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.putAudiobookPositionChecked|audiobookPositionAtPrefKey(bookKey)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/audiobooks.part.dart|LocalAudiobookLibraryHost.putAudiobookPositionChecked|audiobookPositionPrefKey(bookKey)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost._readNullableStringPref|key':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost._writeVideoPositionWinner|videoRemotePositionEpisodeAtPrefKey(id, episodeIndex)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost._writeVideoPositionWinner|videoRemotePositionEpisodePrefKey(id, episodeIndex)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteAudioTrackAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteCompletedAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteCompletedPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteDelayAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteDelayPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteSecondaryDelayAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteSecondaryDelayPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPlayback|videoRemoteSecondarySubtitleAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPosition|videoRemotePositionEpisodeAtPrefKey(id, episodeIndex)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.getVideoPosition|videoRemotePositionEpisodePrefKey(id, episodeIndex)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteAudioTrackAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteAudioTrackPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteCompletedAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteCompletedPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteDelayAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteDelayPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteSecondaryDelayAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteSecondaryDelayPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteSecondarySubtitleAtPrefKey(id)':
      1,
  '../packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart|LocalVideoLibraryHost.putVideoPlayback|videoRemoteSecondarySubtitlePrefKey(id)':
      1,
  '../packages/fushi_engine/lib/tts/tts_pronunciation.dart|TtsTextRulesStore.load|kind.prefKey':
      1,
  '../packages/fushi_engine/lib/tts/tts_pronunciation.dart|TtsTextRulesStore.save|kind.prefKey':
      1,
  '../packages/fushi_server/lib/src/admin/subtitle_provider_settings.dart|SubtitleProviderSettingsUpdate.apply|e.key':
      1,
  '../packages/fushi_server/lib/src/assistant_host.dart|createServerAssistantHostWith|videoAcquisitionPreferenceKey(preference)':
      1,
  '../packages/fushi_server/lib/src/server_prefs.dart|ServerPrefs.getRaw|key':
      1,
  '../packages/fushi_server/lib/src/server_prefs.dart|ServerPrefs.setRaw|key':
      1,
  '../packages/fushi_server/lib/src/server_subtitle_providers.dart|prefBool|key':
      1,
  '../packages/fushi_server/lib/src/server_subtitle_providers.dart|prefString|key':
      1,
  'lib/main.dart|main|[DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]':
      1,
  'lib/src/lookup/gal_hook_text_overlay_controller.dart|GalHookTextOverlayController._readPreference|key':
      1,
  'lib/src/lookup/gal_hook_text_overlay_controller.dart|GalHookTextOverlayController._writeAttachedPreference|key':
      1,
  'lib/src/media/manga/mihon/mihon_manager.dart|MihonManager.getPreferences|extensionRef(extension)':
      1,
  'lib/src/media/manga/mihon/mihon_manager.dart|MihonManager.setPreference|extensionRef(extension)':
      1,
  'lib/src/media/manga/mihon/mihon_preferences_dialog.dart|_MihonPreferencesDialogState._load|widget.source':
      1,
  'lib/src/media/manga/mihon/mihon_preferences_dialog.dart|_MihonPreferencesDialogState._persistPreference|widget.source':
      1,
  'lib/src/media/media_source.dart|MediaSource._convergeLegacyOverrideTitleRow|canonicalDbKey':
      1,
  'lib/src/media/music/mpv_music_output_backend.dart|MpvMusicOutputBackend._syncPlatformFormat|rate':
      1,
  'lib/src/media/video/online/anime_source_detail_page.dart|_AnimeSourceDetailPageState._reloadResumeIndex|videoRemotePositionEpisodeAtPrefKey(members[index].id, 0)':
      1,
  'lib/src/media/video/online/anime_source_library.dart|readAnimeOnlinePosition.readInt|key':
      1,
  'lib/src/media/video/remote_video_resume.dart|withLocalRemoteVideoPositions|videoRemotePositionPrefKeys.positionPrefix':
      1,
  'lib/src/media/video/video_settings_actions.dart|commitVideoMetadataRuntimePreference|key':
      1,
  'lib/src/models/app_model.dart|AppModel._setPref|key': 1,
  'lib/src/models/app_model.dart|AppModel._settleLegacyBuiltinBtSites.stored|key':
      1,
  'lib/src/models/module_id.dart|ModuleVisibility.resolve|id': 1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._galHookColor|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._galHookDouble|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._goal|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._miningClipFormat|formatKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._miningClipFormat|modeKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._miningImageMode|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._moduleStored|module.prefKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._setGoal|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._setImageModePinningClipFormat|formatKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository._setImageModePinningClipFormat|values':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.compareAndSetPrefs|encoded':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.compareAndSetPrefs|entry.key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.floatingBallButtons|_floatingBallButtonsKey(scope)':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.floatingLyricColor|role.prefKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.moduleEnabled|module.prefKey':
      2,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.popupBottomDockedIn|key':
      2,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.removeSrsFolderLocation|<String, dynamic>{srsFolderLocationsKey : jsonEncode(<Object?>[for (final SrsFolderLocation l in folders) if (l.id != id) l.toJson()]), srsForgetPendingKey : jsonEncode((<String>{...srsPendingLocationForgets, gone.locationId}.toList()..sort()))}':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.replaceSharedSourceListPref|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.setFloatingBallButtons|_floatingBallButtonsKey(scope)':
      1,
  r"lib/src/models/preferences_repository.dart|PreferencesRepository.setFloatingBallSystemPosition|<String, dynamic>{'floating_ball.system_dock' : dock, 'floating_ball.system_y' : fraction}":
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.setFloatingLyricColor|role.prefKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.setModuleEnabled|module.prefKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.setPopupBottomDockedIn|<String, dynamic>{..._popupBottomDockedPerModuleUpgrade(), key : value}':
      1,
  r"lib/src/models/preferences_repository.dart|PreferencesRepository.setPopupBottomDocked|<String, dynamic>{..._popupBottomDockedPerModuleUpgrade(), 'popup_bottom_docked' : value}":
      1,
  r"lib/src/models/preferences_repository.dart|PreferencesRepository.setVideoSecondarySubtitleObscureMode|<String, dynamic>{'video_secondary_subtitle_blur' : mode.blurFlag, 'video_secondary_subtitle_obscure_hide' : mode.hideFlag}":
      1,
  r"lib/src/models/preferences_repository.dart|PreferencesRepository.setVideoSubtitleObscureMode|<String, dynamic>{'video_subtitle_blur' : mode.blurFlag, 'video_subtitle_obscure_hide' : mode.hideFlag}":
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.settleMiningImageModeInstallDefault|formatKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.settleMiningImageModeInstallDefault|modeKey':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.settleMiningImageModeInstallDefault|values':
      1,
  r"lib/src/models/preferences_repository.dart|PreferencesRepository.settleReaderToolbarStyleFloating|<String, dynamic>{'reader_toolbar_style' : 'floating', readerToolbarStyleFloatingMigratedKey : true}":
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.settleSrsMiningTargetInstallDefault.stored|key':
      1,
  r"lib/src/models/preferences_repository.dart|PreferencesRepository.settleSrsMiningTargetInstallDefault|<String, dynamic>{srsMiningTargetInstallDefaultKey : existingUser ? 'anki' : 'srs', if (moduleUnset && explicitSrs) ..._moduleEntry(ModuleId.srs, true) else if (moduleUnset && existingUser) ..._moduleEntry(ModuleId.srs, false)}":
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.settleTrackingModuleInstallDefault.hasText|key':
      1,
  'lib/src/models/preferences_repository.dart|PreferencesRepository.settleTrackingModuleInstallDefault|_moduleEntry(ModuleId.tracking, signedIn)':
      1,
  'lib/src/models/theme_notifier.dart|ThemeNotifier._colorPref|key': 1,
  'lib/src/models/theme_notifier.dart|ThemeNotifier._healStoredPageBackdropImagePaths|pref.key':
      1,
  'lib/src/models/theme_notifier.dart|ThemeNotifier._setAppThemeKeyKeepingEffective|writes':
      1,
  'lib/src/ops/ctl_online_routes.dart|_OnlineCtl.listPreferences|row': 1,
  'lib/src/ops/ctl_online_routes.dart|_OnlineCtl.setPreference|row': 2,
  'lib/src/pages/implementations/fushi_web_browser_page.dart|FushiWebBrowserPageState._applyFullscreenDisplay|next':
      1,
  'lib/src/pages/implementations/fushi_web_browser_page.dart|FushiWebBrowserPageState.dispose|kWebBrowserIdleOrientations':
      1,
  'lib/src/pages/implementations/home_video_page.dart|_HomeVideoPageState._adoptCloudStreamPosition|videoRemotePositionEpisodeAtPrefKey(bookUid, 0)':
      1,
  'lib/src/pages/implementations/home_video_page.dart|_HomeVideoPageState._adoptCloudStreamPosition|videoRemotePositionEpisodePrefKey(bookUid, 0)':
      1,
  'lib/src/pages/implementations/reader_history/remote.part.dart|backfillRemoteAudiobookPosition|audiobookPositionAtPrefKey(localKey)':
      1,
  'lib/src/pages/implementations/reader_history/remote.part.dart|backfillRemoteAudiobookPosition|audiobookPositionPrefKey(localKey)':
      1,
  'lib/src/pages/implementations/subtitle_workbench_page.dart|_SubtitleWorkbenchPageState._buildCollectionPanel|spec.seriesKey':
      1,
  'lib/src/pages/implementations/subtitle_workbench_page.dart|_SubtitleWorkbenchPageState._buildEpisodePanel|spec.seriesKey':
      1,
  'lib/src/pages/implementations/video_fushi/fullscreen.part.dart|_VideoFullscreen._enterVideoNativeFullscreen|videoDeviceOrientationsFor(_videoOrientationLock)':
      1,
  'lib/src/pages/implementations/video_fushi/fullscreen.part.dart|_VideoFullscreen._exitVideoNativeFullscreen|videoDeviceOrientationsFor(_videoOrientationLock)':
      1,
  'lib/src/pages/implementations/video_fushi/speed.part.dart|_VideoSpeed._flushPersistedVideoSpeed|_speedPrefKey':
      1,
  'lib/src/pages/implementations/video_fushi/volume_osd.part.dart|_VideoVolumeOsd._flushPersistedVideoVolume|_volumePrefKey':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._applyVideoOrientationLock|videoDeviceOrientationsFor(_videoOrientationLock)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._persistLibraryPosition|videoRemotePositionEpisodeAtPrefKey(uid, 0)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._persistLibraryPosition|videoRemotePositionEpisodePrefKey(uid, 0)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._persistRemotePosition|videoRemotePositionEpisodeAtPrefKey(keyUid, episodeIndex)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._persistRemotePosition|videoRemotePositionEpisodePrefKey(keyUid, episodeIndex)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readPersistedRemoteDelayAtMs|videoRemoteDelayAtPrefKey(uid)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readPersistedRemoteDelayMs|videoRemoteDelayPrefKey(uid)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readPersistedSpeed|key':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readPersistedVolume|key':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readRemoteAtPref|key':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._readRemoteStringPref|key':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._restoreOrientationOnExit|<DeviceOrientation>[DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._setDelayMs|videoRemoteDelayAtPrefKey(bookUid)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._setDelayMs|videoRemoteDelayAtPrefKey(uid)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._setDelayMs|videoRemoteDelayPrefKey(bookUid)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._setDelayMs|videoRemoteDelayPrefKey(uid)':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._stampRemoteStringPref|atKey':
      1,
  'lib/src/pages/implementations/video_fushi_page.dart|_VideoFushiPageState._stampRemoteStringPref|valueKey':
      1,
  'lib/src/pages/implementations/web_video_fushi_page.dart|_WebVideoFushiPageState._persistPosition|videoRemotePositionEpisodeAtPrefKey(widget.bookUid, 0)':
      1,
  'lib/src/pages/implementations/web_video_fushi_page.dart|_WebVideoFushiPageState._persistPosition|videoRemotePositionEpisodePrefKey(widget.bookUid, 0)':
      1,
  'lib/src/profile/profile_repository.dart|ProfileRepository._parkPerProfileDeviceLocalPrefs|e.key':
      1,
  'lib/src/profile/profile_repository.dart|ProfileRepository._parkPerProfileDeviceLocalPrefs|parkedKey':
      2,
  r"lib/src/profile/profile_repository.dart|ProfileRepository._restorePerProfileDeviceLocalPrefs|'${e.value}$uid'":
      1,
  'lib/src/profile/profile_repository.dart|ProfileRepository._restorePerProfileDeviceLocalPrefs|e.key':
      1,
  'lib/src/profile/profile_repository.dart|ProfileRepository.applyProfile|entry.key':
      1,
  r"lib/src/profile/profile_repository.dart|ProfileRepository.copyProfile|'$prefix$newUid'":
      1,
  r"lib/src/profile/profile_repository.dart|ProfileRepository.copyProfile|'$prefix$sourceUid'":
      1,
  'lib/src/profile/profile_repository.dart|ProfileRepository.writeWorkScopedPref|key':
      1,
  r'lib/src/settings/settings_schema_video.dart|buildVideoDestination|limit.$1':
      2,
  'lib/src/storage/data_root_migrator.dart|DataRootMigrator._rebasePreferences|spec.key':
      1,
  'lib/src/sync/backup_service.dart|BackupService._referencedFontFiles|key': 1,
  'lib/src/sync/backup_service/path_rebase.part.dart|_normalizePrefInPlace|key':
      1,
  'lib/src/sync/backup_service/path_rebase.part.dart|_rebaseFontPaths|key': 1,
  'lib/src/sync/backup_service/restore.part.dart|BackupRestoreService._applyPreservedConfig|entry.key':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal._writeLocal|audiobookPositionAtPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal._writeLocal|audiobookPositionPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal._writeLocal|videoRemotePositionAtPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal._writeLocal|videoRemotePositionPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal.read|audiobookPositionAtPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal.read|audiobookPositionPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|_PlaybackPositionLocal.restampIfUnchanged|_atPrefKey(key)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|readLocalRemoteVideoPosition|videoRemotePositionEpisodeAtPrefKey(uid, episodeIndex)':
      1,
  'lib/src/sync/interconnect_playback_position_sync.dart|readLocalRemoteVideoPosition|videoRemotePositionEpisodePrefKey(uid, episodeIndex)':
      1,
  'lib/src/sync/interconnect_source_share_kinds.dart|SharedServerListKind.read|prefKey':
      1,
  'lib/src/sync/interconnect_source_share_kinds.dart|SharedServerListKind.write|prefKey':
      2,
  'lib/src/sync/settings_sync.dart|applyAdoptedSettings|e.key': 1,
  'lib/src/sync/sync_baseline_scope.dart|cloudRemoteScopeOf|key': 1,
  'lib/src/sync/sync_baseline_scope.dart|cloudRemoteScopeOf|prefKey': 3,
  'lib/src/sync/sync_manager.dart|SyncManager._syncBookProgress|audiobookPositionAtPrefKey(book.bookKey)':
      1,
  'lib/src/sync/sync_orchestrator/audiobooks.part.dart|_SyncOrchestratorAudiobooks._syncAudiobookProgressLive|audiobookDelayAtPrefKey(identity)':
      1,
  'lib/src/sync/sync_orchestrator/audiobooks.part.dart|_SyncOrchestratorAudiobooks._syncAudiobookProgressLive|audiobookDelayPrefKey(identity)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteAudioTrackAtPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteAudioTrackPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteCompletedAtPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteCompletedPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteDelayAtPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteDelayPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteSecondaryDelayAtPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteSecondaryDelayPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteSecondarySubtitleAtPrefKey(uid)':
      1,
  'lib/src/sync/sync_orchestrator/videos.part.dart|_SyncOrchestratorVideos._syncVideoProgressLive|videoRemoteSecondarySubtitlePrefKey(uid)':
      1,
  'lib/src/sync/sync_repository.dart|SyncRepository._interconnectAggregateFlag|key':
      2,
  'lib/src/sync/sync_repository.dart|SyncRepository.getContentSniffCache|scope.key(_keyContentSniffCache)':
      1,
  'lib/src/sync/sync_repository.dart|SyncRepository.getDeletionTombstonesBaselineMs|scope.key(_keyDeletionTombstonesBaselineMs)':
      1,
  'lib/src/sync/sync_repository.dart|SyncRepository.getFolderCache|scope.key(_keyFolderCache)':
      1,
  'lib/src/sync/sync_repository.dart|SyncRepository.getLastSyncMs|scope.key(_keyLastSyncMs)':
      1,
  'lib/src/sync/sync_repository.dart|SyncRepository.getRootFolderId|scope.key(_keyRootFolderId)':
      1,
  'lib/src/sync/sync_repository.dart|SyncRepository.getStreamVideoPullSinceMs|scope.key(_keyStreamVideoPullSinceMs)':
      1,
  'lib/src/sync/sync_repository.dart|SyncRepository.getVideoMetadataSyncSinceMs|scope.key(_keyVideoMetadataSyncSinceMs)':
      1,
  'lib/src/web_browser/web_browser_prefs.dart|_readBool|key': 1,
};

/// [found]（扫描出的调用点 → 处数）与名单 [allowed] 逐项比次数：多出来的是新增，少了的是
/// 过期。每项写成名单条目的样子（`'<身份>': <现值>, // 名单 <登记值>`），按身份排序。
({List<String> added, List<String> stale}) _ratchetDiff(
  Map<String, int> found,
  Map<String, int> allowed,
) {
  final List<String> ids = <String>{...found.keys, ...allowed.keys}.toList()
    ..sort();
  final List<String> added = <String>[];
  final List<String> stale = <String>[];
  for (final String id in ids) {
    final int now = found[id] ?? 0;
    final int listed = allowed[id] ?? 0;
    final String line = "'$id': $now, // 名单 $listed";
    if (now > listed) added.add(line);
    if (now < listed) stale.add(line);
  }
  return (added: added, stale: stale);
}

/// 动态键守卫至少要解析出的模式数（2026-11-28 实测 39，防解析塌掉）。
const int _kDynamicPrefKeyPatternsFloor = 30;

/// 拼出来、却**不按键族登记**的动态键：运行时段是有限枚举或哈希，不是内容标识，名字形状
/// 兜底在它们身上判不出别的结果（或者正是靠兜底才判对）。只减不增——新的动态键族一律登记成
/// [PrefKeyFamily]；这里留着的每条都写明运行时段是什么。
const Map<String, String> _kEnumeratedDynamicPrefKeys = <String, String>{
  'music_view_style_*': '运行时段是 MusicViewKind 的枚举后缀（music_view_style.dart）',
  'tts_*_local': '运行时段是本地 TTS 引擎清单写死的安装目录名（voicevox_local_engine.dart）',
  'sync_book_change_state|*':
      '运行时段是基线维度名 + 远端身份的十六进制哈希（book_change_gate.dart）；'
      '族名命中不可移植形状 sync_，靠兜底才不作为设置同步',
  'media_tracking_*_enabled':
      '运行时段是追番服务 id + 媒体种类，都是有限枚举（TrackingProviderPrefKeys）；'
      '同族的令牌键靠凭据形状兜底拦着，不能整族声明',
  'media_tracking_*_disabled_at_v1': '同上',
};

/// [_kEnumeratedDynamicPrefKeys] 的条数上限（2026-11-28 现值）。
const int _kEnumeratedDynamicPrefKeysCeiling = 5;

/// 默认值对账里的一处调用点（[_scanDefaultBindings]）。
typedef _DefaultBindingSite = ({
  String path,
  String declaration,
  String keyExpression,
  PrefKeyOrigin origin,
  List<String> keys,
});

/// 默认值对账的结果。
typedef _DefaultBindingScan = ({
  /// 全部「读入口 + 字面量默认值」调用点。
  List<_DefaultBindingSite> sites,

  /// 核到的「登记 × 调用点」对数。
  int checked,

  /// 核到的动态键族模式（自检用）。
  Set<String> checkedFamilies,

  /// 登记的默认值与调用点不一致。
  List<String> mismatches,

  /// 解析成了常量键名、却既不在登记表也不在名字登记表里的键（[_isRegisteredPrefKey]）。
  List<String> unregistered,

  /// 解析不出键名、又对不到登记键族的调用点：`<路径>|<声明路径>|<键实参原文>` → 处数。
  Map<String, int> unverifiable,
});

/// 扫 [sources]（路径 → 去掉注释的源码）里全部「读入口 + 字面量默认值」调用点，按键的来源
/// （[resolvePrefKeyArgument]）对账：
///  - 常量键 → 与它的登记（固定键优先，否则落在的键族）的默认值比；只登记了名字的存量键
///    （[kKnownPreferenceKeys]）没有登记默认值，不比；哪都没登记的进 `unregistered`；
///  - 动态键、拆得出前后缀（[prefKeyVerdict] 判 family）→ 按 [DynamicPrefKeyScanner.callPatterns]
///    对到登记键族，与族的默认值比
///    （未声明类型的族没有默认值，不比）；一个族都对不到就是解析不出；
///  - 参数转发、来源不透明 → 解析不出。
_DefaultBindingScan _scanDefaultBindings(Map<String, String> sources) {
  final Map<String, Map<String, Set<String>>> constsByFile =
      <String, Map<String, Set<String>>>{
        for (final MapEntry<String, String> e in sources.entries)
          e.key: extractStringConsts(e.value),
      };
  final Map<String, Set<String>> globalConsts = <String, Set<String>>{};
  for (final Map<String, Set<String>> consts in constsByFile.values) {
    consts.forEach((String name, Set<String> values) {
      globalConsts.putIfAbsent(name, () => <String>{}).addAll(values);
    });
  }
  final DynamicPrefKeyScanner scanner = DynamicPrefKeyScanner(sources);

  bool sameDefault(Object? declared, String literal) => switch (declared) {
    final bool v => literal == '$v',
    final num v => num.tryParse(literal) == v,
    final String v =>
      literal.length >= 2 &&
          (literal.startsWith("'") || literal.startsWith('"')) &&
          literal.substring(1, literal.length - 1) == v,
    _ => false,
  };

  final List<_DefaultBindingSite> sites = <_DefaultBindingSite>[];
  int checked = 0;
  final Set<String> checkedFamilies = <String>{};
  final List<String> mismatches = <String>[];
  final List<String> unregistered = <String>[];
  final Map<String, int> unverifiable = <String, int>{};
  void compare(PrefKeyDef? def, String what, String literal, String path) {
    if (def == null || def.isUntyped) return;
    final Object? declared = switch (def) {
      final PrefKey<Object?> k => k.defaultValue,
      final PrefKeyFamily<Object?> f => f.defaultValue,
    };
    if (declared == null) return;
    checked++;
    if (def is PrefKeyFamily<Object?>) checkedFamilies.add(def.pattern);
    if (!sameDefault(declared, literal)) {
      mismatches.add('  $what：登记 $declared，调用点 $literal ← $path');
    }
  }

  sources.forEach((String path, String source) {
    final List<PrefDefaultLiteral> calls = prefDefaultLiterals(
      source,
      fileConsts: constsByFile[path]!,
      globalConsts: globalConsts,
    );
    if (calls.isEmpty) return;
    final Map<int, PrefKeyCallPatterns> patterns = scanner.callPatterns(path);
    for (final PrefDefaultLiteral call in calls) {
      sites.add((
        path: path,
        declaration: call.declaration,
        keyExpression: call.keyExpression,
        origin: call.origin,
        keys: call.keys,
      ));
      switch (prefKeyVerdict(call.origin, patterns[call.callOffset])) {
        case PrefKeyVerdict.named:
          for (final String key in call.keys) {
            final PrefKeyDef? def = kFushiPrefRegistry.lookup(key);
            if (def != null) {
              compare(def, key, call.literal, path);
            } else if (!_isRegisteredPrefKey(key)) {
              unregistered.add('  $key ← $path');
            }
          }
        case PrefKeyVerdict.family:
          for (final String pattern in patterns[call.callOffset]!.patterns) {
            compare(
              kFushiPrefRegistry.lookup(pattern.replaceFirst('*', 'x7')),
              pattern,
              call.literal,
              path,
            );
          }
        case PrefKeyVerdict.unresolved:
          unverifiable.update(
            '$path|${call.declaration}|${call.keyExpression}',
            (int n) => n + 1,
            ifAbsent: () => 1,
          );
      }
    }
  });
  return (
    sites: sites,
    checked: checked,
    checkedFamilies: checkedFamilies,
    mismatches: mismatches,
    unregistered: unregistered,
    unverifiable: unverifiable,
  );
}

/// [key] 有登记：登记表里的固定键或只登记了名字的存量键（[isKnownPreferenceKey]），或恰是某个
/// 无后缀键族的前缀本身（`getPrefsWithPrefix(kFooPrefix)` 这种按族前缀读的调用）。
bool _isRegisteredPrefKey(String key) =>
    isKnownPreferenceKey(key) ||
    kFushiPrefRegistry.families.any(
      (PrefKeyFamily<Object?> family) =>
          family.prefix == key && family.suffix.isEmpty,
    );

/// 登记守卫的扫描结果（[_scanKeyRegistration]）。
typedef _KeyRegistrationScan = ({
  /// 未登记的键 → 出现的文件。
  Map<String, List<String>> violations,

  /// 查过登记的字面量键实参处数。
  int literalKeys,

  /// 查过登记的非字面量键实参（命名常量、常量别名、局部绑定转一手）处数。
  int namedKeys,

  /// 键实参解析不出键名（[prefKeyVerdict] 判 unresolved）的调用点：
  /// `<路径>|<声明路径>|<键实参原文>` → 处数，与 [_kUnresolvedKeySites] 双向比对。
  Map<String, int> unresolved,
});

/// 扫 [sources]（路径 → 去掉注释的源码）里全部偏好读写入口调用点，键实参按
/// [resolvePrefKeyArgument] 解析成常量键名的逐个查登记（[_isRegisteredPrefKey]）。「解出来没有」
/// 与默认值对账同一个判定（[prefKeyVerdict]）：拆得出写死前后缀的动态键归动态键族守卫管（必须
/// 落在登记的键族里）；其余解析不出键名的（参数转发、来源不透明、拆不出前后缀的动态键）按调用点
/// 计数进 `unresolved`，由 [_kUnresolvedKeySites] 卡住。
/// 常量从全部 [sources] 收（含名字登记表 [_kNameRegistryPath]，那里声明了一批前缀常量），
/// 调用点不扫名字登记表自己（按完整相对路径比，不按文件名后缀）。
_KeyRegistrationScan _scanKeyRegistration(Map<String, String> sources) {
  final Map<String, Map<String, Set<String>>> constsByFile =
      <String, Map<String, Set<String>>>{
        for (final MapEntry<String, String> e in sources.entries)
          e.key: extractStringConsts(e.value),
      };
  final Map<String, Set<String>> globalConsts = <String, Set<String>>{};
  for (final Map<String, Set<String>> consts in constsByFile.values) {
    consts.forEach((String name, Set<String> values) {
      globalConsts.putIfAbsent(name, () => <String>{}).addAll(values);
    });
  }
  final Map<String, List<String>> violations = <String, List<String>>{};
  final Map<String, int> unresolved = <String, int>{};
  int literalKeys = 0;
  int namedKeys = 0;
  final DynamicPrefKeyScanner scanner = DynamicPrefKeyScanner(sources);
  sources.forEach((String path, String source) {
    if (path == _kNameRegistryPath) return;
    final List<PrefKeyCall> calls = prefKeyCalls(
      source,
      fileConsts: constsByFile[path]!,
      globalConsts: globalConsts,
    );
    if (calls.isEmpty) return;
    final Map<int, PrefKeyCallPatterns> patterns = scanner.callPatterns(path);
    for (final PrefKeyCall call in calls) {
      switch (prefKeyVerdict(call.origin, patterns[call.callOffset])) {
        case PrefKeyVerdict.named:
          break;
        case PrefKeyVerdict.family:
          continue;
        case PrefKeyVerdict.unresolved:
          unresolved.update(
            '$path|${call.declaration}|${call.keyExpression}',
            (int n) => n + 1,
            ifAbsent: () => 1,
          );
          continue;
      }
      if (call.keyIsLiteral) {
        literalKeys++;
      } else {
        namedKeys++;
      }
      for (final String key in call.keys) {
        if (!_isRegisteredPrefKey(key)) {
          violations.putIfAbsent(key, () => <String>[]).add(path);
        }
      }
    }
  });
  return (
    violations: violations,
    literalKeys: literalKeys,
    namedKeys: namedKeys,
    unresolved: unresolved,
  );
}

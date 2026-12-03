import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi_engine/sync/interconnect_service_config.dart';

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
/// 扫描面（窄而准）：`getPref*/setPref*` 的第一参——
///  - **字面量**：直接取键名；含 `$`（插值动态键）跳过，动态键族在登记表里声明；
///  - **命名常量**：解析回它的字符串值再查登记（同文件的 `const`，或全仓唯一取值的
///    `kXxx` 常量 / `Type.member` 静态常量）。只扫字面量时，`getPref(_keyFoo)` 这种写法
///    的新键完全不受管——存量里就这样漏了 60 个键和 1 个键族。
/// 先 [maskComments] 再匹配，注释里的示例键不算调用。
///
/// **动态键**（插值字面量、键构造函数、由它们赋值的局部变量）另有一条守卫：把键名里写死的
/// 那段前后缀解析出来，必须落在登记表的某个键族里（[DynamicPrefKeyScanner]）。运行时段是
/// 内容标识的键族不登记，就是「没有声明的键」，名字形状兜底会拿书名 / 视频名去猜它是不是
/// 凭据（BUG-5618）。解析不出写死部分的第一参（纯参数转发的包装函数、字段）不在扫描面内，
/// 要等读写改成 `prefs.get(PrefKey)`（F2）才能从类型上管住。
void main() {
  final RegExp literalCallPattern = RegExp(
    r'(?:getPref|setPref|getPreference|setPreference)\w*(?:<[^>()]*>)?\(\s*'
    r"""(?:'([^']*)'|"([^"]*)")""",
  );
  final RegExp namedCallPattern = RegExp(
    r'(?:getPref|setPref|getPreference|setPreference)\w*(?:<[^>()]*>)?\(\s*'
    r'([A-Za-z_][\w.]*)\s*[,)]',
  );
  final RegExp constPattern = RegExp(
    r'const\s+(?:String\s+)?(\w+)\s*=\s*'
    r"""(?:'([^'$\\]*)'|"([^"$\\]*)")\s*;""",
  );
  final RegExp constantLikeName = RegExp(r'^_?k[A-Z]\w*$');
  final RegExp staticMemberExpr = RegExp(r'^_?[A-Z]\w*\.\w+$');

  List<String> extractPrefKeyLiterals(String source) {
    final String masked = maskComments(source);
    return <String>[
      for (final RegExpMatch m in literalCallPattern.allMatches(masked))
        (m.group(1) ?? m.group(2))!,
    ].where((String key) => !key.contains(r'$')).toList();
  }

  /// `const` 字符串声明：名字 → 取值集合。
  Map<String, Set<String>> extractStringConsts(String maskedSource) {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    for (final RegExpMatch m in constPattern.allMatches(maskedSource)) {
      out
          .putIfAbsent(m.group(1)!, () => <String>{})
          .add((m.group(2) ?? m.group(3))!);
    }
    return out;
  }

  /// 调用点里以命名常量作第一参的键：解析成字符串值。同文件声明优先；跨文件只认
  /// 「看起来就是常量」的写法（`kXxx` / `Type.member`）且全仓取值唯一，避免把同名的局部
  /// 变量 / 参数（`key`、`prefix`）误认成某个不相干的常量。
  List<String> resolveNamedPrefKeys(
    String maskedSource, {
    required Map<String, Set<String>> fileConsts,
    required Map<String, Set<String>> globalConsts,
  }) {
    final List<String> out = <String>[];
    for (final RegExpMatch m in namedCallPattern.allMatches(maskedSource)) {
      final String expr = m.group(1)!;
      final String name = expr.split('.').last;
      final Set<String>? local = expr.contains('.') ? null : fileConsts[name];
      if (local != null) {
        out.addAll(local);
        continue;
      }
      final bool constantLike =
          constantLikeName.hasMatch(expr) || staticMemberExpr.hasMatch(expr);
      final Set<String>? global = globalConsts[name];
      if (constantLike && global != null && global.length == 1) {
        out.add(global.single);
      }
    }
    return out;
  }

  /// [includeKeyRegistry]：连 `preference_keys.dart`（只登记名字的那份清单，也是一批前缀
  /// 常量的声明处）一起给。查「键有没有登记」的扫描不能扫它自己；解析常量的扫描要它。
  List<File> libDartFiles({bool includeKeyRegistry = false}) {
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
              !e.path.endsWith('.g.dart') &&
              (includeKeyRegistry || !e.path.endsWith('preference_keys.dart')))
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
}
''';
    final List<String> keys = extractPrefKeyLiterals(sample);
    expect(
      keys,
      containsAll(<String>['real_key_a', 'real_key_b', 'real_key_c']),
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
    final List<String> keys = resolveNamedPrefKeys(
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
    );
    expect(keys, <String>[
      'local_const_key',
      'untyped_const_key',
      'elsewhere_key',
      'shared_member_key',
    ]);
  });

  test('lib 全树：getPref*/setPref* 的字面量键与命名常量键必须有登记', () {
    final List<File> files = libDartFiles();
    final Map<String, String> masked = <String, String>{
      for (final File f in files) f.path: maskComments(f.readAsStringSync()),
    };
    final Map<String, Map<String, Set<String>>> constsByFile =
        <String, Map<String, Set<String>>>{
          for (final MapEntry<String, String> e in masked.entries)
            e.key: extractStringConsts(e.value),
        };
    final Map<String, Set<String>> globalConsts = <String, Set<String>>{};
    for (final Map<String, Set<String>> consts in constsByFile.values) {
      consts.forEach((String name, Set<String> values) {
        globalConsts.putIfAbsent(name, () => <String>{}).addAll(values);
      });
    }

    final Map<String, List<String>> literalViolations =
        <String, List<String>>{};
    final Map<String, List<String>> namedViolations = <String, List<String>>{};
    int namedResolved = 0;
    for (final File f in files) {
      for (final String key in extractPrefKeyLiterals(f.readAsStringSync())) {
        if (!isKnownPreferenceKey(key)) {
          literalViolations.putIfAbsent(key, () => <String>[]).add(f.path);
        }
      }
      for (final String key in resolveNamedPrefKeys(
        masked[f.path]!,
        fileConsts: constsByFile[f.path]!,
        globalConsts: globalConsts,
      )) {
        namedResolved++;
        // 常量也可能是一个键族的前缀（`getPrefsWithPrefix(kFooPrefix)`）：族登记算数。
        if (!isKnownPreferenceKey(key) &&
            !kFushiPrefRegistry.families.any(
              (PrefKeyFamily<Object?> family) =>
                  family.prefix == key && family.suffix.isEmpty,
            )) {
          namedViolations.putIfAbsent(key, () => <String>[]).add(f.path);
        }
      }
    }
    expect(files.length, greaterThan(100), reason: '扫描面塌了守卫就是假绿');
    expect(namedResolved, greaterThan(300), reason: '命名常量解析塌了守卫就是假绿');
    expect(
      literalViolations,
      isEmpty,
      reason:
          '发现未登记的偏好键。新键必须登记进偏好键登记表（lib/src/prefs/ 或所属域的 '
          'PrefKeyDef 清单，声明类型、默认值与各通道策略）。违规：\n'
          '${describe(literalViolations)}',
    );
    expect(
      namedViolations,
      isEmpty,
      reason:
          '发现经命名常量读写、却没有登记的偏好键。新键必须登记进偏好键登记表'
          '（lib/src/prefs/ 或所属域的 PrefKeyDef 清单）。违规：\n'
          '${describe(namedViolations)}',
    );
  });

  test('扫描器自检：动态键的写死前后缀（插值字面量、键构造函数、局部变量、前缀常量）', () {
    const String sample = r'''
const String kFooPrefix = 'foo_pos_';
String fooKey(String id) => '$kFooPrefix$id';
String fooEpisodeKey(String id, int ep) =>
    ep <= 0 ? fooKey(id) : 'foo_pos_$id#ep$ep';
String journalPrefix(String id) => '${fooKey(id)}~';
String prefix(String kind) => 'filter_$kind';
class Repo {
  String _key(String legacy) => 'legacy_marks_$legacy';
  String get scoped => '${base}__$id';
  Future<void> f(Db db, String id, String passthrough) async {
    await db.getPref('inline_$id');
    await db.setPref(fooKey(id), '1');
    await db.getPrefTyped<int>(fooEpisodeKey(id, 2), 0);
    await db.getPrefsByPrefix(journalPrefix(id));
    // 字段读取不是调用：不认同名函数 prefix(...)，不出 filter_*。
    await db.getPrefRowsByPrefix(family.prefix);
    await db.deletePref(_key(id));
    final String posKey = '$kFooPrefix$id';
    await db.getPrefTyped<int>(posKey, 0);
    await db.setPref('${id}_tail_suffix', '1');
    await db.getPref(passthrough);
    await db.getPref(scoped);
    await db.getPref('fixed_key');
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
    });
  });

  test('lib 全树：动态键（插值 / 键构造函数拼出来的）必须落在登记的键族里', () {
    final DynamicPrefKeyScanner scanner =
        DynamicPrefKeyScanner(<String, String>{
          for (final File f in libDartFiles(includeKeyRegistry: true))
            f.path: maskComments(f.readAsStringSync()),
        });
    final Map<String, Set<String>> patterns = scanner.patterns();
    expect(
      patterns.length,
      greaterThan(_kDynamicPrefKeyPatternsFloor),
      reason: '解析塌了守卫就是假绿',
    );
    // 抽查：三种写法各有一个已知的键族必须被解析出来——插值字面量
    // （`SourceLibraryCredentialStore.prefKeyForSource`）、前缀常量 + 局部变量
    // （`AppModel` 的 `srs_day_rollover_pending::`）、跨文件的顶层键构造函数
    // （`gal_mining_settings.dart` 的 `galMiningOverridesPrefKey`，由
    // `preferences_repository.dart` 调用；以前由 `video_duration_ms_` 族抽查，v183 起该族
    // 随 H1 搬进进度表、读写方删除）。私有键构造函数那一种（以前由遗留 `bookmarks_` 族的
    // `BookmarkRepository._key` 抽查；v183 起该族并进书签表、读写方删除）由上面的扫描器
    // 自检样例覆盖。
    expect(
      patterns.keys,
      containsAll(<String>[
        'media_source_secret_*',
        'srs_day_rollover_pending::*',
        'gal_mining_overrides::*',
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

  test('默认值只有一个：调用点写的字面量默认值必须等于登记表里的 defaultValue', () {
    // 读写还没改成 `prefs.get(PrefKey)`（F2）之前，默认值同时写在登记表和调用点两处。
    // 这条把两处绑死：调用点的字面量默认值与登记的不一致就红，漂不开。
    final RegExp defaultCallPattern = RegExp(
      r'getPref\w*(?:<[^>()]*>)?\(\s*'
      r"""(?:'([^'$]*)'|"([^"$]*)"|([A-Za-z_][\w.]*))\s*,\s*"""
      r'defaultValue:\s*'
      r"""(true|false|-?\d+(?:\.\d+)?|'[^'$\\]*'|"[^"$\\]*")\s*,?\s*\)""",
    );
    final List<File> files = libDartFiles();
    final Map<String, String> masked = <String, String>{
      for (final File f in files) f.path: maskComments(f.readAsStringSync()),
    };
    final Map<String, Map<String, Set<String>>> constsByFile =
        <String, Map<String, Set<String>>>{
          for (final MapEntry<String, String> e in masked.entries)
            e.key: extractStringConsts(e.value),
        };
    final Map<String, Set<String>> globalConsts = <String, Set<String>>{};
    for (final Map<String, Set<String>> consts in constsByFile.values) {
      consts.forEach((String name, Set<String> values) {
        globalConsts.putIfAbsent(name, () => <String>{}).addAll(values);
      });
    }

    bool sameDefault(Object? declared, String literal) => switch (declared) {
      final bool v => literal == '$v',
      final num v => num.tryParse(literal) == v,
      final String v =>
        literal.length >= 2 &&
            (literal.startsWith("'") || literal.startsWith('"')) &&
            literal.substring(1, literal.length - 1) == v,
      _ => false,
    };

    int checked = 0;
    final List<String> mismatches = <String>[];
    for (final File f in files) {
      final String source = masked[f.path]!;
      for (final RegExpMatch m in defaultCallPattern.allMatches(source)) {
        final List<String> keys = switch ((
          m.group(1) ?? m.group(2),
          m.group(3),
        )) {
          (final String literalKey, _) => <String>[literalKey],
          (_, final String expr) => resolveNamedPrefKeys(
            'getPref($expr)',
            fileConsts: constsByFile[f.path]!,
            globalConsts: globalConsts,
          ),
          _ => const <String>[],
        };
        for (final String key in keys) {
          final PrefKey<Object?>? def = kFushiPrefRegistry.keyNamed(key);
          if (def == null || def.isUntyped || def.defaultValue == null) {
            continue;
          }
          checked++;
          if (!sameDefault(def.defaultValue, m.group(4)!)) {
            mismatches.add(
              '  $key：登记 ${def.defaultValue}，调用点 ${m.group(4)} ← ${f.path}',
            );
          }
        }
      }
    }
    expect(
      checked,
      greaterThan(_kDefaultBindingMinChecked),
      reason: '对账面塌了守卫就是假绿',
    );
    expect(
      mismatches,
      isEmpty,
      reason: '登记表的 defaultValue 与调用点的默认值不一致：\n${mismatches.join('\n')}',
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
    // 退役键族（`kV183RetiredPrefKeyFamilies`）是搬表后的墓碑，不读不写，没有值类型可
    // 声明，不算「未声明类型的登记」——否则每搬一族表都要调高这道棘轮。
    final int untyped = <PrefKeyDef>[
      ...kFushiPrefRegistry.keys,
      ...kFushiPrefRegistry.families.where(
        (PrefKeyFamily<Object?> f) => f.retiredMovedTo == null,
      ),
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
/// 是 529。此后只减不增。
const int _kKnownPreferenceKeysCeiling = 528;

/// 未声明类型的登记条数上限（不含退役键族；2026-12-02 现值：第 3 批 F5b 搬走 17 族、
/// 删掉它们原来的登记后）。
const int _kUntypedPrefKeyDefsCeiling = 230;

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

/// 动态键守卫至少要解析出的模式数（防解析塌掉）。2026-11-28 实测 39；2026-12-02 第 3 批 I2
/// 把有声书位置 / 播放设置键族搬进表、F5b 把 17 个状态键族搬进专用表（扫描器也不再把字段
/// 读取误认成同名函数调用）后实测 21；2026-12-03 第 3 批 D2-app 删数据根 rebaser 与沙箱
/// 重定位（它们按登记表拼路径类偏好键）后实测 16。键族随搬表继续变少时跟着调低，下限取
/// 现值的八成。
const int _kDynamicPrefKeyPatternsFloor = 12;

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

/// 把 `preferences` 表读写调用点上的**动态键**解析成「写死的前缀 * 写死的后缀」模式。
///
/// 认得的第一参形态：
///  - 插值字面量 `'video_danmaku_episode/$bookUid'`；开头的插值若是字符串常量
///    （`'$kFooPrefix$id'`）或另一个键构造函数（`'${fooKey(id)}~'`）就继续解析下去；
///  - 键构造函数 / getter（`fooKey(id)`、`_key(legacy)`）：函数体是单个表达式或单条
///    `return`。本文件的优先，跨文件按写法收窄（见 `_buildersNamed`）；
///  - 局部变量：向上找本文件里最近的一次 `String x = …;` 声明。
/// 解析不出任何写死部分的（参数原样转发、字段、`'${base}__$id'`）不产出模式。
///
/// 只看库层的读写入口（`getPref*` / `setPref*` / `deletePref*` / `removePref*` /
/// `watchPref*`）。来源自己的短键（`getPreference(key: …)`）落在开放命名空间 `src:` 里，
/// 那里的成员按设计仍由名字形状兜底管着，不在这条守卫的范围内。
/// 一个返回 String 的键构造函数 / getter：函数体，以及声明里有没有参数表（getter 没有）。
typedef _KeyBuilder = ({String body, bool takesArguments});

final class DynamicPrefKeyScanner {
  DynamicPrefKeyScanner(this._masked) {
    _masked.forEach((String path, String source) {
      final Map<String, Set<String>> consts = <String, Set<String>>{};
      for (final RegExpMatch m in _constPattern.allMatches(source)) {
        final String value = (m.group(2) ?? m.group(3))!;
        consts.putIfAbsent(m.group(1)!, () => <String>{}).add(value);
        _globalConsts.putIfAbsent(m.group(1)!, () => <String>{}).add(value);
      }
      _fileConsts[path] = consts;
      final Map<String, List<_KeyBuilder>> builders =
          <String, List<_KeyBuilder>>{};
      for (final RegExp pattern in <RegExp>[_arrowBuilder, _blockBuilder]) {
        for (final RegExpMatch m in pattern.allMatches(source)) {
          final _KeyBuilder builder = (
            body: m.group(3)!,
            takesArguments: m.group(2) != null,
          );
          builders.putIfAbsent(m.group(1)!, () => <_KeyBuilder>[]).add(builder);
          if (!m.group(1)!.startsWith('_')) {
            _globalBuilders
                .putIfAbsent(m.group(1)!, () => <_KeyBuilder>[])
                .add(builder);
          }
        }
      }
      _fileBuilders[path] = builders;
    });
  }

  final Map<String, String> _masked;
  final Map<String, Map<String, Set<String>>> _fileConsts =
      <String, Map<String, Set<String>>>{};
  final Map<String, Set<String>> _globalConsts = <String, Set<String>>{};
  final Map<String, Map<String, List<_KeyBuilder>>> _fileBuilders =
      <String, Map<String, List<_KeyBuilder>>>{};
  final Map<String, List<_KeyBuilder>> _globalBuilders =
      <String, List<_KeyBuilder>>{};

  static final RegExp _callPattern = RegExp(
    r'\b(?:get|set|delete|remove|watch)Pref(?!erence)\w*(?:<[^>()]*>)?\(',
  );
  static final RegExp _constPattern = RegExp(
    r'const\s+(?:String\s+)?(\w+)\s*=\s*'
    r"""(?:'([^'$\\]*)'|"([^"$\\]*)")\s*;""",
  );
  // 组：1 名字、2 参数表（getter 没有）、3 函数体。
  static final RegExp _arrowBuilder = RegExp(
    r'\bString\s+(?:get\s+)?(\w+)\s*(\([^)]*\))?\s*=>\s*([^;]+);',
  );
  static final RegExp _blockBuilder = RegExp(
    r'\bString\s+(?:get\s+)?(\w+)\s*(\([^)]*\))?\s*\{\s*return\s+([^;]+);\s*\}',
  );
  static final RegExp _interpolatedLiteral = RegExp(
    r"""(?<![\w'"])'((?:\\.|\$\{[^}]*\}|[^'\\\n])*)'"""
    r'''|(?<![\w'"])"((?:\\.|\$\{[^}]*\}|[^"\\\n])*)"''',
  );
  static final RegExp _hole = RegExp(r'\$\{([^}]*)\}|\$([A-Za-z_]\w*)');
  static final RegExp _nameOrCall = RegExp(
    r'^([\w.]+?)(\(.*\))?$',
    dotAll: true,
  );
  static final RegExp _plainName = RegExp(r'^[\w.]+$');
  static final RegExp _typeName = RegExp(r'^_?[A-Z]\w*$');
  static final RegExp _constantLikeName = RegExp(r'^_?k[A-Z]\w*$');

  /// 嵌套解析的深度上限（键构造函数套键构造函数）。
  static const int _maxDepth = 4;

  /// 模式（`前缀*后缀`）→ 出现它的文件。
  Map<String, Set<String>> patterns() {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    _masked.forEach((String path, String source) {
      for (final RegExpMatch m in _callPattern.allMatches(source)) {
        final String argument = _firstArgument(source, m.end);
        for (final (String head, String tail) in _affixesOf(
          argument,
          path: path,
          before: m.start,
          depth: 0,
        )) {
          // 只有后缀时要求它够长：一两个字符的尾巴（`~`、`_`）认不出是哪个键族。
          if (head.isEmpty && tail.length < 4) continue;
          out.putIfAbsent('$head*$tail', () => <String>{}).add(path);
        }
      }
    });
    return out;
  }

  /// 从 [start]（开括号之后）读到第一参结束：顶层逗号或配对的右括号。
  static String _firstArgument(String source, int start) {
    int depth = 0;
    int i = start;
    while (i < source.length) {
      final String c = source[i];
      if (c == "'" || c == '"') {
        i = _skipString(source, i);
        continue;
      }
      if (c == '(' || c == '[' || c == '{') depth++;
      if (c == ')' || c == ']' || c == '}') {
        if (depth == 0) break;
        depth--;
      }
      if (c == ',' && depth == 0) break;
      i++;
    }
    return source.substring(start, i).trim();
  }

  /// 跳过从 [i] 处引号开始的字符串字面量，返回闭引号之后的下标。
  static int _skipString(String source, int i) {
    final String quote = source[i];
    int braces = 0;
    i++;
    while (i < source.length) {
      final String c = source[i];
      if (c == r'\') {
        i += 2;
        continue;
      }
      if (c == r'$' && i + 1 < source.length && source[i + 1] == '{') {
        braces++;
        i += 2;
        continue;
      }
      if (braces > 0) {
        if (c == '{') braces++;
        if (c == '}') braces--;
      } else if (c == quote) {
        return i + 1;
      }
      i++;
    }
    return i;
  }

  /// [expression] 能拼出的键的（写死前缀, 写死后缀）；解析不出就是空。
  List<(String, String)> _affixesOf(
    String expression, {
    required String path,
    required int before,
    required int depth,
  }) {
    if (depth > _maxDepth) return const <(String, String)>[];
    final List<(String, String)> out = <(String, String)>[];
    bool sawLiteral = false;
    for (final RegExpMatch m in _interpolatedLiteral.allMatches(expression)) {
      final String body = (m.group(1) ?? m.group(2))!;
      final List<RegExpMatch> holes = _hole.allMatches(body).toList();
      if (holes.isEmpty) continue;
      sawLiteral = true;
      final String tail = body.substring(holes.last.end);
      final String literalHead = body.substring(0, holes.first.start);
      if (literalHead.isNotEmpty) {
        out.add((literalHead, tail));
        continue;
      }
      // 开头就是插值：它是字符串常量或另一个键构造函数时，前缀从那里来。
      final String first = (holes.first.group(1) ?? holes.first.group(2))!
          .trim();
      final String? constant = _constantNamed(first, path);
      if (constant != null) {
        if (holes.length == 1) continue; // 整个字面量是常量，不是动态键
        out.add((
          constant + body.substring(holes.first.end, holes[1].start),
          tail,
        ));
        continue;
      }
      final List<(String, String)> inner = _affixesOf(
        first,
        path: path,
        before: before,
        depth: depth + 1,
      );
      if (inner.isEmpty && tail.isNotEmpty) out.add(('', tail));
      for (final (String head, _) in inner) {
        if (head.isNotEmpty) out.add((head, tail));
      }
    }
    if (sawLiteral) return out;

    final RegExpMatch? named = _nameOrCall.firstMatch(expression);
    if (named == null) return out;
    final String qualified = named.group(1)!;
    final String name = qualified.split('.').last;
    final bool isCall = named.group(2) != null;
    if (!isCall && !qualified.contains('.')) {
      final String? local = _localStringNamed(name, path, before);
      if (local != null) {
        return _affixesOf(local, path: path, before: before, depth: depth + 1);
      }
    }
    for (final String body in _buildersNamed(
      name,
      path: path,
      receiver: qualified.contains('.') ? qualified.split('.').first : null,
      isCall: isCall,
    )) {
      out.addAll(
        _affixesOf(body.trim(), path: path, before: before, depth: depth + 1),
      );
    }
    return out;
  }

  /// 名字 [name] 的键构造函数 / getter 的函数体。认错对象比认不出更糟（`e.key`、
  /// `x.value` 会撞上全仓无数个同名 getter），所以按写法收窄：
  ///  - 本文件里声明的优先；
  ///  - 不带接收者的**调用**（顶层函数）、接收者是类型名的（静态成员）：全仓同名的都算；
  ///  - 接收者是实例的（`keys.kindEnabled(kind)`）：全仓只有一个同名声明时才算；
  ///  - 不带接收者的裸名字：只认本文件的（别处的同名 getter 与它无关）。
  ///
  /// 写法还要对得上：调用（`x.foo(…)`）只认带参数表的函数，不带括号的访问（`f.prefix`）
  /// 只认 getter。否则字段读取 `f.prefix` 会撞上别处一个叫 `prefix` 的局部函数（F5b 复审：
  /// v183 段的 `getPrefRowsByPrefix(f.prefix)` 被解析成蓝光 ffmpeg 滤镜串）。
  List<String> _buildersNamed(
    String name, {
    required String path,
    required String? receiver,
    required bool isCall,
  }) {
    List<String> bodies(List<_KeyBuilder> builders) => <String>[
      for (final _KeyBuilder b in builders)
        if (b.takesArguments == isCall) b.body,
    ];
    final List<_KeyBuilder>? local = _fileBuilders[path]?[name];
    if (local != null) return bodies(local);
    final List<String> global = bodies(
      _globalBuilders[name] ?? const <_KeyBuilder>[],
    );
    if (receiver == null) return isCall ? global : const <String>[];
    if (_typeName.hasMatch(receiver)) return global;
    return global.length == 1 ? global : const <String>[];
  }

  /// [expression] 对应的字符串常量：本文件的声明优先；跨文件只认「看起来就是常量」的写法
  /// （`kXxx` / `Type.member`）且全仓取值唯一。
  String? _constantNamed(String expression, String path) {
    if (!_plainName.hasMatch(expression)) return null;
    final List<String> segments = expression.split('.');
    final String name = segments.last;
    if (segments.length == 1) {
      final Set<String>? local = _fileConsts[path]?[name];
      if (local != null) return local.length == 1 ? local.single : null;
    }
    final bool constantLike =
        _constantLikeName.hasMatch(name) ||
        (segments.length > 1 && _typeName.hasMatch(segments.first));
    final Set<String>? global = _globalConsts[name];
    return constantLike && global != null && global.length == 1
        ? global.single
        : null;
  }

  /// 本文件里 [before] 之前最近的一次 `String name = …;` 的右值。
  String? _localStringNamed(String name, String path, int before) {
    final String source = _masked[path]!;
    final RegExp declaration = RegExp(
      '\\bString\\s+${RegExp.escape(name)}\\s*=\\s*([^;]+);',
    );
    String? found;
    for (final RegExpMatch m in declaration.allMatches(source)) {
      if (m.start >= before) break;
      found = m.group(1);
    }
    return found;
  }
}

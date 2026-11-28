import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

/// 守卫：登记表（`native/crates.json`）里 `required: always` 的原生库，Dart 侧不得把「加载失败」
/// 变成一种可运行的状态（拍板台 design-arch-b1-native-no-fallback）。
///
/// 背景：登记表把 fushi_p2p / fushi_fsrs 定成硬依赖之后，`FushiP2p.tryLoad` / `FushiFsrs.tryLoad`
/// 仍然「加载失败返回 null、isAvailable=false」，调用方再按可用性分支出一整套降级界面——构建期硬依赖、
/// 运行期可降级的双轨。删掉之后靠这里挡住同类写法再长出来。
///
/// 判据不是几种句法，而是从登记表派生出的三个全集，全部按结构算、没有手抄清单：
///
/// - **加载入口**：绑定文件（库的 Dart 包里调 `DynamicLibrary`、或调 `DynamicLibrary` 且写着该库
///   产物名的文件）里直接开库的成员；再沿静态可解析的引用（`类.成员`、构造、类内不带限定名的引用、
///   顶层名）向外闭包：引用了加载入口、且声明类型提到「句柄类型」的声明——返回句柄的工厂
///   （`FushiFsrs.instance`、`FfiFsrsEngine.create`、`SrsCoreBindings.load`）、存句柄的变量与
///   provider（`srsEngineProvider`）。只「用」句柄干活的函数（解码、哈希）不是入口：它们的失败
///   还有别的原因，兜底归调用方自己判断。
/// - **句柄类型**：绑定类（类体提到 `DynamicLibrary`），加上包内字段里带句柄类型的类，以及它们在包内
///   声明的接口（`FsrsEngine`）。
/// - **加载异常类型**：绑定文件里声明、并且在开库 / 绑符号的成员里抛出，或在罩着加载的处理块里
///   换成它再抛（`on ArgumentError { throw XUnavailableError }`）的类型。同文件的业务异常不算。
///
/// 规则（app 与各包的 `lib/`、`bin/` 全部源码）：
///
/// 1. **没有可空的句柄出口**：句柄类型不作为可空返回类型出现在任何函数 / getter / 工厂类型上
///    （`static FushiP2p? tryLoad(`、`FsrsEngine? get engine`、`FsrsEngine? Function()`）。「没加载上」
///    不是一个可以返回给调用方的值。
/// 2. **绑定文件里不吞加载失败**：`try` 体开库、构造绑定类或引用加载入口时，处理块不得
///    `return null` / `return false` / 赋 null。逐个候选路径「记下原因、试下一个、最后抛」不受影响。
/// 3. **点名接加载异常必须接着抛**：任何 `on <加载异常>` 处理块都要 `throw` / `rethrow`，或原样转交
///    给别的 isolate / Future / 框架错误通道（`.send(` / `completeError(` / `FlutterError.reportError(` /
///    重新构造同类型）。
/// 4. **兜底子句不得罩住加载入口**：`try` 体引用了「拿句柄」的入口，它的裸 `catch` / `on Object` /
///    `on Error` / `on ArgumentError`（`DynamicLibrary.open` 抛的就是它）/ 加载异常的父类型处理块同样
///    必须接着抛——除非前面已有一个点名加载异常并接着抛的子句。要兜别的失败，把取句柄那一句放到
///    `try` 外面。句柄类里其余会触发加载的成员（`FushiDicts.initializeTyped()` 这类探针）被罩住时，
///    处理块不得 `return null` / `return false` / 赋 null。
/// 5. **不靠类型测试分流**：`is <加载异常>` / `as <加载异常>` / 模式匹配只能出现在「测中了就报出去」
///    的位置（紧跟的语句 / 块里接着抛或转交）；`if (e is X) return false;`、`final ok = e is! X;`
///    一律红。唯一的例外是跨 isolate 的错误信封：同一个类里既认出它、又原样重建同一类型
///    （`_Failure.of` / `_Failure.rebuild`），那是搬运，不是分流。
///
/// 看不见的：经闭包参数、接口实例方法、`.then(onError:)` 这类运行期才连上的调用链（例如把「起 P2P
/// 端点」当回调传进串行队列再统一兜底）。那一类靠行为测试钉住，见
/// `test/sync/server_p2p_lifecycle_test.dart` 的「原生库加载失败」组。
///
/// 登记表里某平台没列的库（那个平台确实没有它）不在此列：判据是登记表，不是这里。
void main() {
  // 测试 cwd 是 `fushi/`。
  final String repo = p.normalize(p.absolute('..'));
  final List<_AlwaysCrate> crates = _alwaysCrates(repo);
  final Map<String, String> sources = _dartSources(repo);
  final Map<String, _Parsed> parsed = <String, _Parsed>{
    for (final MapEntry<String, String> e in sources.entries)
      e.key: _Parsed.of(e.key, e.value),
  };
  final _Scan scan = _Scan.of(crates, parsed);
  if (Platform.environment['FUSHI_GUARD_DUMP'] == '1') {
    // 调守卫用：看闭包算出了什么。
    // ignore: avoid_print
    print(scan.describe());
  }

  /// 在真实源码上改一处（[file] 里把 [anchor] 的首个匹配换成 [replace] 的结果）后重扫，返回新增的
  /// finding。
  List<_Finding> mutate(
    String file,
    Pattern anchor,
    String Function(Match m) replace,
  ) {
    final String original = sources[file]!;
    final String changed = original.replaceFirstMapped(anchor, replace);
    expect(changed, isNot(original), reason: '$file 里找不到变异锚点 $anchor');
    final _Scan mutated = _Scan.of(crates, <String, _Parsed>{
      ...parsed,
      file: _Parsed.of(file, changed),
    });
    final Set<String> before = <String>{
      for (final _Finding f in scan.findings) f.identity,
    };
    return <_Finding>[
      for (final _Finding f in mutated.findings)
        if (!before.contains(f.identity)) f,
    ];
  }

  test('规模哨兵：登记表、绑定文件、加载入口、句柄类型、异常类型都认出来了', () {
    expect(
      crates.map((_AlwaysCrate c) => c.name),
      containsAll(<String>[
        'fushi_compute',
        'fushi_fsrs',
        'fushi_p2p',
        'fushi_web_core',
        'fushidicts',
      ]),
    );
    expect(sources.length, greaterThan(2000));
    for (final _AlwaysCrate c in crates) {
      if (c.dartPackage == null) continue;
      expect(
        scan.loaderFiles[c.name],
        isNotEmpty,
        reason: '${c.name}: ${c.dartPackage}/lib 里没找到调 DynamicLibrary 的绑定文件',
      );
    }
    expect(
      scan.errorTypes,
      containsAll(<String>[
        'FushiComputeUnavailableError',
        'FushiFsrsUnavailableError',
        'FushiP2pUnavailableError',
        'FushiWebCoreLibraryMissing',
        'SrsCoreUnavailableError',
      ]),
    );
    // 业务异常没被算成加载异常（否则规则 3 会把正常的业务处理块判红）。
    expect(scan.errorTypes, isNot(contains('SrsCoreException')));
    expect(scan.errorTypes, isNot(contains('FushiP2pException')));
    expect(
      scan.entryKeys,
      containsAll(<String>[
        'FushiP2p.instance',
        'FushiP2p.load',
        'FushiFsrs.instance',
        'FfiFsrsEngine.create',
        'SrsCoreBindings.load',
        'FushiCompute.instance',
        'srsEngineProvider',
      ]),
    );
    expect(
      scan.handleTypes,
      containsAll(<String>[
        'FushiP2p',
        'FushiFsrs',
        'FfiFsrsEngine',
        'FsrsEngine',
        'SrsCoreBindings',
        'FushiCompute',
      ]),
    );
    expect(scan.handlersSeen, greaterThan(5000));
  });

  test('五条规则：登记在遗留表之外的 finding 为零', () {
    final List<String> fresh = <String>[
      for (final _Finding f in scan.findings)
        if (!_legacy.containsKey(f.file)) '$f',
    ];
    expect(fresh, isEmpty, reason: fresh.join('\n'));
  });

  test('遗留表只减不增：每个文件的 finding 数恰好等于登记数', () {
    final Map<String, int> counts = <String, int>{};
    for (final _Finding f in scan.findings) {
      counts[f.file] = (counts[f.file] ?? 0) + 1;
    }
    for (final MapEntry<String, _Legacy> e in _legacy.entries) {
      final List<String> here = <String>[
        for (final _Finding f in scan.findings)
          if (f.file == e.key) '$f',
      ];
      expect(
        counts[e.key] ?? 0,
        e.value.count,
        reason:
            '${e.key}（拍板项 $_restDecision：${e.value.why}）登记 ${e.value.count} 条，'
            '现在 ${counts[e.key] ?? 0} 条：少了就把登记数调小（清零就删掉这一行），'
            '多了说明又长出新的降级，按规则改掉。\n${here.join('\n')}',
      );
    }
  });

  group('变异实测（在真实源码上把删掉的旧写法加回去，必须判红）', () {
    test('(a) 绑定类里不带限定名的 instance 包 try → isAvailable', () {
      final List<_Finding> added = mutate(
        'packages/fushi_p2p/lib/src/fushi_p2p_library.dart',
        RegExp(r'class FushiP2p\b[^{]*\{'),
        (Match m) =>
            '${m[0]}\n'
            '  static bool get isAvailable {\n'
            '    try {\n'
            '      instance;\n'
            '      return true;\n'
            '    } on Object {\n'
            '      return false;\n'
            '    }\n'
            '  }\n',
      );
      expect(added, isNotEmpty);
      expect(added.map((_Finding f) => f.rule), contains(2));
    });

    test('(a2) 绑定类里不带限定名的 load() 包 try → 可空句柄', () {
      final List<_Finding> added = mutate(
        'packages/fushi_p2p/lib/src/fushi_p2p_library.dart',
        RegExp(r'class FushiP2p\b[^{]*\{'),
        (Match m) =>
            '${m[0]}\n'
            '  static FushiP2p? tryLoad() {\n'
            '    try {\n'
            '      return load();\n'
            '    } catch (_) {\n'
            '      return null;\n'
            '    }\n'
            '  }\n',
      );
      expect(
        added.map((_Finding f) => f.rule).toSet(),
        containsAll(<int>[1, 2]),
      );
    });

    test('(b) FfiFsrsEngine.tryCreate：try → null', () {
      final List<_Finding> added = mutate(
        'packages/fushi_srs/lib/src/ffi/ffi_fsrs_engine.dart',
        RegExp(r'class FfiFsrsEngine\b[^{]*\{'),
        (Match m) =>
            '${m[0]}\n'
            '  static FfiFsrsEngine? tryCreate() {\n'
            '    try {\n'
            '      return create();\n'
            '    } catch (_) {\n'
            '      return null;\n'
            '    }\n'
            '  }\n',
      );
      expect(
        added.map((_Finding f) => f.rule).toSet(),
        containsAll(<int>[1, 4]),
      );
    });

    test('(b2) srsEngineProvider：try → null', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/srs/srs_providers.dart',
        RegExp(r'\(Ref ref\) => FfiFsrsEngine\.create\(\),'),
        (Match m) =>
            '(Ref ref) {\n'
            '    try {\n'
            '      return FfiFsrsEngine.create();\n'
            '    } catch (_) {\n'
            '      return null;\n'
            '    }\n'
            '  },',
      );
      expect(added.map((_Finding f) => f.rule), contains(4));
    });

    test('(b3) 下游包住 provider / 单表达式转交再兜底', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/srs/srs_providers.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nbool srsKernelAvailable(Ref ref) {\n'
            '  try {\n'
            '    ref.read(srsEngineProvider);\n'
            '    return true;\n'
            '  } on Object {\n'
            '    return false;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => f.rule), contains(4));
    });

    test(
      '(c) catch (e) { if (e is XUnavailableError) return false; rethrow; }',
      () {
        final List<_Finding> added = mutate(
          'fushi/lib/src/media/music/analysis/music_audio_analysis_service.dart',
          RegExp(r'$'),
          (Match m) =>
              '\nbool nativeAnalysisReady(void Function() probe) {\n'
              '  try {\n'
              '    probe();\n'
              '    return true;\n'
              '  } catch (e) {\n'
              '    if (e is FushiComputeUnavailableError) return false;\n'
              '    rethrow;\n'
              '  }\n'
              '}\n',
        );
        expect(added.map((_Finding f) => f.rule), contains(5));
      },
    );

    test('(d) 绑定文件之外 on SrsCoreUnavailableError → null', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/diagnostics/status_monitor.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nString? srsNoteOrNull(String? Function() probe) {\n'
            '  try {\n'
            '    return probe();\n'
            '  } on SrsCoreUnavailableError {\n'
            '    return null;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => f.rule), contains(3));
    });

    test('(e) 「库打不开」并进「可选符号缺失 → null」', () {
      final List<_Finding> added = mutate(
        'packages/fushi_dictionary/lib/src/ffi/fushidicts_ffi_bindings.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nObject? lookupOptionalThing() {\n'
            '  try {\n'
            '    return _openNativeLib().lookup<Void>(\'fushidicts_thing\');\n'
            '  } on ArgumentError {\n'
            '    return null;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => f.rule), contains(2));
    });

    test('(f) 句柄接口以可空类型传下去', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/srs/srs_providers.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nvoid wireKernel(FsrsEngine? Function() kernel) {}\n'
            'FsrsEngine? get currentKernel => null;\n',
      );
      expect(added.where((_Finding f) => f.rule == 1), hasLength(2));
    });
  });

  group('规则自检（合成源码）', () {
    const _AlwaysCrate crate = _AlwaysCrate(
      'fushi_demo',
      'packages/fushi_demo',
      <String>{'fushi_demo.dll'},
    );
    _Scan run(Map<String, String> files) => _Scan.of(
      <_AlwaysCrate>[crate],
      <String, _Parsed>{
        for (final MapEntry<String, String> e in files.entries)
          e.key: _Parsed.of(e.key, e.value),
      },
    );

    const String demoLibrary = '''
final class FushiDemoUnavailableError extends Error {}
final class FushiDemoException implements Exception {}
class FushiDemo {
  FushiDemo._(this._lib);
  final DynamicLibrary _lib;
  static FushiDemo? _default;
  static FushiDemo get instance => _default ??= load();
  static FushiDemo load() {
    final List<String> attempts = <String>[];
    try {
      return FushiDemo._(DynamicLibrary.open('fushi_demo.dll'));
    } on ArgumentError catch (e) {
      attempts.add('\$e');
    }
    throw FushiDemoUnavailableError();
  }
  int call() {
    final int rc = _run(_lib.handle.address);
    if (rc < 0) throw FushiDemoException();
    return rc;
  }
}
''';

    test('干净的绑定：零 finding，入口 / 句柄 / 异常类型都认得', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
int use() {
  final FushiDemo demo = FushiDemo.instance;
  try {
    return demo.call();
  } on FushiDemoException {
    return 0;
  }
}
void forward(SendPort port) {
  try {
    FushiDemo.instance;
  } on FushiDemoUnavailableError catch (e) {
    port.send(<String>['unavailable', '\$e']);
  }
}
void typed() {
  try {
    FushiDemo.instance.call();
  } on FushiDemoUnavailableError {
    rethrow;
  } on Object {
    return;
  }
}
void report(Object error) {
  if (error is FushiDemoUnavailableError) {
    FlutterError.reportError(FlutterErrorDetails(exception: error));
  }
}
class _Envelope {
  const _Envelope(this.unavailable, this.message);
  factory _Envelope.of(Object error) =>
      _Envelope(error is FushiDemoUnavailableError, error.toString());
  final bool unavailable;
  final String message;
  Object rebuild() =>
      unavailable ? FushiDemoUnavailableError() : StateError(message);
}
class _Envelope2 {
  const _Envelope2(this.kind);
  factory _Envelope2.of(Object error) => switch (error) {
    FushiDemoUnavailableError() => const _Envelope2(1),
    _ => const _Envelope2(0),
  };
  final int kind;
  Object rebuild() => switch (kind) {
    1 => FushiDemoUnavailableError(),
    _ => StateError(kind.toString()),
  };
}
''',
      });
      expect(s.findings, isEmpty, reason: s.findings.join('\n'));
      expect(s.errorTypes, <String>{'FushiDemoUnavailableError'});
      expect(
        s.entryKeys,
        containsAll(<String>['FushiDemo.load', 'FushiDemo.instance']),
      );
      expect(s.handleTypes, contains('FushiDemo'));
    });

    test('tryLoad 返回可空句柄', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': '''
class FushiDemo {
  FushiDemo._(DynamicLibrary lib);
  static FushiDemo? get instance => _default ??= tryLoad();
  static FushiDemo? _default;
  static FushiDemo? tryLoad({String? libraryPath}) {
    try {
      return FushiDemo._(DynamicLibrary.open('fushi_demo.dll'));
    } on ArgumentError {
      return null;
    }
  }
}
''',
      });
      expect(s.findings.where((_Finding f) => f.rule == 1), hasLength(2));
      expect(s.findings.where((_Finding f) => f.rule == 2), hasLength(1));
    });

    test('下游：点名接成「不可用」/ 兜底罩住入口 / 类型测试分流', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
bool get isSupported {
  try {
    FushiDemo.instance;
    return true;
  } on FushiDemoUnavailableError {
    return false;
  }
}
Object? engine() {
  try {
    return FushiDemo.load();
  } catch (e) {
    return null;
  }
}
bool probe(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if (e is FushiDemoUnavailableError) return false;
    rethrow;
  }
}
bool classify(Object e) => e is! FushiDemoUnavailableError;
bool viaPattern(Object e) => switch (e) {
  FushiDemoUnavailableError() => false,
  _ => true,
};
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '3 on FushiDemoUnavailableError',
        '4 catch',
        '5 is FushiDemoUnavailableError',
        '5 is! FushiDemoUnavailableError',
        '5 pattern FushiDemoUnavailableError',
      ]);
    });

    test('没有 Dart 包的库：按产物名认绑定文件', () {
      final _Scan s = _Scan.of(
        <_AlwaysCrate>[
          const _AlwaysCrate('fushi_raw', null, <String>{'libraw.dll'}),
        ],
        <String, _Parsed>{
          'fushi/lib/src/raw_module.dart': _Parsed.of(
            'fushi/lib/src/raw_module.dart',
            '''
Object? load() {
  try {
    return DynamicLibrary.open('libraw.dll');
  } on Object {
    return null;
  }
}
''',
          ),
        },
      );
      expect(s.findings.single.file, 'fushi/lib/src/raw_module.dart');
      expect(s.findings.single.rule, 2);
    });
  });
}

/// 还没收掉的同类遗留：文件 → 拍板项与该文件现存的 finding 数。只减不增——数目对不上就红（见上面
/// 「遗留表只减不增」）。拍板台 `design-arch-b1-native-no-fallback-rest` 的三处里，SRS 排程内核与
/// fushi_aacs 加载点已收掉，只剩一处：
///
/// - **服务端词典宿主**：`ServerDictionaryHost.start` 接住 fushidicts 加载失败后 `available=false`
///   照常起服务。收掉它的前提是跑服务端测试的每台主机都有 fushidicts 动态库——它是 C++ 库，登记表里
///   没有 `host_test_lib`，Windows 上只随 app 的 CMake 编、没有独立构建脚本，host-test-libs /
///   bootstrap / dist worker 都不备它（`packages/fushi_dictionary/test` 里按 `FUSHI_DICTS_LIB` 整组
///   skip 的那批测试是同一个缺口）。先把它做成主机测试库，再删 `available` / `unavailableReason` 与
///   admin / WebUI 的词典可用性契约；在那之前改成「加载失败即抛」只会让没有这份库的主机上整套服务端
///   测试全红。
const String _restDecision = 'design-arch-b1-native-no-fallback-rest';
const Map<String, _Legacy> _legacy = <String, _Legacy>{
  'packages/fushi_server/lib/src/dictionary_host.dart': _Legacy(
    1,
    'ServerDictionaryHost.start 把 fushidicts 加载失败收成 available=false',
  ),
};

final class _Legacy {
  const _Legacy(this.count, this.why);

  final int count;
  final String why;
}

final class _AlwaysCrate {
  const _AlwaysCrate(this.name, this.dartPackage, this.artifacts);

  final String name;
  final String? dartPackage;

  /// `required: always` 的平台上的产物文件名。
  final Set<String> artifacts;
}

List<_AlwaysCrate> _alwaysCrates(String repo) {
  final Map<String, Object?> registry =
      jsonDecode(File(p.join(repo, 'native', 'crates.json')).readAsStringSync())
          as Map<String, Object?>;
  final List<_AlwaysCrate> out = <_AlwaysCrate>[];
  for (final Object? raw in registry['crates']! as List<Object?>) {
    final Map<String, Object?> crate = raw! as Map<String, Object?>;
    final Set<String> artifacts = <String>{};
    bool always = false;
    for (final Object? e
        in ((crate['platforms'] as Map<String, Object?>?) ??
                <String, Object?>{})
            .values) {
      final Map<String, Object?> platform = e! as Map<String, Object?>;
      if (platform['required'] != 'always') continue;
      always = true;
      final Object? artifact = platform['artifact'];
      // 目录形态的产物（`galgame helper dist`）不是一个能 dlopen 的文件名。
      if (artifact is String && !artifact.contains(' ')) {
        artifacts.add(artifact);
      }
    }
    if (!always) continue;
    out.add(
      _AlwaysCrate(
        crate['name']! as String,
        crate['dart_package'] as String?,
        artifacts,
      ),
    );
  }
  return out;
}

/// app 与各包的产品代码（仓库相对路径 → 源码）。生成文件不看。
Map<String, String> _dartSources(String repo) {
  final List<Directory> roots = <Directory>[
    Directory(p.join(repo, 'fushi', 'lib')),
    for (final Directory pkg in Directory(
      p.join(repo, 'packages'),
    ).listSync().whereType<Directory>())
      for (final String sub in const <String>['lib', 'bin'])
        Directory(p.join(pkg.path, sub)),
  ];
  final Map<String, String> out = <String, String>{};
  for (final Directory root in roots) {
    if (!root.existsSync()) continue;
    for (final File f in root.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
      out[p.relative(f.path, from: repo).replaceAll(r'\', '/')] = f
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
    }
  }
  return out;
}

final class _Finding {
  _Finding(this.rule, this.file, this.line, this.what);

  final int rule;
  final String file;
  final int line;
  final String what;

  /// 变异前后比对用：不带行号（变异会挪行）。
  String get identity => '$rule|$file|$what';

  @override
  String toString() => '规则$rule  $file:$line  $what';
}

final class _Handler {
  _Handler(this.clause, this.type, this.body, this.offset);

  /// `on X` / `catch`。
  final String clause;

  /// `on` 后面的类型；裸 `catch` 为 null。
  final String? type;
  final String body;
  final int offset;
}

final class _Try {
  _Try(this.offset, this.body, this.handlers);

  final int offset;
  final String body;
  final List<_Handler> handlers;
}

/// 一个有名字的声明：顶层函数 / 变量、类成员（方法、getter、构造、字段）。
final class _Unit {
  _Unit({
    required this.file,
    required this.container,
    required this.name,
    required this.type,
    required this.text,
    required this.passThrough,
    required this.isField,
  });

  final String file;

  /// 所在的类 / mixin / enum；顶层为 null。
  final String? container;

  /// 成员名；默认构造记作 `new`。
  final String name;

  /// 声明的类型（返回类型 / 变量类型；构造函数 = 所在类）。
  final String type;
  final String text;

  /// 单表达式转交：`=>` 函数 / getter，或带初始化式的变量。
  final bool passThrough;
  final bool isField;

  String get key => container == null ? name : '$container.$name';
}

final class _Container {
  _Container(this.name, this.header, this.start, this.end);

  final String name;
  final String header;

  /// 类体在文件里的下标范围。
  final int start;
  final int end;
}

/// 一个文件的结构：掩码后的源码、声明、类范围、每个 `try`。
final class _Parsed {
  _Parsed._(this.file, this.code, this.withStrings);

  factory _Parsed.of(String file, String source) {
    final _Parsed out = _Parsed._(
      file,
      maskCommentsAndStrings(source),
      maskComments(source),
    );
    try {
      out._collect(out.code, 0, null);
      out.tries.addAll(_tryBlocks(out.code));
    } on StateError catch (e) {
      throw StateError('$file: ${e.message}');
    }
    return out;
  }

  final String file;

  /// 注释与串内容都抹掉（结构扫描用）。
  final String code;

  /// 只抹注释（认产物名用）。
  final String withStrings;
  final List<_Unit> units = <_Unit>[];
  final List<_Container> containers = <_Container>[];
  final List<_Try> tries = <_Try>[];

  _Container? containerOf(int offset) {
    for (final _Container c in containers) {
      if (offset >= c.start && offset < c.end) return c;
    }
    return null;
  }

  String? containerAt(int offset) => containerOf(offset)?.name;

  void _collect(String text, int base, String? container) {
    for (final (int start, int end) in _declarations(text)) {
      final String decl = text.substring(start, end);
      final int brace = _topLevelIndexOf(decl, '{');
      final String header = brace < 0 ? decl : decl.substring(0, brace);
      final RegExpMatch? kind = _containerHeader.firstMatch(header);
      if (kind != null && brace >= 0) {
        final String name = kind[1] ?? kind[2] ?? '';
        final int close = _matchBrace(decl, brace);
        if (container == null && name.isNotEmpty) {
          containers.add(
            _Container(
              name,
              header,
              base + start + brace,
              base + start + close,
            ),
          );
        }
        _collect(
          decl.substring(brace + 1, close),
          base + start + brace + 1,
          name.isEmpty ? container : name,
        );
        continue;
      }
      final _Unit? unit = _parseUnit(file, container, decl);
      if (unit != null) units.add(unit);
    }
  }
}

final RegExp _containerHeader = RegExp(
  r'^\s*(?:@[\w.]+(?:\([^)]*\))?\s*)*'
  r'(?:(?:abstract|final|sealed|base|interface|mixin)\s+)*'
  r'(?:(?:class|mixin|enum)\s+([A-Za-z_]\w*)|extension\s+(?:type\s+)?([A-Za-z_]\w*)?)',
);

/// [text] 里深度 0 的每条声明的 [start, end)：以 `;` 或花括号块收尾（块后紧跟的 `;` 并进同一条）。
/// 圆 / 方括号里的花括号与分号（闭包实参、默认值）不切。
Iterable<(int, int)> _declarations(String text) sync* {
  int start = 0;
  int depth = 0;
  int i = 0;
  while (i < text.length) {
    final String c = text[i];
    if (c == '(' || c == '[') {
      depth++;
    } else if (c == ')' || c == ']') {
      depth--;
    } else if (depth == 0 && c == ';') {
      yield (start, i + 1);
      start = i + 1;
    } else if (depth == 0 && c == '{') {
      int end = _matchBrace(text, i) + 1;
      int j = end;
      while (j < text.length && (text[j] == ' ' || text[j] == '\n')) {
        j++;
      }
      if (j < text.length && text[j] == ';') end = j + 1;
      yield (start, end);
      start = end;
      i = end;
      continue;
    }
    i++;
  }
}

/// [needle]（单字符）在 [text] 圆 / 方括号深度 0 处首次出现的下标；没有返回 -1。
int _topLevelIndexOf(String text, String needle) {
  int depth = 0;
  for (int i = 0; i < text.length; i++) {
    final String c = text[i];
    if (c == '(' || c == '[') {
      depth++;
    } else if (c == ')' || c == ']') {
      depth--;
    } else if (depth == 0 && c == needle) {
      return i;
    }
  }
  return -1;
}

final RegExp _qualifiedNameAtEnd = RegExp(
  r'(@\s*)?([A-Za-z_]\w*(?:\s*\.\s*[A-Za-z_]\w*)?)$',
);

/// 这些词后面的 `(` 不是参数表（记录类型的返回值 `static (int, int) f()`、函数类型字段）。
const Set<String> _notCallable = <String>{
  'Function',
  'static',
  'final',
  'const',
  'late',
  'external',
  'factory',
  'covariant',
  'required',
  'async',
  'operator',
};

/// [prefix] 末尾的可调用名（`f`、`Class.named`；跳过它后面的类型参数 `f<T>`）与它的起点。
/// 注解（`@Foo(`）与 [_notCallable] 返回 null。
(String, int)? _callableAtEnd(String prefix) {
  String head = prefix.trimRight();
  if (head.endsWith('>')) {
    int depth = 0;
    int i = head.length - 1;
    for (; i >= 0; i--) {
      if (head[i] == '>') depth++;
      if (head[i] == '<' && --depth == 0) break;
    }
    if (i <= 0) return null;
    head = head.substring(0, i).trimRight();
  }
  final RegExpMatch? m = _qualifiedNameAtEnd.firstMatch(head);
  if (m == null || m[1] != null) return null;
  final String name = m[2]!.replaceAll(RegExp(r'\s+'), '');
  if (_notCallable.contains(name)) return null;
  return (name, m.start);
}

final RegExp _directive = RegExp(
  r'^\s*(?:import|export|part|library|typedef)\b',
);
final RegExp _getterName = RegExp(r'\bget\s+([A-Za-z_]\w*)\s*$');
final RegExp _trailingName = RegExp(r'([A-Za-z_]\w*)\s*$');
final RegExp _modifiers = RegExp(
  r'@[\w.]+(?:\([^)]*\))?'
  r'|\b(?:static|final|const|late|external|factory|covariant|abstract|var|get|set)\b',
);

_Unit? _parseUnit(String file, String? container, String decl) {
  if (_directive.hasMatch(decl)) return null;
  int depth = 0;
  int? nameStart;
  String? callable;
  int bodyAt = -1;
  bool arrow = false;
  bool init = false;
  for (int i = 0; i < decl.length; i++) {
    final String c = decl[i];
    if (c == '(' || c == '[') {
      if (depth == 0 && c == '(' && callable == null) {
        final (String, int)? found = _callableAtEnd(decl.substring(0, i));
        if (found != null) {
          callable = found.$1;
          nameStart = found.$2;
        }
      }
      depth++;
    } else if (c == ')' || c == ']') {
      depth--;
    } else if (depth == 0 && c == '{') {
      bodyAt = i;
      break;
    } else if (depth == 0 && c == '=') {
      final String next = i + 1 < decl.length ? decl[i + 1] : '';
      final String prev = i > 0 ? decl[i - 1] : '';
      if (next == '>') {
        bodyAt = i;
        arrow = true;
        break;
      }
      if (next == '=' || prev == '=' || prev == '!' || prev == '<') continue;
      if (prev == '>' && callable == null) {
        // `Map<K, V>= …` 不存在；这里是 `a >= b`，不是声明的赋值。
        continue;
      }
      // 构造函数初始化列表里的 `=` 不是变量初始化式。
      if (callable != null) continue;
      bodyAt = i;
      init = true;
      break;
    }
  }
  final String header = bodyAt < 0 ? decl : decl.substring(0, bodyAt);
  String name;
  String type;
  bool isField = false;
  if (callable != null) {
    final String before = decl.substring(0, nameStart!);
    if (container != null &&
        (callable == container || callable.startsWith('$container.'))) {
      name = callable == container
          ? 'new'
          : callable.substring(container.length + 1);
      type = container;
    } else {
      name = callable.split('.').last;
      type = before;
    }
  } else {
    final RegExpMatch? getter = _getterName.firstMatch(header);
    final RegExpMatch? plain =
        getter ?? _trailingName.firstMatch(header.replaceAll(';', ''));
    if (plain == null) return null;
    name = plain[1]!;
    type = header.substring(0, plain.start);
    isField = getter == null;
  }
  type = type.replaceAll(_modifiers, ' ').trim();
  if (name == 'operator' || name.isEmpty) return null;
  return _Unit(
    file: file,
    container: container,
    name: name,
    type: type,
    text: decl,
    passThrough: arrow || init,
    isField: isField,
  );
}

final RegExp _dynamicLibrary = RegExp(
  r'\bDynamicLibrary\s*\.\s*(open|process)\s*\(',
);
final RegExp _dynamicLibraryToken = RegExp(r'\bDynamicLibrary\b');

/// 「开库 / 绑符号」的成员：调 `DynamicLibrary.open/process`，或向库要符号。
final RegExp _loadsOrBinds = RegExp(
  r'\bDynamicLibrary\s*\.\s*(?:open|process)\s*\('
  r'|\.\s*lookup(?:Function)?\s*<'
  r'|\bprovidesSymbol\s*\(',
);
final RegExp _throwsType = RegExp(r'\bthrow\s+([A-Z]\w*)\s*[.(]');
final RegExp _swallowsInLoader = RegExp(
  r'\breturn\s+null\b|\breturn\s+false\b|=\s*null\s*;',
);
final RegExp _passesOn = RegExp(
  r'\b(?:throw|rethrow)\b'
  r'|\.send\s*\('
  r'|\bcompleteError\s*\('
  r'|\bError\s*\.\s*throwWithStackTrace\s*\('
  r'|\bFlutterError\s*\.\s*reportError\s*\(',
);
final RegExp _supertypes = RegExp(
  r'\b(?:extends|implements|with)\s+([^{]*?)(?=\bextends\b|\bimplements\b|\bwith\b|$)',
);
final RegExp _typeName = RegExp(r'\b[A-Z]\w*');

RegExp _anyOf(Iterable<String> names) => names.isEmpty
    ? RegExp(r'(?!)')
    : RegExp('\\b(?:${names.map(RegExp.escape).join('|')})\\b');

/// 一组加载入口，按引用方式分三张表：类成员（`类.成员` / 类内不带限定名）、文件私有的顶层名、
/// 公开的顶层名。
final class _Entries {
  final Map<String, Set<String>> _members = <String, Set<String>>{};
  final Map<String, Set<String>> _privates = <String, Set<String>>{};
  final Set<String> _publics = <String>{};
  RegExp _qualified = RegExp(r'(?!)');
  final Map<String, RegExp> _bare = <String, RegExp>{};

  Set<String> get keys => <String>{
    for (final MapEntry<String, Set<String>> e in _members.entries)
      for (final String m in e.value) '${e.key}.$m',
    for (final Set<String> names in _privates.values) ...names,
    ..._publics,
  };

  bool add(_Unit u) {
    if (u.container != null) {
      return (_members[u.container!] ??= <String>{}).add(u.name);
    }
    if (u.name.startsWith('_')) {
      return (_privates[u.file] ??= <String>{}).add(u.name);
    }
    return _publics.add(u.name);
  }

  /// 加完一轮后重建匹配用的正则。
  void seal() {
    final List<String> parts = <String>[
      for (final MapEntry<String, Set<String>> e in _members.entries)
        for (final String m in e.value)
          m == 'new'
              ? '\\b${RegExp.escape(e.key)}\\s*\\('
              : '\\b${RegExp.escape(e.key)}\\s*\\.\\s*${RegExp.escape(m)}\\b',
      if (_publics.isNotEmpty)
        '(?<![\\w.])(?:${_publics.map(RegExp.escape).join('|')})\\b(?!\\s*:)',
    ];
    _qualified = parts.isEmpty ? RegExp(r'(?!)') : RegExp(parts.join('|'));
    _bare.clear();
    for (final MapEntry<String, Set<String>> e in _privates.entries) {
      _bare['file:${e.key}'] = RegExp(
        '(?<![\\w.])(?:${e.value.map(RegExp.escape).join('|')})\\b',
      );
    }
    for (final MapEntry<String, Set<String>> e in _members.entries) {
      final List<String> names = <String>[
        for (final String m in e.value)
          if (m != 'new') m,
      ];
      if (names.isEmpty) continue;
      _bare['class:${e.key}'] = RegExp(
        '(?<![\\w.])(?:${names.map(RegExp.escape).join('|')})\\b(?!\\s*:)',
      );
    }
  }

  /// [file] 里有没有可能引用到入口（粗筛）。
  bool mayTouch(_Parsed file) =>
      _qualified.hasMatch(file.code) ||
      _privates.containsKey(file.file) ||
      file.containers.any((_Container c) => _members.containsKey(c.name));

  /// [text]（位于 [file] 的 [container] 里）有没有引用任何入口。
  bool refs(String text, String file, String? container) =>
      _qualified.hasMatch(text) ||
      (_bare['file:$file']?.hasMatch(text) ?? false) ||
      (container != null &&
          (_bare['class:$container']?.hasMatch(text) ?? false));
}

final class _Scan {
  _Scan._();

  /// 库名 → 它的绑定文件。
  final Map<String, Set<String>> loaderFiles = <String, Set<String>>{};
  final Set<String> errorTypes = <String>{};
  final Set<String> handleTypes = <String>{};
  final List<_Finding> findings = <_Finding>[];
  int handlersSeen = 0;

  /// 会触发加载的声明（闭包全集）。
  final _Entries reach = _Entries();

  /// 其中「拿句柄」的那部分：直接开库的，和声明类型提到句柄类型的。
  final _Entries acquire = _Entries();

  Set<String> get entryKeys => acquire.keys;

  String describe() =>
      'loaderFiles: $loaderFiles\n'
      'errorTypes: $errorTypes\n'
      'handleTypes: $handleTypes\n'
      'acquire: ${acquire.keys.toList()..sort()}\n'
      'reach only: ${reach.keys.difference(acquire.keys).toList()..sort()}\n'
      'findings:\n${findings.join('\n')}';

  static _Scan of(List<_AlwaysCrate> crates, Map<String, _Parsed> parsed) {
    final _Scan scan = _Scan._();
    final Set<String> allLoaders = <String>{};
    final Set<String> loaderClasses = <String>{};
    final Set<String> errorSupers = <String>{};
    final Set<String> holders = <String>{};
    final List<(Set<String> files, Set<String> classes, Set<String> declared)>
    perCrate = <(Set<String>, Set<String>, Set<String>)>[];

    for (final _AlwaysCrate crate in crates) {
      bool inPackage(String file) =>
          crate.dartPackage != null &&
          file.startsWith('${crate.dartPackage}/lib/');
      final Set<String> files = <String>{
        for (final _Parsed f in parsed.values)
          if (_dynamicLibrary.hasMatch(f.code) &&
              (inPackage(f.file) ||
                  crate.artifacts.any(f.withStrings.contains)))
            f.file,
      };
      scan.loaderFiles[crate.name] = files;
      allLoaders.addAll(files);
      final Set<String> scope = <String>{
        for (final String f in parsed.keys)
          if (inPackage(f) || files.contains(f)) f,
      };
      // 绑定类 = 绑定文件里类体提到 DynamicLibrary 的类。
      final Set<String> classes = <String>{};
      final Set<String> declared = <String>{};
      for (final String f in files) {
        final _Parsed file = parsed[f]!;
        for (final _Container c in file.containers) {
          declared.add(c.name);
          if (_dynamicLibraryToken.hasMatch(
            file.code.substring(c.start, c.end),
          )) {
            classes.add(c.name);
          }
        }
      }
      loaderClasses.addAll(classes);
      // 句柄类型：绑定类 + 包内字段里带句柄类型的类（到不动点）。
      final Set<String> handles = <String>{...classes};
      bool grew = true;
      while (grew && handles.isNotEmpty) {
        grew = false;
        final RegExp held = _anyOf(handles);
        for (final String f in scope) {
          for (final _Unit u in parsed[f]!.units) {
            if (u.container == null || !u.isField) continue;
            if (handles.contains(u.container)) continue;
            if (held.hasMatch(u.type)) grew |= handles.add(u.container!);
          }
        }
      }
      // 它们在包内声明的接口 / 父类。
      final Map<String, String> headers = <String, String>{
        for (final String f in scope)
          for (final _Container c in parsed[f]!.containers) c.name: c.header,
      };
      final Set<String> withSupers = <String>{...handles};
      final List<String> queue = <String>[...handles];
      while (queue.isNotEmpty) {
        final String? header = headers[queue.removeLast()];
        if (header == null) continue;
        for (final RegExpMatch m in _supertypes.allMatches(header)) {
          for (final RegExpMatch t in _typeName.allMatches(m[1]!)) {
            final String name = t[0]!;
            if (headers.containsKey(name) && withSupers.add(name)) {
              queue.add(name);
            }
          }
        }
      }
      scan.handleTypes.addAll(withSupers);
      holders.addAll(handles);
      perCrate.add((files, classes, declared));
      // 0 级入口：绑定文件里直接开库的成员。
      for (final String f in files) {
        for (final _Unit u in parsed[f]!.units) {
          if (_dynamicLibrary.hasMatch(u.text)) {
            scan.reach.add(u);
            scan.acquire.add(u);
          }
        }
      }
    }

    // 闭包。引用了入口的声明里：声明类型提到句柄类型的是「拿句柄」（返回句柄的工厂、存句柄的
    // 变量 / provider）；句柄类自己的其余成员只算「会触发加载」。
    final RegExp yieldsHandle = _anyOf(scan.handleTypes);
    bool grew = true;
    while (grew) {
      grew = false;
      scan.reach.seal();
      for (final _Parsed file in parsed.values) {
        if (!scan.reach.mayTouch(file)) continue;
        for (final _Unit u in file.units) {
          final bool yields = yieldsHandle.hasMatch(u.type);
          if (!yields && !holders.contains(u.container)) continue;
          if (!scan.reach.refs(u.text, u.file, u.container)) continue;
          if (scan.reach.add(u)) grew = true;
          if (yields) scan.acquire.add(u);
        }
      }
    }
    scan.reach.seal();
    scan.acquire.seal();

    // 加载异常：绑定文件里声明、且在开库 / 绑符号的成员或「返回绑定类的入口」里抛出的类型。
    for (final (Set<String> files, Set<String> classes, Set<String> declared)
        in perCrate) {
      final RegExp constructs = classes.isEmpty
          ? RegExp(r'(?!)')
          : RegExp(
              '\b(?:${classes.map(RegExp.escape).join('|')})'
              r'(?:\s*\.\s*_?\w*)?\s*\(',
            );
      for (final String f in files) {
        final _Parsed file = parsed[f]!;
        final List<String> loading = <String>[
          for (final _Unit u in file.units)
            if (_loadsOrBinds.hasMatch(u.text)) u.text,
          // 把开库 / 绑符号的失败换成自己的类型再抛（`on ArgumentError { throw XUnavailableError }`）。
          for (final _Try t in file.tries)
            if (_dynamicLibrary.hasMatch(t.body) ||
                constructs.hasMatch(t.body) ||
                scan.reach.refs(t.body, f, file.containerAt(t.offset)))
              for (final _Handler h in t.handlers) h.body,
        ];
        for (final String text in loading) {
          for (final RegExpMatch m in _throwsType.allMatches(text)) {
            if (declared.contains(m[1])) scan.errorTypes.add(m[1]!);
          }
        }
        for (final _Container c in file.containers) {
          if (!scan.errorTypes.contains(c.name)) continue;
          for (final RegExpMatch m in _supertypes.allMatches(c.header)) {
            for (final RegExpMatch t in _typeName.allMatches(m[1]!)) {
              errorSupers.add(t[0]!);
            }
          }
        }
      }
    }
    errorSupers.removeAll(scan.errorTypes);
    // `Exception` 接不住 `Error`；真正能兜住加载失败的宽类型在下面点名。
    errorSupers.remove('Exception');
    final Set<String> catchAll = <String>{
      'Object',
      'Error',
      'dynamic',
      // `DynamicLibrary.open` 抛的就是它。
      'ArgumentError',
      ...errorSupers,
    };

    final RegExp constructsLoader = loaderClasses.isEmpty
        ? RegExp(r'(?!)')
        : RegExp(
            '\\b(?:${loaderClasses.map(RegExp.escape).join('|')})'
            r'(?:\s*\.\s*_?\w*)?\s*\(',
          );
    final RegExp nullableHandle = scan.handleTypes.isEmpty
        ? RegExp(r'(?!)')
        : RegExp(
            '\\b(${scan.handleTypes.map(RegExp.escape).join('|')})'
            r'\?\s+((?:get\s+)?[A-Za-z_]\w*)\s*(?:\(|=>|\{)',
          );
    final String errorAlt = scan.errorTypes.map(RegExp.escape).join('|');
    final RegExp typeTest = scan.errorTypes.isEmpty
        ? RegExp(r'(?!)')
        : RegExp('\\b(is\\s*!?|as)\\s+($errorAlt)\\b');
    // 模式匹配也是类型测试：`case XError():`、`XError() => …`、`case final XError e`。
    final RegExp typePattern = scan.errorTypes.isEmpty
        ? RegExp(r'(?!)')
        : RegExp(
            '\\bcase\\s+(?:final\\s+)?($errorAlt)\\b'
            '|\\b($errorAlt)\\s*\\([^()]*\\)\\s*(?:=>|when\\b)',
          );
    // 错误信封：[offset] 所在的类除了类型测试 / 模式之外，还构造了同一个 [type]。
    bool rebuildsInSameClass(_Parsed file, int offset, String type) {
      final _Container? c = file.containerOf(offset);
      if (c == null) return false;
      final String body = file.code
          .substring(c.start, c.end)
          .replaceAll(typePattern, ' ');
      return RegExp('\\b${RegExp.escape(type)}\\s*\\(').hasMatch(body);
    }

    for (final _Parsed file in parsed.values) {
      final String code = file.code;
      // 规则 1：句柄类型不可空。绑定文件里私有的缓存槽除外。
      for (final RegExpMatch m in nullableHandle.allMatches(code)) {
        scan.findings.add(
          _Finding(
            1,
            file.file,
            _lineOf(code, m.start),
            m[0]!.replaceAll(RegExp(r'\s+'), ' '),
          ),
        );
      }
      // 规则 2 / 3 / 4：处理块。
      for (final _Try t in file.tries) {
        scan.handlersSeen += t.handlers.length;
        final String? container = file.containerAt(t.offset);
        final bool reaches = scan.reach.refs(t.body, file.file, container);
        final bool acquires = scan.acquire.refs(t.body, file.file, container);
        final bool loads =
            _dynamicLibrary.hasMatch(t.body) ||
            constructsLoader.hasMatch(t.body) ||
            reaches;
        bool typedPassThrough = false;
        for (final _Handler h in t.handlers) {
          final int line = _lineOf(code, h.offset);
          if (allLoaders.contains(file.file) &&
              loads &&
              _swallowsInLoader.hasMatch(h.body)) {
            scan.findings.add(_Finding(2, file.file, line, h.clause));
            continue;
          }
          final bool named = h.type != null && scan.errorTypes.contains(h.type);
          final bool passesOn =
              _passesOn.hasMatch(h.body) ||
              (named && RegExp('\\b${h.type}\\s*\\(').hasMatch(h.body));
          if (named) {
            if (passesOn) {
              typedPassThrough = true;
            } else {
              scan.findings.add(_Finding(3, file.file, line, h.clause));
            }
            continue;
          }
          final bool wide = h.type == null || catchAll.contains(h.type);
          if (!wide || typedPassThrough || passesOn) continue;
          if (acquires) {
            scan.findings.add(_Finding(4, file.file, line, h.clause));
          } else if (reaches && _swallowsInLoader.hasMatch(h.body)) {
            scan.findings.add(
              _Finding(4, file.file, line, '${h.clause} → null / false'),
            );
          }
        }
      }
      // 规则 5：类型测试只能用来「测中了就报出去」。
      for (final RegExpMatch m in typeTest.allMatches(code)) {
        final String op = m[1]!.replaceAll(RegExp(r'\s+'), '');
        if (op == 'is' && _passesOn.hasMatch(_guardedBy(code, m.end))) {
          continue;
        }
        if (op == 'is' && rebuildsInSameClass(file, m.start, m[2]!)) continue;
        scan.findings.add(
          _Finding(5, file.file, _lineOf(code, m.start), '$op ${m[2]}'),
        );
      }
      for (final RegExpMatch m in typePattern.allMatches(code)) {
        if (rebuildsInSameClass(file, m.start, (m[1] ?? m[2])!)) continue;
        scan.findings.add(
          _Finding(
            5,
            file.file,
            _lineOf(code, m.start),
            'pattern ${m[1] ?? m[2]}',
          ),
        );
      }
    }
    scan.findings.sort((_Finding a, _Finding b) {
      final int byFile = a.file.compareTo(b.file);
      if (byFile != 0) return byFile;
      final int byLine = a.line.compareTo(b.line);
      return byLine != 0 ? byLine : a.rule.compareTo(b.rule);
    });
    return scan;
  }
}

/// 类型测试（结束于 [from]）所在条件「测中了」之后执行的那段代码：包住它的圆括号后面紧跟的块或
/// 语句。测试不在条件里（`final ok = e is X;`、三目）返回空串。
String _guardedBy(String code, int from) {
  int depth = 0;
  int i = from;
  for (; i < code.length; i++) {
    final String c = code[i];
    if (c == '(' || c == '[') {
      depth++;
    } else if (c == ')' || c == ']') {
      if (depth == 0) break;
      depth--;
    } else if (depth == 0 && (c == ';' || c == '{' || c == '}' || c == '?')) {
      return '';
    }
  }
  if (i >= code.length) return '';
  int j = i + 1;
  while (j < code.length && (code[j] == ' ' || code[j] == '\n')) {
    j++;
  }
  if (j >= code.length) return '';
  if (code[j] == '{') return code.substring(j, _matchBrace(code, j) + 1);
  final int end = code.indexOf(';', j);
  return end < 0 ? '' : code.substring(j, end + 1);
}

int _lineOf(String source, int offset) =>
    '\n'.allMatches(source.substring(0, offset)).length + 1;

/// [open] 处是 `{`，返回与它配对的 `}` 的下标（[code] 已掩掉注释与串）。
int _matchBrace(String code, int open) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    final String c = code[i];
    if (c == '{') depth++;
    if (c == '}' && --depth == 0) return i;
  }
  throw StateError('花括号不配对（下标 $open）');
}

final RegExp _tryStart = RegExp(r'\btry\s*\{');
final RegExp _onClause = RegExp(
  r'\s*on\s+([A-Za-z_][\w.]*)(?:<[^{]*?>)?\??\s*(?:catch\s*\([^)]*\)\s*)?\{',
);
final RegExp _catchClause = RegExp(r'\s*catch\s*\([^)]*\)\s*\{');

/// 源码里的每个带处理块的 `try`。
Iterable<_Try> _tryBlocks(String code) sync* {
  for (final RegExpMatch t in _tryStart.allMatches(code)) {
    final int open = t.end - 1;
    final int close = _matchBrace(code, open);
    final List<_Handler> handlers = <_Handler>[];
    int at = close + 1;
    while (true) {
      final Match? on = _onClause.matchAsPrefix(code, at);
      final Match? clause = on ?? _catchClause.matchAsPrefix(code, at);
      if (clause == null) break;
      final int hOpen = clause.end - 1;
      final int hClose = _matchBrace(code, hOpen);
      final String? type = on?.group(1)?.split('.').last;
      handlers.add(
        _Handler(
          type == null ? 'catch' : 'on $type',
          type,
          code.substring(hOpen + 1, hClose),
          clause.start +
              (clause.group(0)!.length - clause.group(0)!.trimLeft().length),
        ),
      );
      at = hClose + 1;
    }
    if (handlers.isEmpty) continue;
    yield _Try(t.start, code.substring(open + 1, close), handlers);
  }
}

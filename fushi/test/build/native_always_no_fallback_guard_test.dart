// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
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
/// 2. **绑定文件里不吞加载失败**：`try` 体开库、构造绑定类或引用加载入口时，每个处理块都得把加载
///    失败传出去。逐个候选路径「记下原因、试下一个、最后抛」照样成立——处理块走到底之后接着看
///    `try` 后面的代码，循环走完那句 `throw` 就是它的去向。
/// 3. **点名接加载异常必须传出去**：任何 `on <加载异常>` 处理块。
/// 4. **兜底子句不得罩住加载入口**：`try` 体引用了会触发加载的入口（拿句柄的工厂、句柄类里其余会
///    触发加载的成员如 `FushiDicts.initializeTyped()` 这类探针，一视同仁），它的裸 `catch` /
///    `on Object` / `on Error` / `on ArgumentError`（`DynamicLibrary.open` 抛的就是它）/ 加载异常的
///    父类型处理块同样必须把加载异常传出去——除非前面已有一个点名加载异常并传出去的子句。要兜别的
///    失败，把会触发加载的那一句放到 `try` 外面。
/// 5. **不靠类型测试分流**：`is <加载异常>` / `is! <加载异常>` / `runtimeType ==`、`!=` 只能是某个
///    `if` 的条件，并且从那个 `if` 起加载异常这条路径一定传出去；`as <加载异常>`、模式匹配、不在
///    `if` 条件里的测试（`final ok = e is! X;`、三目）一律红，没有按字样放行的例外。跨 isolate 的
///    错误信封（`_Failure.of` 认出它、`_Failure.rebuild` 在对面原样重建）也是这条规则下的 finding，
///    按身份登记在 [_registered]。
///
/// **「传出去」怎么判**（[_FlowScope]）：规则 2 / 3 / 4 / 5 用的是同一个判据，全部走控制流，不认
/// 任何「降级的拼写」或「转交的字样」——沿加载异常那条路径一条语句一条语句走，直到函数结束，看它
/// 是不是在每条可能的路径上都以下面两种方式之一收尾：
///
/// - `throw` / `rethrow` / `Error.throwWithStackTrace(`；
/// - 把**这次的异常**交给了别的 isolate / Future / 框架错误通道（一条语句本身就是
///   `<通道>.send(…)` / `<通道>.completeError(…)` / `FlutterError.reportError(…)`，实参提到了异常
///   变量、装着它的变量，或就地构造了加载异常类型），之后不带值地结束（走到函数末尾、`return;`），
///   或返回的正是那条通道（`return completer.future;`）。「提到」只看值：命名实参的标签
///   （`send(error: 'x')` 的 `error:`）不算；实参里又声明了同名变量（闭包形参、集合 `for` 的循环
///   变量）时那个名字指的不是这次的异常，不算；`port?.send(e)` 这类可空调用不保证执行，不算。
///
/// 其余都是没传出去：`return null` / `return false` / `return 0`、置标志位、只记原因、调个 setter、
/// 什么都不做走到函数末尾；`log.send('load failed')`（发的不是它）；转交完再 `return null`（降级值
/// 照样回给了调用方）；`if (cond) rethrow;`（判不出走哪边，两边都得传出去）；循环、`switch`、闭包里
/// 的 `throw` / 转交（不保证执行）；`return` / `break` 之后到不了的 `throw`。条件按三值逻辑算真值
/// （[_LoadPath.thenTaken]）：`e is X == false`、`!(e is X)` 与 `e is! X` 同值，`e is X && strict`
/// 未知。
///
/// **按库分**：一条路径上处理的是「某一个库」的加载失败——`try` 体引用了哪个库的入口（或处理块点名
/// 了哪个库的异常类型、类型测试测的是哪个库的类型），就只有那个库登记的加载异常类型算「测中了」；
/// 别的库的加载异常类型在这条路径上与 `StateError` 一样是不相干的类型。所以
/// `try { FfiFsrsEngine.create(); } catch (e) { if (e is FushiP2pUnavailableError) rethrow; return null; }`
/// 与 `… on FushiP2pUnavailableError { rethrow; } catch (_) { return null; }` 都是 fushi_fsrs 的
/// 降级。`try` 体同时引用了几个库的入口，就每个库各走一遍。
///
/// 确实不该再往外抛的出口（进程 / 启动链的终点：把失败显示成专屏、换成退出码）按身份登记在
/// [_registered]，每条写明理由，只减不增。
///
/// 看不见的：
///
/// - 经闭包参数、接口实例方法、`.then(onError:)` 这类运行期才连上的调用链（例如把「起 P2P 端点」当
///   回调传进串行队列再统一兜底）。那一类靠行为测试钉住，见 `test/sync/server_p2p_lifecycle_test.dart`
///   的「原生库加载失败」组。
/// - 句柄以可空的**形参 / 字段 / 局部变量**出现（`{FushiFsrs? library}`、`static FushiP2p? _default`）。
///   这个写法在全仓有一百多处，几乎全是「没给就用共享实例」（`library ?? FushiFsrs.instance`）和私有
///   缓存槽，与「null = 没加载上」同形，按句法分不开；后者要成立，必须先有一个把加载失败变成 null 的
///   地方，那正是规则 1 / 2 / 4 挡的。
/// - 表达式内部的控制流（`x ?? (throw e)`、`cond ? throw e : null`、`catchError` / `onError` 链）：
///   只看语句。它们只会让守卫更严（没看见的 `throw` 当作没传出去），不会放过降级。
/// - 「通道」按成员名认（`.send` / `.completeError` / `FlutterError.reportError`），不做类型推断：一个
///   恰好有 `send` 方法的对象收到带着异常的实参，也会被当成转交。转交之后再带值返回仍然红，所以这
///   只影响不返回值的函数（`telemetry.send(e); gReady = false;` 看不出来）；先取 tear-off 再在 `try`
///   里调（`final make = X.load; try { make(); }`）同样看不见。
/// - 「带着这次的异常」按名字认：实参里把异常变量名当值用了就算，不追它是不是真的被送了出去
///   （`port.send(e == null)` 也算带着）；映射字面量里排在逗号后面的键（`{'k': 1, e: 2}`）与命名
///   实参的标签同形，按标签算（偏严）。
/// - 「按库分」的粒度是库，不是类型：一个库登记了几种加载异常类型时，测中 / 点名其中一种就算测中了
///   这个库的加载失败。类型别名（`typedef Gone = XUnavailableError;`）不展开——用别名做的类型测试
///   认不出来。
/// - 带标签的跳转（`continue outer;`）按最近的循环算。
/// - `Future<句柄?>` 这类包在泛型里的可空出口规则 1 不认；它要构成降级仍得先过规则 2 / 4。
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
    expect(scan.errorTypes, contains('NativeLibraryUnavailableError'));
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

  test('五条规则：没登记的 finding 为零', () {
    final List<String> fresh = <String>[
      for (final _Finding f in scan.findings)
        if (!_registered.containsKey(f.identity)) '$f',
    ];
    expect(fresh, isEmpty, reason: fresh.join('\n'));
  });

  test('登记只减不增：每条登记恰好对上一个现存的 finding，总数不超过上限', () {
    final Map<String, int> counts = <String, int>{};
    for (final _Finding f in scan.findings) {
      counts[f.identity] = (counts[f.identity] ?? 0) + 1;
    }
    for (final MapEntry<String, String> e in _registered.entries) {
      expect(
        counts[e.key] ?? 0,
        1,
        reason:
            '登记项 ${e.key}（${e.value}）现在对上 ${counts[e.key] ?? 0} 个处理块：'
            '0 个 = 已经收掉或换了写法，删掉这一行并把 _registeredCeiling 调小；'
            '多于 1 个 = 同一个入口又多了一处兜底，按规则改掉。',
      );
    }
    expect(
      _registered.length,
      _registeredCeiling,
      reason: '登记表只减不增：删了登记项就把 _registeredCeiling 一起调小；要加登记项先过拍板台。',
    );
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
              '    if (e is NativeLibraryUnavailableError) return false;\n'
              '    rethrow;\n'
              '  }\n'
              '}\n',
        );
        expect(added.map((_Finding f) => f.rule), contains(5));
      },
    );

    test('(d) 绑定文件之外 on NativeLibraryUnavailableError → null', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/diagnostics/status_monitor.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nString? srsNoteOrNull(String? Function() probe) {\n'
            '  try {\n'
            '    return probe();\n'
            '  } on NativeLibraryUnavailableError {\n'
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

    test('(g) 处理块里有 rethrow，但加载异常那条路径走的是 return null', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/srs/srs_providers.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nObject? srsKernelOrNull() {\n'
            '  try {\n'
            '    return FfiFsrsEngine.create();\n'
            '  } catch (e) {\n'
            '    if (e is StateError) rethrow;\n'
            '    return null;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => f.rule), contains(4));
    });

    test('(h) 探针失败只置标志位、记原因（不 return）', () {
      final List<_Finding> added = mutate(
        'packages/fushi_server/lib/src/headless_host.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nbool gDictsReady = true;\n'
            'String? gDictsWhy;\n'
            'void probeDicts() {\n'
            '  try {\n'
            '    FushiDicts.initializeTyped();\n'
            '  } catch (e) {\n'
            '    gDictsReady = false;\n'
            '    gDictsWhy = e.toString();\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => f.rule), contains(4));
    });

    test('(i) 用 runtimeType 比较代替 is 分流', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/media/music/analysis/music_audio_analysis_service.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nbool nativeAnalysisReady2(void Function() probe) {\n'
            '  try {\n'
            '    probe();\n'
            '    return true;\n'
            '  } catch (e) {\n'
            '    if (e.runtimeType == NativeLibraryUnavailableError) return false;\n'
            '    rethrow;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '5 runtimeType == NativeLibraryUnavailableError',
      ]);
    });

    test('(j) 发一句固定的话（.send 字样）再 return null', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/srs/srs_providers.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nObject? srsKernelOrLogged(dynamic log) {\n'
            '  try {\n'
            '    return FfiFsrsEngine.create();\n'
            '  } catch (e) {\n'
            "    log.send('kernel load failed');\n"
            '    return null;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 FfiFsrsEngine.create',
      ]);
    });

    test('(k) 真的把异常转交了，却照样 return null', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/srs/srs_providers.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nObject? srsKernelOrReported(dynamic done) {\n'
            '  try {\n'
            '    return FfiFsrsEngine.create();\n'
            '  } catch (e, st) {\n'
            '    done.completeError(e, st);\n'
            '    return null;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 FfiFsrsEngine.create',
      ]);
    });

    test('(l) 探针失败只记原因 / 调 setter / 置枚举状态（没有一个布尔常量）', () {
      // 五种出口各写一个探针，一次变异里一起加（每次变异都要全仓重扫）。
      const List<String> degrades = <String>[
        'gDictsWhy = e.toString();',
        'setDictsReady(false);',
        'gDictsState = DictsState.unavailable;',
        'gDictsReady = !true;',
        'return;',
      ];
      final List<_Finding> added = mutate(
        'packages/fushi_server/lib/src/headless_host.dart',
        RegExp(r'$'),
        (Match m) => <String>[
          for (final (int i, String degrade) in degrades.indexed)
            '\nvoid probeDictsQuietly$i(void Function(bool) setDictsReady) {\n'
                '  try {\n'
                '    FushiDicts.initializeTyped();\n'
                '  } catch (e) {\n'
                '    $degrade\n'
                '  }\n'
                '}\n',
        ].join(),
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        for (final String _ in degrades)
          '4 catch 罩住 FushiDicts.initializeTyped',
      ]);
    });

    test('(m) 类型测试与布尔常量比较（== false）代替 is!', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/media/music/analysis/music_audio_analysis_service.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nbool nativeAnalysisReady3(void Function() probe) {\n'
            '  try {\n'
            '    probe();\n'
            '    return true;\n'
            '  } catch (e) {\n'
            '    if (e is NativeLibraryUnavailableError == false) rethrow;\n'
            '    return false;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '5 is NativeLibraryUnavailableError',
      ]);
    });

    test('(n) 点名处理块里重新构造同一类型（不交给任何通道）再 return false', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/diagnostics/status_monitor.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nObject? gLastSrsFailure;\n'
            'bool srsReady(void Function() probe) {\n'
            '  try {\n'
            '    probe();\n'
            '    return true;\n'
            '  } on NativeLibraryUnavailableError {\n'
            "    gLastSrsFailure = NativeLibraryUnavailableError('fushi_fsrs', 'gone');\n"
            '    return false;\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '3 on NativeLibraryUnavailableError',
      ]);
    });

    test('(o) 把词典类型探测放回「这一本改判失败」的兜底里', () {
      // 旧写法：探测在 try 里、兜底是 catch-all（加载失败的 Error 也被改判成「这一本失败」）。
      // 现在的兜底是 on Exception、接不住加载失败，两样都放回去才是旧写法。
      final List<_Finding> added = mutate(
        'fushi/lib/src/models/app_model.dart',
        RegExp(
          r'final int mask = FushiDicts\.probeDictContent\(probeDir\);\s*try \{'
          r'([\s\S]*?)\} on Exception catch \(e, stack\) \{',
        ),
        (Match m) =>
            'try {\n'
            '          final int mask = FushiDicts.probeDictContent(probeDir);'
            '${m[1]}} catch (e, stack) {',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 FushiDicts.probeDictContent',
      ]);
    });

    test('(o2) AppModel 里另起一个兜底 try、只经本类装载步骤触发加载（BUG-5773）', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/models/app_model.dart',
        RegExp(
          r'Future<void> _runInitialisation\(_InitOutlet outlet\) async \{',
        ),
        (Match m) =>
            'Future<void> _fakePopupInit() async {\n'
            '    try {\n'
            '      await _initialiseDictionaryPopupSteps();\n'
            '    } catch (_) {}\n'
            '  }\n'
            '  ${m[0]}',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 AppModel._initialiseDictionaryPopupSteps',
      ]);
    });

    test('(p) 按类型分流的类里另有一处构造同一类型（没有「错误信封」字样豁免）', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/diagnostics/status_monitor.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nclass SrsGate {\n'
            '  static bool ready(void Function() probe) {\n'
            '    try {\n'
            '      probe();\n'
            '      return true;\n'
            '    } catch (e) {\n'
            '      if (e is NativeLibraryUnavailableError) return false;\n'
            '      rethrow;\n'
            '    }\n'
            '  }\n'
            "  static Never fail() => throw NativeLibraryUnavailableError('fushi_fsrs', 'gone');\n"
            '}\n',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '5 is NativeLibraryUnavailableError',
      ]);
    });

    test('(q) 「转交」交出去的不是这次的异常：标签同名 / 可空调用 / 闭包形参遮蔽', () {
      const List<String> fakes = <String>[
        // 发的是固定文案，只是命名实参的标签恰好与 catch 变量同名。
        "reporter.send(error: 'dicts unavailable');",
        // port 为 null 时什么都没发。
        'port?.send(error);',
        // 闭包形参遮蔽了 catch 变量，发出去的是一串数。
        'reporter.send(xs.map((error) => error + 1).toList());',
      ];
      final List<_Finding> added = mutate(
        'packages/fushi_server/lib/src/headless_host.dart',
        RegExp(r'$'),
        (Match m) => <String>[
          for (final (int i, String fake) in fakes.indexed)
            '\nvoid probeDictsFake$i(dynamic reporter, SendPort? port, List<int> xs) {\n'
                '  try {\n'
                '    FushiDicts.initializeTyped();\n'
                '  } catch (error) {\n'
                '    $fake\n'
                '  }\n'
                '}\n',
        ].join(),
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        for (final String _ in fakes) '4 catch 罩住 FushiDicts.initializeTyped',
      ]);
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
        '4 catch 罩住 FushiDemo.load',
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

    test('「接着抛」看的是加载异常那条路径，不是处理块里有没有 throw 字样', () {
      // 每个函数一种「块里出现了 throw / rethrow，加载异常却没传出去」的写法。
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
Object? otherTypeRethrown() {
  try {
    return FushiDemo.load();
  } catch (e) {
    if (e is StateError) rethrow;
    return null;
  }
}
Object? loadErrorExcluded() {
  try {
    return FushiDemo.load();
  } catch (e) {
    if (e is! FushiDemoUnavailableError) rethrow;
    return null;
  }
}
Object? unknownCondition(bool strict) {
  try {
    return FushiDemo.load();
  } catch (e) {
    if (strict) rethrow;
  }
  return null;
}
Object? throwInClosure(void Function(void Function()) later) {
  try {
    return FushiDemo.load();
  } catch (e) {
    later(() => throw e);
  }
  return null;
}
Object? throwInLoop(List<Object> seen) {
  try {
    return FushiDemo.load();
  } catch (e) {
    for (final Object o in seen) {
      if (identical(o, e)) rethrow;
    }
  }
  return null;
}
Object? unreachableThrow() {
  try {
    return FushiDemo.load();
  } catch (e) {
    return null;
    throw e;
  }
}
bool namedButConditional(bool strict) {
  try {
    FushiDemo.instance;
  } on FushiDemoUnavailableError {
    if (strict) rethrow;
  }
  return false;
}
bool testedButConditional(Object e, bool strict) {
  if (e is FushiDemoUnavailableError) {
    if (strict) throw e;
  }
  return false;
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
        '5 is! FushiDemoUnavailableError',
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
        '3 on FushiDemoUnavailableError',
        '5 is FushiDemoUnavailableError',
      ]);
    });

    test('真的传出去的写法不红：点名测中再抛、每条分支都抛、套一层 try 转交', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
Object? loadErrorRethrown(void Function(Object) log) {
  try {
    return FushiDemo.load();
  } catch (e) {
    if (e is FushiDemoUnavailableError) {
      log(e);
      rethrow;
    }
    return null;
  }
}
Object? everyBranchThrows(bool wrap) {
  try {
    return FushiDemo.load();
  } catch (e, st) {
    if (wrap) {
      Error.throwWithStackTrace(StateError('\$e'), st);
    } else {
      rethrow;
    }
  }
}
void forwardOrForwardText(SendPort reply) {
  try {
    FushiDemo.instance.call();
  } catch (e, st) {
    try {
      reply.send((false, e, st.toString()));
    } on ArgumentError {
      reply.send((false, StateError(e.toString()), st.toString()));
    }
  }
}
void runtimeTypeThenThrow(Object e) {
  if (e.runtimeType == FushiDemoUnavailableError) throw e;
}
''',
      });
      expect(s.findings, isEmpty, reason: s.findings.join('\n'));
    });

    test('降级换出口：置标志位、runtimeType 比较', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart':
            '''
$demoLibrary
class DemoIndex {
  DemoIndex._(this._demo);
  final FushiDemo _demo;
  static void warmUp() {
    FushiDemo.instance.call();
  }
}
''',
        'fushi/lib/src/demo_user.dart': '''
bool gReady = true;
bool gBroken = false;
String? gWhy;
void flagFalse() {
  try {
    DemoIndex.warmUp();
  } catch (e) {
    gReady = false;
    gWhy = e.toString();
  }
}
void flagTrue() {
  try {
    DemoIndex.warmUp();
  } catch (e) {
    gBroken = true;
  }
}
bool viaRuntimeType(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if (e.runtimeType == FushiDemoUnavailableError) return false;
    rethrow;
  }
}
bool viaRuntimeTypeReversed(Object e) =>
    FushiDemoUnavailableError != e.runtimeType;
bool viaRuntimeTypeSwitch(Object e) => switch (e.runtimeType) {
  FushiDemoUnavailableError => false,
  _ => true,
};
bool viaTypedArm(Object e) => switch (e) {
  FushiDemoUnavailableError _ => false,
  _ => true,
};
bool viaOrPattern(Object e) {
  switch (e) {
    case StateError() || FushiDemoUnavailableError():
      return false;
  }
  return true;
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 DemoIndex.warmUp',
        '5 runtimeType == FushiDemoUnavailableError',
        '5 runtimeType != FushiDemoUnavailableError',
        '5 pattern FushiDemoUnavailableError',
        '5 pattern FushiDemoUnavailableError',
        '5 pattern FushiDemoUnavailableError',
      ]);
    });

    test('加载异常的来源：try 体只构造绑定类、处理块换成自己的类型再抛', () {
      // 开库在 try 外、绑符号在构造函数里：这条来源只靠「try 体构造了绑定类」认出来。
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': '''
final class FushiDemoSymbolsMissing extends Error {}
DynamicLibrary _open() => DynamicLibrary.open('fushi_demo.dll');
class FushiDemo {
  FushiDemo._(DynamicLibrary lib) : _run = _bind(lib);
  final int Function(int) _run;
  static int Function(int) _bind(DynamicLibrary lib) => _table(lib).run;
  static FushiDemo wrap(DynamicLibrary lib) {
    try {
      return FushiDemo._(lib);
    } on ArgumentError {
      throw FushiDemoSymbolsMissing();
    }
  }
}
''',
        'fushi/lib/src/demo_user.dart': '''
bool usable(DynamicLibrary lib) {
  try {
    FushiDemo.wrap(lib);
    return true;
  } on FushiDemoSymbolsMissing {
    return false;
  }
}
''',
      });
      expect(s.errorTypes, <String>{'FushiDemoSymbolsMissing'});
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '3 on FushiDemoSymbolsMissing',
      ]);
    });

    const String demoIndex = '''
class DemoIndex {
  DemoIndex._(this._demo);
  final FushiDemo _demo;
  static void warmUp() {
    FushiDemo.instance.call();
  }
}
''';

    test('转交看的是交出去的东西和交完怎么收尾，不是 .send / completeError 字样', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
Object? gLast;
Object? sendsFixedText(dynamic log) {
  try {
    return FushiDemo.load();
  } catch (e) {
    log.send('load failed');
    return null;
  }
}
Object? forwardsThenNull(dynamic done) {
  try {
    return FushiDemo.load();
  } catch (e) {
    done.completeError(e);
    return null;
  }
}
bool namedRebuildThenFalse() {
  try {
    FushiDemo.instance;
    return true;
  } on FushiDemoUnavailableError {
    gLast = FushiDemoUnavailableError();
    return false;
  }
}
void forwardsInClosure(SendPort port, void Function(void Function()) later) {
  try {
    FushiDemo.instance;
  } catch (e) {
    later(() => port.send(e));
  }
}
void forwardsMaybe(SendPort port, bool verbose) {
  try {
    FushiDemo.instance;
  } catch (e) {
    if (verbose) port.send(e);
  }
}
Object? returnsFromLoop(List<Object?> cached) {
  try {
    return FushiDemo.load();
  } catch (e) {
    for (final Object? c in cached) {
      if (c != null) return c;
    }
    rethrow;
  }
}
void carrierOverwritten(SendPort port) {
  Object? body;
  try {
    FushiDemo.instance;
  } catch (e) {
    body = e;
    body = null;
  }
  port.send(body);
}
void forwardsStackOnly(dynamic done) {
  try {
    FushiDemo.instance;
  } catch (e, st) {
    done.completeError(StateError('failed'), st);
  }
}
Object? forwardsThenDerivedValue(dynamic done) {
  try {
    return FushiDemo.load();
  } catch (e) {
    done.completeError(e);
    return done.isCompleted ? null : 1;
  }
}
Object? finallyOverridesRethrow() {
  try {
    return FushiDemo.load();
  } catch (e) {
    rethrow;
  } finally {
    return null;
  }
}
Object? outerFinallyOverridesThrow() {
  try {
    try {
      return FushiDemo.load();
    } catch (e) {
      rethrow;
    }
  } finally {
    return null;
  }
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
        '3 on FushiDemoUnavailableError',
        '4 catch 罩住 FushiDemo.instance',
        '4 catch 罩住 FushiDemo.instance',
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.instance',
        '4 catch 罩住 FushiDemo.instance',
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
      ]);
    });

    test('转交成立的写法不红：通道带着异常、之后不带值结束或返回那条通道', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
Future<int> viaCompleter(Completer<int> done) {
  try {
    FushiDemo.instance;
    done.complete(1);
  } catch (e, st) {
    done.completeError(e, st);
  }
  return done.future;
}
void viaEnvelopeAfterTry(SendPort reply, int id) {
  Object? body;
  try {
    body = FushiDemo.instance.call();
  } on FushiDemoUnavailableError {
    body = _Wire(FushiDemoUnavailableError());
  } on Object catch (e) {
    body = _Wire(e);
  }
  reply.send(<Object?>[id, body]);
}
void viaInterpolation(SendPort port) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port.send('failed: \${e.toString()}');
    return;
  }
}
FushiDemo nextCandidate(List<String> names) {
  for (final String name in names) {
    try {
      return FushiDemo.load();
    } catch (e) {
      continue;
    }
  }
  throw StateError('none of the candidates loaded');
}
void reportThenReturn(Object e) {
  if (e is FushiDemoUnavailableError) {
    FlutterError.reportError(FlutterErrorDetails(exception: e));
    return;
  }
}
void orWithUnknown(Object e, bool quiet) {
  if (!quiet || e is FushiDemoUnavailableError) {
    throw e;
  }
}
''',
      });
      expect(s.findings, isEmpty, reason: s.findings.join('\n'));
    });

    test('加载异常类型在包内声明的父类型算宽类型：点名父类型兜底、按父类型分流照样红', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary.replaceFirst(
          'final class FushiDemoUnavailableError extends Error {}',
          'abstract class DemoLoadFailure extends StateError {\n'
              '  DemoLoadFailure() : super("load");\n'
              '}\n'
              'final class FushiDemoUnavailableError extends DemoLoadFailure {}',
        ),
        'fushi/lib/src/demo_user.dart': '''
bool viaSuperclass() {
  try {
    FushiDemo.instance;
    return true;
  } on DemoLoadFailure {
    return false;
  }
}
bool viaSuperclassTest() {
  try {
    FushiDemo.instance;
    return true;
  } catch (e) {
    if (e is DemoLoadFailure) return false;
    rethrow;
  }
}
''',
      });
      expect(s.errorTypes, contains('FushiDemoUnavailableError'));
      // 加载失败抛的是 FushiDemoUnavailableError，它 `extends DemoLoadFailure`：`on DemoLoadFailure` 接得住
      // 它，`e is DemoLoadFailure` 在加载失败那条路径上为真——两处都把加载失败吞成 false。
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 on DemoLoadFailure 罩住 FushiDemo.instance',
        '4 catch 罩住 FushiDemo.instance',
      ]);
    });

    test('规则 4 对「会触发加载但不是拿句柄」的入口不认降级的拼写：没传出去就红', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart':
            '$demoLibrary$demoIndex',
        'fushi/lib/src/demo_user.dart': '''
enum S { ok, unavailable }
S gState = S.ok;
bool gReady = true;
String? gWhy;
void reasonOnly() {
  try {
    DemoIndex.warmUp();
  } catch (e) {
    gWhy = e.toString();
  }
}
void setterCall(void Function(bool) setReady) {
  try {
    DemoIndex.warmUp();
  } catch (e) {
    setReady(false);
  }
}
void enumState() {
  try {
    DemoIndex.warmUp();
  } catch (e) {
    gState = S.unavailable;
  }
}
void notTrue() {
  try {
    DemoIndex.warmUp();
    gReady = true;
  } catch (e) {
    gReady = !true;
  }
}
void bareReturn() {
  try {
    DemoIndex.warmUp();
  } catch (e) {
    return;
  }
}
int returnsZero() {
  try {
    DemoIndex.warmUp();
    return 1;
  } catch (e) {
    return 0;
  }
}
void emptyHandler() {
  try {
    DemoIndex.warmUp();
  } catch (_) {}
}
void acquireReasonOnly() {
  try {
    FushiDemo.instance;
  } catch (e) {
    gWhy = e.toString();
  }
}
void probeOutsideTheTry(void Function() other) {
  DemoIndex.warmUp();
  try {
    other();
  } catch (e) {
    gWhy = e.toString();
  }
}
void logsAndRethrows(void Function(Object) log) {
  try {
    DemoIndex.warmUp();
  } catch (e) {
    log(e);
    rethrow;
  }
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 FushiDemo.instance',
      ]);
    });

    test('规则 4 沿本库的普通调用方上溯：会触发加载的语句挪进 helper（含 part 文件）照样红（BUG-5773）', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart':
            '$demoLibrary$demoIndex',
        'fushi/lib/src/demo_user.dart': '''
part 'demo_user_part.dart';
void _warm() {
  DemoIndex.warmUp();
}
Future<void> _steps() async {
  _warm();
}
void publicSteps() {
  DemoIndex.warmUp();
}
Future<void> swallowsViaHelper() async {
  try {
    await _steps();
  } catch (e) {
    return;
  }
}
Future<void> passesViaHelper(void Function(Object) log) async {
  try {
    await _steps();
  } catch (e) {
    log(e);
    rethrow;
  }
}
class Host {
  void _acquire() {
    FushiDemo.instance;
  }
  void _run() => _acquire();
  void start() {
    try {
      _run();
    } catch (_) {}
  }
}
''',
        // part 文件与主文件同属一个库：主文件的私有 helper 在这里照样可见。
        'fushi/lib/src/demo_user_part.dart': '''
part of 'demo_user.dart';
void swallowsInPart() {
  try {
    _steps();
  } catch (_) {}
}
''',
        // 别的库里同名的私有函数不是那一个：私有名不跨库。
        'fushi/lib/src/demo_stranger.dart': '''
Future<void> _steps() async {}
void strangerOk() {
  try {
    _steps();
  } catch (_) {}
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 _steps',
        '4 catch 罩住 Host._run',
        '4 catch 罩住 _steps',
      ]);
      expect(
        s.findings.map((_Finding f) => f.file).toSet(),
        isNot(contains('fushi/lib/src/demo_stranger.dart')),
      );
      // 只给规则 4 用：普通调用方不变成加载入口。
      expect(s.entryKeys, isNot(contains('_steps')));
      expect(s.reach.keys, isNot(contains('Host._run')));
    });

    test(
      '规则 4 沿跨库的公开转手上溯：别的库里罩住公开 helper（直接 / 隔两层）照样红',
      () {
        final _Scan s = run(<String, String>{
          'packages/fushi_demo/lib/src/demo_library.dart':
              '$demoLibrary$demoIndex',
          'fushi/lib/src/demo_user.dart': '''
void publicSteps() {
  DemoIndex.warmUp();
}
''',
          'fushi/lib/src/demo_other.dart': '''
void viaOtherFile() {
  try {
    publicSteps();
  } catch (_) {}
}
void viaTwoHops() {
  try {
    hopTwo();
  } catch (_) {}
}
''',
          'fushi/lib/src/demo_hop_one.dart': '''
void hopOne() => publicSteps();
''',
          'fushi/lib/src/demo_hop_two.dart': '''
void hopTwo() {
  hopOne();
}
''',
        });
        expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
          '4 catch 罩住 publicSteps',
          '4 catch 罩住 hopTwo',
        ]);
      },
      // 全仓求公开名不动点会多出约三百处兜底：要不要让每个高层兜底都给加载失败让路是取舍，
      // 等拍板台 design-native-always-rule4-cross-library。拍了「做」就去掉 skip、把闭包放到全仓。
      skip: '待拍板 design-native-always-rule4-cross-library',
    );

    test('规则 5 按条件的真值走：与布尔常量比较、取反、&& / || 都算进去', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
bool eqFalse(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if (e is FushiDemoUnavailableError == false) rethrow;
    return false;
  }
}
bool neTrue(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if ((e is FushiDemoUnavailableError) != true) rethrow;
    return false;
  }
}
bool notParen(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if (!(e is FushiDemoUnavailableError)) rethrow;
    return false;
  }
}
bool andFlag(void Function() f, bool strict) {
  try {
    f();
    return true;
  } catch (e) {
    if (e is FushiDemoUnavailableError && strict) rethrow;
    return false;
  }
}
bool flagAnd(void Function() f, bool strict) {
  try {
    f();
    return true;
  } catch (e) {
    if (strict && e is FushiDemoUnavailableError) throw e;
    return false;
  }
}
bool runtimeNotEqual(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if (e.runtimeType != FushiDemoUnavailableError) rethrow;
    return false;
  }
}
bool eqTrueRethrows(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if (e is FushiDemoUnavailableError == true) rethrow;
    return false;
  }
}
bool othersReturnFalse(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if (e is! FushiDemoUnavailableError) return false;
    rethrow;
  }
}
bool neFalseRethrows(void Function() f) {
  try {
    f();
    return true;
  } catch (e) {
    if ((e is FushiDemoUnavailableError) != false) {
      rethrow;
    }
    return false;
  }
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '5 is FushiDemoUnavailableError',
        '5 is FushiDemoUnavailableError',
        '5 is FushiDemoUnavailableError',
        '5 is FushiDemoUnavailableError',
        '5 is FushiDemoUnavailableError',
        '5 runtimeType != FushiDemoUnavailableError',
      ]);
    });

    test('规则 5 没有字样豁免：同一个类里另外构造 / 重建同一类型，类型测试与模式照样红', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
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
class DemoGate {
  static bool ready(void Function() probe) {
    try {
      probe();
      return true;
    } catch (e) {
      if (e is FushiDemoUnavailableError) return false;
      rethrow;
    }
  }
  static Never fail() => throw FushiDemoUnavailableError();
}
class DemoGate2 {
  static bool ready(Object e) => switch (e) {
    FushiDemoUnavailableError() => false,
    _ => true,
  };
  static Never fail() => throw FushiDemoUnavailableError();
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '5 is FushiDemoUnavailableError',
        '5 pattern FushiDemoUnavailableError',
        '5 is FushiDemoUnavailableError',
        '5 pattern FushiDemoUnavailableError',
      ]);
    });

    test('「带着这次的异常」只看值：标签同名、可空调用、同名变量遮蔽都不算转交', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
void labelOnly(dynamic reporter) {
  try {
    FushiDemo.instance;
  } catch (error) {
    reporter.send(error: 'demo unavailable');
  }
}
void labelSecond(dynamic reporter) {
  try {
    FushiDemo.instance;
  } catch (error) {
    reporter.send(code: 1, error: 'demo unavailable');
  }
}
void labelInRecord(dynamic done) {
  try {
    FushiDemo.instance;
  } catch (error) {
    done.completeError((error: 'demo unavailable', code: 1));
  }
}
void nullableChannel(SendPort? port) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port?.send(e);
  }
}
void nullableChain(dynamic host) {
  try {
    FushiDemo.instance;
  } catch (e) {
    host.port?.send(e);
  }
}
void shadowedByClosure(SendPort port, List<int> xs) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port.send(xs.map((e) => e + 1).toList());
  }
}
void shadowedByTypedClosure(SendPort port, List<int> xs) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port.send(xs.map((int e) {
      return e + 1;
    }).toList());
  }
}
void shadowedByCollectionFor(SendPort port, List<int> xs) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port.send(<int>[for (final int e in xs) e + 1]);
  }
}
void shadowedCarrier(SendPort port, List<int> xs) {
  try {
    FushiDemo.instance;
  } catch (e) {
    final List<int> env = xs.map((e) => e + 1).toList();
    port.send(env);
  }
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        for (int i = 0; i < 9; i++) '4 catch 罩住 FushiDemo.instance',
      ]);
    });

    test('把异常当值交出去的写法不红：命名实参的值、三目、别的名字的闭包形参、非空断言', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
void namedValue(dynamic reporter) {
  try {
    FushiDemo.instance;
  } catch (error) {
    reporter.send(error: error);
  }
}
void ternaryValue(SendPort port, bool wrap) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port.send(wrap ? e : e.toString());
  }
}
void closureOtherName(SendPort port, List<int> xs) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port.send(xs.map((int x) => '\$x: \$e').toList());
  }
}
void switchOnIt(SendPort port) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port.send(switch (e) {
      StateError() => 'state: \$e',
      _ => e.toString(),
    });
  }
}
void nonNullAsserted(SendPort? port) {
  try {
    FushiDemo.instance;
  } catch (e) {
    port!.send(e);
  }
}
''',
      });
      expect(s.findings, isEmpty, reason: s.findings.join('\n'));
    });

    test('「传出去」按库分：别的库的加载异常类型洗不白本库的降级', () {
      const String otherLibrary = '''
final class FushiOtherUnavailableError extends Error {}
class FushiOther {
  FushiOther._(this._lib);
  final DynamicLibrary _lib;
  static FushiOther load() {
    try {
      return FushiOther._(DynamicLibrary.open('fushi_other.dll'));
    } on ArgumentError {
      throw FushiOtherUnavailableError();
    }
  }
}
''';
      _Scan runBoth(String user) => _Scan.of(
        const <_AlwaysCrate>[
          crate,
          _AlwaysCrate('fushi_other', 'packages/fushi_other', <String>{
            'fushi_other.dll',
          }),
        ],
        <String, _Parsed>{
          for (final MapEntry<String, String> e in <String, String>{
            'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
            'packages/fushi_other/lib/src/other_library.dart': otherLibrary,
            'fushi/lib/src/demo_user.dart': user,
          }.entries)
            e.key: _Parsed.of(e.key, e.value),
        },
      );

      final _Scan red = runBoth('''
Object? otherTypeTested() {
  try {
    return FushiDemo.load();
  } catch (e) {
    if (e is FushiOtherUnavailableError) rethrow;
    return null;
  }
}
Object? otherTypeNamed() {
  try {
    return FushiDemo.load();
  } on FushiOtherUnavailableError {
    rethrow;
  } catch (_) {
    return null;
  }
}
Object? bothTouchedOneNamed() {
  try {
    FushiOther.load();
    return FushiDemo.load();
  } on FushiOtherUnavailableError {
    rethrow;
  } catch (_) {
    return null;
  }
}
Object? bothTouchedOneTested() {
  try {
    FushiDemo.load();
    return FushiOther.load();
  } catch (e) {
    if (e is! FushiDemoUnavailableError) return null;
    rethrow;
  }
}
void otherTypeBuilt(SendPort port) {
  try {
    FushiDemo.load();
  } catch (_) {
    port.send(FushiOtherUnavailableError());
  }
}
''');
      expect(red.errorTypes, <String>{
        'FushiDemoUnavailableError',
        'FushiOtherUnavailableError',
      });
      expect(red.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiDemo.load',
        '4 catch 罩住 FushiOther.load',
        '4 catch 罩住 FushiDemo.load',
      ]);

      final _Scan clean = runBoth('''
Object ownTypeNamed() {
  try {
    return FushiDemo.load();
  } on FushiDemoUnavailableError {
    rethrow;
  } catch (_) {
    return 0;
  }
}
Object ownTypeTested() {
  try {
    return FushiDemo.load();
  } catch (e) {
    if (e is FushiDemoUnavailableError) rethrow;
    return 0;
  }
}
Object bothNamed() {
  try {
    FushiOther.load();
    return FushiDemo.load();
  } on FushiDemoUnavailableError {
    rethrow;
  } on FushiOtherUnavailableError {
    rethrow;
  } catch (_) {
    return 0;
  }
}
Object bothTested() {
  try {
    FushiOther.load();
    return FushiDemo.load();
  } catch (e) {
    if (e is FushiDemoUnavailableError || e is FushiOtherUnavailableError) {
      rethrow;
    }
    return 0;
  }
}
void ownTypeBuilt(SendPort port) {
  try {
    FushiDemo.load();
  } catch (_) {
    port.send(FushiDemoUnavailableError());
  }
}
''');
      expect(clean.findings, isEmpty, reason: clean.findings.join('\n'));
    });

    test('条件的真值表（加载异常在变量 e 里）', () {
      final _LoadPath path = _LoadPath(
        variable: 'e',
        loadTypes: <String>{'XUnavailable'},
        wideTypes: <String>{'Object', 'Error'},
      );
      expect(
        <String, bool?>{
          for (final String c in const <String>[
            'e is XUnavailable',
            'e is! XUnavailable',
            'e is StateError',
            'e is Error',
            'other is XUnavailable',
            'e is XUnavailable == false',
            'false != (e is XUnavailable)',
            '!(e is! XUnavailable)',
            'e.runtimeType == XUnavailable',
            'XUnavailable != e.runtimeType',
            'e is XUnavailable && strict',
            'e is! XUnavailable && strict',
            'strict || e is XUnavailable',
            'strict || e is StateError',
            '(e is XUnavailable || strict) == false',
            'strict ? e is XUnavailable : true',
          ])
            c: path.thenTaken(c),
        },
        <String, bool?>{
          'e is XUnavailable': true,
          'e is! XUnavailable': false,
          'e is StateError': false,
          'e is Error': null,
          'other is XUnavailable': null,
          'e is XUnavailable == false': false,
          'false != (e is XUnavailable)': true,
          '!(e is! XUnavailable)': true,
          'e.runtimeType == XUnavailable': true,
          'XUnavailable != e.runtimeType': false,
          'e is XUnavailable && strict': null,
          'e is! XUnavailable && strict': false,
          'strict || e is XUnavailable': true,
          'strict || e is StateError': null,
          '(e is XUnavailable || strict) == false': false,
          'strict ? e is XUnavailable : true': null,
        },
      );
    });
  });
}

/// 登记在案的 finding：身份（规则|文件|内容，见 [_Finding.identity]）→ 理由。只减不增——每条登记必须
/// 恰好对上一个现存的处理块，总数不超过 [_registeredCeiling]（见上面「登记只减不增」）。
///
/// 表里没有遗留。拍板台 `design-arch-b1-native-no-fallback-rest` 的三处（SRS 排程内核、fushi_aacs
/// 加载点、服务端词典宿主）都已收掉：fushidicts 成了主机测试库（登记表 `host_test_lib`）之后，
/// `ServerDictionaryHost.start` 加载失败直接抛（`NativeLibraryUnavailableError`），`available` /
/// `unavailableReason` 与 admin / WebUI 的词典可用性契约一并删了。新增条目必须先过拍板台。
///
/// `AppModel` 初始化总出口随三条初始化入口共用唯一失败边界 `_runInitialisation`（PR #4738）：兜底 `try` 体只调本类的
/// 装载步骤、不再直接引用加载入口，规则 4 沿普通调用方上溯（[_Scan.of] 的 `triggerBy`，BUG-5773）认出它，
/// 按新的身份（罩住的是 `AppModel._initialiseOnce`）登记。
///
/// 前三条是**加载失败的终点**：处理块所在的函数就是进程 / 启动链的最外层出口，失败在那里
/// 变成用户看得见的终态（专屏、失败遮罩、非零退出码），程序没有带着「没加载上」继续跑，再往外抛只会
/// 落到没人接的 zone。每条的理由写在表里。它们被登记而不是被规则放行：守卫认不出「这个函数是终点」，
/// 所以由身份（规则|文件|处理块罩住的入口）逐条点名，同一个入口多一处兜底、或换一个入口，都会对不上。
///
/// 最后两条是**跨 isolate 的错误信封**：worker isolate 里接到的异常对象不一定能过 `SendPort`，
/// `_Failure.of` 把它拆成可发送的字段（其中一位记「这是加载失败」），主 isolate 的
/// `_Failure.rebuild` 按那一位原样重建同一类型再抛给调用方。认出类型是为了在对面重建它，不是为了
/// 走另一条路——但「认出来、存成一个标志」在句法上与分流同形，规则 5 不为它开字样豁免，按身份登记：
/// 同一个文件里再多一处同样的类型测试就对不上。
const Map<String, String> _registered = <String, String>{
  '4|fushi/lib/src/models/app_model.dart|catch 罩住 AppModel._initialiseOnce':
      '终点：三条初始化入口共用的唯一失败边界 _runInitialisation。调用方是启动流程本身（main 早已 runApp），'
      '任何失败——含原生库加载失败——都交给 @failureOutlet _recordInitFailure：主进程落专屏 / 「初始化失败」屏，'
      ':popup 与复习写入宿主记进 initError；_isInitialised 保持 false，不拿默认值往下跑，再抛没有人接',
  '4|fushi/lib/src/sync/sync_settings_schema/data_root.part.dart|catch 罩住 FushiDicts.withMappingsReleased':
      '终点：数据根迁移的失败出口。此时资源已全部关闭（_isInitialised=false），本进程无法原地恢复，'
      '任何失败都记 fatal 日志并切到要求重启的失败遮罩，返回 DataRootMigrationRunOutcome.failed；'
      '继续抛会跳过遮罩，留下一个关了库却还在跑的界面',
  '3|packages/fushi_server/lib/src/commands/dict_commands.dart|on NativeLibraryUnavailableError':
      '终点：fushi_server `dict add` 命令的出口。导入前先探一次原生库，加载失败（唯一加载器抛的 '
      'NativeLibraryUnavailableError）= 命令失败：stderr 写加载器的逐候选原因与修法、进程以 69'
      '（EX_UNAVAILABLE）退出，没有导入半截也没有继续跑',
  '5|packages/fushi_rwkv/lib/src/rwkv_sched.dart|is NativeLibraryUnavailableError':
      '错误信封：排程 worker isolate 的 _Failure.of 把异常拆成（是否加载失败, 文案）发回主 isolate，'
      '_Failure.rebuild 按那一位重建 NativeLibraryUnavailableError 再抛给调用方；加载失败照样到达调用方，'
      '只是换了个 isolate',
  '5|packages/fushi_rwkv/lib/src/rwkv_worker.dart|pattern NativeLibraryUnavailableError':
      '错误信封：推理 worker isolate 的 _Failure.of 用 switch 把异常拆成（kind, code, 文案），'
      'kind=1 即加载失败，_Failure.rebuild 在主 isolate 重建 NativeLibraryUnavailableError 再抛给调用方',
};

/// [_registered] 的条数上限。只许调小。
const int _registeredCeiling = 5;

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
  _Handler(
    this.clause,
    this.type,
    this.variable,
    this.bodyStart,
    this.bodyEnd,
    this.offset,
  );

  /// `on X` / `catch`。
  final String clause;

  /// `on` 后面的类型；裸 `catch` 为 null。
  final String? type;

  /// `catch (e)` 的异常变量名；没写 `catch` 为 null。
  final String? variable;

  /// 处理块内容在文件里的下标范围 `[bodyStart, bodyEnd)`（[bodyEnd] 是它的 `}`）。
  final int bodyStart;
  final int bodyEnd;
  final int offset;
}

final class _Try {
  _Try(this.offset, this.bodyStart, this.bodyEnd, this.handlers);

  final int offset;

  /// `try` 体内容在文件里的下标范围 `[bodyStart, bodyEnd)`。
  final int bodyStart;
  final int bodyEnd;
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
  _Container(this.name, this.start, this.end);

  final String name;

  /// 类体在文件里的下标范围。
  final int start;
  final int end;
}

/// 一个文件的结构：掩码后的源码、声明、类范围、每个 `try`。
final class _Parsed {
  _Parsed._(this.file, this._source, this.code, this.withStrings);

  factory _Parsed.of(String file, String source) {
    final _Parsed out = _Parsed._(
      file,
      source,
      maskCommentsAndStrings(source),
      maskComments(source),
    );
    if (out.code.length != out.withStrings.length ||
        out.code.length != source.length) {
      throw StateError('$file: 掩码与原文不等长，下标对不上');
    }
    try {
      out._collect(out.code, 0, null);
      out.tries.addAll(_tryBlocks(out.code));
    } on StateError catch (e) {
      throw StateError('$file: ${e.message}');
    }
    return out;
  }

  final String file;
  final String _source;

  /// 语法树（未解析 AST，下标与 [code] 一致）：类型测试、模式、返回类型、超类型子句按节点认，
  /// 不拿正则从源码原文里抠（`regex_declaration_body_guard_test.dart`）。
  late final CompilationUnit ast = parseString(
    content: _source,
    throwIfDiagnostics: false,
  ).unit;

  /// 顶层类型声明（class / mixin / enum / extension type）的 `extends` / `with` / `implements`
  /// 子句里提到的类型名（含泛型实参），按声明名键。
  late final Map<String, List<String>> supertypes = <String, List<String>>{
    for (final CompilationUnitMember d in ast.declarations)
      if (_supertypeClauses(d) case (final String name, final List<AstNode> cs))
        name: <String>[
          for (final AstNode clause in cs)
            for (final NamedType t in _nodesOf<NamedType>(clause))
              t.name.lexeme,
        ],
  };

  /// 注释与串内容都抹掉（结构扫描用）。
  final String code;

  /// 只抹注释（认产物名用）。
  final String withStrings;
  final List<_Unit> units = <_Unit>[];
  final List<_Container> containers = <_Container>[];
  final List<_Try> tries = <_Try>[];

  /// 本文件用 `part '…'` 并进本库的文件（仓库相对路径）。
  late final List<String> parts = <String>[
    for (final RegExpMatch m in _partDirective.allMatches(withStrings))
      _resolveDartUri(file, m[1]!),
  ];

  /// 出现过的全部标识符（粗筛用：没出现某个名字的文件不必拿它的正则去扫）。
  late final Set<String> identifiers = <String>{
    for (final RegExpMatch m in _identifier.allMatches(code)) m[0]!,
  };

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
            _Container(name, base + start + brace, base + start + close),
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

/// 开库：直接 `DynamicLibrary.open/process`，或经唯一加载器按 spec 加载
/// （`NativeLibraryLoader.load/instance/tryLoad`，packages/fushi_ffi_view）。
final RegExp _dynamicLibrary = RegExp(
  r'\bDynamicLibrary\s*\.\s*(open|process)\s*\('
  r'|\bNativeLibraryLoader\s*\.\s*(load|instance|tryLoad)\s*\(',
);
final RegExp _dynamicLibraryToken = RegExp(
  r'\b(?:DynamicLibrary|LoadedNativeLibrary|NativeLibraryLoader)\b',
);

/// 唯一加载器抛的加载异常（packages/fushi_ffi_view，所有第一方库共用一个类型）：经加载器开库的
/// 绑定文件不再自己声明加载异常，这个类型算进每个有绑定文件的库。
const Set<String> _sharedLoadErrors = <String>{'NativeLibraryUnavailableError'};

/// 绑定文件经唯一加载器开库（见 [_sharedLoadErrors]）。
final RegExp _viaSharedLoader = RegExp(r'\bNativeLibraryLoader\s*\.');

/// 「开库 / 绑符号」的成员：调 `DynamicLibrary.open/process`，或向库要符号。
final RegExp _loadsOrBinds = RegExp(
  r'\bDynamicLibrary\s*\.\s*(?:open|process)\s*\('
  r'|\bNativeLibraryLoader\s*\.\s*(?:load|instance|tryLoad)\s*\('
  r'|\.\s*lookup(?:Function)?\s*<'
  r'|\bprovidesSymbol\s*\(',
);
final RegExp _throwsType = RegExp(r'\bthrow\s+([A-Z]\w*)\s*[.(]');

final RegExp _throwsNow = RegExp(
  r'(?:rethrow\b|throw\b|Error\s*\.\s*throwWithStackTrace\s*\()',
);
final RegExp _returns = RegExp(r'return\b');
final RegExp _breaks = RegExp(r'break\b');
final RegExp _continues = RegExp(r'continue\b');
final RegExp _caseLabel = RegExp(r'(?:case\b|default\s*:)');
final RegExp _flowKeyword = RegExp(
  r'(?:(if|while|switch|do|try)\b|((?:await\s+)?for)\b)',
);
final RegExp _elseKeyword = RegExp(r'else\b');
final RegExp _doTail = RegExp(r'\s*while\s*\(');
final RegExp _tryTail = RegExp(
  r'\s*(?:on\s+[^{;]+?|catch\s*\([^)]*\)|finally)\s*(?=\{)',
);
final RegExp _onTypeAtEnd = RegExp(
  r'\bon\s+[A-Za-z_][\w.]*(?:<[^{};()]*>)?\??$',
);

/// 语句开头的一次调用：`<接收者链>.<成员>(`（前面可以有 `await`）。
final RegExp _callAtStart = RegExp(
  r'(?:await\s+)?([A-Za-z_$][\w$]*(?:\s*[?!]?\s*\.\s*[A-Za-z_$][\w$]*)*)\s*\(',
);

/// 语句开头的一次赋值 / 带初始化式的局部变量声明：`name = …`、`final T name = …`。
final RegExp _assignmentAtStart = RegExp(
  r'(?:(?:late\s+)?(?:final|var|const)\s+)?'
  r'(?:[A-Za-z_][\w.]*(?:<[^=;(){}]*>)?\??\s+)?'
  r'([A-Za-z_$][\w$]*)\s*=(?![=>])',
);

/// 把错误交给别的 isolate / Future / 框架错误通道的成员（不是 `throw`，但失败照样到得了对面）。
/// 调用本身只说明「有这么个通道」；交出去的是不是这次的加载异常，看实参（[_LoadPath.carries]）。
const Set<String> _forwardingMembers = <String>{'send', 'completeError'};
const String _frameworkErrorChannel = 'FlutterError.reportError';

/// 加载异常这条路径走到某处时的去向。
enum _Flow {
  /// 传出去了：`throw` / `rethrow`，或已转交到错误通道后不带值地结束。
  passes,

  /// 没传出去：带着一个值（或什么都没转交）正常返回了。
  swallows,

  /// 走完了，接着执行后面的语句。
  falls,

  /// `break`：跳到最近的循环 / `switch` 之后。
  breaks,

  /// `continue`：回到最近的循环。
  continues,
}

/// 一条路径上的转交状态：已经把加载异常交给了哪些通道（接收者，换行分隔；null = 还没转交），
/// 以及异常变量之外还有哪些局部变量 / 字段装着它（换行分隔）。
typedef _State = ({String? channels, String carriers});
const _State _start = (channels: null, carriers: '');

/// 一条路径的去向与走到那里时的转交状态。
typedef _Out = (_Flow, _State);

/// 判断去向时的口径：正在处理的是一个加载异常，它在变量 [variable] 里。
final class _LoadPath {
  _LoadPath({
    required this.variable,
    required this.loadTypes,
    required this.wideTypes,
  }) : _constructsLoadType = loadTypes.isEmpty
           ? RegExp(r'(?!)')
           : RegExp('\\b(?:${loadTypes.map(RegExp.escape).join('|')})\\s*[.(]');

  /// 异常变量名（`catch (e)` 的 `e`、`if (e is X)` 的 `e`）；不知道 = null，所有条件都按
  /// 「两边都可能」算，也认不出「交出去的是它」。
  final String? variable;

  /// 加载异常类型。
  final Set<String> loadTypes;

  /// 加载异常可能属于、也可能不属于的宽类型（`Object` / `Error` / `ArgumentError` / 父类型 / `Exception`）。
  final Set<String> wideTypes;
  final RegExp _constructsLoadType;

  /// 一段表达式（[code] 掩掉了串，[raw] 没掩）带不带着这次的加载异常：把异常变量或 [carriers]
  /// 里装着它的变量当**值**用了（原样、包进信封、`e.toString()`、串插值 `'\$e'`），或就地构造了
  /// 一个加载异常类型。只有一句固定的话（`log.send('load failed')`）不算；名字只出现在命名实参的
  /// 标签上（`send(error: 'x')`）不算；表达式里又声明了同名变量（闭包形参
  /// `xs.map((e) => e + 1)`、集合 `for (final e in xs)`）时，那个名字指的不是这次的异常，不算。
  bool carries(String code, String raw, String carriers) {
    if (_constructsLoadType.hasMatch(code)) return true;
    for (final String name in <String>[
      ?variable,
      ...carriers.split('\n').where((String name) => name.isNotEmpty),
    ]) {
      if (_usesAsValue(code, raw, name)) return true;
    }
    return false;
  }

  static bool _usesAsValue(String code, String raw, String name) {
    final String n = RegExp.escape(name);
    if (_redeclares(code, n)) return false;
    for (final RegExpMatch m in RegExp('(?<![\\w.\$])$n\\b').allMatches(code)) {
      final int before = _skipSpaceBack(code, m.start - 1);
      final int after = _skipSpace(code, m.end);
      // 命名实参 / 命名字段的标签：前面是实参表的开头或 `,`，后面是 `:`。三目的 `c ? e : x` 前面是
      // `?`，不是标签。
      final bool label =
          (before < 0 || code[before] == '(' || code[before] == ',') &&
          after < code.length &&
          code[after] == ':';
      if (!label) return true;
    }
    return RegExp('\\\$$n\\b|\\\$\\{[^}]*(?<![\\w.\$])$n\\b').hasMatch(raw);
  }

  /// [code] 里又声明了一个叫 [n]（已转义）的变量：闭包形参，或 `final` / `var` / `for (T n in`
  /// 引进的局部名。
  static bool _redeclares(String code, String n) {
    final RegExp named = RegExp('(?<![\\w.\$])$n\\b');
    for (final RegExpMatch m in _parameterList.allMatches(code)) {
      // `switch (e) {`、`if (e) {` 的圆括号不是形参表。
      final String before = _wordEndingAt(
        code,
        _skipSpaceBack(code, m.start - 1),
      );
      if (_parenKeywords.contains(before)) continue;
      if (named.hasMatch(m[1]!)) return true;
    }
    return RegExp(
      '\\b(?:final|var)\\s+(?:[A-Za-z_][\\w<>?,. ]*\\s+)?$n\\b'
      '|\\bfor\\s*\\(\\s*[A-Za-z_][\\w<>?,. ]*\\s+$n\\s+in\\b',
    ).hasMatch(code);
  }

  /// [condition] 为真时加载异常走不走 then 分支：true = 只走 then，false = 只走 else，null = 都可能。
  ///
  /// 算的是条件在「异常变量里是一个加载异常」时的真值，三值逻辑：对异常变量的类型测试
  /// （`e is X` / `e is! X` / `e.runtimeType == X`，两个方向）判得出真假，别的子式一律未知；外层
  /// 括号、`!( … )`、`… == true|false`、`… != true|false`、`&&`、`||` 照真值表往上算。所以
  /// `e is X == false` 与 `e is! X` 同值，`e is X && strict` 未知（两边都得走），
  /// `strict || e is X` 为真。
  bool? thenTaken(String condition) => variable == null
      ? null
      : _truth(condition.replaceAll(RegExp(r'\s+'), ' ').trim());

  bool? _truth(String condition) {
    String c = condition.trim();
    while (_wrapsWhole(c)) {
      c = c.substring(1, c.length - 1).trim();
    }
    // 从最松的运算符拆起。`?:` / `??` / `?.` 不算。
    if (_splitTopLevel(c, '?').length > 1) return null;
    final List<String> ors = _splitTopLevel(c, '||');
    if (ors.length > 1) {
      final List<bool?> values = ors.map(_truth).toList();
      if (values.contains(true)) return true;
      return values.contains(null) ? null : false;
    }
    final List<String> ands = _splitTopLevel(c, '&&');
    if (ands.length > 1) {
      final List<bool?> values = ands.map(_truth).toList();
      if (values.contains(false)) return false;
      return values.contains(null) ? null : true;
    }
    if (c.startsWith('!') && _wrapsWhole(c.substring(1).trim())) {
      final bool? inner = _truth(c.substring(1));
      return inner == null ? null : !inner;
    }
    final RegExpMatch? right = _comparedToBoolRight.firstMatch(c);
    final RegExpMatch? left = right == null
        ? _comparedToBoolLeft.firstMatch(c)
        : null;
    if (right != null || left != null) {
      final bool? inner = _truth(right != null ? right[1]! : left![3]!);
      final String op = (right ?? left)![2]!;
      final String literal = right != null ? right[3]! : left![1]!;
      if (inner == null) return null;
      return (op == '==') == (literal == 'true') ? inner : !inner;
    }
    final String name = RegExp.escape(variable!);
    const String type = r'([A-Za-z_][\w.]*)(?:<[^()]*>)?';
    final RegExpMatch? isTest = RegExp(
      '^$name is ?(!)? ?$type\$',
    ).firstMatch(c);
    final RegExpMatch? runtime = RegExp(
      '^$name ?\\. ?runtimeType ?(==|!=) ?$type\$',
    ).firstMatch(c);
    final RegExpMatch? reversed = RegExp(
      '^$type ?(==|!=) ?$name ?\\. ?runtimeType\$',
    ).firstMatch(c);
    final String? tested;
    final bool negated;
    if (isTest != null) {
      tested = isTest[2];
      negated = isTest[1] != null;
    } else if (runtime != null) {
      tested = runtime[2];
      negated = runtime[1] == '!=';
    } else if (reversed != null) {
      tested = reversed[1];
      negated = reversed[2] == '!=';
    } else {
      return null;
    }
    final String t = tested!.split('.').last;
    if (wideTypes.contains(t)) return null;
    // 测的是加载异常 → 测试为真；测的是不相干的类型 → 为假。
    return loadTypes.contains(t) != negated;
  }
}

/// 闭包的形参表：`(…)` 后面紧跟 `=>` / `{`（中间可以有 `async` / `async*` / `sync*`）。
final RegExp _parameterList = RegExp(
  r'\(([^()]*)\)\s*(?:async\b\s*\*?|sync\s*\*)?\s*(?:=>|\{)',
);
const Set<String> _parenKeywords = <String>{
  'if',
  'for',
  'while',
  'switch',
  'catch',
};

final RegExp _comparedToBoolRight = RegExp(r'^(.*\S) ?(==|!=) ?(true|false)$');
final RegExp _comparedToBoolLeft = RegExp(r'^(true|false) ?(==|!=) ?(\S.*)$');

/// [c] 整个被一对配对的圆括号包住。
bool _wrapsWhole(String c) {
  if (!c.startsWith('(') || !c.endsWith(')')) return false;
  int depth = 0;
  for (int i = 0; i < c.length; i++) {
    if (c[i] == '(') depth++;
    if (c[i] == ')' && --depth == 0) return i == c.length - 1;
  }
  return false;
}

/// 把 [c] 按括号深度 0 处的 [op] 拆开。
List<String> _splitTopLevel(String c, String op) {
  final List<String> parts = <String>[];
  int depth = 0;
  int start = 0;
  for (int i = 0; i < c.length; i++) {
    final String ch = c[i];
    if (ch == '(' || ch == '[' || ch == '{') depth++;
    if (ch == ')' || ch == ']' || ch == '}') depth--;
    if (depth == 0 && c.startsWith(op, i)) {
      parts.add(c.substring(start, i));
      start = i + op.length;
      i += op.length - 1;
    }
  }
  parts.add(c.substring(start));
  return parts;
}

int _skipSpace(String s, int at) {
  while (at < s.length && (s[at] == ' ' || s[at] == '\n')) {
    at++;
  }
  return at;
}

/// [at] 往前第一个非空白字符的下标（没有 = -1）。
int _skipSpaceBack(String s, int at) {
  while (at >= 0 && (s[at] == ' ' || s[at] == '\n')) {
    at--;
  }
  return at;
}

final RegExp _wordChar = RegExp(r'[A-Za-z0-9_$]');

/// 以 [end] 结尾的那个标识符 / 关键字；[end] 处不是词字符返回空串。
String _wordEndingAt(String s, int end) {
  int i = end;
  while (i >= 0 && _wordChar.hasMatch(s[i])) {
    i--;
  }
  return end < 0 ? '' : s.substring(i + 1, end + 1);
}

/// [open] 处是 `(`，返回与它配对的 `)` 的下标。
int _matchParen(String code, int open) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    final String c = code[i];
    if (c == '(') depth++;
    if (c == ')' && --depth == 0) return i;
  }
  throw StateError('圆括号不配对（下标 $open）');
}

/// [close] 处是 `)`，返回与它配对的 `(` 的下标。
int _matchParenBack(String code, int close) {
  int depth = 0;
  for (int i = close; i >= 0; i--) {
    final String c = code[i];
    if (c == ')') depth++;
    if (c == '(' && --depth == 0) return i;
  }
  throw StateError('圆括号不配对（下标 $close）');
}

/// 花括号块是谁的。
enum _BlockKind {
  /// 函数 / 闭包 / getter 的体：走到底 = 正常返回。
  function,
  loop,
  doLoop,
  switchBody,

  /// `if (…) {` / `else {`。
  ifPart,

  /// `try {` / `on X {` / `catch (e) {` / `finally {`。
  tryPart,

  /// 裸块及其它：走到底 = 接着执行块后面的语句。
  plain,
}

/// 在一个文件上沿「加载异常这条路径」走控制流。
///
/// [code] 掩掉了注释与串、[raw] 只掩注释，两者等长同下标（结构在 [code] 上认，转交调用的实参要看
/// 串插值时回 [raw] 取）。所有下标都是文件内的绝对下标，所以处理块走到底之后能接着走 `try` 后面的
/// 语句、跳出循环、直到函数结束。
///
/// 只认「一定」：
/// - `if` 按条件能不能判出加载异常走哪边来取分支（[_LoadPath.thenTaken]），判不出就两边都走；
/// - 循环 / `switch` 的体不保证执行：里面的 `throw` / 转交不算，里面的 `return` 却算（可能就从
///   那里带着值走了）；
/// - 套一层 `try`：体和每个子句都是可能的去向，`finally` 自己离开了就以它为准；
/// - 闭包里的 `throw` / 转交不是这条路径上的语句，不算。
///
/// 「转交」只在一条语句本身就是 `<通道>.send(…)` / `<通道>.completeError(…)` /
/// `FlutterError.reportError(…)`、并且实参带着这次的加载异常时成立；转交之后这条路径还得不带值地
/// 结束（走到函数末尾、`return;`、再 `throw`），或返回的正是那条通道（`return completer.future;`）。
/// 转交完再 `return null` / `return false` 是降级。
final class _FlowScope {
  _FlowScope(this.code, this.raw, this.path);

  final String code;
  final String raw;
  final _LoadPath path;

  /// 处理块 [h]（连同 `try` 之后的代码）是否一定把加载异常传出去。
  bool handlerPasses(_Handler h) => _settle(
    _range(h.bodyStart, h.bodyEnd, _start),
    h.bodyEnd,
    (_Flow how, _State sent) => _afterTryPart(h.bodyEnd + 1, how, sent),
  );

  /// 从 [at] 处那条语句起（连同它后面的代码）是否一定把加载异常传出去。
  bool passesFrom(int at) {
    final (int, int, _BlockKind)? block = _enclosing(at);
    final (Set<_Out> outs, int end) = _statement(
      at,
      block?.$2 ?? code.length,
      _start,
    );
    return _settle(
      outs,
      at,
      (_Flow how, _State sent) => _after(end, how, sent),
    );
  }

  /// [outs] 是位于 [at] 所在块里的一段代码的全部去向：每一条都传出去才算。还没定的（走完了 /
  /// `break` / `continue`）交给 [next] 接着走。
  bool _settle(
    Set<_Out> outs,
    int at,
    bool Function(_Flow how, _State sent) next,
  ) {
    for (final (_Flow flow, _State sent) in outs) {
      final bool ok = switch (flow) {
        _Flow.passes => _leavesFunction(at),
        _Flow.swallows => false,
        _ => next(flow, sent),
      };
      if (!ok) return false;
    }
    return true;
  }

  /// 从 [at] 所在的块里抛出（或转交后返回）时，能不能原样离开函数：途中每个 `try` 的 `finally` 都会
  /// 执行，它自己带着值返回 / 跳走了，这次抛出就被它盖掉了（`try { … } catch (e) { rethrow; }
  /// finally { return null; }`）。
  bool _leavesFunction(int at) {
    int pos = at;
    while (true) {
      final (int, int, _BlockKind)? block = _enclosing(pos);
      if (block == null) return true;
      final (_, int close, _BlockKind kind) = block;
      if (kind == _BlockKind.function) return true;
      pos = close + 1;
      if (kind != _BlockKind.tryPart) continue;
      while (true) {
        final Match? tail = _tryTail.matchAsPrefix(code, pos);
        if (tail == null) break;
        final int tailClose = _matchBrace(code, tail.end);
        pos = tailClose + 1;
        if (!tail.group(0)!.trimLeft().startsWith('finally')) continue;
        final bool overrides = _range(
          tail.end + 1,
          tailClose,
          _start,
        ).any((_Out out) => out.$1 != _Flow.falls && out.$1 != _Flow.passes);
        if (overrides) return false;
      }
    }
  }

  /// `[from, to)` 这串语句的去向（进来时已转交给 [sent]）。
  Set<_Out> _range(int from, int to, _State sent) {
    final Set<_Out> done = <_Out>{};
    Set<_State> live = <_State>{sent};
    int at = from;
    while (live.isNotEmpty) {
      at = _skipSpace(code, at);
      if (at >= to) break;
      final Set<_State> next = <_State>{};
      int end = to;
      for (final _State state in live) {
        final (Set<_Out> outs, int stop) = _statement(at, to, state);
        end = stop;
        for (final _Out out in outs) {
          if (out.$1 == _Flow.falls) {
            next.add(out.$2);
          } else {
            done.add(out);
          }
        }
      }
      live = next;
      at = end;
    }
    return <_Out>{
      ...done,
      for (final _State state in live) (_Flow.falls, state),
    };
  }

  /// 循环 / `switch` 的体不保证执行：只留下「可能从里面带着值返回」这一种去向，其余当作没执行。
  Set<_Out> _maybe(Set<_Out> body, _State sent) => <_Out>{
    (_Flow.falls, sent),
    for (final _Out out in body)
      if (out.$1 == _Flow.swallows) out,
  };

  /// [at] 处那一条语句（不越过 [to]）的去向与它之后的下标。
  (Set<_Out>, int) _statement(int at, int to, _State sent) {
    at = _skipSpace(code, at);
    if (at >= to) return (<_Out>{(_Flow.falls, sent)}, to);
    if (code[at] == '{') {
      final int close = _matchBrace(code, at);
      return (_range(at + 1, close, sent), close + 1);
    }
    if (code[at] == ';') return (<_Out>{(_Flow.falls, sent)}, at + 1);
    final Match? keyword = _flowKeyword.matchAsPrefix(code, at);
    if (keyword != null) {
      final String word = keyword.group(1) ?? 'for';
      if (word == 'if') {
        final int open = code.indexOf('(', keyword.end);
        final int close = _matchParen(code, open);
        final (Set<_Out> thenOuts, int afterThen) = _statement(
          close + 1,
          to,
          sent,
        );
        int end = afterThen;
        Set<_Out> elseOuts = <_Out>{(_Flow.falls, sent)};
        final Match? orElse = _elseKeyword.matchAsPrefix(
          code,
          _skipSpace(code, afterThen),
        );
        if (orElse != null && orElse.end <= to) {
          (elseOuts, end) = _statement(orElse.end, to, sent);
        }
        return (
          switch (path.thenTaken(code.substring(open + 1, close))) {
            true => thenOuts,
            false => elseOuts,
            null => <_Out>{...thenOuts, ...elseOuts},
          },
          end,
        );
      }
      if (word == 'do') {
        final (Set<_Out> body, int afterBody) = _statement(
          keyword.end,
          to,
          sent,
        );
        final int semi = code.indexOf(';', afterBody);
        return (_maybe(body, sent), semi < 0 || semi >= to ? to : semi + 1);
      }
      if (word == 'try') {
        final int open = code.indexOf('{', keyword.end);
        int end = _matchBrace(code, open) + 1;
        final Set<_Out> outs = <_Out>{..._range(open + 1, end - 1, sent)};
        Set<_Out>? last;
        while (true) {
          final Match? tail = _tryTail.matchAsPrefix(code, end);
          if (tail == null) break;
          final int close = _matchBrace(code, tail.end);
          final Set<_Out> way = _range(tail.end + 1, close, sent);
          end = close + 1;
          if (tail.group(0)!.trimLeft().startsWith('finally')) {
            last = way;
          } else {
            outs.addAll(way);
          }
        }
        if (last != null) {
          final Set<_Out> leaves = <_Out>{
            for (final _Out out in last)
              if (out.$1 != _Flow.falls) out,
          };
          if (leaves.length == last.length) return (leaves, end);
          outs.addAll(leaves);
        }
        return (outs, end);
      }
      // for / while / switch：条件，再一条语句（或块）。
      final int close = _matchParen(code, code.indexOf('(', keyword.end));
      final (Set<_Out> body, int end) = _statement(close + 1, to, sent);
      return (_maybe(body, sent), end);
    }
    // `case X:` / `default:` 标签后面才是语句。
    if (_caseLabel.matchAsPrefix(code, at) != null) {
      int depth = 0;
      for (int i = at; i < to; i++) {
        final String c = code[i];
        if (c == '(' || c == '[' || c == '{') depth++;
        if (c == ')' || c == ']' || c == '}') depth--;
        if (depth < 0) break;
        if (depth == 0 && c == ':') return _statement(i + 1, to, sent);
      }
    }
    // 普通语句：到深度 0 的 `;`；不带 `;` 的局部函数声明到它的 `}`。
    int depth = 0;
    int end = at;
    for (; end < to; end++) {
      final String c = code[end];
      if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']') {
        depth--;
      } else if (c == '}') {
        depth--;
        if (depth == 0) {
          final int next = _skipSpace(code, end + 1);
          if (next >= to || RegExp(r'[A-Za-z_@{}]').hasMatch(code[next])) {
            break;
          }
        }
      } else if (c == ';' && depth == 0) {
        break;
      }
    }
    final int stop = end < to ? end + 1 : to;
    if (_throwsNow.matchAsPrefix(code, at) != null) {
      return (<_Out>{(_Flow.passes, sent)}, stop);
    }
    final Match? returns = _returns.matchAsPrefix(code, at);
    if (returns != null) {
      final String value = code
          .substring(returns.end, stop)
          .replaceAll(RegExp(r'\s+|;|[?!](?=\.)'), '');
      // 转交之后不带值结束，或返回的就是那条通道本身（`return completer.future;` /
      // `return completer;`），才算传出去了；从通道算出来的别的值（`done.isCompleted ? null : 1`）不算。
      final String? channels = sent.channels;
      final bool passes =
          channels != null &&
          (value.isEmpty ||
              channels
                  .split('\n')
                  .any(
                    (String channel) =>
                        value == channel || value == '$channel.future',
                  ));
      return (<_Out>{(passes ? _Flow.passes : _Flow.swallows, sent)}, stop);
    }
    if (_breaks.matchAsPrefix(code, at) != null) {
      return (<_Out>{(_Flow.breaks, sent)}, stop);
    }
    if (_continues.matchAsPrefix(code, at) != null) {
      return (<_Out>{(_Flow.continues, sent)}, stop);
    }
    final Match? call = _callAtStart.matchAsPrefix(code, at);
    if (call != null && call.end <= stop) {
      // `port?.send(e)`：接收者为 null 时什么都没发，与 `if (port != null) port.send(e);` 同值，
      // 不是「一定转交」。
      final bool mayNotRun = call.group(1)!.contains('?');
      final String chain = call.group(1)!.replaceAll(RegExp(r'[\s!]'), '');
      final int dot = chain.lastIndexOf('.');
      final String? channel = mayNotRun
          ? null
          : chain == _frameworkErrorChannel
          ? chain
          : dot > 0 && _forwardingMembers.contains(chain.substring(dot + 1))
          ? chain.substring(0, dot)
          : null;
      if (channel != null) {
        final int close = _matchParen(code, call.end - 1);
        if (close < stop &&
            path.carries(
              code.substring(call.end, close),
              raw.substring(call.end, close),
              sent.carriers,
            )) {
          final List<String> channels = <String>{
            ...?sent.channels?.split('\n'),
            channel,
          }.toList()..sort();
          return (
            <_Out>{
              (
                _Flow.falls,
                (channels: channels.join('\n'), carriers: sent.carriers),
              ),
            },
            stop,
          );
        }
      }
    }
    // 赋值 / 带初始化式的局部变量：右边带着加载异常，左边那个名字从此也装着它（先包成信封存进
    // 变量、出了 `try` 再统一 `send`）；右边不带，左边就不再装着它。
    final Match? assigned = _assignmentAtStart.matchAsPrefix(code, at);
    if (assigned != null && assigned.end <= stop) {
      final Set<String> carriers = <String>{
        ...sent.carriers.split('\n').where((String name) => name.isNotEmpty),
      };
      final String target = assigned.group(1)!;
      final bool changed =
          path.carries(
            code.substring(assigned.end, stop),
            raw.substring(assigned.end, stop),
            sent.carriers,
          )
          ? carriers.add(target)
          : carriers.remove(target);
      if (changed) {
        return (
          <_Out>{
            (
              _Flow.falls,
              (
                channels: sent.channels,
                carriers: (carriers.toList()..sort()).join('\n'),
              ),
            ),
          },
          stop,
        );
      }
    }
    return (<_Out>{(_Flow.falls, sent)}, stop);
  }

  /// [at] 所在的最内层花括号块：`{`、`}` 的下标与种类；不在任何块里返回 null。
  (int, int, _BlockKind)? _enclosing(int at) {
    int depth = 0;
    int close = -1;
    for (int i = at; i < code.length; i++) {
      final String c = code[i];
      if (c == '{') {
        depth++;
      } else if (c == '}') {
        if (depth == 0) {
          close = i;
          break;
        }
        depth--;
      }
    }
    if (close < 0) return null;
    depth = 0;
    for (int i = close; i >= 0; i--) {
      final String c = code[i];
      if (c == '}') depth++;
      if (c == '{' && --depth == 0) return (i, close, _kindOf(i));
    }
    return null;
  }

  /// [open] 处的 `{` 是谁的块。
  _BlockKind _kindOf(int open) {
    int j = _skipSpaceBack(code, open - 1);
    while (j >= 0) {
      final String c = code[j];
      if (c == '*') {
        // `async*` / `sync*`。
        j = _skipSpaceBack(code, j - 1);
        continue;
      }
      if (c == ')') {
        final int paren = _matchParenBack(code, j);
        return switch (_wordEndingAt(code, _skipSpaceBack(code, paren - 1))) {
          'if' => _BlockKind.ifPart,
          'for' || 'while' => _BlockKind.loop,
          'switch' => _BlockKind.switchBody,
          'catch' => _BlockKind.tryPart,
          _ => _BlockKind.function,
        };
      }
      final String head = code.substring(j < 200 ? 0 : j - 200, j + 1);
      if (_onTypeAtEnd.hasMatch(head)) return _BlockKind.tryPart;
      final String word = _wordEndingAt(code, j);
      if (word.isEmpty) return _BlockKind.plain;
      final int before = _skipSpaceBack(code, j - word.length);
      switch (word) {
        case 'async' || 'sync':
          j = before;
          continue;
        case 'else':
          return _BlockKind.ifPart;
        case 'try' || 'finally':
          return _BlockKind.tryPart;
        case 'do':
          return _BlockKind.doLoop;
      }
      return _wordEndingAt(code, before) == 'get'
          ? _BlockKind.function
          : _BlockKind.plain;
    }
    return _BlockKind.plain;
  }

  /// 从 [at]（某个块里、上一条语句之后）起以 [how] 的方式继续：加载异常这条路径是否一定传出去。
  bool _after(int at, _Flow how, _State sent) {
    final (int, int, _BlockKind)? block = _enclosing(at);
    // 不在任何函数里（合成片段）：没有后文了。
    if (block == null) return sent.channels != null && how == _Flow.falls;
    final (int open, int close, _BlockKind kind) = block;
    if (how != _Flow.falls) {
      // `break` / `continue`：找最近的循环（`break` 也认 `switch`）。`continue` 当作循环结束——
      // 这一轮没传出去，后面的轮次传不传与这个处理块无关，看循环之后。
      final bool target =
          kind == _BlockKind.loop ||
          kind == _BlockKind.doLoop ||
          (kind == _BlockKind.switchBody && how == _Flow.breaks);
      if (target) return _after(_afterBlock(close, kind), _Flow.falls, sent);
      if (kind == _BlockKind.function) return false;
      return _after(close + 1, how, sent);
    }
    int end = close;
    if (kind == _BlockKind.switchBody) {
      // 一个 `case` 的语句走完就出 `switch`（Dart 3 不落进下一个 `case`）。
      int depth = 0;
      for (int i = at; i < close; i++) {
        final String c = code[i];
        if (c == '(' || c == '[' || c == '{') depth++;
        if (c == ')' || c == ']' || c == '}') depth--;
        if (depth == 0 &&
            (i == 0 || !_wordChar.hasMatch(code[i - 1])) &&
            _caseLabel.matchAsPrefix(code, i) != null) {
          end = i;
          break;
        }
      }
    }
    return _settle(
      _range(at, end, sent),
      close,
      (_Flow next, _State state) => next == _Flow.falls
          ? _leave(open, close, kind, state)
          : _after(close, next, state),
    );
  }

  /// [close] 处的 `}`（种类 [kind]）所属的那条语句之后的下标。
  int _afterBlock(int close, _BlockKind kind) {
    if (kind != _BlockKind.doLoop) return close + 1;
    final Match? tail = _doTail.matchAsPrefix(code, close + 1);
    if (tail == null) return close + 1;
    final int semi = code.indexOf(';', _matchParen(code, tail.end - 1));
    return semi < 0 ? code.length : semi + 1;
  }

  /// 走到了 `{open … close}` 这个块的末尾（已转交给 [sent]）：接着是否一定传出去。
  bool _leave(int open, int close, _BlockKind kind, _State sent) {
    switch (kind) {
      case _BlockKind.function:
        // 函数正常返回了：传没传出去，就看之前有没有转交。
        return sent.channels != null;
      case _BlockKind.loop ||
          _BlockKind.doLoop ||
          _BlockKind.switchBody ||
          _BlockKind.plain:
        return _after(_afterBlock(close, kind), _Flow.falls, sent);
      case _BlockKind.ifPart:
        // 跳过后面的 `else …`。
        int end = close + 1;
        while (true) {
          final Match? orElse = _elseKeyword.matchAsPrefix(
            code,
            _skipSpace(code, end),
          );
          if (orElse == null) break;
          end = _statement(orElse.end, code.length, _start).$2;
        }
        return _after(end, _Flow.falls, sent);
      case _BlockKind.tryPart:
        return _afterTryPart(close + 1, _Flow.falls, sent);
    }
  }

  /// 以 [how] 的方式离开了某个 `try` 的体 / 子句（[at] 是它的 `}` 之后）：跳过剩下的子句，
  /// `finally` 一定执行，它自己离开了就以它为准。
  bool _afterTryPart(int at, _Flow how, _State sent) {
    int end = at;
    while (true) {
      final Match? tail = _tryTail.matchAsPrefix(code, end);
      if (tail == null) break;
      final int close = _matchBrace(code, tail.end);
      end = close + 1;
      if (!tail.group(0)!.trimLeft().startsWith('finally')) continue;
      final int afterTry = end;
      return _settle(
        _range(tail.end + 1, close, sent),
        close,
        (_Flow next, _State state) =>
            _after(afterTry, next == _Flow.falls ? how : next, state),
      );
    }
    return _after(end, how, sent);
  }
}

/// [d] 是类型声明时：（声明名, `extends` / `with` / `implements` 子句）。
(String, List<AstNode>)? _supertypeClauses(CompilationUnitMember d) =>
    switch (d) {
      ClassDeclaration() => (
        d.namePart.typeName.lexeme,
        <AstNode>[?d.extendsClause, ?d.withClause, ?d.implementsClause],
      ),
      MixinDeclaration() => (d.name.lexeme, <AstNode>[?d.implementsClause]),
      EnumDeclaration() => (
        d.namePart.typeName.lexeme,
        <AstNode>[?d.withClause, ?d.implementsClause],
      ),
      ExtensionTypeDeclaration() => (
        d.namePart.typeName.lexeme,
        <AstNode>[?d.implementsClause],
      ),
      ClassTypeAlias() => (
        d.name.lexeme,
        <AstNode>[d.superclass, d.withClause, ?d.implementsClause],
      ),
      _ => null,
    };

/// [scope] 子树里（含自身）的全部 [T] 节点，源码顺序。
///
/// 与 `test/helpers/dart_decl_ast.dart` 的 `nodesOf` 同义。暂不 import 它：import 之后
/// `regex_declaration_body_guard_test.dart` 的数据流扫描会把 [_Entries.firstRef] 里
/// `_thenMember` 的捕获也算成「对 Dart 源码原文的捕获」（实测账本数 +1）——那一处确实扫的是
/// 掩码后的 Dart 源码，扫描器不 import 时没追到，是扫描器的漏判，改走语法树随 BUG-5766 一批做。
List<T> _nodesOf<T extends AstNode>(AstNode scope) {
  final List<T> out = <T>[];
  scope.accept(_NodeCollector<T>(out));
  return out;
}

final class _NodeCollector<T extends AstNode>
    extends GeneralizingAstVisitor<void> {
  _NodeCollector(this.out);

  final List<T> out;

  @override
  void visitNode(AstNode node) {
    if (node is T) out.add(node);
    super.visitNode(node);
  }
}

RegExp _anyOf(Iterable<String> names) => names.isEmpty
    ? RegExp(r'(?!)')
    : RegExp('\\b(?:${names.map(RegExp.escape).join('|')})\\b');

/// 一组加载入口，按引用方式分三张表：类成员（`类.成员` / 类内不带限定名）、库私有的顶层名、
/// 公开的顶层名。
///
/// 私有名按**库**可见：`part` 文件与主文件同属一个库，[_libraryOf] 把 part 文件映射到主文件，
/// 私有表按库键（不在表里的文件自成一库）。
final class _Entries {
  _Entries(this._libraryOf);

  final Map<String, String> _libraryOf;
  final Map<String, Set<String>> _members = <String, Set<String>>{};
  final Map<String, Set<String>> _privates = <String, Set<String>>{};

  String _library(String file) => _libraryOf[file] ?? file;
  final Set<String> _publics = <String>{};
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
      return (_privates[_library(u.file)] ??= <String>{}).add(u.name);
    }
    return _publics.add(u.name);
  }

  /// [u] 已经在表里。
  bool has(_Unit u) => u.container != null
      ? _members[u.container!]?.contains(u.name) ?? false
      : u.name.startsWith('_')
      ? _privates[_library(u.file)]?.contains(u.name) ?? false
      : _publics.contains(u.name);

  /// [file] 里有没有可能引用到入口（粗筛：出现过某个入口的类名 / 顶层名）。
  bool mayTouch(_Parsed file) =>
      _privates.containsKey(_library(file.file)) ||
      file.containers.any((_Container c) => _members.containsKey(c.name)) ||
      _members.keys.any(file.identifiers.contains) ||
      _publics.any(file.identifiers.contains);

  /// [text]（位于 [file] 的 [container] 里）有没有引用任何入口：`类.成员`、`类(`（默认构造）、公开的
  /// 顶层名、本库（含 part 文件）私有的顶层名、类内不带限定名的成员。后三种前面不能是 `.` / 标识符字符（那是别人的
  /// 成员）；公开顶层名与类内成员后面不能跟 `:`（那是命名实参 / 标签）。
  ///
  /// 逐个标识符查表，不拼「所有入口」的大交替正则：入口有几百个，那样的正则在每个位置都要把分支试
  /// 一遍，全仓扫一次要一分多钟。
  bool refs(String text, String file, String? container) =>
      firstRef(text, file, container) != null;

  /// 同 [refs]，返回引用到的第一个入口（`类.成员` / 顶层名）；没有返回 null。
  String? firstRef(String text, String file, String? container) {
    final Set<String>? privates = _privates[_library(file)];
    final Set<String>? own = container == null ? null : _members[container];
    for (final RegExpMatch m in _identifier.allMatches(text)) {
      final String id = m[0]!;
      final Set<String>? members = _members[id];
      if (members != null) {
        final String? member = _thenMember.matchAsPrefix(text, m.end)?.group(1);
        if (member != null && member != 'new' && members.contains(member)) {
          return '$id.$member';
        }
        if (members.contains('new') &&
            _thenCall.matchAsPrefix(text, m.end) != null) {
          return '$id.new';
        }
      }
      final bool private = privates != null && privates.contains(id);
      final bool public = _publics.contains(id);
      final bool member = own != null && id != 'new' && own.contains(id);
      if (!private && !public && !member) continue;
      if (m.start > 0 && _memberOrWordBefore.hasMatch(text[m.start - 1])) {
        continue;
      }
      if (private || _thenColon.matchAsPrefix(text, m.end) == null) {
        return private || public ? id : '$container.$id';
      }
    }
    return null;
  }
}

final RegExp _identifier = RegExp(r'[A-Za-z_]\w*');

/// `part 'x.dart';`（不含 `part of`）。
final RegExp _partDirective = RegExp(
  r'''^\s*part\s+['"]([^'"]+)['"]\s*;''',
  multiLine: true,
);

/// 把 [from]（仓库相对路径）里写的 [uri] 解析成仓库相对路径：相对路径按 [from] 的目录，
/// `package:fushi/…` → `fushi/lib/…`，`package:<包>/…` → `packages/<包>/lib/…`。
String _resolveDartUri(String from, String uri) {
  if (uri.startsWith('package:')) {
    final String rest = uri.substring('package:'.length);
    final int slash = rest.indexOf('/');
    final String pkg = rest.substring(0, slash);
    final String path = rest.substring(slash + 1);
    return pkg == 'fushi' ? 'fushi/lib/$path' : 'packages/$pkg/lib/$path';
  }
  return p.posix.normalize(p.posix.join(p.posix.dirname(from), uri));
}

final RegExp _thenMember = RegExp(r'\s*\.\s*([A-Za-z_]\w*)');
final RegExp _thenCall = RegExp(r'\s*\(');
final RegExp _thenColon = RegExp(r'\s*:');
final RegExp _memberOrWordBefore = RegExp(r'[\w.]');

final class _Scan {
  _Scan._(this.libraryOf);

  /// part 文件 → 它所属库的主文件（[_Parsed.parts] 反查）。
  final Map<String, String> libraryOf;

  /// 库名 → 它的绑定文件。
  final Map<String, Set<String>> loaderFiles = <String, Set<String>>{};
  final Set<String> errorTypes = <String>{};
  final Set<String> handleTypes = <String>{};
  final List<_Finding> findings = <_Finding>[];
  int handlersSeen = 0;

  /// 会触发加载的声明（闭包全集）。
  late final _Entries reach = _Entries(libraryOf);

  /// 其中「拿句柄」的那部分：直接开库的，和声明类型提到句柄类型的。
  late final _Entries acquire = _Entries(libraryOf);

  Set<String> get entryKeys => acquire.keys;

  String describe() =>
      'loaderFiles: $loaderFiles\n'
      'errorTypes: $errorTypes\n'
      'handleTypes: $handleTypes\n'
      'acquire: ${acquire.keys.toList()..sort()}\n'
      'reach only: ${reach.keys.difference(acquire.keys).toList()..sort()}\n'
      'findings:\n${findings.join('\n')}';

  static _Scan of(List<_AlwaysCrate> crates, Map<String, _Parsed> parsed) {
    final _Scan scan = _Scan._(<String, String>{
      for (final _Parsed f in parsed.values)
        for (final String part in f.parts) part: f.file,
    });
    final Set<String> allLoaders = <String>{};
    final Set<String> loaderClasses = <String>{};
    final Set<String> errorSupers = <String>{};
    final Set<String> holders = <String>{};
    final List<(Set<String> files, Set<String> classes, Set<String> declared)>
    perCrate = <(Set<String>, Set<String>, Set<String>)>[];
    // 与 [crates] 同下标：每个库自己的入口闭包与加载异常类型。一条路径上处理的是哪个库的加载失败，
    // 就只有那个库的类型算数。
    final List<_Entries> reachBy = <_Entries>[
      for (final _AlwaysCrate _ in crates) _Entries(scan.libraryOf),
    ];
    final List<_Entries> acquireBy = <_Entries>[
      for (final _AlwaysCrate _ in crates) _Entries(scan.libraryOf),
    ];
    final List<Set<String>> errorTypesBy = <Set<String>>[
      for (final _AlwaysCrate _ in crates) <String>{},
    ];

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
      final Map<String, List<String>> supers = <String, List<String>>{
        for (final String f in scope) ...parsed[f]!.supertypes,
      };
      final Set<String> withSupers = <String>{...handles};
      final List<String> queue = <String>[...handles];
      while (queue.isNotEmpty) {
        for (final String name
            in supers[queue.removeLast()] ?? const <String>[]) {
          if (supers.containsKey(name) && withSupers.add(name)) {
            queue.add(name);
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
            reachBy[perCrate.length - 1].add(u);
            acquireBy[perCrate.length - 1].add(u);
          }
        }
      }
    }

    // 闭包，每个库各算一遍（全集 = 各库之并）。引用了入口的声明里：声明类型提到句柄类型的是
    // 「拿句柄」（返回句柄的工厂、存句柄的变量 / provider）；句柄类自己的其余成员只算「会触发加载」。
    final RegExp yieldsHandle = _anyOf(scan.handleTypes);
    for (int c = 0; c < crates.length; c++) {
      final _Entries reach = reachBy[c];
      bool grew = true;
      while (grew) {
        grew = false;
        for (final _Parsed file in parsed.values) {
          if (!reach.mayTouch(file)) continue;
          for (final _Unit u in file.units) {
            final bool yields = yieldsHandle.hasMatch(u.type);
            if (!yields && !holders.contains(u.container)) continue;
            if (!reach.refs(u.text, u.file, u.container)) continue;
            if (reach.add(u)) grew = true;
            scan.reach.add(u);
            if (yields) {
              acquireBy[c].add(u);
              scan.acquire.add(u);
            }
          }
        }
      }
    }

    // 规则 4 专用的「普通调用方」闭包（BUG-5773）：上面的闭包只在拿句柄的声明与句柄类成员间
    // 传播，`try { await _loadSteps(); } catch (_) {…}` 这种把会触发加载的语句挪进 helper 的写法
    // 看不见。这里按 Dart 库（主文件 + 它的 part 文件，[_Scan.libraryOf]）另算一张表：本库里引用了
    // 库 c 入口的声明，以及（到不动点）引用了它们的本库声明，都算「调了会触发 c 的加载」。私有名、
    // 公开名、类内不带限定名的成员都在本库里传播（与 [_Entries] 的三张表同一套可见规则）。只拿来判
    // 规则 4「兜底 `try` 体会不会触发加载」，不进 [reach] / [acquire]（不变成拿句柄的入口，不影响
    // 规则 1 / 2 / 3）。
    //
    // 跨库的公开转手（别的库里 `try { publicHelper(); } catch (_) {}`）不在此列：全仓求公开名不动点
    // 会多出约三百处兜底，是「每个高层兜底都得给加载失败让路」的取舍，挂在拍板台
    // `design-native-always-rule4-cross-library`，自检里那一例按「应当报」写成待拍板的跳过用例。
    final Map<String, List<_Parsed>> byLibrary = <String, List<_Parsed>>{};
    for (final _Parsed file in parsed.values) {
      (byLibrary[scan.libraryOf[file.file] ?? file.file] ??= <_Parsed>[]).add(
        file,
      );
    }
    final List<Map<String, _Entries>> triggerBy = <Map<String, _Entries>>[
      for (final _AlwaysCrate _ in crates) <String, _Entries>{},
    ];
    for (int c = 0; c < crates.length; c++) {
      for (final MapEntry<String, List<_Parsed>> lib in byLibrary.entries) {
        if (!lib.value.any(reachBy[c].mayTouch)) continue;
        final _Entries callers = _Entries(scan.libraryOf);
        bool grew = true;
        while (grew) {
          grew = false;
          for (final _Parsed file in lib.value) {
            for (final _Unit u in file.units) {
              if (callers.has(u)) continue;
              if (!reachBy[c].refs(u.text, u.file, u.container) &&
                  !callers.refs(u.text, u.file, u.container)) {
                continue;
              }
              if (callers.add(u)) grew = true;
            }
          }
        }
        if (callers.keys.isNotEmpty) triggerBy[c][lib.key] = callers;
      }
    }

    // `try` 体开库、构造绑定类（[constructs]）或引用了加载入口。
    bool loadsIn(_Parsed file, _Try t, RegExp constructs) {
      final String body = file.code.substring(t.bodyStart, t.bodyEnd);
      return _dynamicLibrary.hasMatch(body) ||
          constructs.hasMatch(body) ||
          scan.reach.refs(body, file.file, file.containerAt(t.offset));
    }

    // 加载异常：绑定文件里声明、且在开库 / 绑符号的成员或「返回绑定类的入口」里抛出的类型。
    for (int c = 0; c < perCrate.length; c++) {
      final (Set<String> files, Set<String> classes, Set<String> declared) =
          perCrate[c];
      final RegExp constructs = classes.isEmpty
          ? RegExp(r'(?!)')
          : RegExp(
              '\\b(?:${classes.map(RegExp.escape).join('|')})'
              r'(?:\s*\.\s*_?\w*)?\s*\(',
            );
      for (final String f in files) {
        final _Parsed file = parsed[f]!;
        final List<String> loading = <String>[
          for (final _Unit u in file.units)
            if (_loadsOrBinds.hasMatch(u.text)) u.text,
          // 把开库 / 绑符号的失败换成自己的类型再抛（`on ArgumentError { throw XUnavailableError }`）。
          for (final _Try t in file.tries)
            if (loadsIn(file, t, constructs))
              for (final _Handler h in t.handlers)
                file.code.substring(h.bodyStart, h.bodyEnd),
        ];
        for (final String text in loading) {
          for (final RegExpMatch m in _throwsType.allMatches(text)) {
            if (!declared.contains(m[1]) && !_sharedLoadErrors.contains(m[1])) {
              continue;
            }
            scan.errorTypes.add(m[1]!);
            errorTypesBy[c].add(m[1]!);
          }
        }
        for (final MapEntry<String, List<String>> d
            in file.supertypes.entries) {
          if (scan.errorTypes.contains(d.key)) errorSupers.addAll(d.value);
        }
      }
    }
    for (int c = 0; c < perCrate.length; c++) {
      // 只算经唯一加载器开库的库：绑定文件里直接 `DynamicLibrary.open` 的（合成源码里的演示库）不抛它。
      if (!perCrate[c].$1.any(
        (String f) => _viaSharedLoader.hasMatch(parsed[f]!.code),
      )) {
        continue;
      }
      scan.errorTypes.addAll(_sharedLoadErrors);
      errorTypesBy[c].addAll(_sharedLoadErrors);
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
    // 处理块里按类型分流时，「测的是它」推不出加载异常走哪边的类型。
    final Set<String> maybeLoadError = <String>{...catchAll, 'Exception'};
    // 走「库 [crate] 加载失败」这条路径：只有它自己登记的加载异常类型算测中，别的库的类型与任何
    // 不相干的类型一样。
    _FlowScope flowOf(_Parsed file, String? variable, Set<String> loadTypes) =>
        _FlowScope(
          file.code,
          file.withStrings,
          _LoadPath(
            variable: variable,
            loadTypes: loadTypes,
            wideTypes: maybeLoadError,
          ),
        );
    // 加载异常类型 [type] 属于哪些库（一个文件可以同时是两个库的绑定文件）。
    Set<int> cratesOf(String? type) => <int>{
      for (int c = 0; c < crates.length; c++)
        if (errorTypesBy[c].contains(type)) c,
    };
    // 测的是 [type] 时，这条路径上算「加载异常」的类型：它所属的库登记的全部类型。
    Set<String> familyOf(String type) => <String>{
      for (final int c in cratesOf(type)) ...errorTypesBy[c],
    };

    final RegExp constructsLoader = loaderClasses.isEmpty
        ? RegExp(r'(?!)')
        : RegExp(
            '\\b(?:${loaderClasses.map(RegExp.escape).join('|')})'
            r'(?:\s*\.\s*_?\w*)?\s*\(',
          );
    // 类型测试（起于 [start]，测的是变量 [operand] 是不是 [type]）是某个 `if` 的条件，并且从那个
    // `if` 起，[type] 所属的库加载失败这条路径一定传出去。条件不恰好是这次测试
    // （`e is X && strict`）时判不出走哪边，两边都得传出去；`e is X == false`、`!(e is X)` 这些
    // 等价写法按真值算。
    bool reportsWhenMatched(
      _Parsed file,
      int start,
      String? operand,
      String type,
    ) {
      final int? at = _enclosingIf(file.code, start);
      return at != null && flowOf(file, operand, familyOf(type)).passesFrom(at);
    }

    for (final _Parsed file in parsed.values) {
      final String code = file.code;
      final bool namesHandle = scan.handleTypes.any(file.identifiers.contains);
      final bool namesError = scan.errorTypes.any(file.identifiers.contains);
      final bool touchesReach = scan.reach.mayTouch(file);
      final bool isLoader = allLoaders.contains(file.file);
      final String library = scan.libraryOf[file.file] ?? file.file;
      // 规则 1：句柄类型不可空。绑定文件里私有的缓存槽除外。
      if (namesHandle) {
        for (final (int at, String what) in _nullableHandleOutlets(
          file.ast,
          scan.handleTypes,
        )) {
          scan.findings.add(_Finding(1, file.file, _lineOf(code, at), what));
        }
      }
      // 规则 2 / 3 / 4：处理块。
      for (final _Try t in file.tries) {
        scan.handlersSeen += t.handlers.length;
        final String body = code.substring(t.bodyStart, t.bodyEnd);
        final String? container = file.containerAt(t.offset);
        final String? reached = touchesReach
            ? scan.reach.firstRef(body, file.file, container)
            : null;
        // 体里引用了哪些库的入口：处理块得把其中每个库的加载失败都传出去。
        final Set<int> touched = <int>{
          if (reached != null)
            for (int c = 0; c < crates.length; c++)
              if (reachBy[c].refs(body, file.file, container)) c,
        };
        // 体里只经普通调用方触发了哪些库的加载（[triggerBy]，只给规则 4 用）。
        final Set<int> viaCallers = <int>{
          for (int c = 0; c < crates.length; c++)
            if (!touched.contains(c) &&
                (triggerBy[c][library]?.refs(body, file.file, container) ??
                    false))
              c,
        };
        final bool opensHere =
            isLoader &&
            (_dynamicLibrary.hasMatch(body) || constructsLoader.hasMatch(body));
        final bool loadsHere = opensHere || (isLoader && reached != null);
        // 绑定文件里这个 `try` 体可能失败的加载是哪些库的：引用到的入口所属的库，加上直接开库 /
        // 构造绑定类时这个文件所属的库。
        final Set<int> loading = <int>{
          ...touched,
          if (opensHere)
            for (int c = 0; c < crates.length; c++)
              if (perCrate[c].$1.contains(file.file)) c,
        };
        // 前面已有子句点名并传出去了的库：后面的兜底子句接不到它们的加载异常了。只对点名的那个库
        // 成立——`on <别的库的加载异常> { rethrow; }` 挡不住这个库的加载失败落进后面的兜底。
        final Set<int> passedOn = <int>{};
        for (final _Handler h in t.handlers) {
          final Set<int> named = cratesOf(h.type);
          final bool wide = h.type == null || catchAll.contains(h.type);
          // 这个处理块可能接到哪些库的加载失败。
          final Set<int> atStake = named.isNotEmpty
              ? named
              : loadsHere
              ? loading
              : wide
              ? touched.union(viaCallers).difference(passedOn)
              : const <int>{};
          int? swallowed;
          for (final int c in atStake) {
            if (!flowOf(file, h.variable, errorTypesBy[c]).handlerPasses(h)) {
              swallowed = c;
              break;
            }
          }
          if (swallowed == null) {
            passedOn.addAll(named);
            continue;
          }
          final int line = _lineOf(code, h.offset);
          final String? covered =
              acquireBy[swallowed].firstRef(body, file.file, container) ??
              reachBy[swallowed].firstRef(body, file.file, container) ??
              triggerBy[swallowed][library]?.firstRef(
                body,
                file.file,
                container,
              );
          scan.findings.add(
            loadsHere
                ? _Finding(2, file.file, line, h.clause)
                : named.isNotEmpty
                ? _Finding(3, file.file, line, h.clause)
                : _Finding(4, file.file, line, '${h.clause} 罩住 $covered'),
          );
        }
      }
      // 规则 5：类型测试只能用来「测中了就报出去」。
      if (!namesError) continue;
      for (final _TypeTest t in _typeTests(file.ast, scan.errorTypes)) {
        if (t.conditional &&
            reportsWhenMatched(file, t.at, t.operand, t.type)) {
          continue;
        }
        scan.findings.add(
          _Finding(5, file.file, _lineOf(code, t.at), '${t.how} ${t.type}'),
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

/// 类型测试（起于 [from]）所在的 `if`：它位于某个 `if (…)` 的条件里时返回那个 `if` 的下标；不在
/// 条件里（`final ok = e is X;`、三目、`=>`、条件里的闭包体）返回 null。
/// 规则 1 的可空出口：返回类型恰是可空句柄类型（`H?`）的函数 / 方法 / getter、函数类型
/// （`H? Function()`）、函数类型形参（`H? f()`）与旧式 typedef。`Future<H?>` 这类包在泛型里的
/// 不认（见文件头）；字段（缓存槽）不是出口。返回（类型名的下标, 描述）。
List<(int, String)> _nullableHandleOutlets(
  CompilationUnit unit,
  Set<String> handles,
) => <(int, String)>[
  for (final NamedType t in _nodesOf<NamedType>(unit))
    if (t.question != null && handles.contains(t.name.lexeme))
      if (_returnTypeOf(t) case final String owner)
        (t.offset, '${t.name.lexeme}? $owner'),
];

/// [t] 是某个函数 / 函数类型的返回类型时，那个函数的名字（getter 带 `get `）。
String? _returnTypeOf(NamedType t) => switch (t.parent) {
  final FunctionDeclaration d when identical(d.returnType, t) =>
    '${d.isGetter ? 'get ' : ''}${d.name.lexeme}',
  final MethodDeclaration d when identical(d.returnType, t) =>
    '${d.isGetter ? 'get ' : ''}${d.name.lexeme}',
  final GenericFunctionType d when identical(d.returnType, t) => 'Function',
  final FormalParameter d
      when d.functionTypedSuffix != null && identical(d.type, t) =>
    d.name?.lexeme ?? 'Function',
  final FunctionTypeAlias d when identical(d.returnType, t) => d.name.lexeme,
  _ => null,
};

/// 一处对加载异常类型 [type] 的类型测试（规则 5）。[at] 是下标；[conditional] 的测试（`is` /
/// `is!` / `runtimeType` 比较）若是 `if` 条件且测中那条路径传出去就不红，[operand] 是被测的单独
/// 变量名（成员访问 / 调用结果为 null）；`as` 与模式没有「测中了」那条路径，一律红。
typedef _TypeTest = ({
  int at,
  String how,
  String type,
  String? operand,
  bool conditional,
});

/// [unit] 里对 [errorTypes] 的类型测试：`e is X` / `e is! X` / `e as X`；`e.runtimeType == X`
/// （两个方向、`==` / `!=`）；以及模式——`case` / `if-case` / `switch` 表达式分支的模式里提到 X
/// （`X()`、`A() || X()`、`final X e`、`X _`、对 `runtimeType` 分支的类型常量 `X`）。
/// 按语法树认：注释、串里的同名字样不算，`when` 守卫里的 `is` 只算类型测试、不算模式。
List<_TypeTest> _typeTests(CompilationUnit unit, Set<String> errorTypes) {
  String? named(TypeAnnotation t) =>
      t is NamedType && errorTypes.contains(t.name.lexeme)
      ? t.name.lexeme
      : null;
  String? variable(Expression e) => e is SimpleIdentifier ? e.name : null;
  // 类型常量 `X` / `p.X`。
  String? typeConstant(Expression e) => switch (e) {
    SimpleIdentifier(:final String name) when errorTypes.contains(name) => name,
    PrefixedIdentifier(:final SimpleIdentifier identifier)
        when errorTypes.contains(identifier.name) =>
      identifier.name,
    _ => null,
  };
  // `runtimeType` / `e.runtimeType`：是则返回（被测的单独变量名或 null,）。
  (String?,)? runtimeTypeOf(Expression e) => switch (e) {
    SimpleIdentifier(name: 'runtimeType') => (null,),
    PrefixedIdentifier(
      :final SimpleIdentifier prefix,
      identifier: SimpleIdentifier(name: 'runtimeType'),
    ) =>
      (prefix.name,),
    PropertyAccess(propertyName: SimpleIdentifier(name: 'runtimeType')) => (
      null,
    ),
    _ => null,
  };
  final List<_TypeTest> out = <_TypeTest>[
    for (final IsExpression e in _nodesOf<IsExpression>(unit))
      if (named(e.type) case final String type)
        (
          at: e.isOperator.offset,
          how: e.notOperator == null ? 'is' : 'is!',
          type: type,
          operand: variable(e.expression),
          conditional: true,
        ),
    for (final AsExpression e in _nodesOf<AsExpression>(unit))
      if (named(e.type) case final String type)
        (
          at: e.asOperator.offset,
          how: 'as',
          type: type,
          operand: null,
          conditional: false,
        ),
  ];
  for (final BinaryExpression b in _nodesOf<BinaryExpression>(unit)) {
    final String op = b.operator.lexeme;
    if (op != '==' && op != '!=') continue;
    for (final (Expression probe, Expression other)
        in <(Expression, Expression)>[
          (b.leftOperand, b.rightOperand),
          (b.rightOperand, b.leftOperand),
        ]) {
      final (String?,)? tested = runtimeTypeOf(probe);
      final String? type = typeConstant(other);
      if (tested == null || type == null) continue;
      out.add((
        at: b.offset,
        how: 'runtimeType $op',
        type: type,
        operand: tested.$1,
        conditional: true,
      ));
      break;
    }
  }
  for (final GuardedPattern g in _nodesOf<GuardedPattern>(unit)) {
    final Map<String, int> types = <String, int>{};
    for (final NamedType t in _nodesOf<NamedType>(g.pattern)) {
      if (named(t) case final String type) {
        types.putIfAbsent(type, () => t.offset);
      }
    }
    for (final Expression e in _nodesOf<Expression>(g.pattern)) {
      if (typeConstant(e) case final String type) {
        types.putIfAbsent(type, () => e.offset);
      }
    }
    for (final MapEntry<String, int> t in types.entries) {
      out.add((
        at: t.value,
        how: 'pattern',
        type: t.key,
        operand: null,
        conditional: false,
      ));
    }
  }
  return out;
}

int? _enclosingIf(String code, int from) {
  int depth = 0;
  for (int i = from - 1; i >= 0; i--) {
    final String c = code[i];
    if (c == ')' || c == ']') {
      depth++;
    } else if (c == '(' || c == '[') {
      if (depth > 0) {
        depth--;
        continue;
      }
      if (c == '(') {
        final int word = _skipSpaceBack(code, i - 1);
        if (_wordEndingAt(code, word) == 'if') return word - 1;
      }
      // 不是 `if (`：接着往外找（`if ((e is X) == false)`、`if (check(e is X))`）。
    } else if (depth == 0 && (c == ';' || c == '{' || c == '}')) {
      return null;
    }
  }
  return null;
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
final RegExp _catchVariable = RegExp(r'\bcatch\s*\(\s*([A-Za-z_]\w*)');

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
          _catchVariable.firstMatch(clause.group(0)!)?.group(1),
          hOpen + 1,
          hClose,
          clause.start +
              (clause.group(0)!.length - clause.group(0)!.trimLeft().length),
        ),
      );
      at = hClose + 1;
    }
    if (handlers.isEmpty) continue;
    yield _Try(t.start, open + 1, close, handlers);
  }
}

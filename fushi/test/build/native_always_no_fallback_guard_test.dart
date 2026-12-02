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
/// 4. **兜底子句不得罩住加载入口**：`try` 体碰到了会触发加载的入口（拿句柄的工厂、句柄类里其余会
///    触发加载的成员如 `FushiDicts.probeDictContent()` 这类探针、发给引擎 isolate 的命令，一视同仁），它的裸 `catch` /
///    `on Object` / `on Error` / `on ArgumentError`（`DynamicLibrary.open` / `lookup` 抛的就是它；只对
///    开库 / 查符号的失败会以 `ArgumentError` 原样冒到绑定层之外的库算，经唯一加载器开库、查符号
///    失败都换成了加载异常的库不算，见 [_ArgumentErrorEscape]）/ 加载异常的
///    父类型处理块同样必须把加载异常传出去——除非前面已有一个点名加载异常并传出去的子句。要兜别的
///    失败，只接业务异常（`on Exception`：加载异常全是 `Error`）。这条的前提是加载失败到了调用方仍是
///    `Error`：引擎 isolate 的回信信封（`package:fushi_isolate_reply`）把原错误对象带回宿主。信封一旦
///    把失败换成业务异常（宿主用就地构造的 `Exception` 类型结束在等的请求），`on Exception` /
///    `on <那个类型>` / `.onError<Exception>` 罩住这个库的入口时就按兜底子句判（[_lossyTypes]）。
///
///    不变式按值写：**异步入口的 Future（入口产出的值）不得在任何兜底处理块之下被 `await` / 处理。**
///    同步入口在调用点抛，异步入口的加载失败随 Future 的值传到 `await` / `catchError` 那里，跟调用点
///    在不在 `try` 里无关——所以「碰到入口」按数据流算（[_Carriers]）：`try` 体 / 接收者链直接引用了
///    入口，或读了本文件里装着入口产出值的名字——局部变量、字段（`this.x`）、顶层变量、集合元素
///    （`xs.add(f)` 后的 `xs`、`for (f in xs)` 的 `f`）、`Completer.complete(f)` 的 completer、闭包
///    （调用它得到的 Future）、本文件里的转手函数（体里引用了入口 / 装着它的名字 / 别的转手函数的
///    函数、方法、getter：`Future<X> _split(t) => Entry.words(t)` 后 `try { await _split(t); }`）。
///    转手函数的名字按作用域解析——顶层函数、同一个类里不带限定名的成员、`this.m`、静态的 `类.m`；
///    别的对象的同名成员（`other.split(t)`）不算。存进去的是 `await` 之后的完成值不算（失败已在那个
///    `await` 处抛出）。
///
///    表达式形态的错误处理一视同仁：`<接收者>.catchError(h)`、`.then(…, onError: h)`、
///    `.onError<E>(h)`、`.handleError(h)`、`.ignore()`（没有处理函数、失败直接丢掉，永远算没传出去；
///    接收者是一个名字且同一个声明里之后又读了它时不算——错误在那次 `await` 处照样抛出）（含 `?.` /
///    级联）里，接收者链就是 `try` 体，处理函数 `h`
///    就是处理块（[_ExpressionHandler]）。`h` 正常返回（`=> <String>[text]`、`return null;`、走到
///    底）就是把失败换成了完成值；它得抛出，或把这次的异常交给错误通道后不带值地结束。`h` 不是
///    闭包时只认「它本身就是错误通道」（`completer.completeError`），别的 tear-off 看不见体，当作
///    没传出去。`onError<E>` 的 `E` 与 `on E` 同口径（点名加载异常归规则 3，不相干的类型不算）。
/// 5. **不靠类型测试分流**：`is <加载异常>` / `is! <加载异常>` / `runtimeType ==`、`!=` 只能是某个
///    `if` 的条件，并且从那个 `if` 起加载异常这条路径一定传出去；`as <加载异常>`、模式匹配、不在
///    `if` 条件里的测试（`final ok = e is! X;`、三目）一律红，没有按字样放行的例外。跨 isolate 的
///    错误信封在对面「认出类型再重建」同样是这条规则下的 finding；信封统一走
///    `package:fushi_isolate_reply`（原错误对象过边界），不需要这种写法。
///
/// **「传出去」怎么判**（[_FlowScope]）：规则 2 / 3 / 4 / 5 用的是同一个判据，全部走控制流，不认
/// 任何「降级的拼写」或「转交的字样」——沿加载异常那条路径一条语句一条语句走，直到函数结束，看它
/// 是不是在每条可能的路径上都以下面两种方式之一收尾：
///
/// - `throw` / `rethrow` / `Error.throwWithStackTrace(`；
/// - 把**这次的异常**交给了别的 isolate / Future / 框架错误通道或子系统的状态事件通道（一条语句本身
///   就是一次通道调用，见 [_Channels]：`<通道>.send(…)` / `<通道>.completeError(…)` /
///   `FlutterError.reportError(…)` / 本文件 `StreamController` 的 `.add(…)`，或把形参值流进这些
///   通道的本文件转发函数，如 `_die(e, st)` → `completer.completeError`、`_failed(e)` →
///   `_set(Status(failed, error: e))` → `_status.add`；交出去的实参提到了异常变量、装着它的变量，
///   或就地构造了加载异常类型），之后不带值地结束（走到函数末尾、`return;`），或返回的正是那条
///   通道（`return completer.future;`）；交给状态事件通道之后也可以 `return null;`。「提到」只看值：命名实参的标签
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
/// 别的库的加载异常类型在这条路径上与 `StateError` 一样是不相干的类型（合成源码里的演示库各自声明
/// 加载异常类型时用得上：测中 A 库的类型洗不白 B 库的降级）。经唯一加载器开库的第一方库共用一个
/// `NativeLibraryUnavailableError`（[_sharedLoadErrors]），它算进每个这样的库。`try` 体同时引用了
/// 几个库的入口，就每个库各走一遍。
///
/// 确实不该再往外抛的出口（进程 / 启动链的终点：把失败显示成专屏、换成退出码）按身份登记在
/// [_registered]，每条写明理由，只减不增。
///
/// 看不见的：
///
/// - 经闭包参数、接口实例方法这类运行期才连上的调用链（例如把「起 P2P 端点」当回调传进串行队列再
///   统一兜底，或把引擎命令注入成 `Future<…> Function(…)` 字段再在 `try` 里调），以及入口的 Future
///   经**形参 / 返回值跨文件**流动（别的文件里 `void f(Future<X> pending)` 被调用；别的文件的普通
///   函数返回入口的 Future——包里的服务转发由「转交层」闭包认）。Future 数据流只在一个文件里按
///   名字追（[_Carriers]），名字的作用域按声明算，不做别名分析（`final b = a;` 之后的 `b` 认，
///   `Map` 的值、记录字段里装着的 Future 不认）。那一类靠行为测试钉住，见
///   `test/sync/server_p2p_lifecycle_test.dart` 的「原生库加载失败」组、
///   `test/sync/texthooker_word_cache_test.dart` 的「分词失败不吞」、
///   `packages/fushi_music/test/plugin_native_unavailable_test.dart`、
///   `packages/fushi_engine/test/srs/srs_rwkv_service_test.dart` 的「原生库加载失败」。
/// - 转发函数只认本文件、按名字调用的（[_Channels]），函数体里的条件 / 循环不追（通道对「此刻没人在
///   等 / 流已关」本来就是空操作）。
/// - 句柄以可空的**形参 / 字段 / 局部变量**出现（`{FushiFsrs? library}`、`static FushiP2p? _default`）。
///   这个写法在全仓有一百多处，几乎全是「没给就用共享实例」（`library ?? FushiFsrs.instance`）和私有
///   缓存槽，与「null = 没加载上」同形，按句法分不开；后者要成立，必须先有一个把加载失败变成 null 的
///   地方，那正是规则 1 / 2 / 4 挡的。
/// - 处理块里表达式内部的控制流（`x ?? (throw e)`、`cond ? throw e : null`）：只看语句，没看见的
///   `throw` 当作没传出去（偏严）。Future / Stream 链上的错误处理函数不在此列，见规则 4。
/// - 「通道」的基础形态按成员名认（`.send` / `.completeError` / `FlutterError.reportError`；`.add`
///   只认本文件声明为 `StreamController` 的字段），不做类型推断：一个
///   恰好有 `send` 方法的对象收到带着异常的实参，也会被当成转交。转交之后再带值返回仍然红，所以这
///   只影响不返回值的函数（`telemetry.send(e); gReady = false;` 看不出来）；先取 tear-off 再在 `try`
///   里调（`final make = X.load; try { make(); }`）同样看不见。
/// - 「带着这次的异常」按名字认：实参里把异常变量名当值用了就算，不追它是不是真的被送了出去
///   （`port.send(e == null)` 也算带着）；映射字面量里排在逗号后面的键（`{'k': 1, e: 2}`）与命名
///   实参的标签同形，按标签算（偏严）。
/// - 「按库分」的粒度是库，不是类型：一个库登记了几种加载异常类型时，测中 / 点名其中一种就算测中了
///   这个库的加载失败。类型别名（`typedef Gone = XUnavailableError;`）不展开——用别名做的类型测试
///   认不出来。
/// - `throw <值>` 只在值是这次的异常变量 / 它的转手名、就地构造的加载异常类型、或就地构造的归到
///   `Error` 的类型（按仓里与 Dart SDK 的类头沿 `extends` / `implements` 解析，[_ThrowableKinds]）时
///   算传出去；抛一次函数调用的结果时按同名声明写明的返回类型判（每一种都得算传出去）。字段、
///   返回类型没写明的调用、解析不到类头的类型一律算没传出去（偏严）。
/// - 「信封丢类型」（[_lossyTypes]）只认入口所在库里交给错误通道的就地构造 / 本单元 `name = Type(`
///   赋过值的名字：`completeError` / `addError`、`IsolateReply.sendError` 的错误实参、
///   `PendingIsolateReplies.failAll` 的第一个实参（共享包的转发由 [_Channels] 从源码
///   认出，接收者按声明类型解析）；函数调用结果、字段、跨文件普通函数转手认不出（偏宽），由
///   `packages/fushi_isolate_reply/test/isolate_reply_test.dart` 与各子系统行为测试兜住。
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

  /// 同 [mutate]，一次改几个文件（文件 → 把首个 [Pattern] 换成的结果）。
  List<_Finding> mutateMany(
    Map<String, (Pattern, String Function(Match m))> edits,
  ) {
    final Map<String, _Parsed> changed = <String, _Parsed>{...parsed};
    for (final MapEntry<String, (Pattern, String Function(Match m))> e
        in edits.entries) {
      final String original = sources[e.key]!;
      final String next = original.replaceFirstMapped(e.value.$1, e.value.$2);
      expect(next, isNot(original), reason: '${e.key} 里找不到变异锚点 ${e.value.$1}');
      changed[e.key] = _Parsed.of(e.key, next);
    }
    final _Scan mutated = _Scan.of(crates, changed);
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
    // 规则 4 的 `on ArgumentError` 按库判：复习内核经唯一加载器开库，查符号的失败要么在加载器的
    // `check` 里验过（`FushiFsrsBindings`），要么在构造点换成了加载异常（`SrsCoreBindings.load` 的
    // `missingSymbols`），`ArgumentError` 不冒出来。
    expect(
      scan.argumentErrorWide['fushi_fsrs'],
      isFalse,
      reason: '${scan.argumentErrorEscapes}',
    );
  });

  test('规则 4：查符号的失败不再换成加载异常时，`on ArgumentError` 罩住入口重新算兜底', () {
    // 在 SRS 远程处理里放一处 `on ArgumentError` 罩住复习内核入口的兜底：查符号的失败都换成了加载异常时它
    // 不算兜底（接不到加载失败）；把 `SrsCoreBindings.load` 的 `missingSymbols` 换成 `rethrow`
    // （域绑定缺符号原样抛 ArgumentError）后，同一处就是吞掉加载失败的兜底。
    const String probeFile =
        'packages/fushi_engine/lib/srs/srs_remote_store.dart';
    final RegExp end = RegExp(r'\s*$');
    String probe(Match m) =>
        '\n\nvoid argumentErrorProbe() {\n'
        '  try {\n'
        '    FushiFsrs.instance;\n'
        '  } on ArgumentError {\n'
        '    return;\n'
        '  }\n'
        '}\n';
    expect(
      mutate(probeFile, end, probe).map((_Finding f) => '${f.rule} ${f.what}'),
      isEmpty,
    );
    // 换不换只看 Dart 真会走的那个处理块：`on ArgumentError` 原样转抛时，后面接一个换成加载异常的
    // `on Error` 也到不了，缺符号的 ArgumentError 照样冒出来。
    for (final String replacement in <String>[
      'rethrow;',
      'rethrow;\n'
          '    } on Error catch (e) {\n'
          "      throw lib.missingSymbols('srs store', e);",
    ]) {
      final List<_Finding> fresh =
          mutateMany(<String, (Pattern, String Function(Match m))>{
            probeFile: (end, probe),
            'packages/fushi_srs/lib/src/store/srs_core.dart': (
              RegExp(
                r"throw lib\.missingSymbols\('srs store', e\.message \?\? e\);",
              ),
              (Match m) => replacement,
            ),
          });
      expect(
        fresh.map((_Finding f) => '${f.rule} ${f.file} ${f.what}'),
        contains('4 $probeFile on ArgumentError 罩住 FushiFsrs.instance'),
        reason: replacement,
      );
    }
  });

  test('五条规则：没登记的 finding 为零', () {
    final List<String> fresh = <String>[
      for (final _Finding f in scan.findings)
        if (!_registered.containsKey(f.identity)) '$f',
    ];
    expect(fresh, isEmpty, reason: fresh.join('\n'));
  });

  test('登记只减不增：每条登记恰好对上一个现存的 finding，总数不超过上限', () {
    final Map<String, List<int>> lines = <String, List<int>>{};
    for (final _Finding f in scan.findings) {
      (lines[f.identity] ??= <int>[]).add(f.line);
    }
    for (final MapEntry<String, String> e in _registered.entries) {
      final List<int> at = lines[e.key] ?? const <int>[];
      expect(
        at.length,
        1,
        reason:
            '登记项 ${e.key}（${e.value}）现在对上 ${at.length} 个处理块（行 $at）：'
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
            '    FushiDicts.probeDictContent("x");\n'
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
                '    FushiDicts.probeDictContent("x");\n'
                '  } catch (e) {\n'
                '    $degrade\n'
                '  }\n'
                '}\n',
        ].join(),
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        for (final String _ in degrades)
          '4 catch 罩住 FushiDicts.probeDictContent',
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
          r'final int\? mask = await FushiDicts\.probeDictContent\(probeDir\);',
        ),
        (Match m) =>
            'final int? mask;\n'
            '        try {\n'
            '          mask = await FushiDicts.probeDictContent(probeDir);\n'
            '        } catch (_) {\n'
            '          continue;\n'
            '        }',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 FushiDicts.probeDictContent',
      ]);
    });

    test('(o2) AppModel 里另起一个兜底 try、只经本类装载步骤触发加载（BUG-5773）', () {
      // 身份按装载步骤带着的入口记（[_Carriers]），与登记的总出口同一个身份：多出来的这一处让
      // 「每条登记恰好对上一个处理块」从 1 变成 2，登记校验判红。
      const String file = 'fushi/lib/src/models/app_model.dart';
      const String registered = '4|$file|catch 罩住 FushiDicts.loadPendingAsync';
      expect(_registered, contains(registered));
      final String changed = sources[file]!.replaceFirstMapped(
        RegExp(
          r'Future<void> _runInitialisation\(_InitOutlet outlet\) async \{',
        ),
        (Match m) =>
            'Future<void> _fakeInit() async {\n'
            '    try {\n'
            '      await _initialiseOnce();\n'
            '    } catch (_) {}\n'
            '  }\n'
            '  ${m[0]}',
      );
      expect(changed, isNot(sources[file]));
      int hits(_Scan s) =>
          s.findings.where((_Finding f) => f.identity == registered).length;
      expect(hits(scan), 1);
      expect(
        hits(
          _Scan.of(crates, <String, _Parsed>{
            ...parsed,
            file: _Parsed.of(file, changed),
          }),
        ),
        2,
      );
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
                '    FushiDicts.probeDictContent("x");\n'
                '  } catch (error) {\n'
                '    $fake\n'
                '  }\n'
                '}\n',
        ].join(),
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        for (final String _ in fakes) '4 catch 罩住 FushiDicts.probeDictContent',
      ]);
    });

    test('(s) 经包里的服务转发引擎命令（分词）再兜底：服务静态成员 / 单例实例成员都认', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/sync/texthooker_word_cache.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nFuture<List<String>> wordsQuietly(String text) async {\n'
            '  try {\n'
            '    return await TokenizationService.words(text);\n'
            '  } on Object {\n'
            '    return <String>[text];\n'
            '  }\n'
            '}\n'
            'Future<List<String>> wordsViaLanguage(String text) async {\n'
            '  try {\n'
            '    return await JapaneseLanguage.instance.textToWords(text);\n'
            '  } catch (_) {\n'
            '    return <String>[text];\n'
            '  }\n'
            '}\n',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 on Object 罩住 TokenizationService.words',
        '4 catch 罩住 JapaneseLanguage.textToWords',
      ]);
    });

    test('(t) 手柄步进的分词改成 Future 链上兜底：catchError / then(onError:) / onError', () {
      final List<_Finding> viaCatchError = mutate(
        'fushi/lib/src/pages/implementations/video_fushi/controller_lookup.part.dart',
        'await TokenizationService.words(sentence);',
        (Match m) =>
            'await TokenizationService.words(sentence)'
            '.catchError((Object _) => <String>[sentence]);',
      );
      expect(viaCatchError.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 .catchError 罩住 TokenizationService.words',
      ]);
      final List<_Finding> viaThen = mutate(
        'fushi/lib/src/pages/implementations/reader_fushi/controller_lookup.part.dart',
        'await TokenizationService.words(entered.text);',
        (Match m) =>
            'await TokenizationService.words(entered.text).then(\n'
            '        (List<String> w) => w,\n'
            '        onError: (Object e, StackTrace st) {\n'
            '          debugPrint(\'\$e\');\n'
            '          return <String>[entered.text];\n'
            '        },\n'
            '      );',
      );
      expect(viaThen.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 .then(onError:) 罩住 TokenizationService.words',
      ]);
      final List<_Finding> viaOnError = mutate(
        'fushi/lib/src/pages/implementations/reader_fushi/controller_lookup.part.dart',
        'await TokenizationService.words(context.text),',
        (Match m) =>
            'await TokenizationService.words(context.text)'
            '.onError<Object>((Object e, StackTrace st) => <String>[]),',
      );
      expect(viaOnError.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 .onError 罩住 TokenizationService.words',
      ]);
    });

    test('(u) 分词的 Future 先存进局部变量，再在兜底下 await / catchError（复审 A / B / C 写法）', () {
      // A：video 手柄步进，先存局部变量再接 catchError。
      final List<_Finding> a = mutate(
        'fushi/lib/src/pages/implementations/video_fushi/controller_lookup.part.dart',
        'final List<String> words = sentence == null || sentence.isEmpty\n'
            '          ? const <String>[]\n'
            '          : await TokenizationService.words(sentence);',
        (Match m) =>
            'final Future<List<String>>? pending =\n'
            '          sentence == null || sentence.isEmpty\n'
            '          ? null\n'
            '          : TokenizationService.words(sentence);\n'
            '      final List<String> words = pending == null\n'
            '          ? const <String>[]\n'
            '          : await pending.catchError((Object _) => <String>[sentence!]);',
      );
      expect(a.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 .catchError 罩住 TokenizationService.words',
      ]);
      // B：歌词，括号接收者 + async 处理函数。
      final List<_Finding> b = mutate(
        'fushi/lib/src/pages/implementations/music/music_lyrics_controller_lookup.part.dart',
        '? await TokenizationService.words(text)',
        (Match m) =>
            '? await (TokenizationService.words(text)).catchError('
            '(Object e) async {\n'
            '          return <String>[text];\n'
            '        })',
      );
      expect(b.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 .catchError 罩住 TokenizationService.words',
      ]);
      // C：漫画，在 try 外创建 Future、在 try 里 await。
      final List<_Finding> c = mutate(
        'fushi/lib/src/media/manga/reader/manga_fushi/controller_lookup.part.dart',
        'final List<String> words = await TokenizationService.words(text);',
        (Match m) =>
            'final pending = TokenizationService.words(text);\n'
            '      List<String> words;\n'
            '      try {\n'
            '        words = await pending;\n'
            '      } on Object {\n'
            '        words = <String>[text];\n'
            '      }',
      );
      expect(c.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 on Object 罩住 TokenizationService.words',
      ]);
    });

    test('(w) 分词的 Future 发出去就 .ignore()：失败丢掉，判红；之后还 await 同一个 Future 不红', () {
      final List<_Finding> added = mutate(
        'fushi/lib/src/sync/texthooker_word_cache.dart',
        RegExp(r'$'),
        (Match m) =>
            '\nvoid wordsIgnored(String text) {\n'
            '  TokenizationService.words(text).ignore();\n'
            '}\n'
            'Future<List<String>> wordsIgnoredThenAwaited(String text) async {\n'
            '  final Future<List<String>> pending = TokenizationService.words(text);\n'
            '  pending.ignore();\n'
            '  return await pending;\n'
            '}\n',
      );
      expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 .ignore 罩住 TokenizationService.words',
      ]);
    });

    test(
      '(x) 词典引擎的回信信封改回「换成业务异常」：on Exception / onError<Exception> 罩住引擎命令判红',
      () {
        const String engine =
            'packages/fushi_dictionary/lib/src/engine/engine_isolate.dart';
        const String user = 'fushi/lib/src/sync/texthooker_word_cache.dart';
        final (Pattern, String Function(Match m)) businessCatch = (
          RegExp(r'$'),
          (Match m) =>
              '\nFuture<List<String>> wordsQuietly(String text) async {\n'
              '  try {\n'
              '    return await TokenizationService.words(text);\n'
              '  } on Exception {\n'
              '    return <String>[text];\n'
              '  }\n'
              '}\n'
              'Future<List<String>> wordsOnError(String text) =>\n'
              '    TokenizationService.words(text).onError<Exception>(\n'
              '      (Object e, StackTrace st) => <String>[text],\n'
              '    );\n',
        );
        // 信封带原错误对象（现状）：只接业务异常不会接住加载失败，不红。
        expect(
          mutateMany(<String, (Pattern, String Function(Match m))>{
            user: businessCatch,
          }),
          isEmpty,
        );
        // 引擎 isolate 没了时交出去的类型改成业务异常：同样的处理块就接得住加载失败了。
        final List<_Finding>
        lossy = mutateMany(<String, (Pattern, String Function(Match m))>{
          engine: (
            'final class FushiBackgroundLookupException extends Error {',
            (Match m) =>
                'final class FushiBackgroundLookupException implements Exception {',
          ),
          user: businessCatch,
        });
        expect(
          lossy.map((_Finding f) => '${f.rule} ${f.what}'),
          containsAll(<String>[
            '4 on Exception 罩住 TokenizationService.words',
            '4 .onError 罩住 TokenizationService.words',
          ]),
        );
      },
    );

    test('(y) 经本文件转手函数到入口的兜底改回接全部（BUG-5633）：查词预热 / 逐本导入 / 字体同步都红', () {
      // 查词预热：lookup → 本文件的查词管线 → 词典引擎命令。
      final List<_Finding> warmup = mutate(
        'fushi/lib/src/models/app_model.dart',
        RegExp(
          r"\} on Exception catch \(e, stack\) \{\s*ErrorLogService\.instance\.log\('AppModel\.searchWarmup'",
        ),
        (Match m) => m[0]!.replaceFirst('} on Exception catch', '} catch'),
      );
      expect(
        warmup.map((_Finding f) => '${f.rule} ${f.what.split(' ').first}'),
        <String>['4 catch'],
        reason: warmup.join('\n'),
      );
      // 逐本导入：importFromFile → 本文件的导入函数 → 词典引擎导入命令；加载失败要整批中止。
      final List<_Finding> import = mutate(
        'fushi/lib/src/models/dictionary_import_manager.dart',
        RegExp(
          r"\} on Exception catch \(e, stack\) \{\s*ErrorLogService\.instance\.log\('DictImport\.importZip'",
        ),
        (Match m) => m[0]!.replaceFirst('} on Exception catch', '} catch'),
      );
      expect(
        import.map((_Finding f) => '${f.rule} ${f.what.split(' ').first}'),
        <String>['4 catch'],
        reason: import.join('\n'),
      );
      // 字体同步：本文件取字体名的函数 → 原生哈希；加载失败不能变成 report.errors 里的一行。
      final List<_Finding> font = mutate(
        'fushi/lib/src/sync/font_sync.dart',
        RegExp(r'\} on Exception catch \('),
        (Match m) => '} catch (',
      );
      expect(
        font.map((_Finding f) => '${f.rule} ${f.what.split(' ').first}'),
        <String>['4 catch'],
        reason: font.join('\n'),
      );
    });

    test('(y2) AniDB 标题库读快照的兜底改回 on Object（返修六轮）：两处都红', () {
      // 读快照会走到原生解析；加载失败不能变成「快照坏了 / 标题库不可用」。
      for (final String anchor in <String>[
        r'\} on Exception \{\s*// A corrupt / unreadable snapshot: the persisted',
        r'\} on Exception \{\s*// A corrupt / unreadable snapshot: report the',
      ]) {
        final List<_Finding> added = mutate(
          'packages/fushi_engine/lib/media/video/metadata/anidb_title_catalog.dart',
          RegExp(anchor),
          (Match m) => m[0]!.replaceFirst('on Exception', 'on Object'),
        );
        expect(
          added.map(
            (_Finding f) => '${f.rule} ${f.what.split(' ').take(2).join(' ')}',
          ),
          <String>['4 on Object'],
          reason: '$anchor\n${added.join('\n')}',
        );
      }
    });

    test('(v) RWKV 起内核失败改回「转交后带值返回」/ 音乐插件改回「rethrow 进 unawaited 之外的吞法」', () {
      // 状态事件通道之后只许 `return null;`（「这次没有内核」），带别的值就是降级。
      final List<_Finding> rwkv = mutate(
        'packages/fushi_engine/lib/srs/srs_rwkv_service.dart',
        RegExp(r'_spawnFailed\(error, stack\);\s*return null;'),
        (Match m) => '_spawnFailed(error, stack);\n      return _kernel;',
      );
      expect(rwkv.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 on Object 罩住 RwkvSchedWorker.spawn',
      ]);
      // 插件：加载失败只记一句、不交给等结果的调用。
      final List<_Finding> music = mutate(
        'packages/fushi_music/lib/src/plugin/plugin_instance.dart',
        RegExp(
          r'on NativeLibraryUnavailableError catch \(error, stack\) \{\s*//[^\n]*\n\s*//[^\n]*\n\s*_die\(error, stack\);',
        ),
        (Match m) =>
            'on NativeLibraryUnavailableError catch (error, stack) {\n'
            "      _log(id, 'error', '\$error \$stack');",
      );
      expect(music.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '3 on NativeLibraryUnavailableError',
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

    test(
      'throw 只在抛的是这次的失败 / 加载异常 / 归到 Error 的类型时算传出去；就地构造归到 Exception 的类型再抛算换成业务异常',
      () {
        final _Scan s = run(<String, String>{
          'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
          'fushi/lib/src/demo_user.dart': '''
class DemoCatalogException implements Exception {
  const DemoCatalogException(this.message, [this.cause]);
  final String message;
  final Object? cause;
}
class DemoIoException implements IOException {
  const DemoIoException();
}
final class DemoBroken extends StateError {
  DemoBroken() : super('broken');
}
int afterTry() {
  try {
    FushiDemo.instance.call();
  } on Object {
    // 吞掉，下面报「暂不可用」。
  }
  throw const DemoCatalogException('catalog unavailable');
}
int inHandler() {
  try {
    return FushiDemo.instance.call();
  } catch (e) {
    throw DemoCatalogException('wrapped', e);
  }
}
int viaSdkException() {
  try {
    return FushiDemo.instance.call();
  } on Error {
    throw FormatException('bad');
  }
}
int viaInterfaceChain() {
  try {
    return FushiDemo.instance.call();
  } catch (_) {
    throw const DemoIoException();
  }
}
int withStack() {
  try {
    return FushiDemo.instance.call();
  } catch (e, st) {
    Error.throwWithStackTrace(DemoCatalogException('x', e), st);
  }
}
int otherValue(Object? earlier) {
  try {
    return FushiDemo.instance.call();
  } on Object {
    // 下面抛的是别的东西，不是这次的失败。
  }
  throw earlier!;
}
int viaBusinessHelper() {
  try {
    return FushiDemo.instance.call();
  } catch (e) {
    throw _wrapBusiness(e);
  }
}
DemoCatalogException _wrapBusiness(Object e) => DemoCatalogException('wrapped', e);
int rethrows() {
  try {
    return FushiDemo.instance.call();
  } catch (e) {
    throw e;
  }
}
int rethrowsWithStack() {
  try {
    return FushiDemo.instance.call();
  } catch (e, st) {
    Error.throwWithStackTrace(e, st);
  }
}
int carrier() {
  Object? failure;
  try {
    return FushiDemo.instance.call();
  } catch (e) {
    failure = e;
  }
  throw failure!;
}
int asError() {
  try {
    return FushiDemo.instance.call();
  } on Object {
    // 换成归到 Error 的类型：on Exception 仍接不住。
  }
  throw DemoBroken();
}
int asSdkError() {
  try {
    return FushiDemo.instance.call();
  } catch (_) {
    throw StateError('demo failed');
  }
}
int asLoadType() {
  try {
    return FushiDemo.instance.call();
  } catch (_) {
    throw FushiDemoUnavailableError();
  }
}
int viaErrorHelper() {
  try {
    return FushiDemo.instance.call();
  } catch (e) {
    throw _asBroken(e);
  }
}
DemoBroken _asBroken(Object e) => DemoBroken();
''',
        });
        expect(
          <String>[
            for (final _Finding f in s.findings)
              '${f.rule} ${f.line} ${f.what}',
          ],
          <String>[
            '4 15 on Object 罩住 FushiDemo.instance',
            '4 23 catch 罩住 FushiDemo.instance',
            '4 30 on Error 罩住 FushiDemo.instance',
            '4 37 catch 罩住 FushiDemo.instance',
            '4 44 catch 罩住 FushiDemo.instance',
            '4 51 on Object 罩住 FushiDemo.instance',
            '4 59 catch 罩住 FushiDemo.instance',
          ],
        );
      },
    );

    group('规则 4 的 on ArgumentError 按库判', () {
      const String loaderView = '''
final class NativeLibraryUnavailableError extends Error {
  NativeLibraryUnavailableError(this.library, this.reason);
  final String library;
  final String reason;
}
final class LoadedNativeLibrary {
  LoadedNativeLibrary(this.library);
  final DynamicLibrary library;
  NativeLibraryUnavailableError missingSymbols(String domain, Object error) =>
      NativeLibraryUnavailableError(domain, '\$error');
}
''';
      const String sharedLibrary = '''
const NativeLibrarySpec kFushiDemoSpec = NativeLibrarySpec.rust(
  name: 'fushi_demo',
  check: _checkBindings,
);
String? _checkBindings(DynamicLibrary lib) {
  FushiDemoBindings(lib);
  return null;
}
final class FushiDemoBindings {
  FushiDemoBindings(DynamicLibrary lib)
    : run = lib.lookupFunction<Int32 Function(), int Function()>('fd_run');
  final int Function() run;
}
class FushiDemo {
  FushiDemo._(LoadedNativeLibrary loaded)
    : bindings = FushiDemoBindings(loaded.library),
      loaded = loaded;
  final FushiDemoBindings bindings;
  final LoadedNativeLibrary loaded;
  static FushiDemo? _default;
  static FushiDemo get instance =>
      _default ??= FushiDemo._(NativeLibraryLoader.load(kFushiDemoSpec));
  int call() => bindings.run();
}
''';
      // [handlers] 是 `try { return ExtraBindings._(…); }` 后面接的处理块；null = 不包 `try`。
      String extraBindingsCatching(String? handlers) =>
          '''
final class ExtraBindings {
  ExtraBindings._(DynamicLibrary lib)
    : extra = lib.lookupFunction<Int32 Function(), int Function()>('fd_extra');
  final int Function() extra;
  static ExtraBindings of(FushiDemo demo) {
${handlers != null ? '''
    try {
      return ExtraBindings._(demo.loaded.library);
    } $handlers''' : '''
    return ExtraBindings._(demo.loaded.library);'''}
  }
}
''';
      String extraBindings({required bool converts}) => extraBindingsCatching(
        converts
            ? '''on ArgumentError catch (e) {
      throw demo.loaded.missingSymbols('extra', e.message ?? e);
    }'''
            : null,
      );
      const String user = '''
int use() {
  try {
    return FushiDemo.instance.call();
  } on ArgumentError {
    return 0;
  }
}
''';

      test('经唯一加载器、查符号失败都换成了加载异常：on ArgumentError 不算罩住入口', () {
        final _Scan s = run(<String, String>{
          'packages/fushi_ffi_view/lib/src/native_library.dart': loaderView,
          'packages/fushi_demo/lib/src/demo_library.dart': sharedLibrary,
          'packages/fushi_demo/lib/src/extra.dart': extraBindings(
            converts: true,
          ),
          'fushi/lib/src/demo_user.dart': user,
        });
        expect(s.findings, isEmpty, reason: s.findings.join('\n'));
        expect(
          s.argumentErrorWide['fushi_demo'],
          isFalse,
          reason: '${s.argumentErrorEscapes}',
        );
      });

      test('域绑定构造时缺符号原样抛 ArgumentError：on ArgumentError 照样算罩住入口', () {
        final _Scan s = run(<String, String>{
          'packages/fushi_ffi_view/lib/src/native_library.dart': loaderView,
          'packages/fushi_demo/lib/src/demo_library.dart': sharedLibrary,
          'packages/fushi_demo/lib/src/extra.dart': extraBindings(
            converts: false,
          ),
          'fushi/lib/src/demo_user.dart': user,
        });
        expect(s.argumentErrorWide['fushi_demo'], isTrue);
        expect(
          s.argumentErrorEscapes['fushi_demo'],
          startsWith('packages/fushi_demo/lib/src/extra.dart:'),
        );
        expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
          '4 on ArgumentError 罩住 FushiDemo.instance',
        ]);
      });

      // Dart 只走第一个接得住的处理块：前面的块不换（转抛 / 吞掉）时，后面那个换成加载异常的块
      // 到不了，查符号点不算换掉。
      for (final (String label, String handlers) in <(String, String)>[
        (
          'on ArgumentError { rethrow; } on Error { throw missingSymbols }',
          '''on ArgumentError {
      rethrow;
    } on Error catch (e) {
      throw demo.loaded.missingSymbols('extra', e);
    }''',
        ),
        (
          'on ArgumentError { return null; } on Object { throw missingSymbols }',
          '''on ArgumentError {
      return null;
    } on Object catch (e) {
      throw demo.loaded.missingSymbols('extra', e);
    }''',
        ),
        (
          'catch (e) { throw e; }，外层没有 try 接',
          '''catch (e) {
      throw e;
    }''',
        ),
      ]) {
        test('第一个接得住的处理块不换：$label 照样算罩住入口', () {
          final _Scan s = run(<String, String>{
            'packages/fushi_ffi_view/lib/src/native_library.dart': loaderView,
            'packages/fushi_demo/lib/src/demo_library.dart': sharedLibrary,
            'packages/fushi_demo/lib/src/extra.dart': extraBindingsCatching(
              handlers,
            ),
            'fushi/lib/src/demo_user.dart': user,
          });
          expect(
            s.argumentErrorWide['fushi_demo'],
            isTrue,
            reason: '${s.argumentErrorEscapes}',
          );
          expect(
            s.findings.map((_Finding f) => '${f.rule} ${f.what}'),
            contains('4 on ArgumentError 罩住 FushiDemo.instance'),
          );
        });
      }

      test('前面只接子类型（on RangeError）不挡路：后面换成加载异常的块照样算换掉', () {
        final _Scan s = run(<String, String>{
          'packages/fushi_ffi_view/lib/src/native_library.dart': loaderView,
          'packages/fushi_demo/lib/src/demo_library.dart': sharedLibrary,
          'packages/fushi_demo/lib/src/extra.dart': extraBindingsCatching(
            '''on RangeError {
      return null;
    } on ArgumentError catch (e) {
      throw demo.loaded.missingSymbols('extra', e);
    }''',
          ),
          'fushi/lib/src/demo_user.dart': user,
        });
        expect(
          s.argumentErrorWide['fushi_demo'],
          isFalse,
          reason: '${s.argumentErrorEscapes}',
        );
      });

      test('内层原样转抛、外层换成加载异常：算换掉', () {
        final _Scan s = run(<String, String>{
          'packages/fushi_ffi_view/lib/src/native_library.dart': loaderView,
          'packages/fushi_demo/lib/src/demo_library.dart': sharedLibrary,
          'packages/fushi_demo/lib/src/extra.dart':
              extraBindingsCatching('''on ArgumentError catch (e) {
      throw demo.loaded.missingSymbols('extra', e);
    }''').replaceFirst('return ExtraBindings._(demo.loaded.library);', '''try {
        return ExtraBindings._(demo.loaded.library);
      } on ArgumentError {
        rethrow;
      }'''),
          'fushi/lib/src/demo_user.dart': user,
        });
        expect(
          s.argumentErrorWide['fushi_demo'],
          isFalse,
          reason: '${s.argumentErrorEscapes}',
        );
      });

      test('库自己裸开库：on ArgumentError 照样算罩住入口', () {
        final _Scan s = run(<String, String>{
          'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
          'fushi/lib/src/demo_user.dart': user,
        });
        expect(s.argumentErrorWide['fushi_demo'], isTrue);
        expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
          '4 on ArgumentError 罩住 FushiDemo.instance',
        ]);
      });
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

    test('表达式形态的错误处理：处理函数正常返回就是兜底', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
Future<int> arrowValue() =>
    Future<int>(() => FushiDemo.instance.call()).catchError((Object e) => 0);
Future<int?> blockNull() => Future<int>(() => FushiDemo.instance.call())
    .catchError((Object e, StackTrace st) {
  log(e);
  return null;
});
Future<int> thenOnError() => Future<FushiDemo>(FushiDemo.load)
    .then((FushiDemo d) => d.call(), onError: (_) => -1);
Future<int> typedOnError() =>
    Future<int>(() => FushiDemo.instance.call()).onError<Error>((e, st) => 0);
Future<int> chained() => fetch()
    .then((int v) => FushiDemo.instance.call())
    .catchError((Object e) => 0);
void cascade() {
  Future<int>(() => FushiDemo.instance.call())..catchError((Object e) => 0);
}
Future<int>? maybe(Future<int>? f) =>
    FushiDemo.instance.later?.catchError((Object e) => 0);
Stream<int> stream() =>
    Stream<int>.fromFuture(Future<int>(() => FushiDemo.instance.call()))
        .handleError((Object e) {});
Future<int> namedLoadError() => Future<int>(() => FushiDemo.instance.call())
    .onError<FushiDemoUnavailableError>((e, st) => 0);
Future<int> unseenTearOff() =>
    Future<int>(() => FushiDemo.instance.call()).catchError(_quietly);
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 .catchError 罩住 FushiDemo.instance',
        '4 .catchError 罩住 FushiDemo.instance',
        '4 .then(onError:) 罩住 FushiDemo.load',
        '4 .onError 罩住 FushiDemo.instance',
        '4 .catchError 罩住 FushiDemo.instance',
        '4 .catchError 罩住 FushiDemo.instance',
        '4 .catchError 罩住 FushiDemo.instance',
        '4 .handleError 罩住 FushiDemo.instance',
        '3 .onError',
        '4 .catchError 罩住 FushiDemo.instance',
      ]);
    });

    test('表达式形态的错误处理：抛出 / 交给错误通道 / 只接不相干的类型 / 接收者不碰入口都不红', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': demoLibrary,
        'fushi/lib/src/demo_user.dart': '''
Future<int> rethrows() => Future<int>(() => FushiDemo.instance.call())
    .catchError((Object e) => throw StateError('wrapped: \$e'));
Future<int> withStack() => Future<int>(() => FushiDemo.instance.call())
    .catchError((Object e, StackTrace st) {
  Error.throwWithStackTrace(e, st);
});
Future<int> toCompleter(Completer<int> done) =>
    Future<int>(() => FushiDemo.instance.call()).catchError(done.completeError);
Future<void> toCompleterInBody(Completer<int> done) =>
    Future<int>(() => FushiDemo.instance.call()).then(
      done.complete,
      onError: (Object e, StackTrace st) {
        done.completeError(e, st);
      },
    );
Future<int> unrelatedType() => Future<int>(() => FushiDemo.instance.call())
    .onError<TimeoutException>((e, st) => 0);
Future<int> noEntry(Future<int> f) => f.catchError((Object e) => 0);
void callback(void Function(Object) onError) {
  onError(1);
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
      // 同一个文件里的转手函数（[_Carriers]）认得出的，身份按它带着的入口记；只有跨 part 文件的那一处
      // 靠普通调用方闭包（`triggerBy`）认出，身份按调到的 helper 记。
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 catch 罩住 DemoIndex.warmUp',
        '4 catch 罩住 FushiDemo.instance',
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

    // 包里的服务：异步转发引擎命令（与 `TokenizationService.words` 同形）。
    const String demoService = '''
class DemoService {
  static Future<List<String>> words(String text) async {
    FushiDemo.instance.call();
    return <String>[text];
  }
}
''';

    test(
      'Future 数据流：入口的 Future 先流进局部变量 / 字段 / 集合 / 闭包 / 本文件的异步函数，再在兜底下 await 或处理，都红',
      () {
        final _Scan s = run(<String, String>{
          'packages/fushi_demo/lib/src/demo_library.dart':
              '$demoLibrary$demoService',
          'fushi/lib/src/demo_user.dart': '''
Future<List<String>> localThenCatchError(String text) async {
  final Future<List<String>> pending = DemoService.words(text);
  return await pending.catchError((Object _) => <String>[text]);
}
Future<List<String>> localThenTry(String text) async {
  final pending = DemoService.words(text);
  List<String> words;
  try {
    words = await pending;
  } on Object {
    words = <String>[text];
  }
  return words;
}
class FieldHolder {
  Future<List<String>>? _pending;
  void start(String text) {
    _pending = DemoService.words(text);
  }
  Future<List<String>> finish() async {
    try {
      return await _pending!;
    } catch (_) {
      return const <String>[];
    }
  }
}
Future<void> collected(List<String> texts) async {
  final List<Future<List<String>>> futures = <Future<List<String>>>[];
  for (final String t in texts) {
    futures.add(DemoService.words(t));
  }
  try {
    await Future.wait(futures);
  } catch (e) {
    return;
  }
}
Future<List<String>> viaClosure(String text) async {
  final Future<List<String>> Function() run = () => DemoService.words(text);
  try {
    return await run();
  } on Error {
    return <String>[text];
  }
}
Future<void> elementOfCollection(List<String> texts) async {
  final List<Future<List<String>>> all = <Future<List<String>>>[
    for (final String t in texts) DemoService.words(t),
  ];
  for (final Future<List<String>> f in all) {
    await f.catchError((Object _) => <String>[]);
  }
}
Future<int> viaThenChain(String text) async {
  final Future<List<String>> a = DemoService.words(text);
  final Future<int> b = a.then((List<String> w) => w.length);
  try {
    return await b;
  } on Object {
    return 0;
  }
}
class CacheHolder {
  Future<List<String>>? _cache;
  Future<List<String>> words(String text) {
    _cache ??= DemoService.words(text);
    return _cache!.onError<Object>((Object e, StackTrace st) => <String>[]);
  }
}
Future<List<String>> viaCompleter(String text) async {
  final Completer<List<String>> done = Completer<List<String>>();
  done.complete(DemoService.words(text));
  try {
    return await done.future;
  } catch (_) {
    return <String>[];
  }
}
class ThisWriter {
  Future<List<String>>? pending;
  void start(String text) {
    this.pending = DemoService.words(text);
  }
  Future<List<String>> finish() =>
      pending!.then((List<String> w) => w, onError: (Object _) => <String>[]);
}
''',
        });
        expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
          // 按出现顺序：localThenCatchError、localThenTry、FieldHolder、collected、viaClosure、
          // elementOfCollection、viaThenChain、CacheHolder、viaCompleter、ThisWriter。
          '4 .catchError 罩住 DemoService.words',
          '4 on Object 罩住 DemoService.words',
          '4 catch 罩住 DemoService.words',
          '4 catch 罩住 DemoService.words',
          '4 on Error 罩住 DemoService.words',
          '4 .catchError 罩住 DemoService.words',
          '4 on Object 罩住 DemoService.words',
          '4 .onError 罩住 DemoService.words',
          '4 catch 罩住 DemoService.words',
          '4 .then(onError:) 罩住 DemoService.words',
        ]);
      },
    );

    test('Future 数据流：存的是完成值、处理块把加载异常传出去、只接业务异常、别的函数里的同名变量、只是写它，都不红', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart':
            '$demoLibrary$demoService',
        'fushi/lib/src/demo_user.dart': '''
Future<int> awaitedValue(String text) async {
  final List<String> words = await DemoService.words(text);
  try {
    return words.length;
  } catch (_) {
    return 0;
  }
}
Future<List<String>> businessOnly(String text) async {
  final Future<List<String>> pending = DemoService.words(text);
  try {
    return await pending;
  } on FormatException {
    return <String>[text];
  }
}
Future<List<String>> passesOn(String text) async {
  final Future<List<String>> pending = DemoService.words(text);
  try {
    return await pending;
  } catch (e) {
    log(e);
    rethrow;
  }
}
Future<List<String>> other(Future<List<String>> pending) async {
  try {
    return await pending;
  } catch (_) {
    return <String>[];
  }
}
// 转手函数按作用域解析：别的对象的同名成员不是它；只接业务异常不红。
class Other {
  Future<List<String>> split(String t) async => <String>[t];
}
Future<List<String>> split(String text) => DemoService.words(text);
Future<List<String>> otherObjectSameName(Other o, String t) async {
  try {
    return await o.split(t);
  } catch (_) {
    return <String>[];
  }
}
Future<List<String>> businessOnlyViaHelper(String t) async {
  try {
    return await split(t);
  } on FormatException {
    return <String>[t];
  }
}
// `.ignore()` 之后又 await 同一个 Future：错误在 await 处照样抛出。
Future<List<String>> ignoredThenAwaited(String t) async {
  final Future<List<String>> pending = DemoService.words(t);
  pending.ignore();
  return await pending;
}
// 转手方法撕下来当回调交出去：它在别处（流的事件里）跑，抛出的不经这里的处理块。
class Listener {
  Future<void> _onText(String t) async {
    await DemoService.words(t);
  }
  void attach(Stream<String> texts) {
    try {
      texts.listen(_onText);
    } catch (_) {}
  }
}
class Resetter {
  Future<List<String>>? _pending;
  void start(String text) {
    _pending = DemoService.words(text);
  }
  void reset() {
    try {
      _pending = null;
    } catch (_) {}
  }
}
''',
      });
      // `other` 的形参是跨函数的数据流，按文件头「看不见的」交给行为测试（偏松，写明了边界）。
      expect(s.findings, isEmpty, reason: s.findings.join('\n'));
    });

    test(
      '转手函数（BUG-5633）：入口经本文件函数 / 方法 / getter 转手，再在兜底下 await 或调用，都红；.ignore() 也红',
      () {
        final _Scan s = run(<String, String>{
          'packages/fushi_demo/lib/src/demo_library.dart':
              '$demoLibrary$demoService',
          'fushi/lib/src/demo_user.dart': '''
Future<List<String>> _split(String text) => DemoService.words(text);
Future<List<String>> viaLocalHelper(String text) async {
  try {
    return await _split(text);
  } catch (_) {
    return <String>[text];
  }
}
Future<List<String>> _twice(String text) => _split(text);
Future<List<String>> viaHelperOfHelper(String text) async {
  try {
    return await _twice(text);
  } on Object {
    return <String>[];
  }
}
class Holder {
  Future<List<String>> _load(String t) async => DemoService.words(t);
  static Future<List<String>> loadStatic(String t) => DemoService.words(t);
  Future<List<String>> viaMember(String t) async {
    try {
      return await _load(t);
    } catch (_) {
      return <String>[];
    }
  }
  Future<List<String>> viaThis(String t) async {
    try {
      return await this._load(t);
    } catch (_) {
      return <String>[];
    }
  }
  Future<List<String>> viaStored(String t) async {
    final pending = _load(t);
    try {
      return await pending;
    } on Error {
      return <String>[];
    }
  }
  Future<List<String>> get _pending => DemoService.words('x');
  Future<List<String>> viaGetter() async {
    try {
      return await _pending;
    } catch (_) {
      return <String>[];
    }
  }
}
Future<List<String>> viaStatic(String t) =>
    Holder.loadStatic(t).catchError((Object _) => <String>[]);
int _syncUse() => FushiDemo.instance.call();
int viaSyncHelper() {
  try {
    return _syncUse();
  } catch (_) {
    return 0;
  }
}
void fireAndForget(String t) {
  DemoService.words(t).ignore();
}
''',
        });
        expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
          '4 catch 罩住 DemoService.words',
          '4 on Object 罩住 DemoService.words',
          '4 catch 罩住 DemoService.words',
          '4 catch 罩住 DemoService.words',
          '4 on Error 罩住 DemoService.words',
          '4 catch 罩住 DemoService.words',
          '4 .catchError 罩住 DemoService.words',
          '4 catch 罩住 FushiDemo.instance',
          '4 .ignore 罩住 DemoService.words',
        ]);
      },
    );

    test(
      '信封丢类型：引擎客户端用业务异常结束在等的请求时，on Exception / on <信封类型> / onError<Exception> 罩住命令都红；信封带原对象时不红',
      () {
        String client(String kind) =>
            '''
class DemoLookupException $kind {
  DemoLookupException(this.message);
  final String message;
}
class DemoClient {
  static final DemoClient instance = DemoClient();
  final Map<int, Completer<Object?>> _waiting = <int, Completer<Object?>>{};
  Future<Object?> lookup(String q) {
    final Completer<Object?> c = Completer<Object?>();
    _waiting[0] = c;
    return c.future;
  }
  void _onReply(int id, String? error) {
    final DemoLookupException gone = DemoLookupException(error!);
    _waiting.remove(id)!.completeError(gone);
  }
}
''';
        const String user = '''
Future<Object?> businessCatch(String q) async {
  try {
    return await DemoClient.instance.lookup(q);
  } on Exception {
    return null;
  }
}
Future<Object?> envelopeCatch(String q) async {
  try {
    return await DemoClient.instance.lookup(q);
  } on DemoLookupException {
    return null;
  }
}
Future<Object?> viaOnError(String q) => DemoClient.instance
    .lookup(q)
    .onError<Exception>((Object e, StackTrace st) => null);
''';
        _Scan scanWith(String kind) => _Scan.of(
          <_AlwaysCrate>[crate],
          <String, _Parsed>{
            'packages/fushi_demo/lib/src/demo_library.dart': _Parsed.of(
              'packages/fushi_demo/lib/src/demo_library.dart',
              '$demoLibrary${client(kind)}',
            ),
            'fushi/lib/src/demo_user.dart': _Parsed.of(
              'fushi/lib/src/demo_user.dart',
              user,
            ),
          },
          gates: const <String, List<String>>{
            'packages/fushi_demo/lib/src/demo_library.dart': <String>[
              'DemoClient.lookup',
            ],
          },
        );
        final _Scan lossy = scanWith('implements Exception');
        expect(
          lossy.findings.map((_Finding f) => '${f.rule} ${f.what}'),
          <String>[
            '4 on Exception 罩住 DemoClient.lookup',
            '4 on DemoLookupException 罩住 DemoClient.lookup',
            '4 .onError 罩住 DemoClient.lookup',
          ],
        );
        final _Scan intact = scanWith('extends Error');
        expect(intact.findings, isEmpty, reason: intact.findings.join('\n'));
      },
    );

    test(
      '信封丢类型（共享包形态）：worker 侧 IsolateReply.sendError / 宿主侧 failAll 交出就地构造的业务异常也算；交原对象 / Error 不算',
      () {
        // 真实的共享包源码：sendError 是公开类的静态转发、failAll 是公开类的实例转发，
        // 都由 [_Channels] 从源码认出，不手写名单。
        const String shared =
            'packages/fushi_isolate_reply/lib/fushi_isolate_reply.dart';
        final String sharedSource = File(
          p.join('..', shared),
        ).readAsStringSync().replaceAll('\r\n', '\n');
        String client(String workerSends, String hostFails) =>
            '''
class DemoLookupException implements Exception {
  DemoLookupException(this.message);
  final String message;
}
final class DemoEngineGone extends Error {}
class DemoClient {
  static final DemoClient instance = DemoClient();
  final PendingIsolateReplies<Object?> _pending =
      PendingIsolateReplies<Object?>();
  SendPort? _worker;
  Future<Object?> lookup(String q) {
    final ({int id, Future<Object?> result}) r = _pending.open();
    _worker!.send((r.id, q));
    return r.result;
  }
  void _onDeath(Object? message) {
    $hostFails
  }
}
void demoWorkerFailed(SendPort host, int id, Object error, StackTrace stack) {
  $workerSends
}
''';
        const String user = '''
Future<Object?> businessCatch(String q) async {
  try {
    return await DemoClient.instance.lookup(q);
  } on Exception {
    return null;
  }
}
''';
        _Scan scanWith(String workerSends, String hostFails) => _Scan.of(
          <_AlwaysCrate>[crate],
          <String, _Parsed>{
            'packages/fushi_demo/lib/src/demo_library.dart': _Parsed.of(
              'packages/fushi_demo/lib/src/demo_library.dart',
              '$demoLibrary${client(workerSends, hostFails)}',
            ),
            shared: _Parsed.of(shared, sharedSource),
            'fushi/lib/src/demo_user.dart': _Parsed.of(
              'fushi/lib/src/demo_user.dart',
              user,
            ),
          },
          gates: const <String, List<String>>{
            'packages/fushi_demo/lib/src/demo_library.dart': <String>[
              'DemoClient.lookup',
            ],
          },
        );
        const String sendsOriginal =
            'IsolateReply.sendError(host, id, error, stack);';
        const String failsWithError = '_pending.failAll(DemoEngineGone());';
        for (final (String worker, String host) in <(String, String)>[
          (
            "IsolateReply.sendError(host, id, DemoLookupException('\$error'), stack);",
            failsWithError,
          ),
          (
            "final DemoLookupException wrapped = DemoLookupException('\$error');\n"
                '    IsolateReply.sendError(host, id, wrapped, stack);',
            failsWithError,
          ),
          (sendsOriginal, "_pending.failAll(DemoLookupException('gone'));"),
          (
            sendsOriginal,
            "final DemoLookupException gone = DemoLookupException('gone');\n"
                '    _pending.failAll(gone);',
          ),
        ]) {
          final _Scan lossy = scanWith(worker, host);
          expect(
            lossy.findings.map((_Finding f) => '${f.rule} ${f.what}'),
            <String>['4 on Exception 罩住 DemoClient.lookup'],
            reason: 'worker: $worker\nhost: $host',
          );
        }
        final _Scan intact = scanWith(sendsOriginal, failsWithError);
        expect(intact.findings, isEmpty, reason: intact.findings.join('\n'));
      },
    );

    test('转发函数与状态事件通道：形参值流进错误通道 / StreamController 才算转交', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart':
            '$demoLibrary$demoService',
        'fushi/lib/src/demo_user.dart': '''
class Status {
  const Status(this.failed, {this.error});
  final bool failed;
  final Object? error;
}
class Service {
  final StreamController<Status> _status = StreamController<Status>.broadcast();
  final Map<int, Completer<int>> _waiting = <int, Completer<int>>{};
  final List<Object> _seen = <Object>[];
  bool _closed = false;
  void _set(Status status) {
    if (!_status.isClosed) _status.add(status);
  }
  void _failed(Object error, StackTrace stack) {
    if (!_closed) _set(Status(true, error: error));
  }
  void _die(Object error, [StackTrace? stack]) {
    for (final Completer<int> c in _waiting.values) {
      c.completeError(error, stack);
    }
    _waiting.clear();
  }
  void _report(String what, Object error) {
    _seen.add(what);
  }
  void _keep(Object error) {
    _seen.add(error);
  }
  Future<int?> toStateThenNull() async {
    try {
      return (await DemoService.words('a')).length;
    } on Object catch (error, stack) {
      _failed(error, stack);
      return null;
    }
  }
  Future<void> toWaiters() async {
    try {
      await DemoService.words('a');
    } catch (error, stack) {
      _die(error, stack);
    }
  }
  Future<List<String>> tearOff() =>
      DemoService.words('a').catchError(_die);
  Future<int?> toStateThenValue() async {
    try {
      return (await DemoService.words('a')).length;
    } on Object catch (error, stack) {
      _failed(error, stack);
      return 0;
    }
  }
  Future<void> forwardsOtherParameter() async {
    try {
      await DemoService.words('a');
    } catch (error) {
      _report('words failed', error);
    }
  }
  Future<void> addsToPlainList() async {
    try {
      await DemoService.words('a');
    } catch (error) {
      _keep(error);
    }
  }
  Future<int?> errorChannelThenNull() async {
    try {
      return (await DemoService.words('a')).length;
    } catch (error, stack) {
      _die(error, stack);
      return null;
    }
  }
}
''',
      });
      expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
        '4 on Object 罩住 DemoService.words',
        '4 catch 罩住 DemoService.words',
        '4 catch 罩住 DemoService.words',
        '4 catch 罩住 DemoService.words',
      ]);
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
/// 装载步骤、不再直接引用加载入口；本文件的转手函数（[_Carriers]）沿 `_initialiseOnce` 认出它带着
/// `FushiDicts.loadPendingAsync`，身份按那个入口记（与合流前同一个身份）。
///
/// 两条都是**加载失败的终点**（`dict add` 自己那条已收掉：它先发「确认原生库可用」的引擎
/// 命令、不接加载失败，交给 CLI 的总出口；服务端各命令共用那一个出口，取代了每个命令各自
/// 点名接的写法）：处理块所在的函数就是进程 / 启动链的最外层出口，失败在那里
/// 变成用户看得见的终态（专屏、失败遮罩、非零退出码），程序没有带着「没加载上」继续跑，再往外抛只会
/// 落到没人接的 zone。每条的理由写在表里。它们被登记而不是被规则放行：守卫认不出「这个函数是终点」，
/// 所以由身份（规则|文件|处理块罩住的入口）逐条点名，同一个入口多一处兜底、或换一个入口，都会对不上。
///
/// 跨 isolate 的错误信封不再有登记项：RWKV 的两个 worker 改走共享包 `fushi_isolate_reply`，失败以
/// 原错误对象回到宿主，不需要在对面认出类型再重建（BUG-5640）。
const Map<String, String> _registered = <String, String>{
  '4|fushi/lib/src/models/app_model.dart|catch 罩住 FushiDicts.loadPendingAsync':
      '终点：三条初始化入口共用的唯一失败边界 _runInitialisation。调用方是启动流程本身（main 早已 runApp），'
      '任何失败——含原生库加载失败——都交给 @failureOutlet _recordInitFailure：主进程落专屏 / 「初始化失败」屏，'
      ':popup 与复习写入宿主记进 initError；_isInitialised 保持 false，不拿默认值往下跑，再抛没有人接',
  '3|packages/fushi_server/lib/src/cli.dart|on NativeLibraryUnavailableError':
      '终点：fushi_server CLI 的总出口（runFushiServerCli，main 只把它的返回值交给进程退出码）。'
      '任何命令里第一方原生库加载失败（serve 启动、dict add 先探 fushidicts、其余命令首次用到的库）'
      '= 命令失败：经 CommandIo.fail 写出加载器的逐候选原因与修法、以 69（EX_UNAVAILABLE）退出，'
      '没有带着缺库的引擎继续跑',
};

/// [_registered] 的条数上限。只许调小。
const int _registeredCeiling = 2;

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

/// 表达式形态的错误处理：`<接收者>.catchError(h)`、`<接收者>.then(…, onError: h)`、
/// `<接收者>.onError<E>(h)`、`<接收者>.handleError(h)`（含 `?.` 与级联 `..`）。接收者链就是
/// 它罩住的「`try` 体」，处理函数 `h` 就是「处理块」：`h` 正常返回（不管返回什么值，或什么都不
/// 返回）就是把失败换成了一个完成值，与 `catch` 里 `return` 同一回事。
final class _ExpressionHandler {
  _ExpressionHandler({
    required this.offset,
    required this.form,
    required this.receiverStart,
    required this.receiverEnd,
    required this.type,
    required this.variable,
    required this.bodyStart,
    required this.bodyEnd,
    required this.tearOff,
    this.ignores = false,
  });

  /// `.catchError` 那个 `.` 的下标。
  final int offset;

  /// `.catchError` / `.then(onError:)` / `.onError` / `.handleError`。
  final String form;

  /// 接收者链在文件里的下标范围 `[receiverStart, receiverEnd)`。
  final int receiverStart;
  final int receiverEnd;

  /// `.onError<E>` 的 `E`；其余形态（接住一切）为 null。
  final String? type;

  /// 处理函数第一个形参的名字（装着这次的异常）；`_` / 没有为 null。
  final String? variable;

  /// 处理函数是闭包时它的体：块体的内容，或 `=>` 后面的表达式。不是闭包时都是 -1。
  final int bodyStart;
  final int bodyEnd;

  /// 处理函数不是闭包时它的原文（tear-off：`completer.completeError`、`_onFail`）。
  final String? tearOff;

  /// `.ignore()`：没有处理函数，失败直接丢掉——永远算没传出去（接收者之后还被读的除外，见
  /// [_Scan.of]：错误仍在那次读 / `await` 处抛出）。
  final bool ignores;
}

/// `<接收者>.ignore()`：Future 上丢掉错误的 API。
final RegExp _ignoreCall = RegExp(r'\.\s*ignore\s*\(\s*\)');

final RegExp _expressionHandlerCall = RegExp(
  r'\.\s*(catchError|onError|then|handleError)\s*'
  r'(?:<\s*([A-Za-z_][\w.]*)[^<>()]*>)?\s*\(',
);
final RegExp _namedArgument = RegExp(r'\s*([A-Za-z_]\w*)\s*:(?!:)');
final RegExp _closureModifier = RegExp(r'(?:async\*?|sync\*)\s*');

/// 往回找接收者时碰到就停的关键字（它们后面才是表达式）。
const Set<String> _receiverStops = <String>{
  'await',
  'return',
  'throw',
  'yield',
  'if',
  'while',
  'switch',
  'case',
  'in',
  'is',
  'as',
  'else',
  'new',
  'const',
  'final',
  'var',
};

/// 源码里每一处表达式形态的错误处理。
Iterable<_ExpressionHandler> _expressionHandlers(String code) sync* {
  for (final RegExpMatch m in _expressionHandlerCall.allMatches(code)) {
    final int open = m.end - 1;
    final int close = _matchParen(code, open);
    // 实参：深度 0 的逗号切开，记下标。
    final List<(int, int)> args = <(int, int)>[];
    int depth = 0;
    int from = open + 1;
    for (int i = open + 1; i < close; i++) {
      final String c = code[i];
      if (c == '(' || c == '[' || c == '{') depth++;
      if (c == ')' || c == ']' || c == '}') depth--;
      if (depth == 0 && c == ',') {
        args.add((from, i));
        from = i + 1;
      }
    }
    if (code.substring(from, close).trim().isNotEmpty) args.add((from, close));
    final String form = m[1]!;
    (int, int)? handler;
    for (final (int s, int e) in args) {
      final Match? named = _namedArgument.matchAsPrefix(code, s);
      if (form == 'then') {
        if (named != null && named.group(1) == 'onError') {
          handler = (named.end, e);
        }
      } else if (named == null) {
        handler = (s, e);
        break;
      }
    }
    if (handler == null) continue;
    final int receiverEnd = m.start > 0 && code[m.start - 1] == '?'
        ? m.start - 1
        : m.start;
    final int receiverStart = _receiverStart(
      code,
      receiverEnd > 0 && code[receiverEnd - 1] == '.'
          ? receiverEnd - 1
          : receiverEnd,
    );
    final (int hs, int he) = handler;
    final int t = _skipSpace(code, hs);
    int bodyStart = -1;
    int bodyEnd = -1;
    String? variable;
    if (t < he && code[t] == '(') {
      final int params = _matchParen(code, t);
      int after = _skipSpace(code, params + 1);
      final Match? modifier = _closureModifier.matchAsPrefix(code, after);
      if (modifier != null) after = modifier.end;
      if (code.startsWith('=>', after)) {
        bodyStart = after + 2;
        bodyEnd = he;
      } else if (after < he && code[after] == '{') {
        bodyStart = after + 1;
        bodyEnd = _matchBrace(code, after);
      }
      if (bodyStart >= 0) {
        final String first = _splitTopLevel(
          code.substring(t + 1, params),
          ',',
        ).first.replaceAll(RegExp(r'[\[\]{}]'), '');
        final List<RegExpMatch> words = _identifier.allMatches(first).toList();
        final String? name = words.isEmpty ? null : words.last[0];
        variable = name == null || RegExp(r'^_+$').hasMatch(name) ? null : name;
      }
    }
    yield _ExpressionHandler(
      offset: m.start,
      form: form == 'then' ? '.then(onError:)' : '.$form',
      receiverStart: receiverStart,
      receiverEnd: receiverEnd,
      type: m[2]?.split('.').last,
      variable: variable,
      bodyStart: bodyStart,
      bodyEnd: bodyEnd,
      tearOff: bodyStart < 0
          ? code.substring(hs, he).replaceAll(RegExp(r'\s+'), '')
          : null,
    );
  }
  for (final RegExpMatch m in _ignoreCall.allMatches(code)) {
    final int receiverEnd = m.start > 0 && code[m.start - 1] == '?'
        ? m.start - 1
        : m.start;
    yield _ExpressionHandler(
      offset: m.start,
      form: '.ignore',
      receiverStart: _receiverStart(
        code,
        receiverEnd > 0 && code[receiverEnd - 1] == '.'
            ? receiverEnd - 1
            : receiverEnd,
      ),
      receiverEnd: receiverEnd,
      type: null,
      variable: null,
      bodyStart: -1,
      bodyEnd: -1,
      tearOff: null,
      ignores: true,
    );
  }
}

/// [end] 处（`.`、`?.` 或级联 `..` 的下标）之前那条后缀链表达式的起点：沿标识符、`.` / `?.`、
/// 后缀 `!`、调用 / 下标的括号与类型实参往回走，碰到别的（运算符、关键字、左括号、语句边界）就停。
int _receiverStart(String code, int end) {
  int start = end;
  int i = _skipSpaceBack(code, end - 1);
  // 刚吃进去的是括号组（前面可以直接接调用名 / 类型实参）。
  bool afterGroup = false;
  // 下一个往回吃的得是操作数（刚吃了 `.` / 后缀 `!`，或还什么都没吃）。
  bool needOperand = true;
  while (i >= 0) {
    final String c = code[i];
    if (c == ')' || c == ']') {
      if (!needOperand && !afterGroup) break;
      final String openChar = c == ')' ? '(' : '[';
      int depth = 0;
      int j = i;
      for (; j >= 0; j--) {
        if (code[j] == c) depth++;
        if (code[j] == openChar && --depth == 0) break;
      }
      if (j < 0) break;
      start = j;
      i = _skipSpaceBack(code, j - 1);
      afterGroup = true;
      needOperand = false;
      continue;
    }
    if (c == '>' && afterGroup && i > 0 && code[i - 1] != '=') {
      int depth = 0;
      int j = i;
      for (; j >= 0; j--) {
        if (code[j] == '>') depth++;
        if (code[j] == '<' && --depth == 0) break;
        if (code[j] == ';' || code[j] == '{' || code[j] == '}') {
          j = -1;
          break;
        }
      }
      if (j < 0) break;
      start = j;
      i = _skipSpaceBack(code, j - 1);
      continue;
    }
    if (_wordChar.hasMatch(c)) {
      if (!needOperand && !afterGroup) break;
      final String word = _wordEndingAt(code, i);
      if (_receiverStops.contains(word)) break;
      start = i - word.length + 1;
      i = _skipSpaceBack(code, start - 1);
      afterGroup = false;
      needOperand = false;
      continue;
    }
    if (c == '!' &&
        needOperand &&
        i > 0 &&
        (code[i - 1] == ')' ||
            code[i - 1] == ']' ||
            _wordChar.hasMatch(code[i - 1]))) {
      // 后缀非空断言（`x!.catchError`）：它前面紧挨着的才是操作数。
      i--;
      continue;
    }
    if (c == '.' && !needOperand) {
      i = _skipSpaceBack(code, i - (i > 0 && code[i - 1] == '?' ? 2 : 1));
      needOperand = true;
      afterGroup = false;
      continue;
    }
    break;
  }
  return start;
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
    required this.start,
  });

  final String file;

  /// 声明在文件里的起点（[text] 从这里开始）。
  final int start;
  int get end => start + text.length;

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
      out.errorHandlers.addAll(_expressionHandlers(out.code));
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

  /// 表达式形态的错误处理（`.catchError` / `.then(onError:)` / `.onError` / `.handleError`）。
  final List<_ExpressionHandler> errorHandlers = <_ExpressionHandler>[];

  /// 本文件里能把异常交出去的通道（[_Channels]）。
  late final _Channels channels = _Channels.of(this);

  /// 只按本文件判定的通道（[_Scan.of] 在挂上跨文件转发表**之前**第一次取它）：汇总跨文件的
  /// 静态 / 实例转发表用。按文件缓存——变异重扫复用没改的文件，不必每次重算。
  late final _Channels localChannels = _Channels.of(this);

  /// 全部文件里公开类的静态转发函数（[_Scan.of] 每次扫描前挂上，见 [_Channels.qualified]）。
  Map<String, _Forwarder> qualified = const <String, _Forwarder>{};

  /// 全部文件里公开类的实例转发方法（`类型.成员` → 转发的形参，[_Scan.of] 挂上）：接收者的声明
  /// 类型在本文件里写明时按它解析（`final PendingIsolateReplies<X> _pending` 的
  /// `_pending.failAll(e)`）。
  Map<String, _Forwarder> instanceQualified = const <String, _Forwarder>{};

  /// [instanceQualified] 里出现过的成员名（粗筛：别的成员名不必去解析接收者的类型）。
  Set<String> instanceMembers = const <String>{};

  /// 本文件里可能把值存起来的写入点（[_CarrierSite]，Future 数据流用）。
  late final List<_CarrierSite> carrierSites = _carrierSites(this);

  /// 声明（成员 / 顶层函数）里包住 [offset] 的最内层那个。
  _Unit? unitAt(int offset) {
    _Unit? best;
    for (final _Unit u in units) {
      if (offset < u.start || offset >= u.end) continue;
      if (best == null || u.start >= best.start) best = u;
    }
    return best;
  }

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
      final _Unit? unit = _parseUnit(file, container, decl, base + start);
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

_Unit? _parseUnit(String file, String? container, String decl, int start) {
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
    start: start,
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

/// 抛 `ArgumentError` 的开库 / 查符号调用：`DynamicLibrary.open/process(`、`.lookup<` /
/// `.lookupFunction<`（`NativeFn(sym, (s) => lib.lookupFunction<…>(s))` 在构造时就查）。
final RegExp _argumentErrorSite = RegExp(
  r'\bDynamicLibrary\s*\.\s*(?:open|process)\s*\(|\.\s*lookup(?:Function)?\s*<',
);

/// `NativeLibrarySpec(…, check: _checkBindings, …)`：加载器在 `_validate` 里调它，里头抛的
/// `ArgumentError` 记成候选的失败原因，最后统一抛加载异常。
final RegExp _specCheck = RegExp(r'\bcheck\s*:\s*([A-Za-z_]\w*)\s*[,)]');

/// 一次构造：`X(`、`X._(`、`X.named(`（`X` 大写开头）。
final RegExp _constructs = RegExp(r'\b([A-Z]\w*)(?:\s*\.\s*_?\w*)?\s*\(');

/// 声明前缀里只有这些修饰词：构造函数自己的声明。
final RegExp _constructorPrefix = RegExp(
  r'^(?:\s|const\b|factory\b|external\b)*$',
);
final RegExp _lazyField = RegExp(r'^\s*(?:static|late)\b');
final RegExp _rethrows = RegExp(r'\brethrow\b|\bthrowWithStackTrace\b');
final RegExp _throwKeyword = RegExp(r'\bthrow\s+');

/// 规则 4 的「`on ArgumentError` 罩得住某个库的加载失败吗」按库判（复审 PR #4679）。
///
/// `DynamicLibrary.open` 与 `lookup` / `lookupFunction` 缺符号抛的都是 `ArgumentError`。库自己裸开库、
/// 或查符号的失败没在绑定层换掉时，它会原样冒到入口之外，`on ArgumentError` 就是兜住加载失败的
/// 宽类型。经唯一加载器（`NativeLibraryLoader`）开库、每个查符号的地方都把 `ArgumentError` 换成了
/// 加载异常的库则不然：调用方的 `on ArgumentError` 接不到它的加载失败，把它算宽类型是误报，只会
/// 逼业务代码写一条「点名加载异常并转抛」的死子句去迁就。
///
/// 库的 scope（Dart 包 `lib/` + 绑定文件）里每一个 [_argumentErrorSite] 都得落在下面之一，库的
/// `ArgumentError` 才算不冒出来（[escapes] 返回 false）：
///
/// - 在一个 `try` 体里，它的某个 `on ArgumentError` / `on Error` / `on Object` / 裸 `catch` 处理块
///   一定把失败**换成加载异常**再抛（[_converts]：每条路径都传出去、没有 `rethrow`、每个 `throw`
///   就地构造加载异常类型或调一个声明返回加载异常类型的函数，如 `missingSymbols(…)`）；
/// - 在某个类的构造函数 / 非 `static`、非 `late` 的实例字段初始化式里（构造时就查），而这个类
///   要么在 `NativeLibrarySpec` 的 `check:` 函数里整份构造过（加载器已验过这份符号表），要么它在
///   scope 里的每个构造点都同样满足这两条（递归：`_ArchiveBindings.of` 在 `try` 里构造
///   `_ArchiveBindings._`，处理块抛 `missingSymbols`）。
///
/// 此外库得经唯一加载器开库（scope 里提到 `NativeLibraryLoader.`）。`static` / `late` 字段、普通
/// 方法里的查符号在调用时才发生，只认第一条。
final class _ArgumentErrorEscape {
  _ArgumentErrorEscape({
    required this.parsed,
    required Set<String> loadTypes,
    required this.kinds,
  }) : _loadFactories = <String>{
         for (final _Parsed f in parsed.values)
           for (final _Unit u in f.units)
             if (loadTypes.contains(u.type.trim()) && u.type != u.container)
               u.name,
       };

  final Map<String, _Parsed> parsed;
  final _ThrowableKinds kinds;

  /// 声明返回加载异常类型的函数 / 方法名（`missingSymbols`）。
  final Set<String> _loadFactories;

  /// 最近一次 [escapes] 判为「冒出来」的原因（`文件:行`）；没冒出来为 null。
  String? lastEscape;

  /// 库的 `ArgumentError` 会不会原样冒到绑定层之外。
  bool escapes(Set<String> scope, Set<String> loadTypes) {
    lastEscape = null;
    if (!scope.any((String f) => _viaSharedLoader.hasMatch(parsed[f]!.code))) {
      lastEscape = '不经 NativeLibraryLoader 开库';
      return true;
    }
    final Set<String> validated = <String>{};
    // `check:` 函数本身（加载器在 `_validate` 里接住它的 `ArgumentError`）。
    final Set<String> checks = <String>{};
    for (final String f in scope) {
      final _Parsed file = parsed[f]!;
      for (final RegExpMatch m in _specCheck.allMatches(file.code)) {
        checks.add(m[1]!);
        for (final _Unit u in file.units) {
          if (u.container != null || u.name != m[1]) continue;
          for (final RegExpMatch c in _constructs.allMatches(u.text)) {
            validated.add(c[1]!);
          }
        }
      }
    }
    // 类 [owner] 的构造函数声明（`X(`、`X._(`、`const X.named(`、`factory X.of(`）。
    RegExp constructorDecl(String owner) => RegExp(
      '^\\s*(?:(?:const|factory|external)\\s+)*${RegExp.escape(owner)}'
      '(?:\\s*\\.\\s*([A-Za-z_]\\w*))?\\s*\\(',
    );
    final Map<String, bool> classFolded = <String, bool>{};
    // 最近一次判为「冒出来」的构造点（`文件:行`），拼进 [lastEscape]。
    String? escapedVia;
    late bool Function(String name, Set<String> visiting) folded;
    bool siteFolded(_Parsed file, int offset, Set<String> visiting) {
      if (_insideConverting(file, offset, loadTypes)) return true;
      final _Unit? u = file.unitAt(offset);
      if (u != null && u.container == null && checks.contains(u.name)) {
        return true;
      }
      final String? owner = u?.container;
      if (u == null || owner == null) return false;
      final bool constructor = constructorDecl(owner).hasMatch(u.text);
      final bool eagerField = u.isField && !_lazyField.hasMatch(u.text);
      if (!constructor && !eagerField) return false;
      return folded(owner, visiting);
    }

    // 类 [name] 的构造（连同它构造时查的符号）是否只发生在加载器验过 / 换成加载异常的地方。
    folded = (String name, Set<String> visiting) {
      if (validated.contains(name)) return true;
      final bool? known = classFolded[name];
      if (known != null) return known;
      // 构造链成环：环上的构造点由环外的那一个决定。
      if (!visiting.add(name)) return true;
      // 只认构造函数的名字：`X.load(` 这种静态方法调用不是构造点。
      final RegExp decl = constructorDecl(name);
      final Set<String> named = <String>{};
      bool unnamed = false;
      for (final String f in scope) {
        for (final _Unit u in parsed[f]!.units) {
          if (u.container != name) continue;
          final RegExpMatch? m = decl.firstMatch(u.text);
          if (m == null) continue;
          if (m[1] == null) {
            unnamed = true;
          } else {
            named.add(m[1]!);
          }
        }
      }
      // 没写构造函数的类有隐式的无名构造。
      if (named.isEmpty) unnamed = true;
      final String alternatives = <String>[
        if (unnamed) '',
        for (final String n in named) '\\s*\\.\\s*${RegExp.escape(n)}',
      ].join('|');
      final RegExp construct = RegExp(
        '\\b${RegExp.escape(name)}(?:$alternatives)\\s*\\(',
      );
      bool ok = true;
      bool any = false;
      for (final String f in scope) {
        final _Parsed file = parsed[f]!;
        for (final RegExpMatch m in construct.allMatches(file.code)) {
          final _Unit? u = file.unitAt(m.start);
          // 构造函数自己的声明（`X._(FushiFsrs fsrs, …)`）不是构造点。
          if (u != null &&
              u.container == name &&
              decl.hasMatch(u.text) &&
              _constructorPrefix.hasMatch(
                file.code.substring(u.start, m.start),
              )) {
            continue;
          }
          any = true;
          if (!siteFolded(file, m.start, visiting)) {
            escapedVia ??= '$f:${_lineOf(file.code, m.start)}';
            ok = false;
            break;
          }
        }
        if (!ok) break;
      }
      visiting.remove(name);
      // 包里没有构造点（只在包外构造）：判不出，按冒出来算。
      if (!any) escapedVia ??= '$name 在包里没有构造点';
      return classFolded[name] = ok && any;
    };

    for (final String f in scope) {
      final _Parsed file = parsed[f]!;
      for (final RegExpMatch m in _argumentErrorSite.allMatches(file.code)) {
        escapedVia = null;
        if (siteFolded(file, m.start, <String>{})) continue;
        lastEscape =
            '$f:${_lineOf(file.code, m.start)}'
            '${escapedVia == null ? '' : '（构造于 $escapedVia）'}';
        return true;
      }
    }
    return false;
  }

  /// [offset] 处抛出的 `ArgumentError` 会被换成加载异常再抛。
  ///
  /// 照 Dart 的语义走：从最内层往外，逐个看把 [offset] 包在 `try` 体里的 `try`；每个 `try` 只有
  /// **按出现顺序第一个**接得住 `ArgumentError` 的处理块（[_catchesArgumentError]）真的会接到它，
  /// 后面的处理块到不了，不参与判断。这一块把失败换成加载异常（[_converts]）才算换掉；它只是原样
  /// 转抛（`rethrow;` / `throw e;`）就交给外一层 `try` 接着判；它吞掉、返回兜底值或抛别的，都算
  /// 没换掉。一层都接不住也算没换掉。
  bool _insideConverting(_Parsed file, int offset, Set<String> loadTypes) {
    final List<_Try> enclosing = <_Try>[
      for (final _Try t in file.tries)
        if (offset >= t.bodyStart && offset < t.bodyEnd) t,
    ]..sort((_Try a, _Try b) => b.bodyStart.compareTo(a.bodyStart));
    for (final _Try t in enclosing) {
      _Handler? first;
      for (final _Handler h in t.handlers) {
        if (_catchesArgumentError(h)) {
          first = h;
          break;
        }
      }
      if (first == null) continue;
      if (_converts(file, first, loadTypes)) return true;
      if (_passesThrough(file, first)) continue;
      return false;
    }
    return false;
  }

  /// 处理块接得住 `ArgumentError`：裸 `catch`，或 `on` 它自己 / 它的超类型。
  static bool _catchesArgumentError(_Handler h) =>
      h.type == null ||
      const <String>{
        'ArgumentError',
        'Error',
        'Object',
        'dynamic',
      }.contains(h.type!.trim());

  /// 处理块只是把接到的失败原样转抛（`rethrow;`，或 `throw e;` 抛回同一个异常变量）。
  static bool _passesThrough(_Parsed file, _Handler h) {
    final String body = file.code.substring(h.bodyStart, h.bodyEnd);
    if (RegExp(r'^\s*rethrow\s*;\s*$').hasMatch(body)) return true;
    final String? v = h.variable;
    return v != null &&
        RegExp('^\\s*throw\\s+${RegExp.escape(v)}\\s*;\\s*\$').hasMatch(body);
  }

  bool _converts(_Parsed file, _Handler h, Set<String> loadTypes) {
    if (!_catchesArgumentError(h)) return false;
    final String body = file.code.substring(h.bodyStart, h.bodyEnd);
    if (_rethrows.hasMatch(body)) return false;
    final List<RegExpMatch> throws = _throwKeyword.allMatches(body).toList();
    if (throws.isEmpty) return false;
    final RegExp loadCtor = RegExp(
      '^(?:const\\s+|new\\s+)?(?:${loadTypes.map(RegExp.escape).join('|')})\\s*[.(]',
    );
    final RegExp factory = _loadFactories.isEmpty
        ? RegExp(r'(?!)')
        : RegExp(
            r'^(?:[A-Za-z_$][\w$]*\s*[?!]?\s*\.\s*)*'
            '(?:${_loadFactories.map(RegExp.escape).join('|')})\\s*\\(',
          );
    for (final RegExpMatch m in throws) {
      final String rest = body.substring(m.end);
      if (!loadCtor.hasMatch(rest) && !factory.hasMatch(rest)) return false;
    }
    return _FlowScope(
      file.code,
      file.withStrings,
      _LoadPath(
        variable: h.variable,
        loadTypes: loadTypes,
        wideTypes: const <String>{'Object', 'Error', 'dynamic', 'Exception'},
        kinds: kinds,
      ),
      file.channels,
    ).handlerPasses(h);
  }
}

/// 句柄归后台 isolate 独占的库（文件 → `类.成员`）：门面上发「要用句柄内容」的命令的
/// 出口。词典引擎的内容命令（`_ContentCmd`）到了引擎那边先把待装的集合装完
/// （`local_lookup_single_entry_guard_test.dart` 守着「闸在类型上、只此一处」），门面
/// 上发它们的是 `_content`（分词 / 匹配长度 / 词频 / 媒体 / 借用作业 / 等装完）
/// 与 `lookup`（查词走调度器，不经 `_content`）。另有两个出口不用句柄、但会让那边
/// **加载原生库**：`ensureNativeLibrary`（显式确认库可用，纯 Dart 宿主启动时调）与
/// `probeDictContent`（维护 isolate 里调原生探针）。只读元数据 / 管借用账本的控制命令
/// （排期、释放映射）不让引擎装载，不在这里；目录维护（重定向标记、格式升级 / 清理）
/// 失败按拍板只记日志，也不在这里。
const Map<String, List<String>> _isolateGates = <String, List<String>>{
  'packages/fushi_dictionary/lib/src/engine/fushidicts.dart': <String>[
    'FushiDicts._content',
    'FushiDicts.lookup',
    'FushiDicts.ensureNativeLibrary',
    'FushiDicts.probeDictContent',
  ],
};
final RegExp _partOf = RegExp(
  r"^\s*part\s+of\s+'([^']+)'\s*;",
  multiLine: true,
);

/// [file] 所属库的主文件：`part of 'x.dart';` 的指向它，否则就是它自己。
String _libraryOf(_Parsed file) {
  final RegExpMatch? m = _partOf.firstMatch(file.withStrings);
  if (m == null) return file.file;
  final int slash = file.file.lastIndexOf('/');
  final List<String> out = file.file.substring(0, slash).split('/');
  for (final String seg in m[1]!.split('/')) {
    if (seg == '..') {
      out.removeLast();
    } else if (seg != '.') {
      out.add(seg);
    }
  }
  return out.join('/');
}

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
    this.kinds,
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

  /// 异常类型归 `Exception` 还是 `Error`（[_ThrowableKinds]）；null = 认不出任何类型。
  final _ThrowableKinds? kinds;

  /// `throw <值>` 抛出的东西是不是这次的加载失败（[code] 掩掉了串，[raw] 没掩，[carriers] 是装着
  /// 它的别的变量）：
  ///
  /// - 值就是异常变量或装着它的变量（`throw e`、`throw failure!`、`throw (e)`）——传出去了；
  /// - 就地构造的是加载异常类型，或类头归到 `Error`、不归到 `Exception` 的类型（`StateError(…)`、
  ///   `RemoteError(…)`）——加载失败照样是 `Error`，`on Exception` 接不住，算传出去；
  /// - 就地构造的类型归到 `Exception`（`throw const XCatalogException('…')`、
  ///   `throw XException('…', e)`，不管有没有把原异常包进去）——加载失败被换成了业务异常，调用方
  ///   「只接业务异常」的兜底就会把它当业务失败吞掉，算**没传出去**；
  /// - 值整个是一次函数 / 方法调用时，按被调函数写明的返回类型套上面两条
  ///   （`throw lib.missingSymbols(…)` 返回 `XUnavailableError` 算传出去，
  ///   `throw _catalogException(e)` 返回业务异常算没传出去）；
  /// - 其余（归属认不出的类型、返回类型认不出或同名声明不止一种返回类型的调用、装着别的东西的
  ///   变量如 `throw downloadError`）一律算没传出去（偏严）：看不出抛的是这次的失败。
  bool throws(String code, String raw, String carriers) {
    String c = code.trim();
    while (_wrapsWhole(c)) {
      c = c.substring(1, c.length - 1).trim();
    }
    final Match? built = _constructorAtStart.matchAsPrefix(c);
    if (built != null) {
      final String type = built[1]!;
      if (loadTypes.contains(type)) return true;
      return kinds?.of(type) == _Throwable.error;
    }
    // 整个值就是一次函数 / 方法调用（`throw lib.missingSymbols('hash', e)`）：按被调函数写明的
    // 返回类型判（全部扫描源码里同名声明的返回类型唯一时才认）。
    final Match? call = _invocationAtStart.matchAsPrefix(c);
    final _ThrowableKinds? known = kinds;
    if (call != null &&
        known != null &&
        _matchParen(c, call.end - 1) == c.length - 1) {
      final Set<String> types = known.returnTypesOf(call[1]!);
      return types.isNotEmpty &&
          types.every(
            (String type) =>
                loadTypes.contains(type) || known.of(type) == _Throwable.error,
          );
    }
    final String name = c.replaceAll(RegExp(r'[\s!]'), '');
    return name == variable ||
        carriers.split('\n').any((String n) => n.isNotEmpty && n == name);
  }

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
/// 「转交」只在一条语句本身就是一次通道调用（[_Channels]：`<通道>.send(…)` / `<通道>.completeError(…)` /
/// `FlutterError.reportError(…)`、本文件 `StreamController` 的 `.add(…)`，或形参值流进这些通道的
/// 本文件转发函数），并且交出去的实参带着这次的加载异常时成立；转交之后这条路径还得不带值地结束
/// （走到函数末尾、`return;`、再 `throw`），或返回的正是那条通道（`return completer.future;`）。
/// 转交完再 `return null` / `return false` 是降级；唯一的例外是状态事件通道：交给它之后可以
/// `return null;`（子系统的失败经状态流报出，命令回 null =「这次没有结果」），别的值照样是降级。
final class _FlowScope {
  _FlowScope(this.code, this.raw, this.path, this.channels);

  final String code;
  final String raw;
  final _LoadPath path;

  /// 这个文件里的通道（含转发函数）。
  final _Channels channels;

  /// 处理块 [h]（连同 `try` 之后的代码）是否一定把加载异常传出去。
  bool handlerPasses(_Handler h) => _settle(
    _range(h.bodyStart, h.bodyEnd, _start),
    h.bodyEnd,
    (_Flow how, _State sent) => _afterTryPart(h.bodyEnd + 1, how, sent),
  );

  /// 表达式形态的处理函数 [h] 是否一定把加载异常传出去：抛出，或转交到错误通道后不带值地结束。
  /// 走到底、带值返回（`=> <String>[text]`、`return null;`）都是把失败换成了完成值。处理函数
  /// 不是闭包时只认「它就是一条错误通道」（`completer.completeError`、`port.send`、
  /// `FlutterError.reportError`）；别的 tear-off 看不见体，当作没传出去。
  bool expressionHandlerPasses(_ExpressionHandler h) {
    if (h.ignores) return false;
    final String? tearOff = h.tearOff;
    if (tearOff != null) {
      final String chain = tearOff.replaceAll('!', '');
      if (chain.contains('?')) return false;
      // 处理函数的第一个实参就是这次的异常：通道本身，或转发第一个形参的转发函数。
      final _ChannelHit? hit = channels.hit(chain);
      return hit != null &&
          (hit.via == null || hit.via!.positional.contains(0));
    }
    for (final (_Flow flow, _State sent) in _range(
      h.bodyStart,
      h.bodyEnd,
      _start,
    )) {
      final bool ok = switch (flow) {
        _Flow.passes => true,
        _Flow.falls => sent.channels != null,
        _ => false,
      };
      if (!ok) return false;
    }
    return true;
  }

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
    final Match? thrown = _throwsNow.matchAsPrefix(code, at);
    if (thrown != null) {
      return (
        <_Out>{
          (
            _thrownPasses(thrown, stop, sent.carriers)
                ? _Flow.passes
                : _Flow.swallows,
            sent,
          ),
        },
        stop,
      );
    }
    final Match? returns = _returns.matchAsPrefix(code, at);
    if (returns != null) {
      final String value = code
          .substring(returns.end, stop)
          .replaceAll(RegExp(r'\s+|;|[?!](?=\.)'), '');
      // 转交之后不带值结束，或返回的就是那条通道本身（`return completer.future;` /
      // `return completer;`），才算传出去了；从通道算出来的别的值（`done.isCompleted ? null : 1`）不算。
      // 交给状态事件通道（`~` 开头）之后可以 `return null;`：命令的返回值不是这个子系统的失败
      // 通道，null 只说「这次没有结果」，原因在状态事件里（别的值照样是降级）。
      final String? channels = sent.channels;
      final bool passes =
          channels != null &&
          (value.isEmpty ||
              channels
                  .split('\n')
                  .any(
                    (String channel) =>
                        value == channel ||
                        value == '$channel.future' ||
                        (channel.startsWith('~') && value == 'null'),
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
      final _ChannelHit? hit = mayNotRun ? null : channels.hit(chain);
      final String? channel = hit?.channel;
      if (channel != null) {
        final int close = _matchParen(code, call.end - 1);
        if (close < stop &&
            hit!.carriedBy(
              code,
              raw,
              call.end,
              close,
              (String c, String r) => path.carries(c, r, sent.carriers),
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

  /// [thrown] 处那条抛出语句（到 [stop]）抛的是不是这次的加载失败（见 [_LoadPath.throws]）：
  /// `rethrow` 是；`throw <值>` 看那个值；`Error.throwWithStackTrace(<值>, …)` 看第一个实参。
  bool _thrownPasses(Match thrown, int stop, String carriers) {
    final String word = thrown[0]!;
    if (word.startsWith('rethrow')) return true;
    int from = thrown.end;
    int until = stop;
    if (!word.startsWith('throw')) {
      final int close = _matchParen(code, thrown.end - 1);
      if (close < 0) return false;
      final List<(int, int)> args = _topLevelArguments(code, thrown.end, close);
      if (args.isEmpty) return false;
      (from, until) = args.first;
    } else if (until > from && code[until - 1] == ';') {
      until--;
    }
    return path.throws(
      code.substring(from, until),
      raw.substring(from, until),
      carriers,
    );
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

/// 表达式开头的一次构造：`[const|new] 类型[<…>][.命名构造](`。
final RegExp _constructorAtStart = RegExp(
  r'(?:(?:const|new)\s+)?([A-Z]\w*)\s*(?:<[^()]*>)?\s*(?:\.\s*[A-Za-z_]\w*)?\s*\(',
);

/// 开头是一次函数 / 方法调用（`f(`、`lib.missingSymbols(`、`_wrap<T>(`），第 1 组是被调的名字
/// （小写或 `_` 开头：大写开头的是构造，归 [_constructorAtStart]）。
final RegExp _invocationAtStart = RegExp(
  r'(?:[A-Za-z_$][\w$]*\s*\.\s*)*([a-z_$][\w$]*)\s*(?:<[^()]*>)?\s*\(',
);

/// 异常类型的归属。
enum _Throwable {
  /// 类头经 `extends` / `implements` / `with` 归到 `Exception`（同时也归到 `Error` 时仍算这一类：
  /// `on Exception` 接得住它）。
  exception,

  /// 归到 `Error`、不归到 `Exception`。
  error,

  /// 认不出（类头不在扫描面里，如三方包的类型）。
  unknown,
}

/// 异常类型归 `Exception` 还是 `Error`：沿超类型子句往上走。子句来自扫描的全部源码与 Dart SDK 的
/// `lib/` 源码（`StateError extends Error`、`FileSystemException implements IOException`、
/// `IOException implements Exception`），按语法树读（[_Parsed.supertypes] / [_supertypeClauses]），
/// 不手抄类型名单、不拿正则抠类头。同名的类（不同文件各声明一个）任何一个归到 `Exception` 就按
/// `exception` 算（偏严）。
final class _ThrowableKinds {
  _ThrowableKinds(this._supers, this._codes);

  /// 全部扫描源码的超类型子句，连同 SDK 的。
  factory _ThrowableKinds.of(Map<String, _Parsed> parsed) {
    final Map<String, List<String>> supers = <String, List<String>>{
      for (final MapEntry<String, List<String>> e in _sdkSupertypes.entries)
        e.key: <String>[...e.value],
    };
    for (final _Parsed f in parsed.values) {
      for (final MapEntry<String, List<String>> e in f.supertypes.entries) {
        (supers[e.key] ??= <String>[]).addAll(e.value);
      }
    }
    return _ThrowableKinds(supers, <String>[
      for (final _Parsed f in parsed.values) f.code,
    ]);
  }

  /// 类型名 → 它的 `extends` / `with` / `implements` 子句里提到的类型名（同名声明合在一起）。
  final Map<String, List<String>> _supers;
  final List<String> _codes;
  final Map<String, _Throwable> _memo = <String, _Throwable>{};
  final Map<String, Set<String>> _returns = <String, Set<String>>{};

  _Throwable of(String type) => _memo[type] ??= _resolve(type);

  /// 名为 [name] 的函数 / 方法写明的返回类型（去掉类型实参与 `?`）：全部扫描源码里同名声明的
  /// 返回类型都给出来（不同类的同名成员各算一种），调用方要求**每一种**都算传出去才认；没有声明
  /// 时为空。按名字找，不按接收者的类型分（偏严）。
  Set<String> returnTypesOf(String name) {
    final Set<String>? memo = _returns[name];
    if (memo != null) return memo;
    final RegExp declaration = RegExp(
      r'(?<![\w$.])([A-Z][\w$]*)\s*'
      r'(?:<[^;{}()=<>]*(?:<[^;{}()=<>]*>[^;{}()=<>]*)*>)?\??\s+'
      '${RegExp.escape(name)}'
      r'\s*(?:<[^;{}()=]*>)?\s*\(',
    );
    final Set<String> types = <String>{
      for (final String code in _codes)
        if (code.contains(name))
          for (final RegExpMatch m in declaration.allMatches(code)) m[1]!,
    };
    return _returns[name] = types;
  }

  _Throwable _resolve(String type) {
    final Set<String> seen = <String>{};
    final List<String> queue = <String>[type];
    bool error = false;
    while (queue.isNotEmpty) {
      final String t = queue.removeLast();
      if (t == 'Exception') return _Throwable.exception;
      if (t == 'Error') error = true;
      if (!seen.add(t)) continue;
      queue.addAll(_supers[t] ?? const <String>[]);
    }
    return error ? _Throwable.error : _Throwable.unknown;
  }

  /// Dart SDK `lib/` 里每个类型声明的超类型子句（找不到 SDK 时测试直接失败，不静默退化成「认不出」）。
  static final Map<String, List<String>> _sdkSupertypes = _readSdkSupertypes();

  static Map<String, List<String>> _readSdkSupertypes() {
    final Directory? sdk = _dartSdkLib();
    if (sdk == null) {
      throw StateError(
        '找不到 Dart SDK 的 lib/（FLUTTER_ROOT 或测试宿主可执行文件往上找 '
        'bin/cache/dart-sdk/lib）：异常类型归属要读 SDK 的超类型子句',
      );
    }
    final Map<String, List<String>> out = <String, List<String>>{};
    for (final FileSystemEntity e in sdk.listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final CompilationUnit unit = parseString(
        content: e.readAsStringSync(),
        throwIfDiagnostics: false,
      ).unit;
      for (final CompilationUnitMember d in unit.declarations) {
        if (_supertypeClauses(d) case (
          final String name,
          final List<AstNode> clauses,
        )) {
          (out[name] ??= <String>[]).addAll(<String>[
            for (final AstNode clause in clauses)
              for (final NamedType t in _nodesOf<NamedType>(clause))
                t.name.lexeme,
          ]);
        }
      }
    }
    return out;
  }

  static Directory? _dartSdkLib() {
    final List<Directory> roots = <Directory>[
      if (Platform.environment['FLUTTER_ROOT'] case final String env)
        Directory(env),
    ];
    Directory dir = File(Platform.resolvedExecutable).parent;
    while (true) {
      roots.add(dir);
      final Directory parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    for (final Directory root in roots) {
      for (final String rel in const <String>[
        'bin/cache/dart-sdk/lib',
        'lib',
      ]) {
        final Directory lib = Directory(p.join(root.path, rel));
        if (File(p.join(lib.path, 'core', 'errors.dart')).existsSync()) {
          return lib;
        }
      }
    }
    return null;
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
  ///
  /// [callsOnly]：只认**调用**（名字后面紧跟 `(` / `<`）。把方法撕下来当回调交出去
  /// （`stream.listen(_onText)`）时它不在这里跑，抛出的也不经这里的处理块（同 [_Carriers] 的
  /// 转手函数判据）；普通调用方闭包（`triggerBy`）用它。
  bool refs(
    String text,
    String file,
    String? container, {
    bool callsOnly = false,
  }) => firstRef(text, file, container, callsOnly: callsOnly) != null;

  /// 同 [refs]，返回引用到的第一个入口（`类.成员` / 顶层名）；没有返回 null。
  String? firstRef(
    String text,
    String file,
    String? container, {
    bool callsOnly = false,
  }) {
    for (final String key in refsIn(
      text,
      file,
      container,
      callsOnly: callsOnly,
    )) {
      return key;
    }
    return null;
  }

  /// [text] 里按出现顺序引用到的每个入口（`类.成员` / 顶层名）；[callsOnly] 见 [refs]。
  Iterable<String> refsIn(
    String text,
    String file,
    String? container, {
    bool callsOnly = false,
  }) sync* {
    bool called(int end) =>
        !callsOnly || _thenCallOrTypeArgs.matchAsPrefix(text, end) != null;
    final Set<String>? privates = _privates[_library(file)];
    final Set<String>? own = container == null ? null : _members[container];
    for (final RegExpMatch m in _identifier.allMatches(text)) {
      final String id = m[0]!;
      final Set<String>? members = _members[id];
      if (members != null) {
        final Match? first = _thenMember.matchAsPrefix(text, m.end);
        final String? member = first?.group(1);
        if (member != null &&
            member != 'new' &&
            members.contains(member) &&
            called(first!.end)) {
          yield '$id.$member';
          continue;
        }
        // `类.单例.成员`：经类自己的静态 getter 取到实例再调
        // （`_EngineClient.instance.content(`）。
        if (first != null) {
          final Match? viaMatch = _thenMember.matchAsPrefix(text, first.end);
          final String? via = viaMatch?.group(1);
          if (via != null &&
              via != 'new' &&
              members.contains(via) &&
              called(viaMatch!.end)) {
            yield '$id.$via';
            continue;
          }
        }
        if (members.contains('new') &&
            _thenCall.matchAsPrefix(text, m.end) != null) {
          yield '$id.new';
          continue;
        }
      }
      final bool private = privates != null && privates.contains(id);
      final bool public = _publics.contains(id);
      final bool member = own != null && id != 'new' && own.contains(id);
      if (!private && !public && !member) continue;
      if (m.start > 0 && _memberOrWordBefore.hasMatch(text[m.start - 1])) {
        continue;
      }
      if (!called(m.end)) continue;
      if (private || _thenColon.matchAsPrefix(text, m.end) == null) {
        yield private || public ? id : '$container.$id';
      }
    }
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
final RegExp _thenCallOrTypeArgs = RegExp(r'\s*[(<]');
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

  /// 库名 → 规则 4 里 `on ArgumentError` 算不算罩得住它加载失败的宽类型（[_ArgumentErrorEscape]）。
  Map<String, bool> argumentErrorWide = const <String, bool>{};

  /// 库名 → 它的 `ArgumentError` 冒到绑定层之外的地方（[_ArgumentErrorEscape.lastEscape]）。
  Map<String, String?> argumentErrorEscapes = const <String, String?>{};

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

  static _Scan of(
    List<_AlwaysCrate> crates,
    Map<String, _Parsed> parsed, {
    Map<String, List<String>> gates = _isolateGates,
  }) {
    final _Scan scan = _Scan._(<String, String>{
      for (final _Parsed f in parsed.values)
        for (final String part in f.parts) part: f.file,
    });
    // 异常类型归 Exception 还是 Error（抛出 / 信封判据共用一份）。
    final _ThrowableKinds kinds = _ThrowableKinds.of(parsed);
    // 跨文件的静态 / 实例转发函数（只用各文件本地的通道判定，不再递归跨文件）。这里用
    // [_Parsed.localChannels]，不碰 [_Parsed.channels]：那份是 late final，此刻算出来就缓存成
    // 「没挂跨文件转发」的版本，之后本文件里经 `IsolateReply.sendError` 之类转发的局部函数就认不
    // 出了。
    final Map<String, _Forwarder> qualified = <String, _Forwarder>{};
    final Map<String, _Forwarder> instanceQualified = <String, _Forwarder>{};
    for (final _Parsed f in parsed.values) {
      // 变异重扫复用上一次的 _Parsed：先清掉上次挂的跨文件表，本地判定才不依赖扫描次序。
      f
        ..qualified = const <String, _Forwarder>{}
        ..instanceQualified = const <String, _Forwarder>{}
        ..instanceMembers = const <String>{};
    }
    for (final _Parsed f in parsed.values) {
      if (!_staticChannelHint.hasMatch(f.code)) continue;
      final _Channels local = f.localChannels;
      if (f.code.contains('static')) {
        qualified.addEntries(local.staticForwarders(f));
      }
      instanceQualified.addEntries(local.instanceForwarders(f));
    }
    final Set<String> instanceMembers = <String>{
      for (final String key in instanceQualified.keys)
        key.substring(key.lastIndexOf('.') + 1),
    };
    for (final _Parsed f in parsed.values) {
      f
        ..qualified = qualified
        ..instanceQualified = instanceQualified
        ..instanceMembers = instanceMembers;
    }
    final Set<String> allLoaders = <String>{};
    final Set<String> loaderClasses = <String>{};
    final Set<String> errorSupers = <String>{};
    final Set<String> holders = <String>{};

    /// 顶层函数也算传递层的文件（库的 Dart 包 `lib/`）。
    final Set<String> holderFiles = <String>{};
    final List<(Set<String> files, Set<String> classes, Set<String> declared)>
    perCrate = <(Set<String>, Set<String>, Set<String>)>[];
    // 与 [perCrate] 同下标：库的 Dart 包 `lib/` 加上它的绑定文件。
    final List<Set<String>> scopeBy = <Set<String>>[];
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
    // 与 [crates] 同下标：跨 isolate 的信封把这个库的失败换成了哪些业务异常类型（见 [_lossyTypes]）。
    final List<Set<String>> lossyBy = <Set<String>>[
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
      // 句柄类所在的**库**（文件 + 它的 part）里声明的类都是绑定层：库私有成员够得着
      // 句柄，它们引用了入口的成员同样「会触发加载」。句柄归后台 isolate 独占之后，
      // 门面类（`FushiDicts` 的静态命令）自己不再存句柄，靠这一条留在扫描面里。
      final Set<String> handleLibraries = <String>{
        for (final String f in scope)
          if (parsed[f]!.containers.any(
            (_Container c) => handles.contains(c.name),
          ))
            _libraryOf(parsed[f]!),
      };
      final Set<String> bindingLayer = <String>{
        for (final String f in scope)
          if (handleLibraries.contains(_libraryOf(parsed[f]!))) f,
      };
      for (final String f in bindingLayer) {
        for (final _Container c in parsed[f]!.containers) {
          holders.add(c.name);
        }
      }
      // 库的 Dart 包（`lib/`）里其余的类与顶层函数也是「会触发加载」的传递层：包里的服务
      // 静态转发引擎命令（`TokenizationService.words` → `FushiDicts.tokenize` →
      // `_content`），调用方经 `服务.成员` / `服务.单例.成员` 触发的是同一次装载、同一个
      // 失败。只看声明在包里的成员；包外的调用方经它们进来，按 `类.成员` 引用照样被
      // 闭包认出。
      //
      // 对每个有 Dart 包的库都这样算，不分句柄在宿主 isolate 还是后台 isolate：包里的
      // 服务转发的是同一次装载，按「句柄在哪」分口径就是两套判据。
      if (crate.dartPackage != null) {
        for (final String f in scope) {
          if (!inPackage(f)) continue;
          holderFiles.add(f);
          for (final _Container c in parsed[f]!.containers) {
            holders.add(c.name);
          }
        }
      }
      perCrate.add((files, classes, declared));
      scopeBy.add(scope);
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
      // 0 级入口之二：句柄归另一个 isolate 持有时，调用图在 `SendPort.send` 处断开——
      // 装载在对面发生，失败随回信回来。宿主这边「会让对面装载 / 用句柄」的那个发命令
      // 出口按 [_isolateGates] 点名，只算「会触发加载」，不算拿句柄。
      for (final MapEntry<String, List<String>> gate in gates.entries) {
        if (!bindingLayer.contains(gate.key)) continue;
        lossyBy[perCrate.length - 1].addAll(
          _lossyTypes(parsed, bindingLayer, gate.key, kinds),
        );
        for (final String key in gate.value) {
          final List<_Unit> hit = <_Unit>[
            for (final _Unit u in parsed[gate.key]!.units)
              if (u.key == key) u,
          ];
          if (hit.length != 1) {
            throw StateError(
              '${gate.key} 里找不到 isolate 命令出口 $key'
              '（改名 / 挪走了就同步改 _isolateGates）',
            );
          }
          scan.reach.add(hit.single);
          reachBy[perCrate.length - 1].add(hit.single);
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
            final bool relays = u.container == null
                ? holderFiles.contains(u.file)
                : holders.contains(u.container);
            if (!yields && !relays) continue;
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
                  !callers.refs(u.text, u.file, u.container, callsOnly: true)) {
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
    final Set<String> catchAllBase = <String>{
      'Object',
      'Error',
      'dynamic',
      ...errorSupers,
    };
    // `ArgumentError`（`DynamicLibrary.open` / `lookup` 抛的就是它）只对「开库 / 查符号的失败能以
    // `ArgumentError` 原样冒到绑定层之外」的库算兜得住加载失败的宽类型（[_ArgumentErrorEscape]）：
    // 经唯一加载器开库、查符号的失败都在绑定层换成了加载异常的库，`on ArgumentError` 接不到它的
    // 加载失败，与 `on StateError` 一样是不相干的类型。
    final _ArgumentErrorEscape argumentErrorEscape = _ArgumentErrorEscape(
      parsed: parsed,
      loadTypes: scan.errorTypes,
      kinds: kinds,
    );
    final List<bool> argumentErrorWide = <bool>[];
    final Map<String, String?> argumentErrorEscapes = <String, String?>{};
    for (int c = 0; c < perCrate.length; c++) {
      argumentErrorWide.add(
        argumentErrorEscape.escapes(scopeBy[c], errorTypesBy[c]),
      );
      argumentErrorEscapes[crates[c].name] = argumentErrorEscape.lastEscape;
    }
    scan
      ..argumentErrorWide = <String, bool>{
        for (int c = 0; c < perCrate.length; c++)
          crates[c].name: argumentErrorWide[c],
      }
      ..argumentErrorEscapes = argumentErrorEscapes;
    // 库 [c] 的加载失败能被 [type] 处理块（null = 裸 `catch`）整个接住。
    bool wideFor(int c, String? type) =>
        type == null ||
        catchAllBase.contains(type) ||
        (type == 'ArgumentError' && argumentErrorWide[c]);
    // 处理块里按类型分流时，「测的是它」推不出库 [cs] 的加载异常走哪边的类型。
    Set<String> maybeLoadErrorOf(Iterable<int> cs) => <String>{
      ...catchAllBase,
      'Exception',
      if (cs.any((int c) => argumentErrorWide[c])) 'ArgumentError',
    };
    // 走「库 [cs] 加载失败」这条路径：只有它们自己登记的加载异常类型（[loadTypes]）算测中，别的库的
    // 类型与任何不相干的类型一样。
    _FlowScope flowOf(
      _Parsed file,
      String? variable,
      Set<String> loadTypes,
      Iterable<int> cs,
    ) => _FlowScope(
      file.code,
      file.withStrings,
      _LoadPath(
        variable: variable,
        loadTypes: loadTypes,
        wideTypes: maybeLoadErrorOf(cs),
        kinds: kinds,
      ),
      file.channels,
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
      return at != null &&
          flowOf(file, operand, familyOf(type), cratesOf(type)).passesFrom(at);
    }

    // 库 [c] 的入口产出的值在 [file] 里流进了哪些名字（规则 4 的 Future 数据流，[_Carriers]）。
    final Map<(String, int), _Carriers> carriers = <(String, int), _Carriers>{};
    // 声明为异步（返回 Future / FutureOr / Stream，或体前写着 `async`）的声明：它们产出的值在
    // `await` 之前还没把加载失败抛出来。
    final Set<String> asyncKeys = <String>{
      for (final _Parsed f in parsed.values)
        for (final _Unit u in f.units)
          if (_Carriers.isAsync(u)) u.key,
    };
    _Carriers carriersOf(_Parsed file, int c) =>
        carriers[(file.file, c)] ??= _Carriers.of(file, reachBy[c], asyncKeys);
    // [text]（文件下标 [offset] 起，在 [container] 里）碰到了库 [c] 的入口：直接引用，或读了装着它
    // 产出值的名字。返回那个入口。
    String? refBy(
      int c,
      _Parsed file,
      String text,
      int offset,
      String? container,
    ) => !reachBy[c].mayTouch(file)
        ? null
        : carriersOf(
            file,
            c,
          ).firstRef(file, reachBy[c], text, offset, container);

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
        // 体里碰到了哪些库的入口（直接引用，或 await / 读了装着入口产出值的名字）：处理块得把其中
        // 每个库的加载失败都传出去。
        final Set<int> touched = <int>{
          if (touchesReach)
            for (int c = 0; c < crates.length; c++)
              if (refBy(c, file, body, t.bodyStart, container) != null) c,
        };
        final String? reached = touched.isEmpty
            ? null
            : refBy(touched.first, file, body, t.bodyStart, container);
        // 体里只经普通调用方触发了哪些库的加载（[triggerBy]，只给规则 4 用）。
        final Set<int> viaCallers = <int>{
          for (int c = 0; c < crates.length; c++)
            if (!touched.contains(c) &&
                (triggerBy[c][library]?.refs(
                      body,
                      file.file,
                      container,
                      callsOnly: true,
                    ) ??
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
          // 信封把这个库的失败换成了 [lossyBy] 里的业务异常类型：接这些类型的处理块同样接得到
          // 它的加载失败。
          final Set<int> lossy = <int>{
            for (final int c in touched.difference(passedOn))
              if (lossyBy[c].contains(h.type)) c,
          };
          // 这个处理块可能接到哪些库的加载失败。
          // 兜底子句（[wideFor]）接得住哪些库的加载失败按库算：`on ArgumentError` 只接得住开库 /
          // 查符号的失败会原样冒出来的库。
          final Set<int> atStake = named.isNotEmpty
              ? named
              : loadsHere
              ? loading
              : <int>{
                  for (final int c
                      in touched.union(viaCallers).difference(passedOn))
                    if (wideFor(c, h.type)) c,
                  ...lossy,
                };
          int? swallowed;
          for (final int c in atStake) {
            if (!flowOf(file, h.variable, errorTypesBy[c], <int>[
              c,
            ]).handlerPasses(h)) {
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
              refBy(swallowed, file, body, t.bodyStart, container) ??
              triggerBy[swallowed][library]?.firstRef(
                body,
                file.file,
                container,
                callsOnly: true,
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
      // 规则 3 / 4 的表达式形态：Future / Stream 链上的错误处理函数。接收者链当 `try` 体、
      // 处理函数当处理块，同一套判据。
      if (touchesReach || namesError) {
        for (final _ExpressionHandler h in file.errorHandlers) {
          final String receiver = code.substring(
            h.receiverStart,
            h.receiverEnd,
          );
          final String? container = file.containerAt(h.offset);
          final Set<int> touched = <int>{
            if (touchesReach)
              for (int c = 0; c < crates.length; c++)
                if (refBy(c, file, receiver, h.receiverStart, container) !=
                    null)
                  c,
          };
          // `x.ignore()` 之后同一个声明里还读 `x`（`await x`）：错误在那里照样抛出，ignore 只是
          // 让它在没人读之前不算未处理。
          if (h.ignores && _readAfter(file, receiver, h.offset)) continue;
          final Set<int> named = cratesOf(h.type);
          final Set<int> atStake = named.isNotEmpty
              ? named
              : <int>{
                  for (final int c in touched)
                    if (wideFor(c, h.type) || lossyBy[c].contains(h.type)) c,
                };
          int? swallowed;
          for (final int c in atStake) {
            if (!flowOf(file, h.variable, errorTypesBy[c], <int>[
              c,
            ]).expressionHandlerPasses(h)) {
              swallowed = c;
              break;
            }
          }
          if (swallowed == null) continue;
          final int line = _lineOf(code, h.offset);
          final String? covered =
              acquireBy[swallowed].firstRef(receiver, file.file, container) ??
              refBy(swallowed, file, receiver, h.receiverStart, container);
          scan.findings.add(
            named.isNotEmpty
                ? _Finding(3, file.file, line, h.form)
                : _Finding(4, file.file, line, '${h.form} 罩住 $covered'),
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

/// `<receiver>.ignore()`（`.` 在 [at]）的接收者是一个名字（`x` / `this.x`），并且同一个声明里在
/// 它之后又读了这个名字（`await x`、`x.then(…)`）。
bool _readAfter(_Parsed file, String receiver, int at) {
  final RegExpMatch? name = RegExp(
    r'^\s*(?:this\s*\.\s*)?([A-Za-z_$][\w$]*)\s*$',
  ).firstMatch(receiver);
  if (name == null) return false;
  final _Unit? unit = file.unitAt(at);
  if (unit == null) return false;
  final String rest = file.code.substring(at + 1, unit.end);
  for (final RegExpMatch m in RegExp(
    '(?<![\\w\$])${RegExp.escape(name[1]!)}(?![\\w\$])',
  ).allMatches(rest)) {
    final int before = _skipSpaceBack(rest, m.start - 1);
    if (before >= 0 && rest[before] == '.') {
      if (_wordEndingAt(rest, _skipSpaceBack(rest, before - 1)) != 'this') {
        continue;
      }
    }
    final int after = _skipSpace(rest, m.end);
    // 只是重新赋值（`x = …`）不是读。
    if (after < rest.length &&
        rest[after] == '=' &&
        !rest.startsWith('==', after)) {
      continue;
    }
    return true;
  }
  return false;
}

/// 跨 isolate 的错误信封丢了类型：引擎 isolate 的客户端库（[gate] 所在的库，限 [bindingLayer]
/// 里的文件，worker 一侧与宿主一侧都在内）把一个**就地构造的业务异常**（[kinds] 判出归到
/// `Exception`）交给错误通道——`completeError(XException(error, stack))`、
/// `IsolateReply.sendError(port, id, XException('$error'), stack)`、
/// `_pending.failAll(XException(…))`，或先存进局部变量再交出去。通道用的是 [_Channels] 同一份判据：
/// 通道本身看全部实参，转发函数（本文件的、别的文件公开类的静态 / 实例转发方法）只看它转发的那几个
/// 实参。返回这些类型连同 `Exception` 本身；交出去的是原错误对象（或换成的类型是 `Error`）时为空。
///
/// 规则 4 认定「只接业务异常（`on Exception`）不会接住加载失败」，前提是加载失败到了调用方仍是
/// `Error`。信封一旦把它换成业务异常，接 `Exception` / 那个类型的处理块就和兜底子句一样接得住
/// 加载失败，所以它们罩住这个库的入口时按兜底子句判。
///
/// 看不见的：交出去的值是函数调用的结果（`completeError(_wrap(error))`）、字段里存着的异常、
/// 跨文件的普通函数转手——归属认不出，不记（偏宽）；那一类靠各子系统「原生库加载失败」的行为
/// 测试兜住（见文件头）。
Set<String> _lossyTypes(
  Map<String, _Parsed> parsed,
  Set<String> bindingLayer,
  String gate,
  _ThrowableKinds kinds,
) {
  final _Parsed? gateFile = parsed[gate];
  if (gateFile == null) return const <String>{};
  final String library = _libraryOf(gateFile);
  final Set<String> out = <String>{};
  void record(String? type) {
    if (type != null && kinds.of(type) == _Throwable.exception) {
      out
        ..add(type)
        ..add('Exception');
    }
  }

  for (final String f in bindingLayer) {
    final _Parsed file = parsed[f]!;
    if (_libraryOf(file) != library) continue;
    final String code = file.code;
    for (final RegExpMatch call in _anyCall.allMatches(code)) {
      String chain = call[1]!.replaceAll(RegExp(r'[\s!]'), '');
      if (call.start > 0 &&
          _memberOrWordBefore.hasMatch(code[call.start - 1])) {
        // 接收者是一个表达式（`_waiting.remove(id)!.completeError(e)`）：只有「成员本身就是错误
        // 通道」的（`completeError` / `send`）不看接收者也认得出。
        if (code[call.start - 1] != '.' ||
            !_forwardingMembers.contains(chain)) {
          continue;
        }
        chain = '_.$chain';
      }
      if (chain.contains('?')) continue;
      final _ChannelHit? hit = file.channels.hit(chain);
      if (hit == null || hit.state) continue;
      final int close = _matchParen(code, call.end - 1);
      if (close < 0) continue;
      for (final (int from, int to) in hit.forwarded(code, call.end, close)) {
        for (final (int s, int e) in _topLevelArguments(code, from, to)) {
          final Match? label = _namedArgument.matchAsPrefix(code, s);
          String value = code.substring(label?.end ?? s, e).trim();
          while (_wrapsWhole(value)) {
            value = value.substring(1, value.length - 1).trim();
          }
          final Match? built = _constructorAtStart.matchAsPrefix(value);
          if (built != null) {
            record(built[1]);
            continue;
          }
          // 局部变量：它在这个声明里的初始化式 / 赋值 `name = Type(`。
          final String name = value.replaceAll(RegExp(r'[\s!]'), '');
          if (!_identifierOnly.hasMatch(name)) continue;
          final _Unit? unit = file.unitAt(call.start);
          final int lo = unit?.start ?? 0;
          final String scope = code.substring(lo, call.start);
          for (final RegExpMatch m in RegExp(
            r'(?<![\w$.])'
            '${RegExp.escape(name)}'
            r'\s*=(?![=>])\s*',
          ).allMatches(scope)) {
            record(_constructorAtStart.matchAsPrefix(scope, m.end)?.group(1));
          }
        }
      }
    }
  }
  return out;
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

// ── 通道与转发函数 ────────────────────────────────────────────────────────

/// 一个通道命中：交出去的去向记作 [channel]（错误通道的接收者 / `FlutterError.reportError` /
/// 转发函数名；状态事件通道前面带 `~`），[via] 是转发函数时它转发的形参。
final class _ChannelHit {
  _ChannelHit(this.channel, {required this.state, this.via});

  final String channel;

  /// 只到状态事件通道（之后可以 `return null;`，见 [_FlowScope]）。
  final bool state;
  final _Forwarder? via;

  /// `code[open + 1 … close)`（调用的实参表）里，会被交出去的那些实参是否带着这次的异常
  /// （[carries] 判一段实参）。通道本身看全部实参；转发函数只看它转发的那几个位置 / 命名实参。
  bool carriedBy(
    String code,
    String raw,
    int open,
    int close,
    bool Function(String code, String raw) carries,
  ) {
    for (final (int from, int e) in forwarded(code, open, close)) {
      if (carries(code.substring(from, e), raw.substring(from, e))) return true;
    }
    return false;
  }

  /// `code[open … close)`（调用的实参表）里会被交出去的实参的值 `[start, end)`（命名实参去掉
  /// 标签）：通道本身是全部实参；转发函数是它转发的那几个位置 / 命名实参。
  List<(int, int)> forwarded(String code, int open, int close) {
    final _Forwarder? f = via;
    if (f == null) return <(int, int)>[(open, close)];
    final List<(int, int)> out = <(int, int)>[];
    int position = 0;
    for (final (int s, int e) in _topLevelArguments(code, open, close)) {
      final Match? named = _namedArgument.matchAsPrefix(code, s);
      final bool forwarded = named == null
          ? f.positional.contains(position++)
          : f.named.contains(named.group(1));
      if (forwarded) out.add((named?.end ?? s, e));
    }
    return out;
  }
}

/// 转发函数转发的形参：位置下标与命名形参名；[state] = 只流进了状态事件通道。
typedef _Forwarder = ({Set<int> positional, Set<String> named, bool state});

/// `code(open … close)` 里深度 0 的逗号切开的每个实参 `[start, end)`。
List<(int, int)> _topLevelArguments(String code, int open, int close) {
  final List<(int, int)> args = <(int, int)>[];
  int depth = 0;
  int from = open;
  for (int i = open; i < close; i++) {
    final String c = code[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') depth--;
    if (depth == 0 && c == ',') {
      args.add((from, i));
      from = i + 1;
    }
  }
  if (code.substring(from, close).trim().isNotEmpty) args.add((from, close));
  return args;
}

/// 一个文件里能把异常交出去的通道。判据是**值流向**，不是函数名：
///
/// - 错误通道：`<接收者>.send(…)` / `<接收者>.completeError(…)` / `FlutterError.reportError(…)`；
/// - 状态事件通道：本文件里声明的 `StreamController`（声明类型或初始化式是它）的 `.add(…)` /
///   `.sink.add(…)`（`.addError(…)` 归错误通道）——子系统的「一条事件 / 快照 stream」；
/// - **转发函数**：本文件里某个函数的形参值（原样，或先存进函数里的局部变量）流进了上面这些通道
///   或别的转发函数的实参——`_die(Object e) { for (c in waiting) c.completeError(e); }`、
///   `_set(Status s) { _status.add(s); }`、`_failed(Object e) { _set(Status(failed, error: e)); }`。
///   函数体里的条件 / 循环不追：通道对「此刻没人在等 / 流已关」本来就是空操作。认本文件按名字调用
///   的函数（`_die(e)` / `this._die(e)`），以及别的文件里公开类的**静态**转发函数按 `类.成员(…)`
///   调用（[qualified]：`IsolateReply.sendError(port, id, error, stack)`，名字静态可解析）；跨文件的
///   实例方法 / 顶层函数看不见（当作没转交，偏严）。
final class _Channels {
  _Channels._(this._controllers, this._functions);

  final Set<String> _controllers;
  final Map<String, _Forwarder> _functions;

  /// 别的文件里的**静态**转发函数（`类.成员` → 它转发的形参，见 [_Scan.of]）：按 `类.成员(…)`
  /// 调用，名字静态可解析（`IsolateReply.sendError(port, id, error, stack)`）。
  Map<String, _Forwarder> get qualified =>
      _file?.qualified ?? const <String, _Forwarder>{};
  _Parsed? _file;

  /// 本文件里公开类的静态转发函数（`类.成员` → 转发的形参）：跨文件转发的来源。
  Iterable<MapEntry<String, _Forwarder>> staticForwarders(_Parsed file) sync* {
    for (final _Unit u in file.units) {
      final String? container = u.container;
      if (container == null || container.startsWith('_')) continue;
      if (u.isField || !_staticMember.hasMatch(u.text)) continue;
      final _Forwarder? f = _functions[u.name];
      if (f != null) {
        yield MapEntry<String, _Forwarder>('$container.${u.name}', f);
      }
    }
  }

  /// 本文件里公开类的实例转发方法（`类.成员` → 转发的形参）：别的文件按接收者的声明类型调用。
  Iterable<MapEntry<String, _Forwarder>> instanceForwarders(
    _Parsed file,
  ) sync* {
    for (final _Unit u in file.units) {
      final String? container = u.container;
      if (container == null || container.startsWith('_')) continue;
      if (u.isField || u.name.startsWith('_')) continue;
      if (_staticMember.hasMatch(u.text)) continue;
      final _Forwarder? f = _functions[u.name];
      if (f != null) {
        yield MapEntry<String, _Forwarder>('$container.${u.name}', f);
      }
    }
  }

  /// 本文件里名字 [name] 的声明类型（字段 / 局部变量 / 形参写明的类型，或初始化式构造的类型），
  /// 去掉类型实参；认不出为 null。按名字找，不分作用域（同名的不同变量取第一个）。
  String? _declaredType(String name) {
    final _Parsed? file = _file;
    if (file == null) return null;
    return _types.putIfAbsent(name, () {
      final String n = RegExp.escape(name);
      final RegExpMatch? typed = RegExp(
        r'\b([A-Z][\w$]*)\s*'
        r'(?:<[^;{}()=<>]*(?:<[^;{}()=<>]*>[^;{}()=<>]*)*>)?\??\s+'
        '$n'
        r'\s*[=;,)]',
      ).firstMatch(file.code);
      if (typed != null) return typed[1];
      return RegExp(
        r'(?<![\w$.])'
        '$n'
        r'\s*=\s*(?:const\s+|new\s+)?([A-Z][\w$]*)\s*[<(]',
      ).firstMatch(file.code)?.group(1);
    });
  }

  final Map<String, String?> _types = <String, String?>{};

  /// 调用链 [chain]（已去掉空白与 `!`）是不是一个通道。
  _ChannelHit? hit(String chain) {
    final String c = chain.startsWith('this.') ? chain.substring(5) : chain;
    if (c == _frameworkErrorChannel) return _ChannelHit(c, state: false);
    final int dot = c.lastIndexOf('.');
    if (dot > 0) {
      final String member = c.substring(dot + 1);
      final String receiver = c.substring(0, dot);
      if (_forwardingMembers.contains(member)) {
        return _ChannelHit(receiver, state: false);
      }
      final String stream = receiver.endsWith('.sink')
          ? receiver.substring(0, receiver.length - '.sink'.length)
          : receiver;
      final String base = stream.startsWith('this.')
          ? stream.substring(5)
          : stream;
      if (_controllers.contains(base)) {
        if (member == 'add') return _ChannelHit('~$base', state: true);
        if (member == 'addError') return _ChannelHit(base, state: false);
      }
      final _Forwarder? remote =
          qualified[c] ??
          (_identifierOnly.hasMatch(receiver) &&
                  (_file?.instanceMembers.contains(member) ?? false)
              ? switch (_declaredType(receiver)) {
                  final String type =>
                    _file?.instanceQualified['$type.$member'],
                  null => null,
                }
              : null);
      if (remote != null) {
        return _ChannelHit(
          remote.state ? '~$c' : c,
          state: remote.state,
          via: remote,
        );
      }
      return null;
    }
    final _Forwarder? f = _functions[c];
    if (f == null) return null;
    return _ChannelHit(f.state ? '~$c' : c, state: f.state, via: f);
  }

  static _Channels of(_Parsed file) {
    final _Channels out = _Channels._(<String>{
      for (final RegExpMatch m in _controllerDeclaration.allMatches(file.code))
        (m[1] ?? m[2])!,
    }, <String, _Forwarder>{}).._file = file;
    bool grew = true;
    while (grew) {
      grew = false;
      for (final _Unit u in file.units) {
        if (u.isField || out._functions.containsKey(u.name)) continue;
        final _Forwarder? f = out._forwarderOf(file, u);
        if (f == null) continue;
        out._functions[u.name] = f;
        grew = true;
      }
    }
    return out;
  }

  /// [u] 若是转发函数，它转发哪些形参。
  _Forwarder? _forwarderOf(_Parsed file, _Unit u) {
    final int open = u.text.indexOf('(');
    if (open < 0) return null;
    final int close = _matchParen(u.text, open);
    if (close < 0 || close + 1 >= u.text.length) return null;
    final List<({String name, String? label})> params =
        <({String name, String? label})>[];
    bool namedSection = false;
    for (final String raw in _splitTopLevel(
      u.text.substring(open + 1, close),
      ',',
    )) {
      String p = raw.trim();
      if (p.startsWith('{')) namedSection = true;
      p = p.replaceAll(RegExp(r'[\[\]{}]'), '').split('=').first.trim();
      final List<RegExpMatch> words = _identifier.allMatches(p).toList();
      if (words.isEmpty) continue;
      final String name = words.last[0]!;
      params.add((name: name, label: namedSection ? name : null));
    }
    if (params.isEmpty) return null;
    final int bodyStart = u.start + close + 1;
    final int bodyEnd = u.end;
    final String body = file.code.substring(bodyStart, bodyEnd);
    final String rawBody = file.withStrings.substring(bodyStart, bodyEnd);
    final Set<int> positional = <int>{};
    final Set<String> named = <String>{};
    bool state = true;
    int position = 0;
    for (final ({String name, String? label}) param in params) {
      final int index = param.label == null ? position++ : -1;
      final Set<String> names = _derived(body, rawBody, param.name);
      bool forwards = false;
      for (final RegExpMatch call in _anyCall.allMatches(body)) {
        if (call.start > 0 &&
            _memberOrWordBefore.hasMatch(body[call.start - 1])) {
          continue;
        }
        final String chain = call[1]!.replaceAll(RegExp(r'[\s!]'), '');
        if (chain.contains('?')) continue;
        final _ChannelHit? hit = this.hit(chain);
        if (hit == null) continue;
        final int argsClose = _matchParen(body, call.end - 1);
        if (argsClose < 0) continue;
        final bool carried = hit.carriedBy(
          body,
          rawBody,
          call.end,
          argsClose,
          (String c, String r) =>
              names.any((String n) => _LoadPath._usesAsValue(c, r, n)),
        );
        if (!carried) continue;
        forwards = true;
        if (!hit.state) state = false;
      }
      if (!forwards) continue;
      if (param.label == null) {
        positional.add(index);
      } else {
        named.add(param.label!);
      }
    }
    if (positional.isEmpty && named.isEmpty) return null;
    return (positional: positional, named: named, state: state);
  }

  /// [body] 里装着形参 [name] 的值的名字：它自己，加上初始化式 / 赋值右边用到了它们的局部变量。
  static Set<String> _derived(String body, String rawBody, String name) {
    final Set<String> names = <String>{name};
    bool grew = true;
    while (grew) {
      grew = false;
      for (final RegExpMatch m in _localAssignment.allMatches(body)) {
        final String target = m[1]!;
        if (names.contains(target)) continue;
        final int end = _expressionEnd(body, m.end);
        final String c = body.substring(m.end, end);
        final String r = rawBody.substring(m.end, end);
        if (names.any((String n) => _LoadPath._usesAsValue(c, r, n))) {
          grew |= names.add(target);
        }
      }
    }
    return names;
  }
}

/// 文件里可能有静态转发函数（有 `static`，也有错误 / 状态通道调用）：粗筛，免得给每个文件都算通道。
final RegExp _staticChannelHint = RegExp(
  r'\.\s*(?:send|completeError|addError|add)\s*\(',
);

/// 只是一个名字（不带 `.`）。
final RegExp _identifierOnly = RegExp(r'^[A-Za-z_$][\w$]*$');

/// 声明以 `static` 开头（前面可以有注解）。
final RegExp _staticMember = RegExp(
  r'^\s*(?:@[\w.]+(?:\([^)]*\))?\s*)*static\b',
);

/// `StreamController<T> name` / `name = StreamController…`。
final RegExp _controllerDeclaration = RegExp(
  r'\bStreamController\s*(?:<[^;{}()]*>)?\s*\??\s+([A-Za-z_$][\w$]*)\s*[=;,)]'
  r'|([A-Za-z_$][\w$]*)\s*=\s*StreamController\b',
);

/// 任意一次调用：`<链>(`。
final RegExp _anyCall = RegExp(
  r'([A-Za-z_$][\w$]*(?:\s*[?!]?\s*\.\s*[A-Za-z_$][\w$]*)*)\s*\(',
);

/// 局部变量声明 / 赋值：`final T x = `、`x = `（不是 `==` / `=>`）。
final RegExp _localAssignment = RegExp(
  r'(?<![\w$.])([A-Za-z_$][\w$]*)\s*=(?![=>])',
);

/// [code] 里从 [from] 起那个表达式的结束下标：深度 0 的 `;` / `,`，或越出起点所在括号的闭括号。
int _expressionEnd(String code, int from) {
  int depth = 0;
  for (int i = from; i < code.length; i++) {
    final String c = code[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) return i;
      depth--;
    } else if (depth == 0 && (c == ';' || c == ',')) {
      return i;
    }
  }
  return code.length;
}

// ── Future 数据流（规则 4） ──────────────────────────────────────────────

/// 一处可能把值存进某个名字的写入：变量声明 / 赋值（`x = e`、`x ??= e`、`x[i] = e`）、往集合里放
/// （`xs.add(e)` / `addAll` / `insert` / `putIfAbsent` / `update`…）、`for (x in e)` 的循环变量。
/// [valueStart, valueEnd) 是被存进去的那个表达式。
final class _CarrierSite {
  _CarrierSite(
    this.name,
    this.at,
    this.valueStart,
    this.valueEnd, {
    required this.viaThis,
    this.type,
  });

  final String name;
  final int at;
  final int valueStart;
  final int valueEnd;

  /// 这一处同时是声明时写下的类型：`final Future<X> f = …` 的 `Future<X>`；`final f = …` /
  /// `var f = …` 为空串（没写，按值推）；不是声明（`f = …`、`xs.add(…)`）为 null。
  final String? type;

  /// 写成 `this.name`：一定是字段。
  final bool viaThis;
}

final RegExp _assignmentSite = RegExp(
  r'(?<![\w$.])(this\s*\.\s*)?([A-Za-z_$][\w$]*)\s*(?:\[[^\[\]]*\]\s*)?(?:\?\?=|=(?![=>]))',
);
final RegExp _collectionSite = RegExp(
  r'(?<![\w$.])(this\s*\.\s*)?([A-Za-z_$][\w$]*)\s*(?:\?\.|\.\.|\.)\s*'
  r'(?:add|addAll|insert|insertAll|putIfAbsent|update|addEntries|complete)\s*\(',
);
final RegExp _forInSite = RegExp(
  r'(?<![\w$])(await\s+)?for\s*\(\s*(?:final|var)?\s*'
  r'(?:[A-Za-z_$][\w$<>?,. ]*\s+)?([A-Za-z_$][\w$]*)\s+in\b',
);

List<_CarrierSite> _carrierSites(_Parsed file) {
  final String code = file.code;
  final List<_CarrierSite> out = <_CarrierSite>[];
  for (final RegExpMatch m in _assignmentSite.allMatches(code)) {
    // `==`、`<=`、`>=`、`!=` 进不来（名字与 `=` 之间只有空白 / 下标）；`=>` 已排除。
    out.add(
      _CarrierSite(
        m[2]!,
        m.start,
        m.end,
        _expressionEnd(code, m.end),
        viaThis: m[1] != null,
        type: m[1] != null ? null : _declaredTypeBefore(code, m.start),
      ),
    );
  }
  for (final RegExpMatch m in _collectionSite.allMatches(code)) {
    final int close = _matchParen(code, m.end - 1);
    if (close < 0) continue;
    out.add(_CarrierSite(m[2]!, m.start, m.end, close, viaThis: m[1] != null));
  }
  for (final RegExpMatch m in _forInSite.allMatches(code)) {
    // `await for (x in stream)`：x 是流里的值，不是 Future。
    if (m[1] != null) continue;
    final int open = code.indexOf('(', m.start);
    final int close = _matchParen(code, open);
    if (close < 0) continue;
    out.add(
      _CarrierSite(
        m[2]!,
        m.start,
        m.end,
        close,
        viaThis: false,
        type: _declaredTypeBefore(code, m.start + m[0]!.lastIndexOf(m[2]!)),
      ),
    );
  }
  return out;
}

/// [at] 处的名字若是在声明它（前面是类型或 `final` / `var` / `late` / `const`），返回写下的类型
/// （没写类型为空串）；不是声明返回 null。
String? _declaredTypeBefore(String code, int at) {
  int i = _skipSpaceBack(code, at - 1);
  if (i < 0) return null;
  final String c = code[i];
  if (!(c == '>' || c == '?' || c == ')' || _wordChar.hasMatch(c))) {
    return null;
  }
  // 往回到语句 / 形参的边界（深度 0 的 `;` `{` `}` `(` `,`）。
  int depth = 0;
  int j = i;
  for (; j >= 0; j--) {
    final String d = code[j];
    if (d == '>' || d == ')' || d == ']') {
      depth++;
    } else if (d == '<' || d == '(' || d == '[') {
      if (depth == 0) break;
      depth--;
    } else if (depth == 0 && (d == ';' || d == '{' || d == '}' || d == ',')) {
      break;
    }
  }
  final String head = code
      .substring(j + 1, i + 1)
      .replaceAll(
        RegExp(r'\b(?:final|var|late|const|static|covariant|required)\b'),
        ' ',
      )
      .trim();
  final String raw = code.substring(j + 1, i + 1);
  if (head.isEmpty) {
    return RegExp(r'\b(?:final|var|late|const)\b').hasMatch(raw) ? '' : null;
  }
  // 前面是一个表达式（`return x`、`a + b`、`await x`）而不是类型：只有标识符、类型实参、
  // `?`、`.`、函数类型才是类型。
  if (RegExp(
        r'\b(?:return|await|yield|throw|case|in|is|as|if|else)\b',
      ).hasMatch(head) ||
      RegExp(r'[=+\-*/%!&|^~:]').hasMatch(head.replaceAll('?', ''))) {
    return null;
  }
  return head;
}

/// 能装着「还没抛出来的加载失败」的类型：Future / FutureOr / Stream / Completer，含函数类型的
/// 返回值、集合的元素类型。
final RegExp _asyncCarrierType = RegExp(
  r'\b(?:Future|FutureOr|Stream|Completer)\b',
);

/// 异步入口产出的值存在哪些名字里（每个库、每个文件各算一份）。
///
/// 不变式（规则 4）：**一个库的异步入口产出的 Future，不论直接写在 `try` 体 / 接收者链里，还是先
/// 流进本文件的局部变量、字段、集合元素、闭包返回值，都不得在一个吞掉加载异常的兜底处理块之下被
/// `await` / 处理。** 这里把「流进去」算成一组名字：
///
/// - **变量 / 字段 / 集合**：写入的值（[_CarrierSite]）引用了入口或已经装着它的名字。写入的值以
///   `await` 开头时存的是完成值（加载失败已在那个 `await` 处抛出），不算；写入的是闭包时，闭包体
///   引用了就算（调用它得到的 Future 带着它）。局部变量的作用域是所在的声明，字段（`this.x`、
///   类里声明的同名字段）是整个类，顶层变量是整个文件；`for (x in xs)` 的循环变量随 `xs`。
///
/// - **本文件的函数 / 方法 / getter**（转手函数）：体里引用了入口、装着入口产出值的名字，或别的
///   转手函数（到不动点）——`Future<X> _split(t) => Entry.words(t)`、`String _hash(f) =>
///   ffcSha256File(f)`。调用它就是调用那个入口：同步的在调用点抛，异步的随它返回的 Future 走到
///   `await` 处。名字按作用域解析，不按拼写：顶层函数在整个文件可见；成员只认同一个类里不带限定名
///   的调用、`this.m(…)` 与静态的 `类.m(…)`——`other.m(…)`（别的对象的同名成员）、`).m(…)` 不算。
///   存进变量的是转手函数的返回值时，只有异步的转手函数（返回 Future / Stream 或带 `async`）带着
///   没抛出来的加载失败。
///
/// 看不见的：经形参 / 返回值跨文件流动（`void f(Future<X> pending)` 在别的文件被调用；别的文件的
/// 普通函数返回入口的 Future——包里的服务转发由「转交层」闭包认）、函数体里的局部函数声明、同一个
/// 库里别的 part / 扩展里声明的成员、注入的闭包字段（构造时传进来的 `Future<…> Function(…)`）、
/// 经 `Completer.complete(入口的 Future)` 之外的间接容器（`Map` 的 `entries`、记录字段）。这几类
/// 由行为测试守住（见文件头「看不见的」）。偏严的一面：转手函数体里只在闭包里（不调用就不跑）引用
/// 入口也算。
/// 一个转手函数：声明它的类（顶层为 null）、它带着的入口、是不是异步声明、是不是 getter。
typedef _Relay = ({String? container, String origin, bool async, bool getter});

final class _Carriers {
  _Carriers._(this._origins);

  /// 键（[_Entries.firstRef] 的返回值 / 名字）→ 它带着的那个入口。
  final Map<String, String> _origins;
  final List<({String name, int start, int end})> _names =
      <({String name, int start, int end})>[];

  /// 转手函数：名字 → 声明它的类（顶层为 null）、它带着的入口、是不是异步声明、是不是 getter。
  final Map<String, List<_Relay>> _relays = <String, List<_Relay>>{};

  static final RegExp _getterHead = RegExp(r'\bget\s+$');

  /// [u] 是 getter：名字前面紧挨着 `get`（读它就是调用它）。
  static bool _getterOf(_Unit u) {
    final int at = u.text.indexOf(RegExp('\\b${RegExp.escape(u.name)}\\b'));
    return at > 0 && _getterHead.hasMatch(u.text.substring(0, at));
  }

  static final RegExp _asyncType = RegExp(r'\b(?:Future|FutureOr|Stream)\b');
  static final RegExp _asyncBody = RegExp(r'\)\s*async\b');

  /// [u] 是异步声明：返回 Future / FutureOr / Stream，或体前写着 `async`。
  static bool isAsync(_Unit u) =>
      !u.isField &&
      (_asyncType.hasMatch(u.type) || _asyncBody.hasMatch(u.text));

  static _Carriers of(_Parsed file, _Entries reach, Set<String> asyncKeys) {
    final _Carriers out = _Carriers._(<String, String>{});
    // 变量 / 字段 / 集合与转手函数一起到不动点：`final b = a;` 之后的 `b`、读字段的 getter、
    // 调转手函数的转手函数都算。
    final List<_CarrierSite> sites = file.carrierSites;
    final Set<int> taken = <int>{};
    final Set<int> relayed = <int>{};
    bool grew = true;
    while (grew) {
      grew = false;
      for (int i = 0; i < file.units.length; i++) {
        if (relayed.contains(i)) continue;
        final _Unit u = file.units[i];
        if (u.isField || u.name == 'new') continue;
        final String? origin =
            reach.firstRef(u.text, file.file, u.container) ??
            out._nameRef(u.text, u.start) ??
            out._relayRef(u.text, u.container);
        if (origin == null) continue;
        relayed.add(i);
        (out._relays[u.name] ??= <_Relay>[]).add((
          container: u.container,
          origin: origin,
          async: isAsync(u),
          getter: _getterOf(u),
        ));
        grew = true;
      }
      for (int i = 0; i < sites.length; i++) {
        if (taken.contains(i)) continue;
        final _CarrierSite site = sites[i];
        final String value = file.code
            .substring(site.valueStart, site.valueEnd)
            .trim();
        final bool closure = _closureStart.hasMatch(value);
        if (!closure && value.startsWith('await')) continue;
        final String? container = file.containerAt(site.at);
        // 名字的静态类型（声明处写下的，或同一作用域里那个名字的声明）：写了类型就按类型认——
        // 不是 Future / Stream / Completer（或它们的函数类型 / 集合）的名字装不住没抛出来的加载
        // 失败（`final Controller c = Controller(onWords: words)` 存的是对象，不是那个 Future）。
        final String? declared = _declaredType(file, sites, site);
        if (declared != null &&
            declared.isNotEmpty &&
            !_asyncCarrierType.hasMatch(declared)) {
          continue;
        }
        // 存的是闭包：调用它时同步、异步的加载失败都会出来，引用任何入口都算。存的是值：只有
        // 异步入口的值（还没 await 的 Future / Stream）带着没抛出来的加载失败——同步入口在
        // 这里已经抛了。
        final String? origin = closure
            ? reach.firstRef(value, file.file, container) ??
                  out._nameRef(value, site.valueStart) ??
                  out._relayRef(value, container)
            : _asyncRef(file, reach, value, container, asyncKeys) ??
                  out._nameRef(value, site.valueStart) ??
                  out._relayRef(value, container, asyncOnly: true);
        if (origin == null) continue;
        taken.add(i);
        final (int start, int end) = _scopeOf(file, site);
        out._names.add((name: site.name, start: start, end: end));
        out._origins['${site.name}@$start'] = origin;
        grew = true;
      }
    }
    return out;
  }

  /// [text] 引用了一个异步入口（声明返回 Future / FutureOr / Stream 或带 `async`）：返回它。
  static String? _asyncRef(
    _Parsed file,
    _Entries reach,
    String text,
    String? container,
    Set<String> asyncKeys,
  ) {
    for (final String key in reach.refsIn(text, file.file, container)) {
      if (asyncKeys.contains(key)) return key;
    }
    return null;
  }

  /// [text]（从文件下标 [offset] 起）读了一个装着入口产出值的名字：返回那个入口。写它（`x = …`）、
  /// 别人的成员（`a.x`，`this.x` 除外）、命名实参的标签不算。
  String? _nameRef(String text, int offset) {
    if (_names.isEmpty) return null;
    for (final RegExpMatch m in _identifier.allMatches(text)) {
      final String id = m[0]!;
      final int before = _skipSpaceBack(text, m.start - 1);
      if (before >= 0 && text[before] == '.') {
        final int owner = _skipSpaceBack(text, before - 1);
        if (_wordEndingAt(text, owner) != 'this') continue;
      } else if (m.start > 0 && _wordChar.hasMatch(text[m.start - 1])) {
        continue;
      }
      final int after = _skipSpace(text, m.end);
      if (after < text.length) {
        if (text.startsWith('??=', after)) continue;
        if (text[after] == '=' &&
            !text.startsWith('==', after) &&
            !text.startsWith('=>', after)) {
          continue;
        }
        if (text[after] == ':' &&
            (before < 0 || text[before] == '(' || text[before] == ',')) {
          continue;
        }
      }
      final int at = offset + m.start;
      for (final ({String name, int start, int end}) n in _names) {
        if (n.name == id && at >= n.start && at < n.end) {
          return _origins['${n.name}@${n.start}'];
        }
      }
    }
    return null;
  }

  /// [text]（位于 [container] 里）调用 / 引用了一个转手函数：返回它带着的入口。[asyncOnly] 时只认
  /// 异步的转手函数（取它的返回值存起来的场合）。
  ///
  /// 名字按作用域解析：不带限定名的只认顶层函数与同一个类里的成员；`this.m` 认同一个类的成员；
  /// `类.m` 认那个类的（静态）成员；别的限定（`other.m`、`).m`、`?.m`）不算。写它（`m = …`）、
  /// 命名实参的标签不算。只认**调用**（`m(…)` / `m<T>(…)`）与 getter 的读取：把方法撕下来当回调
  /// 交出去（`stream.listen(_onOutput)`）时它不在这里跑，抛出的也不经这里的处理块。
  String? _relayRef(String text, String? container, {bool asyncOnly = false}) {
    if (_relays.isEmpty) return null;
    for (final RegExpMatch m in _identifier.allMatches(text)) {
      final List<_Relay>? hits = _relays[m[0]!];
      if (hits == null) continue;
      String? owner;
      final int before = _skipSpaceBack(text, m.start - 1);
      if (before >= 0 && text[before] == '.') {
        owner = _wordEndingAt(text, _skipSpaceBack(text, before - 1));
        if (owner.isEmpty) continue;
      } else if (m.start > 0 && _wordChar.hasMatch(text[m.start - 1])) {
        continue;
      }
      final int after = _skipSpace(text, m.end);
      if (after < text.length) {
        if (text.startsWith('??=', after)) continue;
        if (text[after] == '=' &&
            !text.startsWith('==', after) &&
            !text.startsWith('=>', after)) {
          continue;
        }
        if (text[after] == ':' &&
            (before < 0 ||
                text[before] == '(' ||
                text[before] == ',' ||
                text[before] == '{')) {
          continue;
        }
      }
      final bool call =
          after < text.length && (text[after] == '(' || text[after] == '<');
      for (final _Relay r in hits) {
        if (asyncOnly && !r.async) continue;
        if (!call && !r.getter) continue;
        final bool inScope = switch (owner) {
          null => r.container == null || r.container == container,
          'this' => r.container != null && r.container == container,
          _ => r.container != null && r.container == owner,
        };
        if (inScope) return r.origin;
      }
    }
    return null;
  }

  /// [text] 直接引用了入口、读了装着入口产出值的名字，或调用了转手函数：返回那个入口。
  String? firstRef(
    _Parsed file,
    _Entries reach,
    String text,
    int offset,
    String? container,
  ) =>
      reach.firstRef(text, file.file, container) ??
      _nameRef(text, offset) ??
      _relayRef(text, container);

  /// [site] 写入的那个名字的静态类型：这一处就是声明时用它；否则找字段 / 顶层变量的声明类型，
  /// 再找同一个声明（函数）里同名的那个声明。没写类型为空串，找不到为 null（按值推）。
  static String? _declaredType(
    _Parsed file,
    List<_CarrierSite> sites,
    _CarrierSite site,
  ) {
    if (site.type != null) return site.type;
    final _Container? owner = file.containerOf(site.at);
    for (final _Unit u in file.units) {
      if (!u.isField || u.name != site.name) continue;
      if (u.container == owner?.name || u.container == null) return u.type;
    }
    final _Unit? unit = file.unitAt(site.at);
    if (unit == null) return null;
    for (final _CarrierSite other in sites) {
      if (other.name == site.name &&
          other.type != null &&
          other.at >= unit.start &&
          other.at < unit.end) {
        return other.type;
      }
    }
    // 形参：`(Future<X> pending)` / `{List<Future<X>> all}`。
    final int brace = unit.text.indexOf('{');
    final String header = brace < 0 ? unit.text : unit.text.substring(0, brace);
    final RegExpMatch? param = RegExp(
      '([A-Za-z_\$][\\w\$<>?,. ]*?)\\s+${RegExp.escape(site.name)}\\s*[,)}\\]=]',
    ).firstMatch(header);
    return param?.group(1)?.trim();
  }

  static (int, int) _scopeOf(_Parsed file, _CarrierSite site) {
    final _Container? owner = file.containerOf(site.at);
    bool fieldOf(String? container) => file.units.any(
      (_Unit u) => u.isField && u.container == container && u.name == site.name,
    );
    if (owner != null && (site.viaThis || fieldOf(owner.name))) {
      return (owner.start, owner.end);
    }
    final _Unit? unit = file.unitAt(site.at);
    // 顶层变量（不在任何函数里写的，或同名的顶层变量）：整个文件。
    if (unit == null || (unit.container == null && fieldOf(null))) {
      return (0, file.code.length);
    }
    return (unit.start, unit.end);
  }
}

/// 以闭包开头的表达式：`(…) =>` / `(…) async {` / `() {`。
final RegExp _closureStart = RegExp(
  r'^\((?:[^()]|\([^()]*\))*\)\s*(?:async\*?|sync\*)?\s*(?:=>|\{)',
);

// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

// 整仓源码解析进语法树，单个 tester 就占数 GB：按重型套件切批（dist_plan.dart
// kDistMemHeavyTag，BUG-5993）。
@Tags(<String>['mem-heavy'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/ast_receiver.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 变异实测每条都把全部源码重扫一遍，合在一个文件里要三分多钟。
enum NoFallbackPart {
  /// 规则、登记、自检，与绑定文件里的变异。
  rules,

  /// 经 Future 链、转手函数与别的包转交之后的变异。
  forwarded,
}

/// 规则、登记、自检，与绑定文件里的变异。
void main() => nativeAlwaysNoFallbackTests(NoFallbackPart.rules);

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
void nativeAlwaysNoFallbackTests(NoFallbackPart part) {
  // 测试 cwd 是 `fushi/`。
  final String repo = p.normalize(p.absolute('..'));
  final List<_AlwaysCrate> crates = _alwaysCrates(repo);
  final Map<String, String> sources = _dartSources(repo);
  final Map<String, _Parsed> parsed = <String, _Parsed>{
    for (final MapEntry<String, String> e in sources.entries)
      e.key: _Parsed.of(e.key, e.value),
  };
  final _Scan scan = _Scan.of(crates, parsed);
  if (part == NoFallbackPart.rules) {
    if (Platform.environment['FUSHI_GUARD_DUMP'] == '1') {
      // 调守卫用：看闭包算出了什么。
      // ignore: avoid_print
      print(scan.describe());
    }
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

  /// 同 [mutate]，一次改几个文件：文件 → 把原文里逐字出现的首个 [_Edit.anchor] 换成
  /// [_Edit.replacement]（`anchor` 为空串 = 追加到文件末尾）。锚点是字面文本，不是正则。
  List<_Finding> mutateMany(Map<String, _Edit> edits) {
    final Map<String, _Parsed> changed = <String, _Parsed>{...parsed};
    for (final MapEntry<String, _Edit> e in edits.entries) {
      final String original = sources[e.key]!;
      final _Edit edit = e.value;
      final String next = edit.anchor.isEmpty
          ? original + edit.replacement
          : original.replaceFirst(edit.anchor, edit.replacement);
      expect(next, isNot(original), reason: '${e.key} 里找不到变异锚点 ${edit.anchor}');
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

  if (part == NoFallbackPart.rules) {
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
      const String probe =
          '\n\nvoid argumentErrorProbe() {\n'
          '  try {\n'
          '    FushiFsrs.instance;\n'
          '  } on ArgumentError {\n'
          '    return;\n'
          '  }\n'
          '}\n';
      expect(
        mutate(
          probeFile,
          end,
          (Match m) => probe,
        ).map((_Finding f) => '${f.rule} ${f.what}'),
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
        final List<_Finding> fresh = mutateMany(<String, _Edit>{
          probeFile: (anchor: '', replacement: probe),
          'packages/fushi_srs/lib/src/store/srs_core.dart': (
            anchor: "throw lib.missingSymbols('srs store', e.message ?? e);",
            replacement: replacement,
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

    test('执行器对齐：把函数型形参交给 Isolate.spawn 的声明恰好是 _spawnExecutors 登记的那些', () {
      // 这类执行器在代码里看不到「调用形参」，派生不出；新写一个就得在登记表里说明它等不等结果，
      // 否则交给它的 tear-off 罩在兜底里会漏（BUG-5813 复审：runIsolateJob）。
      expect(_spawnForwarders(parsed), <String>{
        for (final _SpawnExecutor e in _spawnExecutors) '${e.file}#${e.name}',
      });
      expect(
        scan.executors.derivedKeys,
        // 带根入口把 job 包进闭包再交给 runIsolateJob：派生要穿过这层闭包追到它（漏了，经它交出的
        // worker 罩在兜底里就看不到）。
        containsAll(<String>['runIsolateJob#0', 'runIsolateJobWithRoots#0']),
        reason: scan.executors.derivedKeys.join('\n'),
      );
    });

    test('执行器派生只收函数形状的形参：同名撞车不传染，规模有上限（BUG-5813 第三审）', () {
      final Set<String> keys = scan.executors.derivedKeys;
      // 这些都是 `String` 形参转交给同名集合方法（`_ids.contains(id)`、`get(path)`），曾因按名字
      // 撞上某个真执行器被派生进来，再沿 `.contains(p)` / `.add(p)` 传染到延后回调。
      for (final String notExecutor in <String>[
        'AgentLiveSessions.contains#0',
        'AdminClient.get#0',
        'AgentAskReport.knows#0',
      ]) {
        expect(keys, isNot(contains(notExecutor)), reason: notExecutor);
      }
      // 上限：撞名传染回来时派生规模会成千上万地涨（第三审实测 6626）。真长出新执行器、超了就核对
      // 新增的每一条确实是「这次调用里就跑交来的函数」，再把上限调到新值。
      expect(
        keys.length,
        lessThanOrEqualTo(_derivedExecutorCeiling),
        reason: '派生 ${keys.length} 个：\n${(keys.toList()..sort()).join('\n')}',
      );
    });
  }

  group('变异实测（在真实源码上把删掉的旧写法加回去，必须判红）', () {
    if (part == NoFallbackPart.rules) {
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
          'fushi/lib/src/models/dictionary_lookup_service.dart',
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
        const String registered =
            '4|$file|catch 罩住 FushiDicts.loadPendingAsync';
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
          for (final String _ in fakes)
            '4 catch 罩住 FushiDicts.probeDictContent',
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
    }

    if (part == NoFallbackPart.forwarded) {
      test('(t) 手柄步进的分词改成 Future 链上兜底：catchError / then(onError:) / onError', () {
        final List<_Finding> viaCatchError = mutate(
          'fushi/lib/src/pages/implementations/video_fushi/controller_lookup.part.dart',
          'await TokenizationService.words(sentence);',
          (Match m) =>
              'await TokenizationService.words(sentence)'
              '.catchError((Object _) => <String>[sentence]);',
        );
        expect(
          viaCatchError.map((_Finding f) => '${f.rule} ${f.what}'),
          <String>['4 .catchError 罩住 TokenizationService.words'],
        );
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
          'fushi/lib/src/media/manga/reader/page/manga_controller_lookup_target.dart',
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
          const _Edit businessCatch = (
            anchor: '',
            replacement:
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
          expect(mutateMany(<String, _Edit>{user: businessCatch}), isEmpty);
          // 引擎 isolate 没了时交出去的类型改成业务异常：同样的处理块就接得住加载失败了。
          final List<_Finding> lossy = mutateMany(<String, _Edit>{
            engine: (
              anchor:
                  'final class FushiBackgroundLookupException extends Error {',
              replacement:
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
          'fushi/lib/src/models/dictionary_lookup_service.dart',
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
              (_Finding f) =>
                  '${f.rule} ${f.what.split(' ').take(2).join(' ')}',
            ),
            <String>['4 on Object'],
            reason: '$anchor\n${added.join('\n')}',
          );
        }
      });

      test('(z) PDF 阅读器渲染当前页的兜底改回裸 catch：跨包追到 app 调用方，红（BUG-5813）', () {
        // renderPdfPage（fushi_engine 公开出口）会把编码库加载失败原样上抛；app 里的调用方
        // 只许接 [Exception]，裸 catch 会把它变成「这页没图」。
        final List<_Finding> added = mutate(
          'fushi/lib/src/pages/implementations/reader_pdf_page.dart',
          '} on Exception catch (e, stack) {\n'
              "      ErrorLogService.instance.log('ReaderPdfPage.renderPage'",
          (Match m) => m[0]!.replaceFirst('on Exception catch', 'catch'),
        );
        expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
          '4 catch 罩住 renderPdfPage',
        ], reason: added.join('\n'));
      });

      test(
        '(z2) 漫画分镜检测的兜底改回 on Object：compute 交出的 tear-off 照样追到，红（BUG-5813 复审）',
        () {
          // preprocessPanelPageBytes（fushi_engine 公开出口）经 compute 在后台 isolate 跑，fushi_compute
          // 的加载失败原样带回 await 处；app 只许接 [Exception]。
          final List<_Finding> added = mutate(
            'fushi/lib/src/media/manga/reader/page/manga_panel_navigator.dart',
            '} on Exception catch (error, stack) {\n'
                '      // 只接读页 / 检测途中的业务失败。',
            (Match m) => m[0]!.replaceFirst('on Exception', 'on Object'),
          );
          expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
            '4 on Object 罩住 preprocessPanelPageBytes',
          ], reason: added.join('\n'));
        },
      );

      test(
        '(z3) 备份摘要 / peek / 合并预览删掉点名转交、只剩 catch-all：runIsolateJobWithRoots 交出的解包 worker 照样追到，红（BUG-5813 复审）',
        () {
          // _backupExtractWorker 经 runIsolateJobWithRoots（包一层交给登记的 spawn 执行器 runIsolateJob）在后台 isolate 用原生 zlib，
          // 加载失败以原 Error 带回 await 处；这三处必须先把它原样上抛。注释首句 → 删掉后守卫点名的
          // 那个被罩住的调用（summarizeBackupFile 经 _peekContentRowCounts 解包）。
          for (final MapEntry<String, String> e in <String, String>{
            '原生 zlib（[_extractEntriesStreaming]':
                'BackupRestoreService._extractEntriesStreaming',
            '原生 zlib 加载失败原样上抛，不退回通用确认框':
                'BackupRestoreService._extractEntriesStreaming',
            '解包跑在 [runIsolateJobWithRoots] 里':
                'BackupRestoreService._peekContentRowCounts',
          }.entries) {
            final List<_Finding> added = mutate(
              'fushi/lib/src/sync/backup_service/restore.part.dart',
              RegExp(
                r'on NativeLibraryUnavailableError \{\n\s*// '
                '${RegExp.escape(e.key)}'
                r'[\s\S]*?rethrow;\n\s*\} ',
              ),
              (Match m) => '',
            );
            expect(added.map((_Finding f) => '${f.rule} ${f.what}'), <String>[
              '4 catch 罩住 ${e.value}',
            ], reason: added.join('\n'));
          }
        },
      );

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
    }
  });

  if (part == NoFallbackPart.rules) {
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
          expect(
            s.findings.map((_Finding f) => '${f.rule} ${f.what}'),
            <String>['4 on ArgumentError 罩住 FushiDemo.instance'],
          );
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
          expect(
            s.findings.map((_Finding f) => '${f.rule} ${f.what}'),
            <String>['4 on ArgumentError 罩住 FushiDemo.instance'],
          );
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
Future<void> typedThen() => Future<int>(() => FushiDemo.instance.call())
    .then<void>((_) {}, onError: (Object e) {});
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
          '4 .then(onError:) 罩住 FushiDemo.instance',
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
Future<int> businessOnly() => Future<int>(() => FushiDemo.instance.call())
    .onError<Exception>((e, st) => 0);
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

      test('规则 4 沿跨库的公开转手上溯：app 库之间按 import 追（直接 / 隔两层 / 静态方法），按作用域解析不撞名', () {
        final _Scan s = run(<String, String>{
          'packages/fushi_demo/lib/src/demo_library.dart':
              '$demoLibrary$demoIndex',
          'fushi/lib/src/demo_user.dart': '''
void publicSteps() {
  DemoIndex.warmUp();
}
class Warmer {
  static void warm() => DemoIndex.warmUp();
}
''',
          'fushi/lib/src/demo_other.dart': '''
import 'demo_user.dart';
import 'package:fushi/src/demo_hop_two.dart';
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
void viaStatic() {
  try {
    Warmer.warm();
  } on Object {}
}
void passesThrough() {
  try {
    publicSteps();
  } on FushiDemoUnavailableError {
    rethrow;
  } catch (_) {}
}
''',
          'fushi/lib/src/demo_hop_one.dart': '''
import 'demo_user.dart';
void hopOne() => publicSteps();
''',
          'fushi/lib/src/demo_hop_two.dart': '''
import 'demo_hop_one.dart';
void hopTwo() {
  hopOne();
}
''',
          // 同名撞车：按 Dart 的作用域，下面每一处 `publicSteps(` 都不是 demo_user 里那一个。
          'fushi/lib/src/demo_shadow.dart': '''
import 'demo_user.dart';
void byParameter(void Function() publicSteps) {
  try {
    publicSteps();
  } catch (_) {}
}
void byLocal() {
  void publicSteps() {}
  try {
    publicSteps();
  } catch (_) {}
}
void byLoopVariable(List<void Function()> jobs) {
  for (final publicSteps in jobs) {
    try {
      publicSteps();
    } catch (_) {}
  }
}
class Host {
  void publicSteps() {}
  void run() {
    try {
      publicSteps();
    } catch (_) {}
  }
}
''',
          // 本库自己声明的同名顶层函数 / 类遮蔽导入的那个。
          'fushi/lib/src/demo_own.dart': '''
import 'demo_user.dart';
void publicSteps() {}
class Warmer {
  static void warm() {}
}
void ownOk() {
  try {
    publicSteps();
    Warmer.warm();
  } catch (_) {}
}
''',
          // 没导入 demo_user：同名调用不是那一个。
          'fushi/lib/src/demo_stranger.dart': '''
void publicSteps() {}
void strangerOk() {
  try {
    publicSteps();
  } catch (_) {}
}
''',
        });
        expect(
          s.findings.map((_Finding f) => '${f.file} ${f.rule} ${f.what}'),
          unorderedEquals(<String>[
            'fushi/lib/src/demo_other.dart 4 catch 罩住 publicSteps',
            'fushi/lib/src/demo_other.dart 4 catch 罩住 hopTwo',
            'fushi/lib/src/demo_other.dart 4 on Object 罩住 Warmer.warm',
          ]),
          reason: s.findings.join('\n'),
        );
      });

      test(
        '规则 4 沿 import 追包的公开出口：直接导入 / 经 export / 导入前缀 / 静态方法 / 包间链都红（BUG-5813）',
        () {
          final _Scan s = run(<String, String>{
            'packages/fushi_demo/lib/src/demo_library.dart':
                '$demoLibrary$demoIndex',
            // 包里的出口自己只接业务异常：加载失败原样放出去，本身不红。
            'packages/fushi_kit/lib/src/kit.dart': '''
import 'package:fushi_demo/src/demo_library.dart';
int renderKit() {
  try {
    return FushiDemo.instance.call();
  } on Exception {
    return 0;
  }
}
class Kit {
  static void warm() => DemoIndex.warmUp();
  void instanceWarm() => DemoIndex.warmUp();
}
void _privateKit() => DemoIndex.warmUp();
''',
            'packages/fushi_kit/lib/kit.dart': '''
export 'src/kit.dart' show renderKit, Kit;
''',
            // 别的包里转手一次：它也成了出口，app 照样追得到。
            'packages/fushi_relay/lib/relay.dart': '''
import 'package:fushi_kit/kit.dart';
int relay() => renderKit();
''',
            'fushi/lib/src/demo_app.dart': '''
import 'package:fushi_kit/kit.dart';
import 'package:fushi_kit/kit.dart' as kit;
import 'package:fushi_relay/relay.dart';
void direct() {
  try {
    renderKit();
  } catch (_) {}
}
void prefixed() {
  try {
    kit.renderKit();
  } catch (_) {}
}
void staticExit() {
  try {
    Kit.warm();
  } on Object {}
}
void chained() {
  try {
    relay();
  } catch (_) {}
}
void business() {
  try {
    renderKit();
  } on Exception catch (_) {}
}
''',
            // 导入时 hide 掉了出口、自己声明同名函数：不是那一个。
            'fushi/lib/src/demo_hidden.dart': '''
import 'package:fushi_kit/kit.dart' hide renderKit;
int renderKit() => 1;
void hiddenOk() {
  try {
    renderKit();
  } catch (_) {}
}
''',
            // 没导入出口所在的包：同名函数不是那一个。
            'fushi/lib/src/demo_stranger.dart': '''
int renderKit() => 1;
void strangerOk() {
  try {
    renderKit();
  } catch (_) {}
}
''',
          });
          expect(
            s.findings.map((_Finding f) => '${f.file} ${f.rule} ${f.what}'),
            unorderedEquals(<String>[
              'fushi/lib/src/demo_app.dart 4 catch 罩住 renderKit',
              'fushi/lib/src/demo_app.dart 4 catch 罩住 renderKit',
              'fushi/lib/src/demo_app.dart 4 on Object 罩住 Kit.warm',
              'fushi/lib/src/demo_app.dart 4 catch 罩住 relay',
            ]),
            reason: s.findings.join('\n'),
          );
          // 只给规则 4 用：出口不变成加载入口。
          expect(s.entryKeys, isNot(contains('renderKit')));
        },
      );

      test(
        '规则 4：包的公开构造算出口；tear-off 交给执行器（compute / Isolate.run / Future.sync）按调用算（BUG-5813 复审）',
        () {
          final _Scan s = run(<String, String>{
            'packages/fushi_demo/lib/src/demo_library.dart':
                '$demoLibrary$demoIndex',
            'packages/fushi_kit/lib/kit.dart': '''
import 'package:fushi_demo/src/demo_library.dart';
int preprocess(int page) {
  DemoIndex.warmUp();
  return page;
}
void warmKit() => DemoIndex.warmUp();
class Kit {
  Kit() {
    DemoIndex.warmUp();
  }
  Kit._quiet();
  factory Kit.open() => Kit();
  static int warm(int page) => preprocess(page);
}
''',
            'fushi/lib/src/demo_app.dart': '''
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:flutter/foundation.dart' as foundation;
import 'package:fushi_kit/kit.dart';
Future<void> viaCompute() async {
  try {
    await compute(preprocess, 1);
  } catch (_) {}
}
Future<void> viaPrefixedGeneric() async {
  try {
    await foundation.compute<int, int>(Kit.warm, 1);
  } on Object {}
}
Future<void> viaIsolateRun() async {
  try {
    await Isolate.run(warmKit);
  } catch (_) {}
}
Future<void> viaFutureSync() async {
  try {
    await Future.sync(warmKit);
  } catch (_) {}
}
void viaConstructor() {
  try {
    Kit();
  } catch (_) {}
}
void viaFactory() {
  try {
    Kit.open();
  } catch (_) {}
}
Future<void> businessOnly() async {
  try {
    await compute(preprocess, 1);
  } on Exception catch (_) {}
}
''',
            // 交出去的回调不在这次调用里跑：失败不经这里的处理块。
            'fushi/lib/src/demo_callbacks.dart': '''
import 'dart:async';
import 'package:fushi_kit/kit.dart';
Future<void> later(Stream<int> pages) async {
  try {
    pages.listen(preprocess);
    await Future<void>.delayed(Duration.zero, warmKit);
  } catch (_) {}
}
''',
          });
          expect(
            s.findings.map((_Finding f) => '${f.file} ${f.rule} ${f.what}'),
            unorderedEquals(<String>[
              'fushi/lib/src/demo_app.dart 4 catch 罩住 preprocess',
              'fushi/lib/src/demo_app.dart 4 on Object 罩住 Kit.warm',
              'fushi/lib/src/demo_app.dart 4 catch 罩住 warmKit',
              'fushi/lib/src/demo_app.dart 4 catch 罩住 warmKit',
              'fushi/lib/src/demo_app.dart 4 catch 罩住 Kit.new',
              'fushi/lib/src/demo_app.dart 4 catch 罩住 Kit.open',
            ]),
            reason: s.findings.join('\n'),
          );
        },
      );

      test(
        '规则 4：执行器名单从代码派生——登记的 spawn 执行器、串行器、转手的转手都按调用算，延后回调不算（BUG-5813 复审）',
        () {
          final _Scan s = run(<String, String>{
            'packages/fushi_demo/lib/src/demo_library.dart':
                '$demoLibrary$demoIndex',
            'packages/fushi_kit/lib/kit.dart': '''
import 'package:fushi_demo/src/demo_library.dart';
void warmKit() => DemoIndex.warmUp();
''',
            'fushi/lib/src/demo_app.dart': '''
import 'dart:async';
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';
import 'package:fushi_kit/kit.dart';
class Store {
  Future<void> _queue = Future<void>.value();
  Future<T> _serial<T>(FutureOr<T> Function() op) {
    final Future<T> next = _queue.then((_) => op());
    _queue = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }
  Future<void> viaSerial() async {
    try {
      await _serial(warmKit);
    } catch (_) {}
  }
}
Future<void> viaJob() async {
  try {
    await runIsolateJob((Object? _, void Function(Object?) emit) => warmKit(), null);
  } catch (_) {}
}
Future<void> _inBackground(void Function() job) =>
    runIsolateJob((Object? _, void Function(Object?) emit) => job(), null);
Future<void> _twice(void Function() job) => _inBackground(job);
Future<void> viaHelperOfHelper() async {
  try {
    await _twice(warmKit);
  } on Object {}
}
void _onEach(Stream<int> s, void Function() cb) {
  s.listen((_) => cb());
}
typedef Job = void Function();
typedef JobAlias = Job;
void _viaTypedef(JobAlias job) => job();
void _viaFunction(Function job) => Future.sync(() => job());
class Queue {
  void add(void Function() job) => job();
}
class Names {
  final List<String> _all = <String>[];
  void add(String name) => _all.add(name);
  bool has(String name) => _all.contains(name);
}
void Function()? _stored;
void _keep(void Function() cb) {
  _stored = cb;
}
Future<void> deferred(Stream<int> s) async {
  try {
    _onEach(s, warmKit);
    _keep(warmKit);
  } catch (_) {}
}
''',
          });
          expect(
            s.findings.map((_Finding f) => '${f.file} ${f.rule} ${f.what}'),
            unorderedEquals(<String>[
              'fushi/lib/src/demo_app.dart 4 catch 罩住 warmKit',
              'fushi/lib/src/demo_app.dart 4 catch 罩住 warmKit',
              'fushi/lib/src/demo_app.dart 4 on Object 罩住 warmKit',
            ]),
            reason: s.findings.join('\n'),
          );
          expect(
            s.executors.derivedKeys,
            containsAll(<String>[
              'runIsolateJob#0',
              'Store._serial#0',
              '_inBackground#0',
              '_twice#0',
            ]),
          );
          expect(s.executors.derivedKeys, isNot(contains('_onEach#1')));
          expect(s.executors.derivedKeys, isNot(contains('_keep#0')));
          // 函数 typedef（含别名到它的 typedef）与 `Function` 都是函数形状；`String` 形参转交给同名
          // 实例方法只是撞名，不派生。
          expect(
            s.executors.derivedKeys,
            containsAll(<String>[
              '_viaTypedef#0',
              '_viaFunction#0',
              'Queue.add#0',
            ]),
          );
          expect(s.executors.derivedKeys, isNot(contains('Names.add#0')));
        },
      );

      test('spawn 转交对齐：形参用函数 typedef 声明也认，非函数形参不认（BUG-5813 第三审）', () {
        const String file = 'fushi/lib/src/demo_spawn.dart';
        expect(
          _spawnForwarders(<String, _Parsed>{
            file: _Parsed.of(file, '''
import 'dart:isolate';
typedef Entry = void Function(SendPort port);
typedef EntryAlias = Entry;
Future<void> viaTypedef(EntryAlias entry, SendPort port) async {
  await Isolate.spawn(entry, port);
}
Future<void> viaGeneric(void Function(SendPort) entry, SendPort port) async {
  await Isolate.spawn(entry, port);
}
Future<void> viaString(String name, SendPort port) async {
  await Isolate.spawn(_run, name);
}
void _run(String name) {}
'''),
          }),
          <String>{'$file#viaTypedef', '$file#viaGeneric'},
        );
      });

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
        expect(
          red.findings.map((_Finding f) => '${f.rule} ${f.what}'),
          <String>[
            '4 catch 罩住 FushiDemo.load',
            '4 catch 罩住 FushiDemo.load',
            '4 catch 罩住 FushiDemo.load',
            '4 catch 罩住 FushiOther.load',
            '4 catch 罩住 FushiDemo.load',
          ],
        );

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
              c: path.thenTaken(
                (parseString(
                          content: 'final bool x = $c;',
                        ).unit.declarations.single
                        as TopLevelVariableDeclaration)
                    .variables
                    .variables
                    .single
                    .initializer!,
              ),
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
          expect(s.findings.map((_Finding f) => '${f.rule} ${f.what}'), <
            String
          >[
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
          expect(
            s.findings.map((_Finding f) => '${f.rule} ${f.what}'),
            <String>[
              '4 catch 罩住 DemoService.words',
              '4 on Object 罩住 DemoService.words',
              '4 catch 罩住 DemoService.words',
              '4 catch 罩住 DemoService.words',
              '4 on Error 罩住 DemoService.words',
              '4 catch 罩住 DemoService.words',
              '4 .catchError 罩住 DemoService.words',
              '4 catch 罩住 FushiDemo.instance',
              '4 .ignore 罩住 DemoService.words',
            ],
          );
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
  final Map<String, String> out = <String, String>{};
  // app 的 lib 与各包的 lib 走共享语料。
  for (final SourceFile f in productDartSources()) {
    out[f.path.startsWith('../')
        ? f.path.substring('../'.length)
        : 'fushi/${f.path}'] = f.text.replaceAll(
      '\r\n',
      '\n',
    );
  }
  // 各包的 bin/ 不在共享语料的根里（语料只收 lib），照旧自己列。
  for (final Directory pkg in Directory(
    p.join(repo, 'packages'),
  ).listSync().whereType<Directory>()) {
    final Directory bin = Directory(p.join(pkg.path, 'bin'));
    if (!bin.existsSync()) continue;
    for (final File f in bin.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
      out[p.relative(f.path, from: repo).replaceAll(r'\', '/')] = f
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
    }
  }
  return out;
}

/// 变异：把原文里逐字出现的首个 [anchor] 换成 [replacement]（[anchor] 为空串 = 追加到末尾）。
typedef _Edit = ({String anchor, String replacement});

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

/// 一个处理块：`try` 的一个 `on X` / `catch` 子句（语法树节点 [node]，所在的 `try` 是 [tryNode]）。
final class _Handler {
  _Handler(this.node, this.tryNode);

  final CatchClause node;
  final TryStatement tryNode;

  /// `on X` / `catch`。
  String get clause => type == null ? 'catch' : 'on $type';

  /// `on` 后面的类型名（去掉导入前缀与类型实参）；裸 `catch` 为 null。
  String? get type => switch (node.exceptionType) {
    null => null,
    NamedType(:final Token name) => name.lexeme,
    final TypeAnnotation other => other.toSource(),
  };

  /// `catch (e)` 的异常变量名；没写 `catch` 为 null。
  String? get variable => node.exceptionParameter?.name.lexeme;

  /// 处理块内容在文件里的下标范围 `[bodyStart, bodyEnd)`（[bodyEnd] 是它的 `}`）。
  int get bodyStart => node.body.leftBracket.end;
  int get bodyEnd => node.body.rightBracket.offset;
  int get offset => node.offset;
}

/// 一个带处理块的 `try`（语法树节点 [node]）。
final class _Try {
  _Try(this.node)
    : handlers = <_Handler>[
        for (final CatchClause c in node.catchClauses) _Handler(c, node),
      ];

  final TryStatement node;
  final List<_Handler> handlers;
  int get offset => node.offset;

  /// `try` 体内容在文件里的下标范围 `[bodyStart, bodyEnd)`。
  int get bodyStart => node.body.leftBracket.end;
  int get bodyEnd => node.body.rightBracket.offset;
}

/// 源码里的每个带处理块的 `try`。
Iterable<_Try> _tryBlocks(CompilationUnit unit) sync* {
  for (final TryStatement t in _nodesOf<TryStatement>(unit)) {
    if (t.catchClauses.isNotEmpty) yield _Try(t);
  }
}

/// 表达式形态的错误处理：`<接收者>.catchError(h)`、`<接收者>.then(…, onError: h)`、
/// `<接收者>.onError<E>(h)`、`<接收者>.handleError(h)`（含 `?.` 与级联 `..`）、`<接收者>.ignore()`。
/// 接收者就是它罩住的「`try` 体」，处理函数 `h` 就是「处理块」：`h` 正常返回（不管返回什么值，或
/// 什么都不返回）就是把失败换成了一个完成值，与 `catch` 里 `return` 同一回事。
final class _ExpressionHandler {
  _ExpressionHandler(this.call, this.handler);

  /// 那次调用。
  final MethodInvocation call;

  /// 处理函数实参；`.ignore()` 为 null。
  final Expression? handler;

  /// `.catchError` 那个 `.` 的下标。
  int get offset => call.operator?.offset ?? call.methodName.offset;

  /// `.catchError` / `.then(onError:)` / `.onError` / `.handleError` / `.ignore`。
  String get form => call.methodName.name == 'then'
      ? '.then(onError:)'
      : '.${call.methodName.name}';

  /// 接收者（级联时是级联的目标）。
  Expression? get receiver => call.realTarget;

  /// 接收者在文件里的下标范围 `[receiverStart, receiverEnd)`。
  int get receiverStart => receiver?.offset ?? offset;
  int get receiverEnd => receiver?.end ?? offset;

  /// `.onError<E>` 的 `E`；其余形态（接住一切）为 null。
  String? get type => call.methodName.name != 'onError'
      ? null
      : switch (call.typeArguments?.arguments.firstOrNull) {
          NamedType(:final Token name) => name.lexeme,
          _ => null,
        };

  /// 处理函数是闭包时的它。
  FunctionExpression? get closure => switch (handler) {
    final FunctionExpression f => f,
    _ => null,
  };

  /// 处理函数第一个形参的名字（装着这次的异常）；`_` / 没有为 null。
  String? get variable {
    final String? name =
        closure?.parameters?.parameters.firstOrNull?.name?.lexeme;
    return name == null || name.replaceAll('_', '').isEmpty ? null : name;
  }

  /// 处理函数不是闭包时它的原文，去掉空白（tear-off：`completer.completeError`、`_onFail`）。
  String? tearOff(String code) {
    final Expression? h = handler;
    if (h == null || closure != null) return null;
    return code.substring(h.offset, h.end).replaceAll(RegExp(r'\s+'), '');
  }

  /// `.ignore()`：没有处理函数，失败直接丢掉——永远算没传出去（接收者之后还被读的除外，见
  /// [_Scan.of]：错误仍在那次读 / `await` 处抛出）。
  bool get ignores => handler == null;
}

/// 源码里每一处表达式形态的错误处理（语法树上的方法调用，见 [_ExpressionHandler]）。
Iterable<_ExpressionHandler> _expressionHandlers(_Parsed file) sync* {
  for (final MethodInvocation call in file.nodes<MethodInvocation>()) {
    if (call.operator == null) continue;
    final List<Argument> args = call.argumentList.arguments;
    switch (call.methodName.name) {
      case 'ignore' when args.isEmpty:
        yield _ExpressionHandler(call, null);
      case 'then':
        for (final Argument a in args) {
          if (a is NamedArgument && a.name.lexeme == 'onError') {
            yield _ExpressionHandler(call, a.argumentExpression);
          }
        }
      case 'catchError' || 'onError' || 'handleError':
        for (final Argument a in args) {
          if (a is! Expression) continue;
          yield _ExpressionHandler(call, a);
          break;
        }
    }
  }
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
      out.tries.addAll(_tryBlocks(out.ast));
      out.errorHandlers.addAll(_expressionHandlers(out));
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

  /// 本文件按本地通道判定（[localChannels]）的静态转发函数：只看本文件，按文件缓存，变异重扫
  /// 复用没改的文件（每次扫描都对全仓跑 [_staticChannelHint] 要一秒多）。
  late final List<MapEntry<String, _Forwarder>> localStaticForwarders =
      _staticChannelHint.hasMatch(code) && code.contains('static')
      ? localChannels.staticForwarders(this).toList()
      : const <MapEntry<String, _Forwarder>>[];

  /// 同 [localStaticForwarders]，实例转发方法。
  late final List<MapEntry<String, _Forwarder>> localInstanceForwarders =
      _staticChannelHint.hasMatch(code)
      ? localChannels.instanceForwarders(this).toList()
      : const <MapEntry<String, _Forwarder>>[];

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

  /// 本文件用 `part '…'` 并进本库的文件（仓库相对路径，语法树的 `PartDirective`）。
  late final List<String> parts = <String>[
    for (final Directive d in ast.directives)
      if (d is PartDirective)
        if (d.uri.stringValue case final String uri) _resolveDartUri(file, uri),
  ];

  /// 本文件的 `import`（语法树的 `ImportDirective`；`dart:` 不在内）。
  late final List<_Namespace> imports = <_Namespace>[
    for (final Directive d in ast.directives)
      if (d is ImportDirective) ?_namespaceOf(file, d, d.prefix?.name),
  ];

  /// 本文件的 `export`（语法树的 `ExportDirective`；`dart:` 不在内）。
  late final List<_Namespace> exports = <_Namespace>[
    for (final Directive d in ast.directives)
      if (d is ExportDirective) ?_namespaceOf(file, d, null),
  ];

  /// 异步声明只取决于当前文件。全仓变异每轮仍合并所有文件，替换的文件由新实例重新计算。
  late final List<String> asyncKeys = <String>[
    for (final _Unit u in units)
      if (_Carriers.isAsync(this, u)) u.key,
  ];

  /// 语法树里全部 [T] 节点（源码顺序），按类型缓存。
  List<T> nodes<T extends AstNode>() =>
      (_nodes[T] ??= _nodesOf<T>(ast)) as List<T>;
  final Map<Type, List<AstNode>> _nodes = <Type, List<AstNode>>{};

  /// 落在 `[start, end)` 里的 [T] 节点（源码顺序）。
  Iterable<T> nodesIn<T extends AstNode>(int start, int end) =>
      nodes<T>().where((T n) => n.offset >= start && n.end <= end);

  /// `[start, end)` 里的构造与方法调用节点（源码顺序；未解析的语法树里 `X(…)` 是方法调用）。
  List<Expression> invocationsIn(int start, int end) => <Expression>[
    ...nodesIn<InstanceCreationExpression>(start, end),
    ...nodesIn<MethodInvocation>(start, end),
  ]..sort((Expression a, Expression b) => a.offset.compareTo(b.offset));

  /// 本文件里每次调用的直接实参：实参表达式的起点 → 位次与表达式终点（[_handedToExecutor] 用）。
  late final Map<int, (_ArgSlot, int)> argSlots = <int, (_ArgSlot, int)>{
    for (final Expression call in <Expression>[
      ...nodes<MethodInvocation>(),
      ...nodes<InstanceCreationExpression>(),
    ])
      for (final (Expression a, _ArgSlot s) in _argSlotsOf(call))
        a.offset: (s, a.end),
  };

  /// 本文件里可能是执行器的形参（[_Executors.of]）。按文件缓存，变异重扫复用没改的文件。
  late final List<_ExecutorCandidate> executorCandidates =
      _ExecutorCandidate.allIn(this);

  /// 词法记号（注释不在其中；串字面量是一个记号，串插值里的名字单独成记号）。
  late final List<Token> tokens = <Token>[
    for (Token t = ast.beginToken; !t.isEof; t = t.next!) t,
  ];

  /// 起点落在 `[start, end)` 里的记号。
  Iterable<Token> tokensIn(int start, int end) sync* {
    int lo = 0;
    int hi = tokens.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (tokens[mid].offset < start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    for (int i = lo; i < tokens.length && tokens[i].offset < end; i++) {
      yield tokens[i];
    }
  }

  /// 声明 [u] 的语法树节点：顶层函数、方法 / getter、构造函数、字段 / 顶层变量（多变量声明里的那
  /// 一个）。按名字记号落在 [u] 的范围里认。
  AstNode? declarationOf(_Unit u) => _declarationOf.putIfAbsent(u.start, () {
    for (final (Token name, AstNode d) in _declarations) {
      if (name.offset >= u.start &&
          name.offset < u.end &&
          (d is ConstructorDeclaration && d.name == null
                  ? 'new'
                  : name.lexeme) ==
              u.name) {
        return d;
      }
    }
    return null;
  });
  final Map<int, AstNode?> _declarationOf = <int, AstNode?>{};
  late final List<(Token, AstNode)> _declarations = <(Token, AstNode)>[
    for (final FunctionDeclaration d in nodes<FunctionDeclaration>())
      if (d.parent is CompilationUnit) (d.name, d),
    for (final MethodDeclaration d in nodes<MethodDeclaration>()) (d.name, d),
    for (final ConstructorDeclaration d in nodes<ConstructorDeclaration>())
      if (d.name ?? d.typeName?.token case final Token name) (name, d),
    for (final VariableDeclaration d in nodes<VariableDeclaration>())
      if (d.parent?.parent is FieldDeclaration ||
          d.parent?.parent is TopLevelVariableDeclaration)
        (d.name, d),
  ];

  /// 源码里直接开库（[_dynamicLibrary]）。按文件缓存：每个库认绑定文件都要问一遍，变异重扫复用
  /// 没改的文件。
  late final bool opensLibrary = _dynamicLibrary.hasMatch(code);

  /// 声明 [u] 范围里的全部标识符记号（[tokensIn]，含串插值里的名字）：[_Entries.mayRefUnit] 的
  /// 粗筛。按声明缓存，各库的闭包与变异重扫共用。
  Set<String> identifiersOf(_Unit u) => _unitIdentifiers[u] ??= <String>{
    for (final Token t in tokensIn(u.start, u.end))
      if (t.isKeywordOrIdentifier) t.lexeme,
  };
  final Map<_Unit, Set<String>> _unitIdentifiers = <_Unit, Set<String>>{};

  /// 出现过的全部标识符（粗筛用：没出现某个名字的文件不必拿它的正则去扫）。
  late final Set<String> identifiers = <String>{
    for (final RegExpMatch m in _identifier.allMatches(code)) m[0]!,
  };

  /// [name] 在 [offset] 处的那次出现被包住它的局部声明遮蔽（[_declaresLocal]），指的是那个局部、
  /// 不是同名的顶层 / 成员声明。按下标缓存（同一个下标上的名字不变）。
  bool shadowedByLocal(int offset, String name) =>
      _localShadow.putIfAbsent(offset, () {
        for (AstNode? n = _innermostAt(ast, offset); n != null; n = n.parent) {
          if (_declaresLocal(n, name)) return true;
        }
        return false;
      });
  final Map<int, bool> _localShadow = <int, bool>{};

  /// 类 / mixin / enum [container] 自己声明的成员名（字段、方法、getter / setter、构造）。
  Set<String> memberNamesOf(String container) => _memberNames.putIfAbsent(
    container,
    () => <String>{
      for (final _Unit u in units)
        if (u.container == container) u.name,
    },
  );
  final Map<String, Set<String>> _memberNames = <String, Set<String>>{};

  _Container? containerOf(int offset) {
    for (final _Container c in containers) {
      if (offset >= c.start && offset < c.end) return c;
    }
    return null;
  }

  String? containerAt(int offset) => containerOf(offset)?.name;

  void _collect(String text, int base, String? container) {
    for (final (int start, int end) in _declarationChunks(text)) {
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
Iterable<(int, int)> _declarationChunks(String text) sync* {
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
  r'\bDynamicLibrary\s*\.\s*(?:open|process)\s*\('
  r'|\bNativeLibraryLoader\s*\.\s*(?:load|instance|tryLoad)\s*\(',
);
final RegExp _dynamicLibraryToken = RegExp(
  r'\b(?:DynamicLibrary|LoadedNativeLibrary|NativeLibraryLoader)\b',
);

/// 唯一加载器抛的加载异常（packages/fushi_ffi_view，所有第一方库共用一个类型）：经加载器开库的
/// 绑定文件不再自己声明加载异常，这个类型算进每个有绑定文件的库。
const Set<String> _sharedLoadErrors = <String>{'NativeLibraryUnavailableError'};

/// 绑定文件经唯一加载器开库（见 [_sharedLoadErrors]）。
final RegExp _viaSharedLoader = RegExp(r'\bNativeLibraryLoader\s*\.');

/// 抛 `ArgumentError` 的开库 / 查符号调用：`DynamicLibrary.open/process(…)`、`.lookup<…>(…)` /
/// `.lookupFunction<…>(…)`（`NativeFn(sym, (s) => lib.lookupFunction<…>(s))` 在构造时就查）。
bool _throwsArgumentError(MethodInvocation m) => switch (m) {
  MethodInvocation(methodName: SimpleIdentifier(name: 'open' || 'process'))
      when _isName(receiverOf(m), 'DynamicLibrary') =>
    true,
  MethodInvocation(
    operator: Token(),
    typeArguments: TypeArgumentList(),
    methodName: SimpleIdentifier(name: 'lookup' || 'lookupFunction'),
  ) =>
    true,
  _ => false,
};

/// 规则 4 的「`on ArgumentError` 罩得住某个库的加载失败吗」按库判（复审 PR #4679）。
///
/// `DynamicLibrary.open` 与 `lookup` / `lookupFunction` 缺符号抛的都是 `ArgumentError`。库自己裸开库、
/// 或查符号的失败没在绑定层换掉时，它会原样冒到入口之外，`on ArgumentError` 就是兜住加载失败的
/// 宽类型。经唯一加载器（`NativeLibraryLoader`）开库、每个查符号的地方都把 `ArgumentError` 换成了
/// 加载异常的库则不然：调用方的 `on ArgumentError` 接不到它的加载失败，把它算宽类型是误报，只会
/// 逼业务代码写一条「点名加载异常并转抛」的死子句去迁就。
///
/// 库的 scope（Dart 包 `lib/` + 绑定文件）里每一个 [_throwsArgumentError] 调用都得落在下面之一，
/// 库的 `ArgumentError` 才算不冒出来（[escapes] 返回 false）。全部按语法树认（`TryStatement` /
/// `CatchClause` / `ThrowExpression` / `RethrowExpression` / 构造与调用节点），不拿正则扫源码原文：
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
      for (final NamedArgument arg in file.nodes<NamedArgument>()) {
        final Expression value = arg.argumentExpression;
        if (arg.name.lexeme != 'check' || value is! SimpleIdentifier) {
          continue;
        }
        checks.add(value.name);
        for (final _Unit u in file.units) {
          if (u.container != null || u.name != value.name) continue;
          for (final Expression e in file.invocationsIn(u.start, u.end)) {
            if (_constructedType(e) case final String type) {
              validated.add(type);
            }
          }
        }
      }
    }
    final Map<String, bool> classFolded = <String, bool>{};
    // 最近一次判为「冒出来」的构造点（`文件:行`），拼进 [lastEscape]。
    String? escapedVia;
    late bool Function(String name, Set<String> visiting) folded;
    bool siteFolded(_Parsed file, AstNode site, Set<String> visiting) {
      if (_insideConverting(file, site, loadTypes)) return true;
      final _Unit? u = file.unitAt(site.offset);
      if (u != null && u.container == null && checks.contains(u.name)) {
        return true;
      }
      final String? owner = u?.container;
      if (u == null || owner == null) return false;
      final AstNode? decl = file.declarationOf(u);
      final bool constructor = decl is ConstructorDeclaration;
      final bool eagerField = switch (decl) {
        VariableDeclaration(parent: final VariableDeclarationList list) =>
          switch (list.parent) {
            final FieldDeclaration field => !field.isStatic && !list.isLate,
            _ => false,
          },
        _ => false,
      };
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
      final Set<String> named = <String>{};
      bool unnamed = false;
      for (final String f in scope) {
        for (final ConstructorDeclaration d
            in parsed[f]!.nodes<ConstructorDeclaration>()) {
          if (d.typeName?.name != name) continue;
          final Token? n = d.name;
          if (n == null) {
            unnamed = true;
          } else {
            named.add(n.lexeme);
          }
        }
      }
      // 没写构造函数的类有隐式的无名构造。
      if (named.isEmpty) unnamed = true;
      bool constructs(Expression e) => switch (e) {
        InstanceCreationExpression() =>
          constructedNameOf(e).type == name &&
              switch (constructedNameOf(e).constructor) {
                null => unnamed,
                final String n => named.contains(n),
              },
        MethodInvocation(:final SimpleIdentifier methodName)
            when _isName(chainReceiverOf(e), name) =>
          named.contains(methodName.name),
        MethodInvocation(:final SimpleIdentifier methodName) =>
          methodName.name == name && unnamed,
        _ => false,
      };
      bool ok = true;
      bool any = false;
      for (final String f in scope) {
        final _Parsed file = parsed[f]!;
        for (final Expression e in file.invocationsIn(0, file.code.length)) {
          if (!constructs(e)) continue;
          any = true;
          if (!siteFolded(file, e, visiting)) {
            escapedVia ??= '$f:${_lineOf(file.code, e.offset)}';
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
      for (final MethodInvocation m in file.nodes<MethodInvocation>()) {
        if (!_throwsArgumentError(m)) continue;
        escapedVia = null;
        if (siteFolded(file, m, <String>{})) continue;
        lastEscape =
            '$f:${_lineOf(file.code, m.offset)}'
            '${escapedVia == null ? '' : '（构造于 $escapedVia）'}';
        return true;
      }
    }
    return false;
  }

  /// [site] 处抛出的 `ArgumentError` 会被换成加载异常再抛。
  ///
  /// 照 Dart 的语义走：沿语法树从里往外，逐个看把 [site] 包在 `try` 体里的 `TryStatement`（闭包
  /// 不隔断：`NativeFn(sym, (s) => lib.lookupFunction(s))` 在构造时就查）；每个 `try` 只有**按出现
  /// 顺序第一个**接得住 `ArgumentError` 的处理块（[_catchesArgumentError]）真的会接到它，后面的
  /// 处理块到不了，不参与判断。这一块把失败换成加载异常（[_converts]）才算换掉；它只是原样转抛
  /// （`rethrow;` / `throw e;`）就交给外一层 `try` 接着判；它吞掉、返回兜底值或抛别的，都算没换掉。
  /// 一层都接不住也算没换掉。
  bool _insideConverting(_Parsed file, AstNode site, Set<String> loadTypes) {
    AstNode child = site;
    for (AstNode? n = site.parent; n != null; child = n, n = n.parent) {
      if (n is! TryStatement || !identical(child, n.body)) continue;
      _Handler? first;
      for (final CatchClause c in n.catchClauses) {
        final _Handler h = _Handler(c, n);
        if (_catchesArgumentError(h)) {
          first = h;
          break;
        }
      }
      if (first == null) continue;
      if (_converts(file, first, loadTypes)) return true;
      if (_passesThrough(first)) continue;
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
      }.contains(h.type);

  /// 处理块只是把接到的失败原样转抛（只有一句 `rethrow;`，或 `throw e;` 抛回同一个异常变量）。
  static bool _passesThrough(_Handler h) {
    final List<Statement> body = h.node.body.statements;
    if (body.length != 1) return false;
    return switch (body.single) {
      ExpressionStatement(expression: RethrowExpression()) => true,
      ExpressionStatement(
        expression: ThrowExpression(
          expression: SimpleIdentifier(:final String name),
        ),
      ) =>
        name == h.variable,
      _ => false,
    };
  }

  bool _converts(_Parsed file, _Handler h, Set<String> loadTypes) {
    if (!_catchesArgumentError(h)) return false;
    final int from = h.bodyStart;
    final int to = h.bodyEnd;
    if (file.nodesIn<RethrowExpression>(from, to).isNotEmpty ||
        file
            .tokensIn(from, to)
            .any((Token t) => t.lexeme == 'throwWithStackTrace')) {
      return false;
    }
    final List<ThrowExpression> throws = file
        .nodesIn<ThrowExpression>(from, to)
        .toList();
    if (throws.isEmpty) return false;
    for (final ThrowExpression t in throws) {
      final Expression value = t.expression;
      final bool builds = switch (_constructedType(value)) {
        final String type => loadTypes.contains(type),
        null => false,
      };
      final bool viaFactory =
          value is MethodInvocation &&
          _loadFactories.contains(value.methodName.name);
      if (!builds && !viaFactory) return false;
    }
    return _FlowScope(
      file,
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

/// [file] 所属库的主文件：`part of 'x.dart';`（语法树的 `PartOfDirective`）指向它，否则就是它自己。
String _libraryOf(_Parsed file) {
  for (final Directive d in file.ast.directives) {
    if (d is! PartOfDirective) continue;
    final String? uri = d.uri?.stringValue;
    return uri == null ? file.file : _resolveDartUri(file.file, uri);
  }
  return file.file;
}

/// 「开库 / 绑符号」的成员：调 `DynamicLibrary.open/process`，或向库要符号。
final RegExp _loadsOrBinds = RegExp(
  r'\bDynamicLibrary\s*\.\s*(?:open|process)\s*\('
  r'|\bNativeLibraryLoader\s*\.\s*(?:load|instance|tryLoad)\s*\('
  r'|\.\s*lookup(?:Function)?\s*<'
  r'|\bprovidesSymbol\s*\(',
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

/// [s] 以大写字母开头（类型名的写法）。
/// [e] 是名为 [name] 的简单名字。
bool _isName(Expression? e, String name) =>
    e is SimpleIdentifier && e.name == name;

bool _upper(String s) =>
    s.isNotEmpty &&
    s.codeUnitAt(0) >= 0x41 /* A */ &&
    s.codeUnitAt(0) <= 0x5A /* Z */;

/// 去掉外层括号与后缀 `!`。
Expression _unwrap(Expression e) {
  Expression x = e;
  while (true) {
    switch (x) {
      case ParenthesizedExpression(:final Expression expression):
        x = expression;
      case PostfixExpression(
        :final Expression operand,
        operator: Token(lexeme: '!'),
      ):
        x = operand;
      default:
        return x;
    }
  }
}

/// 一次就地构造（未解析的语法树里构造与调用同形）：`[const|new] T(…)`、`T<…>(…)`、
/// `T.named(…)`（`T` 大写开头）——返回 `T`；不是构造返回 null。
String? _constructedType(Expression e) => switch (e) {
  InstanceCreationExpression() => constructedNameOf(e).type,
  final MethodInvocation m when isBareCall(m) && _upper(m.methodName.name) =>
    m.methodName.name,
  // 级联段（`T..f()`）不是构造：按同一选择子链取 `T.named(…)` 的 `T`。
  MethodInvocation() => switch (chainReceiverOf(e)) {
    SimpleIdentifier(:final String name) when _upper(name) => name,
    _ => null,
  },
  _ => null,
};

/// `throw` 的值以哪个类型名打头（`throw X(…)`、`throw X.named(…)`、`throw const X()`、
/// `throw X.field`）：沿接收者链找最左边那个大写开头的名字；不是这种写法返回 null。
String? _thrownTypeName(Expression e) => switch (e) {
  InstanceCreationExpression() => constructedNameOf(e).type,
  final MethodInvocation m when isBareCall(m) =>
    _upper(m.methodName.name) ? m.methodName.name : null,
  // 级联的值就是级联目标（`throw X()..f()` 抛的是 `X`）。
  MethodInvocation() ||
  PropertyAccess() ||
  CascadeExpression() => switch (receiverOf(e)) {
    final Expression r => _thrownTypeName(r),
    null => null,
  },
  PrefixedIdentifier(:final SimpleIdentifier prefix) =>
    _upper(prefix.name) ? prefix.name : null,
  SimpleIdentifier(:final String name)
      when e.parent is MethodInvocation ||
          e.parent is PropertyAccess ||
          e.parent is PrefixedIdentifier =>
    _upper(name) ? name : null,
  _ => null,
};

/// 只由名字、`this`、`.` / `?.` 与后缀 `!` 组成的接收者链（`port`、`this._port`、`a!.b`）。
bool _isNameChain(Expression e) => switch (e) {
  SimpleIdentifier() || ThisExpression() || PrefixedIdentifier() => true,
  PropertyAccess() => switch (chainReceiverOf(e)) {
    final Expression t => _isNameChain(t),
    null => false,
  },
  PostfixExpression(:final Expression operand, operator: Token(lexeme: '!')) =>
    _isNameChain(operand),
  _ => false,
};

/// 调用 [call]（接收者为空或是名字链）的调用链原文，去掉空白与 `!`（`port.send`、`this._die`、
/// `a?.b.send`）。接收者是别的表达式时为 null。
String? _chainOf(String code, MethodInvocation call) {
  final Expression? target = chainReceiverOf(call);
  if (call.isCascaded || (target != null && !_isNameChain(target))) {
    return null;
  }
  return code
      .substring(call.offset, call.methodName.end)
      .replaceAll(RegExp(r'[\s!]'), '');
}

/// 判断去向时的口径：正在处理的是一个加载异常，它在变量 [variable] 里。表达式一律按语法树判
/// （`ThrowExpression` 的值、条件、实参都是节点），不拿正则扫源码原文。
final class _LoadPath {
  _LoadPath({
    required this.variable,
    required this.loadTypes,
    required this.wideTypes,
    this.kinds,
  });

  /// 异常变量名（`catch (e)` 的 `e`、`if (e is X)` 的 `e`）；不知道 = null，所有条件都按
  /// 「两边都可能」算，也认不出「交出去的是它」。
  final String? variable;

  /// 加载异常类型。
  final Set<String> loadTypes;

  /// 加载异常可能属于、也可能不属于的宽类型（`Object` / `Error` / `ArgumentError` / 父类型 / `Exception`）。
  final Set<String> wideTypes;

  /// 异常类型归 `Exception` 还是 `Error`（[_ThrowableKinds]）；null = 认不出任何类型。
  final _ThrowableKinds? kinds;

  /// `throw <值>` 抛出的东西是不是这次的加载失败（[carriers] 是装着它的别的变量，换行分隔）：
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
  bool throws(Expression value, String carriers) {
    final Expression c = _unwrap(value);
    if (_constructedType(c) case final String type) {
      if (loadTypes.contains(type)) return true;
      return kinds?.of(type) == _Throwable.error;
    }
    // 整个值就是一次函数 / 方法调用（`throw lib.missingSymbols('hash', e)`）：按被调函数写明的
    // 返回类型判（全部扫描源码里同名声明的返回类型唯一时才认）。
    final _ThrowableKinds? known = kinds;
    if (c is MethodInvocation && known != null) {
      final Set<String> types = known.returnTypesOf(c.methodName.name);
      return types.isNotEmpty &&
          types.every(
            (String type) =>
                loadTypes.contains(type) || known.of(type) == _Throwable.error,
          );
    }
    if (c is! SimpleIdentifier) return false;
    return c.name == variable ||
        carriers.split('\n').any((String n) => n.isNotEmpty && n == c.name);
  }

  /// [values]（一组表达式节点）带不带着这次的加载异常：把异常变量或 [carriers] 里装着它的变量当
  /// **值**用了（原样、包进信封、`e.toString()`、串插值 `'\$e'`），或就地构造了一个加载异常类型。
  /// 只有一句固定的话（`log.send('load failed')`）不算；名字只出现在命名实参的标签上
  /// （`send(error: 'x')`）不算；表达式里又声明了同名变量（闭包形参 `xs.map((e) => e + 1)`、
  /// 集合 `for (final e in xs)`）时，那个名字指的不是这次的异常，不算。
  bool carries(_Parsed file, List<Expression> values, String carriers) {
    for (final Expression v in values) {
      for (final Token t in file.tokensIn(v.offset, v.end)) {
        final String? next = t.next?.lexeme;
        if (loadTypes.contains(t.lexeme) && (next == '(' || next == '.')) {
          return true;
        }
      }
    }
    for (final String name in <String>[
      ?variable,
      ...carriers.split('\n').where((String name) => name.isNotEmpty),
    ]) {
      if (_usesAsValue(values, name)) return true;
    }
    return false;
  }

  /// [values] 里把名字 [name] 当值读了：不是别人的成员（`a.e`）、不是命名实参 / 记录字段的标签；
  /// [values] 里又声明了同名的变量（闭包形参、局部变量、`for (… in` 的循环变量、模式变量）时，
  /// 那个名字指的不是外面那个，整段不算。
  static bool _usesAsValue(List<Expression> values, String name) {
    bool used = false;
    for (final Expression v in values) {
      for (final AstNode n in _nodesOf<AstNode>(v)) {
        final Token? declared = switch (n) {
          FormalParameter(:final Token? name) => name,
          VariableDeclaration(:final Token name) => name,
          DeclaredIdentifier(:final Token name) => name,
          DeclaredVariablePattern(:final Token name) => name,
          _ => null,
        };
        if (declared != null) {
          if (declared.lexeme == name) return false;
          continue;
        }
        if (n is SimpleIdentifier && n.name == name && _readsAsValue(n)) {
          used = true;
        }
      }
    }
    return used;
  }

  /// [n] 是对一个名字的读取：不是 `x.n` 的成员、不是 `n:` 标签。
  static bool _readsAsValue(SimpleIdentifier n) => switch (n.parent) {
    Label() => false,
    PrefixedIdentifier(:final SimpleIdentifier identifier) => !identical(
      identifier,
      n,
    ),
    PropertyAccess(:final SimpleIdentifier propertyName) => !identical(
      propertyName,
      n,
    ),
    final MethodInvocation m => !identical(m.methodName, n) || isBareCall(m),
    _ => true,
  };

  /// [condition] 为真时加载异常走不走 then 分支：true = 只走 then，false = 只走 else，null = 都可能。
  ///
  /// 算的是条件在「异常变量里是一个加载异常」时的真值，三值逻辑：对异常变量的类型测试
  /// （`e is X` / `e is! X` / `e.runtimeType == X`，两个方向）判得出真假，别的子式一律未知；外层
  /// 括号、`!( … )`、`… == true|false`、`… != true|false`、`&&`、`||` 照真值表往上算（都按语法树
  /// 的节点认）。所以 `e is X == false` 与 `e is! X` 同值，`e is X && strict` 未知（两边都得走），
  /// `strict || e is X` 为真。
  bool? thenTaken(Expression condition) =>
      variable == null ? null : _truth(condition);

  bool? _truth(Expression condition) {
    final Expression c = condition is ParenthesizedExpression
        ? _unwrapParens(condition)
        : condition;
    switch (c) {
      case BinaryExpression(
        :final Expression leftOperand,
        :final Token operator,
        :final Expression rightOperand,
      ):
        switch (operator.lexeme) {
          case '||':
            final List<bool?> values = <bool?>[
              _truth(leftOperand),
              _truth(rightOperand),
            ];
            if (values.contains(true)) return true;
            return values.contains(null) ? null : false;
          case '&&':
            final List<bool?> values = <bool?>[
              _truth(leftOperand),
              _truth(rightOperand),
            ];
            if (values.contains(false)) return false;
            return values.contains(null) ? null : true;
          case '==' || '!=':
            final bool equals = operator.lexeme == '==';
            // `… == true|false` / `true|false != …`。
            for (final (Expression literal, Expression other)
                in <(Expression, Expression)>[
                  (rightOperand, leftOperand),
                  (leftOperand, rightOperand),
                ]) {
              if (literal is! BooleanLiteral) continue;
              final bool? inner = _truth(other);
              if (inner == null) return null;
              return equals == literal.value ? inner : !inner;
            }
            // `e.runtimeType == X` / `X != e.runtimeType`。
            for (final (Expression probe, Expression type)
                in <(Expression, Expression)>[
                  (leftOperand, rightOperand),
                  (rightOperand, leftOperand),
                ]) {
              final String? tested = _typeConstant(type);
              if (tested == null || !_runtimeTypeOfVariable(probe)) continue;
              return _tested(tested, negated: !equals);
            }
            return null;
        }
        return null;
      case PrefixExpression(
        operator: Token(lexeme: '!'),
        :final Expression operand,
      ):
        if (operand is! ParenthesizedExpression) return null;
        final bool? inner = _truth(operand);
        return inner == null ? null : !inner;
      case IsExpression(
        :final Expression expression,
        :final Token? notOperator,
        :final TypeAnnotation type,
      ):
        if (expression is! SimpleIdentifier ||
            expression.name != variable ||
            type is! NamedType) {
          return null;
        }
        return _tested(type.name.lexeme, negated: notOperator != null);
    }
    return null;
  }

  static Expression _unwrapParens(Expression e) {
    Expression x = e;
    while (x is ParenthesizedExpression) {
      x = x.expression;
    }
    return x;
  }

  /// 类型常量 `X` / `p.X` 的类型名。
  static String? _typeConstant(Expression e) => switch (e) {
    SimpleIdentifier(:final String name) when _upper(name) => name,
    PrefixedIdentifier(:final SimpleIdentifier identifier)
        when _upper(identifier.name) =>
      identifier.name,
    _ => null,
  };

  /// [e] 是 `<异常变量>.runtimeType`。
  bool _runtimeTypeOfVariable(Expression e) => switch (e) {
    PrefixedIdentifier(
      :final SimpleIdentifier prefix,
      identifier: SimpleIdentifier(name: 'runtimeType'),
    ) =>
      prefix.name == variable,
    _ => false,
  };

  /// 测的是类型 [type]（[negated]：测「不是」）时的真值。
  bool? _tested(String type, {required bool negated}) {
    if (wideTypes.contains(type)) return null;
    // 测的是加载异常 → 测试为真；测的是不相干的类型 → 为假。
    return loadTypes.contains(type) != negated;
  }
}

/// 在一个文件上沿「加载异常这条路径」走控制流（语法树：`Block` / `IfStatement` / 循环 /
/// `SwitchStatement` / `TryStatement` / `ThrowExpression` / `RethrowExpression` / `ReturnStatement` …）。
///
/// 处理块走到底之后沿父节点接着走：`try` 后面的语句、跳出循环 / `switch`、直到函数体结束
/// （[_after]）。只认「一定」：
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
  _FlowScope(this.file, this.path, this.channels);

  final _Parsed file;
  final _LoadPath path;

  /// 这个文件里的通道（含转发函数）。
  final _Channels channels;

  /// 处理块 [h]（连同 `try` 之后的代码）是否一定把加载异常传出去。
  bool handlerPasses(_Handler h) => _settle(
    _statements(h.node.body.statements, _start),
    h.node.body,
    (_Flow how, _State sent) => _afterTry(h.tryNode, how, sent),
  );

  /// 表达式形态的处理函数 [h] 是否一定把加载异常传出去：抛出，或转交到错误通道后不带值地结束。
  /// 走到底、带值返回（`=> <String>[text]`、`return null;`）都是把失败换成了完成值。处理函数
  /// 不是闭包时只认「它就是一条错误通道」（`completer.completeError`、`port.send`、
  /// `FlutterError.reportError`）；别的 tear-off 看不见体，当作没传出去。
  bool expressionHandlerPasses(_ExpressionHandler h) {
    if (h.ignores) return false;
    final FunctionExpression? closure = h.closure;
    if (closure == null) {
      final String? tearOff = h.tearOff(file.code)?.replaceAll('!', '');
      if (tearOff == null || tearOff.contains('?')) return false;
      // 处理函数的第一个实参就是这次的异常：通道本身，或转发第一个形参的转发函数。
      final _ChannelHit? hit = channels.hit(tearOff);
      return hit != null &&
          (hit.via == null || hit.via!.positional.contains(0));
    }
    for (final (_Flow flow, _State sent) in _body(closure.body, _start)) {
      final bool ok = switch (flow) {
        _Flow.passes => true,
        _Flow.falls => sent.channels != null,
        _ => false,
      };
      if (!ok) return false;
    }
    return true;
  }

  /// 从语句 [s] 起（连同它后面的代码）是否一定把加载异常传出去。
  bool passesFrom(Statement s) => _settle(
    _statement(s, _start),
    s,
    (_Flow how, _State sent) => _after(s, how, sent),
  );

  /// 函数体 [body] 的去向。
  Set<_Out> _body(FunctionBody body, _State sent) => switch (body) {
    BlockFunctionBody(:final Block block) => _statements(
      block.statements,
      sent,
    ),
    ExpressionFunctionBody(:final Expression expression) => _expression(
      expression,
      sent,
    ),
    _ => <_Out>{(_Flow.falls, sent)},
  };

  /// [outs] 是位于 [at] 里的一段代码的全部去向：每一条都传出去才算。还没定的（走完了 /
  /// `break` / `continue`）交给 [next] 接着走。
  bool _settle(
    Set<_Out> outs,
    AstNode at,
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

  /// 从 [at] 里抛出（或转交后返回）时，能不能原样离开函数：途中每个 `try` 的 `finally` 都会执行，
  /// 它自己带着值返回 / 跳走了，这次抛出就被它盖掉了（`try { … } catch (e) { rethrow; }
  /// finally { return null; }`）。
  bool _leavesFunction(AstNode at) {
    AstNode child = at;
    for (AstNode? n = at.parent; n != null; child = n, n = n.parent) {
      if (n is FunctionBody) return true;
      if (n is! TryStatement || identical(child, n.finallyBlock)) continue;
      final Block? last = n.finallyBlock;
      if (last == null) continue;
      if (_statements(
        last.statements,
        _start,
      ).any((_Out out) => out.$1 != _Flow.falls && out.$1 != _Flow.passes)) {
        return false;
      }
    }
    return true;
  }

  /// 一串语句的去向（进来时已转交给 [sent]）。
  Set<_Out> _statements(Iterable<Statement> list, _State sent) {
    final Set<_Out> done = <_Out>{};
    Set<_State> live = <_State>{sent};
    for (final Statement s in list) {
      if (live.isEmpty) break;
      final Set<_State> next = <_State>{};
      for (final _State state in live) {
        for (final _Out out in _statement(s, state)) {
          if (out.$1 == _Flow.falls) {
            next.add(out.$2);
          } else {
            done.add(out);
          }
        }
      }
      live = next;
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

  /// 语句 [s] 的去向。
  Set<_Out> _statement(Statement s, _State sent) {
    switch (s) {
      case Block(:final NodeList<Statement> statements):
        return _statements(statements, sent);
      case IfStatement(
        :final Expression expression,
        :final CaseClause? caseClause,
        :final Statement thenStatement,
        :final Statement? elseStatement,
      ):
        final Set<_Out> thenOuts = _statement(thenStatement, sent);
        final Set<_Out> elseOuts = elseStatement == null
            ? <_Out>{(_Flow.falls, sent)}
            : _statement(elseStatement, sent);
        return switch (caseClause == null ? path.thenTaken(expression) : null) {
          true => thenOuts,
          false => elseOuts,
          null => <_Out>{...thenOuts, ...elseOuts},
        };
      case DoStatement(:final Statement body) ||
          WhileStatement(:final Statement body) ||
          ForStatement(:final Statement body):
        return _maybe(_statement(body, sent), sent);
      case SwitchStatement(:final NodeList<SwitchMember> members):
        return _maybe(<_Out>{
          for (final SwitchMember m in members)
            ..._statements(m.statements, sent),
        }, sent);
      case TryStatement(
        :final Block body,
        :final NodeList<CatchClause> catchClauses,
        :final Block? finallyBlock,
      ):
        final Set<_Out> outs = <_Out>{
          ..._statements(body.statements, sent),
          for (final CatchClause c in catchClauses)
            ..._statements(c.body.statements, sent),
        };
        if (finallyBlock != null) {
          final Set<_Out> last = _statements(finallyBlock.statements, sent);
          final Set<_Out> leaves = <_Out>{
            for (final _Out out in last)
              if (out.$1 != _Flow.falls) out,
          };
          if (leaves.length == last.length) return leaves;
          outs.addAll(leaves);
        }
        return outs;
      case LabeledStatement(:final Statement statement):
        return _statement(statement, sent);
      case ExpressionStatement(:final Expression expression):
        return _expression(expression, sent);
      case ReturnStatement(:final Expression? expression):
        final String value = expression == null
            ? ''
            : file.code
                  .substring(expression.offset, expression.end)
                  .replaceAll(RegExp(r'\s+|[?!](?=\.)'), '');
        // 转交之后不带值结束，或返回的就是那条通道本身（`return completer.future;` /
        // `return completer;`），才算传出去了；从通道算出来的别的值（`done.isCompleted ? null : 1`）
        // 不算。交给状态事件通道（`~` 开头）之后可以 `return null;`：命令的返回值不是这个子系统的
        // 失败通道，null 只说「这次没有结果」，原因在状态事件里（别的值照样是降级）。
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
        return <_Out>{(passes ? _Flow.passes : _Flow.swallows, sent)};
      case BreakStatement():
        return <_Out>{(_Flow.breaks, sent)};
      case ContinueStatement():
        return <_Out>{(_Flow.continues, sent)};
      case VariableDeclarationStatement(
        variables: VariableDeclarationList(
          :final NodeList<VariableDeclaration> variables,
        ),
      ):
        _State state = sent;
        for (final VariableDeclaration v in variables) {
          if (v.initializer case final Expression value) {
            state = _assign(v.name.lexeme, value, state);
          }
        }
        return <_Out>{(_Flow.falls, state)};
    }
    return <_Out>{(_Flow.falls, sent)};
  }

  /// 一条表达式语句（或 `=>` 体）[e] 的去向：抛出、转交、赋值，或走完。
  Set<_Out> _expression(Expression e, _State sent) {
    switch (e) {
      case RethrowExpression():
        return <_Out>{(_Flow.passes, sent)};
      case ThrowExpression(:final Expression expression):
        return <_Out>{
          (
            path.throws(expression, sent.carriers)
                ? _Flow.passes
                : _Flow.swallows,
            sent,
          ),
        };
      // `Error.throwWithStackTrace(<值>, …)` 看第一个实参。
      case MethodInvocation(
            methodName: SimpleIdentifier(name: 'throwWithStackTrace'),
            :final ArgumentList argumentList,
          )
          when _isName(receiverOf(e), 'Error') &&
              argumentList.arguments.isNotEmpty:
        return <_Out>{
          (
            path.throws(
                  argumentList.arguments.first.argumentExpression,
                  sent.carriers,
                )
                ? _Flow.passes
                : _Flow.swallows,
            sent,
          ),
        };
      // 赋值：右边带着加载异常，左边那个名字从此也装着它（先包成信封存进变量、出了 `try` 再统一
      // `send`）；右边不带，左边就不再装着它。
      case AssignmentExpression(
        leftHandSide: SimpleIdentifier(:final String name),
        operator: Token(lexeme: '='),
        :final Expression rightHandSide,
      ):
        return <_Out>{(_Flow.falls, _assign(name, rightHandSide, sent))};
    }
    final MethodInvocation? call = _leadingCall(e);
    final String? chain = call == null ? null : _chainOf(file.code, call);
    // `port?.send(e)`：接收者为 null 时什么都没发，与 `if (port != null) port.send(e);` 同值，
    // 不是「一定转交」。
    if (call != null && chain != null && !chain.contains('?')) {
      final _ChannelHit? hit = channels.hit(chain);
      if (hit != null &&
          hit.carriedBy(
            call.argumentList,
            (List<Expression> values) =>
                path.carries(file, values, sent.carriers),
          )) {
        final List<String> all = <String>{
          ...?sent.channels?.split('\n'),
          hit.channel,
        }.toList()..sort();
        return <_Out>{
          (_Flow.falls, (channels: all.join('\n'), carriers: sent.carriers)),
        };
      }
    }
    return <_Out>{(_Flow.falls, sent)};
  }

  /// 名字 [name] 被赋成 [value] 之后的状态。
  _State _assign(String name, Expression value, _State sent) {
    final Set<String> carriers = <String>{
      ...sent.carriers.split('\n').where((String n) => n.isNotEmpty),
    };
    final bool changed = path.carries(file, <Expression>[value], sent.carriers)
        ? carriers.add(name)
        : carriers.remove(name);
    if (!changed) return sent;
    return (
      channels: sent.channels,
      carriers: (carriers.toList()..sort()).join('\n'),
    );
  }

  /// 语句开头的那次调用：`await` 之后，沿接收者链往左第一个调用（`a.b(…).c(…)` 的 `a.b(…)`）。
  static MethodInvocation? _leadingCall(Expression e) {
    Expression x = e is AwaitExpression ? e.expression : e;
    while (true) {
      switch (x) {
        case final MethodInvocation m when !m.isCascaded:
          final Expression? target = chainReceiverOf(m);
          if (target == null || _isNameChain(target)) return m;
          x = target;
        case PropertyAccess() when chainReceiverOf(x) != null:
          x = chainReceiverOf(x)!;
        case PostfixExpression(
          :final Expression operand,
          operator: Token(lexeme: '!'),
        ):
          x = operand;
        case IndexExpression() when chainReceiverOf(x) != null:
          x = chainReceiverOf(x)!;
        default:
          return null;
      }
    }
  }

  /// 节点 [node]（一条语句 / 块）以 [how] 的方式走完了：沿父节点接着走，加载异常这条路径是否一定
  /// 传出去。
  bool _after(AstNode node, _Flow how, _State sent) {
    final AstNode? parent = node.parent;
    switch (parent) {
      case null || CompilationUnit():
        // 不在任何函数里（合成片段）：没有后文了。
        return sent.channels != null && how == _Flow.falls;
      case FunctionBody():
        // 函数正常返回了：传没传出去，就看之前有没有转交。`break` / `continue` 出不了函数。
        return how == _Flow.falls && sent.channels != null;
      case Block(:final NodeList<Statement> statements) ||
          SwitchMember(:final NodeList<Statement> statements):
        if (how != _Flow.falls) return _after(parent, how, sent);
        final int at = statements.indexOf(node as Statement);
        return _settle(
          _statements(statements.skip(at + 1), sent),
          parent,
          (_Flow next, _State state) => _after(parent, next, state),
        );
      case SwitchStatement():
        // 一个 `case` 的语句走完就出 `switch`（Dart 3 不落进下一个 `case`）；`break` 也到这里。
        return _after(
          parent,
          how == _Flow.continues ? _Flow.continues : _Flow.falls,
          sent,
        );
      case DoStatement() || WhileStatement() || ForStatement():
        // `break` / `continue` / 体走完都接着看循环之后：`continue` 当作循环结束——这一轮没传
        // 出去，后面的轮次传不传与这个处理块无关。
        return _after(parent, _Flow.falls, sent);
      case CatchClause():
        return _after(parent, how, sent);
      case TryStatement(:final Block? finallyBlock):
        if (identical(node, finallyBlock)) return _after(parent, how, sent);
        return _afterTry(parent, how, sent);
      default:
        return _after(parent, how, sent);
    }
  }

  /// 以 [how] 的方式离开了 `try` [t] 的体 / 某个子句：跳过剩下的子句，`finally` 一定执行，它自己
  /// 离开了就以它为准。
  bool _afterTry(TryStatement t, _Flow how, _State sent) {
    final Block? last = t.finallyBlock;
    if (last == null) return _after(t, how, sent);
    return _settle(
      _statements(last.statements, sent),
      last,
      (_Flow next, _State state) =>
          _after(t, next == _Flow.falls ? how : next, state),
    );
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
  _ThrowableKinds(this._supers, this._files);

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
    return _ThrowableKinds(supers, parsed.values.toList());
  }

  /// 类型名 → 它的 `extends` / `with` / `implements` 子句里提到的类型名（同名声明合在一起）。
  final Map<String, List<String>> _supers;
  final List<_Parsed> _files;
  final Map<String, _Throwable> _memo = <String, _Throwable>{};

  _Throwable of(String type) => _memo[type] ??= _resolve(type);

  /// 名为 [name] 的函数 / 方法写明的返回类型（去掉类型实参与 `?`）：全部扫描源码里同名声明的
  /// 返回类型都给出来（不同类的同名成员各算一种），调用方要求**每一种**都算传出去才认；没有声明
  /// 时为空。按名字找，不按接收者的类型分（偏严）。
  Set<String> returnTypesOf(String name) => _returns[name] ?? const <String>{};

  /// 全部扫描源码里函数 / 方法（含局部函数，不含 getter）名 → 写明的返回类型名（大写开头的
  /// `NamedType`），按语法树读。
  late final Map<String, Set<String>> _returns = () {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    void add(Token name, TypeAnnotation? type) {
      if (type is NamedType && _upper(type.name.lexeme)) {
        (out[name.lexeme] ??= <String>{}).add(type.name.lexeme);
      }
    }

    for (final _Parsed f in _files) {
      for (final FunctionDeclaration d in f.nodes<FunctionDeclaration>()) {
        if (!d.isGetter) add(d.name, d.returnType);
      }
      for (final MethodDeclaration d in f.nodes<MethodDeclaration>()) {
        if (!d.isGetter) add(d.name, d.returnType);
      }
    }
    return out;
  }();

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
  _Entries(
    this._libraryOf, {
    this.prefixes = const <String>{},
    this.library,
    this.ownTopLevel = const <String>{},
    _Executors? executors,
  }) : executors = executors ?? _Executors.seeds;

  /// 这张表是哪个库的调用方表（[_Scan.of] 的 `triggerBy`）；为 null 时是全仓按名字记的闭包表
  /// （[_Scan.reach] 等）。设了它，别的库里的声明（经 import 看得见的出口）单独记，引用时按 Dart 的
  /// 作用域规则让位给本库同名的顶层声明（见 [ownTopLevel]）。
  final String? library;

  /// [library] 自己声明的全部顶层名（函数、变量、类 / mixin / enum / extension）：本库的声明遮蔽
  /// 同名的导入，`foo(` 指的是本库那个 `foo`，不是别的库导出的出口。
  final Set<String> ownTopLevel;

  /// 别的库里、经 import 看得见的公开顶层出口（只在设了 [library] 时用）。
  final Set<String> _importedPublics = <String>{};

  /// 别的库里、经 import 看得见的公开类的静态方法 / 构造出口：类名 → 成员名。
  final Map<String, Set<String>> _importedMembers = <String, Set<String>>{};

  /// 交给哪些调用的 tear-off 按调用算（[_handedToExecutor]；只给 [refs] 的 `callsOnly` 用）。
  final _Executors executors;

  final Map<String, String> _libraryOf;

  /// 引用方所在库的导入前缀（`import '…' as eng;`）：`eng.renderPdfPage(` 里的公开顶层名照样算
  /// 引用（前面的 `.` 是前缀的，不是成员访问）。只给按库算的表用（[_Scan.of] 的 `triggerBy`）。
  final Set<String> prefixes;
  final Map<String, Set<String>> _members = <String, Set<String>>{};
  final Map<String, Set<String>> _privates = <String, Set<String>>{};

  String _library(String file) => _libraryOf[file] ?? file;
  final Set<String> _publics = <String>{};
  Set<String> get keys => <String>{
    for (final MapEntry<String, Set<String>> e in _members.entries)
      for (final String m in e.value) '${e.key}.$m',
    for (final MapEntry<String, Set<String>> e in _importedMembers.entries)
      for (final String m in e.value) '${e.key}.$m',
    for (final Set<String> names in _privates.values) ...names,
    ..._publics,
    ..._importedPublics,
  };

  /// [u] 是别的库里的声明（经 import 看得见的出口），不是本表所属库自己的。
  bool _imported(_Unit u) => library != null && _library(u.file) != library;

  /// `类名.成员` 里类名 [id] 指到的成员表：本库自己的类，加上经 import 看得见、且没被本库同名
  /// 顶层声明遮蔽的别的库的类。
  Set<String>? _membersOf(String id) {
    final Set<String>? mine = _members[id];
    final Set<String>? theirs = ownTopLevel.contains(id)
        ? null
        : _importedMembers[id];
    if (theirs == null) return mine;
    if (mine == null) return theirs;
    return <String>{...mine, ...theirs};
  }

  bool add(_Unit u) {
    if (_imported(u)) {
      return u.container != null
          ? (_importedMembers[u.container!] ??= <String>{}).add(u.name)
          : _importedPublics.add(u.name);
    }
    if (u.container != null) {
      return (_members[u.container!] ??= <String>{}).add(u.name);
    }
    if (u.name.startsWith('_')) {
      return (_privates[_library(u.file)] ??= <String>{}).add(u.name);
    }
    return _publics.add(u.name);
  }

  /// [u] 已经在表里。
  bool has(_Unit u) => _imported(u)
      ? (u.container != null
            ? _importedMembers[u.container!]?.contains(u.name) ?? false
            : _importedPublics.contains(u.name))
      : u.container != null
      ? _members[u.container!]?.contains(u.name) ?? false
      : u.name.startsWith('_')
      ? _privates[_library(u.file)]?.contains(u.name) ?? false
      : _publics.contains(u.name);

  /// [file] 里有没有可能引用到入口（粗筛：出现过某个入口的类名 / 顶层名）。
  bool mayTouch(_Parsed file) =>
      _privates.containsKey(_library(file.file)) ||
      file.containers.any((_Container c) => _members.containsKey(c.name)) ||
      _members.keys.any(file.identifiers.contains) ||
      _publics.any(file.identifiers.contains) ||
      _importedMembers.keys.any(file.identifiers.contains) ||
      _importedPublics.any(file.identifiers.contains);

  /// 声明 [u]（[file] 里的）有没有可能引用到本表的入口：[refsIn] 只在记号是某个表里的名字时才
  /// 产出引用（`类.成员` 的类名、本库私有名、公开名、所在类的成员名），这里拿声明里出现过的标识符
  /// 记号（[_Parsed.identifiersOf]）逐个查同一组表。是 [refs] 的必要条件，结论与逐记号走一样，
  /// 只是把绝大多数碰不到入口的声明在走记号之前筛掉（闭包求不动点每轮都要把全库的声明问一遍）。
  bool mayRefUnit(_Parsed file, _Unit u) {
    final Set<String>? privates = _privates[_library(file.file)];
    final Set<String>? own = u.container == null ? null : _members[u.container];
    for (final String id in file.identifiersOf(u)) {
      if (_members.containsKey(id) ||
          _importedMembers.containsKey(id) ||
          _publics.contains(id) ||
          _importedPublics.contains(id) ||
          (privates != null && privates.contains(id)) ||
          (own != null && own.contains(id))) {
        return true;
      }
    }
    return false;
  }

  /// [refs] 的声明版：[u] 整个范围里有没有引用任何入口（先过 [mayRefUnit] 粗筛）。
  bool refsUnit(_Parsed file, _Unit u, {bool callsOnly = false}) =>
      mayRefUnit(file, u) &&
      refs(file, u.start, u.end, u.container, callsOnly: callsOnly);

  /// [file] 的 `[start, end)`（位于 [container] 里）有没有引用任何入口：`类.成员`、`类(`（默认
  /// 构造）、公开的顶层名、本库（含 part 文件）私有的顶层名、类内不带限定名的成员。后三种不能是
  /// 别人的成员（前面是 `.` / `?.` / `..`）；公开顶层名与类内成员后面不能跟 `:`（那是命名实参 /
  /// 标签）。按词法记号走（注释、串字面量不是记号，不会被当成引用；串插值里的名字是）。
  ///
  /// 逐个记号查表，不拼「所有入口」的大交替正则：入口有几百个，那样的正则在每个位置都要把分支试
  /// 一遍，全仓扫一次要一分多钟。
  ///
  /// [callsOnly]：只认**调用**（名字后面紧跟 `(` / `<`）。把方法撕下来当回调交出去
  /// （`stream.listen(_onText)`）时它不在这里跑，抛出的也不经这里的处理块（同 [_Carriers] 的
  /// 转手函数判据）；普通调用方闭包（`triggerBy`）用它。例外是交给**执行器**的 tear-off
  /// （[_handedToExecutor]：`compute(f, x)`、`Isolate.run(f)`、`runIsolateJob(f, …)` 等，名单由
  /// [_Executors] 从代码派生）：执行器在这次调用里就跑它，失败原样带回调用结果，与直接调用同口径。
  bool refs(
    _Parsed file,
    int start,
    int end,
    String? container, {
    bool callsOnly = false,
  }) => firstRef(file, start, end, container, callsOnly: callsOnly) != null;

  /// 同 [refs]，返回引用到的第一个入口（`类.成员` / 顶层名）；没有返回 null。
  String? firstRef(
    _Parsed file,
    int start,
    int end,
    String? container, {
    bool callsOnly = false,
  }) {
    for (final String key in refsIn(
      file,
      start,
      end,
      container,
      callsOnly: callsOnly,
    )) {
      return key;
    }
    return null;
  }

  /// [file] 的 `[start, end)` 里按出现顺序引用到的每个入口（`类.成员` / 顶层名）；[callsOnly] 见
  /// [refs]。
  Iterable<String> refsIn(
    _Parsed file,
    int start,
    int end,
    String? container, {
    bool callsOnly = false,
  }) sync* {
    // [start] 是这次引用的第一个记号（类名 / 导入前缀 / 名字本身），[name] 是被调用的那个名字。
    bool called(Token start, Token name) =>
        !callsOnly ||
        name.next?.lexeme == '(' ||
        name.next?.lexeme == '<' ||
        _handedToExecutor(file, start, name, prefixes, executors);
    // `t.名字`：返回那个名字的记号。
    Token? memberAfter(Token t) {
      final Token? dot = t.next;
      final Token? name = dot?.next;
      return dot?.lexeme == '.' && name != null && name.isKeywordOrIdentifier
          ? name
          : null;
    }

    final Set<String>? privates = _privates[_library(file.file)];
    final Set<String>? own = container == null ? null : _members[container];
    for (final Token t in file.tokensIn(start, end)) {
      if (!t.isKeywordOrIdentifier) continue;
      final String id = t.lexeme;
      final Set<String>? members = _membersOf(id);
      if (members != null && !file.shadowedByLocal(t.offset, id)) {
        final Token? first = memberAfter(t);
        final String? member = first?.lexeme;
        if (member != null &&
            member != 'new' &&
            members.contains(member) &&
            called(t, first!)) {
          yield '$id.$member';
          continue;
        }
        // `类.单例.成员`：经类自己的静态 getter 取到实例再调
        // （`_EngineClient.instance.content(`）。
        final Token? via = first == null ? null : memberAfter(first);
        if (via != null &&
            via.lexeme != 'new' &&
            members.contains(via.lexeme) &&
            called(t, via)) {
          yield '$id.${via.lexeme}';
          continue;
        }
        if (members.contains('new') && t.next?.lexeme == '(') {
          yield '$id.new';
          continue;
        }
      }
      bool private = privates != null && privates.contains(id);
      bool public =
          _publics.contains(id) ||
          (_importedPublics.contains(id) && !ownTopLevel.contains(id));
      final bool member = own != null && id != 'new' && own.contains(id);
      if (!private && !public && !member) continue;
      final Token? before = t.previous;
      Token start = t;
      if (const <String>{'.', '?.', '..', '?..'}.contains(before?.lexeme)) {
        // `前缀.名字`：导入前缀本身不能再是别人的成员。
        final Token? owner = before?.previous;
        final bool viaPrefix =
            public &&
            before?.lexeme == '.' &&
            owner != null &&
            prefixes.contains(owner.lexeme) &&
            !const <String>{
              '.',
              '?.',
              '..',
              '?..',
            }.contains(owner.previous?.lexeme);
        if (!viaPrefix) continue;
        start = owner;
      } else {
        // 不带限定名的名字按 Dart 的词法作用域解析：局部声明（形参、局部变量 / 函数、catch /
        // 循环 / 模式变量）→ 本类的成员 → 本库顶层 → 导入。被前面的层遮蔽的同名声明不是它。
        if (file.shadowedByLocal(t.offset, id)) continue;
        if ((private || public) &&
            container != null &&
            file.memberNamesOf(container).contains(id)) {
          private = false;
          public = false;
          if (!member) continue;
        }
      }
      if (!called(start, t)) continue;
      if (private || t.next?.lexeme != ':') {
        yield private || public ? id : '$container.$id';
      }
    }
  }
}

final RegExp _identifier = RegExp(r'[A-Za-z_]\w*');

/// 语法树里包住 [offset] 的最内层节点。
AstNode _innermostAt(AstNode root, int offset) {
  AstNode node = root;
  descend:
  while (true) {
    for (final SyntacticEntity child in node.childEntities) {
      if (child is AstNode && child.offset <= offset && offset < child.end) {
        node = child;
        continue descend;
      }
    }
    return node;
  }
}

/// 节点 [n] 自己引入了名为 [name] 的局部声明，作用域包住它的子树：函数 / 方法 / 构造的形参，块里
/// 的局部变量与局部函数，`for` 的循环变量，`catch` 的异常 / 栈变量，`if (… case …)` / `switch`
/// 分支的模式变量。
bool _declaresLocal(AstNode n, String name) {
  bool params(FormalParameterList? list) =>
      list != null &&
      list.parameters.any((FormalParameter p) => p.name?.lexeme == name);
  bool declaredIn(AstNode? scope) =>
      scope != null &&
      _nodesOf<DeclaredVariablePattern>(
        scope,
      ).any((DeclaredVariablePattern d) => d.name.lexeme == name);
  bool variables(VariableDeclarationList list) =>
      list.variables.any((VariableDeclaration v) => v.name.lexeme == name);
  bool loop(ForLoopParts parts) => switch (parts) {
    ForEachPartsWithDeclaration(:final DeclaredIdentifier loopVariable) =>
      loopVariable.name.lexeme == name,
    ForPartsWithDeclarations(variables: final VariableDeclarationList list) =>
      variables(list),
    ForEachPartsWithPattern(:final DartPattern pattern) => declaredIn(pattern),
    ForPartsWithPattern(variables: final PatternVariableDeclaration d) =>
      declaredIn(d.pattern),
    _ => false,
  };
  return switch (n) {
    FunctionExpression(:final FormalParameterList? parameters) => params(
      parameters,
    ),
    MethodDeclaration(:final FormalParameterList? parameters) => params(
      parameters,
    ),
    ConstructorDeclaration(:final FormalParameterList parameters) => params(
      parameters,
    ),
    Block(:final NodeList<Statement> statements) => statements.any(
      (Statement s) => switch (s) {
        VariableDeclarationStatement(
          variables: final VariableDeclarationList list,
        ) =>
          variables(list),
        FunctionDeclarationStatement(
          :final FunctionDeclaration functionDeclaration,
        ) =>
          functionDeclaration.name.lexeme == name,
        PatternVariableDeclarationStatement(
          :final PatternVariableDeclaration declaration,
        ) =>
          declaredIn(declaration.pattern),
        _ => false,
      },
    ),
    ForStatement(:final ForLoopParts forLoopParts) => loop(forLoopParts),
    ForElement(:final ForLoopParts forLoopParts) => loop(forLoopParts),
    CatchClause(
      :final CatchClauseParameter? exceptionParameter,
      :final CatchClauseParameter? stackTraceParameter,
    ) =>
      exceptionParameter?.name.lexeme == name ||
          stackTraceParameter?.name.lexeme == name,
    IfStatement(:final CaseClause? caseClause) => declaredIn(caseClause),
    IfElement(:final CaseClause? caseClause) => declaredIn(caseClause),
    SwitchPatternCase(:final GuardedPattern guardedPattern) => declaredIn(
      guardedPattern,
    ),
    SwitchExpressionCase(:final GuardedPattern guardedPattern) => declaredIn(
      guardedPattern,
    ),
    _ => false,
  };
}

/// `[start, name]` 这段引用（tear-off）整段是某次调用的一个直接实参，而那个位次是**执行器**
/// （[_Executors]：`compute(f, …)`、`Isolate.run(f)`、`runIsolateJob(f, …)`、`_serial(f)` 等，名单从
/// 代码派生）：执行器在这次调用里就跑它，失败原样带回调用结果，与直接调用 `f(…)` 同口径。
/// `Future.delayed(d, f)`、`scheduleMicrotask(f)`、`stream.listen(f)` 这类延后回调不认。
bool _handedToExecutor(
  _Parsed file,
  Token start,
  Token name,
  Set<String> prefixes,
  _Executors executors,
) {
  final (_ArgSlot, int)? slot = file.argSlots[start.offset];
  return slot != null &&
      slot.$2 == name.end &&
      executors.runs(slot.$1, prefixes);
}

/// 一次调用的一个直接实参：被调用的名字（`compute`、`Isolate.run` 的 `run`、构造 `Future.sync` 的
/// `sync`）、它的限定名（`Isolate.run` 的 `Isolate`、`foundation.compute` 的 `foundation`、
/// `this.x(` 的 `this`；接收者不是简单名字记 `''`；不带限定名为 null）、位次（第几个位置实参；命名
/// 实参为 null）与命名实参的标签。
typedef _ArgSlot = ({
  String callee,
  String? qualifier,
  int? index,
  String? label,
});

/// [invocation]（方法调用 / 构造）的每个直接实参：实参表达式（命名实参取它的值）和它的位次。
Iterable<(Expression, _ArgSlot)> _argSlotsOf(AstNode invocation) sync* {
  final String callee;
  final String? qualifier;
  final ArgumentList args;
  switch (invocation) {
    case MethodInvocation():
      callee = invocation.methodName.name;
      qualifier = switch (receiverOf(invocation)) {
        null => null,
        SimpleIdentifier(:final String name) => name,
        ThisExpression() => 'this',
        _ => '',
      };
      args = invocation.argumentList;
    case InstanceCreationExpression():
      final (:String type, :String? constructor) = constructedNameOf(
        invocation,
      );
      callee = constructor ?? type;
      qualifier = constructor == null ? null : type;
      args = invocation.argumentList;
    default:
      return;
  }
  int index = 0;
  for (final Argument a in args.arguments) {
    if (a is NamedArgument) {
      yield (
        a.argumentExpression,
        (
          callee: callee,
          qualifier: qualifier,
          index: null,
          label: a.name.lexeme,
        ),
      );
    } else {
      yield (
        a.argumentExpression,
        (callee: callee, qualifier: qualifier, index: index++, label: null),
      );
    }
  }
}

/// [_Executors.derivedKeys] 的规模上限（见「执行器派生只收函数形状的形参」）。2026-12-22 实测 3010 个
/// （12-03 是 2596，新增的逐条核对过都当场跑交来的函数；只收函数形状形参之前是 6626），留约 15% 给新长出的真执行器；撞名传染回来会一下冲破它。
/// 2027-01-01 实测 3452 个：`develop` 已正好 3450，跳转条新增的两个（`fitPopupJump` 的 `place`、`_buildCard` 的
/// `avoid`）核对过都当场跑；其余是逐批长出来的，没有成片的撞名。留约 10%。
const int _derivedExecutorCeiling = 3800;

/// 一个执行器形参：在哪个声明里（所在类；顶层为 null）、是不是实例成员、第几个位置形参 / 哪个命名
/// 形参。
typedef _ExecutorParam = ({
  String? container,
  bool instance,
  int? index,
  String? label,
});

/// **执行器**：在这次调用里就跑交给它的函数，函数抛出的（包括跨 isolate 原样带回的 [Error]）成为这次
/// 调用结果的失败，`await` 它的 `try` 接得到——把 tear-off 交给执行器与直接调用同口径（BUG-5813 复审：
/// `compute(preprocessPanelPageBytes, bytes)`、`runIsolateJob(_backupExtractWorker, …)` 罩在
/// catch-all 里都曾漏过）。
///
/// 名单不手抄，从代码派生（[_Executors.of]）：
///
/// - 种子是扫描面外的 SDK / Flutter 执行器：`compute(f, …)`、`Future(f)`（可带导入前缀）、
///   `Isolate.run(f)`、`Future.sync(f)`、`Future.microtask(f)`，以及 `x.then(f)`（`f` 的失败成为
///   `then` 结果的失败）；
/// - 扫描面里的函数 / 方法，形参 `p` 在本次调用里被直接调用（`p(…)` / `p.call(…)`），或被转交给已知
///   执行器的那个位次（含包在闭包里转交：`_queue.then((_) => op())`、`Isolate.run(() => job(x))`），
///   这个位次就是执行器形参；按调用图求不动点（`_serial(f)` 式串行器、转手的转手都认）。调用发生在
///   没交给执行器的闭包里（`stream.listen((e) => onData(e))`、存进字段的回调）不算——那是延后回调；
/// - 经 `Isolate.spawn` 起 isolate、再等回信结束的执行器（`runIsolateJob`）在代码里看不到「调用」，
///   登记在 [_spawnExecutors]（单一来源）；对齐测试要求「把函数型形参交给 `Isolate.spawn` 的声明」
///   与登记表一一对上（[_spawnForwarders]），新长出来的漏不掉。
///
/// 按名字认（不做类型解析）：同名的实例方法执行器对任意接收者都认（偏严）。执行器自己在里面兜住了
/// 失败（调用方的兜底其实接不到）时这里照样按调用算——那种执行器本身就是规则 4 该看的兜底。
final class _Executors {
  _Executors._(this._derived);

  /// 只有种子、没有派生的一份（没挂扫描结果的 [_Entries] 用）。
  static final _Executors seeds = _Executors._(
    const <String, List<_ExecutorParam>>{},
  );

  /// 名字 → 这个名字的执行器形参（同名的声明各记一份）。
  final Map<String, List<_ExecutorParam>> _derived;

  /// 派生出的执行器形参（`类.成员#位次` / `名字#标签`，给对齐测试与 [_Scan.describe] 看）。
  Set<String> get derivedKeys => <String>{
    for (final MapEntry<String, List<_ExecutorParam>> e in _derived.entries)
      for (final _ExecutorParam x in e.value)
        '${x.container == null ? '' : '${x.container}.'}${e.key}'
            '#${x.index ?? x.label}',
  };

  /// [slot] 上交出去的函数在这次调用里就跑；[prefixes] 是调用方所在库的导入前缀。
  bool runs(_ArgSlot slot, Set<String> prefixes) {
    final String? target = slot.qualifier;
    final bool first = slot.index == 0;
    final bool bareOrPrefixed = target == null || prefixes.contains(target);
    switch (slot.callee) {
      case 'compute' || 'Future' when first && bareOrPrefixed:
        return true;
      case 'run' when first && target == 'Isolate':
        return true;
      case 'sync' || 'microtask' when first && target == 'Future':
        return true;
      case 'then' when first && target != null:
        return true;
    }
    for (final _ExecutorParam x
        in _derived[slot.callee] ?? const <_ExecutorParam>[]) {
      if (slot.index != x.index || slot.label != x.label) continue;
      // 实例方法认任意**实例**接收者（类型看不见，偏严），但不认导入前缀 / 类名限定的调用
      // （`shelf_io.serve(handle)` 是别的库的顶层函数，不是本仓同名实例方法）。
      final bool matches = switch (x) {
        _ when target == null => true,
        (container: null, instance: false, index: _, label: _) =>
          prefixes.contains(target),
        (container: final String c, instance: false, index: _, label: _) =>
          target == c,
        _ => !prefixes.contains(target) && !_looksLikeTypeName(target),
      };
      if (matches) return true;
    }
    return false;
  }

  /// 从 [parsed] 派生执行器（见类注释）。
  static _Executors of(Map<String, _Parsed> parsed) {
    // 只收函数形状的形参（[_isFunctionShaped]）：声明成 `String` / `Uri` / 扫描面里的类之类的值不是
    // 函数，体里同名的 `p(…)` 只能是别的东西，转交给同名方法（`_ids.contains(id)`、`_all.add(x)`）
    // 也只是撞名——放进来会沿同名实例方法一路传染，把 `_listeners.add(() => op())` 这类延后回调
    // 也当成「这次调用里就跑」（BUG-5813 第三审实测派生出 6626 个形参）。
    final Set<String> typedefs = _functionTypedefs(parsed);
    final List<_ExecutorCandidate> candidates = <_ExecutorCandidate>[
      for (final _Parsed f in parsed.values)
        for (final _ExecutorCandidate c in f.executorCandidates)
          if (_isFunctionShaped(c.formal, typedefs)) c,
    ];
    final Map<String, List<_ExecutorParam>> derived =
        <String, List<_ExecutorParam>>{};
    final _Executors out = _Executors._(derived);
    for (final _SpawnExecutor s in _spawnExecutors) {
      if (s.index == null) continue;
      (derived[s.name] ??= <_ExecutorParam>[]).add((
        container: null,
        instance: false,
        index: s.index,
        label: null,
      ));
    }
    final Set<_ExecutorCandidate> done = <_ExecutorCandidate>{};
    bool grew = true;
    while (grew) {
      grew = false;
      for (final _ExecutorCandidate c in candidates) {
        if (done.contains(c) || !c.runsIn(out)) continue;
        done.add(c);
        (derived[c.name] ??= <_ExecutorParam>[]).add(c.param);
        grew = true;
      }
    }
    return out;
  }
}

/// 一个可能是执行器的形参：它在声明体里被调用 / 被转交的每一处，带着那一处要经过的位次
/// （[_Executors] 的派生判据）。
final class _ExecutorCandidate {
  _ExecutorCandidate._(
    this.name,
    this.param,
    this.formal,
    this._sites,
    this._prefixes,
  );

  final String name;
  final _ExecutorParam param;

  /// 形参声明本身（[_Executors.of] 按它的类型筛掉不是函数的形参）。
  final FormalParameter formal;

  /// 每一处要经过的位次：这一处本身是转交时的那个位次（排在最前），加上从它往外每层闭包交到的位次。
  /// 有一层闭包没交给任何调用（存进变量 / 字段、局部函数）的那一处不收。
  final List<List<_ArgSlot>> _sites;
  final Set<String> _prefixes;

  /// 有一处每个位次都是执行器：形参在这次调用里就跑。
  bool runsIn(_Executors e) => _sites.any(
    (List<_ArgSlot> chain) => chain.every((_ArgSlot s) => e.runs(s, _prefixes)),
  );

  /// [f] 里全部顶层函数 / 方法的形参中，在体里被调用或被转交的那些。
  static List<_ExecutorCandidate> allIn(_Parsed f) {
    final Set<String> prefixes = <String>{
      for (final _Namespace ns in f.imports) ?ns.prefix,
    };
    final List<_ExecutorCandidate> out = <_ExecutorCandidate>[];
    void add(
      String name,
      String? container,
      bool instance,
      FormalParameterList? params,
      FunctionBody body,
    ) {
      if (params == null ||
          params.parameters.isEmpty ||
          body is EmptyFunctionBody) {
        return;
      }
      final List<MethodInvocation> calls = _nodesOf<MethodInvocation>(body);
      // 形参逐个查询同一批实参。保留调用与实参次序，每次调用只展开一次。
      final Map<String, List<(Expression, _ArgSlot)>> forwarded =
          <String, List<(Expression, _ArgSlot)>>{};
      for (final Expression call in <Expression>[
        ...calls,
        ..._nodesOf<InstanceCreationExpression>(body),
      ]) {
        for (final (Expression a, _ArgSlot slot) in _argSlotsOf(call)) {
          if (a case SimpleIdentifier(:final String name)) {
            (forwarded[name] ??= <(Expression, _ArgSlot)>[]).add((call, slot));
          }
        }
      }
      int index = 0;
      for (final FormalParameter fp in params.parameters) {
        final bool named = fp.isNamed;
        final String? p = fp.name?.lexeme;
        final _ExecutorParam param = (
          container: container,
          instance: instance,
          index: named ? null : index,
          label: named ? p : null,
        );
        if (!named) index++;
        if (p == null) continue;
        final List<List<_ArgSlot>> sites = <List<_ArgSlot>>[
          for (final MethodInvocation m in calls)
            if (_invokes(m, p)) ?_closureChain(m, body),
          for (final (Expression call, _ArgSlot slot)
              in forwarded[p] ?? const <(Expression, _ArgSlot)>[])
            if (_closureChain(call, body) case final List<_ArgSlot> chain)
              <_ArgSlot>[slot, ...chain],
        ];
        if (sites.isNotEmpty) {
          out.add(_ExecutorCandidate._(name, param, fp, sites, prefixes));
        }
      }
    }

    for (final CompilationUnitMember d in f.ast.declarations) {
      if (d is FunctionDeclaration) {
        add(
          d.name.lexeme,
          null,
          false,
          d.functionExpression.parameters,
          d.functionExpression.body,
        );
      }
    }
    for (final MethodDeclaration m in f.nodes<MethodDeclaration>()) {
      add(
        m.name.lexeme,
        _containerNameOf(m),
        !m.isStatic,
        m.parameters,
        m.body,
      );
    }
    return out;
  }
}

/// [name] 按命名惯例是类型名（首字母大写，可带前导 `_`）：`Isolate.run` 的 `Isolate`。
bool _looksLikeTypeName(String name) {
  final String bare = name.replaceFirst(RegExp(r'^_+'), '');
  return bare.isNotEmpty &&
      bare[0].toUpperCase() == bare[0] &&
      bare[0] != bare[0].toLowerCase();
}

/// [m] 是在调用名为 [p] 的函数值：`p(…)` 或 `p.call(…)`。
bool _invokes(MethodInvocation m, String p) {
  return isBareCall(m)
      ? m.methodName.name == p
      : _isName(receiverOf(m), p) && m.methodName.name == 'call';
}

/// [m] 所在的类 / mixin / enum / extension 名；顶层（或匿名 extension）为 null。
String? _containerNameOf(AstNode m) {
  for (AstNode? n = m.parent; n != null; n = n.parent) {
    switch (n) {
      case ClassDeclaration(:final ClassNamePart namePart) ||
          EnumDeclaration(:final ClassNamePart namePart) ||
          ExtensionTypeDeclaration(:final ClassNamePart namePart):
        return namePart.typeName.lexeme;
      case MixinDeclaration(:final Token name):
        return name.lexeme;
      case ExtensionDeclaration(:final Token? name):
        return name?.lexeme;
    }
  }
  return null;
}

/// 从 [node] 往外到 [body] 之间每层闭包交到的位次（由内到外）；有一层闭包没作为实参交出去（存进
/// 变量 / 字段、局部函数）返回 null。
List<_ArgSlot>? _closureChain(AstNode node, FunctionBody body) {
  final List<_ArgSlot> out = <_ArgSlot>[];
  for (AstNode? n = node.parent; n != null && n != body; n = n.parent) {
    if (n is FunctionDeclarationStatement) return null;
    if (n is! FunctionExpression) continue;
    final AstNode arg = n.parent is NamedArgument ? n.parent! : n;
    final AstNode? call = arg.parent?.parent;
    if (arg.parent is! ArgumentList || call == null) return null;
    _ArgSlot? slot;
    for (final (Expression a, _ArgSlot s) in _argSlotsOf(call)) {
      if (identical(a, n)) slot = s;
    }
    if (slot == null) return null;
    out.add(slot);
  }
  return out;
}

/// 经 `Isolate.spawn` 起 isolate 跑交来的函数、再等它回信才结束的执行器（代码里看不到对形参的调用，
/// [_Executors.of] 派生不出）；[index] 为 null 的是同样把函数型形参交给 `Isolate.spawn`、但**不**等
/// 结果的声明（起完就返回，跑的失败不回到这次调用）。单一来源：对齐测试要求「把函数型形参交给
/// `Isolate.spawn` 的声明」（[_spawnForwarders]）恰好是这张表。
typedef _SpawnExecutor = ({String file, String name, int? index});

const List<_SpawnExecutor> _spawnExecutors = <_SpawnExecutor>[
  // `spawnOwnedIsolate` / `spawnJobScopedIsolate` 共用的起跑实现：与 `Isolate.spawn` 同参同义
  // （另先登记根、按需把所有者的退出传给被起的 isolate），返回起好的 isolate，entryPoint 跑的
  // 失败不回到这次调用。
  (
    file: 'packages/fushi_core/lib/src/utils/owned_isolate.dart',
    name: '_spawn',
    index: null,
  ),
  // 「与 `Isolate.run` 同一口径」：以 job 的结果或原错误对象结束。
  (
    file: 'packages/fushi_isolate_reply/lib/fushi_isolate_reply.dart',
    name: 'runIsolateJob',
    index: 0,
  ),
];

/// [parsed] 里把函数型形参（`… Function(…)` 类型或函数型形参）放进 `Isolate.spawn(…)` 实参（含嵌套
/// 构造）的声明：`文件#名字`。
Set<String> _spawnForwarders(Map<String, _Parsed> parsed) {
  final Set<String> typedefs = _functionTypedefs(parsed);
  final Set<String> out = <String>{};
  for (final _Parsed f in parsed.values) {
    if (!f.identifiers.contains('spawn')) continue;
    for (final MethodInvocation spawn in f.nodes<MethodInvocation>()) {
      if (spawn.methodName.name != 'spawn') continue;
      if (!_isName(receiverOf(spawn), 'Isolate')) continue;
      final (String, FormalParameterList?)? owner = _enclosingDeclaration(
        spawn,
      );
      if (owner == null) continue;
      final (String name, FormalParameterList? params) = owner;
      final Set<String> used = <String>{
        for (final SimpleIdentifier id in _nodesOf<SimpleIdentifier>(
          spawn.argumentList,
        ))
          id.name,
      };
      if (params?.parameters.any(
            (FormalParameter fp) =>
                _isFunctionShaped(fp, typedefs) &&
                used.contains(fp.name?.lexeme),
          ) ??
          false) {
        out.add('${f.file}#$name');
      }
    }
  }
  return out;
}

/// 包住 [node] 的最内层顶层函数 / 方法：名字与形参表。
(String, FormalParameterList?)? _enclosingDeclaration(AstNode node) {
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    switch (n) {
      case FunctionDeclaration(
        :final Token name,
        :final FunctionExpression functionExpression,
      ):
        return (name.lexeme, functionExpression.parameters);
      case MethodDeclaration(
        :final Token name,
        :final FormalParameterList? parameters,
      ):
        return (name.lexeme, parameters);
    }
  }
  return null;
}

/// [fp] 是函数形状的形参：类型写成 `R Function(…)`（可空也算）、`Function`、扫描面里的函数 typedef
/// （[typedefs]，[_functionTypedefs]），它本身是函数型形参（`void f(int x)`），或没写类型（看不出
/// 不是函数，偏严）。其余写了类型的（`String`、`Uri`、扫描面里的类、类型形参）一律不是。
bool _isFunctionShaped(FormalParameter fp, Set<String> typedefs) =>
    fp.functionTypedSuffix != null ||
    switch (fp.type) {
      null || GenericFunctionType() => true,
      NamedType(:final Token name) =>
        name.lexeme == 'Function' || typedefs.contains(name.lexeme),
      _ => false,
    };

/// 扫描面里声明成函数类型的 typedef 名：`typedef F = R Function(…)`、旧式 `typedef R F(…)`，以及
/// 别名到它们（或 `Function`）的 `typedef G = F`。按名字认（与 [_Executors] 同口径，不做类型解析）。
Set<String> _functionTypedefs(Map<String, _Parsed> parsed) {
  final Set<String> out = <String>{};
  final Map<String, String> aliases = <String, String>{};
  for (final _Parsed f in parsed.values) {
    for (final CompilationUnitMember d in f.ast.declarations) {
      switch (d) {
        case FunctionTypeAlias(:final Token name):
          out.add(name.lexeme);
        case GenericTypeAlias(:final Token name, :final TypeAnnotation type):
          switch (type) {
            case GenericFunctionType():
              out.add(name.lexeme);
            case NamedType(name: final Token target):
              aliases[name.lexeme] = target.lexeme;
            default:
          }
        default:
      }
    }
  }
  bool grew = true;
  while (grew) {
    grew = false;
    for (final MapEntry<String, String> a in aliases.entries) {
      if (out.contains(a.key)) continue;
      if (a.value == 'Function' || out.contains(a.value)) {
        out.add(a.key);
        grew = true;
      }
    }
  }
  return out;
}

/// 一条 `import` / `export`：指向的文件（仓库相对路径）、`show` 名单（没写为 null）、`hide` 名单、
/// 导入前缀。
typedef _Namespace = ({
  String file,
  Set<String>? show,
  Set<String> hide,
  String? prefix,
});

/// [d] 解析成 [_Namespace]；`dart:` 等扫描面外的返回 null。条件导入只看默认的那个 uri。
_Namespace? _namespaceOf(String from, NamespaceDirective d, String? prefix) {
  final String? uri = d.uri.stringValue;
  if (uri == null || uri.startsWith('dart:')) return null;
  Set<String>? show;
  final Set<String> hide = <String>{};
  for (final Combinator c in d.combinators) {
    switch (c) {
      case ShowCombinator(:final NodeList<SimpleIdentifier> shownNames):
        final Set<String> names = <String>{
          for (final SimpleIdentifier n in shownNames) n.name,
        };
        show = show == null ? names : show.intersection(names);
      case HideCombinator(:final NodeList<SimpleIdentifier> hiddenNames):
        hide.addAll(<String>[
          for (final SimpleIdentifier n in hiddenNames) n.name,
        ]);
    }
  }
  return (
    file: _resolveDartUri(from, uri),
    show: show,
    hide: hide,
    prefix: prefix,
  );
}

/// [name]（顶层名；静态方法按所在类名）过得了 [ns] 的 `show` / `hide`。
bool _passes(_Namespace ns, String name) =>
    (ns.show == null || ns.show!.contains(name)) && !ns.hide.contains(name);

/// [u] 是对外的公开出口：公开的顶层函数、公开类的公开静态方法（按 `类.成员` 调用），或公开类的
/// 公开构造（默认 / 命名 / 工厂构造，按 `类(` / `类.名字(` 调用）——名字都静态可解析。
///
/// 已知盲区：实例方法（含单例上的 `Foo.instance.bar()`）与字段不算出口——接收者的类型要靠类型
/// 推断才看得见，按名字认会和任何同名成员撞上。这个盲区有过真实漏网（排行榜注入的 `coverHash`
/// 字段、签名客户端的实例方法），登记为 BUG-5822（收口方向：改用已解析的语法树按元素认出口）。
bool _isPublicExit(_Parsed file, _Unit u) {
  if (u.isField || u.name.startsWith('_')) return false;
  final String? container = u.container;
  if (container == null) return true;
  return !container.startsWith('_') &&
      switch (file.declarationOf(u)) {
        MethodDeclaration(:final bool isStatic) => isStatic,
        ConstructorDeclaration() => true,
        _ => false,
      };
}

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

  /// 执行器（[_Executors.of]，[of] 里挂上）。
  _Executors executors = _Executors.seeds;

  /// 其中「拿句柄」的那部分：直接开库的，和声明类型提到句柄类型的。
  late final _Entries acquire = _Entries(libraryOf);

  Set<String> get entryKeys => acquire.keys;

  String describe() =>
      'loaderFiles: $loaderFiles\n'
      'errorTypes: $errorTypes\n'
      'handleTypes: $handleTypes\n'
      'acquire: ${acquire.keys.toList()..sort()}\n'
      'reach only: ${reach.keys.difference(acquire.keys).toList()..sort()}\n'
      'executors: ${executors.derivedKeys.toList()..sort()}\n'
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
      qualified.addEntries(f.localStaticForwarders);
      instanceQualified.addEntries(f.localInstanceForwarders);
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
          if (f.opensLibrary &&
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
            if (!reach.refsUnit(file, u)) continue;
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
    // 跨库（全仓，app 库之间与包之间同一口径；拍板台 design-native-always-rule4-cross-library）：
    // 任何库里公开的顶层函数 / 公开类的静态方法与构造（[_isPublicExit]），在它自己的库里已经会
    // 触发库 c 的加载（上面的闭包）——`renderPdfPage` 经 `_encodeInBackground` 用编码库
    // `fushi_compute`，它自己的兜底只接 `Exception`、把加载失败原样放出去（BUG-5813）。别的库里
    // **import 了它**（直接导入它所在文件，或经 `export` 转出它的文件；`show` / `hide` 与导入前缀
    // 照算）的调用方再包一层兜底，同样吞掉那次加载失败：把调用方看得见的出口并进调用方所在库的
    // 上溯起点，在那个库里照常求不动点，与本库算出的调用方合在同一张表里。调用方自己若也是公开
    // 出口，再往它的导入方传，直到出口不再增加（`fushi_srs` → `fushi_server` → app、app 页面 →
    // app 服务这种链都追得到）。
    //
    // 调用图的边按元素解析，不按名字撞：出口只在 import 看得见的库里算数；引用处按 Dart 的作用域
    // 规则认它指的是哪个声明——局部声明（形参、局部变量 / 函数、循环 / catch / 模式变量）遮蔽一切，
    // 类内不带限定名的名字先指本类成员，本库的顶层声明遮蔽同名的导入（[_Entries.library] /
    // [_Entries.ownTopLevel] / [_Parsed.shadowedByLocal]）。
    final _Executors executors = scan.executors = _Executors.of(parsed);
    final Map<String, List<_Parsed>> byLibrary = <String, List<_Parsed>>{};
    for (final _Parsed file in parsed.values) {
      (byLibrary[scan.libraryOf[file.file] ?? file.file] ??= <_Parsed>[]).add(
        file,
      );
    }
    Set<String> prefixesOf(List<_Parsed> files) => <String>{
      for (final _Parsed f in files)
        for (final _Namespace ns in f.imports) ?ns.prefix,
    };
    // 库自己声明的顶层名（[_Entries.ownTopLevel]）：遮蔽同名的导入。
    Set<String> topLevelOf(List<_Parsed> files) => <String>{
      for (final _Parsed f in files) ...<String>[
        for (final _Unit u in f.units)
          if (u.container == null) u.name,
        for (final _Container c in f.containers) c.name,
      ],
    };
    final List<Map<String, _Entries>> triggerBy = <Map<String, _Entries>>[
      for (final _AlwaysCrate _ in crates) <String, _Entries>{},
    ];
    // 每个库里真正「调了会触发库 c 的加载」的本库声明（[triggerBy] 的表按名字记，出口要按声明认）。
    final List<Map<String, Set<_Unit>>> ownTriggers = <Map<String, Set<_Unit>>>[
      for (final _AlwaysCrate _ in crates) <String, Set<_Unit>>{},
    ];
    // 在库 [library] 里从 [callers] 出发求不动点，新认出的本库声明记进 [ownTriggers]。
    void grow(int c, String library, _Entries callers) {
      final Set<_Unit> own = ownTriggers[c][library] ??= <_Unit>{};
      bool grew = true;
      while (grew) {
        grew = false;
        for (final _Parsed file in byLibrary[library]!) {
          for (final _Unit u in file.units) {
            if (own.contains(u)) continue;
            if (!reachBy[c].refsUnit(file, u) &&
                !callers.refsUnit(file, u, callsOnly: true)) {
              continue;
            }
            own.add(u);
            callers.add(u);
            grew = true;
          }
        }
      }
    }

    for (int c = 0; c < crates.length; c++) {
      for (final MapEntry<String, List<_Parsed>> lib in byLibrary.entries) {
        if (!lib.value.any(reachBy[c].mayTouch)) continue;
        final _Entries callers = _Entries(
          scan.libraryOf,
          prefixes: prefixesOf(lib.value),
          library: lib.key,
          ownTopLevel: topLevelOf(lib.value),
          executors: executors,
        );
        grow(c, lib.key, callers);
        if (callers.keys.isNotEmpty) triggerBy[c][lib.key] = callers;
      }
    }
    // 对每轮新出口按反向 export 边求可达集。它只是必要条件，不判断可见性：
    // 有路径的 import 仍按原顺序走 visibleThrough，逐层处理 show / hide 和环。
    // 每次变异重新建索引，避免沿用被替换文件的旧指令。
    final Map<String, List<String>> exportedBy = <String, List<String>>{};
    final Map<String, List<String>> importedBy = <String, List<String>>{};
    for (final MapEntry<String, List<_Parsed>> lib in byLibrary.entries) {
      for (final _Parsed f in lib.value) {
        for (final _Namespace ns in f.imports) {
          (importedBy[ns.file] ??= <String>[]).add(lib.key);
        }
        for (final _Namespace ns in f.exports) {
          (exportedBy[ns.file] ??= <String>[]).add(f.file);
        }
      }
    }
    // 文件 → 它声明的、会触发库 c 加载的公开出口。
    Map<String, List<_Unit>> exitsOf(int c) => <String, List<_Unit>>{
      for (final MapEntry<String, Set<_Unit>> lib in ownTriggers[c].entries)
        for (final _Unit u in lib.value)
          if (_isPublicExit(parsed[u.file]!, u)) u.file: <_Unit>[],
    };
    for (int c = 0; c < crates.length; c++) {
      // 已经并进各库上溯起点的出口（按声明），避免重复传播。
      final Map<String, Set<_Unit>> seeded = <String, Set<_Unit>>{};
      bool spread = true;
      while (spread) {
        spread = false;
        final Map<String, List<_Unit>> exits = exitsOf(c);
        for (final MapEntry<String, Set<_Unit>> lib in ownTriggers[c].entries) {
          for (final _Unit u in lib.value) {
            if (exits.containsKey(u.file) &&
                _isPublicExit(parsed[u.file]!, u)) {
              exits[u.file]!.add(u);
            }
          }
        }
        if (exits.isEmpty) break;
        final Set<String> reachable = exits.keys.toSet();
        final List<String> pending = reachable.toList();
        final Set<String> importingLibraries = <String>{};
        while (pending.isNotEmpty) {
          final String path = pending.removeLast();
          importingLibraries.addAll(importedBy[path] ?? const <String>[]);
          for (final String exporter in exportedBy[path] ?? const <String>[]) {
            if (reachable.add(exporter)) pending.add(exporter);
          }
        }
        // [ns] 看得见的出口：它指向的文件里的，加上那个文件经 `export` 转出的（逐层套 show / hide）。
        void visibleThrough(
          _Namespace ns,
          List<_Namespace> chain,
          Set<String> visited,
          List<_Unit> out,
        ) {
          if (!reachable.contains(ns.file) || !visited.add(ns.file)) return;
          final List<_Namespace> filters = <_Namespace>[...chain, ns];
          for (final _Unit u in exits[ns.file] ?? const <_Unit>[]) {
            final String name = u.container ?? u.name;
            if (filters.every((_Namespace f) => _passes(f, name))) out.add(u);
          }
          for (final _Namespace e
              in parsed[ns.file]?.exports ?? <_Namespace>[]) {
            visibleThrough(e, filters, visited, out);
          }
        }

        for (final MapEntry<String, List<_Parsed>> lib in byLibrary.entries) {
          if (!importingLibraries.contains(lib.key)) continue;
          final Set<String> inLibrary = <String>{
            for (final _Parsed f in lib.value) f.file,
          };
          final List<_Unit> visible = <_Unit>[];
          for (final _Parsed f in lib.value) {
            for (final _Namespace ns in f.imports) {
              if (!reachable.contains(ns.file) || inLibrary.contains(ns.file)) {
                continue;
              }
              visibleThrough(ns, const <_Namespace>[], <String>{}, visible);
            }
          }
          final Set<_Unit> done = seeded[lib.key] ??= <_Unit>{};
          final List<_Unit> fresh = <_Unit>[
            for (final _Unit u in visible)
              if (!inLibrary.contains(u.file) && done.add(u)) u,
          ];
          if (fresh.isEmpty) continue;
          final _Entries callers = triggerBy[c][lib.key] ??= _Entries(
            scan.libraryOf,
            prefixes: prefixesOf(lib.value),
            library: lib.key,
            ownTopLevel: topLevelOf(lib.value),
            executors: executors,
          );
          fresh.forEach(callers.add);
          final int before = ownTriggers[c][lib.key]?.length ?? 0;
          grow(c, lib.key, callers);
          if ((ownTriggers[c][lib.key]?.length ?? 0) > before) spread = true;
        }
      }
    }

    // `try` 体开库、构造绑定类（[constructs]）或引用了加载入口。
    bool loadsIn(_Parsed file, _Try t, RegExp constructs) {
      final String body = file.code.substring(t.bodyStart, t.bodyEnd);
      return _dynamicLibrary.hasMatch(body) ||
          constructs.hasMatch(body) ||
          scan.reach.refs(
            file,
            t.bodyStart,
            t.bodyEnd,
            file.containerAt(t.offset),
          );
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
        final List<(int, int)> loading = <(int, int)>[
          for (final _Unit u in file.units)
            if (_loadsOrBinds.hasMatch(u.text)) (u.start, u.end),
          // 把开库 / 绑符号的失败换成自己的类型再抛（`on ArgumentError { throw XUnavailableError }`）。
          for (final _Try t in file.tries)
            if (loadsIn(file, t, constructs))
              for (final _Handler h in t.handlers) (h.bodyStart, h.bodyEnd),
        ];
        for (final (int from, int to) in loading) {
          for (final ThrowExpression t in file.nodesIn<ThrowExpression>(
            from,
            to,
          )) {
            final String? type = _thrownTypeName(t.expression);
            if (type == null ||
                (!declared.contains(type) &&
                    !_sharedLoadErrors.contains(type))) {
              continue;
            }
            scan.errorTypes.add(type);
            errorTypesBy[c].add(type);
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
      file,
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
    // 类型测试（节点 [test]，测的是变量 [operand] 是不是 [type]）是某个 `if` 的条件，并且从那个
    // `if` 起，[type] 所属的库加载失败这条路径一定传出去。条件不恰好是这次测试
    // （`e is X && strict`）时判不出走哪边，两边都得传出去；`e is X == false`、`!(e is X)` 这些
    // 等价写法按真值算。
    bool reportsWhenMatched(
      _Parsed file,
      AstNode test,
      String? operand,
      String type,
    ) {
      final IfStatement? at = _enclosingIf(test);
      return at != null &&
          flowOf(file, operand, familyOf(type), cratesOf(type)).passesFrom(at);
    }

    // 库 [c] 的入口产出的值在 [file] 里流进了哪些名字（规则 4 的 Future 数据流，[_Carriers]）。
    final Map<(String, int), _Carriers> carriers = <(String, int), _Carriers>{};
    // 声明为异步（返回 Future / FutureOr / Stream，或体前写着 `async`）的声明：它们产出的值在
    // `await` 之前还没把加载失败抛出来。
    final Set<String> asyncKeys = <String>{
      for (final _Parsed f in parsed.values) ...f.asyncKeys,
    };
    _Carriers carriersOf(_Parsed file, int c) =>
        carriers[(file.file, c)] ??= _Carriers.of(file, reachBy[c], asyncKeys);
    // [file] 的 `[from, to)`（在 [container] 里）碰到了库 [c] 的入口：直接引用，或读了装着它产出值
    // 的名字。返回那个入口。
    String? refBy(int c, _Parsed file, int from, int to, String? container) =>
        !reachBy[c].mayTouch(file)
        ? null
        : carriersOf(file, c).firstRef(file, reachBy[c], from, to, container);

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
          file,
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
              if (refBy(c, file, t.bodyStart, t.bodyEnd, container) != null) c,
        };
        final String? reached = touched.isEmpty
            ? null
            : refBy(touched.first, file, t.bodyStart, t.bodyEnd, container);
        // 体里只经普通调用方触发了哪些库的加载（[triggerBy]，只给规则 4 用）。
        final Set<int> viaCallers = <int>{
          for (int c = 0; c < crates.length; c++)
            if (!touched.contains(c) &&
                (triggerBy[c][library]?.refs(
                      file,
                      t.bodyStart,
                      t.bodyEnd,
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
              acquireBy[swallowed].firstRef(
                file,
                t.bodyStart,
                t.bodyEnd,
                container,
              ) ??
              refBy(swallowed, file, t.bodyStart, t.bodyEnd, container) ??
              triggerBy[swallowed][library]?.firstRef(
                file,
                t.bodyStart,
                t.bodyEnd,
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
          final int from = h.receiverStart;
          final int to = h.receiverEnd;
          final String? container = file.containerAt(h.offset);
          final Set<int> touched = <int>{
            if (touchesReach)
              for (int c = 0; c < crates.length; c++)
                if (refBy(c, file, from, to, container) != null) c,
          };
          // `x.ignore()` 之后同一个声明里还读 `x`（`await x`）：错误在那里照样抛出，ignore 只是
          // 让它在没人读之前不算未处理。
          if (h.ignores && _readAfter(file, h)) continue;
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
              acquireBy[swallowed].firstRef(file, from, to, container) ??
              refBy(swallowed, file, from, to, container);
          scan.findings.add(
            named.isNotEmpty
                ? _Finding(3, file.file, line, h.form)
                : _Finding(4, file.file, line, '${h.form} 罩住 $covered'),
          );
        }
      }
      // 规则 5：类型测试只能用来「测中了就报出去」。
      if (!namesError) continue;
      for (final _TypeTest t in _typeTests(file, scan.errorTypes)) {
        if (t.conditional &&
            reportsWhenMatched(file, t.node, t.operand, t.type)) {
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

/// `<receiver>.ignore()`（[h]）的接收者是一个名字（`x` / `this.x`），并且同一个声明里在它之后
/// 又读了这个名字（`await x`、`x.then(…)`）。按语法树认：别的对象的同名成员（`a.x`）、对它重新
/// 赋值（`x = …`）不是读。
bool _readAfter(_Parsed file, _ExpressionHandler h) {
  final String? name = switch (h.receiver) {
    SimpleIdentifier(:final String name) => name,
    final PropertyAccess a when receiverOf(a) is ThisExpression =>
      a.propertyName.name,
    _ => null,
  };
  if (name == null) return false;
  final _Unit? unit = file.unitAt(h.offset);
  if (unit == null) return false;
  for (final SimpleIdentifier id in file.nodesIn<SimpleIdentifier>(
    h.offset + 1,
    unit.end,
  )) {
    if (id.name != name) continue;
    final AstNode? parent = id.parent;
    // 别人的成员：`a.x`（`this.x` 照样是它）。
    final bool member = switch (parent) {
      PrefixedIdentifier(:final SimpleIdentifier identifier) => identical(
        identifier,
        id,
      ),
      final PropertyAccess a =>
        identical(a.propertyName, id) && receiverOf(a) is! ThisExpression,
      final MethodInvocation m =>
        identical(m.methodName, id) &&
            !isBareCall(m) &&
            receiverOf(m) is! ThisExpression,
      _ => false,
    };
    if (member) continue;
    // 只是重新赋值（`x = …` / `this.x = …`）不是读。
    final AstNode written = parent is PropertyAccess ? parent : id;
    if (written.parent case AssignmentExpression(
      :final Expression leftHandSide,
      operator: Token(lexeme: '='),
    ) when identical(leftHandSide, written)) {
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
/// 调用、实参、构造、局部变量的初始化式 / 赋值都按语法树认。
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
    for (final MethodInvocation call in file.nodes<MethodInvocation>()) {
      // 接收者是一个表达式（`_waiting.remove(id)!.completeError(e)`）：只有「成员本身就是错误
      // 通道」的（`completeError` / `send`）不看接收者也认得出。
      final String? chain =
          _chainOf(file.code, call) ??
          (_forwardingMembers.contains(call.methodName.name)
              ? '_.${call.methodName.name}'
              : null);
      if (chain == null || chain.contains('?')) continue;
      final _ChannelHit? hit = file.channels.hit(chain);
      if (hit == null || hit.state) continue;
      for (final Expression forwarded in hit.forwarded(call.argumentList)) {
        final Expression value = _unwrap(forwarded);
        if (_constructedType(value) case final String type) {
          record(type);
          continue;
        }
        // 局部变量：它在这个声明里（调用之前）的初始化式 / 赋值 `name = Type(…)`。
        if (value is! SimpleIdentifier) continue;
        final int lo = file.unitAt(call.offset)?.start ?? 0;
        for (final VariableDeclaration d in file.nodesIn<VariableDeclaration>(
          lo,
          call.offset,
        )) {
          if (d.name.lexeme == value.name && d.initializer != null) {
            record(_constructedType(_unwrap(d.initializer!)));
          }
        }
        for (final AssignmentExpression a in file.nodesIn<AssignmentExpression>(
          lo,
          call.offset,
        )) {
          if (a.leftHandSide case SimpleIdentifier(
            :final String name,
          ) when name == value.name && a.operator.lexeme == '=') {
            record(_constructedType(_unwrap(a.rightHandSide)));
          }
        }
      }
    }
  }
  return out;
}

/// 规则 1 的可空出口：返回类型恰是可空句柄类型（`H?`）的函数 / 方法 / getter、函数类型
/// （`H? Function()`）、函数类型形参（`H? f()`）与旧式 typedef。`Future<H?>` 这类包在泛型里的
/// 不认（见文件头）；字段（缓存槽）不是出口。返回（类型名的下标, 描述）。
List<(int, String)> _nullableHandleOutlets(_Parsed file, Set<String> handles) =>
    <(int, String)>[
      for (final NamedType t in file.nodes<NamedType>())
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
  AstNode node,
  String how,
  String type,
  String? operand,
  bool conditional,
});

/// [file] 里对 [errorTypes] 的类型测试：`e is X` / `e is! X` / `e as X`；`e.runtimeType == X`
/// （两个方向、`==` / `!=`）；以及模式——`case` / `if-case` / `switch` 表达式分支的模式里提到 X
/// （`X()`、`A() || X()`、`final X e`、`X _`、对 `runtimeType` 分支的类型常量 `X`）。
/// 按语法树认：注释、串里的同名字样不算，`when` 守卫里的 `is` 只算类型测试、不算模式。
List<_TypeTest> _typeTests(_Parsed file, Set<String> errorTypes) {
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
    for (final IsExpression e in file.nodes<IsExpression>())
      if (named(e.type) case final String type)
        (
          at: e.isOperator.offset,
          node: e,
          how: e.notOperator == null ? 'is' : 'is!',
          type: type,
          operand: variable(e.expression),
          conditional: true,
        ),
    for (final AsExpression e in file.nodes<AsExpression>())
      if (named(e.type) case final String type)
        (
          at: e.asOperator.offset,
          node: e,
          how: 'as',
          type: type,
          operand: null,
          conditional: false,
        ),
  ];
  for (final BinaryExpression b in file.nodes<BinaryExpression>()) {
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
        node: b,
        how: 'runtimeType $op',
        type: type,
        operand: tested.$1,
        conditional: true,
      ));
      break;
    }
  }
  for (final GuardedPattern g in file.nodes<GuardedPattern>()) {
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
        node: g,
        how: 'pattern',
        type: t.key,
        operand: null,
        conditional: false,
      ));
    }
  }
  return out;
}

/// 类型测试 [test] 所在的 `if`：它位于某个 `if (…)` 的条件里时返回那个 `IfStatement`；不在条件里
/// （`final ok = e is X;`、三目的值、`=>`、条件里的闭包体）返回 null。按语法树的父节点往上找，
/// 碰到语句、函数体、集合里的 `if` / `for` 就停。
IfStatement? _enclosingIf(AstNode test) {
  AstNode child = test;
  for (AstNode? n = test.parent; n != null; child = n, n = n.parent) {
    if (n is IfStatement) return identical(child, n.expression) ? n : null;
    if (n is Statement ||
        n is FunctionBody ||
        (n is CollectionElement && n is! Expression)) {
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

// ── 通道与转发函数 ────────────────────────────────────────────────────────

/// 一个通道命中：交出去的去向记作 [channel]（错误通道的接收者 / `FlutterError.reportError` /
/// 转发函数名；状态事件通道前面带 `~`），[via] 是转发函数时它转发的形参。
final class _ChannelHit {
  _ChannelHit(this.channel, {required this.state, this.via});

  final String channel;

  /// 只到状态事件通道（之后可以 `return null;`，见 [_FlowScope]）。
  final bool state;
  final _Forwarder? via;

  /// 实参表 [args] 里会被交出去的那些实参是否带着这次的异常（[carries] 判一组实参节点）。通道
  /// 本身看全部实参；转发函数只看它转发的那几个位置 / 命名实参。
  bool carriedBy(
    ArgumentList args,
    bool Function(List<Expression> values) carries,
  ) {
    if (via == null) {
      return carries(<Expression>[
        for (final Argument a in args.arguments) a.argumentExpression,
      ]);
    }
    for (final Expression value in forwarded(args)) {
      if (carries(<Expression>[value])) return true;
    }
    return false;
  }

  /// 实参表 [args] 里会被交出去的实参的值（命名实参去掉标签）：通道本身是全部实参；转发函数是它
  /// 转发的那几个位置 / 命名实参。
  List<Expression> forwarded(ArgumentList args) {
    final _Forwarder? f = via;
    final List<Expression> out = <Expression>[];
    int position = 0;
    for (final Argument a in args.arguments) {
      if (a is NamedArgument) {
        if (f == null || f.named.contains(a.name.lexeme)) {
          out.add(a.argumentExpression);
        }
      } else if (f == null || f.positional.contains(position++)) {
        out.add(a.argumentExpression);
      }
    }
    return out;
  }
}

/// 转发函数转发的形参：位置下标与命名形参名；[state] = 只流进了状态事件通道。
typedef _Forwarder = ({Set<int> positional, Set<String> named, bool state});

/// 一个文件里能把异常交出去的通道。判据是**值流向**，不是函数名，全部按语法树认（调用节点、
/// 形参表、变量声明与赋值）：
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
      if (u.isField || !_isStatic(file.declarationOf(u))) continue;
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
      if (_isStatic(file.declarationOf(u))) continue;
      final _Forwarder? f = _functions[u.name];
      if (f != null) {
        yield MapEntry<String, _Forwarder>('$container.${u.name}', f);
      }
    }
  }

  static bool _isStatic(AstNode? decl) => switch (decl) {
    MethodDeclaration(:final bool isStatic) => isStatic,
    _ => false,
  };

  /// 本文件里名字 [name] 的声明类型（字段 / 局部变量 / 形参写明的类型，或初始化式构造的类型），
  /// 去掉类型实参；认不出为 null。按名字找，不分作用域（同名的不同变量取第一个）。
  String? _declaredType(String name) {
    final _Parsed? file = _file;
    if (file == null) return null;
    return _types.putIfAbsent(name, () {
      String? typed(TypeAnnotation? t) =>
          t is NamedType && _upper(t.name.lexeme) ? t.name.lexeme : null;
      final List<(int, String)> written = <(int, String)>[
        for (final VariableDeclaration d in file.nodes<VariableDeclaration>())
          if (d.name.lexeme == name)
            if (typed((d.parent as VariableDeclarationList?)?.type)
                case final String t)
              (d.offset, t),
        for (final FormalParameter d in file.nodes<FormalParameter>())
          if (d.name?.lexeme == name)
            if (typed(d.type) case final String t) (d.offset, t),
      ]..sort(((int, String) a, (int, String) b) => a.$1.compareTo(b.$1));
      if (written.isNotEmpty) return written.first.$2;
      for (final (_, Expression value)
          in <(int, Expression)>[
            for (final VariableDeclaration d
                in file.nodes<VariableDeclaration>())
              if (d.name.lexeme == name && d.initializer != null)
                (d.offset, d.initializer!),
            for (final AssignmentExpression a
                in file.nodes<AssignmentExpression>())
              if (a.leftHandSide case SimpleIdentifier(
                name: final String n,
              ) when n == name)
                (a.offset, a.rightHandSide),
          ]..sort(
            ((int, Expression) a, (int, Expression) b) => a.$1.compareTo(b.$1),
          )) {
        if (_constructedType(_unwrap(value)) case final String type) {
          return type;
        }
      }
      return null;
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
    final _Channels out = _Channels._(
      _streamControllers(file),
      <String, _Forwarder>{},
    ).._file = file;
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

  /// 本文件里装着 `StreamController` 的名字：声明类型是它的变量 / 形参，或初始化式 / 赋值右边
  /// 构造了它（`final _status = StreamController<S>.broadcast()`、`_events = StreamController()`）。
  static Set<String> _streamControllers(_Parsed file) {
    bool controller(TypeAnnotation? t) =>
        t is NamedType && t.name.lexeme == 'StreamController';
    bool built(Expression? e) =>
        e != null && _constructedType(_unwrap(e)) == 'StreamController';
    return <String>{
      for (final VariableDeclaration d in file.nodes<VariableDeclaration>())
        if (controller((d.parent as VariableDeclarationList?)?.type) ||
            built(d.initializer))
          d.name.lexeme,
      for (final FormalParameter d in file.nodes<FormalParameter>())
        if (controller(d.type) && d.name != null) d.name!.lexeme,
      for (final AssignmentExpression a in file.nodes<AssignmentExpression>())
        if (built(a.rightHandSide))
          if (switch (a.leftHandSide) {
                SimpleIdentifier(:final String name) => name,
                PropertyAccess(:final SimpleIdentifier propertyName) =>
                  propertyName.name,
                _ => null,
              }
              case final String name)
            name,
    };
  }

  /// [u] 若是转发函数，它转发哪些形参。
  _Forwarder? _forwarderOf(_Parsed file, _Unit u) {
    final AstNode? decl = file.declarationOf(u);
    final FormalParameterList? params = switch (decl) {
      FunctionDeclaration(:final FunctionExpression functionExpression) =>
        functionExpression.parameters,
      MethodDeclaration(:final FormalParameterList? parameters) => parameters,
      ConstructorDeclaration(:final FormalParameterList parameters) =>
        parameters,
      _ => null,
    };
    if (decl == null || params == null || params.parameters.isEmpty) {
      return null;
    }
    // 体：形参表之后到声明结束（构造函数含初始化列表）。
    final int bodyStart = params.end;
    final int bodyEnd = decl.end;
    // 体里不经别的表达式、直接按名字链发起的调用（`_die(e)`、`port.send(e)`、`this._set(s)`）。
    final List<(MethodInvocation, String)> calls = <(MethodInvocation, String)>[
      for (final MethodInvocation call in file.nodesIn<MethodInvocation>(
        bodyStart,
        bodyEnd,
      ))
        if (_chainOf(file.code, call) case final String chain
            when !chain.contains('?'))
          (call, chain),
    ];
    final Set<int> positional = <int>{};
    final Set<String> named = <String>{};
    bool state = true;
    int position = 0;
    for (final FormalParameter param in params.parameters) {
      final int index = param.isNamed ? -1 : position++;
      final String? name = param.name?.lexeme;
      if (name == null) continue;
      final Set<String> names = _derived(file, bodyStart, bodyEnd, name);
      bool forwards = false;
      for (final (MethodInvocation call, String chain) in calls) {
        final _ChannelHit? hit = this.hit(chain);
        if (hit == null) continue;
        final bool carried = hit.carriedBy(
          call.argumentList,
          (List<Expression> values) =>
              names.any((String n) => _LoadPath._usesAsValue(values, n)),
        );
        if (!carried) continue;
        forwards = true;
        if (!hit.state) state = false;
      }
      if (!forwards) continue;
      if (param.isNamed) {
        named.add(name);
      } else {
        positional.add(index);
      }
    }
    if (positional.isEmpty && named.isEmpty) return null;
    return (positional: positional, named: named, state: state);
  }

  /// `[start, end)` 里装着形参 [name] 的值的名字：它自己，加上初始化式 / 赋值右边用到了它们的
  /// 局部变量（到不动点）。
  static Set<String> _derived(_Parsed file, int start, int end, String name) {
    final List<(String, Expression)> writes = <(String, Expression)>[
      for (final VariableDeclaration d in file.nodesIn<VariableDeclaration>(
        start,
        end,
      ))
        if (d.initializer case final Expression value) (d.name.lexeme, value),
      for (final AssignmentExpression a in file.nodesIn<AssignmentExpression>(
        start,
        end,
      ))
        if (a.leftHandSide case SimpleIdentifier(
          name: final String target,
        ) when a.operator.lexeme == '=')
          (target, a.rightHandSide),
    ];
    final Set<String> names = <String>{name};
    bool grew = true;
    while (grew) {
      grew = false;
      for (final (String target, Expression value) in writes) {
        if (names.contains(target)) continue;
        if (names.any(
          (String n) => _LoadPath._usesAsValue(<Expression>[value], n),
        )) {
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

// ── Future 数据流（规则 4） ──────────────────────────────────────────────

/// 一处可能把值存进某个名字的写入（语法树节点）：变量声明 / 赋值（`x = e`、`x ??= e`、`x[i] = e`）、
/// 往集合里放（`xs.add(e)` / `addAll` / `insert` / `putIfAbsent` / `update`…）、`for (x in e)` 的循环
/// 变量、形参默认值。[values] 是被存进去的那些表达式（集合方法是它的全部实参）。
final class _CarrierSite {
  _CarrierSite(
    this.name,
    this.at,
    this.values, {
    required this.viaThis,
    this.type,
  });

  final String name;
  final int at;
  final List<Expression> values;
  int get valueStart => values.first.offset;
  int get valueEnd => values.last.end;

  /// 这一处同时是声明时写下的类型：`final Future<X> f = …` 的 `Future<X>`；`final f = …` /
  /// `var f = …` 为空串（没写，按值推）；不是声明（`f = …`、`xs.add(…)`）为 null。
  final String? type;

  /// 写成 `this.name`：一定是字段。
  final bool viaThis;
}

/// 集合 / Completer 上存值的方法。
const Set<String> _storingMembers = <String>{
  'add',
  'addAll',
  'insert',
  'insertAll',
  'putIfAbsent',
  'update',
  'addEntries',
  'complete',
};

/// 写入的目标：名字或 `this.名字`（下标写入 `x[i]` 记到 `x`）。返回（名字, 写成 `this.`, 名字的下标）。
(String, bool, int)? _storeTarget(Expression? e) => switch (e) {
  SimpleIdentifier(:final String name) => (name, false, e.offset),
  final PropertyAccess a when receiverOf(a) is ThisExpression => (
    a.propertyName.name,
    true,
    e.offset,
  ),
  // `x[i] = …` 与级联 `x..[i] = …` 都写进 `x`。
  final IndexExpression i => _storeTarget(receiverOf(i)),
  _ => null,
};

List<_CarrierSite> _carrierSites(_Parsed file) {
  final String code = file.code;
  String source(AstNode n) => code.substring(n.offset, n.end);
  final List<_CarrierSite> out = <_CarrierSite>[
    for (final VariableDeclaration d in file.nodes<VariableDeclaration>())
      if (d.initializer case final Expression value)
        _CarrierSite(
          d.name.lexeme,
          d.name.offset,
          <Expression>[value],
          viaThis: false,
          type: switch ((d.parent as VariableDeclarationList?)?.type) {
            final TypeAnnotation t => source(t),
            null => '',
          },
        ),
    for (final FormalParameter d in file.nodes<FormalParameter>())
      if ((d.defaultClause?.value, d.name) case (
        final Expression value,
        final Token name,
      ))
        _CarrierSite(
          name.lexeme,
          name.offset,
          <Expression>[value],
          viaThis: false,
          type: switch (d.type) {
            final TypeAnnotation type => source(type),
            null => null,
          },
        ),
    for (final AssignmentExpression a in file.nodes<AssignmentExpression>())
      if (a.operator.lexeme == '=' || a.operator.lexeme == '??=')
        if (_storeTarget(a.leftHandSide) case (
          final String name,
          final bool viaThis,
          final int at,
        ))
          _CarrierSite(name, at, <Expression>[
            a.rightHandSide,
          ], viaThis: viaThis),
    for (final MethodInvocation m in file.nodes<MethodInvocation>())
      if (_storingMembers.contains(m.methodName.name) &&
          m.argumentList.arguments.isNotEmpty)
        if (_storeTarget(m.realTarget) case (
          final String name,
          final bool viaThis,
          final int at,
        ))
          _CarrierSite(name, at, <Expression>[
            for (final Argument a in m.argumentList.arguments)
              a.argumentExpression,
          ], viaThis: viaThis),
  ];
  for (final ForEachParts parts in file.nodes<ForEachParts>()) {
    // `await for (x in stream)`：x 是流里的值，不是 Future。
    final Token? awaitKeyword = switch (parts.parent) {
      ForStatement(:final Token? awaitKeyword) => awaitKeyword,
      ForElement(:final Token? awaitKeyword) => awaitKeyword,
    };
    if (awaitKeyword != null) continue;
    switch (parts) {
      case ForEachPartsWithDeclaration(:final DeclaredIdentifier loopVariable):
        out.add(
          _CarrierSite(
            loopVariable.name.lexeme,
            loopVariable.name.offset,
            <Expression>[parts.iterable],
            viaThis: false,
            type: switch (loopVariable.type) {
              final TypeAnnotation t => source(t),
              null => '',
            },
          ),
        );
      case ForEachPartsWithIdentifier(:final SimpleIdentifier identifier):
        out.add(
          _CarrierSite(identifier.name, identifier.offset, <Expression>[
            parts.iterable,
          ], viaThis: false),
        );
      default:
    }
  }
  return out;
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
/// 写入点、闭包、`await`、getter、异步声明、形参类型都按语法树认；「读了哪个名字」按词法记号
/// （注释与串字面量不是记号，串插值里的名字是）。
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

  /// [u] 是 getter（读它就是调用它）。
  static bool _getterOf(_Parsed file, _Unit u) =>
      switch (file.declarationOf(u)) {
        MethodDeclaration(:final bool isGetter) => isGetter,
        FunctionDeclaration(:final bool isGetter) => isGetter,
        _ => false,
      };

  static final RegExp _asyncType = RegExp(r'\b(?:Future|FutureOr|Stream)\b');

  /// [u] 是异步声明：返回 Future / FutureOr / Stream，或体带 `async` / `async*`。
  static bool isAsync(_Parsed file, _Unit u) =>
      !u.isField &&
      (_asyncType.hasMatch(u.type) ||
          switch (file.declarationOf(u)) {
            MethodDeclaration(:final FunctionBody body) ||
            ConstructorDeclaration(
              :final FunctionBody body,
            ) => body.isAsynchronous,
            FunctionDeclaration(:final FunctionExpression functionExpression) =>
              functionExpression.body.isAsynchronous,
            _ => false,
          });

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
            reach.firstRef(file, u.start, u.end, u.container) ??
            out._nameRef(file, u.start, u.end) ??
            out._relayRef(file, u.start, u.end, u.container);
        if (origin == null) continue;
        relayed.add(i);
        (out._relays[u.name] ??= <_Relay>[]).add((
          container: u.container,
          origin: origin,
          async: isAsync(file, u),
          getter: _getterOf(file, u),
        ));
        grew = true;
      }
      for (int i = 0; i < sites.length; i++) {
        if (taken.contains(i)) continue;
        final _CarrierSite site = sites[i];
        final Expression first = site.values.first;
        final bool closure = first is FunctionExpression;
        if (!closure && first is AwaitExpression) continue;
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
        final int from = site.valueStart;
        final int to = site.valueEnd;
        final String? origin = closure
            ? reach.firstRef(file, from, to, container) ??
                  out._nameRef(file, from, to) ??
                  out._relayRef(file, from, to, container)
            : _asyncRef(file, reach, from, to, container, asyncKeys) ??
                  out._nameRef(file, from, to) ??
                  out._relayRef(file, from, to, container, asyncOnly: true);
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

  /// `[from, to)` 引用了一个异步入口（声明返回 Future / FutureOr / Stream 或带 `async`）：返回它。
  static String? _asyncRef(
    _Parsed file,
    _Entries reach,
    int from,
    int to,
    String? container,
    Set<String> asyncKeys,
  ) {
    for (final String key in reach.refsIn(file, from, to, container)) {
      if (asyncKeys.contains(key)) return key;
    }
    return null;
  }

  /// [t] 前面是成员访问的 `.` / `?.` / `..`：返回那个记号，否则 null。
  static Token? _memberDot(Token t) {
    final Token? before = t.previous;
    return before != null &&
            const <String>{'.', '?.', '..', '?..'}.contains(before.lexeme)
        ? before
        : null;
  }

  /// [t] 处的名字是被写（`x = …` / `x ??= …`），或是命名实参 / 记录字段的标签（[labelAfter] 是
  /// 标签前面可以出现的记号）。
  static bool _writtenOrLabel(Token t, Set<String> labelAfter) {
    final Token? next = t.next;
    if (next == null) return false;
    if (next.lexeme == '=' || next.lexeme == '??=') return true;
    return next.lexeme == ':' &&
        (t.previous == null || labelAfter.contains(t.previous!.lexeme));
  }

  /// `[from, to)` 读了一个装着入口产出值的名字：返回那个入口。写它（`x = …`）、别人的成员（`a.x`，
  /// `this.x` 除外）、命名实参的标签不算。
  String? _nameRef(_Parsed file, int from, int to) {
    if (_names.isEmpty) return null;
    for (final Token t in file.tokensIn(from, to)) {
      if (!t.isIdentifier) continue;
      final Token? dot = _memberDot(t);
      if (dot != null &&
          (dot.lexeme != '.' || dot.previous?.lexeme != 'this')) {
        continue;
      }
      if (_writtenOrLabel(t, const <String>{'(', ','})) continue;
      for (final ({String name, int start, int end}) n in _names) {
        if (n.name == t.lexeme && t.offset >= n.start && t.offset < n.end) {
          return _origins['${n.name}@${n.start}'];
        }
      }
    }
    return null;
  }

  /// `[from, to)`（位于 [container] 里）调用 / 引用了一个转手函数：返回它带着的入口。[asyncOnly] 时
  /// 只认异步的转手函数（取它的返回值存起来的场合）。
  ///
  /// 名字按作用域解析：不带限定名的只认顶层函数与同一个类里的成员；`this.m` 认同一个类的成员；
  /// `类.m` 认那个类的（静态）成员；别的限定（`other.m`、`).m`、`?.m`）不算。写它（`m = …`）、
  /// 命名实参的标签不算。只认**调用**（`m(…)` / `m<T>(…)`）与 getter 的读取：把方法撕下来当回调
  /// 交出去（`stream.listen(_onOutput)`）时它不在这里跑，抛出的也不经这里的处理块。
  String? _relayRef(
    _Parsed file,
    int from,
    int to,
    String? container, {
    bool asyncOnly = false,
  }) {
    if (_relays.isEmpty) return null;
    for (final Token t in file.tokensIn(from, to)) {
      if (!t.isIdentifier) continue;
      final List<_Relay>? hits = _relays[t.lexeme];
      if (hits == null) continue;
      String? owner;
      final Token? dot = _memberDot(t);
      if (dot != null) {
        final Token? before = dot.previous;
        if (dot.lexeme != '.' ||
            before == null ||
            !before.isKeywordOrIdentifier) {
          continue;
        }
        owner = before.lexeme;
      }
      if (_writtenOrLabel(t, const <String>{'(', ',', '{'})) continue;
      final String? next = t.next?.lexeme;
      final bool call = next == '(' || next == '<';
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

  /// `[from, to)` 直接引用了入口、读了装着入口产出值的名字，或调用了转手函数：返回那个入口。
  String? firstRef(
    _Parsed file,
    _Entries reach,
    int from,
    int to,
    String? container,
  ) =>
      reach.firstRef(file, from, to, container) ??
      _nameRef(file, from, to) ??
      _relayRef(file, from, to, container);

  /// [site] 写入的那个名字的静态类型：这一处就是声明时用它；否则找字段 / 顶层变量的声明类型，
  /// 再找同一个声明（函数）里同名的那个声明，最后是那个声明的形参。没写类型为空串，找不到为 null
  /// （按值推）。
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
    final FormalParameterList? params = switch (file.declarationOf(unit)) {
      FunctionDeclaration(:final FunctionExpression functionExpression) =>
        functionExpression.parameters,
      MethodDeclaration(:final FormalParameterList? parameters) => parameters,
      ConstructorDeclaration(:final FormalParameterList parameters) =>
        parameters,
      _ => null,
    };
    for (final FormalParameter p in params?.parameters ?? <FormalParameter>[]) {
      if (p.name?.lexeme != site.name) continue;
      if (p.type case final TypeAnnotation type) {
        return file.code.substring(type.offset, type.end);
      }
    }
    return null;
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

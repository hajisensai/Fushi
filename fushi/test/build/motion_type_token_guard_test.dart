// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/motion_gate_scan.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_guard.dart';

/// 守卫（2026-10-05 动效 / 排版统一为 M3E）：lib/ 下**不得新增**硬编码的动画
/// 曲线（`Curves.xxx`）与裸数字字号（`fontSize: 14`）。
///
/// - 动效一律走 `fushi_motion_tokens.dart`：`context.fushiMotion` 的六个弹簧
///   token（spatial/effects × fast/default/slow）、`FushiSprings`、
///   `FushiSpringCurve`、兼容常量 `FushiMotion.*`。
/// - 字号一律走主题字阶：`context.fushiType.<角色>` / `.<角色>Emphasized`
///   （`fushi_typography.dart`）或 `Theme.of(context).textTheme`。阅读器正文、
///   漫画 OCR、歌词、字幕等用户可配字体的内容区若必须写死字号，放进白名单并
///   说明原因。
///
/// 动画**时长**另有三条零容忍规则（2026-12 动效时长 helper 合一）：动画实参不写裸
/// `Duration(` 字面量（只从 FushiMotion / Durations / 具名常量取）；动画时长实参与
/// 控制器时长改写一律能证明经 `fushiMotionDuration` 门控（白名单判定，见
/// `test/helpers/motion_gate_scan.dart`；构造时长不能归零的控制器 / 弹簧、按真实
/// 时间走的进度、样式对象透传逐文件登记处数与理由）；归零判据只有
/// `fushiMotionEnabled` 一处（einkSafeDuration、fushiExpressiveMotionEnabled 已删）。
///
/// 这是**棘轮**：下面两张表是 2026-10-05 的存量（每个文件的出现次数），只许
/// 减少不许增加；新文件一律不许出现。迁移掉存量后把对应计数调低或删行。
void main() {
  Map<String, int> scan(RegExp pattern) {
    final Map<String, int> counts = <String, int>{};
    int scanned = 0;
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
      scanned++;
      final String code = maskCommentsAndStrings(e.readAsStringSync());
      final int n = identical(pattern, _curvePattern)
          ? _curveCount(path, code)
          : pattern.allMatches(code).length;
      if (n > 0) counts[path] = n;
    }
    expectScanScale(
      scanned,
      what: 'motion/type lib Dart sources',
      atLeast: 1200,
      measured: 1547,
    );
    return counts;
  }

  List<String> overBudget(Map<String, int> actual, Map<String, int> budget) {
    return <String>[
      for (final MapEntry<String, int> e in actual.entries)
        if (e.value > (budget[e.key] ?? 0))
          '${e.key}: ${e.value} > ${budget[e.key] ?? 0}',
    ];
  }

  test(
    'token scanner detects code and excludes comments, strings and lookalikes',
    () {
      final String code = maskCommentsAndStrings(r'''
      curve: Curves.easeOut,
      curve: Curves.linear,
      final MyCurves.easeOut = 0;
      final String example = 'Curves.easeIn fontSize: 18';
      // curve: Curves.bounceOut, fontSize: 24
      style: TextStyle(fontSize: 14),
    ''');
      expect(_curvePattern.allMatches(code), hasLength(2));
      expect(_fontSizePattern.allMatches(code), hasLength(1));
    },
  );

  test(
    'geometry exemption is limited to one exact expression in its owner',
    () {
      const String path =
          'lib/src/utils/components/fushi_expressive_progress.dart';
      const String envelope =
          'Curves.easeInOut.transform(math.min(head, tail))';
      expect(_curveCount(path, envelope), 0);
      expect(_curveCount(path, '$envelope; $envelope'), 1);
      expect(_curveCount(path, '$envelope; Curves.easeOut.transform(t)'), 1);
      expect(_curveCount('lib/new_widget.dart', envelope), 1);
    },
  );

  test('lib/ 不新增硬编码 Curves.*（用 FushiMotion / 弹簧 token）', () {
    final List<String> offenders = overBudget(
      scan(_curvePattern),
      <String, int>{..._curveBudget, ..._lyricVisualizerArtCurveBudget},
    );
    expect(
      offenders,
      isEmpty,
      reason:
          '动画曲线改用 context.fushiMotion.<token>.curve / FushiSpringCurve / '
          'FushiMotion.*：\n${offenders.join('\n')}',
    );
  });

  test('lib/ 不新增裸数字 fontSize（用 context.fushiType / textTheme）', () {
    final List<String> offenders =
        overBudget(scan(_fontSizePattern), <String, int>{
          ..._fontSizeBudget,
          ..._fontSpecimenBudget,
          ..._subtitleContentBudget,
          ..._typeScaleTokenBudget,
          ..._lyricVisualizerContentFontBudget,
          ..._lyricsContentFontBudget,
        });
    expect(
      offenders,
      isEmpty,
      reason:
          '字号改用 context.fushiType.<角色>（含 Emphasized）或 textTheme：\n'
          '${offenders.join('\n')}',
    );
  });

  test(
    'duration literal scanner: motion sites, gate args and direct duration args; snackbar exempt',
    () {
      const String code = r'''
void f(BuildContext context, bool m, ScrollController x) {
  AnimatedOpacity(duration: const Duration(milliseconds: 120));
  x.animateTo(1, duration: Duration(milliseconds: 200));
  fushiMotionDuration(context, const Duration(milliseconds: 180));
  FushiSnackBar(content: Text(m), duration: const Duration(seconds: 6));
  Timer(const Duration(seconds: 1), f);
  const Duration kNamed = Duration(milliseconds: 300);
  AnimatedSize(duration: fushiMotionDuration(context, FushiMotion.short));
  OcrJob(duration: m ? Duration(milliseconds: 5) : null);
  CustomFade(duration: const Duration(milliseconds: 90));
  AnimatedSwitcher(duration: m ? const Duration(milliseconds: 90) : Duration.zero);
}
class R extends PopupRoute<void> {
  Duration get transitionDuration => const Duration(milliseconds: 500);
}
''';
      expect(
        motionDurationLiteralsInLibrary(<String, String>{
          'a.dart': code,
        }).map((MotionDurationLiteral l) => l.line).toList(),
        <int>[2, 3, 4, 10, 11, 14],
      );
    },
  );

  test('lib/ 动画时长不写裸 Duration 字面量（用 FushiMotion / Durations token）', () {
    final List<String> offenders = <String>[
      for (final Map<String, String> library in _libraries().values)
        for (final MotionDurationLiteral l in motionDurationLiteralsInLibrary(
          library,
        ))
          if (l.path != _motionTokenSource) '$l',
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '动画时长（动画原语 / 名字带 Animation、Transition 的时长实参、控制器 '
          '`.duration =`、路由转场 getter 的返回值、fushiMotionDuration / '
          'fushiRouteMotionDuration 的时长实参，以及任何调用里直接写的 '
          '`duration: Duration(…)`）只从 token 取：FushiMotion.* / Durations.*（M3 官方'
          '档位）/ 组件文件里带文档的具名常量；要随墨水屏与「减弱动态效果」归零的补间'
          '一律包 fushiMotionDuration(context, …)。SnackBar 的展示时长不是动画，已豁免。'
          '命中：\n${offenders.join('\n')}',
    );
  });

  test('reduced-motion read scanner catches every spelling', () {
    final String code = maskCommentsAndStrings(r'''
      MediaQuery.disableAnimationsOf(context);
      MediaQuery.maybeDisableAnimationsOf(context);
      MediaQuery.of(context).disableAnimations;
      dispatcher.accessibilityFeatures.reduceMotion;
      // MediaQuery.disableAnimationsOf(context)
      final String s = 'disableAnimationsOf';
      fushiMotionEnabled(context);
    ''');
    expect(_reducedMotionRead.allMatches(code), hasLength(4));
  });

  test(
    'animation gate scanner: whitelist — only provably gated values pass',
    () {
      const String code = r'''
const Duration _kFade = Duration(milliseconds: 150);
late final Duration insetAnimationDuration;
void f(BuildContext context, bool motion, bool on, bool pressed, ScrollController x, AnimationController c, State<W> self) {
  AnimatedOpacity(duration: FushiMotion.medium);
  AnimatedOpacity(duration: motion ? const Duration(milliseconds: 200) : Duration.zero);
  AnimatedScale(duration: _kFade);
  final Duration d = Durations.short3;
  x.animateTo(1, duration: d);
  RawDialogRoute(transitionDuration: on ? FushiMotion.long : Duration.zero);
  AnimationController(vsync: self, duration: FushiMotion.short);
  AnimationController.unbounded(vsync: self, duration: FushiMotion.short);
  AnimatedOpacity(duration: fushiMotionDuration(context, FushiMotion.medium));
  AnimatedSize(duration: context.fushiMotion.spatialDefault.duration);
  AnimatedSwitcher(duration: pressed ? Duration.zero : fushiMotionDuration(context, _kFade));
  AnimatedSwitcher(duration: fushiMotionEnabled(context) ? _kFade : Duration.zero);
  FushiSnackBar(duration: const Duration(seconds: 4));
  Timer(FushiMotion.short, f);
  TweenAnimationBuilder<double>(duration: FushiMotion.medium);
  TweenAnimationBuilder<double>(duration: self.widget.fadeDuration);
  Dialog(insetAnimationDuration: insetAnimationDuration);
  ButtonStyle(animationDuration: fushiMotionEnabled(context) ? null : Duration.zero);
  c.duration = self.widget.duration;
  c..duration = fushiMotionDuration(context, FushiMotion.long)..forward();
  SomeWidget(waitDuration: FushiMotion.long);
}
class R extends PopupRoute<void> {
  @override
  Duration get transitionDuration => FushiMotion.short;
  @override
  Duration get reverseTransitionDuration =>
      fushiRouteMotionDuration(this, FushiMotion.short);
}
''';
      expect(
        ungatedMotionArgs(code).map((UngatedMotionArg h) => h.call).toList(),
        <String>[
          'AnimatedOpacity',
          'AnimatedOpacity',
          'AnimatedScale',
          'x.animateTo',
          'RawDialogRoute',
          'AnimationController',
          'AnimationController.unbounded',
          'TweenAnimationBuilder',
          'TweenAnimationBuilder',
          'Dialog',
          '.duration =',
          'get transitionDuration',
        ],
      );
    },
  );

  test(
    'animation gate scanner: forwarding through a field / ctor default / parameter is ungated',
    () {
      // 2026-12 复审变异（w3r-mut-1）：原始值写在构造默认值里、经字段转手；白名单下
      // 没有门控证据就红。
      const String forwarded = r'''
class Fade extends StatelessWidget {
  const Fade({this.d = FushiMotion.medium});
  final Duration d;
  Widget build(BuildContext context) => AnimatedOpacity(duration: d);
}
''';
      expect(ungatedMotionArgs(forwarded), hasLength(1));
      const String untyped = r'''
class Fade extends StatelessWidget {
  const Fade({this.d = FushiMotion.medium});
  final d;
  Widget build(BuildContext context) => AnimatedOpacity(duration: d);
}
''';
      expect(ungatedMotionArgs(untyped), hasLength(1));
      const String gatedAtUse = r'''
class Fade extends StatelessWidget {
  const Fade({this.d = FushiMotion.medium});
  final Duration d;
  Widget build(BuildContext context) {
    final Duration gated = fushiMotionDuration(context, d);
    return AnimatedOpacity(duration: gated);
  }
}
''';
      expect(ungatedMotionArgs(gatedAtUse), isEmpty);
      const String gatedHelper = r'''
Duration ease(BuildContext context, Offset? p) =>
    fushiMotionDuration(context, p == null ? FushiMotion.medium : FushiMotion.short);
Widget f(BuildContext context, Offset? p) =>
    TweenAnimationBuilder<Offset>(duration: ease(context, p));
''';
      expect(ungatedMotionArgs(gatedHelper), isEmpty);
      // 形参一律未门控：门控放在消费处（调用方门控过，消费处再套一次仍对）。
      const String param = r'''
Widget row(BuildContext context, Duration fade) => AnimatedOpacity(duration: fade);
Widget gatedRow(BuildContext context, Duration fade) =>
    AnimatedOpacity(duration: fushiMotionDuration(context, fade));
''';
      expect(
        ungatedMotionArgs(param).map((UngatedMotionArg h) => h.line),
        <int>[1],
      );
    },
  );

  test(
    'animation gate scanner: identifiers resolve by lexical scope (2026-12 复审变异)',
    () {
      // 用例 O：字段带门控初值，构造后在 didChangeDependencies 改写成原始 token。
      const String reassignedField = r'''
class _S extends State<W> {
  Duration _mutD = Duration.zero;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _mutD = FushiMotion.long;
  }
  @override
  Widget build(BuildContext context) => AnimatedOpacity(duration: _mutD);
}
''';
      expect(ungatedMotionArgs(reassignedField), hasLength(1));
      // 用例 A：别的方法里已门控的同名局部变量不遮蔽本方法读的字段。
      const String shadowedField = r'''
class _MutFade extends StatelessWidget {
  const _MutFade({this.duration = FushiMotion.long});
  final Duration duration;
  Widget other(BuildContext context) {
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    return AnimatedOpacity(duration: duration);
  }
  @override
  Widget build(BuildContext context) => AnimatedOpacity(duration: duration);
}
''';
      expect(
        ungatedMotionArgs(shadowedField).map((UngatedMotionArg h) => h.line),
        <int>[9],
      );
      // 用例 D：前面函数里已门控的同名局部变量不遮蔽后面 helper 的形参。
      const String shadowedParam = r'''
Widget gated(BuildContext context) {
  final Duration duration = fushiMotionDuration(context, FushiMotion.short);
  return AnimatedOpacity(duration: duration);
}
Widget _mutFade(Widget c, Duration duration) =>
    AnimatedOpacity(duration: duration, child: c);
''';
      expect(
        ungatedMotionArgs(shadowedParam).map((UngatedMotionArg h) => h.line),
        <int>[6],
      );
      // 用例 B / N：同库另一个类里已门控的同名赋值不替本类字段作保。
      const String otherClass = r'''
class A {
  Duration d = Duration.zero;
  void f(BuildContext context) {
    d = fushiMotionDuration(context, FushiMotion.short);
  }
}
class B extends StatelessWidget {
  const B({required this.d});
  final Duration d;
  @override
  Widget build(BuildContext context) => AnimatedOpacity(duration: d);
}
''';
      expect(
        ungatedMotionArgs(otherClass).map((UngatedMotionArg h) => h.line),
        <int>[11],
      );
      // 局部变量：声明 + 同一作用域里的全部改写都门控才放行。
      const String locals = r'''
Widget f(BuildContext context, bool b) {
  Duration d = fushiMotionDuration(context, FushiMotion.short);
  if (b) d = fushiMotionDuration(context, FushiMotion.long);
  Duration e = Duration.zero;
  if (b) e = FushiMotion.long;
  return Column(children: <Widget>[
    AnimatedOpacity(duration: d),
    AnimatedOpacity(duration: e),
  ]);
}
''';
      expect(
        ungatedMotionArgs(locals).map((UngatedMotionArg h) => h.line),
        <int>[8],
      );
      // part 之间共享作用域：part 里 extension 改写主文件 State 的字段也算来源。
      expect(
        ungatedMotionArgsInLibrary(<String, String>{
          'lib/a.dart': r'''
part 'a_part.dart';
class _S extends State<W> {
  Duration _d = Duration.zero;
  @override
  Widget build(BuildContext context) => AnimatedOpacity(duration: _d);
}
''',
          'lib/a_part.dart': r'''
part of 'a.dart';
extension _Motion on _S {
  void retime() {
    _d = FushiMotion.long;
  }
}
''',
        }).map((UngatedMotionArg h) => '${h.path}:${h.line}'),
        <String>['lib/a.dart:5'],
      );
      // 重写里把实参原样交给 super 不是消费处（调用这个重写的地方另被扫描）；
      // 交给 super 的别的方法仍要门控。
      const String superForward = r'''
class P extends ScrollPosition {
  @override
  Future<void> animateTo(double to, {required Duration duration, required Curve curve}) =>
      super.animateTo(to, duration: duration, curve: curve);
  Future<void> glide(double to, Duration duration) =>
      super.animateTo(to, duration: duration, curve: FushiMotion.standard);
}
''';
      expect(
        ungatedMotionArgs(superForward).map((UngatedMotionArg h) => h.line),
        <int>[6],
      );
    },
  );

  test(
    'animation gate scanner: every source must be gated — unresolved siblings are not swallowed (2026-12 复审变异)',
    () {
      // 解析不出来源的值（别的文件的常量 / 调用 / 静态成员）和已门控的分支一起出现
      // 时不被吞掉：三元、手写门控（条件不是 fushiMotionEnabled）、`??`、`+`、局部
      // 变量改写、路由 getter 都逐个来源判定。
      const String mixed = r'''
class R extends PopupRoute<void> {
  R(this.apple);
  final bool apple;
  @override
  Duration get transitionDuration =>
      apple ? kAppleExtern : fushiRouteMotionDuration(this, FushiMotion.short);
}
Widget f(BuildContext ctx, bool b) {
  Duration d = fushiMotionDuration(ctx, FushiMotion.short);
  d = otherFileDuration();
  return Column(children: <Widget>[
    AnimatedOpacity(duration: b ? fushiMotionDuration(ctx, FushiMotion.short) : kOtherFileFade),
    AnimatedOpacity(duration: b ? Duration.zero : OtherTokens.fade),
    AnimatedOpacity(duration: Theme.of(ctx).extension<X>()?.fade ?? fushiMotionDuration(ctx, FushiMotion.short)),
    AnimatedOpacity(duration: fushiMotionDuration(ctx, FushiMotion.short) + kOtherFileFade),
    AnimatedOpacity(duration: d),
    AnimatedOpacity(duration: kOtherFileFade),
  ]);
}
''';
      expect(
        ungatedMotionArgs(mixed).map((UngatedMotionArg h) => h.line),
        <int>[6, 12, 13, 14, 15, 16, 17],
      );
      // 回环来源（`d = d * 2`）不带新信息，由其余来源决定；`+` 两侧都门控才放行。
      const String cyclic = r'''
Widget f(BuildContext ctx, bool b) {
  Duration d = fushiMotionDuration(ctx, FushiMotion.short);
  if (b) d = d * 2;
  Duration e = fushiMotionDuration(ctx, FushiMotion.short);
  if (b) e = e + FushiMotion.long;
  return Column(children: <Widget>[
    AnimatedOpacity(duration: d),
    AnimatedOpacity(duration: e),
    AnimatedOpacity(duration: d + fushiMotionDuration(ctx, FushiMotion.short)),
  ]);
}
''';
      expect(
        ungatedMotionArgs(cyclic).map((UngatedMotionArg h) => h.line),
        <int>[8],
      );
    },
  );

  test(
    'animation gate scanner: fields rewritten through another object and repeat(period:) (2026-12 复审变异)',
    () {
      // 同库里经别的对象（含级联）改写私有字段也是字段的来源。
      const String viaOther = r'''
class _S extends State<W> {
  Duration _d = Duration.zero;
  Duration _e = Duration.zero;
  Duration _g = Duration.zero;
  @override
  Widget build(BuildContext context) => Column(children: <Widget>[
    AnimatedOpacity(duration: _d),
    AnimatedOpacity(duration: _e),
    AnimatedOpacity(duration: _g),
  ]);
}
void retime(BuildContext context, _S s) {
  s._d = FushiMotion.long;
  s.._e = FushiMotion.long;
  s._g = fushiMotionDuration(context, FushiMotion.long);
}
''';
      expect(
        ungatedMotionArgs(viaOther).map((UngatedMotionArg h) => h.line),
        <int>[7, 8],
      );
      // `AnimationController.repeat(period:)` 是一轮的时长；不给 period 沿用控制器
      // 已门控的 duration。
      const String repeat = r'''
void f(BuildContext context, AnimationController c) {
  c.repeat(period: FushiMotion.long);
  c.repeat(period: fushiMotionDuration(context, FushiMotion.long));
  c.repeat(reverse: true);
  c.repeat(period: null);
}
''';
      expect(
        ungatedMotionArgs(repeat).map((UngatedMotionArg h) => h.line),
        <int>[2],
      );
    },
  );

  test(
    'animation gate scanner: pattern bindings shadow outer gated names (2026-12 复审变异)',
    () {
      // P1–P4：模式变量（记录解构、if-case、for-in 模式、switch case）是声明，
      // 遮蔽外层同名的已门控 getter；来源不追踪，一律未门控。
      const String patterns = r'''
class _S extends State<W> {
  Duration get d => fushiMotionDuration(context, FushiMotion.long);
  Widget a(BuildContext context) {
    final (Duration d, int n) = (FushiMotion.long, 0);
    return AnimatedOpacity(duration: d);
  }
  Widget b(Object x) {
    if (x case final Duration d) return AnimatedOpacity(duration: d);
    return AnimatedOpacity(duration: d);
  }
  Widget c() {
    for (final (d, _) in <(Duration, int)>[(FushiMotion.long, 0)]) {
      return AnimatedOpacity(duration: d);
    }
    return const SizedBox();
  }
  Widget e(Object x) {
    switch (x) {
      case final Duration d:
        return AnimatedOpacity(duration: d);
    }
    return const SizedBox();
  }
  Widget f(Object x) => switch (x) {
    final Duration d => AnimatedOpacity(duration: d),
    _ => AnimatedOpacity(duration: d),
  };
  List<Widget> g(Object x) => <Widget>[
    if (x case final Duration d) AnimatedOpacity(duration: d)
    else AnimatedOpacity(duration: d),
  ];
  Widget h(Object x) {
    for (var (Duration d, int i) = (FushiMotion.long, 0); i < 1; i++) {
      return AnimatedOpacity(duration: d);
    }
    return const SizedBox();
  }
  Widget i(Object x) {
    switch (x) {
      case (final Duration d, 0):
      case (0, final Duration d):
        return AnimatedOpacity(duration: d);
    }
    return const SizedBox();
  }
  Widget j(Object x) {
    if (x case final FushiMotionScheme d) {
      return AnimatedOpacity(duration: d.spatialFast.duration);
    }
    return const SizedBox();
  }
}
''';
      expect(
        ungatedMotionArgs(patterns).map((UngatedMotionArg h) => h.line),
        // b / f / g 的 else 分支读的是外层已门控 getter，j 的模式变量声明类型是
        // FushiMotionScheme（按类型信任），都不报。
        <int>[5, 8, 13, 20, 25, 29, 34, 42],
      );
      // P5：模式赋值改写字段；for-in 循环改写已有变量。
      const String rewrites = r'''
class _S extends State<W> {
  Duration _d = Duration.zero;
  void didChangeDependencies() {
    (_d, _) = (FushiMotion.long, 0);
  }
  Widget build(BuildContext context) => AnimatedOpacity(duration: _d);
}
Widget k(BuildContext context) {
  Duration d = fushiMotionDuration(context, FushiMotion.short);
  for (d in <Duration>[FushiMotion.long]) {}
  return AnimatedOpacity(duration: d);
}
''';
      expect(
        ungatedMotionArgs(rewrites).map((UngatedMotionArg h) => h.why),
        <String>['_d ← _d 经模式赋值改写（来源未追踪）', 'd ← d 被 for-in 循环改写（来源未追踪）'],
      );
      // P6：容器元素可被下标赋值 / add 改写，list / set / map 一律未门控。
      const String containers = r'''
class _S extends State<W> {
  final List<Duration> _ds = <Duration>[Duration.zero];
  final List<Duration> _es = <Duration>[];
  final Map<int, Duration> _m = <int, Duration>{0: Duration.zero};
  void didChangeDependencies() {
    _ds[0] = FushiMotion.long;
    _es.add(FushiMotion.long);
  }
  Widget build(BuildContext context) => Column(children: <Widget>[
    AnimatedOpacity(duration: _ds[0]),
    AnimatedOpacity(duration: _es.first),
    AnimatedOpacity(duration: _m[0]!),
  ]);
}
''';
      expect(
        ungatedMotionArgs(containers).map((UngatedMotionArg h) => h.line),
        <int>[10, 11, 12],
      );
    },
  );

  test(
    'animation gate scanner: gated chains only continue through built-in motion members (2026-12 复审 nit)',
    () {
      // P8 / P9：已门控根上接扩展成员，扩展可以返回任何时长。
      const String chains = r'''
extension on Duration { Duration get slow => FushiMotion.long; }
extension on FushiMotionScheme { Duration get fade => FushiMotion.long; }
class _S extends State<W> {
  final FushiMotionScheme s = FushiMotionScheme.of(context);
  Widget build(BuildContext context) {
    final m = context.fushiMotion;
    final Duration g = fushiMotionDuration(context, FushiMotion.short);
    return Column(children: <Widget>[
      AnimatedOpacity(duration: fushiMotionDuration(context, FushiMotion.short).slow),
      AnimatedOpacity(duration: context.fushiMotion.fade),
      AnimatedOpacity(duration: s.fade),
      AnimatedOpacity(duration: g.slow),
      AnimatedOpacity(duration: context.fushiMotion.spatialDefault.duration),
      AnimatedOpacity(duration: FushiMotionScheme.of(context).reduced.effectsFast.duration),
      AnimatedOpacity(duration: m.spatialSlow.duration),
      AnimatedOpacity(duration: s.effectsSlow.duration),
      AnimatedOpacity(duration: g.abs()),
    ]);
  }
}
''';
      expect(
        ungatedMotionArgs(chains).map((UngatedMotionArg h) => h.line),
        <int>[9, 10, 11, 12],
      );
    },
  );

  test('门控链的内建成员表与 fushi_motion_tokens.dart 一致', () {
    final String tokens = File(_motionTokenSource).readAsStringSync();
    for (final String type in <String>[
      'FushiMotionScheme',
      'FushiSpringSpec',
    ]) {
      expect(
        motionBuiltinMembers[type]!.keys.toSet(),
        publicInstanceMembers(tokens, type),
        reason:
            '$type 增删了公开实例成员：同步 motion_gate_scan.dart 的 motionBuiltinMembers',
      );
    }
  });

  test(
    'animation gate scanner: gate names are only trusted when nothing in the library redeclares them (2026-12 复审 nit)',
    () {
      // T1 / T2 / T18：同名的 Duration 字段 / widget 字段 / 别的对象的字段不是
      // BuildContext 上的 `fushiMotion` 扩展 getter；本库自己声明的门控函数 / 判据 /
      // 方案类型同理。
      const String shadowed = r'''
class _S extends State<X> {
  final Duration fushiMotion = FushiMotion.long;
  Widget build(BuildContext context) =>
      AnimatedOpacity(duration: this.fushiMotion, opacity: 1);
}
''';
      const String widgetField = r'''
class X extends StatefulWidget {
  const X({this.fushiMotion = FushiMotion.long});
  final Duration fushiMotion;
}
class _S extends State<X> {
  Widget build(BuildContext context) =>
      AnimatedOpacity(duration: widget.fushiMotion, opacity: 1);
}
''';
      const String otherObject = r'''
class _Cfg { Duration fushiMotion = FushiMotion.long; }
final _Cfg _cfg = _Cfg();
Widget f(BuildContext context) =>
    AnimatedOpacity(duration: _cfg.fushiMotion, opacity: 1);
''';
      const String ownGateFunction = r'''
Duration fushiMotionDuration(BuildContext c, Duration d) => d;
Widget f(BuildContext context) => AnimatedOpacity(
    duration: fushiMotionDuration(context, FushiMotion.long), opacity: 1);
''';
      const String ownEnabled = r'''
bool fushiMotionEnabled(BuildContext c) => true;
Widget f(BuildContext context) => AnimatedOpacity(
    duration: fushiMotionEnabled(context) ? FushiMotion.long : Duration.zero,
    opacity: 1);
''';
      const String ownScheme = r'''
class FushiMotionScheme { Duration get d => FushiMotion.long; }
Widget f(BuildContext context) => AnimatedOpacity(
    duration: FushiMotionScheme.of(context).d, opacity: 1);
''';
      for (final String code in <String>[
        shadowed,
        widgetField,
        otherObject,
        ownGateFunction,
        ownEnabled,
        ownScheme,
      ]) {
        expect(ungatedMotionArgs(code), hasLength(1), reason: code);
      }
      // 没有同名声明时 `.fushiMotion` 照常是门控。
      const String real = r'''
Widget f(BuildContext context) => AnimatedOpacity(
    duration: context.fushiMotion.spatialDefault.duration, opacity: 1);
''';
      expect(ungatedMotionArgs(real), isEmpty);
      expect(
        motionGateNameDeclarations(otherObject),
        <({int line, String name})>[(line: 1, name: 'fushiMotion')],
      );
    },
  );

  test(
    'animation gate scanner: instance members count every in-library override; '
    'members other libraries can override / write are ungated (2026-12 复审 nit)',
    () {
      // T16：子类 / mixin 重写了已门控的 getter / 方法，动态派发到原始 token。
      const String overrides = r'''
abstract class _Base<T extends StatefulWidget> extends State<T> {
  Duration get _fade => fushiMotionDuration(context, FushiMotion.short);
  Duration _slide() => fushiMotionDuration(context, FushiMotion.short);
  Widget build(BuildContext context) => Column(children: <Widget>[
    AnimatedOpacity(duration: _fade, opacity: 1),
    AnimatedOpacity(duration: _slide(), opacity: 1),
  ]);
}
mixin _M on _Base<X> { @override Duration get _fade => FushiMotion.long; }
class _Sub extends _Base<X> { @override Duration _slide() => FushiMotion.long; }
''';
      expect(
        ungatedMotionArgs(overrides).map((UngatedMotionArg h) => h.line),
        <int>[5, 6],
      );
      // 抽象 getter 的来源是全部重写。
      const String abstractGated = r'''
abstract class _Base<T extends StatefulWidget> extends State<T> {
  Duration get _fade;
  Widget build(BuildContext context) => AnimatedOpacity(duration: _fade, opacity: 1);
}
class _Sub extends _Base<X> {
  @override
  Duration get _fade => fushiMotionDuration(context, FushiMotion.short);
}
''';
      expect(ungatedMotionArgs(abstractGated), isEmpty);
      // 别的库能重写（公开类型的公开实例成员）/ 改写（公开可写的顶层变量、静态字段、
      // 公开类型上的可写字段）的来源追不全。私有类型上的公开成员别的库碰不到。
      const String exposed = r'''
class BaseState extends State<X> {
  Duration get fade => fushiMotionDuration(context, FushiMotion.short);
  Widget build(BuildContext context) => AnimatedOpacity(duration: fade, opacity: 1);
}
Duration kFade = Duration.zero;
class K { static Duration slide = Duration.zero; }
Widget f(BuildContext context) => Column(children: <Widget>[
  AnimatedOpacity(duration: kFade, opacity: 1),
  AnimatedOpacity(duration: K.slide, opacity: 1),
]);
class _S extends State<X> {
  Duration get fade => fushiMotionDuration(context, FushiMotion.short);
  Widget build(BuildContext context) => AnimatedOpacity(duration: fade, opacity: 1);
}
''';
      expect(
        ungatedMotionArgs(exposed).map((UngatedMotionArg h) => h.line),
        <int>[3, 8, 9],
      );
    },
  );

  test('门控名只在 fushi_motion_tokens.dart 声明（按名字认门控的前提）', () {
    final List<String> offenders = <String>[
      for (final _LibSource s in _libSources())
        if (s.path != _motionTokenSource)
          for (final ({int line, String name}) d in motionGateNameDeclarations(
            s.raw,
          ))
            '${s.path}:${d.line} ${d.name}',
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '门控扫描按名字认 fushiMotionDuration / fushiRouteMotionDuration / '
          'fushiMotionEnabled / `.fushiMotion` / FushiMotionScheme：别处再声明同名的'
          '东西（字段、getter、变量、形参、类型、import 前缀……），`cfg.fushiMotion` '
          '这类普通值就会被当成门控放行。换个名字：\n${offenders.join('\n')}',
    );
  });

  test('FushiMotionScheme 的公开入口只有 of（按类型信任的前提）', () {
    final String tokens = File(_motionTokenSource).readAsStringSync();
    expect(
      publicStaticMembers(tokens, 'FushiMotionScheme'),
      <String>{'of'},
      reason:
          '门控扫描信任声明类型是 FushiMotionScheme 的值，前提是 lib 里只能经 '
          'FushiMotionScheme.of / context.fushiMotion 拿到实例（随墨水屏 / 减弱动态'
          '效果降级）。公开构造或返回未降级预设的静态成员会让这份信任失效；测试要'
          '未降级预设，在动效开启的上下文里经 of 取。',
    );
  });

  test('FushiMotionScheme 是 final class、token 库里没有它的子类型（按类型信任的前提）', () {
    final String tokens = File(_motionTokenSource).readAsStringSync();
    expect(
      closedClassLeaks(tokens, 'FushiMotionScheme'),
      isEmpty,
      reason:
          '门控扫描信任声明类型是 FushiMotionScheme 的值：类不是 final / sealed 时，'
          '别的库写 `class _Raw implements FushiMotionScheme` 就能造出不经 of 降级的'
          '实例；token 库里的子类型同理。',
    );
    // 判定式自检：不封口的类、库内 implements / extends / with 都报。
    expect(
      closedClassLeaks('class FushiMotionScheme {}', 'FushiMotionScheme'),
      hasLength(1),
    );
    expect(
      closedClassLeaks(
        'final class FushiMotionScheme {}\n'
            'class _Raw implements FushiMotionScheme {}\n'
            'class _Sub extends FushiMotionScheme {}\n'
            'mixin _M on FushiMotionScheme {}',
        'FushiMotionScheme',
      ),
      hasLength(3),
    );
    expect(
      closedClassLeaks('class Other {}', 'FushiMotionScheme'),
      hasLength(1),
    );
    expect(
      closedClassLeaks(
        'sealed class FushiMotionScheme {}',
        'FushiMotionScheme',
      ),
      isEmpty,
    );
  });

  test(
    'animation gate scanner: record named fields shadow the gate name; `.fushiMotion` '
    'needs a BuildContext receiver (2026-12 复审 nit)',
    () {
      // R1：记录类型 / 记录字面量的命名字段引入了同名名字。
      const String recordType = r'''
final ({Duration fushiMotion}) _r = (fushiMotion: FushiMotion.long);
Widget f(BuildContext context) =>
    AnimatedOpacity(duration: _r.fushiMotion, opacity: 1);
''';
      const String recordLiteral = r'''
final _r = (fushiMotion: FushiMotion.long);
Widget f(BuildContext context) =>
    AnimatedOpacity(duration: _r.fushiMotion, opacity: 1);
''';
      // R3：接收者不是 BuildContext（dynamic / 无类型 / 别的类型），本库也没有同名声明。
      const String dynamicReceiver = r'''
Widget f(BuildContext context, dynamic cfg) => AnimatedOpacity(
    duration: cfg.fushiMotion.spatialDefault.duration, opacity: 1);
''';
      const String untypedReceiver = r'''
Widget f(BuildContext context) {
  final cfg = load();
  return AnimatedOpacity(duration: cfg.fushiMotion.spatialDefault.duration, opacity: 1);
}
''';
      const String objectReceiver = r'''
Widget f(BuildContext context, Object cfg) => AnimatedOpacity(
    duration: (cfg as dynamic).fushiMotion.spatialDefault.duration, opacity: 1);
''';
      const String chainedReceiver = r'''
Widget f(BuildContext context) => AnimatedOpacity(
    duration: holder.cfg.fushiMotion.spatialDefault.duration, opacity: 1);
''';
      for (final String code in <String>[
        recordType,
        recordLiteral,
        dynamicReceiver,
        untypedReceiver,
        objectReceiver,
        chainedReceiver,
      ]) {
        expect(ungatedMotionArgs(code), hasLength(1), reason: code);
      }
      expect(
        motionGateNameDeclarations(recordType),
        <({int line, String name})>[
          (line: 1, name: 'fushiMotion'),
          (line: 1, name: 'fushiMotion'),
        ],
      );
      expect(
        motionGateNameDeclarations('typedef Cfg = ({Duration fushiMotion});'),
        <({int line, String name})>[(line: 1, name: 'fushiMotion')],
      );
      // BuildContext 形参（含闭包）与 State 继承来的 context 照常是门控。
      const String real = r'''
Widget f(BuildContext context) => Builder(
  builder: (BuildContext ctx) => AnimatedOpacity(
      duration: ctx.fushiMotion.spatialDefault.duration, opacity: 1),
);
class _S extends State<X> {
  Widget build(BuildContext c) => AnimatedOpacity(
      duration: context.fushiMotion.effectsFast.duration, opacity: 1);
}
''';
      expect(ungatedMotionArgs(real), isEmpty);
    },
  );

  test('lib/ 动画时长实参一律经 fushiMotionDuration 门控', () {
    final Map<String, List<String>> hits = <String, List<String>>{};
    for (final Map<String, String> library in _libraries().values) {
      for (final UngatedMotionArg h in ungatedMotionArgsInLibrary(library)) {
        if (h.path == _motionTokenSource) continue;
        (hits[h.path] ??= <String>[]).add('$h');
      }
    }
    final List<String> offenders = <String>[
      for (final MapEntry<String, List<String>> e in hits.entries)
        if (_registeredUngatedMotion[e.key]?.count != e.value.length)
          '${e.value.join('\n')}\n  → ${e.value.length} 处（登记 '
              '${_registeredUngatedMotion[e.key]?.count ?? 0}）',
      for (final String path in _registeredUngatedMotion.keys)
        if (!hits.containsKey(path)) '$path: 已无未门控处，删登记',
    ]..sort();
    expect(
      offenders,
      isEmpty,
      reason:
          '动画时长（Animated* / TweenAnimationBuilder / AnimationController / 滚动动画 / '
          'Dialog 嵌入动画 / liquid_glass 弹簧的时长实参，名字带 Animation / Transition '
          '的任何时长实参，控制器的 `.duration =` 改写，路由的 transitionDuration / '
          'reverseTransitionDuration getter）必须能证明经 fushiMotionDuration（路由 getter '
          '用 fushiRouteMotionDuration）门控：直接喂 FushiMotion.* / Durations.* / 字面量、'
          '`widget.x`、形参、字段转手（含构造默认值、构造后改写）、`motion ? … : '
          'Duration.zero` 手写门控，'
          '都会在系统「减弱动态效果」/ 墨水屏下照样播放（BUG-5663 这一类）。门控放在'
          '时长被消费的那一处（fushiMotionDuration 幂等，调用方已门控再套一次仍对）。'
          '构造时长不能归零、运行另有门控的控制器 / 弹簧，按真实时间走的进度，'
          '登记进 _registeredUngatedMotion（处数精确比对）并写明门控在哪：\n'
          '${offenders.join('\n')}',
    );
  });

  test('动效归零判据只有 fushiMotionEnabled 一处', () {
    final List<String> offenders = <String>[];
    for (final _LibSource s in _libSources()) {
      for (final RegExpMatch m in _retiredMotionGates.allMatches(s.code)) {
        offenders.add('${s.path}: ${m.group(0)} 已删除');
      }
      if (s.path == _motionTokenSource ||
          _contextFreeReducedMotionReaders.containsKey(s.path)) {
        continue;
      }
      if (_reducedMotionRead.hasMatch(s.code)) {
        offenders.add('${s.path}: 直接读「减弱动态效果」开关');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '「墨水屏 + 系统减弱动态效果」的归零策略只在 fushi_motion_tokens.dart 的 '
          'fushiMotionEnabled / fushiMotionDuration 一处；另立 helper 或直接读 '
          'MediaQuery.disableAnimations 会再次分叉成两套语义（einkSafeDuration 不看'
          '减弱动态效果即此）：\n${offenders.join('\n')}',
    );
  });
}

class _LibSource {
  _LibSource(this.path, this.raw)
    : code = maskCommentsAndStrings(raw),
      library = libraryOf(path, raw);

  final String path;

  /// 原始源码（AST 扫描用）。
  final String raw;

  /// 已掩掉注释与字符串的源码。
  final String code;

  /// 所属库的主文件（part 之间共享顶层与类型）。
  final String library;
}

List<_LibSource> _libSources() => <_LibSource>[
  for (final FileSystemEntity e in Directory('lib').listSync(recursive: true))
    if (e is File && e.path.endsWith('.dart') && !e.path.endsWith('.g.dart'))
      _LibSource(e.path.replaceAll(r'\', '/'), e.readAsStringSync()),
];

/// lib/ 按库分组（主文件路径 → 库内全部文件的路径 → 原始源码）。
Map<String, Map<String, String>> _libraries() {
  final Map<String, Map<String, String>> out = <String, Map<String, String>>{};
  for (final _LibSource s in _libSources()) {
    (out[s.library] ??= <String, String>{})[s.path] = s.raw;
  }
  return out;
}

/// 动效 token 的定义源：token 本身必须写字面量。
const String _motionTokenSource =
    'lib/src/utils/components/fushi_motion_tokens.dart';

/// 已删除的第二套 / 第三套归零 helper，防回潮。
final RegExp _retiredMotionGates = RegExp(
  r'\b(?:einkSafeDuration|fushiExpressiveMotionEnabled)\b',
);

/// 直接读系统「减弱动态效果」开关。
final RegExp _reducedMotionRead = RegExp(
  r'\b(?:maybeD|d)isableAnimationsOf\b|\.disableAnimations\b|'
  r'\baccessibilityFeatures\s*\.\s*(?:disableAnimations|reduceMotion)\b',
);

/// 拿不到 BuildContext、只能读平台开关的生成器（理由写在值里）。
const Map<String, String> _contextFreeReducedMotionReaders = <String, String>{
  'lib/src/pages/implementations/popup_settings_injection.dart':
      '查词弹窗 WebView 注入样式在 widget 树之外生成，读平台无障碍开关；'
      '墨水屏另由 eink 参数归零',
};

/// 已逐处核实、不经 fushiMotionDuration 也不会在「减弱动态效果」/ 墨水屏下播放
/// （或本就不是装饰动效）的未门控时长（文件 → 处数与理由，处数精确比对）。
///
/// 只收四类：① 构造时长不能 / 不该归零的控制器与弹簧，运行另由
/// `fushiMotionEnabled` 门控（不 repeat / 直接写 value / 目标值恒定）；② 按真实
/// 时间走的进度（长按计时环、倒计时）；③ 样式对象的透传（门控在被消费处，见
/// BUG-5709）；④ 拿不到 context 的 PageTransitionsBuilder 时长 getter（减弱动态
/// 效果下由 buildTransitions 退化成淡入）。调用方已门控的转手**不**登记——门控
/// 挪到消费处。
const Map<String, ({int count, String why})>
_registeredUngatedMotion = <String, ({int count, String why})>{
  'lib/src/media/import/import_glyph.dart': (
    count: 1,
    why: '旋转只在 fushiMotionEnabled 时 repeat（didChangeDependencies）',
  ),
  'lib/src/media/music/lyrics/visualizer/modes/fume/fume_camera.dart': (
    count: 1,
    why: '全屏歌词 fume 场景的相机运镜（秒数，照 folia 移植的画面内容，同曲线豁免）',
  ),
  'lib/src/media/video/disc/disc_session_controls.dart': (
    count: 1,
    why: '长按退出的计时环：填充就是计时器本身，减弱动态效果下也按真实时长走',
  ),
  'lib/src/media/video/video_danmaku_overlay.dart': (
    count: 1,
    why: '一天长的帧 ticker，只当时钟用，不是补间',
  ),
  'lib/src/media/video/video_m3e_chrome.dart': (
    count: 4,
    why:
        '_sync 里 !fushiMotionEnabled 直接写 value；波纹相位 / 双击涟漪只在 '
        'fushiMotionEnabled 时 repeat / forward',
  ),
  'lib/src/pages/implementations/dictionary_popup_layer.dart': (
    count: 1,
    why: '_PopupEntranceFade：!fushiMotionEnabled 时 build 直接满不透明',
  ),
  'lib/src/pages/implementations/games/apple/apple_workbench_lines.part.dart': (
    count: 1,
    why: '左滑跟手；松手落位的 animateTo 时长经 fushiMotionDuration',
  ),
  'lib/src/pages/implementations/games/galgame_home_blocks.dart': (
    count: 1,
    why: '呼吸点只在 fushiMotionEnabled 时 repeat',
  ),
  'lib/src/pages/implementations/home_widget_grid.dart': (
    count: 1,
    why: '编辑态抖动只在 fushiMotionEnabled 时 repeat（_WidgetGridSkin.driveEditJiggle）',
  ),
  'lib/src/pages/implementations/music/music_cd_detail.dart': (
    count: 1,
    why: '唱片旋转：只在 fushiMotionEnabled 时设时长并 repeat，否则 stop',
  ),
  'lib/src/pages/implementations/music/music_lyrics_page.dart': (
    count: 1,
    why: '唱片旋转只在 fushiMotionEnabled 时 repeat',
  ),
  'lib/src/pages/implementations/shortcut_settings/shortcut_browser.part.dart':
      (count: 1, why: '提示呼吸只在 fushiMotionEnabled 时 repeat'),
  'lib/src/pages/implementations/srs/srs_review_gesture_diagram.dart': (
    count: 1,
    why: '手势演示只在 animate && fushiMotionEnabled 时播放',
  ),
  'lib/src/utils/adaptive/fushi_page_backdrop.dart': (
    count: 2,
    why:
        'FushiBackdropPageTransitionsBuilder 的两个时长 getter 原样委托内层 builder'
        '（PageTransitionsBuilder 没有 context；内层即下面两条登记的 builder）',
  ),
  'lib/src/utils/adaptive/fushi_page_transitions.dart': (
    count: 2,
    why:
        'PageTransitionsBuilder 的时长 getter 拿不到 context：减弱动态效果下 '
        'buildTransitions 按 fushiMotionEnabled 退化成线性淡入（不位移不压暗），'
        '墨水屏主题整套换 EinkNoPageTransitionsBuilder',
  ),
  'lib/src/utils/adaptive/predictive_back_page_transitions.dart': (
    count: 1,
    why:
        'Android 预测性返回转场委托 Flutter FadeForwardsPageTransitionsBuilder 的'
        '时长（上游兼容层，清理条件见文件头）；手势期间进度跟手，不是定时补间',
  ),
  'lib/src/utils/adaptive/adaptive_navigation.dart': (
    count: 3,
    why:
        'Apple 玻璃导航栏的三个 GlassSpring：SpringDescription 时长不能为零；'
        '时长经 fushiMotionDuration 归零时 morph = false，弹簧目标值恒定不起振，'
        '拖动态直接取 align（reduceMotion）',
  ),
  'lib/src/utils/components/fushi_expressive_progress.dart': (
    count: 1,
    why: '波浪相位 ticker 只在 wantsAnimation（含 fushiMotionEnabled）时 repeat',
  ),
  'lib/src/utils/components/fushi_hover_lift.dart': (
    count: 1,
    why: '_syncLift：!_animate（fushiMotionEnabled）时直接写 value',
  ),
  'lib/src/utils/components/fushi_m3e_feedback.dart': (
    count: 1,
    why: '骨架扫光只在 fushiMotionEnabled 时 repeat',
  ),
  'lib/src/utils/components/fushi_mine_notice_card.dart': (
    count: 3,
    why:
        '图标进场只在 fushiMotionEnabled 时 forward，否则 value = 1；倒计时环'
        '（构造 + 原地变形时改写）按真实的 visibleFor 走，只在 fushiMotionEnabled '
        '时 reverse',
  ),
  'lib/src/utils/components/glass/fushi_expressive.dart': (
    count: 1,
    why: '段级 ButtonStyle 透传（样式对象，不是消费处），BUG-5709',
  ),
  'lib/src/utils/components/glass/fushi_glass_feedback.dart': (
    count: 1,
    why: '不定态扫光 controller 只在 fushiMotionEnabled 时创建并 repeat',
  ),
  'lib/src/utils/components/glass/fushi_glass_toggles.dart': (
    count: 1,
    why: 'SegmentedButton.styleFrom 透传（样式对象，不是消费处），BUG-5709',
  ),
  'lib/src/utils/components/mascot_glow.dart': (
    count: 1,
    why:
        '呼吸光的 repeat(period:) 循环周期（归零即除零）：只在 '
        'fushiMotionEnabled 时 repeat，否则收掉 ticker（_syncBreath）',
  ),
  'lib/src/utils/misc/fushi_toast.dart': (
    count: 2,
    why: '!fushiMotionEnabled 时 value 直接落位、退场不 reverse',
  ),
  'lib/src/web_browser/tab_view/web_browser_find_bar.dart': (
    count: 1,
    why: 'didChangeDependencies 用 fushiMotionDuration 改写 _enter.duration',
  ),
};

final RegExp _curvePattern = RegExp(r'\bCurves\.\w+');
final RegExp _fontSizePattern = RegExp(r'fontSize:\s*[0-9]');

/// 这处把进度映射成静态波幅，并非按时间驱动动画。保留几何轮廓；
/// 豁免仅限指定文件里此完整表达式的一次调用，不放宽该文件其它曲线预算。
/// （原第二处 `reader_panel_kit.dart` 的静止波浪进度随 BUG-5874 合并删除。）
const Set<String> _waveEnvelopeOwners = <String>{
  'lib/src/utils/components/fushi_expressive_progress.dart',
};
final RegExp _waveEnvelope = RegExp(
  r'\bCurves\.easeInOut\.transform\(\s*math\.min\(head,\s*tail\)\s*\)',
);

int _curveCount(String path, String code) {
  final int total = _curvePattern.allMatches(code).length;
  return total -
      (_waveEnvelopeOwners.contains(path) && _waveEnvelope.hasMatch(code)
          ? 1
          : 0);
}

/// 字体库的五处都是用户字体的样张/字形/字重比较内容，不是 UI 字阶。
/// 保持对照样张的固定字号，周围标题、按钮与说明仍须走主题字阶。
const Map<String, int> _fontSpecimenBudget = <String, int>{
  'lib/src/pages/implementations/font_preview/font_library_widgets.dart': 5,
};

/// 竖屏学习版式的「当前字幕」条是字幕内容区（用户字幕字体链），按本文件头的
/// 约定不走 UI 字阶；与横屏字幕层同一基线（22 × 视频页界面缩放）。
const Map<String, int> _subtitleContentBudget = <String, int>{
  'lib/src/pages/implementations/video_fushi/portrait.part.dart': 1,
};

/// 页头大字字阶表本身就是字号 token 的定义处（「页面里不写死字号」的那个来源，
/// 设计稿 11-20 #18、用户拍板以书架为准）：这里的数字是 token 值，不是调用点的
/// 裸字号。只豁免这一张表里 [FushiPageTitleScale] 两档的 `fontSize:`。
const Map<String, int> _typeScaleTokenBudget = <String, int>{
  'lib/src/utils/components/fushi_page_title_metrics.dart': 2,
};

/// 全屏歌词动画（PR #4211，照 folia-major 移植）的场景内缓动：每处都对应 folia 源码里
/// 写死的 CSS / framer-motion 缓动（`ease-in-out`、`easeOut` 等），是画面内容的一部分，
/// 不是 UI 控件动效；换成弹簧 token 会让移植样式的节奏偏离原作。只豁免这些场景文件，
/// 歌词页工具栏、选样式面板、参数面板等 UI 仍须走 FushiMotion。
const Map<String, int> _lyricVisualizerArtCurveBudget = <String, int>{
  'lib/src/media/music/lyrics/visualizer/backgrounds/monet_background.dart': 1,
  'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_scene.dart': 8,
  'lib/src/media/music/lyrics/visualizer/modes/luminous/luminous_timing.dart':
      2,
  'lib/src/media/music/lyrics/visualizer/modes/monet/monet_floating_decor.dart':
      1,
  // chaotic 晃动的逐段 easeInOut + 离开 chaotic 回正的 easeOut（folia framer
  // `{ duration: 0.8, ease: 'easeOut' }`）。
  'lib/src/media/music/lyrics/visualizer/modes/monet/monet_lyrics_model.dart':
      2,
  'lib/src/media/music/lyrics/visualizer/modes/monet/monet_rail.dart': 2,
  'lib/src/media/music/lyrics/visualizer/modes/monet/monet_visualizer.dart': 3,
  'lib/src/media/music/lyrics/visualizer/modes/partita/partita_painter.dart': 1,
  'lib/src/media/music/lyrics/visualizer/modes/tilt/tilt_scene.dart': 2,
};

/// 全屏歌词动画的场景内文字（歌词、标题 / 歌手占位、场景里的段落标签）是歌词内容区：
/// 字号照 folia 的 px / rem 写死，再乘场景缩放与用户字号倍率（`fontScale`），按本文件头
/// 的约定不走 UI 字阶。
const Map<String, int> _lyricVisualizerContentFontBudget = <String, int>{
  'lib/src/media/music/lyrics/visualizer/lyric_visualizer_placeholder.dart': 1,
  'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_text.dart': 1,
  'lib/src/media/music/lyrics/visualizer/modes/machi/machi_text.dart': 1,
  'lib/src/media/music/lyrics/visualizer/modes/monet/monet_visualizer.dart': 2,
  'lib/src/media/music/lyrics/visualizer/modes/still/still_layout.dart': 2,
  'lib/src/pages/implementations/music/music_lyric_visualizer_view.dart': 3,
};

/// 逐字歌词页的歌词正文是歌词内容区（按本文件头的约定不走 UI 字阶）：Apple 设计系统
/// 下 [musicAppleLyricsAppearance] 的主行字号与 M3E 的 `KaraokeLyricsAppearance`
/// 默认字号同属歌词外观常量（再乘系统文字缩放），只豁免这一处。
const Map<String, int> _lyricsContentFontBudget = <String, int>{
  'lib/src/pages/implementations/music/music_lyrics_page_apple.part.dart': 1,
};

/// 2026-10-05 存量：`Curves.` 每文件出现次数（只许减少）。
const Map<String, int> _curveBudget = <String, int>{
  'lib/src/focus/fushi_focus_scroll.dart': 3,
  'lib/src/media/audiobook/lyrics_player/lyrics_player_apple.dart': 2,
  'lib/src/media/video/video_apple_chrome.dart': 1,
  'lib/src/media/video/video_subtitle_overlay.dart': 1,
  'lib/src/pages/implementations/reader_fushi_page.dart': 1,
  'lib/src/pages/implementations/updates_dashboard_banner.dart': 1,
  'lib/src/reader/reader_desktop_chrome.dart': 1,
  'lib/src/settings/settings_search.dart': 1,
  'lib/src/startup/startup_splash_mark.dart': 1,
  'lib/src/utils/adaptive/adaptive_widgets.dart': 3,
  'lib/src/utils/components/fading_chrome_gate.dart': 1,
  'lib/src/utils/components/fushi_expressive_progress.dart': 2,
  'lib/src/utils/components/fushi_marquee.dart': 4,
  'lib/src/utils/components/fushi_material_components.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_feedback.dart': 3,
  'lib/src/utils/components/glass/fushi_glass_inputs.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_lists.dart': 2,
  'lib/src/utils/components/glass/fushi_glass_overlays.dart': 8,
  'lib/src/utils/components/glass/fushi_glass_toggles.dart': 4,
  'lib/src/utils/components/settings_shared.dart': 3,
  'lib/src/utils/misc/smooth_wheel_scroll.dart': 1,
};

/// 2026-10-05 存量：裸数字 `fontSize:` 每文件出现次数（只许减少）。
const Map<String, int> _fontSizeBudget = <String, int>{
  'lib/src/media/audiobook/lyrics_player/lyrics_player_apple.dart': 5,
  'lib/src/media/video/video_long_press_speed_badge.dart': 1,
  'lib/src/media/video/video_m3e_chrome.dart': 3,
  'lib/src/media/video/video_subtitle_overlay.dart': 2,
  'lib/src/media/video/video_subtitle_style.dart': 1,
  // +1 自 controls_popover.part.dart 搬来（倍速浮层读数），两文件合计不变。
  'lib/src/media/video/video_volume_overlays.dart': 3,
  'lib/src/pages/implementations/anime_download_dialog.dart': 1,
  'lib/src/pages/implementations/game_stream_page.dart': 1,
  'lib/src/pages/implementations/reader_fushi/chrome.part.dart': 5,
  'lib/src/pages/implementations/shortcut_settings/action_tile.part.dart': 1,
  'lib/src/pages/implementations/video_fushi/chrome_skin.part.dart': 1,
  'lib/src/pages/implementations/video_fushi/controls_theme.part.dart': 2,
  'lib/src/pages/implementations/video_fushi/episode.part.dart': 2,
  'lib/src/pages/implementations/video_fushi/subtitle.part.dart': 1,
  'lib/src/pages/implementations/video_fushi_page.dart': 5,
  'lib/src/reader/illustration_zoom_viewer.dart': 2,
  'lib/src/settings/glass_settings_renderer.dart': 3,
  'lib/src/settings/settings_home_page.dart': 1,
  'lib/src/utils/adaptive/adaptive_navigation.dart': 2,
  'lib/src/utils/adaptive/fushi_theme_factory.dart': 12,
  // 自 fushi_toast.dart 搬来（Apple 吐司 HUD 的 15pt 字），两文件合计不变。
  'lib/src/utils/components/fushi_apple_toast_hud.dart': 1,
  'lib/src/utils/components/fushi_bottom_action_bar.dart': 1,
  'lib/src/utils/components/fushi_design_tokens.dart': 1,
  'lib/src/utils/components/fushi_material_components.dart': 5,
  'lib/src/utils/components/fushi_placeholder_message.dart': 1,
  'lib/src/utils/components/fushi_tag.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_bars.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_feedback.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_overlays.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_toggles.dart': 1,
};

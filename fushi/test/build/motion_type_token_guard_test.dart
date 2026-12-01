import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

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
/// `Duration(` 字面量（只从 FushiMotion / Durations / 具名常量取）；隐式动画、滚动
/// 动画、路由转场的时长实参一律经 `fushiMotionDuration` 门控（AnimationController
/// 逐文件登记运行门控）；归零判据只有 `fushiMotionEnabled` 一处（einkSafeDuration、
/// fushiExpressiveMotionEnabled 已删）。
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
      const String path = 'lib/src/reader/reader_panel_kit.dart';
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
    'duration literal scanner: animation args only, snackbar display time exempt',
    () {
      final String code = maskCommentsAndStrings(r'''
      AnimatedOpacity(duration: const Duration(milliseconds: 120));
      x.animateTo(1, duration: Duration(milliseconds: 200));
      fushiMotionDuration(context, const Duration(milliseconds: 180));
      FushiSnackBar(content: Text(m), duration: const Duration(seconds: 6));
      Timer(const Duration(seconds: 1), f);
      const Duration kNamed = Duration(milliseconds: 300);
      AnimatedSize(duration: fushiMotionDuration(context, FushiMotion.short));
    ''');
      expect(_durationLiteralOffsets(code), hasLength(3));
    },
  );

  test('lib/ 动画时长不写裸 Duration 字面量（用 FushiMotion / Durations token）', () {
    final List<String> offenders = <String>[];
    for (final _LibSource s in _libSources()) {
      if (s.path == _motionTokenSource) continue;
      for (final int at in _durationLiteralOffsets(s.code)) {
        final int line = '\n'.allMatches(s.code.substring(0, at)).length + 1;
        offenders.add('${s.path}:$line');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '动画时长（duration / reverseDuration / animationDuration / '
          'transitionDuration 实参，以及 fushiMotionDuration 的第二个参数）只从 '
          'token 取：FushiMotion.* / Durations.*（M3 官方档位）/ 组件文件里带文档的'
          '具名常量；要随墨水屏与「减弱动态效果」归零的补间一律包 '
          'fushiMotionDuration(context, …)。SnackBar 的展示时长不是动画，已豁免。'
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
    'animation gate scanner: raw token / literal / alias ungated, gate passes',
    () {
      final String code = maskCommentsAndStrings(r'''
      const Duration _kFade = Duration(milliseconds: 150);
      AnimatedOpacity(duration: FushiMotion.medium);
      AnimatedOpacity(duration: motion ? const Duration(milliseconds: 200) : Duration.zero);
      AnimatedScale(duration: _kFade);
      final Duration d = Durations.short3; x.animateTo(1, duration: d);
      RawDialogRoute(transitionDuration: on ? FushiMotion.long : Duration.zero);
      AnimationController(vsync: this, duration: FushiMotion.short);
      AnimatedOpacity(duration: fushiMotionDuration(context, FushiMotion.medium));
      AnimatedSize(duration: context.fushiMotion.spatialDefault.duration);
      AnimatedSwitcher(duration: _pressed ? Duration.zero : fushiMotionDuration(context, _kFade));
      FushiSnackBar(duration: const Duration(seconds: 4));
      Timer(FushiMotion.short, f);
      TweenAnimationBuilder<double>(duration: FushiMotion.medium);
    ''');
      final List<_UngatedArg> hits = _ungatedAnimationArgs(code);
      expect(hits.map((_UngatedArg h) => h.call).toList(), <String>[
        'AnimatedOpacity',
        'AnimatedOpacity',
        'AnimatedScale',
        'x.animateTo',
        'RawDialogRoute',
        'AnimationController',
        'TweenAnimationBuilder',
      ]);
    },
  );

  test('lib/ 动画时长实参一律经 fushiMotionDuration 门控', () {
    final List<String> offenders = <String>[];
    final Map<String, int> controllers = <String, int>{};
    for (final _LibSource s in _libSources()) {
      if (s.path == _motionTokenSource) continue;
      for (final _UngatedArg h in _ungatedAnimationArgs(s.code)) {
        if (h.call.split('.').last == 'AnimationController') {
          controllers[s.path] = (controllers[s.path] ?? 0) + 1;
          continue;
        }
        final int line = '\n'.allMatches(s.code.substring(0, h.offset)).length;
        offenders.add('${s.path}:${line + 1} ${h.call}（${h.why}）');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '隐式动画（Animated* / TweenAnimationBuilder / AnimatedSwitcher）、滚动动画'
          '（animateTo / ensureVisible / animateToPage）与路由转场的时长必须经 '
          'fushiMotionDuration(context, token) 或已门控的 context.fushiMotion.<token>'
          '.duration：直接喂 FushiMotion.* / Durations.* / 字面量（含经同文件常量、'
          '局部变量中转、`motion ? … : Duration.zero` 手写门控）都会在系统「减弱动态'
          '效果」下照样播放（BUG-5663 这一类）。命中：\n${offenders.join('\n')}',
    );
    final List<String> unregistered = <String>[
      for (final MapEntry<String, int> e in controllers.entries)
        if (_motionGatedControllers[e.key]?.count != e.value)
          '${e.key}: ${e.value} 处（登记 '
              '${_motionGatedControllers[e.key]?.count ?? 0}）',
      for (final String path in _motionGatedControllers.keys)
        if (!controllers.containsKey(path)) '$path: 已无未门控构造，删登记',
    ]..sort();
    expect(
      unregistered,
      isEmpty,
      reason:
          'AnimationController 在 initState 里建、拿不到 context，构造时长只能是原值；'
          '它的**运行**必须另由 fushiMotionEnabled 门控（不动效时 value 直接落位 / 不 '
          'repeat，或在 didChangeDependencies 里用 fushiMotionDuration 改写时长）。'
          '逐文件核实后登记进 _motionGatedControllers 并写明门控在哪：\n'
          '${unregistered.join('\n')}',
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
  _LibSource(this.path, this.code);

  final String path;

  /// 已掩掉注释与字符串的源码。
  final String code;
}

List<_LibSource> _libSources() => <_LibSource>[
  for (final FileSystemEntity e in Directory('lib').listSync(recursive: true))
    if (e is File && e.path.endsWith('.dart') && !e.path.endsWith('.g.dart'))
      _LibSource(
        e.path.replaceAll(r'\', '/'),
        maskCommentsAndStrings(e.readAsStringSync()),
      ),
];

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

/// 已核实运行另有门控的 AnimationController（文件 → 未经 fushiMotionDuration
/// 构造的处数与门控位置）。
const Map<String, ({int count, String gate})>
_motionGatedControllers = <String, ({int count, String gate})>{
  'lib/src/media/import/import_glyph.dart': (
    count: 1,
    gate: '旋转只在 fushiMotionEnabled 时 repeat（didChangeDependencies）',
  ),
  'lib/src/media/video/video_danmaku_overlay.dart': (
    count: 1,
    gate: '一天长的帧 ticker，只当时钟用，不是补间',
  ),
  'lib/src/media/video/video_m3e_chrome.dart': (
    count: 4,
    gate:
        '_sync 里 !fushiMotionEnabled 直接写 value；波纹相位 / 双击涟漪只在 '
        'fushiMotionEnabled 时 repeat / forward',
  ),
  'lib/src/pages/implementations/dictionary_popup_layer.dart': (
    count: 1,
    gate: '_PopupEntranceFade：!fushiMotionEnabled 时 build 直接满不透明',
  ),
  'lib/src/pages/implementations/games/apple/apple_workbench_lines.part.dart': (
    count: 1,
    gate: '左滑跟手；松手落位的 animateTo 时长经 fushiMotionDuration',
  ),
  'lib/src/pages/implementations/games/galgame_home_blocks.dart': (
    count: 1,
    gate: '呼吸点只在 fushiMotionEnabled 时 repeat',
  ),
  'lib/src/pages/implementations/home_widget_grid.dart': (
    count: 1,
    gate: '编辑态抖动只在 fushiMotionEnabled 时 repeat（_syncJiggle）',
  ),
  'lib/src/pages/implementations/music/music_lyrics_page.dart': (
    count: 1,
    gate: '唱片旋转只在 fushiMotionEnabled 时 repeat',
  ),
  'lib/src/pages/implementations/shortcut_settings/shortcut_browser.part.dart':
      (count: 1, gate: '提示呼吸只在 fushiMotionEnabled 时 repeat'),
  'lib/src/pages/implementations/srs/srs_review_gesture_diagram.dart': (
    count: 1,
    gate: '手势演示只在 animate && fushiMotionEnabled 时播放',
  ),
  'lib/src/reader/reader_floating_ball.dart': (
    count: 2,
    gate: '_applyMotion 按 fushiMotionEnabled 改写 duration / reverseDuration',
  ),
  'lib/src/utils/components/fushi_hover_lift.dart': (
    count: 1,
    gate: '_syncLift：!_animate（fushiMotionEnabled）时直接写 value',
  ),
  'lib/src/utils/components/fushi_mine_notice_card.dart': (
    count: 1,
    gate: '图标进场只在 fushiMotionEnabled 时 forward，否则 value = 1',
  ),
  'lib/src/utils/components/glass/fushi_glass_feedback.dart': (
    count: 1,
    gate: '不定态扫光 controller 只在 fushiMotionEnabled 时创建并 repeat',
  ),
  'lib/src/utils/components/glass/fushi_glass_lists.dart': (
    count: 1,
    gate: 'didChangeDependencies 起 _gateDurations 用 fushiMotionDuration 改写',
  ),
  'lib/src/utils/misc/fushi_toast.dart': (
    count: 2,
    gate: '!fushiMotionEnabled 时 value 直接落位、退场不 reverse',
  ),
  'lib/src/web_browser/tab_view/web_browser_find_bar.dart': (
    count: 1,
    gate: 'didChangeDependencies 用 fushiMotionDuration 改写 _enter.duration',
  ),
};

/// 吃时长实参的动画调用（隐式动画 / 补间 / 滚动动画 / 控制器）。
final RegExp _animationCall = RegExp(
  r'^(?:\w*Animated\w*|AnimationController|TweenAnimationBuilder|'
  r'animateTo|ensureVisible|animateToPage|nextPage|previousPage)$',
);
final RegExp _animationTimeArg = RegExp(
  r'\b(duration|reverseDuration|transitionDuration|reverseTransitionDuration)'
  r'\s*:',
);

/// 未经门控的原始时长来源：动效 token 与 M3 [Durations] 档位、`Duration(` 字面量。
final RegExp _rawMotionToken = RegExp(
  r'\b(?:FushiMotion\.(?:micro|short|medium|long|longReverse|staggerStep|'
  r'strokeSweepPerEm|ambientDrift|ambientSpin|ambientBreath|ambientBreathBusy|'
  r'ambientFrameInterval)|Durations\.\w+)\b',
);
final RegExp _rawDurationLiteral = RegExp(r'\bDuration\(');
final RegExp _durationDecl = RegExp(r'\bDuration\??\s+(\w+)\s*=(?!=)');
final RegExp _bareIdentifier = RegExp(r'(?<![\w.$])([A-Za-z_]\w*)(?![\w$(])');

class _UngatedArg {
  _UngatedArg(this.offset, this.call, this.why);

  final int offset;
  final String call;
  final String why;
}

/// [code]（已掩码）里动画时长实参没经 `fushiMotionDuration(` 门控的位置。
///
/// 值表达式里出现原始 token / 字面量即判未门控；表达式里的标识符若是同文件声明
/// 的 Duration（常量 / 字段 / 局部变量），顺着它的初始化式再判一层（防经别名绕过）。
/// `context.fushiMotion.<token>.duration` 本身已门控，不含原始 token，自然放行。
List<_UngatedArg> _ungatedAnimationArgs(String code) {
  final Map<String, String> decls = <String, String>{
    for (final RegExpMatch m in _durationDecl.allMatches(code))
      m.group(1)!: _argValue(code, m.end),
  };
  final List<_UngatedArg> out = <_UngatedArg>[];
  for (final RegExpMatch m in _animationTimeArg.allMatches(code)) {
    final String call = _enclosingCallName(code, m.start);
    final bool transition = m.group(1)!.contains('ransition');
    if (call.endsWith('SnackBar')) continue;
    if (!transition && !_animationCall.hasMatch(call.split('.').last)) {
      continue;
    }
    final String? why = _ungatedReason(_argValue(code, m.end), decls, 0);
    if (why != null) out.add(_UngatedArg(m.start, call, why));
  }
  return out;
}

String? _ungatedReason(String value, Map<String, String> decls, int depth) {
  if (value.contains('fushiMotionDuration(')) return null;
  if (_rawDurationLiteral.hasMatch(value)) return 'Duration 字面量';
  final RegExpMatch? token = _rawMotionToken.firstMatch(value);
  if (token != null) return token.group(0);
  if (depth >= 2) return null;
  for (final RegExpMatch m in _bareIdentifier.allMatches(value)) {
    final String? init = decls[m.group(1)!];
    if (init == null) continue;
    final String? why = _ungatedReason(init, decls, depth + 1);
    if (why != null) return '${m.group(1)} ← $why';
  }
  return null;
}

/// 从 [from] 起到同层 `,` / `;` / 闭括号为止的实参表达式。
String _argValue(String code, int from) {
  int depth = 0;
  for (int i = from; i < code.length; i++) {
    final String c = code[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) return code.substring(from, i);
      depth--;
    } else if ((c == ',' || c == ';') && depth == 0) {
      return code.substring(from, i);
    }
  }
  return code.substring(from);
}

final RegExp _durationLiteral = RegExp(
  r'\b(?:duration|reverseDuration|animationDuration|transitionDuration|'
  r'reverseTransitionDuration)\s*:\s*(?:const\s+)?Duration\(|'
  r'\bfushiMotionDuration\(\s*[\w.]+\s*,\s*(?:const\s+)?Duration\(',
);

/// [code]（已掩掉注释与字符串）里动画时长写成裸 `Duration(` 的位置。
/// 外层调用是 `…SnackBar(` 的展示时长不算动画，跳过。
List<int> _durationLiteralOffsets(String code) => <int>[
  for (final RegExpMatch m in _durationLiteral.allMatches(code))
    if (!_enclosingCallName(code, m.start).endsWith('SnackBar')) m.start,
];

final RegExp _trailingIdentifier = RegExp(r'([\w.]+)\s*(?:<[^()]*>)?\s*$');

/// [offset] 所在实参列表的调用名（向前找到未闭合的 `(`，取它前面的标识符）。
String _enclosingCallName(String code, int offset) {
  int depth = 0;
  for (int i = offset - 1; i >= 0; i--) {
    final String c = code[i];
    if (c == ')' || c == ']' || c == '}') {
      depth++;
    } else if (c == '(' || c == '[' || c == '{') {
      if (depth > 0) {
        depth--;
        continue;
      }
      if (c != '(') return '';
      final int from = i > 200 ? i - 200 : 0;
      return _trailingIdentifier
              .firstMatch(code.substring(from, i))
              ?.group(1) ??
          '';
    }
  }
  return '';
}

final RegExp _curvePattern = RegExp(r'\bCurves\.\w+');
final RegExp _fontSizePattern = RegExp(r'fontSize:\s*[0-9]');

/// 这两处把下载进度映射成静态波幅，并非按时间驱动动画。保留几何轮廓；
/// 豁免仅限指定文件里此完整表达式的一次调用，不放宽该文件其它曲线预算。
const Set<String> _waveEnvelopeOwners = <String>{
  'lib/src/reader/reader_panel_kit.dart',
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
  'lib/src/models/theme_notifier.dart': 12,
  'lib/src/pages/implementations/anime_download_dialog.dart': 1,
  'lib/src/pages/implementations/game_stream_page.dart': 1,
  'lib/src/pages/implementations/reader_fushi/chrome.part.dart': 5,
  'lib/src/pages/implementations/shortcut_settings/action_tile.part.dart': 1,
  'lib/src/pages/implementations/video_fushi/controls_theme.part.dart': 2,
  'lib/src/pages/implementations/video_fushi/episode.part.dart': 2,
  'lib/src/pages/implementations/video_fushi/subtitle.part.dart': 1,
  'lib/src/pages/implementations/video_fushi_page.dart': 7,
  'lib/src/reader/illustration_zoom_viewer.dart': 2,
  'lib/src/settings/glass_settings_renderer.dart': 3,
  'lib/src/settings/settings_home_page.dart': 1,
  'lib/src/utils/adaptive/adaptive_navigation.dart': 2,
  'lib/src/utils/components/fushi_bottom_action_bar.dart': 1,
  'lib/src/utils/components/fushi_design_tokens.dart': 1,
  'lib/src/utils/components/fushi_material_components.dart': 5,
  'lib/src/utils/components/fushi_placeholder_message.dart': 1,
  'lib/src/utils/components/fushi_tag.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_bars.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_feedback.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_overlays.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_toggles.dart': 1,
  'lib/src/utils/misc/fushi_toast.dart': 1,
};

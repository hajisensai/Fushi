import 'package:flutter_test/flutter_test.dart';

import '../../helpers/design_predicate_scan.dart';

// 外观只有两套：MD3（auto / material）与玻璃（Apple），唯一判据是
// `isGlassDesign` / `glassMaterialOf`，与宿主平台无关。隐藏的 Cupertino / macOS
// 设计系统删掉后，「按设计系统枚举选第三套外观」从类型上写不出来；剩下还能
// 绕开判据、按**平台**分出第三套外观的写法只有两类，这里用只减不增的棘轮
// 卡住（数量必须与允许表**相等**：多了即红，少了也红——把表改小）：
//
// 1. SDK 自带的平台分派入口：`X.adaptive(`、`showAdaptiveDialog`、
//    `showAdaptiveAboutDialog`、`AdaptiveTextSelectionToolbar`、`Icons.adaptive`。
//    它们按 `ThemeData.platform` 在 iOS / macOS 上换成 Cupertino 外观 / 路由。
// 2. 手写的平台分派：平台判据**选中**了 Apple 外观的控件——SDK / 玻璃包的
//    `Cupertino*` / `showCupertino*` / `Glass*` / `LiquidGlass*`，以及仓库自己的
//    Apple 外观控件类（从 lib 的 `class … extends …Widget` 声明求出：名字是
//    `Apple*` / `FushiGlass*` 的，加上声明在 Apple 版面文件里的任何控件类；
//    `AppleMusicNativeBridge` 这类同前缀的服务对象不算）。按「被平台选中的
//    Apple 控件构造处」计数。
//
//    Apple 版面的实现文件本身（`**/apple/**`、文件名带 `apple` 一词的）不数：
//    它们只在 `isGlassDesign` 为真时由分派点调进来，里面按平台 / 窗口宽度选的
//    是 macOS 档还是 iOS 档——同一套皮肤的两种形态，不是第三套外观。把它们的
//    控件从别处按平台挂出来，在挂的那一处照样数到。`**/glass/**` 不在此列：
//    那里是两套皮肤共用的包装层，MD3 分支也住在里面。
//
// 第 2 类的两个「认全」：
// - **平台判据**不是一份手写名单。种子是直接读平台的几种写法（`Platform.isX`、
//   `TargetPlatform.x`、`defaultTargetPlatform`、仓库自己的 `hostPlatform` /
//   `HostPlatform.x`、`Theme.of(context).platform`），再加上从种子出发求出的
//   传递闭包：任何顶层 / extension 的 `bool` 声明只要体里读了平台，它的名字
//   就是平台判据（`isIOSPlatform`、`isMacOSPlatform`、`isDesktopPlatform`……
//   以及以后任何人新包的一层）；文件内把平台判据存进 `bool` 变量 / getter 再用
//   的，变量名在该文件里同样算。正向的（`isIOS`）与反向的（`!isAndroid`、
//   `isAndroid ? M : Cupertino`）都是「按平台选」，所以不挑平台名。
// - **选中**按语法结构取（见 `governedRegions`）：`平台 ? a : b` 的两支、
//   `if (平台) { 好几条语句 }` 连同 else 链、整个 `switch (平台)`、`case 平台:`
//   的体，不靠字符数窗口。判据只当实参传给控件（`Foo(dense: 平台, child:
//   Bar())`）不算——那是调参数，不是选控件。
//
// 认不到的（要靠审查）：平台判据经构造参数 / 类字段跨文件传进来再分支；提前
// 返回（`if (平台) return A(); return CupertinoB();`）；拿平台判据当可见性实参
// （`Visibility(visible: 平台, child: CupertinoB())`）。
//
// 允许表里的每一处都是存量，理由写在表上；它们不是「可以照着再写一处」的先例。

/// 第 1 类：SDK 平台分派入口。`Fushi*` 自己的 `.adaptive` 命名构造器不算（它们
/// 内部若直通 SDK `.adaptive(`，会在那一行被数到）。
final RegExp _sdkDispatch = RegExp(
  r'(?<![\w.])(?!Fushi)[A-Z]\w*(?:<[^<>()]*>)?\.adaptive\('
  r'|\bshowAdaptive(?:About)?Dialog\b'
  r'|(?<!\w)AdaptiveTextSelectionToolbar\b'
  r'|\bIcons\.adaptive\b',
);

/// 直接读宿主平台的写法（种子）。
const String platformSeed =
    r'\bPlatform\.(?:is[A-Z]\w*|operatingSystem\w*)\b'
    r'|\bTargetPlatform\.\w+'
    r'|\bdefaultTargetPlatform\b'
    r'|\b[hH]ostPlatform\b'
    r'|\.platform\b(?!\s*[(<])';

/// 构造 / 调用的候选（第 1 组是类名或函数名）；是不是 Apple 外观由
/// [PlatformDispatchScan] 按名字判。`X.of(` / `X.maybeOf(` 是查继承节点，不是构造。
final RegExp _constructionCandidate = RegExp(
  r'(?<!\w)(_?[A-Z]\w*|showCupertino\w*)(?:\.(?!of\b|maybeOf\b)\w+)?'
  r'\s*(?:<[^<>()]*>)?\(',
);

/// SDK（cupertino）与玻璃包（liquid_glass_widgets）的 Apple 外观前缀。
final RegExp _sdkAppleLookName = RegExp(
  r'^(?:Cupertino|LiquidGlass|Glass|showCupertino)',
);

/// 控件类声明（第 1 组是类名，含私有的）。`Inherited*` 是数据节点，不是外观。
final RegExp _widgetClass = RegExp(
  r'\bclass\s+(_?[A-Z]\w*)(?:<[^{]*?>)?\s+extends\s+(?!Inherited)\w*Widget\b',
);

final RegExp _repoAppleLookName = RegExp(r'^_?(?:Apple|FushiGlass)[A-Z]');

/// Apple 版面的实现文件：`apple/` 目录下的，或文件名里 `apple` 是一个独立的词
/// （`apple_x.dart`、`x_apple.part.dart`、`video_apple_chrome.dart`）。
/// `apple_music` 是 Apple Music 这个服务的名字，不是皮肤。
final RegExp _appleSkinFile = RegExp(
  r'/apple/|(?:/|_)apple(?!_music)[_.][^/]*$',
);

bool isAppleSkinFile(String path) => _appleSkinFile.hasMatch(path);

/// 文件内的 `bool x = …` / `bool get x => …` / `bool x(…) => …`。
final RegExp _boolDeclaration = RegExp(r'\bbool\??\s+(?:get\s+)?(\w+)');

/// 第 1 类存量。
const Map<String, int> _allowedSdkDispatch = <String, int>{
  // 进度环包装层的原生回落：墨水屏 / year2023 / 外部 controller / 非 M3 时
  // `FushiCircularProgressIndicator.adaptive` 仍交给 SDK 平台分派。
  'lib/src/utils/components/glass/fushi_glass_feedback.dart': 1,
  // 日志上传隐私同意框用 `showAdaptiveDialog`：iOS / macOS 上是 Cupertino 的
  // 对话框路由与转场。改成 showAppDialog 会改用户可见行为，待拍板。
  'lib/src/utils/misc/log_uploader.dart': 1,
  // 文本选择工具条（长按 / 右键菜单）沿用 SDK 的平台原生工具条。
  'lib/src/pages/implementations/feedback/feedback_compose_page.dart': 1,
  'lib/src/utils/components/fushi_material_components.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_inputs.dart': 1,
};

/// 第 2 类存量。
const Map<String, int> _allowedPlatformAppleLook = <String, int>{
  // 文本选择手柄 / 工具条：非玻璃皮肤在 iOS 上套 CupertinoTheme 给手柄着色
  // （CupertinoTheme + CupertinoThemeData，2 处）；玻璃工具条按桌面 / 移动选
  // CupertinoDesktopTextSelectionToolbar 或 CupertinoTextSelectionToolbar 及
  // 各自的按钮（4 处，形态差异）。收成只按 isGlassDesign 分会改长按 / 右键菜单
  // 的样子，待拍板。
  'lib/src/utils/components/fushi_text_selection_controls.dart': 6,
  // 玻璃分支内部（外层 `if (isGlassDesign(context))`）：宽屏用 macOS 浮动
  // sheet（_AppleDesktopSheet），窄屏用 iOS 底部 sheet。
  'lib/src/utils/adaptive/adaptive_widgets.dart': 1,
  // 游戏串流只有 Windows 有：`Platform.isWindows && apple` 时挂 Apple 版的
  // 工具栏动作（_AppleStreamToolbarAction），皮肤仍由 `apple`（isGlassDesign）
  // 定，平台只管这个功能有没有。
  'lib/src/pages/implementations/galgame_home_page.dart': 1,
};

/// 全库扫一遍得到的两份名单：平台判据（种子 + 顶层 `bool` 声明的传递闭包）与
/// 仓库自己的 Apple 外观控件类（名字是 `Apple*` / `FushiGlass*` 的控件类，加上
/// 声明在 Apple 版面文件里的任何控件类）。
class PlatformDispatchScan {
  PlatformDispatchScan(MaskedSources sources)
    : platformPredicate = _platformPredicateOf(sources),
      repoAppleWidgets = <String>{
        for (final MapEntry<String, String> entry in sources.raw.entries)
          if (isAppleSkinFile(entry.key) ||
              entry.value.contains('Apple') ||
              entry.value.contains('FushiGlass'))
            for (final RegExpMatch match in _widgetClass.allMatches(
              sources.code(entry.key),
            ))
              if (isAppleSkinFile(entry.key) ||
                  _repoAppleLookName.hasMatch(match.group(1)!))
                match.group(1)!,
      };

  /// 正则源码。
  final String platformPredicate;
  final Set<String> repoAppleWidgets;

  static String _platformPredicateOf(MaskedSources sources) {
    final Set<String> derived = derivedPredicateNames(
      sources,
      seed: platformSeed,
      returnTypes: const <String>['bool'],
    );
    return derived.isEmpty
        ? platformSeed
        : '$platformSeed|\\b(?:${derived.join('|')})\\b';
  }

  bool _isAppleLook(String name) =>
      _sdkAppleLookName.hasMatch(name) || repoAppleWidgets.contains(name);
}

/// [code]（已遮蔽）里被平台判据选中的 Apple 控件构造处，每处一行说明
/// （`L行号 构造 ← L行号 判据`）。平台判据在 [scan] 的全库名单之外，再补上
/// 文件内的 `bool` 别名（`final bool ios = Platform.isIOS;`、
/// `bool get _apple => …`）。
List<String> platformSelectedAppleLook(String code, PlatformDispatchScan scan) {
  final List<RegExpMatch> uses = _constructionCandidate
      .allMatches(code)
      .where((RegExpMatch m) => scan._isAppleLook(m.group(1)!))
      .toList();
  if (uses.isEmpty) return const <String>[];
  final String platformPredicate = scan.platformPredicate;
  final Set<String> aliases = <String>{};
  RegExp predicate = RegExp(platformPredicate);
  while (true) {
    final int before = aliases.length;
    for (final RegExpMatch match in _boolDeclaration.allMatches(code)) {
      final String name = match.group(1)!;
      if (aliases.contains(name)) continue;
      final String? body = declarationBody(code, match.end);
      if (body != null && predicate.hasMatch(body)) aliases.add(name);
    }
    if (aliases.length == before) break;
    predicate = RegExp('$platformPredicate|\\b(?:${aliases.join('|')})\\b');
  }
  final List<RegExpMatch> triggers = predicate.allMatches(code).toList();
  final Map<int, String> triggerText = <int, String>{
    for (final RegExpMatch m in triggers) m.start: m[0]!,
  };
  final Map<int, String> useText = <int, String>{
    for (final RegExpMatch m in uses) m.start: m.group(1)!,
  };
  return <String>[
    for (final ({int use, int trigger}) hit in usesGovernedBy(
      code,
      triggers: <({int start, int end})>[
        for (final RegExpMatch m in triggers) (start: m.start, end: m.end),
      ],
      uses: useText.keys,
    ))
      'L${lineOf(code, hit.use)} ${useText[hit.use]} ← '
          'L${lineOf(code, hit.trigger)} ${triggerText[hit.trigger]}',
  ];
}

/// 单个文件的违规清单。在遮掉注释与字符串内容后的全文上计数——注释 / 字符串
/// 里的同名文本不算。
List<String> platformDispatchOffenders(
  String path,
  String code,
  PlatformDispatchScan scan,
) {
  final List<String> offenders = <String>[];
  final int sdk = _sdkDispatch.allMatches(code).length;
  final int allowedSdk = _allowedSdkDispatch[path] ?? 0;
  if (sdk != allowedSdk) {
    offenders.add(
      '$path: $sdk SDK platform-dispatch call(s), expected $allowedSdk'
      '${sdk > allowedSdk ? ' — 外观只按 isGlassDesign 分，不用 SDK 的平台分派' : ' — 减了就把允许表一起改小'}',
    );
  }
  final List<String> manual = isAppleSkinFile(path)
      ? const <String>[]
      : platformSelectedAppleLook(code, scan);
  final int allowedManual = _allowedPlatformAppleLook[path] ?? 0;
  if (manual.length != allowedManual) {
    offenders.add(
      '$path: ${manual.length} platform-selected Apple-look construction(s), '
      'expected $allowedManual'
      '${manual.length > allowedManual ? ' — Apple 外观的控件只在 isGlassDesign 分支里出现，不按平台选' : ' — 减了就把允许表一起改小'}'
      '${manual.map((String hit) => '\n    $hit').join()}',
    );
  }
  return offenders;
}

/// 自检用：把一段源码当成唯一的库文件扫。
List<String> _offendersIn(
  String source, {
  String path = 'lib/src/pages/some_page.dart',
  Map<String, String> otherFiles = const <String, String>{},
}) {
  final MaskedSources sources = MaskedSources(<String, String>{
    path: source,
    ...otherFiles,
  });
  return platformDispatchOffenders(
    path,
    sources.code(path),
    PlatformDispatchScan(sources),
  );
}

void main() {
  test('lib 里按平台分出第三套外观的写法只减不增', () {
    final MaskedSources sources = MaskedSources(readLibSources());
    final PlatformDispatchScan scan = PlatformDispatchScan(sources);
    final RegExp readsPlatform = RegExp(scan.platformPredicate);
    final List<String> offenders = <String>[];
    final Set<String> seen = <String>{};
    for (final MapEntry<String, String> entry in sources.raw.entries) {
      // 快路径：第 1 类离不开 `daptive`，第 2 类离不开平台判据（文件内别名也得
      // 先读一次平台），都没有的文件免掉整文件词法扫描。
      final String source = entry.value;
      if (!source.contains('daptive') && !readsPlatform.hasMatch(source)) {
        continue;
      }
      seen.add(entry.key);
      offenders.addAll(
        platformDispatchOffenders(entry.key, sources.code(entry.key), scan),
      );
    }
    for (final String path in <String>{
      ..._allowedSdkDispatch.keys,
      ..._allowedPlatformAppleLook.keys,
    }) {
      expect(seen, contains(path), reason: '允许表里的 $path 没扫到，表过期了');
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('仓库自己的平台判据、Apple 控件类是从源码推出来的，不是手写名单', () {
    final PlatformDispatchScan scan = PlatformDispatchScan(
      MaskedSources(readLibSources()),
    );
    final RegExp predicate = RegExp(scan.platformPredicate);
    for (final String name in <String>[
      'isIOSPlatform',
      'isMacOSPlatform',
      'isAndroidPlatform',
      'isDesktopPlatform',
      'isMobilePlatform',
      'hostPlatform.isIOS',
    ]) {
      expect(predicate.hasMatch(name), isTrue, reason: name);
    }
    expect(
      scan.repoAppleWidgets,
      containsAll(<String>['AppleCapsuleButton', 'AppleSectionHeader']),
    );
    expect(scan.repoAppleWidgets, isNot(contains('AppleMusicNativeBridge')));
  });

  group('守卫自检', () {
    test('注释和字符串里的同名文本不算', () {
      const String source = '''
Widget build(BuildContext context) {
  /* Switch.adaptive( */
  // Slider.adaptive(  showAdaptiveDialog(
  const String note = 'Platform.isIOS ? CupertinoSwitch() : Switch()';
  return const SizedBox();
}
''';
      expect(_offendersIn(source), isEmpty);
    });

    test('任何 SDK 类的 .adaptive( 都算，不限于列举过的那几个', () {
      for (final String source in <String>[
        'final Widget w = Switch.adaptive(value: v, onChanged: f);',
        'final Widget w = Radio<int>.adaptive(value: 1);',
        'final Widget w = Icon(Icons.adaptive.share);',
        'final Widget w = RefreshIndicator.adaptive(onRefresh: f, child: c);',
      ]) {
        expect(_offendersIn(source), isNotEmpty, reason: source);
      }
    });

    test('SDK 的自适应对话框 / 工具条入口算', () {
      for (final String source in <String>[
        'final bool? ok = await showAdaptiveDialog<bool>(context: c, builder: b);',
        'showAdaptiveAboutDialog(context: c);',
        'return AdaptiveTextSelectionToolbar.editableText(editableTextState: s);',
      ]) {
        expect(_offendersIn(source), isNotEmpty, reason: source);
      }
    });

    test('手写的平台 → Cupertino 分派算（三元、if、switch）', () {
      for (final String source in <String>[
        'final Widget w = Platform.isIOS ? CupertinoSwitch(value: v) : Switch(value: v);',
        '''
Widget build(BuildContext context) {
  if (Theme.of(context).platform == TargetPlatform.iOS) {
    return CupertinoSwitch(value: v, onChanged: f);
  }
  return Switch(value: v, onChanged: f);
}
''',
        '''
Widget build(BuildContext context) {
  switch (defaultTargetPlatform) {
    case TargetPlatform.macOS:
      return CupertinoButton.filled(onPressed: f, child: c);
    default:
      return FilledButton(onPressed: f, child: c);
  }
}
''',
        'final Future<void> r = Platform.isIOS ? showCupertinoDialog<void>(context: c, builder: b) : n;',
      ]) {
        expect(_offendersIn(source), isNotEmpty, reason: source);
      }
    });

    test('仓库自己的平台判据算：hostPlatform 与由它推出的顶层 getter / extension 成员', () {
      const Map<String, String> platformUtils = <String, String>{
        'lib/src/utils/misc/platform_utils.dart': '''
bool get isIOSPlatform => hostPlatform.isIOS;

bool get isMacOSPlatform => hostPlatform.isMacOS;

bool get isApplePlatform => isIOSPlatform || isMacOSPlatform;

extension HostLook on BuildContext {
  bool get onAppleHost => isApplePlatform;
}
''',
      };
      for (final String source in <String>[
        'final Widget w = isIOSPlatform ? CupertinoSwitch(value: v) : FushiSwitch(value: v);',
        'final Widget w = hostPlatform.isMacOS ? CupertinoButton(onPressed: f, child: c) : b;',
        'final Widget w = hostPlatform == HostPlatform.ios ? CupertinoSwitch(value: v) : b;',
        // 闭包是传递的：包了两层、三层的判据同样认得。
        'final Widget w = isApplePlatform ? CupertinoSwitch(value: v) : b;',
        'final Widget w = context.onAppleHost ? CupertinoSwitch(value: v) : b;',
      ]) {
        expect(
          _offendersIn(source, otherFiles: platformUtils),
          isNotEmpty,
          reason: source,
        );
      }
    });

    test('反向的平台判断（非 Android → Cupertino）算', () {
      for (final String source in <String>[
        'final Widget w = Platform.isAndroid ? Switch(value: v) : CupertinoSwitch(value: v);',
        '''
Widget build(BuildContext context) {
  if (!Platform.isAndroid) return CupertinoSwitch(value: v, onChanged: f);
  return Switch(value: v, onChanged: f);
}
''',
      ]) {
        expect(_offendersIn(source), isNotEmpty, reason: source);
      }
    });

    test('平台判断先存进变量 / getter 再用算', () {
      for (final String source in <String>[
        '''
Widget build(BuildContext context) {
  final bool ios = Platform.isIOS;
  final Widget header = buildHeader();
  if (ios) return CupertinoSwitch(value: v, onChanged: f);
  return Switch(value: v, onChanged: f);
}
''',
        '''
class _S extends State<W> {
  bool get _apple => Platform.isIOS || Platform.isMacOS;
  bool get _useNative => _apple && widget.native;

  Widget build(BuildContext context) =>
      _useNative ? CupertinoSwitch(value: v, onChanged: f) : fallback;
}
''',
      ]) {
        expect(_offendersIn(source), isNotEmpty, reason: source);
      }
    });

    test('if 块里隔着别的语句、else 支、case 体里的构造都算', () {
      for (final String source in <String>[
        '''
Widget build(BuildContext context) {
  if (Platform.isIOS) {
    final double inset = insetOf(context);
    log('ios');
    return CupertinoSwitch(value: v, onChanged: f);
  }
  return Switch(value: v, onChanged: f);
}
''',
        '''
Widget build(BuildContext context) {
  if (Platform.isAndroid) {
    return Switch(value: v, onChanged: f);
  } else {
    prepare();
    return CupertinoSwitch(value: v, onChanged: f);
  }
}
''',
        '''
Widget build(BuildContext context) {
  if (Platform.isAndroid)
    return Switch(value: v, onChanged: f);
  else
    return CupertinoSwitch(value: v, onChanged: f);
}
''',
        '''
Widget build(BuildContext context) {
  switch (platform) {
    case TargetPlatform.iOS:
      prepare();
      return CupertinoSwitch(value: v, onChanged: f);
    default:
      return Switch(value: v, onChanged: f);
  }
}
''',
      ]) {
        expect(_offendersIn(source), isNotEmpty, reason: source);
      }
    });

    test('按平台选玻璃 / 仓库自己的 Apple 控件同样算，不只是 Cupertino 前缀', () {
      const Map<String, String> components = <String, String>{
        'lib/src/utils/components/apple/apple_capsule_button.dart': '''
class AppleCapsuleButton extends StatelessWidget {
  const AppleCapsuleButton({super.key});
}

class FushiGlassSwitch extends StatefulWidget {
  const FushiGlassSwitch({super.key});
}
''',
      };
      for (final String source in <String>[
        'final Widget w = Platform.isIOS ? GlassButton(onTap: f) : b;',
        'final Widget w = Platform.isMacOS ? FushiGlassSwitch(value: v) : b;',
        'final Widget w = Platform.isIOS ? AppleCapsuleButton(onPressed: f) : b;',
        'final Widget w = Platform.isIOS ? const AppleCapsuleButton() : b;',
      ]) {
        expect(
          _offendersIn(source, otherFiles: components),
          isNotEmpty,
          reason: source,
        );
      }
    });

    test('Apple 版面文件里选 macOS 档 / iOS 档不算，从别处按平台挂它的控件算', () {
      const String appleLayout = 'lib/src/pages/discovery/apple/shelf.dart';
      const String layoutSource = '''
class DiscoveryShelfMac extends StatelessWidget {
  const DiscoveryShelfMac({super.key});
}

Widget shelf(BuildContext context) {
  final bool mac = Theme.of(context).platform == TargetPlatform.macOS;
  return mac ? const DiscoveryShelfMac() : CupertinoListSection(children: c);
}
''';
      expect(isAppleSkinFile(appleLayout), isTrue);
      expect(_offendersIn(layoutSource, path: appleLayout), isEmpty);
      // 同一段代码写在功能页里就是按平台选外观。
      expect(_offendersIn(layoutSource), isNotEmpty);
      // 皮肤文件里声明的控件不叫 Apple* 也认得：从功能页按平台挂出来即数到。
      expect(
        _offendersIn(
          'final Widget w = Platform.isMacOS ? const DiscoveryShelfMac() : b;',
          otherFiles: <String, String>{appleLayout: layoutSource},
        ),
        isNotEmpty,
      );
      for (final String path in <String>[
        'lib/src/utils/components/apple/apple_shelf.dart',
        'lib/src/utils/components/fushi_now_playing_bar_apple.part.dart',
        'lib/src/media/video/video_apple_chrome.dart',
        'lib/src/pages/implementations/music/apple/apple_music_list_layout.dart',
      ]) {
        expect(isAppleSkinFile(path), isTrue, reason: path);
      }
      for (final String path in <String>[
        'lib/src/pages/some_page.dart',
        // Apple Music 是服务名，不是皮肤。
        'lib/src/media/music/apple_music/apple_music_bridge.dart',
        'lib/src/pages/implementations/music/music_apple_music_pages.dart',
        // 两套皮肤共用的包装层，MD3 分支也在里面。
        'lib/src/utils/components/glass/fushi_glass_bars.dart',
        'lib/src/utils/components/fushi_material_components.dart',
      ]) {
        expect(isAppleSkinFile(path), isFalse, reason: path);
      }
    });

    test('判据名字出现在自己的声明处不算在选别的东西', () {
      const String source = '''
class _S extends State<W> {
  bool _desktopOnly(Layout layout) {
    if (!Platform.isWindows) return false;
    return layout.wide;
  }

  Widget header() => CupertinoNavigationBar(middle: title);

  Widget body() => _desktopOnly(layout) ? wide : narrow;
}
''';
      expect(_offendersIn(source), isEmpty);
    });

    test('同前缀的服务对象、给控件调参数的平台判断不算', () {
      const Map<String, String> services = <String, String>{
        'lib/src/media/music/apple_music/apple_music_bridge.dart': '''
class AppleMusicNativeBridge implements AppleMusicBridge {}

class AppleSidebarScope extends InheritedWidget {}
''',
      };
      const String source = '''
AppleMusicBridge bridge() =>
    Platform.isIOS ? AppleMusicNativeBridge() : AppleMusicWebBridge();

Widget build(BuildContext context) {
  final bool mac = Theme.of(context).platform == TargetPlatform.macOS;
  final Object? scope = mac ? AppleSidebarScope.maybeOf(context) : null;
  return CupertinoTheme(
    data: CupertinoThemeData(textTheme: style(size: mac ? 15 : 21)),
    child: CupertinoDatePicker(dense: mac, onDateTimeChanged: f),
  );
}
''';
      expect(_offendersIn(source, otherFiles: services), isEmpty);
    });

    test('Fushi 包装层自己的 .adaptive 构造器、玻璃分支里的 Cupertino 控件不算', () {
      const String source = '''
Widget build(BuildContext context) {
  if (isGlassDesign(context)) {
    return CupertinoSwitch(value: v, onChanged: f);
  }
  return const FushiCircularProgressIndicator.adaptive(strokeWidth: 2);
}

bool get desktop => Platform.isMacOS;
''';
      expect(_offendersIn(source), isEmpty);
    });

    test('前一条语句 / 前一个 if 块里的构造不算进后面的平台判断', () {
      const String source = '''
Widget build(BuildContext context) {
  if (isGlassDesign(context)) {
    return CupertinoSwitch(value: v, onChanged: f);
  }
  final Widget glass = CupertinoButton(onPressed: f, child: c);
  final double gap = Platform.isMacOS ? 8 : 12;
  return Padding(padding: EdgeInsets.all(gap), child: glass);
}
''';
      expect(_offendersIn(source), isEmpty);
    });

    test('允许表里的文件多写一处也红', () {
      const String source = '''
final Widget a = CircularProgressIndicator.adaptive();
final Widget b = Switch.adaptive(value: v, onChanged: f);
''';
      expect(
        _offendersIn(
          source,
          path: 'lib/src/utils/components/glass/fushi_glass_feedback.dart',
        ),
        isNotEmpty,
      );
    });

    test('允许表里的文件删掉存量后也红，逼着把表改小', () {
      expect(
        _offendersIn(
          'void f() {}',
          path: 'lib/src/utils/misc/log_uploader.dart',
        ),
        isNotEmpty,
      );
    });
  });
}

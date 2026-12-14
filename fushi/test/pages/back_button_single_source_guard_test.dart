import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 拍板项 2NHqfoODxG「各界面按钮位置不一致（原盘菜单 vs 合集菜单）」：返回键 / 顶栏
/// 在各页各写一份，图标（`Icons.arrow_back` vs `FushiIcons.back`）、文案
/// （`t.back` vs `MaterialLocalizations`）、显隐判据（`Navigator.canPop()` vs
/// `ModalRoute.isFirst` vs `fushiRouteImpliesBack`）都各自漂移。
///
/// 收敛后：
/// 1. 顶栏 / 悬浮条 leading 的返回键只经 `fushiBackToolbarItem` /
///    `fushiRouteBackLeading` 构造（`fushi_floating_toolbar.dart`），页面不再手写
///    `FushiToolbarItem(icon: FushiIcons.back, …)`；
/// 2. 「返回」语义的图标一律 `FushiIcons.back`，不再用 `Icons.arrow_back`。
///    `Icons.arrow_back` 只在语义不是「返回上一页」的方向箭头里允许（见 `allowed`）；
/// 3. 页头 leading 的返回键走 `FushiRouteBackButton`：不用裸 Material `BackButton`，
///    也不手抄它的 M3E 分支（`FushiPageChromeCircle` 包一枚返回图标按钮）。
///
/// 只扫代码，不扫注释：注释里提到旧写法（如 `fushi_icons.g.dart` 的「取代
/// Icons.arrow_back」）不是违规。
void main() {
  final Directory lib = Directory('lib/src');
  final List<({String path, String code})> sources =
      <({String path, String code})>[
        for (final FileSystemEntity e in lib.listSync(recursive: true))
          if (e is File && e.path.endsWith('.dart'))
            (
              path: e.path.replaceAll('\\', '/'),
              code: _stripComments(e.readAsStringSync()),
            ),
      ];

  List<String> offenders(
    RegExp pattern, {
    Set<String> allowed = const <String>{},
  }) => <String>[
    for (final ({String path, String code}) s in sources)
      if (!allowed.any(s.path.endsWith) && pattern.hasMatch(s.code)) s.path,
  ];

  test('顶栏返回键只经共享构造器，页面不手写 FushiToolbarItem(icon: back)', () {
    // 取每个 `FushiToolbarItem(` 之后的**第一个** `icon:`（不越过下一个
    // FushiToolbarItem、不越过语句结束），参数顺序 / key 写法都不影响命中。
    final RegExp handRolled = RegExp(
      r'FushiToolbarItem\((?:(?!\bicon:|FushiToolbarItem\()[^;])*\bicon:\s*'
      r'(?:FushiIcons\.back\b|_videoControlItemIcon\(VideoControlItem\.back\))',
    );
    expect(
      offenders(
        handRolled,
        allowed: const <String>{'utils/components/fushi_floating_toolbar.dart'},
      ),
      isEmpty,
      reason: '顶栏返回键改用 fushiBackToolbarItem / fushiRouteBackLeading',
    );
  });

  test('「返回」图标统一 FushiIcons.back，不用 Icons.arrow_back', () {
    // 方向箭头 / 查词历史回退不是「返回上一页」，沿用 Material 字形。
    expect(
      offenders(
        RegExp(r'Icons\.arrow_back\b'),
        allowed: const <String>{
          'pages/implementations/dictionary_popup_layer.dart',
          'media/manga/reader/page/manga_reader_chrome_layer.dart',
        },
      ),
      isEmpty,
      reason: '返回键图标用 FushiIcons.back',
    );
  });

  test('页头 leading 的返回键走 FushiRouteBackButton，不用裸 BackButton / 手抄胶囊', () {
    const Set<String> owner = <String>{
      'utils/components/glass/fushi_glass_bars.dart',
    };
    // 裸 BackButton 是 Material 原生箭头，与页头统一的悬浮圆胶囊返回键位置 / 形状不一致。
    expect(
      offenders(RegExp(r'(?<![A-Za-z])BackButton\('), allowed: owner),
      isEmpty,
      reason: '页头返回键改用 FushiRouteBackButton',
    );
    // 手抄 FushiRouteBackButton 的 M3E 分支（圆胶囊里放一枚返回图标按钮）。
    expect(
      offenders(
        RegExp(
          r'FushiPageChromeCircle\(\s*child:\s*FushiIconButton(?:Control)?\('
          r'(?:(?!\bicon:)[^;])*\bicon:\s*(?:const\s+)?(?:FushiIcon\(|Icon\()?'
          r'FushiIcons\.back\b',
        ),
        allowed: owner,
      ),
      isEmpty,
      reason: '页头返回键改用 FushiRouteBackButton',
    );
  });
}

/// 去掉 `/* … */` 与 `//` 注释（含 `///` 文档注释），只留代码。字符串里的 `//`
/// 会被一并截掉——只可能少报，不会多报。
String _stripComments(String source) => source
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .replaceAll(RegExp(r'//[^\n]*'), '');

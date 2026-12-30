// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/menu_press_hold_scan.dart';
import '../helpers/source_corpus.dart';

/// 「按住即开」的对齐守卫：点按会弹菜单 / 锚定面板的控件，触摸按住也要立刻展开
/// （iOS 26 起系统菜单的手感），手指不抬滑到某项松开即选。没接的按钮长按只会震动
/// 并弹出名称提示。
///
/// 逐个控件判（扫描规则见 [scanMenuTapSites]），不按文件判：同一个文件里已经有一颗接了，
/// 另一颗漏掉照样要红。
///
/// 点按打开菜单、但不该按住即开的 `路径 → 打开菜单的函数` → 理由。
const Map<String, String> _exempt = <String, String>{
  'lib/src/pages/implementations/dictionary_popup_webview.dart → showDictionaryPopupMiningTargetMenu':
      '按钮画在弹窗网页里（词头行 / 「⋯」），这里只是网页点按回传，没有可接手势的 Flutter 控件',
  'lib/src/controls/control_layout_zone_editor_kit.dart → onChipActivate':
      '布局编辑器的按钮块触摸长按是拖动换位，菜单只由点按打开',
  'lib/src/media/download_tasks/apple/apple_download_task_browser.dart → _appleOnMenu':
      '选完「⋯」菜单里的一项之后打开的第二层，「⋯」自己已经按住即开',
  'lib/src/pages/implementations/reader_fushi/lyrics.part.dart → _showLyricsSpeedPanel':
      '歌词页「⋯」菜单里的一项，选中后才打开面板',
  'lib/src/pages/implementations/reader_fushi/lyrics.part.dart → _showLyricsTypographyPanel':
      '歌词页「⋯」菜单里的一项，选中后才打开面板',
  'lib/src/pages/implementations/reader_fushi/lyrics.part.dart → _showLyricsAvSyncPanel':
      '歌词页「⋯」菜单里的一项，选中后才打开面板',
  'lib/src/pages/implementations/reader_fushi/lyrics.part.dart → _showAudiobookVolume':
      '歌词页「⋯」菜单里的一项，选中后才打开面板',
};

const String _howToFix =
    '点按打开菜单 / 锚定面板的控件，触摸按住也要立刻展开：\n'
    '- 触发按钮是 FushiIconButton / AppleMusicListRow：加 `opensMenu: true`；\n'
    '- 其它控件：外包 `FushiMenuPressHold(onOpen: <与点按同一个动作>, child: 控件)`，'
    '控件禁用、或此刻点按不弹菜单时 onOpen 传 null'
    '（package:fushi/src/utils/components/glass/fushi_menu_finger.dart）；\n'
    '- 能用 FushiPopupMenuButton / FushiOverflowMenu / FushiMenuAnchor 就直接用，'
    '它们自带；\n'
    '- 确实不该接（长按是拖动，或是菜单里的一项）：登记到 _exempt 并写理由。';

String _keyOf(MenuTapSite site) => '${site.path} → ${site.opener}';

void main() {
  late final List<MenuTapSite> sites = scanMenuTapSites(
    dartSourcesUnder('lib'),
  );

  test('点按打开菜单的控件都接了按住即开', () {
    expect(
      sites.where((MenuTapSite s) => s.held),
      hasLength(greaterThan(30)),
      reason: '扫描面空了：菜单入口改名要同步 kMenuOpeners',
    );
    final List<String> missing = <String>[
      for (final MenuTapSite s in sites)
        if (!s.held && !_exempt.containsKey(_keyOf(s))) '$s',
    ];
    expect(missing, isEmpty, reason: '$_howToFix\n\n${missing.join('\n')}');
  });

  test('登记项只减不增：已经不需要的条目要删', () {
    final Set<String> needed = <String>{
      for (final MenuTapSite s in sites)
        if (!s.held) _keyOf(s),
    };
    expect(
      _exempt.keys.where((String key) => !needed.contains(key)),
      isEmpty,
      reason: '这些条目已经接上或不再打开菜单，从 _exempt 删掉',
    );
  });

  group('扫描', () {
    List<String> scan(String source) {
      final Directory dir = Directory.systemTemp.createTempSync('menu-hold');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/a.dart').writeAsStringSync(source);
      return <String>[
        for (final MenuTapSite s in scanMenuTapSites(
          dartSourcesUnder(dir.path),
        ))
          '${s.widget} ${s.opener} ${s.held}',
      ];
    }

    test('同一个文件里接了一颗，另一颗漏掉仍判出来', () {
      expect(
        scan('''
class A {
  void _open() => showFushiMenu(context: c);
  void _other() => showFushiMenu(context: c);
  Widget build() => Column(children: [
    FushiMenuPressHold(onOpen: _open, child: Button(onTap: _open)),
    Button(onTap: _other),
  ]);
}
'''),
        <String>['Button _open true', 'Button _other false'],
      );
    });

    test('经构造参数传进别的控件，看那个控件自己接没接', () {
      expect(
        scan('''
class Page {
  void _open() => Navigator.push(FushiAnchoredPopoverRoute(builder: b));
  Widget build() => Bar(onMore: _open);
}
class Bar extends StatefulWidget {
  final VoidCallback onMore;
}
class _BarState extends State<Bar> {
  Widget build(BuildContext context) => Button(onPressed: widget.onMore);
}
'''),
        <String>['Button onMore false'],
      );
    });

    test('本仓控件自己把点按接成按住即开', () {
      expect(
        scan('''
class MoreButton {
  final VoidCallback onTap;
  Widget build() {
    final VoidCallback open = () => onTap();
    return FushiMenuPressHold(onOpen: open, child: Ink(onTap: open));
  }
}
class Page {
  Widget build() => MoreButton(onTap: () => showFushiMenu(context: c));
}
'''),
        <String>['MoreButton showFushiMenu true'],
      );
    });

    test('opensMenu 决定接不接的控件，没写 opensMenu 就算漏', () {
      expect(
        scan('''
class Row {
  final VoidCallback onTap;
  final bool opensMenu;
  Widget build() =>
      FushiMenuPressHold(onOpen: opensMenu ? onTap : null, child: x);
}
class Page {
  void _open() => showFushiMenu(context: c);
  Widget a() => Row(onTap: _open);
  Widget b() => Row(onTap: _open, opensMenu: true);
}
'''),
        <String>['Row _open false', 'Row _open true'],
      );
    });

    test('把自己的 opensMenu 转给里层控件的，没写 opensMenu 就算漏', () {
      expect(
        scan('''
class Action {
  final VoidCallback onPressed;
  final bool opensMenu;
  Widget toButton() => Inner(onPressed: onPressed, opensMenu: opensMenu);
}
class Page {
  void _open() => showFushiMenu(context: c);
  Action a() => Action(onPressed: _open);
  Action b() => Action(onPressed: _open, opensMenu: true);
}
'''),
        <String>['Action _open false', 'Action _open true'],
      );
    });

    test('声明、注释、字符串与打开别的东西都不算', () {
      expect(
        scan('''
// showFushiMenu(
const String hint = 'showFushiMenu(';
class A {
  void _close() {}
  Widget build() => Button(onTap: _close);
}
'''),
        isEmpty,
      );
    });
  });
}

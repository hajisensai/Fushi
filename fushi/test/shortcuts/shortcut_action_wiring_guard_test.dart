import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';

/// BUG-264 — 「快捷键设置每个选项是否都生效」审计守卫。
///
/// 用户报「感觉有好几个选项的按钮不生效」。根因审计结论：源码层每个
/// [ShortcutAction] 都有 ① 平台默认绑定、② 设置页本地化标签、③ 至少一个执行体
/// 引用——没有完全孤立的「死项」。剩余「按了没反应」属**按表面的派发门控**
/// （如阅读器查词动作门控在实验性焦点导航开关、视频动作门控在沉浸锁定态），
/// 其执行体在被其它车道占用的巨文件里（reader/video），列为 gated 跟进。
///
/// 本守卫把「可配置即必须可执行」钉成不可回退的不变式：任何新增 [ShortcutAction]
/// 若忘了在某平台默认表里登记，或在所有页面/媒体执行体里都没有派发引用，
/// 即红——杜绝「设置里能配、按了没反应」这一整类死项再次出现。
void main() {
  test('每个 ShortcutAction 三平台默认表都有条目（可配置项必有默认绑定）', () {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.android,
    ]) {
      final Map<ShortcutAction, dynamic> map = ShortcutDefaults.forPlatform(
        platform,
      );
      for (final ShortcutAction action in ShortcutAction.values) {
        expect(
          map.containsKey(action),
          isTrue,
          reason: '$platform 默认表缺少 ${action.key} —— 设置页会显示但没有默认绑定',
        );
      }
    }
  });

  test('每个 ShortcutAction 至少被一个执行体文件按枚举名派发引用（非死项）', () {
    // 执行体所在文件（按表面分派 ShortcutAction → 具体行为）。新增执行表面时
    // 在此登记；任何 action 若在这些文件里都没出现，即「配了不执行」的死项。
    const List<String> executorFiles = <String>[
      'lib/src/pages/implementations/reader_fushi_page.dart',
      'lib/src/pages/implementations/reader_fushi/caret.part.dart',
      'lib/src/pages/implementations/home_page.dart',
      'lib/src/media/video/video_player_shortcuts.dart',
      // BUG-1995：视频页的**鼠标绑定通道**执行体（`_handleVideoPointerDown`）。
      // 它不在 video_player_shortcuts.dart 里——那份是键盘/手柄的纯函数判决表，
      // 而鼠标是位置型输入，收在页面根 Listener 上（与 reader 把鼠标收在
      // webview.part.dart 而非 caret.part.dart 同因）。videoDismissDict 的唯一
      // 派发点就在这里。
      'lib/src/pages/implementations/video_fushi_page.dart',
      'lib/src/media/audiobook/pointer_seek.dart',
      'lib/src/shortcuts/gamepad_service.dart',
      'lib/src/shortcuts/reader_space_override.dart',
      // 漫画阅读器：mangaInputActionForShortcut 把注册表解析出的动作落成翻页/关词典，
      // 键盘与 WebView 键桥两条路径共用（见 MangaReaderInputController._resolveKeyAction）。
      'lib/src/media/manga/reader/manga_fushi_page.dart',
      'lib/src/media/manga/reader/page/manga_reader_input.dart',
      'lib/src/media/manga/reader/page/manga_reader_input_controller.dart',
      // 漫画左右方向键的跨页方向校正（与 reader_space_override 同类）。
      'lib/src/shortcuts/manga_arrow_override.dart',
      // TODO-1066: the app-external global lookup hotkey's executor. It reads
      // ShortcutAction.globalExternalLookup from the registry and registers it
      // to the OS-level hotkey_manager (the one action that runs via a system
      // hotkey rather than page/media _executeShortcutAction dispatch).
      'lib/src/lookup/global_lookup_controller.dart',
      // TODO-1093: the window-level fullscreen toggle's executor. It reads
      // ShortcutAction.globalToggleFullscreen from the registry inside
      // wrapWithGlobalNavigation and flips WindowManager.setFullScreen on desktop.
      'lib/src/shortcuts/global_navigation.dart',
      // 焦点导航（反馈 bjPjRHsaUy）：dpadUp/Down/Left/Right → TraversalDirection
      // 的唯一映射（focusNavigationDirectionOf），键盘 wrapper 与 GamepadService
      // 共用它派发移焦；focusActivate 的执行体在上面两个文件里。
      'lib/src/shortcuts/focus_navigation_shortcuts.dart',
      // 查词弹窗「上/下一个词条」（popupNextEntry / popupPrevEntry）的执行体：弹窗
      // 内容是 WebView，滚轮事件先到 popup.js，故这里把注册表里的滚轮绑定序列化成
      // window.__fushiEntryWheelBindings 注入过去，popup.js 命中即调
      // fushiFocusDictionaryEntryMove。它与 globalExternalLookup 同类——不经页面
      // _executeShortcutAction 派发，但绝不是死项。
      'lib/src/pages/implementations/popup_settings_injection.dart',
      // globalContextMenu（「唤出右键菜单」）的判据与触发口。它同样不经页面
      // _executeShortcutAction 派发——菜单的执行体分散在各卡片 / 各媒体表面自己的
      // showMenu，本文件回答的是「这次按下的鼠标键该不该弹菜单」，是那二十余处
      // 入口共用的唯一消费者。与 globalExternalLookup / popupNextEntry 同类。
      'lib/src/shortcuts/context_menu_trigger.dart',
      // librarySearch（库页页头搜索，2026-10-14）的执行体：库页外壳的
      // FushiHeaderSearchKeys 读注册表里本动作的绑定、命中即展开页头搜索栏。
      // 它挂在首页键事件节点之下、先于 home 页的 _executeShortcutAction，库页
      // 之外 home 解析到它时返回 ignored 冒泡——与 globalExternalLookup 同类。
      'lib/src/pages/shared/fushi_header_search_keys.dart',
      // libraryGridZoomIn / Out（库页网格每行个数，2026-11-24 方案 C）的执行体：
      // 库页网格外的 LibraryGridZoom 读注册表里本动作的绑定、命中即调列数；与
      // librarySearch 同类，挂在首页键事件节点之下、先于 home 页派发。
      'lib/src/pages/implementations/library_layout/library_grid_zoom.dart',
      // musicRecommendRefresh（音乐推荐页重载全部来源，2026-11-24 Apple 方案 A）
      // 的执行体：推荐页 Apple 布局的键事件节点读注册表里本动作的绑定、命中即刷新；
      // 与 libraryGridZoomIn 同类，挂在首页键事件节点之下、先于 home 页派发。
      'lib/src/pages/implementations/music/apple/apple_music_recommend_layout.part.dart',
      // app 内浏览器（webBrowser scope）：页面键事件节点
      // 按浏览器页分派计划（`ShortcutSurface.webBrowser`）解析后按动作派发
      // （新建 / 关闭标签页、地址栏、页内查找、缩放…），未命中再兜底 universal。
      'lib/src/pages/implementations/fushi_web_browser_page.dart',
      // 音乐（ShortcutScope.music）的执行体：曲库页 / 歌词页 → dispatchMusicShortcut。
      'lib/src/pages/implementations/music/music_shortcuts.dart',
      // SRS 复习页（ShortcutScope.srsReview）的执行体：_onKey / 卡面键盘桥 /
      // _handleGamepadButton → _executeShortcut。
      'lib/src/pages/implementations/srs/srs_review_page.dart',
      // 手柄查词模式（ShortcutScope.controllerLookup）的执行体：模式激活时
      // 按 `ShortcutSurface.controllerLookup` 解析 → `_runAction`。
      'lib/src/second_screen/input/controller_lookup_mode.dart',
    ];

    final StringBuffer corpus = StringBuffer();
    for (final String path in executorFiles) {
      final File f = File(path);
      expect(f.existsSync(), isTrue, reason: '执行体文件不存在：$path（路径过期请更新守卫）');
      corpus.writeln(f.readAsStringSync());
    }
    final String source = corpus.toString();

    final List<ShortcutAction> dead = <ShortcutAction>[
      for (final ShortcutAction action in ShortcutAction.values)
        if (!source.contains('ShortcutAction.${action.name}')) action,
    ];

    expect(
      dead,
      isEmpty,
      reason:
          '以下 action 在所有执行体文件里都没有派发引用（死项，配了不执行）：'
          '${dead.map((ShortcutAction a) => a.key).join(', ')}',
    );
  });
}

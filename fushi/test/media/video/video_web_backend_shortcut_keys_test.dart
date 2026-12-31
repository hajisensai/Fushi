// BUG-5417（反馈 bsozOyEfi1 / yPaPsQ6JYv）：原生播放器页的网页档（YouTube 等站点视频）里，
// S / Shift+S 截图与 PageUp / PageDown 上下一章曾被一刀切成「网页档诚实 no-op」——按下去没有
// 任何反应。截图其实与暂停 OCR 共用页面截帧链路，章节来自站点数据，都能服务。
//
// 这里用焦点驱动走真实按键：默认注册表 → 页级 press-time 解析
// （resolveVideoKeyboardShortcut）→ 网页档动作门控（videoWebBackendSupportsShortcutAction，
// 页面 `_buildVideoShortcutActions` 同源调用），断言 S / ← / → 都落到一个会执行的动作上。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/focus/page_focus_ownership.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart';
import 'package:fushi/src/media/video/web_video_platform_player.dart';
import 'package:fushi/src/media/video/web_video_surface_layers.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_shortcuts.dart';
import 'package:fushi/src/media/video/web_video_session.dart'
    show webVideoKeyBridgeScript;
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart'
    show resolveDictionaryPopupInputToken;
import 'package:fushi/src/pages/implementations/video_fushi_page.dart'
    show videoWebBackendSupportsShortcutAction;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';

void main() {
  testWidgets('BUG-5420：站点层和播放器层切换时方向键仍抵达网页 seek', (WidgetTester tester) async {
    const String url = 'https://www.youtube.com/watch?v=example';
    final List<String> seeks = <String>[];
    final WebVideoPlatformPlayer backend = WebVideoPlatformPlayer(
      evaluate: (String js) async {
        if (js.startsWith('window.__fushiWebVideo.seek(')) seeks.add(js);
        return 'direct';
      },
    );
    final VideoPlayerController controller = VideoPlayerController();
    final FocusNode video = FocusNode(debugLabel: 'videoKeyboard');
    final PageFocusOwnership owner = PageFocusOwnership(
      node: video,
      canOwn: (_) => true,
    );
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    await controller.loadWeb(
      platform: backend,
      bookUid: 'video/stream/example',
      pageUrl: url,
    );
    backend.applySnapshot(
      const WebVideoPlaybackState(
        href: url,
        videoKey: 'example',
        hasVideo: true,
        positionMs: 20000,
        paused: true,
        durationMs: 60000,
        videoWidth: 1280,
        videoHeight: 720,
        rate: 1,
        fullscreen: true,
        title: 'example',
      ),
    );

    Future<void> showSurface(bool playerMode) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (FocusNode node, KeyEvent event) {
              final VideoKeyboardResolution hit = resolveVideoKeyboardShortcut(
                registry,
                event,
                modifiers: currentKeyboardModifiers(HardwareKeyboard.instance),
                hasEditableFocus: false,
                hasVisiblePopup: false,
                videoSurfaceHoldsFocus: video.hasPrimaryFocus,
                videoNavigablePanelOpen: false,
              );
              if (hit.dispatch != VideoKeyboardDispatch.run) {
                return KeyEventResult.ignored;
              }
              final int? delta = switch (hit.action) {
                ShortcutAction.videoSeekBackward => -5000,
                ShortcutAction.videoSeekForward => 5000,
                _ => null,
              };
              if (delta == null) return KeyEventResult.ignored;
              unawaited(controller.seekRelative(delta));
              return KeyEventResult.handled;
            },
            child: WebVideoSurfaceLayers(
              siteFocusNode: video,
              hasVideo: playerMode,
              surface: const SizedBox.expand(),
              video: Focus(focusNode: video, child: const SizedBox.expand()),
              returnBar: const SizedBox.shrink(),
              osd: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      owner.reclaimAfterFrame(FocusReclaimCause.surfaceRemounted);
      await tester.pump();
      await tester.pump();
    }

    try {
      int id = 0;
      for (final bool player in <bool>[false, true, false, true]) {
        await showSurface(player);
        expect(video.hasPrimaryFocus, isTrue, reason: 'playerMode=$player');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(seeks.last, 'window.__fushiWebVideo.seek(25000, ${++id})');
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(seeks.last, 'window.__fushiWebVideo.seek(20000, ${++id})');
        expect(seeks, hasLength(id));
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      video.dispose();
      controller.dispose();
      await tester.pump(const Duration(seconds: 3));
    }
  });

  test('网页档能服务的动作：截图 / 带字幕截图 / 快退快进 / 上下一章', () {
    for (final ShortcutAction action in <ShortcutAction>[
      ShortcutAction.videoScreenshot,
      ShortcutAction.videoScreenshotSubtitled,
      ShortcutAction.videoSeekBackward,
      ShortcutAction.videoSeekForward,
      ShortcutAction.videoPreviousChapter,
      ShortcutAction.videoNextChapter,
      ShortcutAction.videoTogglePlayPause,
      ShortcutAction.videoOcrFrame,
    ]) {
      expect(
        videoWebBackendSupportsShortcutAction(action),
        isTrue,
        reason: '$action',
      );
    }
  });

  test('网页档诚实 no-op 的只有要 libmpv 的动作', () {
    for (final ShortcutAction action in <ShortcutAction>[
      ShortcutAction.videoMediaInfo,
      ShortcutAction.videoToggleShaderCompare,
      ShortcutAction.videoPreviousFrame,
      ShortcutAction.videoNextFrame,
      ShortcutAction.videoToggleMiniWindow,
    ]) {
      expect(
        videoWebBackendSupportsShortcutAction(action),
        isFalse,
        reason: '$action',
      );
    }
  });

  testWidgets('焦点驱动：画面持焦时 S / ← / → 在网页档都执行', (WidgetTester tester) async {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    final FocusNode surface = FocusNode(debugLabel: 'videoKeyboard');
    addTearDown(surface.dispose);
    final List<ShortcutAction> ran = <ShortcutAction>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          focusNode: surface,
          autofocus: true,
          onKeyEvent: (FocusNode node, KeyEvent event) {
            final VideoKeyboardResolution r = resolveVideoKeyboardShortcut(
              registry,
              event,
              modifiers: currentKeyboardModifiers(HardwareKeyboard.instance),
              hasEditableFocus: false,
              hasVisiblePopup: false,
              videoSurfaceHoldsFocus: surface.hasPrimaryFocus,
              videoNavigablePanelOpen: false,
            );
            if (r.dispatch != VideoKeyboardDispatch.run) {
              return KeyEventResult.ignored;
            }
            final ShortcutAction action = r.action!;
            if (videoWebBackendSupportsShortcutAction(action)) ran.add(action);
            return KeyEventResult.handled;
          },
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pump();
    expect(surface.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);

    expect(ran, <ShortcutAction>[
      ShortcutAction.videoScreenshot,
      ShortcutAction.videoSeekBackward,
      ShortcutAction.videoSeekForward,
    ]);
  });

  test('WebView 持焦时的键盘桥：S / ← / → 在 token 表里，回传后解析到截图 / 快退 / 快进', () {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    final String script = webVideoKeyBridgeScript(registry);
    for (final (String token, ShortcutAction action)
        in <(String, ShortcutAction)>[
          ('KeyS', ShortcutAction.videoScreenshot),
          ('ArrowLeft', ShortcutAction.videoSeekBackward),
          ('ArrowRight', ShortcutAction.videoSeekForward),
        ]) {
      expect(script, contains("'$token'"), reason: token);
      expect(
        resolveDictionaryPopupInputToken(
          registry: registry,
          token: token,
          surface: ShortcutSurface.video,
        ),
        (action: action, ranOnPopup: false),
        reason: token,
      );
    }
  });

  // 网页档 F11：WebView2 持 OS 键盘焦点（点过站点页面）时 F11 只进 DOM。全屏键不在桥的
  // token 表里、回传后也不解析 global 作用域时，F11 按了没反应（Flutter 持焦时同一个键是
  // 视频全屏，BUG-2462）。离屏集成测试里往页面派发 F11 keydown 实测过修前无反应。
  test('WebView 持焦时的键盘桥：F11 在 token 表里，回传后解析到全屏，与页面持焦时同一个动作', () {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    final String script = webVideoKeyBridgeScript(registry);
    expect(script, contains("'F11'"));
    expect(
      _resolveWebToken(registry, 'F11'),
      ShortcutAction.globalToggleFullscreen,
    );
    expect(
      kVideoAssignableActions,
      contains(ShortcutAction.globalToggleFullscreen),
      reason: '回传的全屏键要有执行体（与 videoActionCallbacks 逐个对齐的那张表）',
    );
    // 视频作用域照旧优先；global 里别的动作不截胡（留给 app 根）。
    expect(
      _resolveWebToken(registry, 'KeyF'),
      ShortcutAction.videoToggleFullscreen,
    );
    expect(_resolveWebToken(registry, 'Escape'), ShortcutAction.globalBack);
  });

  // 按类：桥的键表与回传端解析同源（[ShortcutSurface.video] 的自解析层）。页面持焦时视频页
  // 认领的任何键盘绑定，在网页持焦时都必须进桥——漏一个就是网页持焦时的死键（BUG-5895
  // 的 F11 是其中一个；制卡键 Ctrl+Enter 同理）。
  test('视频页分派计划在键盘通道上认领的每个绑定都在桥的 token 表里', () {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    final String script = webVideoKeyBridgeScript(registry);
    int checked = 0;
    for (final ScopeLayer layer in ShortcutSurface.video.resolvedLayers) {
      for (final ShortcutAction action in layer.actionsOn(
        ShortcutChannel.keyboard,
      )) {
        for (final InputBinding b
            in registry.bindingsFor(action).keyboardBindings) {
          final String token = b.serialize();
          expect(script, contains("'$token'"), reason: '$action $token');
          expect(_resolveWebToken(registry, token), isNotNull, reason: token);
          checked++;
        }
      }
    }
    expect(checked, greaterThan(0));
  });

  // 制卡键 Ctrl+Enter 属于查词弹窗覆盖层（BUG-5968）：不在视频页自解析层里，桥只在有可见
  // 弹窗时截获它（popupKeys），回传后按同一份层表落到弹窗上就地制卡；没有弹窗时不认领，
  // 网站照常收到这个组合键。
  test('制卡键只在有可见弹窗时由回传端认领，并在弹窗上执行', () {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    expect(webVideoKeyBridgeScript(registry), contains("'Ctrl+Enter'"));
    expect(_resolveWebToken(registry, 'Ctrl+Enter'), isNull);

    final List<String> calls = <String>[];
    final DictionaryPopupGamepadHooks hooks = DictionaryPopupGamepadHooks(
      hasVisiblePopup: () => true,
      entryMove: (bool forward) async => calls.add('entry'),
      mineFirstEntry: () async => calls.add('mine'),
      playFirstAudio: () async => calls.add('audio'),
      scrollBy: (double dy) async => calls.add('scroll'),
    );
    DictionaryPopupGamepadRegistry.push(hooks);
    addTearDown(() => DictionaryPopupGamepadRegistry.pop(hooks));
    expect(
      resolveDictionaryPopupInputToken(
        registry: registry,
        token: 'Ctrl+Enter',
        surface: ShortcutSurface.video,
      ),
      (action: ShortcutAction.popupMineEntry, ranOnPopup: true),
    );
    expect(calls, <String>['mine']);
  });

  test('改绑全屏键后桥跟着换 token，旧键不再回传', () {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    registry.updateBinding(
      ShortcutAction.globalToggleFullscreen,
      ShortcutBindingSet(
        keyboardBindings: <InputBinding>[InputBinding.deserialize('F10')!],
      ),
    );
    final String script = webVideoKeyBridgeScript(registry);
    expect(script, contains("'F10'"));
    expect(script, isNot(contains("'F11'")));
    expect(
      _resolveWebToken(registry, 'F10'),
      ShortcutAction.globalToggleFullscreen,
    );
    expect(_resolveWebToken(registry, 'F11'), isNull);
  });
}

/// 网页档键盘桥回传端的解析：与 `_onWebKeyToken` 同一个调用（视频页分派计划）。
ShortcutAction? _resolveWebToken(
  FushiShortcutRegistry registry,
  String token,
) => resolveDictionaryPopupInputToken(
  registry: registry,
  token: token,
  surface: ShortcutSurface.video,
)?.action;

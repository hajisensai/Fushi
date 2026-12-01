import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

void main() {
  test('resolve(reader, mouse) maps default middle button to seek action', () {
    final reg = FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);
    expect(
      reg.resolve(ShortcutSurface.reader, MouseShortcutInput(1)),
      ShortcutAction.audiobookSeekToClickedSentence,
    );
  });

  test('resolve(reader, mouse) returns null for unbound button', () {
    final reg = FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);
    expect(reg.resolve(ShortcutSurface.reader, MouseShortcutInput(4)), isNull);
  });

  test(
    'resolve respects the surface plan (video never resolves audiobook)',
    () {
      final reg = FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);
      expect(reg.resolve(ShortcutSurface.video, MouseShortcutInput(1)), isNull);
    },
  );

  // BUG-1995：用户报「关闭词典快捷键，小说鼠标侧键可以，视频不行」。根因不是绑定
  // 解析错了，而是 video scope 从未开放鼠标通道——设置页连「添加鼠标按键」入口都
  // 不给，运行时也没有 PointerDownEvent → MouseBinding → 派发的管线。
  test('BUG-1995: video scope 开放鼠标通道，侧键可绑到 videoDismissDict', () {
    final FushiShortcutRegistry reg = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);

    expect(
      ShortcutScope.video.channels.contains(ShortcutChannel.mouse),
      isTrue,
      reason: '通道关着的话设置页不给「添加鼠标按键」入口，用户根本绑不上',
    );

    // 侧键（DOM button 3 = kBackMouseButton）绑到「只关词典」。
    reg.updateBinding(
      ShortcutAction.videoDismissDict,
      const ShortcutBindingSet(mouseBindings: <MouseBinding>[MouseBinding(3)]),
    );

    expect(
      reg.resolve(ShortcutSurface.video, MouseShortcutInput(3)),
      ShortcutAction.videoDismissDict,
    );
    // 未绑的按钮仍然无归属——开通道不等于「什么都接」。
    expect(reg.resolve(ShortcutSurface.video, MouseShortcutInput(4)), isNull);
  });

  test('BUG-1995: videoDismissDict 默认无绑定（不抢用户已有的键）', () {
    final FushiShortcutRegistry reg = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    final ShortcutBindingSet set = reg.bindingsFor(
      ShortcutAction.videoDismissDict,
    );
    expect(set.mouseBindings, isEmpty);
    expect(set.keyboardBindings, isEmpty);
    expect(set.gamepadBindings, isEmpty);
  });

  // v10 → v11 **不得**清理老快照里 video scope 的鼠标绑定。
  //
  // 曾经加过这样一条迁移，理由是「通道关着的那段时间它们从来没生效过」。那是错的：
  // 弹窗输入桥 `dictionaryPopupInputSpecFor` 读的是 `bindingsFor(action)`，不看
  // `scope.channels`；视频页又把整份 video scope 转发给词典浮层。所以那些绑定
  // 今天就在生效（浮层上按侧键关浮层），清掉 = 静默删除用户正在用的配置。
  test('BUG-1995: v11 升级不得删除老快照里 video scope 的鼠标绑定', () {
    final FushiShortcutRegistry reg = FushiShortcutRegistry();
    reg.loadFromJsonString(
      '{"__schema_version__": 10,'
      ' "video_toggle_play_pause": {"mouse": ["MouseBack"], "keyboard": []},'
      ' "reader_dismiss_dict": {"mouse": ["MouseBack"], "keyboard": []}}',
      TargetPlatform.windows,
    );

    expect(
      reg.bindingsFor(ShortcutAction.videoTogglePlayPause).mouseBindings,
      const <MouseBinding>[MouseBinding(3)],
      reason: '这条绑定经词典浮层输入桥今天就在生效，升级不得静默删掉它',
    );
    expect(
      reg.bindingsFor(ShortcutAction.readerDismissDict).mouseBindings,
      const <MouseBinding>[MouseBinding(3)],
      reason: 'reader 的鼠标绑定同样不能被任何迁移误伤',
    );
    // 仍然可解析——这是「它是活的」最直接的证据。
    expect(
      reg.resolve(ShortcutSurface.video, MouseShortcutInput(3)),
      ShortcutAction.videoTogglePlayPause,
    );
  });

  // 同一件事的另一面：通道**关着**的 scope，其历史鼠标绑定留在注册表里（设置页仍
  // 显示、可删），但分派计划不在关着的通道上解析它——通道开关与派发是同一份契约，
  // 冲突检测也就不会为一条永不派发的绑定报冲突。
  test('BUG-1995: channels 不含 mouse 的 scope，历史鼠标绑定保留但不派发', () {
    // 锚点几经辗转：home → globalExternal → gamepad。前两个都是因为**后来真的接上了
    // 鼠标解析入口**而被迫让位（home 是 BUG-1995 那轮，globalExternal 是 TODO-1066
    // 那轮——app 外查词的鼠标侧键触发走 native RawInput，通道随之打开）。
    //
    // `gamepad` scope（dpad 四向）是目前唯一**按构造**开不了鼠标的那个：它的唯一
    // 消费者是 `GamepadService._dispatchButton` 按 `GamepadButton` 解析，键盘/鼠标
    // 绑定在那里没有也不可能有读取方（见 ShortcutScope.channels 的 gamepad case）。
    // 所以它能长期留在关着的一侧，适合当这条契约的锚点。
    expect(
      ShortcutScope.gamepad.channels.contains(ShortcutChannel.mouse),
      isFalse,
      reason: '前提：gamepad scope 没有开鼠标通道（开了就换一个仍关着的 scope）',
    );

    final FushiShortcutRegistry reg = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    reg.updateBinding(
      ShortcutAction.dpadUp,
      const ShortcutBindingSet(mouseBindings: <MouseBinding>[MouseBinding(4)]),
    );

    expect(
      reg.bindingsFor(ShortcutAction.dpadUp).mouseBindings,
      contains(const MouseBinding(4)),
      reason: '历史绑定不隐身：设置页还要能看见并删掉它',
    );
    expect(
      reg.resolve(ShortcutSurface.appRoot, MouseShortcutInput(4)),
      isNull,
      reason: '通道关着 = 分派计划不在该通道上解析这一层',
    );
  });
}

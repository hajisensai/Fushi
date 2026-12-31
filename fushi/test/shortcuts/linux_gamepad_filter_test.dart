@TestOn('linux')
library;

import 'dart:io';

import 'package:test/test.dart';

/// BUG-7019：Linux 的 joydev 给每个报绝对 X / Y 的设备都建一个 `/dev/input/jsN`，虚拟机的
/// USB 数位板（鼠标）也有。插件凡 `js*` 都当手柄，指针位置就成了一直推到底的左摇杆，
/// 开着焦点导航时焦点每个重复间隔被推走一次。
///
/// 判据是 `gamepad_filter.h` 里的纯函数，这里用系统编译器真编译、真跑它；按键码取自
/// 内核头 `linux/input-event-codes.h`，所以只在 Linux 上跑。
void main() {
  test('只有鼠标 / 笔按键的 js 设备不是手柄，手柄与无按键设备照旧', () {
    final String filter = File(
      '../ci/patches/hosted/gamepads_linux-0.1.2/linux/gamepad_filter.h',
    ).absolute.path;
    final Directory dir = Directory.systemTemp.createTempSync('gamepad_filter');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/main.cc').writeAsStringSync('''
#include "$filter"
#include <cstdio>
#include <vector>
static void say(const char* name, std::vector<uint16_t> keys) {
  std::printf("%s=%d\\n", name, gamepad::is_controller(keys.data(), keys.size()));
}
int main() {
  say("qemu_tablet", {BTN_LEFT, BTN_RIGHT, BTN_MIDDLE, BTN_SIDE, BTN_EXTRA});
  say("pen_tablet", {BTN_TOOL_PEN, BTN_TOUCH, BTN_STYLUS});
  say("xbox", {BTN_A, BTN_B, BTN_X, BTN_Y, BTN_TL, BTN_TR, BTN_START});
  say("joystick", {BTN_TRIGGER, BTN_THUMB});
  say("dpad_only", {BTN_DPAD_UP, BTN_DPAD_DOWN});
  say("many_buttons", {BTN_TRIGGER_HAPPY1, BTN_TRIGGER_HAPPY40});
  say("wheel", {BTN_GEAR_DOWN, BTN_GEAR_UP});
  say("pad_with_touchpad", {BTN_LEFT, BTN_SOUTH});
  say("pedals", {});
}
''');
    final String exe = '${dir.path}/filter';
    final ProcessResult built = Process.runSync('c++', <String>[
      '-std=c++20',
      '-Wall',
      '-Werror',
      '${dir.path}/main.cc',
      '-o',
      exe,
    ]);
    expect(built.exitCode, 0, reason: '${built.stderr}');
    final ProcessResult ran = Process.runSync(exe, const <String>[]);
    expect(ran.exitCode, 0);
    expect('${ran.stdout}'.trim().split('\n'), <String>[
      'qemu_tablet=0',
      'pen_tablet=0',
      'xbox=1',
      'joystick=1',
      'dpad_only=1',
      'many_buttons=1',
      'wheel=1',
      'pad_with_touchpad=1',
      'pedals=1',
    ]);
  });
}

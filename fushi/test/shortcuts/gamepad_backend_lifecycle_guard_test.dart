import 'dart:io';

import 'package:test/test.dart';

import '../helpers/pubspec_lock.dart';
import '../helpers/source_guard.dart';

/// 拍板台 OnotMzNmJ- 守卫（源码扫描；各平台的原生手柄后端在 headless Dart 测试里
/// 跑不到 —— 没有真手柄、没法制造真蓝牙断连 —— 故守住代码契约）。
///
/// 现象：Windows 上蓝牙手柄自动关机再开机后，Fushi 里手柄快捷键全部失效；只重启
/// Fushi 不行，必须去系统蓝牙设置里断开重连，而同时别的程序照常识别手柄。
///
/// 根因：Windows 后端（`packages/gamepads_windows`）只有 GameInput 一条输入路径。
/// GameInput 的设备状态在系统服务里（Gaming Services 的 GameInputSvc），手柄掉线
/// 再回来时卡在那边（不再来「连接」回调 / 读数不再变），进程内怎么自愈都够不着
/// （BUG-1541 已经把进程内那一半修完），新进程重新 GameInputCreate 也一样。
///
/// 这一类问题的机制是「后端只靠一条可能丢事件的设备路径、且掉线时不保证补发松开」，
/// 四个桌面 / Apple 后端各有一处：
///   - Windows：Xbox 兼容手柄改走 XInput（驱动层、不经 GameInput 服务、设备在不在
///     就是同一次轮询的返回码，没有能丢的回调）；GameInput 只管 XInput 看不到的
///     手柄，XInput 盖住的那只不再读 GameInput（同一只手柄绝不两路喂 Dart）。
///   - Linux（ci/patches 覆盖层）：inotify 批里遇到非 js 名字就 `break`，重连时
///     eventN 排在 jsN 前面就把 jsN 的到达整条丢掉；掉线后 read() 失败仍把没填的
///     js_event 往上送；断开时在读线程底下 erase 条目（UAF）；channel 跨线程调用。
///   - macOS（ci/patches 覆盖层）/ iOS（vendored）：断开时不补发松开。
///
/// 统一契约：**每个后端都必须让「报给 Dart 的每次按下都有对应的松开」，掉线 /
/// 重连不需要用户去系统里做任何事。**
void main() {
  const String root = '..';
  String read(String path) => File('$root/$path').readAsStringSync();

  /// 切出 `Gamepads::<name>` 一个定义的函数体（到下一个顶层 `Gamepads::` 定义为止）。
  String bodyOf(String source, String name) {
    final RegExp defs = RegExp(
      r'^[\w:<>*& ]+Gamepads::(~?\w+)\(',
      multiLine: true,
    );
    final List<RegExpMatch> all = defs.allMatches(source).toList();
    final int index = all.indexWhere((RegExpMatch m) => m.group(1) == name);
    expect(index, greaterThanOrEqualTo(0), reason: '找不到 Gamepads::$name 的定义');
    final int end = index + 1 < all.length
        ? all[index + 1].start
        : source.length;
    return source.substring(all[index].start, end);
  }

  group('Windows：XInput 源 + 与 GameInput 按设备仲裁', () {
    final String cpp = read('packages/gamepads_windows/windows/gamepad.cpp');
    final String header = read('packages/gamepads_windows/windows/gamepad.h');
    final String plugin = read(
      'packages/gamepads_windows/windows/gamepads_windows_plugin.cpp',
    );

    test('init 先起 XInput，再探测 GameInput.dll（缺 GameInput 也有 Xbox 手柄）', () {
      final String init = bodyOf(cpp, 'init');
      final int xinput = init.indexOf('xinput_start()');
      final int probe = init.indexOf('LoadLibraryW(L"GameInput.dll")');
      expect(xinput, greaterThanOrEqualTo(0), reason: 'init 必须启动 XInput 源');
      expect(
        probe,
        greaterThan(xinput),
        reason: 'XInput 不能放在缺 GameInput.dll 的早退之后',
      );
    });

    test('XInput 动态加载，不静态链接（缺 DLL 不能拖垮进程）', () {
      final String start = bodyOf(cpp, 'xinput_start');
      expect(start, contains('LoadLibraryW(L"xinput1_4.dll")'));
      expect(start, contains('GetProcAddress'));
      expect(cpp.contains('pragma comment(lib, "xinput'), isFalse);
      expect(cpp.contains('pragma comment(lib, "Xinput'), isFalse);
    });

    test('设备在不在由轮询返回码决定，掉线走补发松开', () {
      final String loop = bodyOf(cpp, 'xinput_loop');
      expect(loop, contains('g_xinput_get_state('));
      expect(loop, contains('!= ERROR_SUCCESS'));
      expect(loop, contains('xinput_on_disconnected('));
      expect(loop, contains('xinput_on_connected('));
      final String disconnected = bodyOf(cpp, 'xinput_on_disconnected');
      expect(
        disconnected,
        contains('neutralize_inputs('),
        reason: 'XInput 槽位掉线时必须补发松开（与 GameInput 源同一契约）',
      );
    });

    test('XInput 读数映射全部 14 个按钮到 GameInput 键名', () {
      final int mapped = RegExp(
        r'\{XINPUT_GAMEPAD_\w+, GameInputGamepad\w+\}',
      ).allMatches(cpp).length;
      expect(mapped, 14, reason: 'diff_states 认 14 个按钮位，XInput 源须一一对上');
    });

    test('GameInput 轮询线程遇到 XInput 盖住的手柄：先补松开，再不读 GameInput', () {
      final String body = bodyOf(cpp, 'read_gamepad');
      final int covers = body.indexOf('xinput_covers(');
      final int reading = body.indexOf('GetCurrentReading(');
      expect(covers, greaterThanOrEqualTo(0), reason: '必须按设备仲裁');
      expect(reading, greaterThan(covers), reason: '仲裁必须在读 GameInput 之前');
      final String branch = switchCaseBody(
        body,
        'xinput_covers(',
        nextLabels: <String>['GetCurrentReading('],
      );
      expect(branch, contains('neutralize_inputs('), reason: '让位前先把自己报过的按下松开');
      expect(branch, contains('continue;'));
    });

    test('仲裁按 VID/PID 与 Xbox 家族判断，绝不让同一只手柄两路喂 Dart', () {
      final String covers = bodyOf(cpp, 'xinput_covers');
      expect(covers, contains('vendor_id == vendor_id'));
      expect(covers, contains('product_id == product_id'));
      expect(covers, contains('GameInputFamilyXboxOne'));
      expect(covers, contains('GameInputFamilyXbox360'));
      expect(
        bodyOf(cpp, 'on_gamepad_connected'),
        contains('gp->family = '),
        reason: 'GameInput 条目要记下家族供仲裁',
      );
    });

    test('listGamepads 拿值快照、不重复列 XInput 盖住的 GameInput 条目', () {
      expect(header, contains('std::vector<GamepadSnapshot> get_gamepads();'));
      final String list = bodyOf(cpp, 'get_gamepads');
      expect(list, contains('xinput_covers('));
      // 只看 listGamepads 分支：轮询线程上的 emit_gamepad_event 拿自己的条目指针是合法的。
      final String listBranch = switchCaseBody(
        plugin,
        '"listGamepads"',
        nextLabels: <String>['"gameInputAvailable"'],
      );
      expect(
        plugin.indexOf('"gameInputAvailable"'),
        greaterThan(plugin.indexOf('"listGamepads"')),
        reason: 'listGamepads 分支后面必须还有 gameInputAvailable 分支作右边界',
      );
      expect(listBranch, contains('gamepad.id'));
      expect(
        listBranch.contains('gamepad->'),
        isFalse,
        reason: '平台线程不得再拿条目活指针（reaper / XInput 线程可能正在释放或改写）',
      );
    });

    test('stop 补发松开并 join；进程退出只停不发', () {
      expect(bodyOf(cpp, 'stop'), contains('xinput_shutdown()'));
      final String shutdown = bodyOf(cpp, 'xinput_shutdown');
      expect(shutdown, contains('kXInputStopRelease'));
      expect(shutdown, contains('xinput_thread.join()'));
      final String loop = bodyOf(cpp, 'xinput_loop');
      final int exitBranch = loop.indexOf('stop == kXInputStopExit');
      final int releaseBranch = loop.indexOf('stop == kXInputStopRelease');
      expect(exitBranch, greaterThanOrEqualTo(0));
      expect(releaseBranch, greaterThan(exitBranch));
      final String exitBody = switchCaseBody(
        loop,
        'stop == kXInputStopExit',
        nextLabels: <String>['stop == kXInputStopRelease'],
      );
      expect(exitBody.contains('neutralize_inputs'), isFalse);
      expect(exitBody.contains('xinput_on_disconnected'), isFalse);
      expect(exitBody, contains('return;'));
    });
  });

  group('Linux（ci/patches 覆盖层）：重连不丢、掉线补松开、无 UAF', () {
    const String dir = 'ci/patches/hosted/gamepads_linux-0.1.2/linux';
    final String listener = read('$dir/connection_listener.cc');
    final String gamepad = read('$dir/gamepad.cc');
    final String gamepadH = read('$dir/gamepad.h');
    final String plugin = read('$dir/gamepads_linux_plugin.cc');

    test('inotify 一批事件逐条处理，非 js 名字跳过而不是 break', () {
      final String body = methodBody(listener, 'void _wait_for_connections(');
      expect(
        body.contains('break;'),
        isFalse,
        reason: 'break 会丢掉同批里排在后面的 jsN 到达',
      );
      expect(body, contains('continue;'));
      expect(body, contains('if (!type)'), reason: '空的事件类型不能解引用');
    });

    test('read 失败即停，不把没填的 js_event 往上送；退出前补发松开', () {
      expect(gamepad, contains('bytes != static_cast<ssize_t>(sizeof(event))'));
      expect(gamepad, contains('JS_EVENT_INIT'), reason: '轴的静止值取自驱动的 INIT 批');
      final int loopEnd = gamepad.indexOf('for (const auto& entry : held)');
      expect(loopEnd, greaterThanOrEqualTo(0), reason: '退出前须对 held 里每项补发');
      expect(gamepad.substring(loopEnd), contains('event_consumer(release)'));
    });

    test('打开前先认设备：绝对坐标指针（虚拟机数位板）不当手柄（BUG-7016）', () {
      final String open = methodBody(
        gamepad,
        'std::shared_ptr<GamepadInfo> open_gamepad(',
      );
      expect(open, contains('if (is_pointer(file_descriptor))'));
      expect(open, contains('close(file_descriptor);'));
      expect(gamepad, contains('!gamepad::is_controller(buttons, count)'));
    });

    test('条目共享所有权 + 原子 alive；channel 调用转回 GLib 主循环', () {
      expect(gamepadH, contains('std::atomic<bool> alive'));
      expect(gamepadH, contains('std::shared_ptr<GamepadInfo>'));
      expect(
        plugin,
        contains(
          'std::map<std::string, std::shared_ptr<gamepad::GamepadInfo>>',
        ),
      );
      expect(plugin, contains('g_main_context_invoke_full'));
      expect(
        plugin,
        contains('std::lock_guard<std::mutex> lock(gamepads_mutex)'),
      );
      expect(plugin.contains('throw std::invalid_argument'), isFalse);
      expect(
        methodBody(
          plugin,
          'static void emit_gamepad_event(',
        ).contains('fl_method_channel_invoke_method'),
        isFalse,
        reason: '读线程不得直调 channel',
      );
    });
  });

  group('Apple：断连时补发松开', () {
    test('macOS（ci/patches 覆盖层）', () {
      const String dir =
          'ci/patches/hosted/gamepads_darwin-0.1.2+4/macos/Classes';
      final String listener = read('$dir/GamepadsListener.swift');
      final String plugin = read('$dir/GamepadsDarwinPlugin.swift');
      final int notify = listener.indexOf('disconnectListener(gamepad)');
      final int remove = listener.indexOf('gamepads.removeAll(');
      expect(notify, greaterThanOrEqualTo(0));
      expect(remove, greaterThan(notify), reason: '先通知插件补发，再丢掉手柄');
      expect(
        plugin,
        contains('gamepads.disconnectListener = onGamepadDisconnected'),
      );
      final int release = plugin.indexOf('private func onGamepadDisconnected(');
      expect(release, greaterThanOrEqualTo(0));
      expect(plugin.substring(release), contains('"value": Float(0)'));
    });

    test('iOS（vendored packages/gamepads_ios）', () {
      final String plugin = read(
        'packages/gamepads_ios/ios/Classes/GamepadsIosPlugin.swift',
      );
      expect(plugin, contains('releaseHeldInputs(gamepadId: gamepadId)'));
      expect(
        plugin,
        contains('heldKeys[gamepadId, default: [:]][key] = isAnalog'),
      );
      expect(
        plugin,
        contains('sendEvent(gamepadId: gamepadId, key: key, value: 0'),
      );
    });
  });

  test('每个桌面 / Apple 手柄后端都是本仓守着的副本（换回未改的上游包就红）', () {
    // gamepads 插件的平台实现一旦被解析回 pub.dev 原包，上面这些生命周期修复就
    // 整个消失、而本守卫读的还是仓库里的副本——所以在锁文件上钉住来源。
    // 来源两种都算本仓的：workspace 成员（vendored，锁文件里不出现）或
    // ci/patches 覆盖层（锁文件里是 path 源）。
    final PubspecLock lock = PubspecLock.ofRepo();
    final String workspace = read('pubspec.yaml');
    const Map<String, String> owned = <String, String>{
      'gamepads_windows': 'packages/gamepads_windows',
      'gamepads_ios': 'packages/gamepads_ios',
      'gamepads_linux': '.dart_tool/fushi_patched/gamepads_linux',
      'gamepads_darwin': '.dart_tool/fushi_patched/gamepads_darwin',
    };
    owned.forEach((String pkg, String path) {
      if (path.startsWith('packages/')) {
        expect(
          workspace,
          contains('  - $path\n'),
          reason: '$pkg 不再是 workspace 成员：断连补松开 / XInput 源的修复不在 pub.dev 原包里',
        );
        expect(
          lock.contains(pkg),
          isFalse,
          reason: '$pkg 应由 workspace 成员顶替，不该出现在锁文件里',
        );
      } else {
        expect(lock.contains(pkg), isTrue, reason: 'pubspec.lock 里没有 $pkg');
        expect(
          lock[pkg].path,
          path,
          reason: '$pkg 被解析成了别的来源：ci/patches 里的生命周期修复不在里面',
        );
      }
    });
  });
}

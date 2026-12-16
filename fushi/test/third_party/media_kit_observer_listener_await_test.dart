import 'dart:io';

import 'package:test/test.dart';
import 'package:media_kit/media_kit.dart';

import '../helpers/real_until.dart';

/// BUG-6223：media_kit 补丁的事件循环不再 await 属性监听器。
///
/// 事件泵（`initializer_native_callable.dart` `_callback`）串行取事件，每条都等
/// `_handler` 返回才取下一条。补丁前 `observePropertyChanges`（`MPV_FORMAT_STRING`）
/// 的监听器在 `_handler` 里被 await：监听器里 `await getPropertyAsync(...)` 的回复
/// （`MPV_EVENT_GET_PROPERTY_REPLY`）只能由被它堵住的同一个泵取出，这个 player 从此
/// 再不处理任何事件——音乐后端独占输出时 `current-ao` 监听读 `aid`，自动切歌后
/// 播放永久卡在 0:00、无任何日志。
///
/// 这里用真 libmpv 钉住：监听器里 await 读 / 写能完成，泵继续抽取后续事件，监听器
/// 调用保持事件顺序。补丁前第一条 `setProperty` 就永远等不到回复，本测试按超时判红。
///
/// 需要真实 libmpv：`FUSHI_TEST_LIBMPV` 指向 libmpv-2.dll（其所在目录在 PATH 上），
/// 或先构建 Windows Debug。
String? _libmpvPath() {
  final String? override = Platform.environment['FUSHI_TEST_LIBMPV'];
  final String path = override ?? 'build/windows/x64/runner/Debug/libmpv-2.dll';
  return File(path).existsSync() ? File(path).absolute.path : null;
}

void main() {
  final String? libmpv = _libmpvPath();
  final String? skip = libmpv == null
      ? 'Build Windows Debug or set FUSHI_TEST_LIBMPV to libmpv-2.dll'
      : null;

  setUpAll(() {
    if (libmpv != null) MediaKit.ensureInitialized(libmpv: libmpv);
  });

  test(
    'a value-observed listener awaiting async reads and writes does not stall '
    'the event loop',
    () async {
      final Player player = Player();
      final dynamic native = player.platform;
      addTearDown(() async {
        if (native.disposed == false) await player.dispose();
      });
      await native.setProperty('vo', 'null');
      await native.setProperty('ao', 'null');

      // 每次 volume 变化：先在监听器里 await 一次异步读（回复是后面的事件），再
      // await 一次异步写——正是音乐后端 `_syncPausedDevice` 的形状。
      final List<String> seen = <String>[];
      final List<String> readBack = <String>[];
      await native.observePropertyChanges('volume', (String value) async {
        seen.add(value);
        readBack.add(await native.getPropertyAsync('mpv-version') as String);
        await native.setProperty('force-media-title', value);
      });
      // 另一条比值订阅：监听器 await 期间，它的事件也必须照常到达。
      final List<String> speeds = <String>[];
      await native.observePropertyChanges('speed', (String value) async {
        speeds.add(value);
      });

      for (final String v in <String>['11', '22', '33']) {
        // 这条写的回复要泵来取：补丁前第一个 volume 监听器堵住泵后永远等不到。
        await native.setProperty('volume', v);
      }
      await native.setProperty('speed', '1.5');

      await untilReal(
        () =>
            readBack.length == seen.length &&
            seen.isNotEmpty &&
            double.tryParse(seen.last) == 33 &&
            speeds.any((String s) => double.tryParse(s) == 1.5),
        what: 'volume 监听器跑完、speed 事件到达',
        interval: const Duration(milliseconds: 20),
      );
      expect(readBack, everyElement(startsWith('mpv')));
      // 监听器按事件顺序逐个跑（链式）：我们写入的值按写入顺序出现（mpv 比值通知可能
      // 合并中间值，所以只要求是写入序列的有序子列、且以最后一次写入收尾）；第一条
      // 是订阅时的初值。
      final List<double> written = seen
          .skip(1)
          .map(double.parse)
          .where(<double>[11, 22, 33].contains)
          .toList();
      expect(written, orderedEquals(List<double>.of(written)..sort()));
      expect(written.last, 33);
      // 监听器里的写真的到了 mpv，泵之后的读也照常回来。
      expect(await native.getPropertyAsync('force-media-title'), seen.last);
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'a throwing listener does not break later listener calls',
    () async {
      final Player player = Player();
      final dynamic native = player.platform;
      addTearDown(() async {
        if (native.disposed == false) await player.dispose();
      });
      await native.setProperty('vo', 'null');
      await native.setProperty('ao', 'null');
      final List<String> after = <String>[];
      await native.observePropertyChanges('volume', (String value) async {
        if (double.tryParse(value) == 44) throw StateError('listener failed');
        after.add(value);
      });
      await native.setProperty('volume', '44');
      await native.setProperty('volume', '55');
      await untilReal(
        () => after.any((String v) => double.tryParse(v) == 55),
        what: '抛异常的那次之后，监听器仍收到下一次变化',
        interval: const Duration(milliseconds: 20),
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 30)),
  );
}

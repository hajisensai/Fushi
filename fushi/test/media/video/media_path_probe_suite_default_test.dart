// BUG-5621：`flutter_test_config.dart` 给媒体路径探测装的套件级默认
// （`installInlineMediaPathProbe`）只许在组件测试的 FakeAsync 里把判存在换成同步作答；
// 普通 `test()` 用例必须拿到生产默认——异步 `File.exists()`，不同步碰文件系统。
//
// 否则任何用真实事件循环验证「这条路径零同步文件调用」的用例（互联 host 的网络盘
// 测试 `interconnect_host_network_mount_async_io_test.dart`，BUG-3756）在 `flutter test`
// 下都会被套件默认自己塞进去的 `existsSync` 打红，而本机走 `dart test`（不加载
// `flutter_test_config.dart`）时照绿——两个跑法结论相反。
//
// 本文件刻意 import flutter_test：它测的是 `flutter test` 加载套件配置后的行为，
// 两条用例都只在加载了配置时才有意义。

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/media_path_probe.dart';
import 'package:fushi_engine/media/video/video_member_file.dart';

/// 假网络盘上的文件：异步 `exists()` 照常答复；任何同步成员都记账并抛错。
class _AsyncOnlyFile implements File {
  _AsyncOnlyFile(this.path, this.syncCalls);

  @override
  final String path;
  final List<String> syncCalls;

  @override
  Future<bool> exists() async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    syncCalls.add('File.${invocation.memberName} $path');
    throw StateError('sync file IO: ${invocation.memberName} $path');
  }
}

const String _kNetSegment = '__fushi_suite_default_net__';

void main() {
  test('普通 test()：必达 / 有界探测都走异步 exists，零同步文件调用', () async {
    final List<String> syncCalls = <String>[];
    final Zone outer = Zone.current;
    await IOOverrides.runZoned<Future<void>>(
      () async {
        const String video = '/mnt/$_kNetSegment/show/ep1.mkv';
        expect(await awaitMediaPathExists(video), isTrue);
        expect(await probeMediaPath(video), MediaPathPresence.present);
        expect(await awaitLocalMediaFileExists(video), isTrue);
        expect(await probeVideoMember(video), MediaPathPresence.present);
      },
      createFile: (String path) => path.contains(_kNetSegment)
          ? _AsyncOnlyFile(path, syncCalls)
          : outer.run(() => File(path)),
    );
    expect(
      syncCalls,
      isEmpty,
      reason: '套件默认不得把生产的异步判存在换成同步 existsSync（BUG-5621）',
    );
  });

  testWidgets('组件测试（FakeAsync）：探测就地作答，不留超时定时器', (WidgetTester tester) async {
    final Directory tmp = Directory.systemTemp.createTempSync(
      'fushi_probe_suite_default',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    final File present = File('${tmp.path}/a.mkv')..writeAsBytesSync(<int>[0]);
    final String missing = '${tmp.path}/b.mkv';

    // 不 pump、不 runAsync：FakeAsync 里只有微任务会被推进，真实 I/O 的完成推不动。
    // 就地作答时这两个 await 能回来，且探测配的超时定时器随即取消（用例结束时
    // `A Timer is still pending` 的检查即断言）。
    expect(await probeMediaPath(present.path), MediaPathPresence.present);
    expect(await probeMediaPath(missing), MediaPathPresence.missing);
    expect(await awaitMediaPathExists(present.path), isTrue);
  });
}

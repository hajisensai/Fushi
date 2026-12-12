import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/startup/startup_preparation.dart';

import '../helpers/test_platform_services.dart';

void main() {
  test('诊断目录创建失败后，下次显式加载失效失败结果，并发读只创建一次', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'init-log-test-',
    );
    addTearDown(() => root.delete(recursive: true));
    final File conflict = await File('${root.path}/logs').create();
    int attempts = 0;
    final StartupTask<Directory> logs = StartupTask<Directory>(() {
      attempts++;
      return Directory(conflict.path).create(recursive: true);
    });
    final Future<Directory> failed = logs.run();
    expect(logs.run(), same(failed));
    await expectLater(failed, throwsA(isA<FileSystemException>()));
    await conflict.delete();
    final Directory result = await logs.run();
    expect(await logs.run(), same(result));
    expect(attempts, 2);
  });

  test('装配失败由模型统一落屏，重试补齐失败的预载，成功步骤不重装', () async {
    final AppModel model = AppModel(testPlatformServices());
    addTearDown(model.dispose);
    final List<String> events = <String>[];
    bool fail = true;
    model.startupPreparation
      ..add(() async {
        events.add('logs');
      })
      ..parallel(<Future<void> Function()>[
        () async {
          events.add('diagnostics');
        },
        () async {
          events.add('scripts');
          if (fail) throw StateError('asset inaccessible');
        },
      ])
      ..add(() async {
        events.add('delegates');
        // 用末尾哨兵停在平台和数据库 IO 之前，真实执行初始化守卫与失败出口。
        throw StateError('model boundary');
      });
    await model.initialise();
    expect(model.initError, contains('asset inaccessible'));
    expect(events, <String>['logs', 'diagnostics', 'scripts']);
    fail = false;
    await model.retryInitialise();
    expect(model.initError, contains('model boundary'));
    expect(events, <String>[
      'logs',
      'diagnostics',
      'scripts',
      'scripts',
      'delegates',
    ]);
  });

  testWidgets('前置步骤已过 20 秒时重试，必须等待同一轮任务，后续装配只执行一次', (
    WidgetTester tester,
  ) async {
    final AppModel model = AppModel(testPlatformServices());
    addTearDown(model.dispose);
    final Completer<void> loading = Completer<void>();
    int starts = 0;
    int entered = 0;
    model.startupPreparation
      ..add(() {
        starts++;
        return loading.future;
      })
      ..add(() async {
        entered++;
        throw StateError('model boundary');
      });
    final Future<void> initial = model.initialise();
    await tester.pump(const Duration(seconds: 21));
    bool retried = false;
    final Future<void> retry = model.retryInitialise().then((_) {
      retried = true;
    });
    await tester.pump();
    expect(starts, 1);
    expect(entered, 0);
    expect(retried, isFalse);
    loading.complete();
    await tester.pump();
    await Future.wait<void>(<Future<void>>[initial, retry]);
    expect(entered, 1);
    expect(model.initError, contains('model boundary'));
  });
}

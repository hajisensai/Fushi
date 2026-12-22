import 'dart:io' show Directory, File, Platform;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, PlatformException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
// BUG-2499 守卫要驱动插件内部的 image XML 序列化（未导出）；补丁没打上时这里
// 直接暴露，胜过线上静默丢图。
// ignore: implementation_imports
import 'package:flutter_local_notifications_windows/src/details/xml/image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'package:fushi/src/models/app_updates_host.dart';
import 'package:fushi/src/updates/local_update_notifier.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/updates/update_notifier.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';

/// 系统通知后端的两条纯函数契约：
/// ① Windows 按钮把「按钮 id + 本体载荷」编进 arguments 再拆回来（插件在 Windows
///   上把 payload 与 actionId 都填成被点元素的 arguments，本体载荷会丢）；
/// ② 本地化文案：单条带发布时刻与两个按钮，多条汇总不带时刻；
/// ③ Windows 头部图标：随包资产路径全是本机分隔符，且每条 toast 自带
///   `appLogoOverride`（注册表 `IconUri` 那条路在实机上头部可以是空的）。
/// 外加一条 method channel 级守卫（BUG-2498）：初始化绝不向系统申请权限。
/// 再加一组 Windows 图片路径守卫（BUG-2499）：头部图标路径分隔符归一；toast
/// 配图 `src` 不得百分号编码（渲染器不解码非 ASCII，图会静默丢）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BUG-2498：ensureReady 不申请权限，申请只在 requestPermission', () {
    // 插件五端共用这一条 channel（platform_flutter_local_notifications.dart）。
    const MethodChannel channel = MethodChannel(
      'dexterous.com/flutter/local_notifications',
    );
    late List<String> calls;
    late bool enabled;

    setUp(() {
      calls = <String>[];
      enabled = false;
      // 插件按 defaultTargetPlatform 分派实现；本仓 notifier 也按它分派，于是
      // 在 Windows 测试宿主上能真走到 Android 分支——否则这条守卫就是空壳。
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      // 测试里没有插件注册表，手动把 Android 实现挂成平台实例。
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call.method);
            switch (call.method) {
              case 'initialize':
                return true;
              case 'getNotificationAppLaunchDetails':
                return null;
              case 'areNotificationsEnabled':
                return enabled;
              case 'requestNotificationsPermission':
                enabled = true;
                return true;
              default:
                return null;
            }
          });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      '初始化只做 initialize + 冷启动回放，不碰 requestNotificationsPermission',
      () async {
        final LocalUpdateNotifier notifier = LocalUpdateNotifier(
          appName: 'Fushi',
          onResponse: (_) {},
          windowsIconPath: 'unused',
        );
        expect(await notifier.ensureReady(), isTrue);
        expect(calls, <String>[
          'initialize',
        ], reason: '初始化不回放冷启动点击——回放是启动期单独一步');
        await notifier.replayLaunchResponse();
        expect(calls, <String>[
          'initialize',
          'getNotificationAppLaunchDetails',
        ]);
        expect(
          calls,
          isNot(contains('requestNotificationsPermission')),
          reason: '启动期弹系统权限框 = 退出新手引导即在 MIUI 上被连坐杀掉',
        );

        expect(await notifier.hasPermission(), isFalse);
        expect(calls.last, 'areNotificationsEnabled', reason: '查询只查询');
        expect(calls, isNot(contains('requestNotificationsPermission')));
      },
    );

    test('requestPermission 才真的申请，且申请前不重复初始化', () async {
      final LocalUpdateNotifier notifier = LocalUpdateNotifier(
        appName: 'Fushi',
        windowsIconPath: 'unused',
      );
      expect(await notifier.ensureReady(), isTrue);
      expect(await notifier.requestPermission(), isTrue);
      expect(
        calls.where((String m) => m == 'requestNotificationsPermission'),
        hasLength(1),
      );
      expect(
        calls.where((String m) => m == 'initialize'),
        hasLength(1),
        reason: '申请复用已有初始化',
      );
      expect(await notifier.hasPermission(), isTrue);
    });
  });

  // 插件在 Darwin 上让 initialize 返回「授权结果」：三个权限参数全 false 时不弹框、
  // 直接回 false。把它当成初始化失败，权限申请就永远发不出去。
  group('BUG-6297：Apple 上 initialize 回 false 不是初始化失败', () {
    const MethodChannel channel = MethodChannel(
      'dexterous.com/flutter/local_notifications',
    );
    late List<MethodCall> calls;
    late bool authorised;
    late bool initialiseThrows;

    void install(TargetPlatform platform) {
      calls = <MethodCall>[];
      authorised = false;
      initialiseThrows = false;
      debugDefaultTargetPlatformOverride = platform;
      if (platform == TargetPlatform.iOS) {
        IOSFlutterLocalNotificationsPlugin.registerWith();
      } else {
        MacOSFlutterLocalNotificationsPlugin.registerWith();
      }
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            final Map<Object?, Object?> args = call.arguments is Map
                ? call.arguments as Map<Object?, Object?>
                : const <Object?, Object?>{};
            switch (call.method) {
              case 'initialize':
                if (initialiseThrows) throw PlatformException(code: 'boom');
                // 与原生 requestPermissionsImpl 同口径：一项都没要 → false。
                return args['requestAlertPermission'] == true ||
                    args['requestSoundPermission'] == true ||
                    args['requestBadgePermission'] == true;
              case 'requestPermissions':
                return authorised = true;
              case 'checkPermissions':
                return <String, Object?>{
                  'isEnabled': authorised,
                  'isAlertEnabled': authorised,
                  'isBadgeEnabled': authorised,
                  'isSoundEnabled': false,
                  'isProvisionalEnabled': false,
                  'isCriticalEnabled': false,
                };
              default:
                return null;
            }
          });
    }

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    Iterable<String> methods() => calls.map((MethodCall c) => c.method);

    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    ]) {
      test('${platform.name}：就绪不等于授权，用户打开开关才真的申请', () async {
        install(platform);
        final LocalUpdateNotifier notifier = LocalUpdateNotifier(
          appName: 'Fushi',
          windowsIconPath: 'unused',
        );
        expect(await notifier.ensureReady(), isTrue);
        expect(await notifier.hasPermission(), isFalse);
        expect(
          methods(),
          isNot(contains('requestPermissions')),
          reason: '初始化与查询都不弹系统框（BUG-2498）',
        );

        expect(await notifier.requestPermission(), isTrue);
        final MethodCall request = calls.singleWhere(
          (MethodCall c) => c.method == 'requestPermissions',
        );
        expect((request.arguments as Map<Object?, Object?>)['alert'], isTrue);
        expect(await notifier.hasPermission(), isTrue);

        await notifier.notify(
          const UpdateNotification(id: 1, title: 'x', body: 'y'),
        );
        expect(methods(), contains('show'));
      });

      test('${platform.name}：initialize 抛异常才是初始化失败', () async {
        install(platform);
        initialiseThrows = true;
        final LocalUpdateNotifier notifier = LocalUpdateNotifier(
          appName: 'Fushi',
          windowsIconPath: 'unused',
        );
        expect(await notifier.ensureReady(), isFalse);
        expect(await notifier.requestPermission(), isFalse);
        expect(methods(), isNot(contains('requestPermissions')));
      });
    }
  });

  group('decodeNotificationResponse', () {
    const String payload =
        '{"kind":"video_episode","entryId":"video_episode:1"}';

    test('Windows 按钮：arguments 自带载荷，拆成 (payload, actionId)', () {
      final String arguments = encodeWindowsActionArguments('open', payload);
      final UpdateNotificationResponse response = decodeNotificationResponse(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          payload: arguments,
          actionId: arguments,
        ),
      );
      expect(response.actionId, 'open');
      expect(response.payload, payload);
    });

    test('点本体：payload 原样、actionId 为 null（哪怕插件填了东西）', () {
      final UpdateNotificationResponse response = decodeNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: payload,
          actionId: payload,
        ),
      );
      expect(response.actionId, isNull);
      expect(response.payload, payload);
    });

    test('Android/Linux 按钮：payload 与 actionId 本来分开，直接透传', () {
      final UpdateNotificationResponse response = decodeNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          payload: payload,
          actionId: 'view_all',
        ),
      );
      expect(response.actionId, 'view_all');
      expect(response.payload, payload);
    });
  });

  group('Windows 头部图标', () {
    test('bundledAssetPath 不把 asset 名里的 / 混进本机路径', () {
      final String path = LocalUpdateNotifier.bundledAssetPath(
        kWindowsNotificationIconAsset,
      );
      expect(path, endsWith(p.join('assets', 'meta', 'icon.png')));
      if (Platform.isWindows) {
        expect(
          path,
          isNot(contains('/')),
          reason: '混合斜杠写进注册表 IconUri 后 toast 头部是空的',
        );
      }
    });

    test('每条 toast 自带 appLogoOverride 指向随包图标', () {
      if (!Platform.isWindows) return;
      final Directory dir = Directory.systemTemp.createTempSync('fushi_toast');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File icon = File(p.join(dir.path, 'icon.png'))
        ..writeAsBytesSync(<int>[0x89, 0x50, 0x4E, 0x47]);
      final LocalUpdateNotifier notifier = LocalUpdateNotifier(
        appName: 'Fushi',
        windowsIconPath: icon.path,
      );
      final WindowsNotificationDetails details = notifier
          .windowsDetailsForTesting(
            const UpdateNotification(id: 1, title: '2.6.0', body: ''),
          );
      final List<WindowsImage> logos = details.images
          .where(
            (WindowsImage image) =>
                image.placement == WindowsImagePlacement.appLogoOverride,
          )
          .toList();
      expect(logos, hasLength(1));
      expect(logos.single.uri, Uri.file(icon.path, windows: true));
    });

    test('图标文件不在就不挂：挂个不存在的路径是坏图，不是没图', () {
      if (!Platform.isWindows) return;
      final LocalUpdateNotifier notifier = LocalUpdateNotifier(
        appName: 'Fushi',
        windowsIconPath: p.join(Directory.systemTemp.path, 'nope', 'x.png'),
      );
      final WindowsNotificationDetails details = notifier
          .windowsDetailsForTesting(
            const UpdateNotification(id: 1, title: '2.6.0', body: ''),
          );
      expect(details.images, isEmpty);
    });
  });

  group('localizedUpdateNotificationText', () {
    test('单条：副标题 · MM-dd HH:mm，两个按钮', () {
      final DateTime published = DateTime(2026, 9, 10, 18, 30);
      final UpdateNotificationText text =
          AppUpdatesHost.localizedUpdateNotificationText(
            UpdateFeedKind.videoEpisode,
            <UpdateFeedDraft>[
              UpdateFeedDraft(
                kind: UpdateFeedKind.videoEpisode,
                targetKey: '1',
                title: 'グロウアップショウ',
                subtitle: 'S01E02 · 1080p',
                publishedAt: published.millisecondsSinceEpoch,
              ),
            ],
          );
      expect(text.title, 'グロウアップショウ');
      expect(text.body, 'S01E02 · 1080p · 09-10 18:30');
      expect(text.openLabel, isNotEmpty);
      expect(text.viewAllLabel, isNotEmpty);
    });

    test('单条无副标题无时刻：正文只剩空串，不留孤零零的分隔符', () {
      final UpdateNotificationText text =
          AppUpdatesHost.localizedUpdateNotificationText(
            UpdateFeedKind.appRelease,
            const <UpdateFeedDraft>[
              UpdateFeedDraft(
                kind: UpdateFeedKind.appRelease,
                targetKey: '2.4.0',
                title: '2.4.0',
              ),
            ],
          );
      expect(text.body, '');
    });

    test('多条：汇总句不带时刻（时刻属于谁说不清）', () {
      final UpdateNotificationText text =
          AppUpdatesHost.localizedUpdateNotificationText(
            UpdateFeedKind.videoEpisode,
            <UpdateFeedDraft>[
              for (int i = 1; i <= 3; i++)
                UpdateFeedDraft(
                  kind: UpdateFeedKind.videoEpisode,
                  targetKey: '$i',
                  title: 'Show',
                  subtitle: 'S01E0$i',
                  publishedAt: 1700000000000,
                ),
            ],
          );
      expect(text.body, contains('S01E01'));
      expect(text.body, isNot(contains(':')));
      expect(text.body, contains('2'));
    });
  });

  group('BUG-2499：Windows toast 图片路径', () {
    test('bundledAssetPath 输出宿主原生分隔符（IconUri 混合分隔符不出图标）', () {
      final String path = LocalUpdateNotifier.bundledAssetPath(
        kWindowsNotificationIconAsset,
      );
      expect(path, p.normalize(path));
      expect(p.split(path).sublist(p.split(path).length - 3), <String>[
        'assets',
        'meta',
        'icon.png',
      ]);
      expect(p.isAbsolute(path), isTrue);
    });

    test('file 配图的 src 是裸 Windows 路径，非 ASCII 不百分号编码', () {
      const String cover =
          r'D:\HIBIKI\video_covers\video_グロウアップショウ ～ひまわり～ (2026) - S01E08.jpg';
      final XmlBuilder builder = XmlBuilder();
      WindowsImage(
        Uri.file(cover, windows: true),
        altText: 'cover',
        placement: WindowsImagePlacement.hero,
      ).buildXml(builder);
      final XmlElement image = builder.buildDocument().rootElement;
      expect(
        image.getAttribute('src'),
        cover,
        reason:
            'ci/patches/hosted/flutter_local_notifications_windows-2.0.1 '
            '没打上（跑 ci/apply-patches.sh）：src 被 Uri.file 百分号编码后 '
            'Windows 不渲染非 ASCII 路径的配图',
      );
      expect(image.getAttribute('placement'), 'hero');
    });

    test('非 file scheme 的配图保持 URI 原样', () {
      final XmlBuilder builder = XmlBuilder();
      WindowsImage(
        Uri.parse('ms-appx:///assets/meta/icon.png'),
        altText: 'icon',
      ).buildXml(builder);
      expect(
        builder.buildDocument().rootElement.getAttribute('src'),
        'ms-appx:///assets/meta/icon.png',
      );
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_media_actions.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart' show XFile;

import '../helpers/pump_real_until.dart';

void main() {
  final MemoryImage image = MemoryImage(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    ),
  );

  testWidgets('复制图片解析原图并转成 PNG，不依赖缩略图大小', (WidgetTester tester) async {
    final Uint8List? bytes = await tester.runAsync<Uint8List?>(
      () => srsImagePng(image),
    );
    expect(bytes, isNotNull);
    expect(bytes!.take(8), <int>[137, 80, 78, 71, 13, 10, 26, 10]);
  });

  testWidgets('缩放界面右键封面提供复制和放大，链接只归左键', (WidgetTester tester) async {
    int links = 0;
    await tester.pumpWidget(
      ShortcutBindingScope(
        registry: FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows),
        child: FushiAppUiScale(
          scale: 1.25,
          child: MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: false,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Scaffold(
              body: ProviderScope(
                child: Center(
                  child: SrsImageActions(
                    provider: image,
                    picture: () => const SizedBox.square(dimension: 200),
                    onLink: () => links++,
                    child: const SizedBox.square(dimension: 100),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final Finder cover = find.byType(SrsImageActions);
    await tester.tap(cover);
    expect(links, 1);
    final TestGesture mouse = await tester.startGesture(
      tester.getCenter(cover),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.text(t.reader_copy_image), findsOneWidget);
    await tester.tap(find.text(t.srs_review_layout_image_large));
    await tester.pumpAndSettle();
    expect(links, 1);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    // 复习库的作用域在页面内部，根导航器的看图路由也要沿用它。
    expect(
      ProviderScope.containerOf(
        tester.element(find.byType(InteractiveViewer)),
        listen: false,
      ),
      same(ProviderScope.containerOf(tester.element(cover), listen: false)),
    );
    await tester.tap(find.byType(InteractiveViewer));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  group('BUG-6268：复习视频片段保存按平台分流（移动端走系统分享，桌面走 saveFile）', () {
    late Directory tmp;
    late File videoFile;

    setUp(() {
      LocaleSettings.setLocale(AppLocale.en);
      tmp = Directory.systemTemp.createTempSync('srs_media_actions_test_');
      videoFile = File(p.join(tmp.path, 'clip_001.mp4'))
        ..writeAsBytesSync(<int>[0, 1, 2, 3, 4, 5]);
      debugSrsMediaDesktopSaveFileOverride = null;
      debugSrsMediaMobileShareOverride = null;
      debugDefaultTargetPlatformOverride = null;
    });

    tearDown(() {
      debugSrsMediaDesktopSaveFileOverride = null;
      debugSrsMediaMobileShareOverride = null;
      debugDefaultTargetPlatformOverride = null;
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Widget hostApp({required File file}) => TranslationProvider(
      child: MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: false,
        ),
        builder: (BuildContext context, Widget? child) =>
            FushiGlassScope(child: child!),
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (BuildContext context) => ElevatedButton(
                key: const ValueKey<String>('open-video-menu'),
                onPressed: () => unawaited(
                  showSrsVideoMenu(
                    context,
                    const Offset(200, 200),
                    expand: () async {},
                    frame: () async => Uint8List(0),
                    file: file,
                  ),
                ),
                child: const Text('Menu'),
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('Android 右键菜单点保存视频：走移动端分享交付，不调桌面 saveFile', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        int desktopCalls = 0;
        final List<(List<XFile>, String?)> shared = <(List<XFile>, String?)>[];

        debugSrsMediaDesktopSaveFileOverride =
            ({required String dialogTitle, required String fileName}) async {
              desktopCalls++;
              return p.join(tmp.path, 'should_not_be_used.mp4');
            };
        debugSrsMediaMobileShareOverride =
            (List<XFile> files, {String? subject}) async {
              shared.add((files, subject));
              return true;
            };

        await tester.pumpWidget(hostApp(file: videoFile));
        await tester.tap(find.byKey(const ValueKey<String>('open-video-menu')));
        await tester.pumpAndSettle();

        await tester.tap(find.text(t.feedback_dev_video_save));
        await pumpRealUntil(
          tester,
          () => shared.length == 1,
          what: '移动端分享交付已调用',
        );

        expect(desktopCalls, 0, reason: '移动端不得调用不带 bytes 的桌面 saveFile');
        expect(shared, hasLength(1));
        expect(shared.single.$1, hasLength(1));
        expect(shared.single.$1.single.path, videoFile.path);
        expect(shared.single.$1.single.name, 'clip_001.mp4');
        expect(shared.single.$2, 'clip_001.mp4');
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('iOS saveSrsMediaFile：走移动端分享交付，不调桌面 saveFile', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      int desktopCalls = 0;
      final List<(List<XFile>, String?)> shared = <(List<XFile>, String?)>[];

      final bool saved = await saveSrsMediaFile(
        videoFile,
        dialogTitle: 'Save video',
        desktopSaveFile:
            ({required String dialogTitle, required String fileName}) async {
              desktopCalls++;
              return null;
            },
        mobileShare: (List<XFile> files, {String? subject}) async {
          shared.add((files, subject));
          return true;
        },
      );

      expect(saved, isTrue);
      expect(desktopCalls, 0);
      expect(shared, hasLength(1));
      expect(shared.single.$1.single.path, videoFile.path);
      expect(shared.single.$2, 'clip_001.mp4');
    });

    testWidgets('Windows 右键菜单点保存视频：走桌面 saveFile（不传 bytes）并复制文件', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final String destPath = p.join(tmp.path, 'exported_clip.mp4');
        final List<(String, String)> pickerCalls = <(String, String)>[];
        int mobileCalls = 0;

        debugSrsMediaDesktopSaveFileOverride =
            ({required String dialogTitle, required String fileName}) async {
              pickerCalls.add((dialogTitle, fileName));
              return destPath;
            };
        debugSrsMediaMobileShareOverride =
            (List<XFile> files, {String? subject}) async {
              mobileCalls++;
              return true;
            };

        await tester.pumpWidget(hostApp(file: videoFile));
        await tester.tap(find.byKey(const ValueKey<String>('open-video-menu')));
        await tester.pumpAndSettle();

        await tester.tap(find.text(t.feedback_dev_video_save));
        await pumpRealUntil(
          tester,
          () => File(destPath).existsSync(),
          what: '桌面另存完成文件复制',
        );

        expect(mobileCalls, 0);
        expect(pickerCalls, <(String, String)>[
          (t.feedback_dev_video_save, 'clip_001.mp4'),
        ]);
        expect(File(destPath).existsSync(), isTrue);
        expect(File(destPath).readAsBytesSync(), <int>[0, 1, 2, 3, 4, 5]);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('桌面取消或选中原路径本身时返回 false 且不抛错', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;

      final bool cancelled = await saveSrsMediaFile(
        videoFile,
        dialogTitle: 'Save video',
        desktopSaveFile:
            ({required String dialogTitle, required String fileName}) async =>
                null,
      );
      expect(cancelled, isFalse);

      final bool samePath = await saveSrsMediaFile(
        videoFile,
        dialogTitle: 'Save video',
        desktopSaveFile:
            ({required String dialogTitle, required String fileName}) async =>
                videoFile.path,
      );
      expect(samePath, isFalse);
    });
  });
}

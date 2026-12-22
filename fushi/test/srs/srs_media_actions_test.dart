import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_media_actions.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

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

  group('复习视频片段保存按平台分流（BUG-6324）', () {
    late Directory tmp;
    late File video;
    late _SavePicker picker;
    late List<String> shared;
    late Future<bool> Function(String path)? previousHandoff;
    late Future<Directory> Function()? previousStaging;

    setUp(() {
      LocaleSettings.setLocale(AppLocale.en);
      tmp = Directory.systemTemp.createTempSync('srs_media_actions_test_');
      video = File(p.join(tmp.path, 'clip_001.mp4'))
        ..writeAsBytesSync(<int>[0, 1, 2, 3, 4, 5]);
      picker = _SavePicker();
      FilePicker.platform = picker;
      shared = <String>[];
      previousHandoff = FushiShare.fileHandoffWithoutShareSheet;
      previousStaging = FushiShare.androidShareStagingRoot;
      FushiShare.androidShareStagingRoot = null;
      FushiShare.fileHandoffWithoutShareSheet = (String path) async {
        shared.add(path);
        return true;
      };
    });

    tearDown(() {
      debugHostPlatformOverride = null;
      FushiShare.fileHandoffWithoutShareSheet = previousHandoff;
      FushiShare.androidShareStagingRoot = previousStaging;
      tmp.deleteSync(recursive: true);
    });

    Future<void> save(WidgetTester tester) async {
      await tester.pumpWidget(
        TranslationProvider(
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
              body: Builder(
                builder: (BuildContext context) => TextButton(
                  onPressed: () => unawaited(
                    showSrsVideoMenu(
                      context,
                      const Offset(200, 200),
                      expand: () async {},
                      frame: () async => Uint8List(0),
                      file: video,
                    ),
                  ),
                  child: const Text('Menu'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.feedback_dev_video_save));
    }

    for (final HostPlatform platform in <HostPlatform>[
      HostPlatform.android,
      HostPlatform.ios,
    ]) {
      testWidgets('${platform.wireName}：交给系统分享，不碰要 bytes 的 saveFile', (
        WidgetTester tester,
      ) async {
        debugHostPlatformOverride = platform;
        await save(tester);
        await pumpRealUntil(
          tester,
          () => shared.isNotEmpty || picker.fileNames.isNotEmpty,
          what: '保存动作走到了某个出口',
        );
        expect(picker.fileNames, isEmpty);
        expect(shared, <String>[video.path]);
        await tester.pumpAndSettle();
      });
    }

    testWidgets('桌面：另存为并复制原文件', (WidgetTester tester) async {
      debugHostPlatformOverride = HostPlatform.windows;
      final File dest = File(p.join(tmp.path, 'exported.mp4'));
      picker.path = dest.path;
      await save(tester);
      // 屏障：文件已写完，走哪个出口在这之前就定了。
      await pumpRealUntil(
        tester,
        () => dest.existsSync() && dest.lengthSync() == 6,
        what: '桌面另存完成复制',
      );
      expect(shared, isEmpty);
      expect(picker.fileNames, <String?>['clip_001.mp4']);
      expect(dest.readAsBytesSync(), <int>[0, 1, 2, 3, 4, 5]);
      await tester.pumpAndSettle();
    });
  });
}

/// 只记另存为请求的选择器。
class _SavePicker extends FilePicker {
  final List<String?> fileNames = <String?>[];
  String? path;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    fileNames.add(fileName);
    return path;
  }
}

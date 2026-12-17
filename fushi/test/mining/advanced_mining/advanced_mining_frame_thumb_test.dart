import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_sections.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-6269：高级制卡的帧缩略图取不到帧时要明说「截不到」，不能留一块不声不响的
/// 空白（Linux 上「查词时的帧」截不到，用户只看到灰框）。三态：取帧中 = 进度条，
/// 取到 = 图，取不到 / 宿主抛错 = 占位说明（抛错还要进错误日志）。
void main() {
  const ValueKey<String> loading = ValueKey<String>(
    'advanced-mining-frame-loading',
  );
  const ValueKey<String> unavailable = ValueKey<String>(
    'advanced-mining-frame-unavailable',
  );

  setUp(() async {
    await ErrorLogService.instance.clear();
  });

  Future<void> pumpThumb(
    WidgetTester tester,
    Future<Uint8List?> Function(int atMs) frameAt, {
    int atMs = 1000,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: const <ThemeExtension<dynamic>>[
            FushiGlassTheme(FushiGlassMaterial.off),
          ],
        ),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              height: 72,
              child: AdvancedMiningFrameThumb(atMs: atMs, frameAt: frameAt),
            ),
          ),
        ),
      ),
    );
  }

  /// 防抖到点 + 宿主应答 + 切换动画走完。
  Future<void> settle(WidgetTester tester) async {
    await tester.pump(AdvancedMiningFrameThumb.debounce);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('shows progress while the first frame is on its way', (
    WidgetTester tester,
  ) async {
    final Completer<Uint8List?> pending = Completer<Uint8List?>();
    await pumpThumb(tester, (int _) => pending.future);
    await settle(tester);
    expect(find.byKey(loading), findsOneWidget);
    expect(find.byKey(unavailable), findsNothing);
    pending.complete(null);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a frame the host could not capture says so', (
    WidgetTester tester,
  ) async {
    await pumpThumb(tester, (int _) async => null);
    await settle(tester);
    expect(find.byKey(unavailable), findsOneWidget);
    expect(
      find.text(t.popup_advanced_mining_image_frame_unavailable),
      findsOneWidget,
    );
    expect(find.byKey(loading), findsNothing);
    // 返回 null 是宿主的正常应答（原因由宿主自己记），缩略图不重复记。
    expect(ErrorLogService.instance.entries, isEmpty);
  });

  testWidgets('a throwing host is logged and shown as unavailable', (
    WidgetTester tester,
  ) async {
    await pumpThumb(tester, (int _) async => throw StateError('no frame'));
    await settle(tester);
    expect(find.byKey(unavailable), findsOneWidget);
    final ErrorLogEntry entry = ErrorLogService.instance.entries.single;
    expect(entry.source, 'advancedMining.frameThumb');
    expect(entry.error, contains('no frame'));
  });

  testWidgets('a failure after a good frame does not keep the stale frame', (
    WidgetTester tester,
  ) async {
    // 1×1 透明 PNG：只看换上了 Image，不等解码。
    final Uint8List png = Uint8List.fromList(<int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]);
    Future<Uint8List?> frameAt(int atMs) async => atMs == 1000 ? png : null;

    await pumpThumb(tester, frameAt);
    await settle(tester);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byKey(unavailable), findsNothing);

    // 挪到下一帧，宿主截不到：不能把上一帧顶着新时间戳留着。
    await pumpThumb(tester, frameAt, atMs: 1042);
    await settle(tester);
    expect(find.byKey(unavailable), findsOneWidget);
    expect(find.byType(Image), findsNothing);

    // 再挪回去取到了：失败态退场。
    await pumpThumb(tester, frameAt);
    await settle(tester);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byKey(unavailable), findsNothing);
  });
}

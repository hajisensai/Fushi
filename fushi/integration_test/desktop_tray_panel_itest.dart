import 'dart:ffi';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:ffi/ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/platform/desktop/desktop_tray.dart';
import 'package:fushi/src/platform/desktop/desktop_tray_panel.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/generate_test_image.dart';
import 'helpers/library_fixture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 本进程的 runner 主窗口。不能按标题找：用户可能正开着另一个 Fushi。
int _ownMainWindow() {
  final DynamicLibrary user32 = DynamicLibrary.open('user32.dll');
  final findWindowEx = user32
      .lookupFunction<
        IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
        int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
      >('FindWindowExW');
  final threadProcessId = user32
      .lookupFunction<
        Uint32 Function(IntPtr, Pointer<Uint32>),
        int Function(int, Pointer<Uint32>)
      >('GetWindowThreadProcessId');
  final Pointer<Utf16> cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
  final Pointer<Uint32> owner = calloc<Uint32>();
  try {
    int hwnd = 0;
    while ((hwnd = findWindowEx(0, hwnd, cls, nullptr)) != 0) {
      threadProcessId(hwnd, owner);
      if (owner.value == pid) return hwnd;
    }
    return 0;
  } finally {
    calloc.free(cls);
    calloc.free(owner);
  }
}

/// 光标移到托盘图标上 → 原生要 Dart 刷新 → 真库里收集「继续」→ 原生收下。
/// 不真的打开面板：它像系统菜单一样要拿前台焦点，会打断正在用电脑的人；打开后的
/// 键盘 / 点击 / 排版由 runner 的原生测试覆盖。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('悬停托盘图标刷新面板内容，原生侧收下', (WidgetTester tester) async {
    if (!Platform.isWindows) return;
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue);
    final AppModel appModel = await readyAppModel(tester);
    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp).first),
    );

    final Directory dir = await Directory.systemTemp.createTemp('tray_itest');
    addTearDown(() => dir.delete(recursive: true));
    final File cover = File('${dir.path}${Platform.pathSeparator}cover.png');
    await cover.writeAsBytes(
      const TestImageGenerator().pngBytes(width: 300, height: 400),
    );
    await appModel.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('tray-itest'),
        title: const Value<String>('Tray itest'),
        videoPath: Value(
          rootRegistry.toStored('${dir.path}${Platform.pathSeparator}v.mp4'),
        ),
        coverPath: Value(rootRegistry.toStored(cover.path)),
      ),
    );

    await VideoProgressStore.of(appModel.database).putPosition(
      const VideoProgressKey('tray-itest'),
      positionMs: 60000,
      at: DateTime.now().millisecondsSinceEpoch,
    );

    final int hwnd = _ownMainWindow();
    expect(hwnd, isNonZero);
    final sendMessage = DynamicLibrary.open('user32.dll')
        .lookupFunction<
          Int32 Function(IntPtr, Uint32, IntPtr, IntPtr),
          int Function(int, int, int, int)
        >('PostMessageW');
    const int trayCallback = 0x8000 + 0x80;
    const int wmMouseMove = 0x0200;
    expect(sendMessage(hwnd, trayCallback, 0, wmMouseMove), isNonZero);

    final DesktopTrayPanelSource source = container.read(
      desktopTrayPanelProvider,
    );
    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      if (source.contentForTest.continues.isNotEmpty) break;
    }
    final DesktopTrayPanelContent content = source.contentForTest;
    expect(content.continues.single.title, 'Tray itest');
    expect(content.continues.single.link, contains('tray-itest'));
    expect(content.continues.single.cover, isNotNull);
    expect(content.hints[DesktopTrayEntry.lookup], isNotEmpty);
    expect(
      await FushiChannels.tray.invokeMethod<bool>(
        'setPanelContent',
        content.toWire(),
      ),
      isTrue,
    );
  });
}

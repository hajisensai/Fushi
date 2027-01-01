import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:ffi/ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/main.dart' as app;
import 'package:fushi/src/media/video/video_hdr_output.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/site_preview_recorder.dart';
import 'test_helpers.dart';

/// 关掉合成器内 HDR 之后，主窗的新画面还能不能真正上屏（反馈 lE-3BnPkM5）。
///
/// HDR 输出用 flip 模型交换链；同一个 HWND 一旦由 flip 交换链呈现过，再建的 blt 交换链
/// `Present` 照样返回成功，但 DWM 不再显示它——引擎、Dart、日志全都正常，屏幕停在最后一帧
/// HDR 画面。所以这里不看引擎状态，只读**屏幕上的像素**：每次切换后盖一层纯色，再用
/// `GetPixel` 取窗口中心。
///
/// 必须让窗口真的在屏幕上（PrintWindow 抓不到交换链的这种失效）：
///   $env:FUSHI_TEST_TOPMOST = '1500,60,1000,700'  # 置顶，否则会被别的窗口盖住
///   powershell -File fushi/tool/run_windows_itest.ps1 -Visible `
///     -Target integration_test/video_hdr_exit_present_itest.dart
/// 给了 `FUSHI_HDR_ITEST_VIDEO=<任意视频>` 时再按反馈里的操作反复进出播放页。
const String _kBookUid = 'video/itest-hdr-exit-present';
const int _kCycles = 5;
const int _kClrInvalid = 0xFFFFFFFF;

const Color _kGreen = Color(0xFF00FF00);
const Color _kRed = Color(0xFFFF0000);
const Color _kBlue = Color(0xFF0000FF);

final class _Point extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int y;
}

final class _Rect extends Struct {
  @Int32()
  external int left;
  @Int32()
  external int top;
  @Int32()
  external int right;
  @Int32()
  external int bottom;
}

/// 读主窗中心那个像素在屏幕上的实际颜色。
class _ScreenProbe {
  _ScreenProbe() {
    final RecordingWindow? window = findOwnMainWindow();
    if (window == null) fail('找不到本进程的主窗');
    _hwnd = window.hwnd;
  }

  static final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');
  static final DynamicLibrary _gdi32 = DynamicLibrary.open('gdi32.dll');

  static final int Function(int, Pointer<Uint32>) _windowPid = _user32
      .lookupFunction<
        Uint32 Function(IntPtr, Pointer<Uint32>),
        int Function(int, Pointer<Uint32>)
      >('GetWindowThreadProcessId');
  static final int Function(int, Pointer<_Rect>) _clientRect = _user32
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<_Rect>),
        int Function(int, Pointer<_Rect>)
      >('GetClientRect');
  static final int Function(int, Pointer<_Point>) _clientToScreen = _user32
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<_Point>),
        int Function(int, Pointer<_Point>)
      >('ClientToScreen');
  static final int Function(int) _getDc = _user32
      .lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GetDC');
  static final int Function(int, int) _releaseDc = _user32
      .lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>(
        'ReleaseDC',
      );
  static final int Function(int, int, int) _getPixel = _gdi32
      .lookupFunction<
        Uint32 Function(IntPtr, Int32, Int32),
        int Function(int, int, int)
      >('GetPixel');

  static final int Function(_Point) _windowFromPoint = _user32
      .lookupFunction<IntPtr Function(_Point), int Function(_Point)>(
        'WindowFromPoint',
      );
  static final int Function(int, int) _ancestor = _user32
      .lookupFunction<IntPtr Function(IntPtr, Uint32), int Function(int, int)>(
        'GetAncestor',
      );
  static final int Function(int, Pointer<Utf16>, int) _className = _user32
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<Utf16>, Int32),
        int Function(int, Pointer<Utf16>, int)
      >('GetClassNameW');
  static final int Function(int, Pointer<_Rect>) _windowRect = _user32
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<_Rect>),
        int Function(int, Pointer<_Rect>)
      >('GetWindowRect');
  static const int _gaRoot = 2;

  late final int _hwnd;

  static String _describe(int hwnd) => using((Arena arena) {
    final Pointer<Uint32> owner = arena<Uint32>();
    _windowPid(hwnd, owner);
    final Pointer<Uint16> name = arena<Uint16>(128);
    final int length = _className(hwnd, name.cast(), 128);
    final Pointer<_Rect> rect = arena<_Rect>();
    _windowRect(hwnd, rect);
    final _Rect r = rect.ref;
    return '${name.cast<Utf16>().toDartString(length: length)} '
        'pid=${owner.value}${owner.value == pid ? '（本进程）' : ''} '
        '[${r.left},${r.top},${r.right},${r.bottom}]';
  });

  /// 窗口中心的屏幕像素；COLORREF 是 0x00BBGGRR。
  Color read() => using((Arena arena) {
    final Pointer<_Rect> rect = arena<_Rect>();
    _clientRect(_hwnd, rect);
    final Pointer<_Point> point = arena<_Point>();
    point.ref
      ..x = rect.ref.right ~/ 2
      ..y = rect.ref.bottom ~/ 2;
    _clientToScreen(_hwnd, point);
    // 被别的窗口盖住时读到的是那个窗口的像素，不能当成「画面停住」。
    final int top = _ancestor(_windowFromPoint(point.ref), _gaRoot);
    if (top != _hwnd) {
      fail(
        '测试窗口中心被别的窗口挡住（设 FUSHI_TEST_TOPMOST 再跑）：'
        '点 ${point.ref.x},${point.ref.y}；自己 ${_describe(_hwnd)}；'
        '上面 ${_describe(top)}',
      );
    }
    final int dc = _getDc(0);
    final int c = _getPixel(dc, point.ref.x, point.ref.y);
    _releaseDc(0, dc);
    if (c == _kClrInvalid) fail('GetPixel 失败：窗口不在屏幕上');
    return Color.fromARGB(255, c & 0xFF, (c >> 8) & 0xFF, (c >> 16) & 0xFF);
  });
}

bool _near(Color a, Color b) =>
    (a.r - b.r).abs() < 0.25 &&
    (a.g - b.g).abs() < 0.25 &&
    (a.b - b.b).abs() < 0.25;

void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  final bool onScreen =
      (Platform.environment['FUSHI_TEST_ONSCREEN'] ?? '').isNotEmpty;
  final String? videoPath = Platform.environment['FUSHI_HDR_ITEST_VIDEO'];

  testWidgets(
    'new frames still reach the screen after HDR output is turned off',
    (WidgetTester tester) async {
      app.main(const <String>[]);
      expect(await waitForHome(tester), isTrue);
      await tester.pump(const Duration(seconds: 2));

      final _ScreenProbe probe = _ScreenProbe();
      final NavigatorState navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );

      // 盖一层纯色并等它上屏；返回最终读到的颜色（超时则是旧画面的颜色）。
      Future<Color> paint(Color color) async {
        final OverlayEntry entry = OverlayEntry(
          builder: (_) => Positioned.fill(
            child: IgnorePointer(child: ColoredBox(color: color)),
          ),
        );
        navigator.overlay!.insert(entry);
        Color seen = probe.read();
        for (int i = 0; i < 60 && !_near(seen, color); i++) {
          await tester.pump(const Duration(milliseconds: 50));
          seen = probe.read();
        }
        entry.remove();
        await tester.pump(const Duration(milliseconds: 50));
        return seen;
      }

      Future<bool> setHdr(bool enabled) async =>
          await FushiChannels.hdrOutput.invokeMethod<bool>(
            'setCompositorHdrOutput',
            <String, Object>{
              'enabled': enabled,
              'sdrWhiteNits': kScRgbWhiteNits,
            },
          ) ??
          false;

      void check(Color seen, Color want, String step) {
        debugPrint('[hdr-exit] $step want=$want seen=$seen');
        expect(_near(seen, want), isTrue, reason: '$step：屏幕停在旧画面 $seen');
      }

      // 虚拟显示器（IddCx）上从没开过 HDR 的 blt 交换链也不上屏，这种环境测不了本条。
      check(await paint(_kGreen), _kGreen, 'baseline');
      for (int i = 0; i < _kCycles; i++) {
        expect(await setHdr(true), isTrue, reason: '补丁引擎应接受 HDR 输出');
        check(await paint(_kRed), _kRed, 'cycle $i hdr on');
        await setHdr(false);
        check(await paint(_kBlue), _kBlue, 'cycle $i hdr off');
      }

      if (videoPath == null) return;
      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp).first),
      );
      final AppModel appModel = container.read(appProvider);
      await appModel.prefsRepo.setVideoHdrOutputMode(VideoHdrOutputMode.always);
      final VideoBookRepository repo = VideoBookRepository(appModel.database);
      await repo.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value(_kBookUid),
          title: const Value('hdr exit present'),
          videoPath: Value(
            rootRegistry.toStored(File(videoPath).absolute.path),
          ),
        ),
      );
      for (int i = 0; i < _kCycles; i++) {
        unawaited(
          navigator.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => VideoFushiPage(bookUid: _kBookUid, repo: repo),
            ),
          ),
        );
        bool hdrActive = false;
        for (int t = 0; t < 120 && !hdrActive; t++) {
          await tester.pump(const Duration(milliseconds: 100));
          final Finder page = find.byType(VideoFushiPage);
          if (page.evaluate().isEmpty) continue;
          hdrActive =
              (tester.state<State<VideoFushiPage>>(page) as VideoFushiTestHooks)
                  .debugHdrCompositorActive;
        }
        expect(hdrActive, isTrue, reason: '「总是」模式下播放页应打开 HDR');
        await tester.pump(const Duration(milliseconds: 500));
        await navigator.maybePop();
        for (int t = 0; t < 60; t++) {
          await tester.pump(const Duration(milliseconds: 100));
          if (find.byType(VideoFushiPage).evaluate().isEmpty) break;
        }
        expect(find.byType(VideoFushiPage), findsNothing);
        await tester.pump(const Duration(milliseconds: 300));
        check(await paint(_kGreen), _kGreen, 'player exit $i');
      }
      await appModel.prefsRepo.setVideoHdrOutputMode(VideoHdrOutputMode.auto);
    },
    skip: !Platform.isWindows || !onScreen,
  );
}

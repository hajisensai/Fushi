import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// Source-scan guards for BUG-1916 (Windows 最大化/还原/缩放过渡露出深青「底色层」).
///
/// The Win32 runner cannot run on the Dart host, so these pin the wiring that
/// keeps the top-level window's own surface — which DWM shows for a frame
/// during maximize / restore / DPI transitions, underneath the separately
/// composed Flutter view — the same colour as the app background:
///
/// * the window class owns no background brush (the TODO-959 splash colour is
///   only the *initial* value of the per-window backdrop brush);
/// * the main window is created `WS_CLIPCHILDREN`, so WM_PAINT erases never
///   touch the pixels under the Flutter view;
/// * `WM_SIZE` refills the whole surface (under the view too, via the
///   unclipped `GetDCEx(..., DCX_CACHE)`) *before* `MoveWindow` blocks on the
///   engine's synchronous resize;
/// * `WM_ERASEBKGND` erases with that same brush and reports the erase handled;
/// * Dart's theme surface colour (`setCaptionColors`) is what replaces the
///   splash colour, and replacing it refills the surface immediately.
///
/// Comments are masked before the order checks so a stale explanatory comment
/// cannot satisfy an `indexOf` on the real call site.
///
/// Masking goes through the shared `maskComments` (see
/// `test/tools/source_guard_adoption_test.dart`) rather than a hand-rolled
/// `RegExp(r'//[^\n]*')`: that form skips block comments entirely (a
/// `/* PaintBackdrop(...) */` would satisfy a `contains`), skips trailing
/// comments, and — because it *deletes* rather than blanks — shifts every
/// later `indexOf` / `substring` offset off the original text, which is
/// exactly what the order assertions below depend on.

void main() {
  late String cpp;
  late String header;
  late String flutterWindow;
  late String mainDart;

  setUpAll(() {
    cpp = maskComments(
      File('windows/runner/win32_window.cpp').readAsStringSync(),
    );
    header = File('windows/runner/win32_window.h').readAsStringSync();
    flutterWindow = maskComments(
      File('windows/runner/flutter_window.cpp').readAsStringSync(),
    );
    mainDart = maskComments(File('lib/app_main.dart').readAsStringSync());
  });

  group('BUG-1916 Windows surface backdrop', () {
    test('window class owns no background brush', () {
      expect(
        cpp.contains('window_class.hbrBackground = nullptr;'),
        isTrue,
        reason: 'the class brush is what painted teal under the view.',
      );
      expect(
        cpp.contains('window_class.hbrBackground = CreateSolidBrush'),
        isFalse,
      );
    });

    test('main window is created WS_CLIPCHILDREN', () {
      final int styleAt = cpp.indexOf('const DWORD window_style =');
      expect(styleAt, isNonNegative);
      final int createAt = cpp.indexOf('CreateWindowEx(', styleAt);
      expect(createAt, greaterThan(styleAt));
      expect(
        cpp.indexOf('WS_CLIPCHILDREN', styleAt),
        inInclusiveRange(styleAt, createAt - 1),
        reason: 'without WS_CLIPCHILDREN WM_PAINT erases under the view.',
      );
    });

    test('WM_SIZE refills the surface before resizing the child view', () {
      final int sizeAt = cpp.indexOf('case WM_SIZE:');
      expect(sizeAt, isNonNegative);
      final int eraseAt = cpp.indexOf('case WM_ERASEBKGND:', sizeAt);
      expect(eraseAt, greaterThan(sizeAt));
      final String body = switchCaseBody(
        cpp,
        'case WM_SIZE:',
        nextLabels: const <String>['case WM_ERASEBKGND:'],
      );
      final int fillAt = body.indexOf('FillSurfaceBackdrop();');
      // 子窗 resize 的写法变过一次：BUG-2462 把裸 MoveWindow 换成了经
      // ChildResizeGate 的 SyncChildToClientArea()（裸 MoveWindow 会让引擎的
      // resize 同步器被 A->B->A 钉死目标、整窗冻结）。要守的不变式不是「调了哪个
      // 函数」，而是「动子窗之前 surface 已经是主题色」——两种写法都会阻塞到引擎
      // 呈现新尺寸的那一帧，在那之前 surface 不能是黑的。所以认任一种。
      final List<int> moveCandidates = <int>[
        body.indexOf('SyncChildToClientArea()'),
        body.indexOf('MoveWindow(child_content_'),
      ].where((int i) => i >= 0).toList();
      expect(fillAt, isNonNegative);
      expect(
        moveCandidates,
        isNotEmpty,
        reason: 'WM_SIZE must resize the child view (gate or bare MoveWindow)',
      );
      final int moveAt = moveCandidates.reduce((int a, int b) => a < b ? a : b);
      expect(
        moveAt,
        greaterThan(fillAt),
        reason:
            'resizing the child blocks until the engine presents; the resized '
            'surface must already be theme-coloured before that.',
      );
    });

    test('FillSurfaceBackdrop paints under the view with an unclipped DC', () {
      final int fnAt = cpp.indexOf('void Win32Window::FillSurfaceBackdrop()');
      expect(fnAt, isNonNegative);
      final String body = methodBody(
        cpp,
        'void Win32Window::FillSurfaceBackdrop()',
      );
      expect(
        body.contains('GetDCEx(window_handle_, nullptr, DCX_CACHE)'),
        isTrue,
        reason:
            'GetDC honours WS_CLIPCHILDREN and would skip the pixels under '
            'the view, which is exactly where the stale splash fill lives.',
      );
      expect(body.contains('PaintBackdrop(dc)'), isTrue);
      expect(body.contains('GetDC(window_handle_)'), isFalse);
    });

    test(
      'WM_ERASEBKGND erases with the instance brush and reports handled',
      () {
        final int eraseAt = cpp.indexOf('case WM_ERASEBKGND:');
        expect(eraseAt, isNonNegative);
        final int nextAt = cpp.indexOf('case WM_ACTIVATE:', eraseAt);
        expect(nextAt, greaterThan(eraseAt));
        final String body = switchCaseBody(
          cpp,
          'case WM_ERASEBKGND:',
          nextLabels: const <String>['case WM_ACTIVATE:'],
        );
        expect(
          body.contains('PaintBackdrop(reinterpret_cast<HDC>(wparam))'),
          isTrue,
        );
        expect(
          body.contains('return 1;'),
          isTrue,
          reason: 'returning 0 would let DefWindowProc erase again.',
        );
      },
    );

    test('backdrop brush starts as the splash colour, follows the theme, and '
        'refills the surface when replaced', () {
      expect(header.contains('void SetBackdropColor(COLORREF color);'), isTrue);
      expect(header.contains('void FillSurfaceBackdrop();'), isTrue);
      expect(header.contains('HBRUSH backdrop_brush_ = nullptr;'), isTrue);
      expect(
        cpp.contains(
          'backdrop_brush_(CreateSolidBrush(kInitialBackdropColor))',
        ),
        isTrue,
        reason: 'TODO-959 cold-start splash fill must survive.',
      );
      final int setAt = cpp.indexOf('void Win32Window::SetBackdropColor(');
      expect(setAt, isNonNegative);
      expect(
        methodBody(
          cpp,
          'void Win32Window::SetBackdropColor(',
        ).contains('FillSurfaceBackdrop();'),
        isTrue,
        reason:
            'replacing the brush without repainting leaves the splash '
            'colour under the view until the first maximize shows it.',
      );
      final int applyAt = flutterWindow.indexOf(
        'void FlutterWindow::ApplyCaptionColors(',
      );
      expect(applyAt, isNonNegative);
      expect(
        methodBody(
          flutterWindow,
          'void FlutterWindow::ApplyCaptionColors(',
        ).contains('SetBackdropColor(caption)'),
        isTrue,
        reason:
            'the theme surface colour pushed by Dart must drive the '
            'backdrop, or the transition frame stays teal.',
      );
    });

    test('Dart pushes the live theme surface colour as the caption colour', () {
      // The native chain above is only as good as what Dart feeds it: if the
      // app stopped pushing cs.surface, the brush would stay at the splash
      // colour forever while every native guard still passed.
      final int callAt = mainDart.indexOf(
        'WindowCaptionChannel.setCaptionColors(',
      );
      expect(callAt, isNonNegative);
      final String call = enclosingCall(
        mainDart,
        callAt + 'WindowCaptionChannel.setCaptionColors('.length,
      ).text;
      expect(
        RegExp(r'caption:\s*settled\.surface(?![A-Za-z0-9_])').hasMatch(call),
        isTrue,
        reason:
            'the caption/backdrop colour must be the theme surface colour '
            '(the page background), not any other role.',
      );
      // 2026-10-09: and it must be the SETTLED (target) theme's surface, not the
      // per-frame lerped `Theme.of(context)` the builder sees under
      // AnimatedTheme — every distinct colour makes the runner repaint the
      // whole window backdrop, so a theme / dark-mode switch flashed the page
      // a dozen times.
      expect(
        RegExp(r'settledTheme\s*=\s*fushiSettledTheme\(').hasMatch(mainDart),
        isTrue,
        reason:
            'caption colours must come from fushiSettledTheme(...), not '
            'from the animated Theme.of(context) inside MaterialApp.builder',
      );
      expect(
        RegExp(r'settled\s*=\s*settledTheme\.colorScheme').hasMatch(mainDart),
        isTrue,
      );
    });
  });
}

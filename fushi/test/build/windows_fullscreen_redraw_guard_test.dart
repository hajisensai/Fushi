import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

// Native presentation needs device coverage; these guards pin the scheduling
// contract, including the equal-client-size path where WM_SIZE is insufficient.
void main() {
  test(
    'fullscreen presents after native restoration and before channel reply',
    () {
      final String source = maskComments(
        File('windows/runner/flutter_window.cpp').readAsStringSync(),
      );
      // 方法分发由生成的 fushi_channels::DispatchWindow 做，处理体是成员函数。
      final int start = source.indexOf(
        'void FlutterWindow::WindowSetFullscreen(',
      );
      final int end = source.indexOf(
        'void FlutterWindow::WindowIsFullscreen(',
        start,
      );
      expect(start, isNonNegative);
      expect(end, greaterThan(start));
      final String handler = methodBody(
        source,
        'void FlutterWindow::WindowSetFullscreen(',
      );
      final int before = handler.indexOf(
        'const bool was_fullscreen = IsFullscreen();',
      );
      final int transition = handler.indexOf('SetFullscreen(enter);');
      final int redraw = handler.indexOf('flutter_controller_->ForceRedraw();');
      final int reply = handler.indexOf('result->Success();');
      expect(before, isNonNegative);
      expect(transition, greaterThan(before));
      expect(redraw, greaterThan(transition));
      expect(reply, greaterThan(redraw));
      expect(
        handler,
        contains(
          'if (flutter_controller_ && was_fullscreen != IsFullscreen())',
        ),
        reason:
            'Only a completed transition with a live controller schedules a frame.',
      );
      expect('ForceRedraw'.allMatches(handler), hasLength(1));
      expect(handler, isNot(contains('SetWindowPos(')));
      expect(handler, isNot(contains('SetTimer(')));
    },
  );
}

import 'dart:io';

import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart'
    show LinuxWebViewRuntimeStatus;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';

/// 片段导出只剩 WebView HTML 渲染一条路（BUG-6137）：缺运行时必须在导出入口
/// 提前说清，而不是渲染到一半才 textRenderFailed。
void main() {
  group('audiobookClipMissingRuntimeFrom', () {
    test('Linux 后端不可用 -> linuxWpe；可用 -> null', () {
      expect(
        audiobookClipMissingRuntimeFrom(
          isLinux: true,
          isWindows: false,
          linuxStatus: const LinuxWebViewRuntimeStatus(
            available: false,
            error: 'libwpe missing',
          ),
        ),
        AudiobookClipMissingRuntime.linuxWpe,
      );
      expect(
        audiobookClipMissingRuntimeFrom(
          isLinux: true,
          isWindows: false,
          linuxStatus: const LinuxWebViewRuntimeStatus(available: true),
        ),
        isNull,
      );
    });

    test('Windows 无 WebView2 版本 -> windowsWebView2；有版本 -> null', () {
      for (final String? v in <String?>[null, '']) {
        expect(
          audiobookClipMissingRuntimeFrom(
            isLinux: false,
            isWindows: true,
            windowsWebView2Version: v,
          ),
          AudiobookClipMissingRuntime.windowsWebView2,
        );
      }
      expect(
        audiobookClipMissingRuntimeFrom(
          isLinux: false,
          isWindows: true,
          windowsWebView2Version: '120.0.1',
        ),
        isNull,
      );
    });

    test('其它平台不拦截', () {
      expect(
        audiobookClipMissingRuntimeFrom(isLinux: false, isWindows: false),
        isNull,
      );
    });
  });

  test('导出入口先探运行时再进导出体', () {
    final String src = File(
      'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
    ).readAsStringSync();
    final int probe = src.indexOf('await probeAudiobookClipMissingRuntime()');
    final int body = src.indexOf('_exportAudiobookClip();', probe);
    expect(probe, greaterThan(-1));
    expect(body, greaterThan(probe));
  });
}

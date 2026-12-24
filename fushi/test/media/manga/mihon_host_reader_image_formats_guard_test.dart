import 'dart:io';

import 'package:fushi/src/media/manga/reader/manga_page_files.dart';
import 'package:test/test.dart';

/// 守卫：扩展经 `AppInfo.getSupportedImageMimeTypes()`（extensions-lib 1.5）问到的
/// 页图格式，必须正好是阅读器认得的那几种。
///
/// 两个宿主（桌面 sidecar 与 Android）都从 `HostReaderImageFormats.kt` 一份清单回答；
/// 阅读器认哪些格式由 Dart 的 `mangaImageContentType` 决定，落盘扩展名表
/// [kMangaPageExtensionByContentType] 的 key 就是它能嗅出的全部类型。两边分处
/// Kotlin 与 Dart，只能靠这条对齐：多报一种，扩展会挑一个阅读器显示不了的格式；
/// 少报一种，扩展会放弃阅读器其实能显示的格式（BUG-6270 盘点时补上）。
void main() {
  test('宿主报给扩展的页图格式 = 阅读器认得的格式', () {
    final String kotlin = File(
      '../third_party/m_extension_server/overlay/server/src/main/kotlin/'
      'mextensionserver/impl/HostReaderImageFormats.kt',
    ).readAsStringSync();
    final Set<String> reported = RegExp(
      r'"(image/[a-z0-9.+-]+)"',
    ).allMatches(kotlin).map((RegExpMatch m) => m.group(1)!).toSet();

    expect(
      reported,
      isNotEmpty,
      reason: 'HostReaderImageFormats.kt 里解析不出任何 MIME 类型',
    );
    expect(
      reported,
      kMangaPageExtensionByContentType.keys.toSet(),
      reason:
          'HostReaderImageFormats.mimeTypes 与阅读器能嗅出的类型'
          '（kMangaPageExtensionByContentType 的 key）不一致',
    );
  });

  test('两个宿主的 AppInfo 都从这份清单回答', () {
    for (final String path in <String>[
      '../third_party/m_extension_server/overlay/server/src/main/kotlin/eu/kanade/tachiyomi/AppInfo.kt',
      'android/app/src/main/kotlin/eu/kanade/tachiyomi/AppInfo.kt',
    ]) {
      expect(
        File(path).readAsStringSync(),
        contains('HostReaderImageFormats.mimeTypes'),
        reason: '$path 没从 HostReaderImageFormats 取页图格式',
      );
    }
  });
}

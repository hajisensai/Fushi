import 'dart:io';

import 'package:test/test.dart';

/// BUG-6481 源码守卫：Android 缺省的 DatabaseErrorHandler 遇到损坏的库会删掉文件，发音库可能是
/// 用户的原始 android.db（引用模式）。每次打开都必须经带自己 handler 的 openAudioDb。
void main() {
  test('Android opens audio databases only through openAudioDb', () {
    final String src = File(
      'android/app/src/main/java/app/fushi/reader/TtsChannelHandler.java',
    ).readAsStringSync();
    expect('openDatabase('.allMatches(src), hasLength(1));
    expect(
      RegExp(
        r'openDatabase\(\s*dbPath, null, mode \| '
        r'SQLiteDatabase\.NO_LOCALIZED_COLLATORS,\s*corrupted ->',
      ).hasMatch(src),
      isTrue,
    );
  });
}

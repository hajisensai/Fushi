import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/reader_engine_js_fixture.dart';

/// test/js 的 jsdom 测试跑的是 Dart 产物本身：装配结构、`ReaderEngineConstants`、宿主
/// 片段、`ReaderEngineConfig.toJson()`、`ReaderEngineBundle.boot` 与 `ReaderInjectionBatch`
/// 的外壳都从 `test/js/fixtures/reader_engine_dart.json` 读（harness 不再用 JS 重写一遍）。
/// 这里核对夹具与 Dart 现状逐字一致：哪边改了装配 / 常量 / config 键而夹具没跟上就红。
///
/// 重新生成：在 `fushi/` 下 `FUSHI_JS_FIXTURE_WRITE=1 flutter test
/// test/reader/reader_engine_js_fixture_test.dart`。
void main() {
  test('test/js reader engine fixture matches the Dart artifacts', () {
    final String expected = readerEngineJsFixture();
    final File file = File(kReaderEngineJsFixturePath);
    if (Platform.environment['FUSHI_JS_FIXTURE_WRITE'] == '1') {
      file
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(expected);
    }
    expect(file.existsSync(), isTrue, reason: '$kReaderEngineJsFixturePath');
    expect(
      file.readAsStringSync().replaceAll('\r\n', '\n'),
      expected,
      reason:
          'the jsdom fixture is stale; regenerate with '
          'FUSHI_JS_FIXTURE_WRITE=1 flutter test '
          'test/reader/reader_engine_js_fixture_test.dart',
    );
  });
}

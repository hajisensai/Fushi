// 转正的包：代码里烘的是 debug 构建名，发布名在随包标签里（build_version.dart）。
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/build_version.dart';

String _label(String built, String released) =>
    jsonEncode(<String, String>{'built': built, 'released': released});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const String built = '3.5.0-debug.34000';

  test('贴给这个构建的标签改写版本名', () {
    for (final String released in <String>['3.5.0', '3.5.0-beta.34000']) {
      expect(
        releasedVersionOf(_label(built, released), built: built),
        released,
      );
    }
  });

  test('标签换了、app.so 没换：照旧报代码自己的版本（BUG-1786 / BUG-1836）', () {
    expect(
      releasedVersionOf(_label('3.5.1-debug.34100', '3.5.1'), built: built),
      built,
    );
  });

  test('空对象、写坏的、没有注入版本的本地构建都不改', () {
    for (final String label in <String>[
      '{}',
      '',
      '[]',
      '{"built":"$built"}',
      '{"built":"$built","released":""}',
      '{"built":"$built","released":3}',
    ]) {
      expect(releasedVersionOf(label, built: built), built, reason: label);
    }
    expect(releasedVersionOf(_label('', '3.5.0'), built: ''), '');
  });

  test('仓库里的标签是空对象并且打进包', () async {
    expect(
      jsonDecode(await rootBundle.loadString(kFushiReleaseLabelAsset)),
      <String, Object?>{},
    );
    await loadFushiReleaseLabel();
    expect(fushiReleasedBuildVersion, kFushiBuildVersionDefine);
  });
}

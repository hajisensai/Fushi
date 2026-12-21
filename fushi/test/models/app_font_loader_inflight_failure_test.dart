import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_font_loader.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:path/path.dart' as p;

/// 并发解析 + 在途去重与「不能用」「同名不同文件」的交互。
///
/// 引擎家族名按文件身份派生（BUG-6285，`fontEntryFamilyName`），在途表的键随之是
/// 「哪一份字节」而不是显示名：坏文件的失败不会被同显示名的好文件复用，同显示名的两个
/// 好文件也各注册各的。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String bundled = 'assets/fonts/MaterialSymbolsRounded.ttf';

  late Directory dir;
  setUp(() async {
    FontFileHealth.resetForTesting();
    dir = await Directory.systemTemp.createTemp('font_inflight_');
    expect(
      File(bundled).existsSync(),
      isTrue,
      reason: '测试依赖这份随包字体存在；它被挪走时本用例必须显式失败',
    );
  });
  tearDown(() => dir.delete(recursive: true));

  test('同一显示名：第一个文件坏掉不得让第二个文件不被尝试', () async {
    final File broken = File('${dir.path}/broken.woff');
    await broken.writeAsBytes(List<int>.filled(64, 0x41));

    final String name = 'InflightProbe${DateTime.now().microsecondsSinceEpoch}';

    final List<String> families = await AppFontLoader.resolveAndLoadAll(
      <Map<String, dynamic>>[
        <String, dynamic>{'name': name, 'path': broken.path},
        <String, dynamic>{'name': name, 'path': bundled},
      ],
    );

    expect(families, <String>[
      FontFileHealth.of(bundled).familyNameFor(name),
    ], reason: '第一个条目坏了只说明那个文件不行；第二个同名条目照常注册');
  });

  test('BUG-6285：同显示名的两个不同文件各注册各的引擎家族', () async {
    final String copy = p.join(dir.path, 'copy.ttf');
    File(bundled).copySync(copy);
    final String name = 'SameName${DateTime.now().microsecondsSinceEpoch}';

    final List<String> first = await AppFontLoader.resolveAndLoadAll(
      <Map<String, dynamic>>[
        <String, dynamic>{'name': name, 'path': bundled},
      ],
    );
    // 模拟「删掉再导入同名的另一个文件」：以前第二次按显示名命中「已注册」直接返回，
    // 引擎一直画第一个文件的字形直到重启。
    final List<String> second = await AppFontLoader.resolveAndLoadAll(
      <Map<String, dynamic>>[
        <String, dynamic>{'name': name, 'path': copy},
      ],
    );

    expect(first.single, startsWith('$name #'));
    expect(second.single, startsWith('$name #'));
    expect(second.single, isNot(first.single));
  });

  test('随包的真实字体过得了判定（判据不误伤正常字体）', () {
    final FontFileHealth health = FontFileHealth.of(bundled);
    expect(health.isOk, isTrue, reason: '$health');
  });
}

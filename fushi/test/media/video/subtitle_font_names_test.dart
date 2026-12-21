import 'dart:io';
import 'dart:ui' show FontWeight;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/ass_font_metrics.dart';
import 'package:fushi/src/media/video/subtitle_font_names.dart';
import 'package:fushi/src/models/app_font_loader.dart';
import 'package:fushi/src/reader/font_file_health.dart';

/// 字幕样式字体名 → 引擎家族名的唯一映射（[resolveAssFontName]）。
///
/// BUG-6231 把导入字体的引擎家族名改成「显示名 #文件身份」之后，ASS 按字体内部家族名
/// 或显示名点名导入字体时按字面再也对不上——映射把这两种名字接回派生家族名。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SubtitleFontNameIndex index;
  setUp(() {
    index = SubtitleFontNameIndex.instance..debugReset();
  });

  bool noSystemFonts(String _) => false;

  group('resolveAssFontName', () {
    test('导入字体：name 表家族名 / 显示名（不分大小写）都映射到派生家族名', () {
      index.registerImported(
        family: 'My Klee #0badf00d',
        displayName: 'My_Klee',
        faceFamilies: <String>['Klee One', 'クレー One'],
      );
      for (final String name in <String>[
        'Klee One',
        'KLEE ONE',
        'クレー One',
        'My Klee',
        'my klee',
        '@Klee One', // 竖排前缀
      ]) {
        expect(resolveAssFontName(name, systemFamilyExists: noSystemFonts), (
          family: 'My Klee #0badf00d',
          weight: null,
        ), reason: name);
      }
    });

    test('GDI 全名带字重后缀：剥后缀后再映射，字重随后缀', () {
      index.registerImported(
        family: 'Klee One #12345678',
        displayName: 'Klee One',
        faceFamilies: <String>['Klee One'],
      );
      expect(
        resolveAssFontName(
          'Klee One SemiBold',
          systemFamilyExists: noSystemFonts,
        ),
        (family: 'Klee One #12345678', weight: FontWeight.w600),
      );
    });

    test('同一个名字：MKV 内嵌 > 导入 > 系统', () {
      index.registerImported(
        family: 'Klee One #12345678',
        displayName: 'Klee One',
        faceFamilies: <String>['Klee One'],
      );
      // 导入优先于同名系统字体（与以前「按显示名注册的导入字体遮住系统字体」一致）。
      expect(
        resolveAssFontName('Klee One', systemFamilyExists: (_) => true)?.family,
        'Klee One #12345678',
      );
      // 片子自带的同名字体最优先：那是字幕作者随片带的那份字节。
      index.registerEmbedded('Klee One');
      expect(
        resolveAssFontName('klee one', systemFamilyExists: (_) => true)?.family,
        'Klee One',
      );
    });

    test('都不是：问系统字体；系统也没有 → null', () {
      expect(
        resolveAssFontName(
          'Yu Gothic B',
          systemFamilyExists: (String f) => f == 'Yu Gothic',
        ),
        (family: 'Yu Gothic', weight: FontWeight.w700),
      );
      expect(
        resolveAssFontName('Nope Font', systemFamilyExists: noSystemFonts),
        isNull,
      );
      expect(resolveAssFontName(null, systemFamilyExists: (_) => true), isNull);
      expect(resolveAssFontName('', systemFamilyExists: (_) => true), isNull);
    });

    test('后导入的同名文件接管名字（删掉旧文件再导入同名新文件）', () {
      index.registerImported(
        family: 'Klee One #00000001',
        displayName: 'Klee One',
        faceFamilies: <String>['Klee One'],
      );
      final int before = index.revision.value;
      index.registerImported(
        family: 'Klee One #00000002',
        displayName: 'Klee One',
        faceFamilies: <String>['Klee One'],
      );
      expect(index.revision.value, before + 1);
      expect(
        resolveAssFontName(
          'Klee One',
          systemFamilyExists: noSystemFonts,
        )?.family,
        'Klee One #00000002',
      );
    });
  });

  test('AppFontLoader 注册导入字体时登记显示名与 name 表家族名', () async {
    FontFileHealth.resetForTesting();
    const String bundled = 'assets/fonts/MaterialSymbolsRounded.ttf';
    final List<String> faceFamilies = <String>[
      for (final SfntFaceCellMetrics face in parseSfntCellMetrics(
        File(bundled).readAsBytesSync(),
      ))
        ...face.families,
    ];
    expect(faceFamilies, isNotEmpty, reason: '随包字体要有 name 表家族名');
    final String display =
        'Subtitle Probe ${DateTime.now().microsecondsSinceEpoch}';

    final List<String> families = await AppFontLoader.resolveAndLoadAll(
      <Map<String, dynamic>>[
        <String, dynamic>{'name': display, 'path': bundled},
      ],
    );

    final String derived = families.single;
    expect(derived, startsWith('$display #'));
    expect(index.importedFamilyFor(display), derived);
    expect(index.importedFamilyFor(display.toUpperCase()), derived);
    for (final String family in faceFamilies) {
      expect(index.importedFamilyFor(family), derived, reason: family);
    }
    // 字号换算索引同样认派生家族名（overlay 用解析出的家族名查 cell/em）。
    expect(AssFontCellIndex.instance.cellPerEmOf(derived), isNotNull);
  });
}

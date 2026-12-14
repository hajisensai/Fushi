import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_mode_html.dart';
import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/font_variation_axes.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

/// 拍板项 6_A6JhWHZH：可变字体轴（opsz / wdth / GRAD / 自定义轴）按字体保存，
/// 落成正文的 `font-variation-settings`；`opsz` 没有手动值时不输出（浏览器按字号
/// 自动取）；字重轴永远不进这条声明（由 `font-weight` 驱动）。
void main() {
  group('轴值的清洗与 CSS 值', () {
    test('parseFontAxisValues 丢掉非法标签 / 非有限数 / 字重轴', () {
      expect(
        parseFontAxisValues(<String, Object?>{
          'opsz': 14,
          'GRAD': 50.5,
          'wght': 700,
          'toolong': 1,
          'a"bc': 1,
          r'a\bc': 1,
          'wdth': 'wide',
          'slnt': double.nan,
          'ital': double.infinity,
        }),
        <String, double>{'opsz': 14, 'GRAD': 50.5},
      );
      expect(parseFontAxisValues(null), isEmpty);
      expect(parseFontAxisValues(<int>[1]), isEmpty);
    });

    test('fontVariationSettingsValue：链上靠前的字体优先，字重轴不输出', () {
      expect(
        fontVariationSettingsValue(<Map<String, double>>[
          <String, double>{'opsz': 14, 'wght': 700},
          <String, double>{},
          <String, double>{'opsz': 30, 'GRAD': -12.5, 'wdth': 87.25},
        ]),
        '"opsz" 14, "GRAD" -12.5, "wdth" 87.25',
      );
      expect(
        fontVariationSettingsValue(const <Map<String, double>>[]),
        isEmpty,
      );
      expect(
        fontVariationSettingsValue(<Map<String, double>>[
          <String, double>{'wght': 700},
        ]),
        isEmpty,
      );
    });

    test('snap：宽轴取整、窄轴 0.1 步进，并夹进轴范围', () {
      const FontVariationAxis wdth = FontVariationAxis(
        tag: 'wdth',
        min: 50,
        defaultValue: 100,
        max: 150,
      );
      const FontVariationAxis slnt = FontVariationAxis(
        tag: 'slnt',
        min: -10,
        defaultValue: 0,
        max: 0,
      );
      expect(wdth.snap(87.4), 87);
      expect(wdth.snap(999), 150);
      expect(slnt.snap(-3.14159), -3.1);
      expect(slnt.snap(0.30000000000000004 - 3), -2.7);
      expect(slnt.snap(5), 0);
    });
  });

  group('按字体保存（font_catalog）', () {
    FontCatalogState parse(Map<String, dynamic> catalog) =>
        FontCatalogState.tryParse(
          catalogJson: jsonEncode(catalog),
          targetsJson: jsonEncode(<String, dynamic>{
            'version': 1,
            'targets': <String, dynamic>{
              ReaderSettings.fontKeyBody: <Map<String, dynamic>>[
                <String, dynamic>{'fontId': 'font_1', 'enabled': true},
                <String, dynamic>{'fontId': 'font_2', 'enabled': true},
              ],
            },
          }),
          targetKeys: const <String>[ReaderSettings.fontKeyBody],
        )!;

    test('没有 axes 键的旧目录照常读；没有手动轴的行落盘不带这个键', () {
      final FontCatalogState state = parse(<String, dynamic>{
        'version': 1,
        'fonts': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'font_1', 'name': 'Literata', 'path': '/a'},
          <String, dynamic>{'id': 'font_2', 'name': 'Klee One', 'path': null},
        ],
      });
      expect(state.fonts.first.axes, isEmpty);
      expect(
        jsonEncode(state.toCatalogJson()),
        '{"version":1,"fonts":[{"id":"font_1","name":"Literata","path":"/a"},'
        '{"id":"font_2","name":"Klee One","path":null}]}',
      );
      expect(
        state.fontListForTarget(ReaderSettings.fontKeyBody).first,
        <String, dynamic>{'name': 'Literata', 'path': '/a', 'enabled': true},
      );
    });

    test('每款字体各存各的：往返不丢，改用途列表也不丢', () {
      FontCatalogState state = parse(<String, dynamic>{
        'version': 1,
        'fonts': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'font_1',
            'name': 'Literata',
            'path': '/a',
            'axes': <String, dynamic>{'opsz': 12, 'wght': 700, 'bad': 1},
          },
          <String, dynamic>{'id': 'font_2', 'name': 'Klee One', 'path': null},
        ],
      });
      expect(state.fonts.first.axes, <String, double>{'opsz': 12});

      state = state.withFontAxes(
        FontCatalogEntry.identityOf('Klee One', null),
        <String, double>{'wdth': 90},
      );
      final FontCatalogState reread = parse(
        jsonDecode(jsonEncode(state.toCatalogJson())) as Map<String, dynamic>,
      );
      expect(reread.fonts.first.axes, <String, double>{'opsz': 12});
      expect(reread.fonts.last.axes, <String, double>{'wdth': 90});

      // 切换字体（停用 / 重排 / 从正文摘掉再挂回）不动目录行上的轴值。
      final FontCatalogState retargeted = reread
          .withTargetFonts(ReaderSettings.fontKeyBody, <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'Klee One',
              'path': null,
              'enabled': true,
            },
          ])
          .withTargetFonts(ReaderSettings.fontKeyBody, <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'Literata',
              'path': '/a',
              'enabled': true,
            },
          ]);
      expect(
        retargeted.fontListForTarget(ReaderSettings.fontKeyBody).single,
        <String, dynamic>{
          'name': 'Literata',
          'path': '/a',
          'enabled': true,
          'axes': <String, double>{'opsz': 12},
        },
      );
    });
  });

  group('ReaderCustomFontCss.build', () {
    test('只收进了字体链的已启用条目的轴值', () {
      final ReaderFontCss css = ReaderCustomFontCss.build(
        <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'Off',
            'path': null,
            'enabled': false,
            'axes': <String, double>{'opsz': 99},
          },
          <String, dynamic>{
            'name': 'Roboto Serif',
            'path': null,
            'enabled': true,
            'axes': <String, double>{'GRAD': 50},
          },
          <String, dynamic>{
            'name': 'Literata',
            'path': null,
            'enabled': true,
            'axes': <String, double>{'opsz': 12, 'GRAD': -20},
          },
        ],
      );
      expect(css.fontFamily, '"Roboto Serif", "Literata"');
      expect(css.fontVariationSettings, '"GRAD" 50, "opsz" 12');
    });

    test('没有手动轴：值为空串', () {
      final ReaderFontCss css = ReaderCustomFontCss.build(
        <Map<String, dynamic>>[
          <String, dynamic>{'name': 'Klee One', 'path': null},
        ],
      );
      expect(css.fontVariationSettings, isEmpty);
    });
  });

  group('正文 CSS（三种 view mode）', () {
    Future<ReaderSettings> settingsWith(ReaderViewMode mode) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setViewMode(mode);
      await settings.setCustomFonts(<Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'Roboto Serif',
          'path': null,
          'enabled': true,
        },
        <String, dynamic>{'name': 'Klee One', 'path': null, 'enabled': true},
      ]);
      return settings;
    }

    for (final ReaderViewMode mode in ReaderViewMode.values) {
      test('${mode.name}：手动轴落到 body，清掉后整条声明消失', () async {
        final ReaderSettings settings = await settingsWith(mode);
        expect(
          ReaderContentStyles.css(settings: settings),
          isNot(contains('font-variation-settings')),
          reason: '没调过轴的字体不该多出任何声明（opsz 交给浏览器自动）',
        );

        await settings.setFontAxes(
          name: 'Roboto Serif',
          axes: <String, double>{'opsz': 18, 'GRAD': 50, 'wght': 700},
        );
        await settings.setFontAxes(
          name: 'Klee One',
          axes: <String, double>{'opsz': 40},
        );
        expect(settings.fontAxesFor(name: 'Roboto Serif'), <String, double>{
          'opsz': 18,
          'GRAD': 50,
        });
        final String css = ReaderContentStyles.css(settings: settings);
        const String declaration =
            'font-variation-settings: "opsz" 18, "GRAD" 50 !important;';
        expect(
          RegExp(r'\bbody \{[^}]*' + RegExp.escape(declaration)).hasMatch(css),
          isTrue,
          reason: '轴值声明在 body 规则里，靠继承覆盖正文',
        );
        expect(
          'font-variation-settings'.allMatches(css).length,
          1,
          reason: '只声明一次',
        );

        // 切换字体：停用 Roboto Serif 后轮到 Klee One 自己的值；再启用即恢复。
        await settings.toggleCustomFont(0);
        expect(
          ReaderContentStyles.css(settings: settings),
          contains('font-variation-settings: "opsz" 40 !important;'),
        );
        await settings.toggleCustomFont(0);
        expect(
          ReaderContentStyles.css(settings: settings),
          contains(declaration),
        );

        // opsz 回到自动、其余轴回到字体默认。
        await settings.setFontAxes(
          name: 'Roboto Serif',
          axes: const <String, double>{},
        );
        await settings.setFontAxes(
          name: 'Klee One',
          axes: const <String, double>{},
        );
        expect(
          ReaderContentStyles.css(settings: settings),
          isNot(contains('font-variation-settings')),
        );
      });
    }
  });

  group('歌词视图', () {
    String doc({String fontVariationSettings = ''}) => LyricsModeHtml.generate(
      documentId: 1,
      cues: const <AudioCue>[],
      currentIndex: 0,
      backgroundColor: '#fff',
      textColor: '#000',
      accentColor: '#f08',
      fontSize: 24,
      fontFamilyCss: '"Roboto Serif"',
      fontVariationSettings: fontVariationSettings,
    );

    test('与正文同一份轴值；没有手动轴时不输出', () {
      expect(doc(), isNot(contains('font-variation-settings')));
      expect(
        doc(fontVariationSettings: '"opsz" 18'),
        contains('font-variation-settings: "opsz" 18; }'),
      );
    });
  });
}

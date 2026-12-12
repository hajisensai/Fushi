// 汉字笔顺（拍板台 MrB2IVwbj_）：取字规则、KanjiVG 解析、路径解析、外观开关注入、拦截 URL，
// 以及「原生卡面与模板笔顺脚本同一套规则」的对齐守卫（模板里的取字正则 / CDN 版本 / 时长 /
// 宿主类名 / 注入变量名必须与 Dart 侧同源常量一致，改一边不改另一边就红）。
import 'dart:io';
import 'dart:ui' show PathMetric, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/kanji_stroke_data_asset.dart';
import 'package:fushi/src/srs/kanji_strokes.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_card_origin.dart';
import 'package:fushi/src/srs/srs_card_tokens.dart';
import 'package:fushi/src/srs/svg_path_data.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:material_ui/material_ui.dart';

String _fixture(String name) =>
    File('test/srs/fixtures/$name').readAsStringSync();

void main() {
  group('取字', () {
    test('只取汉字（含 々），按出现顺序，重复的各占一格', () {
      expect(kanjiStrokeChars('平和な日々'), <String>['平', '和', '日', '々']);
      expect(kanjiStrokeChars('時時'), <String>['時', '時']);
      expect(kanjiStrokeChars('ひらがな 123 ABC カナ'), isEmpty);
    });

    test('文件名与码位互转，只认 5 位小写十六进制单字文件', () {
      expect(kanjiVgFileName('平'), '05e73.svg');
      expect(kanjiVgFileName('𠮟'), '20b9f.svg');
      expect(kanjiVgCharOfFileName('05e73.svg'), '平');
      expect(kanjiVgCharOfFileName('05e73-Kaisho.svg'), isNull);
      expect(kanjiVgCharOfFileName('../05e73.svg'), isNull);
      expect(kanjiVgCharOfFileName('05E73.svg'), isNull);
    });
  });

  group('KanjiVG 解析', () {
    test('笔画按 -s 序号排序、序号位置取 StrokeNumbers', () {
      final KanjiStrokes s = parseKanjiVgSvg(
        '平',
        _fixture('kanjivg_05e73.svg'),
      )!;
      expect(s.paths, hasLength(5));
      expect(s.paths.first, startsWith('M29.13,18.37'));
      expect(s.numbers.map((KanjiStrokeNumber n) => n.number), <int>[
        1,
        2,
        3,
        4,
        5,
      ]);
      expect(s.numbers.first.x, 22.5);
      expect(s.numbers.first.y, 18.13);
    });

    test('没有笔画的文档返回 null', () {
      expect(parseKanjiVgSvg('x', '<svg></svg>'), isNull);
    });

    test('每笔路径都能解析成落在画布内、非空的 Path', () {
      for (final String f in <String>[
        'kanjivg_05e73.svg',
        'kanjivg_065e5.svg',
      ]) {
        final KanjiStrokes s = parseKanjiVgSvg('?', _fixture(f))!;
        for (final String d in s.paths) {
          final Path path = parseSvgPathData(d);
          final double length = path.computeMetrics().fold(
            0,
            (double sum, PathMetric m) => sum + m.length,
          );
          expect(length, greaterThan(10), reason: d);
          final Rect b = path.getBounds();
          expect(
            b.left >= 0 && b.top >= 0 && b.right <= 109 && b.bottom <= 109,
            isTrue,
            reason: '$d → $b',
          );
        }
      }
    });

    test('相对命令与 S 反射控制点', () {
      // 等价的绝对 / 相对写法画出同一条曲线。
      final Rect abs = parseSvgPathData(
        'M10,10 C20,10 30,20 30,30 S40,50 50,50',
      ).getBounds();
      final Rect rel = parseSvgPathData(
        'M10,10 c10,0 20,10 20,20 s10,20 20,20',
      ).getBounds();
      expect(rel.left, closeTo(abs.left, 0.01));
      expect(rel.right, closeTo(abs.right, 0.01));
      expect(rel.bottom, closeTo(abs.bottom, 0.01));
      // 截断的数据不抛，保留已解析部分。
      expect(() => parseSvgPathData('M1,1 L5'), returnsNormally);
    });
  });

  group('外观开关与注入', () {
    test('默认关；JSON 往返；旧数据缺键 = 关', () {
      const SrsCardAppearance d = SrsCardAppearance();
      expect(d.kanjiStrokeOrder, isFalse);
      final SrsCardAppearance on = d.copyWith(kanjiStrokeOrder: true);
      expect(SrsCardAppearance.decode(on.encode()).kanjiStrokeOrder, isTrue);
      expect(
        SrsCardAppearance.decode('{"showSource":true}').kanjiStrokeOrder,
        isFalse,
      );
      expect(on == d, isFalse);
    });

    test('开着才挂宿主类名；有数据前缀才注入变量', () {
      expect(
        srsCardAppearanceClasses(const SrsCardAppearance()),
        isNot(contains(kSrsCardKanjiStrokesClass)),
      );
      expect(
        srsCardAppearanceClasses(
          const SrsCardAppearance(kanjiStrokeOrder: true),
        ),
        contains(kSrsCardKanjiStrokesClass),
      );
      String css({String? base}) => srsCardAppearanceCss(
        appearance: const SrsCardAppearance(),
        appScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        tokens: SrsCardTokens.fromTheme(ThemeData()),
        dark: false,
        labels: const SrsCardLabels(
          allDefinitions: 'a',
          frequency: 'f',
          source: 's',
        ),
        fontUrl: (String p) => p,
        kanjiVgBase: base,
      );
      expect(css(), isNot(contains('--fushi-srs-kanjivg-base')));
      expect(
        css(base: SrsCardOrigin.interceptHttps.kanjiVgBase),
        contains('--fushi-srs-kanjivg-base:"https://srs.local/kanjivg/";'),
      );
    });

    test('卡面虚拟域 URL ↔ 字', () {
      for (final SrsCardOrigin origin in <SrsCardOrigin>[
        SrsCardOrigin.interceptHttps,
        SrsCardOrigin.customScheme,
      ]) {
        final Uri url = Uri.parse('${origin.kanjiVgBase}05e73.svg');
        expect(srsKanjiVgCharFromUrl(url), '平');
      }
      // Linux 回环源：页面地址经 canonical 换成规范地址后同样认得。
      final SrsCardOrigin loopback = SrsCardOrigin.loopback(
        port: 4321,
        token: 'abc',
      );
      final Uri? canonical = loopback.canonical(
        Uri.parse('${loopback.kanjiVgBase}05e73.svg'),
      );
      expect(canonical, isNotNull);
      expect(srsKanjiVgCharFromUrl(canonical!), '平');
      expect(
        srsKanjiVgCharFromUrl(Uri.parse('https://srs.local/media/05e73.svg')),
        isNull,
      );
      expect(
        srsKanjiVgCharFromUrl(
          Uri.parse('https://evil.example/kanjivg/05e73.svg'),
        ),
        isNull,
      );
      expect(
        srsKanjiVgCharFromUrl(
          Uri.parse('https://srs.local/kanjivg/..%2F05e73.svg'),
        ),
        isNull,
      );
    });
  });

  group('模板笔顺脚本与原生卡面同源（对齐守卫）', () {
    const String back = kFushiCardBackTemplate;

    test('取字正则、CDN 版本、时长、宿主类名、注入变量、区块选项名一致', () {
      expect(back, contains('/$kKanjiStrokeCharPattern/gu'));
      expect(back, contains('"$kKanjiVgCdnBase"'));
      expect(kKanjiVgCdnBase, contains('@${kKanjiVgManifest.release}/'));
      expect(
        back,
        contains(
          'STROKE_MS = ${FushiMotion.long.inMilliseconds}, '
          'STROKE_GAP_MS = ${FushiMotion.micro.inMilliseconds}',
        ),
      );
      expect(back, contains('"$kSrsCardKanjiStrokesClass"'));
      expect(back, contains('"--fushi-srs-kanjivg-base"'));
      expect(back, contains('"data-fc-opt-$kFushiOptStrokes"'));
      expect(back, contains('viewBox: "0 0 ${kKanjiVgCanvas.toInt()} '));
      expect(back, contains('KanjiVG</a> · CC BY-SA 3.0'));
    });

    test('模板解析 KanjiVG 的正则与 Dart 侧同一份', () {
      // 两侧各写一遍正则（JS 与 Dart 语法不同），这里核对关键片段逐字相同。
      for (final String piece in <String>[
        r'<path\b[^>]*>',
        r'\bid="kvg:[0-9a-f]+(?:-[A-Za-z]+)?-s(\d+)"',
        r'\sd="([^"]+)"',
        r'<text\b[^>]*transform="matrix\(1 0 0 1 ([-\d.]+) ([-\d.]+)\)"[^>]*>(\d+)<\/text>',
      ]) {
        expect(back, contains(piece), reason: piece);
      }
    });
  });

  group('词条区块 strokes 选项', () {
    test('默认关、不写进模板；打开写成 data-fc-opt-strokes 并能读回', () {
      final FushiCardBlockItem plain = FushiCardBlockItem(FushiCardBlock.term);
      expect(plain.flag(kFushiOptStrokes), isFalse);
      expect(
        fushiCardItemSnippet(plain),
        isNot(contains('data-fc-opt-strokes')),
      );
      final FushiCardBlockItem on = plain.withOption(kFushiOptStrokes, '1');
      expect(on.flag(kFushiOptStrokes), isTrue);
      expect(fushiCardItemSnippet(on), contains('data-fc-opt-strokes="1"'));
      final List<FushiCardItem> layout = <FushiCardItem>[
        on,
        for (final FushiCardBlock b in FushiCardBlock.values)
          if (b != FushiCardBlock.term) FushiCardBlockItem(b),
      ];
      final String template = fushiCardTemplateFor(FushiCardSide.back, layout);
      final List<FushiCardItem>? read = fushiCardLayoutOf(
        template,
        FushiCardSide.back,
      );
      expect(read, isNotNull);
      expect(read!.first, on);
    });
  });
}

// 卡面外观：设置 → CSS 变量 / 宿主类名映射、偏好 JSON 读写、字体供给的白名单 / 魔数校验、
// 外观定制页（控件改动即时更新预览；窄 / 宽两种尺寸不溢出；MD3 与 Apple 两套设计系统）。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_appearance_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/reader/reader_settings.dart' show FontTarget;
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_card_tokens.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/srs/srs_card_origin.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/test_sfnt.dart';

const SrsCardLabels _labels = SrsCardLabels(
  allDefinitions: '全部"释义"',
  frequency: '词频',
  source: '来源',
);

String _css(
  SrsCardAppearance a, {
  bool dark = false,
  String? fontRoot,
  ColorScheme? scheme,
  List<Map<String, dynamic>> fonts = const <Map<String, dynamic>>[],
}) => srsCardAppearanceCss(
  appearance: a,
  tokens: SrsCardTokens.fromTheme(ThemeData()),
  appScheme:
      scheme ??
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF3F5F90),
        brightness: dark ? Brightness.dark : Brightness.light,
      ),
  dark: dark,
  labels: _labels,
  fontUrl: SrsCardOrigin.interceptHttps.fontUrl,
  fontRoot: fontRoot,
  fonts: fonts,
);

/// 外观定制页测试用的 AppModel：外观偏好放内存里（不碰数据库）。
class _AppearanceApp extends AppModel {
  _AppearanceApp() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  SrsCardAppearance value = const SrsCardAppearance();

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _AppearanceAppPrefs
            ? prefsRepo
            : _AppearanceAppPrefs(prefsRepo, this),
      );

  /// 覆写版服务改了状态：像生产里的变更转发那样通知本模型的监听者。
  void fakeChanged() => notifyListeners();
}

/// [_AppearanceApp] 覆写的偏好成员，其余读写落到当下接着的那份偏好上。
class _AppearanceAppPrefs extends PreferencesRepository {
  _AppearanceAppPrefs(super.base, this._app) : super.sharing();

  final _AppearanceApp _app;

  @override
  SrsCardAppearance get srsCardAppearance => _app.value;

  @override
  Future<void> setSrsCardAppearance(SrsCardAppearance appearance) async {
    _app.value = appearance;
    _app.fakeChanged();
  }
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('设置 → 注入', () {
    test('默认外观：配色变量齐全、倍率为 1、统一词典样式 + 全部释义默认展开', () {
      const SrsCardAppearance a = SrsCardAppearance();
      final String css = _css(a);
      for (final String v in <String>[
        '--fushi-srs-bg:',
        '--fushi-srs-fg:',
        '--fushi-srs-fg-muted:',
        '--fushi-srs-accent:',
        '--fushi-srs-accent-container:',
        '--fushi-srs-secondary-container:',
        '--fushi-srs-surface-container-highest:',
        '--fushi-srs-outline-variant:',
        '--fushi-srs-highlight:rgba(',
        '--fushi-srs-text-scale:1;',
        '--fushi-srs-term-scale:1;',
        '--fushi-srs-line-scale:1;',
      ]) {
        expect(css, contains(v));
      }
      expect(css, isNot(contains('--fushi-srs-font-')));
      expect(css, isNot(contains('@font-face')));
      expect(srsCardAppearanceClasses(a).split(' ').toSet(), <String>{
        'fushi-srs-dict-unified',
        'fushi-srs-gloss-expanded',
        'fushi-srs-freq-aggregate',
      });
    });

    test('Windows 默认外观注入 Noto Sans 优先 + 全宽假名 Medium 映射 @font-face 与正文版兜底', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final String css = _css(const SrsCardAppearance());
        expect(css, contains('local("Yu Gothic Medium")'));
        expect(css, contains('--fushi-srs-font-ja:$kSrsCardDefaultFontJa;'));
        expect(css, contains('--fushi-srs-font-zh:$kSrsCardDefaultFontZh;'));
        expect(
          css,
          contains('--fushi-srs-font-zh-hant:$kSrsCardDefaultFontZhHant;'),
        );
        expect(css, contains('--fushi-srs-font-ko:$kSrsCardDefaultFontKo;'));
        expect(
          kSrsCardDefaultFontJa.indexOf('"Hiragino Sans"'),
          lessThan(kSrsCardDefaultFontJa.indexOf('"Noto Sans CJK JP"')),
        );
        expect(
          kSrsCardDefaultFontJa.indexOf('"Noto Sans CJK JP"'),
          lessThan(kSrsCardDefaultFontJa.indexOf('"Yu Gothic Content"')),
        );
        expect(
          kSrsCardDefaultFontJa.indexOf('"Yu Gothic Content"'),
          lessThan(kSrsCardDefaultFontJa.indexOf('"Yu Gothic UI"')),
        );
        expect(
          kSrsCardDefaultFontZh.indexOf('"PingFang SC"'),
          lessThan(kSrsCardDefaultFontZh.indexOf('"Noto Sans CJK SC"')),
        );
        expect(
          kSrsCardDefaultFontZh.indexOf('"Noto Sans CJK SC"'),
          lessThan(kSrsCardDefaultFontZh.indexOf('"Microsoft YaHei"')),
        );
        expect(
          kSrsCardDefaultFontZh.indexOf('"Microsoft YaHei"'),
          lessThan(kSrsCardDefaultFontZh.indexOf('"Microsoft YaHei UI"')),
        );
        expect(
          kSrsCardDefaultFontZhHant.indexOf('"Noto Sans CJK TC"'),
          lessThan(kSrsCardDefaultFontZhHant.indexOf('"Microsoft JhengHei"')),
        );
        expect(
          kSrsCardDefaultFontKo.indexOf('"Noto Sans CJK KR"'),
          lessThan(kSrsCardDefaultFontKo.indexOf('"Malgun Gothic"')),
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test('跟随 app 主题 = ColorScheme 原样；自定义强调色 = 以它为种子', () {
      final ColorScheme app = ColorScheme.fromSeed(
        seedColor: const Color(0xFF3F5F90),
      );
      String accentOf(String css) => RegExp(
        r'--fushi-srs-accent:(#[0-9a-f]{6});',
      ).firstMatch(css)!.group(1)!;
      final String follow = accentOf(
        _css(const SrsCardAppearance(), scheme: app),
      );
      expect(
        follow,
        '#${(app.primary.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
      );
      final String custom = accentOf(
        _css(
          const SrsCardAppearance(
            colorSource: SrsCardColorSource.custom,
            customAccent: 0xFFB3261E,
          ),
          scheme: app,
        ),
      );
      expect(custom, isNot(follow));
    });

    test('标签文字按界面语言注入并转义引号', () {
      expect(
        _css(const SrsCardAppearance()),
        contains(r'--fushi-srs-label-more:"全部\"释义\"";'),
      );
    });

    test('字体库链：排在默认链之前，导入文件出 @font-face（只认字体目录内），系统字体只进族名', () {
      final String root = Directory.systemTemp
          .createTempSync('fonts-root')
          .path;
      addTearDown(() => Directory(root).deleteSync(recursive: true));
      // 导入文件要真实存在且结构合法（FontFileHealth），否则不出 @font-face。
      final String klee = p.join(root, 'klee.ttf');
      File(klee).writeAsBytesSync(buildTestSfnt());
      // 卡面 CSS 里的家族名 = 显示名 + 文件身份（BUG-6285）。
      final String kleeFamily = FontFileHealth.of(
        klee,
      ).familyNameFor('Klee One');
      final List<Map<String, dynamic>> fonts = <Map<String, dynamic>>[
        <String, dynamic>{'name': 'Inter'},
        <String, dynamic>{'name': 'Klee One', 'path': klee},
        <String, dynamic>{'name': 'Off', 'enabled': false},
        <String, dynamic>{
          'name': 'Evil',
          'path': p.join(Directory.systemTemp.path, 'elsewhere', 'evil.ttf'),
        },
      ];
      final String css = _css(
        const SrsCardAppearance(),
        fontRoot: root,
        fonts: fonts,
      );
      expect(
        css,
        contains(
          '@font-face { font-family: "$kleeFamily"; src: url("https://srs.local/fonts/',
        ),
      );
      expect(css, isNot(contains('Evil')), reason: '目录外的字体文件等于没选');
      expect(css, isNot(contains('"Off"')));
      expect(
        css,
        contains('--fushi-srs-font-ja:"Inter", "$kleeFamily", "Hiragino Sans"'),
      );
      expect(
        css,
        contains('--fushi-srs-font-zh:"Inter", "$kleeFamily", "PingFang SC"'),
      );
      expect(
        css,
        contains('--fushi-srs-font-ui:"Inter", "$kleeFamily", system-ui'),
      );

      // 没有字体目录：只留系统字体，文件一律不出。
      final String noRoot = _css(const SrsCardAppearance(), fonts: fonts);
      expect(noRoot, isNot(contains('@font-face')));
      expect(noRoot, contains('--fushi-srs-font-ja:"Inter", "Hiragino Sans"'));

      expect(srsCardFontWhitelist(fonts, fontRoot: root), <String>{
        p.canonicalize(klee),
      });
      expect(srsCardFontWhitelist(fonts, fontRoot: null), isEmpty);
    });

    test('区块显隐 / 正面读音 / 密度 / 统一词典样式 → 宿主类名', () {
      final String c = srsCardAppearanceClasses(
        const SrsCardAppearance(
          dictUnified: false,
          aggregateFrequency: false,
          showPicture: false,
          showTranslation: false,
          showFrequency: false,
          showSource: false,
          glossaryExpanded: true,
          frontReading: true,
          frontFrequency: true,
          density: SrsCardDensity.comfortable,
        ),
      );
      expect(c.split(' ').toSet(), <String>{
        'fushi-srs-front-reading',
        'fushi-srs-front-freq',
        'fushi-srs-gloss-expanded',
        'fushi-srs-hide-picture',
        'fushi-srs-hide-translation',
        'fushi-srs-hide-frequency',
        'fushi-srs-hide-source',
        'fushi-srs-density-comfortable',
      });
    });

    test('翻译模糊：默认关、旧数据无此键读作关、JSON 往返、参与 ==', () {
      expect(const SrsCardAppearance().blurTranslation, isFalse);
      expect(
        SrsCardAppearance.fromJson(const <String, Object?>{}).blurTranslation,
        isFalse,
      );
      const SrsCardAppearance on = SrsCardAppearance(blurTranslation: true);
      expect(on.toJson()['blurTranslation'], isTrue);
      final SrsCardAppearance back = SrsCardAppearance.fromJson(on.toJson());
      expect(back.blurTranslation, isTrue);
      expect(back, on);
      expect(on == const SrsCardAppearance(), isFalse);
      // 模板卡面同一套规则：开着（且显示翻译）才挂宿主类名，翻译关掉时不挂。
      expect(
        srsCardAppearanceClasses(on).split(' '),
        contains('fushi-srs-blur-translation'),
      );
      expect(
        srsCardAppearanceClasses(const SrsCardAppearance()),
        isNot(contains('fushi-srs-blur-translation')),
      );
      expect(
        srsCardAppearanceClasses(
          const SrsCardAppearance(
            showTranslation: false,
            blurTranslation: true,
          ),
        ),
        isNot(contains('fushi-srs-blur-translation')),
      );
    });

    test('词频聚合：运行时字段，不进 JSON、解码默认 true、参与 ==、决定类名', () {
      const SrsCardAppearance off = SrsCardAppearance(
        aggregateFrequency: false,
      );
      expect(off.toJson().containsKey('aggregateFrequency'), isFalse);
      expect(off.encode(), isNot(contains('aggregate')));
      expect(SrsCardAppearance.decode(off.encode()).aggregateFrequency, isTrue);
      expect(const SrsCardAppearance().aggregateFrequency, isTrue);
      expect(off == const SrsCardAppearance(), isFalse);
      expect(off.hashCode == const SrsCardAppearance().hashCode, isFalse);
      expect(
        srsCardAppearanceClasses(const SrsCardAppearance()).split(' '),
        contains('fushi-srs-freq-aggregate'),
      );
      expect(
        srsCardAppearanceClasses(off).split(' '),
        isNot(contains('fushi-srs-freq-aggregate')),
      );
    });

    test('偏好 JSON：往返一致；坏值 / 越界夹取；坏 JSON = 默认', () {
      const SrsCardAppearance a = SrsCardAppearance(
        textScale: 1.2,
        colorSource: SrsCardColorSource.custom,
        customAccent: 0xFF00696F,
        density: SrsCardDensity.compact,
        dictUnified: false,
        showSource: false,
      );
      expect(SrsCardAppearance.decode(a.encode()), a);
      expect(SrsCardAppearance.decode('not json'), const SrsCardAppearance());
      expect(SrsCardAppearance.decode(''), const SrsCardAppearance());
      final SrsCardAppearance clamped = SrsCardAppearance.fromJson(
        const <String, Object?>{
          'textScale': 9,
          'lineSpacing': 'x',
          'density': 'weird',
        },
      );
      expect(clamped.textScale, SrsCardAppearance.maxTextScale);
      expect(clamped.lineSpacing, 1);
      expect(clamped.density, SrsCardDensity.standard);
    });

    test('新字段（前 N 本词典 / 对齐 / 缩进 / 正面单独字号）：JSON 往返、参与 ==', () {
      const SrsCardAppearance a = SrsCardAppearance(
        textScale: 1.1,
        termScale: 0.9,
        glossaryDictLimit: 2,
        sentenceAlign: SrsCardTextAlign.start,
        sentenceIndent: 2,
        glossaryAlign: SrsCardTextAlign.center,
        glossaryIndent: 1,
        separateFrontSize: true,
        frontTextScale: 1.3,
        frontTermScale: 0.8,
      );
      final SrsCardAppearance back = SrsCardAppearance.decode(a.encode());
      expect(back, a);
      expect(back.glossaryDictLimit, 2);
      expect(back.sentenceAlign, SrsCardTextAlign.start);
      expect(back.sentenceIndent, 2);
      expect(back.glossaryAlign, SrsCardTextAlign.center);
      expect(back.glossaryIndent, 1);
      expect(back.separateFrontSize, isTrue);
      expect(back.effectiveFrontTextScale, 1.3);
      expect(back.effectiveFrontTermScale, 0.8);
      expect(a == a.copyWith(glossaryDictLimit: 3), isFalse);
      expect(a == a.copyWith(sentenceAlign: SrsCardTextAlign.auto), isFalse);
      // 关掉单独字号：正面跟背面共用（存着的正面值不生效）。
      final SrsCardAppearance shared = a.copyWith(separateFrontSize: false);
      expect(shared.effectiveFrontTextScale, 1.1);
      expect(shared.effectiveFrontTermScale, 0.9);
    });

    test('旧数据缺新字段：取原默认行为（全部词典、模板对齐、不缩进、正反面共用字号）', () {
      // 新字段加入前写下的偏好（只有旧键）。
      const String legacy =
          '{"textScale":1.2,"termScale":1.1,"lineSpacing":1,"colorSource":"app",'
          '"customAccent":4281887320,"density":"standard","dictUnified":true,'
          '"showPicture":true,"showTranslation":true,"blurTranslation":false,'
          '"showFrequency":true,"showSource":true,"glossaryExpanded":true,'
          '"frontReading":false,"frontFrequency":false,"compactPhone":true,'
          '"designSkin":true}';
      final SrsCardAppearance old = SrsCardAppearance.decode(legacy);
      expect(old.glossaryDictLimit, 0);
      expect(old.sentenceAlign, SrsCardTextAlign.auto);
      expect(old.sentenceIndent, 0);
      expect(old.glossaryAlign, SrsCardTextAlign.auto);
      expect(old.glossaryIndent, 0);
      expect(old.separateFrontSize, isFalse);
      expect(old.effectiveFrontTextScale, 1.2);
      expect(old.effectiveFrontTermScale, 1.1);
      expect(old, const SrsCardAppearance(textScale: 1.2, termScale: 1.1));
      // 坏值 / 越界：退回默认，不抛。
      final SrsCardAppearance bad =
          SrsCardAppearance.fromJson(const <String, Object?>{
            'glossaryDictLimit': -1,
            'sentenceIndent': 99,
            'glossaryIndent': 'x',
            'sentenceAlign': 'justify',
            'separateFrontSize': 'yes',
            'frontTextScale': 9,
          });
      expect(bad.glossaryDictLimit, 0);
      expect(bad.sentenceIndent, 0);
      expect(bad.glossaryIndent, 0);
      expect(bad.sentenceAlign, SrsCardTextAlign.auto);
      expect(bad.separateFrontSize, isFalse);
      expect(bad.frontTextScale, SrsCardAppearance.maxTextScale);
    });

    test('注音颜色：默认跟随（零注入），自定义后只覆盖词条 / 例句注音；JSON 往返、坏值回落', () {
      const SrsCardAppearance d = SrsCardAppearance();
      expect(d.followsRubyColor, isTrue);
      expect(_css(d), isNot(contains('--fushi-srs-ruby')));
      expect(_css(d), isNot(contains(' rt')));

      final SrsCardAppearance red = d.copyWith(rubyColor: 0xFFB3261E);
      final String css = _css(red);
      expect(css, contains(':root{--fushi-srs-ruby:#b3261e;}'));
      expect(
        css,
        contains(
          ':root .fc-term rt,:root .fc-sentence rt'
          '{color:var(--fushi-srs-ruby);}',
        ),
      );
      // 释义区词典自带的注音不动。
      expect(css, isNot(contains('.fc-gloss')));
      expect(SrsCardAppearance.decode(red.encode()), red);
      expect(red == d, isFalse);
      expect(
        red.copyWith(rubyColor: kSrsCardRubyColorFollow).followsRubyColor,
        isTrue,
      );

      // 实际颜色：跟随 = 外观配色的 onSurfaceVariant（自定义强调色时取种子配色）。
      final ColorScheme app = ColorScheme.fromSeed(
        seedColor: const Color(0xFF3F5F90),
      );
      expect(srsCardRubyColor(d, app), app.onSurfaceVariant);
      const SrsCardAppearance custom = SrsCardAppearance(
        colorSource: SrsCardColorSource.custom,
        customAccent: 0xFFB25E02,
      );
      final ColorScheme seeded = srsCardColorScheme(custom, app);
      expect(srsCardRubyColor(custom, seeded), seeded.onSurfaceVariant);
      expect(seeded.onSurfaceVariant, isNot(app.onSurfaceVariant));
      expect(srsCardRubyColor(red, app), const Color(0xFFB3261E));

      // 旧数据缺字段 / 半透明 / 非整数：回到跟随，不抛。
      for (final Object? v in <Object?>[null, 0x80FF0000, 'red', -1, 1.5]) {
        expect(
          SrsCardAppearance.fromJson(<String, Object?>{
            'rubyColor': v,
          }).followsRubyColor,
          isTrue,
          reason: '$v',
        );
      }
    });

    test('只换外观走换主题、不重放卡片', () async {
      final List<String> sent = <String>[];
      final SrsCardFaceSync sync = SrsCardFaceSync(
        evaluate: (String s) async {
          sent.add(s);
          return true;
        },
        reloadShell: () {},
      )..shellLoaded();
      SrsCardFaceDocument doc(SrsCardAppearance a) => SrsCardFaceDocument.of(
        SrsCardFace(
          cardId: 'c',
          showingAnswer: true,
          bodyHtml: '<b>x</b>',
          css: '.card{}',
          languageCode: 'ja',
          onBridgeKey: (_) {},
        ),
        dark: false,
        background: Colors.white,
        foreground: Colors.black,
        accent: Colors.teal,
        onAccent: Colors.white,
        mediaUrlPrefix: 'https://srs.local/media/',
        themedScrollbar: false,
        appearanceCss: _css(a),
        appearanceClasses: srsCardAppearanceClasses(a),
      );
      sync.update(doc(const SrsCardAppearance()));
      sync.update(
        doc(const SrsCardAppearance(textScale: 1.2, dictUnified: false)),
      );
      await Future<void>.delayed(Duration.zero);
      expect(sent, hasLength(2));
      expect(sent.last, contains('__fushiSrsSetTheme'));
      expect(sent.last, contains('--fushi-srs-text-scale:1.2;'));
      expect(sent.last, isNot(contains('__fushiSrsSetCard(')));
      expect(sent.last, isNot(contains('fushi-srs-dict-unified')));
    });
  });

  group('外观只作用于 Fushi 卡片', () {
    SrsCardFaceDocument docFor({
      required bool fushiCard,
      SrsCardColorSource colorSource = SrsCardColorSource.custom,
    }) => srsCardFaceDocumentFor(
      SrsCardFace(
        cardId: 'c',
        showingAnswer: true,
        bodyHtml: '<b>x</b>',
        css: '.card{}',
        languageCode: 'ja',
        onBridgeKey: (_) {},
        fushiCard: fushiCard,
      ),
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      ),
      appearance: SrsCardAppearance(
        colorSource: colorSource,
        customAccent: 0xFFB3261E,
        showPicture: false,
        // 设计系统样式覆盖另有专门测试（srs_card_design_skin_test.dart）；这里只看
        // Fushi 卡片专属的外观不外漏。
        designSkin: false,
      ),
      labels: _labels,
      mediaUrlPrefix: 'https://srs.local/media/',
      themedScrollbar: false,
      fontUrl: (String path) => path,
      fonts: const <Map<String, dynamic>>[
        <String, dynamic>{'name': 'Klee One'},
      ],
    );

    test('Fushi 卡片：变量 / 类名 / 字体 / 自定义配色都注入', () {
      final SrsCardFaceDocument d = docFor(fushiCard: true);
      expect(d.themeCss, contains('--fushi-srs-font-ja:"Klee One"'));
      expect(d.themeCss, contains('--fushi-srs-label-more:'));
      expect(d.classes, contains('fushi-srs-hide-picture'));
      expect(d.classes, contains('fushi-srs-dict-unified'));
    });

    test('Lapis / 自建类型：拿不到任何外观变量、类名与字体，配色就是 app 主题', () {
      final SrsCardFaceDocument d = docFor(fushiCard: false);
      expect(d.themeCss, isNot(contains('--fushi-srs-font')));
      expect(d.themeCss, isNot(contains('--fushi-srs-label')));
      expect(d.themeCss, isNot(contains('--fushi-srs-text-scale')));
      expect(d.themeCss, isNot(contains('@font-face')));
      expect(d.classes, isNot(contains('fushi-srs-')));
      final ColorScheme app = ColorScheme.fromSeed(seedColor: Colors.teal);
      expect(
        d.themeCss,
        contains(
          '--fushi-srs-accent:#${(app.primary.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
        ),
      );
    });

    test('底色：只有 Fushi 卡片的自定义配色由宿主铺，其它情况宿主不铺、透出复习页背景', () {
      String hex(Color c) =>
          '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
      final ColorScheme custom = ColorScheme.fromSeed(
        seedColor: const Color(0xFFB3261E),
      );
      expect(
        docFor(fushiCard: true).themeCss,
        contains('html,body{background:${hex(custom.surface)};'),
      );
      // 模板 `.card` 写透明时要透出复习页背景（WebView 本身也是透明的），宿主不能
      // 再垫一层主题 surface。
      expect(
        docFor(fushiCard: false).themeCss,
        contains('html,body{background:transparent;'),
      );
      // Fushi 卡跟随 app 主题配色：与页面背景同色，宿主也不铺，透出路由层的形状背景。
      expect(
        docFor(fushiCard: true, colorSource: SrsCardColorSource.app).themeCss,
        contains('html,body{background:transparent;'),
      );
    });
  });

  group('预览框（1:1 渲染，不缩放平台视图）', () {
    test('手机：宽 = min(390, 可用宽)，居中且对齐整设备像素，强制单栏', () {
      final SrsCardPreviewFrame narrow = srsCardPreviewFrame(
        SrsCardPreviewWidth.phone,
        availableWidth: 351.3,
        devicePixelRatio: 2,
      );
      expect(narrow.width, 351);
      expect(narrow.left, 0);
      expect(narrow.layout, SrsCardLayout.narrow);
      expect(narrow.pageZoom, isNull);
      final SrsCardPreviewFrame roomy = srsCardPreviewFrame(
        SrsCardPreviewWidth.phone,
        availableWidth: 861,
        devicePixelRatio: 1.25,
      );
      // 宽与左边距都落在整设备像素上（1.25 倍屏：390 → 389.6）。
      expect(roomy.width, closeTo(390, 0.8));
      expect(roomy.width * 1.25, (roomy.width * 1.25).roundToDouble());
      expect(roomy.left * 1.25, (roomy.left * 1.25).roundToDouble());
      expect(roomy.left, closeTo((861 - roomy.width) / 2, 0.8));
    });

    test('桌面：占满可用宽、强制双栏；比 760 窄时用页面内 zoom 模拟 1100 视口', () {
      final SrsCardPreviewFrame wide = srsCardPreviewFrame(
        SrsCardPreviewWidth.desktop,
        availableWidth: 840,
        devicePixelRatio: 1,
      );
      expect(wide.width, 840);
      expect(wide.layout, SrsCardLayout.wide);
      expect(wide.pageZoom, isNull);
      final SrsCardPreviewFrame phoneScreen = srsCardPreviewFrame(
        SrsCardPreviewWidth.desktop,
        availableWidth: 350,
        devicePixelRatio: 3,
      );
      expect(phoneScreen.pageZoom, closeTo(350 / 1100, 1e-6));
    });

    test('强制版式与 zoom 进外壳主题部分（换版式不重放卡片）', () {
      final SrsCardFace face = SrsCardFace(
        cardId: 'c',
        showingAnswer: true,
        bodyHtml: '<b>x</b>',
        css: '',
        languageCode: 'ja',
        onBridgeKey: (_) {},
      );
      SrsCardFaceDocument doc(SrsCardFace f) => SrsCardFaceDocument.of(
        f,
        dark: false,
        background: Colors.white,
        foreground: Colors.black,
        accent: Colors.teal,
        onAccent: Colors.white,
        mediaUrlPrefix: 'https://srs.local/media/',
        themedScrollbar: false,
      );
      final SrsCardFaceDocument wide = doc(
        face.withLayout(SrsCardLayout.wide, pageZoom: 0.5),
      );
      expect(wide.classes, contains('fushi-srs-layout-wide'));
      expect(wide.themeCss, contains('html{zoom:0.5000;}'));
      expect(doc(face).classes, isNot(contains('fushi-srs-layout')));
      expect(doc(face).themeCss, isNot(contains('zoom')));
    });
  });

  group('字体供给', () {
    late Directory root;
    late File good;
    late File junk;
    setUp(() {
      root = Directory.systemTemp.createTempSync('srs-fonts-');
      good = File(p.join(root.path, 'good.ttf'))
        ..writeAsBytesSync(buildTestSfnt());
      junk = File(p.join(root.path, 'junk.ttf'))
        ..writeAsBytesSync(<int>[0x50, 0x4b, 3, 4, ...List<int>.filled(64, 1)]);
    });
    tearDown(() => root.deleteSync(recursive: true));

    Future<WebResourceResponse?> fetch(File f, Set<String> whitelist) =>
        srsCardFontResponse(
          Uri.parse(SrsCardOrigin.interceptHttps.fontUrl(f.path)),
          fontRoot: root.path,
          whitelist: whitelist,
        );

    test('字体目录内 + 外观引用 + 魔数对 → 200 带字节', () async {
      final WebResourceResponse? r = await fetch(good, <String>{
        p.canonicalize(good.path),
      });
      expect(r!.statusCode, 200);
      expect(r.data, isA<Uint8List>());
      expect(r.data!.length, buildTestSfnt().length);
    });

    test('外观没引用 / 魔数不对 / 目录外 → 404；不是字体 URL → null', () async {
      expect((await fetch(good, <String>{}))!.statusCode, 404);
      expect(
        (await fetch(junk, <String>{p.canonicalize(junk.path)}))!.statusCode,
        404,
      );
      final Directory other = Directory.systemTemp.createTempSync('srs-other-');
      addTearDown(() => other.deleteSync(recursive: true));
      final File outside = File(p.join(other.path, 'x.ttf'))
        ..writeAsBytesSync(good.readAsBytesSync());
      expect(
        (await fetch(outside, <String>{
          p.canonicalize(outside.path),
        }))!.statusCode,
        404,
      );
      expect(
        await srsCardFontResponse(
          Uri.parse('https://srs.local/media/a.png'),
          fontRoot: root.path,
          whitelist: const <String>{},
        ),
        isNull,
      );
    });
  });

  group('外观定制页', () {
    for (final bool apple in <bool>[false, true]) {
      for (final Size size in <Size>[
        const Size(1280, 900),
        const Size(390, 844),
      ]) {
        final String label =
            '${apple ? 'Apple' : 'MD3'} ${size.width.toInt()}x${size.height.toInt()}';
        testWidgets('[$label] 控件改动即时更新预览、不溢出', (WidgetTester tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
            () => openSrsTestStore(),
          ))!;
          addTearDown(() => tester.runAsync(db.close));
          final _AppearanceApp app = _AppearanceApp();
          await ensureMemoryDictionaries(app, tester: tester);
          await tester.pumpWidget(
            ProviderScope(
              overrides: <Override>[
                appProvider.overrideWith((Ref ref) => app),
                srsStoreProvider.overrideWith((Ref ref) async => store),
                srsCardFontRootProvider.overrideWithValue(null),
                // 预览卡面：显示当前外观注入的宿主类名（WebView 卡面在测试里没有）。
                srsCardFaceBuilderProvider.overrideWithValue(
                  (BuildContext context, SrsCardFace face) => Consumer(
                    builder: (BuildContext context, WidgetRef ref, _) => Text(
                      'face:${face.layout.name}:'
                      '${face.showingAnswer ? 'back' : 'front'}:'
                      '${srsCardAppearanceClasses(ref.watch(srsCardAppearanceProvider))}',
                      key: const ValueKey<String>('preview-face'),
                    ),
                  ),
                ),
              ],
              child: TranslationProvider(
                child: MaterialApp(
                  theme: buildFushiThemeData(
                    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                    textTheme: Typography.material2021().black,
                    glass: FushiGlassMaterial.off,
                    glassDesign: apple,
                  ),
                  builder: (BuildContext context, Widget? child) =>
                      FushiGlassScope(child: child!),
                  home: const SrsCardAppearancePage(),
                ),
              ),
            ),
          );
          for (int i = 0; i < 8; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)),
            );
            await tester.pump(const Duration(milliseconds: 80));
          }
          expect(tester.takeException(), isNull);
          String faceText() => tester
              .widget<Text>(find.byKey(const ValueKey<String>('preview-face')))
              .data!;
          final String layout = size.width >= 840 ? 'wide' : 'narrow';
          expect(
            faceText(),
            'face:$layout:back:fushi-srs-gloss-expanded '
            'fushi-srs-dict-unified fushi-srs-freq-aggregate',
          );
          expect(
            find.byKey(const ValueKey<String>('srs-card-preview-frame')),
            findsOneWidget,
          );
          // 预览链路里不许缩放卡面平台视图（缩放纹理 = 文字发糊）。
          final Finder faceFinder = find.byKey(
            const ValueKey<String>('preview-face'),
          );
          expect(
            find.ancestor(of: faceFinder, matching: find.byType(FittedBox)),
            findsNothing,
          );
          for (final Transform tr in tester.widgetList<Transform>(
            find.ancestor(of: faceFinder, matching: find.byType(Transform)),
          )) {
            expect(tr.transform.isIdentity(), isTrue);
          }
          // 卡面框左缘落在整设备像素上。
          final double left = tester
              .getTopLeft(
                find.byKey(const ValueKey<String>('srs-card-preview-frame')),
              )
              .dx;
          expect(left, left.roundToDouble());

          // 关掉统一词典样式：偏好立即变、预览立即跟。
          final Finder unify = find.byKey(
            const ValueKey<String>('srs-card-dict-unified'),
          );
          await tester.scrollUntilVisible(
            unify,
            200,
            scrollable: find
                .descendant(
                  of: find.byKey(
                    const ValueKey<String>('srs-card-appearance-controls'),
                  ),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          // 直接走开关行的 onChanged（与点按同一条路径：写偏好 → provider → 预览）。
          tester.widget<AdaptiveSettingsSwitchRow>(unify).onChanged!(false);
          await tester.pump(const Duration(milliseconds: 300));
          expect(app.value.dictUnified, isFalse);
          expect(
            faceText(),
            'face:$layout:back:fushi-srs-gloss-expanded fushi-srs-freq-aggregate',
          );

          // 注音颜色行（两套设计系统都在）：自定义时副标题标明；取色框里「跟随」改回默认。
          await app.prefsRepo.setSrsCardAppearance(
            app.value.copyWith(rubyColor: 0xFFB3261E),
          );
          await tester.pump(const Duration(milliseconds: 300));
          final Finder rubyRow = find.byKey(
            const ValueKey<String>('srs-card-ruby-color'),
          );
          expect(rubyRow, findsOneWidget);
          expect(
            find.descendant(
              of: rubyRow,
              matching: find.text(t.srs_card_appearance_ruby_color_custom),
            ),
            findsOneWidget,
          );
          tester.widget<AdaptiveSettingsRow>(rubyRow).onTap!();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(find.text(t.srs_card_appearance_ruby_color_follow));
          await tester.pump(const Duration(milliseconds: 400));
          expect(app.value.followsRubyColor, isTrue);
          expect(
            find.descendant(
              of: rubyRow,
              matching: find.text(t.srs_card_appearance_ruby_color_follow),
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // 预览与复习页一样走 Fushi 卡片的混合渲染：上面的卡面是释义区 WebView。
          expect(
            find.byKey(const ValueKey<String>('srs-card-preview-native')),
            findsOneWidget,
          );
          // 正面 / 背面切换：正面完全原生，释义 WebView 不在台面上（保活在 Offstage 里）。
          await tester.tap(find.text(t.srs_card_appearance_preview_front));
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            find.byKey(const ValueKey<String>('srs-fushi-front')),
            findsOneWidget,
          );
          expect(faceFinder, findsNothing);
          expect(tester.takeException(), isNull);

          // 卡面字体一行 → 统一字体库，用途预选「复习卡片」。
          if (!apple && size.width >= 840) {
            final Finder fontRow = find.byKey(
              const ValueKey<String>('srs-card-font-library'),
            );
            await tester.scrollUntilVisible(
              fontRow,
              -200,
              scrollable: find
                  .descendant(
                    of: find.byKey(
                      const ValueKey<String>('srs-card-appearance-controls'),
                    ),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            // 与点按同一条路径：行的 onTap → 推字体库页。
            tester.widget<AdaptiveSettingsNavigationRow>(fontRow).onTap();
            for (int i = 0; i < 6; i++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            expect(
              find.byWidgetPredicate(
                (Widget w) =>
                    w is CustomFontsPage && w.target == FontTarget.srsCard,
              ),
              findsOneWidget,
            );
            tester.takeException();
          }
        });
      }
    }
  });

  test('卡面分语言变量按字体的语言范围取舍（中文字体不进日文变量）', () {
    final String css = _css(
      const SrsCardAppearance(),
      fonts: <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'Noto Serif SC',
          kFontLanguagesKey: <String>['zh'],
        },
        <String, dynamic>{
          'name': 'Klee One',
          kFontLanguagesKey: <String>['ja'],
        },
        <String, dynamic>{'name': 'Inter'},
      ],
    );
    expect(
      css,
      contains('--fushi-srs-font-ja:"Klee One", "Inter", "Hiragino Sans"'),
    );
    expect(
      css,
      contains('--fushi-srs-font-zh:"Noto Serif SC", "Inter", "PingFang SC"'),
    );
    expect(
      css,
      contains(
        '--fushi-srs-font-zh-hant:"Noto Serif SC", "Inter", "PingFang TC"',
      ),
    );
    // 界面文字跟显示语言，不看范围。
    expect(
      css,
      contains(
        '--fushi-srs-font-ui:"Noto Serif SC", "Klee One", "Inter", system-ui',
      ),
    );
  });
}

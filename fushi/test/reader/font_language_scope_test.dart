import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_library_widgets.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_specimen.dart';
import 'package:fushi/src/reader/dictionary_font_css.dart';
import 'package:fushi/src/reader/dictionary_language_css.dart';
import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/sync/font_sync.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/app_prefs_host_context.dart';
import '../helpers/shortcut_scope.dart';

/// 字体的内容语言范围：同时读日文与中文的用户把中文字体限定给中文，日文内容的字体链
/// 不再被它接管（按内容语言渲染的用途：正文、歌词、查词弹窗、复习卡面）。
void main() {
  FontLanguageScope scope(List<String> tags) => FontLanguageScope.of(tags);

  group('FontLanguageScope.admits', () {
    test('空范围 = 所有语言（含语言未知）', () {
      expect(FontLanguageScope.all.admits('ja'), isTrue);
      expect(FontLanguageScope.all.admits(null), isTrue);
      expect(FontLanguageScope.all.admits(''), isTrue);
    });

    test('主语言标签按 BCP-47 前缀匹配，CJK 别名归入同一语言', () {
      final FontLanguageScope zh = scope(<String>['zh']);
      for (final String tag in <String>[
        'zh',
        'zh-Hans',
        'zh-Hant',
        'zh-TW',
        'zh_CN',
        'cmn',
        'yue',
      ]) {
        expect(zh.admits(tag), isTrue, reason: tag);
      }
      expect(zh.admits('ja'), isFalse);
      final FontLanguageScope ja = scope(<String>['ja']);
      expect(ja.admits('ja-JP'), isTrue);
      expect(ja.admits('jpn'), isTrue);
      expect(ja.admits('zh'), isFalse);
      expect(scope(<String>['en']).admits('en-US'), isTrue);
    });

    test('zh-Hant 只命中繁体（含按地区推断）；zh-Hans 命中简体与不带子标签的 zh', () {
      final FontLanguageScope hant = scope(<String>['zh-Hant']);
      expect(hant.admits('zh-Hant'), isTrue);
      expect(hant.admits('zh-TW'), isTrue);
      expect(hant.admits('zh-HK'), isTrue);
      expect(hant.admits('zh-Hans'), isFalse);
      expect(hant.admits('zh-CN'), isFalse);
      expect(hant.admits('zh'), isFalse);
      final FontLanguageScope hans = scope(<String>['zh-Hans']);
      expect(hans.admits('zh'), isTrue);
      expect(hans.admits('zh-CN'), isTrue);
      expect(hans.admits('zh-TW'), isFalse);
    });

    test('非 CJK 带地区子标签：前缀匹配', () {
      final FontLanguageScope ptBr = scope(<String>['pt-BR']);
      expect(ptBr.admits('pt-BR'), isTrue);
      expect(ptBr.admits('pt-br'), isTrue);
      expect(ptBr.admits('pt-PT'), isFalse);
      expect(ptBr.admits('pt'), isFalse);
    });

    test('有范围的字体不用于语言未知的内容', () {
      final FontLanguageScope zh = scope(<String>['zh']);
      expect(zh.admits(null), isFalse);
      expect(zh.admits(''), isFalse);
      expect(zh.admits('und'), isFalse);
    });

    test('多个标签取并集；of() 去空白 / 去重 / 丢未知', () {
      final FontLanguageScope s = scope(<String>[
        ' ja ',
        'JA',
        'zh_Hant',
        'und',
        '',
        '12',
      ]);
      expect(s.tags, <String>{'ja', 'zh-Hant'});
      expect(s.admits('ja'), isTrue);
      expect(s.admits('zh-TW'), isTrue);
      expect(s.admits('zh-CN'), isFalse);
      expect(scope(<String>['ja']).union(FontLanguageScope.all).isAll, isTrue);
    });

    test('parse 容错：缺键 / 形状不对 = 所有语言', () {
      expect(FontLanguageScope.parse(null).isAll, isTrue);
      expect(FontLanguageScope.parse('ja').isAll, isTrue);
      expect(FontLanguageScope.parse(<Object?>[1, null]).isAll, isTrue);
      expect(FontLanguageScope.parse(<Object?>['ja', 3]).tags, <String>{'ja'});
    });
  });

  group('目录 JSON（v2 font_catalog 行）', () {
    test('有范围才写 languages 键；没设过的行与加字段前逐字节相同', () {
      final FontCatalogEntry plain = const FontCatalogEntry(
        id: 'font_1',
        name: 'Klee One',
        path: null,
      );
      expect(plain.toJson(), <String, dynamic>{
        'id': 'font_1',
        'name': 'Klee One',
        'path': null,
      });
      final FontCatalogEntry scoped = plain.withLanguages(
        scope(<String>['zh-Hans', 'zh-Hant']),
      );
      expect(scoped.toJson()[kFontLanguagesKey], <String>[
        'zh-Hans',
        'zh-Hant',
      ]);
      expect(scoped.toFontListMap(enabled: true)[kFontLanguagesKey], <String>[
        'zh-Hans',
        'zh-Hant',
      ]);
      expect(
        plain.toFontListMap(enabled: true).containsKey(kFontLanguagesKey),
        isFalse,
      );
    });

    test('往返：带范围的目录解析回来范围不丢；旧 JSON 没有这个键 = 所有语言', () {
      final FontCatalogState state = FontCatalogState(
        fonts: <FontCatalogEntry>[
          FontCatalogEntry(
            id: 'font_1',
            name: 'Noto Serif SC',
            path: null,
            languages: scope(<String>['zh']),
          ),
          const FontCatalogEntry(id: 'font_2', name: 'Klee One', path: null),
        ],
        targets: const <String, List<FontTargetFont>>{
          ReaderSettings.fontKeyBody: <FontTargetFont>[
            FontTargetFont(fontId: 'font_1', enabled: true),
            FontTargetFont(fontId: 'font_2', enabled: true),
          ],
        },
      );
      final FontCatalogState back = FontCatalogState.tryParse(
        catalogJson: jsonEncode(state.toCatalogJson()),
        targetsJson: jsonEncode(state.toTargetsJson()),
        targetKeys: const <String>[ReaderSettings.fontKeyBody],
      )!;
      expect(back.fonts.first.languages, scope(<String>['zh']));
      expect(back.fonts.last.languages.isAll, isTrue);

      // 旧版本写的目录（没有 languages 键）+ 将来版本多出的未知键：都照常解析。
      final FontCatalogState? legacy = FontCatalogState.tryParse(
        catalogJson: jsonEncode(<String, Object?>{
          'version': FontCatalogState.version,
          'fonts': <Object?>[
            <String, Object?>{
              'id': 'font_1',
              'name': 'Klee One',
              'path': null,
              'someFutureField': <int>[1],
            },
          ],
        }),
        targetsJson: jsonEncode(<String, Object?>{
          'version': FontCatalogState.version,
          'targets': <String, Object?>{},
        }),
        targetKeys: const <String>[ReaderSettings.fontKeyBody],
      );
      expect(legacy, isNotNull);
      expect(legacy!.fonts.single.languages.isAll, isTrue);
    });

    test('字体库页的行 ↔ 目录状态互转带着范围走（改用途开关不冲掉范围）', () {
      final FontCatalogState state = FontCatalogState(
        fonts: <FontCatalogEntry>[
          FontCatalogEntry(
            id: 'font_1',
            name: 'Noto Serif SC',
            path: null,
            languages: scope(<String>['zh-Hans']),
          ),
        ],
        targets: const <String, List<FontTargetFont>>{
          ReaderSettings.fontKeyBody: <FontTargetFont>[
            FontTargetFont(fontId: 'font_1', enabled: true),
          ],
        },
      );
      final List<CustomFontCatalogRow> rows = customFontCatalogRowsFromState(
        state,
      );
      rows.single.targetEnabled[FontTarget.dictionary] = true;
      final FontCatalogState back = customFontCatalogStateFromRows(rows);
      expect(back.fonts.single.languages, scope(<String>['zh-Hans']));
    });
  });

  group('字体链解析（resolveChain 唯一判据）', () {
    final List<Map<String, dynamic>> fonts = <Map<String, dynamic>>[
      <String, dynamic>{
        'name': 'Noto Serif SC',
        'path': null,
        kFontLanguagesKey: <String>['zh'],
      },
      <String, dynamic>{
        'name': 'Klee One',
        'path': null,
        kFontLanguagesKey: <String>['ja'],
      },
      <String, dynamic>{'name': 'Inter', 'path': null},
    ];

    List<String> families(FontChainLanguage language) => <String>[
      for (final FontChainFace face in ReaderCustomFontCss.resolveChain(
        fonts,
        language: language,
      ))
        face.family,
    ];

    test('按内容语言取舍；不限语言的字体总在；anyContent 不看范围', () {
      expect(families(const FontChainLanguage.content('ja')), <String>[
        'Klee One',
        'Inter',
      ]);
      expect(families(const FontChainLanguage.content('zh-TW')), <String>[
        'Noto Serif SC',
        'Inter',
      ]);
      expect(families(const FontChainLanguage.content(null)), <String>[
        'Inter',
      ]);
      expect(families(FontChainLanguage.anyContent), <String>[
        'Noto Serif SC',
        'Klee One',
        'Inter',
      ]);
    });

    test('build 的 font-family 同样按语言取舍', () {
      expect(
        ReaderCustomFontCss.build(
          fonts,
          language: const FontChainLanguage.content('ja'),
        ).fontFamily,
        '"Klee One", "Inter"',
      );
    });
  });

  group('阅读器正文 CSS：日文书 vs 中文书', () {
    test('同一份正文字体链，日文会话不含中文字体，中文会话不含日文字体', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
        hostContext: appPrefsTestHostContext(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      final FontCatalogState state = FontCatalogState(
        fonts: <FontCatalogEntry>[
          FontCatalogEntry(
            id: 'font_1',
            name: 'Zh Book Serif',
            path: null,
            languages: scope(<String>['zh']),
          ),
          FontCatalogEntry(
            id: 'font_2',
            name: 'Ja Book Pen',
            path: null,
            languages: scope(<String>['ja']),
          ),
        ],
        targets: const <String, List<FontTargetFont>>{
          ReaderSettings.fontKeyBody: <FontTargetFont>[
            FontTargetFont(fontId: 'font_1', enabled: true),
            FontTargetFont(fontId: 'font_2', enabled: true),
          ],
        },
      );
      await settings
          .saveFontLibraryState(state, <String, List<Map<String, dynamic>>>{
            ReaderSettings.fontKeyBody: state.fontListForTarget(
              ReaderSettings.fontKeyBody,
            ),
          });

      String bodyCss(String? language) => ReaderContentStyles.css(
        settings: settings,
        contentLanguage: language,
      );

      final String ja = bodyCss('ja');
      expect(ja, contains('"Ja Book Pen"'));
      expect(ja, isNot(contains('Zh Book Serif')));
      final String zh = bodyCss('zh-Hans');
      expect(zh, contains('"Zh Book Serif"'));
      expect(zh, isNot(contains('Ja Book Pen')));
      final String unknown = bodyCss(null);
      expect(unknown, isNot(contains('Ja Book Pen')));
      expect(unknown, isNot(contains('Zh Book Serif')));
    });
  });

  group('查词弹窗分语言规则', () {
    test('DictionaryFontCss.build 给每个家族带出范围', () {
      final DictionaryFontBuild css = DictionaryFontCss.build(
        <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'Noto Serif SC',
            'path': null,
            kFontLanguagesKey: <String>['zh'],
          },
          <String, dynamic>{'name': 'Klee One', 'path': null},
        ],
      );
      expect(css.families, <String>['Noto Serif SC', 'Klee One']);
      expect(css.familyLanguages['Noto Serif SC'], scope(<String>['zh']));
      expect(css.familyLanguages['Klee One']!.isAll, isTrue);
    });

    test(':lang() 与词典级规则只放范围含该语言的家族', () {
      final String css = dictionaryLanguageFontCss(
        customFamilies: const <String>['Noto Serif SC', 'Klee One'],
        familyLanguages: <String, FontLanguageScope>{
          'Noto Serif SC': scope(<String>['zh']),
          'Klee One': scope(<String>['ja']),
        },
        dictionaries: const <DictionaryLanguageEntry>[
          DictionaryLanguageEntry(name: 'JaZh', glossaryLanguage: 'zh-Hans'),
        ],
        platform: TargetPlatform.windows,
        defaultLanguage: 'ja',
      );
      String rule(String selector) => css
          .split('\n')
          .firstWhere((String line) => line.startsWith(selector));
      expect(rule(':lang(ja)'), contains('"Klee One"'));
      expect(rule(':lang(ja)'), isNot(contains('Noto Serif SC')));
      expect(rule(':lang(zh)'), contains('"Noto Serif SC"'));
      expect(rule(':lang(zh)'), isNot(contains('Klee One')));
      expect(rule(':lang(zh-Hant)'), contains('"Noto Serif SC"'));
      expect(rule(':lang(ko)'), isNot(contains('Klee One')));
      expect(rule('[data-dictionary="JaZh"]'), contains('"Noto Serif SC"'));
      expect(rule('[data-dictionary="JaZh"]'), isNot(contains('Klee One')));
      // 兜底层按默认内容语言（ja）。
      expect(rule('html, body'), contains('"Klee One"'));
      expect(rule('html, body'), isNot(contains('Noto Serif SC')));
    });

    test('改了范围，词典字体 memo 的指纹随之变', () {
      final String before = DictionaryFontCss.fontListFingerprint(
        <Map<String, dynamic>>[
          <String, dynamic>{'name': 'Klee One', 'path': null},
        ],
      );
      final String after = DictionaryFontCss.fontListFingerprint(
        <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'Klee One',
            'path': null,
            kFontLanguagesKey: <String>['ja'],
          },
        ],
      );
      expect(after, isNot(before));
    });
  });

  group('字体同步带范围', () {
    test('清单带了 languages 以对端为准（含清空）；旧清单没带不动本机', () {
      final FontCatalogState local = FontCatalogState(
        fonts: <FontCatalogEntry>[
          FontCatalogEntry(
            id: 'font_1',
            name: 'Noto Serif SC',
            path: null,
            languages: scope(<String>['zh']),
          ),
        ],
        targets: const <String, List<FontTargetFont>>{},
      );
      FontCatalogState merge(Map<String, Object?> row) {
        final RemoteFontManifest manifest = RemoteFontManifest.parse(
          <String, Object?>{
            'version': kFontSyncManifestVersion,
            'fonts': <Object?>[
              <String, Object?>{'id': 'r1', 'name': 'Noto Serif SC', ...row},
            ],
          },
        );
        final RemoteFontRow remote = manifest.fonts.single;
        return mergeRemoteFontConfig(
          local: local,
          remoteFonts: <String, ResolvedRemoteFont>{
            remote.id: (
              name: remote.name,
              path: null,
              axes: remote.axes,
              languages: remote.languages,
            ),
          },
          remoteTargets: const <String, List<RemoteFontTargetRow>>{},
        );
      }

      expect(
        merge(<String, Object?>{
          kFontLanguagesKey: <String>['zh-Hant'],
        }).fonts.single.languages,
        scope(<String>['zh-Hant']),
      );
      expect(
        merge(<String, Object?>{
          kFontLanguagesKey: <String>[],
        }).fonts.single.languages.isAll,
        isTrue,
      );
      expect(
        merge(const <String, Object?>{}).fonts.single.languages,
        scope(<String>['zh']),
      );
    });
  });

  group('字体详情面板的「语言」', () {
    setUp(() => LocaleSettings.setLocale(AppLocale.en));

    testWidgets('多选语言回传整份范围；有范围时样张卡显示语言徽标', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 2400);
      addTearDown(tester.view.reset);
      final List<FontLanguageScope> emitted = <FontLanguageScope>[];
      FontLibraryEntryView entry(FontLanguageScope languages) =>
          FontLibraryEntryView(
            identity: 'Noto Serif SC\u0000',
            name: 'Noto Serif SC',
            isFile: false,
            family: null,
            state: FontSpecimenState.ready,
            targets: const <FontTarget>{FontTarget.body},
            languages: languages,
          );
      Widget app(Widget child) => TranslationProvider(
        child: withShortcutScope(MaterialApp(home: Scaffold(body: child))),
      );

      await tester.pumpWidget(
        app(
          FontLibraryDetailPanel(
            entry: entry(scope(<String>['zh-Hans'])),
            script: FontSampleScript.simplifiedChinese,
            customSample: '',
            onToggleTarget: (_) {},
            onDelete: () {},
            onLanguagesChanged: emitted.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(t.font_library_languages_title), findsOneWidget);
      FushiToggleButton chip(String tag) => tester.widget<FushiToggleButton>(
        find.byKey(ValueKey<String>('font-detail-language-$tag')),
      );
      expect(chip('zh-Hans').selected, isTrue);
      expect(chip('zh-Hant').selected, isFalse);
      expect(chip('ja').selected, isFalse);

      chip('zh-Hant').onChanged!(true);
      expect(emitted.last, scope(<String>['zh-Hans', 'zh-Hant']));
      chip('zh-Hans').onChanged!(false);
      expect(emitted.last.isAll, isTrue);

      // 样张卡：有范围显示语言徽标，不限语言不显示。
      await tester.pumpWidget(
        app(
          FontUsageBadges(
            targets: const <FontTarget>{FontTarget.body},
            languages: scope(<String>['zh-Hans']),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey<String>('font-language-badge')),
        findsOneWidget,
      );
      expect(find.text('zh-Hans'), findsOneWidget);
      await tester.pumpWidget(
        app(const FontUsageBadges(targets: <FontTarget>{FontTarget.body})),
      );
      expect(
        find.byKey(const ValueKey<String>('font-language-badge')),
        findsNothing,
      );
    });
  });
}

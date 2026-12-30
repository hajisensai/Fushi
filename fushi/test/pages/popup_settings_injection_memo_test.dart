import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show MiningTtsFallbackVoice, setMiningTtsFallbackVoice;
import 'package:fushi/src/lookup/lookup_audio_playback.dart'
    show kLookupTtsFallbackAudioEntry;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/lookup/global_lookup_render.dart';
import 'package:fushi/src/lookup/global_lookup_stack.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/lookup/source_lookup_strip.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_capture.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi/src/utils/misc/learning_audio_ducking.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiEinkTheme;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import 'package:fushi/src/reader/font_file_health.dart';
import '../helpers/test_sfnt.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fixed_popup_dictionary_entry.dart';

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

/// BUG-717 ③：查词静态注入串的 build 去重。
///
/// in-app 每次查词都重建整个静态设置负载（含 MB 级字体 data:URL 串的 join /
/// jsonEncode 转义扫描 / 模板插值），再与上一次的全串比较后大多丢弃——BUG-712 ③
/// 只去掉了重复 eval，没去掉重复 build。修复后 [buildPopupStaticSettingsJs] 按
/// 全部输入的廉价投影 memo：命中返回同一实例（同 revision，零 MB 级操作），
/// 失效路径覆盖「换字体 / 改主题 / 改偏好 / 切语言 / 换词典集」。
void main() {
  setUp(() async => _testHost = await openMemoryHost());
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    debugResetPopupSettingsInjectionCaches();
    ReaderFushiSource.readerSettings = null;
  });

  tearDown(() {
    ReaderFushiSource.readerSettings = null;
    debugResetPopupSettingsInjectionCaches();
    LocaleSettings.setLocale(AppLocale.en);
  });

  PopupStaticSettingsJs build(
    MemoAppModel appModel, {
    ThemeData? theme,
    PopupSettingsOptions options = const PopupSettingsOptions(),
  }) => buildPopupStaticSettingsJs(
    appModel: appModel,
    theme: theme ?? ThemeData(brightness: Brightness.light),
    options: options,
  );

  test('列数、字号、跳转按钮只要重排；会改词条内容的设置才换内容修订号', () {
    final MemoAppModel appModel = MemoAppModel();
    final PopupStaticSettingsJs first = build(appModel);
    for (final (String name, void Function() change)
        in <(String, void Function())>[
          ('列数', () => appModel.popupDictionaryColumnsValue = 3),
          ('字号', () => appModel.dictionaryFontSizeValue = 22),
          ('跳转按钮', () => appModel.popupNavButtonsValue = false),
        ]) {
      change();
      final PopupStaticSettingsJs next = build(appModel);
      expect(next.revision, isNot(first.revision), reason: name);
      expect(next.contentRevision, first.contentRevision, reason: name);
    }
    appModel.harmonicFrequencyValue = true;
    expect(build(appModel).contentRevision, isNot(first.contentRevision));
  });

  group('memo hit', () {
    test('unchanged inputs return the identical product (same revision)', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs first = build(appModel);
      final PopupStaticSettingsJs second = build(appModel);
      expect(
        identical(first, second),
        isTrue,
        reason: '同输入必须命中 memo 返回同一实例——命中路径不得再有 MB 级串重建',
      );
      expect(second.revision, first.revision);
    });

    test('per-options slots do not thrash each other', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs inApp1 = build(appModel);
      final PopupStaticSettingsJs global1 = build(
        appModel,
        options: const PopupSettingsOptions(globalLookup: true),
      );
      // 交替调用（in-app 弹窗与 app 外剪贴板面板并存的真实形态）不得互相冲刷。
      final PopupStaticSettingsJs inApp2 = build(appModel);
      final PopupStaticSettingsJs global2 = build(
        appModel,
        options: const PopupSettingsOptions(globalLookup: true),
      );
      expect(
        identical(inApp1, inApp2),
        isTrue,
        reason: 'options 组合各占一个 memo 槽，交替调用仍须命中',
      );
      expect(identical(global1, global2), isTrue);
      expect(inApp1.revision, isNot(global1.revision));
    });

    // 审查修复：原版把实现体（head + entries + tail 拼接）抄成期望值，无论
    // 实现怎么改都恒真。改成断言可观察行为：整帧路径里三段负载的**顺序**
    // （用注入串里的独立标记定位）、词条真的进了整帧、同输入整帧稳定、改输入
    // 整帧必变（host 以 settingsJs 变更为重渲判据，memo 不得把变更吞掉）。
    test('整帧 buildPopupSettingsJs：词条负载夹在静态 head/tail 之间且随输入变化', () async {
      final MemoAppModel appModel = MemoAppModel();
      // 整帧带查词选择（[AppModel.lookupSelection]）：生产只在初始化完成、词典仓库装载后构建。
      await ensureMemoryDictionaries(appModel);
      final DictionarySearchResult result = DictionarySearchResult(
        searchTerm: '語',
        entries: <DictionaryEntry>[
          DictionaryEntry(
            dictionaryName: 'd',
            word: '語',
            reading: 'ご',
            meaning: '"def"',
          ),
        ],
      );
      final ThemeData theme = ThemeData(brightness: Brightness.light);
      const PopupSettingsOptions options = PopupSettingsOptions(
        globalLookup: true,
      );
      String compose() => buildPopupSettingsJs(
        appModel: appModel,
        theme: theme,
        result: result,
        options: options,
      );
      final String composed = compose();

      final int headMarker = composed.indexOf('window.audioSources =');
      final int entriesMarker = composed.indexOf('window.lookupEntries =');
      final int tailMarker = composed.indexOf('window.dictionaryStyles =');
      expect(
        headMarker,
        greaterThanOrEqualTo(0),
        reason: '整帧必须带静态 head（设置/主题/字体）',
      );
      expect(entriesMarker, greaterThan(headMarker), reason: '词条负载插在 head 之后');
      expect(
        tailMarker,
        greaterThan(entriesMarker),
        reason:
            '词典样式/自定义 CSS 的 tail 在词条负载之后（popup.js '
            '依此顺序着色）',
      );
      expect(
        composed.substring(entriesMarker, tailMarker),
        contains('語'),
        reason: '词条内容必须真的进了整帧，不是空壳',
      );

      expect(
        compose(),
        composed,
        reason:
            '同输入整帧必须逐字节稳定——host 以串变更作重渲判据，'
            '抽风会变成无休止重渲',
      );

      appModel.globalDictCSSValue = 'body{color:red}';
      final String afterCssChange = compose();
      expect(
        afterCssChange,
        isNot(composed),
        reason:
            '静态输入变了整帧必须跟着变——memo 把真变更吞掉就是 '
            'BUG（用户改了设置弹窗不生效）',
      );
      expect(afterCssChange, contains('body{color:red}'));
    });

    testWidgets(
      'global host cold payload carries static; hot payload is dynamic-only',
      (WidgetTester tester) async {
        final MemoAppModel appModel = MemoAppModel();
        await ensureMemoryDictionaries(appModel, tester: tester);
        final DictionarySearchResult result = DictionarySearchResult(
          searchTerm: '語',
          entries: <DictionaryEntry>[
            DictionaryEntry(
              dictionaryName: 'd',
              word: '語',
              reading: 'ご',
              meaning: 'word',
            ),
          ],
        );
        // 用真正的宿主账本走一遍「首次渲染 → 平台收下 → 再次渲染」，而不是手工传
        // 两个裸 Set：账本是唯一入口，这样这条测试也顺带钉住 commit 的时机语义。
        final PopupStaticRevisionCache revisions = PopupStaticRevisionCache();
        const String hostKey = 'test-host';
        late StackRenderScript cold;
        late StackRenderScript hot;
        bool built = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                if (!built) {
                  built = true;
                  final List<GlobalLookupFramePayload> payloads =
                      <GlobalLookupFramePayload>[
                        GlobalLookupFramePayload(
                          frame: const GlobalLookupFrame(
                            id: kGlobalLookupRootFrameId,
                            query: '語',
                            parentIndex: -1,
                            resultCount: 1,
                          ),
                          result: result,
                        ),
                      ];
                  cold = buildStackRenderScript(
                    context: context,
                    appModel: appModel,
                    payloads: payloads,
                    screenWidth: 1920,
                    screenHeight: 1080,
                    maxWidth: 480,
                    maxHeight: 600,
                    staticRevisions: revisions,
                    hostKey: hostKey,
                    entriesStore: GlobalLookupEntriesStore(),
                  );
                  // 模拟平台侧 render 调用成功——只有此时才允许记账。
                  revisions.commit(hostKey, cold.pendingRevisions);
                  hot = buildStackRenderScript(
                    context: context,
                    appModel: appModel,
                    payloads: payloads,
                    screenWidth: 1920,
                    screenHeight: 1080,
                    maxWidth: 480,
                    maxHeight: 600,
                    staticRevisions: revisions,
                    hostKey: hostKey,
                    entriesStore: GlobalLookupEntriesStore(),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(cold.pendingRevisions, hasLength(1));
        expect(cold.script, contains('"staticHeadJs"'));
        expect(cold.script, contains('"staticTailJs"'));
        expect(
          hot.script,
          isNot(contains('"staticHeadJs"')),
          reason: '连续 Shift 查词不得再次跨 MethodChannel 发送 MB 级字体',
        );
        expect(hot.script, isNot(contains('"staticTailJs"')));
        expect(
          hot.pendingRevisions,
          isEmpty,
          reason: '第二次渲染没有新发出任何静态段，账本不该再收到待确认版本',
        );
        expect(hot.script, contains('"staticRevision"'));
        expect(hot.script, contains('"entriesJs"'));
        expect(hot.script, contains('"renderJs"'));
      },
    );

    // BUG-4939：macOS / Linux 的应用外宿主接不住 https 取回地址。大结果在这些宿主上
    // 必须从一开始就把词条写进脚本，不能发一个永远取不回的 fetch——取回挂着时卡片
    // 停在上一次的词条上（反馈 JjwV57oM44：每次点字都显示同一张「Lock」卡）。
    testWidgets(
      'global host without entries interception renders large results inline',
      (WidgetTester tester) async {
        final MemoAppModel appModel = MemoAppModel();
        await ensureMemoryDictionaries(appModel, tester: tester);
        final String gloss = 'g' * (kPopupEntriesFetchMinChars + 1024);
        DictionarySearchResult bigResult() => DictionarySearchResult(
          searchTerm: '語',
          entries: <DictionaryEntry>[
            DictionaryEntry(
              dictionaryName: 'd',
              word: '語',
              reading: 'ご',
              meaning: gloss,
            ),
          ],
        );
        late GlobalLookupFrameSettingsJs unsupported;
        late GlobalLookupFrameSettingsJs supported;
        late GlobalLookupEntriesStore supportedStore;
        bool built = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (BuildContext context) {
                if (!built) {
                  built = true;
                  unsupported = buildFrameSettingsJsParts(
                    context: context,
                    appModel: appModel,
                    result: bigResult(),
                    entriesStore: GlobalLookupEntriesStore(
                      fetchSupported: false,
                    ),
                  );
                  supportedStore = GlobalLookupEntriesStore(
                    fetchSupported: true,
                  );
                  supported = buildFrameSettingsJsParts(
                    context: context,
                    appModel: appModel,
                    result: bigResult(),
                    entriesStore: supportedStore,
                    advancedMiningHandoff: true,
                    sourceStrip: SourceLookupStrip.at('語を調べる', 0),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(
          unsupported.entriesAsync,
          isFalse,
          reason: '宿主不拦截取回地址时根卡不能等一个取不回的异步词条',
        );
        expect(
          unsupported.entriesJs,
          isNot(contains(GlobalLookupEntriesStore.urlPrefix)),
        );
        expect(unsupported.entriesJs, isNot(contains('fetch(')));
        expect(unsupported.entriesJs, contains(gloss));
        expect(unsupported.entriesJs, contains('window.__fushiRenderToken ='));
        expect(unsupported.renderJs, contains('window.renderPopup'));

        // iframe 共用同一静态段。无论词条同步还是异步到达，动作能力都随这张卡
        // 刷新，且要在首次渲染之前写好。
        expect(unsupported.staticRevision, supported.staticRevision);
        void expectCaps(String script, {required bool handoffAndStrip}) {
          final String caps = popupBridgeCapsScript(
            OverlayPopupBridgeHost(
              advancedMiningHandoff: handoffAndStrip,
              sourceStrip: handoffAndStrip,
              crossAppAudio: CrossAppAudioCapture.instance.isDesktop,
            ),
          );
          expect(
            script.indexOf(caps),
            inInclusiveRange(0, script.indexOf('window.renderPopup') - 1),
          );
        }

        expectCaps(unsupported.renderJs, handoffAndStrip: false);
        expectCaps(supported.entriesJs, handoffAndStrip: true);

        // 对照：拦截可用的宿主（Windows WebView2）照旧走取回，地址能取回原样字节。
        expect(supported.entriesAsync, isTrue);
        expect(supported.entriesJs, isNot(contains(gloss)));
        expect(
          supported.entriesJs,
          contains(GlobalLookupEntriesStore.urlPrefix),
        );
      },
    );
  });

  // BUG-2434：这条是墨水屏适配链路的**后半段**。前半段（覆盖主题必须带
  // FushiEinkTheme）由 test/dictionary/dictionary_popup_theme_test.dart 钉住；
  // 这里钉「拿到扩展之后，注入串里真的会 toggle eink class」——popup.css 的整个
  // html.eink 覆盖块挂在这个 class 上，少了它整块样式静默失效、无任何报错。
  group('eink class 注入', () {
    test('主题带 FushiEinkTheme(true) → 注入 toggle 成 true', () async {
      final MemoAppModel appModel = MemoAppModel();
      await ensureMemoryPrefs(appModel);
      final PopupStaticSettingsJs js = build(
        appModel,
        theme: ThemeData(
          brightness: Brightness.light,
          extensions: const <ThemeExtension<dynamic>>[FushiEinkTheme(true)],
        ),
      );
      expect(js.head, contains("classList.toggle('eink', true)"));
    });

    test('扩展为 false → toggle 成 false（要能摘除，不是只加不减）', () async {
      final MemoAppModel appModel = MemoAppModel();
      await ensureMemoryPrefs(appModel);
      final PopupStaticSettingsJs js = build(
        appModel,
        theme: ThemeData(
          brightness: Brightness.light,
          extensions: const <ThemeExtension<dynamic>>[FushiEinkTheme(false)],
        ),
      );
      expect(js.head, contains("classList.toggle('eink', false)"));
    });

    test('主题丢了扩展 → 恒 false（这正是 BUG-2434 的失效形态）', () async {
      final MemoAppModel appModel = MemoAppModel();
      await ensureMemoryPrefs(appModel);
      final PopupStaticSettingsJs js = build(
        appModel,
        theme: ThemeData(brightness: Brightness.light),
      );
      expect(js.head, contains("classList.toggle('eink', false)"));
    });
  });

  // 「调整上下文」按钮的 Apple 口径挂在 html.fushi-apple:not(.eink) 上：设计系统
  // 只能从主题的 FushiAppleColors 扩展读出来，注入串必须真 toggle 这个 class。
  group('fushi-apple class 注入', () {
    test('Apple 主题（带 FushiAppleColors）→ toggle 成 true', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs js = build(
        appModel,
        theme: ThemeData(
          brightness: Brightness.light,
          extensions: <ThemeExtension<dynamic>>[
            FushiAppleColors.of(Brightness.light, const Color(0xFF0A84FF)),
          ],
        ),
      );
      expect(js.head, contains("classList.toggle('fushi-apple', true)"));
    });

    test('MD3 主题（无 Apple 色板）→ toggle 成 false', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs js = build(appModel);
      expect(js.head, contains("classList.toggle('fushi-apple', false)"));
    });

    // 用户 2026-11-29「浏览器、全局、app 内查词样式统一，区分 Material / Cupertino」：
    // 桌面全局查词窗不是玻璃宿主，但设计系统层只看设计系统——Apple 下它也挂 fushi-apple，
    // Material 下挂 fushi-m3e（此前 Apple 下两层都不挂、落回基础样式）。
    test('桌面全局查词窗：Apple 主题也挂 fushi-apple（不随玻璃宿主）', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs js = build(
        appModel,
        options: const PopupSettingsOptions(globalLookup: true),
        theme: ThemeData(
          brightness: Brightness.light,
          extensions: <ThemeExtension<dynamic>>[
            FushiAppleColors.of(Brightness.light, const Color(0xFF0A84FF)),
          ],
        ),
      );
      expect(js.head, contains("classList.toggle('fushi-glass-host', false)"));
      expect(js.head, contains("classList.toggle('fushi-apple', true)"));
      expect(js.head, contains("classList.toggle('fushi-m3e', false)"));
    });

    test('桌面全局查词窗：MD3 主题挂 fushi-m3e、不挂 fushi-apple', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs js = build(
        appModel,
        options: const PopupSettingsOptions(globalLookup: true),
      );
      expect(js.head, contains("classList.toggle('fushi-apple', false)"));
      expect(js.head, contains("classList.toggle('fushi-m3e', true)"));
    });

    test('墨水屏 → 即使是 Apple 主题也 false', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs js = build(
        appModel,
        theme: ThemeData(
          brightness: Brightness.light,
          extensions: <ThemeExtension<dynamic>>[
            const FushiEinkTheme(true),
            FushiAppleColors.of(Brightness.light, const Color(0xFF0A84FF)),
          ],
        ),
      );
      expect(js.head, contains("classList.toggle('fushi-apple', false)"));
    });
  });

  group('memo invalidation', () {
    test('改偏好：flipping a window.* pref rebuilds with a new revision', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs before = build(appModel);
      expect(before.head, contains('window.collapseDictionaries = false'));

      appModel.collapseDictionariesValue = true;
      final PopupStaticSettingsJs after = build(appModel);
      expect(
        after.revision,
        isNot(before.revision),
        reason: '偏好变化必须换 revision（in-app 据此重发静态段）',
      );
      expect(after.head, contains('window.collapseDictionaries = true'));

      // 翻回去：允许失效过度（重建一次），但内容必须回到原值。
      appModel.collapseDictionariesValue = false;
      final PopupStaticSettingsJs back = build(appModel);
      expect(back.combined, before.combined);
    });

    test('切语言：locale switch rebuilds and carries the new i18n strings', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs en = build(appModel);

      LocaleSettings.setLocale(AppLocale.ja);
      final PopupStaticSettingsJs ja = build(appModel);
      expect(
        ja.revision,
        isNot(en.revision),
        reason: '静态段内嵌 i18n 文案，语言切换必须失效重建',
      );
      expect(ja.combined, isNot(en.combined));

      LocaleSettings.setLocale(AppLocale.en);
      final PopupStaticSettingsJs enAgain = build(appModel);
      expect(enAgain.combined, en.combined, reason: '切回原语言内容必须与最初一致（重建但不串味）');
    });

    test('改主题：brightness change rebuilds the theme vars', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs light = build(
        appModel,
        theme: ThemeData(brightness: Brightness.light),
      );
      final PopupStaticSettingsJs dark = build(
        appModel,
        theme: ThemeData(brightness: Brightness.dark),
      );
      expect(dark.revision, isNot(light.revision));
      expect(dark.head, contains("setAttribute('data-theme', 'dark')"));
      expect(light.head, contains("setAttribute('data-theme', 'light')"));
    });

    test('换词典集：折叠名单变化重建载荷；隐藏名单不进页面', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs before = build(appModel);

      appModel.dictionariesValue = <Dictionary>[
        Dictionary(
          name: 'CollapsedDict',
          formatKey: 'yomichan',
          order: 0,
          collapsedLanguages: <String>[JapaneseLanguage.instance.languageCode],
        ),
      ];
      final PopupStaticSettingsJs after = build(appModel);
      expect(
        after.revision,
        isNot(before.revision),
        reason: '词典集（折叠名单）变化必须失效重建',
      );
      expect(after.head, contains('CollapsedDict'));

      // 词典可见性只在 Dart 一处执行（LookupDocument.withoutDictionaries）：被关掉的
      // 词典的释义根本不进 JS，页面不需要、也拿不到那份名单。
      appModel.dictionariesValue = <Dictionary>[
        Dictionary(
          name: 'HiddenDict',
          formatKey: 'yomichan',
          order: 0,
          hiddenLanguages: <String>[JapaneseLanguage.instance.languageCode],
        ),
      ];
      final PopupStaticSettingsJs hidden = build(appModel);
      expect('${hidden.head}${hidden.tail}', isNot(contains('HiddenDict')));
      expect(
        '${hidden.head}${hidden.tail}',
        isNot(contains('hiddenDictionaryNames')),
      );
    });

    test('自定义 CSS：customDictCSS / globalDictCSS changes rebuild', () {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs before = build(appModel);

      appModel.customDictCSSValue = <String, String>{'d': '.entry{color:red}'};
      final PopupStaticSettingsJs after = build(appModel);
      expect(after.revision, isNot(before.revision));
      expect(after.tail, contains('.entry{color:red}'));
    });

    // 先确认 memo 真的命中，再只翻一个输入，断言 revision 必变且新值真的进了注入串。
    final List<
      ({String name, void Function(MemoAppModel model) mutate, String marker})
    >
    scalarCases =
        <
          ({
            String name,
            void Function(MemoAppModel model) mutate,
            String marker,
          })
        >[
          (
            name: 'appUiScale（界面大小 → zoom）',
            mutate: (MemoAppModel m) => m.appUiScaleValue = 1.5,
            marker: 'window.__fushiPopupUiScale = 1.5',
          ),
          (
            // 反馈 2jGkpD-iD6：弹窗缩放系数乘在界面大小之上，同样是 zoom 输入。
            name: 'popupUiScaleFactor（弹窗缩放 → zoom）',
            mutate: (MemoAppModel m) => m.popupUiScaleFactorValue = 0.5,
            marker: 'window.__fushiPopupUiScale = 0.5',
          ),
          (
            name: 'dictionaryFontSize（词典字号 → zoom）',
            mutate: (MemoAppModel m) => m.dictionaryFontSizeValue = 24,
            marker: 'window.__fushiPopupFontSize = 24.0',
          ),
          (
            name: 'popupWheelSpeed（BUG-1026 滚轮速度）',
            mutate: (MemoAppModel m) => m.popupWheelSpeedValue = 2.5,
            marker: 'window.__fushiPopupWheelSpeed = 2.5',
          ),
          (
            name: 'enabledAudioSources（音源列表）',
            mutate: (MemoAppModel m) =>
                m.enabledAudioSourcesValue = const <String>['jpod101'],
            marker: 'window.audioSources = ["jpod101"]',
          ),
          (
            name: 'deduplicatePitchAccents',
            mutate: (MemoAppModel m) => m.deduplicatePitchAccentsValue = true,
            marker: 'window.deduplicatePitchAccents = true',
          ),
          (
            name: 'harmonicFrequency',
            mutate: (MemoAppModel m) => m.harmonicFrequencyValue = true,
            marker: 'window.harmonicFrequency = true',
          ),
          (
            name: 'showExpressionTags',
            mutate: (MemoAppModel m) => m.showExpressionTagsValue = true,
            marker: 'window.showExpressionTags = true',
          ),
          (
            name: 'popupNavButtons（底部跳转按钮排）',
            mutate: (MemoAppModel m) => m.popupNavButtonsValue = false,
            marker: 'window.popupNavButtons = false',
          ),
          (
            name: 'popupInstantScroll（BUG-2284 瞬时滚动）',
            mutate: (MemoAppModel m) => m.popupInstantScrollValue = true,
            marker: 'window.__fushiPopupInstantScroll = true',
          ),
          (
            name: 'popupInstantScrollWheelStep（瞬时滚动滚轮步长）',
            mutate: (MemoAppModel m) =>
                m.popupInstantScrollWheelStepValue = 0.8,
            marker: 'window.__fushiPopupInstantScrollWheelStep = 0.8',
          ),
          (
            name: 'popupInstantScrollTouchStep（瞬时滚动触摸步长）',
            mutate: (MemoAppModel m) =>
                m.popupInstantScrollTouchStepValue = 0.4,
            marker: 'window.__fushiPopupInstantScrollTouchStep = 0.4',
          ),
          (
            name: 'compactGlossaries（BUG-2284 紧凑释义）',
            mutate: (MemoAppModel m) => m.compactGlossariesValue = true,
            marker: 'window.compactGlossaries = true',
          ),
          (
            name: 'dictionaryUnifiedStyle（词典样式统一）',
            mutate: (MemoAppModel m) => m.dictionaryUnifiedStyleValue = false,
            marker: 'window.__fushiDictUnifiedStyle = false',
          ),
          (
            name: 'popupAutoExpandDictionaries（autoExpandRows）',
            mutate: (MemoAppModel m) => m.popupAutoExpandDictionariesValue = 3,
            marker: 'window.autoExpandRows = 3',
          ),
          (
            name: 'popupDictionaryColumns（经 themeVarsJs）',
            mutate: (MemoAppModel m) => m.popupDictionaryColumnsValue = 3,
            marker: "'--dict-columns', '3'",
          ),
          (
            name: 'collapsedDictionaryNames（折叠名单）',
            mutate: (MemoAppModel m) => m.dictionariesValue = <Dictionary>[
              Dictionary(
                name: 'CollapsedDict',
                formatKey: 'yomichan',
                order: 0,
                collapsedLanguages: <String>[
                  JapaneseLanguage.instance.languageCode,
                ],
              ),
            ],
            marker: 'window.collapsedDictionaryNames = ["CollapsedDict"]',
          ),
          // BUG-2158 补修：与折叠名单成对的第三态。它是三档转移里唯一**不动**
          // collapsedLanguages 的那档，所以 memo 漏登记它时「继承 → 显式展开」
          // 会静默失效（点『展开』毫无反应）。
          (
            name: 'expandedDictionaryNames（显式展开名单）',
            mutate: (MemoAppModel m) => m.dictionariesValue = <Dictionary>[
              Dictionary(
                name: 'ExpandedDict',
                formatKey: 'yomichan',
                order: 0,
                expandedLanguages: <String>[
                  JapaneseLanguage.instance.languageCode,
                ],
              ),
            ],
            marker: 'window.expandedDictionaryNames = ["ExpandedDict"]',
          ),
          for (final String state in <String>['collapsed', 'expanded'])
            (
              name: '混合词典只改汉字部分的三态 $state',
              mutate: (MemoAppModel m) => m.dictionariesValue = <Dictionary>[
                Dictionary(
                  name: 'Mixed',
                  formatKey: 'yomichan',
                  order: 0,
                  metadata: <String, String>{
                    kDictHasKanjiKey: 'true',
                    kDictKanjiCollapseKey: state,
                  },
                ),
              ],
              marker: state == 'expanded'
                  ? 'window.kanjiExpandedDictionaryNames = ["Mixed"]'
                  : 'window.kanjiCollapsedDictionaryNames = ["Mixed"]',
            ),
          (
            name: 'globalDictCSS',
            mutate: (MemoAppModel m) => m.globalDictCSSValue = '.g{color:blue}',
            marker: '.g{color:blue}',
          ),
        ];

    for (final ({
          String name,
          void Function(MemoAppModel model) mutate,
          String marker,
        })
        c
        in scalarCases) {
      test('memo 键字段失效：${c.name}', () {
        final MemoAppModel appModel = MemoAppModel();
        final PopupStaticSettingsJs before = build(appModel);
        expect(
          identical(build(appModel), before),
          isTrue,
          reason: '前置：未改任何输入时 memo 必须命中（否则下面的失效断言假绿）',
        );
        expect(
          before.combined,
          isNot(contains(c.marker)),
          reason: '前置：翻转前不应已含新值标记',
        );

        c.mutate(appModel);
        final PopupStaticSettingsJs after = build(appModel);
        expect(
          after.revision,
          isNot(before.revision),
          reason:
              '${c.name} 是 memo 键的一部分，变了必须重建 + 换 revision；'
              '漏比这个字段 = 用户改了设置弹窗不生效',
        );
        expect(after.combined, contains(c.marker), reason: '重建后新值必须真的进了注入串');
      });
    }

    test('memo 键字段失效：wheelBindingsJson（词条滚轮绑定）', () {
      final MemoAppModel appModel = MemoAppModel();
      appModel.shortcutRegistry.loadDefaults(TargetPlatform.windows);
      final PopupStaticSettingsJs before = build(appModel);
      expect(identical(build(appModel), before), isTrue);

      appModel.shortcutRegistry.updateBinding(
        ShortcutAction.popupNextEntry,
        const ShortcutBindingSet(
          wheelBindings: <WheelBinding>[
            WheelBinding(
              WheelDirection.down,
              modifiers: <ModifierKey>{ModifierKey.ctrl, ModifierKey.shift},
            ),
          ],
        ),
      );
      final PopupStaticSettingsJs after = build(appModel);
      expect(
        after.revision,
        isNot(before.revision),
        reason:
            '改键后弹窗必须收到新绑定——漏比 wheelBindingsJson '
            '会让「改了快捷键不生效」',
      );
      expect(after.head, contains('"ctrl"'));
      expect(after.head, contains('"shift"'));
      expect(before.head, isNot(contains('"shift"')));
    });

    test('memo 键字段失效：popupKeyBindings（app 外制卡/发音键盘绑定）', () {
      final MemoAppModel appModel = MemoAppModel();
      appModel.shortcutRegistry.loadDefaults(TargetPlatform.windows);
      final PopupStaticSettingsJs before = build(
        appModel,
        options: const PopupSettingsOptions(globalLookup: true),
      );
      expect(
        identical(
          build(
            appModel,
            options: const PopupSettingsOptions(globalLookup: true),
          ),
          before,
        ),
        isTrue,
      );

      appModel.shortcutRegistry.updateBinding(
        ShortcutAction.popupMineEntry,
        const ShortcutBindingSet(
          keyboardBindings: <InputBinding>[
            InputBinding(
              key: LogicalKeyboardKey.keyM,
              modifiers: <ModifierKey>{ModifierKey.ctrl, ModifierKey.shift},
            ),
          ],
        ),
      );
      final PopupStaticSettingsJs after = build(
        appModel,
        options: const PopupSettingsOptions(globalLookup: true),
      );
      expect(after.revision, isNot(before.revision));
      expect(after.head, contains('"key":"m"'));
      expect(after.head, contains('"shift"'));
    });

    test('memo 键字段失效：lookupAudioVolume（查词发音音量）', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'fushi_volmemo',
      );
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final ReaderSettings settings = ReaderSettings(db);
      await settings.loadFromPrefsSnapshot(const <String, String>{});
      ReaderFushiSource.readerSettings = settings;
      addTearDown(() async {
        ReaderFushiSource.readerSettings = null;
        await db.close();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final MemoAppModel appModel = MemoAppModel()
        ..appDirectoryOverride = tempDir;
      final PopupStaticSettingsJs before = build(appModel);
      expect(identical(build(appModel), before), isTrue);
      expect(before.head, contains('window.lookupAudioVolume = 1.0000'));

      await settings.setLookupAudioVolume(40);
      final PopupStaticSettingsJs after = build(appModel);
      expect(
        after.revision,
        isNot(before.revision),
        reason:
            '音量是 memo 键的一部分，改了必须重建（否则弹窗里的发音'
            '一直用旧音量）',
      );
      expect(after.head, contains('window.lookupAudioVolume = 0.4000'));
    });

    test('memo 键字段失效：iOS「压低其他音频」切换单词音频路由', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'fushi_duckmemo',
      );
      addTearDown(() {
        learningAudioDuckingEnabledReader = () => false;
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final MemoAppModel appModel = MemoAppModel()
        ..appDirectoryOverride = tempDir;
      final PopupStaticSettingsJs before = build(appModel);
      expect(before.head, contains('__fushiWordAudioViaHost = false'));

      learningAudioDuckingEnabledReader = () => true;
      final PopupStaticSettingsJs after = build(appModel);
      expect(after.revision, isNot(before.revision));
      expect(after.head, contains('__fushiWordAudioViaHost = true'));
    });
  });

  /// 审查修复：memo 对词典样式用的是 `identical(cached.stylesJson, stylesJson)`——
  /// 它成立的前提是 [FushiDicts] 的 `_stylesCache` **永远整体重赋值、从不就地
  /// mutate**（一旦有人改成 `_stylesCache[name] = css` 之类的就地修改，map 身份
  /// 不变 → `dictionaryStylesJson()` 不重编码 → memo 恒命中 → 用户导入/删词典后
  /// 弹窗永远用旧样式，且全链静默）。这个前提之前零覆盖。
  group('stylesJson identity 前提（memo 正确性最脆的一环）', () {
    test('dictionaryStyles / dictionaryStylesJson 未变时返回同一实例', () {
      final Map<String, String> first = FushiDicts.dictionaryStyles;
      final Map<String, String> second = FushiDicts.dictionaryStyles;
      expect(
        identical(first, second),
        isTrue,
        reason:
            'dictionaryStyles 不得每次返回防御性副本——memo 靠 map 身份判'
            '变化，每次新实例会让 memo 永远不命中（性能修复失效）',
      );

      final String json1 = DictionaryPopupWebViewState.dictionaryStylesJson();
      final String json2 = DictionaryPopupWebViewState.dictionaryStylesJson();
      expect(
        identical(json1, json2),
        isTrue,
        reason:
            'map 身份未变时必须返回同一 String 实例——'
            'buildPopupStaticSettingsJs 用 identical() 比它',
      );
    });

    test('样式表只随引擎快照整体换新，宿主不就地改', () {
      // 样式表在引擎 isolate 里随装载生成，跟着 EngineSnapshot 过 isolate 边界到宿主：
      // 每次装载到手的都是一份新 Map（身份变 == 内容变）。宿主这边只许原样读。
      final String facade = File(
        '../packages/fushi_dictionary/lib/src/engine/fushidicts.dart',
      ).readAsStringSync();
      final String isolate = File(
        '../packages/fushi_dictionary/lib/src/engine/engine_isolate.dart',
      ).readAsStringSync();
      expect(
        facade,
        contains(
          'static Map<String, String> get dictionaryStyles => snapshot.styles;',
        ),
        reason: '不得每次返回防御性副本，也不得在宿主另存一份',
      );
      expect(isolate, contains('final Map<String, String> styles;'));

      // 所有就地修改形态（下标写 / add* / remove* / clear / update* / putIfAbsent）一律禁止。
      final RegExp mutation = RegExp(
        r'\b(?:[sS]napshot\s*\.\s*styles|dictionaryStyles)\s*'
        r'(?:\[[^\]]*\]\s*=[^=]|\.\s*(?:add|addAll|'
        r'addEntries|remove|removeWhere|clear|update|updateAll|putIfAbsent)\()',
      );
      for (final String src in <String>[facade, isolate]) {
        expect(
          mutation.hasMatch(src),
          isFalse,
          reason:
              '就地修改不换 map 身份 → dictionaryStylesJson() 不重编码 → '
              'popup 静态段 memo 恒命中 → 导入/删除词典后弹窗永远用旧样式',
        );
      }
    });

    test('注入侧的 identical 判据与编码缓存键没被改成内容比较', () {
      final String injection = File(
        'lib/src/pages/implementations/popup_settings_injection.dart',
      ).readAsStringSync();
      expect(
        injection,
        contains('identical(cached.stylesJson, stylesJson)'),
        reason:
            '词典样式 JSON 可能是 MB 级，memo 命中判据必须是身份比较；'
            '改成 == 内容比较就把本次性能修复抵消了',
      );

      final String webview = File(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      ).readAsStringSync();
      final int jsonAt = webview.indexOf(
        'static String dictionaryStylesJson()',
      );
      expect(jsonAt, greaterThanOrEqualTo(0));
      final String body = webview.substring(
        jsonAt,
        webview.indexOf('\n  }', jsonAt),
      );
      expect(
        body,
        contains('identical(styles, _cachedStylesRef)'),
        reason:
            'JSON 编码缓存的失效键就是 styles map 的身份（与 '
            '_rebuildStylesCache 整体重赋值同语义）',
      );
    });
  });

  group('换字体：dictionary font JS memo（(name,path,mtime,size) 指纹键）', () {
    late Directory tempDir;
    late FushiDatabase db;
    late MemoAppModel appModel;
    late File fontFile;
    final List<int> regular = buildTestSfnt();
    final List<int> updated = buildTestSfnt(weight: 700);
    final List<int> uiRegular = buildTestSfnt(family: 'UiMemoFont');

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fushi_fontmemo');
      final Directory fontsDir = await Directory(
        '${tempDir.path}/custom_fonts',
      ).create();
      fontFile = File('${fontsDir.path}/MemoFont.ttf');
      await fontFile.writeAsBytes(regular);

      db = FushiDatabase.forTesting(NativeDatabase.memory());
      final ReaderSettings settings = ReaderSettings(db);
      await settings.loadFromPrefsSnapshot(<String, String>{
        'src:reader_fushi:dict_fonts': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'MemoFont',
            'path': fontFile.path,
            'enabled': true,
          },
        ]),
      });
      ReaderFushiSource.readerSettings = settings;

      appModel = MemoAppModel()..appDirectoryOverride = tempDir;
    });

    tearDown(() async {
      ReaderFushiSource.readerSettings = null;
      await db.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('unchanged font state returns the identical JS instance', () {
      final String first = dictionaryFontStyleJs(appModel);
      expect(first, contains(base64Encode(regular)), reason: '前置：字体已内联进注入串');
      final String second = dictionaryFontStyleJs(appModel);
      expect(
        identical(first, second),
        isTrue,
        reason:
            '同 (name,path,mtime,size) 必须命中 memo 返回同一实例——'
            '这正是被丢弃 4~5 遍的那个 MB 级串',
      );
      // 静态设置产物同样命中（字体键是其 memo 键的一部分）。
      final PopupStaticSettingsJs s1 = build(appModel);
      final PopupStaticSettingsJs s2 = build(appModel);
      expect(identical(s1, s2), isTrue);
    });

    test('overwriting the font file (mtime bump) rebuilds font JS and the '
        'static payload', () async {
      final String before = dictionaryFontStyleJs(appModel);
      final PopupStaticSettingsJs staticBefore = build(appModel);
      expect(before, contains(base64Encode(regular)));

      await fontFile.writeAsBytes(updated);
      await fontFile.setLastModified(
        DateTime.now().add(const Duration(seconds: 2)),
      );

      final String after = dictionaryFontStyleJs(appModel);
      expect(
        after,
        contains(base64Encode(updated)),
        reason: '文件原地覆盖（mtime/size 变）必须失效 memo 并注入新内容',
      );
      expect(after, isNot(contains(base64Encode(regular))));
      final PopupStaticSettingsJs staticAfter = build(appModel);
      expect(
        staticAfter.revision,
        isNot(staticBefore.revision),
        reason: '字体键失效必须传导到静态设置产物（换 revision → in-app 重发）',
      );
      expect(staticAfter.head, contains(base64Encode(updated)));
    });

    // BUG-6036：界面文案节点（data-fushi-ui）走软件界面字体。纯函数测试钉不住「注入侧真的
    // 接上了」——这里走 dictionaryFontStyleJs 本体：appUi 字体的 @font-face、界面规则、
    // 关合成加粗都要进同一个 <style>，且换界面字体要失效 memo。
    test('软件界面字体（appUi）进注入串：@font-face + [data-fushi-ui] 规则，'
        '换界面字体重建 memo', () async {
      final String before = dictionaryFontStyleJs(appModel);
      expect(before, contains('[data-fushi-ui]'));
      expect(before, isNot(contains('UiMemoFont')));

      final File uiFont = File('${fontFile.parent.path}/UiMemoFont.ttf');
      await uiFont.writeAsBytes(uiRegular);
      await ReaderFushiSource.readerSettings!.addFontForTarget(
        FontTarget.appUi,
        name: 'UiMemoFont',
        path: uiFont.path,
      );

      final String after = dictionaryFontStyleJs(appModel);
      expect(
        identical(before, after),
        isFalse,
        reason: '界面字体变了必须换 memo 键重建，否则弹窗里界面串仍是旧字体',
      );
      expect(
        after,
        contains(base64Encode(uiRegular)),
        reason: '界面字体文件的 @font-face 要内联进来',
      );
      final String styleCss =
          jsonDecode(
                RegExp(
                  r'el\.textContent = ("(?:[^"\\]|\\.)*");',
                ).firstMatch(after)!.group(1)!,
              )
              as String;
      final String uiRule = styleCss
          .split('\n')
          .firstWhere((String l) => l.startsWith('[data-fushi-ui]'));
      expect(
        uiRule,
        contains(FontFileHealth.of(uiFont.path).familyNameFor('UiMemoFont')),
        reason: '界面规则链首是用户的界面字体',
      );
      expect(
        uiRule,
        isNot(
          contains(FontFileHealth.of(fontFile.path).familyNameFor('MemoFont')),
        ),
        reason: '界面规则不带词典字体',
      );
      expect(
        uiRule,
        contains('font-synthesis-weight: none'),
        reason: '导入的界面字体只有常规字面时，粗体界面串不能合成加粗',
      );
      expect(
        styleCss.indexOf('[data-fushi-ui]'),
        greaterThan(styleCss.lastIndexOf(':lang(')),
        reason: '界面规则必须排在 :lang() 之后才赢',
      );
    });
  });

  // BUG-5944：popup.js 只在 window.audioSources 非空时渲染 ♪、触发自动朗读。以前只注入
  // 已启用音频源——源全关、只选了 TTS 兜底声音时 ♪ 整颗消失，兜底永远够不着。
  group('window.audioSources 含 TTS 兜底声音（BUG-5944）', () {
    test('没有启用的音频源、也没选兜底声音 → 空列表（不渲染 ♪）', () {
      final MemoAppModel appModel = MemoAppModel();
      expect(build(appModel).combined, contains('window.audioSources = []'));
    });

    test('没有启用的音频源但选了兜底声音 → 带兜底项（渲染 ♪），memo 随之失效', () async {
      final MemoAppModel appModel = MemoAppModel();
      final PopupStaticSettingsJs before = build(appModel);
      expect(before.combined, contains('window.audioSources = []'));
      await setMiningTtsFallbackVoice(
        appModel.prefsRepo,
        const MiningTtsFallbackVoice.preset('edge-zh'),
      );
      expect(
        build(appModel).combined,
        contains('window.audioSources = ["$kLookupTtsFallbackAudioEntry"]'),
      );
    });

    test('兜底项排在已启用音频源之后（与解析顺序一致）', () async {
      final MemoAppModel appModel = MemoAppModel()
        ..enabledAudioSourcesValue = const <String>['jpod101'];
      await setMiningTtsFallbackVoice(
        appModel.prefsRepo,
        const MiningTtsFallbackVoice.system(),
      );
      expect(
        build(appModel).combined,
        contains(
          'window.audioSources = ["jpod101","$kLookupTtsFallbackAudioEntry"]',
        ),
      );
    });

    test('英语查词没碰过兜底设置 → 出厂带系统语音兜底项；切回日语即撤掉', () {
      final MemoAppModel appModel = MemoAppModel()
        ..currentLookupLanguage = 'en';
      expect(
        build(appModel).combined,
        contains('window.audioSources = ["$kLookupTtsFallbackAudioEntry"]'),
      );
      appModel.currentLookupLanguage = 'ja';
      expect(build(appModel).combined, contains('window.audioSources = []'));
    });

    test('选了「不使用」→ 不带兜底项', () async {
      final MemoAppModel appModel = MemoAppModel();
      await setMiningTtsFallbackVoice(
        appModel.prefsRepo,
        const MiningTtsFallbackVoice.none(),
      );
      expect(build(appModel).combined, contains('window.audioSources = []'));
    });
  });
}

/// 覆盖注入路径读到的全部 getter 的裸 [AppModel] 替身（prefsRepo 未初始化，
/// 真 getter 会抛 Null check），可变字段供失效用例翻转。
class MemoAppModel extends AppModel {
  MemoAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _MemoAppModelTheme
        ? theme
        : (_MemoAppModelTheme(theme, this)..onPreferencesLoaded()),
  );

  // 可变字段供「逐字段失效」用例一次只翻一个输入。
  double appUiScaleValue = 1.0;
  double popupUiScaleFactorValue = 1.0;
  double dictionaryFontSizeValue = 16;
  double popupWheelSpeedValue = 1.0;
  int popupDictionaryColumnsValue = 1;
  int popupAutoExpandDictionariesValue = 0;
  bool deduplicatePitchAccentsValue = false;
  bool harmonicFrequencyValue = false;
  bool showExpressionTagsValue = false;
  bool popupNavButtonsValue = true;
  bool collapseDictionariesValue = false;
  // BUG-2284：这两个是 buildPopupStaticSettingsJs 新读的 prefsRepo-backed getter。
  // 本 fake 从不跑 initialise()，prefsRepo 为 null，不覆写就是 build 时 null check 抛。
  bool popupInstantScrollValue = false;
  double popupInstantScrollWheelStepValue = 0.5;
  double popupInstantScrollTouchStepValue = 0.25;
  bool compactGlossariesValue = false;
  bool dictionaryUnifiedStyleValue = true;
  List<Dictionary> dictionariesValue = <Dictionary>[];
  Map<String, String> customDictCSSValue = <String, String>{};
  String globalDictCSSValue = '';
  List<String> enabledAudioSourcesValue = const <String>[];
  Directory? appDirectoryOverride;

  @override
  PopupDictionaryEntry createPopupDictionaryEntry() =>
      FixedPopupDictionaryEntry(
        this,
        columns: () => popupDictionaryColumnsValue,
      );
  // 折叠 / 展开名单读的是 lookupViewDictionaries（作品会话视图或激活配置）；
  // 62a2ac1320 起它在词典仓库未就绪时回空表，而这个替身不起 dictRepo，
  // 所以直接给出替身的词典表（无作品会话 = 激活配置口径）。
  @override
  List<Dictionary> get lookupViewDictionaries => dictionariesValue;
  @override
  List<String> get enabledAudioSources => enabledAudioSourcesValue;
  @override
  Directory get appDirectory => appDirectoryOverride ?? super.appDirectory;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _MemoAppModelPrefs
            ? prefsRepo
            : _MemoAppModelPrefs(prefsRepo, this),
      );

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _MemoAppModelDict _unwiredDict = _MemoAppModelDict(
    unwiredTestDatabase(),
    this,
  );

  @override
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) => super.wireDatabaseForTesting(
    db,
    dictionaryRepository:
        dictionaryRepository ??
        _MemoAppModelDict(
          db,
          this,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );
}

/// [MemoAppModel] 覆写的 [ThemeNotifier] 成员。
class _MemoAppModelTheme extends ThemeNotifier {
  _MemoAppModelTheme(super.base, this._app) : super.sharing();

  final MemoAppModel _app;

  @override
  double get appUiScale => _app.appUiScaleValue;
}

/// [MemoAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _MemoAppModelPrefs extends PreferencesRepository {
  _MemoAppModelPrefs(super.base, this._app) : super.sharing();

  final MemoAppModel _app;

  @override
  double get dictionaryFontSize => _app.dictionaryFontSizeValue;

  @override
  double get popupWheelSpeed => _app.popupWheelSpeedValue;

  @override
  int get popupAutoExpandDictionaries => _app.popupAutoExpandDictionariesValue;

  @override
  bool get deduplicatePitchAccents => _app.deduplicatePitchAccentsValue;

  @override
  bool get harmonicFrequency => _app.harmonicFrequencyValue;

  @override
  bool get showExpressionTags => _app.showExpressionTagsValue;

  @override
  bool get popupNavButtons => _app.popupNavButtonsValue;

  @override
  bool get collapseDictionaries => _app.collapseDictionariesValue;

  @override
  bool get popupInstantScroll => _app.popupInstantScrollValue;

  @override
  double get popupInstantScrollWheelStep =>
      _app.popupInstantScrollWheelStepValue;

  @override
  double get popupInstantScrollTouchStep =>
      _app.popupInstantScrollTouchStepValue;

  @override
  bool get compactGlossaries => _app.compactGlossariesValue;

  @override
  bool get dictionaryUnifiedStyle => _app.dictionaryUnifiedStyleValue;

  @override
  Map<String, String> get customDictCSS => _app.customDictCSSValue;

  @override
  String get globalDictCSS => _app.globalDictCSSValue;

  @override
  double get popupUiScale => _app.popupUiScaleFactorValue;
}

/// [MemoAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _MemoAppModelDict extends DictionaryRepository {
  _MemoAppModelDict(
    super.db,
    this._app, {
    super.onHistoryLoaded,
    super.isLowMemory,
  });

  final MemoAppModel _app;

  @override
  List<Dictionary> get dictionaries => _app.dictionariesValue;

  // 真仓库从装载缓存推导改名投影；替身的词典表是覆写的，投影跟着它推（没装载不读缓存）。
  @override
  Map<String, String> get displayNameOverrides =>
      dictionaryDisplayNameOverridesOf(dictionaries);
}

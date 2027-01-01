import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import '../sync/sync_settings_schema_source_corpus.dart';

/// 读源码并把**注释**掩成等长空白，字符串字面量原样保留。
///
/// 【B 类要求型锚点整改，2026-08-01】本文件原来所有断言都跑在原始源码上，
/// `expect(source, contains('X'))` 只要 X 出现在任意一条注释里就绿。整改时这条
/// 掩码当场抓出一个**活的假绿**：`settings_home_page.dart` 要求包含
/// `'master-detail'`，而全文件里这个词只出现在
/// `false, // master-detail keeps selection in-pane.` 这条散文注释里——
/// 那条断言从来没有守住任何东西。已换成真实结构锚点 `SettingsDetailPage(`。
///
/// 这里用 [maskComments] 而不是 [maskCommentsAndStrings]：本文件有大量
/// `id: 'lookup.popup_instant_scroll'` 这类**要读字符串内容**的锚点。
String readNormalizedSource(String path) {
  return maskComments(File(path).readAsStringSync().replaceAll('\r\n', '\n'));
}

/// TODO-586：settings_schema.dart 已按领域拆成多个 destination 文件 + 1 个共享
/// fields 文件（这里列的是下面契约断言点名到的那些领域）。把主文件与全部领域文件源拼成一份，让原本针对“单文件 schema”的
/// 整体契约断言（destination id 齐全、无旧 id、无旧弹窗页类名等）继续成立。
const List<String> kSettingsSchemaDomainFiles = <String>[
  'lib/src/settings/settings_schema.dart',
  'lib/src/settings/settings_schema_general.dart',
  'lib/src/settings/settings_schema_appearance.dart',
  'lib/src/settings/settings_schema_navigation.dart',
  'lib/src/settings/settings_schema_profiles.dart',
  'lib/src/settings/settings_schema_reading.dart',
  'lib/src/settings/settings_schema_lookup.dart',
  'lib/src/settings/settings_schema_card_creation.dart',
  'lib/src/settings/settings_schema_video.dart',
  'lib/src/settings/settings_schema_listening.dart',
  'lib/src/settings/settings_schema_web_browser.dart',
  'lib/src/settings/settings_schema_ai.dart',
  'lib/src/settings/settings_schema_ai_video_download.dart',
  'lib/src/settings/settings_schema_system.dart',
  'lib/src/settings/settings_schema_fields.dart',
];

String readSettingsSchemaCombined() {
  return kSettingsSchemaDomainFiles.map(readNormalizedSource).join('\n');
}

void main() {
  const Map<String, List<String>> requiredFiles = <String, List<String>>{
    'lib/src/settings/settings_context.dart': <String>[
      'class SettingsContext',
      'AppModel appModel',
      'WidgetRef ref',
    ],
    'lib/src/settings/settings_destination_id.dart': <String>[
      'enum SettingsDestinationId',
    ],
    'lib/src/settings/settings_destination.dart': <String>[
      'sealed class SettingsItem',
      'class SettingsSwitchItem',
      'class SettingsSegmentedItem',
      'class SettingsSliderItem',
      'class SettingsStepperItem',
      'class SettingsCustomItem',
    ],
    // TODO-586：settings_schema.dart 按领域拆成 8 个 destination 文件 + 1 个共享
    // fields 文件（照搬 sync_settings_schema 独立 library 范式）。主文件只保留组装
    // buildSettingsSchema（调用各 buildXxxDestination + buildSyncBackupDestination）
    // 和 3 个 reader 投影 helper；各 destination id 字面量随函数体搬到对应领域文件。
    'lib/src/settings/settings_schema.dart': <String>[
      'List<SettingsDestination> buildSettingsSchema',
      'SettingsDestination buildReaderQuickSettingsDestination',
      'buildAppearanceDestination()',
      'buildProfilesDestination()',
      'buildReadingDestination()',
      'buildLookupDestination()',
      'buildCardCreationDestination()',
      'buildVideoDestination()',
      'buildSyncBackupDestination()',
      'buildSystemDestination()',
    ],
    'lib/src/settings/settings_schema_appearance.dart': <String>[
      'SettingsDestination buildAppearanceDestination()',
      'SettingsDestinationId.appearance',
    ],
    'lib/src/settings/settings_schema_profiles.dart': <String>[
      'SettingsDestination buildProfilesDestination()',
      'SettingsDestinationId.profiles',
    ],
    'lib/src/settings/settings_schema_reading.dart': <String>[
      'SettingsDestination buildReadingDestination()',
      'SettingsDestinationId.reading',
    ],
    'lib/src/settings/settings_schema_lookup.dart': <String>[
      'SettingsDestination buildLookupDestination()',
      'SettingsDestinationId.lookup',
    ],
    'lib/src/settings/settings_schema_card_creation.dart': <String>[
      'SettingsDestination buildCardCreationDestination()',
      'SettingsDestinationId.cardCreation',
    ],
    'lib/src/settings/settings_schema_video.dart': <String>[
      'SettingsDestination buildVideoDestination()',
      'SettingsDestinationId.video',
    ],
    'lib/src/settings/settings_schema_listening.dart': <String>[
      'SettingsDestination buildListeningDestination()',
      'SettingsDestinationId.listening',
      "id: 'listening.audiobook_background_play'",
    ],
    'lib/src/settings/settings_schema_system.dart': <String>[
      'SettingsDestination buildSystemDestination()',
      'SettingsDestinationId.system',
    ],
    'lib/src/settings/settings_schema_fields.dart': <String>[
      'class SettingsSecretField',
      'class SettingsNumberField',
    ],
    'lib/src/sync/sync_settings_schema.dart': <String>[
      'SettingsDestination buildSyncBackupDestination',
      'SettingsDestinationId.syncBackup',
      'sync.sync_now',
      // 手动同步的实现搬去了 lib/src/sync/manual_sync_ui.dart（媒体页下拉同步共用
      // 同一入口），设置页这一行现在接的是那个共享入口。
      'runManualSyncWithFeedback',
    ],
    // schema 行的自适应组件收口在共享 settings_schema_widgets（见下条），两个渲染器
    // 只保留各自平台外壳并复用共享 SettingsSchemaSection。
    'lib/src/settings/material_settings_renderer.dart': <String>[
      'class MaterialSettingsRenderer',
      'SettingsSchemaSection',
      'FushiPageScaffold',
    ],
    'lib/src/settings/settings_schema_widgets.dart': <String>[
      'class SettingsSchemaSection',
      'class SettingsSchemaItem',
      'SettingsSectionContainer',
      'AdaptiveSettingsSwitchRow',
      'AdaptiveSettingsSegmentedRow',
      'AdaptiveSettingsSliderRow',
    ],
    'lib/src/settings/settings_section_container.dart': <String>[
      'class SettingsSectionContainer',
      'AdaptiveSettingsSection',
      'SettingsSectionTitlePlacement.adaptive',
    ],
    'lib/src/settings/settings_home_page.dart': <String>[
      'class SettingsHomePage',
      // 旧锚点是散文词 'master-detail'，它在本文件里**只出现在一条注释**里
      // （`false, // master-detail keeps selection in-pane.`）——掩掉注释后当场
      // 露馅。主从布局的真实结构证据是它会把 destination 推进详情页。
      'renderer.buildDetailContent(',
    ],
    'lib/src/settings/settings_detail_page.dart': <String>[
      'class SettingsDetailPage',
      'SettingsDestination destination',
    ],
  };

  test('settings redesign files define schema-first platform renderers', () {
    for (final MapEntry<String, List<String>> entry in requiredFiles.entries) {
      final File file = File(entry.key);
      expect(file.existsSync(), isTrue, reason: '${entry.key} must exist');

      // TODO-585: sync_settings_schema 拆成主库 + 5 个 part；该键读合并语料，
      // 让 runManualFullSync 等搬进 part 的标记仍被命中。
      final String source = entry.key.endsWith('sync_settings_schema.dart')
          ? maskComments(readSyncSettingsSchemaSource())
          : readNormalizedSource(entry.key);
      for (final String token in entry.value) {
        expect(
          source,
          contains(token),
          reason: '${entry.key} must contain $token（注释里的同名文本不算数）',
        );
      }
    }
  });

  test('settings home no longer uses the old linear adaptive page', () {
    final String source = readNormalizedSource(
      'lib/src/pages/implementations/fushi_settings_page.dart',
    );

    expect(source, contains('SettingsHomePage'));
    expect(source, contains('buildReaderQuickSettingsDestination'));
    expect(source, isNot(contains('class _ReaderBehaviorSettingsPage')));
    expect(source, isNot(contains('class _AudiobookSettingsPage')));
    expect(source, isNot(contains('class _UpdateSettingsPage')));
    expect(source, isNot(contains('_buildReaderOnlySwitches')));
  });

  test('reader settings dialog uses shared MD3 dialog chrome', () {
    final String source = readNormalizedSource(
      'lib/src/pages/implementations/fushi_settings_page.dart',
    );

    expect(containsIdentifierCall(source, 'FushiDialogFrame'), isTrue);
    expect(containsIdentifierCall(source, 'FushiModalSheetFrame'), isTrue);
    // 旧锚点把局部变量名 `context` 写进了契约（`FushiDesignTokens.of(context)`）。
    expect(containsIdentifierCall(source, 'FushiDesignTokens'), isTrue);
    expect(containsIdentifierCall(source, 'adaptiveAlertDialog'), isFalse);
  });

  test('settings shared actions use MD3 dialog chrome', () {
    final String actionsSource = readNormalizedSource(
      'lib/src/settings/settings_actions.dart',
    );
    // TODO-586：schema 拆成多领域文件，adaptiveAlertDialog 禁令要扫全部领域文件。
    final String schemaSource = readSettingsSchemaCombined();
    final String syncSource = maskComments(readSyncSettingsSchemaSource());
    final String combined = '$actionsSource\n$schemaSource\n$syncSource';

    expect(containsIdentifierCall(actionsSource, 'FushiDialogFrame'), isTrue);
    expect(
      containsIdentifierCall(actionsSource, 'FushiModalSheetFrame'),
      isTrue,
    );

    for (final String source in <String>[
      actionsSource,
      schemaSource,
      syncSource,
    ]) {
      expect(containsIdentifierCall(source, 'adaptiveAlertDialog'), isFalse);
    }
    expect(
      containsIdentifierCall(combined, 'showSettingsConfirmationDialog'),
      isTrue,
    );
  });

  test('settings renderers use shared MD3 spacing tokens', () {
    final String materialSource = readNormalizedSource(
      'lib/src/settings/material_settings_renderer.dart',
    );

    expect(containsIdentifierCall(materialSource, 'FushiDesignTokens'), isTrue);

    // 旧写法是 9 条 `isNot(contains('const EdgeInsets.fromLTRB(16, 8, 16, 16)'))`
    // 这样的**逐条拼写**禁令：只堵住被枚举到的那几种，16 改 20、换个构造器、
    // 换行重排全都静默放行。改成结构判据——渲染器里任何 EdgeInsets / SizedBox
    // 构造都不得带非零裸数字实参。
    expectTokenDerivedSpacing(materialSource, 'Material 设置渲染器');
  });

  test('legacy adaptive alert factory is removed', () {
    final String source = readNormalizedSource(
      'lib/src/utils/adaptive/adaptive_widgets.dart',
    );

    expect(containsIdentifierCall(source, 'adaptiveAlertDialog'), isFalse);
    expect(containsIdentifierCall(source, 'CupertinoAlertDialog'), isFalse);
    // 裸子串 'AlertDialog(' 有两个毛病：① 它同时被上面两个更长的名字包含，把两条
    // 断言变成冗余；② 它匹配不到 `AlertDialog.adaptive(`（本仓真实在用的写法，
    // 见 media_sources_view.dart），旧工厂以命名构造器形式
    // 复活就完全绕过。带标识符边界 + 吃命名构造器的匹配同时解决两点。
    expect(
      containsIdentifierCall(source, 'AlertDialog'),
      isFalse,
      reason: 'adaptive_widgets 不得再自造 AlertDialog（含 AlertDialog.adaptive）',
    );
  });

  test('legacy standalone display settings page is removed', () {
    // TODO-317: the residual DisplaySettingsPage (an AdaptiveSettingsScaffold
    // sub-page with zero live `lib/` references — its appearance row already
    // pointed elsewhere) was deleted. Reader display settings now live solely in
    // the schema `reading` destination rendered through the unified detail shell.
    expect(
      File(
        'lib/src/pages/implementations/display_settings_page.dart',
      ).existsSync(),
      isFalse,
      reason: 'DisplaySettingsPage should be deleted, not resurrected',
    );
    expect(
      readNormalizedSource('lib/pages.dart'),
      isNot(contains('display_settings_page.dart')),
      reason: 'pages barrel must not export the deleted display settings page',
    );
  });

  test('settings schema uses task-oriented destinations', () {
    final String destinationSource = readNormalizedSource(
      'lib/src/settings/settings_destination.dart',
    );
    final String schemaSource = readSettingsSchemaCombined();
    final String syncSource = maskComments(readSyncSettingsSchemaSource());
    final String destinationIdSource = readNormalizedSource(
      'lib/src/settings/settings_destination_id.dart',
    );
    final String combined =
        '$destinationSource\n$destinationIdSource\n$schemaSource\n$syncSource';

    for (final String token in <String>[
      'SettingsDestinationId.general',
      'SettingsDestinationId.appearance',
      'SettingsDestinationId.navigation',
      'SettingsDestinationId.profiles',
      'SettingsDestinationId.reading',
      // 听书重新是独立一级分类（有声书播放、转录与悬浮字幕自成一页）。
      'SettingsDestinationId.listening',
      'SettingsDestinationId.webBrowser',
      'SettingsDestinationId.ai',
      'SettingsDestinationId.lookup',
      'SettingsDestinationId.cardCreation',
      'SettingsDestinationId.syncBackup',
      'SettingsDestinationId.system',
    ]) {
      expect(combined, contains(token), reason: 'missing $token');
    }

    expect(
      combined,
      isNot(contains('SettingsDestinationId.dictionaryAndCards')),
    );
    // 听书分类用的是 listening，旧的 audiobook id 不能复活成第二个入口。
    expect(combined, isNot(contains('SettingsDestinationId.audiobook')));
    expect(schemaSource, isNot(contains('DictionarySettingsDialogPage')));
  });

  test('custom fonts are grouped with app appearance typography', () {
    // TODO-586：appearance/reading destination 各自独立成领域文件，整份文件即对应
    // 域的源（不再靠同文件相对位置切片）。
    final String appearanceSource = readNormalizedSource(
      'lib/src/settings/settings_schema_appearance.dart',
    );
    final String readingSource = readNormalizedSource(
      'lib/src/settings/settings_schema_reading.dart',
    );

    expect(
      appearanceSource,
      contains('SettingsDestination buildAppearanceDestination()'),
    );
    expect(
      readingSource,
      contains('SettingsDestination buildReadingDestination()'),
    );

    expect(appearanceSource, contains('CustomFontsPage'));
    expect(appearanceSource, contains("id: 'appearance.font_catalog'"));
    expect(appearanceSource, contains('t.custom_fonts_catalog_title'));
    expect(appearanceSource, isNot(contains("id: 'appearance.fonts_app_ui'")));
    expect(appearanceSource, isNot(contains("id: 'appearance.fonts_body'")));
    expect(
      appearanceSource,
      isNot(contains("id: 'appearance.fonts_dictionary'")),
    );
    // 阅读页只许以「正文」作用域跳进同一个字体库（#2024 正文字体切换），不许
    // 另起字体目录 / 用途列表。
    expect(
      readingSource.replaceAll('CustomFontsPage(target: FontTarget.body)', ''),
      isNot(contains('CustomFontsPage')),
    );
    expect(readingSource, isNot(contains('font_catalog')));
  });

  test('reader quick settings project from schema reader placements', () {
    // TODO-586：reader 投影 helper（collectReaderItems / sectionFor）留主文件；
    // 查词项的 ReaderPlacement 分组字面量随 _lookupDestination 搬到 lookup 领域文件。
    final String schemaSource = readNormalizedSource(
      'lib/src/settings/settings_schema.dart',
    );
    final String lookupSource = readNormalizedSource(
      'lib/src/settings/settings_schema_lookup.dart',
    );
    final String destinationSource = readNormalizedSource(
      'lib/src/settings/settings_destination.dart',
    );
    final String sheetSource = readNormalizedSource(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    );
    expect(
      schemaSource,
      contains('Map<ReaderGroup, List<SettingsItem>> collectReaderItems'),
    );
    expect(schemaSource, contains('item.reader'));
    expect(
      schemaSource,
      isNot(contains("item.id == 'lookup.auto_read_on_lookup' ||")),
    );

    expect(destinationSource, contains('lookup'));
    expect(schemaSource, contains('sectionFor(ReaderGroup.lookup'));
    expect(sheetSource, contains("page: 'lookup'"));
    expect(sheetSource, contains('ReaderSettingsTab.lookup'));

    // 旧写法是 `substring(anchor, anchor + 520)` / `+ 360` 三个定长字符窗口：
    // 被守的那一项多写两行属性，`group:` 就漂出窗口、断言凭空变假；项变短又会把
    // **下一项**的属性读进来，断言指向错误对象。改成按括号配对取该 item 的
    // 构造器调用体，窗口由结构决定。
    for (final String itemId in <String>[
      "id: 'lookup.auto_read_on_lookup'",
      "id: 'lookup.pause_on_lookup'",
      // TODO-436：「滑动关闭弹窗」是查词弹窗手势行为，归查词分组。
      "id: 'reading_controls.enable_swipe_to_close'",
      // TODO-625：「滑动关闭灵敏度」与上面的开关配套，同属查词弹窗手势行为。
      "id: 'reading_controls.dismiss_swipe_sensitivity'",
    ]) {
      final String itemBody = enclosingCallOf(lookupSource, itemId).text;
      expect(
        itemBody,
        contains('group: ReaderGroup.lookup'),
        reason: '$itemId 必须归查词分组',
      );
      expect(
        itemBody,
        isNot(contains('group: ReaderGroup.behavior')),
        reason: '$itemId 不得滞留在阅读控制分组',
      );
    }
  });

  test('popup instant scroll is a global lookup display setting', () {
    final String lookupSource = readNormalizedSource(
      'lib/src/settings/settings_schema_lookup.dart',
    );
    // 弹窗相关设置住「查词弹窗」子页，popup_instant_scroll 归其中的「滚动」组；
    // 其后「关闭」组里还有带 ReaderPlacement 的滑动关闭手势对（TODO-436/625，本就
    // 该出现在书内快捷面板），所以既要断言它落在滚动组段内，也要断言它自身不是
    // reader-only。旧写法用一个跨两个标记的字符窗口同时表达这两件事，item 一长
    // 就会把邻项读进来；现在拆成「顺序」+「item 自身」两条独立判据。
    final int displayStart = lookupSource.indexOf(
      'title: t.settings_lookup_section_popup_scroll',
    );
    final int instantScrollStart = lookupSource.indexOf(
      "id: 'lookup.popup_instant_scroll'",
    );
    final int swipeStart = lookupSource.indexOf(
      "id: 'reading_controls.enable_swipe_to_close'",
    );
    expect(displayStart, isNonNegative);
    expect(
      instantScrollStart,
      greaterThan(displayStart),
      reason: 'popup_instant_scroll 必须落在弹窗子页的「滚动」分组段内',
    );
    expect(swipeStart, greaterThan(instantScrollStart));

    final String itemBody = enclosingCall(
      lookupSource,
      instantScrollStart,
    ).text;
    expect(itemBody, contains('t.popup_instant_scroll'));
    expect(itemBody, contains('popupInstantScroll'));
    // 它是跨阅读器 / 视频 / 词典页共享的弹窗行为，所以真值只有全局这一份（上面的
    // 顺序断言钉住它留在弹窗子页的「滚动」组）；ReaderPlacement 只是把同一份真值**投影**
    // 进书内快捷面板（与同组的滑动关闭对同法）——墨水屏用户是在书里查词时才发现
    // 步长不合手，不该为此退出阅读器去翻全局设置。步长滑杆随开关一起投影。
    expect(
      containsIdentifierCall(itemBody, 'ReaderPlacement'),
      isTrue,
      reason:
          'The global lookup item must also project into the reader quick '
          'panel (ReaderGroup.lookup); the placement does not make it '
          'reader-only.',
    );
    expect(itemBody, contains('ReaderGroup.lookup'));
  });

  test('reader quick settings reuse the shared theme selector', () {
    final String sheetSource = readNormalizedSource(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    );
    final String actionsSource = readNormalizedSource(
      'lib/src/settings/settings_actions.dart',
    );

    expect(actionsSource, contains('Widget buildThemeSelector'));
    // 旧锚点把**实参写法** `_themeSettingsContext()` 也写进了契约；契约只是
    // 「快捷面板复用共享主题选择器」。
    // 面板经「主题色」折叠行用它。
    expect(containsIdentifierCall(sheetSource, 'ReaderThemeColorRow'), isTrue);
    expect(
      containsIdentifierCall(
        readNormalizedSource('lib/src/reader/reader_theme_color_row.dart'),
        'buildThemeSelector',
      ),
      isTrue,
    );
    expect(sheetSource, isNot(contains('TtuReaderSettings.availableThemes')));
    expect(
      containsIdentifierCall(sheetSource, 'buildReaderThemeChip'),
      isFalse,
    );
  });

  test('sync backup settings use standard schema rows for options', () {
    final String source = maskComments(readSyncSettingsSchemaSource());

    // 旧锚点是 `"SettingsCustomItem(\n            id: 'sync.mode'"`——把 12 个
    // 空格的缩进和一个换行写进了契约，`dart format` 重排或多包一层就红，而守的
    // 根本不是格式。契约是「这个 id 属于哪种 schema 行类型」。
    expect(
      enclosingCallOf(source, "id: 'sync.mode'").name,
      'SettingsCustomItem',
    );
    expect(
      enclosingCallOf(source, "id: 'sync.statistics'").name,
      'SettingsSwitchItem',
    );
    // 词典与本地音频源数据库不再是开关：一类一行的显式动作行
    // （`SettingsCustomItem` + `_AssetTransferMenuRow`），方向在行尾菜单里选。
    expect(
      enclosingCallOf(source, "id: 'sync.dictionary_transfer'").name,
      'SettingsCustomItem',
    );
    expect(
      enclosingCallOf(source, "id: 'sync.local_audio_transfer'").name,
      'SettingsCustomItem',
    );
    expect(source, isNot(contains("id: 'sync.dictionary'")));
    expect(source, isNot(contains("id: 'sync.local_audio'")));
    expect(source, isNot(contains("id: 'sync.audiobook'")));
    expect(source, isNot(contains("id: 'sync.options'")));
    expect(source, isNot(contains('class _SyncOptionsWidget')));
  });

  test('settings tab does not duplicate schema-level header actions', () {
    final String source = readNormalizedSource(
      'lib/src/pages/implementations/home_page.dart',
    );

    expect(source, isNot(contains('buildSettingsActions')));
    expect(source, isNot(contains('options_language')));
    expect(source, isNot(contains('options_github')));
  });

  test('profile destination uses one picker row for the active profile', () {
    // TODO-586：profiles destination 独立成领域文件。
    final String profilesSource = readNormalizedSource(
      'lib/src/settings/settings_schema_profiles.dart',
    );
    final String actionsSource = readNormalizedSource(
      'lib/src/settings/settings_actions.dart',
    );

    expect(profilesSource, contains('buildProfilePickerRow'));
    expect(profilesSource, isNot(contains('buildProfileSelectorRow')));
    expect(actionsSource, contains('AdaptiveSettingsPickerRow<int>'));
  });

  test('Cupertino icon font is bundled when CupertinoIcons are used', () {
    // pubspec 是 YAML，`maskComments` 是 Dart 词法（会把 `https://` 当行注释），
    // 这里按 YAML 的 `#` 注释规则剥。否则一条被注释掉的依赖行也能让断言变绿。
    final String pubspec = File('pubspec.yaml').readAsStringSync();

    expect(_yamlDeclares(pubspec, 'cupertino_icons:'), isTrue);
  });

  test('profile switching waits for the prefs snapshot replay', () {
    // 阅读器设置是偏好缓存上的视图：切配置不点名刷新它，等的是「偏好快照替换」那一次
    // 重放（缓存整份重读 + 各登记镜像跑完）。行为由
    // test/prefs/prefs_single_cache_guard_test.dart 的「切配置后字体目录」用例盯。
    // 入口是偏好仓库自己的 refreshFromDb（AppModel.refreshPrefCache 转发已删）。
    final String source = readNormalizedSource(
      'lib/src/profile/profile_view_model.dart',
    );

    expect(
      containsCodeLine(
        source,
        '.refreshFromDb(PrefsSnapshotCause.profileSwitch);',
      ),
      isTrue,
    );
    expect(source.contains('readerSettings?.refreshFromDb'), isFalse);
  });

  test(
    'wide settings list-detail draws no divider and wraps the nav block in a '
    'FushiCard',
    () {
      final String source = readNormalizedSource(
        'lib/src/settings/settings_home_page.dart',
      );
      // 历史：BUG-2443 把导航窗格整块铺成 `surfaces.card` tonal 底并保留 1px 分隔
      // 线。用户实机反馈（2026-09-20）：线多余，但左侧要像右侧分组卡一样有一张卡
      // 包住。这里钉住：主页不再给 MaterialSupportingPaneLayout 传 dividerColor、
      // 显式关掉分隔线，导航块装进与分组卡同款的 FushiCard（groupRadius）。
      expect(
        source,
        isNot(contains('dividerColor:')),
        reason: '宽屏设置主从不再画窗格分隔线，不该再传 dividerColor',
      );
      expect(
        source,
        contains('showDivider: false'),
        reason: '宽屏设置主从必须显式关掉 MaterialSupportingPaneLayout 的分隔线',
      );
      expect(
        containsIdentifierCall(source, 'FushiCard'),
        isTrue,
        reason: '宽屏导航块必须装在 FushiCard 里（用户要「左边也有卡包住」）',
      );
      expect(
        source,
        contains('tokens.radii.groupRadius'),
        reason: '导航卡圆角必须与右侧分组卡同款（groupRadius）',
      );
    },
  );

  test('material destination list uses pill selection + gated chevron', () {
    final String source = readNormalizedSource(
      'lib/src/settings/material_settings_renderer.dart',
    );
    // MD3 Expressive 重设计（Android 16 设置，用户 2026-10-04）：宽屏左栏不再是
    // FushiListItem + FushiListItemSelectedShape，而是导航抽屉式 Md3SettingsNavRow；
    // 窄屏 push 列表按 Android 16 只留图标 + 标题，不再画 chevron（有意设计变化）。
    // 守卫意图不变：宽屏（pushRoutes: false）分支走带「选中胶囊」的导航行，
    // 选中态既有可见胶囊又有无障碍语义。
    final String list = methodBody(source, 'Widget buildDestinationList(');
    expect(
      list,
      contains('if (!pushRoutes)'),
      reason: '宽屏主从左栏与窄屏 push 列表必须由 pushRoutes 分流',
    );
    expect(
      containsIdentifierCall(list, 'Md3SettingsNavList'),
      isTrue,
      reason: '宽屏左栏必须走 MD3 导航抽屉式列表（带选中胶囊）',
    );
    final DartSource materialAst = DartSource.file(
      'lib/src/settings/material_settings_renderer.dart',
    );
    final String rowSource = materialAst.typeCode('_Md3SettingsNavRowState');
    expect(
      rowSource,
      contains('selected ? scheme.secondaryContainer'),
      reason: '选中项 = secondaryContainer 胶囊填充（MD3 导航抽屉）',
    );
    expect(
      containsIdentifierCall(rowSource, 'StadiumBorder'),
      isTrue,
      reason: '选中胶囊必须是全圆角（StadiumBorder）',
    );
    expect(
      rowSource,
      contains('selected: selected'),
      reason: '选中态必须同时暴露给无障碍语义',
    );
  });

  test('settings lists and schema sections opt into contained surfaces', () {
    final String shared = readNormalizedSource(
      'lib/src/utils/components/settings_shared.dart',
    );
    final String schema = readNormalizedSource(
      'lib/src/settings/settings_schema_widgets.dart',
    );
    final String material = readNormalizedSource(
      'lib/src/settings/material_settings_renderer.dart',
    );

    expect(
      shared,
      contains('class AdaptiveSettingsSurface'),
      reason: 'destination lists and non-row groups need the same surface',
    );
    expect(shared, contains('SettingsSectionTitlePlacement.inside'));
    final String container = readNormalizedSource(
      'lib/src/settings/settings_section_container.dart',
    );
    expect(
      containsIdentifierCall(schema, 'SettingsSectionContainer'),
      isTrue,
      reason:
          'schema sections must delegate disclosure to the shared container',
    );
    expect(schema, contains('presentation: section.presentation'));
    expect(schema, contains('children: rows'));
    expect(
      containsIdentifierCall(container, 'AdaptiveSettingsSection'),
      isTrue,
      reason: 'the shared disclosure must still render the adaptive surface',
    );
    // Apple 内容层（玻璃设计系统与 2026-12-15 起的 Fushi 设计，非墨水屏）下不可
    // 折叠分组的标题按 Apple inset grouped 放到卡片上方（有意设计变化）；墨水屏 /
    // 可折叠分组仍把标题放在分组面里。按内容层判据取位置收在组件里
    // （`SettingsSectionTitlePlacement.adaptive`），容器不读皮肤。
    final String placement = namedArgumentValues(
      container,
      'titlePlacement',
    ).join(' ');
    expect(
      placement,
      contains('SettingsSectionTitlePlacement.adaptive'),
      reason: 'detail section titles must remain inside the section surface',
    );
    expect(
      shared,
      contains('SettingsSectionTitlePlacement.adaptive =>'),
      reason: 'the shared section resolves the adaptive title placement',
    );
    expect(
      shared,
      contains('!appleContent || widget.collapsible'),
      reason:
          'only the Apple content layer may move titles outside the surface',
    );
    expect(container, contains('children: widget.children'));
    expect(container, contains('title: widget.title'));

    expect(
      containsIdentifierCall(material, 'AdaptiveSettingsSection'),
      isTrue,
      reason: 'Material destination groups must retain shared section surfaces',
    );
    // 分组卡只在**窄屏 push 列表**里铺：那里列表直接落在 `surfaces.page` 上，卡是
    // 它唯一的容器。宽屏主从的导航窗格（MD3 重设计后是导航抽屉式列表，直接坐在
    // 页面底上）不得再铺一层分组卡——卡中卡/卡面窗格会让窗格边界读不出来。
    final String groups = methodBody(
      material,
      'Widget buildDestinationGroups(',
    );
    expect(
      containsIdentifierCall(groups, 'AdaptiveSettingsSection'),
      isTrue,
      reason: 'narrow push list keeps the group card',
    );
    final DartSource materialAst = DartSource.file(
      'lib/src/settings/material_settings_renderer.dart',
    );
    final String navList = materialAst.typeCode('Md3SettingsNavList');
    expect(
      containsIdentifierCall(navList, 'AdaptiveSettingsSection') ||
          containsIdentifierCall(navList, 'FushiCard'),
      isFalse,
      reason: 'the wide nav pane must not stack a group card on its list',
    );
    expect(
      containsIdentifierCall(material, 'ListView.separated'),
      isFalse,
      reason: 'destination rows should not be a bare separated list',
    );
  });

  test(
    'settings Material polish keeps surfaces filled and actions aligned',
    () {
      final String shared = readNormalizedSource(
        'lib/src/utils/components/settings_shared.dart',
      );

      expect(
        shared,
        contains('color ?? tokens.surfaces.card'),
        reason:
            'right-pane sections should read as card surfaces, not page fill',
      );
      // 分组卡靠填充分层表达边界，不再在填充之上叠一圈描边：填充 + 描边是两套
      // 并存的边界信号，和输入框/分段控件的 colorScheme.outline 描边混在同一屏
      // 上就是三种强度的线。eink 的补边由 FushiCard 内部负责（钉在
      // test/widgets/fushi_card_eink_border_test.dart），这里不从外部传。
      expect(
        shared,
        isNot(contains('borderColor:')),
        reason:
            'filled settings sections must not stack an outline on the fill',
      );
      expect(shared, contains('endIndent:'));
      expect(
        shared,
        contains('tokens.spacing.rowHorizontal'),
        reason: 'row dividers should respect the section content density',
      );
      expect(
        shared,
        contains('Alignment.centerRight'),
        reason: 'inline trailing actions must be visually right-aligned',
      );
    },
  );

  test('settings rows bound long text and inline controls for MD3 density', () {
    final String shared = readNormalizedSource(
      'lib/src/utils/components/settings_shared.dart',
    );
    final String destination = readNormalizedSource(
      'lib/src/settings/settings_destination.dart',
    );

    expect(shared, contains('kSettingsRowTitleMaxLines'));
    expect(shared, contains('kSettingsRowSubtitleMaxLines'));
    expect(
      shared,
      contains('maxLines: titleMaxLines ?? kSettingsRowTitleMaxLines'),
    );
    // BUG-1184：说明文字（subtitle）**不再**硬钳 kSettingsRowSubtitleMaxLines。
    // 旧契约是「一律 3 行 + ellipsis」，窄屏上把说明尾部（路径、警告、生效条件）
    // 直接吃掉；设置行只有 minHeight、行高自由，这个上限纯属自伤。新契约：默认
    // 不限行数，调用点需要压缩时显式传 subtitleMaxLines（此时该常量仍是推荐值）。
    expect(
      shared,
      contains('maxLines: subtitleMaxLines'),
      reason:
          'subtitle line count must come from the opt-in override, not a '
          'hard-coded clamp that truncates long help text on narrow screens',
    );
    expect(
      shared,
      isNot(contains('maxLines: kSettingsRowSubtitleMaxLines')),
      reason: 'the old unconditional 3-line clamp must stay gone (BUG-1184)',
    );
    expect(shared, contains('kSettingsPickerDefaultWidth'));
    expect(shared, contains('kSettingsPickerMinInlineWidth'));
    // 紧凑档（SettingsCompactRowsScope）的「值 ▾」是自尺寸控件，不参与 flex。
    expect(shared, contains('final bool below = controlBelow && !compact;'));
    expect(shared, contains('trailingFlexible: !below && !compact'));
    expect(
      containsIdentifierCall(shared, 'LayoutBuilder'),
      isTrue,
      reason:
          'inline picker controls must be bounded by the settings row width',
    );
    expect(
      destination,
      contains('this.controlBelow = true'),
      reason: 'schema segmented rows default to the readable below-label form',
    );
    // 裸子串 `'ListTile('` 顺带把 `SwitchListTile(` / `CheckboxListTile(` /
    // `SettingsListTile(` 一起命中，既让三条禁令互相冗余，又会误伤任何以
    // ListTile 结尾的共享组件；反过来它匹配不到 `ListTile.adaptive(`。带标识符
    // 边界后每个名字各管各的，禁令列表就得写全（这才是真实契约）。
    for (final String banned in <String>[
      'ListTile',
      'SwitchListTile',
      'CheckboxListTile',
      'RadioListTile',
      'ExpansionTile',
    ]) {
      expect(
        containsIdentifierCall(shared, banned),
        isFalse,
        reason: 'settings_shared.dart must keep the shared MD3 row system',
      );
    }
    expect(
      containsIdentifierCall(shared, 'Card'),
      isFalse,
      reason: 'settings_shared.dart must not use a bare Material Card',
    );
  });

  test('unified settings detail shell is the single page chrome (TODO-317)', () {
    // The shared shell delegates to the active platform renderer's
    // buildDetailPage, so every page built on it gets the SAME chrome
    // (FushiPageScaffold + 24px + AdaptiveSettingsSection on Material).
    final String shell = readNormalizedSource(
      'lib/src/settings/settings_detail_page.dart',
    );
    expect(shell, contains('Widget buildSettingsDetailShell('));
    expect(containsIdentifierCall(shell, 'renderer.buildDetailPage'), isTrue);

    // Every settings sub-page that the unified detail panel can navigate into
    // must route through that one shell — NOT its own bespoke scaffold — so the
    // user never sees a style jump between the detail pane and what it opens.
    // (Anki / Profile are projected as destination bodies and so are covered by
    // the renderer directly; the app-icon page is a schema sub-page now
    // (buildAppIconSettingsDestination); this one is a pushed sub-page.)
    for (final String path in <String>[
      'lib/src/pages/implementations/shortcut_settings_page.dart',
    ]) {
      final String source =
          readNormalizedSource(path) +
          (path.endsWith('/shortcut_settings_page.dart')
              ? readNormalizedSource(
                  'lib/src/pages/implementations/shortcut_settings/shortcut_browser.part.dart',
                )
              : '');
      expect(
        containsIdentifierCall(source, 'buildSettingsDetailShell'),
        isTrue,
        reason: '$path must render through the unified settings detail shell',
      );
      // No parallel page-shell vocabulary: the converged pages do not stand up
      // their own SettingsKitScaffold or hand-rolled FushiPageScaffold.
      expect(
        containsIdentifierCall(source, 'SettingsKitScaffold'),
        isFalse,
        reason: '$path must not reintroduce its own settings scaffold',
      );
      expect(
        containsIdentifierCall(source, 'FushiPageScaffold'),
        isFalse,
        reason: '$path must not hand-roll a page scaffold + bare list',
      );
      // Body content is grouped into the shared section cards.
      expect(
        containsIdentifierCall(source, 'AdaptiveSettingsSection'),
        isTrue,
        reason: '$path body must use shared AdaptiveSettingsSection cards',
      );
    }
  });
}

/// 「整个实参槽位就是一个数字字面量」的形态。
///
/// 命名实参会带出标签（group 1），以便放行嵌套子树里**不是间距**的数字实参
/// （`maxLines: 1` / 图标 `size: 24`）：判据扫的是整个构造调用的文本，
/// `SizedBox(height: ..., child: Row(... Text(maxLines: 1)))` 里的行数不是间距。
final RegExp _numericArgument = RegExp(
  r'(?:[(,]|(\w+)\s*:)\s*(-?\d+(?:\.\d+)?)\s*[,)]',
);

/// 不承载间距语义的命名实参：行数与图标尺寸。
const Set<String> _nonSpacingArguments = <String>{'maxLines', 'size'};

/// 会被硬编码间距污染的构造器。
const List<String> _spacingConstructors = <String>['EdgeInsets', 'SizedBox'];

/// [expr] 里是否有**硬编码的非零间距**。
///
/// 零放行（零不是魔法尺寸，是「此边不留白」）；`tokens.spacing.card * 2` 这类以
/// 令牌为基准的算式也放行——契约是「间距来自设计令牌」，不是「不许出现数字」。
bool _hasHardcodedSpacing(String expr) {
  for (final RegExpMatch match in _numericArgument.allMatches(expr)) {
    if (_nonSpacingArguments.contains(match.group(1))) continue;
    final double? value = double.tryParse(match.group(2)!);
    if (value != null && value != 0) return true;
  }
  return false;
}

/// 该作用域内所有 `EdgeInsets` / `SizedBox` 构造都不得带非零裸数字实参。
void expectTokenDerivedSpacing(String code, String label) {
  for (final String name in _spacingConstructors) {
    for (final RegExpMatch match in identifierCall(name).allMatches(code)) {
      final EnclosingCall call = enclosingCall(code, match.end);
      expect(
        _hasHardcodedSpacing(call.text),
        isFalse,
        reason: '$label 的间距不得硬编码（一律走 tokens.spacing），实际是：${call.text}',
      );
    }
  }
}

/// YAML 里是否有一条**未被注释掉**的行含 [key]。
///
/// TODO-2477：注释判定走共享 [maskHashComments]（等长掩码，且认引号状态，
/// `sed 's/#x/y/'` 这类引号内的 `#` 不会被当注释把半条命令抹掉）。
bool _yamlDeclares(String yaml, String key) {
  for (final String line in maskHashComments(yaml).split('\n')) {
    if (line.contains(key)) return true;
  }
  return false;
}

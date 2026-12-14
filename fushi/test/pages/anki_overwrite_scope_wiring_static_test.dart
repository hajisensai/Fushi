import 'dart:io';

import 'package:test/test.dart';

/// TODO-614 静态守卫：把「覆写范围（latest/all）」两点改动的关键接线锁住，防止
/// 静默回退。覆盖：
///  - 点1：标签输入框归位到「默认标签」区（不再藏在「允许重复」组的门控里）。
///  - 点2：弹窗 lookup-time 探测在已制卡且非本会话最近时调 overwriteTargetNoteId，
///         拿到 id 灌进 rememberLatestMined → 更早的卡也能进 ✓↩ 覆写态。
///  - 点2 接线：webview/layer/各表面都把 onOverwriteTargetNoteId 透传到位。
///  - 持久化：AnkiSettings.overwriteScope 缺字段容错回 latest（不破旧用户）。
void main() {
  String read(String path) => File(path).readAsStringSync();

  test('point1: tags input lives in the default-tags section, not the '
      'allow-duplicates group', () {
    // 2026-10-31 起分组由 schema 组装（settings_schema_card_creation.dart 的
    // _rowsSection），页面只按 AnkiSectionRow 渲染单行。
    final src = read('lib/src/pages/implementations/anki_settings_page.dart');
    expect(
      src.contains('title: t.anki_allow_duplicates,'),
      isTrue,
      reason: 'the allow-duplicates switch must still be rendered',
    );
    expect(
      RegExp(
        r'AnkiSectionRow\.tags => SettingsSearchTarget\([\s\S]{0,120}'
        r'_buildTagsInput\(settings, vm\)',
      ).hasMatch(src),
      isTrue,
      reason: 'the tags row must render the tags input',
    );
    final schema = read('lib/src/settings/settings_schema_card_creation.dart');
    String sectionBlock(String id) {
      final int start = schema.indexOf("id: '$id',");
      expect(start, greaterThanOrEqualTo(0), reason: 'section $id missing');
      final int end = schema.indexOf('_rowsSection(', start);
      return schema.substring(start, end < 0 ? schema.length : end);
    }

    final String tagsSection = sectionBlock('card_creation.tags');
    expect(tagsSection, contains('title: t.anki_tag_default_section,'));
    expect(
      tagsSection,
      contains('AnkiSectionRow.tags,'),
      reason: 'tags input must be inside the default-tags section',
    );
    final String contentSection = sectionBlock('card_creation.content');
    expect(contentSection, contains('AnkiSectionRow.allowDuplicates,'));
    expect(
      contentSection,
      isNot(contains('AnkiSectionRow.tags,')),
      reason: 'tags input must not sit in the allow-duplicates group',
    );
    // 反馈 MhQHXQI-sB：制卡位置写进 MiscInfo（卡片内容），不再是标签。
    expect(contentSection, contains('AnkiSectionRow.tagCharPosition,'));
    expect(tagsSection, isNot(contains('AnkiSectionRow.tagCharPosition,')));
  });

  test(
    'point2: an overwrite-scope picker is wired to updateOverwriteScope',
    () {
      final src = read('lib/src/pages/implementations/anki_settings_page.dart');
      expect(
        src.contains('_buildOverwriteScopePicker('),
        isTrue,
        reason: 'a single-select overwrite-scope picker must exist',
      );
      expect(src.contains('AnkiOverwriteScope.latest'), isTrue);
      expect(src.contains('AnkiOverwriteScope.all'), isTrue);
      expect(
        src.contains('vm.updateOverwriteScope('),
        isTrue,
        reason: 'the picker must persist the choice via the view model',
      );
    },
  );

  test('point2: popup.js promotes an earlier card via overwriteTargetNoteId', () {
    final js = read('assets/popup/popup.js');
    // The lookup-time detection must probe overwriteTargetNoteId and feed a real
    // id into rememberLatestMined so an earlier card can become the editable ✓↩.
    // 用正则而不是带精确缩进的字面量：制卡模块关掉时这段被包进
    // `if (miningEnabled) { ... }`，缩进从 8 格变 12 格，调用本身没变。
    final int scheduledCheckIdx =
        RegExp(
          r'scheduleEntryStateCheck\(\s*mineButton,',
        ).firstMatch(js)?.start ??
        -1;
    expect(scheduledCheckIdx, greaterThanOrEqualTo(0));
    // 每颗制卡按钮（一键「+」与制卡方案按钮，拍板台 b1JDe8McbS）按自己的 dupArgs
    // 查重：一键「+」是 { expression, reading }，方案按钮再带 overrides。
    expect(
      js,
      contains('? { expression, reading, overrides: schemeOverrides }'),
    );
    expect(js, contains(': { expression, reading };'));
    final int duplicateBridgeIdx = js.indexOf(
      "'duplicateCheck', dupArgs",
      scheduledCheckIdx,
    );
    expect(
      duplicateBridgeIdx,
      greaterThan(scheduledCheckIdx),
      reason: 'the visible-lazy probe must still query duplicateCheck',
    );
    final int probeIdx = js.indexOf(
      "'overwriteTargetNoteId'",
      duplicateBridgeIdx,
    );
    expect(
      probeIdx,
      greaterThan(duplicateBridgeIdx),
      reason: 'lookup-time detection must probe overwriteTargetNoteId',
    );
    final int rememberIdx = js.indexOf('rememberLatestMined(', probeIdx);
    expect(
      rememberIdx,
      greaterThan(probeIdx),
      reason:
          'a real overwrite-target id must be promoted to the latest '
          'editable state',
    );
    // And the probe must be gated on already being mined but NOT already latest
    // (avoid re-promoting / pointless calls).
    expect(
      js.contains('isDuplicate && !isLatestEditable(expression, reading)'),
      isTrue,
      reason: 'probe only an already-mined word that is not yet the latest',
    );
  });

  test('point2: onOverwriteTargetNoteId is threaded through webview + layer + '
      'every popup surface', () {
    expect(
      read(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      ).contains('onOverwriteTargetNoteId'),
      isTrue,
      reason:
          'webview must accept + register the overwriteTargetNoteId handler',
    );
    expect(
      read(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      ).contains('PopupBridge.overwriteTargetNoteId => ('),
      isTrue,
      reason: 'webview must register the JS handler',
    );
    expect(
      read(
        'lib/src/pages/implementations/dictionary_popup_layer.dart',
      ).contains('onOverwriteTargetNoteId: onOverwriteTargetNoteId'),
      isTrue,
      reason: 'layer must forward the callback to the webview',
    );
    // Surfaces that drive popups must supply the callback.
    expect(
      read(
        'lib/src/pages/implementations/dictionary_page_mixin.dart',
      ).contains('onOverwriteTargetNoteId: findOverwriteTargetNoteId'),
      isTrue,
      reason: 'dictionary surfaces (home dict / standalone popup) wire it',
    );
    expect(
      read(
        'lib/src/pages/base_source_page.dart',
      ).contains('onOverwriteTargetNoteId:'),
      isTrue,
      reason: 'reader / audiobook / video surfaces wire it',
    );
  });
}

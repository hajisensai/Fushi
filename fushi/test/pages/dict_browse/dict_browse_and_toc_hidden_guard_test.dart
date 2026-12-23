// BUG-6244 回归守卫：词典翻阅（含启动期 headwords.index 补建）与查词目录/内容内搜索
// 处于隐藏状态时，UI 入口、设置项与后台性能路径全部关闭。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart'
    show kDictBrowseFeatureEnabled;
import 'package:fushi/src/models/popup_header_buttons.dart'
    show PopupHeaderButton, kPopupTocSearchFeatureEnabled;
import 'package:fushi/src/settings/settings_schema_lookup.dart';

void main() {
  test('词典翻阅与查词目录/搜索开关默认关闭', () {
    expect(kDictBrowseFeatureEnabled, isFalse);
    expect(kPopupTocSearchFeatureEnabled, isFalse);
  });

  test('启动期词典维护在翻阅关闭时不补建 headwords.index（app 与服务端同一个开关）', () {
    // 键表那一步只由共用补写的默认参数跟随开关；两个宿主都调它、谁都不自己改这个参数。
    final String backfill = File(
      '../packages/fushi_engine/lib/dictionary/dictionary_startup_backfill.dart',
    ).readAsStringSync();
    expect(
      backfill,
      contains('bool headwordIndexes = kDictBrowseFeatureEnabled,'),
    );
    for (final String host in <String>[
      'lib/src/models/dictionary_maintenance_service.dart',
      '../packages/fushi_server/lib/src/dictionary_host.dart',
    ]) {
      final String src = File(host).readAsStringSync();
      expect(src, contains('runDictionaryStartupBackfills('), reason: host);
      expect(src, isNot(contains('headwordIndexes:')), reason: host);
    }
  });

  test('查词设置页在翻阅关闭时不露出词典翻阅分区', () {
    final bool hasBrowseSection = buildLookupDestination().sections.any(
      (section) => section.id == 'lookup.section.dict_browse',
    );
    expect(hasBrowseSection, isFalse);
  });

  test('弹窗按钮列表在目录关闭时过滤 PopupHeaderButton.toc', () {
    final String listSrc = File(
      'lib/src/settings/popup_header_buttons_list.dart',
    ).readAsStringSync();
    expect(listSrc, contains('kPopupTocSearchFeatureEnabled ||'));
    expect(listSrc, contains('PopupHeaderButton.toc.wire'));
    expect(PopupHeaderButton.toc.wire, 'toc');
  });

  test('目录关闭时不挂 __fushiTocItems、不注入目录 i18n 与快捷键提示', () {
    final String js = File('assets/popup/popup.js').readAsStringSync();
    expect(
      js,
      contains(
        'if (__fushiIsTocFeatureEnabled()) {\n'
        '        dictWrapper.__fushiTocItems = contents;\n'
        '    }',
      ),
    );
    final String injection = File(
      'lib/src/pages/implementations/popup_settings_injection.dart',
    ).readAsStringSync();
    // JS 侧总开关只从 Dart 这个常量来：不注入的话打开常量也没有目录。
    expect(
      injection,
      contains(
        r'window.__fushiTocFeatureEnabled = $kPopupTocSearchFeatureEnabled;',
      ),
    );
    expect(
      injection,
      matches(
        RegExp(
          r"tocI18nJs\s*=\s*kPopupTocSearchFeatureEnabled\s*\?\s*popupTocI18nJs\(\)\s*:\s*''",
        ),
      ),
    );
  });
}

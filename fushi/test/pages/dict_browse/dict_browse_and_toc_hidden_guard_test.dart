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

  test('启动期词典维护在翻阅关闭时不补建 headwords.index', () {
    final String maintenance = File(
      'lib/src/models/dictionary_maintenance_service.dart',
    ).readAsStringSync();
    expect(
      maintenance,
      contains(
        'if (kDictBrowseFeatureEnabled) {\n      await _ensureHeadwordIndexes();\n    }',
      ),
    );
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
        "if (typeof __fushiTocFeatureEnabled === 'function' && __fushiTocFeatureEnabled()) {\n"
        '        dictWrapper.__fushiTocItems = contents;\n'
        '    }',
      ),
    );
    final String injection = File(
      'lib/src/pages/implementations/popup_settings_injection.dart',
    ).readAsStringSync();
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

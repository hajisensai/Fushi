import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/popup_display_settings.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/models/popup_header_buttons.dart'
    show kPopupHeaderOverflowWrapPref;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart' show PrefCodec;
import 'package:fushi_dictionary/fushi_dictionary.dart';

import '../helpers/memory_prefs.dart';

/// BUG-4935：扩展可以单独升级，不能靠「两侧一起改名，集合仍相同」通过兼容性检查。
void main() {
  const Set<String> frozenKeys = <String>{
    '--fushi-dedup-pitch',
    '--fushi-harmonic-frequency',
    '--fushi-expression-tags',
    '--fushi-popup-nav',
    '--fushi-popup-nav-open',
    '--fushi-popup-nav-left',
    '--fushi-popup-nav-position',
    '--fushi-popup-nav-size',
    '--fushi-popup-nav-hidden',
    '--fushi-popup-head-wrap',
    '--fushi-collapse-dicts',
    '--fushi-compact-glossaries',
    '--fushi-auto-expand-rows',
    '--fushi-collapsed-dicts',
    '--fushi-expanded-dicts',
    '--fushi-kanji-collapsed-dicts',
    '--fushi-kanji-expanded-dicts',
  };

  test('已发布的 themeKey 集合冻结，键和全局名均不可重用', () {
    final List<String> keys = <String>[
      for (final PopupSetting<Object> s in kPopupDisplaySettings) s.themeKey,
    ];
    expect(keys, unorderedEquals(frozenKeys));
    expect(<String>{
      for (final PopupSetting<Object> s in kPopupDisplaySettings) s.jsGlobal,
    }, hasLength(keys.length));
  });

  test('两份扩展解码表逐项等于实际 Dart 描述（包括类型）', () {
    final List<List<Object>> expected = <List<Object>>[
      for (final PopupSetting<Object> s in kPopupDisplaySettings)
        <Object>[
          s.jsGlobal,
          s.themeKey,
          switch (s) {
            PopupSetting<bool>() => 'bool',
            PopupSetting<int>() => 'int',
            PopupSetting<List<String>>() => 'List<String>',
            _ => fail('未定义的显示设置类型'),
          },
          kPopupLayoutOnlyGlobals.contains(s.jsGlobal),
        ],
    ];
    for (final String path in <String>[
      '../tools/browser-extension/vendor/dict-media.js',
      'assets/browser_extension/vendor/dict-media.js',
    ]) {
      final String js = File(path).readAsStringSync();
      final RegExpMatch? table = RegExp(
        r'const fushiPopupDisplaySettings = (\[[\s\S]*?\]);',
      ).firstMatch(js);
      expect(table, isNotNull, reason: path);
      expect(jsonDecode(table!.group(1)!), expected, reason: path);
    }
  });

  test('同一快照编码 JS 和 theme，术语和混合词典汉字部分使用各自三态', () {
    final PreferencesRepository prefs = PreferencesRepository.readOnlySnapshot(
      unwiredTestDatabase(),
      <String, String>{
        'deduplicate_pitch_accents': PrefCodec.encode(true),
        'harmonic_frequency': PrefCodec.encode(true),
        'show_expression_tags': PrefCodec.encode(false),
        'collapse_dictionaries': PrefCodec.encode(true),
        'popup_compact_glossaries': PrefCodec.encode(false),
        'popup_auto_expand_dictionaries': PrefCodec.encode(2),
        kPopupNavAlwaysOpenPref.name: PrefCodec.encode(true),
        kPopupNavLeftPref.name: PrefCodec.encode(true),
        kPopupNavPositionPref.name: PrefCodec.encode(20),
        kPopupNavSizePref.name: PrefCodec.encode(130),
        kPopupNavEndsPref.name: PrefCodec.encode(false),
        kPopupHeaderOverflowWrapPref.name: PrefCodec.encode(true),
      },
    );
    final Dictionary mixed = Dictionary(
      name: 'say "hi"',
      formatKey: 'yomichan',
      order: 0,
      collapsedLanguages: <String>['ja'],
      metadata: <String, String>{
        kDictHasKanjiKey: 'true',
        kDictKanjiCollapseKey: 'expanded',
      },
    );
    final PopupDisplaySnapshot snapshot = PopupDisplaySnapshot.read(
      prefs,
      <Dictionary>[
        mixed,
        Dictionary(
          name: '明鏡',
          formatKey: 'yomichan',
          order: 1,
          expandedLanguages: <String>['ja'],
          metadata: <String, String>{
            kDictHasKanjiKey: 'true',
            kDictKanjiCollapseKey: 'collapsed',
          },
        ),
        Dictionary(name: 'inherit', formatKey: 'yomichan', order: 2),
      ],
    );
    mixed.collapsedLanguages = <String>[];
    expect(snapshot.themeVars, <String, String>{
      '--fushi-dedup-pitch': '1',
      '--fushi-harmonic-frequency': '1',
      '--fushi-expression-tags': '0',
      '--fushi-popup-nav': '1',
      '--fushi-popup-nav-open': '1',
      '--fushi-popup-nav-left': '1',
      '--fushi-popup-nav-position': '20',
      '--fushi-popup-nav-size': '130',
      '--fushi-popup-nav-hidden': '["end"]',
      '--fushi-popup-head-wrap': '1',
      '--fushi-collapse-dicts': '1',
      '--fushi-compact-glossaries': '0',
      '--fushi-auto-expand-rows': '2',
      '--fushi-collapsed-dicts': r'["say \"hi\""]',
      '--fushi-expanded-dicts': '["明鏡"]',
      '--fushi-kanji-collapsed-dicts': '["明鏡"]',
      '--fushi-kanji-expanded-dicts': r'["say \"hi\""]',
    });
    expect(
      snapshot.injectionJs.split('\n').map((String line) => line.trim()),
      unorderedEquals(<String>[
        'window.deduplicatePitchAccents = true;',
        'window.harmonicFrequency = true;',
        'window.showExpressionTags = false;',
        'window.popupNavButtons = true;',
        'window.popupNavAlwaysOpen = true;',
        'window.popupNavLeft = true;',
        'window.popupNavPosition = 20;',
        'window.popupNavSize = 130;',
        'window.popupNavHiddenGroups = ["end"];',
        'window.popupHeaderOverflowWrap = true;',
        'window.collapseDictionaries = true;',
        'window.compactGlossaries = false;',
        'window.autoExpandRows = 2;',
        r'window.collapsedDictionaryNames = ["say \"hi\""];',
        'window.expandedDictionaryNames = ["明鏡"];',
        'window.kanjiCollapsedDictionaryNames = ["明鏡"];',
        r'window.kanjiExpandedDictionaryNames = ["say \"hi\""];',
      ]),
    );
  });
}

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// TODO-049 wiring guard (source scan, sibling of reader_live_settings_guard).
///
/// The three font targets are independent ONLY if each renderer reads its own
/// source list. A future refactor that re-points one of them back at the shared
/// `customFonts`/body list would silently re-couple them (no compile error,
/// hard to catch at runtime across 5 platforms). These static assertions pin the
/// data source of each renderer so any such regression turns this test red.
void main() {
  String read(String p) => File(p).readAsStringSync();

  test('app-wide UI font is resolved from the appUiFonts target', () {
    final String src = read('lib/src/models/app_model.dart');
    // Both the live refresh and the init path must feed appUiFonts to the loader.
    // refresh resolves appUi + videoSubtitle; init resolves appUi + videoSubtitle
    // => four AppFontLoader call sites total (TODO-864).
    expect(
      'AppFontLoader.resolveAndLoad'.allMatches(src).length,
      greaterThanOrEqualTo(4),
      reason:
          'expected the four AppFontLoader call sites '
          '(refresh appUi+videoSub, init appUi+videoSub)',
    );
    // The appUi target consumes the WHOLE ordered list (fallback chain), so it
    // must go through resolveAndLoadAll — resolveAndLoad drops every entry after
    // the first, which silently kills the user's own fallback order.
    // 去空白 + 去尾逗号再比：dart format 会把长调用拆成多行带尾逗号。
    final String flat = src
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(',)', ')');
    expect(flat.contains('resolveAndLoadAll(settings.appUiFonts)'), isTrue);
    expect(
      flat.contains('resolveAndLoadAll(readerSettings.appUiFonts)'),
      isTrue,
    );
    // It must NOT be fed the body list any more.
    expect(src.contains('resolveAndLoad(settings.customFonts)'), isFalse);
    expect(src.contains('resolveAndLoad(readerSettings.customFonts)'), isFalse);
  });

  test(
    'video subtitle font is resolved from the videoSubtitleFonts target',
    () {
      final String src = read('lib/src/models/app_model.dart');
      // Both the live refresh and the init path must feed videoSubtitleFonts.
      final String flat = src
          .replaceAll(RegExp(r'\s+'), '')
          .replaceAll(',)', ')');
      expect(
        flat.contains('resolveAndLoad(settings.videoSubtitleFonts)'),
        isTrue,
      );
      expect(
        flat.contains('resolveAndLoad(readerSettings.videoSubtitleFonts)'),
        isTrue,
      );
      // app_model exposes the dedicated family getter.
      expect(src.contains('String? get subtitleFontFamily'), isTrue);
    },
  );

  test(
    'video subtitle overlay binds to subtitleFontFamily, not appFontFamily',
    () {
      final String src = read(
        'lib/src/pages/implementations/video_fushi/layout.part.dart',
      );
      // The overlay font source must be the subtitle target (TODO-864); a future
      // refactor pointing it back at appFontFamily silently re-couples them.
      expect(src.contains('fontFamily: appModel.subtitleFontFamily'), isTrue);
      expect(src.contains('fontFamily: appModel.appFontFamily'), isFalse);
    },
  );

  test('dictionary popup injects the dictionaryFonts target', () {
    // TODO-895 moved the dictionary-font injection out of the in-app WebView
    // file into the shared single source of truth popup_settings_injection.dart
    // (dictionaryFontStyleJs / buildPopupSettingsJs), which the in-app popup
    // (dictionary_popup_webview.dart) and the app-outside global-lookup window
    // both call. Pin the wiring at the source-of-truth builder so the
    // dictionaryFonts target stays wired.
    final String src = read(
      'lib/src/pages/implementations/popup_settings_injection.dart',
    );
    expect(src.contains('DictionaryFontCss.build('), isTrue);
    expect(src.contains('settings.dictionaryFonts'), isTrue);
    // The injected style element id is the contract popup.css/JS keys off.
    expect(src.contains("'fushi-dict-font'"), isTrue);
    // The in-app WebView path must feed through the shared builder (not a
    // re-introduced local copy that could drift from the app-outside window).
    // BUG-712 ③ split buildPopupSettingsJs into the shared static-settings half
    // (buildPopupStaticSettingsJs — which carries the DictionaryFontCss.build
    // injection) + the per-lookup entries half; the in-app hot-slot path now
    // feeds through buildPopupStaticSettingsJs, still the shared source of truth.
    final String webview = read(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    );
    expect(webview.contains('buildPopupStaticSettingsJs('), isTrue);
  });

  test('reader body CSS still uses the legacy body customFonts list', () {
    // 去空白再比：dart format 会把 `settings.buildCustomFontCss()` 拆成
    // `settings\n.buildCustomFontCss()`，换行不改变绑定关系。
    String flat(String s) => s.replaceAll(RegExp(r'\s+'), '');
    final String src = flat(read('lib/src/reader/reader_content_styles.dart'));
    // 正文按本书内容语言建链（字体的语言范围在 resolveChain 里取舍）。
    expect(
      src.contains(
        'settings.buildCustomFontCss(contentLanguage:contentLanguage,)',
      ),
      isTrue,
    );
    final String settings = flat(read('lib/src/reader/reader_settings.dart'));
    // buildCustomFontCss must stay bound to the BODY target (legacy key).
    expect(
      settings.contains(
        'buildCustomFontCss({requiredString?contentLanguage})=>'
        'customFontCssForEntries(customFonts,',
      ),
      isTrue,
    );
  });

  test('settings exposes one font catalog entry with five row targets', () {
    final String schema = read(
      'lib/src/settings/settings_schema_appearance.dart',
    );
    expect(schema.contains("'appearance.font_catalog'"), isTrue);
    expect(schema.contains('t.custom_fonts_catalog_title'), isTrue);
    expect(schema.contains("'appearance.fonts_app_ui'"), isFalse);
    expect(schema.contains("'appearance.fonts_body'"), isFalse);
    expect(schema.contains("'appearance.fonts_dictionary'"), isFalse);

    final String page = read(
      'lib/src/pages/implementations/custom_fonts_page.dart',
    );
    expect(
      page.contains('for (final FontTarget target in FontTarget.values)'),
      isTrue,
    );
    expect(page.contains('customFontCatalogRowsFromState'), isTrue);
    expect(page.contains('customFontCatalogStateFromRows'), isTrue);
    // 目录状态只经 ReaderSettings 的字体库读写口（路径换算 + 作品会话改道）。
    expect(page.contains('settings.fontLibraryState()'), isTrue);
    expect(page.contains('settings.saveFontLibraryState('), isTrue);
    expect(page.contains('customFontLegacyListsFromRows'), isTrue);
  });

  test('font catalog init reads DB without watching ProviderScope', () {
    final String page = read(
      'lib/src/pages/implementations/custom_fonts_page.dart',
    );
    final String initAndRead = DartSource(page).bodyCode('_initializeFonts');
    expect(initAndRead.contains('appModelNoUpdate.database'), isTrue);
    expect(
      initAndRead.contains('appModel.database'),
      isFalse,
      reason:
          'BasePageState.appModel uses ref.watch and is illegal during '
          'initState; initialization must use the cache populated by '
          'super.initState().',
    );
  });

  test('字体目录只有一个写入口：都排同一条「读最新目录 → 改 → 写穿」的队', () {
    // 谁绕开它整份写回，就会用旧快照抹掉别处（后台下载、同步、扩展）刚写的行。
    const String page = 'lib/src/pages/implementations/custom_fonts_page.dart';
    final Map<String, Set<String>> users = <String, Set<String>>{
      '.saveFontLibraryState(': <String>{},
      'persistCustomFontState(': <String>{},
      'FontCatalogWriteQueue.run(': <String>{},
    };
    for (final FileSystemEntity entity in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final String code = maskComments(entity.readAsStringSync());
      for (final MapEntry<String, Set<String>> user in users.entries) {
        if (code.contains(user.key)) {
          user.value.add(entity.path.replaceAll(r'\', '/'));
        }
      }
    }
    for (final MapEntry<String, Set<String>> user in users.entries) {
      expect(user.value, <String>{page}, reason: user.key);
    }
  });

  test('the legacy body key is never renamed (backward-compat ironclad)', () {
    final String src = read('lib/src/reader/reader_settings.dart');
    expect(src.contains("fontKeyBody = 'custom_fonts'"), isTrue);
    expect(src.contains("fontKeyAppUi = 'app_ui_fonts'"), isTrue);
    expect(src.contains("fontKeyDictionary = 'dict_fonts'"), isTrue);
    // TODO-864: video subtitle font key is equally ironclad (backward-compat).
    expect(src.contains("fontKeyVideoSubtitle = 'video_sub_fonts'"), isTrue);
    expect(src.contains("fontKeyGameLookup = 'game_lookup_fonts'"), isTrue);
    expect(
      src.contains("fontKeyFloatingLyric = 'floating_lyric_fonts'"),
      isTrue,
    );
  });

  test(
    'native game lookup overlay consumes only the gameLookup font target',
    () {
      final String controller = read(
        'lib/src/lookup/gal_hook_text_overlay_controller.dart',
      );
      expect(controller.contains('settings.gameLookupFonts'), isTrue);
      expect(controller.contains('resolveForNativeOverlay('), isTrue);
      expect(controller.contains('settings.dictionaryFonts'), isFalse);

      final String channel = read(
        'lib/src/platform/gal_hook_text_overlay_channel.dart',
      );
      expect(channel.contains("'fontFamily': fontFamily"), isTrue);
      expect(channel.contains("'fontPath': fontPath"), isTrue);

      final String native = read('windows/runner/floating_lyric_window.cpp');
      expect(native.contains('CreateFontCollectionFromFontSet'), isTrue);
      expect(native.contains('custom_font_collection_.Get()'), isTrue);
    },
  );
}

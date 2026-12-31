import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// BUG-751 — on the TRANSLUCENT external lookup surfaces (clipboard panel +
/// transient global-lookup window, both `<html class="global-lookup">`), the
/// header action buttons +/♪/☆ resting `opacity: 0.5` compounds with the card
/// (`cardBgAlpha`) and whole-window (`LWA_ALPHA`) translucency and washes out to
/// near-invisible — the user reported "看不见制卡按钮" / "顶上按钮像全透明".
///
/// The header row now rests at full opacity on every surface (dimming goes through the
/// `--fushi-dim` text colour), so nothing compounds with the window translucency.
/// This guard keeps a resting opacity from creeping back.
void main() {
  String read(String p) => File(p).readAsStringSync();

  test('header buttons carry no resting opacity', () {
    final String css = maskCssComments(read('assets/popup/popup.css'));
    for (final String sel in const <String>[
      '.inline-action-button',
      '.mine-button:not(.duplicate)',
      '.favorite-button.favorited',
    ]) {
      final RegExpMatch? rule = RegExp(
        '\\}\\s*${RegExp.escape(sel)}\\s*\\{([^}]*)\\}',
      ).firstMatch(css);
      expect(rule, isNotNull, reason: sel);
      expect(rule!.group(1), isNot(contains('opacity')), reason: sel);
    }
  });

  // BUG-774 — the app-outside icon-font injection (`_globalLookupIconFontJs` in
  // popup_settings_injection.dart) used to also inject
  // `.mine-button{display:none !important}` on the retired "no mining in the bare
  // window" premise. TODO-1188 wired a full app-external mine path and BUG-751 (the
  // opacity rule above) tried to make the button visible — but display:none
  // silently ate it in BOTH the clipboard panel and the selection/overlay window.
  // Removing it makes the wired backend reachable. This pin stops the hide from
  // creeping back (opacity:1 above is inert while a display:none exists).
  test('BUG-774: global-lookup injection does NOT hide the mine button', () {
    final String inj = read(
      'lib/src/pages/implementations/popup_settings_injection.dart',
    );
    // Match the JS string-literal form only (leading single quote), so this
    // guard's own prose mentioning the retired rule doesn't self-trip.
    expect(
      RegExp(r"'\.mine-button\s*\{\s*display\s*:\s*none").hasMatch(inj),
      isFalse,
      reason:
          '制卡桥已接通（TODO-1188）+ popup.css opacity:1（BUG-751），'
          '不得再注入隐藏制卡按钮的 display:none 样式',
    );
  });
}

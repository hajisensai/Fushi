import 'dart:io';

import 'package:test/test.dart';

import '../../helpers/source_guard.dart';

void main() {
  final String source = File(
    'lib/src/media/manga/reader/manga_fushi_page.dart',
  ).readAsStringSync();
  final String settings = File(
    'lib/src/media/manga/reader/page/manga_reader_settings_controller.dart',
  ).readAsStringSync();
  final String navigator = File(
    'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
  ).readAsStringSync();

  test('restore and live reset share the mode precedence resolver', () {
    // 开书恢复在页面里，设置重应用归 MangaReaderSettingsController（L4 第三轮 2/2）：
    // 两处各调一次同一个解析器。
    expect('mangaResolveReaderMode('.allMatches(source).length, 1);
    expect('mangaResolveReaderMode('.allMatches(settings).length, 1);
    final String body = methodBody(settings, 'Future<void> reapply() async {');
    expect(body, contains('hasModeOverride: hasModeOverride'));
    expect(body, contains('legacyMode: row.mangaReadingMode'));
    expect(body, isNot(contains(': _mode;')));
  });

  test(
    'serialized step consumes the half page before panel or spread changes',
    () {
      final String body = methodBody(
        navigator,
        'Future<void> applyTurnStepStages(int delta, {bool allowCurl = true})',
      );
      final int probe = body.indexOf('window.__mangaTurnWithinPage(');
      final int consumed = body.indexOf(
        'if (MangaWindowGeneration.parse(consumed) == 1) return;',
      );
      final int panel = body.indexOf('await _panels.tryTurn(');
      final int advance = body.indexOf('await commitSpread(target);');
      expect(probe, greaterThanOrEqualTo(0));
      expect(consumed, greaterThan(probe));
      expect(panel, greaterThan(consumed));
      expect(advance, greaterThan(panel));
      expect(
        methodBody(navigator, 'Future<void> commitSpread(int target) async {'),
        contains('_currentSpread = target;'),
      );
      expect(body, contains('!identical(session, _host.navHostPageSession)'));
      expect(body, contains('!identical(controller, _host.navHostWebView)'));
    },
  );
}

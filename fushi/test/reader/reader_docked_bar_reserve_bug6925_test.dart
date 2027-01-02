import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/reader/reader_chrome_floating.dart';
import 'package:fushi/src/reader/reader_status_footer.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/driven_reader_page.dart';

/// BUG-6925（反馈 Iyvz3SsMzv）：工具栏样式选「贴边」，正文底部几行被整宽的栏盖住。
///
/// 根因：占不占位置只看「悬浮控制栏」开关（默认开），没看栏是不是真的悬浮样式。这里真的
/// 挂起阅读器页，读它下发给正文 WebView 的 chrome 预留（`setChromeInsets`）——三种阅读
/// 模式的引擎都用这一组数排版。
void main() {
  test('占不占位置由栏的样式决定，「悬浮控制栏」只管悬浮样式', () {
    bool floats(String style, {required bool pref}) =>
        readerBarsFloatOverText(toolbarStyle: style, floatOverText: pref);
    expect(floats('floating', pref: true), isTrue);
    expect(floats('floating', pref: false), isFalse);
    expect(floats('docked', pref: true), isFalse);
    expect(floats('docked', pref: false), isFalse);
  });

  // 最近一次下发的 `fushiReader.setChromeInsets(top, bottom, left, right)`。
  ({double top, double bottom}) lastInsets(DrivenReaderPage reader) {
    const String call = 'setChromeInsets(';
    final List<double> args = reader.evaluated
        .lastWhere((String js) => js.contains(call))
        .split(call)
        .last
        .split(')')
        .first
        .split(',')
        .take(4)
        .map(double.parse)
        .toList();
    return (top: args[0], bottom: args[1]);
  }

  Future<DrivenReaderPage> open(
    WidgetTester tester, {
    required ReaderViewMode mode,
    required String style,
    required bool floatPref,
  }) async {
    final DrivenReaderPage reader = await DrivenReaderPage.pump(
      tester,
      viewMode: mode,
      seed: (FushiDatabase db, PreferencesRepository prefs) =>
          prefs.setReaderToolbarStyle(style),
    );
    if (ReaderFushiSource.instance.tapEmptyToHideChrome != floatPref) {
      await tester.runAsync(
        () => ReaderFushiSource.readerSettings!.toggleTapEmptyToHideChrome(),
      );
    }
    await reader.completeRestore();
    return reader;
  }

  for (final ReaderViewMode mode in ReaderViewMode.values) {
    testWidgets('${mode.storedName}：贴边栏给正文留位置，收起后把位置还给正文', (
      WidgetTester tester,
    ) async {
      final DrivenReaderPage reader = await open(
        tester,
        mode: mode,
        style: 'docked',
        floatPref: true,
      );
      final ({double top, double bottom}) shown = lastInsets(reader);
      expect(shown.top, greaterThanOrEqualTo(48), reason: '整宽顶栏占的高度');
      expect(shown.bottom, greaterThan(0));

      // 收起：点状态行（与点正文空白同一个入口 _toggleControlBar）。
      tester
          .widget<ReaderStatusFooter>(find.byType(ReaderStatusFooter))
          .onTap!();
      await reader.settle();
      final ({double top, double bottom}) hidden = lastInsets(reader);
      expect(hidden.top, lessThan(shown.top), reason: '收起后顶栏的位置还给正文');
      expect(
        reader.evaluated.lastWhere(
          (String js) => js.contains('setChromeInsets('),
        ),
        endsWith(', true)'),
      );

      tester
          .widget<ReaderStatusFooter>(find.byType(ReaderStatusFooter))
          .onTap!();
      await reader.settle();
      expect(lastInsets(reader), shown);
      await reader.close();
    });
  }

  testWidgets('贴边样式下「悬浮控制栏」开着关着，留的位置一样', (WidgetTester tester) async {
    final List<({double top, double bottom})> seen =
        <({double top, double bottom})>[];
    for (final bool pref in <bool>[true, false]) {
      final DrivenReaderPage reader = await open(
        tester,
        mode: ReaderViewMode.paginated,
        style: 'docked',
        floatPref: pref,
      );
      seen.add(lastInsets(reader));
      await reader.close();
    }
    expect(seen.first, seen.last);
  });

  testWidgets('悬浮样式照旧：开关开着不占位置，关掉才占', (WidgetTester tester) async {
    final DrivenReaderPage floating = await open(
      tester,
      mode: ReaderViewMode.paginated,
      style: 'floating',
      floatPref: true,
    );
    expect(lastInsets(floating).top, 0);
    await floating.close();
    final DrivenReaderPage squeezed = await open(
      tester,
      mode: ReaderViewMode.paginated,
      style: 'floating',
      floatPref: false,
    );
    expect(lastInsets(squeezed).top, greaterThan(0));
    await squeezed.close();
  });
}

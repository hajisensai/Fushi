import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_due_eta.dart';

void main() {
  // 切语言会通知界面层（slang 的 provider 状态），要先有绑定。
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('minutes round up, at least one; hours from 100 minutes', () {
    expect(formatSrsDueEta(Duration.zero), (short: '1m', long: '~1 min'));
    expect(formatSrsDueEta(const Duration(minutes: 11, seconds: 1)), (
      short: '12m',
      long: '~12 min',
    ));
    expect(formatSrsDueEta(const Duration(minutes: 99)), (
      short: '99m',
      long: '~99 min',
    ));
    expect(formatSrsDueEta(const Duration(minutes: 165)), (
      short: '2h45',
      long: '~2 h 45 min',
    ));
    expect(formatSrsDueEta(const Duration(minutes: 125)), (
      short: '2h05',
      long: '~2 h 5 min',
    ));
    // 10 小时起短写法只写小时（1×1 放得下）。
    expect(formatSrsDueEta(const Duration(hours: 12, minutes: 7)).short, '12h');
  });
}

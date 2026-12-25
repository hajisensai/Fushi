import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 放送日历与「今日放送」共用的日期文案，跟随界面语言。日期符号表是异步装载的：
/// 就绪前退回 ISO 日期，页面在 [ensureAiringDateSymbols] 完成后重建一次。
Future<void>? _symbols;
bool _symbolsReady = false;

Future<void> ensureAiringDateSymbols() =>
    _symbols ??= initializeDateFormatting().then((_) => _symbolsReady = true);

String _format(DateTime day, DateFormat Function(String? locale) pattern) {
  if (!_symbolsReady) return FushiTimeFormat.dayKey(day);
  try {
    return pattern(LocaleSettings.currentLocale.languageTag).format(day);
  } on ArgumentError {
    // 界面语言没有对应的日期符号表。
    return pattern(null).format(day);
  }
}

/// 「周五」。
String airingWeekdayLabel(DateTime day) =>
    _format(day, (String? locale) => DateFormat.E(locale));

/// 手机日条上的一个字（「五」/「F」）。
String airingWeekdayNarrowLabel(DateTime day) => _symbolsReady
    ? _format(day, (String? locale) => DateFormat('EEEEE', locale))
    : '';

/// 「12月21日 – 12月27日」。
String airingWeekRangeLabel(DateTime weekStart) {
  final DateTime end = DateTime(
    weekStart.year,
    weekStart.month,
    weekStart.day + 6,
  );
  String label(DateTime day) =>
      _format(day, (String? locale) => DateFormat.MMMd(locale));
  return '${label(weekStart)} – ${label(end)}';
}

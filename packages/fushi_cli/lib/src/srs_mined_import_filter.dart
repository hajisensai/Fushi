/// 制卡历史导入复习（`srs import-mined` / `POST /api/admin/srs/import-mined`）的
/// 筛选参数规范化与校验——CLI 与 app 路由共用这唯一一份实现。
library;

/// 制卡历史来源的值域（与 `SentenceSourceKind.dbValue` 逐项一致，由对齐测试守住）。
const List<String> kSrsMinedImportSources = <String>[
  'book',
  'video',
  'audiobook',
  'lyrics',
  'game',
  'manga',
  'music',
  'web',
];

const Set<String> _kSourceSet = <String>{
  'book',
  'video',
  'audiobook',
  'lyrics',
  'game',
  'manga',
  'music',
  'web',
};

const Map<String, Map<String, String>> _kRegionScripts =
    <String, Map<String, String>>{
      'zh': <String, String>{
        'CN': 'Hans',
        'SG': 'Hans',
        'MY': 'Hans',
        'TW': 'Hant',
        'HK': 'Hant',
        'MO': 'Hant',
      },
    };

final RegExp _dateOnlyPattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
final RegExp _isoDateTimePattern = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,6}))?)?(Z|z|[+-]\d{2}:?\d{2})?$',
);

/// 把语言筛选标签归一成 `primary` 或 `primary-Script`（与 `resolveStudyGoalLanguage`
/// 同规则：`ja-JP` → `ja`、`zh_TW` → `zh-Hant`、`zh-Hans` → `zh-Hans`、`zh` → `zh`）。
///
/// 空串、`und` 或非合法 BCP-47 形态返回 null（调用方应明确报错，不静默放行）。
String? normalizeSrsMinedImportLanguageTag(String? raw) {
  final String trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  final List<String> parts = trimmed.replaceAll('_', '-').split('-');
  if (parts.any((String part) => part.isEmpty)) return null;

  final String primary = parts.first.toLowerCase();
  if (primary.length < 2 ||
      primary.length > 8 ||
      primary == 'und' ||
      !_isAllAlpha(primary)) {
    return null;
  }

  String? script;
  String? region;
  for (final String part in parts.skip(1)) {
    if (part.length > 8 || !_isAllAlphaNum(part)) return null;
    if (part.length == 4 && script == null && _isAllAlpha(part)) {
      script = part[0].toUpperCase() + part.substring(1).toLowerCase();
    } else if (region == null &&
        ((part.length == 2 && _isAllAlpha(part)) ||
            (part.length == 3 && _isAllDigits(part)))) {
      region = part.toUpperCase();
    }
  }
  script ??= _kRegionScripts[primary]?[region];
  return script == null ? primary : '$primary-$script';
}

/// 校验并去重（保序）语言筛选列表；任一项无效即抛 [FormatException]。
List<String> normalizeSrsMinedImportLanguages(
  Iterable<String> rawValues, {
  required String name,
}) {
  final List<String> out = <String>[];
  final Set<String> seen = <String>{};
  for (final String raw in rawValues) {
    final String? normalized = normalizeSrsMinedImportLanguageTag(raw);
    if (normalized == null) {
      throw FormatException(
        '$name 包含无效的语言标签「$raw」（请使用 BCP-47 标签，如 ja、en、zh、zh-Hans）',
      );
    }
    if (seen.add(normalized)) out.add(normalized);
  }
  return out;
}

/// 校验并去重（保序）来源筛选列表；任一项不在 [kSrsMinedImportSources] 即抛 [FormatException]。
List<String> normalizeSrsMinedImportSources(
  Iterable<String> rawValues, {
  required String name,
}) {
  final List<String> out = <String>[];
  final Set<String> seen = <String>{};
  for (final String raw in rawValues) {
    final String trimmed = raw.trim();
    if (!_kSourceSet.contains(trimmed)) {
      throw FormatException(
        '$name 包含无效的来源「$raw」（可选：${kSrsMinedImportSources.join('、')}）',
      );
    }
    if (seen.add(trimmed)) out.add(trimmed);
  }
  return out;
}

/// 解析单个起止时间边界为 Unix 毫秒时间戳（含边界）。
///
/// 支持：
/// - 非负 `int`（Unix 毫秒时间戳）；
/// - `YYYY-MM-DD`（本地日：`isEnd=false` 为当日 `00:00:00.000`，`isEnd=true` 为当日
///   `23:59:59.999`）；
/// - ISO-8601 日期时间（如 `2026-09-01T12:00:00Z`、`2026-09-01T12:00:00+08:00` 或本地
///   `2026-09-01T12:00:00`）。
///
/// 任意非法格式、不存在的日历日（如 `2026-02-30`）或负时间戳抛 [FormatException]。
int parseSrsMinedImportTimeBound(
  Object? raw, {
  required bool isEnd,
  required String name,
}) {
  if (raw is int) {
    if (raw < 0) {
      throw FormatException('$name 毫秒时间戳不能为负：$raw');
    }
    return raw;
  }
  if (raw is! String) {
    throw FormatException('$name 必须是 YYYY-MM-DD、ISO-8601 时间字符串或非负毫秒时间戳');
  }
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw FormatException('$name 不能为空');
  }

  final RegExpMatch? dateMatch = _dateOnlyPattern.firstMatch(trimmed);
  if (dateMatch != null) {
    final int year = int.parse(dateMatch[1]!);
    final int month = int.parse(dateMatch[2]!);
    final int day = int.parse(dateMatch[3]!);
    _assertValidCalendarDate(year, month, day, raw: trimmed, name: name);
    final int ms = isEnd
        ? DateTime(year, month, day + 1).millisecondsSinceEpoch - 1
        : DateTime(year, month, day).millisecondsSinceEpoch;
    if (ms < 0) {
      throw FormatException('$name 时间早于 1970-01-01：$trimmed');
    }
    return ms;
  }

  final RegExpMatch? dtMatch = _isoDateTimePattern.firstMatch(trimmed);
  if (dtMatch != null) {
    final int year = int.parse(dtMatch[1]!);
    final int month = int.parse(dtMatch[2]!);
    final int day = int.parse(dtMatch[3]!);
    final int hour = int.parse(dtMatch[4]!);
    final int minute = int.parse(dtMatch[5]!);
    final int second = dtMatch[6] == null ? 0 : int.parse(dtMatch[6]!);
    final int millisecond = dtMatch[7] == null
        ? 0
        : int.parse(dtMatch[7]!.padRight(3, '0').substring(0, 3));
    _assertValidCalendarDate(year, month, day, raw: trimmed, name: name);
    if (hour > 23 || minute > 59 || second > 59) {
      throw FormatException('$name 时间字段越界「$trimmed」');
    }
    final String? tz = dtMatch[8];
    final int ms;
    if (tz == null) {
      ms = DateTime(
        year,
        month,
        day,
        hour,
        minute,
        second,
        millisecond,
      ).millisecondsSinceEpoch;
    } else if (tz == 'Z' || tz == 'z') {
      ms = DateTime.utc(
        year,
        month,
        day,
        hour,
        minute,
        second,
        millisecond,
      ).millisecondsSinceEpoch;
    } else {
      final int sign = tz[0] == '+' ? 1 : -1;
      final String digits = tz.substring(1).replaceAll(':', '');
      final int tzHour = int.parse(digits.substring(0, 2));
      final int tzMin = int.parse(digits.substring(2, 4));
      if (tzHour > 23 || tzMin > 59) {
        throw FormatException('$name 时区偏移无效「$trimmed」');
      }
      final int offsetMs = sign * (tzHour * 60 + tzMin) * 60 * 1000;
      ms =
          DateTime.utc(
            year,
            month,
            day,
            hour,
            minute,
            second,
            millisecond,
          ).millisecondsSinceEpoch -
          offsetMs;
    }
    if (ms < 0) {
      throw FormatException('$name 时间早于 1970-01-01：$trimmed');
    }
    return ms;
  }

  throw FormatException(
    '$name 格式无效「$trimmed」，请使用 YYYY-MM-DD 或 ISO-8601 时间（如 2026-09-01、2026-09-01T12:00:00Z）',
  );
}

/// 解析起止时间区间并校验 `since <= until`。
({int? sinceMs, int? untilMs}) parseSrsMinedImportTimeRange({
  Object? since,
  Object? until,
  String sinceName = 'since',
  String untilName = 'until',
}) {
  final int? sinceMs = since == null
      ? null
      : parseSrsMinedImportTimeBound(since, isEnd: false, name: sinceName);
  final int? untilMs = until == null
      ? null
      : parseSrsMinedImportTimeBound(until, isEnd: true, name: untilName);
  if (sinceMs != null && untilMs != null && sinceMs > untilMs) {
    throw FormatException('时间范围无效：$sinceName 晚于 $untilName');
  }
  return (sinceMs: sinceMs, untilMs: untilMs);
}

void _assertValidCalendarDate(
  int year,
  int month,
  int day, {
  required String raw,
  required String name,
}) {
  if (month < 1 || month > 12 || day < 1 || day > 31) {
    throw FormatException('$name 日期无效「$raw」');
  }
  final DateTime check = DateTime.utc(year, month, day);
  if (check.year != year || check.month != month || check.day != day) {
    throw FormatException('$name 日期不存在「$raw」');
  }
}

bool _isAllAlpha(String s) {
  for (int i = 0; i < s.length; i++) {
    final int c = s.codeUnitAt(i);
    if (!((c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A))) return false;
  }
  return s.isNotEmpty;
}

bool _isAllDigits(String s) {
  for (int i = 0; i < s.length; i++) {
    final int c = s.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) return false;
  }
  return s.isNotEmpty;
}

bool _isAllAlphaNum(String s) {
  for (int i = 0; i < s.length; i++) {
    final int c = s.codeUnitAt(i);
    final bool ok =
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A);
    if (!ok) return false;
  }
  return s.isNotEmpty;
}

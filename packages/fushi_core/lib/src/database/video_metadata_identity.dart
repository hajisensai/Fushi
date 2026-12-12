import 'package:drift/drift.dart';

/// 视频元数据身份（`metadata_provider` / `external_id` 一对，下载任务、订阅、发现条目
/// 共用）的**唯一**规范化口径。
///
/// 口径刻意取 SQLite 能逐字表达的那一种，让「按身份查库」与「在 Dart 里判同一身份」
/// 是同一个函数（BUG-5873）：
///
/// * [videoIdentityTrim] ≡ SQLite `trim(x)`：只去首尾 U+0020 空格（`\t`、NBSP 等不去）；
/// * [videoIdentityFold] ≡ SQLite `lower(trim(x))`：再把 ASCII `A`–`Z` 转小写（非 ASCII
///   字母原样保留）。
///
/// 按身份找下载任务的 v184 表达式索引 `idx_video_download_jobs_metadata_identity`
/// 建在 `lower(trim(…))` 上，查询用 [videoIdentityFoldSql] 发出同一表达式；所以库里
/// 筛出的行与「Dart 里 [videoIdentityFold] 两边相等」的行**完全相同**，不是近似候选。
/// Dart 的 `String.trim()` / `toLowerCase()` 认全部 Unicode 空白与字母，跟 SQLite 不是
/// 同一个函数，身份比较一律不许直接用它们（`video_metadata_identity_test.dart` 拿 SQLite
/// 逐字对照这两个函数，改了口径就红）。
String videoIdentityTrim(String raw) {
  int start = 0;
  int end = raw.length;
  while (start < end && raw.codeUnitAt(start) == 0x20) {
    start++;
  }
  while (end > start && raw.codeUnitAt(end - 1) == 0x20) {
    end--;
  }
  return raw.substring(start, end);
}

/// [videoIdentityTrim] 后只把 ASCII 大写字母转小写；≡ SQLite `lower(trim(x))`。
String videoIdentityFold(String raw) {
  final String trimmed = videoIdentityTrim(raw);
  final List<int> units = trimmed.codeUnits;
  bool changed = false;
  final List<int> out = List<int>.of(units, growable: false);
  for (int i = 0; i < out.length; i++) {
    final int c = out[i];
    if (c >= 0x41 && c <= 0x5A) {
      out[i] = c + 0x20;
      changed = true;
    }
  }
  return changed ? String.fromCharCodes(out) : trimmed;
}

/// [videoIdentityFold] 的 SQL 表达式（`lower(trim(column))`），与 v184 身份索引的
/// 表达式逐字相同；按身份查库只经它拼条件。
Expression<String> videoIdentityFoldSql(Expression<String> column) =>
    column.trim().lower();

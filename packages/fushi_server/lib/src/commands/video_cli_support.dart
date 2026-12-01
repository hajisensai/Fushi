/// `subs` / `video` 两个命令模块共用的时间参数解析与格式化。
///
/// 输出通道、`--json` 与退出码不在这里：全部 CLI 命令共用 fushi_cli 的 cli_output.dart 一份。
library;

/// 解析时间参数：`90` / `90.5`（秒）、`1:30`、`01:02:03.250`、`1500ms`。返回毫秒；
/// 解不出返回 null。
int? parseClockArgToMs(String raw) {
  final String value = raw.trim();
  if (value.isEmpty) return null;
  if (value.endsWith('ms')) {
    final int? ms = int.tryParse(value.substring(0, value.length - 2).trim());
    return ms == null || ms < 0 ? null : ms;
  }
  final List<String> parts = value.split(':');
  if (parts.length > 3) return null;
  double total = 0;
  for (int i = 0; i < parts.length; i++) {
    final String part = parts[i];
    // 只有最后一段允许小数；中间段必须是非负整数且 < 60（首段不限）。
    final double? number = i == parts.length - 1
        ? double.tryParse(part)
        : int.tryParse(part)?.toDouble();
    if (number == null || number < 0 || number.isNaN || number.isInfinite) {
      return null;
    }
    if (i > 0 && number >= 60) return null;
    total = total * 60 + number;
  }
  return (total * 1000).round();
}

/// 毫秒 → `HH:MM:SS.mmm`（人读输出用）。
String formatClockMs(int ms) {
  final Duration d = Duration(milliseconds: ms);
  final String hh = d.inHours.toString().padLeft(2, '0');
  final String mm = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final String ss = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  final String mmm = d.inMilliseconds
      .remainder(1000)
      .toString()
      .padLeft(3, '0');
  return '$hh:$mm:$ss.$mmm';
}

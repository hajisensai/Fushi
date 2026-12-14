/// 设置项控制通道（`fushi_cli config get/set`）读写自绘行时共用的值写法。
library;

/// 布尔写法的唯一一张表：true/false/1/0/on/off/yes/no（不分大小写、去首尾空白）。
/// 不认识的返回 null。值写入（`config set`）与动作开关参数（`config run --arg`）都经它。
bool? tryParseSettingsCliBool(String raw) => switch (raw.trim().toLowerCase()) {
  'true' || '1' || 'on' || 'yes' => true,
  'false' || '0' || 'off' || 'no' => false,
  _ => null,
};

/// 动作的可选开关参数（`SettingsCliParam` 声明为 `required: false` 的布尔参数，如
/// `wait`、`dry_run`）：缺省 false，写法见 [tryParseSettingsCliBool]，不认识的值抛
/// [FormatException]（控制通道映射成 400）——不手写 `== 'true'`，否则 `1` / `yes`
/// 会被静默当成 false。
bool settingsCliFlag(Map<String, String> args, String name) {
  final String? raw = args[name];
  if (raw == null) return false;
  return tryParseSettingsCliBool(raw) ??
      (throw FormatException('$name 必须是布尔（true / false），收到「$raw」'));
}

/// 「跟随主题」的写法（颜色行）。
const String kSettingsCliFollowTheme = 'theme';

/// 颜色写法：`#AARRGGBB` / `#RRGGBB`（不带 alpha 视为不透明）/ `0xAARRGGBB`。
/// 不合法抛 [FormatException]。
int parseSettingsCliColor(String raw) {
  String text = raw.trim();
  if (text.startsWith('#')) {
    text = text.substring(1);
  } else if (text.toLowerCase().startsWith('0x')) {
    text = text.substring(2);
  }
  if (!RegExp(r'^[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$').hasMatch(text)) {
    throw FormatException('颜色写成 #RRGGBB 或 #AARRGGBB，收到「$raw」');
  }
  final int value = int.parse(text, radix: 16);
  return text.length == 6 ? 0xFF000000 | value : value;
}

/// 颜色的展示 / 回写形式：`#AARRGGBB`（大写）。
String formatSettingsCliColor(int argb) =>
    '#${(argb & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0').toUpperCase()}';

import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart';

/// 内容语言选择器（[showContentLanguagePicker]）选出的值在控制通道上的写法：
/// 「外观 › 默认内容语言」「查词 › 查词输入法语言」两行的 [SettingsCliValue]、
/// 以及条目级内容语言（`library.content_language.cli.item`）共用这一份。
///
/// 写法：[kCtlContentLanguageUnset] = 未设置，其余是选择器清单里的 BCP-47 标签
/// （大小写不敏感）。
const String kCtlContentLanguageUnset = 'none';

/// 可写的取值：[kCtlContentLanguageUnset] + 选择器的全部 BCP-47 标签。
List<String> ctlContentLanguageOptions() => <String>[
  kCtlContentLanguageUnset,
  for (final ({String? tag, String label}) option in kContentLanguageOptions)
    if (option.tag != null) option.tag!,
];

/// CLI 写法 → 偏好值（空串 = 未设置）。不在选择器清单里的抛 [ArgumentError]。
String parseCtlContentLanguage(String raw) {
  final String value = raw.trim();
  if (value.isEmpty || value.toLowerCase() == kCtlContentLanguageUnset) {
    return '';
  }
  for (final String option in ctlContentLanguageOptions()) {
    if (option.toLowerCase() == value.toLowerCase()) return option;
  }
  throw ArgumentError(
    '不认识的内容语言「$raw」；可选：${ctlContentLanguageOptions().join(' / ')}',
  );
}

/// 偏好值（空串 = 未设置）→ CLI 写法。
String ctlContentLanguageShown(String stored) =>
    stored.isEmpty ? kCtlContentLanguageUnset : stored;

/// 「点开内容语言选择器选一个值」的行在控制通道上的读写。[write] 收的是偏好值
/// （空串 = 未设置），与该行选择器 `onSelected` 调的是同一个函数——值只在拥有它的
/// 那一行上声明一次。
SettingsCliValue contentLanguageCliValue({
  required String Function(SettingsContext context) read,
  required Future<void> Function(SettingsContext context, String tag) write,
}) => SettingsCliValue(
  read: (SettingsContext c) => ctlContentLanguageShown(read(c)),
  // async：写法不合法时以失败的 Future 报出（与其它 write 同一契约），不同步抛。
  write: (SettingsContext c, String raw) async =>
      write(c, parseCtlContentLanguage(raw)),
  help:
      '${ctlContentLanguageOptions().join(' / ')}'
      '（$kCtlContentLanguageUnset = 未设置）',
  options: (SettingsContext _) => ctlContentLanguageOptions(),
);

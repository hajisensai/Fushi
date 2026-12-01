import 'package:fushi/src/utils/components/content_language_picker.dart';

/// 内容语言选择器（[showContentLanguagePicker]）选出的值在控制通道上的写法：
/// 「外观 › 默认内容语言」「查词 › 查词输入法语言」两行（经 [ctlContentLanguageCodec]）、
/// 以及条目级内容语言（`library.content_language.cli.item`）共用这一份。
///
/// 本文件只有写法本身，不 import 设置 schema 的类型：`settings_destination.dart` 经
/// `SettingsContext` 连到 AppModel，写法文件被那些控制通道 / 设置页 import，反向连过去
/// 会把它拖进 AppModel 的大 import 环（`import_cycle_guard_test.dart`）。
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

/// 「点开内容语言选择器选一个值」的行在控制通道上的写法（`SettingsCliValue.coded` 的
/// `codec`，记录形状即 `SettingsCliCodec`）。行的读写只交偏好值（空串 = 未设置），
/// 与该行选择器 `onSelected` 调的是同一个函数——值只在拥有它的那一行上声明一次。
final ({
  String Function(String stored) show,
  String Function(String raw) parse,
  List<String> Function() options,
  String help,
})
ctlContentLanguageCodec = (
  show: ctlContentLanguageShown,
  parse: parseCtlContentLanguage,
  options: ctlContentLanguageOptions,
  help:
      '${ctlContentLanguageOptions().join(' / ')}'
      '（$kCtlContentLanguageUnset = 未设置）',
);

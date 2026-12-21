/// 词典该显示给用户看的名字：改过名用改的（去掉首尾空白），否则用真名。
///
/// [Dictionary.effectiveDisplayName] 就是它；手头只有 DB 行、没有 [Dictionary] 对象的零 Flutter
/// 宿主（无头服务端）也走这一条，两边的显示名不会各写一份。
library;

String dictionaryDisplayName(String name, String? displayName) {
  final String trimmed = displayName?.trim() ?? '';
  return trimmed.isNotEmpty ? trimmed : name;
}

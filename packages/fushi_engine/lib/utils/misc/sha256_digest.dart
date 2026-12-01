/// SHA-256 摘要串的唯一规范化入口。
///
/// GitHub release 资产的 `digest`（`sha256:<hex>`）、更新清单的 `sha256`、下载
/// 元数据里记的摘要、各类资源清单的 `sha256` 字段，统一按这里的口径读：去空白、
/// 转小写、剥掉可选的 `sha256:` 前缀，必须恰好 64 位十六进制，否则视为没有摘要。
/// app 的自更新、`fushi_server` 的自更新与推荐包下载都走这一份，不再各写正则。
library;

final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

/// [value] 是不是已规范化的 SHA-256 十六进制串（64 位小写 hex）。
bool isSha256Hex(String value) => _sha256Hex.hasMatch(value);

/// `sha256:<hex>` / `<hex>`（大小写、首尾空白不限）→ 64 位小写 hex；不是字符串
/// 或不是合法 SHA-256 → null。
String? normalizeSha256Digest(Object? raw) {
  if (raw is! String) return null;
  String value = raw.trim().toLowerCase();
  if (value.startsWith('sha256:')) value = value.substring('sha256:'.length);
  return isSha256Hex(value) ? value : null;
}

/// SHA-256 摘要串的唯一判据与规范化入口（全仓单一来源）。
///
/// GitHub release 资产的 `digest`（`sha256:<hex>`）、更新清单的 `sha256`、下载
/// 元数据里记的摘要、各类资源清单 / 指纹 / 配对身份 / 种子 v2 info hash 的 64 位
/// hex，统一按这里的口径读：去空白、转小写、剥掉可选的 `sha256:` 前缀，必须恰好
/// 64 位十六进制，否则视为没有摘要。需要把摘要嵌进更大模式（文件名、注释标记、与
/// 其它 id 并列）的地方拼 [kSha256HexPattern]，不再各写 `[0-9a-f]{64}`
/// （`fushi/test/utils/misc/update_stack_single_source_guard_test.dart` 守着）。
///
/// 放在 `fushi_core`：零依赖的最底层包，app / 引擎 / 服务端 / Anki 包都能直接用。
library;

/// 64 位小写十六进制（不带锚点）的正则片段。独立校验一律用 [isSha256Hex]；只有要把
/// 摘要嵌进更大正则时才拼这个片段。
const String kSha256HexPattern = '[0-9a-f]{64}';

final RegExp _sha256Hex = RegExp('^$kSha256HexPattern\$');

/// [value] 是不是已规范化的 SHA-256 十六进制串（64 位小写 hex，不容忍空白 / 大写）。
bool isSha256Hex(String value) => _sha256Hex.hasMatch(value);

/// `sha256:<hex>` / `<hex>`（大小写、首尾空白不限）→ 64 位小写 hex；不是字符串
/// 或不是合法 SHA-256 → null。
String? normalizeSha256Digest(Object? raw) {
  if (raw is! String) return null;
  String value = raw.trim().toLowerCase();
  if (value.startsWith('sha256:')) value = value.substring('sha256:'.length);
  return isSha256Hex(value) ? value : null;
}

/// 证书 SHA-256 指纹的归一化（唯一实现）。
///
/// 指纹在仓里有两种写法（`aa:bb:..` 与裸 hex、大小写不一、可能夹空白），比对前一律经
/// [normalizeCertFingerprint]。钉扎层（fushi_engine `fushi_pinning_http.dart`）与 v185 配对
/// 列表迁移（按指纹认领 hostId）共用这一份，两处口径不会漂开（BUG-1557 的同类问题）。
library;

final RegExp _whitespace = RegExp(r'\s');

/// 去冒号、去空白、转小写。
String normalizeCertFingerprint(String fp) =>
    fp.replaceAll(':', '').replaceAll(_whitespace, '').toLowerCase();

/// 两个指纹串是否指同一张证书（归一化后相等）。
bool certFingerprintEquals(String a, String b) =>
    normalizeCertFingerprint(a) == normalizeCertFingerprint(b);

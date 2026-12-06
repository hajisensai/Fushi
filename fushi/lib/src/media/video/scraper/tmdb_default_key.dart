// 「这次 TMDB 请求用哪把 key」的取值规则：用户自填优先，其次内置。全部输入就是用户
// 偏好键 [kVideoScraperTmdbApiKeyPref]（定义在引擎 `media_pref_keys.dart`，服务端刮削
// 装配也读它）与内置 key [kBuiltinTmdbApiKey]，所以两者都从这里再导出——分散在 UI
// 文件里会让人以为改弹窗就能改取值规则。
//
// 内置 key 的真值在**不入库**的 tmdb_secret.dart（模板 tmdb_secret.example.dart，
// 缺文件时 fushi/tool/gen_i18n.dart 从模板生成，CI 由 provide-baked-secrets 写入）。
// 本文件只放规则，入库。
import 'package:fushi/src/media/video/scraper/tmdb_secret.dart';

export 'package:fushi/src/media/video/scraper/tmdb_secret.dart'
    show kBuiltinTmdbApiKey;
export 'package:fushi_engine/media/media_pref_keys.dart'
    show kVideoScraperTmdbApiKeyPref;

/// 解析实际生效的 TMDB key：**用户自填优先，其次内置**。
///
/// 两者皆空 → 返回空串，调用方据此判定「TMDB 未配置」并跳过该源。返回空串是**正常
/// 降级路径不是错误**：fresh clone / fork 构建本就没有内置 key。
String resolveTmdbApiKey(String userKey) {
  final String trimmed = userKey.trim();
  return trimmed.isEmpty ? kBuiltinTmdbApiKey.trim() : trimmed;
}

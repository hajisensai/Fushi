/// 漫画 OCR 的引擎偏好与能力判定。引擎身份本身（wire 名、逐页缓存口径）只在
/// fushi_engine 的 [MangaOcrEngineId] 登记一次，这里的偏好从它派生。
library;

import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';

export 'package:fushi_engine/ocr/manga_ocr_engine_id.dart'
    show MangaOcrEngineId;

/// 用户的引擎偏好：`auto` 或点名一个引擎。偏好值（`manga_ocr_engine_preference`，冻结）
/// 就是被点名引擎的 [MangaOcrEngineId.wireName]，`auto` 存 `'auto'`。
enum MangaOcrEnginePreference {
  auto(null),
  localOnnx(MangaOcrEngineId.localOnnx),
  systemOcr(MangaOcrEngineId.systemOcr),
  googleLens(MangaOcrEngineId.googleLens),
  externalMokuro(MangaOcrEngineId.externalMokuro),
  pairedHost(MangaOcrEngineId.pairedHost);

  const MangaOcrEnginePreference(this.explicitEngine);

  /// 点名的引擎；`auto` 为 null。
  final MangaOcrEngineId? explicitEngine;

  /// 偏好的存储值。
  String get key => explicitEngine?.wireName ?? 'auto';

  /// 点名 [engine] 的那一项。
  static MangaOcrEnginePreference of(MangaOcrEngineId engine) =>
      values.firstWhere(
        (MangaOcrEnginePreference preference) =>
            preference.explicitEngine == engine,
      );
}

/// 出厂默认引擎偏好——**唯一真相源**。
///
/// BUG-1780：这个默认值曾经有两份。偏好仓库读的是 `'google_lens'`，而设置区
/// `_readEnginePreference()` 在未注入 getter 时回退 `'auto'`。分叉的直接后果不是
/// 显示错乱，而是**守卫恒绿**：UI 测试不注 getter 就走 `auto`，`auto` 算「用得到
/// 本地模型」，于是「出厂默认引擎下模型下载入口整块消失」这个真实回归在测试里
/// 永远复现不出来，一路进了 develop。默认值这种东西只能有一处。
///
/// 2026-10-21 用户拍板：出厂默认从 Google Lens 改成本机逐列 CTC 模型
/// （`localOnnx`）——离线、不上传；模型未下载时走既有的「没有引擎」提示与下载入口。
const MangaOcrEnginePreference kDefaultMangaOcrEnginePreference =
    MangaOcrEnginePreference.localOnnx;

extension MangaOcrEnginePreferenceKey on MangaOcrEnginePreference {
  /// 存储值 → 偏好；不认识的值（旧版本 / 手改）按 `auto`。
  static MangaOcrEnginePreference fromKey(String raw) {
    final MangaOcrEngineId? engine = MangaOcrEngineId.fromWireName(raw);
    return engine == null
        ? MangaOcrEnginePreference.auto
        : MangaOcrEnginePreference.of(engine);
  }
}

class MangaOcrEngineCapability {
  const MangaOcrEngineCapability({
    required this.id,
    required this.supported,
    required this.ready,
    required this.requiresNetwork,
    required this.uploadsImages,
    required this.supportsIncremental,
    this.unavailableReason,
  });

  final MangaOcrEngineId id;
  final bool supported;
  final bool ready;
  final bool requiresNetwork;
  final bool uploadsImages;
  final bool supportsIncremental;
  final String? unavailableReason;

  bool get available => supported && ready;
}

/// Resolve automatic OCR without crossing the Google Lens privacy boundary.
///
/// `null` means either no OCR is needed ([hasExistingMetadata]) or no
/// privacy-safe engine is ready. Lens is intentionally absent from this list:
/// it can only be returned by an explicit preference.
MangaOcrEngineId? resolveMangaOcrEngine({
  required MangaOcrEnginePreference preference,
  required bool hasExistingMetadata,
  required Iterable<MangaOcrEngineCapability> capabilities,
}) {
  if (hasExistingMetadata) {
    return null;
  }
  final MangaOcrEngineId? explicit = preference.explicitEngine;
  if (explicit != null) {
    return explicit;
  }
  final Map<MangaOcrEngineId, MangaOcrEngineCapability> byId =
      <MangaOcrEngineId, MangaOcrEngineCapability>{
        for (final MangaOcrEngineCapability capability in capabilities)
          capability.id: capability,
      };
  // 回退顺序 = 质量优先、其次本机可用性。系统 OCR 排在本地模型之后（它识别
  // 竖排气泡明显更差），但排在外部 CLI 和远程主机之前（那两个要么只在桌面存在、
  // 要么要有另一台机器开着）。Lens 依旧刻意缺席：auto 的契约就是不自作主张上传。
  for (final MangaOcrEngineId candidate in const <MangaOcrEngineId>[
    MangaOcrEngineId.localOnnx,
    MangaOcrEngineId.systemOcr,
    MangaOcrEngineId.externalMokuro,
    MangaOcrEngineId.pairedHost,
  ]) {
    if (byId[candidate]?.available == true) {
      return candidate;
    }
  }
  return null;
}

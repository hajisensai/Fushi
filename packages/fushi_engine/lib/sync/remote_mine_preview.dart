/// 浏览器扩展「调整制卡」的「卡片字段」页：落卡前问主机这张卡有哪些字段、各填什么。
///
/// `POST /api/mine/preview`：与 `/api/mine` 同一份请求体（媒体可以不带）→
/// `{fields: [{name, value, generatedAtMining?, suggested?}]}`。只渲染、不落卡、不存媒体。
/// `fields` 为空列表 = 主机还没设好字段映射；为 null = 主机此刻答不出（卡在别的设备上建、复习库
/// 还没打开）。用户改过的值随后放进制卡请求的 `miningOverrides.fields`，只影响那一张卡。
///
/// 老主机没有这个端点（404），扩展据此说明要更新，例句照旧能改。
library;

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

const String kRemoteMinePreviewPath = '/api/mine/preview';

/// 可选能力：制卡 service 能在落卡前给出各字段的值时实现它。
abstract interface class FushiRemoteMinePreviewService {
  /// [payload] 这张卡此刻会落进哪一处，就按那一处的字段映射渲染；答不出时 null。
  Future<List<MinedFieldPreview>?> previewMine(ImmersionMinePayload payload);
}

/// `POST /api/mine/preview` 的响应体。`fields` 缺失 / 类型错抛 [FormatException]（调用方转 400）。
Future<Map<String, Object?>> buildRemoteMinePreviewResponse(
  Map<String, dynamic> body, {
  required FushiRemoteMinePreviewService preview,
}) async {
  final List<MinedFieldPreview>? fields = await preview.previewMine(
    ImmersionMinePayload.fromJson(body),
  );
  return <String, Object?>{
    'fields': fields
        ?.map((MinedFieldPreview f) => f.toJson())
        .toList(growable: false),
  };
}

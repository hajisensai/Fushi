import 'package:fushi/src/sync/sync_repository.dart';

/// 让本机成为互联 client（互联开着、配了一台 host）。互联通道的自动同步开关与分资产开关只在
/// 这时起作用（`interconnect_role.dart`，拍板台 review-interconnect-role-single-source）；测试
/// 要跑互联通道就先经它立起角色，不各自拼「总开关 + 配对列表」。
Future<void> becomeInterconnectClient(
  SyncRepository repo, {
  String hostUrl = 'https://192.168.1.7:8443',
}) async {
  await repo.setInterconnectEnabled(true);
  await repo.setFushiClientUrls(<FushiClientUrl>[FushiClientUrl(url: hostUrl)]);
}

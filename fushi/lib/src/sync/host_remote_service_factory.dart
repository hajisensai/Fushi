import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';

/// 替对端 / 浏览器扩展 / Yomitan API 查词、挖词、记历史的服务工厂（[SyncHostAssembly] 实现）。
///
/// 单独成叶子文件：`models/` 下的浏览器扩展域经它取三个工厂，而 `models/` 目录的闭包不许碰
/// AppModel（`import_cycle_guard_test`），装配体本身在大环里。
abstract interface class HostRemoteServiceFactory {
  /// 查词（本机词典，按请求方的过滤与简繁开关）。
  FushiRemoteLookupService createRemoteLookupService();

  /// 挖词（替对端落卡，遵守本机挖词目标）。
  FushiRemoteMiningService createRemoteMiningService();

  /// 查词历史（对端查过的词记进本机历史）。
  FushiRemoteHistoryService createRemoteHistoryService();
}

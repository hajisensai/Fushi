import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';

/// [PreferencesRepository] 上的 BT 站清单读写。BT 站是商店受限能力，模型与编码不进公共代码，
/// 所以它不是仓库类自己的成员。
extension BtSitePreferences on PreferencesRepository {
  /// 用户自己添加的 BT 站（资源搜索 / 订阅 / 发现页的 torrent 来源；设备本地，
  /// 地址可能带站点 passkey 故按凭据处理）。编码在引擎 `bt_site_config.dart`，
  /// 与无头服务端同一份。坏 JSON 记错误日志、按空表处理。
  List<BtSiteConfig> get btSites => readBtSiteConfigs(
    this,
    onDecodeError: (Object error, StackTrace stack) => ErrorLogService.instance
        .log('PreferencesRepository.btSites.decode', error, stack),
  );

  Future<void> setBtSites(Iterable<BtSiteConfig> sites) async {
    await writeBtSiteConfigs(this, sites);
    notifyPreferenceListeners();
  }
}

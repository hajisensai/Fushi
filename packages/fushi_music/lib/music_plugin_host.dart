/// 在本机安装并运行在线音源 / 追踪插件（JS 沙箱、包校验、凭据保险库、出站网络守卫）。
///
/// 商店受限实现：iOS 二进制不带它（`docs/agent/ios-store-split.md`），公共代码只用
/// `package:fushi_music/fushi_music.dart` 里的插件使用面（`src/plugin_client/`）。
library;

export 'src/plugin/plugin_ffi.dart';
export 'src/plugin/plugin_instance.dart';
export 'src/plugin/plugin_manager.dart';
export 'src/plugin/plugin_net_guard.dart';
export 'src/plugin/plugin_package_pack.dart';

import 'package:fushi/app_main.dart';
import 'package:fushi/popup_main.dart' as popup_entrypoint;
import 'package:fushi/second_screen_main.dart' as second_screen_entrypoint;
import 'package:fushi/src/restricted/full/install_restricted_features.dart';
import 'package:fushi/srs_write_host_main.dart' as srs_write_host_entrypoint;
import 'package:fushi_platform/fushi_channels.dart';

export 'package:fushi/app_main.dart';

/// 根库：iOS 以外全部平台。app 主体在 `app_main.dart`；这里只多做一件事——把商店受限能力
/// 的实现装进登记槽（[installRestrictedFeatures]）。iOS 的根库是 `main_ios.dart`，它不
/// import 这些实现，所以它们不进 iOS 二进制（`docs/agent/ios-store-split.md`）。
void main([List<String> args = const <String>[]]) {
  // 本 isolate 跑在哪个 Android 引擎上：清单派生的 isSupported 按它回答。
  declareFushiAndroidEngine(FushiAndroidEngine.main);
  installRestrictedFeatures();
  runFushiApp(args);
}

@pragma('vm:entry-point')
void popupMain() {
  popup_entrypoint.popupMain();
}

/// The panel on a second display (Android `SecondScreenActivity`): the
/// companion or the game stream's lookup panel. Engines resolve entry points
/// in the root library, so it is forwarded from here like [popupMain].
@pragma('vm:entry-point')
void secondScreenMain() {
  second_screen_entrypoint.secondScreenMain();
}

/// Android 主进程里主界面不在时、替辅助进程（`:popup` / 第二块屏）执行复习写入的无界面引擎（BUG-5542，原生
/// `SrsWriteRelay` 拉起）。同上，入口要在根库里。
@pragma('vm:entry-point')
void srsWriteHostMain() {
  srs_write_host_entrypoint.srsWriteHostMain();
}

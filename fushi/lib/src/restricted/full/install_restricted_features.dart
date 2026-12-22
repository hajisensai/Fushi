import 'package:fushi/src/restricted/full/discovery_install.dart';
import 'package:fushi/src/restricted/full/video_acquisition_install.dart';

/// 把全部商店受限能力的实现装进登记槽。
///
/// 每个域一个安装函数、各占一个文件；公共代码不许 import 本目录（守卫
/// `test/build/ios_import_graph_guard_test.dart`）。幂等。
void installRestrictedFeatures() {
  installDiscoveryFeature();
  installVideoAcquisitionFeature();
}

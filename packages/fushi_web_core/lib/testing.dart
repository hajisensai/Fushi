/// 测试 / harness 专用：在仓库里找回归向量目录。原生库本身由加载器在测试宿主下从本仓 prebuilt 找
/// （`NativeLibraryLoader`），不需要测试另设路径。
/// 生产代码不要 import。
library;

export 'src/testing/locate_dev_library.dart';

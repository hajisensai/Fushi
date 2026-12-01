// fushi_compute 的 spec 与真实库：缺库抛带原因的统一错误；真实库 ABI 版本对得上。候选顺序等加载规则
// 在 fushi_ffi_view 的 native_library_test.dart 里测一次。
//
// fushi_compute 是硬依赖：真实库那组**不 skip**，库找不到直接失败。库定位：环境变量
// FUSHI_COMPUTE_LIB，缺省由加载器在测试宿主下向上找本仓
// native/fushi_compute/prebuilt/<平台>/（先跑对应平台的 build_* 脚本）。
@TestOn('vm')
library;

import 'package:fushi_compute/fushi_compute.dart';
import 'package:test/test.dart';

void main() {
  test('missing explicit library throws with the reason', () {
    expect(
      () =>
          FushiCompute.load(libraryPath: '/definitely/not/here/fushi_compute'),
      throwsA(
        isA<NativeLibraryUnavailableError>().having(
          (NativeLibraryUnavailableError e) => e.toString(),
          'message',
          allOf(
            contains('fushi_compute'),
            contains('/definitely/not/here'),
            contains('not found'),
          ),
        ),
      ),
    );
  });

  test('real library loads with the expected ABI', () {
    final FushiCompute lib = FushiCompute.require();
    expect(lib.providesSymbol('ffc_abi_version'), isTrue);
    expect(lib.providesSymbol('ffc_free_bytes'), isTrue);
    expect(lib.providesSymbol('ffc_no_such_symbol'), isFalse);
  });
}

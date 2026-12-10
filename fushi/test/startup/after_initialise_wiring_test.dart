// BUG-6031：依赖已装载偏好 / 主库的启动装配只在初始化成功后跑一次。初始化失败时
// AppModel 走不到 fire（以前无条件跑、一读偏好就抛，把 main 余下部分一起跳过）；
// 重试成功时 fire 补跑；之后不重复；装配自己抛出不外溢。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/startup/after_initialise_wiring.dart';

void main() {
  test('登记后到 fire 才执行，且只执行一次', () {
    final AfterInitialiseWiring wiring = AfterInitialiseWiring();
    int runs = 0;
    wiring.register(() => runs++);
    expect(runs, 0, reason: '登记时（初始化之前 / 失败态）不能执行');
    wiring.fire();
    expect(runs, 1);
    wiring.fire();
    expect(runs, 1, reason: '再次初始化成功（换库重开）不重复装配');
  });

  test('没登记时 fire 什么也不做', () {
    AfterInitialiseWiring().fire();
  });

  test('装配抛出不外溢、不影响已成功的初始化，之后也不重跑', () {
    final AfterInitialiseWiring wiring = AfterInitialiseWiring();
    int runs = 0;
    wiring.register(() {
      runs++;
      throw StateError('boom');
    });
    expect(wiring.fire, returnsNormally);
    wiring.fire();
    expect(runs, 1);
  });
}

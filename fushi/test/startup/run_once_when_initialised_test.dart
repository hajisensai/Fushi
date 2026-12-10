// BUG-6031：依赖已装载偏好 / 主库的启动装配只在初始化成功后跑一次。初始化失败时不跑
// （以前无条件跑、一读偏好就抛，把 main 余下部分连同错误钩子一起跳过）；失败后重试成功
// 时补跑；之后再通知也不重复。
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/startup/run_once_when_initialised.dart';

class _Model extends ChangeNotifier {
  bool initialised = false;

  void set(bool value) {
    initialised = value;
    notifyListeners();
  }
}

void main() {
  test('已初始化：同步执行一次', () {
    final _Model model = _Model()..initialised = true;
    int runs = 0;
    runOnceWhenInitialised(
      model,
      isInitialised: () => model.initialised,
      run: () => runs++,
    );
    expect(runs, 1);
    model.set(true);
    expect(runs, 1);
  });

  test('初始化失败：不执行；重试成功时执行一次，之后不再重复', () {
    final _Model model = _Model();
    int runs = 0;
    runOnceWhenInitialised(
      model,
      isInitialised: () => model.initialised,
      run: () => runs++,
    );
    expect(runs, 0, reason: '失败态下不能跑依赖偏好的装配');
    model.set(false);
    expect(runs, 0);
    model.set(true);
    expect(runs, 1);
    model.set(false);
    model.set(true);
    expect(runs, 1, reason: '执行后摘掉监听，之后的通知不再触发');
  });
}

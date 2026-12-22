import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart' show PrefCodec;

import '../../integration_test/support/existing_install_prefs.dart';

/// 集成测试夹具（[existingInstallSeedPrefs]）必须让首页首帧的一次性模态框一个都
/// 不弹：框的 ModalScope 会占住焦点，appSmoke 的 Tab 遍历只在框内循环、到不了
/// 主导航。判定输入全部取夹具真实写入的编码值；新增首帧一次性弹框时在这里钉住
/// 它的判定。
void main() {
  final Map<String, String> seed = existingInstallSeedPrefs();

  T read<T>(String key, T fallback) {
    final String? raw = seed[key];
    expect(raw, isNotNull, reason: 'fixture must seed `$key`');
    return PrefCodec.decode<T>(raw!, fallback);
  }

  test('fixture is an onboarded existing install', () {
    expect(read<bool>('first_time_setup', true), isFalse);
    expect(read<bool>('onboarding_completed', false), isTrue);
  });
}

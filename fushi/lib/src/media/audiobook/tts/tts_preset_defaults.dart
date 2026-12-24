/// 新建声音预设时用的默认值：初始参数与预设 id。
///
/// 声音设置页、三个本机引擎页的公共片段与控制通道都要用；放在不依赖任何页面的叶子文件里，
/// 免得公共片段为了这两个函数反向 import 设置页、把自己卷进 import 环。
library;

import 'dart:math';

import 'package:fushi_engine/tts/tts_provider.dart';

/// 新建 / 换引擎时的初始参数：引擎声明的非凭据默认值。
Map<String, String> ttsDefaultParams(TtsProviderDescriptor descriptor) =>
    <String, String>{
      for (final TtsParamSpec spec in descriptor.params)
        if (spec.kind != TtsParamKind.secret && spec.defaultValue != null)
          spec.key: spec.defaultValue!,
    };

/// 新声音预设的 id（随机、不可猜，跨设备不撞）。
String newTtsPresetId() {
  final Random random = Random.secure();
  return 'tts_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${random.nextInt(1 << 32).toRadixString(36)}';
}

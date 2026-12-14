import 'package:fushi_audio/fushi_audio.dart';
import 'package:path_provider/path_provider.dart';

import 'package:fushi/src/media/audiobook/audiobook_duration_probe.dart';

/// [AudiobookStorage] 的 Flutter 平台实现。住在 app 而不是 `fushi_audio`：
/// path_provider / just_audio / ffmpeg 都是平台能力，`fushi_audio` 已不依赖
/// Flutter SDK（无头服务端直接消费它）。

/// 把平台实现写入 [AudiobookStorage] 的两个装配点。Flutter app 在 `main()`
/// 里调一次。
///
/// documents 根用 `??=`：只补平台默认值（`getApplicationDocumentsDirectory`，
/// 与 TODO-1236 前逐字节等价），不覆盖 app 层 `AppModel` 已注入的 `AppPaths`
/// 解析器（也不覆盖测试预先注入的临时目录）。
///
/// 时长探测装 [probeAudiobookAudioDurationMs]：just_audio 探不出再用 ffmpeg
/// （BUG-5957），两者都探不出才是 0（引擎据此报「cue 没能分到各文件」）。
void installAudiobookStoragePlatform() {
  AudiobookStorage.documentsRootResolver ??= getApplicationDocumentsDirectory;
  AudiobookStorage.audioDurationProbeMs = probeAudiobookAudioDurationMs;
}

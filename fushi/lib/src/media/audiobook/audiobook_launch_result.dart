/// `AudiobookSessionLauncher.resolve` 的结果类型。单独成叶子文件（只依赖启动请求），
/// 让有声书会话域（`audiobook_session_host.dart`）不必 import 启动器——启动器经
/// `reader_fushi_source.dart` 连着 AppModel（`import_cycle_guard_test`）。
library;

import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/audiobook_session_start_request.dart';

/// `AudiobookSessionLauncher.resolve` 的结果。起不了会话的每种原因各是一个类型，
/// 调用方按 `switch` 穷举处理——「登记的音频缺文件」不能再和「没有有声书」混成一个
/// null（以前阅读器开书时这类书静默不出声，用户不知道为什么）。
sealed class AudiobookLaunchResult {
  const AudiobookLaunchResult();
}

/// 可以起会话。
final class AudiobookLaunchReady extends AudiobookLaunchResult {
  const AudiobookLaunchReady(this.request);

  final AudiobookSessionStartRequest request;
}

/// 这本书没有可播放的有声书 / 字幕书音频（无记录、没登记本机音频且无远端绑定，或
/// 漫画有声清单读不出来）。
final class AudiobookLaunchNoAudio extends AudiobookLaunchResult {
  const AudiobookLaunchNoAudio();
}

/// 本机登记了音频，但缺了 [missing] 这几个文件（共 [total] 个，可能全缺），不起会话。
///
/// [relocatableFromShelf]：书架卡菜单上有「音频文件丢失 · 重新定位文件」（字幕书行
/// 登记的文件断链）；否则只能重新导入音频。
final class AudiobookLaunchAudioIncomplete extends AudiobookLaunchResult {
  const AudiobookLaunchAudioIncomplete({
    required this.missing,
    required this.total,
    required this.relocatableFromShelf,
  });

  /// 缺的文件，按下标升序，至少一个。
  final List<AudiobookMissingFile> missing;

  /// 登记的文件总数（含缺的）。
  final int total;

  final bool relocatableFromShelf;
}

/// 播放顺序里缺的一个文件：[index] 是 0 起的下标（= `AudioCue.audioFileIndex`），
/// [path] 是给人看的登记路径：本机视图，本机解析不了时是库里逻辑路径的命名文本
/// （[storedPathNamingText]），都没有时是空串。只用来显示，不拿来开文件。
final class AudiobookMissingFile {
  const AudiobookMissingFile({required this.index, required this.path});

  final int index;
  final String path;

  /// 给人看的序号（1 起）。
  int get position => index + 1;

  /// 给人看的文件名（不含目录）；本机解析不了的登记没有名字可给，是空串。
  String get fileName => path.isEmpty ? '' : p.basename(path);
}

/// 本机语音引擎发行包（VOICEVOX / AivisSpeech / GPT-SoVITS）的解包：统一走内置的原生解包库
/// （[ArchiveUnpacker] → `fushi_compute` 的 `ffc_archive_*`），不调用任何外部命令——系统里有没有
/// `tar` / `unzip` / `7z` 都一样能装。
///
/// 这些包与导入链路的包有三点不同，都作为参数传给解包点，不改它的缺省：
/// - 量级：几个 GB、上万到几万条目，上限由各引擎按自己的包给（[LocalPackageLimits]）；
/// - 来源可信（钉版 + 校验过 sha256）且解出来要运行：还原 Unix 可执行位与符号链接
///   （`softwarePackage: true`）；
/// - 要解几分钟：接安装界面的进度与取消。
library;

import 'package:fushi_engine/utils/archive/archive_unpacker.dart';

/// 一种发行包解出来的上限（按实际写出量强制）。只是防坏包 / 被替换的包把盘写满，
/// 取实际体积的数倍。
final class LocalPackageLimits {
  const LocalPackageLimits({
    required this.maxTotalBytes,
    required this.maxEntries,
  });

  /// 解出总字节数上限。
  final int maxTotalBytes;

  /// 解出文件数上限。
  final int maxEntries;
}

/// 发行包不加密：碰到要口令的包（坏包 / 被替换）直接按失败处理，不弹口令对话框。
ArchiveUnpacker localPackageUnpacker() =>
    ArchiveUnpacker(passwords: const StoredOnlyArchivePasswords());

/// [unpackLocalPackage] 的结论。
enum LocalPackageUnpackOutcome { done, cancelled, failed }

/// 把发行包 [archive] 解进 [intoDir]。失败时 `detail` 是给安装日志看的技术细节。
Future<({LocalPackageUnpackOutcome outcome, String? detail})>
unpackLocalPackage({
  required ArchiveUnpacker unpacker,
  required String archive,
  required String intoDir,
  required LocalPackageLimits limits,
  required ArchiveUnpackCancel cancel,
  required void Function(ArchiveUnpackProgress progress) onProgress,
}) async {
  try {
    await unpacker.extract(
      archive,
      intoDir: intoDir,
      maxTotalBytes: limits.maxTotalBytes,
      maxEntries: limits.maxEntries,
      softwarePackage: true,
      cancel: cancel,
      onProgress: onProgress,
    );
    return (outcome: LocalPackageUnpackOutcome.done, detail: null);
  } on ArchiveUnpackCancelled {
    return (outcome: LocalPackageUnpackOutcome.cancelled, detail: null);
  } on ArchiveUnpackException catch (e) {
    return (
      outcome: LocalPackageUnpackOutcome.failed,
      detail:
          'extract: ${e.failure.name}${e.detail == null ? '' : ' (${e.detail})'}',
    );
  }
}

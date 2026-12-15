/// 导入链路唯一的归档解包点（发现页下载、漫画包、片源库扫描、控制通道 / 服务端导入共用）。
///
/// zip / 7z / rar（含 cbz / cb7 / cbr；ZipCrypto / WinZip AES / 7z AES-256 / RAR 各代加密、
/// 加密文件名、分卷）都由 Rust 胖核心 `fushi_compute` 的 `ffc_archive_*` 解，五端同一份，
/// 不依赖任何外部工具；探测、列条目名与解包各放一次后台 isolate。
///
/// 加密包：探测出加密就走 [ArchivePasswordProvider]（构造注入，缺省用进程级
/// [ArchivePasswords.provider]）——先试按归档指纹记住的口令，不对就删掉它再问用户；口令错
/// 就带「上次不对」再问，直到解开或用户取消。每次尝试都解进一个新的兄弟暂存目录，成功才
/// 并进 `intoDir`，失败整目录删掉，所以错口令不会在目标目录里留下半截文件。
///
/// 软件包（本机语音引擎等「钉版 + 校验过摘要、解出来要运行」的发行包）也走这里：
/// `softwarePackage: true` 还原包里的 Unix 可执行位与符号链接，上限由调用方按包的量级逐次给
/// （几个 GB、上万条目），不动导入链路的上限；几 GB 的包要解几分钟，所以能取消
/// （[ArchiveUnpackCancel]）、能报进度（`onProgress`）。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart' show NativeCallCancelled;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/utils/archive/archive_passwords.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

export 'package:fushi_engine/utils/archive/archive_passwords.dart';

/// 探测（缺省：后台 isolate 里 [ffcArchiveProbeSync]）。
typedef ArchiveProbeFn = Future<FfcArchiveInfo> Function(String archivePath);

/// 原生解包（缺省：后台 isolate 里 [ffcArchiveExtractSync]）。
typedef ArchiveNativeExtractFn =
    Future<FfcArchiveExtractStats> Function(
      String archivePath,
      String destDir,
      ArchiveNativeExtractOptions options,
    );

/// 一次原生解包的参数（[ArchiveNativeExtractFn] 的第三个参数；测试替身从它读调用方给了什么）。
final class ArchiveNativeExtractOptions {
  const ArchiveNativeExtractOptions({
    this.password,
    this.includeExtensions = const <String>{},
    this.maxTotalBytes = 0,
    this.maxEntries = 0,
    this.softwarePackage = false,
    this.cancel,
    this.onProgress,
  });

  final String? password;
  final Set<String> includeExtensions;

  /// 解出总字节数 / 文件数的上限（按实际写出量强制，0 = 不限）。
  final int maxTotalBytes;
  final int maxEntries;

  /// 还原 Unix 可执行位与符号链接（见 [ArchiveUnpacker.extract]）。
  final bool softwarePackage;
  final ArchiveUnpackCancel? cancel;

  /// 已写出的文件数与字节数（解包期间定时报，结束时再报一次终值）。
  final void Function(int files, int bytes)? onProgress;
}

/// 一次解包的取消令牌：[cancel] 之后在途的解包在下一个条目 / 下一块写出前停下，
/// [ArchiveUnpacker.extract] 抛 [ArchiveUnpackCancelled]，暂存目录照常清掉。
final class ArchiveUnpackCancel {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  /// 置位（幂等）。
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final void Function() listener in List<void Function()>.of(
      _listeners,
    )) {
      listener();
    }
  }

  /// 登记取消时要做的事（已取消就立刻做）；返回注销函数。
  void Function() listen(void Function() onCancel) {
    if (_cancelled) {
      onCancel();
      return () {};
    }
    _listeners.add(onCancel);
    return () => _listeners.remove(onCancel);
  }
}

/// 解包被 [ArchiveUnpackCancel] 取消。
final class ArchiveUnpackCancelled implements Exception {
  const ArchiveUnpackCancelled(this.archivePath);

  final String archivePath;

  @override
  String toString() => 'ArchiveUnpackCancelled: $archivePath';
}

/// [ArchiveUnpacker.extract] 的进度。
final class ArchiveUnpackProgress {
  const ArchiveUnpackProgress({
    required this.files,
    required this.bytes,
    required this.totalFiles,
    required this.totalBytes,
  });

  /// 已写出的文件数 / 字节数。
  final int files;
  final int bytes;

  /// 条目表声明的文件数 / 解出总字节数（只作显示用，可谎报；读不出时为 0）。
  final int totalFiles;
  final int totalBytes;

  /// 0–1 的完成比例；总量未知时为 null。
  double? get fraction =>
      totalBytes <= 0 ? null : (bytes / totalBytes).clamp(0.0, 1.0);
}

/// 列文件条目名（缺省：后台 isolate 里 [ffcArchiveEntryNamesSync]）。
typedef ArchiveEntryNamesFn = Future<List<String>> Function(String archivePath);

/// [ArchiveUnpacker.extract] 的结果。
final class ArchiveUnpackResult {
  const ArchiveUnpackResult({
    required this.directory,
    required this.files,
    required this.encrypted,
  });

  /// 解出的目录（= 调用方给的 `intoDir`）。
  final Directory directory;

  /// 解出的文件数。
  final int files;

  /// 包是加密的（经口令解开）。
  final bool encrypted;
}

/// 这次尝试的口令不对（或包要口令而这次没给）——口令循环内部信号。
final class _NeedsPassword implements Exception {
  const _NeedsPassword();
}

class ArchiveUnpacker {
  ArchiveUnpacker({
    ArchivePasswordProvider? passwords,
    ArchiveProbeFn? probe,
    ArchiveNativeExtractFn? nativeExtract,
    ArchiveEntryNamesFn? entryNames,
  }) : _passwords = passwords,
       _probe = probe ?? _probeInBackground,
       _nativeExtract = nativeExtract ?? _extractInBackground,
       _entryNames = entryNames ?? _entryNamesInBackground;

  final ArchivePasswordProvider? _passwords;
  final ArchiveProbeFn _probe;
  final ArchiveNativeExtractFn _nativeExtract;
  final ArchiveEntryNamesFn _entryNames;

  /// 只探测（格式 / 是否加密 / 指纹），后台 isolate。条目表坏抛 [ArchiveUnpackException]。
  Future<FfcArchiveInfo> probe(String archivePath) async {
    try {
      return await _probe(archivePath);
    } on FfcArchiveException catch (e) {
      throw ArchiveUnpackException(
        e.failure == FfcArchiveFailure.missingVolume
            ? ArchiveUnpackFailure.missingVolume
            : ArchiveUnpackFailure.corrupt,
        archivePath,
        e.failure.name,
      );
    } on FileSystemException catch (e) {
      throw ArchiveUnpackException(
        ArchiveUnpackFailure.corrupt,
        archivePath,
        'io: ${e.message}',
      );
    }
  }

  /// 只列文件条目名（包内相对路径，不含目录）、不解包，给「按内容定性」的入口用（书籍拖放认
  /// 「装着一批书的 RAR」）。列不出名字——条目表加密（要口令才列得出）、条目表坏、不是认识
  /// 的包、文件读不了——返回 null，调用方按「列不出名字」处理，不在定性阶段向用户要口令。
  /// 定性入口（拖放 / 书籍框选文件）都直接 await 它，所以归档自身的失败不往外抛。
  Future<List<String>?> listEntryNames(String archivePath) async {
    try {
      return await _entryNames(archivePath);
    } on FfcArchiveException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// 把 [archivePath] 解进 [intoDir]（不存在会建；已存在则并入、同名覆盖）。
  ///
  /// [includeExtensions]（小写带点）非空时只解这些扩展名；[maxTotalBytes] / [maxEntries]
  /// 是解出总量的上限（0 = 不限），按这一次要解的东西的量级给。失败抛
  /// [ArchiveUnpackException]。
  ///
  /// [softwarePackage]：这个包来源可信（钉版 + 校验过摘要）、解出来是要运行的软件——还原包里的
  /// Unix 可执行位与符号链接（只在 Unix 上、对 zip / 7z 生效）。导入链路的不可信包不要开：
  /// 缺省不写权限位、跳过符号链接。
  ///
  /// [cancel] 置位后抛 [ArchiveUnpackCancelled]；[onProgress] 在解包期间定时报已写出量。
  Future<ArchiveUnpackResult> extract(
    String archivePath, {
    required String intoDir,
    Set<String> includeExtensions = const <String>{},
    int maxTotalBytes = 0,
    int maxEntries = 0,
    bool softwarePackage = false,
    ArchiveUnpackCancel? cancel,
    void Function(ArchiveUnpackProgress progress)? onProgress,
  }) async {
    if (cancel?.isCancelled ?? false) {
      throw ArchiveUnpackCancelled(archivePath);
    }
    final FfcArchiveInfo info = await probe(archivePath);
    if (info.format == FfcArchiveFormat.unknown) {
      throw ArchiveUnpackException(
        ArchiveUnpackFailure.unsupported,
        archivePath,
        'unknown archive format',
      );
    }
    return _withPassword(
      archivePath: archivePath,
      fingerprint: info.fingerprint,
      encrypted: info.encryption.isEncrypted,
      intoDir: intoDir,
      attempt: (String? password, Directory staging) async {
        if (cancel?.isCancelled ?? false) {
          throw ArchiveUnpackCancelled(archivePath);
        }
        try {
          final FfcArchiveExtractStats stats = await _nativeExtract(
            archivePath,
            staging.path,
            ArchiveNativeExtractOptions(
              password: password,
              includeExtensions: includeExtensions,
              maxTotalBytes: maxTotalBytes,
              maxEntries: maxEntries,
              softwarePackage: softwarePackage,
              cancel: cancel,
              onProgress: onProgress == null
                  ? null
                  : (int files, int bytes) => onProgress(
                      ArchiveUnpackProgress(
                        files: files,
                        bytes: bytes,
                        totalFiles: info.entryCount,
                        totalBytes: info.unpackedSize,
                      ),
                    ),
            ),
          );
          return stats.files;
        } on NativeCallCancelled {
          throw ArchiveUnpackCancelled(archivePath);
        } on FfcArchiveException catch (e) {
          throw switch (e.failure) {
            FfcArchiveFailure.passwordRequired ||
            FfcArchiveFailure.wrongPassword => const _NeedsPassword(),
            FfcArchiveFailure.unsafeEntry => ArchiveUnpackException(
              ArchiveUnpackFailure.unsafeEntry,
              archivePath,
            ),
            FfcArchiveFailure.tooLarge => ArchiveUnpackException(
              ArchiveUnpackFailure.tooLarge,
              archivePath,
            ),
            FfcArchiveFailure.unsupported => ArchiveUnpackException(
              ArchiveUnpackFailure.unsupported,
              archivePath,
            ),
            FfcArchiveFailure.missingVolume => ArchiveUnpackException(
              ArchiveUnpackFailure.missingVolume,
              archivePath,
            ),
            FfcArchiveFailure.corrupt => ArchiveUnpackException(
              ArchiveUnpackFailure.corrupt,
              archivePath,
              e.failure.name,
            ),
          };
        } on FileSystemException catch (e) {
          // 原生解包读写失败（ioError 经 NativeCalls.classify 定性成 NativeIoFailure，是
          // FileSystemException）：对用户仍是「解压失败」，原因带进 detail。
          throw ArchiveUnpackException(
            ArchiveUnpackFailure.corrupt,
            archivePath,
            'io: ${e.message}',
          );
        }
      },
    );
  }

  // ── 口令循环 ──────────────────────────────────────────────────────────────────────

  Future<ArchiveUnpackResult> _withPassword({
    required String archivePath,
    required String fingerprint,
    required bool encrypted,
    required String intoDir,
    required Future<int> Function(String? password, Directory staging) attempt,
  }) async {
    final Directory target = Directory(intoDir);
    Future<ArchiveUnpackResult> run(String? password) async {
      final Directory staging = await _freshStaging(target);
      try {
        final int files = await attempt(password, staging);
        await _commit(staging, target);
        return ArchiveUnpackResult(
          directory: target,
          files: files,
          encrypted: password != null,
        );
      } catch (_) {
        await _deleteQuietly(staging);
        rethrow;
      }
    }

    if (!encrypted) {
      try {
        return await run(null);
      } on _NeedsPassword {
        // 探测没看出加密、解的时候才要口令（个别条目加密的怪包）：转口令流程。
      }
    }

    final ArchivePasswordProvider? provider =
        _passwords ?? ArchivePasswords.provider;
    bool rememberedRejected = false;
    final String? saved = await provider?.remembered(fingerprint);
    if (saved != null) {
      try {
        return await run(saved);
      } on _NeedsPassword {
        rememberedRejected = true;
        await provider!.forget(fingerprint);
      }
    }
    // 不能交互（无头服务端没装来源 / 后台扫描只用记住的口令）：按「要口令」失败，
    // 不算用户取消。
    if (provider == null || provider is StoredOnlyArchivePasswords) {
      throw ArchiveUnpackException(
        ArchiveUnpackFailure.passwordRequired,
        archivePath,
      );
    }
    for (int n = 0; ; n++) {
      final ArchivePasswordAnswer? answer = await provider.ask(
        ArchivePasswordRequest(
          archivePath: archivePath,
          fingerprint: fingerprint,
          attempt: n,
          previousWrong: n > 0,
          rememberedRejected: rememberedRejected && n == 0,
        ),
      );
      if (answer == null) {
        throw ArchiveUnpackException(
          ArchiveUnpackFailure.passwordCancelled,
          archivePath,
        );
      }
      try {
        final ArchiveUnpackResult result = await run(answer.password);
        if (answer.remember) {
          await provider.remember(fingerprint, answer.password);
        }
        return result;
      } on _NeedsPassword {
        continue;
      }
    }
  }

  /// 与 [target] 同级的新暂存目录（同卷，成功后 rename 进去）。
  static Future<Directory> _freshStaging(Directory target) async {
    final Directory parent = target.absolute.parent;
    await parent.create(recursive: true);
    return parent.createTemp('${p.basename(target.path)}.unpacking-');
  }

  /// 把 [staging] 的内容并进 [target]：目标不存在或为空就整目录 rename，否则逐项并入
  /// （同名文件覆盖）。
  static Future<void> _commit(Directory staging, Directory target) async {
    if (await target.exists() && await target.list().isEmpty) {
      await target.delete();
    }
    if (!await target.exists()) {
      await staging.rename(target.path);
      return;
    }
    await _merge(staging, target);
    await _deleteQuietly(staging);
  }

  static Future<void> _merge(Directory from, Directory into) async {
    await for (final FileSystemEntity entity in from.list(followLinks: false)) {
      final String dest = p.join(into.path, p.basename(entity.path));
      if (entity is Directory) {
        if (await Directory(dest).exists()) {
          await _merge(entity, Directory(dest));
          continue;
        }
        if (await File(dest).exists()) await File(dest).delete();
        await entity.rename(dest);
      } else if (entity is File) {
        if (await Directory(dest).exists()) {
          await Directory(dest).delete(recursive: true);
        } else if (await File(dest).exists()) {
          await File(dest).delete();
        }
        await entity.rename(dest);
      } else if (entity is Link) {
        // 软件包里的符号链接：原样搬过去（不跟随）。
        switch (await FileSystemEntity.type(dest, followLinks: false)) {
          case FileSystemEntityType.directory:
            await Directory(dest).delete(recursive: true);
          case FileSystemEntityType.notFound:
            break;
          default:
            await File(dest).delete();
        }
        await entity.rename(dest);
      }
    }
  }

  static Future<void> _deleteQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败不掩盖原错误。暂存目录与目标同级（`<目标名>.unpacking-*`），调用方的
      // 目标都在各自的临时 / 工作目录里，残留随那一层清理一起走。
    }
  }
}

/// zip-slip 防护：归一分隔符、拒绝绝对路径与 `..` 段；空/纯目录名返回原样。
/// 不安全返回 null。
String? sanitizeArchiveEntryPath(String entryName) {
  final String normalized = entryName.replaceAll('\\', '/');
  if (normalized.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
    return null;
  }
  final List<String> segments = normalized.split('/');
  for (final String segment in segments) {
    if (segment == '..') return null;
  }
  return segments
      .where((String s) => s.isNotEmpty && s != '.')
      .join(Platform.pathSeparator);
}

Future<FfcArchiveInfo> _probeInBackground(String archivePath) =>
    runIsolateWithRoots(() => ffcArchiveProbeSync(archivePath));

Future<List<String>> _entryNamesInBackground(String archivePath) =>
    runIsolateWithRoots(() => ffcArchiveEntryNamesSync(archivePath));

/// 解包期间从原生进度内存读数的间隔。
const Duration _progressPollInterval = Duration(milliseconds: 200);

/// 后台 isolate 里解包。取消旗标与进度都是调用方 isolate 分配的原生内存、按地址交给后台：
/// 取消是往旗标里写一个字，进度是定时读两个计数，都不需要消息往返。
Future<FfcArchiveExtractStats> _extractInBackground(
  String archivePath,
  String destDir,
  ArchiveNativeExtractOptions options,
) async {
  final ArchiveUnpackCancel? cancel = options.cancel;
  final void Function(int files, int bytes)? onProgress = options.onProgress;
  final FfcCancelFlag? flag = cancel == null ? null : FfcCancelFlag.create();
  final FfcArchiveProgress? progress = onProgress == null
      ? null
      : FfcArchiveProgress.create();
  final void Function()? unlisten = flag == null
      ? null
      : cancel!.listen(flag.cancel);
  final Timer? poll = progress == null
      ? null
      : Timer.periodic(
          _progressPollInterval,
          (_) => onProgress!(progress.files, progress.bytes),
        );
  try {
    final FfcArchiveExtractStats stats = await _spawnExtract(
      archivePath,
      destDir,
      password: options.password,
      includeExtensions: options.includeExtensions,
      maxTotalBytes: options.maxTotalBytes,
      maxEntries: options.maxEntries,
      softwarePackage: options.softwarePackage,
      cancelAddress: flag?.address ?? 0,
      progressAddress: progress?.address ?? 0,
    );
    onProgress?.call(stats.files, stats.bytes);
    return stats;
  } finally {
    // 后台 isolate 已返回（原生调用结束），这两块内存没有别人在用了。
    poll?.cancel();
    unlisten?.call();
    progress?.dispose();
    flag?.dispose();
  }
}

/// 起后台 isolate 跑 [ffcArchiveExtractSync]。单独一个函数：交给 isolate 的闭包只能捕获可发送的
/// 值，不能和上面那些回调 / 定时器落在同一个作用域里。
Future<FfcArchiveExtractStats> _spawnExtract(
  String archivePath,
  String destDir, {
  required String? password,
  required Set<String> includeExtensions,
  required int maxTotalBytes,
  required int maxEntries,
  required bool softwarePackage,
  required int cancelAddress,
  required int progressAddress,
}) => runIsolateWithRoots(
  () => ffcArchiveExtractSync(
    archivePath,
    destDir,
    password: password,
    includeExtensions: includeExtensions,
    maxTotalBytes: maxTotalBytes,
    maxEntries: maxEntries,
    restoreUnixMode: softwarePackage,
    restoreSymlinks: softwarePackage,
    cancel: cancelAddress == 0 ? null : FfcCancelFlag.attach(cancelAddress),
    progress: progressAddress == 0
        ? null
        : FfcArchiveProgress.attach(progressAddress),
  ),
);

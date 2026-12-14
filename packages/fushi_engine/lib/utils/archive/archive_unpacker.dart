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
library;

import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart';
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
      String destDir, {
      String? password,
      Set<String> includeExtensions,
      int maxTotalBytes,
      int maxEntries,
    });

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
  /// 是解出总量的上限（0 = 不限）。失败抛 [ArchiveUnpackException]。
  Future<ArchiveUnpackResult> extract(
    String archivePath, {
    required String intoDir,
    Set<String> includeExtensions = const <String>{},
    int maxTotalBytes = 0,
    int maxEntries = 0,
  }) async {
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
        try {
          final FfcArchiveExtractStats stats = await _nativeExtract(
            archivePath,
            staging.path,
            password: password,
            includeExtensions: includeExtensions,
            maxTotalBytes: maxTotalBytes,
            maxEntries: maxEntries,
          );
          return stats.files;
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
          // FileSystemException）：对用户仍是「解压失败」，原因带进 detail。本入口不传取消旗标，
          // 不会有 NativeCallCancelled。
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

Future<FfcArchiveExtractStats> _extractInBackground(
  String archivePath,
  String destDir, {
  String? password,
  Set<String> includeExtensions = const <String>{},
  int maxTotalBytes = 0,
  int maxEntries = 0,
}) => runIsolateWithRoots(
  () => ffcArchiveExtractSync(
    archivePath,
    destDir,
    password: password,
    includeExtensions: includeExtensions,
    maxTotalBytes: maxTotalBytes,
    maxEntries: maxEntries,
  ),
);

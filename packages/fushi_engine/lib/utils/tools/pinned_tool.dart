/// 受钉工具下载器：app 运行期按需取一份外部命令行工具（现在只有 7-Zip，见
/// `seven_zip_tool.dart`）。
///
/// 每个平台一个归档，URL、字节数、SHA-256 都写死在代码里（[PinnedToolPackage]）：先整包
/// 校验、对不上就不解也不用（`.part` 由 [ResumableDownloader] 删掉），校验过了才交解包器。
/// 解进与目标同级的暂存目录，确认可执行文件在，再一次 rename 成
/// `<root>/<id>/<version>-<sha256 前 16 位>/`——目录存在就等于装完整了，中途被杀只会留下
/// 暂存目录，下次安装时清掉。装好后同一工具的其它版本目录一并删除，换版本不攒旧件。
///
/// 这里不认平台名：一个平台支不支持只看 [PinnedTool.packages] 里有没有它的 [Abi]。
library;

import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/tts/local/local_service_support.dart'
    show openLocalServiceGet;
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/net/download_failure.dart';

/// 归档格式（决定用哪个解包器）。
enum PinnedToolArchiveFormat {
  /// zip：Rust 胖核心 `fushi_compute` 解（五端都有，自带 zip-slip 防护）。
  zip,

  /// tar.xz：系统 `tar -xJf`（macOS 的 bsdtar 自带 xz；Linux 的 GNU tar 要 `xz`）。
  tarXz,
}

/// 一个平台的发行包。
final class PinnedToolPackage {
  const PinnedToolPackage({
    required this.url,
    required this.sizeBytes,
    required this.sha256,
    required this.format,
    required this.executable,
  });

  final String url;
  final int sizeBytes;

  /// 整个归档的 SHA-256（64 位小写十六进制）。
  final String sha256;
  final PinnedToolArchiveFormat format;

  /// 可执行文件在归档里的相对路径（`/` 分隔）。
  final String executable;
}

/// 一个钉死版本的工具。
final class PinnedTool {
  const PinnedTool({
    required this.id,
    required this.version,
    required this.packages,
  });

  /// 安装目录名（`<root>/<id>/`）。
  final String id;
  final String version;
  final Map<Abi, PinnedToolPackage> packages;
}

enum PinnedToolInstallFailure {
  /// 连不上 / 断流 / HTTP 错误。
  network,

  /// 下完的字节数或 SHA-256 与钉死的值不符。
  integrity,

  /// 写盘失败（没空间、没权限）。
  disk,

  /// 解包失败，或解出来没有可执行文件。
  extract,

  /// 调用方取消。
  cancelled,
}

final class PinnedToolInstallException implements Exception {
  const PinnedToolInstallException(this.failure, [this.detail]);

  final PinnedToolInstallFailure failure;
  final String? detail;

  @override
  String toString() =>
      'PinnedToolInstallException(${failure.name}'
      '${detail == null ? '' : ': $detail'})';
}

/// 发一次 GET（测试注入）。
typedef PinnedToolHttpOpen =
    Future<ResumableDownloadResponse> Function(
      HttpClient client,
      Uri uri,
      Map<String, String> headers,
    );

/// 把校验过的归档解进空目录 [intoDir]；失败抛（测试注入）。
typedef PinnedToolExtract =
    Future<void> Function(
      PinnedToolArchiveFormat format,
      String archivePath,
      String intoDir,
    );

/// 一次安装的取消句柄：[cancel] 之后进行中的下载立刻断开，安装以
/// [PinnedToolInstallFailure.cancelled] 结束。
final class PinnedToolInstallCancel {
  bool _cancelled = false;
  void Function()? _abort;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _abort?.call();
  }
}

class PinnedToolInstaller {
  PinnedToolInstaller({
    required Future<Directory> Function() root,
    required HttpClient Function() httpClientFactory,
    Abi? abi,
    PinnedToolHttpOpen? open,
    PinnedToolExtract? extract,
  }) : _root = root,
       _httpClientFactory = httpClientFactory,
       _abi = abi ?? Abi.current(),
       _open = open ?? openLocalServiceGet,
       _extract = extract ?? extractPinnedToolArchive;

  final Future<Directory> Function() _root;
  final HttpClient Function() _httpClientFactory;
  final Abi _abi;
  final PinnedToolHttpOpen _open;
  final PinnedToolExtract _extract;

  /// 本平台的发行包；这个平台没有就是 null（不支持自动下载）。
  PinnedToolPackage? packageOf(PinnedTool tool) => tool.packages[_abi];

  Future<Directory> _toolDir(PinnedTool tool) async =>
      Directory(p.join((await _root()).path, tool.id));

  static String _installName(PinnedTool tool, PinnedToolPackage pkg) =>
      '${tool.version}-${pkg.sha256.substring(0, 16)}';

  /// 已装好的可执行文件路径；没装（或本平台不支持）返回 null。只看磁盘，不联网。
  Future<String?> installedExecutable(PinnedTool tool) async {
    final PinnedToolPackage? pkg = packageOf(tool);
    if (pkg == null) return null;
    final File exe = File(
      p.joinAll(<String>[
        (await _toolDir(tool)).path,
        _installName(tool, pkg),
        ...pkg.executable.split('/'),
      ]),
    );
    return await exe.exists() ? exe.path : null;
  }

  /// 下载、校验、解包并落位，返回可执行文件路径。已装好就直接返回。
  ///
  /// 失败抛 [PinnedToolInstallException]；本平台没有发行包抛 [UnsupportedError]
  /// （调用方应先看 [packageOf]）。
  Future<String> install(
    PinnedTool tool, {
    void Function(int receivedBytes, int totalBytes)? onProgress,
    PinnedToolInstallCancel? cancel,
  }) async {
    final PinnedToolPackage? pkg = packageOf(tool);
    if (pkg == null) {
      throw UnsupportedError('${tool.id} has no package for $_abi');
    }
    final String? ready = await installedExecutable(tool);
    if (ready != null) return ready;

    final Directory toolDir = await _toolDir(tool);
    final String installName = _installName(tool, pkg);
    final Directory target = Directory(p.join(toolDir.path, installName));
    final File archive = File(p.join(toolDir.path, '$installName.download'));
    Directory? staging;
    final HttpClient client = _httpClientFactory();
    cancel?._abort = () => client.close(force: true);
    try {
      await toolDir.create(recursive: true);
      // 走到这里说明没装好：同名目录即使在（可执行文件被删了）也一并清掉重装。
      await _deleteStale(
        toolDir,
        keep: <String>{
          p.basename(archive.path),
          '${p.basename(archive.path)}.part',
        },
      );
      _throwIfCancelled(cancel);
      try {
        await ResumableDownloader(
          url: pkg.url,
          destination: archive,
          partFile: File('${archive.path}.part'),
          open: (Uri uri, Map<String, String> headers) =>
              _open(client, uri, headers),
          expectedSize: pkg.sizeBytes,
          expectedSha256: pkg.sha256,
          firstByteTimeout: const Duration(seconds: 60),
          bodyTimeout: const Duration(seconds: 60),
          onProgress: (int received, int? _) =>
              onProgress?.call(received, pkg.sizeBytes),
        ).download();
      } on ResumableDownloadIntegrityException catch (e) {
        throw PinnedToolInstallException(
          PinnedToolInstallFailure.integrity,
          e.message,
        );
      } on FileSystemException catch (e) {
        _throwIfCancelled(cancel);
        throw PinnedToolInstallException(
          PinnedToolInstallFailure.disk,
          e.message,
        );
      } on Object catch (e) {
        _throwIfCancelled(cancel);
        throw PinnedToolInstallException(
          PinnedToolInstallFailure.network,
          describeDownloadFailure(e),
        );
      }
      _throwIfCancelled(cancel);

      staging = await toolDir.createTemp('$installName.installing-');
      try {
        await _extract(pkg.format, archive.path, staging.path);
      } on Object catch (e) {
        throw PinnedToolInstallException(
          PinnedToolInstallFailure.extract,
          '$e',
        );
      }
      final File stagedExe = File(
        p.joinAll(<String>[staging.path, ...pkg.executable.split('/')]),
      );
      if (!await stagedExe.exists()) {
        throw PinnedToolInstallException(
          PinnedToolInstallFailure.extract,
          '${pkg.executable} missing from ${p.basename(pkg.url)}',
        );
      }
      _throwIfCancelled(cancel);
      try {
        await staging.rename(target.path);
        staging = null;
      } on FileSystemException catch (e) {
        throw PinnedToolInstallException(
          PinnedToolInstallFailure.disk,
          e.message,
        );
      }
      await _deleteStale(toolDir, keep: <String>{installName});
      return p.joinAll(<String>[target.path, ...pkg.executable.split('/')]);
    } finally {
      cancel?._abort = null;
      client.close(force: true);
      if (staging != null) await _deleteLogged(staging);
    }
  }

  static void _throwIfCancelled(PinnedToolInstallCancel? cancel) {
    if (cancel != null && cancel.isCancelled) {
      throw const PinnedToolInstallException(
        PinnedToolInstallFailure.cancelled,
      );
    }
  }

  /// 删掉 [toolDir] 下名字不在 [keep] 里的东西：别的版本、上次没装完的暂存目录、用完的
  /// 下载件。
  static Future<void> _deleteStale(
    Directory toolDir, {
    required Set<String> keep,
  }) async {
    await for (final FileSystemEntity entity in toolDir.list(
      followLinks: false,
    )) {
      if (keep.contains(p.basename(entity.path))) continue;
      await _deleteLogged(entity);
    }
  }

  static Future<void> _deleteLogged(FileSystemEntity entity) async {
    try {
      await entity.delete(recursive: true);
    } on FileSystemException catch (e) {
      // 残留只占盘，不影响已装好的那份（按目录名取用）；下次安装时再清一遍。
      stderr.writeln('[pinned-tool] could not delete ${entity.path}: $e');
    }
  }
}

/// [PinnedToolExtract] 的缺省实现。
Future<void> extractPinnedToolArchive(
  PinnedToolArchiveFormat format,
  String archivePath,
  String intoDir,
) async {
  switch (format) {
    case PinnedToolArchiveFormat.zip:
      await runIsolateWithRoots(
        () => ffcArchiveExtractSync(archivePath, intoDir),
      );
    case PinnedToolArchiveFormat.tarXz:
      final ProcessResult result = await Process.run('tar', <String>[
        '-xJf',
        archivePath,
        '-C',
        intoDir,
      ]);
      if (result.exitCode != 0) {
        throw ProcessException(
          'tar',
          <String>['-xJf', archivePath],
          '${result.stderr}'.trim(),
          result.exitCode,
        );
      }
  }
}

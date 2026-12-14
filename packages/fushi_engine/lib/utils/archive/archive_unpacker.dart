/// 导入链路唯一的归档解包点（发现页下载、漫画包、片源库扫描、控制通道 / 服务端导入共用）。
///
/// - zip / 7z（含 ZipCrypto / WinZip AES / 7z AES-256、加密文件名）：Rust 胖核心
///   `fushi_compute` 的 `ffc_archive_*`，五端都有；探测与解包各放一次后台 isolate。
/// - RAR / CBR：UnRAR 许可不能链进 GPL 本体，交随包（Windows）、宿主下载的或 PATH 上的
///   7-Zip 命令行；都没有（或都太旧）且这次解包能和用户对话时，经 [SevenZipProvisioning]
///   向宿主要一份（app 弹确认框后下载钉死版本），要不到 →
///   [ArchiveUnpackFailure.toolMissing] / [ArchiveUnpackFailure.toolOutdated]。口令在 Windows 上经标准输入喂给 7-Zip
///   的口令提示（不进命令行，别的进程从进程列表看不到）；其它平台见 [ArchiveUnpacker]
///   的 `passwordViaStdin`。
///
/// 加密包：探测出加密就走 [ArchivePasswordProvider]（构造注入，缺省用进程级
/// [ArchivePasswords.provider]）——先试按归档指纹记住的口令，不对就删掉它再问用户；口令错
/// 就带「上次不对」再问，直到解开或用户取消。每次尝试都解进一个新的兄弟暂存目录，成功才
/// 并进 `intoDir`，失败整目录删掉，所以错口令不会在目标目录里留下半截文件。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/utils/archive/archive_passwords.dart';
import 'package:fushi_engine/utils/archive/seven_zip_tool.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

export 'package:fushi_engine/utils/archive/archive_passwords.dart';

/// 测试注入口：替换真实子进程执行。[stdin] 非空时写进子进程标准输入后关掉（7-Zip 口令
/// 走这里，见 [runArchiveProcess]）。
typedef ArchiveProcessRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      String? stdin,
    });

/// [ArchiveProcessRunner] 的缺省实现：没有 [stdin] 时就是 [Process.run]；有就起进程、把它
/// 写进标准输入再关掉。输出按 [outputEncoding] 解码（缺省系统编码）；输出编码由调用方
/// 明确声明，7-Zip 调用走 [runSevenZipProcess]（UTF-8），不从命令行参数猜。
Future<ProcessResult> runArchiveProcess(
  String executable,
  List<String> arguments, {
  String? stdin,
  Encoding outputEncoding = systemEncoding,
}) async {
  if (stdin == null) {
    return Process.run(
      executable,
      arguments,
      stdoutEncoding: outputEncoding,
      stderrEncoding: outputEncoding,
    );
  }
  final Process process = await Process.start(executable, arguments);
  final Future<String> out = process.stdout
      .transform(outputEncoding.decoder)
      .join();
  final Future<String> err = process.stderr
      .transform(outputEncoding.decoder)
      .join();
  try {
    process.stdin.add(utf8.encode(stdin));
    await process.stdin.close();
  } on Object {
    // 包不要口令时 7-Zip 不读标准输入、可能先退出，写端断开无害；结果以退出码与输出为准。
  }
  final int exitCode = await process.exitCode;
  return ProcessResult(process.pid, exitCode, await out, await err);
}

/// 7-Zip 命令行（带 `-sccUTF-8`）的缺省 runner：输出按 UTF-8 解码。
Future<ProcessResult> runSevenZipProcess(
  String executable,
  List<String> arguments, {
  String? stdin,
}) => runArchiveProcess(
  executable,
  arguments,
  stdin: stdin,
  outputEncoding: const Utf8Codec(allowMalformed: true),
);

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

/// 扩展名认不出格式（魔数不对）时仍按 RAR 交 7-Zip 的扩展名（带点、小写）。
const Set<String> kRarArchiveExtensions = <String>{'.rar', '.cbr'};

/// 7-Zip 命令行定位：构造注入 > `FUSHI_7ZA` 环境变量 > 主程序旁 `7za/7z.exe`（构建期随包）
/// > 旧版随包 `7za.exe` > 宿主下载的那份（[SevenZipProvisioner.installed]）> PATH 上的
/// `7z` / `7za` / `7zz`。找到的结果按实例缓存；没找到时只记住「环境变量 / 随包 / PATH 都
/// 没有」，宿主下载的那份每次都重新看一眼——它可能在这之后才装上（别的解包器实例触发的
/// 下载也算）。
///
/// 自动找到的候选（环境变量 / 随包 / 宿主下载 / PATH）都要过版本门：[kMinSevenZipVersion] 之前的 7-Zip
/// 不认识 `-smemx` 内存上限开关，而我们对不可信压缩包恒带 `-smemx2g`，所以过旧的候选直接
/// 跳过（不退而求其次去掉开关）。全部过旧时 [find] 返回 null、[rejectedVersion] 给出
/// 被拒的版本说明。构造注入的 `sevenZipOverride` 是调用方明确的选择，不探测版本。
class SevenZipLocator {
  SevenZipLocator({
    ArchiveProcessRunner? runProcess,
    String? sevenZipOverride,
    SevenZipProvisioner? provisioner,
  }) : _runProcess = runProcess ?? runArchiveProcess,
       _override = sevenZipOverride,
       _provisioner = provisioner;

  final ArchiveProcessRunner _runProcess;
  final String? _override;
  final SevenZipProvisioner? _provisioner;

  /// 宿主的 7-Zip 来源：构造注入，缺省进程级 [SevenZipProvisioning.provider]。
  SevenZipProvisioner? get provisioner =>
      _provisioner ?? SevenZipProvisioning.provider;

  /// 已定位的路径缓存（空串 = 环境变量 / 随包 / PATH 都找过且没有）。
  String? _cache;

  /// 找到了 7-Zip 但全部低于 [kMinSevenZipVersion] 时，最新被拒候选的版本说明
  /// （如 `22.01`；banner 解析不出版本为 `未知`）；没有被拒的候选为 null。
  String? get rejectedVersion => _rejectedVersion;
  String? _rejectedVersion;

  Future<String?> find() async {
    final String? override = _override;
    if (override != null) return override.isEmpty ? null : override;
    final String? cached = _cache;
    if (cached != null && cached.isNotEmpty) return cached;
    final String? found =
        (cached == null ? await _probeBundled() : null) ??
        await _probeProvisioned() ??
        (cached == null ? await _probeSystem() : null);
    _cache = found ?? '';
    return found;
  }

  Future<String?> _probeProvisioned() async {
    final String? installed = await provisioner?.installed();
    if (installed != null && await _accept(installed)) return installed;
    return null;
  }

  Future<String?> _probeBundled() async {
    final String? env = Platform.environment['FUSHI_7ZA'];
    if (env != null && env.isNotEmpty && File(env).existsSync()) {
      if (await _accept(env)) return env;
    }
    final String exeDir = File(Platform.resolvedExecutable).parent.path;
    for (final String candidate in <String>[
      p.join(exeDir, '7za', '7z.exe'),
      p.join(exeDir, '7za', '7za.exe'),
      p.join(exeDir, '7z.exe'),
      p.join(exeDir, '7za.exe'),
    ]) {
      if (File(candidate).existsSync() && await _accept(candidate)) {
        return candidate;
      }
    }
    return null;
  }

  Future<String?> _probeSystem() async {
    for (final String name in <String>['7z', '7za', '7zz']) {
      try {
        final ProcessResult result = await _runProcess(
          Platform.isWindows ? 'where' : 'which',
          <String>[name],
        );
        if (result.exitCode == 0) {
          final String path = (result.stdout as String)
              .trim()
              .split('\n')
              .first
              .trim();
          if (path.isNotEmpty && await _accept(path)) return path;
        }
      } catch (_) {
        // where / which 本身不存在：继续下一个候选。
      }
    }
    return null;
  }

  /// 候选通过版本门返回 true；过旧 / 认不出版本记入 [rejectedVersion] 并返回 false。
  Future<bool> _accept(String sevenZip) async {
    final SevenZipVersion? version = await _versionOf(sevenZip);
    if (version != null && version.compareTo(kMinSevenZipVersion) >= 0) {
      return true;
    }
    _rejectedVersion = version?.toString() ?? '未知';
    return false;
  }

  /// 无参运行 7-Zip 取 banner 解析版本；起不来或认不出返回 null。
  Future<SevenZipVersion?> _versionOf(String sevenZip) async {
    try {
      final ProcessResult result = await _runProcess(
        sevenZip,
        const <String>[],
      );
      return SevenZipVersion.parseBanner('${result.stdout}\n${result.stderr}');
    } catch (_) {
      return null;
    }
  }
}

/// 7-Zip 版本号（主.次）。
final class SevenZipVersion implements Comparable<SevenZipVersion> {
  const SevenZipVersion(this.major, this.minor);

  final int major;
  final int minor;

  /// 解析无参运行的 banner：`7-Zip 24.08 (x64)`、`7-Zip (a) 23.01 (x86)`、
  /// `7-Zip (z) 24.09 (x64)`、p7zip 的 `7-Zip [64] 16.02 : ...`。
  static SevenZipVersion? parseBanner(String banner) {
    final RegExpMatch? m = _banner.firstMatch(banner);
    if (m == null) return null;
    return SevenZipVersion(int.parse(m.group(1)!), int.parse(m.group(2)!));
  }

  static final RegExp _banner = RegExp(
    r'7-Zip(?:\s*\([a-z]\)|\s*\[\d+\])?\s+(\d+)\.(\d+)',
    caseSensitive: false,
  );

  @override
  int compareTo(SevenZipVersion other) =>
      major != other.major ? major - other.major : minor - other.minor;

  @override
  String toString() => '$major.${minor.toString().padLeft(2, '0')}';
}

/// 支持 `-smemx{size}g`（RAR 解包内存上限）的最低 7-Zip 版本：官方 history.txt 记载
/// 24.03（2024-03-23）才加入该开关；23.01 / 24.01 都不认识。
const SevenZipVersion kMinSevenZipVersion = SevenZipVersion(24, 3);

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
    ArchiveProcessRunner? runProcess,
    String? sevenZipOverride,
    SevenZipLocator? sevenZipLocator,
    ArchiveProbeFn? probe,
    ArchiveNativeExtractFn? nativeExtract,
    bool? passwordViaStdin,
    SevenZipProvisioner? sevenZipProvisioner,
  }) : _passwords = passwords,
       _runProcess = runProcess ?? runSevenZipProcess,
       _passwordViaStdin = passwordViaStdin ?? Platform.isWindows,
       _locator =
           sevenZipLocator ??
           SevenZipLocator(
             runProcess: runProcess,
             sevenZipOverride: sevenZipOverride,
             provisioner: sevenZipProvisioner,
           ),
       _probe = probe ?? _probeInBackground,
       _nativeExtract = nativeExtract ?? _extractInBackground;

  final ArchivePasswordProvider? _passwords;
  final ArchiveProcessRunner _runProcess;
  final SevenZipLocator _locator;
  final ArchiveProbeFn _probe;
  final ArchiveNativeExtractFn _nativeExtract;

  /// 7-Zip 的口令经标准输入给（缺省只在 Windows）。7-Zip 不给 `-p` 时会提示输入口令：
  /// Windows 版标准输入不是控制台就从管道读一行（随包 7-Zip 25 实测）；类 Unix 的
  /// p7zip / 7zz 编进 `getpass` 时直接读 `/dev/tty`，从终端启动的 app 会卡在终端上等输入，
  /// 所以那边仍经 `-p` 传（命令行参数对同机其它进程可见，是这条外部工具限制的代价）。
  final bool _passwordViaStdin;

  /// 这次 7-Zip 调用的口令开关（经标准输入时不带开关）。
  List<String> _passwordArgs(String? password) => _passwordViaStdin
      ? const <String>[]
      : <String>[password == null ? '-p-' : '-p$password'];

  /// 这次 7-Zip 调用的标准输入：一行口令（没有口令就给空行，加密包按「口令不对」失败，
  /// 与 `-p-` 一样不会挂起等输入）。
  String? _passwordStdin(String? password) =>
      _passwordViaStdin ? '${password ?? ''}\n' : null;

  SevenZipLocator get sevenZipLocator => _locator;

  /// 这个解包器的口令来源：构造注入，缺省进程级 [ArchivePasswords.provider]。
  ArchivePasswordProvider? get _passwordProvider =>
      _passwords ?? ArchivePasswords.provider;

  /// 这次解包能不能和用户对话（问口令、问要不要下载 7-Zip）：无头服务端没装口令来源、
  /// 后台扫描用 [StoredOnlyArchivePasswords]，都不能。
  bool get _interactive {
    final ArchivePasswordProvider? provider = _passwordProvider;
    return provider != null && provider is! StoredOnlyArchivePasswords;
  }

  /// 解 RAR 用的 7-Zip：本机找得到就用；找不到且能和用户对话时向宿主要一份（宿主装好后
  /// 仍由 [SevenZipLocator] 认它，照样过版本门）。要不到抛 `toolMissing` / `toolOutdated`。
  Future<String> _requireSevenZip(String archivePath) async {
    String? sevenZip = await _locator.find();
    if (sevenZip != null) return sevenZip;
    final SevenZipProvisioner? provisioner = _interactive
        ? _locator.provisioner
        : null;
    if (provisioner != null &&
        await provisioner.provision(
              SevenZipProvisionRequest(
                archivePath: archivePath,
                rejectedVersion: _locator.rejectedVersion,
              ),
            ) !=
            null) {
      sevenZip = await _locator.find();
      if (sevenZip != null) return sevenZip;
    }
    final String? tooOld = _locator.rejectedVersion;
    if (tooOld != null) {
      throw ArchiveUnpackException(
        ArchiveUnpackFailure.toolOutdated,
        archivePath,
        '7-Zip 版本过旧（找到 $tooOld，需 ≥ $kMinSevenZipVersion）',
      );
    }
    throw ArchiveUnpackException(ArchiveUnpackFailure.toolMissing, archivePath);
  }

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

  /// 只列条目名、不解包（7-Zip 命令行 `l`），给「按内容定性」的入口用（书籍拖放认
  /// 「装着一批书的 RAR」）。目录条目不在内。本机没有 7-Zip、条目表加密（要口令才列得出）、
  /// 列目录失败、或 7-Zip 子进程根本起不来（[ProcessException]：随包 / PATH 上的 7-Zip
  /// 被删、没执行权限、被杀软拦）时返回 null——调用方按「列不出名字」处理，不在定性阶段
  /// 向用户要口令。永不抛：定性入口（拖放 / 书籍框选文件）都直接 await 它。
  Future<List<String>?> listEntryNamesWithCli(String archivePath) async {
    final String? sevenZip = await _locator.find();
    if (sevenZip == null) return null;
    final _CliListing? listing;
    try {
      listing = await _cliList(sevenZip, archivePath, null);
    } on ArchiveUnpackException {
      return null;
    } on ProcessException {
      return null;
    }
    if (listing == null) return null;
    return <String>[
      for (final Map<String, String> entry in listing.entries)
        if (entry['Folder'] != '+') entry['Path']!,
    ];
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
    final String ext = p.extension(archivePath).toLowerCase();
    final bool viaCli =
        info.format == FfcArchiveFormat.rar ||
        (info.format == FfcArchiveFormat.unknown &&
            kRarArchiveExtensions.contains(ext));
    if (viaCli) {
      return _extractWithCli(
        archivePath,
        info.fingerprint,
        intoDir: intoDir,
        includeExtensions: includeExtensions,
        maxTotalBytes: maxTotalBytes,
        maxEntries: maxEntries,
      );
    }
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

    final ArchivePasswordProvider? provider = _passwordProvider;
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
  /// （同名文件覆盖，与 7-Zip `-aoa` 一致）。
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

  // ── RAR：7-Zip 命令行 ────────────────────────────────────────────────────────────

  static final RegExp _wrongPassword = RegExp(
    r'wrong password|can ?not open encrypted archive',
    caseSensitive: false,
  );

  Future<ArchiveUnpackResult> _extractWithCli(
    String archivePath,
    String fingerprint, {
    required String intoDir,
    required Set<String> includeExtensions,
    required int maxTotalBytes,
    required int maxEntries,
  }) async {
    final String sevenZip = await _requireSevenZip(archivePath);
    // 第一遍不带口令列目录：条目内容加密的包照样列得出（`Encrypted = +`），这份清单直接用来
    // 校验；条目表加密的包列不出，带口令后再列。
    _CliListing? listing = await _cliList(sevenZip, archivePath, null);
    final bool encrypted = listing == null || listing.encrypted;
    return _withPassword(
      archivePath: archivePath,
      fingerprint: fingerprint,
      encrypted: encrypted,
      intoDir: intoDir,
      attempt: (String? password, Directory staging) async {
        final _CliListing checked =
            listing ??
            await _cliList(sevenZip, archivePath, password) ??
            (throw const _NeedsPassword());
        listing = checked;
        checked.validate(
          archivePath,
          includeExtensions: includeExtensions,
          maxTotalBytes: maxTotalBytes,
          maxEntries: maxEntries,
        );
        final ProcessResult result = await _runProcess(sevenZip, <String>[
          'x',
          '-y',
          '-aoa',
          ..._passwordArgs(password),
          '-sccUTF-8',
          '-ssc-',
          // 对不可信压缩包恒带内存上限，与 fushi_compute/archive.rs 的 2 GiB 一致；
          // 不支持该开关的旧版 7-Zip 由 SevenZipLocator 的版本门挡在外面。
          '-smemx2g',
          '-o${staging.path}',
          for (final String e in includeExtensions) '-ir!*$e',
          // 之后一律按文件名解析：`-` 开头的包名不会被当成开关。
          '--',
          archivePath,
        ], stdin: _passwordStdin(password));
        if (result.exitCode != 0) {
          if (_wrongPassword.hasMatch('${result.stdout}\n${result.stderr}')) {
            throw const _NeedsPassword();
          }
          throw ArchiveUnpackException(
            ArchiveUnpackFailure.corrupt,
            archivePath,
            '7z exit ${result.exitCode}',
          );
        }
        return _countAndRejectLinks(archivePath, staging);
      },
    );
  }

  /// 列目录；条目表加密（要口令 / 口令不对）返回 null，其它失败抛。
  Future<_CliListing?> _cliList(
    String sevenZip,
    String archivePath,
    String? password,
  ) async {
    final ProcessResult result = await _runProcess(sevenZip, <String>[
      'l',
      '-slt',
      '-sccUTF-8',
      ..._passwordArgs(password),
      '--',
      archivePath,
    ], stdin: _passwordStdin(password));
    if (result.exitCode != 0) {
      if (_wrongPassword.hasMatch('${result.stdout}\n${result.stderr}')) {
        return null;
      }
      throw ArchiveUnpackException(
        ArchiveUnpackFailure.corrupt,
        archivePath,
        '7z list exit ${result.exitCode}',
      );
    }
    return _CliListing.parse(archivePath, result.stdout.toString());
  }

  static Future<int> _countAndRejectLinks(
    String archivePath,
    Directory staging,
  ) async {
    int files = 0;
    await for (final FileSystemEntity entity in staging.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is Link) {
        throw ArchiveUnpackException(
          ArchiveUnpackFailure.unsafeEntry,
          archivePath,
          'link ${entity.path}',
        );
      }
      if (entity is File) files++;
    }
    return files;
  }
}

/// `7z l -slt` 的解析结果。
final class _CliListing {
  const _CliListing(this.entries, {required this.encrypted});

  final List<Map<String, String>> entries;
  final bool encrypted;

  static _CliListing parse(String archivePath, String output) {
    final String normalized = output.replaceAll('\r\n', '\n');
    final int marker = normalized.indexOf('\n----------\n');
    if (marker < 0) {
      throw ArchiveUnpackException(
        ArchiveUnpackFailure.corrupt,
        archivePath,
        'unparseable 7-Zip listing',
      );
    }
    final List<Map<String, String>> entries = <Map<String, String>>[];
    bool encrypted = false;
    for (final String block
        in normalized.substring(marker + 12).split(RegExp(r'\n\s*\n'))) {
      final Map<String, String> fields = <String, String>{};
      for (final String line in block.split('\n')) {
        final int separator = line.indexOf(' = ');
        if (separator <= 0) continue;
        fields[line.substring(0, separator)] = line.substring(separator + 3);
      }
      final String? path = fields['Path'];
      if (path == null || path.isEmpty) continue;
      if (fields['Encrypted'] == '+') encrypted = true;
      entries.add(fields);
    }
    return _CliListing(entries, encrypted: encrypted);
  }

  /// 7-Zip `l -slt` 对 RAR5 会为每个普通条目输出空行 `Symbolic Link = `、
  /// `Hard Link = `、`Copy Link = `、`Alternate Stream = -`，不能用 `containsKey` 判。
  static bool _isUnsafeEntry(Map<String, String> fields, String path) {
    if (sanitizeArchiveEntryPath(path) == null) return true;
    if ((fields['Symbolic Link'] ?? '').trim().isNotEmpty) return true;
    if (fields['Alternate Stream']?.trim() == '+') return true;
    for (final String key in const <String>['Hard Link', 'Copy Link']) {
      final String target = (fields[key] ?? '').trim();
      if (target.isNotEmpty && sanitizeArchiveEntryPath(target) == null) {
        return true;
      }
    }
    return false;
  }

  /// 解压前校验：路径安全、无符号链接与 NTFS 备用流、（过滤后的）声明总量不超上限。
  void validate(
    String archivePath, {
    required Set<String> includeExtensions,
    required int maxTotalBytes,
    required int maxEntries,
  }) {
    int total = 0;
    int count = 0;
    for (final Map<String, String> fields in entries) {
      final String path = fields['Path']!;
      if (_isUnsafeEntry(fields, path)) {
        throw ArchiveUnpackException(
          ArchiveUnpackFailure.unsafeEntry,
          archivePath,
          path,
        );
      }
      if ((fields['Attributes'] ?? '').toUpperCase().contains('D') ||
          fields['Folder'] == '+') {
        continue;
      }
      if (includeExtensions.isNotEmpty &&
          !includeExtensions.contains(
            p.posix.extension(path.replaceAll('\\', '/')).toLowerCase(),
          )) {
        continue;
      }
      final int? size = int.tryParse(fields['Size'] ?? '');
      if (size == null || size < 0) {
        throw ArchiveUnpackException(
          ArchiveUnpackFailure.corrupt,
          archivePath,
          'invalid entry size: $path',
        );
      }
      total += size;
      count++;
      if ((maxTotalBytes > 0 && total > maxTotalBytes) ||
          (maxEntries > 0 && count > maxEntries)) {
        throw ArchiveUnpackException(
          ArchiveUnpackFailure.tooLarge,
          archivePath,
        );
      }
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

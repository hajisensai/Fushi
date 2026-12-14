// 找不到可用的 7-Zip 时 ArchiveUnpacker 经 SevenZipProvisioner 向宿主要一份；
// kSevenZipTool 的钉死表与随包脚本对齐（守卫）。RAR 走注入的假 7-Zip 进程。
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/utils/archive/archive_unpacker.dart';
import 'package:fushi_engine/utils/archive/seven_zip_tool.dart';
import 'package:fushi_engine/utils/tools/pinned_tool.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _provisioned = '/provisioned/7zz';

final class _FakeProvisioner implements SevenZipProvisioner {
  _FakeProvisioner({this.grants = true, this.installedPath});

  /// [provision] 时装不装。
  final bool grants;
  String? installedPath;
  final List<SevenZipProvisionRequest> requests = <SevenZipProvisionRequest>[];

  @override
  Future<String?> installed() async => installedPath;

  @override
  Future<String?> provision(SevenZipProvisionRequest request) async {
    requests.add(request);
    if (grants) installedPath = _provisioned;
    return installedPath;
  }
}

final class _Passwords implements ArchivePasswordProvider {
  const _Passwords();

  @override
  Future<ArchivePasswordAnswer?> ask(ArchivePasswordRequest request) async =>
      null;
  @override
  Future<void> forget(String fingerprint) async {}
  @override
  Future<void> remember(String fingerprint, String password) async {}
  @override
  Future<String?> remembered(String fingerprint) async => null;
}

const String _listing =
    'Path = a.rar\nType = Rar5\n\n----------\n'
    'Path = 001.png\nSize = 3\nEncrypted = -\n\n';

void main() {
  late Directory tmp;
  late File rar;
  late List<String> ran;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('seven_zip_provisioning_');
    rar = File(p.join(tmp.path, 'a.rar'))
      ..writeAsBytesSync(
        Uint8List.fromList(<int>[
          0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00, //
          ...List<int>.filled(64, 0),
        ]),
      );
    ran = <String>[];
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// 假进程：PATH 上的 7-Zip 是 [pathVersion]（null = 没有）；宿主装的那份是 26.02。
  ArchiveProcessRunner runner({
    String? pathVersion,
  }) => (String exe, List<String> args, {String? stdin}) async {
    ran.add('$exe ${args.join(' ')}'.trim());
    if (exe == 'where' || exe == 'which') {
      return pathVersion == null
          ? ProcessResult(1, 1, '', '')
          : ProcessResult(1, 0, '/old/${args.single}\n', '');
    }
    if (args.isEmpty) {
      return ProcessResult(
        1,
        0,
        exe == _provisioned
            ? '\n7-Zip (z) 26.02 (x64) : Copyright (c) 1999-2026 Igor Pavlov\n'
            : '\n7-Zip [64] $pathVersion : Copyright (c) Igor Pavlov\n',
        '',
      );
    }
    expect(exe, _provisioned, reason: '只该用宿主装的那份干活：$args');
    if (args.first == 'l') return ProcessResult(1, 0, _listing, '');
    final String out = args
        .firstWhere((String a) => a.startsWith('-o'))
        .substring(2);
    File(p.join(out, '001.png')).writeAsStringSync('png');
    return ProcessResult(1, 0, '', '');
  };

  ArchiveUnpacker unpacker(
    _FakeProvisioner provisioner, {
    ArchivePasswordProvider? passwords = const _Passwords(),
    String? pathVersion,
  }) => ArchiveUnpacker(
    passwords: passwords,
    runProcess: runner(pathVersion: pathVersion),
    sevenZipProvisioner: provisioner,
  );

  Matcher failsWith(ArchiveUnpackFailure failure) => throwsA(
    isA<ArchiveUnpackException>().having(
      (ArchiveUnpackException e) => e.failure,
      'failure',
      failure,
    ),
  );

  group('ArchiveUnpacker × SevenZipProvisioner', () {
    test('本机没有 7-Zip：向宿主要一份，装好后接着解', () async {
      final _FakeProvisioner provisioner = _FakeProvisioner();
      final ArchiveUnpackResult r = await unpacker(
        provisioner,
      ).extract(rar.path, intoDir: p.join(tmp.path, 'out'));
      expect(r.files, 1);
      expect(provisioner.requests, hasLength(1));
      expect(provisioner.requests.single.archivePath, rar.path);
      expect(provisioner.requests.single.rejectedVersion, isNull);
    });

    test('本机的 7-Zip 太旧：请求带上被拒的版本；装好后用新的那份', () async {
      final _FakeProvisioner provisioner = _FakeProvisioner();
      final ArchiveUnpackResult r = await unpacker(
        provisioner,
        pathVersion: '22.01',
      ).extract(rar.path, intoDir: p.join(tmp.path, 'out'));
      expect(r.files, 1);
      expect(provisioner.requests.single.rejectedVersion, '22.01');
    });

    test('用户不要 / 下载失败：仍按原因失败（没有 → toolMissing，太旧 → toolOutdated）', () async {
      await expectLater(
        unpacker(
          _FakeProvisioner(grants: false),
        ).extract(rar.path, intoDir: p.join(tmp.path, 'out')),
        failsWith(ArchiveUnpackFailure.toolMissing),
      );
      await expectLater(
        unpacker(
          _FakeProvisioner(grants: false),
          pathVersion: '22.01',
        ).extract(rar.path, intoDir: p.join(tmp.path, 'out')),
        failsWith(ArchiveUnpackFailure.toolOutdated),
      );
    });

    test('不能和用户对话（没有口令来源 / 后台扫描只用记住的口令）：不问宿主', () async {
      for (final ArchivePasswordProvider? passwords
          in <ArchivePasswordProvider?>[
            null,
            const StoredOnlyArchivePasswords(_Passwords()),
          ]) {
        final _FakeProvisioner provisioner = _FakeProvisioner();
        await expectLater(
          unpacker(
            provisioner,
            passwords: passwords,
          ).extract(rar.path, intoDir: p.join(tmp.path, 'out')),
          failsWith(ArchiveUnpackFailure.toolMissing),
        );
        expect(provisioner.requests, isEmpty);
      }
    });

    test('宿主已经装好：定位器直接认它，不再问；后台扫描也用得上', () async {
      final _FakeProvisioner provisioner = _FakeProvisioner(
        installedPath: _provisioned,
      );
      final ArchiveUnpackResult r = await unpacker(
        provisioner,
        passwords: const StoredOnlyArchivePasswords(_Passwords()),
      ).extract(rar.path, intoDir: p.join(tmp.path, 'out'));
      expect(r.files, 1);
      expect(provisioner.requests, isEmpty);
    });

    test('定位器记住「本机没有」之后宿主才装上：下一次 find 认得到，且不重跑 PATH 探测', () async {
      final _FakeProvisioner provisioner = _FakeProvisioner();
      final SevenZipLocator locator = SevenZipLocator(
        runProcess: runner(),
        provisioner: provisioner,
      );
      expect(await locator.find(), isNull);
      final int probes = ran.length;
      expect(await locator.find(), isNull);
      expect(ran.length, probes, reason: '没有新候选时不该再起进程');

      provisioner.installedPath = _provisioned;
      expect(await locator.find(), _provisioned);
      expect(ran.sublist(probes), <String>[_provisioned]);
    });
  });

  group('kSevenZipTool 钉死表', () {
    // 测试 CWD = packages/fushi_engine。
    final String bundleScript = File(
      '../../tools/bundle_7za.ps1',
    ).readAsStringSync();
    final String version = RegExp(
      r"\$Version = '([0-9.]+)'",
    ).firstMatch(bundleScript)!.group(1)!;

    test('版本与 Windows 随包脚本一致（升 7-Zip 时两边一起改）', () {
      expect(kSevenZipTool.version, version);
    });

    test('桌面三端都有发行包，移动端没有', () {
      expect(kSevenZipTool.packages.keys.toSet(), <Abi>{
        Abi.windowsX64,
        Abi.macosArm64,
        Abi.macosX64,
        Abi.linuxX64,
        Abi.linuxArm64,
      });
    });

    test('每个包钉死字节数与 SHA-256，URL 带版本且不会被原地替换', () {
      final String compact = version.replaceAll('.', '');
      kSevenZipTool.packages.forEach((Abi abi, PinnedToolPackage pkg) {
        expect(pkg.sha256, matches(RegExp(r'^[0-9a-f]{64}$')), reason: '$abi');
        expect(pkg.sizeBytes, greaterThan(1 << 20), reason: '$abi');
        if (abi == Abi.windowsX64) {
          // 本仓 vendored-binaries release：按内容寻址（文件名带 sha256 前 16 位）。
          expect(
            pkg.url,
            'https://github.com/hajisensai/Fushi/releases/download/'
            'vendored-binaries/'
            '${pkg.sha256.substring(0, 16)}-7zip-$version-windows-x64.zip',
          );
          expect(pkg.format, PinnedToolArchiveFormat.zip);
          expect(pkg.executable, '7z.exe');
        } else {
          // 官方 release：tag 就是版本号。
          expect(
            pkg.url,
            matches(
              RegExp(
                '^https://github\\.com/ip7z/7zip/releases/download/'
                '${RegExp.escape(version)}/7z$compact-'
                r'(mac|linux-x64|linux-arm64)\.tar\.xz$',
              ),
            ),
            reason: '$abi',
          );
          expect(pkg.format, PinnedToolArchiveFormat.tarXz);
          expect(pkg.executable, '7zz');
        }
      });
    });

    test('Windows 包的打包脚本在，且收的就是随包脚本取出的那三个文件', () {
      final String packer = File(
        '../../tools/package_7zip_windows.py',
      ).readAsStringSync();
      for (final String member in <String>['7z.exe', '7z.dll', 'License.txt']) {
        expect(packer, contains('"$member"'));
        expect(bundleScript, contains("'$member'"));
      }
    });
  });
}

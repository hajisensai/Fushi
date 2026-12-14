// PinnedToolInstaller：下载（注入的 GET）→ 整包校验 → 解包（注入）→ 原子落位。
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/tools/pinned_tool.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  final List<int> body = utf8.encode('pretend this is an archive');
  final String digest = sha256.convert(body).toString();

  PinnedTool tool({String version = '1.0', String? hash, int? size}) =>
      PinnedTool(
        id: 'demo',
        version: version,
        packages: <Abi, PinnedToolPackage>{
          Abi.linuxX64: PinnedToolPackage(
            url: 'https://example.invalid/demo-$version.tar.xz',
            sizeBytes: size ?? body.length,
            sha256: hash ?? digest,
            format: PinnedToolArchiveFormat.tarXz,
            executable: 'bin/demo',
          ),
        },
      );

  setUp(() => root = Directory.systemTemp.createTempSync('pinned_tool_'));
  tearDown(() => root.deleteSync(recursive: true));

  PinnedToolInstaller installer({
    Abi abi = Abi.linuxX64,
    List<int>? served,
    List<Uri>? requests,
    PinnedToolExtract? extract,
  }) => PinnedToolInstaller(
    root: () async => root,
    httpClientFactory: HttpClient.new,
    abi: abi,
    open: (HttpClient _, Uri uri, Map<String, String> _) async {
      requests?.add(uri);
      return ResumableDownloadResponse.bytes(
        statusCode: 200,
        body: served ?? body,
      );
    },
    extract:
        extract ??
        (PinnedToolArchiveFormat format, String archive, String into) async {
          expect(format, PinnedToolArchiveFormat.tarXz);
          expect(File(archive).readAsBytesSync(), body);
          File(p.join(into, 'bin', 'demo'))
            ..createSync(recursive: true)
            ..writeAsStringSync('exe');
        },
  );

  List<String> toolDirEntries() => Directory(
    p.join(root.path, 'demo'),
  ).listSync().map((FileSystemEntity e) => p.basename(e.path)).toList()..sort();

  test('装好：可执行文件落在 <root>/<id>/<version>-<sha16>/，下载件与暂存目录不留', () async {
    final List<Uri> requests = <Uri>[];
    final List<int> progress = <int>[];
    final PinnedToolInstaller i = installer(requests: requests);
    expect(await i.installedExecutable(tool()), isNull);

    final String exe = await i.install(
      tool(),
      onProgress: (int received, int total) {
        expect(total, body.length);
        progress.add(received);
      },
    );

    final String dirName = '1.0-${digest.substring(0, 16)}';
    expect(exe, p.join(root.path, 'demo', dirName, 'bin', 'demo'));
    expect(File(exe).readAsStringSync(), 'exe');
    expect(await i.installedExecutable(tool()), exe);
    expect(toolDirEntries(), <String>[dirName]);
    expect(requests, hasLength(1));
    expect(progress.last, body.length);
  });

  test('已装好：不再联网、不再解包', () async {
    await installer().install(tool());
    final String exe = await installer(
      extract: (PinnedToolArchiveFormat _, String _, String _) async =>
          fail('不应再解包'),
      requests: null,
      served: const <int>[],
    ).install(tool());
    expect(File(exe).existsSync(), isTrue);
  });

  test('SHA-256 不符：integrity，不解包、不落位', () async {
    await expectLater(
      installer(
        served: utf8.encode('pretend this is an archive!'.substring(1)),
        extract: (PinnedToolArchiveFormat _, String _, String _) async =>
            fail('校验没过不应解包'),
      ).install(tool()),
      throwsA(
        isA<PinnedToolInstallException>().having(
          (PinnedToolInstallException e) => e.failure,
          'failure',
          PinnedToolInstallFailure.integrity,
        ),
      ),
    );
    expect(await installer().installedExecutable(tool()), isNull);
    expect(toolDirEntries(), isEmpty);
  });

  test('字节数不符：integrity', () async {
    await expectLater(
      installer().install(tool(size: body.length + 1)),
      throwsA(
        isA<PinnedToolInstallException>().having(
          (PinnedToolInstallException e) => e.failure,
          'failure',
          PinnedToolInstallFailure.integrity,
        ),
      ),
    );
    expect(await installer().installedExecutable(tool()), isNull);
  });

  test('解出来没有可执行文件 / 解包抛：extract，暂存目录清掉', () async {
    for (final PinnedToolExtract extract in <PinnedToolExtract>[
      (PinnedToolArchiveFormat _, String _, String into) async =>
          File(p.join(into, 'readme.txt')).writeAsStringSync('x'),
      (PinnedToolArchiveFormat _, String _, String _) async =>
          throw const ProcessException('tar', <String>[], 'boom', 2),
    ]) {
      await expectLater(
        installer(extract: extract).install(tool()),
        throwsA(
          isA<PinnedToolInstallException>().having(
            (PinnedToolInstallException e) => e.failure,
            'failure',
            PinnedToolInstallFailure.extract,
          ),
        ),
      );
      expect(await installer().installedExecutable(tool()), isNull);
      expect(
        toolDirEntries().where((String n) => n.contains('.installing-')),
        isEmpty,
      );
    }
  });

  test('换版本：装好新版后旧版目录删掉', () async {
    final String old = await installer().install(tool());
    final String next = await installer().install(tool(version: '2.0'));
    expect(File(old).existsSync(), isFalse);
    expect(File(next).existsSync(), isTrue);
    expect(toolDirEntries(), <String>['2.0-${digest.substring(0, 16)}']);
  });

  test('同名目录在但可执行文件被删了：重装', () async {
    final String exe = await installer().install(tool());
    File(exe).deleteSync();
    expect(await installer().installedExecutable(tool()), isNull);
    expect(await installer().install(tool()), exe);
    expect(File(exe).existsSync(), isTrue);
  });

  test('本平台没有发行包：packageOf / installedExecutable 为 null，install 抛', () async {
    final PinnedToolInstaller i = installer(abi: Abi.androidArm64);
    expect(i.packageOf(tool()), isNull);
    expect(await i.installedExecutable(tool()), isNull);
    await expectLater(i.install(tool()), throwsUnsupportedError);
  });

  test('已取消：cancelled，不落位', () async {
    final PinnedToolInstallCancel cancel = PinnedToolInstallCancel()..cancel();
    await expectLater(
      installer().install(tool(), cancel: cancel),
      throwsA(
        isA<PinnedToolInstallException>().having(
          (PinnedToolInstallException e) => e.failure,
          'failure',
          PinnedToolInstallFailure.cancelled,
        ),
      ),
    );
    expect(await installer().installedExecutable(tool()), isNull);
  });
}

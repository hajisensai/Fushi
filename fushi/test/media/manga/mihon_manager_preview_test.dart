import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';

/// 扩展「装之前先试用」的生命周期不变量。
///
/// 这个功能唯一的安全承诺不是「没跑代码」——预览必须真跑扩展代码，否则拿不到
/// 任何内容（Mihon 扩展是代码不是配置）。承诺是**不留痕迹**：
/// 预览不写 `manga_extensions` / `manga_online_sources`，不写受信任签名表，
/// 放弃时把落地的 APK 删干净。本文件守的就是这条线。
///
/// Android 特有的那一步（`installPrivateExtension` 把文件放进 `filesDir/exts`，
/// 放弃时 `uninstallPrivateExtension` 删掉）在宿主平台上跑不到——`Platform.isAndroid`
/// 恒为 false，也无法在单测里伪造。所以这里守的是**平台无关的那部分**：库里零
/// 痕迹、temp 文件按 keep 语义处置、拒绝对已安装扩展预览、崩溃标记会被清理。
void main() {
  late Directory root;
  late FushiDatabase database;
  late _PreviewRuntime runtime;
  late MihonManager manager;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-mihon-preview-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    runtime = _PreviewRuntime();
    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
    );
    await manager.initialise();
  });

  tearDown(() async {
    manager.dispose();
    await database.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<MihonInstallProposal> prepare(List<int> bytes) async {
    final File apk = File('${root.path}${Platform.pathSeparator}fixture.apk');
    await apk.writeAsBytes(bytes, flush: true);
    return manager.prepareLocalInstall(apk.path);
  }

  test('预览拿得到源，但库里一点痕迹都不留', () async {
    final MihonPreviewSession session = await manager.beginPreview(
      await prepare(<int>[1, 2, 3]),
    );

    expect(session.sources, hasLength(1));
    expect(session.sources.single.name, 'Fixture source');
    // 扩展引用指向 staged 的那份文件，不是 extensions/ 下的常驻路径。
    expect(session.extension.packageName, 'org.example.fixture');

    // 这三张表是「已安装」的唯一真相源：一条都不能多。
    expect(await database.getMangaExtensions(), isEmpty);
    expect(await database.getMangaOnlineSources(), isEmpty);
    expect(await database.isMangaSignerTrusted('aabb'), isFalse);
    // manager 的内存视图同样不该出现它，否则会渗进「浏览」视图。
    expect(manager.installed, isEmpty);
    expect(manager.sources, isEmpty);

    await manager.endPreview(session, keep: false);
  });

  test('放弃预览会把 staged 的 APK 删干净', () async {
    final MihonInstallProposal proposal = await prepare(<int>[1, 2, 3]);
    final MihonPreviewSession session = await manager.beginPreview(proposal);
    expect(await File(proposal.tempPath).exists(), isTrue);

    await manager.endPreview(session, keep: false);

    expect(
      await File(proposal.tempPath).exists(),
      isFalse,
      reason: '放弃后不该留下最大 100 MiB 的半成品',
    );
    expect(await _stagedApks(root), isEmpty);
  });

  test('接受预览会保留 staged 的 APK 给 commitInstall 复用', () async {
    final MihonInstallProposal proposal = await prepare(<int>[1, 2, 3]);
    final MihonPreviewSession session = await manager.beginPreview(proposal);

    await manager.endPreview(session, keep: true);

    expect(
      await File(proposal.tempPath).exists(),
      isTrue,
      reason: 'keep 语义就是「接着要装」，删了 commitInstall 就没东西可搬',
    );
    // 但仍然只是 staged：在 commitInstall 之前，库里依旧什么都没有。
    expect(await database.getMangaExtensions(), isEmpty);
  });

  test('预览完接着安装，走的是同一份文件且真的落库', () async {
    final MihonInstallProposal proposal = await prepare(<int>[1, 2, 3]);
    final MihonPreviewSession session = await manager.beginPreview(proposal);
    await manager.endPreview(session, keep: true);

    await manager.commitInstall(proposal, trustSigner: true);

    final MangaExtensionRow? row = await database.getMangaExtension(
      'org.example.fixture',
    );
    expect(row, isNotNull);
    expect(row!.versionCode, 1);
    expect(await database.getMangaOnlineSources(), hasLength(1));
    expect(await database.isMangaSignerTrusted('aabb'), isTrue);
    expect(
      await _stagedApks(root),
      isEmpty,
      reason: 'commitInstall 应该把 staged 文件搬走或删掉，不留残骸',
    );
  });

  test('已安装的扩展不给预览（会顶掉用户正在用的那份）', () async {
    final MihonInstallProposal first = await prepare(<int>[1, 2, 3]);
    await manager.commitInstall(first, trustSigner: true);

    runtime.versionCode = 2;
    final MihonInstallProposal update = await prepare(<int>[4, 5, 6]);
    await expectLater(
      manager.beginPreview(update),
      throwsA(
        isA<MihonRuntimeException>().having(
          (MihonRuntimeException error) => error.code,
          'code',
          'PREVIEW_ALREADY_INSTALLED',
        ),
      ),
    );
  });

  test('扩展一个源都不给时预览失败，且不留残骸', () async {
    runtime.emptySources = true;
    final MihonInstallProposal proposal = await prepare(<int>[1, 2, 3]);

    await expectLater(
      manager.beginPreview(proposal),
      throwsA(
        isA<MihonRuntimeException>().having(
          (MihonRuntimeException error) => error.code,
          'code',
          'NO_SOURCES',
        ),
      ),
    );

    expect(await File(proposal.tempPath).exists(), isFalse);
    expect(await _previewMarker(root).exists(), isFalse);
    expect(await database.getMangaExtensions(), isEmpty);
  });

  test('取消安装提案会把已下载的 APK 丢掉', () async {
    final MihonInstallProposal proposal = await prepare(<int>[1, 2, 3]);
    expect(await File(proposal.tempPath).exists(), isTrue);

    await manager.discardProposal(proposal);

    expect(await File(proposal.tempPath).exists(), isFalse);
  });

  // 复审：keep 之后用户在签名确认框点取消（或 commit 失败），作用域收尾只删了
  // tmp——Android 私有目录里那份已经落地的扩展没人卸，keep 时又清了标记，下次
  // 启动也认不出来。现在预览的收尾跟着提案走：标记留到结清，丢弃按放弃预览删。
  // （卸私有目录那一步只在 Android 上跑，这里守平台无关的部分：标记 / 槽位 /
  // 运行时失效 / 暂存包。）
  test('预览 → 决定装 → 没 commit 就结束作用域：按放弃预览收尾', () async {
    final File apk = File('${root.path}${Platform.pathSeparator}fixture.apk');
    await apk.writeAsBytes(<int>[1, 2, 3], flush: true);
    late MihonInstallProposal kept;

    await manager.withLocalInstallProposal(apk.path, (
      MihonInstallProposal proposal,
    ) async {
      kept = proposal;
      final bool install = await manager.previewInstallProposal(
        proposal,
        (MihonPreviewSession session) async => true,
      );
      expect(install, isTrue);
      // 还没结清：崩在这里时下次启动要能认出私有目录里的孤儿。
      expect(await _previewMarker(root).exists(), isTrue);
      expect(await File(proposal.tempPath).exists(), isTrue);
      // 预览槽位也还占着。
      await expectLater(
        manager.beginPreview(proposal),
        throwsA(
          isA<MihonRuntimeException>().having(
            (MihonRuntimeException error) => error.code,
            'code',
            'PREVIEW_IN_PROGRESS',
          ),
        ),
      );
      runtime.invalidatedPackages.clear();
      // 用户在签名确认框点了取消：不 commit。
    });

    expect(await _previewMarker(root).exists(), isFalse);
    expect(await File(kept.tempPath).exists(), isFalse);
    expect(runtime.invalidatedPackages, <String>['org.example.fixture']);
    expect(manager.isExtensionBusy('org.example.fixture'), isFalse);
    expect(await database.getMangaExtensions(), isEmpty);
    // 槽位已放开：可以再开一次预览。
    final MihonPreviewSession again = await manager.beginPreview(
      await prepare(<int>[1, 2, 3]),
    );
    await manager.endPreview(again, keep: false);
  });

  test('预览 → 决定装 → commit 失败：同样按放弃预览收尾', () async {
    final MihonInstallProposal proposal = await prepare(<int>[1, 2, 3]);
    final MihonPreviewSession session = await manager.beginPreview(proposal);
    await manager.endPreview(session, keep: true);

    // 签名没被信任、也没勾信任：commit 抛 SIGNER_NOT_TRUSTED。
    await expectLater(
      manager.commitInstall(proposal, trustSigner: false),
      throwsA(isA<MihonRuntimeException>()),
    );

    expect(await _previewMarker(root).exists(), isFalse);
    expect(await File(proposal.tempPath).exists(), isFalse);
    expect(manager.isExtensionBusy('org.example.fixture'), isFalse);
    final MihonPreviewSession again = await manager.beginPreview(
      await prepare(<int>[1, 2, 3]),
    );
    await manager.endPreview(again, keep: false);
  });

  test('预览 → 决定装 → commit 成功：清掉崩溃恢复标记', () async {
    final MihonInstallProposal proposal = await prepare(<int>[1, 2, 3]);
    final MihonPreviewSession session = await manager.beginPreview(proposal);
    await manager.endPreview(session, keep: true);
    expect(await _previewMarker(root).exists(), isTrue);

    await manager.commitInstall(proposal, trustSigner: true);

    expect(await _previewMarker(root).exists(), isFalse);
    expect(manager.installed, hasLength(1));
  });

  // 复审：keep 之后的收尾曾按「_commitInstall 整个调用有没有正常返回」判装没装
  // 上。事务提交后的运行时失效 / reload 一抛，就按放弃预览去卸私有目录里那份，
  // 留下库里有行、文件却没了的扩展。现在以落库事实为准。
  test('预览 → 决定装 → 落库后运行时失效抛错：按已装上收尾，不按放弃预览', () async {
    final MihonInstallProposal proposal = await prepare(<int>[1, 2, 3]);
    final MihonPreviewSession session = await manager.beginPreview(proposal);
    await manager.endPreview(session, keep: true);
    runtime.invalidatedPackages.clear();
    runtime.invalidateError = const MihonRuntimeException('BOOM', 'invalidate');

    await expectLater(
      manager.commitInstall(proposal, trustSigner: true),
      throwsA(isA<MihonRuntimeException>()),
    );

    expect(await database.getMangaExtension('org.example.fixture'), isNotNull);
    expect(await database.getMangaOnlineSources(), hasLength(1));
    // 只有 commit 自己那一次失效；放弃预览的收尾（会再失效一次、Android 上卸
    // 私有目录）没有走。
    expect(runtime.invalidatedPackages, <String>['org.example.fixture']);
    expect(await _previewMarker(root).exists(), isFalse);
    expect(await _stagedApks(root), isEmpty);
    expect(manager.isExtensionBusy('org.example.fixture'), isFalse);
  });

  // 第 6 轮复审：落库后删旧版备份抛 FileSystemException 时，后面的运行时失效与
  // reload 被跳过——sidecar 继续跑旧代码、installed 还是旧列表，调用方还收到
  // 「安装失败」，可库里已是新版。落库后的收尾只尽力，失效与 reload 一定执行。
  test('升级落库后删旧版备份失败：仍失效运行时、reload，不报安装失败', () async {
    await manager.commitInstall(
      await prepare(<int>[1, 2, 3]),
      trustSigner: true,
    );
    runtime.versionCode = 2;
    final MihonInstallProposal upgrade = await prepare(<int>[4, 5, 6]);
    runtime.invalidatedPackages.clear();
    final int loggedBefore = ErrorLogService.instance.entries.length;

    await IOOverrides.runZoned<Future<void>>(
      () => manager.commitInstall(upgrade, trustSigner: true),
      createFile: (String path) {
        final File real = Zone.root.run<File>(() => File(path));
        return path.endsWith('.previous') ? _UndeletableFile(real) : real;
      },
    );

    expect(
      (await database.getMangaExtension('org.example.fixture'))!.versionCode,
      2,
    );
    expect(runtime.invalidatedPackages, <String>['org.example.fixture']);
    expect(
      manager.installed.single.versionCode,
      2,
      reason: '落库后必须 reload，内存列表不能停在旧版',
    );
    expect(
      ErrorLogService.instance.entries
          .skip(loggedBefore)
          .map((ErrorLogEntry e) => e.source),
      contains(contains('MihonManager.previousApk')),
      reason: '删不掉的备份要记进错误日志',
    );
    expect(manager.isExtensionBusy('org.example.fixture'), isFalse);
  });

  test('上次进程在预览中途被杀，下次启动清掉标记和半成品', () async {
    // 直接伪造崩溃现场：标记还在、staged APK 还在、库里没有对应记录。
    manager.dispose();
    final File marker = _previewMarker(root);
    await marker.parent.create(recursive: true);
    await marker.writeAsString('org.example.orphan', flush: true);
    final File staged = File(
      '${root.path}${Platform.pathSeparator}tmp'
      '${Platform.pathSeparator}extension-deadbeef.apk.part',
    );
    await staged.writeAsBytes(<int>[9], flush: true);

    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
    );
    await manager.initialise();

    expect(
      await marker.exists(),
      isFalse,
      reason: '标记不清掉，下次预览同一个包时判断孤儿的依据就是脏的',
    );
    expect(
      await staged.exists(),
      isFalse,
      reason: '半成品 APK 每个最大 100 MiB，崩一次留一个',
    );
  });
}

File _previewMarker(Directory root) => File(
  '${root.path}${Platform.pathSeparator}tmp'
  '${Platform.pathSeparator}preview-pending',
);

Future<List<FileSystemEntity>> _stagedApks(Directory root) async {
  final Directory tmp = Directory('${root.path}${Platform.pathSeparator}tmp');
  if (!await tmp.exists()) return const <FileSystemEntity>[];
  return tmp
      .list()
      .where((FileSystemEntity entity) => entity.path.endsWith('.apk.part'))
      .toList();
}

/// 删不掉的文件：模拟 Windows 上被杀软 / 索引器占着的旧版备份（`*.previous`）。
class _UndeletableFile extends Fake implements File {
  _UndeletableFile(this._real);

  final File _real;

  @override
  String get path => _real.path;

  @override
  Future<bool> exists() => _real.exists();

  @override
  bool existsSync() => _real.existsSync();

  @override
  Future<File> rename(String newPath) => _real.rename(newPath);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw FileSystemException('locked', path);
}

class _PreviewRuntime extends Fake implements MihonRuntime {
  int versionCode = 1;
  bool emptySources = false;

  @override
  Future<MihonExtensionInspection> inspectExtension(String apkPath) async =>
      MihonExtensionInspection(
        packageName: 'org.example.fixture',
        name: 'Fixture extension',
        apkVersionCode: versionCode,
        versionName: '1.6.$versionCode',
        libVersion: '1.6',
        signerSha256: 'aabb',
        sourceClasses: const <String>['FixtureSource'],
      );

  @override
  Future<String> installPrivateExtension(String apkPath) async => apkPath;

  @override
  Future<void> uninstallPrivateExtension(String packageName) async {}

  @override
  Future<List<MihonSource>> listSources(
    MihonExtensionRef extension, {
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async {
    if (emptySources) return const <MihonSource>[];
    return const <MihonSource>[
      MihonSource(
        extensionPackage: 'org.example.fixture',
        id: '9223372036854775807',
        name: 'Fixture source',
        language: 'en',
        baseUrl: 'https://source.example',
      ),
    ];
  }

  final List<String> invalidatedPackages = <String>[];
  final List<List<String>> invalidatedBatches = <List<String>>[];

  /// 非空时 [invalidateExtension] 记下调用后抛它（模拟平台调用失败）。
  Exception? invalidateError;

  @override
  Future<void> invalidateExtension(String packageName) async {
    invalidatedPackages.add(packageName);
    final Exception? error = invalidateError;
    if (error != null) throw error;
  }

  @override
  Future<void> invalidateExtensions(Iterable<String> packageNames) async {
    invalidatedBatches.add(packageNames.toList(growable: false));
    invalidatedPackages.addAll(packageNames);
  }

  @override
  Future<void> dispose() async {}
}

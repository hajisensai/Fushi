import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/onboarding/recommended_pack.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_controller.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:path/path.dart' as p;

/// 推荐包已下线：controller 只剩「按磁盘定阶段」与「删除遗留包」。
///
/// 磁盘有三种状态（空 / 半截 / 完整），状态机就得有三个阶段：把半截折回 idle，
/// 「躺着 3 GB 半截」就与「什么都没有」不可区分，迷你条不渲染，那 3 GB 既看不见
/// 也删不掉（BUG-2165）。
void main() {
  late Directory packDir;

  setUp(() {
    packDir = Directory.systemTemp.createTempSync('recommended_pack_ctl');
  });

  tearDown(() {
    if (packDir.existsSync()) packDir.deleteSync(recursive: true);
  });

  File completedPackFile() {
    final File file = File(p.join(packDir.path, kRecommendedPackFileName));
    file.writeAsStringSync('pack');
    return file;
  }

  /// 单流续传的半截文件：`<包名>.part`，长度就是已下字节。
  File partialPackFile(int bytes) {
    final File file = File(
      p.join(packDir.path, '$kRecommendedPackFileName.part'),
    );
    file.writeAsBytesSync(List<int>.filled(bytes, 0));
    return file;
  }

  /// 分片路的半截：`.mpart` 是**预分配**到完整大小的，进度只在 `.mpart.json` 里。
  void partialMultiPartFiles({
    required int allocated,
    required List<int> parts,
  }) {
    File(
      p.join(packDir.path, '$kRecommendedPackFileName.mpart'),
    ).writeAsBytesSync(List<int>.filled(allocated, 0));
    final String entries = <String>[
      for (int i = 0; i < parts.length; i += 1) '"$i":${parts[i]}',
    ].join(',');
    File(
      p.join(packDir.path, '$kRecommendedPackFileName.mpart.json'),
    ).writeAsStringSync('{"parts":{$entries}}');
  }

  RecommendedPackDownloadController newController() {
    final RecommendedPackDownloadController controller =
        RecommendedPackDownloadController(
          packDirectory: () => packDir,
          showOutcome: (String message, ToastSeverity severity) {},
        );
    addTearDown(controller.dispose);
    return controller;
  }

  test('进场对盘：磁盘上已下好的整包 → downloaded', () async {
    final RecommendedPackDownloadController controller = newController();
    completedPackFile();
    await controller.prepareDiskState();
    expect(controller.stage.value, RecommendedPackDownloadStage.downloaded);
    expect(controller.isActive, isTrue);
  });

  test('进场对盘：单流半截 → paused，并读出已下字节', () async {
    partialPackFile(2048);
    final RecommendedPackDownloadController controller = newController();

    await controller.prepareDiskState();

    expect(controller.stage.value, RecommendedPackDownloadStage.paused);
    expect(controller.isActive, isTrue, reason: '可见入口的判据必须认得半截');
    expect(controller.receivedBytes.value, 2048);
  });

  test('进场对盘：分片半截读进度文件求和，不把预分配长度当已下', () async {
    // `.mpart` 预分配到 1 MB，实际只下了 300 字节。读文件长度会显示「占用 1 MB」。
    partialMultiPartFiles(allocated: 1024 * 1024, parts: <int>[100, 200]);
    final RecommendedPackDownloadController controller = newController();

    await controller.prepareDiskState();

    expect(controller.stage.value, RecommendedPackDownloadStage.paused);
    expect(controller.receivedBytes.value, 300);
  });

  test('进场对盘：盘上什么都没有才是 idle', () async {
    final RecommendedPackDownloadController controller = newController();

    await controller.prepareDiskState();

    expect(controller.stage.value, RecommendedPackDownloadStage.idle);
    expect(controller.isActive, isFalse);
  });

  test('进场对盘：旧版已导入打标的包目录被删干净，阶段回 idle', () async {
    final RecommendedPackDownloadController controller = newController();
    completedPackFile();
    File(p.join(packDir.path, 'imported.flag')).writeAsStringSync('completed');

    await controller.prepareDiskState();

    expect(controller.stage.value, RecommendedPackDownloadStage.idle);
    expect(RecommendedPackDisk.hasCompletedFileIn(packDir), isFalse);
  });

  test('删除：半截包删光，阶段回 idle，字节归零', () async {
    partialPackFile(4096);
    final RecommendedPackDownloadController controller = newController();
    await controller.prepareDiskState();
    expect(controller.stage.value, RecommendedPackDownloadStage.paused);

    expect(await controller.deletePack(), isTrue);

    expect(controller.stage.value, RecommendedPackDownloadStage.idle);
    expect(controller.receivedBytes.value, 0);
    expect(
      packDir.existsSync(),
      isFalse,
      reason: '阶段回了 idle 而那几 GB 还在盘上 = 只是把横幅藏了',
    );
  });

  test('删除：分片路的半截（.mpart + 进度 json）一起删干净', () async {
    partialMultiPartFiles(allocated: 8192, parts: <int>[2048]);
    final RecommendedPackDownloadController controller = newController();
    await controller.prepareDiskState();

    expect(await controller.deletePack(), isTrue);
    expect(controller.stage.value, RecommendedPackDownloadStage.idle);
    expect(packDir.existsSync(), isFalse);
  });

  test('删除：完整的整包也能删（导入入口已下线，这是它唯一的出路）', () async {
    completedPackFile();
    final RecommendedPackDownloadController controller = newController();
    await controller.prepareDiskState();
    expect(controller.stage.value, RecommendedPackDownloadStage.downloaded);

    expect(await controller.deletePack(), isTrue);
    expect(controller.stage.value, RecommendedPackDownloadStage.idle);
    expect(packDir.existsSync(), isFalse);
  });

  test('删除：盘上什么都没有时不受理', () async {
    final RecommendedPackDownloadController controller = newController();
    expect(await controller.deletePack(), isFalse);
  });
}

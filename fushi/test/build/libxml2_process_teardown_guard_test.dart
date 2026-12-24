// tests-for-changes: tool/ffmpeg-unified/**
// tests-for-changes: tool/bluray/**
// 守卫：随包的库都不许调用 libxml2 的进程级清理（BUG-6483）。
//
// xmlCleanupParser() 销毁 libxml2 的全局锁 / 字典 / 线程局部状态，只有「进程里再没人用
// libxml2」时才能调；库代码判断不了这件事。FFmpeg 的 dashdec 每读完一份清单就调一次，
// libbluray 每读完一张盘的元数据也调一次，另一线程正在解析就会锁到已销毁的锁
// （Android bionic 直接 abort）。
//
// 产物是否已带上补丁由 vendored_patch_lag_guard_test 查；真正并发打开的回归是
// tool/ffmpeg-unified/dash_concurrent_open_smoke.sh（要编 FFmpeg，挂在
// ffmpeg-unified-mobile.yml 的正式构建之前），这里钉住它没被摘掉。
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

String _read(String path) => File('../$path').readAsStringSync();

/// 目录里全部补丁合起来新增 / 删除的、提到 xmlCleanup* 的代码行。
({List<String> added, List<String> removed}) _teardownLines(String dir) {
  final List<String> added = <String>[];
  final List<String> removed = <String>[];
  for (final File f in Directory('../$dir').listSync().whereType<File>()) {
    if (!f.path.endsWith('.patch')) continue;
    for (final String line in f.readAsLinesSync()) {
      if (!line.contains(RegExp('xmlCleanup[A-Z]'))) continue;
      if (line.startsWith('+')) added.add(line.substring(1).trim());
      if (line.startsWith('-')) removed.add(line.substring(1).trim());
    }
  }
  return (added: added, removed: removed);
}

void main() {
  test('FFmpeg 与 libbluray 的补丁各删掉那一处 xmlCleanupParser()', () {
    for (final String dir in <String>[
      'tool/ffmpeg-unified/patches/ffmpeg',
      'tool/bluray/libbluray/patches',
    ]) {
      final ({List<String> added, List<String> removed}) lines = _teardownLines(
        dir,
      );
      expect(lines.removed, <String>['xmlCleanupParser();'], reason: dir);
      expect(lines.added, isEmpty, reason: dir);
    }
  });

  test('FFmpeg 源码准备好后按整棵树查，不只查 dashdec.c', () {
    final String prepare = _read('tool/ffmpeg-unified/prepare_ffmpeg_src.sh');
    final int apply = prepare.indexOf('am --quiet --keep-cr');
    final int check = prepare.indexOf(
      "grep -nE 'xmlCleanup[A-Z]' -- 'libav*' 'libsw*'",
    );
    expect(apply, greaterThan(0));
    expect(check, greaterThan(apply));
    // 每个平台都从这一处拿源码。
    for (final String script in <String>[
      'tool/ffmpeg-unified/mobile/prepare_kit.sh',
      'tool/ffmpeg-unified/windows/build_ffmpeg_msys2.sh',
    ]) {
      expect(
        _read(script),
        contains(r'bash "${ROOT}/prepare_ffmpeg_src.sh"'),
        reason: script,
      );
    }
    for (final String platform in <String>['android', 'ios', 'macos']) {
      expect(
        _read('tool/ffmpeg-unified/mobile/build_$platform.sh'),
        contains(r'bash "${HERE}/prepare_kit.sh"'),
        reason: platform,
      );
    }
  });

  test('并发打开 MPD 的冒烟在移动端正式构建之前跑', () {
    final String workflow = workflowRuns('ffmpeg-unified-mobile.yml');
    final int smoke = workflow.indexOf('dash_concurrent_open_smoke.sh');
    final int build = workflow.indexOf('mobile/build_android.sh');
    expect(smoke, greaterThan(0));
    expect(build, greaterThan(smoke));
    final String script = _read(
      'tool/ffmpeg-unified/dash_concurrent_open_smoke.sh',
    );
    // 拦截调用才能在容忍「锁已销毁」的 C 库上也判得出来。
    expect(script, contains('-Wl,--wrap=xmlCleanupParser'));
    expect(
      _read('tool/ffmpeg-unified/dash_concurrent_open_smoke.c'),
      contains('__real_xmlCleanupParser();'),
    );
  });

  test('Windows：libbluray 自编进统一前缀，打包按导入表拒绝进程级清理', () {
    final String ffmpeg = _read(
      'tool/ffmpeg-unified/windows/build_ffmpeg_msys2.sh',
    );
    final int bluray = ffmpeg.indexOf('libbluray/build_libbluray_msys2.sh"');
    expect(bluray, greaterThan(0));
    expect(
      bluray,
      lessThan(ffmpeg.indexOf(r'"${SRC}/configure"')),
      reason: 'FFmpeg configure 之前就要在前缀里，否则链到 MSYS2 那份',
    );
    expect(
      _read('tool/bluray/build_libmpv.ps1'),
      contains(r'$ffmpegPrefix\lib\pkgconfig\libbluray.pc'),
    );
    final String package = _read('tool/bluray/package_libmpv.py');
    expect(package, contains('\n    reject_process_teardown(closure)\n'));
    expect(
      package,
      contains(
        'libbluray_provenance(closure, args.ffmpeg_prefix, args.output)',
      ),
    );
  });

  test('Android：两条 libmpv 构建路径都给 libbluray 打补丁', () {
    expect(
      _read('tool/bluray/platforms/build_android.sh'),
      contains('/tool/bluray/libbluray/patches/*.patch'),
    );
    expect(
      _read('tool/bluray/forks/apply.sh'),
      contains('/tool/bluray/libbluray/patches/*.patch'),
    );
    expect(
      _read('tool/bluray/forks/libmpv-android-libbluray.patch'),
      contains('+    for libbluray_patch in ../libbluray-patches/*.patch; do'),
    );
  });

  test('Apple 的 libbluray 不链 libxml2，没有这条路径', () {
    // 一旦改成 enabled，Darwin 配方也必须打 libbluray 补丁。
    expect(
      _read('tool/bluray/platforms/patches/darwin-build.patch'),
      contains('-Dlibxml2=disabled -Dembed_udfread=true'),
    );
  });
}

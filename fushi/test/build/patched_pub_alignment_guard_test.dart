// tests-for-changes: ci/patches/git/**
// tests-for-changes: ci/patches/hosted/**

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/patched_pub.dart';
import '../helpers/pubspec_lock.dart';

/// 打过补丁的第三方包：补丁目录、根 pubspec 的 path override、pubspec.lock、
/// ci/patches/hosted.sha256 四处必须一一对应，且补丁永远不进全局 pub cache。
///
/// 机制见 fushi/tool/patched_pub.dart 文件头：override 指向 `.dart_tool/fushi_patched/`
/// 下的 per-checkout 链接，链接指向 pub cache 之外按「包-版本-补丁内容哈希」寻址的
/// 不可变副本。以前的 ci/apply-patches.sh 把补丁 cp 进全机共用的 pub cache 且不还原，
/// 一个分支跑一次就污染同机所有 checkout 与 dist 的各个 slot（2026-11-30 实测
/// seekEvents / tagNextSeek 未定义）；版本一漂补丁还只打一行 WARNING 就静默跳过。
void main() {
  /// 测试 cwd 恒为 `fushi/`。
  final String root = Directory.current.parent.path.replaceAll(r'\', '/');

  String read(String rel) =>
      File('$root/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  List<String> dirNames(String rel) {
    final Directory d = Directory('$root/$rel');
    if (!d.existsSync()) return <String>[];
    return d
        .listSync()
        .whereType<Directory>()
        .map((Directory e) => e.path.replaceAll(r'\', '/').split('/').last)
        .toList()
      ..sort();
  }

  late final PubspecLock lock = PubspecLock.ofRepo(root);

  test('每个 hosted 补丁目录都有 path override、lock 版本一致、钉了归档 sha256', () {
    final List<String> hosted = dirNames('ci/patches/hosted');
    expect(hosted, isNotEmpty, reason: '扫描面空了');
    final Map<String, String> pins = readPins(root);
    final Set<String> overrides = overrideLinks(read('pubspec.yaml'));
    final List<String> problems = <String>[];
    for (final String id in hosted) {
      final int dash = id.indexOf('-');
      final String name = id.substring(0, dash);
      final String version = id.substring(dash + 1);
      if (!overrides.contains(name)) {
        problems.add(
          '$id: 根 pubspec.yaml 缺 `$name: path: $kLinkDir/$name` override'
          '（没有 override 的补丁目录不会生效；已不需要的补丁就删掉目录）',
        );
      }
      final LockedPackage? entry = lock.packages[name];
      if (entry == null ||
          entry.path != '$kLinkDir/$name' ||
          !entry.isPath ||
          entry.version != version) {
        problems.add(
          '$id: pubspec.lock 里 $name 应是 source: path、path "$kLinkDir/$name"、'
          'version "$version"（先 bash ci/apply-patches.sh 再 flutter pub get）',
        );
      }
      if (!pins.containsKey(id)) {
        problems.add('$id: ci/patches/hosted.sha256 缺这一行');
      }
    }
    for (final String pinned in pins.keys) {
      if (!hosted.contains(pinned)) {
        problems.add('ci/patches/hosted.sha256 的 $pinned 没有对应的补丁目录');
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('每个 override 链接恰好对应一个补丁目录（git 仓库的各包都指进同一份副本）', () {
    final List<PatchTarget> targets = readTargets(root);
    final Set<String> links = overrideLinks(read('pubspec.yaml'));
    expect(targets.map((PatchTarget t) => t.link).toSet(), links);
    for (final String id in dirNames('ci/patches/git')) {
      final String repo = id.substring(0, id.lastIndexOf('-'));
      expect(
        links,
        contains(repo),
        reason:
            'ci/patches/git/$id: 根 pubspec.yaml 没有指进 $kLinkDir/$repo/ 的 override',
      );
      expect(
        lock.packages.values.any(
          (LockedPackage p) =>
              p.isPath && (p.path ?? '').startsWith('$kLinkDir/$repo/'),
        ),
        isTrue,
        reason: 'pubspec.lock 里没有来自 $kLinkDir/$repo/ 的包',
      );
      // 同仓同 sha 的包若还有一个走 git 源，pub 会解析出两份副本，只有一份带补丁。
      expect(
        lock.packages.values.any(
          (LockedPackage p) =>
              p.isGit && RegExp('/$repo(\\.git)?\$').hasMatch(p.url ?? ''),
        ),
        isFalse,
        reason: 'pubspec.lock 里还有直接来自 git 的 $repo 包：给它也加 path override',
      );
    }
  });

  test('ci/apply-patches.sh 不写全局 pub cache：补丁包只交给 patched_pub.dart', () {
    final String script = read(
      'ci/apply-patches.sh',
    ).split('\n').where((String l) => !l.trimLeft().startsWith('#')).join('\n');
    expect(script, contains('fushi/tool/patched_pub.dart" sync'));
    for (final String needle in <String>[
      'PUB_CACHE',
      'Pub/Cache',
      '.pub-cache',
      'hosted/pub.dev',
      'patches/hosted',
      'patches/git',
    ]) {
      expect(
        script.contains(needle),
        isFalse,
        reason:
            'ci/apply-patches.sh 又碰了 pub cache / 补丁目录（$needle）：补丁包只能经 '
            'fushi/tool/patched_pub.dart 进 pub cache 之外的 store',
      );
    }
    // patched_pub.dart 写 store 与链接；pub cache 只在 healPubCache 里按原包恢复。
    final String tool = read('fushi/tool/patched_pub.dart');
    expect(tool, contains('_isWithin(pubCache, store)'));
  });

  // 「真正的 pub cache 里没有补丁文件」读的是宿主状态：迁移期间机器上只要有旧分支
  // bootstrap 过，它在所有新分支和 dist slot 上都会红、与被测代码无关。所以它是
  // `patched_pub.dart check` 诊断子命令，由干净 runner 上的 CI job 显式调用；这里只
  // 钉住那一步还在、且在 pub get 之后（判据本身的单测在 patched_pub_test.dart）。
  test('pub cache 残留诊断由干净 runner 上的 CI job 调用（main.yml build，pub get 之后）', () {
    final String main = read('.github/workflows/main.yml');
    final int build = main.indexOf('\n  build:\n');
    final int next = main.indexOf(
      RegExp(r'\n  [a-z][a-z0-9_-]*:\n'),
      build + 1,
    );
    final String job = main.substring(build, next < 0 ? main.length : next);
    final int get = job.indexOf('run: flutter pub get');
    final int check = job.indexOf(
      'run: dart fushi/tool/patched_pub.dart check',
    );
    expect(get, greaterThan(0), reason: 'main.yml build 没有 pub get 了？');
    expect(
      check,
      greaterThan(get),
      reason:
          'main.yml build 在 pub get 之后要跑 `dart fushi/tool/patched_pub.dart check`',
    );
  });
}

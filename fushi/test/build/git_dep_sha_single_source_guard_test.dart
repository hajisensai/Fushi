import 'dart:io';

import 'package:test/test.dart';

import '../../tool/bump_git_dep.dart';
import '../../tool/patched_pub.dart';

/// 打补丁的 git 依赖（今天只有 `fushi-subtitles`），sha 每一侧只写一处。
///
/// 由来（2026-09-10 实测）：`fushi-subtitles` 的 sha 被 #1400 抬到 8820d38，但
/// #1316 新增的 `packages/fushi_engine` / `packages/fushi_server` 两个 pubspec 里
/// 还钉着 PR 分支当时的旧 sha，解析出**两份副本**，没打补丁的那份让
/// `packages/fushi_server` 编译失败。当时的修法是「七处 ref 逐字一致」的事后守卫；
/// 现在改成结构上只有一处（2026-12 架构重构 fushi-subtitles-sha-multi-pin）：
///
/// - Dart 侧：sha 只是 `ci/patches/git/<repo>-<sha>/` 的目录名，地址只在
///   `ci/patches/git.urls`；根 pubspec 的 dependency_overrides 指向按它建的补丁副本，
///   workspace 成员一律写 `any`，**不得再写该仓库的 git 源**。
/// - Rust 侧：`native/*/Cargo.toml` 的 rev 与 `native/*/Cargo.lock` 解析出的 rev 必须
///   都是这个 sha（Dart 绑定与 C ABI 同版本）。
///
/// 升级只跑 `dart fushi/tool/bump_git_dep.dart <repo> <sha>`。
void main() {
  /// 测试的 cwd 恒为 `fushi/`，仓库根就是它的父目录。
  ///
  /// **不要**靠「一路往上找 .git」定位：在 `.claude/worktrees/<task>/` 里那样爬
  /// 会爬到主 checkout，随后 listSync(recursive) 就会扫进同级其它 worktree 的
  /// build 产物（并撞上构建中途消失的目录 → PathNotFoundException）。
  final String root = Directory.current.parent.path.replaceAll(r'\', '/');

  List<Directory> subdirs(String rel) {
    final Directory d = Directory('$root/$rel');
    if (!d.existsSync()) return <Directory>[];
    return d.listSync().whereType<Directory>().toList()
      ..sort((Directory a, Directory b) => a.path.compareTo(b.path));
  }

  String rel(String path) =>
      path.replaceAll(r'\', '/').substring(root.length + 1);

  String stem(String url) => url.replaceAll(RegExp(r'\.git$'), '');

  final Map<String, String> urls = readGitUrls(root);

  test('git.urls 登记了仓库（扫描面不空）', () {
    expect(urls, contains('fushi-subtitles'));
  });

  for (final MapEntry<String, String> entry in urls.entries) {
    final String repo = entry.key;
    final String url = entry.value;

    test('$repo：成员 pubspec 不再写 git 源，版本只由根 override 决定', () {
      // 扫描面 = 根 pubspec + app + 本仓自有的 packages/*，逐个显式列出，
      // 不递归全树（理由见 root 的说明）。packages/ 下按目录枚举，新增一个包会自动进来。
      final List<File> pubspecs = <File>[
        File('$root/pubspec.yaml'),
        File('$root/fushi/pubspec.yaml'),
        for (final Directory d in subdirs('packages'))
          File('${d.path}/pubspec.yaml'),
      ];
      final List<String> offenders = <String>[
        for (final File f in pubspecs)
          if (f.existsSync() && f.readAsStringSync().contains(stem(url)))
            rel(f.path),
      ];
      expect(
        offenders,
        isEmpty,
        reason:
            '这些 pubspec 又写了 $repo 的 git 源：成员只能写 `fushi_asr_*: any`，'
            'sha 只在 ci/patches/git/$repo-<sha>/ 的目录名里——两处各写一份，'
            'pub 会解析出两份副本，只有一份带补丁。升级跑 '
            '`dart fushi/tool/bump_git_dep.dart $repo <sha>`。',
      );
    });

    test('$repo：Cargo.toml 的 rev 与 Cargo.lock 都与补丁目录的 sha 一致', () {
      final List<Directory> pinned = <Directory>[
        for (final Directory d in subdirs('ci/patches/git'))
          if (rel(d.path).split('/').last.startsWith('$repo-')) d,
      ];
      expect(
        pinned,
        hasLength(1),
        reason: 'ci/patches/git/ 下必须恰好一个 $repo-<sha>/（Dart 侧唯一的 sha）',
      );
      final String sha = rel(
        pinned.single.path,
      ).split('/').last.substring(repo.length + 1);
      expect(isFullSha(sha), isTrue, reason: '补丁目录名里的 sha 必须是完整 40 位');

      final RegExp tomlRev = RegExp(
        'git\\s*=\\s*"${RegExp.escape(stem(url))}(?:\\.git)?"\\s*,\\s*rev\\s*=\\s*"([0-9a-f]+)"',
      );
      final Map<String, List<String>> revs = <String, List<String>>{};
      for (final Directory crate in subdirs('native')) {
        final File toml = File('${crate.path}/Cargo.toml');
        if (toml.existsSync()) {
          final List<String> r = <String>[
            for (final RegExpMatch m in tomlRev.allMatches(
              toml.readAsStringSync(),
            ))
              m.group(1)!,
          ];
          if (r.isNotEmpty) revs[rel(toml.path)] = r;
        }
        final File lock = File('${crate.path}/Cargo.lock');
        if (lock.existsSync()) {
          final List<String> r = lockRevsFrom(lock.readAsStringSync(), url);
          if (r.isNotEmpty) revs[rel(lock.path)] = r;
        }
      }
      final Map<String, List<String>> stale = <String, List<String>>{
        for (final MapEntry<String, List<String>> e in revs.entries)
          if (e.value.any((String r) => r != sha)) e.key: e.value,
      };
      expect(
        stale,
        isEmpty,
        reason:
            'Rust 侧钉的 $repo 与补丁目录的 $sha 对不上（Dart 绑定与 C ABI 会错版本，'
            '只在运行时 lookup / ABI 核对处炸）：$stale\n'
            '别手改，跑 `dart fushi/tool/bump_git_dep.dart $repo <sha>`。',
      );
    });
  }

  test('bump_git_dep 的 Cargo 改写只动目标仓库的 rev', () {
    const String url = 'https://github.com/o/r.git';
    const String old = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const String sha = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const String toml =
        'x = { git = "https://github.com/o/r", rev = "$old" }\n'
        'y = { git = "https://github.com/o/other", rev = "$old" }\n';
    expect(
      rewriteCargoRev(toml, url, old, sha),
      'x = { git = "https://github.com/o/r", rev = "$sha" }\n'
      'y = { git = "https://github.com/o/other", rev = "$old" }\n',
    );
    const String lock =
        '[[package]]\nname = "x"\nversion = "0.1.0"\n'
        'source = "git+https://github.com/o/r?rev=$old#$old"\n\n'
        '[[package]]\nname = "y"\nversion = "0.1.0"\n'
        'source = "git+https://github.com/o/other?rev=$old#$old"\n\n'
        '[[package]]\nname = "z"\nversion = "1.0.0"\n'
        'source = "registry+https://github.com/rust-lang/crates.io-index"\n';
    expect(lockPackagesFrom(lock, url), <String>['x']);
    expect(lockRevsFrom(lock, url), <String>[old]);
  });
}

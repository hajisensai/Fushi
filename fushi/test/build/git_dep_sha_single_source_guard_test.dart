// tests-for-changes: ci/patches/git/**
// tests-for-changes: native/*
// tests-for-changes: native/*/*
// tests-for-changes: packages/*/*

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
/// - Rust 侧：`native/*/Cargo.toml` 只钉 rev，它与 `native/*/Cargo.lock` 实际解析的提交必须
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

    test('$repo：Cargo.toml 只钉 rev 且与 Cargo.lock 实际解析的提交都等于补丁目录的 sha', () {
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

      Map<String, String> crateFiles(String file) => <String, String>{
        for (final Directory crate in subdirs('native'))
          if (File('${crate.path}/$file').existsSync())
            rel(crate.path): File('${crate.path}/$file').readAsStringSync(),
      };
      // 与 bump_git_dep 同一个解析器：Cargo.toml 按表解析（不依赖键序、内联或分节都认，
      // branch / tag / 缺 rev 判红），Cargo.lock 取 `#<commit>`（不管 ?rev / ?branch /
      // ?tag），并要求 Rust 侧至少扫到一处钉法——写法一变扫描失效就红，不静默变绿。
      final List<String> problems = cargoGitPinProblems(
        url: url,
        sha: sha,
        cargoTomls: crateFiles('Cargo.toml'),
        cargoLocks: crateFiles('Cargo.lock'),
      );
      expect(
        problems,
        isEmpty,
        reason:
            'Rust 侧钉的 $repo 与补丁目录的 $sha 对不上（Dart 绑定与 C ABI 会错版本，'
            '只在运行时 lookup / ABI 核对处炸）：\n${problems.join('\n')}\n'
            '别手改，跑 `dart fushi/tool/bump_git_dep.dart $repo <sha>`。',
      );
    });
  }

  group('cargoGitPinProblems（守卫与 bump_git_dep 共用的解析器）', () {
    const String url = 'https://github.com/hajisensai/fushi-subtitles';
    const String sha = '5284dbf0f607a0b4a7b8f4f7733072795d2233fb';
    const String other = '1111111111111111111111111111111111111111';
    const String goodToml =
        'fushi_asr_cue_post = { git = "$url", rev = "$sha" }\n';
    String lockAt(String source) =>
        '[[package]]\nname = "fushi_asr_cue_post"\nversion = "0.1.0"\n'
        'source = "$source"\n';
    final String goodLock = lockAt('git+$url?rev=$sha#$sha');

    List<String> check(String toml, String lock) => cargoGitPinProblems(
      url: url,
      sha: sha,
      cargoTomls: <String, String>{'native/fushi_compute': toml},
      cargoLocks: <String, String>{
        'native/fushi_compute': lock,
        'native/fushi_ios_umbrella': lock,
      },
    );

    test('现状写法通过', () {
      expect(check(goodToml, goodLock), isEmpty);
    });

    test('复审变异：toml 改 branch、两份 lock 改成 ?branch=main#<别的提交> → 红', () {
      final List<String> problems = check(
        'fushi_asr_cue_post = { git = "$url", branch = "main" }\n',
        lockAt('git+$url?branch=main#$other'),
      );
      expect(problems, contains(contains('must pin with rev only')));
      expect(
        problems.where((String s) => s.contains('resolved at "$other"')),
        hasLength(2),
      );
    });

    test('tag 写法、rev 与 branch 并存、缺 rev 都红', () {
      for (final String table in <String>[
        '{ git = "$url", tag = "v1" }',
        '{ git = "$url", rev = "$sha", branch = "main" }',
        '{ git = "$url" }',
      ]) {
        expect(
          check('fushi_asr_cue_post = $table\n', goodLock),
          contains(contains('must pin with rev only')),
          reason: table,
        );
      }
    });

    test('键序调换、.git 后缀、分节表都按表解析', () {
      expect(
        check('x = { rev = "$sha", git = "$url.git" }\n', goodLock),
        isEmpty,
      );
      expect(
        check('x = { rev = "$other", git = "$url" }\n', goodLock),
        contains(contains('rev = "$other"')),
      );
      expect(
        check(
          '[dependencies.fushi_asr_cue_post]\nrev = "$sha"\ngit = "$url"\n'
          '\n[dependencies.y]\nrev = "$other"\n',
          goodLock,
        ),
        isEmpty,
      );
      expect(
        check(
          '[dependencies.fushi_asr_cue_post]\ngit = "$url"\nbranch = "main"\n',
          goodLock,
        ),
        contains(contains('must pin with rev only')),
      );
    });

    test('注释掉的钉法不算钉法；单引号字面串照样按值解析', () {
      // 复审变异：留一行注释掉的旧钉法，真依赖改成单引号 branch 写法。
      final List<String> problems = check(
        '# fushi_asr_cue_post = { git = "$url", rev = "$sha" }\n'
        "fushi_asr_cue_post = { git = '$url', branch = 'main' }\n",
        goodLock,
      );
      expect(problems, contains(contains('must pin with rev only')));
      // 只剩注释里的钉法 → Rust 侧一处都没扫到。
      expect(
        check(
          'x = "1.0" # { git = "$url", rev = "$sha" }\n'
          '# [dependencies.fushi_asr_cue_post]\n# git = "$url"\n',
          goodLock,
        ),
        contains(contains('Rust side not found')),
      );
      expect(check("x = { git = '$url', rev = '$sha' }\n", goodLock), isEmpty);
      expect(
        check("x = { git = '$url', rev = '$other' }\n", goodLock),
        contains(contains('rev = "$other"')),
      );
      // 字符串里的 # 不是注释起点。
      expect(
        check(
          'x = { git = "$url", rev = "$sha", features = ["a#b"] }\n',
          goodLock,
        ),
        isEmpty,
      );
    });

    test('lock 不论 ?rev / ?tag / 无查询，都比 #<commit>', () {
      expect(
        check(goodToml, lockAt('git+$url?rev=$sha#$other')),
        contains(contains('resolved at "$other"')),
      );
      expect(
        check(goodToml, lockAt('git+$url.git?tag=v1#$other')),
        contains(contains('resolved at "$other"')),
      );
      expect(check(goodToml, lockAt('git+$url#$sha')), isEmpty);
    });

    test('Rust 侧一处都没扫到 → 红（防写法变了守卫静默变绿）', () {
      expect(
        check('x = "1.0"\n', goodLock),
        contains(contains('Rust side not found')),
      );
    });

    test('toml 钉了、同 crate 的 lock 却没解析到 → 红', () {
      expect(
        check(goodToml, lockAt('registry+https://example.invalid/index')),
        contains(contains('does not resolve')),
      );
    });
  });

  test('bump_git_dep 的 Cargo 改写只动目标仓库的 rev（任意键序）', () {
    const String url = 'https://github.com/o/r.git';
    const String old = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const String sha = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const String toml =
        'x = { git = "https://github.com/o/r", rev = "$old" }\n'
        'w = { rev = "$old", git = "https://github.com/o/r" }\n'
        'y = { git = "https://github.com/o/other", rev = "$old" }\n';
    expect(
      rewriteCargoRev(toml, url, old, sha),
      'x = { git = "https://github.com/o/r", rev = "$sha" }\n'
      'w = { rev = "$sha", git = "https://github.com/o/r" }\n'
      'y = { git = "https://github.com/o/other", rev = "$old" }\n',
    );
    // 单引号字面串照改；注释里的旧钉法不动（它不是钉法）。
    const String quoted =
        "x = { git = 'https://github.com/o/r', rev = '$old' } # rev = \"$old\"\n"
        '# w = { git = "https://github.com/o/r", rev = "$old" }\n';
    expect(
      rewriteCargoRev(quoted, url, old, sha),
      "x = { git = 'https://github.com/o/r', rev = '$sha' } # rev = \"$old\"\n"
      '# w = { git = "https://github.com/o/r", rev = "$old" }\n',
    );
    const String lock =
        '[[package]]\nname = "x"\nversion = "0.1.0"\n'
        'source = "git+https://github.com/o/r?rev=$old#$old"\n\n'
        '[[package]]\nname = "v"\nversion = "0.1.0"\n'
        'source = "git+https://github.com/o/r?branch=main#$sha"\n\n'
        '[[package]]\nname = "y"\nversion = "0.1.0"\n'
        'source = "git+https://github.com/o/other?rev=$old#$old"\n\n'
        '[[package]]\nname = "z"\nversion = "1.0.0"\n'
        'source = "registry+https://github.com/rust-lang/crates.io-index"\n';
    expect(lockPackagesFrom(lock, url), <String>['v', 'x']);
    expect(lockRevsFrom(lock, url), <String>[old, sha]);
  });
}

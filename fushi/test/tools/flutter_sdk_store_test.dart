// tests-for-changes: fushi/tool/flutter_sdk_store.dart
// tests-for-changes: ci/apply-patches.sh
// tests-for-changes: ci/patches/flutter-sdk/**
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/flutter_sdk_store.dart';
import '../../tool/test_flow/sha256_hex.dart';
import '../helpers/host_commands.dart';

/// 拍板台 design-flutter-sdk-per-patchset：每个 checkout 用全机 store 里按
/// 「SDK revision + flutter-sdk 补丁集 + 引擎 overlay」内容寻址的 SDK 条目，
/// 安装版 SDK（base）一个字节都不改。
///
/// 在临时目录里搭假 base SDK（git 仓库 + bin/cache）与假 checkout，不碰本机 SDK：
///  * 建条目：补丁打在条目里，base 的工作区 / 版本缓存 / 引擎原样；条目的
///    bin/cache 可变文件是独立副本（写它不影响 base）；记录文件指向条目；
///  * 同一补丁集重跑复用、不重建；补丁集一变就是新条目，旧条目留着；
///  * 调用方带 GIT_DIR / GIT_WORK_TREE / GIT_INDEX_FILE（钩子里跑）不影响；
///  * 补丁打不上 / 版本目录不符：报错，不留半成品，不改记录；
///  * gc 只收「没有已登记 checkout 记录它、闲置超期」的条目，并从 base prune；
///  * Windows 引擎 overlay 装进条目，base 与快照保持原版引擎；
///  * Android 补丁引擎按模块取：校验过的 jar 装进本地 Maven 仓库，与条目无关。
void main() {
  late Directory tmp;
  late String base;
  late String repo;
  late String store;
  final Map<String, String> hostEnv = <String, String>{
    for (final MapEntry<String, String> e in Platform.environment.entries)
      if (!e.key.toUpperCase().startsWith('GIT_') &&
          e.key.toUpperCase() != 'FLUTTER_ROOT' &&
          e.key.toUpperCase() != 'FUSHI_FLUTTER')
        e.key: e.value,
  };

  ProcessResult git(String cwd, List<String> args) => Process.runSync(
    'git',
    <String>[
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@t',
      '-c',
      'commit.gpgsign=false',
      '-c',
      'core.autocrlf=false',
      ...args,
    ],
    workingDirectory: cwd,
    environment: hostEnv,
    includeParentEnvironment: false,
  );
  void ok(ProcessResult r, String what) =>
      expect(r.exitCode, 0, reason: '$what: ${r.stdout}${r.stderr}');

  void write(String path, String text) {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  String lf(String s) => s.replaceAll('\r\n', '\n');

  const String aDart = 'line 1\nline 2\nline 3\nline 4\n';
  const String xBat = '@ECHO off\r\nSET a=1\r\nSET b=2\r\nEXIT /B 0\r\n';
  const String patchA =
      '--- a/packages/flutter/lib/a.dart\n'
      '+++ b/packages/flutter/lib/a.dart\n'
      '@@ -1,4 +1,5 @@\n'
      ' line 1\n'
      ' line 2\n'
      '+patched A\n'
      ' line 3\n'
      ' line 4\n';
  const String patchBat =
      '--- a/bin/x.bat\n'
      '+++ b/bin/x.bat\n'
      '@@ -2,2 +2,3 @@\n'
      ' SET a=1\n'
      '+SET patched=1\n'
      ' SET b=2\n';

  FlutterSdkStoreEnv envFor({
    Map<String, String> extra = const <String, String>{},
    bool overlayHost = false,
    Future<void> Function(String entry)? precache,
    Future<void> Function(String entry)? compileTool,
  }) => FlutterSdkStoreEnv(
    repoRoot: repo,
    store: store,
    environment: <String, String>{...hostEnv, ...extra},
    overlayHost: overlayHost,
    log: (_) {},
    precacheWindows:
        precache ??
        (String e) async => fail('precache must not run: $e has the engine'),
    compileTool:
        compileTool ??
        (String e) async => fail('no patch touches the tool of $e'),
  );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sdk_store_');
    final String root = tmp.resolveSymbolicLinksSync().replaceAll(r'\', '/');
    base = '$root/flutter';
    repo = '$root/checkout';
    store = '$root/store';
    // The base SDK: tracked sources + an ignored bin/cache.
    write(
      '$base/.gitignore',
      'bin/cache/\npackages/flutter_tools/pubspec.lock\n',
    );
    write('$base/bin/flutter', '#!/bin/sh\necho flutter\n');
    write('$base/bin/flutter.bat', '@ECHO off\r\nECHO flutter\r\n');
    write('$base/bin/x.bat', xBat);
    write('$base/bin/internal/engine.version', 'eng1\n');
    write('$base/packages/flutter/lib/a.dart', aDart);
    write('$base/packages/flutter_tools/pubspec.yaml', 'name: flutter_tools\n');
    ok(git(base, <String>['init', '-q', '-b', 'stable']), 'git init');
    ok(git(base, <String>['add', '-A']), 'git add');
    ok(git(base, <String>['commit', '-q', '-m', 'sdk']), 'git commit');
    write('$base/packages/flutter_tools/pubspec.lock', 'lock\n');
    final String cache = '$base/bin/cache';
    write('$cache/flutter.version.json', '{"frameworkVersion": "9.9.9"}\n');
    write('$cache/flutter_tools.stamp', 'stamp\n');
    write('$cache/flutter_tools.snapshot', 'snapshot\n');
    write('$cache/lockfile', '');
    write('$cache/fushi-sdk-patches.stamp', 'old in-place stamp\n');
    write(
      '$cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
      'dart',
    );
    write('$cache/pkg/sky_engine/lib/ui.dart', 'ui\n');
    for (final String mode in kOverlayModes) {
      write('$cache/artifacts/engine/$mode/flutter_windows.dll', 'stock');
    }
    // An old engine_overlay.ps1 left the patched dll in place, the stock one
    // in .stock-backup: entries must start from the stock engine.
    write(
      '$cache/artifacts/engine/windows-x64/flutter_windows.dll',
      'overlaid-by-old-script',
    );
    write(
      '$cache/artifacts/engine/windows-x64/.stock-backup/flutter_windows.dll',
      'stock',
    );
    write(
      '$cache/artifacts/engine/windows-x64/fushi-engine-overlay.json',
      '{}',
    );
    // The checkout.
    write('$repo/fushi/.fvmrc', '{"flutter": "9.9.9"}\n');
    write('$repo/ci/patches/flutter-sdk/9.9.9/0001-a.patch', patchA);
    write('$repo/ci/patches/flutter-sdk/9.9.9/0002-bat.patch', patchBat);
    Directory('$repo/.dart_tool').createSync(recursive: true);
  });

  tearDown(() {
    deleteTreeWithReadOnlyFiles(tmp);
  });

  Future<String> ensure([FlutterSdkStoreEnv? env]) =>
      ensureCheckoutSdk(env ?? envFor(), base: base);

  test('建条目：补丁打在条目里，base 一个字节不改，记录指向条目', () async {
    final String baseStatus =
        git(base, <String>['status', '--porcelain']).stdout as String;
    final String entry = await ensure();

    expect(entry, startsWith('$store/9.9.9-'));
    expect(readRecord(repo), entry);
    expect(checkRecord(envFor()), isNull);
    expect(
      lf(File('$entry/packages/flutter/lib/a.dart').readAsStringSync()),
      'line 1\nline 2\npatched A\nline 3\nline 4\n',
    );
    final String bat = File('$entry/bin/x.bat').readAsStringSync();
    expect(bat, contains('SET patched=1\r\n'));
    expect(
      RegExp(r'(?<!\r)\n').hasMatch(bat),
      isFalse,
      reason: '批处理打完补丁必须仍是 CR LF',
    );

    // The base: sources, status, cache all as they were.
    expect(File('$base/packages/flutter/lib/a.dart').readAsStringSync(), aDart);
    expect(File('$base/bin/x.bat').readAsStringSync(), xBat);
    expect(
      git(base, <String>['status', '--porcelain']).stdout as String,
      baseStatus,
    );

    // The entry's cache: shared content, separate mutable files.
    final String cache = '$entry/bin/cache';
    expect(
      File('$cache/pkg/sky_engine/lib/ui.dart').readAsStringSync(),
      'ui\n',
    );
    expect(File('$cache/lockfile').existsSync(), isFalse);
    expect(File('$cache/fushi-sdk-patches.stamp').existsSync(), isFalse);
    File('$cache/flutter_tools.stamp').writeAsStringSync('rebuilt in entry\n');
    expect(
      File('$base/bin/cache/flutter_tools.stamp').readAsStringSync(),
      'stamp\n',
    );
    // The tool's untracked lock is carried over, newer than its pubspec.
    final File lock = File('$entry/packages/flutter_tools/pubspec.lock');
    expect(lock.readAsStringSync(), 'lock\n');
    expect(
      lock.lastModifiedSync().isAfter(
        File('$entry/packages/flutter_tools/pubspec.yaml').lastModifiedSync(),
      ),
      isTrue,
    );
    // No overlay here: the stock engine, never what an old overlay left.
    for (final String mode in kOverlayModes) {
      expect(
        File(
          '$cache/artifacts/engine/$mode/flutter_windows.dll',
        ).readAsStringSync(),
        'stock',
        reason: mode,
      );
    }
    expect(
      Directory(
        '$cache/artifacts/engine/windows-x64/.stock-backup',
      ).existsSync(),
      isFalse,
    );
    final Map<String, Object?> m = readEntryManifest(entry)!;
    expect(m['base'], base);
    expect(m['patches'], <String>['0001-a.patch', '0002-bat.patch']);
  });

  test('同一补丁集重跑复用；补丁集一变就是新条目，旧条目留着', () async {
    final String first = await ensure();
    final String built = readEntryManifest(first)!['built']! as String;
    expect(await ensure(), first);
    expect(readEntryManifest(first)!['built'], built, reason: '不该重建');

    write(
      '$repo/ci/patches/flutter-sdk/9.9.9/0001-a.patch',
      patchA.replaceAll('patched A', 'patched A v2'),
    );
    expect(checkRecord(envFor()), contains('another patch set'));
    final String second = await ensure();
    expect(second, isNot(first));
    expect(readRecord(repo), second);
    expect(Directory(first).existsSync(), isTrue, reason: '旧条目给别的 checkout 留着');
    expect(
      lf(File('$second/packages/flutter/lib/a.dart').readAsStringSync()),
      contains('patched A v2'),
    );
    expect(
      lf(File('$first/packages/flutter/lib/a.dart').readAsStringSync()),
      isNot(contains('v2')),
    );
  });

  test('调用方带 git 仓库局部变量（钩子里跑）：条目照建，调用方仓库不动', () async {
    final String other = '${tmp.path}/other';
    write('$other/x', 'x\n');
    ok(git(other, <String>['init', '-q', '-b', 'main']), 'git init other');
    ok(git(other, <String>['add', '-A']), 'git add other');
    ok(git(other, <String>['commit', '-q', '-m', 'o']), 'git commit other');
    final String head =
        git(other, <String>['rev-parse', 'HEAD']).stdout as String;
    final String entry = await ensure(
      envFor(
        extra: <String, String>{
          'GIT_DIR': '$other/.git',
          'GIT_WORK_TREE': other,
          'GIT_INDEX_FILE': '$other/.git/index',
        },
      ),
    );
    expect(
      lf(File('$entry/packages/flutter/lib/a.dart').readAsStringSync()),
      contains('patched A'),
    );
    expect(git(other, <String>['rev-parse', 'HEAD']).stdout, head);
    expect(git(other, <String>['status', '--porcelain']).stdout, '');
    expect(
      git(other, <String>['worktree', 'list']).stdout as String,
      isNot(contains(store)),
    );
  });

  group('补丁改到 packages/flutter_tools（BUG-6883）', () {
    const String toolPatch =
        '--- a/packages/flutter_tools/pubspec.yaml\n'
        '+++ b/packages/flutter_tools/pubspec.yaml\n'
        '@@ -1,1 +1,2 @@\n'
        ' name: flutter_tools\n'
        '+# patched\n';
    setUp(
      () => write(
        '$repo/ci/patches/flutter-sdk/9.9.9/0003-tool.patch',
        toolPatch,
      ),
    );

    test('快照从打过补丁的源码重编，用 base 解析好的包；base 的快照不动', () async {
      write(
        '$base/packages/flutter_tools/.dart_tool/package_config.json',
        '{"packages": []}\n',
      );
      final String entry = await ensure(
        envFor(
          compileTool: (String e) async {
            expect(
              File('$e/bin/cache/flutter_tools.snapshot').existsSync(),
              isFalse,
              reason: 'base 的快照不能留在条目里',
            );
            expect(
              File(
                '$e/packages/flutter_tools/.dart_tool/package_config.json',
              ).readAsStringSync(),
              '{"packages": []}\n',
            );
            write(
              '$e/bin/cache/flutter_tools.snapshot',
              File('$e/packages/flutter_tools/pubspec.yaml').readAsStringSync(),
            );
          },
        ),
      );
      final String cache = '$entry/bin/cache';
      expect(
        File('$cache/flutter_tools.snapshot').readAsStringSync(),
        contains('# patched'),
      );
      expect(
        File('$cache/flutter_tools.stamp').readAsStringSync(),
        'stamp\n',
        reason: '同一 revision：启动脚本不该再重编',
      );
      expect(
        File('$base/bin/cache/flutter_tools.snapshot').readAsStringSync(),
        'snapshot\n',
      );
    });

    test('base 没解析过工具的包：不留旧快照，由启动脚本从补丁源码编', () async {
      final String entry = await ensure();
      expect(
        File('$entry/bin/cache/flutter_tools.snapshot').existsSync(),
        isFalse,
      );
    });

    test('编译失败：报错，不留条目', () async {
      write(
        '$base/packages/flutter_tools/.dart_tool/package_config.json',
        '{}\n',
      );
      await expectLater(
        ensure(envFor(compileTool: (String e) async {})),
        throwsA(isA<FlutterSdkStoreException>()),
      );
      expect(readRecord(repo), isNull);
    });
  });

  test('补丁集为空：条目就是 base 的 HEAD', () async {
    Directory('$repo/ci/patches/flutter-sdk/9.9.9').deleteSync(recursive: true);
    final String entry = await ensure();
    expect(
      lf(File('$entry/packages/flutter/lib/a.dart').readAsStringSync()),
      aDart,
    );
    expect(readEntryManifest(entry)!['patches'], isEmpty);
  });

  test('补丁打不上 / 版本目录不符：报错，不留完整条目，不改记录', () async {
    final String good = await ensure();
    write(
      '$repo/ci/patches/flutter-sdk/9.9.9/0003-bad.patch',
      '--- a/packages/flutter/lib/a.dart\n'
          '+++ b/packages/flutter/lib/a.dart\n'
          '@@ -1,2 +1,3 @@\n'
          ' no such line\n'
          '+x\n'
          ' line 2\n',
    );
    await expectLater(ensure(), throwsA(isA<FlutterSdkStoreException>()));
    expect(readRecord(repo), good);
    final List<String> complete = <String>[
      for (final FileSystemEntity d in Directory(store).listSync())
        if (d is Directory && readEntryManifest(d.path) != null)
          d.path.replaceAll(r'\', '/'),
    ];
    expect(complete, <String>[good]);

    File('$repo/ci/patches/flutter-sdk/9.9.9/0003-bad.patch').deleteSync();
    write('$repo/ci/patches/flutter-sdk/9.9.8/0001-a.patch', patchA);
    await expectLater(
      ensure(),
      throwsA(
        isA<FlutterSdkStoreException>().having(
          (FlutterSdkStoreException e) => e.message,
          'message',
          contains('flutter-sdk/9.9.8'),
        ),
      ),
    );
  });

  test('gc：只收没人记录、闲置超期的条目，并从 base prune 它的 worktree', () async {
    final String old = await ensure();
    write(
      '$repo/ci/patches/flutter-sdk/9.9.9/0001-a.patch',
      patchA.replaceAll('patched A', 'patched A v2'),
    );
    final String current = await ensure();

    gcStore(envFor());
    expect(Directory(old).existsSync(), isTrue, reason: '未超期不收');

    gcStore(envFor(), now: DateTime.now().add(const Duration(days: 15)));
    expect(Directory(old).existsSync(), isFalse);
    expect(Directory(current).existsSync(), isTrue, reason: '记录着的不收');
    final String worktrees =
        git(base, <String>['worktree', 'list']).stdout as String;
    expect(worktrees, isNot(contains(old.split('/').last)));
    expect(worktrees, contains(current.split('/').last));

    // The checkout goes away: its record no longer protects anything.
    Directory('$repo/.dart_tool').deleteSync(recursive: true);
    gcStore(envFor(), now: DateTime.now().add(const Duration(days: 15)));
    expect(Directory(current).existsSync(), isFalse);
    expect(Directory('$store/cache-seeds').listSync(), isEmpty);
  });

  test('引擎 overlay（Windows）：装进条目，base 与快照仍是原版引擎', () async {
    final String stage = '${tmp.path}/stage';
    write(
      '$stage/engine-overlay.json',
      jsonEncode(<String, String>{
        'engineVersion': 'eng1',
        'patchVersion': 'test-1',
      }),
    );
    for (final String mode in kOverlayModes) {
      for (final String f in kOverlayFiles) {
        write('$stage/$mode/$f', 'patched $f');
      }
    }
    final FlutterSdkStoreEnv env = envFor(
      overlayHost: true,
      extra: <String, String>{'FUSHI_FLUTTER_ENGINE_ARTIFACT_DIR': stage},
    );
    final String withOverlay = await ensure(env);
    final String engine = '$withOverlay/bin/cache/artifacts/engine';
    for (final String mode in kOverlayModes) {
      expect(
        File('$engine/$mode/flutter_windows.dll').readAsStringSync(),
        'patched flutter_windows.dll',
      );
      expect(
        File('$engine/$mode/fushi-engine-overlay.json').existsSync(),
        isTrue,
      );
      expect(
        File(
          '$base/bin/cache/artifacts/engine/$mode/flutter_windows.dll',
        ).readAsStringSync(),
        mode == 'windows-x64' ? 'overlaid-by-old-script' : 'stock',
      );
    }
    final String seed = readEntryManifest(withOverlay)!['cacheSeed']! as String;
    expect(
      File(
        '$store/cache-seeds/$seed/artifacts/engine/windows-x64/flutter_windows.dll',
      ).readAsStringSync(),
      'stock',
    );
    // No overlay is another key: the same patch set, another entry.
    final String plain = await ensure();
    expect(plain, isNot(withOverlay));

    // An overlay for another engine revision is refused.
    write(
      '$stage/engine-overlay.json',
      jsonEncode(<String, String>{
        'engineVersion': 'eng2',
        'patchVersion': 'test-2',
      }),
    );
    await expectLater(ensure(env), throwsA(isA<FlutterSdkStoreException>()));
  });

  group('Android 补丁引擎（BUG-6484）', () {
    const String version = '1.0.0-eng1-probe-1';
    late String artifacts;
    late String out;
    late List<String> fetched;

    String shaOf(String text) => sha256Hex(utf8.encode(text));

    void publish({String jarSha = '', String patchVersion = 'probe-1'}) =>
        write(
          artifacts,
          jsonEncode(<String, Object?>{
            'engineVersion': 'eng1',
            'patchVersion': patchVersion,
            'baseUrl': 'https://example.invalid/engine',
            'modules': <String, Object?>{
              'arm64_v8a_release': <String, Object?>{
                'sha256': jarSha.isEmpty
                    ? shaOf('patched $patchVersion')
                    : jarSha,
                'size': 1,
              },
            },
          }),
        );

    FlutterSdkStoreEnv androidEnv(String served) => FlutterSdkStoreEnv(
      repoRoot: repo,
      store: store,
      environment: hostEnv,
      log: (_) {},
      fetchEngine: (Uri url, File to) async {
        fetched.add('$url');
        to.writeAsStringSync(served);
      },
    );

    String jarOf(String v) =>
        '$out/io/flutter/arm64_v8a_release/$v/arm64_v8a_release-$v.jar';

    setUp(() {
      write('$repo/fushi/.fvmrc', '{"flutter": "9.9.9"}');
      artifacts =
          '$repo/ci/patches/flutter-engine/9.9.9/android/artifacts.json';
      out = '$repo/$kAndroidEngineRepo';
      fetched = <String>[];
    });

    test('没有 artifacts.json：没有补丁引擎，SDK 条目的键也与它无关', () async {
      expect(readAndroidEngine(androidEnv('')), isNull);
      final String before = await ensure();
      publish();
      expect(readAndroidEngine(androidEnv('')), isNotNull);
      expect(await ensure(), before);
    });

    test('装进本地 Maven 仓库：版本带补丁名、带 POM，每台机器只下一次', () async {
      publish();
      final FlutterSdkStoreEnv env = androidEnv('patched probe-1');
      Future<String> install() =>
          installAndroidEngineModule(env, 'arm64_v8a_release', out: out);
      expect(await install(), version);
      expect(File(jarOf(version)).readAsStringSync(), 'patched probe-1');
      expect(
        File('${jarOf(version)}.sha256').readAsStringSync(),
        shaOf('patched probe-1'),
      );
      expect(
        File(
          jarOf(version).replaceAll(RegExp(r'jar$'), 'pom'),
        ).readAsStringSync(),
        allOf(
          contains('<artifactId>arm64_v8a_release</artifactId>'),
          contains('<version>$version</version>'),
        ),
      );
      Directory(out).deleteSync(recursive: true);
      await install();
      expect(File(jarOf(version)).existsSync(), isTrue);
      expect(fetched, <String>[
        'https://example.invalid/engine/arm64_v8a_release.jar',
      ]);
    });

    test('校验和不符 / 没发布的模块：报错，不留可用的 jar', () async {
      publish();
      await expectLater(
        installAndroidEngineModule(
          androidEnv('tampered'),
          'arm64_v8a_release',
          out: out,
        ),
        throwsA(
          isA<FlutterSdkStoreException>().having(
            (FlutterSdkStoreException e) => e.message,
            'message',
            contains('SHA-256 mismatch'),
          ),
        ),
      );
      expect(File(jarOf(version)).existsSync(), isFalse);
      await expectLater(
        installAndroidEngineModule(
          androidEnv(''),
          'arm64_v8a_profile',
          out: out,
        ),
        throwsA(isA<FlutterSdkStoreException>()),
      );
    });

    test('同一个补丁名换了校验和：重跑换成新 jar', () async {
      publish();
      await installAndroidEngineModule(
        androidEnv('patched probe-1'),
        'arm64_v8a_release',
        out: out,
      );
      publish(jarSha: shaOf('rebuilt'));
      await installAndroidEngineModule(
        androidEnv('rebuilt'),
        'arm64_v8a_release',
        out: out,
      );
      expect(File(jarOf(version)).readAsStringSync(), 'rebuilt');
      expect(
        File('${jarOf(version)}.sha256').readAsStringSync(),
        shaOf('rebuilt'),
      );
    });
  });

  group('补丁解析与应用', () {
    test('hunk 可错位但必须逐字匹配；新增 / 删除文件拒绝', () {
      final List<FilePatch> p = parseUnifiedDiff(patchA, 't');
      final List<String> moved = p.single.applyTo(<String>[
        'header',
        ...lf(aDart).split('\n'),
      ], 't');
      expect(
        moved.join('\n'),
        'header\n${lf(aDart).replaceFirst('line 3', 'patched A\nline 3')}',
      );
      expect(
        () => p.single.applyTo(<String>['line 1', 'line 3'], 't'),
        throwsA(isA<FlutterSdkStoreException>()),
      );
      expect(
        () => parseUnifiedDiff(
          '--- /dev/null\n+++ b/new.dart\n@@ -0,0 +1 @@\n+x\n',
          't',
        ),
        throwsA(isA<FlutterSdkStoreException>()),
      );
    });

    test('LF 的批处理打完补丁一律写成 CR LF；别的文件保持原行尾（BUG-5824）', () {
      // 2026-12-03 dist worker：shared.bat 变成 LF 后 cmd 找不到
      // `:do_ensure_engine_version`，flutter --version 无限重试。以被替换的文件
      // 自己为行尾参照，LF 的启动脚本就永远是 LF。
      final String root = '${tmp.path.replaceAll(r'\', '/')}/lf_tree';
      write('$root/bin/x.bat', lf(xBat));
      write('$root/packages/flutter/lib/a.dart', aDart);
      write('$root/p/0001-a.patch', patchA);
      write('$root/p/0002-bat.patch', patchBat);
      applySdkPatchSet(root, <File>[
        File('$root/p/0001-a.patch'),
        File('$root/p/0002-bat.patch'),
      ]);
      final String bat = File('$root/bin/x.bat').readAsStringSync();
      expect(bat, contains('SET patched=1\r\n'));
      expect(
        RegExp(r'(?<!\r)\n').hasMatch(bat),
        isFalse,
        reason: 'LF 的批处理打完补丁必须是 CR LF',
      );
      expect(
        File('$root/packages/flutter/lib/a.dart').readAsStringSync(),
        'line 1\nline 2\npatched A\nline 3\nline 4\n',
      );
    });
  });
}

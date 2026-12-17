// tests-for-changes: .github/actions/**
// tests-for-changes: .github/workflows/**
// tests-for-changes: native/*/src/**

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/native_registry.dart';
import '../helpers/source_guard.dart';

/// 守卫：原生库登记表 `native/crates.json` 是「有哪些原生库、各平台要不要、缺了怎么办」的唯一来源，
/// 所有接线都与它一致。取代了以前逐 crate 复制、逐条钉接线点的 fushi_{compute,corpus,music,rwkv}
/// _hard_dependency_guard_test（每份两三百行）。
///
/// 三类消费方：
/// - **从登记表派生**（不许再手写 crate 名单）：Windows / Linux CMake（`native/fushi_native_libs.cmake`）、
///   macOS「Bundle native libraries」阶段（`fushi/macos/bundle_native_libs.sh`）、iOS「Check native libraries」
///   阶段（`fushi/ios/check_native_libs.sh`）、`tool/native_libs.ps1`、`tool/bootstrap.sh`、dist worker、
///   原生产物库命名（names.sh）、Linux app 出包核对（`tool/linux/build_bundle.sh`）、无头服务端 bundle
///   （`packages/fushi_server/tool/build_linux_bundle.sh`）、Android gradle（jniLibs 与缺库检查）、CI 的
///   Android 备库 action（`.github/actions/android-native-libs`）与主机测试库 action
///   （`.github/actions/host-test-libs`）。缺库语义（always / release / optional）
///   的定义只有一处（`tool/native_crates.py` 的 `REQUIRED_MODES`），「哪个库必需」只写在登记表里：带 Dart
///   绑定包的 Rust 库没有 Dart 回退，只能是 always（登记表加载期校验），Debug 构建缺库同样失败。
/// - **还在手写、由这里逐项对照登记表**：iOS 伞形 crate 的依赖段与 `extern crate`、CI workflow 的构建
///   与出包核对、构建桌面 app 的 job 备库（跑测试的 job 与 Android 构建已经只用上面两个 action）。
/// - **手写接线整体只减不增**：`native/crates_wiring_baseline.json`（逐 crate 复制的脚本 / action / workflow
///   的清单、点名两个以上原生库的文件及其点名集合、verify_abi.sh 调用点数）由 `tool/native_crates.py check`
///   与实际扫描逐项比对，多一个就红。新增 crate 不能再抄一份 CI 块 / 构建脚本，只能先把那一处改成读登记表。
///
/// 登记表本身与源码树的一致性（目录、构建脚本、外部源码、ABI 符号、构建脚本确实读登记表字段派生的
/// 环境变量、verify_abi.sh 期望集自动取）、上面的棘轮、源码键的唯一实现由 `tool/native_crates_test.py`
/// 钉住，这里跑它。
void main() {
  // 测试 cwd 是 `fushi/`。
  final String repo = p.normalize(p.absolute('..'));
  String read(String rel) {
    // 也在 group 体里（测试声明期）调用，那里不能 expect：缺文件直接抛。
    final File f = File(p.join(repo, rel));
    if (!f.existsSync()) throw StateError('$rel 不存在');
    return f.readAsStringSync().replaceAll('\r\n', '\n');
  }

  final Map<String, Object?> registry =
      jsonDecode(File(p.join(repo, 'native', 'crates.json')).readAsStringSync())
          as Map<String, Object?>;
  final List<_Crate> crates = <_Crate>[
    for (final Object? raw in registry['crates']! as List<Object?>)
      _Crate(raw! as Map<String, Object?>),
  ];
  Iterable<_Crate> onPlatform(String platform, {String? bundledBy}) =>
      crates.where(
        (_Crate c) =>
            c.platform(platform) != null &&
            (bundledBy == null || c.platform(platform)!.bundledBy == bundledBy),
      );
  final List<_Crate> hostTest = crates
      .where((_Crate c) => c.hostTestLib)
      .toList();
  final List<_Crate> serverLibs = crates.where((_Crate c) => c.server).toList();

  /// `.github/workflows/*.yml`：文件名 → 去注释正文，按名字排序。
  final Map<String, String> workflows = <String, String>{
    for (final File f
        in Directory(p.join(repo, '.github', 'workflows'))
            .listSync()
            .whereType<File>()
            .where((File f) => f.path.endsWith('.yml'))
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path)))
      p.basename(f.path): maskHashComments(
        f.readAsStringSync().replaceAll('\r\n', '\n'),
      ),
  };

  test('登记表的规模哨兵', () {
    expect(crates.length, greaterThanOrEqualTo(10));
    expect(
      onPlatform('windows', bundledBy: 'app').length,
      greaterThanOrEqualTo(7),
    );
    expect(
      hostTest.map((_Crate c) => c.name),
      containsAll(<String>[
        'fushi_compute',
        'fushi_fsrs',
        'fushi_music',
        // C++ 的词典引擎同样没有第二份 Dart 实现：与 Rust 库走同一条备库路径，不另起一套。
        'fushidicts',
      ]),
    );
    expect(
      serverLibs.map((_Crate c) => c.name),
      containsAll(<String>['fushi_compute', 'fushi_rwkv', 'fushidicts']),
    );
    expect(workflows.length, greaterThan(10));
  });

  test('带 Dart 绑定包的 Rust 库在每个平台都是 required: always（原生库是硬依赖）', () {
    // 没有 Dart 回退的库不存在「有就拷、没有就跳过」：缺库的包跑起来只会在用到时才出错，带着缺库的
    // 包跑测试得出的是伪结果。规则本身在 tool/native_crates.py 的加载期（写成 optional / release 时
    // 每个消费方都拒绝读登记表），这里钉住它确实咬到了东西，并点名拍板台
    // design-arch-b1-native-hard-deps 改成必需的三个。
    final List<_Crate> bound = <_Crate>[
      for (final _Crate c in crates)
        if (c.language == 'rust' && c.dartPackage != null) c,
    ];
    expect(
      bound.map((_Crate c) => c.name),
      containsAll(<String>['fushi_fsrs', 'fushi_p2p', 'fushi_web_core']),
    );
    for (final _Crate c in bound) {
      expect(c.platformNames, isNotEmpty, reason: c.name);
      for (final String platform in c.platformNames) {
        expect(
          c.platform(platform)!.required,
          'always',
          reason: '${c.name}.platforms.$platform',
        );
      }
    }
    // 仍然不是 always 的只剩确实可选的：C++ torrent 引擎（回退外接 qBittorrent）、只由安装器
    // 注册的资源管理器缩略图扩展、galgame helper。多出一个就得在这里写明它为什么可选。
    expect(
      <String>{
        for (final _Crate c in crates)
          for (final String platform in c.platformNames)
            if (c.platform(platform)!.required != 'always') c.name,
      },
      <String>{'fushi_torrent', 'fushi_shell_thumbs', 'galgame_hook'},
    );
  });

  test('tool/native_crates_test.py 通过（登记表 check + 手写接线棘轮 + 源码键）', () {
    final ProcessResult r = runPython(repo, <String>[
      p.join(repo, 'tool', 'native_crates_test.py'),
      '--verbose',
    ]);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect('${r.stderr}', contains('OK'));
    if (Platform.isWindows) {
      // Windows 上有 PowerShell：native_libs.ps1 -PrintKeys 那条必须真跑，不能以 skip 过关。
      // Assert the actual Windows probes ran. A summary like OK (skipped=4)
      // can refer to the unrelated Linux shell fixtures on a Windows host.
      final List<String> lines = r.stderr.toString().split('\n');
      for (final String probe in <String>[
        'test_native_libs_ps1_prints_the_same_keys',
        'test_concurrent_sibling_copies_run_with_file',
        'test_concurrent_sibling_copies_called_from_another_script',
        'test_stamp_written_by_powershell_is_read_back',
      ]) {
        expect(
          lines.singleWhere((String l) => l.startsWith('$probe (')).trim(),
          endsWith(' ... ok'),
        );
      }
      for (final String line in lines.where(
        (String l) => l.contains(' ... skipped'),
      )) {
        expect(line, contains('NativeLibsShTest.'));
        expect(line, contains('no bash on this host'));
      }
    }
  });

  group('派生的消费方不手写 crate 名单', () {
    // 判据是扫描结果，不是「两个名字连写」的正则：tool/native_crates.py 的手写接线扫描把每个文件点名的
    // 原生库（crate 名 / 连字符名 / 大写名 / 产物名，去注释）数出来，点名两个以上就进
    // native/crates_wiring_baseline.json 的 multi_crate_files。派生的消费方不许出现在里面（换分隔符、
    // 一行一个名字都绕不过去）；基线与实际逐项一致由上面的 Python 测试保证。
    final Map<String, Object?> wiring =
        jsonDecode(read('native/crates_wiring_baseline.json'))
            as Map<String, Object?>;
    final Map<String, Object?> multiCrateFiles =
        wiring['multi_crate_files']! as Map<String, Object?>;
    test('基线非空（扫描没跑空）', () {
      expect(multiCrateFiles.length, greaterThanOrEqualTo(5));
      expect(
        (wiring['per_crate_files']! as List<Object?>).length,
        greaterThanOrEqualTo(40),
      );
      expect(
        (wiring['verify_abi_calls']! as Map<String, Object?>).length,
        greaterThanOrEqualTo(5),
      );
    });
    for (final String rel in <String>[
      'tool/native_libs.ps1',
      'tool/native_libs.sh',
      'fushi/tool/dist_test/worker_prepare.sh',
      'fushi/tool/dist_test/worker_build.sh',
      'fushi/macos/bundle_native_libs.sh',
      'fushi/ios/check_native_libs.sh',
      'native/fushi_native_libs.cmake',
      '.github/actions/android-native-libs/action.yml',
      'fushi/android/app/build.gradle',
    ]) {
      test(rel, () {
        final String code = rel.endsWith('.gradle')
            ? maskComments(read(rel))
            : maskHashComments(read(rel));
        expect(
          code.contains('native_crates.py') || code.contains('crates.json'),
          isTrue,
          reason: '$rel 不读登记表',
        );
        expect(
          multiCrateFiles[rel],
          isNull,
          reason: '$rel 点名了多个原生库（手写清单）：改读 tool/native_crates.py',
        );
      });
    }
  });

  for (final (String platform, String prebuilt) in <(String, String)>[
    ('windows', 'windows-x64'),
    ('linux', 'linux-x64'),
  ]) {
    test('$platform CMake 经 fushi_native_libs.cmake 随包，不另写逐 crate 块', () {
      final String cmake = maskHashComments(
        read('fushi/$platform/CMakeLists.txt'),
      );
      expect(cmake, contains('$nativeRegistryCmakeModule")'));
      expect(cmake, contains('fushi_install_native_libs($platform $prebuilt '));
      for (final _Crate c in onPlatform(platform, bundledBy: 'app')) {
        expect(
          cmake,
          isNot(contains('native/${c.name}/prebuilt/')),
          reason: '${c.name} 由登记表随包，CMakeLists 里不能再有它的手写块',
        );
      }
    });
  }

  test('fushi_native_libs.cmake 对三种 required 各有处理', () {
    final String cmake = maskHashComments(read(nativeRegistryCmakeModule));
    expect(cmake, contains('if(required STREQUAL "always")'));
    expect(cmake, contains('message(FATAL_ERROR'));
    expect(cmake, contains('elseif(required STREQUAL "release")'));
    expect(
      cmake,
      contains(r'CMAKE_INSTALL_CONFIG_NAME MATCHES \"^(Profile|Release)$\"'),
    );
    expect(cmake, contains('elseif(required STREQUAL "optional")'));
  });

  test('fushi_native_libs.cmake 把登记表登记成 configure 输入（改登记表就重配）', () {
    // 登记表在 configure 期读入：不登记的话，已有 build 目录上改登记表（新增随包 crate、
    // always ↔ optional）不会重新 configure，新库不随包、缺库的 FATAL_ERROR 也不触发。
    final String cmake = maskHashComments(read(nativeRegistryCmakeModule));
    final int depends = cmake.indexOf(
      r'set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${native_dir}/crates.json")',
    );
    final int readAt = cmake.indexOf(
      r'file(READ "${native_dir}/crates.json" registry)',
    );
    expect(depends, greaterThanOrEqualTo(0), reason: '登记表没进 CONFIGURE_DEPENDS');
    expect(readAt, greaterThan(depends));
  });

  (int, int) runnerPhases(String pbx) {
    final int target = pbx.indexOf(
      '/* Runner */ = {\n\t\t\tisa = PBXNativeTarget;',
    );
    expect(
      target,
      greaterThanOrEqualTo(0),
      reason: '找不到 Runner 的 PBXNativeTarget',
    );
    final int phases = pbx.indexOf('buildPhases = (', target);
    return (phases, pbx.indexOf(');', phases));
  }

  test('macOS：一个「Bundle native libraries」阶段挂在 Runner 上，不留逐 crate 脚本', () {
    final String pbx = read('fushi/macos/Runner.xcodeproj/project.pbxproj');
    expect(
      pbx,
      contains(
        r'shellScript = "/bin/bash \"$PROJECT_DIR/bundle_native_libs.sh\"\n";',
      ),
    );
    final (int phases, int end) = runnerPhases(pbx);
    final int entry = pbx.indexOf('/* Bundle native libraries */,', phases);
    expect(entry, inExclusiveRange(phases, end), reason: '构建阶段没挂进 Runner');
    for (final _Crate c in onPlatform('macos', bundledBy: 'app')) {
      expect(
        File(
          p.join(repo, 'fushi', 'macos', 'bundle_${c.name}.sh'),
        ).existsSync(),
        isFalse,
        reason: '${c.name} 由 bundle_native_libs.sh 随包，不能再有单独脚本',
      );
    }
    final String script = read('fushi/macos/bundle_native_libs.sh');
    expect(script, contains('native_crates.py" bundle macos'));
    for (final String mode in <String>['always)', 'release)', 'optional)']) {
      expect(script, contains(mode), reason: '缺 $mode 分支');
    }
  });

  test('iOS：伞形库的依赖段、extern crate 与导出符号核对正好覆盖登记表里经伞形库链入的那些', () {
    final List<_Crate> memberCrates = <_Crate>[
      for (final _Crate c in onPlatform('ios'))
        if (c.platform('ios')!.via == 'fushi_ios_umbrella') c,
    ];
    final List<String> members = <String>[
      for (final _Crate c in memberCrates) c.name,
    ]..sort();
    expect(members, isNotEmpty);
    final String cargo = read('native/fushi_ios_umbrella/Cargo.toml');
    final String deps = cargo.substring(
      cargo.indexOf('[dependencies]'),
      cargo.indexOf('\n[', cargo.indexOf('[dependencies]') + 1),
    );
    final List<String> declared = <String>[
      for (final RegExpMatch m in RegExp(
        r'^(fushi_[a-z0-9_]+) = \{ path = "\.\./\1"',
        multiLine: true,
      ).allMatches(deps))
        m.group(1)!,
    ]..sort();
    expect(
      declared,
      members,
      reason: 'native/fushi_ios_umbrella/Cargo.toml [dependencies]',
    );
    final String lib = maskComments(
      read('native/fushi_ios_umbrella/src/lib.rs'),
    );
    final List<String> linked = <String>[
      for (final RegExpMatch m in RegExp(
        r'extern crate (fushi_[a-z0-9_]+);',
      ).allMatches(lib))
        m.group(1)!,
    ]..sort();
    expect(
      linked,
      members,
      reason: 'native/fushi_ios_umbrella/src/lib.rs 的 extern crate',
    );
    // 伞形库构建后的导出符号核对覆盖每个带 Dart 绑定包的成员：成员取自登记表（`ios-checks` = 有
    // abi_symbol 的伞形库成员），每个成员交给 `abi-verify` 核对（期望集与各 verify_abi.sh、`check` 同一个
    // 派生，求差也在那里按集合做），脚本里不再手写成员 / 绑定路径 / 阈值，也不自己 sort / comm
    // （shell 的 sort 按 locale 排，macOS 上 comm 曾把导出了的符号报成缺失）。
    final String build = maskHashComments(
      read('native/fushi_ios_umbrella/build_ios_staticlib.sh'),
    );
    expect(build, contains('native_crates.py" ios-checks'));
    expect(build, contains('native_crates.py" abi-verify "\$crate"'));
    expect(build, isNot(contains('.dart')));
    expect(build, isNot(matches(RegExp(r'\bcomm\s+-'))));
    for (final _Crate c in memberCrates) {
      if (c.dartPackage == null) continue;
      expect(
        c.abiSymbol,
        isNotNull,
        reason: '${c.name} 有 Dart 绑定却没 abi_symbol：ios-checks 不列它，伞形库不核对它的导出符号',
      );
    }
  });

  test(
    'iOS：Runner 在 Sources 之前跑「Check native libraries」，查登记表里每个有 ABI 握手符号的伞形库成员',
    () {
      final String pbx = read('fushi/ios/Runner.xcodeproj/project.pbxproj');
      expect(
        pbx,
        contains(
          r'shellScript = "/bin/bash \"$PROJECT_DIR/check_native_libs.sh\"\n";',
        ),
      );
      final (int phases, int end) = runnerPhases(pbx);
      final int check = pbx.indexOf(
        '/* Check native libraries (iOS umbrella) */,',
        phases,
      );
      final int sources = pbx.indexOf('/* Sources */,', phases);
      expect(check, inExclusiveRange(phases, end), reason: '构建阶段没挂进 Runner');
      expect(check, lessThan(sources), reason: '检查阶段必须在 Sources 之前');
      // 伞形库无条件链入每个成员（`via` ⇒ required: always，登记表加载期校验），所以编译前核对的
      // 范围就是「有 abi_symbol 的成员」，不靠另一个字段点名、也没有「optional 的伞形库成员」。
      final List<_Crate> members = <_Crate>[
        for (final _Crate c in onPlatform('ios'))
          if (c.platform('ios')!.via != null) c,
      ];
      for (final _Crate c in members) {
        expect(c.platform('ios')!.required, 'always', reason: c.name);
      }
      final List<String> checked = <String>[
        for (final String line in nativeCrates(repo, <String>['ios-checks']))
          line.split('\t').first,
      ];
      expect(checked, <String>[
        for (final _Crate c in members)
          if (c.abiSymbol != null) c.name,
      ]);
      expect(
        checked,
        containsAll(<String>[
          'fushi_compute',
          'fushi_fsrs',
          'fushi_rwkv',
          'fushi_music',
          'fushi_corpus',
        ]),
      );
      final String script = read('fushi/ios/check_native_libs.sh');
      expect(script, contains('native_crates.py" ios-checks'));
      expect(script, contains(r'exit "$failed"'));
    },
  );

  group('Android gradle 从登记表派生（jniLibs 与缺库检查）', () {
    final String gradle = maskComments(read('fushi/android/app/build.gradle'));
    test('读登记表，随包目录取自它，不点名任何原生库', () {
      expect(
        gradle,
        contains(
          "providers.fileContents(layout.projectDirectory.file('../../../native/crates.json'))",
        ),
        reason: '登记表必须作为配置期输入读入（改登记表 → 重新配置）',
      );
      // 预编译（jniLibs）与本次构建从源码编的两类各取各的：口径是 bundled_by 等不等于 build.gradle
      // 自己（tool/native_crates.py 的 ANDROID_PREBUILT_OWNER）。
      expect(
        nativeCrates(repo, <String>['list', '--android-local']),
        isNotEmpty,
      );
      expect(
        read('tool/native_crates.py'),
        contains('ANDROID_PREBUILT_OWNER = "fushi/android/app/build.gradle"'),
      );
      expect(
        gradle,
        contains(
          "def fushiAndroidPrebuiltOwner = 'fushi/android/app/build.gradle'",
        ),
      );
      expect(
        gradle,
        contains(
          '.findAll { it.platforms?.android?.artifact && '
          'it.platforms.android.bundled_by == fushiAndroidPrebuiltOwner }',
        ),
      );
      expect(
        gradle,
        contains(
          '.findAll { it.platforms?.android?.artifact && '
          'it.platforms.android.bundled_by != fushiAndroidPrebuiltOwner }',
        ),
      );
      expect(
        gradle,
        contains(
          'main.jniLibs.srcDirs += fushiAndroidNativeLibs.collect { it.dir }',
        ),
      );
      expect(
        gradle,
        contains(r'file("../../../native/${crate.name}/prebuilt/android")'),
      );
      final List<_Crate> android = onPlatform('android').toList();
      expect(android.length, greaterThanOrEqualTo(8));
      for (final _Crate c in android) {
        expect(
          gradle,
          isNot(contains(c.name)),
          reason: 'build.gradle 不该再点名 ${c.name}（读登记表）',
        );
        expect(gradle, isNot(contains('checkFushi${c.camel}Native')));
      }
    });
    test('缺库检查按 required 分档：always 每个变体都查（Debug 也查），release 那档 Debug 不查', () {
      final int register = gradle.indexOf(
        'def registerFushiNativeCheck = { String taskName, String required ->',
      );
      expect(register, greaterThanOrEqualTo(0));
      final String body = gradle.substring(
        register,
        gradle.indexOf('\n}\n', register),
      );
      expect(
        body,
        contains('fushiAndroidNativeLibs.findAll { it.required == required }'),
      );
      expect(body, contains(r'new File(lib.dir, "${abi}/${lib.artifact}")'));
      expect(body, contains('throw new GradleException'));
      expect(
        gradle,
        contains(
          "def checkFushiNativeLibs = registerFushiNativeCheck('checkFushiNativeLibs', 'always')",
        ),
      );
      expect(
        gradle,
        contains(
          "def checkFushiReleaseNativeLibs = registerFushiNativeCheck('checkFushiReleaseNativeLibs', 'release')",
        ),
      );
      final int hook = gradle.indexOf(
        'if (task.name.startsWith("merge") && task.name.endsWith("JniLibFolders")) {',
      );
      expect(hook, greaterThanOrEqualTo(0));
      final int always = gradle.indexOf(
        'task.dependsOn(checkFushiNativeLibs)',
        hook,
      );
      final int notDebug = gradle.indexOf(
        'if (!task.name.contains("Debug")) {',
        hook,
      );
      final int release = gradle.indexOf(
        'task.dependsOn(checkFushiReleaseNativeLibs)',
        hook,
      );
      expect(
        always,
        greaterThan(hook),
        reason: 'always 档没挂在 merge*JniLibFolders 上',
      );
      expect(
        always,
        lessThan(notDebug),
        reason: 'always 档必须每个变体都查，不能缩进「非 Debug」分支',
      );
      expect(release, greaterThan(notDebug));
    });
    test('从源码编的 always 库：每个变体收齐 .so 之后核对它确实进了包', () {
      final List<_Crate> sourceBuilt = <_Crate>[
        for (final _Crate c in onPlatform('android'))
          if (c.platform('android')!.bundledBy !=
              'fushi/android/app/build.gradle')
            c,
      ];
      expect(
        sourceBuilt.map((_Crate c) => c.name),
        contains('fushi_aacs'),
        reason: 'Android 的 libfushi_aacs.so 由 externalNativeBuild 的 CMake 顺带编',
      );
      for (final _Crate c in sourceBuilt) {
        // 登记的构建文件真的把这个目录编进去了（tool/native_crates.py check 同样核对）。
        final String owner = c.platform('android')!.bundledBy!.split(' ').first;
        expect(
          read(owner),
          contains('../${c.name}'),
          reason: '$owner 没有把 native/${c.name} 编进 Android 构建',
        );
        expect(
          gradle,
          contains('path "../../../$owner"'),
          reason: 'build.gradle 的 externalNativeBuild 没指向 $owner',
        );
      }
      final int verify = gradle.indexOf(
        'def verifyFushiSourceBuiltNativeLibs = { Task mergeTask ->',
      );
      expect(verify, greaterThanOrEqualTo(0));
      final String body = gradle.substring(
        verify,
        gradle.indexOf('\n}\n', verify),
      );
      expect(
        body,
        contains(
          "fushiAndroidSourceBuiltLibs.findAll { it.required == 'always' }",
        ),
      );
      expect(body, contains('mergeTask.outputs.files.asFileTree.visit'));
      expect(body, contains('throw new GradleException'));
      final int hook = gradle.indexOf(
        'if (task.name.startsWith("merge") && task.name.endsWith("NativeLibs")) {',
      );
      expect(hook, greaterThanOrEqualTo(0));
      expect(
        gradle.indexOf('verifyFushiSourceBuiltNativeLibs(task)', hook),
        greaterThan(hook),
        reason: '核对没挂在 merge*NativeLibs 上（每个出包变体都必经）',
      );
    });
    test('登记表里 Android 上必需的库：拍板改成必需的三个都在', () {
      expect(<String>[
        for (final _Crate c in onPlatform('android'))
          if (c.platform('android')!.required == 'always') c.name,
      ], containsAll(<String>['fushi_fsrs', 'fushi_p2p', 'fushi_web_core']));
      expect(nativeCrates(repo, <String>['list', '--android-local']), <String>[
        for (final _Crate c in onPlatform('android'))
          if (c.language == 'rust' &&
              c.platform('android')!.required == 'always')
            c.name,
      ]);
    });
  });

  test('crate 外的 #[path] 源码都列进登记表 external_sources（BUG-4988）', () {
    final RegExp pathAttr = RegExp(r'#\[path\s*=\s*"([^"]+)"\s*\]');
    final List<String> missing = <String>[];
    int externalSeen = 0;
    for (final _Crate c in crates.where((_Crate c) => c.language == 'rust')) {
      final Directory crateDir = Directory(p.join(repo, 'native', c.name));
      final Directory src = Directory(p.join(crateDir.path, 'src'));
      if (!src.existsSync()) continue;
      for (final File rs
          in src
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.rs'))) {
        for (final RegExpMatch m in pathAttr.allMatches(
          rs.readAsStringSync(),
        )) {
          final String target = p.normalize(
            p.join(p.dirname(rs.path), m.group(1)!),
          );
          if (p.isWithin(crateDir.path, target)) continue;
          externalSeen++;
          final String rel = p.posix.joinAll(
            p.split(p.relative(target, from: repo)),
          );
          if (!c.externalSources.contains(rel)) missing.add('${c.name}: $rel');
          final File gate = File(
            p.join(repo, '.github', 'workflows', 'native-${c.short}-gate.yml'),
          );
          if (gate.existsSync() &&
              !gate.readAsStringSync().contains("- '$rel'")) {
            missing.add('${p.basename(gate.path)} 的 paths 缺 $rel');
          }
        }
      }
    }
    expect(externalSeen, greaterThan(0), reason: '扫描器没找到任何外部 #[path]');
    expect(missing, isEmpty, reason: missing.join('\n'));
  });

  group('本地备库：缺 cargo 报错而不是跳过，跳过只能显式', () {
    // tool/bootstrap.ps1 把备库交给 tool/native_libs.ps1；两条入口（ps1 / sh）都读登记表，
    // 没有 cargo 时直接失败——跳过的结果是之后 CMake / Gradle / 加载器才报错，离原因更远。
    test('tool/bootstrap.ps1 → tool/native_libs.ps1', () {
      final String ps1 = maskHashComments(read('tool/bootstrap.ps1'));
      expect(ps1, contains(r'param([switch]$SkipNativeCompute)'));
      expect(ps1, contains("'native_libs.ps1'"));
      final String libs = maskHashComments(read('tool/native_libs.ps1'));
      final int cargo = libs.indexOf('Get-Command cargo');
      expect(cargo, greaterThanOrEqualTo(0));
      final int missing = libs.indexOf('if (-not \$cargo) {', cargo);
      expect(missing, greaterThan(cargo));
      expect(
        libs.substring(missing, missing + 60),
        contains('throw'),
        reason: '缺 cargo 必须 throw',
      );
      expect(
        libs,
        contains(
          r"$NativeHostLocal = @('--host-local', (Get-NativeHostLayout).Platform)",
        ),
      );
      expect(
        libs,
        isNot(contains("'--host-test'")),
        reason: '主机平台备的是 --host-local（测试库 + 构建必需的库），不是只备测试库',
      );
      expect(
        libs,
        contains("Get-NativeCrateList -Filter @('--android-local')"),
      );
      expect(libs, contains("'build-env'"));
    });
    test('tool/bootstrap.sh → tool/native_libs.sh', () {
      final String boot = maskHashComments(read('tool/bootstrap.sh'));
      // 出发布包只编进包的 prebuilt（--host-build），不编只当测试库用的那份（fushidicts 进包的
      // 由 app 的 CMake / Xcode 阶段从源码编）：bootstrap.sh 只分支，两份清单都在 native_libs.sh 里。
      final int release = boot.indexOf(
        r'elif [ "${FUSHI_RELEASE_NATIVE:-}" = 1 ]; then',
      );
      expect(release, greaterThanOrEqualTo(0), reason: '发布模式要单独一支');
      final int devBranch = boot.indexOf('\nelse\n', release);
      expect(devBranch, greaterThan(release));
      expect(
        boot.substring(release, devBranch),
        contains('bash tool/native_libs.sh --release'),
      );
      expect(
        boot.substring(devBranch, boot.indexOf('\nfi\n', devBranch)),
        contains('bash tool/native_libs.sh'),
      );
      expect(boot, isNot(contains('build-env')), reason: '编库只在 native_libs.sh');

      final String sh = maskHashComments(read('tool/native_libs.sh'));
      expect(sh, contains(r'nc() { "$py" tool/native_crates.py "$@"; }'));
      expect(sh, contains(r'nc list --host-build "$platform"'));
      expect(sh, contains(r'nc list --host-local "$platform"'));
      expect(
        sh,
        contains(r'exec "$py" tool/native_crates.py host-stale "$platform"'),
        reason: '--check 只调 host-stale（戳记判定的唯一实现）',
      );
      final int cargo = sh.indexOf('! command -v cargo >/dev/null 2>&1; then');
      expect(cargo, greaterThanOrEqualTo(0));
      expect(
        sh.substring(cargo, sh.indexOf('\n  fi', cargo)),
        contains('return 1'),
        reason: '缺 cargo 必须失败',
      );
      expect(sh, contains(r'nc get "$crate" "build.$platform"'));
      expect(sh, contains(r'nc build-env "$crate" --with-id-audit-variant'));
      expect(sh, contains(r'bash "native/$crate/$script"'));
      expect(sh, contains(r'nc stamp-write "$rel" "$tree"'));
      expect(
        sh,
        isNot(contains('mtimeUtcTicks')),
        reason: '戳记格式只在 native_crates.py',
      );
    });
    test('dist worker：prepare 备主机平台必需的库，Android 构建前备 Android 必需的库', () {
      final String prepare = maskHashComments(
        read('fushi/tool/dist_test/worker_prepare.sh'),
      );
      expect(prepare, contains(r'native_crates.py list --host-local "$host"'));
      expect(prepare, isNot(contains('--host-test')));
      final String build = maskHashComments(
        read('fushi/tool/dist_test/worker_build.sh'),
      );
      expect(build, contains('native_crates.py list --android-local'));
      // 编不出来就是失败，不跳过（之后 gradle 的缺库检查才报错，离原因更远）。
      expect(
        build,
        contains(
          r'run_child bash "native/$crate/build_android_so.sh" "$ndk" $abis',
        ),
      );
      expect(build, contains(r'[ "$status" -eq 0 ] || finish "$status"'));
    });
    test('主机平台要备的库 ⊇ 测试库 ∪ 本平台 app 构建必需的 Rust 库', () {
      for (final String platform in <String>['windows', 'linux', 'macos']) {
        final List<String> listed = nativeCrates(repo, <String>[
          'list',
          '--host-local',
          platform,
        ]);
        expect(
          listed,
          containsAll(<String>{
            for (final _Crate c in hostTest) c.name,
            for (final _Crate c in onPlatform(platform, bundledBy: 'app'))
              if (c.language == 'rust' &&
                  c.platform(platform)!.required == 'always')
                c.name,
          }),
          reason: platform,
        );
        expect(listed, contains('fushi_p2p'), reason: platform);
      }
    });
    test('出发布包要备的库 = app 直接打包 prebuilt 的必需库，不含只给测试宿主用的 prebuilt', () {
      for (final String platform in <String>['windows', 'linux', 'macos']) {
        final List<String> listed = nativeCrates(repo, <String>[
          'list',
          '--host-build',
          platform,
        ]);
        expect(listed, <String>[
          for (final _Crate c in onPlatform(platform, bundledBy: 'app'))
            if (c.language == 'rust' &&
                c.platform(platform)!.required == 'always')
              c.name,
        ], reason: platform);
        // 词典引擎进包的那份由 app 的 CMake / Xcode 阶段从源码编：发布构建不再另编一份 prebuilt。
        expect(listed, isNot(contains('fushidicts')), reason: platform);
        expect(
          nativeCrates(repo, <String>['list', '--host-local', platform]),
          contains('fushidicts'),
          reason: '$platform：测试宿主要加载它',
        );
      }
    });
    test('Linux 出包脚本经 bootstrap.sh 备库，不另点名 Rust 库去编', () {
      final String sh = maskHashComments(read('tool/linux/build_bundle.sh'));
      expect(
        sh,
        contains('FUSHI_RELEASE_NATIVE=1 bash tool/bootstrap.sh'),
        reason: '出包走 bootstrap.sh 的发布模式（只编进包的 prebuilt、不带测试 feature）',
      );
      final int bootstrap = sh.indexOf('bash tool/bootstrap.sh');
      final int build = sh.indexOf('flutter build linux --release');
      expect(bootstrap, greaterThanOrEqualTo(0));
      expect(build, greaterThan(bootstrap));
      for (final _Crate c in onPlatform('linux', bundledBy: 'app')) {
        expect(
          sh,
          isNot(contains('native/${c.name}/build_linux_so.sh')),
          reason: '${c.name} 由 bootstrap.sh 按登记表备，build_bundle.sh 不该再点名编它',
        );
      }
    });
  });

  group('CI：构建 app 的 job 备齐该平台 required: always 的库', () {
    // 缺任何一个，CMake / Xcode 构建阶段 / Gradle 在构建期直接失败，Debug 构建也一样。按 job 判定
    // （库是 job 内的文件，别的 job 备了不算），覆盖全部 workflow，不是点名几条发布流水线。
    // Linux app 只经 tool/linux/build_bundle.sh 构建（上面那条钉住它经 bootstrap.sh 备库）；
    // iOS 经伞形库整体链入（上面 iOS 两条）。
    final RegExp androidBuild = RegExp(
      r'\bflutter(?:\s+--verbose)?\s+build\s+(?:apk|appbundle)\b(?!\s+--config-only)'
      r'|comprehensive-test\.sh --platform=android'
      r'|gradlew\S*\s+(?:\S+\s+)*:app:(?:assemble|bundle)',
    );
    bool provides(String job, _Crate c, String platform) {
      if (platform == 'android') {
        return job.contains('uses: ./.github/actions/android-native-libs\n') ||
            job.contains('native/${c.name}/${c.build['android']}');
      }
      return job.contains('native/${c.name}/${c.build[platform]}');
    }

    final Set<String> seen = <String>{};
    for (final MapEntry<String, String> wf in workflows.entries) {
      for (final MapEntry<String, String> job in workflowJobs(
        wf.value,
      ).entries) {
        final Set<String> platforms = <String>{
          ...nativeAppBuildPlatforms(
            job.value,
          ).intersection(<String>{'windows', 'macos'}),
          if (androidBuild.hasMatch(job.value)) 'android',
        };
        for (final String platform in platforms) {
          final String id = '${wf.key}/${job.key}：$platform';
          seen.add(id);
          test(id, () {
            final List<String> missing = <String>[
              for (final _Crate c in onPlatform(platform))
                if (c.language == 'rust' &&
                    c.platform(platform)!.required == 'always' &&
                    (platform == 'android' ||
                        c.platform(platform)!.bundledBy == 'app') &&
                    !provides(job.value, c, platform))
                  c.name,
            ];
            expect(
              missing,
              isEmpty,
              reason:
                  '$id 构建 app，但没备登记表里 $platform 上必需的 $missing：'
                  '构建会在缺库检查上失败。Android 用 '
                  '`uses: ./.github/actions/android-native-libs`（读登记表），'
                  '桌面跑 native/<crate>/<登记表 build.$platform>。',
            );
          });
        }
      }
    }
    test('规模哨兵：找到了各条构建 app 的 job', () {
      expect(
        seen,
        containsAll(<String>[
          'build-multiplatform.yml/windows：windows',
          'build-multiplatform.yml/macos：macos',
          'build-multiplatform.yml/android：android',
          'release-desktop.yml/windows：windows',
          'release-desktop.yml/macos：macos',
          'main.yml/build：android',
          'release.yml/build：android',
        ]),
      );
    });
    test('android-native-libs 的清单取自登记表，缺产物即失败', () {
      final String action = maskHashComments(
        read('.github/actions/android-native-libs/action.yml'),
      );
      expect(
        action,
        contains(
          r'crates="$(python3 tool/native_crates.py list --android-local)"',
        ),
      );
      expect(
        action,
        contains(
          r'bash "native/$crate/$script" "$ANDROID_NDK_LATEST_HOME" "${need[@]}"',
        ),
      );
      expect(action, contains('Missing Android library'));
      expect(
        action,
        contains(r'bash "native/$crate/verify_abi.sh" "$so" "$nm_bin"'),
      );
    });
  });

  group('CI：出包的 workflow 编每个 always 库并核对它在包里', () {
    final Map<String, String> wf = <String, String>{
      for (final String name in <String>[
        'build-multiplatform.yml',
        'release-desktop.yml',
        'release.yml',
        'release-server.yml',
      ])
        name: workflows[name]!,
    };
    for (final _Crate c in crates.where((_Crate c) => c.language == 'rust')) {
      final _Platform? win = c.platform('windows');
      final _Platform? mac = c.platform('macos');
      final _Platform? android = c.platform('android');
      final _Platform? ios = c.platform('ios');
      if (win?.required == 'always' && win?.bundledBy == 'app') {
        test('${c.name}：Windows', () {
          for (final String name in <String>[
            'build-multiplatform.yml',
            'release-desktop.yml',
          ]) {
            expect(
              wf[name],
              contains('native/${c.name}/build_windows_dll.ps1'),
              reason: name,
            );
            expect(
              wf[name],
              contains('\\${win!.artifact}'),
              reason: '$name 没核对包里的 ${win.artifact}',
            );
          }
        });
      }
      if (mac?.required == 'always' && mac?.bundledBy == 'app') {
        test('${c.name}：macOS', () {
          for (final String name in <String>[
            'build-multiplatform.yml',
            'release-desktop.yml',
          ]) {
            expect(
              wf[name],
              contains('native/${c.name}/build_macos_dylib.sh'),
              reason: name,
            );
            expect(
              wf[name],
              contains('Contents/Frameworks/${mac!.artifact}'),
              reason: name,
            );
          }
        });
      }
      if (mac?.bundledBy == 'app' && c.dartPackage != null) {
        // 出包后对 .app 里的那份做导出符号核对：PR 门核对 "$bin"，发布核对 "$runner"。
        test('${c.name}：macOS 包里那份的导出符号核对', () {
          final String call =
              'native/${RegExp.escape(c.name)}/verify_abi\\.sh"?(?: --no-plugin)? ';
          expect(
            RegExp(
              '$call"\\\$bin" nm',
            ).hasMatch(wf['build-multiplatform.yml']!),
            isTrue,
            reason:
                'build-multiplatform.yml 没对包里的 ${mac!.artifact} 跑 verify_abi.sh',
          );
          expect(
            RegExp('$call"\\\$runner" nm').hasMatch(wf['release-desktop.yml']!),
            isTrue,
            reason: 'release-desktop.yml 没对包里的 ${mac.artifact} 跑 verify_abi.sh',
          );
        });
      }
      if (android != null && android.required == 'always') {
        test('${c.name}：Android', () {
          expect(
            wf['release.yml'],
            contains('native/${c.name}/build_android_so.sh'),
          );
          expect(wf['release.yml'], contains('lib/\$abi/${android.artifact}'));
        });
      }
      if (ios?.via != null && c.dartPackage != null) {
        test('${c.name}：iOS Runner 的符号核对', () {
          expect(
            RegExp(
              'native/${c.name}/verify_abi\\.sh(?: --no-plugin)? fushi/build/ios/iphoneos/Runner\\.app/Runner nm',
            ).hasMatch(wf['release-desktop.yml']!),
            isTrue,
            reason: 'release-desktop.yml 没核对 iOS Runner 里 ${c.name} 的符号',
          );
        });
      }
    }
  });

  group('CI：无头服务端 bundle 带登记表里 server: true 的每个库', () {
    // 服务端随包的原生库是登记表的 `server` 列（app 的子集）。bundle 脚本读登记表；
    // workflow 里逐 crate 的步骤还是手写，这里按登记表对照。
    final String linuxServer =
        workflowJobs(workflows['build-multiplatform.yml']!)['linux-server'] ??
        '';
    final String releaseServer = workflows['release-server.yml']!;
    test('前置：找到 linux-server job', () => expect(linuxServer, isNotEmpty));
    for (final _Crate c in serverLibs) {
      final _Platform linux = c.platform('linux')!;
      test('${c.name}：build-multiplatform.yml 的 linux-server 编它并拿产物做冒烟', () {
        expect(linuxServer, contains('native/${c.name}/build_linux_so.sh'));
        // 冒烟用的那份库：bundle/lib 里的，或（torrent：dart build 的原生资产钩子自己装进 bundle）
        // 构建脚本产出的 prebuilt。
        expect(
          RegExp(
            '(?:bundle/lib|native/${c.name}/prebuilt/linux-x64)/'
            '${RegExp.escape(linux.artifact!)}',
          ).hasMatch(linuxServer),
          isTrue,
          reason: 'linux-server 没拿 ${linux.artifact} 做任何核对 / 冒烟',
        );
      });
      if (c.language != 'rust') continue;
      test('${c.name}：release-server.yml 的 Linux / Windows 包都编它并带上', () {
        expect(
          releaseServer,
          contains(
            'packages/fushi_server/tool/build_linux_bundle.sh rust ${c.name}',
          ),
        );
        final _Platform win = c.platform('windows')!;
        expect(
          releaseServer,
          contains('native/${c.name}/build_windows_dll.ps1'),
        );
        expect(
          releaseServer,
          contains(
            'Copy-Item native/${c.name}/prebuilt/windows-x64/${win.artifact} \$lib -Force',
          ),
        );
      });
    }
    test('build_linux_bundle.sh 的 Rust crate 清单、拷贝与出包核对都读登记表', () {
      final String sh = maskHashComments(
        read('packages/fushi_server/tool/build_linux_bundle.sh'),
      );
      expect(
        sh,
        contains(
          r'RUST_CRATES=($(python3 tool/native_crates.py list --server --language rust))',
        ),
      );
      expect(
        sh,
        contains(
          r'SERVER_LIBS="$(python3 tool/native_crates.py artifacts linux --server)"',
        ),
      );
      expect(sh, contains(r'bash "native/$crate/build_linux_so.sh"'));
      expect(sh, contains(r'bash "native/$crate/verify_abi.sh"'));
      expect(
        sh,
        contains(
          r'cp "native/$crate/prebuilt/linux-x64/$artifact" "$BUNDLE/lib/"',
        ),
      );
      expect(
        sh,
        contains(r'for f in bin/fushi_server bin/fushi-anki-sync $libs \'),
        reason: 'verify 的清单必须取自登记表',
      );
      for (final _Crate c in serverLibs.where(
        (_Crate c) => c.language == 'rust',
      )) {
        expect(
          sh,
          isNot(contains(c.name)),
          reason: 'build_linux_bundle.sh 不该再点名 ${c.name}（读登记表）',
        );
      }
    });
    test('Linux app 出包核对（tool/linux/build_bundle.sh）的库清单读登记表', () {
      final String sh = maskHashComments(read('tool/linux/build_bundle.sh'));
      expect(
        sh,
        contains(
          r'registry_libs="$("$py" tool/native_crates.py artifacts linux | cut -f2)"',
        ),
      );
      expect(
        sh,
        contains(
          r'for lib in $registry_libs libapp.so libflutter_linux_gtk.so; do',
        ),
      );
      final int verify = sh.indexOf(
        'step "verify required native libs are in the bundle"',
      );
      expect(verify, greaterThanOrEqualTo(0));
      expect(
        sh.substring(verify, sh.indexOf('step "unresolved', verify)),
        isNot(contains('libfushi')),
        reason: '出包核对不手写原生库的产物名',
      );
    });
  });

  group('CI：跑 flutter test 的 job 经 host-test-libs 备齐主机测试库', () {
    // 主机测试库（登记表 host_test_lib）没有第二份 Dart 实现：job 没备库，测试在运行时成片报库不可用。
    // 规则只有一条、没有逐 job 的例外表：每个跑 flutter test 的 job 都用 `.github/actions/host-test-libs`
    // （读登记表备齐并导出 <CRATE>_LIB），只测无头服务端的 job 带 `server: 'true'`。唯一的另一种形态是
    // 「拿刚装进服务端 bundle 的库跑测试」的 job：它测的就是随包产物，所以显式把 <CRATE>_LIB 指向 bundle
    // 里的那一份，覆盖面同样由登记表（server: true）定。
    final RegExp testCommand = RegExp(
      r'flutter_test_failures\.dart|\bflutter test\b',
    );
    final RegExp useAction = RegExp(
      r'uses: \./\.github/actions/host-test-libs\n'
      r'(?:[ \t]+with:\n((?:[ \t]+[a-z-]+:[^\n]*\n)+))?',
    );
    Map<String, String> inputsOf(RegExpMatch use) => <String, String>{
      for (final RegExpMatch m in RegExp(
        r"^[ \t]+([a-z-]+):[ \t]*'?([^\n]*?)'?[ \t]*$",
        multiLine: true,
      ).allMatches(use.group(1) ?? ''))
        m.group(1)!: m.group(2)!,
    };
    bool pointsAt(String job, _Crate c) =>
        RegExp('\\b${c.envPrefix}_LIB\\b').hasMatch(job);

    final Set<String> seen = <String>{};
    for (final MapEntry<String, String> wf in workflows.entries) {
      final Map<String, String> jobs = workflowJobs(wf.value);
      for (final MapEntry<String, String> job in jobs.entries) {
        if (!testCommand.hasMatch(job.value)) continue;
        final String id = '${wf.key}/${job.key}';
        seen.add(id);
        final List<RegExpMatch> uses = useAction.allMatches(job.value).toList();
        if (_bundledLibTestJobs.contains(id)) {
          test('$id：测随包产物，<CRATE>_LIB 指向 bundle 里的库', () {
            expect(uses, isEmpty, reason: '$id 测的是随包的库，不该再另编一份测试库');
            expect(
              <String>[
                for (final _Crate c in hostTest)
                  if (c.server && !pointsAt(job.value, c)) c.name,
              ],
              isEmpty,
              reason: '$id 没把这些服务端主机测试库的 <CRATE>_LIB 指向随包产物',
            );
          });
          continue;
        }
        test(id, () {
          expect(
            uses,
            hasLength(1),
            reason:
                '$id 跑 flutter test，必须正好用一次 '
                '`uses: ./.github/actions/host-test-libs`（读登记表备库并导出 <CRATE>_LIB）',
          );
          expect(
            uses.single.start,
            lessThan(testCommand.firstMatch(job.value)!.start),
            reason: '$id：库必须在第一条测试命令之前备好',
          );
          final Map<String, String> inputs = inputsOf(uses.single);
          expect(
            inputs['server'] == 'true',
            _serverTestJobs.contains(id),
            reason: "$id：只有只测无头服务端的 job 带 server: 'true'",
          );
          expect(
            <String>[
              for (final _Crate c in hostTest)
                if (pointsAt(job.value, c)) c.name,
            ],
            isEmpty,
            reason: '$id 手写了 <CRATE>_LIB：环境变量由 host-test-libs 读登记表导出，job 里不再写',
          );
          final String? source = inputs['from-artifact'];
          if (source == null) return;
          // Resolve the optional producer before checking its identity and needs.
          final String artifact =
              source ==
                  r"${{ needs.plan.outputs.packages == 'true' && 'host-test-libs-linux-x64' || '' }}"
              ? 'host-test-libs-linux-x64'
              : source;
          // 只下载的 job：同一条 workflow 里得有一个用同一个 action、同样的 server 取值上传这份
          // artifact 的 job，并且排在本 job 的 needs 里（否则下载到的是空的 / 别的库集合）。
          final List<String> producers = <String>[
            for (final MapEntry<String, String> other in jobs.entries)
              for (final RegExpMatch use in useAction.allMatches(other.value))
                if (inputsOf(use)['upload-artifact'] == artifact &&
                    (inputsOf(use)['server'] == 'true') ==
                        (inputs['server'] == 'true'))
                  other.key,
          ];
          if (wf.key == 'main.yml' && artifact == 'host-test-libs-linux-x64') {
            // Two mutually exclusive producers share this name. Both are
            // dependencies, and only a verified upload suppresses the build.
            expect(
              producers,
              unorderedEquals(<String>['plan', 'host-test-libs']),
            );
            expect(jobs['plan'], contains("restore-only: 'true'"));
            expect(
              jobs['host-test-libs'],
              contains("needs.plan.outputs.host_ready != 'true'"),
            );
          } else {
            expect(producers, hasLength(1), reason: '$id 下载 $artifact');
          }
          final RegExpMatch? needs = RegExp(
            r'^    needs:[ \t]*\[([^\]\n]*)\]',
            multiLine: true,
          ).firstMatch(job.value);
          expect(
            (needs?.group(1) ?? '').split(',').map((String s) => s.trim()),
            containsAll(producers),
            reason: '$id 下载 $artifact，needs 里却没有上传它的 $producers',
          );
        });
      }
    }
    test('规模哨兵：找到了各条跑测试的 job，点名的 job 都还在', () {
      expect(
        seen,
        containsAll(<String>[
          'main.yml/package-tests',
          'main.yml/unit-tests',
          'main.yml/affected-tests',
          'release.yml/tests',
          'golden-tests.yml/goldens',
          'ci-config-gate.yml/guards',
          ..._serverTestJobs,
          ..._bundledLibTestJobs,
        ]),
      );
    });
    test('用 host-test-libs 的 job 不出桌面包、不出服务端发布 bundle', () {
      // 这个 action 往 prebuilt/<平台>/ 放的是测试用的库：带登记表的 test_features（例：SRS 内核的原始 SQL
      // 通道），id_audit 的 crate 还多一份带审计的。同一个 job 之后再打桌面包 / 服务端 bundle，就会把
      // 测试 feature 带进发布产物（verify_abi.sh 会拦，但那是事后）。出包的 job 走各自的发布构建步骤。
      int users = 0;
      for (final MapEntry<String, String> wf in workflows.entries) {
        for (final MapEntry<String, String> job in workflowJobs(
          wf.value,
        ).entries) {
          if (!useAction.hasMatch(job.value)) continue;
          users++;
          final String id = '${wf.key}/${job.key}';
          expect(nativeAppBuildPlatforms(job.value), isEmpty, reason: id);
          expect(
            job.value,
            isNot(contains('build_linux_bundle.sh')),
            reason: id,
          );
          expect(
            wf.key,
            isNot(anyOf('release-desktop.yml', 'release-server.yml')),
            reason: id,
          );
        }
      }
      expect(users, greaterThanOrEqualTo(8));
    });
    test('host-test-libs 的清单、测试构建参数与导出的环境变量都取自登记表', () {
      final String action = maskHashComments(
        read('.github/actions/host-test-libs/action.yml'),
      );
      expect(
        action,
        contains(
          r'libs="$("$py" tool/native_crates.py host-test-libs "$platform" $server_flag)"',
        ),
      );
      expect(
        action,
        contains(
          r'build_env="$("$PY" tool/native_crates.py build-env "$crate" --with-id-audit-variant)"',
        ),
      );
      expect(action, contains(r'env $build_env bash "native/$crate/$script"'));
      expect(action, contains('Missing host test library'));
      // 产物级核对：每个库该带 / 不该带哪些测试 feature 取登记表，逐条跑 crate 自己的 verify 脚本。
      expect(
        action,
        contains(
          r'checks="$("$PY" tool/native_crates.py host-test-checks "$PLATFORM" $SERVER_FLAG)"',
        ),
      );
      final int handshake = action.indexOf(
        r'"$PY" .github/actions/host-test-libs/verify_abi.py "$PLATFORM" $SERVER_FLAG',
      );
      expect(handshake, greaterThan(action.indexOf('id: verify')));
      expect(
        handshake,
        lessThan(action.indexOf('tool/native_crates.py host-test-env')),
      );
      expect(action, contains(r'bash "$verify" "$lib" "$want"'));
      expect(
        action,
        contains(
          r'tool/native_crates.py host-test-env "$PLATFORM" $SERVER_FLAG --root "$GITHUB_WORKSPACE"',
        ),
      );
      expect(
        <String>[
          for (final _Crate c in crates)
            if (RegExp(
              '(?<![A-Za-z0-9_])(?:${c.name}|${c.dashed}|${c.name.toUpperCase()}|${c.envPrefix})(?![A-Za-z0-9_])',
            ).hasMatch(action))
              c.name,
        ],
        isEmpty,
        reason: 'host-test-libs 不点名任何原生库',
      );
    });
    test('产物级核对在备库之后、导出环境变量之前，生产者与消费者 job 都跑', () {
      // 核对步骤没有 if：自己编的 job 核对刚编出的库，from-artifact 的 job 核对下载到的库。
      final List<String> steps = read(
        '.github/actions/host-test-libs/action.yml',
      ).split(RegExp(r'\n    - name: '));
      int indexOf(String name) =>
          steps.indexWhere((String s) => s.startsWith(name));
      final int build = indexOf('Build the host test libraries');
      final int fetch = indexOf('Fetch the host test libraries');
      final int verify = indexOf(
        'Verify the test features of the host test libraries',
      );
      final int export = indexOf('Point the tests at the libraries');
      expect(build, greaterThan(0));
      expect(fetch, greaterThan(build));
      expect(verify, greaterThan(fetch));
      expect(export, greaterThan(verify));
      // 条件只写先后依赖（备库那一步成功），不按 job 种类（inputs.*）挑：两种 job 都跑。
      final RegExpMatch? verifyIf = RegExp(
        r'^\s+if:\s*(.+)$',
        multiLine: true,
      ).firstMatch(maskHashComments(steps[verify]));
      expect(verifyIf, isNotNull, reason: '核对步骤要点名它核对的库从哪来');
      expect(verifyIf!.group(1), isNot(contains('inputs.')));
      expect(
        verifyIf.group(1),
        allOf(
          contains("steps.build.outcome == 'success'"),
          contains("steps.fetch.outcome == 'success'"),
        ),
        reason: '核对步骤不按 job 种类挑：两种 job 都跑',
      );
    });
    test('host-test-checks 对每个声明测试 feature 的主机测试库逐份核对', () {
      // 登记表声明 test_features / id_audit 的库：普通那份每个测试 feature 都要 present、审计 absent，
      // 审计那份全部 present。脚本是 crate 自己的 verify_<feature>.sh，必须存在并认 absent|present。
      final List<Object?> rawCrates =
          (jsonDecode(read('native/crates.json'))
                  as Map<String, Object?>)['crates']!
              as List<Object?>;
      final Map<String, Map<String, Object?>> byName =
          <String, Map<String, Object?>>{
            for (final Map<String, Object?> c
                in rawCrates.cast<Map<String, Object?>>())
              '${c['name']}': c,
          };
      int withFeatures = 0;
      for (final String platform in <String>['windows', 'linux', 'macos']) {
        final Map<String, List<String>> libs = <String, List<String>>{
          for (final String line in nativeCrates(repo, <String>[
            'host-test-libs',
            platform,
          ]))
            line.split('\t').first: line.split('\t').sublist(2),
        };
        final Set<String> checks = nativeCrates(repo, <String>[
          'host-test-checks',
          platform,
        ]).toSet();
        final Set<String> expected = <String>{};
        for (final MapEntry<String, List<String>> lib in libs.entries) {
          final Map<String, Object?> crate = byName[lib.key]!;
          final List<String> features = '${crate['test_features'] ?? ''}'
              .split(',')
              .where((String f) => f.isNotEmpty)
              .toList();
          final bool audit = crate['id_audit'] == true;
          if (features.isEmpty && !audit) continue;
          withFeatures++;
          String script(String feature) =>
              'native/${lib.key}/verify_$feature.sh';
          final String plain = lib.value[0];
          final String loaded = lib.value[1];
          for (final String f in features) {
            expected.add('${script(f)}\t$plain\tpresent');
            if (audit) expected.add('${script(f)}\t$loaded\tpresent');
            final String text = read(script(f));
            expect(text, contains('absent'), reason: script(f));
            expect(text, contains('present'), reason: script(f));
          }
          if (audit && !features.contains('id_audit')) {
            expect(loaded, isNot(plain), reason: lib.key);
            expected.add('${script('id_audit')}\t$plain\tabsent');
            expected.add('${script('id_audit')}\t$loaded\tpresent');
          }
        }
        expect(checks, expected, reason: platform);
      }
      // 登记表里确实有这样的库（规则没有悄悄空转）。
      expect(withFeatures, greaterThanOrEqualTo(3));
    });
    test('host-test-env 导出的正是登记表里每个主机测试库的 <CRATE>_LIB', () {
      // 用一棵只有空文件的假树问工具（真库在 CI 上才编），核对变量名集合与服务端子集。
      final Directory tmp = Directory.systemTemp.createTempSync(
        'host-test-env',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      for (final String platform in <String>['windows', 'linux', 'macos']) {
        for (final String line in nativeCrates(repo, <String>[
          'host-test-libs',
          platform,
        ])) {
          final List<String> cols = line.split('\t');
          expect(cols, hasLength(4), reason: line);
          for (final String rel in cols.sublist(2)) {
            File(p.join(tmp.path, rel)).createSync(recursive: true);
          }
        }
        for (final bool server in <bool>[false, true]) {
          final ProcessResult r = runPython(repo, <String>[
            p.join(repo, 'tool', 'native_crates.py'),
            'host-test-env',
            platform,
            if (server) '--server',
            '--root',
            tmp.path,
          ]);
          expect(r.exitCode, 0, reason: '${r.stderr}');
          final Set<String> names = <String>{
            for (final String line in '${r.stdout}'.split('\n'))
              if (line.contains('=')) line.split('=').first.trim(),
          };
          expect(
            names.where((String n) => n.endsWith('_LIB')).toSet(),
            <String>{
              for (final _Crate c in hostTest)
                if (!server || c.server) '${c.envPrefix}_LIB',
            },
            reason: '$platform server=$server',
          );
        }
      }
    });
  });

  test('经登记表备库的 job 不再叠一条逐 crate 的 setup action', () {
    // 跑测试的 job 用 host-test-libs、出 Android 包的 job 用 android-native-libs（都读登记表）。
    // 逐 crate 的 setup-fushi-<crate> 只留给出桌面 / 服务端发布包的 job 与 crate 自己的 native-*-gate；
    // 在已经按登记表备库的 job 里再用它，就是同一个库的第二条备库路径（两边的构建参数、导出的环境
    // 变量各管各的，后跑的那条悄悄赢）。
    final RegExp registryAction = RegExp(
      r'uses: \./\.github/actions/(host-test-libs|android-native-libs)\n',
    );
    final RegExp setupAction = RegExp(
      r'uses: \./\.github/actions/(setup-fushi-[a-z0-9-]+)\n',
    );
    int registryJobs = 0;
    final Set<String> used = <String>{};
    for (final MapEntry<String, String> wf in workflows.entries) {
      for (final RegExpMatch m in setupAction.allMatches(wf.value)) {
        used.add(m.group(1)!);
      }
      for (final MapEntry<String, String> job in workflowJobs(
        wf.value,
      ).entries) {
        if (!registryAction.hasMatch(job.value)) continue;
        registryJobs++;
        expect(
          <String>[
            for (final RegExpMatch m in setupAction.allMatches(job.value))
              m.group(1)!,
          ],
          isEmpty,
          reason: '${wf.key}/${job.key} 已经按登记表备库，不再用逐 crate 的 setup action',
        );
      }
    }
    expect(registryJobs, greaterThanOrEqualTo(10));
    // 没有任何 workflow 在用的 setup action 不留着（留着就会被当成可用的备库路径接回去）。
    final Set<String> present = <String>{
      for (final FileSystemEntity e in Directory(
        p.join(repo, '.github', 'actions'),
      ).listSync())
        if (e is Directory && p.basename(e.path).startsWith('setup-fushi-'))
          p.basename(e.path),
    };
    expect(present, used);
  });

  group('CI：读登记表的 workflow，其 paths 过滤放行登记表', () {
    // 登记表决定哪些库随包、缺库怎么办、产物库叫什么。一条 workflow 只要（直接或经 action / 脚本 /
    // 平台构建）读它，paths 过滤就必须放行登记表的实现文件，否则只改登记表的 PR 不触发这条 workflow，
    // 随包行为变了却没有任何构建验证。job 正文里看不到这层依赖（CMake / Xcode / names.sh 间接读），
    // 所以按「读登记表的文件」的传递闭包判定，不靠人记。
    final Set<String> readers = nativeRegistryReaders(repo);
    test('闭包非空', () {
      expect(
        readers,
        containsAll(<String>[
          '.github/actions/native-store-names/names.sh',
          'tool/bootstrap.sh',
          'tool/native_libs.ps1',
          nativeRegistryCmakeModule,
          'fushi/windows/CMakeLists.txt',
          'fushi/macos/bundle_native_libs.sh',
          'fushi/ios/check_native_libs.sh',
          'packages/fushi_server/tool/build_linux_bundle.sh',
        ]),
      );
    });
    int filtered = 0;
    for (final MapEntry<String, String> wf in workflows.entries) {
      if (!readsNativeRegistry(wf.value, readers)) continue;
      final List<List<String>> filters = workflowPathFilters(wf.value);
      if (filters.isEmpty) continue;
      filtered++;
      test(wf.key, () {
        final Set<String> cmakeBuilds = nativeAppBuildPlatforms(
          wf.value,
        ).intersection(<String>{'windows', 'linux'});
        for (final List<String> filter in filters) {
          for (final String input in <String>[
            ...nativeRegistryFiles,
            if (cmakeBuilds.isNotEmpty) nativeRegistryCmakeModule,
          ]) {
            expect(
              githubPathFilterMatches(filter, input),
              isTrue,
              reason:
                  '${wf.key} 读原生库登记表，但它的 paths 过滤不放行 $input：'
                  "加一行 - '$input'。",
            );
          }
        }
      });
    }
    test(
      '至少覆盖 build-multiplatform / main / release-desktop',
      () => expect(filtered, greaterThanOrEqualTo(3)),
    );
  });

  group('CI：native-<crate>-gate 的 paths 放行它编 / 测 / 核对的全部输入', () {
    // 门的 paths 是手写的，输入却来自两处派生（nativeCrateInputs，build-multiplatform 的平台 job 守卫
    // 用同一个实现）：源码键（`native_crates.py paths <crate>`：crate 目录、#[path] 外部源码、Cargo
    // path 依赖如 fushi_ffi_core）与 verify_abi.sh 判定读的 crate 目录外文件（它交 tool/native_crates.py
    // abi-verify 核对：登记表本身，加 `abi-inputs <crate>` 列出的绑定包 lib/、fushi_ffi_view 的
    // native_call.dart 等）。任何一个不在 paths 里，只改它的 PR
    // 不触发这条门，缺口要等到下一次碰该 crate 的构建才暴露。
    // 门编 / 测 / 核对哪些 crate 按门的 job 正文认（nativeCratesUsedBy，与 build-multiplatform 平台 job
    // 守卫同一判据），不只认门自己那一个：门里对别的登记 crate 跑的任何一步，它的输入同样要放行。
    final Set<String> registered = <String>{
      for (final _Crate c in crates) c.name,
    };
    int gates = 0;
    int verifyGates = 0;
    for (final _Crate c in crates) {
      final String gateRel = '.github/workflows/native-${c.short}-gate.yml';
      final String? gate = workflows['native-${c.short}-gate.yml'];
      if (gate == null) continue;
      gates++;
      final int jobsAt = gate.indexOf('\njobs:\n');
      final Map<String, bool> used = nativeCratesUsedBy(
        jobsAt < 0 ? '' : gate.substring(jobsAt),
        registered,
      );
      if (used[c.name] ?? false) verifyGates++;
      test(gateRel, () {
        expect(
          used.keys,
          contains(c.name),
          reason: '$gateRel 的 job 正文里认不出它自己的 crate（native/${c.name}）；提取失效了？',
        );
        final List<String> inputs = <String>[
          for (final MapEntry<String, bool> u in used.entries)
            for (final String rel in nativeCrateInputs(
              repo,
              u.key,
              verifyAbi: u.value,
            ))
              pathFilterProbe(repo, rel),
        ];
        final List<List<String>> filters = workflowPathFilters(gate);
        expect(filters, isNotEmpty, reason: '$gateRel 没有 paths 过滤');
        final List<String> missing = <String>[
          for (final List<String> filter in filters)
            for (final String input in inputs)
              if (!githubPathFilterMatches(filter, input)) input,
        ];
        expect(
          missing,
          isEmpty,
          reason: '$gateRel 的 paths 不放行这些输入：${missing.toSet().join(', ')}',
        );
      });
    }
    test('扫描器覆盖到门', () {
      expect(gates, greaterThanOrEqualTo(6));
      expect(verifyGates, greaterThanOrEqualTo(5));
    });
  });
}

final class _Platform {
  _Platform(Map<String, Object?> raw)
    : artifact = raw['artifact'] as String?,
      required = raw['required']! as String,
      bundledBy = raw['bundled_by'] as String?,
      via = raw['via'] as String?;

  final String? artifact;
  final String required;
  final String? bundledBy;
  final String? via;
}

final class _Crate {
  _Crate(Map<String, Object?> raw)
    : name = raw['name']! as String,
      language = raw['language']! as String,
      dartPackage = raw['dart_package'] as String?,
      abiSymbol = raw['abi_symbol'] as String?,
      hostTestLib = raw['host_test_lib'] == true,
      envPrefix =
          raw['env_prefix'] as String? ??
          (raw['name']! as String).toUpperCase(),
      server = raw['server'] == true,
      externalSources = <String>[
        for (final Object? s
            in (raw['external_sources'] as List<Object?>?) ?? <Object?>[])
          s! as String,
      ],
      build = <String, String>{
        for (final MapEntry<String, Object?> e
            in ((raw['build'] as Map<String, Object?>?) ?? <String, Object?>{})
                .entries)
          e.key: e.value! as String,
      },
      _platforms = <String, _Platform>{
        for (final MapEntry<String, Object?> e
            in ((raw['platforms'] as Map<String, Object?>?) ??
                    <String, Object?>{})
                .entries)
          e.key: _Platform(e.value! as Map<String, Object?>),
      };

  final String name;
  final String language;
  final String? dartPackage;
  final String? abiSymbol;
  final bool hostTestLib;

  /// `<envPrefix>_LIB` 等环境变量的前缀：crate 名大写，登记表写了 `env_prefix` 的用它
  /// （`tool/native_crates.py` 的 `Crate.env_prefix`）。
  final String envPrefix;
  final bool server;
  final List<String> externalSources;

  /// 平台 → `native/<crate>/` 下的构建脚本名。
  final Map<String, String> build;
  final Map<String, _Platform> _platforms;

  _Platform? platform(String p) => _platforms[p];

  Iterable<String> get platformNames => _platforms.keys;

  /// `fushi_web_core` → `web-core`（native-<short>-gate.yml）。
  String get short => name.replaceFirst('fushi_', '').replaceAll('_', '-');

  /// `fushi_web_core` → `fushi-web-core`（.github/actions/setup-<dashed>）。
  String get dashed => name.replaceAll('_', '-');

  /// `fushi_web_core` → `WebCore`（gradle 的 checkFushi<Camel>Native）。
  String get camel => name
      .replaceFirst('fushi_', '')
      .split('_')
      .map(
        (String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}',
      )
      .join();
}

/// 只测无头服务端的 job：`host-test-libs` 带 `server: 'true'`，备的是登记表里 `server: true` 的主机测试库
/// （app 的子集，不带只进 app 的库）。期望集由登记表派生，这里只点名哪些 job 是服务端 job。
const Set<String> _serverTestJobs = <String>{'server-gate.yml/server'};

/// 拿随包产物跑测试的 job：先把库编进服务端 bundle，再把 `<CRATE>_LIB` 指向 bundle 里的那一份去跑测试
/// （测的就是要发出去的库，所以不另编测试库）。
const Set<String> _bundledLibTestJobs = <String>{
  'build-multiplatform.yml/linux-server',
};

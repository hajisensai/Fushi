import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

/// BUG-3427 守卫：iOS Runner 必须链伞形 Rust 静态库 `native/fushi_ios_umbrella`
/// （互联 P2P 的 `fp2p_*` + SRS 排程内核的 `ffsrs_*` + 计算内核的 `ffc_*` 合一），CI 出包后
/// 必须三组符号都核对。
///
/// 洞的形状：SRS 内核上线时 iOS 侧只做到「伞形库编得过」，Runner 仍只接 fushi_p2p
/// 单独那份。iOS 上 Dart 用 `DynamicLibrary.process()` 找 `ffsrs_*`，找不到就静默判
/// 「内核不可用」——包照常构建、CI 全绿、TestFlight 照发，用户打开复习页才看到
/// 「本机的排程内核不可用」。所以这里钉三处接线，任何一处被改回 p2p 单库都红：
///
/// - `Flutter/{Debug,Release}.xcconfig` include 伞形库生成的 xcconfig，不再 include
///   fushi_p2p 单独那份（两份单独 .a 同时 `-force_load` 会撞重复的 Rust std 符号）；
/// - Runner 的 `OTHER_LDFLAGS` 用 `$(FUSHI_IOS_NATIVE_LDFLAGS)`；
/// - 两条出 iOS 包的 workflow 在 Runner 上同时跑 fushi_p2p / fushi_fsrs / fushi_compute 的
///   verify_abi.sh；
/// - iOS Runner（主二进制 / xcarchive）的每条 ffsrs_* 核对旁都有同参数的 fwc_* 与 frwkv_*
///   （RWKV 排程推理，硬依赖；其 Runner 构建阶段由 native_crate_registry_guard_test 钉）核对；
/// - fushi_compute 是硬依赖：Runner 有一个在编译前跑 `check_native_libs.sh` 的构建阶段，
///   伞形库缺失（`#include?` 静默缺席）或是不含 `ffc_*` 的旧件时让构建失败。
void main() {
  // 测试 cwd 是 `fushi/`。
  String read(String path) {
    final File file = File(path);
    expect(file.existsSync(), isTrue, reason: '${file.absolute.path} 不存在');
    return file.readAsStringSync().replaceAll('\r\n', '\n');
  }

  /// 去掉整行注释（xcconfig 的 `//`、YAML 的 `#`）：注释里本就会提到这些名字，
  /// 拿散文当接线会让守卫在没接线时照样绿。
  String stripComments(String text, String marker) => text
      .split('\n')
      .where((String line) => !line.trimLeft().startsWith(marker))
      .join('\n');

  for (final String config in <String>['Debug', 'Release']) {
    test('ios/Flutter/$config.xcconfig 接伞形库、不接 p2p 单库', () {
      final String xc = stripComments(
        read('ios/Flutter/$config.xcconfig'),
        '//',
      );
      expect(
        xc,
        contains(
          '#include? "../../../native/fushi_ios_umbrella/prebuilt/ios/'
          'fushi_ios_umbrella.xcconfig"',
        ),
      );
      expect(xc, isNot(contains('native/fushi_p2p/prebuilt/ios')));
      expect(xc, isNot(contains('native/fushi_fsrs/prebuilt/ios')));
      expect(xc, isNot(contains('native/fushi_web_core/prebuilt/ios')));
    });
  }

  test('Runner 三个配置的 OTHER_LDFLAGS 都用 FUSHI_IOS_NATIVE_LDFLAGS', () {
    final String pbx = read('ios/Runner.xcodeproj/project.pbxproj');
    expect(
      RegExp(r'"\$\(FUSHI_IOS_NATIVE_LDFLAGS\)"').allMatches(pbx).length,
      3,
    );
    expect(pbx, isNot(contains('FUSHI_P2P_LDFLAGS')));
    expect(pbx, isNot(contains('FUSHI_FSRS_LDFLAGS')));
    expect(pbx, isNot(contains('FUSHI_WEB_CORE_LDFLAGS')));
  });

  test('出 iOS 包的 workflow 编伞形库，并在 Runner 上核对 ffsrs_* / fwc_* 符号', () {
    for (final String path in <String>[
      '../.github/workflows/build-multiplatform.yml',
      '../.github/workflows/release-desktop.yml',
    ]) {
      final String workflow = stripComments(
        workflowRuns(path.split('/').last),
        '#',
      );
      expect(
        workflow,
        contains(
          'bash native/fushi_ios_umbrella/build_ios_staticlib.sh device',
        ),
        reason: path,
      );
      expect(
        workflow,
        isNot(contains('native/fushi_p2p/build_ios_staticlib.sh')),
        reason: '$path：iOS 不能再链 fushi_p2p 单库',
      );
      // 凡是核对「app 产物」（iOS Runner、macOS bundle 里的 dylib）的 fp2p_* 步骤，都必须有
      // 同参数的 ffsrs_* 与 ffc_* 核对；参数是 fushi_p2p 自己 prebuilt 产物的那几条不算。
      final List<String> p2pChecks = <String>[
        for (final String line in workflow.split('\n'))
          if (line.contains('native/fushi_p2p/verify_abi.sh') &&
              !line.contains('fushi_p2p.') &&
              !line.contains('libfushi_p2p'))
            line.trim(),
      ];
      expect(p2pChecks, isNotEmpty, reason: '$path：没找到 Runner 符号核对');
      for (final String check in p2pChecks) {
        expect(
          workflow,
          contains(check.replaceFirst('fushi_p2p/', 'fushi_fsrs/')),
          reason: '$path：「$check」只核对了 fp2p_*，缺 ffsrs_*',
        );
        expect(
          workflow,
          // iOS 产物那几条带 `--ios`（不编 aacs / torrent 特性）。
          contains(
            RegExp(
              RegExp.escape(
                check.replaceFirst('fushi_p2p/', 'fushi_compute/'),
              ).replaceFirstMapped(
                RegExp(r'verify_abi\\\.sh"?'),
                (Match m) => '${m[0]}(?: --ios)?',
              ),
            ),
          ),
          reason: '$path：「$check」只核对了 fp2p_*，缺 ffc_*',
        );
      }
      // 网页广告拦截内核（fwc_*）同样静态链进 iOS Runner：只核对「iOS 产物」那几条
      // （Runner 主二进制 / xcarchive 里的 Runner），macOS dylib 的核对不在此列。
      final List<String> iosRunnerChecks = <String>[
        for (final String line in workflow.split('\n'))
          if (line.contains('native/fushi_fsrs/verify_abi.sh') &&
              (line.contains('Runner.app/Runner') ||
                  line.contains('"\$runner"') ||
                  line.contains('"\$bin"')))
            line.trim(),
      ];
      expect(iosRunnerChecks, isNotEmpty, reason: '$path：没找到 iOS Runner 符号核对');
      for (final String check in iosRunnerChecks) {
        expect(
          workflow,
          contains(check.replaceFirst('fushi_fsrs/', 'fushi_web_core/')),
          reason: '$path：「$check」只核对了 ffsrs_*，缺 fwc_*',
        );
        // RWKV 排程推理（frwkv_*，硬依赖）同样静态链进 iOS Runner。
        expect(
          workflow,
          contains(check.replaceFirst('fushi_fsrs/', 'fushi_rwkv/')),
          reason: '$path：「$check」只核对了 ffsrs_*，缺 frwkv_*',
        );
      }
    }
  });

  test('Runner 在编译前硬检查伞形库里有 fushi_compute（ffc_*）', () {
    final String pbx = read('ios/Runner.xcodeproj/project.pbxproj');
    expect(
      pbx,
      contains(
        r'shellScript = "/bin/bash \"$PROJECT_DIR/check_native_libs.sh\"\n";',
      ),
    );
    // 必须挂在 Runner 的 buildPhases 里、且排在 Sources 之前（编译 / 链接之前就失败）。
    final int target = pbx.indexOf(
      '/* Runner */ = {\n\t\t\tisa = PBXNativeTarget;',
    );
    expect(
      target,
      greaterThanOrEqualTo(0),
      reason: '找不到 Runner 的 PBXNativeTarget',
    );
    final int phases = pbx.indexOf('buildPhases = (', target);
    final int check = pbx.indexOf(
      '/* Check native libraries (iOS umbrella) */,',
      phases,
    );
    final int sources = pbx.indexOf('/* Sources */,', phases);
    expect(phases, greaterThanOrEqualTo(0));
    expect(check, greaterThan(phases), reason: '构建阶段没挂进 Runner');
    expect(check, lessThan(sources), reason: '检查阶段必须在 Sources 之前');

    final String script = read('ios/check_native_libs.sh');
    expect(script, contains(r'prebuilt/ios/${sdk}/libfushi_ios_umbrella.a'));
    expect(script, contains('FUSHI_IOS_NATIVE_LDFLAGS'));
    // 查哪些 crate、各查哪个 ABI 符号取自登记表（ios-checks）；fushi_compute 在其中由
    // native_crate_registry_guard_test 钉住。
    expect(script, contains('tool/native_crates.py" ios-checks'));
    expect(script, contains('exit 1'));
  });

  // 上面只钉文本；这一组把 check_native_libs.sh 真跑起来（假 nm 给一份远超管道缓冲的符号表），
  // 让「检查脚本本身判错」在 PR 的单测里就红，而不是等 develop 的发布 ios job。2026-11-29：
  // `printf | grep -q` + pipefail 在符号排在前面时吃 SIGPIPE，把导出了的 ABI 符号判成没导出。
  group('check_native_libs.sh 实跑（假 nm、大符号表）', () {
    late Directory root;
    late List<String> abiSymbols;

    String bash() {
      if (!Platform.isWindows) return 'bash';
      final String exec =
          '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
      // <Git>/mingw64/libexec/git-core -> <Git>/bin/bash.exe
      return '${File(exec).parent.parent.parent.path}/bin/bash.exe';
    }

    String posix(String path) => path.replaceAll(r'\', '/');

    setUp(() {
      root = Directory.systemTemp.createTempSync('ios_check_native_libs_');
      for (final String rel in <String>[
        'tool/native_crates.py',
        'native/crates.json',
        'fushi/ios/check_native_libs.sh',
      ]) {
        final File dst = File('${root.path}/$rel')
          ..parent.createSync(recursive: true);
        File('../$rel').copySync(dst.path);
      }
      final File archive = File(
        '${root.path}/native/fushi_ios_umbrella/prebuilt/ios/iphoneos/'
        'libfushi_ios_umbrella.a',
      )..createSync(recursive: true);
      expect(archive.existsSync(), isTrue);
      final ProcessResult checks = Process.runSync(bash(), <String>[
        '-c',
        r'python3 "$1" ios-checks',
        '-',
        posix('${root.path}/tool/native_crates.py'),
      ]);
      expect(checks.exitCode, 0, reason: '${checks.stderr}');
      abiSymbols = '${checks.stdout}'
          .trim()
          .split('\n')
          .map((String line) => line.trim().split('\t').last)
          .toList();
      expect(abiSymbols, isNotEmpty);
    });

    tearDown(() => root.deleteSync(recursive: true));

    /// 写一个假 `nm`：先吐 [present] 这些 ABI 符号（最坏情形：排在最前），再吐 20 万行填充
    /// （约 6 MB，远超管道缓冲），然后跑检查脚本。
    ProcessResult runCheck(List<String> present) {
      final Directory bin = Directory('${root.path}/bin')..createSync();
      final File nm = File('${bin.path}/nm')
        ..writeAsStringSync(
          '#!/usr/bin/env bash\n'
          '${present.map((String s) => "echo '0000000000000000 T _$s'").join('\n')}\n'
          "awk 'BEGIN { for (i = 0; i < 200000; i++) "
          'print "0000000000000000 T _filler_symbol_" i }\'\n',
        );
      expect(
        Process.runSync(bash(), <String>[
          '-c',
          r'chmod +x "$1" && [ -x "$1" ]',
          '-',
          posix(nm.path),
        ]).exitCode,
        0,
      );
      return Process.runSync(
        bash(),
        <String>[
          '-c',
          // Git Bash 的 PATH 用 ':' 分隔，`C:/...` 要先换成 `/c/...`。
          r'b=$1; command -v cygpath > /dev/null && b=$(cygpath -u "$b"); '
              r'PATH="$b:$PATH" exec bash "$2/check_native_libs.sh"',
          '-',
          posix(bin.path),
          posix('${root.path}/fushi/ios'),
        ],
        environment: <String, String>{
          'PROJECT_DIR': posix('${root.path}/fushi/ios'),
          'PLATFORM_NAME': 'iphoneos',
          'FUSHI_IOS_NATIVE_LDFLAGS': '-force_load x',
        },
      );
    }

    test('每个 ABI 符号都导出时通过（符号排在大符号表最前也不误判）', () {
      final ProcessResult r = runCheck(abiSymbols);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stderr}', isNot(contains('does not export')));
    });

    test('缺一个 ABI 符号时失败并点名它', () {
      final String missing = abiSymbols.last;
      final ProcessResult r = runCheck(
        abiSymbols.where((String s) => s != missing).toList(),
      );
      expect(r.exitCode, 1, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stderr}', contains('does not export $missing'));
      expect(
        RegExp('does not export').allMatches('${r.stderr}').length,
        1,
        reason: '${r.stderr}',
      );
    });
  });
}

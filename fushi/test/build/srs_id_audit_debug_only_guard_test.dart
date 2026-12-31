// tests-for-changes: .github/actions/**
// tests-for-changes: .github/workflows/**

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

/// fushi_fsrs 的 ID 审计（cargo feature `id_audit`，native/fushi_fsrs/src/store/ids.rs `audit`）只给测试与本机
/// 调试构建用：带审计的库落在 `native/fushi_fsrs/prebuilt/<平台>/id_audit/`，由调试构建 / 测试宿主的加载器从仓库里
/// 找到（packages/fushi_srs `FushiFsrs.libraryCandidates`）。**发布产物不许带审计**——这里钉住做到这一点的几处：
///
/// 1. 打包只拷 `prebuilt/<平台>/` 里的普通库：各平台的打包文件不提 `id_audit`。
/// 2. 发布 / 构建流水线不编那份库：workflow 与 composite action 里不出现 `ID_AUDIT_VARIANT`、`-IdAudit`。唯一的例外
///    是给测试 job 备库的 `.github/actions/host-test-libs`（按登记表 `id_audit` 编出审计那份并把测试指过去）；
///    用它的 job 不出桌面包 / 服务端 bundle，由 native_crate_registry_guard_test 钉住。
/// 3. 发布产物过 `verify_abi.sh` 时顺带查「不带审计」（`verify_id_audit.sh … absent`）；Windows 的构建脚本自己查。
/// 4. 本机 prebuilt 里的两份库确实一份不带、一份带（存在才查）。
void main() {
  const String marker = 'id audit: ';
  const String crate = '../native/fushi_fsrs';

  String read(String path) {
    final File f = File(path);
    expect(f.existsSync(), isTrue, reason: '请从 fushi/ 包根跑测试：$path');
    return f.readAsStringSync();
  }

  test('打包文件只认普通库，不提 id_audit', () {
    // 每个平台把 fushi_fsrs 带进包的那个文件。它们都必须提到 fushi_fsrs（否则清单过期了），且不提审计那份。
    const List<String> bundlers = <String>[
      '../native/fushi_ios_umbrella/build_ios_staticlib.sh',
      '../native/fushi_fsrs/build_ios_staticlib.sh',
      '../native/fushi_fsrs/build_android_so.sh',
      '../native/fushi_fsrs/build_android_so.ps1',
    ];
    // Windows / Linux CMake、macOS 阶段与 Android gradle 按登记表随包（native/crates.json 里 fushi_fsrs
    // 在桌面三端 bundled_by=app、Android 上由 build.gradle 读登记表的 platforms.android），实现里不写
    // crate 名，只查它们不提审计那份。
    for (final String path in <String>[
      'windows/CMakeLists.txt',
      'linux/CMakeLists.txt',
      '../native/fushi_native_libs.cmake',
      'macos/bundle_native_libs.sh',
      'android/app/build.gradle',
    ]) {
      final String text = read(path);
      expect(text, isNot(contains('id_audit')), reason: path);
      expect(text, isNot(contains('ID_AUDIT')), reason: path);
    }
    final String registry = read('../native/crates.json');
    final Map<String, dynamic> root =
        jsonDecode(registry) as Map<String, dynamic>;
    final Map<String, dynamic> fsrs = (root['crates'] as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .singleWhere(
          (Map<String, dynamic> entry) => entry['name'] == 'fushi_fsrs',
        );
    final Map<String, dynamic> platforms =
        fsrs['platforms'] as Map<String, dynamic>;
    for (final String platform in <String>['windows', 'linux', 'macos']) {
      expect(
        platforms[platform],
        containsPair('bundled_by', 'app'),
        reason: platform,
      );
    }
    expect(platforms['android'], containsPair('artifact', 'libfushi_fsrs.so'));
    expect(
      platforms['android'],
      containsPair('bundled_by', 'fushi/android/app/build.gradle'),
    );
    for (final String path in bundlers) {
      final String text = read(path);
      expect(text, contains('fushi_fsrs'), reason: path);
      expect(text, isNot(contains('id_audit')), reason: path);
      expect(text, isNot(contains('ID_AUDIT')), reason: path);
    }
  });

  test('流水线不编带审计的那份 prebuilt', () {
    final List<File> files = <File>[
      for (final String dir in <String>[
        '../.github/workflows',
        '../.github/actions',
      ])
        ...Directory(dir)
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => RegExp(r'\.ya?ml$').hasMatch(f.path)),
    ];
    // 扫描规模哨兵：目录搬走时别静默变成「零个文件全都合格」。
    expect(files.length, greaterThan(20));
    // 测试 job 的备库 action 是唯一编审计那份库的地方（变量名由登记表派生，所以按后缀找）。
    const String testLibsAction = '.github/actions/host-test-libs/action.yml';
    final List<String> offenders = <String>[
      for (final File f in files)
        if (RegExp(
          r'ID_AUDIT_VARIANT|-IdAudit\b',
        ).hasMatch(f.readAsStringSync()))
          f.path.replaceAll(r'\', '/').replaceFirst('../', ''),
    ];
    expect(offenders, <String>[testLibsAction]);
  });

  test('发布产物的校验里查了「不带审计」', () {
    expect(
      read('$crate/verify_abi.sh'),
      contains('verify_id_audit.sh" "\$BIN" absent'),
    );
    expect(read('$crate/verify_id_audit.sh'), contains("'$marker'"));
    final String win = read('$crate/build_windows_dll.ps1');
    expect(win, contains("'$marker'"));
    expect(
      win,
      contains(
        r'Invoke-FsrsBuild -CargoArgs @() -Destination (Join-Path $outDir "fushi_fsrs.dll") -Audited $false',
      ),
    );
    // 判据本身：这个前缀只在 `id_audit` 构建里编进去。
    final String ids = read('$crate/src/store/ids.rs');
    final int at = ids.indexOf('"$marker{}"');
    expect(at, greaterThan(0));
    final int gate = ids.lastIndexOf('#[cfg(', at);
    expect(gate, isNonNegative);
    expect(ids.startsWith('#[cfg(feature = "id_audit")]', gate), isTrue);
    expect(marker.allMatches(ids).length, 1);
  });

  test('本机 prebuilt：普通库不带审计，id_audit 目录里那份带', () {
    final String platformDir = Platform.isWindows
        ? 'windows-x64'
        : Platform.isMacOS
        ? 'macos'
        : 'linux-x64';
    final String name = Platform.isWindows
        ? 'fushi_fsrs.dll'
        : Platform.isMacOS
        ? 'libfushi_fsrs.dylib'
        : 'libfushi_fsrs.so';
    bool audited(File f) {
      final Uint8List bytes = f.readAsBytesSync();
      final List<int> needle = marker.codeUnits;
      for (int i = 0; i + needle.length <= bytes.length; i++) {
        int k = 0;
        while (k < needle.length && bytes[i + k] == needle[k]) {
          k++;
        }
        if (k == needle.length) return true;
      }
      return false;
    }

    final File plain = File('$crate/prebuilt/$platformDir/$name');
    final File variant = File('$crate/prebuilt/$platformDir/id_audit/$name');
    // CI 的测试 job（.github/actions/host-test-libs）与本机同一布局：审计那份只在 id_audit 目录里。
    if (plain.existsSync()) {
      expect(audited(plain), isFalse, reason: plain.path);
    }
    if (variant.existsSync()) {
      expect(audited(variant), isTrue, reason: variant.path);
    }
  });
}

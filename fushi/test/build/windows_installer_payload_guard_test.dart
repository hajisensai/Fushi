// BUG-1883 源码守卫：Windows 安装包必须带上「缺了 app 就起不来」的核心运行时。
//
// 用户侧症状是 `Failed to load dynamic library 'fushidicts_ffi.dll'`（Win32 错误
// 126），app 卡在 main.dart 的 initError 屏。126 在这里的含义是「它不在正在运行的
// exe 旁边」——不是文件损坏，也不是依赖缺失。
//
// 为什么守的是**打包输入**而不是构建退出码：Inno 的 `[Files]` 是
// `Source: "{#SourceDir}\*"` 整目录递归，少什么就少什么，它自己永远不会报错。
// CMake 的 `install(TARGETS fushidicts_ffi ...)` 正常时当然会拷，但改名、改
// INSTALL_BUNDLE_LIB_DIR、或某次 install 中途中断，都会让一个少了词典引擎的目录
// 被整包发出去。本仓已经改过一次名（hoshidicts_ffi.dll → fushidicts_ffi.dll），
// 正是最容易漏的那类改动。
//
// 这条守卫钉两件事：
//   ① CI 在 ISCC 之前真的有这道门，且它是硬失败（throw）而不是 warning；
//   ② 门禁里的 DLL 名、Dart 加载器打开的名字都是登记表 `native/crates.json` 的
//      `platforms.windows.artifact`。库名只有登记表一个真相源：加载器与门禁各写了一遍字面量，
//      这里（以及 `tool/native_crates.py check`）把两处都对到登记表上，改名只改一处就红。
//      门禁的覆盖面也从登记表派生：Windows 上 `required: always`、由 app 的 CMake 从源码编进包的
//      库（`bundled_by` 不是 `app`；`app` 的那批 Rust 库由 native_crate_registry_guard_test
//      的出包核对管）一个都不能漏。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/native_registry.dart';

/// 登记表里 Windows 上 `required: always`、且不是从 prebuilt 打包（`bundled_by` 不是 `app`）的库：
/// 库名 → `platforms.windows.artifact`。经 `tool/native_crates.py` 读（登记表的唯一读取实现）。
Map<String, String> _windowsSourceBuiltArtifacts(String repo) {
  final Set<String> fromPrebuilt = nativeCrates(repo, <String>[
    'list',
    '--platform',
    'windows',
    '--bundled-by',
    'app',
  ]).toSet();
  final Map<String, String> artifactOf = <String, String>{
    for (final String row in nativeCrates(repo, <String>[
      'artifacts',
      'windows',
    ]))
      row.split('\t')[0]: row.split('\t')[1],
  };
  return <String, String>{
    for (final String name in nativeCrates(repo, <String>[
      'list',
      '--platform',
      'windows',
      '--required',
      'always',
    ]))
      if (!fromPrebuilt.contains(name)) name: artifactOf[name]!,
  };
}

void main() {
  final File workflowFile = File('../.github/workflows/release-desktop.yml');
  final File bindingsFile = File(
    '../packages/fushi_dictionary/lib/src/ffi/fushidicts_ffi_bindings.dart',
  );
  final String repo = p.normalize(p.absolute('..'));

  test('release-desktop.yml 在 ISCC 之前硬校验核心运行时', () {
    expect(
      workflowFile.existsSync(),
      isTrue,
      reason: '找不到 ${workflowFile.path}；守卫的扫描面失效了',
    );
    final String workflow = workflowFile.readAsStringSync();

    final int gate = workflow.indexOf(
      'Verify Windows installer payload has the core runtime',
    );
    final int iscc = workflow.indexOf('Compile installer (Inno Setup)');
    expect(gate, greaterThanOrEqualTo(0), reason: '打包前的核心运行时校验步骤不见了');
    expect(iscc, greaterThan(gate), reason: '校验必须在 ISCC 打包之前——之后再查，包已经出去了');

    final String gateBody = workflow.substring(gate, iscc);
    // 断言必须钉住**缺文件那一条**在 throw，不能只查 gateBody 里有没有 `throw `：
    // 同一步骤开头还有一句 `throw "Missing Windows release bundle directory"`，
    // 松判据会被它满足，于是把缺文件分支降级成 Write-Warning 也照样绿
    // （变异实测 M2 当场证过这条假绿）。
    expect(
      gateBody.contains(
        'throw ("Windows installer payload is missing core runtime file(s): "',
      ),
      isTrue,
      reason:
          '缺核心文件必须硬失败。warning 会被无人值守的发布流程直接跑过去，'
          '等于没有这道门',
    );
  });

  test('CI 门禁里的 DLL 名、Dart 加载器打开的名字都是登记表的 artifact', () {
    expect(
      bindingsFile.existsSync(),
      isTrue,
      reason: '找不到 ${bindingsFile.path}；守卫的扫描面失效了',
    );

    // 名字从登记表读，不在测试里硬编码——否则改名时测试会跟着一起「对」，几边一起漂。
    final Map<String, String> artifacts = _windowsSourceBuiltArtifacts(repo);
    final String? dllName = artifacts['fushidicts'];
    expect(
      dllName,
      isNotNull,
      reason:
          '登记表里读不到 fushidicts 的 platforms.windows.artifact'
          '（required: always、由 app 的 CMake 编进包），这条守卫读不到真相源了',
    );
    expect(
      dllName!.endsWith('.dll'),
      isTrue,
      reason: 'Windows 侧应当加载 .dll，登记表写的是 $dllName',
    );

    // 加载器：spec 的 Windows 文件名就是登记表的名字（只看 spec 的声明体，注释里的不算）。
    final String bindings = bindingsFile.readAsStringSync();
    final int specStart = bindings.indexOf(
      'const NativeLibrarySpec kFushiDictsSpec = NativeLibrarySpec(',
    );
    expect(specStart, greaterThanOrEqualTo(0), reason: '找不到 kFushiDictsSpec');
    final String spec = bindings.substring(
      specStart,
      bindings.indexOf(');', specStart),
    );
    expect(
      spec,
      contains("windows: '$dllName',"),
      reason:
          'fushidicts_ffi_bindings.dart 的 Windows 库名与登记表的 $dllName 不一致：'
          '安装包按登记表的名字带库，加载器却去开另一个名字，app 起不来',
    );

    final String workflow = workflowFile.readAsStringSync();
    final int gate = workflow.indexOf(
      'Verify Windows installer payload has the core runtime',
    );
    final int iscc = workflow.indexOf('Compile installer (Inno Setup)');
    expect(gate, greaterThanOrEqualTo(0));
    expect(iscc, greaterThan(gate));
    final String gateBody = workflow.substring(gate, iscc);

    expect(
      artifacts.length,
      greaterThanOrEqualTo(2),
      reason: '登记表里 Windows 上由 CMake 从源码编进包的必需库至少有词典引擎与 AACS：$artifacts',
    );
    for (final MapEntry<String, String> entry in artifacts.entries) {
      expect(
        gateBody.contains("'${entry.value}'"),
        isTrue,
        reason:
            '打包门禁没有校验 ${entry.key} 的 ${entry.value}。门禁与登记表各写了一遍这个名字，'
            '改了一处不改另一处就会静默发出一个起不来的包'
            '（hoshidicts_ffi.dll → fushidicts_ffi.dll 那次就是这个形状）',
      );
    }
  });
}

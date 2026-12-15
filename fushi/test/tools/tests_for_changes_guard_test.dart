// tests-for-changes: **
// 守卫：`tool/tests_for_changes.dart` 这条**推导规则**本身。
//
// ## 它替掉了什么
//
// `docs/agent/fast-workflow.md` 里原来挂着一份手写的「按触发条件加跑」清单，
// 一共点名 9 个测试。那份表的分类维度是「资产种类」（workflow / 扩展 / 二进制 /
// native），而真实触发面的维度是「哪棵源码树」。两者不对齐的后果是：
// `fushi/android/` 30+ 条守卫**一条触发规则都没有**、`packages/*/windows` 同样
// 零覆盖、`fushi/windows/` 60+ 条守卫只被点了 1 个名。改一行
// `fushi/windows/runner/flutter_window.cpp` 会牵动几十条守卫，清单一条都没提。
// 这是「合入的 PR 把红带进 develop」已发生 3 次的共同根因之一（TODO-2720）。
//
// ## 为什么守卫必须存在
//
// 换成推导规则之后，规则本身成了**代码**，于是它会以代码的方式烂：提取器少认一种
// 写法，输出就静默变少，而少输出的表现形式恰恰是「测试更快跑完了」——没有任何人
// 会去质疑它。所以这条守卫的每一项都是在回答同一个问题：**推导出来的东西还够多吗**。
//
// ## 三层判据，缺一不可
//
// 1. **行为对账**：被替掉的那 9 条手写规则，必须能被推导出来（超集，不是近似）。
// 2. **盲区断言**：原先零覆盖的五棵 native 树，现在每棵都推得出测试。
// 3. **规模哨兵 + 独立枚举**：逐树下界，且下界由一份**与提取器毫无共享代码**的
//    朴素文本扫描独立算出。共用同一个有缺陷的枚举函数会让守卫与被守方在同一处
//    同时失明（`tool/bug.dart` 的 buildRenumberPlan / findResidualRefs 共用
//    repoScanPaths 就是这么瞎的），所以这里的朴素侧只用 `String.contains`，
//    一行都不碰 normalizeRepoPath / extractRepoPathReferences。

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/tests_for_changes.dart';
import '../helpers/scan_scope_check.dart';
import '../helpers/scan_scope_scan.dart';

/// 改成「从声明派生」之前 `docs/agent/fast-workflow.md`「合并后必跑」手抄的 59 条
/// （`be8d97a2a2`）。派生清单必须是它的超集：哪条掉出去，就是判据把一条真在扫 Dart 源码树
/// 的守卫漏判了。守卫被删 / 改名时从这里同步删掉。
///
/// 已移出：`fushi/test/i18n/i18n_completeness_test.dart`。i18n 按域拆分（拍板
/// design-arch-i18n-split）后它只经 `tool/i18n_source.dart` 读 `fushi/i18n_src/`，不再扫
/// `fushi/lib/i18n/`，也就不算扫 Dart 源码树的守卫；改 `fushi/i18n_src/**` 时仍经 import
/// 闭包被选中。
const List<String> _handListedMergeBatch = <String>[
  'fushi/test/build/helper_isolate_lifetime_guard_test.dart',
  'fushi/test/build/native_library_loader_guard_test.dart',
  'fushi/test/build/ui_idle_wait_guard_test.dart',
  'fushi/test/database/package_schema_version_literal_guard_test.dart',
  'fushi/test/dictionary/parked_realm_host_registration_guard_test.dart',
  'fushi/test/focus/focus_architecture_static_test.dart',
  'fushi/test/ios/info_plist_media_permission_guard_test.dart',
  'fushi/test/lookup/auto_read_surface_coverage_guard_test.dart',
  'fushi/test/lookup/popup_static_revision_dedup_guard_test.dart',
  'fushi/test/media/drag_drop/drag_drop_platform_guard_test.dart',
  'fushi/test/media/media_cover_write_guard_test.dart',
  'fushi/test/media/sources/book_history_split_guard_test.dart',
  'fushi/test/media/video/real_path_directory_picker_test.dart',
  'fushi/test/models/preference_keys_guard_test.dart',
  'fushi/test/ops/process_local_id_guard_test.dart',
  'fushi/test/pages/legacy_video_scrape_surface_guard_test.dart',
  'fushi/test/pages/library_view_labels_unique_test.dart',
  'fushi/test/pages/lookup_overlay_dialog_gate_guard_test.dart',
  'fushi/test/pages/open_in_anki_wiring_static_test.dart',
  'fushi/test/pages/reader_fushi_page_source_corpus_test.dart',
  'fushi/test/pages/reader_history_source_corpus_test.dart',
  'fushi/test/pages/video_fushi_page_source_corpus_test.dart',
  'fushi/test/settings/m3e_design_system_static_test.dart',
  'fushi/test/shortcuts/shortcut_channel_wiring_guard_test.dart',
  'fushi/test/shortcuts/video_pointer_channel_reachability_test.dart',
  'fushi/test/stats/study_char_caliber_guard_test.dart',
  'fushi/test/storage/scratch_root_guard_test.dart',
  'fushi/test/storage/storage_area_derivation_guard_test.dart',
  'fushi/test/storage/storage_owner_model_guard_test.dart',
  'fushi/test/storage/storage_usage_snapshot_guard_test.dart',
  'fushi/test/sync/desktop_lookup_foreground_guard_static_test.dart',
  'fushi/test/sync/mime_types_test.dart',
  'fushi/test/sync/no_hardcoded_google_secret_test.dart',
  'fushi/test/sync/sync_settings_schema_source_corpus_test.dart',
  'fushi/test/tools/book_format_discipline_guard_test.dart',
  'fushi/test/tools/dart_source_no_raw_nul_guard_test.dart',
  'fushi/test/tools/duplicate_policy_naming_guard_test.dart',
  'fushi/test/tools/epub_chapter_parse_entry_guard_test.dart',
  'fushi/test/tools/file_picker_discipline_guard_test.dart',
  'fushi/test/tools/fushi_rename_guard_test.dart',
  'fushi/test/tools/image_picker_usage_guard_test.dart',
  'fushi/test/tools/integration_test_no_tester_tap_guard_test.dart',
  'fushi/test/tools/itest_focus_navigation_prerequisite_guard_test.dart',
  'fushi/test/tools/media_kind_persistence_guard_test.dart',
  'fushi/test/tools/outbound_http_discipline_guard_test.dart',
  'fushi/test/tools/outbound_user_agent_guard_test.dart',
  'fushi/test/tools/safe_file_name_guard_test.dart',
  'fushi/test/tools/source_guard_adoption_test.dart',
  'fushi/test/tools/statistics_write_convergence_guard_test.dart',
  'fushi/test/tools/tests_for_changes_guard_test.dart',
  'fushi/test/torrent/download_http_client_proxy_test.dart',
  'fushi/test/utils/net/network_image_proxy_guard_test.dart',
  'fushi/test/utils/share_entry_point_guard_test.dart',
  'fushi/test/webview/webview_render_process_gone_guard_test.dart',
  'fushi/test/widgets/horizontal_drag_scroll_guard_test.dart',
  'fushi/test/widgets/reorderable_scale_safety_guard_test.dart',
];

void main() {
  final RepoFs fs = RepoFs(locateRepoRoot(Directory.current));
  late final Map<RepoPath, TestTriggerFace> index;

  setUpAll(() {
    index = buildReferenceIndex(fs);
  });

  test(
    'relative edge reuse preserves cycles, missing files and traversal order',
    () {
      final Map<String, String> files = <String, String>{
        'tests/a.dart': "import 'helpers/one.dart';",
        'tests/b.dart': "import 'helpers/two.dart';",
        'tests/helpers/one.dart': "export 'two.dart';\npart 'missing.dart';",
        'tests/helpers/two.dart':
            "import 'one.dart';\nimport '../../other.dart';",
        'other.dart': '',
      };
      final Map<String, List<String>> cache = <String, List<String>>{};
      String? read(String file) => files[file];
      for (final String path in files.keys) {
        expect(
          relativeImportClosure(path, read, imports: cache),
          orderedEquals(relativeImportClosure(path, read)),
        );
      }
      expect(cache.keys, unorderedEquals(files.keys));
      expect(
        relativeImportClosure('tests/a.dart', read, imports: cache),
        <String>[
          'tests/a.dart',
          'tests/helpers/one.dart',
          'tests/helpers/two.dart',
          'other.dart',
        ],
      );
    },
  );

  /// 推导：改了 [changed] 该跑哪些测试（仓库根相对的测试路径）。
  Set<RepoPath> derive(String changed) => selectTestsForChanges(
    changedFiles: <RepoPath>[normalizeChangedPath(changed, fs)],
    index: index,
    fs: fs,
  ).keys.toSet();

  /// 朴素侧：**独立枚举** fushi/test 下的测试文件，与 listAppTestFiles 无共享代码。
  ///
  /// 故意写成最笨的形态（手写递归 + `String.contains`），这样它不可能和结构化
  /// 提取器在同一个地方出错。它算出来的是下界，结构化侧只能比它多不能比它少。
  List<File> naiveTestFiles() {
    final List<File> out = <File>[];
    void walk(Directory dir) {
      for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
        if (e is Directory) {
          walk(e);
        } else if (e is File && e.path.endsWith('_test.dart')) {
          out.add(e);
        }
      }
    }

    walk(Directory('test'));
    return out;
  }

  /// 朴素侧：源码里逐字出现 `<tree>` 且后面不接标识符字符的测试文件数。
  int naiveTreeMentions(String tree) {
    final RegExp needle = RegExp('${RegExp.escape(tree)}(?![A-Za-z0-9_])');
    int n = 0;
    for (final File f in naiveTestFiles()) {
      if (needle.hasMatch(f.readAsStringSync())) n++;
    }
    return n;
  }

  /// 结构化侧：索引里引用到 [tree] 下任意路径的测试文件数。
  int indexedTreeMentions(String tree) => index.entries
      .where(
        (MapEntry<RepoPath, TestTriggerFace> e) => e.value.referencedPaths.any(
          (RepoPath ref) => ref == tree || ref.startsWith('$tree/'),
        ),
      )
      .length;

  group('tests_for_changes 推导规则', () {
    test('索引规模哨兵：扫描面不得塌掉', () {
      expect(
        index.length,
        greaterThanOrEqualTo(1700),
        reason:
            'fushi/test 下应有 2100+ 个 *_test.dart（实测 2180）；'
            '数量塌掉说明 listAppTestFiles 的枚举坏了，'
            '而坏掉的表现是「推导结果变少」——不会有人自己发现',
      );
      final int withFace = index.values
          .where((TestTriggerFace f) => !f.isEmpty)
          .length;
      expect(
        withFace,
        greaterThanOrEqualTo(780),
        reason:
            '实测 970 个测试文件有可提取的触发面；'
            '掉到 780 以下说明路径提取器少认了一大类写法',
      );
    });

    test('三遍提取各自都必须活着（合成语料逐遍点名）', () {
      // 为什么不能指望全量下界替这条把关：本仓注释极其详尽，一个用 `p.join`
      // 写路径的守卫，注释里往往**同时**写着含斜杠的那条路径。变异实测里把
      // join 那一遍整个关掉，全量下界与「结构化 ≥ 朴素」两条**全绿**——因为
      // 注释里的斜杠写法把它兜住了。逐遍的存活断言只能用合成语料点名。
      expect(
        extractRepoPathReferences(
          'final File f = '
          "File('../native/galgame_hook/include/voice_hook_ipc.h');",
          fs,
        ),
        contains('native/galgame_hook/include/voice_hook_ipc.h'),
        reason: '含斜杠字面量那一遍死了',
      );
      expect(
        extractRepoPathReferences(
          'final Directory d = '
          "Directory(p.join(root.path, 'fushi', 'windows', 'runner'));",
          fs,
        ),
        contains('fushi/windows/runner'),
        reason:
            'p.join 段链那一遍死了——这段语料里一个斜杠都没有，'
            '只有这一遍认得，而本仓大量 native 守卫正是这么写路径的',
      );
      expect(
        extractRepoPathReferences(
          '// 见 packages/flutter_inappwebview_windows/.../in_app_webview.cpp',
          fs,
        ),
        contains('packages/flutter_inappwebview_windows'),
        reason: '最近祖先回退死了：注释里的 `.../` 省略写法退不到那棵树',
      );
      // 语料不能用真实构建产物名（如 dist/）：做 galgame 开发的 worktree 都会先构建
      // helper，那时 dist/ 就在磁盘上，提取会如实返回它，这条断言随机器状态变红。
      expect(
        extractRepoPathReferences(
          "expect(cmake.contains(r'native/galgame_hook/never_built_output'), "
          'isTrue);',
          fs,
        ),
        contains('native/galgame_hook'),
        reason: '最近祖先回退死了：指向构建产物（磁盘上不存在）的路径整条被丢掉',
      );
    });

    test('被替掉的 9 条手写规则，必须全部能被推导出来', () {
      // 这张表是**被替掉的那份文档清单的原文**，一条不改地抄在这里。
      // 推导规则可以比它多，绝不许比它少——少一条就是回到「名字表腐烂」的老路。
      const Map<String, List<String>>
      replacedHandWrittenRules = <String, List<String>>{
        '.github/workflows/build-multiplatform.yml': <String>[
          'fushi/test/build/workflow_sed_inplace_portability_guard_test.dart',
          'fushi/test/tools/powershell_51_compat_guard_test.dart',
          'fushi/test/mining/magpie_bundled_install_test.dart',
        ],
        'tool/setup_worktree.ps1': <String>[
          'fushi/test/tools/powershell_51_compat_guard_test.dart',
        ],
        'tools/browser-extension/manifest.json': <String>[
          'fushi/test/build/browser_extension_mirror_full_guard_test.dart',
          'fushi/test/lookup/browser_extension_installer_test.dart',
        ],
        'docs/bugs/BUG-9999-x.md': <String>[
          'fushi/test/tools/bugs_per_file_guard_test.dart',
        ],
        'tool/ffmpeg-unified/capabilities.json': <String>[
          'fushi/test/settings/mining_audio_follow_playback_speed_guard_test.dart',
        ],
        'third_party/ffmpeg_kit_next_flutter/ios/x.podspec': <String>[
          'fushi/test/tools/ffmpeg_kit_podspec_license_guard_test.dart',
        ],
        'fushi/windows/runner/flutter_window.cpp': <String>[
          'fushi/test/mining/gal_ipc_contract_single_source_test.dart',
        ],
      };

      final List<String> missing = <String>[];
      replacedHandWrittenRules.forEach((String changed, List<String> expected) {
        final Set<RepoPath> got = derive(changed);
        for (final String want in expected) {
          if (!got.contains(want)) missing.add('$changed → $want');
        }
      });
      expect(
        missing,
        isEmpty,
        reason:
            '推导规则漏掉了原手写清单里的条目：\n${missing.join('\n')}\n'
            '推导规则必须是那份清单的超集，否则这次替换是净损失',
      );
    });

    test('原先零触发规则的 native 树，现在每棵都推得出测试', () {
      // 表里每一项在替换前的手写清单里都是**零覆盖**（`fushi/windows` 只有 1 条）。
      // 下界取实测值的约 80%，只在量级塌掉时才响。
      const Map<String, int> blindSpots = <String, int>{
        'fushi/android/app/src/main/AndroidManifest.xml': 10,
        'fushi/android/app/build.gradle': 6,
        'packages/gamepads_windows/windows/gamepad.cpp': 3,
        'packages/flutter_inappwebview_windows/windows/CMakeLists.txt': 4,
        'fushi/ios/Runner/Info.plist': 5,
        'fushi/macos/Runner/MainFlutterWindow.swift': 6,
        'fushi/linux/CMakeLists.txt': 2,
        'native/fushidicts/CMakeLists.txt': 9,
        'native/galgame_hook/include/voice_hook_ipc.h': 8,
        'third_party/desktop_drop/windows/desktop_drop_plugin.cpp': 4,
        'fushi/windows/runner/flutter_window.cpp': 55,
      };
      final List<String> tooThin = <String>[];
      blindSpots.forEach((String changed, int floor) {
        final int got = derive(changed).length;
        if (got < floor) tooThin.add('$changed → $got 个（下界 $floor）');
      });
      expect(
        tooThin,
        isEmpty,
        reason:
            '这些树曾经完全没有触发规则，PR 改到它们时一条守卫都不会被跑到。'
            '推导结果掉到下界以下说明提取器又瞎了：\n${tooThin.join('\n')}',
      );
    });

    test('逐树规模哨兵：结构化提取不得少于独立朴素扫描', () {
      // 朴素侧只认 `fushi/android` 这种含斜杠的逐字写法；结构化侧还认
      // `p.join(root, 'fushi', 'android')`。所以结构化 ≥ 朴素是**恒等式级**的期望，
      // 一旦反过来，就是结构化侧的某一遍扫描坏了。
      const List<String> trees = <String>[
        'fushi/windows',
        'fushi/android',
        'fushi/ios',
        'fushi/macos',
        'fushi/linux',
        'tools/browser-extension',
        '.github/workflows',
        'native/fushidicts',
        'native/galgame_hook',
        'packages/flutter_inappwebview_windows',
      ];
      final List<String> regressions = <String>[];
      for (final String tree in trees) {
        final int naive = naiveTreeMentions(tree);
        final int indexed = indexedTreeMentions(tree);
        if (indexed < naive) {
          regressions.add('$tree：结构化 $indexed < 朴素 $naive');
        }
      }
      expect(
        regressions,
        isEmpty,
        reason:
            '结构化提取比「逐字 contains」还少，说明含斜杠字面量那一遍漏了：\n'
            '${regressions.join('\n')}',
      );
    });

    test('逐树规模哨兵：绝对下界（实测值的约 80%）', () {
      const Map<String, int> floors = <String, int>{
        'fushi/windows': 58,
        'fushi/android': 29,
        'tools/browser-extension': 38,
        '.github/workflows': 15,
        'packages/flutter_inappwebview_windows': 15,
        'native/fushidicts': 9,
        'native/galgame_hook': 7,
        'fushi/ios': 5,
        'fushi/macos': 6,
        'fushi/linux': 2,
      };
      final List<String> thin = <String>[];
      floors.forEach((String tree, int floor) {
        final int got = indexedTreeMentions(tree);
        if (got < floor) thin.add('$tree：$got < $floor');
      });
      expect(thin, isEmpty, reason: '逐树引用数塌到下界以下：\n${thin.join('\n')}');
    });

    test('声明的 tests-for-changes glob 必须匹配到真实文件', () {
      // 声明是唯一「人写」的部分，所以它是唯一会哑掉的部分。
      // 这条把它的腐烂变成响的：glob 匹配不到任何文件就当场红。
      final String rootPath = fs.root.path.replaceAll('\\', '/');
      const Set<String> skip = <String>{
        '.git',
        '.dart_tool',
        '.worktrees',
        '.codex-test',
        'build',
        'node_modules',
        'Pods',
      };
      final List<String> repoFiles = <String>[];
      void walk(Directory dir) {
        late final List<FileSystemEntity> entries;
        try {
          entries = dir.listSync(followLinks: false);
        } on FileSystemException {
          return;
        }
        for (final FileSystemEntity e in entries) {
          final String name = e.path.replaceAll('\\', '/').split('/').last;
          if (skip.contains(name)) continue;
          if (e is Directory) {
            walk(e);
          } else if (e is File) {
            repoFiles.add(
              e.path.replaceAll('\\', '/').replaceFirst('$rootPath/', ''),
            );
          }
        }
      }

      walk(fs.root);
      expect(
        repoFiles.length,
        greaterThanOrEqualTo(5000),
        reason: '仓库文件枚举塌了（实测上万），下面的 glob 校验会假绿',
      );

      // 死不死与扫描面守卫同一份判据（scan_scope_check.dart 的 deadDeclarations）：盖住
      // 本文件自己列目录的探针的 glob 是活的（如全仓 `*.psm1` 的编码守卫），眼下一个文件
      // 都匹配不到不算死。
      final String root = fs.root.path.replaceAll(r'\', '/');
      final RepoSourceReader read = diskReader(root);
      final RepoDirProbe probe = diskDirProbe(root);
      bool isDir(String p) =>
          probe(p) && !p.split('/').any(kNonSourceDirs.contains);
      final List<String> Function(String root) filesUnder = gitFilesUnder(root);
      final List<String> declared = <String>[];
      final List<String> dead = <String>[];
      index.forEach((RepoPath test, TestTriggerFace face) {
        if (face.declaredGlobs.isEmpty) return;
        declared.addAll(<String>[
          for (final String glob in face.declaredGlobs) '$test: $glob',
        ]);
        dead.addAll(<String>[
          for (final String glob in deadDeclarations(
            test,
            globs: face.declaredGlobs,
            scans: () => tracedScans(test, read: read, isDir: isDir),
            repoFiles: repoFiles,
            filesUnder: filesUnder,
          ))
            '$test: $glob',
        ]);
      });
      expect(
        declared,
        isNotEmpty,
        reason:
            '一条 `// tests-for-changes:` 声明都没有——'
            '要么机制被删了，要么正则不认了；无论哪种，'
            'powershell_51_compat_guard 这类运行时算扫描面的守卫就又没触发规则了',
      );
      expect(
        dead,
        isEmpty,
        reason:
            '这些声明的 glob 在仓库里匹配不到任何文件、也不是本文件按模式列目录要盖住的，'
            '已经是死规则：\n'
            '${dead.join('\n')}',
      );
    });

    test('声明的 tests-for-changes-ignore 必须对得上本文件真被提取到的引用', () {
      // 忽略声明同样是人写的：提取器改了口径、或 fixture 路径改名之后，一条对不上
      // 任何引用的忽略就是哑的，而它哑掉的方向是「以后谁往这个路径加真依赖也被
      // 静默吞掉」。忽略声明也作用在本文件列目录的根上（scan_scope_check），
      // 那边追得到的根同样算活的。
      final String root = fs.root.path.replaceAll(r'\', '/');
      final RepoSourceReader read = diskReader(root);
      final RepoDirProbe probe = diskDirProbe(root);
      bool isDir(String p) =>
          probe(p) && !p.split('/').any(kNonSourceDirs.contains);
      final List<String> declared = <String>[];
      final List<String> dead = <String>[];
      index.forEach((RepoPath test, TestTriggerFace face) {
        Set<String>? scanRoots;
        for (final RepoPath p in face.ignoredPaths) {
          declared.add('$test: $p');
          if (face.referencedPaths.contains(p)) continue;
          scanRoots ??= <String>{
            for (final DirectoryScan s in tracedScans(
              test,
              read: read,
              isDir: isDir,
            ))
              ?s.root,
          };
          if (!scanRoots.contains(p)) dead.add('$test: $p');
        }
      });
      expect(
        declared,
        isNotEmpty,
        reason:
            '一条 `// tests-for-changes-ignore:` 声明都没有——机制被删了或'
            '正则不认了，bug_tool_* 又会被每个 BUG 流程 PR 的 docs/BUGS.md 拉进来',
      );
      expect(
        dead,
        isEmpty,
        reason:
            '这些忽略声明在本文件里提取不到对应引用、也不是本文件列目录的根，'
            '已经是死声明：\n'
            '${dead.join('\n')}',
      );
    });

    test('fixture 忽略只剔除声明者：改 docs/BUGS.md 仍触发索引守卫', () {
      const String pool = 'fushi/test/tools/bug_tool_number_pool_test.dart';
      const String scope = 'fushi/test/tools/bug_tool_renumber_scope_test.dart';
      final Set<RepoPath> byIndex = derive('docs/BUGS.md');
      expect(
        byIndex,
        contains('fushi/test/tools/bugs_per_file_guard_test.dart'),
        reason: '真正校验索引的守卫必须照旧被 docs/BUGS.md 触发',
      );
      expect(byIndex, isNot(contains(pool)));
      expect(byIndex, isNot(contains(scope)));
      // 它们真正守的对象照旧触发。
      expect(derive('tool/bug.dart'), containsAll(<String>[pool, scope]));
    });

    test(
      'fixture declarations never mask a recursive scan or an unrelated helper',
      () {
        const List<String> declarations = <String>[
          'example.dart',
          'fixtures/*',
          'fixtures/**',
          'fixtures/*.md',
          'other/*',
        ];
        for (final bool isTool in <bool>[false, true]) {
          expect(
            inheritedTriggerGlobs(
              dependency: isTool ? 'example.dart' : 'helper.dart',
              declarations: declarations,
              fixtures: const <String>{'fixtures'},
            ),
            orderedEquals(<String>[
              'example.dart',
              if (!isTool) 'fixtures/*',
              'fixtures/**',
              'fixtures/*.md',
              'other/*',
            ]),
          );
        }
      },
    );

    test('BUG 工具的临时仓库不会把普通应用改动当成 CLI 输入', () {
      const List<String> fixtures = <String>[
        'fushi/test/tools/bug_index_merge_test.dart',
        'fushi/test/tools/bug_status_parity_test.dart',
        'fushi/test/tools/bug_tool_number_pool_test.dart',
        'fushi/test/tools/bug_tool_renumber_scope_test.dart',
      ];
      // Indirect consumers of bug.statusIcons must still run on tool changes.
      expect(
        derive('tool/bug.dart'),
        containsAll(<String>[
          ...fixtures,
          'fushi/test/tools/local_gate_baseline_test.dart',
          'fushi/test/tools/local_gate_reads_test.dart',
        ]),
      );
      final Set<RepoPath> app = derive(
        'fushi/lib/src/models/theme_notifier.dart',
      );
      expect(app.intersection(fixtures.toSet()), isEmpty);
      final Set<RepoPath> bugDoc = derive('docs/bugs/BUG-99999-fixture.md');
      expect(bugDoc.intersection(fixtures.toSet()), <String>{
        'fushi/test/tools/bug_status_parity_test.dart',
      });
      expect(
        derive('docs/bugs/BUG-99999-fixture.md'),
        contains('fushi/test/tools/bugs_per_file_guard_test.dart'),
      );
    });

    test('声明的扫描面对 Dart 树的改动也触发，helper 里的声明带给用它的测试', () {
      // 2026-12-02 重放：#4808 只新增了一个测试文件，扫 test/ 全树的
      // regex_declaration_body_guard_test 当时没被选中（它靠的那张手写整批表漏了它）。
      expect(
        derive('fushi/test/build/a_new_guard_test.dart'),
        contains('fushi/test/build/regex_declaration_body_guard_test.dart'),
        reason: '扫 test/ 全树的守卫声明了 fushi/test/**，新增任何测试文件都必须选中它',
      );
      // 语料 helper 列 part 目录、声明写在 helper 里：part 目录新增文件时，用这份语料的
      // 测试（不自己写声明）照样被选中。
      final Set<RepoPath> byPart = derive(
        'fushi/lib/src/pages/implementations/video_fushi/a_new_part.dart',
      );
      expect(
        byPart,
        contains('fushi/test/pages/video_fushi_page_source_corpus_test.dart'),
      );
      expect(
        byPart.length,
        greaterThan(50),
        reason: '视频页语料 helper 有上百个调用方，声明经 import 闭包传过去后都该选中',
      );
    });

    test('glob 的 `**/` 是零层或多层目录', () {
      final RegExp lock = globToRegExp('**/pubspec.lock');
      expect(lock.hasMatch('pubspec.lock'), isTrue);
      expect(lock.hasMatch('packages/x/pubspec.lock'), isTrue);
      expect(lock.hasMatch('xpubspec.lock'), isFalse);
      final RegExp tool = globToRegExp('fushi/tool/**/*.dart');
      expect(tool.hasMatch('fushi/tool/a.dart'), isTrue);
      expect(tool.hasMatch('fushi/tool/sched/a.dart'), isTrue);
      expect(
        globToRegExp('fushi/lib/**').hasMatch('fushi/lib/a/b.dart'),
        isTrue,
      );
      // `:(icase)` 前缀（同 git pathspec magic）不区分大小写，不带的区分。
      expect(globToRegExp(':(icase)**/*.ps1').hasMatch('tool/A.PS1'), isTrue);
      expect(globToRegExp('**/*.ps1').hasMatch('tool/A.PS1'), isFalse);
    });

    test('--scope-guards 按有效声明派生（含 helper 写死的根），只用 LF 断行', () {
      final List<RepoPath> listed = scopeGuardTests(index);
      expect(
        listed,
        contains('fushi/test/build/regex_declaration_body_guard_test.dart'),
      );
      // 自己不写声明、靠语料 helper 写死 Dart 树根的测试也在清单里。
      expect(
        listed,
        contains('fushi/test/anki/describe_mine_outcome_test.dart'),
      );
      // 原手抄清单的 59 条一条不少。
      expect(
        <String>[
          for (final String t in _handListedMergeBatch)
            if (!listed.contains(t)) t,
        ],
        isEmpty,
        reason: '派生清单漏掉了原手抄清单里的守卫',
      );
      // 宽到盖住 Dart 树的声明（`**` / `fushi/**` / `packages/**`）也算扫描 Dart 树。
      for (final String g in <String>[
        '**',
        'fushi/**',
        'packages/**',
        '**/*.dart',
        'fushi/lib/src/sync/**',
        'packages/*/lib/**',
      ]) {
        expect(isDartSourceTreeGlob(g), isTrue, reason: g);
      }
      for (final String g in <String>[
        '**/*.ps1',
        'native/**',
        'fushi/assets/**',
        'packages/*/pubspec.yaml',
        'docs/**',
      ]) {
        expect(isDartSourceTreeGlob(g), isFalse, reason: g);
      }
      expect(
        scopeGuardTests(index, all: true).length,
        greaterThanOrEqualTo(listed.length),
      );
      // Git Bash 的 `$(…)` 不去 CR：清单里带 CR，每个路径都会拖着它交给 dist_test。
      final String out = renderPathList(<String>[
        'test/a_test.dart',
        'test/b_test.dart',
      ]);
      expect(out, 'test/a_test.dart\ntest/b_test.dart\n');
      expect(out.codeUnits, isNot(contains(13)));
    });

    test('路径字面量触发不输出 Dart 源码树的改动（声明的扫描面另算）', () {
      expect(
        isDefaultBatchCoveredChange('fushi/lib/src/models/app_model.dart'),
        isTrue,
      );
      expect(
        isDefaultBatchCoveredChange('fushi/test/tools/x_test.dart'),
        isTrue,
      );
      expect(
        isDefaultBatchCoveredChange('packages/fushi_core/lib/src/db.dart'),
        isTrue,
      );
      expect(
        isDefaultBatchCoveredChange('fushi/windows/runner/x.cpp'),
        isFalse,
        reason: 'native 树绝不能被当成「已被整批覆盖」而吞掉',
      );
      expect(
        isDefaultBatchCoveredChange('packages/gamepads_windows/windows/x.cpp'),
        isFalse,
      );
    });

    test('两处硬编码目录名必须仍对得上仓库布局', () {
      // 工具里只有这两组硬编码名字。硬编码本身不是问题，**哑掉**才是：
      // 仓库改了布局而常量没跟上，路径解析会静默退化——容器目录不再被拒，
      // 一次对 `fushi` 的引用就把整棵树拉进触发面，推导结果从「精准」变成「全跑」。
      for (final RepoPath container in kContainerDirs) {
        final Directory dir = Directory('${fs.root.path}/$container');
        expect(dir.existsSync(), isTrue, reason: '容器目录 $container 不在了');
        final int subDirs = dir
            .listSync(followLinks: false)
            .whereType<Directory>()
            .length;
        expect(
          subDirs,
          greaterThanOrEqualTo(5),
          reason:
              '$container 只剩 $subDirs 个子目录，'
              '它可能已经不再是「装着互不相干多个域」的容器目录',
        );
      }
    });

    test('索引里不得混进构建产物路径（否则索引因机器而异）', () {
      // 本机有 `fushi/build/windows/x64/...`、CI 的干净 checkout 没有。
      // 一旦这类路径进了索引，本机推导出的测试集就和 CI 的不一样——
      // 这是「本机全绿 CI 红」最难查的一种。
      //
      // 注意这条在**没有构建产物的干净环境**上是平凡通过的（那里本来就没东西可混
      // 进来）；它要抓的正是「在有产物的开发机上」跑出来的那份被污染的索引。
      final List<String> polluted = <String>[];
      index.forEach((RepoPath test, TestTriggerFace face) {
        for (final RepoPath ref in face.referencedPaths) {
          if (ref.split('/').any(kNonSourceDirs.contains)) {
            polluted.add('$test → $ref');
          }
        }
      });
      expect(
        polluted,
        isEmpty,
        reason: '这些引用落在构建产物 / 机器本地目录里：\n${polluted.join('\n')}',
      );
    });

    test('存在性判定必须逐段精确大小写（Windows NTFS 大小写不敏感）', () {
      // 直接用 existsSync 时，注释里的「Android/iOS/macOS/Windows/Linux」会让
      // `fushi/Linux` 在 Windows 上判为存在、在 Linux CI 上判为不存在——
      // 同一份索引两个平台两个样，本机全绿 CI 红。
      expect(
        fs.exists('fushi/linux'),
        isTrue,
        reason: '真实目录必须判存在，否则这条测试在守一个空契约',
      );
      expect(fs.exists('fushi/Linux'), isFalse, reason: '大小写不匹配必须判不存在');
      expect(fs.exists('fushi/windows'), isTrue);
      expect(fs.exists('fushi/Windows'), isFalse);
    });

    test('fast-workflow.md 的「按触发条件加跑」必须指向本工具而不是名字表', () {
      final File doc = File('${fs.root.path}/docs/agent/fast-workflow.md');
      expect(doc.existsSync(), isTrue, reason: '文档没了，规则就没有入口');
      final String text = doc.readAsStringSync();
      expect(
        text.contains('tool/tests_for_changes.dart'),
        isTrue,
        reason: 'fast-workflow.md 必须给出推导命令，否则规则再对也没人执行',
      );
      final int anchor = text.indexOf('按触发条件加跑');
      expect(
        anchor,
        greaterThanOrEqualTo(0),
        reason: '「按触发条件加跑」这一节的锚点不见了，本断言在守空气',
      );
      expect(
        text.substring(anchor).contains('tests_for_changes.dart'),
        isTrue,
        reason:
            '「按触发条件加跑」一节里必须是推导命令，'
            '不许退回手写测试名清单——名字表必然腐烂，这次就是',
      );
    });
  });
}

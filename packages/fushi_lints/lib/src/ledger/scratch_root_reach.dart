/// 碰得到专属临时根的代码在哪：app（`fushi/lib/`）与依赖闭包里有 fushi_core 的工作区包
/// （`packages/<名字>`，含 fushi_core 自己）。专属临时根、进程会话、占用遍历的规则
/// （`fushi_process_entry_claims_scratch_session`、`fushi_tree_bytes_via_storage_walk`）
/// 与起 isolate 必带根的规则（`fushi_isolate_with_roots`，管整个包目录）的作用域都从这里
/// 派生，不各写一份名单；`on Exception` 错误边界的运行期失败
/// （`fushi_boundary_failures_are_exceptions`）也借用这份名单（挂了插件的 app 与工作区包）。
///
/// [packages] 必须恰好等于「pubspec 依赖闭包里有 fushi_core」的包集合，而且每个包的
/// `analysis_options.yaml` 都挂了本插件——由
/// `fushi/test/storage/scratch_root_guard_test.dart` 从各包 pubspec 与
/// analysis_options 派生对齐（新包依赖上 fushi_core 却没进来、进来了却没挂插件都红）。
/// 该测试按 BEGIN / END 两行之间的字面量读这份名单，改写法时同步改它。
abstract final class ScratchRootReach {
  static const Set<String> packages = <String>{
    // PACKAGES-BEGIN
    'fushi_anki',
    'fushi_audio',
    'fushi_core',
    'fushi_dictionary',
    'fushi_engine',
    'fushi_music',
    'fushi_rwkv',
    'fushi_server',
    // PACKAGES-END
  };

  /// app 的作用域前缀。
  static const String appScope = 'fushi/lib/';

  /// app 与 [packages] 每个包的 `lib/`、`bin/`（`bin/` 不在盘上也列：以后加的命令行
  /// 入口自动落在作用域里）。
  static final List<String> scope = <String>[
    appScope,
    for (final String package in packages) ...<String>[
      'packages/$package/lib/',
      'packages/$package/bin/',
    ],
  ];
}

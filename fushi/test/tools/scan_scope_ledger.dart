// 扫描面守卫（`scan_scope_declaration_guard_test.dart`）的豁免账本。数据文件，不是测试。
//
// - [kUnscopedListings]：列目录处追不到根的文件 → 处数与理由。处数与判据算出的逐文件精确相等：
//   新增一处追不到的列目录（或改写让它追得到了）都会红，逼着当场决定「改成追得到的写法并声明」
//   还是「写明为什么不用声明」。
// - [kBroadScopeGlobs]：声明了宽泛扫描面（整个仓库 / 整个 fushi/ / 整个 packages/）的文件 →
//   这些 glob 与理由。宽泛声明让这个测试随那棵树里的任何改动都跑，写在这里供复核。
library;

import '../helpers/scan_scope_check.dart';

/// 测试在临时目录里建的 fixture、或被测对象返回的运行时目录（经对象属性 / 运行时值传过来）。
const String _fixture = '列的是测试自己建的 fixture 目录或被测对象返回的运行时目录，不是仓库树';

/// 工具的运行时目录：缓存、调度器状态、pub 缓存、子进程的工作目录。
const String _toolRuntime =
    '工具的运行时目录（缓存 / 状态 / 子进程工作目录，路径运行时给），不是仓库树；'
    '工具读的仓库文件由调用它的测试各自声明';

const Map<String, UnscopedListing>
kUnscopedListings = <String, UnscopedListing>{
  'fushi/integration_test/support/fake_ankiconnect.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/asr/gpu_runtime_pack_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/build/apple_pods_offline_guard_test.dart': (
    sites: 1,
    reason:
        'podspec 的 public_header_files 指到的头文件目录（运行时读 podspec 得出），在本文件声明的 third_party 子树之内',
  ),
  'fushi/test/build/ast_receiver_guard_test.dart': (
    sites: 1,
    reason:
        '被扫文件的 part 所在目录（运行时取），落在本文件声明的 fushi/test/**、packages/*/test/** 之内',
  ),
  'fushi/test/build/bundled_tracking_plugin_asset_guard_test.dart': (
    sites: 1,
    reason: '内置追踪插件目录（运行时从清单取），由本文件声明的 fushi/assets/tracking_plugins/** 覆盖',
  ),
  'fushi/test/build/entry_point_host_bindings_guard_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/build/ffi_guard_first_guard_test.dart': (
    sites: 1,
    reason:
        '接了 ffi_exports! 的绑定包 lib（运行时按 spec 筛出），由本文件声明的 packages/*/lib/** 覆盖',
  ),
  'fushi/test/build/native_crate_registry_guard_test.dart': (
    sites: 1,
    reason:
        '登记表里 Rust crate 的 src（运行时从登记表取 crate 名），由本文件声明的 native/*/src/** 覆盖',
  ),
  'fushi/test/build/native_library_spec_registry_guard_test.dart': (
    sites: 1,
    reason:
        'NativeLibrarySpec 对应 crate 的 src（运行时按 spec.name 拼），由本文件声明的 native/*/src/** 覆盖',
  ),
  'fushi/test/build/standalone_packages_guard_test.dart': (
    sites: 2,
    reason:
        'git ls-files 的 pathspec 一处带从 CI 配置读出的排除项、一处是各独立求解包的 pubspec.lock，由本文件声明的 **/pubspec.yaml、**/pubspec.lock 覆盖',
  ),
  'fushi/test/build/vendored_binaries_manifest_guard_test.dart': (
    sites: 3,
    reason:
        '经本文件的 git() helper（工作目录是仓库根）按 manifest 里的路径 git ls-files，由本文件声明的 native/**、third_party/** 覆盖',
  ),
  'fushi/test/epub/epub_image_index_cache_test.dart': (
    sites: 2,
    reason: _fixture,
  ),
  'fushi/test/feedback/feedback_service_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/flutter_test_config.dart': (
    sites: 1,
    reason:
        '套件启动时装载阅读器 JS（ReaderEngineAssets.directory，lib 里的常量，经 package import 追不到）；内容改动由 reader_engine_bundle_test 声明的 fushi/assets/reader_engine/** 选中',
  ),
  'fushi/test/helpers/native_registry.dart': (
    sites: 1,
    reason: 'addDir 的 rel 有一处运行时拼出；其余调用点的根都已追到并在本文件声明',
  ),
  'fushi/test/media/audio_cd/audio_cd_import_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/audiobook/srt_book_reimport_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/audiobook/tts/studio/tts_render_pause_export_test.dart': (
    sites: 2,
    reason: _fixture,
  ),
  'fushi/test/media/import/book_archive_import_dialog_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/import/import_inbox_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/manga/audio/manga_audio_package_roundtrip_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/manga/audio/manga_audio_render_backend_prepare_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/manga/kavita/kavita_manga_download_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/manga/manga_archive_importer_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/manga/manga_download_service_test.dart': (
    sites: 3,
    reason: _fixture,
  ),
  'fushi/test/media/manga/manga_import_fastpath_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/manga/manga_import_parse_once_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/manga/manga_importer_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/manga/mihon_sidecar_temp_dir_test.dart': (
    sites: 3,
    reason: _fixture,
  ),
  'fushi/test/media/manga/online_manga_library_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/media_cover_service_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/music/asr/music_plugin_asr_audio_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/music/plugin/music_plugin_download_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/novel/lnreader_online_book_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/novel/web/web_novel_library_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/video/download/video_download_pipeline_service_test.dart': (
    sites: 2,
    reason: _fixture,
  ),
  'fushi/test/media/video/media_server/media_server_metadata_test.dart': (
    sites: 2,
    reason: _fixture,
  ),
  'fushi/test/media/video/metadata/video_sidecar_writer_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/video/subtitle/video_stream_subtitle_audio_test.dart': (
    sites: 2,
    reason: _fixture,
  ),
  'fushi/test/mining/gal_window_gif_duration_wiring_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/mining/synchronized_video_mining_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/mining/video_mine_queue_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/models/woff2_sfnt_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/ocr/manga_ai_ocr_refiner_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/ops/ctl_tts_routes_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/pages/manga_fushi_page_online_chapter_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/reader/reader_engine_bundle_test.dart': (
    sites: 1,
    reason:
        '列 ReaderEngineAssets.directory（lib 里的常量，经 package import 追不到），由本文件声明的 fushi/assets/reader_engine/** 覆盖',
  ),
  'fushi/test/srs/srs_anki_migration_real_bench_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/srs/srs_card_media_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/srs/srs_media_store_test.dart': (sites: 3, reason: _fixture),
  'fushi/test/srs/srs_style_dedup_app_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/srs/srs_sync_scheduler_test.dart': (sites: 3, reason: _fixture),
  'fushi/test/storage/data_root_migrator_fast_resume_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/sync/app_download_host_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/sync/fushi_library_host_service_audio_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/sync/fushi_sync_server_manga_ocr_test.dart': (
    sites: 2,
    reason: _fixture,
  ),
  'fushi/test/sync/interconnect_srs_two_way_sync_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/sync/interconnect_video_fingerprint_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/sync/local_library_host_service_manga_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/sync/obfuscating_sync_backend_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/tools/dist_snapshot_test.dart': (
    sites: 1,
    reason: '在临时目录里建的 git 仓库上跑 ls-files（fixture），不是本仓库',
  ),
  'fushi/test/tools/shallow_fetch_guard.dart': (
    sites: 1,
    reason: 'git ls-files -s 的工作目录由调用方传入（仓库根），由本文件声明的 ** 覆盖',
  ),
  'fushi/test/tools/test_entry_test.dart': (
    sites: 1,
    reason:
        'pubspec 列出的纯 Dart 包的 test 目录（运行时读 pubspec），由本文件声明的 packages/*/test/** 覆盖',
  ),
  'fushi/test/utils/misc/update_checker_segmented_download_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/tool/bump_git_dep.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/native_licenses.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/patched_pub.dart': (sites: 9, reason: _toolRuntime),
  'fushi/tool/sched/sched_daemon.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/sched/sched_dist_job.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/sched/sched_launch.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/test_flow/dist_snapshot.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/test_flow/heavy_analyze_path.dart': (
    sites: 2,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/heavy_result_cache.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/pre_push_ci_gates.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/tests_for_changes.dart': (
    sites: 1,
    reason: 'RepoFs 按需列仓库里任意目录（选测器的文件系统视图），由本文件声明的 ** 覆盖',
  ),
  'fushi/tool/worktree_seed/test_kernel_seed.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'packages/fushi_engine/test/srs/support/srs_test_storage.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'tool/bug.dart': (sites: 6, reason: _toolRuntime),
};

const Map<String, BroadScope> kBroadScopeGlobs = <String, BroadScope>{
  'fushi/test/helpers/scan_scope_check.dart': (
    globs: <String>{'**'},
    reason: '判定读全仓库的文件清单（根下出现了哪些扩展名）',
  ),
  'fushi/test/tools/scan_scope_declaration_guard_test.dart': (
    globs: <String>{'**'},
    reason: '判定读全仓库的文件清单（根下出现了哪些扩展名）',
  ),
  'fushi/test/anki/auto_reposition_repository_delegation_test.dart': (
    globs: <String>{'packages/**'},
    reason: '递归列整个 packages/ 再按文件名筛手写源码：扫描面就是全部包',
  ),
  'fushi/test/anki/delegating_capability_probe_pairing_test.dart': (
    globs: <String>{'packages/**'},
    reason: '递归列整个 packages/ 再筛源码：扫描面就是全部包',
  ),
  'fushi/test/build/ffi_status_parity_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason: '递归列整个 packages/ 找 FFI 状态码的 Dart 对应项：扫描面就是全部包',
  ),
  'fushi/test/build/lib_test_reference_guard_test.dart': (
    globs: <String>{'fushi/**', 'packages/**'},
    reason: '找 lib 里引用测试代码的地方，递归扫整个 fushi/ 与 packages/',
  ),
  'fushi/test/build/shell_pipefail_grep_q_guard_test.dart': (
    globs: <String>{'**'},
    reason: 'git ls-files 列全仓库被跟踪的 shell 脚本（不带 pathspec）：哪里新增脚本都要查',
  ),
  'fushi/test/platform/platform_channel_manifest_guard_test.dart': (
    globs: <String>{'packages/*/**'},
    reason: '平台通道清单要对齐每个包的全部源码（Dart / Kotlin / Swift / C++），递归扫 packages/*',
  ),
  'fushi/test/storage/scratch_root_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason: '全部产品代码（app lib 与各包）里找临时根的调用点，递归扫整个 packages/',
  ),
  'fushi/test/storage/storage_usage_snapshot_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason: '递归扫整个 packages/ 找存储占用的取数入口',
  ),
  'fushi/test/sync/interconnect_file_box_prune_reserved_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason: '递归扫整个 packages/ 找互联文件箱的清理入口',
  ),
  'fushi/test/tools/epub_chapter_parse_entry_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason: '递归扫整个 packages/ 找 EPUB 章节解析入口',
  ),
  'fushi/test/tools/host_native_libs_entry_guard_test.dart': (
    globs: <String>{'**/*.mjs', '**/*.ps1', '**/*.py', '**/*.sh'},
    reason:
        'git ls-files 的 pathspec *.ps1 / *.sh / *.py / *.mjs 跨目录匹配：仓库里任何脚本都在扫描面里',
  ),
  'fushi/test/tools/powershell_51_compat_guard_test.dart': (
    globs: <String>{'**/*.ps1'},
    reason: '仓库里全部 .ps1 都要兼容 PowerShell 5.1',
  ),
  'fushi/test/tools/shallow_fetch_guard.dart': (
    globs: <String>{'**', 'fushi/**'},
    reason: 'git ls-files 全仓库清单（判浅克隆缺文件）',
  ),
  'fushi/test/tools/shallow_fetch_guard_test.dart': (
    globs: <String>{'**'},
    reason: '判定读全仓库被跟踪文件清单',
  ),
  'fushi/test/tools/tests_for_changes_guard_test.dart': (
    globs: <String>{'**'},
    reason: '选测器自测：选测器的判定读整个仓库的目录布局与 git 清单',
  ),
  'fushi/tool/test_flow/heavy_analyze_split.dart': (
    globs: <String>{'fushi/*/**'},
    reason: '按 fushi/ 下各顶层目录切分 analyze，递归列每个目录：fushi/ 里改哪里都影响切分',
  ),
  'fushi/tool/tests_for_changes.dart': (
    globs: <String>{'**'},
    reason: '选测器的判定读整个仓库的目录布局（RepoFs）与 git 清单',
  ),
};

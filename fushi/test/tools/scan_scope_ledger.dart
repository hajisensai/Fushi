// 扫描面守卫（`scan_scope_declaration_guard_test.dart`）的豁免账本。数据文件，不是测试。
//
// - [kUnscopedListings]：列目录处追不到根的文件 → 处数与理由。处数与判据算出的逐文件精确相等：
//   新增一处追不到的列目录（或改写让它追得到了）都会红，逼着当场决定「改成追得到的写法并声明」
//   还是「写明为什么不用声明」。
// - [kBroadScopeGlobs]：声明了宽泛扫描面（整个仓库 / 整个 fushi/ / 整个 packages/）的文件 →
//   这些 glob 与理由。宽泛声明让这个测试随那棵树里的任何改动都跑，写在这里供复核。
// - [kWholeTreeListings]：不经共享语料（`test/helpers/source_corpus.dart`）、自己递归列整棵
//   源码树的文件 → 处数与理由。棘轮：只减不增。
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
  'fushi/test/sync/auto_backup_controller_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/asr/gpu_runtime_pack_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/build/android_engine_patch_guard_test.dart': (
    sites: 1,
    reason:
        '补丁目录名带 .fvmrc 里的 Flutter 版本（运行时读出），在本文件声明的 '
        'ci/patches/flutter-engine/** 之内',
  ),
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
  'fushi/test/build/entry_point_host_bindings_guard_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/build/native_always_no_fallback_guard_test.dart': (
    sites: 1,
    reason:
        '_readSdkSupertypes 递归列 Dart SDK 的 lib/（FLUTTER_ROOT 或测试宿主可执行文件往上找）'
        '读异常类型的超类型子句：SDK 在仓库外、随 Flutter 版本变，不是仓库树，没有可声明的扫描面；'
        '仓库里的扫描面由本文件头的声明覆盖',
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
  'fushi/test/media/audiobook/package/audiobook_package_roundtrip_test.dart': (
    sites: 3,
    reason: _fixture,
  ),
  'fushi/test/media/audiobook/srt_book_reimport_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/audiobook/text_split_anchor_remap_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/audiobook/tts/studio/tts_chapter_set_test.dart': (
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
    sites: 2,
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
    sites: 2,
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
  'fushi/test/media/music/analysis/music_audio_analysis_models_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/music/asr/music_plugin_asr_audio_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/media/music/music_lyrics_backdrop_image_test.dart': (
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
  'fushi/test/media/video/media_server/media_server_metadata_test.dart': (
    sites: 2,
    reason: _fixture,
  ),
  'fushi/test/media/video/metadata/video_sidecar_writer_test.dart': (
    sites: 3,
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
  'fushi/test/models/local_audio_cache_reference_migration_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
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
  'fushi/test/srs/srs_mining_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/srs/srs_anki_migration_real_bench_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/srs/srs_card_media_test.dart': (sites: 2, reason: _fixture),
  'fushi/test/srs/srs_media_store_test.dart': (sites: 3, reason: _fixture),
  'fushi/test/srs/srs_style_dedup_app_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/srs/srs_sync_scheduler_test.dart': (sites: 3, reason: _fixture),
  'fushi/test/srs/kanji_stroke_library_test.dart': (
    sites: 1,
    reason:
        '行 71 列 kanjiStrokeSvgDirOf(tmp.path)：被测对象按测试自建的临时根算出的解包目录'
        '（经 lib 函数，数据流追不到 systemTemp），不是仓库树',
  ),
  'fushi/test/storage/data_root_migrator_fast_resume_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'fushi/test/storage/platform_fixed_area_guard_test.dart': (
    sites: 1,
    reason:
        '第三方依赖包的 lib/（位置从 .dart_tool/package_config.json 读出，在 pub 缓存里），不是'
        '仓库树；依赖变动由本文件声明的 pubspec.yaml、pubspec.lock 触发',
  ),
  'fushi/test/sync/backup_folder_mirror_test.dart': (
    sites: 1,
    reason: '通过模拟的 Android SAF 通道列出用户备份文件夹，验证授权失效时的异常',
  ),
  'fushi/test/sync/backup_torn_file_restore_test.dart': (
    sites: 1,
    reason: _fixture,
  ),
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
  'fushi/test/tools/disk_room_test.dart': (
    sites: 1,
    reason: '假目录 _FullDirectory 原样转交 listSync，列的是测试自己建的临时仓库，不是仓库树',
  ),
  'fushi/test/tools/dist_shim_test.dart': (sites: 3, reason: _fixture),
  'fushi/test/tools/sched_batch_logs_test.dart': (sites: 2, reason: _fixture),
  'fushi/test/tools/dist_snapshot_test.dart': (
    sites: 1,
    reason: '在临时目录里建的 git 仓库上跑 ls-files（fixture），不是本仓库',
  ),
  'fushi/test/tools/git_hooks_install_atomic_test.dart': (
    sites: 1,
    reason: '列的是临时目录里 git init 的 fixture 仓库的钩子目录（安装器报出的路径），不是本仓库',
  ),
  'fushi/test/tools/sched_takeover_test.dart': (sites: 1, reason: _fixture),
  'fushi/test/tools/shallow_fetch_guard.dart': (
    sites: 1,
    reason: 'git ls-files -s 的工作目录由调用方传入（仓库根），由本文件声明的 ** 覆盖',
  ),
  'fushi/test/tools/suite_git_test.dart': (
    sites: 1,
    reason: '交给 gitTold 判断的 git 命令行样本（字符串数据），一条都不执行',
  ),
  'fushi/test/tools/suite_inputs_test.dart': (
    sites: 2,
    reason: '列的是测试自己建的 fixture 目录；另一处是 git 命令行样本（字符串数据），不执行',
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
  'fushi/tool/bump_git_dep.dart': (
    sites: 1,
    reason:
        '行 65 列 `\$root/native` 下的 crate 目录（只取目录）：root 取自 Platform.script，'
        '已知后缀只有 native 一段，判据不拿一段后缀猜根；这是改写 Cargo.toml 的命令行入口 '
        'main，测试只 import 它的纯函数、不跑 main',
  ),
  'fushi/tool/flutter_sdk_store.dart': (
    sites: 5,
    reason:
        '列的是安装版 Flutter SDK、它的 bin/cache、全机 SDK store（条目 / 缓存快照 / 引擎 / refs）与'
        '引擎 stage 目录，都在仓库外、路径运行时给；读的仓库树只有 ci/patches/flutter-sdk 与 '
        'flutter-engine，由本文件头的声明覆盖',
  ),
  'fushi/tool/native_licenses.dart': (
    sites: 2,
    reason:
        '行 586 是 `git ls-files -s -- <单个文件>` 查一个文件的索引模式（判符号链接），'
        '不列目录，工作目录是该文件最近的 git 检出根（运行时）；行 669 列各依赖包自己的目录找 '
        'LICENSE 文件，包目录是 cargo / pub 解析出的位置（运行时给）',
  ),
  'fushi/tool/i18n_source.dart': (
    sites: 5,
    reason:
        '列 `<appDir>/i18n_src` 与其下的域目录：appDir 是构造参数（工具取 Platform.script，'
        '测试取工作目录或临时目录），追不到根；读的仓库树就是 fushi/i18n_src，由本文件头的 '
        '`// tests-for-changes: fushi/i18n_src/**` 覆盖',
  ),
  'fushi/tool/baked_secrets.dart': (
    sites: 1,
    reason:
        '列 `<app>/lib` 找 `*_secret.example.dart` 模板：app 是参数（gen_i18n.dart 取 '
        'Platform.script 求出的 fushi/），追不到根；i18n_literal_table_test 只为 '
        'compactLocaleLiterals 相对 import gen_i18n.dart，不调用这处列目录',
  ),
  // 生成结果的机器级缓存目录。
  'fushi/tool/gen_i18n.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/patched_pub.dart': (sites: 8, reason: _toolRuntime),
  'fushi/tool/sched/sched_compile.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/sched/sched_daemon.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/sched/sched_jobserver.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/sched/sched_stats.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/sched/sched_auto_gate.dart': (
    sites: 1,
    reason:
        '_sweepOld 列自动认领的账本（<git common dir>/fushi-local-gate/auto-claims）与 '
        '子进程日志目录（<调度器状态>/auto-gate）清 14 天前的旧文件：路径运行时给，不是仓库树',
  ),
  'fushi/tool/sched/sched_batch_logs.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/sched/sched_checkout_records.dart': (
    sites: 2,
    reason: _toolRuntime,
  ),
  'fushi/tool/sched/sched_local_checkouts.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/sched/sched_cloud_box.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/sched/sched_remote_claims.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/cloud_handoff.dart': (sites: 3, reason: _toolRuntime),
  'fushi/tool/cloud_worker.dart': (sites: 3, reason: _toolRuntime),
  'fushi/tool/disk/git_leftovers.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/disk/open_paths.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/disk/room.dart': (sites: 5, reason: _toolRuntime),
  'fushi/tool/git_transfer.dart': (sites: 2, reason: _toolRuntime),
  // 会话转交队列自己的作业目录与给 --status 看的状态目录（调度器状态目录下，运行时给）。
  'fushi/tool/sched/sched_session_queue.dart': (sites: 3, reason: _toolRuntime),
  'fushi/tool/sched/sched_remote_nodes.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/site_previews/fetch_library_fixtures.dart': (
    sites: 1,
    reason:
        '行 1481 dirSize 递归列命令行 --out 给的输出目录（运行时参数）算产物体积，'
        '不是仓库树；这是抓取官网预览素材的命令行入口，不被测试 import',
  ),
  'fushi/tool/sched/sched_dist_job.dart': (
    sites: 2,
    reason:
        '一处是运行时快照的索引（git read-tree 到临时索引再 ls-files），不是仓库树；'
        'schedRepoScripts 列调用方给的仓库根下的 *.sh，本文件已声明 **/*.sh',
  ),
  'fushi/tool/sched/sched_suites.dart': (sites: 1, reason: _toolRuntime),
  'fushi/tool/sched/sched_worker_scripts.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/sched/sched_launch.dart': (
    sites: 2,
    reason:
        'schedSweepBin 列 daemon 的 kernel 缓存目录清旧产物，是运行时目录；schedMergedUnchanged 问 git '
        '运行时给的检出里有没有未跟踪的调度器文件，不读仓库树的内容',
  ),
  'fushi/tool/sched/sched_source.dart': (
    sites: 1,
    reason:
        'schedSourceFiles 递归列 `<toolDir>/sched` 算 daemon 的行为哈希：toolDir 是运行时求出的 '
        'fushi/tool，追不到（列的就是 fushi/tool/sched，用它的测试经 import 闭包已随它变）',
  ),
  'fushi/tool/test_flow/dist_snapshot.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/test_flow/git_changed_paths.dart': (
    sites: 2,
    reason:
        'gitUntrackedPaths 与它的异步版列调用方检出里未跟踪的文件（运行时给的检出根，判断那份检出的改动以什么为主），'
        '不是读仓库树的内容',
  ),
  'fushi/tool/test_flow/heavy_scope.dart': (
    sites: 2,
    reason:
        '数调用方那次运行点名的目录里有多少测试 / Dart 文件（运行时给的检出根），'
        '被测时是测试自己建的 fixture 仓库',
  ),
  'fushi/tool/test_flow/heavy_project_consent.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/heavy_project_tools.dart': (
    sites: 2,
    reason: '列的是用户敲命令所在的外部项目目录（运行时给），不是本仓库；测试里是临时目录里的 fixture',
  ),
  'fushi/tool/test_flow/heavy_analyze_path.dart': (
    sites: 3,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/heavy_analyze_split.dart': (
    sites: 2,
    reason:
        'heavyAnalyzeParts 列 fushi/ 的顶层（经 tool/analyze.dart 引进来、没有调用方的程序里'
        '形参追不到根），_holdsDart 递归列它列出的各顶层目录：都在本文件声明的 fushi/* 与 '
        'fushi/*/** 之内；被测时另有临时目录',
  ),
  'fushi/tool/test_flow/heavy_guest.dart': (
    sites: 8,
    reason:
        '别的仓库的 crates/ 与 cargo 产物目录、调度器状态目录下的 runs/，'
        '不列本仓库的树',
  ),
  'fushi/tool/test_flow/heavy_result_cache.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/lints_host_store.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/pre_push_ci_gates.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/shared_jobs.dart': (
    sites: 1,
    reason:
        '列的是运行时给的那份检出里扩展 job 会拿到的文件，模式取自 main.yml 的 sparse-checkout；'
        '被测时用的是测试自己建的 fixture 仓库',
  ),
  'fushi/tool/test_flow/suite_inputs.dart': (
    sites: 1,
    reason:
        'CheckoutContent.readCheckout 对调用方给的 checkout 取索引（git ls-files -s）；'
        '工具读的仓库文件由调用它的测试各自声明',
  ),
  'fushi/tool/test_flow/suite_results.dart': (sites: 2, reason: _toolRuntime),
  'fushi/tool/tests_for_changes.dart': (
    sites: 2,
    reason:
        'RepoFs 按需列仓库里任意目录（选测器的文件系统视图），由本文件声明的 ** 覆盖；'
        '根由调用方运行时给（local_gate 拿门的临时 worktree、local_gate_reuse_test 拿 fixture 目录建 RepoFs）',
  ),
  'fushi/tool/local_gate.dart': (
    sites: 1,
    reason:
        'packageReadsChanged 列门的临时 worktree 里被改动的那个包（路径运行时给），'
        '读的是该包自己的源码；被测时用的是 local_gate_reuse_test 建的 fixture 目录',
  ),
  'fushi/tool/test_flow/local_gate_reads.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/local_gate_reuse.dart': (
    sites: 2,
    reason: _toolRuntime,
  ),
  'fushi/tool/test_flow/local_gate_lock.dart': (
    sites: 2,
    reason:
        'reapDeadGateRuns 列门的锁目录（<git common dir>/fushi-local-gate/locks，'
        '运行时给），找持有者已死的账本；gatesNow 列同一个目录，'
        '读在跑的门各自在做什么；被测时用 local_gate_lock_test 建的临时目录',
  ),
  'fushi/tool/worktree_seed/hook_downloads.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'fushi/tool/worktree_seed/test_kernel_seed.dart': (
    sites: 1,
    reason: _toolRuntime,
  ),
  'packages/fushi_engine/test/srs/support/srs_test_storage.dart': (
    sites: 1,
    reason: _fixture,
  ),
  'tool/bug.dart': (
    sites: 11,
    reason:
        '6 处列 repoRootPath() 整棵树 / 它的 ls-files，5 处列 <仓库根>/docs/bugs：仓库根由测试经 '
        'bugRepoRoot 设成自己建的 fixture 仓库（运行时路径，追不到）；命令行入口那支列的 docs/bugs '
        '由本文件的声明覆盖',
  ),
  'fushi/test/storage/storage_usage_main_isolate_io_test.dart': (
    sites: 1,
    reason:
        '_GuardDirectory 是 IOOverrides 里的转发包装，list 原样交给被包的目录；被测代码列的是测试'
        '自己建的临时目录，不是仓库树',
  ),
  'fushi/test/visual_search/visual_search_dialog_test.dart': (
    sites: 1,
    reason:
        'cropFiles 列 scratchSessionDirectory()：本测试进程的会话临时目录（经 lib 函数，数据流'
        '追不到 systemTemp），比对裁切前后留没留在途文件，不是仓库树',
  ),
  'fushi/test/pages/video_profile_switch_test.dart': (
    sites: 1,
    reason:
        '_ScannedDirectory 替换 IOOverrides 里那一个目录并数它被列了几次：列的是用例自建的'
        '系统临时视频目录（经字段传入，数据流追不到 systemTemp），不是仓库树',
  ),
};

const Map<String, BroadScope> kBroadScopeGlobs = <String, BroadScope>{
  'fushi/tool/sched/sched_dist_job.dart': (
    globs: <String>{'**/*.sh'},
    reason:
        '测试要哪些宿主程序随它起的脚本走（schedRepoScripts 读仓库里的全部 *.sh），'
        '改任何一个脚本都可能改变单元派给谁',
  ),
  'fushi/test/tools/local_gate_reuse_test.dart': (
    globs: <String>{'fushi/**', 'packages/**'},
    reason:
        '守 local_gate 的 analyze 复用键：递归扫 fushi/ 与 packages/ 的全部 Dart 源码与 pubspec，'
        '断言没有 import / part / path 依赖伸进 docs/、.github/、.claude/（这些路径不进 analyze 键）',
  ),
  'fushi/test/tools/dart_directives_test.dart': (
    globs: <String>{'**/*.dart'},
    reason: '指令扫描器与 analyzer 对全仓每个 Dart 文件逐一比对，哪里新增一种写法都要查',
  ),
  'fushi/test/tools/suite_inputs_checkout_test.dart': (
    globs: <String>{'**'},
    reason:
        '取全仓库的文件清单，逐个原生库、逐个登记资产核对绿结果缓存的输入规则；'
        '产生方的清单（native_crates.py、pubspec、gen_i18n）能指到仓库任何地方',
  ),
  'fushi/test/helpers/scan_scope_check.dart': (
    globs: <String>{'**'},
    reason: '判定读全仓库的文件清单（根下出现了哪些扩展名）',
  ),
  'fushi/test/tools/scan_scope_declaration_guard_test.dart': (
    globs: <String>{'**'},
    reason: '判定读全仓库的文件清单（根下出现了哪些扩展名）',
  ),
  'fushi/test/android/ankidroid_package_single_source_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason: '共享语料递归列整个 packages/ 再筛各包 lib：AnkiDroid 包名字面量出现在任一包的产品代码里都算违规',
  ),
  'fushi/test/media/audiobook/audiobook_file_order_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason:
        '共享语料递归列整个 packages/（跳过 test）找 compareAudioFilePath 的全部调用点，任一包新增调用都要过棘轮',
  ),
  'fushi/test/anki/auto_reposition_repository_delegation_test.dart': (
    globs: <String>{'packages/**'},
    reason:
        '后端实现不只在各包的 lib：递归列整个 packages/（跳过生成目录）找全部实现类，包的 test / example 里的实现也查',
  ),
  'fushi/test/anki/delegating_capability_probe_pairing_test.dart': (
    globs: <String>{'packages/**'},
    reason:
        '递归列整个 packages/（跳过生成目录）找全部 DelegatingAnkiRepository 子类，包的 test / example 里的也查',
  ),
  'fushi/test/build/ffi_status_parity_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason: '「Dart 侧没有别的返回码镜像」递归列整个 packages/：镜像类写在包的 test / tool / bin 里同样要红',
  ),
  'fushi/test/build/flutter_sdk_store_guard_test.dart': (
    globs: <String>{'**'},
    reason:
        '「没有脚本 / workflow 再原地改安装版 Flutter SDK」与「跑 ci/apply-patches.sh 的脚本随后切到条目」'
        '扫全仓库已跟踪的 *.sh / *.ps1 / *.dart / *.yml / *.yaml / *.mjs / *.py：复活原地打补丁的脚本'
        '写在哪棵树里都要红',
  ),
  'fushi/test/build/lib_test_reference_guard_test.dart': (
    globs: <String>{'fushi/**', 'packages/**'},
    reason: '找 lib 里引用测试代码的地方，递归扫整个 fushi/ 与 packages/',
  ),
  'fushi/test/build/powershell_utf8_bom_guard_test.dart': (
    globs: <String>{
      ':(icase)**/*.ps1',
      ':(icase)**/*.psm1',
      ':(icase)**/*.psd1',
    },
    reason: '全仓 PowerShell 脚本的编码守卫：git ls-files 按扩展名列全仓，哪里新增脚本都要查',
  ),
  'fushi/test/build/windows_junction_sites_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason: '建目录链接的脚本 / 源码哪里都可能有：git ls-files 列整个 packages/（连同另外十一棵树）',
  ),
  'fushi/test/build/shell_pipefail_grep_q_guard_test.dart': (
    globs: <String>{'**'},
    reason: 'git ls-files 列全仓库被跟踪的 shell 脚本（不带 pathspec）：哪里新增脚本都要查',
  ),
  'fushi/test/platform/platform_channel_manifest_guard_test.dart': (
    globs: <String>{'packages/*/**'},
    reason: '平台通道清单要对齐每个包的全部源码（Dart / Kotlin / Swift / C++），递归扫 packages/*',
  ),
  'fushi/test/sync/interconnect_file_box_prune_reserved_guard_test.dart': (
    globs: <String>{'packages/**'},
    reason:
        '同步命名空间可能声明在包的 lib / bin / tool 里：递归列整个 packages/，只跳过 test / build / .dart_tool 与生成文件',
  ),
  'fushi/test/tools/git_entry_env_test.dart': (
    globs: <String>{'**'},
    reason:
        '登记面扫全仓库被跟踪的脚本 / 构建配置 / 代码文件（git ls-files 不带 pathspec）：'
        '哪里新增起 git、写 git 配置的写法都要查；tool/git_hooks/ 是其中的入口目录',
  ),
  'fushi/test/tools/git_transfer_guard_test.dart': (
    globs: <String>{'**'},
    reason:
        '全仓库被跟踪的脚本 / 构建配置 / 工具代码（git ls-files 不带 pathspec）：哪里新增一处给 '
        'git 传输套超时都要查',
  ),
  'fushi/test/build/vendored_archive_writers_guard_test.dart': (
    globs: <String>{'**'},
    reason:
        '全仓库被跟踪的脚本与构建配置（git ls-files 不带 pathspec）：哪里新增一处提到共用数据的 '
        'vendored 归档都要登记是读还是换',
  ),
  'fushi/test/tools/heavy_commands_test.dart': (
    globs: <String>{
      '**/*.bat',
      '**/*.cmd',
      '**/*.mjs',
      '**/*.ps1',
      '**/*.py',
      '**/*.sh',
      '**/*.md',
    },
    reason:
        '仓库里任何脚本起了重活都要登记进 heavy_commands.dart（git ls-files 按扩展名跨目录匹配）；'
        '文档里不许教人绕开调度器（git grep 全部 *.md）',
  ),
  'fushi/test/tools/host_native_libs_entry_guard_test.dart': (
    globs: <String>{'**/*.mjs', '**/*.ps1', '**/*.py', '**/*.sh'},
    reason:
        'git ls-files 的 pathspec *.ps1 / *.sh / *.py / *.mjs 跨目录匹配：仓库里任何脚本都在扫描面里',
  ),
  'fushi/test/tools/no_console_window_guard_test.dart': (
    globs: <String>{'**'},
    reason:
        'git grep 全仓库 24 种脚本 / 源码扩展名（dart、ps1、py、js、sh、rs、yml……）找起进程的 WMI / '
        '计划任务写法：任何目录新增一处都要查',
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
  'fushi/tool/test_flow/pre_push_ci_gates.dart': (
    globs: <String>{'*'},
    reason:
        '_expandGlob 在 CI 步骤的目录里展开命令行的通配；没写 working-directory 的步骤在仓库根'
        '跑（localDirOfCiStep），这时列的是仓库根自己的文件（只取文件，子目录不影响结果）',
  ),
};

/// 不经共享语料、自己递归列整棵源码树（`fushi/lib`、`fushi/lib/src`、`packages/<包>/lib`）的
/// 文件 → 处数与理由。整树扫描一律走 `source_corpus.dart`（进程内只读一次、默认不读生成文件）；
/// 只有它确实给不了的才登记在这里。
const Map<String, UnscopedListing> kWholeTreeListings =
    <String, UnscopedListing>{
      'fushi/test/build/windows_junction_sites_guard_test.dart': (
        sites: 1,
        reason:
            '一次 git ls-files 取 12 棵树（fushi/lib 只是其一，另有 packages 整层、native、tool、'
            '.github 下的 sh / ps1 / py / rs / kt 等脚本与原生源码），按扩展名分给 Dart 与脚本两套判据；'
            '只取已跟踪文件，未入库的 strings.g.dart 本来不在内',
      ),
      'fushi/test/platform/platform_channel_manifest_guard_test.dart': (
        sites: 1,
        reason:
            '_sources 对 lib 根已在函数入口分流到共享语料（判据按值求根、不分路径，仍把 lib 算进这处'
            '列目录）；这处实际列的是原生工程与各包整包目录里的 Dart / Java / Kotlin / Swift / '
            'ObjC / C++ 源码，去注释文本由本文件按路径缓存一次',
      ),
      'fushi/test/tools/fushi_rename_guard_test.dart': (
        sites: 1,
        reason:
            '路径形态扫描要连 lib 下的 .json / .md（i18n 源文案等）一起扫，语料只收 .dart；'
            '它的 .dart 扫描（setUpAll）已走共享语料',
      ),
    };

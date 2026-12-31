/// `regex_declaration_body_guard_test.dart` 的存量账本（BUG-5766）：`test/` 下拿正则捕获
/// **Dart 源码原文**（抠值以外的那一档：名字列表、调用点、键名……）的调用数，按文件冻结。
///
/// 与「抠值」是同一类问题：正则扫的是带注释的原文，注释掉的代码照样被当成真实现。按批改走
/// `test/helpers/dart_decl_ast.dart` 的语法树查询，改完一个文件就把它的登记数改成现状
/// （清零就删掉这一行）；只减不增、登记数与现状相等，守卫会对不上就红。
///
/// 带注释的两类条目不是「抠 Dart 源码」，是判据证明不了「不是 Dart」（#4830 判据收紧后
/// 重定基线）：
/// - 「回调形参由树外代码喂入」：回调交给树外方法，形参类型不是接收者的类型参数；
/// - 「覆写树外接口的替身」：树外代码可能按接口调它；
/// - 「写入同一对象算来源」：对象上带实参的调用、成员 / 下标赋值写进去的东西一律算它的
///   来源（元素回调除外），其中有判不了的。
/// 它们的出路是**改进判据**让它能证明来源（降下来再改登记数），不是把测试挪出 `test/`、
/// 换写法躲开判据。
///
/// 相对基线只随判据收紧而升：`fushi/tool/test_flow/regex_ledger_monotonic.dart`（history-guard.yml
/// 的 regex-ledger-monotonic job）在有上调时拿基线版与 HEAD 版判据在同一棵树上各扫一遍，只放行
/// 判据升级出来的那部分；判据闭包有改动时也两版各扫一遍，逐处（`文件:行`）按类别比（已证明
/// Dart 的值捕获 > 判不了来源的值捕获 > 非值捕获 > 不算捕获）：降级一律红，不再算的每一处
/// 都要有判据报出、脚本自己核验得过的证据（正则不含捕获组、非 Dart 字面量及其位置），否则
/// 红（跳过文件、漏数某类、给自己开证据）。基线判据要带 `regexCapturesUnderTest` 一族入口（#4830 引入），
/// 没有这组入口的基线遇上表上调或判据改动就红，所以这个 job 按设计各红一次、共 4 次（集成方
/// 拍板接受，不加特例）：
/// 1. #4830 本身的 PR（基线是 develop）；
/// 2. #4830 合入 develop 的那次推送（before 是合入前的 develop）；
/// 3. #4830 之后第一次往 main 合的 PR（基线是 #4830 之前的 main；正式版的 main 同步是
///    release.yml 直推，平时没有这条 PR，只在自动同步失败、有人手工开 PR 时出现）；
/// 4. #4830 之后第一次触发 workflow 的推 main（before 是 #4830 之前的 main）。正式版发布后
///    release.yml 的「Sync main to develop after formal release」用 GITHUB_TOKEN 直推 main，
///    这种推送不触发 workflow，所以自动同步本身不红；红在之后第一次由人推 main 的时候（手工
///    同步、热修）。history-guard.yml 对 main 的 PR 与 push 一样触发。
/// 这几次红**挡不住发版**：ruleset 只管 develop，必过的只有 commit status gate（托管快门或本机门，见
/// docs/agent/rules-detail.md「合并走集成 PR」），history-guard 只作参考；没有
/// workflow 用 `workflow_run` 等 history-guard，发布 workflow
/// （release.yml / release-desktop.yml）不读它的结论；main 同步排在 GitHub Release 与更新清单
/// 发布之后。发版人不用处理：确认红的只有
/// regex-ledger-monotonic 一个 job、报的是「判据没有 regexCapturesUnderTest …（早于 #4830）」
/// 那一条（不是形状问题、不是代码引入的上调），就当已知的一次性红放过，不重跑、不改表；
/// 同一 job 的其它报错照常按根因修。之后基线早于 #4830 的分支有上调或改判据就先合 develop。
const Map<String, int> regexDartSourceCaptureLedger = <String, int>{
  'test/build/android_agp9_gradle9_compat_guard_test.dart': 1,
  'test/build/dialog_local_controller_dispose_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/build/golden_tests_location_guard_test.dart': 1,
  'test/build/gpu_texture_from_image_engine_guard_test.dart': 1,
  'test/build/import_cycle_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/build/native_always_no_fallback_guard_test.dart': 4,
  'test/build/native_library_spec_registry_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/build/patched_pub_test.dart': 2,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/build/patched_pub_workflow_order_guard_test.dart': 1,
  'test/build/srs_gen4_source_guard_test.dart': 4,
  'test/build/video_playback_sync_io_guard_test.dart': 3,
  'test/build/windows_a11y_engine_hardening_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/feedback/feedback_video_account_pages_test.dart': 1,
  'test/helpers/declaration_name.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/helpers/fake_ai_text_completer.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/helpers/fake_video_subtitle.dart': 1,
  'test/helpers/storage_derivation_scan.dart': 17,
  'test/media/discovery/sources/opds_atom_namespace_test.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/manga/manga_download_service_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/manga/manga_read_aloud_highlight_js_test.dart': 1,
  'test/media/manga/mihon_host_abi_keep_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/manga/mihon_manager_install_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/media/music/visualizer/modes/hanabi_scene_test.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/novel/fake_lnreader_runtime.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/novel/reader_missing_images_wiring_test.dart': 1,
  'test/media/sources/book_history_split_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/tracking/plugin/bangumi_plugin_path_test.dart': 3,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/video/mal_video_metadata_provider_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/video/online/anime_episode_downloader_test.dart': 1,
  'test/media/video/session/video_episode_session_guard_test.dart': 2,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/video/subtitle/asr_proofread/subtitle_frame_reference_test.dart':
      1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/video/subtitle/asr_proofread/subtitle_song_lyrics_test.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/video/subtitle/asr_proofread/video_subtitle_pipeline_test.dart':
      2,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/video/subtitle/video_subtitle_backfill_work_identity_test.dart':
      1,
  'test/media/video/video_control_layout_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/media/video/youtube_range_relay_test.dart': 1,
  'test/native/macos_global_lookup_overlay_guard_static_test.dart': 1,
  'test/ocr/onnxruntime_r8_keep_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/pages/anime_download_dialog_discovery_ux_test.dart': 1,
  'test/pages/anki_mined_card_action_wiring_static_test.dart': 1,
  'test/pages/nested_lookup_word_anchor_test.dart': 2,
  'test/platform/platform_channel_manifest_guard_test.dart': 38,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/reader/masked_illustration_cover_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/reader/reader_favorite_coordinates_test.dart': 1,
  'test/reader/reader_js_bridge_guard_test.dart': 1,
  'test/settings/settings_redesign_static_test.dart': 1,
  'test/settings/settings_schema_cache_test.dart': 3,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/srs/srs_fushi_card_template_test.dart': 1,
  'test/storage/storage_owner_model_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/sync/cloud_json_asset_transport_test.dart': 4,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/sync/fushi_api_server_access_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/sync/fushi_sync_server_bluray_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/sync/google_drive_listing_test.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/sync/host_manifest_body_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/sync/interconnect_package_download_resume_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/sync/interconnect_plugin_relay_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/sync/onedrive_upload_session_test.dart': 1,
  // develop 新代码（#4830 合 develop 时带进）：读 `git push` 的 stderr，`ProcessResult.stderr`
  // 是 dynamic，判据判不了来源
  'test/tools/dist_snapshot_test.dart': 1,
  'test/tools/ffmpeg_unified_mobile_guard_test.dart': 1,
  'test/tools/fushi_rename_guard_test.dart': 2,
  // develop 新代码（#4830 合 develop 时带进）：多语言 git 入口扫描器扫 `git ls-files` 的全部
  // 受跟踪文件（含 .dart），判据追到了 .dart 路径（40 处已证明、1 处判不了）；develop 的旧
  // 判据追不进 ls-files 输出。#4848 按语言分流后值捕获清零，非值捕获按合并后实测（23 → 41，
  // 净增 18 处来自 #4848）。BUG-5833：改走语法树查询，清零为止
  'test/tools/git_entry_env_test.dart': 41,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/tools/shallow_fetch_guard.dart': 1,
  'test/tools/subtitle_menu_reenumerate_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/utils/misc/update_checker_segmented_download_test.dart': 5,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/utils/misc/update_download_sources_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/utils/net/app_native_proxy_pinned_origin_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/utils/net/app_native_proxy_tls_origin_test.dart': 1,
  'test/widgets/glass/fushi_icon_test.dart': 1,
};

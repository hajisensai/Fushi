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
/// 这几次红**挡不住发版**：仓库没有分支保护也没有 ruleset，PR 上的检查只是参考（见
/// pr-merge-gate.yml），没有 workflow 用 `workflow_run` 等 history-guard，发布 workflow
/// （release.yml / release-desktop.yml）不读它的结论；main 同步排在 GitHub Release 与更新清单
/// 发布之后。发版人不用处理：确认红的只有
/// regex-ledger-monotonic 一个 job、报的是「判据没有 regexCapturesUnderTest …（早于 #4830）」
/// 那一条（不是形状问题、不是代码引入的上调），就当已知的一次性红放过，不重跑、不改表；
/// 同一 job 的其它报错照常按根因修。之后基线早于 #4830 的分支有上调或改判据就先合 develop。
const Map<String, int> regexDartSourceCaptureLedger = <String, int>{
  'test/android/local_audio_null_reading_query_guard_test.dart': 1,
  'test/android/notification_small_icon_guard_test.dart': 1,
  'test/anki/ankimobile_info_return_coordinator_test.dart': 1,
  'test/anki/auto_reposition_repository_delegation_test.dart': 1,
  'test/anki/delegating_capability_probe_pairing_test.dart': 3,
  'test/anki/mine_notice_single_exit_guard_test.dart': 1,
  'test/build/android_agp9_gradle9_compat_guard_test.dart': 1,
  'test/build/aot_deferred_final_switch_capture_guard_test.dart': 1,
  'test/build/dialog_local_controller_dispose_guard_test.dart': 1,
  'test/build/ffi_status_parity_guard_test.dart': 1,
  'test/build/ffi_typed_list_view_guard_test.dart': 1,
  'test/build/gal_hook_toolbar_tooltip_guard_test.dart': 2,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/build/golden_tests_location_guard_test.dart': 1,
  'test/build/gpu_texture_from_image_engine_guard_test.dart': 1,
  'test/build/host_route_sync_io_guard_test.dart': 2,
  'test/build/import_cycle_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/build/isolate_reply_alignment_guard_test.dart': 2,
  'test/build/lib_test_reference_guard_test.dart': 1,
  'test/build/linux_floating_lyric_runner_guard_test.dart': 3,
  'test/build/native_always_no_fallback_guard_test.dart': 4,
  'test/build/native_library_spec_registry_guard_test.dart': 1,
  'test/build/online_source_gate_guard_test.dart': 1,
  'test/build/online_source_session_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/build/patched_pub_test.dart': 2,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/build/patched_pub_workflow_order_guard_test.dart': 2,
  'test/build/pubspec_lock_parsing_guard_test.dart': 2,
  'test/build/resize_before_first_frame_engine_guard_test.dart': 1,
  'test/build/srs_gen4_source_guard_test.dart': 4,
  'test/build/srs_store_ownership_guard_test.dart': 1,
  'test/build/srs_sync_v1_removed_guard_test.dart': 1,
  'test/build/texture_frame_raster_thread_engine_guard_test.dart': 1,
  'test/build/tracking_plugin_sdk_sync_guard_test.dart': 1,
  'test/build/video_member_file_exists_guard_test.dart': 3,
  'test/build/video_playback_sync_io_guard_test.dart': 3,
  'test/build/windows_a11y_engine_hardening_guard_test.dart': 1,
  'test/build/windows_directory_picker_com_lifecycle_guard_test.dart': 1,
  'test/database/package_schema_version_literal_guard_test.dart': 1,
  'test/database/schema_doc_version_matches_migration_guard_test.dart': 13,
  'test/dictionary/grammar_description_single_surface_guard_test.dart': 1,
  'test/dictionary/popup_touch_copy_actionmode_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/feedback/feedback_video_account_pages_test.dart': 1,
  'test/focus/native_surface_focus_guard_test.dart': 4,
  'test/helpers/declaration_name.dart': 1,
  'test/helpers/design_predicate_scan.dart': 2,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/helpers/fake_ai_text_completer.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/helpers/fake_video_subtitle.dart': 1,
  'test/helpers/motion_gate_scan.dart': 1,
  'test/helpers/reader_js_event_source.dart': 2,
  'test/helpers/scratch_root_reach.dart': 1,
  'test/helpers/storage_derivation_scan.dart': 17,
  'test/i18n/ja_appearance_nav_peek_localization_guard_test.dart': 1,
  'test/i18n/onboarding_localization_guard_test.dart': 2,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/lookup/local_lookup_single_entry_guard_test.dart': 1,
  'test/media/audiobook/audiobook_highlight_unawaited_error_test.dart': 1,
  'test/media/audiobook/reader_quick_settings_sheet_static_test.dart': 1,
  'test/media/discovery/sources/opds_atom_namespace_test.dart': 1,
  'test/media/import/real_path_picker_growable_test.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/manga/manga_download_service_test.dart': 1,
  'test/media/manga/manga_global_search_runner_layering_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/manga/manga_read_aloud_highlight_js_test.dart': 1,
  'test/media/manga/mihon_host_abi_keep_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/manga/mihon_manager_install_test.dart': 1,
  'test/media/media_cover_write_guard_test.dart': 2,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/media/music/visualizer/modes/hanabi_scene_test.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/novel/fake_lnreader_runtime.dart': 1,
  // 覆写树外接口的替身，树外代码可能按接口调（#4830 接口分派判据）
  'test/media/novel/reader_missing_images_wiring_test.dart': 1,
  'test/media/online/online_source_host_guard_test.dart': 10,
  'test/media/playback/playback_hold_set_guard_test.dart': 1,
  'test/media/sources/book_history_split_guard_test.dart': 1,
  'test/media/torrent/embedded_torrent_off_ui_isolate_guard_test.dart': 2,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/media/torrent/torrent_backend_type_probe_guard_test.dart': 3,
  'test/media/torrent/torrent_ffi_bindings_parity_guard_test.dart': 2,
  'test/media/torrent/torrent_json_utf8_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/tracking/plugin/bangumi_plugin_path_test.dart': 3,
  'test/media/video/ffmpeg_backend_selection_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/video/mal_video_metadata_provider_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/media/video/online/anime_episode_downloader_test.dart': 1,
  'test/media/video/session/video_episode_session_guard_test.dart': 3,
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
  'test/media/video/video_import_dialog_error_handling_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/media/video/youtube_range_relay_test.dart': 1,
  'test/mining/gal_hook_session_controller_test.dart': 1,
  'test/mining/offline_installer_guard.dart': 1,
  'test/model_assets/model_asset_provisioning_guard_test.dart': 5,
  'test/models/ai_module_gate_guard_test.dart': 2,
  'test/models/app_font_init_covers_refresh_guard_test.dart': 1,
  'test/models/download_start_generation_guard_test.dart': 2,
  'test/native/linux_global_lookup_card_guard_static_test.dart': 1,
  'test/native/macos_global_lookup_overlay_guard_static_test.dart': 1,
  'test/ocr/manga_ocr_page_cache_discard_guard_test.dart': 1,
  'test/ocr/onnxruntime_r8_keep_guard_test.dart': 1,
  'test/ops/ctl_settings_body_anki_test.dart': 1,
  'test/ops/ctl_ui_action_facade_coverage_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/ops/ctl_ui_flow_cli_coverage_guard_test.dart': 2,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/ops/process_local_id_guard_test.dart': 14,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/pages/anime_download_dialog_discovery_ux_test.dart': 1,
  'test/pages/anki_mined_card_action_wiring_static_test.dart': 1,
  'test/pages/browser_extension_theme_var_parity_guard_test.dart': 2,
  'test/pages/home_dashboard_i18n_guard_test.dart': 1,
  'test/pages/local_image_error_builder_guard_test.dart': 1,
  'test/pages/lookup_overlay_dialog_gate_guard_test.dart': 5,
  'test/pages/manga_library_page_split_test.dart': 1,
  'test/pages/nested_lookup_word_anchor_test.dart': 2,
  'test/pages/popup_latch_and_longpress_guard_test.dart': 1,
  'test/pages/source_page_overwrite_wiring_guard_test.dart': 1,
  'test/pages/texthooker_window_picker_guard_test.dart': 1,
  'test/pages/video_network_mount_sync_io_guard_test.dart': 2,
  'test/pages/video_secondary_subtitle_anchor_wiring_guard_test.dart': 2,
  'test/platform/platform_channel_manifest_guard_test.dart': 38,
  'test/prefs/prefs_single_cache_guard_test.dart': 1,
  'test/reader/lyrics_highlight_color_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/reader/masked_illustration_cover_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/reader/reader_favorite_coordinates_test.dart': 1,
  'test/reader/reader_image_multicol_fit_guard_test.dart': 2,
  'test/reader/reader_js_bridge_guard_test.dart': 1,
  'test/reader/reader_webview_overscroll_never_guard_test.dart': 1,
  'test/reader/ruby_highlight_guard_test.dart': 1,
  'test/settings/apple_design_tokens_guard_test.dart': 1,
  'test/settings/md3_dialog_chrome_merged_static_test.dart': 1,
  'test/settings/settings_redesign_static_test.dart': 1,
  'test/settings/settings_schema_cache_test.dart': 3,
  'test/shortcuts/desktop_fullscreen_error_containment_guard_test.dart': 2,
  'test/shortcuts/shortcut_surface_plan_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/srs/srs_fushi_card_template_test.dart': 1,
  'test/startup/app_model_dispose_ratchet_test.dart': 2,
  'test/startup/root_app_view_test.dart': 1,
  'test/stats/study_char_caliber_guard_test.dart': 1,
  'test/storage/desktop_identity_continuity_guard_test.dart': 2,
  'test/storage/path_rebase_coverage_guard_test.dart': 3,
  'test/storage/storage_owner_model_guard_test.dart': 1,
  'test/sync/app_host_assembly_parity_doc_test.dart': 3,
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
  'test/sync/interconnect_host_sync_lock_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/sync/interconnect_package_download_resume_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/sync/interconnect_plugin_relay_test.dart': 1,
  'test/sync/manga_ocr_output_atomic_readers_guard_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/sync/onedrive_upload_session_test.dart': 1,
  'test/tools/app_icon_guard_test.dart': 1,
  // develop 新代码（#4830 合 develop 时带进）：读 `git push` 的 stderr，`ProcessResult.stderr`
  // 是 dynamic，判据判不了来源
  'test/tools/dist_snapshot_test.dart': 1,
  'test/tools/duplicate_policy_naming_guard_test.dart': 1,
  'test/tools/epub_chapter_parse_entry_guard_test.dart': 1,
  'test/tools/ffmpeg_unified_mobile_guard_test.dart': 1,
  'test/tools/file_picker_discipline_guard_test.dart': 2,
  'test/tools/fushi_rename_guard_test.dart': 2,
  // develop 新代码（#4830 合 develop 时带进）：多语言 git 入口扫描器扫 `git ls-files` 的全部
  // 受跟踪文件（含 .dart），判据追到了 .dart 路径（40 处已证明、1 处判不了）；develop 的旧
  // 判据追不进 ls-files 输出。#4848 按语言分流后值捕获清零，非值捕获按合并后实测（23 → 41，
  // 净增 18 处来自 #4848）。BUG-5833：改走语法树查询，清零为止
  'test/tools/git_entry_env_test.dart': 41,
  'test/tools/local_media_cover_perf_guard_test.dart': 1,
  'test/tools/media_kind_persistence_guard_test.dart': 2,
  'test/tools/pre_push_ci_gate_parity_guard_test.dart': 2,
  'test/tools/sched_daemon_cwd_guard_test.dart': 1,
  // 写入同一对象（下标赋值 / 带实参调用）算来源后追到（#4830 第六审）
  'test/tools/shallow_fetch_guard.dart': 1,
  'test/tools/subtitle_menu_reenumerate_guard_test.dart': 1,
  'test/tools/test_source_path_exists_guard_test.dart': 1,
  'test/utils/components/fushi_menu_presence_test.dart': 1,
  'test/utils/misc/desktop_audio_playback_focus_bug5505_test.dart': 1,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/utils/misc/update_checker_segmented_download_test.dart': 5,
  // 回调形参由树外代码喂入（树外形参按类型判，#4830 判据收紧后重定基线）
  'test/utils/misc/update_download_sources_test.dart': 1,
  'test/utils/misc/update_stack_single_source_guard_test.dart': 6,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/utils/net/app_native_proxy_pinned_origin_test.dart': 1,
  // 同对象写入方法的实参算来源后判不了（#4830，判据收紧后重定基线）
  'test/utils/net/app_native_proxy_tls_origin_test.dart': 1,
  'test/widgets/adaptive_modal_sheet_dismissible_test.dart': 1,
  'test/widgets/glass/fushi_icon_test.dart': 1,
  'test/widgets/glass/glass_premium_own_layer_guard_test.dart': 1,
  'test/widgets/glass/sdk_platform_dispatch_ratchet_test.dart': 4,
  'test/widgets/glass/skin_branch_leak_ratchet_test.dart': 2,
  'test/widgets/raw_text_input_guard_test.dart': 1,
};
